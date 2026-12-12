import Foundation

public enum AvatarPalette {
    /// iOS system colors, as RGB hex, in the order the old web app used.
    public static let hex: [UInt32] = [0xFF9500, 0x34C759, 0x5856D6, 0xFF2D55, 0x00C7BE, 0xAF52DE, 0x007AFF, 0xFF3B30]

    /// Stable color for a name (same hash as the web app, so people keep their color).
    public static func index(for name: String) -> Int {
        var h: UInt32 = 0
        for scalar in name.unicodeScalars { h = h &* 31 &+ scalar.value }
        return Int(h % UInt32(hex.count))
    }
}

struct ShareSuggestion: Sendable {
    let conversationID: String
    let recipients: [LinkUser]
    let groupName: String?

    init?(in state: InboxState, group: LinkGroup?) {
        let recipients = state.recipients(in: group)
        guard !recipients.isEmpty else { return nil }
        self.recipients = recipients
        conversationID = group?.conversationID ?? LinkGroup.defaultConversationID
        let named = group.map { !$0.isDefault && !$0.name.trimmingCharacters(in: .whitespaces).isEmpty } ?? false
        groupName = recipients.count > 1 || named || group?.isDefault == true
            ? group.map(state.title(of:)) ?? LinkFormat.names(recipients.map(\.name))
            : nil
    }

    var avatarURL: URL? { groupName == nil ? recipients.first?.avatar : nil }

    func needsDonation(seeded: Set<String>, avatars: [String: String], legacyAvatars: [String: String] = [:]) -> Bool {
        let avatar = avatarURL?.absoluteString
        return !seeded.contains(conversationID) || avatars[conversationID] != avatar
            || (avatar == nil && legacyAvatars[conversationID] != nil)
    }

    func photo(load: @Sendable (URL) async -> Data?) async -> Data? {
        guard let url = avatarURL, let data = await load(url) else { return nil }
        return ProfilePhoto.jpeg(from: data, side: 240)
    }

    enum PhotoDonation: Equatable {
        case unavailable, failed, donated(String)

        func shouldDonateInitials(afterSend: Bool, seeded: Bool) -> Bool {
            self == .unavailable && (afterSend || !seeded)
        }
    }

    @MainActor
    func donatePhoto(seeded: Bool, previousAvatar: String?, load: @Sendable (URL) async -> Data?,
                     isCurrent: @MainActor () -> Bool, delete: @MainActor (String) async -> Bool,
                     donate: @MainActor (Data) async -> Bool) async -> PhotoDonation {
        guard let avatar = avatarURL?.absoluteString else { return .unavailable }
        let photo = await self.photo(load: load)
        guard isCurrent() else { return .failed }
        guard let photo else { return .unavailable }
        if seeded, previousAvatar != avatar {
            guard await delete(conversationID), isCurrent() else { return .failed }
        }
        guard await donate(photo), isCurrent() else { return .failed }
        return .donated(avatar)
    }
}

@MainActor
final class ShareSuggestionSeedState {
    static let seededKey = "links.shareSuggestions.seededChats"
    static let legacySeededKey = "links.shareSuggestions.seeded"
    static let legacyAvatarsKey = "links.shareSuggestions.seededAvatars"
    static let avatarsKey = "links.shareSuggestions.donatedAvatars"
    static let cleanupKey = "links.shareSuggestions.legacyCleanup.v1"
    private var cleaningUp = false

    private func canCleanUp(in defaults: UserDefaults) -> Bool {
        !cleaningUp && !defaults.bool(forKey: Self.cleanupKey)
    }

    func cleanUpIfNeeded(in defaults: UserDefaults, delete: @MainActor () async -> Bool) async -> Bool {
        guard canCleanUp(in: defaults) else { return false }
        cleaningUp = true
        defer { cleaningUp = false }
        guard await delete() else { return false }
        Self.clear(in: defaults)
        defaults.set(true, forKey: Self.cleanupKey)
        return true
    }

