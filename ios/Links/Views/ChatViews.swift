import LinkPresentation
import LinksKit
import SwiftUI

/// The sheets the chat picker opens.
enum ChatSheet: Identifiable, Hashable {
    case start
    case rename(LinkGroup)
    case addPeople(LinkGroup)

    var id: String {
        switch self {
        case .start: "start"
        case .rename(let group): "rename-\(group.id)"
        case .addPeople(let group): "add-\(group.id)"
        }
    }
}

/// Which chat the lists show, "All Chats" first, and what you can do with the one showing.
/// Lives on every tab rather than a separate chat list (#12).
struct ChatPicker: View {
    @Environment(AppModel.self) private var model
    @State private var leaving: LinkGroup?
    @State private var removingFriend: LinkUser?
    @State private var showingChats = false
    @State private var infoGroup: LinkGroup?

    private var inbox: InboxState { model.inbox }
    private var selected: LinkGroup? { inbox.group(model.chat) }

    var body: some View {
        TimelineView(.everyMinute) { context in
            picker(at: context.date)
        }
    }

    private func picker(at now: Date) -> some View {
        Menu {
            Section {
                choice("All Chats", icon: "tray.full", id: nil)
                ForEach(inbox.recentChats(limit: 4)) { group in
                    let title = inbox.destinationTitle(of: group)
                    choice(group.icon.map { "\($0) \(title)" } ?? title, icon: chatIcon(for: group, at: now), id: group.id)
                }
            }
            if let group = selected {
                Section(inbox.destinationTitle(of: group)) {
                    Button("Chat Info", systemImage: "info.circle") { infoGroup = group }
                    if !group.isDirect {
                        Button("Rename…", systemImage: "pencil") { model.chatSheet = .rename(group) }
                        if !inbox.addable(to: group).isEmpty {
                            Button("Add People…", systemImage: "person.badge.plus") { model.chatSheet = .addPeople(group) }
                        }
                    }
                    if group.isDirect, let peer = inbox.directPeer(of: group) {
                        Button("Remove Friend", systemImage: "person.badge.minus", role: .destructive) {
                            removingFriend = peer
                        }
                    } else if inbox.canLeave(group) {
                        Button("Leave Chat", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            leaving = group
                        }
                    }
                }
            }
            Section {
                Button("Chats…", systemImage: "bubble.left.and.bubble.right") { showingChats = true }
                Button("New Chat…", systemImage: "square.and.pencil") { model.chatSheet = .start }
                    .disabled(inbox.otherPeople.isEmpty)
            }
        } label: {
            Label {
                Text(selected.map(inbox.destinationTitle(of:)) ?? "All Chats")
            } icon: {
                if let icon = selected?.icon {
                    Text(icon).accessibilityHidden(true)
                    if selected?.isMuted(at: now) == true {
                        Image(systemName: "bell.slash").accessibilityLabel("Muted")
                    }
                } else {
                    Image(systemName: selected.map { chatIcon(for: $0, at: now) } ?? "tray.full")
                }
            }
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
        }
        .accessibilityIdentifier("chatPicker")
        .sheet(isPresented: $showingChats) { ChatListView() }
        .sheet(item: $infoGroup) { group in
            NavigationStack {
                ChatInfoView(groupID: group.id) { link in
                    infoGroup = nil
                    model.showPage(link)
                }
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { infoGroup = nil } } }
            }
        }
        .confirmationDialog(leaving.map { "Leave \(inbox.destinationTitle(of: $0))?" } ?? "", isPresented: Binding(
            get: { leaving != nil }, set: { if !$0 { leaving = nil } }), titleVisibility: .visible, presenting: leaving
        ) { group in
            Button("Leave Chat", role: .destructive) { Task { await model.leaveChat(group) } }
        } message: { group in
            if group.isDefault {
                Text("You stop getting links sent to everyone. The links you sent stay for everyone else.")
            } else if group.members.allSatisfy({ $0 == inbox.me }) {
                // The server deletes a chat nobody is in, with its links (deleteEmptyGroups).
                Text("You’re the last one in it, so the chat and its links are deleted.")
            } else {
                Text("Its links leave your lists. The links you sent stay in the chat for everyone else.")
            }
        }
        .confirmationDialog(removingFriend.map { "Remove \($0.name) as a friend?" } ?? "", isPresented: Binding(
            get: { removingFriend != nil }, set: { if !$0 { removingFriend = nil } }),
            titleVisibility: .visible, presenting: removingFriend
        ) { person in
            Button("Remove Friend", role: .destructive) { Task { await model.removeFriend(person) } }
        } message: { _ in
            Text("This ends your 1-on-1 chat and permanently deletes its links and comments for both of you. You’ll stay in any shared group chats, and neither of you is blocked.")
        }
    }

    private func choice(_ title: String, icon: String, id: Int?) -> some View {
        Button(title, systemImage: model.chat == id ? "checkmark" : icon) { model.chat = id }
            .accessibilityAddTraits(model.chat == id ? .isSelected : [])
    }

    private func chatIcon(for group: LinkGroup, at now: Date) -> String {
        if group.isMuted(at: now) { return "bell.slash" }
        return group.isDirect ? "person.crop.circle" : "person.2.fill"
    }
}

