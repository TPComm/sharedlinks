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

    func needsDonation(seeded: Set<String>, avatars: [String: String]) -> Bool {
        !seeded.contains(conversationID) || avatars[conversationID] != avatarURL?.absoluteString
    }

    func seededAvatar(after photo: Data?) -> String? { photo == nil ? nil : avatarURL?.absoluteString }

    func photo(load: @Sendable (URL) async -> Data?) async -> Data? {
        guard let url = avatarURL, let data = await load(url) else { return nil }
        return ProfilePhoto.jpeg(from: data, side: 240)
    }
}

enum ShareSuggestionAvatars {
    static let key = "links.shareSuggestions.donatedAvatars"
    static let legacyKey = "links.shareSuggestions.seededAvatars"

    static func load(from defaults: UserDefaults) -> [String: String] {
        var avatars = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        if let legacy = defaults.dictionary(forKey: legacyKey) {
            // The old URL meant a fetch was attempted, not that its photo was donated.
            for id in legacy.keys where avatars[id] == nil { avatars[id] = "" }
            defaults.set(avatars, forKey: key)
            defaults.removeObject(forKey: legacyKey)
        }
        return avatars
    }

    static func record(_ suggestion: ShareSuggestion, photo: Data?, in defaults: UserDefaults) {
        var avatars = load(from: defaults)
        let avatar = suggestion.seededAvatar(after: photo)
        guard avatars[suggestion.conversationID] != avatar else { return }
        avatars[suggestion.conversationID] = avatar
        defaults.set(avatars, forKey: key)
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
        guard let photo = await currentPhoto(for: suggestion, session: session, limitPhotoWait: limitPhotoWait) else { return }
        submit(suggestion, me: state.meUser, photo: photo.data)
        ShareSuggestionAvatars.record(suggestion, photo: photo.data, in: LinksConfig.sharedDefaults)
    }

    private struct CurrentPhoto {
        var data: Data?
    }

    private static func currentPhoto(for suggestion: ShareSuggestion, session: String, limitPhotoWait: Bool = false) async -> CurrentPhoto? {
        guard SessionStore.token == session else { return nil }
        guard let avatarURL = suggestion.avatarURL else { return CurrentPhoto() }
        let photo = await suggestion.photo { await Self.fetchPhoto($0, limitPhotoWait: limitPhotoWait) }
        // The chat, account or photo may have changed while the download was in flight.
        guard SessionStore.token == session, let current = InboxSnapshot.load() else { return nil }
        let group = current.group(conversationID: suggestion.conversationID)
        guard group != nil || (current.groups.isEmpty && suggestion.conversationID == conversationID),
              let updated = ShareSuggestion(in: current, group: group),
              updated.avatarURL == avatarURL,
              updated.recipients.first?.id == suggestion.recipients.first?.id else { return nil }
        return CurrentPhoto(data: photo)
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

    private static func submit(_ suggestion: ShareSuggestion, me: LinkUser?, photo: Data?) {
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
        interaction.donate(completion: nil)
    }

    static let seededKey = "links.shareSuggestions.seededChats"
    static let legacySeededKey = "links.shareSuggestions.seeded"
    private static var pendingPhotos: [String: UUID] = [:]

    /// Starts suggesting chats before the first send, and updates individual suggestions
    /// when the recipient adds, replaces, or removes their photo.
    public static func seedIfNeeded(in state: InboxState) {
        guard let session = SessionStore.token else { return }
        let defaults = LinksConfig.sharedDefaults
        var seeded = Set(defaults.stringArray(forKey: seededKey) ?? [])
        if defaults.bool(forKey: legacySeededKey) { seeded.insert(conversationID) }
        var avatars = ShareSuggestionAvatars.load(from: defaults)
        let chats: [LinkGroup?] = state.groups.isEmpty ? [nil] : state.groups
        var changed = false
        for group in chats {
            guard let suggestion = ShareSuggestion(in: state, group: group),
                  suggestion.needsDonation(seeded: seeded, avatars: avatars) else { continue }
            let id = suggestion.conversationID
            if suggestion.avatarURL == nil {
                seeded.insert(id)
                avatars.removeValue(forKey: id)
                changed = true
                submit(suggestion, me: state.meUser, photo: nil)
            } else if pendingPhotos[id] == nil {
                let firstSeed = !seeded.contains(id)
                let pending = UUID()
                pendingPhotos[id] = pending
                let me = state.meUser
                Task {
                    let photo = await currentPhoto(for: suggestion, session: session)
                    guard pendingPhotos[id] == pending else { return }
                    pendingPhotos.removeValue(forKey: id)
                    guard let photo else { return }
                    guard firstSeed || photo.data != nil else { return }
                    submit(suggestion, me: me, photo: photo.data)
                    if firstSeed {
                        var seeded = Set(defaults.stringArray(forKey: seededKey) ?? [])
                        seeded.insert(id)
                        defaults.set(seeded.sorted(), forKey: seededKey)
                    }
                    ShareSuggestionAvatars.record(suggestion, photo: photo.data, in: defaults)
                }
            }
        }
        if changed {
            defaults.set(seeded.sorted(), forKey: seededKey)
            defaults.set(avatars, forKey: ShareSuggestionAvatars.key)
        }
    }

    /// Forget a chat I've left, so the share sheet stops offering it.
    public static func forget(_ group: LinkGroup) {
        INInteraction.delete(with: group.conversationID, completion: nil)
        pendingPhotos.removeValue(forKey: group.conversationID)
        let defaults = LinksConfig.sharedDefaults
        let seeded = (defaults.stringArray(forKey: seededKey) ?? []).filter { $0 != group.conversationID }
        defaults.set(seeded, forKey: seededKey)
        var avatars = ShareSuggestionAvatars.load(from: defaults)
        avatars.removeValue(forKey: group.conversationID)
        defaults.set(avatars, forKey: ShareSuggestionAvatars.key)
    }

    /// Forget donations, e.g. on sign-out.
    public static func deleteAll() {
        INInteraction.deleteAll(completion: nil)
        pendingPhotos.removeAll()
        LinksConfig.sharedDefaults.removeObject(forKey: seededKey)
        LinksConfig.sharedDefaults.removeObject(forKey: legacySeededKey)
        LinksConfig.sharedDefaults.removeObject(forKey: ShareSuggestionAvatars.key)
        LinksConfig.sharedDefaults.removeObject(forKey: ShareSuggestionAvatars.legacyKey)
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
