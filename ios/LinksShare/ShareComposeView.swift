import LinksKit
import SwiftUI
import UIKit

struct ShareComposeView: View {
    @Bindable var model: ShareModel
    @State private var query = ""
    @FocusState private var field: Field?

    private enum Field { case note, search }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Send to")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") {
                            if model.phase == .practiceSent {
                                model.finishPractice()
                            } else if model.hasCompletedSend {
                                model.finish()
                            } else {
                                model.cancel()
                            }
                        }
                        .disabled(model.isSending)
                        .accessibilityIdentifier("share.done")
                    }
                }
        }
        .tint(Color.linksAccent)
        .overlay {
            if model.phase == .practiceSent {
                ResultBadge(symbol: "checkmark.circle.fill", title: "That's It",
                            subtitle: "A real link and its note would be in your friends' Queue tab now.")
                    .onTapGesture { model.finishPractice() }
            }
        }
        .sensoryFeedback(.success, trigger: model.phase) { _, new in new == .practiceSent }
    }

    private var isPractice: Bool { model.phase == .practice || model.phase == .practiceSent }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
        case .signedOut(let draftSaved):
            ContentUnavailableView("Sign In to Links", systemImage: "person.crop.circle.badge.exclamationmark",
                                   description: draftSaved
                                   ? Text("Open Links and sign in, then go to Profile → Drafts to retry.")
                                   : Text("Open the Links app and sign in, then share again."))
        case .noLink:
            ContentUnavailableView("No Link Found", systemImage: "link",
                                   description: Text("There's no web link in what you shared."))
        case .ready, .practice, .practiceSent:
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if isPractice { practiceIntro }
                    preview
                    TextField("Write a note...", text: $model.note, axis: .vertical)
                        .lineLimit(1...5)
                        .padding(.vertical, 6)
                        .focused($field, equals: .note)
                        .accessibilityIdentifier("share.note")
                    if !isPractice, let snapshot = model.snapshot, model.hasChats {
                        search
                        chatList(in: snapshot)
                    } else {
                        sendControl(to: nil)
                        sendDetail(for: nil)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(model.phase == .practiceSent)
        }
    }

    private var practiceIntro: some View {
        Label {
            Text("You found Links. This is how you send any link: add a note if you like, then tap **Send**. It's a practice link, so nothing goes to anyone.")
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.linksAccent)
        }
        .font(.subheadline)
        .accessibilityIdentifier("share.practiceIntro")
    }

    private var preview: some View {
        HStack(spacing: 12) {
            Group {
                if isPractice {
                    BrandMarkIcon(size: 48)
                } else {
                    ThumbnailImage(platform: model.platform, image: model.image)
                }
            }
            .frame(width: 76, height: 56)

            VStack(alignment: .leading, spacing: 4) {
                Text(isPractice ? "Practice Link" : model.title ?? model.platform.noun)
                    .font(.headline)
                    .lineLimit(2)
                Text(isPractice ? "Practice only" : model.url?.host() ?? "")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 14))
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search", text: $query)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .onSubmit { field = nil }
                .focused($field, equals: .search)
                .accessibilityIdentifier("share.search")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
    }

    @ViewBuilder private func chatList(in snapshot: InboxState) -> some View {
        let chats = model.chats(matching: query)
        if chats.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(chats) { chat in
                    HStack(spacing: 12) {
                        ShareChatAvatar(chat: chat, inbox: snapshot)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(snapshot.destinationTitle(of: chat))
                                .font(.headline)
                                .accessibilityIdentifier("share.chat.\(chat.id)")
                            if let subtitle = snapshot.shareSheetSubtitle(for: chat) {
                                Text(subtitle)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            sendDetail(for: chat.id)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        sendControl(to: chat.id, title: snapshot.destinationTitle(of: chat))
                    }
                    .padding(.vertical, 6)
                    if chat.id != chats.last?.id {
                        Divider().padding(.leading, 54)
                    }
                }
            }
        }
    }

    @ViewBuilder private func sendDetail(for chatID: Int?) -> some View {
        switch model.sendState(for: chatID) {
        case .failed(let message)?:
            Text(message).font(.footnote).foregroundStyle(.red)
                .accessibilityIdentifier(chatID.map { "share.error.\($0)" } ?? "share.error")
        case .duplicate(_, let message)?:
            Text(message).font(.footnote).foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private func sendControl(to chatID: Int?, title: String? = nil) -> some View {
        let state = model.sendState(for: chatID)
        let id = chatID.map { "share.send.\($0)" } ?? "share.send"
        switch state {
        case .sending?:
            pill(active: false) {
                ProgressView().controlSize(.small)
            }
            .accessibilityLabel("Sending")
        case .sent?:
            pill(active: false) {
                Label("Sent", systemImage: "checkmark").labelStyle(.titleAndIcon)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(chatID.map { "share.sent.\($0)" } ?? "share.sent")
        case .duplicate?:
            Button {
                model.queueDuplicate(in: chatID)
            } label: {
                pill(active: false) { Text("Already sent") }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the existing link in Links")
            .accessibilityIdentifier(chatID.map { "share.openExistingLink.\($0)" } ?? "share.openExistingLink")
            .disabled(model.isSending)
        case .failed?, nil:
            let label = state == nil ? "Send" : "Retry"
            Button {
                field = nil
                Task { await model.send(to: chatID) }
            } label: {
                pill(active: true) { Text(label) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title.map { "\(label) to \($0)" } ?? label)
            .accessibilityIdentifier(id)
        }
    }

    private func pill<Content: View>(active: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(active ? Color.white : Color.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .frame(minWidth: 74, minHeight: 34)
            .background(active ? Color.linksAccent : Color(uiColor: .secondarySystemBackground), in: .capsule)
            .frame(minHeight: 44)
            .contentShape(.rect)
    }
}

private struct ShareChatAvatar: View {
    let chat: LinkGroup
    let inbox: InboxState
    private let size: CGFloat = 42

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if !chat.isDirect, let icon = chat.icon, !icon.isEmpty {
                Circle().fill(Color(uiColor: .secondarySystemBackground))
                Text(icon)
                    .font(.system(size: 22))
                    .frame(width: size, height: size)
            } else if chat.isDirect, let peer = inbox.directPeer(of: chat) {
                badge(peer.initials, colorKey: peer.name, size: size)
            } else {
                let members = inbox.otherMembers(of: chat)
                if members.count >= 2 {
                    badge(members[1].initials, colorKey: members[1].name, size: 27)
                    badge(members[0].initials, colorKey: members[0].name, size: 27)
                        .overlay { Circle().strokeBorder(Color(uiColor: .systemBackground), lineWidth: 1.5) }
                        .frame(width: size, height: size, alignment: .bottomLeading)
                } else if let member = members.first {
                    badge(member.initials, colorKey: member.name, size: size)
                } else {
                    Circle().fill(Color(uiColor: .secondarySystemBackground))
                        .overlay { Image(systemName: chat.isDirect ? "person.fill" : "person.2.fill").foregroundStyle(.secondary) }
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func badge(_ initials: String, colorKey: String, size: CGFloat) -> some View {
        Circle().fill(Color(hex: AvatarPalette.hex[AvatarPalette.index(for: colorKey)]).gradient)
            .overlay {
                Text(initials)
                    .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
    }
}

private struct ResultBadge: View {
    let symbol: String
    let title: String
    let subtitle: String?
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 56, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.linksAccent)
                .symbolEffect(.bounce, value: appeared)
            Text(title).font(.title3.bold())
            if let subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(28)
        .frame(maxWidth: 260)
        .background(.regularMaterial, in: .rect(cornerRadius: 24, style: .continuous))
        .transition(.scale.combined(with: .opacity))
        .onAppear { appeared = true }
    }
}