struct ChatListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var infoPath: [Int] = []
    @State private var muting: LinkGroup?
    @State private var saving: Set<Int> = []
    @State private var failure: String?

    private var inbox: InboxState { model.inbox }

    var body: some View {
        NavigationStack(path: $infoPath) {
            TimelineView(.everyMinute) { context in
                let matches = inbox.chats(matching: query)
                List {
                    chatSection("People", groups: matches.filter(\.isDirect), at: context.date)
                    chatSection("Groups", groups: matches.filter { !$0.isDirect }, at: context.date)
                }
                .overlay {
                    if matches.isEmpty {
                        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ContentUnavailableView("No Chats", systemImage: "bubble.left.and.bubble.right")
                        } else {
                            ContentUnavailableView.search(text: query)
                        }
                    }
                }
            }
            .navigationTitle("Chats")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search chats or people")
            .navigationDestination(for: Int.self) { groupID in
                ChatInfoView(groupID: groupID) { link in
                    dismiss()
                    model.showPage(link)
                }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Mute Notifications", isPresented: Binding(
                get: { muting != nil }, set: { if !$0 { muting = nil } }),
                titleVisibility: .visible, presenting: muting
            ) { group in
                ChatMuteOptions { duration in save(group, muted: true, until: duration.endDate()) }
            } message: { _ in
                Text("Until Tomorrow ends at 9 AM. Muted chats still count toward your badge.")
            }
            .failureAlert($failure)
        }
    }

    @ViewBuilder private func chatSection(_ title: String, groups: [LinkGroup], at now: Date) -> some View {
        if !groups.isEmpty {
            Section(title) {
                ForEach(groups) { group in
                    chatRow(group, at: now)
                }
            }
        }
    }

    private func chatRow(_ group: LinkGroup, at now: Date) -> some View {
        let title = inbox.destinationTitle(of: group)
        let people = inbox.otherMembers(of: group)
        let muted = group.isMuted(at: now)
        return HStack(spacing: 8) {
            Button {
                model.chat = group.id
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    if group.isDirect, let peer = people.first {
                        AvatarView(user: peer, size: 30)
                    } else if let icon = group.icon {
                        Text(icon).font(.title3).frame(width: 30).accessibilityHidden(true)
                    } else {
                        Image(systemName: group.isDirect ? "person.crop.circle" : "person.2.fill")
                            .foregroundStyle(.tint)
                            .frame(width: 30)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).foregroundStyle(.primary)
                        if !group.isDirect {
                            Text(groupSummary(group, people: people))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.row.\(group.id)")
            .accessibilityAddTraits(model.chat == group.id ? .isSelected : [])

            if muted {
                Image(systemName: "bell.slash")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Muted")
                    .accessibilityIdentifier("chat.muted.\(group.id)")
            }

            Button {
                infoPath.append(group.id)
            } label: {
                Image(systemName: "info.circle")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Chat Info for \(title)")
            .accessibilityIdentifier("chat.info.\(group.id)")
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if group.muted != nil {
                Button(muted ? "Unmute" : "Mute", systemImage: muted ? "bell" : "bell.slash") {
                    if group.isMuted() { save(group, muted: false) } else { muting = group }
                }
                .tint(.indigo)
                .disabled(saving.contains(group.id))
            }
        }
    }

    private func groupSummary(_ group: LinkGroup, people: [LinkUser]) -> String {
        let count = group.members.count
        let members = count == 1 ? "1 member" : "\(count) members"
        let names = people.prefix(3).map(\.name).joined(separator: ", ")
        return names.isEmpty ? members : "\(members) · \(names)"
    }

    private func save(_ group: LinkGroup, muted: Bool, until: Date? = nil) {
        saving.insert(group.id)
        Task {
            do { try await model.setChatMuted(group, muted: muted, until: until) }
            catch { failure = error.localizedDescription }
            saving.remove(group.id)
        }
    }
}

struct ChatInfoView: View {
    @Environment(AppModel.self) private var model
    let groupID: Int
    let openLink: (SharedLink) -> Void
    @State private var choosingDuration = false
    @State private var sharingInvite: ChatInviteShare?
    @State private var editingIcon = false
    @State private var removingFriend: LinkUser?
    @State private var removingMember: String?
    @State private var removing = false
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        TimelineView(.everyMinute) { context in
            Form {
                if let group = model.inbox.group(groupID) {
                    Section {
                        HStack {
                            if let icon = group.icon {
                                Text(icon).font(.largeTitle)
                            }
                            Text(model.inbox.destinationTitle(of: group)).font(.headline)
                        }
                        if !group.isDirect {
                            Button(group.icon == nil ? "Set Group Icon" : "Change Group Icon", systemImage: "face.smiling") {
                                editingIcon = true
                            }
                            .accessibilityIdentifier("chat.editIcon")
                        }
                    }
                    TasteMatchSection(group: group, openLink: openLink)
                    if !group.isDefault && !group.isDirect {
                        ChatInviteLinkSection(group: group) { url, title in
                            sharingInvite = ChatInviteShare(url: url, title: title)
                        }
                        .id(group.members)
                    }
                    if group.muted != nil {
                        Section {
                            Toggle(isOn: Binding(get: { group.isMuted(at: context.date) }, set: { muted in
                                if muted { choosingDuration = true } else { save(group, muted: false) }
                            })) {
                                Label("Mute Notifications", systemImage: "bell.slash")
                            }
                            .disabled(saving)
                            .accessibilityIdentifier("chat.mute")
                            if group.isMuted(at: context.date) {
                                if let until = group.mutedUntil {
                                    LabeledContent("Muted Until") {
                                        Text(until, format: .dateTime.month(.abbreviated).day().hour().minute())
                                    }
                                    .accessibilityIdentifier("chat.mutedUntil")
                                } else {
                                    Text("Muted until you turn notifications back on.").foregroundStyle(.secondary)
                                }
                                Button("Change Duration…") { choosingDuration = true }.disabled(saving)
                            }
                        } header: {
                            Text("Notifications")
                        } footer: {
                            Text("Only your notifications for this chat are muted. Links still appear and count toward your badge.")
                        }
                        .confirmationDialog("Mute Notifications", isPresented: $choosingDuration, titleVisibility: .visible) {
                            ChatMuteOptions { duration in save(group, muted: true, until: duration.endDate()) }
                        } message: {
                            Text("Until Tomorrow ends at 9 AM.")
                        }
                    }
                    Section("People") {
                        ForEach(group.members, id: \.self) { person in
                            let name = model.inbox.name(of: person)
                            HStack {
                                Text(name)
                                if !group.isDirect && !group.isDefault,
                                   let me = model.me?.id, group.createdBy == me, person != me {
                                    Spacer()
                                    Button("Remove", role: .destructive) { removingMember = person }
                                        .buttonStyle(.borderless)
                                        .accessibilityLabel("Remove \(name)")
                                        .accessibilityIdentifier("chat.removeMember.\(person)")
                                        .disabled(removing)
                                }
                            }
                        }
                    }
                    .confirmationDialog(removingMember.map { "Remove \(model.inbox.name(of: $0)) from this chat?" } ?? "",
                                        isPresented: Binding(get: { removingMember != nil }, set: { if !$0 { removingMember = nil } }),
                                        titleVisibility: .visible, presenting: removingMember) { person in
                        Button("Remove Member", role: .destructive) { remove(person, from: group) }
                    } message: { _ in
                        Text("Their past links and comments stay in this chat. Existing 1-on-1 chats are unchanged. If this chat has an invite link, it will be reset.")
                    }
                    let changes = model.inbox.iconChanges(in: group.id)
                    if !changes.isEmpty {
                        Section("Recent Icon Changes") {
                            ForEach(changes.prefix(5)) { event in
                                GroupIconNotice(event: event)
                            }
                        }
                    }
                    if group.isDirect, let peer = model.inbox.directPeer(of: group) {
                        Section {
                            Button("Remove Friend", role: .destructive) {
                                removingFriend = peer
                            }
                            .accessibilityIdentifier("chat.removeFriend")
                        } footer: {
                            Text("Ends this 1-on-1 chat for both of you. You’ll stay in any shared group chats, and neither of you is blocked.")
                        }
                    }
                } else {
                    Text("You’re no longer in this chat.")
                }
            }
            .refreshable { await model.refresh() }
        }
        .navigationTitle("Chat Info")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $sharingInvite) { ChatInviteShareSheet(invite: $0) }
        .sheet(isPresented: $editingIcon) {
            if let group = model.inbox.group(groupID), !group.isDirect {
                GroupIconPicker(group: group)
            }
        }
        .confirmationDialog(removingFriend.map { "Remove \($0.name) as a friend?" } ?? "", isPresented: Binding(
            get: { removingFriend != nil }, set: { if !$0 { removingFriend = nil } }),
            titleVisibility: .visible, presenting: removingFriend
        ) { person in
            Button("Remove Friend", role: .destructive) { Task { await model.removeFriend(person) } }
        } message: { _ in
            Text("This ends your 1-on-1 chat and permanently deletes its links and comments for both of you. You’ll stay in any shared group chats, and neither of you is blocked.")
        }
        .failureAlert($failure)
    }

    private func remove(_ person: String, from group: LinkGroup) {
        removing = true
        Task {
            defer { removing = false }
            do { try await model.removeMember(person, from: group) }
            catch { failure = error.localizedDescription }
        }
    }

    private func save(_ group: LinkGroup, muted: Bool, until: Date? = nil) {
        saving = true
        Task {
            do { try await model.setChatMuted(group, muted: muted, until: until) }
            catch { failure = error.localizedDescription }
            saving = false
        }
    }
}

