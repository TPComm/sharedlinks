import Foundation
import Testing
@testable import LinksKit

@Suite("Queue presentation")
struct QueuePresentationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func link(_ id: Int, _ address: String = "https://example.com", platform: Platform = .web,
                      age: TimeInterval = 0, by sender: String = "friend", chat: Int = 1,
                      seen: Bool = false) -> SharedLink {
        SharedLink(id: id, groupID: chat, url: URL(string: address)!, platform: platform,
                   addedBy: sender, addedAt: now.addingTimeInterval(-age), seen: seen ? ["me": now] : [:])
    }

    @Test func sortsByShareTimeAndBreaksTiesByID() {
        let inbox = InboxState(me: "me", users: [], links: [link(1), link(4, age: 60), link(3)])
        #expect(QueuePresentation(inbox, in: nil, order: .newestFirst, source: nil).links.map(\.id) == [3, 1, 4])
        #expect(QueuePresentation(inbox, in: nil, order: .oldestFirst, source: nil).links.map(\.id) == [4, 1, 3])
    }

    @Test func offersOnlyCurrentQueueSourcesBeforeFiltering() {
        let inbox = InboxState(me: "me", users: [], links: [
            link(1, "https://www.youtube.com/watch?v=video", platform: .youtube),
            link(2, "https://youtu.be/other", platform: .youtube),
            link(3, "https://www.EXAMPLE.com/page"),
            link(4, "https://example.com/other"),
            link(5, "https://www.tiktok.com", platform: .tiktok, chat: 2),
            link(6, "https://www.instagram.com", platform: .instagram, seen: true),
            link(7, "https://www.reddit.com", platform: .reddit, by: "me"),
        ])
        let youtube = QueuePresentation(inbox, in: 1, order: .oldestFirst, source: .platform(.youtube))
        #expect(youtube.sources == [.site("example.com"), .platform(.youtube)])
        #expect(youtube.links.map(\.id) == [1, 2])
        let site = QueuePresentation(inbox, in: 1, order: .newestFirst, source: .site("example.com"))
        #expect(site.links.map(\.id) == [4, 3])

        let otherChat = QueuePresentation(inbox, in: 2, order: .newestFirst, source: .platform(.youtube))
        #expect(otherChat.sources == [.platform(.tiktok)])
        #expect(otherChat.links.isEmpty)
    }
}
