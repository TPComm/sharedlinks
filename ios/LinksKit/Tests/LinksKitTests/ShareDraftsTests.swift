import Foundation
import Testing
@testable import LinksKit

struct ShareDraftsTests {
    private let text = "Look at this https://youtu.be/abc"
    private let note = "Watch the ending"
    private var drafts: ShareDraftStore { ShareDraftStore(accountID: "sam", token: "session") }

    @Test(arguments: [200, 201])
    func failedSendCanBeRetriedFromStorage(status: Int) async throws {
        try await withTempCache { _ in
            let offline = StubServer(always: .fail(.notConnectedToInternet))
            try await failSend(using: offline.client())
            try await failSend(using: offline.client())
            let saved = drafts.load()
            #expect(saved.count == 1)
            let draft = try #require(saved.first)
            #expect(draft.url.absoluteString == "https://youtu.be/abc")
            #expect(draft.note == note)
            #expect(draft.groupID == 42)

            let duplicate = status == 200
            let online = StubServer(always: .json(#"{"link": \#(Fixture.link(id: 9)), "duplicate": \#(duplicate)}"#, status: status))
            let result = try await ShareDraftStore(accountID: "sam", token: "new-session")
                .send(draft.text, note: draft.note, groupID: draft.groupID, using: online.client())
            #expect(result.duplicate == duplicate)
            #expect(online.requests.only?.canonicalJSON == offline.requests.first?.canonicalJSON)
            #expect(drafts.load().isEmpty)
        }
    }

    @Test(arguments: ["https://example.com/article watch this", "https://example.com/article."])
    func draftDisplaysTheLinkFromSharedText(sharedText: String) async throws {
        try await withTempCache { _ in
            let offline = StubServer(always: .fail(.notConnectedToInternet))
            do {
                _ = try await drafts.send(sharedText, note: note, groupID: 42, using: offline.client())
                Issue.record("Expected the send to fail")
            } catch let failure as ShareSendFailure {
                #expect(failure.savedDraft)
            }
            let draft = try #require(drafts.load().first)
            #expect(draft.url.absoluteString == "https://example.com/article")
            #expect(draft.text == sharedText)
        }
    }

    @Test func failedSharesAreAccountScopedAndIndividuallyDeletable() async throws {
        try await withTempCache { _ in
            let offline = StubServer(always: .fail(.notConnectedToInternet))
            try await failSend(using: offline.client())
            try await failSend(groupID: 85, using: offline.client())
            #expect(ShareDraftStore(accountID: "different", token: "other-session").load().isEmpty)
            let first = try #require(drafts.load().first { $0.groupID == 42 })
            try drafts.remove(first)
            #expect(drafts.load().map(\.groupID) == [85])
        }
    }

    @Test(arguments: [false, true])
    func retryWithChosenChatReplacesTheUnaddressedDraft(succeeds: Bool) async throws {
        try await withTempCache { _ in
            let offline = StubServer(always: .fail(.notConnectedToInternet))
            try await failSend(groupID: nil, using: offline.client())
            let draft = try #require(drafts.load().first)
            let server = succeeds
                ? StubServer(always: .json(#"{"link": \#(Fixture.link(id: 9)), "duplicate": false}"#, status: 201))
                : offline
            do {
                _ = try await drafts.send(draft.text, note: draft.note, groupID: 42, replacing: draft, using: server.client())
                #expect(succeeds)
            } catch let failure as ShareSendFailure {
                #expect(!succeeds)
                #expect(failure.savedDraft)
            }
            #expect(drafts.load().map(\.groupID) == (succeeds ? [] : [42]))
        }
    }

    @Test func editedRetriesReplaceTheDraftReturnedByTheFailedSend() async throws {
        try await withTempCache { _ in
            let offline = StubServer(always: .fail(.notConnectedToInternet))
            var previous: ShareDraft?
            for editedNote in [note, "Edited while offline"] {
                do {
                    _ = try await drafts.send(text, note: editedNote, groupID: 42, replacing: previous, using: offline.client())
                    Issue.record("Expected the send to fail")
                } catch let failure as ShareSendFailure {
                    let draft = try #require(failure.draft)
                    #expect(draft.note == editedNote)
                    #expect(drafts.load().map(\.id) == [draft.id])
                    previous = draft
                }
            }

            let online = StubServer(always: .json(#"{"link": \#(Fixture.link(id: 9)), "duplicate": false}"#, status: 201))
            _ = try await drafts.send(text, note: "Edited before sending", groupID: 42, replacing: previous, using: online.client())
            #expect(drafts.load().isEmpty)
        }
    }

    @Test func draftSavedBeforeFirstSyncIsVisibleOnlyToItsSession() async throws {
        try await withTempCache { _ in
            let signedOut = StubServer(always: .json("{}", status: 401))
            let beforeSync = ShareDraftStore(accountID: nil, token: "session")
            do {
                _ = try await beforeSync.send(text, note: note, groupID: nil, using: signedOut.client())
                Issue.record("Expected a signed-out failure")
            } catch let failure as ShareSendFailure {
                #expect(failure.isSignedOut)
                #expect(failure.savedDraft)
            }
            #expect(drafts.load().count == 1)
            #expect(ShareDraftStore(accountID: nil, token: "another-session").load().isEmpty)
            try drafts.clear()
            #expect(beforeSync.load().isEmpty)
        }
    }

    @Test func cancelledSendDoesNotMakeADraft() async throws {
        try await withTempCache { _ in
            let cancelled = StubServer(always: .fail(.cancelled))
            do {
                _ = try await drafts.send(text, note: note, groupID: 42, using: cancelled.client())
                Issue.record("Expected cancellation")
            } catch let error as URLError {
                #expect(error.code == .cancelled)
            }
            #expect(drafts.load().isEmpty)
        }
    }

    private func failSend(groupID: Int? = 42, using client: APIClient) async throws {
        do {
            _ = try await drafts.send(text, note: note, groupID: groupID, using: client)
            Issue.record("Expected the send to fail")
        } catch let failure as ShareSendFailure {
            #expect(failure.savedDraft)
            #expect((failure.cause as? APIError) == .offline)
        }
    }
}
