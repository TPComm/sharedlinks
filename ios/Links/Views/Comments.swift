import LinksKit
import PhotosUI
import SwiftUI

@MainActor @Observable
final class LinkThread {
    private(set) var comments: [LinkComment] = []
    private(set) var loaded = false
    private(set) var loading = false
    private(set) var saving = false
    var loadError: String?
    var saveError: String?
    var draft = ""
    var draftPhoto: Data?
    var loadingPhoto = false
    var editing: LinkComment?
    var editDraft = ""
    private var draftMentions: Set<String> = []
    private var editMentions: Set<String> = []
    var deleting: LinkComment?
    var reporting: LinkComment?
    private var reload = false

    var activeDraft: String {
        get { editing == nil ? draft : editDraft }
        set {
            if editing == nil {
                draft = newValue
            } else {
                editDraft = newValue
            }
        }
    }

    var body: String { activeDraft.trimmingCharacters(in: .whitespacesAndNewlines) }

    func insertMention(_ member: LinkUser) {
        activeDraft = CommentMentions.inserting(member, into: activeDraft)
        if editing == nil { draftMentions.insert(member.id) } else { editMentions.insert(member.id) }
    }
    var canSend: Bool {
        !saving && !loadingPhoto && loaded
            && LinkComment.isValidBody(activeDraft, hasPhoto: editing?.hasPhoto ?? (draftPhoto != nil))
    }

    func visibleComments(in inbox: InboxState) -> [LinkComment] {
        comments.filter { !inbox.isBlocked($0.person) }
    }

    func load(_ linkID: Int, model: AppModel) async {
        guard !saving else { return }
        guard !loading else { reload = true; return }
        loading = true
        repeat {
            reload = false
            do {
                let fetched = try await model.loadComments(linkID)
                try Task.checkCancellation()
                comments = fetched
                loaded = true
                loadError = nil
                model.markCommentsRead(linkID, comments: fetched)
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                loadError = error.localizedDescription
            }
        } while reload && !Task.isCancelled
        loading = false
    }

    func send(_ linkID: Int, members: [LinkUser], model: AppModel) async {
        guard canSend else { return }
        saving = true
        saveError = nil
        let editedComment = editing
        let selected = editedComment == nil ? draftMentions : editMentions
        let mentions = CommentMentions.mentionedIDs(in: body, members: members, selected: selected)
            .filter { $0 != model.inbox.me && !model.inbox.isBlocked($0) }
        do {
            try await model.saveComment(linkID, comment: editedComment, body: body,
                                        photo: editedComment == nil ? draftPhoto : nil, mentions: mentions)
            if editedComment == nil {
                draft = ""
                draftPhoto = nil
                draftMentions = []
            } else {
                cancelEditing()
            }
        } catch {
            saveError = error.localizedDescription
        }
        saving = false
        if saveError == nil { await load(linkID, model: model) }
    }

    func delete(_ comment: LinkComment, model: AppModel) async {
        guard !saving else { return }
        saving = true
        saveError = nil
        do {
            try await model.deleteComment(comment)
            comments.removeAll { $0.id == comment.id }
            if editing?.id == comment.id { cancelEditing() }
        } catch {
            saveError = error.localizedDescription
        }
        saving = false
        await load(comment.linkID, model: model)
    }

    func startEditing(_ comment: LinkComment) {
        editing = comment
        editDraft = comment.body
        editMentions = Set(comment.mentions)
    }

    func cancelEditing() {
        editing = nil
        editDraft = ""
        editMentions = []
    }

    func report(_ comment: LinkComment, reason: ReportReason, model: AppModel) async {
        guard !saving else { return }
        saving = true
        saveError = nil
        do {
            try await model.reportComment(comment, reason: reason)
            comments.removeAll { $0.id == comment.id }
        } catch {
            saveError = error.localizedDescription
        }
        saving = false
        await load(comment.linkID, model: model)
    }
}

private func commentMembers(in inbox: InboxState, groupID: Int?) -> [LinkUser] {
    inbox.group(groupID)?.members.compactMap { inbox.user($0) } ?? []
}

struct CommentThreadView: View {
    @Environment(AppModel.self) private var model
    @Bindable var thread: LinkThread
    let linkID: Int
    let groupID: Int?
    let showPerson: @MainActor (LinkUser) -> Void

