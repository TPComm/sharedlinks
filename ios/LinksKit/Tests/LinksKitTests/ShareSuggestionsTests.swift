import Foundation
import Testing
@testable import LinksKit

@Suite("Share suggestions")
struct ShareSuggestionsTests {
    private static let avatar = URL(string: "https://example.com/photos/friend")!
    private let direct = LinkGroup(id: 42, isDirect: true, members: ["me", "friend"])

    private func state(avatar: URL?, groups: [LinkGroup]) -> InboxState {
        InboxState(me: "me", users: [
            LinkUser(id: "me", name: "Me"),
            LinkUser(id: "friend", name: "Friend", avatar: avatar),
            LinkUser(id: "other", name: "Other"),
        ], groups: groups, links: [])
    }

    @Test func individualSuggestionUsesTheRecipientsPhotoAsASmallSquare() async throws {
        let suggestion = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let png = try ProfilePhotoTests.png(width: 512, height: 320)
        let photo = await suggestion.photo { url in
            #expect(url == Self.avatar)
            return png
        }
        let size = try ProfilePhotoTests.size(of: #require(photo))
        #expect(size.width == 240)
        #expect(size.height == 240)
        #expect(suggestion.conversationID == "links-group-42")
        #expect(suggestion.groupName == nil)
    }

    @Test func missingOrUnreadablePhotosLeaveTheInitialsFallback() async throws {
        let noAvatar = try #require(ShareSuggestion(in: state(avatar: nil, groups: [direct]), group: direct))
        let missing = await noAvatar.photo { _ in
            Issue.record("A recipient without an avatar should not make a request")
            return nil
        }
        #expect(missing == nil)

        let withAvatar = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let unavailable = await withAvatar.photo { _ in nil }
        let unreadable = await withAvatar.photo { _ in Data("not a photo".utf8) }
        #expect(unavailable == nil)
        #expect(unreadable == nil)
    }

    @Test func groupsKeepTheirArtworkEvenWhenAMemberHasAPhoto() async throws {
        let named = LinkGroup(id: 13, name: "Movies", members: ["me", "friend"])
        let multiPerson = LinkGroup(id: 14, members: ["me", "friend", "other"])
        let everyone = LinkGroup(id: 1, isDefault: true, members: ["me", "friend"])
        for group in [named, multiPerson, everyone] {
            let suggestion = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [group]), group: group))
            #expect(suggestion.groupName != nil)
            let photo = await suggestion.photo { _ in
                Issue.record("Group artwork should not fetch an individual photo")
                return nil
            }
            #expect(photo == nil)
        }
    }

    @Test func seededIndividualSuggestionsRefreshForAddedChangedOrRemovedPhotos() throws {
        let withAvatar = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let noAvatar = try #require(ShareSuggestion(in: state(avatar: nil, groups: [direct]), group: direct))
        let id = withAvatar.conversationID
        let previous = [id: Self.avatar.absoluteString]
        let newAvatar = URL(string: "https://example.com/photos/new-friend")!
        let changedAvatar = try #require(ShareSuggestion(in: state(avatar: newAvatar, groups: [direct]), group: direct))

        #expect(noAvatar.needsDonation(seeded: [], avatars: [:]))
        #expect(!noAvatar.needsDonation(seeded: [id], avatars: [:]))
        #expect(withAvatar.needsDonation(seeded: [id], avatars: [:]))
        #expect(!withAvatar.needsDonation(seeded: [id], avatars: previous))
        #expect(changedAvatar.needsDonation(seeded: [id], avatars: previous))
        #expect(noAvatar.needsDonation(seeded: [id], avatars: previous))
    }

    @Test func aFailedPhotoFetchCanRetryTheSameURL() async throws {
        let suggestion = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let id = suggestion.conversationID
        let failed = await suggestion.photo { _ in nil }
        #expect(failed == nil)

        var avatars: [String: String] = [:]
        avatars[id] = suggestion.seededAvatar(after: failed)
        guard suggestion.needsDonation(seeded: [id], avatars: avatars) else {
            Issue.record("The failed fetch suppressed a retry for the same URL")
            return
        }
        let png = try ProfilePhotoTests.png(width: 512, height: 320)
        let photo = await suggestion.photo { url in
            #expect(url == Self.avatar)
            return png
        }
        _ = try #require(photo)
        avatars[id] = suggestion.seededAvatar(after: photo)
        #expect(avatars[id] == Self.avatar.absoluteString)
        #expect(!suggestion.needsDonation(seeded: [id], avatars: avatars))
    }

    @Test func oldAvatarMarkersTriggerRefreshEvenIfThePhotoWasRemoved() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let removed = try #require(ShareSuggestion(in: state(avatar: nil, groups: [direct]), group: direct))
        let unchanged = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let id = removed.conversationID
        defaults.set([id: Self.avatar.absoluteString], forKey: ShareSuggestionAvatars.legacyKey)

        let migrated = ShareSuggestionAvatars.load(from: defaults)
        #expect(removed.needsDonation(seeded: [id], avatars: migrated))
        #expect(unchanged.needsDonation(seeded: [id], avatars: migrated))
        #expect(defaults.object(forKey: ShareSuggestionAvatars.legacyKey) == nil)
        #expect(ShareSuggestionAvatars.load(from: defaults) == migrated)
    }

    @Test func aSendWithInitialsMakesAPreviouslyDonatedPhotoEligibleForRetry() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let suggestion = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let seeded: Set<String> = [suggestion.conversationID]
        let png = try ProfilePhotoTests.png(width: 512, height: 320)
        let photo = try #require(await suggestion.photo { _ in png })
        ShareSuggestionAvatars.record(suggestion, photo: photo, in: defaults)
        #expect(!suggestion.needsDonation(seeded: seeded, avatars: ShareSuggestionAvatars.load(from: defaults)))

        ShareSuggestionAvatars.record(suggestion, photo: nil, in: defaults)
        #expect(suggestion.needsDonation(seeded: seeded, avatars: ShareSuggestionAvatars.load(from: defaults)))
    }
}
