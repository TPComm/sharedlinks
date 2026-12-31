import LinksKit
import PassKit
import SwiftUI

/// Profile → People: the people I share a chat with, incoming and sent friend requests, pending
/// invites, and Add Friend.
struct PeopleList: View {
    @Environment(AppModel.self) private var model
    let onMessage: @MainActor (String) -> Void
    @State private var inviting = false
    @State private var failure: String?
    @State private var loadingPass = false
    @State private var resettingPass = false
    @State private var confirmReset = false
    @State private var passToAdd: WalletSheet?
    @State private var removingFriend: LinkUser?
    @State private var actingRequestID: Int?
    @State private var selectedPerson: LinkUser?

    private struct WalletSheet: Identifiable {
        let id = UUID()
        let sheet: AddPassSheet
    }

    private var people: [LinkUser] { [model.me].compactMap { $0 } + model.inbox.otherPeople }

    var body: some View {
        List {
            Section {
                Button("Add Friend", systemImage: "person.badge.plus") { inviting = true }
                    .accessibilityIdentifier("inviteFriend")
                Button {
                    Task { await addWalletInvitePass() }
                } label: {
                    HStack {
                        Label("Add Friend Pass to Wallet", systemImage: "wallet.pass")
                        if loadingPass {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(loadingPass || resettingPass)
                .accessibilityIdentifier("walletInvitePass")
                Button("Reset Friend QR Code", systemImage: "arrow.triangle.2.circlepath") { confirmReset = true }
                    .disabled(loadingPass || resettingPass)
                    .accessibilityIdentifier("resetWalletInvitePass")
            } footer: {
                if model.inbox.otherPeople.isEmpty {
                    Text("It’s just you here. Add a friend to start sharing.")
                }
            }
            if !model.incomingFriendRequests.isEmpty {
                Section("Friend Requests") {
                    ForEach(model.incomingFriendRequests) { request in
                        HStack(spacing: 12) {
                            AvatarView(user: request.from, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(request.from.name)
                                Text(request.createdAt, format: .relative(presentation: .named))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Decline") {
                                Task { await respond(to: request, accept: false) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(actingRequestID == request.id)
                            .accessibilityIdentifier("friendRequest.decline.\(request.id)")
                            Button("Accept") {
                                Task { await respond(to: request, accept: true) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(actingRequestID == request.id)
                            .accessibilityIdentifier("friendRequest.accept.\(request.id)")
                        }
                    }
                }
            }
            Section {
                ForEach(people) { user in
                    Group {
                        if user.id != model.inbox.me {
                            Button { selectedPerson = user } label: { personRow(user) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("people.person.\(user.id)")
                        } else {
                            personRow(user)
                        }
                    }
                    .swipeActions {
                        if user.id != model.me?.id, model.inbox.directChat(with: user.id) != nil {
                            Button("Remove Friend", role: .destructive) {
                                removingFriend = user
                            }
                        }
                    }
                }
            } header: {
                Text("In Your Chats")
            } footer: {
                if model.inbox.groups.contains(where: \.isDirect) {
                    Text("Swipe on a friend to remove them and end your 1-on-1 chat without blocking.")
                }
            }
            if !model.outgoingFriendRequests.isEmpty {
                Section {
                    ForEach(model.outgoingFriendRequests) { request in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(request.email)
                            Text("Sent \(request.createdAt, format: .relative(presentation: .named))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Cancel Request", role: .destructive) {
                                Task {
                                    do {
                                        try await model.cancelFriendRequest(request)
                                    } catch {
                                        failure = error.localizedDescription
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text("Sent Requests")
                } footer: {
                    Text("Swipe to cancel a friend request. You’ll see them in your chats once they accept.")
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
        .task {
            await model.loadInvites()
            await model.loadFriendRequests()
        }
        .refreshable {
            await model.refresh()
            await model.loadInvites()
            await model.loadFriendRequests()
        }
        .sheet(isPresented: $inviting) {
            InviteSheet().environment(model)
        }
        .sheet(item: $passToAdd) { $0.sheet }
        .personSheet($selectedPerson, onMessage: onMessage)
        .confirmationDialog("Reset Friend QR Code?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Friend QR Code", role: .destructive) {
                Task { await resetWalletInvitePass() }
            }
        } message: {
            Text("Old QR codes will stop working. You’ll need to add the updated pass to Apple Wallet.")
        }
        .confirmationDialog(removingFriend.map { "Remove \($0.name) as a friend?" } ?? "", isPresented: Binding(
            get: { removingFriend != nil }, set: { if !$0 { removingFriend = nil } }),
            titleVisibility: .visible, presenting: removingFriend
        ) { person in
            Button("Remove Friend", role: .destructive) {
                Task { await model.removeFriend(person) }
            }
        } message: { _ in
            Text("This ends your 1-on-1 chat and permanently deletes its links and comments for both of you. You’ll stay in any shared group chats, and neither of you is blocked.")
        }
        .failureAlert($failure)
    }

    private func personRow(_ user: LinkUser) -> some View {
        HStack(spacing: 12) {
            AvatarView(user: user, size: 32)
            Text(user.name)
            Spacer()
            if user.id == model.inbox.me {
                Text("You").foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
    }

    private func respond(to request: IncomingFriendRequest, accept: Bool) async {
        actingRequestID = request.id
        defer { actingRequestID = nil }
        do {
            if accept {
                try await model.acceptFriendRequest(request)
            } else {
                try await model.declineFriendRequest(request)
            }
        } catch {
            failure = error.localizedDescription
        }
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
                failure = "The friend pass couldn’t be opened in Apple Wallet."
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

/// Add a friend by email (for existing Links users) or make an invite link to share.
struct InviteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var requestEmail = ""
    @State private var sendingRequest = false
    @State private var requestSent = false
    @State private var requestFailure: String?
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
                        TextField("Friend’s email", text: $requestEmail)
                            .keyboardType(.emailAddress)
                            .textContentType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("friendRequest.email")
                        Button {
                            Task { await sendRequest() }
                        } label: {
                            if sendingRequest { ProgressView() } else { Text("Send Friend Request") }
                        }
                        .disabled(sendingRequest || requestEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("friendRequest.send")
                    } header: {
                        Text("Already on Links")
                    } footer: {
                        if let requestFailure {
                            Text(requestFailure).foregroundStyle(.red)
                        } else if requestSent {
                            Text("Request sent. If they have a Links account with that email, they’ll see it under People.")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Send a friend request by email. We won’t reveal whether an account exists.")
                        }
                    }
                    Section {
                        TextField("Their email (optional)", text: $email)
                            .keyboardType(.emailAddress)
                            .textContentType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        LabeledContent("Chat", value: "Just You Two")
                            .accessibilityIdentifier("invite.chat")
                        Button {
                            Task { await create() }
                        } label: {
                            if creating { ProgressView() } else { Text("Create Invite Link") }
                        }
                        .disabled(creating)
                        .accessibilityIdentifier("createInvite")
                    } header: {
                        Text("Share an Invite Link")
                    } footer: {
                        if let failure {
                            Text(failure).foregroundStyle(.red)
                        } else {
                            Text("Starts a chat with just you two.")
                        }
                    }
                }
            }
            .navigationTitle("Add Friend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(invite == nil && !requestSent ? "Cancel" : "Done") { dismiss() }
                }
            }
        }
    }

    private func sendRequest() async {
        sendingRequest = true
        requestFailure = nil
        requestSent = false
        defer { sendingRequest = false }
        do {
            try await model.sendFriendRequest(email: requestEmail)
            requestEmail = ""
            requestSent = true
        } catch {
            requestFailure = error.localizedDescription
        }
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
