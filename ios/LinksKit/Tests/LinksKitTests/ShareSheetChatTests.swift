import Foundation
import Testing
@testable import LinksKit

@Suite("Share sheet chat")
struct ShareSheetChatTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "links.tests.shareSheetChat.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private func sendResult(in groupID: Int?, duplicate: Bool = false) throws -> AddResult {
        var link = try #require(chats.links.first)
        link.addedBy = chats.me
        link.groupID = groupID
        return AddResult(link: link, duplicate: duplicate)
    }

    @Test func remembersTheMostRecentSendForThisAccount() throws {
        try withDefaults { defaults in
            #expect(ShareSheetChat.lastChatID(for: chats.me, defaults: defaults) == nil)
            ShareSheetChat.recordSend(try sendResult(in: 3), defaults: defaults)
            ShareSheetChat.recordSend(try sendResult(in: 2), defaults: defaults)

            let lastChatID = ShareSheetChat.lastChatID(for: chats.me, defaults: defaults)
            #expect(lastChatID == 2)
            #expect(chats.shareGroup(fromSuggestion: false, lastChatID: lastChatID)?.id == 2)
            #expect(ShareSheetChat.lastChatID(for: "user_SAM", defaults: defaults) == nil)
        }
    }

    @Test func unavailableChatFallsBackToDefaultThenFirst() {
        var state = chats
        state.groups.removeAll { $0.id == 2 }
        #expect(state.shareGroup(fromSuggestion: false, lastChatID: 2)?.id == 1)
        state.groups.removeAll(where: \.isDefault)
        #expect(state.shareGroup(fromSuggestion: false, lastChatID: 2)?.id == 3)
        state.groups = []
        #expect(state.shareGroup(fromSuggestion: false, lastChatID: 2) == nil)
    }

    @Test func aSuggestionDoesNotUseTheLastChat() {
        #expect(chats.shareGroup(fromSuggestion: true, conversationID: "links-group-3", lastChatID: 2)?.id == 3)
        #expect(chats.shareGroup(fromSuggestion: true, conversationID: "links-group-99", lastChatID: 2) == nil)
    }

    @Test func duplicateAndMissingDestinationDoNotReplaceLastChat() throws {
        try withDefaults { defaults in
            ShareSheetChat.recordSend(try sendResult(in: 2), defaults: defaults)
            ShareSheetChat.recordSend(try sendResult(in: 3, duplicate: true), defaults: defaults)
            ShareSheetChat.recordSend(try sendResult(in: nil), defaults: defaults)
            #expect(ShareSheetChat.lastChatID(for: chats.me, defaults: defaults) == 2)
        }
    }

    @Test func sessionCleanupForgetsTheLastChat() throws {
        try withDefaults { defaults in
            ShareSheetChat.recordSend(try sendResult(in: 2), defaults: defaults)
            ShareSheetChat.clear(defaults: defaults)
            #expect(ShareSheetChat.lastChatID(for: chats.me, defaults: defaults) == nil)
        }
    }
}