    var body: some View {
        let comments = thread.visibleComments(in: model.inbox)
        VStack(alignment: .leading, spacing: 14) {
            Text("Comments").font(.headline)
            if let error = thread.loadError {
                Text(error).font(.subheadline).foregroundStyle(.secondary)
                Button("Try Loading Comments Again") { Task { await thread.load(linkID, model: model) } }
                    .accessibilityIdentifier("comments.retry")
            } else if !thread.loaded {
                ProgressView("Loading comments…")
            } else if comments.isEmpty {
                Text("No comments yet. Start the conversation.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("comments.empty")
            }
            ForEach(comments) { comment in
                bubble(comment)
                    .id("comment.\(comment.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog("Delete this comment?", isPresented: Binding(
            get: { thread.deleting != nil }, set: { if !$0 { thread.deleting = nil } }
        ), titleVisibility: .visible) {
            if let comment = thread.deleting {
                Button("Delete Comment", role: .destructive) {
                    Task { await thread.delete(comment, model: model) }
                }
            }
        }
        .confirmationDialog("Report this comment?", isPresented: Binding(
            get: { thread.reporting != nil }, set: { if !$0 { thread.reporting = nil } }
        ), titleVisibility: .visible) {
            if let comment = thread.reporting {
                ForEach(ReportReason.allCases) { reason in
                    Button(reason.title) { Task { await thread.report(comment, reason: reason, model: model) } }
                }
            }
        } message: {
            Text("It's hidden for you, and whoever runs Links gets your report. The author isn't told.")
        }
    }

    private func bubble(_ comment: LinkComment) -> some View {
        let mine = comment.person == model.inbox.me
        let person = mine ? nil : model.inbox.user(comment.person)
        return HStack(alignment: .bottom, spacing: 8) {
            if mine { Spacer(minLength: 28) }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if let person {
                        Button { showPerson(person) } label: {
                            HStack(spacing: 6) {
                                AvatarView(user: person, size: 28)
                                Text(person.name).fontWeight(.semibold)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .accessibilityIdentifier("comment.person.\(comment.id)")
                    } else {
                        if !mine { AvatarView(user: nil, size: 28) }
                        Text(mine ? "You" : model.inbox.name(of: comment.person)).fontWeight(.semibold)
                    }
                    Spacer(minLength: 8)
                    Text("\(LinkFormat.ago(comment.createdAt))\(comment.editedAt == nil ? "" : " · Edited")")
                }
                .font(.caption).foregroundStyle(.secondary)
                if comment.hasPhoto && thread.loadError == nil {
                    CommentPhotoView(commentID: comment.id)
                }
                if !comment.body.isEmpty { Text(highlightedBody(of: comment)).textSelection(.enabled) }
                if mine {
                    HStack(spacing: 20) {
                        Button("Edit") { thread.startEditing(comment) }
                            .accessibilityIdentifier("comment.edit.\(comment.id)")
                        Button("Delete", role: .destructive) { thread.deleting = comment }
                            .accessibilityIdentifier("comment.delete.\(comment.id)")
                    }
                    .font(.caption).disabled(thread.saving || thread.loadingPhoto)
                } else {
                    Button("Report…") { thread.reporting = comment }
                        .font(.caption).disabled(thread.saving)
                        .accessibilityIdentifier("comment.report.\(comment.id)")
                }
            }
            .padding(12)
            .background(mine ? Color.accentColor.opacity(0.12) : Color(uiColor: .secondarySystemBackground),
                        in: .rect(cornerRadius: 16))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("comment.\(comment.id)")
            if !mine { Spacer(minLength: 28) }
        }
    }
    private func highlightedBody(of comment: LinkComment) -> AttributedString {
        var body = AttributedString(comment.body)
        let ids = Set(comment.mentions)
        let members = commentMembers(in: model.inbox, groupID: groupID)
        let former = model.inbox.users.filter { user in ids.contains(user.id) && !members.contains(where: { $0.id == user.id }) }
        for range in CommentMentions.ranges(in: comment.body, members: members + former, mentioned: comment.mentions) {
            guard let range = Range(range, in: body) else { continue }
            body[range].font = .body.weight(.semibold)
            body[range].foregroundColor = .accentColor
        }
        return body
    }
}

private struct CommentPhotoView: View {
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0
    @State private var showingFullPhoto = false
    let commentID: Int

    var body: some View {
        Group {
            if let image {
                Button { showingFullPhoto = true } label: {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxHeight: 220)
                        .clipShape(.rect(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View Comment Photo")
                .accessibilityIdentifier("comment.photo.\(commentID)")
                .sheet(isPresented: $showingFullPhoto) {
                    NavigationStack {
                        Image(uiImage: image).resizable().scaledToFit()
                            .accessibilityLabel("Comment Photo")
                            .accessibilityIdentifier("comment.photo.fullSize")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { showingFullPhoto = false }
                                }
                            }
                    }
                }
            } else if failed {
                Button("Try Loading Photo Again") { attempt += 1 }
                    .font(.caption)
            } else {
                ProgressView("Loading photo…").font(.caption)
            }
        }
        .task(id: attempt) {
            guard image == nil else { return }
            failed = false
            do {
                let data = try await model.loadCommentPhoto(commentID)
                try Task.checkCancellation()
                image = UIImage(data: data)
                failed = image == nil
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

struct CommentComposer: View {
    @Environment(AppModel.self) private var model
    @State private var pickedPhoto: PhotosPickerItem?
    @Bindable var thread: LinkThread
    let linkID: Int
    let groupID: Int?

    private var members: [LinkUser] { commentMembers(in: model.inbox, groupID: groupID) }

    private var suggestions: [LinkUser] {
        guard thread.loaded, !thread.saving, let query = CommentMentions.query(in: thread.activeDraft) else { return [] }
        let eligible = CommentMentions.eligibleMembers(members, me: model.inbox.me, blocked: model.inbox.blocked)
        return CommentMentions.suggestions(for: query, among: eligible)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if thread.editing != nil {
                HStack {
                    Text("Editing comment").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { thread.cancelEditing() }.disabled(thread.saving)
                }
            }
            if let error = thread.saveError {
                Text(error).font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("comments.saveError")
            }
            if thread.editing == nil {
                if thread.loadingPhoto {
                    ProgressView("Preparing photo…").font(.caption)
                } else if let photo = thread.draftPhoto, let image = UIImage(data: photo) {
                    HStack {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: 72, height: 60)
                            .accessibilityLabel("Attached Photo")
                        Button("Remove Photo", systemImage: "xmark.circle.fill") { thread.draftPhoto = nil }
                            .labelStyle(.iconOnly)
                            .disabled(thread.saving)
                    }
                }
            }
            let matches = suggestions
            if !matches.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(matches) { person in
                            Button { thread.insertMention(person) } label: {
                                HStack(spacing: 6) {
                                    AvatarView(user: person, size: 24)
                                    Text(person.name).font(.subheadline.weight(.medium))
                                }
                                .padding(.horizontal, 10)
                                .frame(minHeight: 44)
                                .background(Color(uiColor: .secondarySystemBackground), in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("comments.mention.\(person.id)")
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            HStack(alignment: .bottom, spacing: 10) {
                if thread.editing == nil {
                    PhotosPicker(selection: $pickedPhoto, matching: .images) {
                        Label("Attach Photo", systemImage: "photo").labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(!thread.loaded || thread.saving || thread.loadingPhoto)
                    .accessibilityIdentifier("comments.attachPhoto")
                }
                TextField("Add a comment…", text: $thread.activeDraft, axis: .vertical)
                    .lineLimit(1...5)
                    .padding(10)
                    .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 18))
                    .disabled(thread.saving)
                    .accessibilityLabel("Comment")
                    .accessibilityIdentifier("comments.draft")
                Button(thread.editing == nil ? "Send" : "Save") {
                    Task { await thread.send(linkID, members: members, model: model) }
                }
                .fontWeight(.semibold)
                .frame(minWidth: 44, minHeight: 44)
                .disabled(!thread.canSend)
                .accessibilityIdentifier("comments.send")
            }
            if !thread.activeDraft.isEmpty {
                Text("\(thread.body.unicodeScalars.count)/\(LinkComment.bodyLimit)")
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(thread.body.unicodeScalars.count > LinkComment.bodyLimit ? .red : .secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityLabel("\(thread.body.unicodeScalars.count) of \(LinkComment.bodyLimit) characters")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.bar)
        .task(id: pickedPhoto) {
            guard let pickedPhoto else { return }
            thread.loadingPhoto = true
            thread.saveError = nil
            defer {
                thread.loadingPhoto = false
                self.pickedPhoto = nil
            }
            do {
                guard let data = try await pickedPhoto.loadTransferable(type: Data.self),
                      let jpeg = await Task.detached(priority: .userInitiated, operation: {
                          CommentPhoto.jpeg(from: data)
                      }).value else {
                    throw APIError.server("That photo couldn't be opened. Try another one.")
                }
                try Task.checkCancellation()
                thread.draftPhoto = jpeg
            } catch {
                if !Task.isCancelled { thread.saveError = error.localizedDescription }
            }
        }
    }
}
