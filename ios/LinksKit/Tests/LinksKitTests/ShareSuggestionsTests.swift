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

    @Test func legacyPhotoURLTriggersRemovalButDoesNotConfirmAnUnchangedPhoto() throws {
        let removed = try #require(ShareSuggestion(in: state(avatar: nil, groups: [direct]), group: direct))
        let unchanged = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let id = removed.conversationID
        let legacy = [id: Self.avatar.absoluteString]

        #expect(removed.needsDonation(seeded: [id], avatars: [:], legacyAvatars: legacy))
        #expect(unchanged.needsDonation(seeded: [id], avatars: [:], legacyAvatars: legacy))
        #expect(!removed.needsDonation(seeded: [id], avatars: [:], legacyAvatars: [:]))
    }

    @Test @MainActor func failedPhotoDownloadLeavesOldDonationAndRetriesTheSameURL() async throws {
        let suggestion = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let previous = "https://example.com/photos/old-friend"
        let unavailable = await suggestion.donatePhoto(
            seeded: true, previousAvatar: previous, load: { _ in nil }, isCurrent: { true },
            delete: { _ in Issue.record("Keep the old interaction until the new photo is ready"); return true },
            donate: { _ in Issue.record("An unavailable image cannot be donated as a photo"); return true })
        #expect(unavailable == .unavailable)
        #expect(suggestion.needsDonation(seeded: [suggestion.conversationID], avatars: [suggestion.conversationID: previous]))
        #expect(unavailable.shouldDonateInitials(afterSend: true, seeded: true))
        #expect(!unavailable.shouldDonateInitials(afterSend: false, seeded: true))

        let png = try ProfilePhotoTests.png(width: 80, height: 80)
        var events: [String] = []
        let retried = await suggestion.donatePhoto(
            seeded: true, previousAvatar: previous, load: { _ in png }, isCurrent: { true },
            delete: { id in
                events.append("delete \(id)")
                return true
            },
            donate: { _ in
                events.append("donate")
                return true
            })
        #expect(events == ["delete links-group-42", "donate"])
        #expect(retried == .donated(Self.avatar.absoluteString))
    }

    @Test @MainActor func failedDeletionOrDonationDoesNotConfirmThePhoto() async throws {
        let suggestion = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let png = try ProfilePhotoTests.png(width: 80, height: 80)
        let deletionFailed = await suggestion.donatePhoto(
            seeded: true, previousAvatar: nil, load: { _ in png }, isCurrent: { true },
            delete: { _ in false },
            donate: { _ in Issue.record("Do not donate before deleting the old interactions"); return true })
        #expect(deletionFailed == .failed)

        let donationFailed = await suggestion.donatePhoto(
            seeded: true, previousAvatar: nil, load: { _ in png }, isCurrent: { true },
            delete: { _ in true }, donate: { _ in false })
        #expect(donationFailed == .failed)
        #expect(!donationFailed.shouldDonateInitials(afterSend: true, seeded: true))
    }

    @Test @MainActor func anotherSendWithTheSamePhotoDoesNotDeleteHistory() async throws {
        let suggestion = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let png = try ProfilePhotoTests.png(width: 80, height: 80)
        let donated = await suggestion.donatePhoto(
            seeded: true, previousAvatar: Self.avatar.absoluteString, load: { _ in png }, isCurrent: { true },
            delete: { _ in Issue.record("An unchanged photo should not delete the chat's history"); return true },
            donate: { _ in true })
        #expect(donated == .donated(Self.avatar.absoluteString))
    }

    @Test func aSendWithInitialsMakesAPreviouslyDonatedPhotoEligibleForRetry() throws {
        let suggestion = try #require(ShareSuggestion(in: state(avatar: Self.avatar, groups: [direct]), group: direct))
        let id = suggestion.conversationID
        var avatars = [id: Self.avatar.absoluteString]
        #expect(!suggestion.needsDonation(seeded: [id], avatars: avatars))

        ShareSuggestion.PhotoDonation.unavailable.recordArtwork(afterSend: false, seeded: true) {
            avatars[id] = $0
        }
        #expect(!suggestion.needsDonation(seeded: [id], avatars: avatars))

        ShareSuggestion.PhotoDonation.unavailable.recordArtwork(afterSend: true, seeded: true) {
            avatars[id] = $0
        }
        #expect(suggestion.needsDonation(seeded: [id], avatars: avatars))
    }
}
