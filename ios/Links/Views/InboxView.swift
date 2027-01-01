import LinksKit
import SwiftUI

enum InboxTab: String, Hashable, Codable {
    case toWatch, watched, sent, favorites, search

    /// The tab that shows a filter's list.
    init(_ filter: InboxFilter) {
        switch filter {
        case .toWatch: self = .toWatch
        case .watched: self = .watched
        case .sent: self = .sent
        case .all: self = .search
        case .favorites: self = .favorites
        }
    }
}

struct InboxView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var searchFilter: InboxFilter = .all
    @State private var searchFilters = InboxSearchFilters()

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Queue", systemImage: "tray.full", value: .toWatch) {
                LinkListScreen(filter: .toWatch)
            }
            .badge(model.inbox.toWatch.count)

            Tab("Seen", systemImage: "checkmark.circle", value: .watched) {
                LinkListScreen(filter: .watched)
            }

            Tab("Sent", systemImage: "paperplane", value: .sent) {
                LinkListScreen(filter: .sent)
            }

            Tab("Favorites", systemImage: "star", value: .favorites) {
                LinkListScreen(filter: .favorites)
            }

            Tab(value: .search, role: .search) {
                LinkListScreen(filter: searchFilter, query: query, search: $searchFilters)
                    .searchable(text: $query, prompt: "Titles, people, notes")
                    .searchScopes($searchFilter) {
                        Text(InboxFilter.all.title).tag(InboxFilter.all)
                        Text(InboxFilter.favorites.title).tag(InboxFilter.favorites)
                    }
            }
        }
        .sheet(isPresented: $model.showAddSheet, onDismiss: { model.showTourIfNeeded() }) {
            AddLinkSheet(prefill: model.addPrefill)
        }
        .sheet(item: $model.chatSheet, onDismiss: { model.showTourIfNeeded() }) {
            ChatSheetView(sheet: $0)
        }
        .fullScreenCover(item: $model.swipeQueue, onDismiss: { model.showTourIfNeeded() }) {
            SwipeQueueView(queue: $0)
        }
        // The tour waits for the claim sheet to be gone, not just going.
        .sheet(isPresented: $model.showClaimSheet, onDismiss: { model.showTourIfNeeded() }) {
            ClaimSheet()
        }
        // Drop a link from Safari (iPad, or iPhone with drag and drop) anywhere to send it.
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            Task { await model.add(url.absoluteString) }
            return true
        }
    }
}

private struct InboxSearchFilters {
    var senderID: String?
    var date = InboxSearchDate.anyTime

    var isActive: Bool { senderID != nil || date != .anyTime }
}

private struct LinkListScreen: View {
    @Environment(AppModel.self) private var model
    @AppStorage("queueSortOrder") private var queueOrder = QueuePresentation.Order.newestFirst
    let filter: InboxFilter
    var query: String = ""
    var search: Binding<InboxSearchFilters>? = nil

    var body: some View {
        @Bindable var model = model
        let tab = search != nil ? .search : InboxTab(filter)
        let queue = tab == .toWatch
            ? QueuePresentation(model.inbox, in: model.chat, order: queueOrder, source: model.queueSource)
            : nil
        NavigationStack(path: Binding(get: { model.paths[tab] ?? [] }, set: { model.paths[tab] = $0 })) {
            LinkList(filter: filter, query: query, tab: tab, queue: queue, search: search,
                     queueOrder: $queueOrder, queueSource: $model.queueSource)
                .navigationTitle(search != nil ? InboxFilter.all.title : filter.title)
                .navigationDestination(for: Int.self) { LinkDetailView(linkID: $0) }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { ProfileButton() }
                    ToolbarItem(placement: .topBarTrailing) {
                        ActivityButton()
                    }
                    if let queue, !queue.links.isEmpty {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                model.swipeQueue = SwipeQueue(model.inbox, in: model.chat, source: model.queueSource)
                            } label: {
                                Label("Swipe Through", systemImage: "rectangle.stack")
                            }
                            .accessibilityIdentifier("swipeQueue.open")
                        }
                    }
                    // Servers from before chats have none to pick from.
                    if tab != .favorites && !model.inbox.groups.isEmpty {
                        ToolbarItem(placement: .topBarTrailing) { ChatPicker() }
                    }
                    if tab != .favorites {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                model.addPrefill = ""
                                model.showAddSheet = true
                            } label: {
                                Label("New Link", systemImage: "plus")
                            }
                            .accessibilityIdentifier("newLink")
                        }
                    }
                }
        }
    }
}

