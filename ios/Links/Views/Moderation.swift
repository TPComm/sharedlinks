import LinksKit
import SwiftUI

/// Report… and Block <name>… for someone else's link, in its row's menu and on its page.
struct LinkModerationButtons: View {
    @Environment(AppModel.self) private var model
    let link: SharedLink
    @Binding var reporting: Bool
    @Binding var blocking: Bool

    var body: some View {
        Button("Report…", systemImage: "exclamationmark.bubble") { reporting = true }
        if model.inbox.canBlock(link.addedBy) {
            Button("Block \(model.inbox.name(of: link.addedBy))…", systemImage: "hand.raised") { blocking = true }
        }
    }
}

extension View {
    /// The Report reasons and the Block confirmation that LinkModerationButtons open. `perform` runs
    /// the chosen action: at once from a row, after going back from a link's page.
    func linkModeration(_ link: SharedLink, reporting: Binding<Bool>, blocking: Binding<Bool>,
                        perform: @escaping (@escaping @MainActor () async -> Void) -> Void) -> some View {
        modifier(LinkModeration(link: link, reporting: reporting, blocking: blocking, perform: perform))
    }
}

private struct LinkModeration: ViewModifier {
    @Environment(AppModel.self) private var model
    let link: SharedLink
    @Binding var reporting: Bool
    @Binding var blocking: Bool
    let perform: (@escaping @MainActor () async -> Void) -> Void

    func body(content: Content) -> some View {
        let sender = model.inbox.user(link.addedBy)
        let name = model.inbox.name(of: link.addedBy)
        content
            .confirmationDialog("Report this \(link.platform.noun.lowercased())?", isPresented: $reporting,
                                titleVisibility: .visible) {
                ForEach(ReportReason.allCases) { reason in
                    Button(reason.title) {
                        let link = link
                        perform { await model.report(link, reason: reason) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It's hidden for you, and whoever runs Links gets your report. \(name) isn't told.")
            }
            .alert("Block \(name)?", isPresented: $blocking) {
                if let sender {
                    Button("Block", role: .destructive) {
                        perform { await model.block(sender, alsoReport: false) }
                    }
                    Button("Block and Report", role: .destructive) {
                        perform { await model.block(sender, alsoReport: true) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You won't see their links, reactions or comments. They aren't told. You can unblock them from your profile.")
            }
    }
}

struct PersonSheet: View {
    @Environment(AppModel.self) private var model
    let person: LinkUser
    let onMessage: @MainActor () -> Void
    let finish: @MainActor (@escaping @MainActor () -> Void) -> Void
    @State private var reporting = false
    @State private var blocking = false

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    AvatarView(user: person, size: 56)
                    Text(person.name).font(.title2.bold())
                }
                .accessibilityAddTraits(.isHeader)
            }
            Section {
                if model.inbox.directChat(with: person.id) != nil {
                    Button("Message", systemImage: "bubble.left") { finish(onMessage) }
                        .accessibilityIdentifier("personSheet.message")
                }
                Button("Report…", systemImage: "exclamationmark.bubble") { reporting = true }
                    .accessibilityIdentifier("personSheet.report")
                if model.inbox.canBlock(person.id) {
                    Button("Block…", systemImage: "hand.raised") { blocking = true }
                        .accessibilityIdentifier("personSheet.block")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .confirmationDialog("Report \(person.name)?", isPresented: $reporting, titleVisibility: .visible) {
            ForEach(ReportReason.allCases) { reason in
                Button(reason.title) {
                    finish { Task { await model.report(person: person, reason: reason) } }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Whoever runs Links gets your report. \(person.name) isn't told.")
        }
        .alert("Block \(person.name)?", isPresented: $blocking) {
            Button("Block", role: .destructive) { block(alsoReport: false) }
            Button("Block and Report", role: .destructive) { block(alsoReport: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You won't see their links, reactions or comments. They aren't told. You can unblock them from your profile.")
        }
    }

    private func block(alsoReport: Bool) {
        finish { Task { await model.block(person, alsoReport: alsoReport) } }
    }
}

extension View {
    func personSheet(_ person: Binding<LinkUser?>, onMessage: (@MainActor (String) -> Void)? = nil) -> some View {
        modifier(PersonSheetPresentation(person: person, onMessage: onMessage))
    }
}

private struct PersonSheetPresentation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var person: LinkUser?
    let onMessage: (@MainActor (String) -> Void)?
    @State private var afterDismiss: (@MainActor () -> Void)?

    func body(content: Content) -> some View {
        content.background {
            Color.clear.sheet(item: $person, onDismiss: {
                let action = afterDismiss
                afterDismiss = nil
                action?()
            }) { person in
                PersonSheet(person: person) {
                    if let onMessage { onMessage(person.id) }
                    else { model.openDirectChat(with: person.id) }
                } finish: { action in
                    afterDismiss = action
                    self.person = nil
                }
            }
        }
    }
}

/// Profile → Blocked People: everyone I've blocked, each with Unblock.
struct BlockedPeopleList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.inbox.blockedPeople.isEmpty {
                ContentUnavailableView("No One Blocked", systemImage: "hand.raised",
                                       description: Text("Tap someone in a chat or in People, or long-press one of their links, then choose Block."))
            } else {
                List {
                    Section {
                        ForEach(model.inbox.blockedPeople) { person in
                            HStack(spacing: 12) {
                                AvatarView(user: person, size: 36)
                                Text(person.name)
                                Spacer()
                                Button("Unblock") { Task { await model.unblock(person) } }
                                    .buttonStyle(.bordered)
                                    .accessibilityIdentifier("unblock.\(person.id)")
                            }
                        }
                    } footer: {
                        Text("You don't see their links, reactions or comments. They aren't told.")
                    }
                }
            }
        }
        .navigationTitle("Blocked People")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// "Contact Support" in the profile, with the address under it. Copies the address when
/// nothing can open it (no Mail app set up).
struct ContactSupportButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let url: URL

    var body: some View {
        let address = LinksConfig.supportAddress(url)
        Button {
            openURL(url) { opened in
                guard !opened else { return }
                UIPasteboard.general.string = address
                model.toast = "Copied \(address)"
            }
        } label: {
            Label {
                Text("Contact Support").foregroundStyle(Color.primary)
            } icon: {
                Image(systemName: "envelope")
            }
            Text(address)
        }
    }
}