    func seedAfterCleanup(in defaults: UserDefaults, delete: @MainActor () async -> Bool,
                          seed: @MainActor (_ cleaned: Bool) -> Void) async {
        guard canCleanUp(in: defaults) else { return }
        let cleaned = await cleanUpIfNeeded(in: defaults, delete: delete)
        seed(cleaned)
    }

    static func clear(in defaults: UserDefaults) {
        for key in [seededKey, legacySeededKey, legacyAvatarsKey, avatarsKey] {
            defaults.removeObject(forKey: key)
        }
    }
}

#if os(iOS)
import Intents
import UIKit

/// Share sheet suggestions. Each time you send a link we donate an `INSendMessageIntent`
/// for the chat it went to, and iOS starts offering that chat in the share sheet's top row (the
/// one with people from Messages) with the Links badge on it. Tapping it opens the Share
/// Extension, which reads the chat from the intent's conversation identifier.
@MainActor public enum ShareSuggestions {
    /// The default chat's conversation, the one from before chats; other chats use `links-group-<id>`.
    public static let conversationID = LinkGroup.defaultConversationID

    /// Donates the chat a link was just sent to: `nil` is the default chat (or, on a server from
    /// before chats, everyone).
    public static func donateSend(in state: InboxState, groupID: Int? = nil, limitPhotoWait: Bool = false) async {
        let group = state.group(groupID) ?? state.preferredGroup
        guard let suggestion = ShareSuggestion(in: state, group: group),
              let session = SessionStore.token else { return }
        if suggestion.avatarURL == nil {
            interaction(for: suggestion, me: state.meUser, photo: nil).donate(completion: nil)
        } else {
            await donatePhoto(suggestion, me: state.meUser, session: session, afterSend: true, limitPhotoWait: limitPhotoWait)
        }
    }

    private static func donatePhoto(_ suggestion: ShareSuggestion, me: LinkUser?, session: String,
                                    afterSend: Bool = false, limitPhotoWait: Bool = false) async {
        let id = suggestion.conversationID
        guard SessionStore.token == session, pendingPhotos[id] == nil else { return }
        let defaults = LinksConfig.sharedDefaults
        let seeded = seededChats(in: defaults)
        let avatars = donatedAvatars(in: defaults)
        guard afterSend || suggestion.needsDonation(seeded: seeded, avatars: avatars) else { return }
        let attempt = UUID()
        pendingPhotos[id] = attempt
        defer { if pendingPhotos[id] == attempt { pendingPhotos[id] = nil } }

        let result = await suggestion.donatePhoto(
            seeded: seeded.contains(id), previousAvatar: avatars[id],
            load: { await Self.fetchPhoto($0, limitPhotoWait: limitPhotoWait) },
            isCurrent: {
                guard pendingPhotos[id] == attempt, SessionStore.token == session,
                      let current = InboxSnapshot.load() else { return false }
                let group = current.group(conversationID: id)
                guard group != nil || (current.groups.isEmpty && id == conversationID),
                      let updated = ShareSuggestion(in: current, group: group) else { return false }
                return updated.avatarURL == suggestion.avatarURL
                    && updated.recipients.first?.id == suggestion.recipients.first?.id
            },
            delete: deletePriorDonations,
            donate: { photo in
                await withCheckedContinuation { continuation in
                    interaction(for: suggestion, me: me, photo: photo).donate { error in
                        continuation.resume(returning: error == nil)
                    }
                }
            })
        if case .donated(let avatar) = result {
            recordDonation(id, avatar: avatar, in: defaults)
        } else if result.shouldDonateInitials(afterSend: afterSend, seeded: seeded.contains(id)) {
            interaction(for: suggestion, me: me, photo: nil).donate(completion: nil)
            if !seeded.contains(id) { recordDonation(id, avatar: nil, in: defaults) }
        }
    }

