import Foundation
import XCTest

/// The server the app under test talks to, called directly to set up and check state.
/// `ios/scripts/ui-tests.sh` starts it with an empty database and passes its URL and session
/// tokens to the test runner (the Simulator shares the Mac's localhost).
/// Synchronous, like XCUITest itself, so tests read top to bottom.
struct LinksServer: Sendable {
    let url: URL
    /// Sessions for two people: "Me" (the app signs in as this) and "Friend".
    let me: String
    let friend: String
    /// Another session of "Me", for the test that signs out (which ends the session).
    let spare: String
    /// A third person, for the test that deletes their account.
    let deletable: String

    static func fromEnvironment() throws -> LinksServer {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["LINKS_SERVER_URL"], let url = URL(string: raw),
              let me = env["LINKS_DEV_TOKEN"], let friend = env["LINKS_FRIEND_TOKEN"],
              let spare = env["LINKS_SPARE_TOKEN"], let deletable = env["LINKS_DELETABLE_TOKEN"],
              ![me, friend, spare, deletable].contains("") else {
            throw XCTSkip("Run ios/scripts/ui-tests.sh, which starts a server for these tests.")
        }
        return LinksServer(url: url, me: me, friend: friend, spare: spare, deletable: deletable)
    }

    struct Link: Decodable, Sendable {
        let id: Int
        let url: String
        let note: String
        let addedBy: String
        let addedAt: Double
        let groupID: Int
        let seen: [String: Double]
        let reactions: [String: String]
        let commentCount: Int?
        let lastComment: CommentActivity?
        let token: String?

        struct CommentActivity: Decodable, Equatable {
            let person: String
            let snippet: String
            let at: Double
        }

        enum CodingKeys: String, CodingKey {
            case id, url, note, seen, reactions, token
            case addedBy = "added_by"
            case addedAt = "added_at"
            case groupID = "group_id"
            case commentCount = "comment_count"
            case lastComment = "last_comment"
        }
    }

    struct Group: Decodable, Sendable {
        let id: Int
        let name: String
        let icon: String?
        let isDefault: Bool
        let isDirect: Bool?
        let members: [String]
        let muted: Bool?
        let mutedUntil: Double?

        enum CodingKeys: String, CodingKey {
            case id, name, icon, members
            case isDefault = "default"
            case isDirect = "direct"
            case muted
            case mutedUntil = "muted_until"
        }
    }

    struct State: Decodable, Sendable {
        /// The id of whoever's token asked.
        let me: String
        let groups: [Group]
        let links: [Link]
        let blocked: [String]

        func link(_ id: Int) -> Link? { links.first { $0.id == id } }
        func group(_ id: Int) -> Group? { groups.first { $0.id == id } }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    // MARK: API

    struct Comment: Decodable {
        let id: Int
        let person: String
        let body: String
        let editedAt: Double?
        let hasPhoto: Bool?
        let mentions: [String]?

        enum CodingKeys: String, CodingKey {
            case id, person, body, mentions
            case editedAt = "edited_at"
            case hasPhoto = "has_photo"
        }
    }

    func comments(_ linkID: Int, as token: String) throws -> [Comment] {
        struct Envelope: Decodable { let comments: [Comment] }
        return try JSONDecoder().decode(Envelope.self, from: send("GET", "api/links/\(linkID)/comments", as: token)).comments
    }

    @discardableResult
    func addComment(_ linkID: Int, body: String, as token: String) throws -> Comment {
        struct Envelope: Decodable { let comment: Comment }
        return try JSONDecoder().decode(Envelope.self, from: send("POST", "api/links/\(linkID)/comments", json: ["body": body], as: token)).comment
    }

    func editComment(_ id: Int, body: String, as token: String) throws {
        _ = try send("PATCH", "api/comments/\(id)", json: ["body": body], as: token)
    }

    func addCommentPhoto(_ linkID: Int, as token: String) throws -> Comment {
        let boundary = UUID().uuidString
        let path = "api/links/\(linkID)/comments"
        var upload = request("POST", path, json: nil, as: token)
        upload.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"comment.png\"\r\nContent-Type: image/png\r\n\r\n".utf8)
        body.append(Self.photo)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        upload.httpBody = body
        let (data, status) = try load(upload)
        guard status == 201 else { throw Failure(description: "POST /\(path): \(status) \(String(decoding: data, as: UTF8.self))") }
        struct Envelope: Decodable { let comment: Comment }
        return try JSONDecoder().decode(Envelope.self, from: data).comment
    }