struct GroupIconNotice: View {
    @Environment(AppModel.self) private var model
    let event: GroupEvent

    private var message: String {
        let actor = model.inbox.me == event.actor ? "You" : model.inbox.name(of: event.actor)
        if let icon = event.value {
            return "\(actor) changed the group icon to \(icon)"
        }
        return "\(actor) removed the group icon"
    }

    var body: some View {
        VStack(spacing: 4) {
            Text(message).font(.footnote)
            Text(event.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                .font(.caption2)
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.iconEvent.\(event.id)")
    }
}

private struct GroupIconPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let group: LinkGroup
    @State private var emoji = ""
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    EmojiKeyboardField(text: $emoji, identifier: "chat.iconEmoji")
                        .frame(minHeight: 44)
                    HStack {
                        ForEach(["🔥", "🎬", "😂", "❤️", "✨"], id: \.self) { icon in
                            Button(icon) { emoji = icon }
                                .buttonStyle(.borderless)
                                .font(.title2)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                } footer: {
                    Text("Choose or paste one emoji. Everyone in the group can change it.")
                }
                if group.icon != nil {
                    Button("Remove Icon", role: .destructive) { save(nil) }
                        .accessibilityIdentifier("chat.removeIcon")
                }
            }
            .navigationTitle("Group Icon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(emoji) }
                        .disabled(saving || !EmojiKeyboardField.canSubmit(emoji) || emoji == group.icon)
                        .accessibilityIdentifier("chat.saveIcon")
                }
            }
            .disabled(saving)
            .failureAlert($failure)
        }
        .interactiveDismissDisabled(saving)
    }

    private func save(_ icon: String?) {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.setChatIcon(group, to: icon)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

private struct ChatInviteShare: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
}