    private static func deletePriorDonations(_ id: String) async -> Bool {
        await withCheckedContinuation { continuation in
            INInteraction.delete(with: id) { error in continuation.resume(returning: error == nil) }
        }
    }

    private nonisolated static let briefPhotoSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = 0.25
        return URLSession(configuration: config)
    }()

    private nonisolated static func fetchPhoto(_ url: URL, limitPhotoWait: Bool) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = limitPhotoWait ? 0.25 : 3
        let session = limitPhotoWait ? briefPhotoSession : URLSession.shared
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              data.count <= 2_000_000 else { return nil }
        return data
    }

    private static func interaction(for suggestion: ShareSuggestion, me: LinkUser?, photo: Data?) -> INInteraction {
        let groupName = suggestion.groupName.map { INSpeakableString(spokenPhrase: $0) }
        let image = photo.map { INImage(imageData: $0) }
        let intent = INSendMessageIntent(
            recipients: suggestion.recipients.map { person(for: $0, isMe: false, photo: image) },
            outgoingMessageType: .outgoingMessageText, content: nil, speakableGroupName: groupName,
            conversationIdentifier: suggestion.conversationID, serviceName: nil,
            sender: me.map { person(for: $0, isMe: true) }, attachments: nil)
        if groupName != nil {
            intent.setImage(groupImage(), forParameterNamed: \.speakableGroupName)
        }
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .outgoing
        interaction.groupIdentifier = suggestion.conversationID
        return interaction
    }

    private typealias SeedState = ShareSuggestionSeedState
    private static let seedState = SeedState()
    private static var pendingPhotos: [String: UUID] = [:]

    private static func seededChats(in defaults: UserDefaults) -> Set<String> {
        var seeded = Set(defaults.stringArray(forKey: SeedState.seededKey) ?? [])
        if defaults.bool(forKey: SeedState.legacySeededKey) { seeded.insert(conversationID) }
        return seeded
    }

    private static func donatedAvatars(in defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: SeedState.avatarsKey) as? [String: String] ?? [:]
    }

    private static func legacyAvatars(in defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: SeedState.legacyAvatarsKey) as? [String: String] ?? [:]
    }

    private static func clearLegacyAvatar(_ id: String, in defaults: UserDefaults) {
        var avatars = legacyAvatars(in: defaults)
        guard avatars.removeValue(forKey: id) != nil else { return }
        if avatars.isEmpty {
            defaults.removeObject(forKey: SeedState.legacyAvatarsKey)
        } else {
            defaults.set(avatars, forKey: SeedState.legacyAvatarsKey)
        }
    }

    private static func recordDonation(_ id: String, avatar: String?, in defaults: UserDefaults) {
        var seeded = seededChats(in: defaults)
        var avatars = donatedAvatars(in: defaults)
        seeded.insert(id)
        avatars[id] = avatar
        defaults.set(seeded.sorted(), forKey: SeedState.seededKey)
        defaults.set(avatars, forKey: SeedState.avatarsKey)
        clearLegacyAvatar(id, in: defaults)
    }

    /// Starts suggesting chats before the first send, and updates individual suggestions
    /// when the recipient adds, replaces, or removes their photo.
    public static func seedIfNeeded(in state: InboxState) {
        guard let session = SessionStore.token else { return }
        let defaults = LinksConfig.sharedDefaults
        if defaults.bool(forKey: SeedState.cleanupKey) {
            seed(in: state, session: session, defaults: defaults)
            return
        }
        Task {
            guard SessionStore.token == session else { return }
            // Donations from before per-chat suggestions have no group identifier.
            await seedState.seedAfterCleanup(in: defaults, delete: {
                await withCheckedContinuation { continuation in
                    INInteraction.deleteAll { error in continuation.resume(returning: error == nil) }
                }
            }, seed: { cleaned in
                if cleaned { pendingPhotos.removeAll() }
                guard let currentSession = SessionStore.token,
                      let current = InboxSnapshot.load() ?? (currentSession == session ? state : nil) else { return }
                seed(in: current, session: currentSession, defaults: defaults)
            })
        }
    }

    private static func seed(in state: InboxState, session: String, defaults: UserDefaults) {
        // Older builds recorded attempted URLs. They can signal a removal, but not a successful donation.
        let legacy = legacyAvatars(in: defaults)
        let seeded = seededChats(in: defaults)
        let avatars = donatedAvatars(in: defaults)
        let chats: [LinkGroup?] = state.groups.isEmpty ? [nil] : state.groups
        for group in chats {
            guard let suggestion = ShareSuggestion(in: state, group: group),
                  pendingPhotos[suggestion.conversationID] == nil,
                  suggestion.needsDonation(seeded: seeded, avatars: avatars, legacyAvatars: legacy) else { continue }
            if suggestion.avatarURL == nil {
                interaction(for: suggestion, me: state.meUser, photo: nil).donate(completion: nil)
                recordDonation(suggestion.conversationID, avatar: nil, in: defaults)
            } else {
                let me = state.meUser
                Task { await donatePhoto(suggestion, me: me, session: session) }
            }
        }
    }

    /// Forget a chat I've left, so the share sheet stops offering it.
    public static func forget(_ group: LinkGroup) {
        pendingPhotos[group.conversationID] = nil
        INInteraction.delete(with: group.conversationID, completion: nil)
        let defaults = LinksConfig.sharedDefaults
        let seeded = (defaults.stringArray(forKey: SeedState.seededKey) ?? []).filter { $0 != group.conversationID }
        defaults.set(seeded, forKey: SeedState.seededKey)
        var avatars = donatedAvatars(in: defaults)
        avatars.removeValue(forKey: group.conversationID)
        defaults.set(avatars, forKey: SeedState.avatarsKey)
        clearLegacyAvatar(group.conversationID, in: defaults)
    }

    /// Forget donations, e.g. on sign-out.
    public static func deleteAll() {
        pendingPhotos.removeAll()
        INInteraction.deleteAll(completion: nil)
        SeedState.clear(in: LinksConfig.sharedDefaults)
    }

    static func person(for user: LinkUser, isMe: Bool, photo: INImage? = nil) -> INPerson {
        INPerson(personHandle: INPersonHandle(value: user.id, type: .unknown), nameComponents: nil,
                 displayName: user.name, image: photo ?? avatarImage(for: user), contactIdentifier: nil,
                 customIdentifier: user.id, isMe: isMe)
    }

    static func avatarImage(for user: LinkUser) -> INImage? {
        let hex = AvatarPalette.hex[AvatarPalette.index(for: user.name)]
        let color = UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        return render { rect in
            color.setFill()
            UIBezierPath(ovalIn: rect).fill()
            let text = user.initials as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: rect.width * 0.4, weight: .semibold),
                .foregroundColor: UIColor.white,
            ]
            let size = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
        }
    }

    static func groupImage() -> INImage? {
        render { rect in
            UIBezierPath(ovalIn: rect).addClip()
            uiColor(BrandMark.backgroundRGB).setFill()
            UIRectFill(rect)
            // The mark fills the icon square edge to edge; inset it so it sits inside the circle.
            let mark = rect.insetBy(dx: rect.width * 0.12, dy: rect.height * 0.12)
            uiColor(BrandMark.graphiteRGB).setFill()
            UIBezierPath(cgPath: BrandMark.graphitePath(in: mark)).fill()
            uiColor(BrandMark.greenRGB).setFill()
            UIBezierPath(cgPath: BrandMark.greenPath(in: mark)).fill()
        }
    }

    static func uiColor(_ rgb: UInt32) -> UIColor {
        UIColor(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    static func render(_ draw: (CGRect) -> Void) -> INImage? {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 120)
        let image = UIGraphicsImageRenderer(size: rect.size).image { _ in draw(rect) }
        return image.pngData().map { INImage(imageData: $0) }
    }
}
#endif
