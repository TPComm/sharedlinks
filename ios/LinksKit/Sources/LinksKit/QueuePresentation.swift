import Foundation

public struct QueuePresentation {
    public enum Order: String, CaseIterable {
        case newestFirst, oldestFirst

        public var title: String {
            switch self {
            case .newestFirst: "Newest First"
            case .oldestFirst: "Oldest First"
            }
        }
    }

    public enum Source: Hashable, Sendable {
        case platform(Platform)
        case site(String)

        init(_ link: SharedLink) {
            if link.platform != .web {
                self = .platform(link.platform)
            } else {
                let host = link.url.host?.lowercased() ?? ""
                self = .site(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
            }
        }

        public var title: String {
            switch self {
            case .platform(let platform): platform.label
            case .site(let host): host.isEmpty ? "Other Websites" : host
            }
        }
    }

    public let sources: [Source]
    public let links: [SharedLink]

    public init(_ inbox: InboxState, in chat: Int?, order: Order, source: Source?) {
        let queue = inbox.links(for: .toWatch, in: chat)
        sources = Set(queue.map(Source.init)).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        links = queue.filter { source == nil || Source($0) == source }.sorted { lhs, rhs in
            switch order {
            case .newestFirst:
                lhs.addedAt == rhs.addedAt ? lhs.id > rhs.id : lhs.addedAt > rhs.addedAt
            case .oldestFirst:
                lhs.addedAt == rhs.addedAt ? lhs.id < rhs.id : lhs.addedAt < rhs.addedAt
            }
        }
    }
}