    /// `groupID` nil sends it to the default chat, as the app did before chats.
    func add(_ text: String, note: String = "", to groupID: Int? = nil, as token: String) throws -> Link {
        struct Added: Decodable { let link: Link }
        var json: [String: Any] = ["url": text, "note": note]
        if let groupID { json["group_id"] = groupID }
        let data = try send("POST", "api/links", json: json, as: token)
        return try JSONDecoder().decode(Added.self, from: data).link
    }

    /// A chat with whoever's token asks, plus `members` (user ids).
    func startChat(name: String = "", members: [String] = [], as token: String) throws -> Group {
        struct Started: Decodable { let group: Group }
        let data = try send("POST", "api/groups", json: ["name": name, "members": members], as: token)
        return try JSONDecoder().decode(Started.self, from: data).group
    }

    /// An invite into `groupID` (nil: a chat with just whoever's token asks); returns the link's token.
    func invite(to groupID: Int? = nil, as token: String) throws -> String {
        struct Made: Decodable { struct Invite: Decodable { let url: String }; let invite: Invite }
        var json: [String: Any] = [:]
        if let groupID { json["group_id"] = groupID }
        let data = try send("POST", "api/invites", json: json, as: token)
        let url = try JSONDecoder().decode(Made.self, from: data).invite.url
        return String(url.split(separator: "/").last ?? "")
    }

    func leaveChat(_ id: Int, as token: String) throws {
        _ = try send("DELETE", "api/groups/\(id)", as: token)
    }

    func acceptInvite(_ invite: String, as token: String) throws {
        _ = try send("POST", "api/invites/accept", json: ["token": invite], as: token)
    }

    func chatInvite(to groupID: Int, as token: String) throws -> String {
        struct Made: Decodable { struct Link: Decodable { let url: String }; let link: Link }
        let data = try send("POST", "api/groups/\(groupID)/link", json: [:], as: token)
        let url = try JSONDecoder().decode(Made.self, from: data).link.url
        return String(url.split(separator: "/").last ?? "")
    }

    func setSeen(_ id: Int, _ seen: Bool, as token: String) throws {
        _ = try send("POST", "api/links/\(id)/seen", json: ["seen": seen], as: token)
    }

    func setFavorite(_ id: Int, as token: String) throws {
        _ = try send("PUT", "api/links/\(id)/favorite", as: token)
    }

    func react(_ id: Int, emoji: String, as token: String) throws {
        _ = try send("POST", "api/links/\(id)/react", json: ["emoji": emoji], as: token)
    }

    func delete(_ id: Int, as token: String) throws {
        _ = try send("DELETE", "api/links/\(id)", as: token)
    }

    func unblock(_ id: String, as token: String) throws {
        _ = try send("DELETE", "api/blocks/\(id)", as: token)
    }

    func rename(to name: String, as token: String) throws {
        _ = try send("PATCH", "api/me", json: ["name": name], as: token)
    }

    struct Notifications: Decodable, Equatable, Sendable {
        let watched: Bool
        let reactions: Bool
        var catchup: CatchUp? = nil
    }

    struct CatchUp: Decodable, Equatable, Sendable {
        let time: String
        let timeZone: String
    }

    func disableCatchUp(as token: String) throws {
        _ = try send("PATCH", "api/me", json: ["notifications": ["catchup": NSNull()]], as: token)
    }

    /// The push settings in GET /api/me; nil from a server without them.
    func notifications(as token: String) throws -> Notifications? {
        struct Me: Decodable { let notifications: Notifications? }
        return try JSONDecoder().decode(Me.self, from: try send("GET", "api/me", as: token)).notifications
    }

    func setNotifications(watched: Bool, reactions: Bool, as token: String) throws {
        _ = try send("PATCH", "api/me", json: ["notifications": ["watched": watched, "reactions": reactions]], as: token)
    }

    /// A 1x1 PNG as whoever's token asks's profile photo.
    private static let photo = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    func setPhoto(as token: String) throws {
        var upload = request("PUT", "api/me/photo", json: nil, as: token)
        upload.setValue("image/png", forHTTPHeaderField: "Content-Type")
        upload.httpBody = Self.photo
        let (data, status) = try load(upload)
        guard status == 200 else { throw Failure(description: "PUT /api/me/photo: \(status) \(String(decoding: data, as: UTF8.self))") }
    }

