import CryptoKit
import Foundation

public struct ShareDraft: Codable, Sendable, Identifiable, Equatable {
    public let text: String
    public let url: URL
    public let note: String
    public let groupID: Int?
    public let savedAt: Date

    public var id: String { Self.id(for: text, note: note, groupID: groupID) }

    fileprivate static func id(for text: String, note: String, groupID: Int?) -> String {
        digest("\(groupID.map(String.init) ?? ""):\(text.utf8.count):\(text)\(note)")
    }
}

public struct ShareSendFailure: LocalizedError {
    public let cause: any Error
    public let draft: ShareDraft?

    public var savedDraft: Bool { draft != nil }
    public var errorDescription: String? { cause.localizedDescription }
    public var isSignedOut: Bool { (cause as? APIError) == .signedOut }
}

public struct ShareDraftStore: Sendable {
    private let owners: [String]

    public init(accountID: String?, token: String?) {
        // Most sessions know the account before sending. A token-scoped fallback also
        // works before the first sync, without showing that draft to another account.
        owners = [
            accountID.flatMap { $0.isEmpty ? nil : "account-\(digest($0))" },
            token.map { "session-\(digest($0))" },
        ].compactMap { $0 }
    }

    private var directories: [URL] {
        let root = CacheLocation.root.appending(path: "share-drafts", directoryHint: .isDirectory)
        return owners.map { root.appending(path: $0, directoryHint: .isDirectory) }
    }

    public func load() -> [ShareDraft] {
        let drafts = directories.flatMap { directory in
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            return files.compactMap { file -> ShareDraft? in
                guard let data = try? Data(contentsOf: file) else { return nil }
                return try? APIClient.decoder.decode(ShareDraft.self, from: data)
            }
        }
        var seen = Set<String>()
        return drafts.sorted { $0.savedAt > $1.savedAt }.filter { seen.insert($0.id).inserted }
    }

    public func send(_ text: String, note: String, groupID: Int?, replacing previous: ShareDraft? = nil,
                     using client: APIClient) async throws -> AddResult {
        let id = ShareDraft.id(for: text, note: note, groupID: groupID)
        do {
            let result = try await client.add(text, note: note, groupID: groupID)
            try? remove(id: id)
            if let previous, previous.id != id { try? remove(previous) }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            let url = LinkText.webURL(fromSharedText: text)
            let saved: ShareDraft? = url.flatMap {
                try? save(ShareDraft(text: text, url: $0, note: note, groupID: groupID, savedAt: .now))
            }
            if saved != nil, let previous, previous.id != id { try? remove(previous) }
            throw ShareSendFailure(cause: error, draft: saved)
        }
    }

    // One atomically written file per payload, so simultaneous shares don't overwrite
    // one another's list and an unchanged retry doesn't create another draft.
    private func save(_ draft: ShareDraft) throws -> ShareDraft? {
        guard let directory = directories.first else { return nil }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try APIClient.encoder.encode(draft)
        try data.write(to: file(draft.id, in: directory), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return draft
    }

    public func remove(_ draft: ShareDraft) throws {
        try remove(id: draft.id)
    }

    private func remove(id: String) throws {
        for directory in directories {
            try removeIfPresent(file(id, in: directory))
        }
    }

    public func clear() throws {
        for directory in directories {
            try removeIfPresent(directory)
        }
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    private func file(_ id: String, in directory: URL) -> URL {
        directory.appending(path: "\(id).json")
    }
}

private func digest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}
