import LinksKit
import SwiftUI

struct AddLinkSheet: View {
    private struct Attempt {
        let text: String
        let note: String
        let groupID: Int?
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var note = ""
    @State private var sending = false
    @State private var failure: String?
    @State private var savedDraft: ShareDraft?
    @State private var inviting = false
    /// The chat it goes to: the one the lists show, else the default chat.
    @State private var groupID: Int?
    @FocusState private var focused: Bool

    init(prefill: String) {
        _text = State(initialValue: prefill)
    }

    private var group: LinkGroup? { model.inbox.group(groupID) }

    private var detected: URL? { LinkText.firstURL(in: text) }

    private var needsChat: Bool { model.inbox.groups.isEmpty }

    private var attempt: Attempt { Attempt(text: text, note: note, groupID: groupID) }

    var body: some View {
        NavigationStack {
            Form {
                if needsChat {
                    Section {
                        Button("Invite a Friend") { inviting = true }
                            .accessibilityIdentifier("addLink.invite")
                    } header: {
                        Text("Start a chat before sending links.")
                            .accessibilityIdentifier("addLink.needsChat")
                    }
                }
                Section {
                    TextField("Paste any link", text: $text, axis: .vertical)
                        .lineLimit(1...4)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .focused($focused)
                        .accessibilityIdentifier("addLink.text")
                    // The system paste control: no "Allow Paste" prompt.
                    PasteButton(payloadType: String.self) { strings in
                        Task { @MainActor in
                            text = strings.first ?? ""
                            focused = false
                        }
                    }
                    .labelStyle(.titleAndIcon)
                } footer: {
                    if let url = detected, url.absoluteString != text.trimmingCharacters(in: .whitespacesAndNewlines) {
                        Text("Found a link to \(url.host() ?? "a website").")
                    } else {
                        Text("Paste the whole message if you like. The link gets pulled out automatically.")
                    }
                }
                Section {
                    TextField("Add a note (optional)", text: $note, axis: .vertical)
                        .lineLimit(1...5)
                        .accessibilityIdentifier("addLink.note")
                } footer: {
                    let people = model.inbox.recipients(in: group).map(\.name)
                    if !people.isEmpty { Text("Goes to \(LinkFormat.names(people)).") }
                }
                if model.inbox.groups.count > 1 {
                    Section {
                        Picker("To", selection: $groupID) {
                            ForEach(model.inbox.groups) { group in
                                Text(model.inbox.destinationTitle(of: group)).tag(Int?.some(group.id))
                            }
                        }
                        .accessibilityIdentifier("addLink.chat")
                    }
                }
                if let savedDraft, savedDraft.text == text, savedDraft.note == note, savedDraft.groupID == groupID {
                    Section {
                        Label("Saved in Profile → Drafts.", systemImage: "tray")
                    }
                }
            }
            .navigationTitle("New Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Stays until the send settles: success closes the sheet, which would
                    // otherwise close one reopened in the meantime.
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        ProgressView()
                            .accessibilityLabel("Sending")
                            .accessibilityIdentifier("addLink.sending")
                    } else {
                        Button("Send") {
                            let attempt = attempt
                            sending = true
                            Task {
                                do {
                                    try await model.send(attempt.text, note: attempt.note, groupID: attempt.groupID,
                                                         replacing: savedDraft)
                                    savedDraft = nil
                                    // Not dismiss(): send() also switches to Sent, and a dismiss in that
                                    // same update can be dropped, leaving the sheet open.
                                    model.showAddSheet = false
                                } catch let error as ShareSendFailure {
                                    if let draft = error.draft { savedDraft = draft }
                                    failure = error.localizedDescription
                                } catch {
                                    failure = error.localizedDescription
                                }
                                sending = false
                            }
                        }
                        .disabled(detected == nil || needsChat)
                        .accessibilityIdentifier("addLink.send")
                    }
                }
            }
            .failureAlert($failure)
            .sheet(isPresented: $inviting) {
                InviteSheet()
            }
        }
        .interactiveDismissDisabled(sending)
        .presentationDetents([.medium, .large])
        .onAppear {
            if groupID == nil { groupID = (model.inbox.group(model.chat) ?? model.inbox.preferredGroup)?.id }
            if text.isEmpty && !needsChat { focused = true }
        }
    }
}

