import AppIntents
import CoreFoundation
import LinksKit
import SwiftUI
import UIKit
#if DEBUG
import notify

private let testOpenURL = Notification.Name("LinksTestOpenURL")
#endif

private let pendingLinkOpen = Notification.Name("LinksPendingLinkOpen")

@main
struct LinksApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model: AppModel

    #if DEBUG
    /// Darwin notification name -> URL to open when it's posted (LINKS_TEST_OPEN_URLS, JSON).
    nonisolated private static let testOpenURLs: [String: String]? = ProcessInfo.processInfo.environment["LINKS_TEST_OPEN_URLS"]
        .flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }
    #endif

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["LINKS_UI_TESTS"] == "1" {
            UIView.setAnimationsEnabled(false)
        }
        #endif
        let model = AppModel()
        _model = State(initialValue: model)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { NotificationCenter.default.post(name: pendingLinkOpen, object: nil) }
        }, PendingLinkOpen.notificationName as CFString, nil, .deliverImmediately)
        #if DEBUG
        // XCTest relaunching or reopening the app terminates and re-finds its process, which a slow
        // CI Simulator fails at ("Failed to terminate", "does not have a process ID"). The UI tests
        // post these Darwin notifications instead (UITestApp.swift in LinksUITests).
        // The quit name is random per launch, so only the test that launched the app can quit it.
        // Handled off the main thread, which can be too busy on CI to quit in time, and with _exit,
        // whose lack of atexit handlers means a busy app can't hang on the way out. @Sendable keeps
        // the block off the main actor; otherwise Swift 6 traps when it runs on this queue.
        if let quit = ProcessInfo.processInfo.environment["LINKS_TEST_QUIT_NOTIFICATION"] {
            var token: Int32 = 0
            notify_register_dispatch(quit, &token, .global(qos: .userInteractive)) { @Sendable _ in _exit(0) }
        }
        if AppModel.isUITesting, let routes = Self.testOpenURLs {
            for name in routes.keys {
                CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
                    guard let name = name?.rawValue as String?, let address = LinksApp.testOpenURLs?[name],
                          let url = URL(string: address) else { return }
                    DispatchQueue.main.async { NotificationCenter.default.post(name: testOpenURL, object: url) }
                }, name as CFString, nil, .deliverImmediately)
            }
        }
        #endif
        // Lets App Intents (e.g. "New Link") act on the running app.
        AppDependencyManager.shared.add(dependency: model)
        LinkTips.configure()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @EnvironmentObject private var delegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    /// The tab and link pages showing, which the system keeps for this window: if iOS ends the
    /// app while TikTok is in front, coming back still lands on the link's page.
    @SceneStorage("navigation") private var savedNavigation: Data?
    @State private var restoredNavigation = false

    var body: some View {
        @Bindable var model = model
        Group {
            if model.updateRequired {
                UpdateRequiredView(storeURL: model.updateStoreURL)
            } else if model.isSignedIn {
                InboxView()
                    .onAppear(perform: restoreNavigation)
                    .task(id: scenePhase) {
                        guard scenePhase == .active else { return }
                        openPendingLink()
                        model.showTourIfNeeded()
                        model.checkClipboardForLink()
                        await model.loadAccount()
                        if let token = delegate.deviceToken { await model.registerDevice(token) }
                        await model.pollWhileActive()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                        model.showTourIfNeeded()
                        model.checkClipboardForLink()
                    }
                    .onChange(of: model.inbox.groups.isEmpty) { _, _ in
                        if scenePhase == .active { model.checkClipboardForLink() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: pendingLinkOpen)) { _ in
                        guard scenePhase == .active, UIApplication.shared.applicationState == .active else { return }
                        openPendingLink()
                    }
                    .task(id: scenePhase == .active ? model.featureTourRequest?.id : nil) {
                        guard scenePhase == .active, let id = model.featureTourRequest?.id else { return }
                        await model.presentFeatureTours(id)
                    }
                    .fullScreenCover(isPresented: $model.showTour, onDismiss: model.welcomeTourDismissed) {
                        TourView(start: model.tourStart)
                    }
                    .sheet(isPresented: Binding(get: { model.shouldPresentFeatureTours },
                                                set: { model.showFeatureTours = $0 }),
                           onDismiss: model.finishFeatureTours) {
                        if let request = model.featureTourRequest {
                            FeatureTourView(tours: request.tours)
                                .onAppear(perform: model.featureToursDidAppear)
                        }
                    }
            } else {
                SignInView()
            }
        }
        .onOpenURL { model.handle($0) }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: testOpenURL)) { notification in
            guard let url = notification.object as? URL else { return }
            if url.absoluteString == "sharedlinks://test-daily-catch-up" {
                delegate.openQueue = true
            } else {
                model.handle(url)
            }
        }
        #endif
        // Again for each sign-in: the token moves to whoever signed in on this phone.
        .task(id: "\(delegate.deviceToken ?? "")|\(model.isSignedIn)") {
            if let token = delegate.deviceToken { await model.registerDevice(token) }
        }
        .onChange(of: model.isSignedIn) { _, signedIn in
            if !signedIn { delegate.deviceToken = nil } // unregistered; signing in brings a new one
        }
        .onChange(of: delegate.openLinkID, initial: true) { _, id in
            guard let id, model.isSignedIn else { return }
            delegate.openLinkID = nil
            model.handle(DeepLink.open(linkID: id).url)
        }
        .onChange(of: delegate.openQueue, initial: true) { _, open in
            guard open, model.isSignedIn else { return }
            delegate.openQueue = false
            model.openQueue()
        }
        .onChange(of: delegate.refreshes) { Task { await model.refresh() } }
        .onChange(of: model.navigation) { _, navigation in
            savedNavigation = try? JSONEncoder().encode(navigation)
        }
        .alert("Couldn't Do That", isPresented: Binding(
            get: { !model.updateRequired && model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .overlay(alignment: .bottom) {
            if !model.updateRequired { ToastView() }
        }
    }

    private func openPendingLink() {
        if let id = PendingLinkOpen.take() { model.handle(DeepLink.open(linkID: id).url) }
    }

    private func restoreNavigation() {
        guard !restoredNavigation else { return }
        restoredNavigation = true
        #if DEBUG
        // Each UI test starts on the inbox, whatever an earlier test left showing. (XCUITest can't
        // stand in for iOS ending the app: apps it launches are never suspended, which is when the
        // system keeps a window's state. Checked by hand: background, `simctl terminate`, relaunch.)
        if ProcessInfo.processInfo.environment["LINKS_UI_TESTS"] == "1" { return }
        #endif
        guard let data = savedNavigation,
              let saved = try? JSONDecoder().decode(AppModel.Navigation.self, from: data) else { return }
        model.restore(saved)
    }
}

/// A short confirmation that slides up and fades, like the system's "Copied" HUD.
struct ToastView: View {
    @Environment(AppModel.self) private var model
    var messageAccessibilityIdentifier: String? = nil

    var body: some View {
        ZStack {
            if let toast = model.currentToast {
                Group {
                    if let id = toast.linkID {
                        Button {
                            model.toast = nil
                            model.handle(DeepLink.open(linkID: id).url)
                        } label: {
                            label(Text(toast.message), actionable: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the existing link")
                        .accessibilityIdentifier("toast.openExistingLink")
                    } else if let messageAccessibilityIdentifier {
                        label(Text(toast.message).accessibilityIdentifier(messageAccessibilityIdentifier))
                    } else {
                        label(Text(toast.message))
                    }
                }
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .padding(.bottom, 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: toast) {
                    try? await Task.sleep(for: .seconds(toast.linkID == nil ? 2.2 : 6.0))
                    guard !Task.isCancelled, model.currentToast == toast else { return }
                    withAnimation { model.toast = nil }
                }
                .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(.spring(duration: 0.35), value: model.currentToast)
        .sensoryFeedback(.success, trigger: model.currentToast) { _, new in new != nil }
    }

    private func label(_ message: some View, actionable: Bool = false) -> some View {
        HStack(spacing: 8) {
            message
            if actionable { Image(systemName: "chevron.right").accessibilityHidden(true) }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(.regularMaterial, in: .capsule)
        .contentShape(.capsule)
    }
}
