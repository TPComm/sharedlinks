import LinksKit
import SwiftUI

struct ShareComposeView: View {
    @Bindable var model: ShareModel
    @FocusState private var noteFocused: Bool

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Links")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if case .duplicate = model.phase {
                            Button("Done") { model.finish() }
                        } else {
                            Button("Cancel", role: .cancel) { model.cancel() }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Send") {
                            noteFocused = false
                            Task { await model.send() }
                        }
                        .disabled(model.phase != .ready && model.phase != .practice && !isFailed || model.needsChat)
                        .accessibilityIdentifier("share.send")
                    }
                }
        }
        .tint(Color.linksAccent) // extensions don't get the app's AccentColor asset
        .overlay { resultOverlay }
        .sensoryFeedback(.success, trigger: model.phase) { _, new in new == .sent || new == .practiceSent }
    }

    private var isPractice: Bool { model.phase == .practice || model.phase == .practiceSent }

    private var isFailed: Bool {
        if case .failed = model.phase { return true }
        return false
    }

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
        default:
            Form {
                if isPractice {
                    // The tour's practice link gets the real compose screen, so the first send
                    // someone sees here is how every send looks: preview, note, Send.
                    Section {
                        Label {
                            Text("You found Links. This is how you send any link: add a note if you like, then tap **Send**. It's a practice link, so nothing goes to anyone.")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.linksAccent)
                        }
                        .font(.subheadline)
                        .accessibilityIdentifier("share.practiceIntro")
                    }
                }
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        if isPractice {
                            BrandMarkIcon(size: 60)
                                .frame(width: 60, height: 80)
                        } else {
                            ThumbnailImage(platform: model.platform, image: model.image)
                                .frame(width: 60, height: 80)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(isPractice ? "Practice Link" : model.title ?? model.platform.noun)
                                .font(.headline)
                                .lineLimit(3)
                            Text(isPractice ? "Practice only" : model.url?.host() ?? "")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                // The practice send goes nowhere, so it has no chat to pick.
                if !isPractice, let snapshot = model.snapshot, !snapshot.groups.isEmpty {
                    Section {
                        Picker("Chat", selection: $model.groupID) {
                            if model.groupID == nil { Text("Choose a Chat").tag(Int?.none) }
                            ForEach(snapshot.groups) { group in
                                Text(snapshot.destinationTitle(of: group)).tag(Int?.some(group.id))
                            }
                        }
                        .accessibilityIdentifier("share.chat")
                    }
                }
                Section {
                    TextField("Add a note (optional)", text: $model.note, axis: .vertical)
                        .lineLimit(1...5)
                        .focused($noteFocused)
                        .accessibilityIdentifier("share.note")
                } footer: {
                    if !model.recipients.isEmpty {
                        let names = LinkFormat.names(model.recipients)
                        Text(isPractice ? "A real link goes to \(names)." : "Goes to \(names).")
                    }
                }
                if case .failed(let message) = model.phase {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .disabled(model.phase == .sending || model.phase == .practiceSent || isDuplicate)
        }
    }

    @ViewBuilder private var resultOverlay: some View {
        switch model.phase {
        case .sending:
            ProgressView().controlSize(.large)
        case .sent:
            ResultBadge(symbol: "checkmark.circle.fill", title: "Sent", subtitle: nil)
        case .practiceSent:
            ResultBadge(symbol: "checkmark.circle.fill", title: "That's It",
                        subtitle: "A real link and its note would be in your friends' Queue tab now.")
                .onTapGesture { model.finishPractice() }
        case .duplicate(_, let message):
            Button(action: model.queueDuplicate) {
                ResultBadge(symbol: "checkmark.circle", title: "Already in Links",
                            subtitle: "\(message) Tap, then switch to Links to view it.")
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("share.openExistingLink")
        default:
            EmptyView()
        }
    }

    private var isDuplicate: Bool {
        if case .duplicate = model.phase { return true }
        return false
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
