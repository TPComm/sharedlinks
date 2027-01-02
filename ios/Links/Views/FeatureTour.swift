import LinksKit
import PhotosUI
import SwiftUI

/// Add a stable case in display order, its page content below, and a UI test assertion.
enum FeatureTour: String, CaseIterable, Identifiable {
    case profilePhoto, rollup, wrapped, sharedWithYou, nudge, swipeQueue, customReactions, favorites, chatInviteLink, dailyCatchUp, activity, senderCatchUp
    case walletInvitePass, queueSortAndFilter, commentPhotos, shareDrafts, sendToChat, searchFilters, chatSwitcher, linkBrowser
    case appIcon, friendRequests, personSheet, notificationActions, groupIcons, profilePhotoCrop, clipboardBanner, removeGroupMember
    case instantShareSheet
    case sentCommentSnippets, commentMentions

    var id: String { rawValue }

    struct Page {
        let symbol: String
        let title: String
        let body: String
        let action: Action?
    }

    enum Action {
        case profilePhoto, openURL(String, String), favorites
    }

    var page: Page {
        switch self {
        case .wrapped:
            Page(symbol: "sparkles.rectangle.stack", title: "Links Wrapped",
                 body: "Profile → Links Wrapped shows who sent you the most links, your seen rate and your top platform. Share your highlights as a card whenever you like.",
                 action: nil)
        case .profilePhoto:
            Page(symbol: "person.crop.circle", title: "Make Links Yours",
                 body: "Your profile photo now appears next to the links you send. Add a photo so your friends can spot you at a glance.",
                 action: .profilePhoto)
        case .rollup:
            Page(symbol: "bubble.left.and.bubble.right", title: "Send Today's Links Together",
                 body: "Share the links you sent in Links today as one message. In Messages, open a conversation, tap + → Links (under More if needed), then Send today's links. Pick a chat to insert a draft, then send it to your friend.",
                 action: .openURL("Open Messages", "sms:"))
        case .sharedWithYou:
            Page(symbol: "shared.with.you", title: "See Who Shared It",
                 body: "Links friends send you in Messages now show who shared them on the link's page. Tap their name to jump back to the conversation and reply.",
                 action: nil)
        case .nudge:
            Page(symbol: "hand.wave", title: "Nudge Friends About Links They Haven't Seen",
                 body: "Open a link you sent and tap Nudge next to someone who hasn't seen it yet. You can nudge each person once per day.",
                 action: nil)
        case .swipeQueue:
            Page(symbol: "rectangle.stack", title: "Swipe Through Your Queue",
                 body: "Tap the stack button at the top of your Queue to go through your links one at a time. Swipe up for the next one, and each link you swipe past moves to Seen.",
                 action: nil)
        case .customReactions:
            Page(symbol: "face.smiling", title: "React With Any Emoji",
                 body: "Tap + after the quick reactions on a link to choose an emoji from your keyboard.",
                 action: nil)
        case .favorites:
            Page(symbol: "star.fill", title: "Save Your Favorites",
                 body: "Tap the star on any link to save it for later. Find your starred links in Favorites. Only you can see what you save.",
                 action: .favorites)
        case .chatInviteLink:
            Page(symbol: "link.badge.plus", title: "Invite Friends to a Chat",
                 body: "Open a chat's info and create an invite link. Friends can join the chat by opening the link after they’ve created an account.",
                 action: nil)
        case .dailyCatchUp:
            Page(symbol: "bell.badge", title: "Get a Daily Catch-Up",
                 body: "Get one summary a day instead of a push for every new link. Turn on Daily Catch-Up in Profile → Notify Me and choose a time that suits you. It's off unless you choose it.",
                 action: nil)
        case .activity:
            Page(symbol: "bell", title: "Catch Up in Activity",
                 body: "Tap the bell to see comments, reactions and seen marks across your links together. Go through what's new and tap a comment to jump into the conversation.",
                 action: nil)
        case .senderCatchUp:
            Page(symbol: "checkmark.circle", title: "Let Friends Know You're Caught Up",
                 body: "Mark the last link from a friend as seen and Links lets them know you're caught up across your chats. No repeat until they send more and you catch up again.",
                 action: nil)
        case .walletInvitePass:
            Page(symbol: "wallet.pass", title: "Invite Friends With Apple Wallet",
                 body: "Add your Links invite pass to Apple Wallet from Profile → People. Friends can scan its QR code to join Links and start a chat with you.",
                 action: nil)
        case .queueSortAndFilter:
            Page(symbol: "line.3.horizontal.decrease.circle", title: "Sort and Filter Your Queue",
                 body: "Tap Sort & Filter in Queue to put the newest or oldest links first, or show only links from an app or site like YouTube.",
                 action: nil)
        case .commentPhotos:
            Page(symbol: "photo", title: "Add Photos to Comments",
                 body: "Tap the photo button next to the comment field to add a photo, with or without a caption. Only people in the chat can see it.",
                 action: nil)
        case .shareDrafts:
            Page(symbol: "tray", title: "Retry Failed Shares",
                 body: "When a link fails to send, Links saves its URL, note and chat on this device. Go to Profile → Drafts to retry, or swipe left on a draft to delete it.",
                 action: nil)
        case .sendToChat:
            Page(symbol: "arrowshape.turn.up.right", title: "Send Links to Another Chat",
                 body: "Long-press a link or open More on its page, then tap Send to Chat. Pick another chat and add a new note if you like.",
                 action: nil)
        case .searchFilters:
            Page(symbol: "magnifyingglass", title: "Search by Sender and Date",
                 body: "In Search, tap Any Sender and Any Time to find links someone shared. Try Last Month, and add a word from the title or note if you remember one.",
                 action: nil)
        case .chatSwitcher:
            Page(symbol: "bubble.left.and.bubble.right", title: "Find Any Chat",
                 body: "The chat menu shows recent chats. Tap Chats… to find a person or group. Tap a chat to switch to it, or its info button for details.",
                 action: nil)
        case .linkBrowser:
            Page(symbol: "safari", title: "Open Links Without Leaving",
                 body: "Links still open in their own apps when available. Otherwise, they open right here. To use your default browser instead, go to Profile → Settings → Open links in.",
                 action: nil)
        case .appIcon:
            Page(symbol: "app", title: "Change Your App Icon",
                 body: "Go to Profile → Settings → App Icon to try the pink-and-yellow Colorful icon. Choose Default any time to go back to grey and green.",
                 action: nil)
        case .friendRequests:
            Page(symbol: "person.badge.plus", title: "Add & Remove Friends",
                 body: "Go to Profile → People → Add Friend to request existing users by email or share an invite link. Swipe on a friend or open Chat Info to remove them and end your 1-on-1 chat without blocking.",
                 action: nil)
        case .personSheet:
            Page(symbol: "person.crop.circle", title: "Message, Block or Report Someone",
                 body: "Tap a name in comments, reactions, Seen By or People, or press and hold an Activity row. From there you can open your 1-on-1 chat, block or report someone. They aren't told when you block or report them.",
                 action: nil)
        case .notificationActions:
            Page(symbol: "bell", title: "Reply From Notifications",
                 body: "Press and hold a comment notification to reply. On a nudge, choose Mark as Seen or Comment without opening Links.",
                 action: nil)
        case .groupIcons:
            Page(symbol: "face.smiling", title: "Give Your Group an Emoji Icon",
                 body: "Open Chat Info to set, change or remove a group’s emoji. Anyone in the group can do it, and the chat shows who changed it.",
                 action: nil)
        case .profilePhotoCrop:
            Page(symbol: "crop", title: "Crop and Zoom Your Photo",
                 body: "When you pick a profile photo, pinch to zoom and drag to frame it inside the circle.",
                 action: .profilePhoto)
        case .clipboardBanner:
            Page(symbol: "doc.on.clipboard", title: "Send Copied Links in One Tap",
                 body: "Copy a link in another app and open Links to send it to your current chat with one tap. Turn it off any time in Profile → Settings → Copied link banner.",
                 action: nil)
        case .removeGroupMember:
            Page(symbol: "person.badge.minus", title: "Remove a Group Member",
                 body: "If you created a group chat, open Chat Info → People and tap Remove next to a member. Their past links and comments stay in the chat. Any active invite link is reset.",
                 action: nil)
        case .instantShareSheet:
            Page(symbol: "paperplane", title: "Instant Send From the Share Sheet",
                 body: "Open Links from the iPhone share sheet, add a note if you like, then tap Send next to each chat that should get the link. Recent destinations are at the top, and you can search by chat or member name. Tap Done when you’re finished.",
                 action: nil)
        case .sentCommentSnippets:
            Page(symbol: "bubble.left", title: "See Replies in Sent",
                 body: "Sent shows a preview of the latest comment on each link. Choose With Comments from the filter to see just the links with replies.",
                 action: nil)
        case .commentMentions:
            Page(symbol: "at", title: "Mention People in Comments",
                 body: "Type @ in a comment and pick someone from the chat. When you send it, their comment notification tells them you mentioned them.",
                 action: nil)
        }
    }
}

