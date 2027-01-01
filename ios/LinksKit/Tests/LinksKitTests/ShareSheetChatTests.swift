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

    private func sendResult(in groupID: Int?, duplicate: Bool = false, account: String = chats.me) throws -> AddResult {
        var link = try #require(chats.links.first)
        link.addedBy = account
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
            defaults.set([chats.me: 3], forKey: "links.lastShareSheetChat")
            ShareSheetChat.recordSend(try sendResult(in: 2), defaults: defaults)
            ShareSheetChat.clear(defaults: defaults)
            #expect(ShareSheetChat.lastChatID(for: chats.me, defaults: defaults) == nil)
            #expect(ShareSheetChat.recentChatIDs(for: chats.me, defaults: defaults).isEmpty)
        }
    }

    @Test func recentsMigrateAndMoveSuccessfulSendsToTheFront() throws {
        try withDefaults { defaults in
            #expect(ShareSheetChat.recentChatIDs(for: chats.me, defaults: defaults).isEmpty)
            defaults.set([chats.me: 3], forKey: "links.lastShareSheetChat")
            #expect(ShareSheetChat.recentChatIDs(for: chats.me, defaults: defaults) == [3])
            ShareSheetChat.recordSend(try sendResult(in: 2), defaults: defaults)
            #expect(ShareSheetChat.recentChatIDs(for: chats.me, defaults: defaults) == [2, 3])
            ShareSheetChat.recordSend(try sendResult(in: 3), defaults: defaults)
            ShareSheetChat.recordSend(try sendResult(in: 4, duplicate: true), defaults: defaults)
            ShareSheetChat.recordSend(try sendResult(in: nil), defaults: defaults)
            ShareSheetChat.recordSend(try sendResult(in: 1, account: "user_SAM"), defaults: defaults)
            #expect(ShareSheetChat.recentChatIDs(for: chats.me, defaults: defaults) == [3, 2])
            #expect(ShareSheetChat.recentChatIDs(for: "user_SAM", defaults: defaults) == [1])
        }
    }

    @Test func capsRecentsAtTenChats() throws {
        try withDefaults { defaults in
            for id in 1...12 {
                ShareSheetChat.recordSend(try sendResult(in: id), defaults: defaults)
            }
            #expect(ShareSheetChat.recentChatIDs(for: chats.me, defaults: defaults) == Array((3...12).reversed()))
        }
    }

    @Test func suggestedChatLeadsRecentsAndSearchResultsWhenAvailable() {
        let recents = [99, 2, 3, 2]
        #expect(chats.shareSheetChats(matching: " ", recentChatIDs: recents, suggestedChatID: 3).map(\.id) == [3, 2, 1])
        #expect(chats.shareSheetChats(matching: "", recentChatIDs: [99], suggestedChatID: 98).map(\.id) == [1, 2, 3])
        #expect(chats.shareSheetChats(matching: " sam ", recentChatIDs: recents, suggestedChatID: nil).map(\.id) == [2, 1])
        #expect(chats.shareSheetChats(matching: "FILM", recentChatIDs: [], suggestedChatID: 3).map(\.id) == [2])
        #expect(chats.shareSheetChats(matching: "not a chat", recentChatIDs: recents, suggestedChatID: 3).isEmpty)
    }

    @Test func groupSubtitleShowsMembersAndCountsTheOverflow() throws {
        var state = chats
        let names = ["Helen", "Carley", "Jo", "Daniel", "Nathan"]
        let users = names.map { LinkUser(id: "test_\($0)", name: $0) }
        state.users.append(contentsOf: users)
        let members = [state.me, "user_GONE"] + users.map(\.id)
        let group = LinkGroup(id: 4, members: members)
        #expect(state.shareSheetSubtitle(for: try #require(state.group(2))) == "Sam Lee")
        #expect(state.shareSheetSubtitle(for: group) == "Helen, Carley, Jo, Daniel + 1 more")
        #expect(state.shareSheetSubtitle(for: LinkGroup(id: 5, isDirect: true, members: members)) == nil)
        #expect(state.shareSheetSubtitle(for: LinkGroup(id: 6, members: [state.me])) == nil)
    }
}
