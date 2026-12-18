import Foundation

public enum LinkBrowser: String, Sendable {
    case inApp, defaultBrowser

    public static let defaultsKey = "openLinksIn"

    @MainActor
    public func fallbackURL(for url: URL,
                            openingExternally open: @MainActor (_ url: URL, _ universalLinksOnly: Bool) async -> Bool) async -> URL? {
        guard self == .inApp, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host()?.isEmpty == false else {
            _ = await open(url, false)
            return nil
        }
        return await open(url, true) ? nil : url
    }
}