struct FeatureTourView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let tours: [FeatureTour]
    @State private var selection = 0
    @State private var choosingPhoto = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var photoToCrop: ProfilePhotoCropView.Photo?
    @State private var savingPhoto = false
    @State private var savedPhoto = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Spacer()
                Button("Not Now") { model.showFeatureTours = false }
                    .foregroundStyle(.primary)
                    .disabled(savingPhoto)
                    .accessibilityIdentifier("featureTour.skip")
            }
            .padding(.horizontal, 24)
            TabView(selection: $selection) {
                ForEach(Array(tours.enumerated()), id: \.element.id) { index, tour in
                    ScrollView {
                        VStack(spacing: 24) {
                            Image(systemName: tour.page.symbol)
                                .font(.system(size: 72)).foregroundStyle(.tint)
                                .accessibilityHidden(true)
                            Text(tour.page.title).font(.largeTitle.bold())
                            Text(tour.page.body).font(.body)
                            if case .profilePhoto? = tour.page.action {
                                AvatarView(user: model.me, size: 88)
                                if savedPhoto { Label("Photo Saved", systemImage: "checkmark.circle.fill") }
                            }
                            action(for: tour)
                        }
                        .multilineTextAlignment(.center)
                        .padding(24)
                        .frame(maxWidth: 480)
                        .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("featureTour.\(tour.id)")
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            if tours.count > 1 {
                PageDots(current: selection, count: tours.count)
                    .accessibilityIdentifier("featureTour.progress")
            }
            if selection == tours.count - 1 {
                Button("Done") { model.showFeatureTours = false }
                    .disabled(savingPhoto)
                    .accessibilityIdentifier("featureTour.done")
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Continue") { withAnimation { selection += 1 } }
                    .disabled(savingPhoto)
                    .accessibilityIdentifier("featureTour.continue")
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 24)
        .background { SignInBackground() }
        .interactiveDismissDisabled(savingPhoto)
        .photosPicker(isPresented: $choosingPhoto, selection: $pickedPhoto, matching: .images,
                      preferredItemEncoding: .compatible)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            savePhoto { photoToCrop = try await ProfilePhotoCropView.Photo.load(item) }
        }
        .sheet(item: $photoToCrop) { photo in
            ProfilePhotoCropView(photo: photo) {
                photoToCrop = nil
            } onConfirm: { crop in
                photoToCrop = nil
                savePhoto {
                    try await model.setPhoto(photo.data, crop: crop)
                    savedPhoto = true
                }
            }
        }
        .failureAlert($failure)
    }

    private func savePhoto(_ save: @escaping () async throws -> Void) {
        savingPhoto = true
        Task {
            defer { savingPhoto = false }
            do { try await save() } catch { failure = error.localizedDescription }
        }
    }

    @ViewBuilder private func action(for tour: FeatureTour) -> some View {
        Group {
            switch tour.page.action {
            case .profilePhoto?:
                Button { choosingPhoto = true } label: {
                    if savingPhoto { ProgressView("Saving photo") }
                    else { Text(model.me?.avatar == nil ? "Add Profile Photo" : "Change Profile Photo") }
                }
            case .openURL(let title, let address)?:
                if let url = URL(string: address) { Button(title) { openURL(url) } }
            case .favorites?:
                Button("Open Favorites") {
                    model.paths[.favorites] = []
                    model.tab = .favorites
                    model.showFeatureTours = false
                }
            case nil:
                EmptyView()
            }
        }
        .buttonStyle(.bordered)
        .foregroundStyle(.primary)
        .disabled(savingPhoto)
        .accessibilityIdentifier("featureTour.action.\(tour.id)")
    }
}
