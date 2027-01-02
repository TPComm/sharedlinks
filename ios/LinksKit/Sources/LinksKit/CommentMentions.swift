import Foundation

public enum CommentMentions {
    private static func activeRange(in draft: String) -> Range<String.Index>? {
        guard let at = draft.lastIndex(of: "@"),
              at == draft.startIndex || draft[draft.index(before: at)].isWhitespace,
              draft.last?.isWhitespace == false else { return nil }
        return at..<draft.endIndex
    }

    public static func query(in draft: String) -> String? {
        activeRange(in: draft).map { String(draft[$0].dropFirst()) }
    }

    public static func eligibleMembers(_ members: [LinkUser], me: String, blocked: [String]) -> [LinkUser] {
        members.filter { $0.id != me && !blocked.contains($0.id) && !$0.name.isEmpty }
    }

    public static func suggestions(for query: String, among members: [LinkUser]) -> [LinkUser] {
        guard !query.isEmpty else { return members }
        let needle = query.lowercased()
        let prefixes = members.filter { $0.name.lowercased().hasPrefix(needle) }
        let other = members.filter {
            let name = $0.name.lowercased()
            return !name.hasPrefix(needle) && name.contains(needle)
        }
        return prefixes + other
    }

    public static func inserting(_ member: LinkUser, into draft: String) -> String {
        guard let range = activeRange(in: draft) else { return draft }
        return draft.replacingCharacters(in: range, with: "@\(member.name) ")
    }

    public static func mentionedIDs(in body: String, members: [LinkUser], selected: Set<String> = []) -> [String] {
        var seen: Set<String> = []
        return matches(in: body, members: members).flatMap { match in
            if match.ids.count == 1 { return match.ids }
            return match.ids.filter { selected.contains($0) }
        }.filter { seen.insert($0).inserted }
    }

    public static func ranges(in body: String, members: [LinkUser], mentioned: [String]) -> [Range<String.Index>] {
        let ids = Set(mentioned)
        return matches(in: body, members: members)
            .filter { ids.isEmpty ? $0.ids.count == 1 : !ids.isDisjoint(with: $0.ids) }
            .map { $0.range }
    }

    private static func matches(in body: String, members: [LinkUser]) -> [(range: Range<String.Index>, ids: [String])] {
        guard body.contains("@") else { return [] }
        let names = Dictionary(grouping: members.filter { !$0.name.isEmpty }, by: { $0.name.lowercased() })
        guard !names.isEmpty else { return [] }
        let alternatives = names.keys.sorted { $0.utf16.count > $1.utf16.count }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let pattern = "(?<![^\\s\\p{Ps}\\p{Pi}\"'])@(?:\(alternatives))(?![\\p{L}\\p{M}\\p{N}_])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: body, range: NSRange(body.startIndex..., in: body)).compactMap { match in
            guard let range = Range(match.range, in: body),
                  let users = names[body[range].dropFirst().lowercased()] else { return nil }
            return (range, users.map(\.id))
        }
    }
}
