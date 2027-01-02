import Foundation
import Testing
@testable import LinksKit

@Suite("Comments")
struct CommentsTests {
    static let comment = #"{"id":42,"link_id":7,"person":"friend","body":"Watch that ending!","created_at":1794525800.25,"edited_at":null}"#

    @Test func validatesTheSameUnicodeCodePointLimitAsTheServer() {
        #expect(!LinkComment.isValidBody(" \n\t "))
        #expect(LinkComment.isValidBody(" \n\t ", hasPhoto: true))
        #expect(!LinkComment.isValidBody(String(repeating: "🙂", count: 1_001), hasPhoto: true))
        #expect(LinkComment.isValidBody(" \nHello\n "))
        #expect(LinkComment.isValidBody(String(repeating: "🙂", count: 1_000)))
        #expect(!LinkComment.isValidBody(String(repeating: "🙂", count: 1_001)))
        #expect(!LinkComment.isValidBody(String(repeating: "e\u{301}", count: 501)))
    }

    @Test func decodesCommentsAndEdits() throws {
        let comment = try Fixture.decode(LinkComment.self, Self.comment)
        #expect(comment.id == 42 && comment.linkID == 7 && comment.person == "friend")
        #expect(comment.body == "Watch that ending!")
        #expect(comment.createdAt == Date(timeIntervalSince1970: 1794525800.25))
        #expect(comment.editedAt == nil)
        #expect(!comment.hasPhoto)
        #expect(comment.mentions.isEmpty)
        let edited = try Fixture.decode(LinkComment.self, Self.comment.replacingOccurrences(of: "null", with: "1794525900"))
        #expect(edited.editedAt == Date(timeIntervalSince1970: 1794525900))
        #expect(try APIClient.decoder.decode(LinkComment.self, from: APIClient.encoder.encode(edited)) == edited)
    }

    @Test func decodesCommentMentionIDs() throws {
        let withMentions = String(Self.comment.dropLast()) + #","mentions":["friend","another"]}"#
        let comment = try Fixture.decode(LinkComment.self, withMentions)
        #expect(comment.mentions == ["friend", "another"])
        #expect(try APIClient.decoder.decode(LinkComment.self, from: APIClient.encoder.encode(comment)) == comment)
    }

    @Test func findsActiveQueriesAndInsertsNames() {
        let user = LinkUser(id: "friend", name: "Sam Jones")
        #expect(CommentMentions.query(in: "@") == "")
        #expect(CommentMentions.query(in: "Hi\n@sAm jo") == "sAm jo")
        #expect(CommentMentions.inserting(user, into: "Hi\n@sAm jo") == "Hi\n@Sam Jones ")
        for draft in ["", "mail@sam", "Hi @Sam ", "Hi @@sam"] {
            #expect(CommentMentions.query(in: draft) == nil)
            #expect(CommentMentions.inserting(user, into: draft) == draft)
        }
    }

    @Test func suggestsEligibleMembersWithPrefixesFirst() {
        let members = [
            LinkUser(id: "substring", name: "Little Sam"), LinkUser(id: "prefix", name: "Sam Jones"),
            LinkUser(id: "me", name: "Sam Adams"), LinkUser(id: "blocked", name: "Sam Smith"),
        ]
        let eligible = CommentMentions.eligibleMembers(members, me: "me", blocked: ["blocked"])
        #expect(CommentMentions.suggestions(for: "sAM", among: eligible).map(\.id) == ["prefix", "substring"])
        #expect(CommentMentions.suggestions(for: "", among: eligible) == eligible)
        #expect(CommentMentions.suggestions(for: "missing", among: eligible).isEmpty)
    }

    @Test func extractsAndHighlightsWholeNamesAtBoundaries() {
        let members = [
            LinkUser(id: "short", name: "Sam"), LinkUser(id: "long", name: "Sam Jones"),
            LinkUser(id: "punctuation", name: "J. Álvarez"),
        ]
        let body = "🙂 (@sAm Jones), @J. álvarez! @Sam Jones. mail@Sam @Samwise"
        #expect(CommentMentions.mentionedIDs(in: body, members: members) == ["long", "punctuation"])
        #expect(CommentMentions.ranges(in: body, members: members, mentioned: ["long"]).map { String(body[$0]) } == ["@sAm Jones", "@Sam Jones"])
        #expect(CommentMentions.ranges(in: body, members: members, mentioned: []).map { String(body[$0]) } == ["@sAm Jones", "@J. álvarez", "@Sam Jones"])
        #expect(CommentMentions.mentionedIDs(in: body, members: []).isEmpty)
        #expect(CommentMentions.mentionedIDs(in: "@Samwise mail@Sam", members: members).isEmpty)
    }

