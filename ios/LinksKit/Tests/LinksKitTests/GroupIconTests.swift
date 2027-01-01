import Foundation
import Testing
@testable import LinksKit

@Suite("Group icons")
struct GroupIconTests {
    @Test func olderServersAndCachesHaveNoIconOrHistory() throws {
        let state = try Fixture.decode(InboxState.self, #"{"me":"me","users":[],"groups":[{"id":5}],"links":[]}"#)
        #expect(state.group(5)?.icon == nil)
        #expect(state.groupEvents.isEmpty)
    }

    @Test func iconAndHistoryRoundTripAndFollowLocalMembershipAndBlocks() throws {
        let state = try Fixture.decode(InboxState.self, #"""
        {"me":"me","users":[],"groups":[{"id":5,"icon":"🔥"},{"id":6,"icon":null}],"links":[],"group_events":[
          {"id":4,"group_id":5,"actor":"me","kind":"icon","value":"🔥","created_at":1800000004},
          {"id":3,"group_id":6,"actor":"friend","kind":"icon","value":null,"created_at":1800000003},
          {"id":2,"group_id":5,"actor":"friend","kind":"icon","value":"🎬","created_at":1800000002},
          {"id":1,"group_id":5,"actor":"me","kind":"future","created_at":1800000001},
          {"id":"invalid"}
        ]}
        """#)
        #expect(state.group(5)?.icon == "🔥")
        #expect(state.groupEvents.count == 4)
        #expect(state.iconChanges(in: 5).map(\.id) == [4, 2])
        #expect(state.iconChanges(in: 5).first?.createdAt == Date(timeIntervalSince1970: 1_800_000_004))
        let removal = try #require(state.iconChanges(in: 6).first)
        #expect(removal.value == nil)
        #expect(removal.actor == "friend")
        #expect(state.leaving(group: 5).groupEvents.map(\.id) == [3])
        #expect(state.blocking("friend").iconChanges(in: 5).map(\.id) == [4])
        let cached = try APIClient.decoder.decode(InboxState.self, from: APIClient.encoder.encode(state))
        #expect(cached == state)
    }

    @Test func sendsEmojiOrExplicitNullAndDecodesTheReturnedGroup() async throws {
        for (icon, json) in [(Optional("🔥"), #"{"icon":"🔥"}"#), (nil, #"{"icon":null}"#)] {
            let value = icon.map { "\"\($0)\"" } ?? "null"
            let server = StubServer(always: .json(#"{"group":{"id":5,"icon":\#(value)}}"#))
            let group = try await server.client().setGroupIcon(5, to: icon)
            #expect(group.icon == icon)
            #expect(server.requests.only?.method == "PATCH")
            #expect(server.requests.only?.url.path() == "/api/groups/5")
            #expect(server.requests.only?.canonicalJSON == json)
        }
    }

    @Test func invalidIconFailsRatherThanLookingSaved() async throws {
        let server = StubServer(always: .json(#"{"error":"Choose a single emoji."}"#, status: 400))
        await #expect(throws: APIError.self) {
            try await server.client().setGroupIcon(5, to: "not an emoji")
        }
    }
}