struct SendToChatButton: View {
    @Environment(AppModel.self) private var model
    let link: SharedLink
    @Binding var isPresented: Bool

    var body: some View {
        if !model.inbox.destinations(for: link).isEmpty {
            Button("Send to Chat…", systemImage: "arrowshape.turn.up.right") { isPresented = true }
        }
    }
}

struct SendToChatSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let link: SharedLink
    @State private var groupID: Int?
    @State private var note = ""
    @State private var sending = false
    @State private var failure: String?

    private var destinations: [LinkGroup] { model.inbox.destinations(for: link) }
    private var destination: LinkGroup? { destinations.first { $0.id == groupID } }

    var body: some View {
        NavigationStack {
            Form {
                if !destinations.isEmpty {
                    Picker("To", selection: $groupID) {
                        Text("Choose a chat").tag(nil as Int?)
                        ForEach(destinations) { group in
                            Text(model.inbox.destinationTitle(of: group)).tag(Int?.some(group.id))
                        }
                    }
                    .accessibilityIdentifier("sendToChat.chat")
                } else {
                    Text("There are no other chats to send this link to.")
                }
                TextField("Add a note (optional)", text: $note, axis: .vertical)
                    .lineLimit(1...5)
                    .accessibilityIdentifier("sendToChat.note")
            }
            .disabled(sending)
            .navigationTitle("Send to Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        ProgressView().accessibilityLabel("Sending")
                    } else {
                        Button("Send", action: send)
                            .disabled(destination == nil)
                            .accessibilityIdentifier("sendToChat.send")
                    }
                }
            }
            .failureAlert($failure)
        }
        .interactiveDismissDisabled(sending)
        .presentationDetents([.medium, .large])
        .onChange(of: destinations.map(\.id)) { _, _ in
            if destination == nil { groupID = nil }
        }
    }

    private func send() {
        guard let destination else { return }
        sending = true
        Task {
            do {
                try await model.send(link.url.absoluteString, note: note, groupID: destination.id, stayInPlace: true)
                dismiss()
            } catch let error as ShareSendFailure where error.savedDraft {
                failure = "\(error.localizedDescription) Saved in Profile → Drafts."
            } catch {
                failure = error.localizedDescription
            }
            sending = false
        }
    }
}

private extension InboxState {
    func destinations(for link: SharedLink) -> [LinkGroup] {
        groups.filter { $0.id != link.groupID }
    }
}

/// Shown after the first sign-in when the database has people from before accounts existed.
struct ClaimSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var claiming = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.claimable) { person in
                        Button {
                            claiming = true
                            Task {
                                do {
                                    try await model.claim(person)
                                } catch {
                                    failure = error.localizedDescription
                                }
                                claiming = false
                            }
                        } label: {
                            HStack(spacing: 12) {
                                AvatarView(user: person, size: 36)
                                Text(person.name).foregroundStyle(.primary)
                            }
                        }
                        .disabled(claiming)
                    }
                } header: {
                    Text("Links were shared here before sign-in. Were you one of these people?")
                        .textCase(nil)
                } footer: {
                    Text("Their links, seen marks and reactions move to your account, and you take that name.")
                }
            }
            .navigationTitle("Welcome to Links")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("None of These") { dismiss() }
                }
            }
            .failureAlert($failure)
        }
        .presentationDetents([.medium, .large])
    }
}

extension View {
    /// The app's "Couldn't Do That" alert, for a sheet to show over itself. RootView's alert
    /// (model.errorMessage) can't be used from a sheet: presenting it closes the sheet.
    func failureAlert(_ message: Binding<String?>) -> some View {
        alert("Couldn't Do That", isPresented: Binding(
            get: { message.wrappedValue != nil },
            set: { if !$0 { message.wrappedValue = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