    @Test func ignoresMentionsInURLPathsButMatchesAnOpeningQuote() {
        let members = [LinkUser(id: "alice", name: "Alice")]
        let url = "https://www.tiktok.com/@alice/video/123"
        #expect(CommentMentions.mentionedIDs(in: url, members: members).isEmpty)
        #expect(CommentMentions.ranges(in: url, members: members, mentioned: []).isEmpty)
        #expect(CommentMentions.mentionedIDs(in: "Hey \"@Alice\"", members: members) == ["alice"])
    }

    @Test func duplicateNamesRequireSelection() {
        let members = [LinkUser(id: "one", name: "Sam"), LinkUser(id: "two", name: "Sam")]
        #expect(CommentMentions.mentionedIDs(in: "@Sam", members: members).isEmpty)
        #expect(CommentMentions.mentionedIDs(in: "@Sam", members: members, selected: ["two"]) == ["two"])
        #expect(CommentMentions.mentionedIDs(in: "No name", members: members, selected: ["two"]).isEmpty)
    }

    @Test func decodesActivityAndKeepsOldCachesCompatible() throws {
        let old = try Fixture.decode(SharedLink.self, Fixture.link())
        #expect(old.commentCount == 0 && old.lastComment == nil)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(Fixture.link().utf8)) as? [String: Any])
        json["comment_count"] = 2
        json["last_comment"] = ["person": "friend", "snippet": "Ending!", "at": 1794525800] as [String: Any]
        let link = try APIClient.decoder.decode(SharedLink.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(link.commentCount == 2 && link.lastComment?.snippet == "Ending!")
        #expect(try APIClient.decoder.decode(SharedLink.self, from: APIClient.encoder.encode(link)) == link)
    }

    @Test func unreadPositionsAreMonotonicAndAccountAndServerScoped() throws {
        let server = URL(string: "https://links.test")!
        let otherServer = URL(string: "https://other.test")!
        var link = try Fixture.decode(SharedLink.self, Fixture.link())
        link.commentCount = 1
        let at = Date(timeIntervalSince1970: 1_794_525_800)
        link.lastComment = CommentActivity(person: "friend", snippet: "Hello", at: at)
        var reads = CommentReadState()
        #expect(reads.hasUnread(link, person: "me", server: server))
        #expect(!reads.hasUnread(link, person: "friend", server: server))
        reads.markRead(link.id, through: at, person: "me", server: server)
        reads.markRead(link.id, through: at.addingTimeInterval(-10), person: "me", server: server)
        #expect(!reads.hasUnread(link, person: "me", server: server))
        #expect(reads.hasUnread(link, person: "other", server: server))
        #expect(reads.hasUnread(link, person: "me", server: otherServer))
        link.lastComment = CommentActivity(person: "friend", snippet: "New", at: at.addingTimeInterval(1))
        #expect(reads.hasUnread(link, person: "me", server: server))
        link.commentCount = 0
        #expect(!reads.hasUnread(link, person: "me", server: server))
    }

    @Test func readPositionsSurviveRelaunchAndCorruptStorage() throws {
        let suite = "comments-test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = URL(string: "https://links.test")!
        var link = try Fixture.decode(SharedLink.self, Fixture.link())
        link.commentCount = 1
        link.lastComment = CommentActivity(person: "friend", snippet: "Hello", at: .now)
        var reads = CommentReadState.load(defaults: defaults)
        #expect(reads.hasUnread(link, person: "me", server: server))
        reads.markRead(link.id, through: .distantFuture, person: "me", server: server)
        reads.save(defaults: defaults)
        #expect(!CommentReadState.load(defaults: defaults).hasUnread(link, person: "me", server: server))
        defaults.set(Data("broken".utf8), forKey: "commentReadState")
        #expect(CommentReadState.load(defaults: defaults).hasUnread(link, person: "me", server: server))
    }

    @Test func sendsCommentCRUDRequests() async throws {
        let server = StubServer { request in
            if request.method == "DELETE" { return .json(#"{"ok":true}"#) }
            if request.method == "GET" { return .json(#"{"comments":[\#(Self.comment)]}"#) }
            return .json(#"{"comment":\#(Self.comment)}"#)
        }
        let client = server.client()
        #expect(try await client.comments(7).map(\.id) == [42])
        #expect(try await client.addComment(7, body: "First!").id == 42)
        #expect(try await client.editComment(42, body: "Edited").linkID == 7)
        try await client.deleteComment(42)
        #expect(server.requests.map(\.method) == ["GET", "POST", "PATCH", "DELETE"])
        #expect(server.requests.map { $0.url.path() } == ["/api/links/7/comments", "/api/links/7/comments", "/api/comments/42", "/api/comments/42"])
        #expect(server.requests[1].canonicalJSON == #"{"body":"First!"}"#)
        #expect(server.requests[2].canonicalJSON == #"{"body":"Edited"}"#)
        #expect(server.requests.allSatisfy { $0.header("Authorization") == "Bearer tok_123" })
    }

    @Test func commentErrorsAreNotTreatedAsEmptyThreads() async throws {
        let server = StubServer(always: .json(#"{"error":"No access"}"#, status: 403))
        await #expect(throws: APIError.server("No access")) { try await server.client().comments(7) }
    }

    @Test func sendsMentionIDsInTextAndPhotoComments() async throws {
        let server = StubServer(always: .json(#"{"comment":\#(Self.comment)}"#))
        let client = server.client()
        _ = try await client.addComment(7, body: "@Friend", mentions: ["friend"])
        _ = try await client.editComment(42, body: "@Friend", mentions: ["friend"])
        _ = try await client.addComment(7, body: "@Friend", photo: Data([0xff]), mentions: ["friend"])
        #expect(server.requests[0].canonicalJSON == #"{"body":"@Friend","mentions":["friend"]}"#)
        #expect(server.requests[1].canonicalJSON == #"{"body":"@Friend","mentions":["friend"]}"#)
        let multipart = try #require(server.requests[2].body)
        #expect(multipart.range(of: Data("name=\"mentions\"\r\n\r\n[\"friend\"]\r\n".utf8)) != nil)
    }

    @Test func uploadsAndDownloadsCommentPhotosWithAuthentication() async throws {
        let bytes = Data([0xff, 0xd8, 0xff, 0xd9])
        let comment = String(Self.comment.dropLast()) + #","has_photo":true}"#
        let server = StubServer { request in
            if request.method == "GET" { return .http(status: 200, body: bytes, contentType: "image/jpeg") }
            return .json(#"{"comment":\#(comment)}"#, status: 201)
        }
        let client = server.client()
        #expect(try await client.addComment(7, body: "Caption 🙂", photo: bytes).hasPhoto)
        #expect(try await client.commentPhoto(42) == bytes)
        let requests = server.requests
        #expect(requests.map(\.method) == ["POST", "GET"])
        #expect(requests.map { $0.url.path() } == ["/api/links/7/comments", "/api/comments/42/photo"])
        #expect(requests.allSatisfy { $0.header("Authorization") == "Bearer tok_123" })
        let contentType = try #require(requests.first?.header("Content-Type"))
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = try #require(contentType.split(separator: "=").last)
        let content = try #require(requests.first?.body)
        #expect(content.starts(with: Data("--\(boundary)\r\n".utf8)))
        #expect(content.range(of: Data("name=\"body\"\r\n\r\nCaption 🙂\r\n".utf8)) != nil)
        #expect(content.range(of: Data("name=\"photo\"; filename=\"comment.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)) != nil)
        #expect(content.range(of: bytes + Data("\r\n--\(boundary)--\r\n".utf8)) != nil)
    }

    @Test func aPrivatePhotoFailureIsNotReturnedAsImageData() async throws {
        let server = StubServer(always: .json(#"{"error":"That comment was deleted."}"#, status: 404))
        await #expect(throws: APIError.server("That comment was deleted.")) { try await server.client().commentPhoto(42) }
    }

    @Test func reportsOnlyTheSelectedComment() async throws {
        let server = StubServer(always: .json(#"{"ok":true}"#, status: 201))
        try await server.client().report(comment: 42, reason: .harassment)
        let request = try #require(server.requests.only)
        #expect(request.method == "POST" && request.url.path() == "/api/reports")
        #expect(request.canonicalJSON == #"{"comment_id":42,"reason":"harassment"}"#)
    }
}
