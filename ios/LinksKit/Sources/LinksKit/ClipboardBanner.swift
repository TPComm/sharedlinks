import Foundation

public enum ClipboardBanner {
    public static let defaultsKey = "clipboardLinkBannerEnabled"

    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? true
    }

    public static func extractWebURL(url: URL?, string: String?) -> String? {
        if let address = webAddress(url) { return address }
        guard let text = string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return webAddress(URL(string: text, encodingInvalidCharacters: false))
            ?? webAddress(LinkText.firstURL(in: text))
    }

    private static func webAddress(_ url: URL?) -> String? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host, !host.isEmpty else { return nil }
        return url.absoluteString
    }
}

public struct ClipboardBannerState: Sendable, Equatable {
    public private(set) var lastHandledChangeCount: Int?
    public private(set) var detectedChangeCount: Int?
    public var isShowing: Bool { detectedChangeCount != nil }

    public init() {}

    public func shouldCheck(changeCount: Int, isEnabled: Bool, hasChats: Bool) -> Bool {
        isEnabled && hasChats && lastHandledChangeCount != changeCount
    }

    public mutating func didDetectWebURL(changeCount: Int) {
        guard lastHandledChangeCount != changeCount else { return }
        detectedChangeCount = changeCount
    }

    public mutating func didNotDetectWebURL() {
        detectedChangeCount = nil
    }

    public mutating func markHandled(changeCount: Int) {
        lastHandledChangeCount = changeCount
        didNotDetectWebURL()
    }

    public mutating func didDisable() {
        didNotDetectWebURL()
    }
}
