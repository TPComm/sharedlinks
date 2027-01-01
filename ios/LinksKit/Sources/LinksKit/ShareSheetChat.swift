import Foundation

public enum ShareSheetChat {
    private static let legacyKey = "links.lastShareSheetChat"
    private static let key = "links.recentShareSheetChats"
    private static let limit = 10

    public static func lastChatID(for accountID: String, defaults: UserDefaults = LinksConfig.sharedDefaults) -> Int? {
        recentChatIDs(for: accountID, defaults: defaults).first
    }

    public static func recentChatIDs(for accountID: String, defaults: UserDefaults = LinksConfig.sharedDefaults) -> [Int] {
        if let ids = defaults.dictionary(forKey: key)?[accountID] as? [Int] { return ids }
        return (defaults.dictionary(forKey: legacyKey)?[accountID] as? Int).map { [$0] } ?? []
    }

    public static func recordSend(_ result: AddResult, defaults: UserDefaults = LinksConfig.sharedDefaults) {
        guard !result.duplicate, let groupID = result.link.groupID else { return }
        let accountID = result.link.addedBy
        let previous = recentChatIDs(for: accountID, defaults: defaults)
        var accounts = defaults.dictionary(forKey: key) ?? [:]
        accounts[accountID] = Array(([groupID] + previous.filter { $0 != groupID }).prefix(limit))
        defaults.set(accounts, forKey: key)
    }

    static func clear(defaults: UserDefaults = LinksConfig.sharedDefaults) {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: legacyKey)
    }
}

public extension InboxState {
    func shareSheetChats(matching query: String, recentChatIDs: [Int], suggestedChatID: Int?) -> [LinkGroup] {
        let matches = chats(matching: query)
        let byID = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let order = [suggestedChatID].compactMap { $0 } + recentChatIDs + matches.map(\.id)
        var seen = Set<Int>()
        return order.filter { seen.insert($0).inserted }.compactMap { byID[$0] }
    }

    func shareSheetSubtitle(for group: LinkGroup) -> String? {
        guard !group.isDirect else { return nil }
        let names = otherMembers(of: group).map(\.name)
        guard !names.isEmpty else { return nil }
        let firstNames = names.prefix(4).joined(separator: ", ")
        return names.count > 4 ? "\(firstNames) + \(names.count - 4) more" : firstNames
    }
}
