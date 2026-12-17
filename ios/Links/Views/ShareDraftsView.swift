import LinksKit
import SwiftUI

struct ShareDraftsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var drafts: [ShareDraft] = []
    @State private var retrying: ShareDraft.ID?
    @State private var failure: String?

    var body: some View {
        List(drafts) { draft in
            VStack(alignment: .leading, spacing: 6) {
                Text(draft.url.absoluteString)
                    .lineLimit(2)
                    .accessibilityIdentifier("draft.url")
                if !draft.note.isEmpty {
                    Text(draft.note)
                }
                Text("To: \(chatTitle(draft))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if retrying == draft.id {
                    ProgressView("Sending")
                } else if needsChat(draft) {
                    Menu("Retry in a Chat") {
                        ForEach(model.inbox.groups) { group in
                            Button(model.inbox.destinationTitle(of: group)) {
                                retry(draft, groupID: group.id)
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(retrying != nil)
                } else {
                    Button("Retry") { retry(draft, groupID: draft.groupID) }
                        .buttonStyle(.bordered)
                        .disabled(retrying != nil)
                }
            }
            .swipeActions(allowsFullSwipe: false) {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    do {
                        try model.shareDrafts.remove(draft)
                        reload()
                    } catch {
                        failure = error.localizedDescription
                    }
                }
                .disabled(retrying != nil)
            }
        }
        .overlay {
            if drafts.isEmpty {
                ContentUnavailableView("No Drafts", systemImage: "tray",
                                       description: Text("Links that fail to send appear here."))
            }
        }
        .navigationTitle("Drafts")
        .task(id: model.me?.id) { reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reload() }
        }
        .failureAlert($failure)
    }

    private func chatTitle(_ draft: ShareDraft) -> String {
        if needsChat(draft) { return "Choose a chat" }
        guard let id = draft.groupID else { return "Default chat" }
        guard let chat = model.inbox.group(id) else { return "Unavailable chat" }
        return model.inbox.destinationTitle(of: chat)
    }

    private func needsChat(_ draft: ShareDraft) -> Bool {
        draft.groupID == nil && model.inbox.defaultGroup == nil && model.inbox.groups.count > 1
    }

    private func reload() {
        drafts = model.shareDrafts.load()
    }

    private func retry(_ draft: ShareDraft, groupID: Int?) {
        guard retrying == nil else { return }
        retrying = draft.id
        Task {
            defer {
                retrying = nil
                reload()
            }
            do {
                try await model.send(draft.text, note: draft.note, groupID: groupID, replacing: draft)
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