    func removePhoto(as token: String) throws {
        _ = try send("DELETE", "api/me/photo", as: token)
    }

    /// The avatar URL in GET /api/me; nil for initials.
    func avatar(as token: String) throws -> String? {
        struct Me: Decodable {
            struct User: Decodable { let avatar: String? }
            let user: User
        }
        return try JSONDecoder().decode(Me.self, from: try send("GET", "api/me", as: token)).user.avatar
    }

    /// An invite from whoever's token asks, for `email`; returns its id.
    func invite(email: String, as token: String) throws -> Int {
        struct Made: Decodable {
            struct Invite: Decodable { let id: Int }
            let invite: Invite
        }
        let data = try send("POST", "api/invites", json: ["email": email], as: token)
        return try JSONDecoder().decode(Made.self, from: data).invite.id
    }

    func cancelInvite(_ id: Int, as token: String) throws {
        _ = try send("DELETE", "api/invites/\(id)", as: token)
    }

    func sendFriendRequest(email: String, as token: String) throws -> Int {
        struct Made: Decodable {
            struct Request: Decodable { let id: Int }
            let request: Request
        }
        let data = try send("POST", "api/friend-requests", json: ["email": email], as: token)
        return try JSONDecoder().decode(Made.self, from: data).request.id
    }

    func cancelFriendRequest(_ id: Int, as token: String) throws {
        _ = try send("DELETE", "api/friend-requests/\(id)", as: token)
    }

    struct PendingInvite: Decodable {
        let id: Int
        let groupID: Int?

        enum CodingKeys: String, CodingKey {
            case id
            case groupID = "group_id"
        }
    }

    func pendingInvites(as token: String) throws -> [PendingInvite] {
        struct Pending: Decodable { let invites: [PendingInvite] }
        return try JSONDecoder().decode(Pending.self, from: send("GET", "api/invites", as: token)).invites
    }

    func state(as token: String) throws -> State {
        try JSONDecoder().decode(State.self, from: try send("GET", "api/state", as: token))
    }

    /// Just the status code, for checking that a request is refused.
    func status(_ method: String, _ path: String, as token: String) throws -> Int {
        try load(request(method, path, json: nil, as: token)).status
    }

    /// Polls until `check` returns a value: the app sends its requests in the background, so the
    /// server catches up a moment after the screen does.
    @discardableResult
    func eventually<T>(timeout: TimeInterval = 10, _ what: String, _ check: () throws -> T?) throws -> T {
        let deadline = Date.now.addingTimeInterval(timeout)
        while true {
            if let value = try check() { return value }
            guard Date.now < deadline else { throw Failure(description: "Timed out waiting for the server: \(what)") }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    // MARK: Plumbing

    private func request(_ method: String, _ path: String, json: [String: Any]?, as token: String) -> URLRequest {
        var request = URLRequest(url: url.appending(path: path))
        request.httpMethod = method
        // A busy CI runner can stall a request to the local server for well over 10s.
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        return request
    }

    private func send(_ method: String, _ path: String, json: [String: Any]? = nil, as token: String) throws -> Data {
        let (data, status) = try load(request(method, path, json: json, as: token))
        guard (200..<300).contains(status) else {
            throw Failure(description: "\(method) /\(path): \(status) \(String(decoding: data, as: UTF8.self))")
        }
        return data
    }

    private final class Response: @unchecked Sendable {
        var result: Result<(data: Data, status: Int), Error> = .failure(Failure(description: "no response"))
    }

    private func load(_ request: URLRequest) throws -> (data: Data, status: Int) {
        // Bun drops a keep-alive connection after 10s idle; a request sent on it just then fails with
        // "The network connection was lost" before the server sees it, so it goes once more.
        do {
            return try loadOnce(request)
        } catch let error as URLError where error.code == .networkConnectionLost {
            return try loadOnce(request)
        }
    }

    private func loadOnce(_ request: URLRequest) throws -> (data: Data, status: Int) {
        let response = Response()
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, urlResponse, error in
            if let error {
                response.result = .failure(error)
            } else {
                response.result = .success((data ?? Data(), (urlResponse as? HTTPURLResponse)?.statusCode ?? 0))
            }
            done.signal()
        }.resume()
        done.wait()
        return try response.result.get()
    }
}
