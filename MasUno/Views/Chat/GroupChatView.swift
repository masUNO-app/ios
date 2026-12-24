import SwiftUI

/// Figma: "Group chat" (341:1791 and one per sport; SPEC §7.6.9, §7.7.3, Appendix A). A band in
/// the sport's color with faint court lines, the pinned card, system rows from `game_activity`
/// (joins as a "+1" pill) and, when `chat_enabled` is on, messages and a composer (E26): theirs
/// on white, yours in the sport's color. With it off, this is the read-only hub (N14).
struct GroupChatView: View {
    @Environment(GameStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let eventID: UUID

    @State private var viewModel: ChatViewModel
    @State private var showsWhoIsGoing = false
    @State private var editsMeetUp = false
    @State private var reportTarget: ReportSubject?
    @State private var blockTarget: PersonSummary?
    @State private var infoTarget: ChatMessage?
    @State private var showsGIFs = false
    @State private var position = ScrollPosition(edge: .bottom)
    /// The timeline is visible, so incoming messages can be announced and its reading anchor tracked.
    @State private var hasShownLatest = false
    @State private var loadedEmpty = false
    @State private var followsLatest = true
    @State private var isUserScrolling = false
    /// The side of the fold the timeline's rows keep to; nil when the screen is flat.
    @State private var timelinePane: ClosedRange<CGFloat>?

    private static let bottomID = "chat-bottom"

    /// Only navigation metadata survives privacy revalidation; never cached message text.
    private struct ReadingAnchor {
        let session: UUID
        let id: String
        let date: Date
    }
    @State private var readingAnchor: ReadingAnchor?

    private struct ScrollMetrics: Equatable {
        let nearBottom: Bool
        let viewportHeight: CGFloat

        init(_ geometry: ScrollGeometry) {
            nearBottom = geometry.visibleRect.maxY >= geometry.contentSize.height - 80
            viewportHeight = (geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom).rounded()
        }
    }
    @State private var viewportHeight: CGFloat = 0

    private struct ScrollRequest: Hashable {
        let ready: Bool
        let lastID: String?
        let viewportHeight: CGFloat
        let followsLatest: Bool
        let userScrolling: Bool
    }

    private struct Lifecycle: Hashable {
        let active: Bool
        let messaging: Bool
        let session: UUID
        let privacyRevision: Int
    }

    /// What the timeline's first load ran for. A new privacy revision (every return to the app) or
    /// session starts the wait again.
    private struct LoadKey: Hashable {
        let session: UUID
        let privacyRevision: Int
        let messaging: Bool
    }
    /// The key the game, its people and its activity last finished loading for.
    @State private var loadedFor: LoadKey?
    @FocusState private var composerIsFocused: Bool
    @Environment(\.barLayout) private var barLayout

    /// How far the sport band reaches down from the top of the screen.
    private static let bandHeight: CGFloat = 175
    /// Just under the title and its subtitle when the bar is at the side.
    private static let titleBottom: CGFloat = 68

    init(eventID: UUID) {
        self.eventID = eventID
        _viewModel = State(initialValue: ChatViewModel(gameID: eventID))
    }

    private var loadKey: LoadKey {
        LoadKey(session: store.sessionID, privacyRevision: store.privacyRevision, messaging: store.isChatEnabled)
    }

    /// Everything the timeline shows is current: the game, its activity and, with messaging on, the
    /// latest page of messages, or its failure, so being offline never leaves a spinner. Until then
    /// the timeline waits behind one loading state instead of filling in piece by piece (empty, then
    /// system rows, then messages). The privacy guards still clear and re-check everything on a new
    /// revision; this only decides when the result is shown.
    private var isTimelineReady: Bool {
        guard loadedFor == loadKey else { return false }
        guard store.isChatEnabled else { return true }
        if viewModel.hasLoaded { return true }
        if case .failed = viewModel.state { return true }
        return false
    }

    var body: some View {
        // Read once: each lookup filters against blocked people.
        let event = store.game(eventID)
        return Group {
            if let event, event.isGoing, !store.isGuest {
                content(event)
            } else if event == nil, !store.isMissing(eventID), !store.isOffline {
                ProgressView()
                    .accessibilityLabel(Text("Loading chat"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
            } else if event == nil, store.isOffline {
                RetryCard(message: "Couldn't load this plan.") { await store.loadGame(eventID) }
                    .padding(.horizontal, Theme.gutter)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
            } else {
                ContentUnavailableView("This chat isn't available.", systemImage: "bubble.left.and.bubble.right")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
            }
        }
        // Cached navigation can outlive membership. Clear the model even when its content
        // has disappeared, and fence old network responses before they can restore messages.
        .onChange(of: store.privacyRevision, initial: true) { _, _ in viewModel.synchronize(in: store) }
        .onChange(of: event?.isGoing) { _, going in
            viewModel.synchronize(in: store)
            if going != true {
                readingAnchor = nil
                followsLatest = true
            }
        }
        .onChange(of: store.sessionID) { _, _ in
            readingAnchor = nil
            followsLatest = true
        }
        .task(id: eventID) {
            // A notification can open a chat that is absent from the cached lists.
            // Do not depend on the detail screen underneath becoming visible first.
            if store.game(eventID) == nil { await store.loadGame(eventID) }
        }
    }

    private func content(_ event: Game) -> some View {
        let state = event.status()
        let activity = store.activity(of: eventID)
        let rows = store.isChatEnabled ? viewModel.rows(in: store, activity: activity) : activity.map(ChatViewModel.Row.activity)
        let lastJoin = Self.latestJoin(in: activity)
        let newest = Self.newestMessage(in: rows)
        let names = mentionNames()
        let ready = isTimelineReady

        let chat = VStack(spacing: 0) {
            messageList(event, rows: rows, names: names, lastJoin: lastJoin, ready: ready)
                .safeAreaInset(edge: .top, spacing: 0) {
                    pinnedCard(event, state: state)
                        .background(alignment: .top) { bandCover(event) }
                }
            if store.isChatEnabled { bottomBar(event) }
        }
        .background { band(event) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { chatToolbar(event) }
        // The bar sits on the band's sport color, so its title, buttons and glass stay light in
        // dark mode, with ink on the band as everywhere else.
        .toolbarColorScheme(.light, for: .navigationBar)
        .sheet(isPresented: $showsWhoIsGoing) { WhoIsGoingSheet(eventID: eventID) }
        .sheet(isPresented: $editsMeetUp) { WhereToMeetSheet(event: event) }
        .sheet(item: $reportTarget) { ReportSheet(target: $0) }
        .sheet(item: $infoTarget) { MessageInfoSheet(message: $0, viewModel: viewModel) }
        .sheet(isPresented: $showsGIFs) {
            GIFPicker { gif in
                viewModel.send(gif, in: store)
                followLatest()
            }
        }
        .dialog(isPresented: $viewModel.asksForRules, isDismissable: false) {
            ChatRulesDialog(gameTitle: event.title) { agreed in
                if agreed {
                    Task { await viewModel.acceptRules(in: store) }
                } else {
                    dismiss()
                }
            }
        }
        .blockDialog($blockTarget)
        .refreshable { await load(includeMessages: true) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                AppGroupStore.openChatID = eventID.uuidString
                PushNotificationService.clearDelivered(thread: "chat:\(eventID.uuidString)")
            } else if AppGroupStore.openChatID == eventID.uuidString {
                AppGroupStore.openChatID = nil
            }
        }
        .onDisappear {
            if AppGroupStore.openChatID == eventID.uuidString { AppGroupStore.openChatID = nil }
        }
        .task(id: Lifecycle(active: scenePhase == .active, messaging: store.isChatEnabled, session: store.sessionID, privacyRevision: store.privacyRevision)) {
            guard scenePhase == .active else { return }
            let session = store.sessionID
            let privacy = store.privacyRevision
            await load(includeMessages: false)
            guard !Task.isCancelled, store.sessionID == session, store.privacyRevision == privacy else { return }
            guard store.game(eventID)?.isGoing == true else { return }
            // History must be reauthorized before restoring its anchor. A normal opening still
            // shows the first page as soon as it arrives, without waiting for its read receipt.
            if store.isChatEnabled, !followsLatest, let anchor = readingAnchor, anchor.session == session {
                await viewModel.reload(in: store)
                await viewModel.restoreHistory(through: anchor.date, in: store)
            }
            guard !Task.isCancelled, store.sessionID == session, store.privacyRevision == privacy,
                  let current = store.game(eventID), current.isGoing else { return }
            loadedFor = LoadKey(session: session, privacyRevision: privacy, messaging: store.isChatEnabled)
            if store.isChatEnabled, current.isChatOpen(), let profile = store.profile, profile.chatRulesAcceptedAt == nil {
                viewModel.asksForRules = true
            }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await viewModel.open(in: store) }
                group.addTask { await viewModel.poll(in: store) }
            }
        }
        // One owner for scroll commands. Keyboard/composer layout changes are coalesced, and
        // lazy-stack height estimates never cause another correction or restart an animation.
        .task(id: ScrollRequest(ready: ready, lastID: rows.last?.id,
                                viewportHeight: viewportHeight, followsLatest: followsLatest,
                                userScrolling: isUserScrolling)) {
            guard ready else {
                hasShownLatest = false
                return
            }
            let restoresPosition = !hasShownLatest
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            guard !Task.isCancelled, !isUserScrolling else { return }
            if followsLatest {
                // Opening the chat goes to the bottom edge: on iOS 18 a jump to the bottom row's
                // id across a lazy stack that isn't laid out yet could stop short, and the chat
                // opened above the latest message. Once shown, the row's id keeps the last bubble
                // beside the composer.
                if restoresPosition {
                    position.scrollTo(edge: .bottom)
                } else {
                    position.scrollTo(id: Self.bottomID, anchor: .bottom)
                }
            } else if restoresPosition, let anchor = readingAnchor, anchor.session == store.sessionID {
                // A deleted/blocked row must not be restored. Use the nearest surviving row.
                let readable = rows.filter { if case .day = $0 { false } else { true } }
                if let target = readable.first(where: { $0.id == anchor.id })
                    ?? readable.first(where: { $0.date >= anchor.date }) ?? readable.last {
                    position.scrollTo(id: target.id, anchor: .top)
                }
            }
            hasShownLatest = true
        }
        // An empty chat has no newest message to compare with, so remember that it loaded empty.
        .onChange(of: viewModel.state) {
            if viewModel.state == .loaded { loadedEmpty = newest == nil }
        }
        .onChange(of: newest) { old, new in
            defer { if new != nil { loadedEmpty = false } }
            guard let new, Self.announces(new, after: old, shownLatest: hasShownLatest,
                                          loadedEmpty: loadedEmpty, myID: store.profile?.id) else { return }
            Announce.post(String.app("\(new.sender.displayName): \(new.body)"))
        }
        #if DEBUG
        return debugHooks(chat)
        #else
        return chat
        #endif
    }

    /// The timeline, empty under one loading state until it's ready. Its rows wait for `ready`, so
    /// geometry corrections never run against a half-built timeline, but the scroll view is there
    /// from the start: the navigation bar attaches to it, and one inserted just after the push made
    /// the bar rebuild its items (the title, bell and faces blinked out and faded back).
    private func messageList(_ event: Game, rows: [ChatViewModel.Row], names: [UUID: String], lastJoin: UUID?,
                             ready: Bool) -> some View {
        timeline(event, rows: ready ? rows : [], names: names, lastJoin: lastJoin, ready: ready)
            .overlay {
                if !ready {
                    ProgressView()
                        .accessibilityLabel(Text("Loading chat"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
    }

    /// The conversation and how it follows the newest message. Split out of `content(_:)` so each
    /// part type-checks in reasonable time on older compilers (the iOS 18 job).
    private func timeline(_ event: Game, rows: [ChatViewModel.Row], names: [UUID: String], lastJoin: UUID?,
                          ready: Bool) -> some View {
        let runEnds = ChatViewModel.runEnds(in: rows)
        // The stack spans the whole scroll view, and each row keeps to the column. Keeping the
        // chat at its bottom edge lines the stack up with the leading edge, so a narrower stack
        // jumped sideways when a reaction or a read receipt changed a row's height (1.2).
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                if ready, store.isChatEnabled { olderMessages.timelineColumn(timelinePane) }
                ForEach(rows) { row in
                    rowView(row, in: event, lastJoin: lastJoin, names: names, endsRun: runEnds.contains(row.id))
                        .timelineColumn(timelinePane)
                }
                Color.clear.frame(height: 1).id(Self.bottomID)
            }
            .scrollTargetLayout()
            .padding(.vertical, 12)
        }
        .onGeometryChange(for: ClosedRange<CGFloat>?.self) { $0.foldPane } action: { timelinePane = $0 }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .defaultScrollAnchor(followsLatest ? .bottom : .top, for: .sizeChanges)
        .scrollDisabled(!ready)
        .onScrollPhaseChange { _, phase in
            isUserScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
        }
        .onScrollGeometryChange(for: ScrollMetrics.self) { ScrollMetrics($0) } action: { _, metrics in
            viewportHeight = metrics.viewportHeight
            guard ready, isUserScrolling else { return }
            followsLatest = metrics.nearBottom
            if metrics.nearBottom { readingAnchor = nil }
        }
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.5) { ids in
            guard ready, hasShownLatest || isUserScrolling, !followsLatest else { return }
            let visible = Set(ids)
            if let row = rows.first(where: {
                if case .day = $0 { return false }
                return visible.contains($0.id)
            }) {
                readingAnchor = ReadingAnchor(session: store.sessionID, id: row.id, date: row.date)
            }
        }
        .onChange(of: viewModel.pending) { old, new in
            if let error = ChatViewModel.newFailure(from: old, to: new) {
                Announce.post(ChatViewModel.failureText(error), priority: .high)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func followLatest() {
        followsLatest = true
        readingAnchor = nil
    }

    @ToolbarContentBuilder
    private func chatToolbar(_ event: Game) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(verbatim: event.title)
                    .font(.rounded(.headline, .bold))
                Text(verbatim: subtitle(event))
                    .font(.rounded(.caption))
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            // One stop, without the emoji next to the sport's name (A11Y-11).
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(event.title), \(event.activity.name), \(goingLine(event).joined(separator: ", "))"))
            // The bar keeps its text small; a long press shows the title big (A11Y-24).
            .accessibilityShowsLargeContentViewer { Text(verbatim: event.title) }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(event.chatMuted ? "Unmute chat" : "Mute chat", systemImage: event.chatMuted ? "bell.slash" : "bell") {
                Task { await store.setChatMuted(event.id, muted: !event.chatMuted) }
            }
            .labelStyle(.iconOnly)
            .tint(.black)
        }
        .appSharedBackgroundVisibility(.visible)
        ToolbarItem(placement: .topBarTrailing) {
            Button { showsWhoIsGoing = true } label: {
                let people = store.lineup(for: event)
                TokenStack(
                    people: Array(people.people.prefix(3)),
                    extra: event.goingCount - min(people.people.count, 3),
                    maxVisible: 3, size: 30, ring: 2
                )
            }
            .accessibilityLabel("Who's going")
            .accessibilityShowsLargeContentViewer { Label("Who's going", systemImage: "person.2") }
        }
        .appSharedBackgroundVisibility(.hidden)
    }

    /// "5 going", and "2 active now" while people who share it have the app open (1.2).
    private func goingLine(_ event: Game) -> [String] {
        let active = store.members(of: eventID).filter { $0.isActive() }.count
        return [String.app("\(event.goingCount) going")] + (active == 0 ? [] : [String.app("\(active) active now")])
    }

    /// "🏐 Volleyball · 5 going", or "🏐 2 active now": the bar hasn't room for
    /// more, and the faces beside it show how many are going.
    private func subtitle(_ event: Game) -> String {
        let going = goingLine(event)
        return "\(event.activity.emoji) \(going.count > 1 ? going[1] : "\(event.activity.name) · \(going[0])")"
    }

    #if DEBUG
    /// Test and screenshot hooks.
    private func debugHooks(_ content: some View) -> some View {
        content
        .overlay(alignment: .topLeading) {
            // Toolbar items don't expose an accessibility value on iOS 27, so the UI tests read the
            // newest message from here.
            if UserDefaults.standard.bool(forKey: "chatScrollUITest") {
                Color.clear
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityIdentifier("chat-test-latest")
                    .accessibilityLabel(Text(verbatim: "\(viewModel.messages.count) messages"))
                    .accessibilityValue(Text(verbatim: viewModel.messages.last?.body ?? ""))
            }
        }
        .toolbar {
            if UserDefaults.standard.bool(forKey: "chatScrollUITest"), let backend = store.chat as? MockBackend {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String("Receive test message"), systemImage: "arrow.down.message") {
                        backend.now += 1
                        backend.receiveMessage(from: MockFixtures.sam, in: eventID, body: "New live message")
                        backend.now += 1 // A subsequent send is newer even with the frozen test clock.
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("chat-test-receive")
                }
            }
        }
        .onAppear {
            if UserDefaults.standard.string(forKey: "screen") == "meetup" { editsMeetUp = true }
            // `-screen chat-mention`: "@" typed, so the people to mention show above the field.
            if UserDefaults.standard.string(forKey: "screen") == "chat-mention" { viewModel.draft = "@" }
            if UserDefaults.standard.string(forKey: "screen") == "chat-gifs" { showsGIFs = true }
            // `-chatDraft "…"`: a typed draft, for screenshots of the send button ready to send.
            if let draft = UserDefaults.standard.string(forKey: "chatDraft") { viewModel.draft = draft }
        }
    }
    #endif

    private func load(includeMessages: Bool) async {
        let session = store.sessionID
        let privacy = store.privacyRevision
        await store.loadGame(eventID)
        guard !Task.isCancelled, store.sessionID == session, store.privacyRevision == privacy,
              store.game(eventID)?.isGoing == true else {
            viewModel.synchronize(in: store)
            return
        }
        async let attendees: Void = store.loadAttendees(eventID)
        async let activity: Void = store.loadActivity(eventID)
        if includeMessages, store.isChatEnabled { await viewModel.reload(in: store) }
        _ = await (attendees, activity)
    }

    // MARK: Band and pinned card

    /// The sport's color across the top, with the top of its court drawn faintly, over the page.
    private func band(_ event: Game) -> some View {
        VStack(spacing: 0) {
            bandArt(event)
            Theme.surface2
        }
        .ignoresSafeArea()
    }

    /// The band again, in front of the messages, from the top edge to the bottom of the pinned
    /// card. With the navigation bar in the side bar, nothing else covers the strip above the
    /// card, so messages scrolled up would show through it. Drawn in the same space as `band`, so
    /// the two line up exactly.
    private func bandCover(_ event: Game) -> some View {
        bandArt(event)
            .frame(maxHeight: .infinity, alignment: .top)
            .clipped()
            .ignoresSafeArea()
            // Clipping the decoration doesn't clip its hit region. Its full-height court art
            // otherwise intercepts taps on the first timeline row, including Earlier messages.
            .allowsHitTesting(false)
    }

    private func bandArt(_ event: Game) -> some View {
        event.activity.color
            .overlay(alignment: .top) {
                GeometryReader { geo in
                    // Stops growing at the court headers' width, so a wide screen doesn't blow
                    // the net line up across the band. The art centers itself in the width.
                    let court = event.activity.court
                    let scale = min(geo.size.width, CourtHeader.maxWidth) / CourtArt.designWidth * 1.05
                    CourtArt(kind: court, scale: scale)
                        .frame(height: 400)
                        // With the bar at the side (iPhone Duo) the title sits higher, right where
                        // the lines would be: the court starts just under it instead.
                        .offset(y: barLayout.isVertical ? Self.titleBottom - CourtArt.top(of: court) * scale : -44)
                        .opacity(0.45)
                }
            }
            .frame(height: Self.bandHeight)
            .clipped()
    }

    private func pinnedCard(_ event: Game, state: GameStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(verbatim: EventFormat.dayAndTime(event.startsAt))
            } icon: {
                Image(systemName: "calendar").accessibilityHidden(true)
            }
            Label {
                Text(verbatim: event.placeLabel(viewerCampus: store.campus?.shortName))
            } icon: {
                if event.place.isVirtual {
                    Image(systemName: "globe").accessibilityHidden(true)
                } else {
                    PlaceIcon(size: 16)
                }
            }
            // Online, there's no spot to meet at.
            if !event.place.isVirtual {
            HStack(alignment: .center) {
                Label {
                    Text(event.meetPoint ?? String.app("No meet-up spot yet"))
                        .fontWeight(.bold)
                } icon: {
                    Image(systemName: "flag").accessibilityHidden(true)
                }
                Spacer(minLength: 8)
                if state == .hosting {
                    Button("Edit") { editsMeetUp = true }
                        .pill(.secondary, expands: false, size: .small)
                        .accessibilityLabel(Text("Edit meet-up spot"))
                        .accessibilityInputLabels([Text("Edit")])
                }
            }
            }
        }
        .font(.rounded(.footnote))
        .foregroundStyle(Theme.ink)
        .labelStyle(IconRowLabelStyle(iconWidth: 16, spacing: 10))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.separator))
        .shadow(color: Theme.shadowInk.opacity(0.06), radius: 6, y: 2)
        .padding(.horizontal, 15)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .foldColumn()
    }

    // MARK: Timeline

    @ViewBuilder
    private var olderMessages: some View {
        if case .failed = viewModel.state {
            RetryCard(message: "Couldn't load messages.") { await viewModel.reload(in: store) }
        } else if viewModel.refreshError != nil {
            RetryCard(message: "Couldn't refresh messages.") { await viewModel.reload(in: store) }
        } else if viewModel.hasOlder {
            Button("Earlier messages") { Task { await viewModel.loadOlder(in: store) } }
                .pill(.quiet, expands: false, size: .small)
                .disabled(viewModel.isLoadingOlder)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func rowView(_ row: ChatViewModel.Row, in event: Game, lastJoin: UUID?, names: [UUID: String], endsRun: Bool) -> some View {
        switch row {
        case .day(let date):
            Text(EventFormat.day(date))
                .font(.rounded(.caption, .bold))
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Theme.separator, in: .capsule)
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
        case .activity(let entry):
            // One pill, for the newest join: a long run of them would bury the conversation.
            if entry.id == lastJoin {
                joinPill(entry, in: event)
            } else {
                systemRow(entry)
            }
        case .message(let message, let showsSender):
            if message.sender.id == store.profile?.id {
                ownMessage(message.body, message: message, mentions: message.mentions, names: names, color: event.activity.color,
                           time: endsRun ? message.createdAt : nil, sentAt: message.createdAt, startsRun: showsSender)
            } else {
                theirMessage(message, names: names, showsSender: showsSender, isHost: message.sender.id == event.host.id)
            }
        case .pending(let pending):
            pendingMessage(pending, names: names, color: event.activity.color)
        }
    }

    /// Display names for the mentions in this chat: the game's people and you.
    private func mentionNames() -> [UUID: String] {
        var names = Dictionary(store.attendees(of: eventID).map { ($0.id, $0.person.displayName) },
                               uniquingKeysWith: { first, _ in first })
        if let me = store.profile?.summary { names[me.id] = me.displayName }
        return names
    }

    /// A message's text with its mentions in bold; a mention of you also in the accent color.
    /// VoiceOver reads the plain text from the bubble's label.
    private func messageText(_ body: String, mentions: [UUID], names: [UUID: String]) -> Text {
        guard !mentions.isEmpty else { return Text(verbatim: body) }
        var text = AttributedString()
        var cursor = body.startIndex
        for match in Mention.ranges(in: body, mentions: mentions, names: names, me: store.profile?.id) {
            text += AttributedString(String(body[cursor..<match.range.lowerBound]))
            var name = AttributedString(String(body[match.range]))
            name.font = .rounded(.callout, .bold)
            if match.isMe { name.foregroundColor = Theme.accentText }
            text += name
            cursor = match.range.upperBound
        }
        text += AttributedString(String(body[cursor...]))
        return Text(text)
    }

    /// Whether VoiceOver reads out a new newest message: what others write once the chat is open,
    /// including the first message into a chat that loaded empty. Not the first page, your own
    /// sends, or an older message coming back to the end after someone is blocked.
    static func announces(_ new: ChatMessage, after old: ChatMessage?, shownLatest: Bool,
                          loadedEmpty: Bool, myID: UUID?) -> Bool {
        guard new.sender.id != myID else { return false }
        guard let old else { return loadedEmpty }
        return shownLatest && new.createdAt > old.createdAt
    }

    /// The newest message on screen, from anyone.
    private static func newestMessage(in rows: [ChatViewModel.Row]) -> ChatMessage? {
        for row in rows.reversed() {
            if case .message(let message, _) = row { return message }
        }
        return nil
    }

    /// The newest join, if nobody has left since: only that one can say how much room is left now.
    private static func latestJoin(in activity: [GameActivityEntry]) -> UUID? {
        guard let last = activity.last(where: { $0.kind == .joined || $0.kind == .left }), last.kind == .joined else { return nil }
        return last.id
    }

    /// Your own rows get their own sentences ("You took a spot"), not "You" in the third-person one:
    /// Spanish conjugates the verb ("Te apuntaste", not "Tú se apuntó").
    private func isMine(_ entry: GameActivityEntry) -> Bool {
        entry.actor != nil && entry.actor?.id == store.profile?.id
    }

    private func name(of entry: GameActivityEntry) -> String {
        if isMine(entry) { return String.app("You") }
        return entry.actor?.firstName ?? String.app("Someone")
    }

    /// "+1 Emilio took a spot · room for 3 more", or "took the last spot · game is full".
    private func joinPill(_ entry: GameActivityEntry, in event: Game) -> some View {
        let name = name(of: entry)
        let mine = isMine(entry)
        let text: String = if event.isFull {
            mine ? String.app("You took the last spot · it's full") : String.app("\(name) took the last spot · it's full")
        } else {
            mine ? String.app("You took a spot · \(event.roomPhrase)") : String.app("\(name) took a spot · \(event.roomPhrase)")
        }

        return HStack(spacing: 8) {
            Circle()
                .fill(event.activity.color)
                .overlay(Circle().strokeBorder(Theme.ink, lineWidth: 1.5))
                .overlay {
                    Text(verbatim: "+1")
                        .font(.rounded(size: 10))
                        .foregroundStyle(Theme.ink)
                }
                .frame(width: 26, height: 26)
                .inkOnColor()
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(.rounded(.footnote, .bold))
                .foregroundStyle(Theme.ink)
        }
        .padding(.leading, 5)
        .padding(.trailing, 14)
        .padding(.vertical, 5)
        .background(Theme.card, in: .capsule)
        .overlay(Capsule().strokeBorder(Theme.hairline))
        // One element over the whole pill, so the "+1" isn't text outside any element.
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    private func systemRow(_ entry: GameActivityEntry) -> some View {
        Text(verbatim: text(for: entry))
            .font(.rounded(.caption))
            .foregroundStyle(Theme.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
    }

    /// "Maya created the chat", "Leo left · a spot opened", "Meet-up spot updated · 5:42 PM".
    private func text(for entry: GameActivityEntry) -> String {
        let name = name(of: entry)
        let mine = isMine(entry)
        let time = EventFormat.time(entry.at)
        return switch entry.kind {
        case .created: mine ? String.app("You created the chat") : String.app("\(name) created the chat")
        case .joined: mine ? String.app("You took a spot") : String.app("\(name) took a spot")
        case .left: mine ? String.app("You left · a spot opened") : String.app("\(name) left · a spot opened")
        case .meetPointUpdated: String.app("Meet-up spot updated · \(time)")
        case .timeOrPlaceChanged: String.app("Time or place changed · \(time)")
        case .cancelled: String.app("Plan cancelled · Chat closed")
        }
    }

    /// "Maya C. · Host · 5:42 PM" over a white bubble. Touch and hold to report or block; with
    /// VoiceOver, one stop that names the sender on every bubble, with the same choices as actions.
    private func theirMessage(_ message: ChatMessage, names: [UUID: String], showsSender: Bool, isHost: Bool) -> some View {
        let reactions = reactionGroups(message)
        let isActive = store.member(message.sender.id, of: eventID)?.isActive() == true
        let spoken = [
            EventFormat.time(message.createdAt), isActive ? String.app("Active now") : nil, message.sender.flair,
            ReactionPills.spoken(reactions),
        ]
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .bottom, spacing: 8) {
                if showsSender {
                    PersonAvatar(person: message.sender, size: 30)
                        .activeDot(isActive, size: 9)
                } else {
                    Color.clear.frame(width: 30, height: 1)
                }
                VStack(alignment: .leading, spacing: 3) {
                    if showsSender { senderLine(message, isHost: isHost) }
                    Group {
                        if let gif = message.gif {
                            gifBubble(gif)
                        } else {
                            messageText(message.body, mentions: message.mentions, names: names)
                                .font(.rounded(.callout))
                                .foregroundStyle(Theme.ink)
                                .padding(.horizontal, 15)
                                .padding(.vertical, 10)
                                .background(Theme.card, in: .rect(cornerRadius: 20))
                        }
                    }
                    .contentShape(.contextMenuPreview, .rect(cornerRadius: 20))
                    .contextMenu {
                        reactionPalette(message)
                        messageActions(message)
                    }
                }
                Spacer(minLength: 40)
            }
            // Past the avatar, which stays beside the bubble.
            reactionPills(reactions, on: message).padding(.leading, 38)
        }
        .padding(.top, showsSender ? 4 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: isHost
            ? String.app("\(message.sender.displayName), host: \(message.body)")
            : String.app("\(message.sender.displayName): \(message.body)")))
        .accessibilityValue(Text(verbatim: spoken.compactMap(\.self).joined(separator: ", ")))
        .accessibilityAddTraits(.isStaticText)
        .accessibilityActions {
            spokenReactions(message)
            messageActions(message)
        }
    }

    /// "Maya C. [Always early] · Host · 5:42 PM", on two lines when one isn't enough.
    private func senderLine(_ message: ChatMessage, isHost: Bool) -> some View {
        let name = HStack(spacing: 5) {
            Text(verbatim: message.sender.displayName).lineLimit(1).layoutPriority(1)
            if let flair = message.sender.flair { FlairTag(flair) }
        }
        let time = Text(verbatim: EventFormat.time(message.createdAt))
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                name
                if isHost { Text("· Host") }
                Text(verbatim: "· \(EventFormat.time(message.createdAt))")
            }
            VStack(alignment: .leading, spacing: 1) {
                name
                HStack(spacing: 4) {
                    if isHost { Text("Host") }
                    if isHost { Text(verbatim: "·") }
                    time
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: message.sender.displayName)
                if let flair = message.sender.flair { FlairTag(flair) }
                if isHost { Text("Host") }
                time
            }
        }
        .font(.rounded(.caption))
        .foregroundStyle(Theme.muted)
    }

    /// A GIF, in its own shape within reason.
    private func gifBubble(_ gif: ChatGIF) -> some View {
        AnimatedGIF(id: gif.id)
            .aspectRatio(min(max(CGFloat(gif.width) / CGFloat(gif.height), 0.65), 2.2), contentMode: .fit)
            .frame(maxWidth: 220)
            .clipShape(.rect(cornerRadius: 20))
    }

    // MARK: Reactions (1.2)

    /// Reactions are taken while messages are.
    private var canReact: Bool {
        store.hasChatSocial && store.game(eventID)?.isChatOpen() == true
    }

    private func reactionGroups(_ message: ChatMessage) -> [ReactionPills.Group] {
        ReactionPills.groups(viewModel.reactions(to: message, in: store), me: store.profile?.id)
    }

    @ViewBuilder
    private func reactionPills(_ groups: [ReactionPills.Group], on message: ChatMessage) -> some View {
        if !groups.isEmpty {
            ReactionPills(groups: groups, tint: store.game(eventID)?.activity.color ?? Theme.accent) { emoji in
                viewModel.react(emoji, to: message, in: store)
            }
            .disabled(!canReact)
        }
    }

    /// The emoji row that opens a message's menu.
    @ViewBuilder
    private func reactionPalette(_ message: ChatMessage) -> some View {
        if canReact {
            ReactionPalette(mine: viewModel.myReaction(to: message, in: store)) { emoji in
                viewModel.react(emoji, to: message, in: store)
            }
        }
    }

    /// The same, as VoiceOver actions.
    @ViewBuilder
    private func spokenReactions(_ message: ChatMessage) -> some View {
        if canReact {
            let mine = viewModel.myReaction(to: message, in: store)
            ForEach(ChatReaction.choices, id: \.self) { emoji in
                Button(emoji == mine ? String.app("Remove \(emoji) reaction") : String.app("React with \(emoji)")) {
                    viewModel.react(emoji, to: message, in: store)
                }
            }
        }
    }

    /// Who read it and reacted.
    private func infoButton(_ message: ChatMessage) -> some View {
        Button("Info", systemImage: "info.circle") { infoTarget = message }
    }

    @ViewBuilder
    private func messageActions(_ message: ChatMessage) -> some View {
        if !viewModel.reactions(to: message, in: store).isEmpty { infoButton(message) }
        if message.gif == nil { copyButton(message.body) }
        Button("Report message", systemImage: "exclamationmark.bubble") { reportTarget = .message(message) }
        Button("Block \(message.sender.displayName)", systemImage: "nosign", role: .destructive) {
            blockTarget = message.sender
        }
    }

    /// Your bubble, in the sport's color with ink text; the time sits under the last one of a run. Mentions are
    /// bold in ink, which is what reads on the sport color.
    private func ownMessage(
        _ body: String, message: ChatMessage? = nil, gif: ChatGIF? = nil, mentions: [UUID], names: [UUID: String], color: Color, time: Date?, sentAt: Date? = nil,
        startsRun: Bool = false, isFaded: Bool = false
    ) -> some View {
        let reactions = message.map(reactionGroups) ?? []
        let receipt = message.flatMap(receiptText)
        let spoken = [sentAt.map(EventFormat.time), receipt, ReactionPills.spoken(reactions)]
        return VStack(alignment: .trailing, spacing: 3) {
            Group {
                if let gif = gif ?? message?.gif {
                    gifBubble(gif)
                        .opacity(isFaded ? 0.5 : 1)
                } else {
                    messageText(body, mentions: mentions, names: names)
                        .font(.rounded(.callout))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(color.opacity(isFaded ? 0.5 : 1), in: .rect(cornerRadius: 20))
                        // Faded over the light page even in dark mode, so the ink on it still reads.
                        .background { if isFaded { RoundedRectangle(cornerRadius: 20).fill(Theme.surface2) } }
                        .inkOnColor()
                }
            }
            .contentShape(.contextMenuPreview, .rect(cornerRadius: 20))
            .contextMenu { if let message { ownMenu(message) } }
            if let message { reactionPills(reactions, on: message) }
            if let time {
                Text(verbatim: [EventFormat.time(time), receipt].compactMap(\.self).joined(separator: " · "))
                    .font(.rounded(.caption))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 60)
        // Space above a run, as above someone else's name line.
        .padding(.top, startsRun ? 4 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: String.app("You: \(body)")))
        .accessibilityValue(Text(verbatim: spoken.compactMap(\.self).joined(separator: ", ")))
        .accessibilityAddTraits(.isStaticText)
        .accessibilityActions {
            if let message {
                spokenReactions(message)
                ownActions(message)
            }
        }
    }

    @ViewBuilder
    private func ownMenu(_ message: ChatMessage) -> some View {
        reactionPalette(message)
        ownActions(message)
    }

    @ViewBuilder
    private func ownActions(_ message: ChatMessage) -> some View {
        if store.hasChatSocial { infoButton(message) }
        if message.gif == nil { copyButton(message.body) }
    }

    /// "Read by Maya and Sam", under your newest message (1.2).
    private func receiptText(_ message: ChatMessage) -> String? {
        guard message.id == viewModel.receiptMessage(in: store)?.id else { return nil }
        return ChatViewModel.receiptText(
            for: message, members: store.members(of: eventID), people: store.attendees(of: eventID).map(\.person)
        )
    }

    /// Your message on its way, or one that didn't send: "Not sent · Tap to retry".
    private func pendingMessage(_ pending: ChatViewModel.Pending, names: [UUID: String], color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            ownMessage(pending.body, gif: pending.gif, mentions: pending.mentions, names: names, color: color, time: nil, isFaded: true)
            if let error = pending.error {
                Label(ChatViewModel.failureText(error), systemImage: "exclamationmark.circle.fill")
                    .font(.rounded(.caption))
                    .foregroundStyle(Theme.error)
            } else {
                Text("Sending…").font(.rounded(.caption)).foregroundStyle(Theme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(.rect)
        .onTapGesture { viewModel.retry(pending.id, in: store) }
        .contextMenu {
            if pending.error != nil {
                Button("Try again", systemImage: "arrow.clockwise") { viewModel.retry(pending.id, in: store) }
                Button("Delete", systemImage: "trash", role: .destructive) { viewModel.discard(pending.id) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(pending.error == nil ? [] : .isButton)
        // Retries without relying on a simulated tap (A11Y-20).
        .accessibilityAction { viewModel.retry(pending.id, in: store) }
        .accessibilityActions {
            if pending.error != nil {
                Button("Delete") { viewModel.discard(pending.id) }
            }
        }
    }

    private func copyButton(_ text: String) -> some View {
        Button("Copy", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = text
            Announce.post(String.app("Copied"))
        }
    }

    // MARK: Composer

    @ViewBuilder
    private func bottomBar(_ event: Game) -> some View {
        if event.isChatOpen() {
            ChatComposer(
                viewModel: viewModel, tint: event.activity.color, isFocused: $composerIsFocused,
                showsGIFs: $showsGIFs, onSent: followLatest
            )
        } else if event.isGoing {
            // The server refuses messages here too (`cancelled`, `ended`).
            Text(event.isCancelled ? "This plan was cancelled, so the chat is closed." : "This chat closed 24 hours after the plan wrapped.")
                .font(.rounded(.footnote))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Theme.gutter)
                .padding(.vertical, 12)
                .foldColumn(maxWidth: .infinity)
        }
    }
}

/// The message field and what sits around it. Its own view because it reads the draft: typing
/// redraws only this, not the whole timeline above it.
private struct ChatComposer: View {
    @Environment(GameStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.gifLibrary) private var gifLibrary
    var viewModel: ChatViewModel
    /// The plan's sport color.
    var tint: Color
    var isFocused: FocusState<Bool>.Binding
    @Binding var showsGIFs: Bool
    /// A message went into the timeline.
    var onSent: () -> Void

    /// Glass "Message" field with a send button in the sport's color.
    var body: some View {
        @Bindable var viewModel = viewModel
        let suggestions = viewModel.mentionSuggestions(in: store)

        return VStack(alignment: .leading, spacing: 6) {
            if !suggestions.isEmpty { mentionList(suggestions) }
            if let error = viewModel.draftError {
                Text(error)
                    .font(.rounded(.footnote))
                    .foregroundStyle(Theme.error)
                    .padding(.horizontal, 14)
            }
            HStack(alignment: .bottom, spacing: 10) {
                if store.areGIFsEnabled, gifLibrary?.canSearch == true { gifButton }
                TextField("Message", text: $viewModel.draft, axis: .vertical)
                    .accessibilityIdentifier("chat-composer")
                    .lineLimit(1...5)
                    .font(.rounded(.body))
                    .focused(isFocused)
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .appGlass(in: .rect(cornerRadius: 23))
                    // A new field when the text size changes: the old one keeps its old height.
                    .id(typeSize)
                    .onChange(of: viewModel.draft) {
                        if viewModel.draft.count > ChatMessage.bodyLimit {
                            viewModel.draft = String(viewModel.draft.prefix(ChatMessage.bodyLimit))
                        }
                        viewModel.draftError = nil
                        viewModel.draftDidChange()
                    }
                Button("Send", systemImage: "arrow.up") {
                    let pendingCount = viewModel.pending.count
                    viewModel.send(in: store)
                    if viewModel.pending.count > pendingCount { onSent() }
                    // Refused before it left; the reason shows above the field, out of focus.
                    if let error = viewModel.draftError { Announce.post(error, priority: .high) }
                }
                    .labelStyle(.iconOnly)
                    .fontWeight(.bold)
                    .foregroundStyle(Theme.ink)
                    // The exact sport color in dark mode too, as on the band and the bubbles.
                    .appProminentCircle(tint: tint, solid: colorScheme == .dark)
                    .inkOnColor()
                    // Stays in the sport's color; an empty draft just doesn't send.
                    .opacity(viewModel.canSend ? 1 : 0.75)
                    // Faded over the light tray in dark mode too, so the ink arrow still shows.
                    .background { Circle().fill(Theme.surface2).inkOnColor() }
                    .accessibilityHint(viewModel.canSend ? Text(verbatim: "") : Text("Type a message first"))
            }
        }
        .padding(.horizontal, 15)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .foldColumn()
        // Solid, so messages don't show through under the field.
        .background(Theme.surface2)
        // The list shows up above the field without taking focus, so say it's there.
        .onChange(of: suggestions.isEmpty) { _, isEmpty in
            if !isEmpty { Announce.post(String.app("People to mention are above the message field")) }
        }
    }

    private var gifButton: some View {
        Button { showsGIFs = true } label: {
            Text(verbatim: "GIF")
                // Fixed, like the circle: at larger sizes it shows big while held.
                .font(.system(size: 13, weight: .heavy, design: .rounded))
                .foregroundStyle(Theme.ink)
                .frame(width: 46, height: 46)
                .contentShape(.circle)
                .appGlass(in: .circle, interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Send a GIF"))
        .accessibilityIdentifier("chat-gif")
        .accessibilityShowsLargeContentViewer { Text(verbatim: "GIF") }
    }

    /// After "@" in the composer: the people you can mention, filtered as you type their first name.
    /// Picking one writes "@Maya C. " into the message.
    private func mentionList(_ people: [PersonSummary]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Fewer rows at accessibility sizes, so the list doesn't cover the conversation.
            ForEach(people.prefix(typeSize.isAccessibilitySize ? 3 : 5)) { person in
                Button {
                    viewModel.mention(person)
                    isFocused.wrappedValue = true
                } label: {
                    HStack(spacing: 10) {
                        PersonAvatar(person: person, size: 28)
                            .accessibilityHidden(true)
                        Text(verbatim: person.displayName)
                            .font(.rounded(.body, .bold))
                            .foregroundStyle(Theme.ink)
                        if let flair = person.flair { FlairTag(flair) }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: person.displayName))
                .accessibilityHint(Text("Adds them to your message"))
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.separator))
        .shadow(color: Theme.shadowInk.opacity(0.06), radius: 6, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("People to mention"))
        .accessibilityIdentifier("chat-mention-suggestions")
    }
}

private extension View {
    /// `readableColumn()`, moved to one side when the Duo is partially open, so no bubble, card
    /// or field runs through the crease. Flat screens get exactly `readableColumn()`.
    func foldColumn(maxWidth: CGFloat = Theme.columnWidth) -> some View {
        modifier(FoldColumn(maxWidth: maxWidth))
    }

    /// A timeline row inside the chat's column: the gutter, then `foldColumn()`'s frames for a
    /// pane the timeline read once.
    func timelineColumn(_ pane: ClosedRange<CGFloat>?) -> some View {
        padding(.horizontal, 19).inFoldColumn(pane, maxWidth: Theme.columnWidth)
    }

    /// The frames of `foldColumn()`, for a known pane.
    func inFoldColumn(_ pane: ClosedRange<CGFloat>?, maxWidth: CGFloat) -> some View {
        frame(maxWidth: maxWidth)
            .frame(width: pane.map { $0.upperBound - $0.lowerBound })
            .padding(.leading, pane?.lowerBound ?? 0)
            .frame(maxWidth: .infinity, alignment: pane == nil ? .center : .leading)
    }
}

private extension GeometryProxy {
    /// The larger side of the fold, across this proxy's own width. Nil when the screen is flat.
    nonisolated var foldPane: ClosedRange<CGFloat>? {
        guard let fold = activeFold else { return nil }
        let side = CGRect(origin: .zero, size: size).pane(avoiding: fold)
        // A crease running side to side leaves the full width: nothing to move.
        return side.width < size.width ? side.minX...side.maxX : nil
    }
}

private struct FoldColumn: ViewModifier {
    var maxWidth: CGFloat
    /// The larger side of the fold, across this view's own width. Nil when the screen is flat.
    @State private var pane: ClosedRange<CGFloat>?

    func body(content: Content) -> some View {
        // The same chain either way, so a fold coming or going doesn't reset the composer's focus.
        content
            .inFoldColumn(pane, maxWidth: maxWidth)
            .onGeometryChange(for: ClosedRange<CGFloat>?.self) { $0.foldPane } action: { pane = $0 }
    }
}