private struct ChatInviteShareSheet: UIViewControllerRepresentable {
    let invite: ChatInviteShare

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [InviteItem(invite: invite)], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}

    private final class InviteItem: NSObject, UIActivityItemSource {
        let invite: ChatInviteShare

        init(invite: ChatInviteShare) { self.invite = invite }

        func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { invite.url }

        func activityViewController(_ activityViewController: UIActivityViewController,
                                    itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { invite.url }

        func activityViewController(_ activityViewController: UIActivityViewController,
                                    subjectForActivityType activityType: UIActivity.ActivityType?) -> String { invite.title }

        func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
            let metadata = LPLinkMetadata()
            metadata.title = invite.title
            metadata.originalURL = invite.url
            metadata.url = invite.url
            return metadata
        }
    }
}

private struct ChatInviteLinkSection: View {
    @Environment(AppModel.self) private var model
    let group: LinkGroup
    let share: (URL, String) -> Void
    @State private var link: ChatInviteLink?
    @State private var loading = true
    @State private var loaded = false
    @State private var saving = false
    @State private var failure: String?
    @State private var resetting = false
    @State private var turningOff = false

    var body: some View {
        Section {
            if loading && !loaded {
                ProgressView()
            } else if !loaded {
                Button("Try Again") { Task { await load() } }
                    .accessibilityIdentifier("chatLink.retry")
            } else if let link {
                let title = "\(model.me?.name ?? "Someone") invited you to \(model.inbox.title(of: group)) on Links"
                Button { share(link.url, title) } label: {
                    Label("Share Invite Link", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("chatLink.share")
                Button("Reset Link") { resetting = true }
                    .accessibilityIdentifier("chatLink.reset")
                Button("Turn Off Link", role: .destructive) { turningOff = true }
                    .accessibilityIdentifier("chatLink.off")
            } else {
                Button("Create Invite Link") { change() }
                    .accessibilityIdentifier("chatLink.create")
            }
        } header: {
            Text("Invite Link")
        } footer: {
            VStack(alignment: .leading) {
                Text("Anyone with a Links account can open this link to join this chat.")
                if let failure { Text(failure).foregroundStyle(.red) }
            }
        }
        .disabled(saving || (loading && !loaded))
        .task(id: group.id) { if !loaded { await load() } }
        .confirmationDialog("Reset Invite Link?", isPresented: $resetting, titleVisibility: .visible) {
            Button("Reset Link", role: .destructive) { change(reset: true) }
        } message: {
            Text("The old link stops working. Share the new link with anyone you want to join.")
        }
        .confirmationDialog("Turn Off Invite Link?", isPresented: $turningOff, titleVisibility: .visible) {
            Button("Turn Off Link", role: .destructive) { change(off: true) }
        } message: {
            Text("This link will stop working. People who already joined stay in the chat.")
        }
    }

    private func load() async {
        loading = true
        failure = nil
        defer { loading = false }
        do {
            link = try await model.loadChatInviteLink(group.id)
            loaded = true
        } catch { failure = error.localizedDescription }
    }

    private func change(off: Bool = false, reset: Bool = false) {
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                if off {
                    try await model.turnOffChatInviteLink(group.id)
                    link = nil
                } else {
                    link = try await model.createChatInviteLink(group.id, reset: reset)
                }
            } catch { failure = error.localizedDescription }
        }
    }
}

