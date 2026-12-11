import LinksKit
import PassKit
import SwiftUI

/// Profile → People: the people I share a chat with, the invites I sent that nobody has used yet, and
/// Invite a Friend (#5).
struct PeopleList: View {
    @Environment(AppModel.self) private var model
    @State private var inviting = false
    @State private var failure: String?
    @State private var loadingPass = false
    @State private var resettingPass = false
    @State private var confirmReset = false
    @State private var passToAdd: WalletSheet?

    private struct WalletSheet: Identifiable {
        let id = UUID()
        let sheet: AddPassSheet
    }

    private var people: [LinkUser] { [model.me].compactMap { $0 } + model.inbox.otherPeople }

    var body: some View {
        List {
            Section {
                Button("Invite a Friend", systemImage: "person.badge.plus") { inviting = true }
                    .accessibilityIdentifier("inviteFriend")
                Button {
                    Task { await addWalletInvitePass() }
                } label: {
                    HStack {
                        Label("Add Invite Pass to Wallet", systemImage: "wallet.pass")
                        if loadingPass {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(loadingPass || resettingPass)
                .accessibilityIdentifier("walletInvitePass")
                Button("Reset Invite QR Code", systemImage: "arrow.triangle.2.circlepath") { confirmReset = true }
                    .disabled(loadingPass || resettingPass)
                    .accessibilityIdentifier("resetWalletInvitePass")
            } footer: {
                if model.inbox.otherPeople.isEmpty {
                    Text("It’s just you here. Invite someone to start sharing.")
                }
            }
            Section("In Your Chats") {
                ForEach(people) { user in
                    HStack(spacing: 12) {
                        AvatarView(user: user, size: 32)
                        Text(user.name)
                        Spacer()
                        if user.id == model.me?.id {
                            Text("You").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !model.invites.isEmpty {
                Section {
                    ForEach(model.invites) { invite in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(invite.email ?? "Invite link")
                            Text("Expires \(invite.expiresAt, format: .relative(presentation: .named))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Cancel Invite", role: .destructive) {
                                Task {
                                    do {
                                        try await model.revokeInvite(invite)
                                    } catch {
                                        failure = error.localizedDescription
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text("Invited")
                } footer: {
                    Text("Swipe to cancel an invite. Each link works once, for a week.")
                }
            }
        }
        .navigationTitle("People")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadInvites() }
        .refreshable {
            await model.refresh()
            await model.loadInvites()
        }
        .sheet(isPresented: $inviting) {
            InviteSheet().environment(model)
        }
        .sheet(item: $passToAdd) { $0.sheet }
        .confirmationDialog("Reset Invite QR Code?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Invite QR Code", role: .destructive) {
                Task { await resetWalletInvitePass() }
            }
        } message: {
            Text("Old QR codes will stop working. You’ll need to add the updated pass to Apple Wallet.")
        }
        .failureAlert($failure)
    }

    private func addWalletInvitePass() async {
        guard PKAddPassesViewController.canAddPasses() else {
            failure = "Apple Wallet passes can’t be added on this device."
            return
        }
        loadingPass = true
        defer { loadingPass = false }
        do {
            let data = try await model.walletInvitePass()
            let pass = try PKPass(data: data)
            guard let sheet = AddPassSheet(pass: pass) else {
                failure = "The invite pass couldn’t be opened in Apple Wallet."
                return
            }
            passToAdd = WalletSheet(sheet: sheet)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func resetWalletInvitePass() async {
        resettingPass = true
        defer { resettingPass = false }
        do {
            try await model.resetWalletInvitePass()
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// Makes an invite link, then hands it to the share sheet (Messages shows the invite page's preview).
struct InviteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var invite: Invite?
    @State private var creating = false
    @State private var failure: String?

    private var inviter: String { model.me?.name ?? "A friend" }

    var body: some View {
        NavigationStack {
            Form {
                if let invite, let url = invite.url {
                    Section {
                        ShareLink(item: url,
                                  subject: Text("Join me on Links"),
                                  message: Text("Join me on Links to share articles, videos, recipes and more."),
                                  preview: SharePreview("\(inviter) invited you to Links")) {
                            Label("Send Invite", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("sendInvite")
                    } footer: {
                        if let email = invite.email {
                            Text("Starts a chat with just you two. The link works once, for a week. Ask them to open it and sign in with \(email).")
                        } else {
                            Text("Starts a chat with just you two. The link works once, for a week.")
                        }
                    }
                } else {
                    Section {
                        TextField("Their email (optional)", text: $email)
                            .keyboardType(.emailAddress)
                            .textContentType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } footer: {
                        Text("If you add an email, ask your friend to open the link and sign in with that address.")
                    }
                    Section {
                        LabeledContent("Chat", value: "Just You Two")
                            .accessibilityIdentifier("invite.chat")
                    } footer: {
                        Text("Starts a chat with just you two.")
                    }
                    Section {
                        Button {
                            Task { await create() }
                        } label: {
                            if creating { ProgressView() } else { Text("Create Invite Link") }
                        }
                        .disabled(creating)
                        .accessibilityIdentifier("createInvite")
                    } footer: {
                        if let failure { Text(failure).foregroundStyle(.red) }
                    }
                }
            }
            .navigationTitle("Invite a Friend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(invite == nil ? "Cancel" : "Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func create() async {
        creating = true
        failure = nil
        defer { creating = false }
        do {
            invite = try await model.createInvite(email: email, groupID: nil)
        } catch {
            failure = error.localizedDescription
        }
    }
}
