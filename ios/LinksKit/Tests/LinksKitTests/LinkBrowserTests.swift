import Foundation
import LinksKit
import Testing

@Suite("Link browser")
@MainActor
struct LinkBrowserTests {
    @Test func usesNativeAppWhenUniversalLinkOpens() async {
        let url = URL(string: "https://example.com/watch")!
        var attempts = [Bool]()
        let fallback = await LinkBrowser.inApp.fallbackURL(for: url) { attemptedURL, universalLinksOnly in
            #expect(attemptedURL == url)
            attempts.append(universalLinksOnly)
            return true
        }
        #expect(attempts == [true])
        #expect(fallback == nil)
    }

    @Test(arguments: ["http://example.com", "https://example.com/watch"])
    func fallsBackToInAppBrowserWhenNoNativeAppOpens(address: String) async {
        let url = URL(string: address)!
        var attempts = [Bool]()
        let fallback = await LinkBrowser.inApp.fallbackURL(for: url) { attemptedURL, universalLinksOnly in
            #expect(attemptedURL == url)
            attempts.append(universalLinksOnly)
            return false
        }
        #expect(attempts == [true])
        #expect(fallback == url)
    }

    @Test(arguments: ["https://example.com", "mailto:help@example.com"])
    func sendsDefaultBrowserAndNonWebLinksToSystem(address: String) async {
        let url = URL(string: address)!
        let browser: LinkBrowser = url.scheme == "https" ? .defaultBrowser : .inApp
        var attempts = [Bool]()
        let fallback = await browser.fallbackURL(for: url) { attemptedURL, universalLinksOnly in
            #expect(attemptedURL == url)
            attempts.append(universalLinksOnly)
            return false
        }
        #expect(attempts == [false])
        #expect(fallback == nil)
    }
}
