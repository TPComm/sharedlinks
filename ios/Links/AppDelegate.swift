import LinksKit
import SwiftUI
import UIKit
import UserNotifications
import WidgetKit

/// Push notifications: registers with APNs and passes what the system says on to RootView, which
/// hands it to AppModel (registering the device, refreshing, opening a tapped link's page).
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    /// This phone's APNs token (hex), once iOS has handed it over.
    @Published var deviceToken: String?
    /// The link a tapped notification is about, until RootView opens it.
    @Published var openLinkID: Int?
    @Published var openQueue = false
    /// Bumped by each notification that arrives while the app is in front.
    @Published var refreshes = 0

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().setNotificationCategories(Self.notificationCategories)
        // Signing in registers too (AppModel.signIn).
        if SessionStore.token != nil, !AppModel.isUITesting { application.registerForRemoteNotifications() }
        return true
    }

    private static let notificationCategories: Set<UNNotificationCategory> = {
        let linkActions: [UNNotificationAction] = [
            UNNotificationAction(identifier: LinkNotification.markSeenAction, title: "Mark as Seen",
                                 icon: UNNotificationActionIcon(systemImageName: "checkmark.circle")),
            UNTextInputNotificationAction(identifier: LinkNotification.commentAction, title: "Comment",
                                          icon: UNNotificationActionIcon(systemImageName: "bubble"),
                                          textInputButtonTitle: "Send", textInputPlaceholder: "Add a comment"),
        ]
        return [
            UNNotificationCategory(identifier: LinkNotification.category, actions: linkActions, intentIdentifiers: []),
            UNNotificationCategory(identifier: LinkNotification.nudgeCategory, actions: linkActions, intentIdentifiers: []),
            UNNotificationCategory(identifier: LinkNotification.commentCategory, actions: [
                UNTextInputNotificationAction(identifier: LinkNotification.replyAction, title: "Reply",
                                              icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
                                              textInputButtonTitle: "Send", textInputPlaceholder: "Write a reply"),
            ], intentIdentifiers: []),
        ]
    }()

    private static let unsentCommentPrefix = "unsent-comment-"

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        self.deviceToken = deviceToken.map { String(format: "%02x", $0) }.joined()
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Polling keeps the app up to date while it's open.
        print("Couldn't register for push notifications: \(error.localizedDescription)")
    }

    // The completion-handler forms, called back on the main thread: UIKit crashes ("Call must be
    // made on main thread") when the async forms return from the background.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let identifier = notification.request.identifier
        nonisolated(unsafe) let completionHandler = completionHandler
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if !identifier.hasPrefix(Self.unsentCommentPrefix) { self.refreshes += 1 }
            }
            completionHandler([.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let id = LinkNotification(userInfo: info)?.linkID
        let queue = LinkNotification.destination(userInfo: info) == .inbox
        let action = response.actionIdentifier
        let comment = (response as? UNTextInputNotificationResponse)?.userText
        nonisolated(unsafe) let completionHandler = completionHandler
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if queue {
                    self.openQueue = true
                    return completionHandler()
                }
                guard let id, action != UNNotificationDefaultActionIdentifier else {
                    if let id { self.openLinkID = id }
                    return completionHandler()
                }
                Task {
                    if await Self.perform(action, on: id, comment: comment) { self.refreshes += 1 }
                    completionHandler()
                }
            }
        }
    }

    /// A notification action, straight to the server: iOS may have woken the app in the
    /// background just for this, before RootView or AppModel are around.
    static func perform(_ action: String, on linkID: Int, comment: String?) async -> Bool {
        let client = APIClient()
        do {
            switch action {
            case LinkNotification.markSeenAction:
                // As the widget's button does: the widgets read the snapshot, not the server.
                let link = try await client.setSeen(linkID, true)
                InboxSnapshot.update { state in
                    if let i = state.links.firstIndex(where: { $0.id == link.id }) { state.links[i] = link }
                }
                WidgetCenter.shared.reloadAllTimelines()
            case LinkNotification.commentAction, LinkNotification.replyAction:
                let body = comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !body.isEmpty else { return false }
                do {
                    try await NotificationComment.send(body, on: linkID, client: client) {
                        WidgetCenter.shared.reloadAllTimelines()
                    }
                } catch {
                    await unsentComment(body, on: linkID, signedOut: (error as? APIError) == .signedOut)
                    throw error
                }
            default: return false
            }
            return true
        } catch {
            print("Couldn't \(action) link \(linkID): \(error.localizedDescription)")
            return false
        }
    }

    /// A reply typed into a notification that didn't reach the server (offline, signed out,
    /// rejected): put it back in front of the person, text and all; tapping opens the link's page.
    static func unsentComment(_ body: String, on linkID: Int, signedOut: Bool) async {
        let content = UNMutableNotificationContent()
        content.title = "Your comment didn't send"
        if signedOut { content.subtitle = "Open Links and sign in to try again." }
        content.body = body
        content.userInfo = ["link_id": linkID]
        content.sound = .default
        let request = UNNotificationRequest(identifier: "\(unsentCommentPrefix)\(UUID().uuidString)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
