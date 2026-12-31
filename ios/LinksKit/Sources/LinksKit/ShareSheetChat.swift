import Foundation

public enum ShareSheetChat {
    private static let key = "links.lastShareSheetChat"

    public static func lastChatID(for accountID: String, defaults: UserDefaults = LinksConfig.sharedDefaults) -> Int? {
        defaults.dictionary(forKey: key)?[accountID] as? Int
    }

    public static func recordSend(_ result: AddResult, defaults: UserDefaults = LinksConfig.sharedDefaults) {
        guard !result.duplicate, let groupID = result.link.groupID else { return }
        defaults.set([result.link.addedBy: groupID], forKey: key)
    }

    static func clear(defaults: UserDefaults = LinksConfig.sharedDefaults) {
        defaults.removeObject(forKey: key)
    }
}