private struct ActivityButton: View {
    @Environment(AppModel.self) private var model
    @State private var showActivity = false

    var body: some View {
        Button { showActivity = true } label: {
            Image(systemName: "bell")
                .overlay(alignment: .topTrailing) {
                    if model.unreadCommentLinkCount > 0 {
                        Circle().fill(.red).frame(width: 7, height: 7)
                            .offset(x: 3, y: -3)
                    }
                }
        }
        .accessibilityLabel("Activity")
        .accessibilityValue("\(model.unreadCommentLinkCount) unread")
        .accessibilityIdentifier("activity.open")
        .sheet(isPresented: $showActivity) { ActivityScreen() }
    }
}

private struct LinkList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.calendar) private var calendar
    @State private var inviting = false
    @State private var sentWithComments = false
    let filter: InboxFilter
    let query: String
    let tab: InboxTab
    let queue: QueuePresentation?
    let search: Binding<InboxSearchFilters>?
    @Binding var queueOrder: QueuePresentation.Order
    @Binding var queueSource: QueuePresentation.Source?

    private var chat: Int? { tab == .favorites ? nil : model.chat }
    private var showsSentFilter: Bool { filter == .sent && query.isEmpty }

    var body: some View {
        if filter == .watched && query.isEmpty {
            // Eligibility can change with time even when the inbox is unchanged and no card exists yet.
            TimelineView(.everyMinute) { _ in
                list(on: ThrowbackCard.now)
            }
        } else if search != nil {
            TimelineView(.everyMinute) { context in
                list(on: context.date)
            }
        } else {
            list(on: .now)
        }
    }

    private func list(on date: Date) -> some View {
        let filters = search?.wrappedValue
        let unfilteredLinks = queue?.links ?? model.inbox.links(for: filter, in: chat, matching: query,
                                                                senderID: filters?.senderID,
                                                                sharedDuring: filters?.date.range(at: date, calendar: calendar))
        let links = showsSentFilter && sentWithComments ? unfilteredLinks.filter { $0.commentCount > 0 } : unfilteredLinks
        let copiedLinkTarget = tab == .toWatch && query.isEmpty && model.clipboardBanner.isShowing
            ? model.clipboardTargetChat : nil
        let changes = search == nil ? chat.map { model.inbox.iconChanges(in: $0) } ?? [] : []
        return List {
            if let copiedLinkTarget {
                Section {
                    clipboardBanner(to: copiedLinkTarget)
                        .listRowSeparator(.hidden)
                }
            }
            if !changes.isEmpty {
                Section {
                    ForEach(changes) { event in
                        GroupIconNotice(event: event)
                            .listRowSeparator(.hidden)
                    }
                }
            }
            Section {
                if copiedLinkTarget != nil && links.isEmpty && changes.isEmpty {
                    emptyState
                        .listRowSeparator(.hidden)
                }
                if filter == .watched && query.isEmpty,
                   !model.inbox.throwbacks(in: model.chat, now: date, minimumAge: ThrowbackCard.minimumAge).isEmpty {
                    ThrowbackCard(date: date)
                        .id(model.chat)
                        .listRowSeparator(.hidden)
                }
                ForEach(links) { link in
                    LinkRow(link: link, tab: tab)
                }
                if links.isEmpty && !changes.isEmpty {
                    emptyState.listRowSeparator(.hidden)
                }
            } header: {
                if let search {
                    SearchFilterControls(inbox: model.inbox, filters: search)
                        .listRowInsets(EdgeInsets())
                } else if let queue, !queue.sources.isEmpty || queueSource != nil {
                    queueControls(sources: queue.sources)
                        .listRowInsets(EdgeInsets())
                } else if showsSentFilter {
                    sentControls
                        .listRowInsets(EdgeInsets())
                }
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("links.\(filter.rawValue)")
        .environment(\.gestureTipsLinkID, filter == .toWatch ? links.first?.id : nil)
        .animation(.default, value: links.map(\.id))
        .refreshable { await model.refresh() }
        .overlay {
            if links.isEmpty && changes.isEmpty && copiedLinkTarget == nil { emptyState }
        }
        .sheet(isPresented: $inviting, onDismiss: { model.showTourIfNeeded() }) {
            InviteSheet()
        }
        .safeAreaInset(edge: .bottom) {
            if model.isOffline {
                Label("Offline. Showing what was here last.", systemImage: "wifi.slash")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
    }

    private func clipboardBanner(to group: LinkGroup) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Send the link you copied?")
                    .font(.subheadline.weight(.semibold))
                Text("To \(model.inbox.title(of: group))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Send") {
                Task { await model.sendClipboardLink() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isSendingClipboardLink)
            .accessibilityIdentifier("clipboardBanner.send")
            Button {
                model.dismissClipboardBanner()
            } label: {
                Image(systemName: "xmark")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("clipboardBanner.dismiss")
        }
        .padding(.leading, 12)
        .padding(.vertical, 6)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("clipboardBanner")
    }

    private func queueControls(sources: [QueuePresentation.Source]) -> some View {
        let title = queueSource.map { "Sort & Filter: \($0.title)" } ?? "Sort & Filter"
        return HStack {
            Spacer()
            Menu {
                Section("Sort Order") {
                    Picker("Sort Order", selection: $queueOrder) {
                        ForEach(QueuePresentation.Order.allCases, id: \.self) { order in
                            Text(order.title).tag(order)
                        }
                    }
                    .pickerStyle(.inline)
                }
                Section("Source") {
                    sourceButton(nil)
                    ForEach(sources, id: \.self) { source in
                        sourceButton(source)
                    }
                }
            } label: {
                Label(title, systemImage: "line.3.horizontal.decrease.circle")
                    .font(.subheadline)
                    .lineLimit(1)
            }
            .accessibilityLabel("Sort & Filter")
            .accessibilityValue("\(queueOrder.title), \(queueSource?.title ?? "All Sources")")
            .accessibilityIdentifier("queue.options")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar, ignoresSafeAreaEdges: [])
    }

    private func sourceButton(_ source: QueuePresentation.Source?) -> some View {
        let title = source?.title ?? "All Sources"
        return Button {
            queueSource = source
        } label: {
            if queueSource == source {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .accessibilityAddTraits(queueSource == source ? .isSelected : [])
    }

    private var sentControls: some View {
        HStack {
            Spacer()
            Menu {
                sentFilterButton("All", withComments: false, id: "sent.filter.all")
                sentFilterButton("With Comments", withComments: true, id: "sent.filter.withComments")
            } label: {
                Label(sentWithComments ? "With Comments" : "All",
                      systemImage: sentWithComments ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.subheadline)
            }
            .accessibilityLabel("Filter Sent")
            .accessibilityValue(sentWithComments ? "With Comments" : "All")
            .accessibilityIdentifier("sent.filter")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar, ignoresSafeAreaEdges: [])
    }

    private func sentFilterButton(_ title: String, withComments: Bool, id: String) -> some View {
        Button {
            sentWithComments = withComments
        } label: {
            if sentWithComments == withComments {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .accessibilityAddTraits(sentWithComments == withComments ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private var emptyState: some View {
        if let search, search.wrappedValue.isActive {
            ContentUnavailableView {
                Label("No Matching Links", systemImage: "magnifyingglass")
            } description: {
                Text("Try another sender, date, or search term.")
            } actions: {
                Button("Clear Filters") { search.wrappedValue = InboxSearchFilters() }
                    .buttonStyle(.borderedProminent)
            }
        } else if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if tab == .toWatch, let queueSource {
            ContentUnavailableView {
                Label("No Links from \(queueSource.title)", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("Choose another source or show the whole queue.")
            } actions: {
                Button("Show All Sources") { self.queueSource = nil }
                    .buttonStyle(.borderedProminent)
            }
        } else if showsSentFilter && sentWithComments {
            ContentUnavailableView {
                Label("No Sent Links With Comments", systemImage: "bubble.left")
            } description: {
                Text("Sent links will appear here once they have comments.")
            } actions: {
                Button("Show All Sent Links") { sentWithComments = false }
                    .buttonStyle(.borderedProminent)
            }
        } else if filter == .favorites {
            ContentUnavailableView("No Favorites Yet", systemImage: "star",
                                   description: Text("Star a link to save it here. Only you can see your favorites."))
        } else if let group = model.inbox.group(chat), model.inbox.links(in: group.id).isEmpty {
            ContentUnavailableView {
                Label("Nothing in \(model.inbox.title(of: group)) Yet", systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text("Links sent to this chat show up here.")
            } actions: {
                Button("New Link") { model.showAddSheet = true }
                    .buttonStyle(.borderedProminent)
            }
        } else if model.inbox.groups.isEmpty && model.inbox.links.isEmpty {
            ContentUnavailableView {
                Label("No Chats Yet", systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text("Add a friend to start sharing links.")
            } actions: {
                Button("Add Friend") { inviting = true }
                    .buttonStyle(.borderedProminent)
            }
        } else if model.inbox.links.isEmpty {
            ContentUnavailableView {
                Label("No Links Yet", systemImage: "film.stack")
            } description: {
                Text("Share any link to Links from another app, or tap + to paste one.")
            } actions: {
                Button("New Link") { model.showAddSheet = true }
                    .buttonStyle(.borderedProminent)
                if !Onboarding.shared.hasOpenedShareExtension {
                    Button("Add Links to Your Share Sheet") { model.startTour(at: .shareSheet) }
                }
            }
        } else {
            switch filter {
            case .toWatch:
                ContentUnavailableView("All Caught Up", systemImage: "checkmark.circle",
                                       description: Text("You've seen everything you were sent."))
            case .watched:
                ContentUnavailableView("Nothing Seen Yet", systemImage: "popcorn",
                                       description: Text("Links you've seen show up here."))
            case .sent:
                ContentUnavailableView("Nothing Sent Yet", systemImage: "paperplane",
                                       description: Text("Links you share show up here, with who's seen them."))
            case .all, .favorites:
                ContentUnavailableView("No Links Yet", systemImage: "film.stack")
            }
        }
    }
}

private struct SearchFilterControls: View {
    let inbox: InboxState
    @Binding var filters: InboxSearchFilters

    var body: some View {
        let senders = inbox.searchSenders
        let anySender = InboxSearchSender.unfilteredLabel
        let sender = filters.senderID.map { id in
            if let label = senders.first(where: { $0.id == id })?.label { return label }
            let name = inbox.name(of: id)
            return name == anySender ? "\(name) (\(id.suffix(6)))" : name
        } ?? anySender
        HStack {
            Menu {
                Picker("Sender", selection: $filters.senderID) {
                    Text(anySender).tag(String?.none)
                    ForEach(senders) { sender in
                        Text(sender.label).tag(String?.some(sender.id))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(sender, systemImage: "person")
            }
            .accessibilityLabel("Sender")
            .accessibilityValue(sender)
            .accessibilityIdentifier("search.sender")

            Menu {
                Picker("Date Shared", selection: $filters.date) {
                    ForEach(InboxSearchDate.allCases, id: \.self) { date in
                        Text(date.title).tag(date)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(filters.date.title, systemImage: "calendar")
            }
            .accessibilityLabel("Date Shared")
            .accessibilityValue(filters.date.title)
            .accessibilityIdentifier("search.date")

            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar, ignoresSafeAreaEdges: [])
    }
}