private struct TasteMatchSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let group: LinkGroup
    let openLink: (SharedLink) -> Void

    var body: some View {
        let matches = model.inbox.tasteMatches(in: group.id)
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: matches.isEmpty ? "heart" : "heart.fill")
                    .font(.title2)
                    .foregroundStyle(.indigo)
                    .accessibilityHidden(true)
                if matches.isEmpty {
                    Text("No shared loves yet")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("tasteMatch.empty")
                    Text(group.members.count < 2
                         ? "Add someone to this chat to see what you both love."
                         : "When everyone reacts with ❤️, 😂 or 🔥 to the same link, you’ll find it here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(model.inbox.tasteMatchSummary(in: group.id, count: matches.count))
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("tasteMatch.summary")
                    Text("Recent links everyone loved.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 8)

            ForEach(matches.prefix(3)) { link in
                Button {
                    openLink(link)
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        if !typeSize.isAccessibilitySize {
                            ThumbnailView(link: link)
                                .frame(width: 52, height: 64)
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(link.displayTitle)
                                .font(.headline)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            Text(link.sourceName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 4)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the link page without changing seen status")
                .accessibilityIdentifier("tasteMatch.link.\(link.id)")
            }
        } header: {
            Text("Taste Match")
        } footer: {
            if !matches.isEmpty {
                Text("❤️, 😂 and 🔥 count as a love. Based on links you can see, with a reaction from everyone currently in this chat.")
                    .accessibilityLabel("Heart, laughing and fire reactions count as a love. Based on links you can see, with a reaction from everyone currently in this chat.")
            }
        }
    }
}

private struct ChatMuteOptions: View {
    let choose: (ChatMuteDuration) -> Void

    var body: some View {
        ForEach(ChatMuteDuration.allCases, id: \.self) { duration in
            Button(duration.title) { choose(duration) }
        }
        Button("Cancel", role: .cancel) {}
    }
}

/// Start a chat, rename one, or add people to one. Nobody can be removed: people leave by themselves.
struct ChatSheetView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let sheet: ChatSheet
    @State private var name = ""
    @State private var picked: Set<String> = []
    @State private var saving = false
    @State private var failure: String?

    private var inbox: InboxState { model.inbox }

    /// The people to pick from: everyone I share a chat with for a new chat, those not in it yet otherwise.
    private var people: [LinkUser] {
        switch sheet {
        case .start: inbox.otherPeople.filter { !inbox.isBlocked($0.id) }
        case .rename: []
        case .addPeople(let group): inbox.addable(to: group)
        }
    }

    private var title: String {
        switch sheet {
        case .start: "New Chat"
        case .rename: "Rename Chat"
        case .addPeople: "Add People"
        }
    }

    private var canSave: Bool {
        switch sheet {
        case .start: !selectedMembers.isEmpty && !missingDirectChat
        case .addPeople: !selectedMembers.isEmpty
        case .rename: true
        }
    }

    private var selectedMembers: [String] { people.map(\.id).filter(picked.contains) }
    private var opensDirectChat: Bool {
        sheet == .start && selectedMembers.count == 1 && inbox.directChat(with: selectedMembers[0]) != nil
    }
    private var missingDirectChat: Bool {
        sheet == .start && selectedMembers.count == 1 && inbox.directChat(with: selectedMembers[0]) == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if case .addPeople = sheet {} else {
                    Section {
                        TextField(namePrompt, text: $name)
                            .disabled(opensDirectChat || missingDirectChat)
                            .accessibilityIdentifier("chat.name")
                    } footer: {
                        Text(opensDirectChat
                             ? "This opens your direct chat. Pick at least two people to start a group."
                             : missingDirectChat
                             ? "You don’t have a 1-on-1 chat with this person. Pick at least two people to start a group, or add them as a friend under Profile → People."
                             : "Leave it empty to name the chat after the people in it.")
                    }
                }
                if !people.isEmpty {
                    Section {
                        ForEach(people) { person in
                            Button {
                                if picked.contains(person.id) { picked.remove(person.id) } else { picked.insert(person.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    AvatarView(user: person, size: 28)
                                    Text(person.name).foregroundStyle(.primary)
                                    Spacer()
                                    if picked.contains(person.id) {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    }
                                }
                            }
                            .accessibilityIdentifier("chat.person.\(person.name)")
                            .accessibilityAddTraits(picked.contains(person.id) ? .isSelected : [])
                        }
                    } header: {
                        Text(sheet == .start ? "With" : "Add")
                    } footer: {
                        Text(sheet == .start
                             ? "Anyone in the chat can add people and send links to it. Everyone can leave."
                             : "They see the chat's links, including the ones sent before they joined.")
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(opensDirectChat ? "Open Chat" : sheet == .start ? "Start" : "Done") { save() }
                        .disabled(!canSave || saving)
                        .accessibilityIdentifier("chat.save")
                }
            }
            .failureAlert($failure)
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            if case .rename(let group) = sheet { name = group.name }
        }
    }

    private var namePrompt: String {
        if case .rename(let group) = sheet, group.name.isEmpty { return inbox.title(of: group) }
        return "Chat name (optional)"
    }

    private func save() {
        guard canSave else { return }
        saving = true
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Server order: oldest first is fine for picking; keep the list's order.
        let members = selectedMembers
        Task {
            do {
                switch sheet {
                case .start: try await model.startChat(name: name, members: members)
                case .rename(let group): try await model.renameChat(group, to: name)
                case .addPeople(let group): try await model.addPeople(members, to: group)
                }
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
            saving = false
        }
    }
}
