import Foundation
import LinksKit
import Testing

@Suite("Copied link banner")
struct ClipboardBannerTests {
    @Test func defaultsToEnabledAndRespectsTheSetting() throws {
        let suite = "ClipboardBannerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(ClipboardBanner.isEnabled(in: defaults))
        defaults.set(false, forKey: ClipboardBanner.defaultsKey)
        #expect(!ClipboardBanner.isEnabled(in: defaults))
        defaults.set(true, forKey: ClipboardBanner.defaultsKey)
        #expect(ClipboardBanner.isEnabled(in: defaults))
    }

    @Test func prefersTheURLOverText() {
        let address = "http://example.com/watch?q=1#part"
        #expect(ClipboardBanner.extractWebURL(url: URL(string: address), string: "https://example.org") == address)
    }

    @Test(arguments: ["  https://example.com/watch\n", "Try https://example.com/watch next."])
    func extractsAWebLinkFromText(text: String) {
        let nonWebURL = URL(string: "mailto:hello@example.org")
        #expect(ClipboardBanner.extractWebURL(url: nonWebURL, string: text) == "https://example.com/watch")
    }

    @Test(arguments: [nil as String?, " \n ", "just a note", "mailto:hello@example.org", "file:///tmp/file", "https:///"])
    func rejectsTextWithoutAWebLink(text: String?) {
        #expect(ClipboardBanner.extractWebURL(url: nil, string: text) == nil)
    }

    @Test func rejectsAURLWithoutAHost() {
        #expect(ClipboardBanner.extractWebURL(url: URL(string: "https:///watch"), string: nil) == nil)
    }

    @Test func checksOnlyWhenEnabledWithAChatAndNewClipboardContents() {
        var state = ClipboardBannerState()
        #expect(!state.isShowing)
        #expect(!state.shouldCheck(changeCount: 1, isEnabled: false, hasChats: true))
        #expect(!state.shouldCheck(changeCount: 1, isEnabled: true, hasChats: false))
        #expect(state.shouldCheck(changeCount: 1, isEnabled: true, hasChats: true))

        state.didDetectWebURL(changeCount: 1)
        #expect(state.isShowing)
        #expect(state.detectedChangeCount == 1)
        state.markHandled(changeCount: 1)
        #expect(!state.isShowing)
        #expect(!state.shouldCheck(changeCount: 1, isEnabled: true, hasChats: true))
        state.didDetectWebURL(changeCount: 1)
        #expect(!state.isShowing)
        #expect(state.shouldCheck(changeCount: 2, isEnabled: true, hasChats: true))
    }

    @Test func hidesOnDisableOrWhenTheClipboardIsNotALink() {
        var state = ClipboardBannerState()
        state.didDetectWebURL(changeCount: 1)
        state.didDisable()
        #expect(!state.isShowing)
        #expect(state.shouldCheck(changeCount: 1, isEnabled: true, hasChats: true))
        state.didDetectWebURL(changeCount: 1)
        state.didNotDetectWebURL()
        #expect(!state.isShowing)
    }
}
