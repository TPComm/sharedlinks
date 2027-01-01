import Intents
import LinkPresentation
import LinksKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

/// Entry point for "Links" in the share sheet (and for the Links conversation suggestion
/// in the share sheet's top row). Hosts the SwiftUI compose view.
final class ShareViewController: UIViewController {
    private lazy var model = ShareModel(context: extensionContext)

    override func viewDidLoad() {
        super.viewDidLoad()
        // Tells the app's tour that Links is reachable from the share sheet (#9).
        Onboarding.shared.recordShareExtensionOpened()
        let host = UIHostingController(rootView: ShareComposeView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.load() }
    }
}

@MainActor @Observable
final class ShareModel {
    enum Phase: Equatable {
        case loading, ready, noLink, signedOut(draftSaved: Bool)
        /// Opened with the tour's practice link: compose as usual, but Send sends nothing.
        case practice, practiceSent
    }

    enum ChatSendState: Equatable {
        case sending, sent, duplicate(Int, String), failed(String)
    }

    private weak var context: NSExtensionContext?
    var phase: Phase = .loading
    var url: URL?
    var title: String?
    var image: UIImage?
    var note = ""
    /// The inbox as the app last saw it, for the chats to pick from and who's in them.
    private(set) var snapshot: InboxState?
    private var suggestedChatID: Int?
    private var recentChatIDs: [Int] = []
    private var sendStates: [Int?: ChatSendState] = [:]
    private var savedDrafts: [Int?: ShareDraft] = [:]
    private var practiceFinished = false

    var hasChats: Bool { snapshot?.groups.isEmpty == false }
    var hasCompletedSend: Bool {
        sendStates.values.contains { state in
            switch state {
            case .sent, .duplicate: true
            case .sending, .failed: false
            }
        }
    }
    var isSending: Bool { sendStates.values.contains(.sending) }

    func sendState(for chatID: Int?) -> ChatSendState? { sendStates[chatID] }

    func chats(matching query: String) -> [LinkGroup] {
        snapshot?.shareSheetChats(matching: query, recentChatIDs: recentChatIDs, suggestedChatID: suggestedChatID) ?? []
    }

    init(context: NSExtensionContext?) {
        self.context = context
    }

    var platform: Platform { Platform(host: url?.host()) }

    func load() async {
        snapshot = InboxSnapshot.load()
        if let snapshot {
            if let intent = context?.intent as? INSendMessageIntent {
                suggestedChatID = snapshot.shareGroup(fromSuggestion: true, conversationID: intent.conversationIdentifier)?.id
            }
            recentChatIDs = ShareSheetChat.recentChatIDs(for: snapshot.me)
        }
        url = await sharedURL()
        if Onboarding.isPractice(url) {
            phase = .practice
            return
        }
        guard SessionStore.isSignedIn else {
            phase = .signedOut(draftSaved: false)
            return
        }
        guard let url else {
            phase = .noLink
            return
        }
        phase = .ready
        await loadPreview(for: url)
    }

    /// The first web link in what was shared: a URL attachment, or text that contains one.
    private func sharedURL() async -> URL? {
        let items = context?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = LinkText.webURL(fromSharedItem: try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier)) {
                    return url
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let url = LinkText.webURL(fromSharedText: try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier)) {
                    return url
                }
            }
            if let text = item.attributedContentText?.string, let url = LinkText.firstURL(in: text) {
                return url
            }
        }
        return nil
    }

    /// A quick preview with the system's LinkPresentation (the server fetches the real one later).
    private func loadPreview(for url: URL) async {
        let provider = LPMetadataProvider()
        provider.timeout = 5
        guard let metadata = try? await provider.startFetchingMetadata(for: url) else { return }
        title = metadata.title
        if let imageProvider = metadata.imageProvider ?? metadata.iconProvider {
            image = await withCheckedContinuation { continuation in
                _ = imageProvider.loadObject(ofClass: UIImage.self) { object, _ in
                    continuation.resume(returning: object as? UIImage)
                }
            }
        }
    }

    func send(to chatID: Int? = nil) async {
        if phase == .practice {
            phase = .practiceSent
            #if DEBUG
            if Onboarding.shared.holdsPracticeConfirmation { return }
            #endif
            try? await Task.sleep(for: .seconds(1.8))
            finishPractice()
            return
        }
        guard phase == .ready, let url,
              sendStates[chatID] == nil || canRetry(chatID) else { return }
        sendStates[chatID] = .sending
        let client = APIClient()
        let drafts = ShareDraftStore(accountID: SessionStore.currentUser?.id ?? snapshot?.me, token: client.token)
        do {
            let result = try await drafts.send(url.absoluteString, note: note, groupID: chatID,
                                               replacing: savedDrafts[chatID], using: client)
            savedDrafts[chatID] = nil
            guard let token = client.token, token == SessionStore.token else {
                sendStates[chatID] = result.duplicate ? nil : .sent
                phase = .signedOut(draftSaved: !savedDrafts.isEmpty)
                return
            }
            ShareSheetChat.recordSend(result)
            InboxSnapshot.update { state in
                if !state.links.contains(where: { $0.id == result.link.id }) { state.links.insert(result.link, at: 0) }
            }
            WidgetCenter.shared.reloadAllTimelines()
            if result.duplicate {
                let state = InboxSnapshot.load()
                let who = state.map { $0.isMine(result.link) ? "You" : $0.name(of: result.link.addedBy) } ?? "Someone"
                sendStates[chatID] = .duplicate(result.link.id, "\(who) already sent this \(LinkFormat.ago(result.link.addedAt).lowercased()).")
                return
            }
            if let state = InboxSnapshot.load() {
                await ShareSuggestions.donateSend(in: state, groupID: result.link.groupID, limitPhotoWait: true)
            }
            sendStates[chatID] = .sent
        } catch let failure as ShareSendFailure {
            if let draft = failure.draft { savedDrafts[chatID] = draft }
            let hint = failure.savedDraft ? " Saved in Profile → Drafts." : ""
            sendStates[chatID] = .failed(failure.localizedDescription + hint)
            if failure.isSignedOut {
                phase = .signedOut(draftSaved: !savedDrafts.isEmpty)
            }
        } catch {
            sendStates[chatID] = .failed(error.localizedDescription)
        }
    }

    private func canRetry(_ chatID: Int?) -> Bool {
        if case .failed? = sendStates[chatID] { return true }
        return false
    }

    func queueDuplicate(in chatID: Int?) {
        guard !isSending, case .duplicate(let id, _)? = sendStates[chatID] else { return }
        guard PendingLinkOpen.enqueue(id) else {
            sendStates[chatID] = .duplicate(id, "Couldn't open the existing link. Try again.")
            return
        }
        context?.completeRequest(returningItems: nil) { expired in
            if !expired { PendingLinkOpen.notify() }
        }
    }

    func finish() {
        context?.completeRequest(returningItems: nil)
    }

    /// Closes the sheet after practice Send: on its own after a moment, or sooner with a tap on "That's It".
    func finishPractice() {
        guard phase == .practiceSent, !practiceFinished else { return }
        practiceFinished = true
        context?.completeRequest(returningItems: nil)
    }

    func cancel() {
        context?.cancelRequest(withError: CocoaError(.userCancelled))
    }
}
