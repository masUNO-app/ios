import Foundation
import Testing
@testable import masUNO

private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<300 where !(await condition()) { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await condition())
}

/// 1.2's server rules, as the mock follows them.
@MainActor
struct MockChatSocialTests {
    let backend = MockBackend()
    let going = MockFixtures.GameID.going

    private func first() async throws -> ChatMessage {
        try #require(try await backend.fetchMessages(gameID: going, before: nil, limit: 50).first)
    }

    @Test func oneReactionPerPerson() async throws {
        let message = try await first()
        _ = try await backend.react(to: message.id, with: "👍")
        let changed = try await backend.react(to: message.id, with: "🔥")
        #expect(changed.reactions.map(\.emoji) == ["🔥"])
        #expect(try await backend.react(to: message.id, with: nil).reactions.isEmpty)
    }

    @Test func onlyTheSixReactions() async throws {
        let message = try await first()
        await #expect(throws: DomainError.invalidInput) { try await backend.react(to: message.id, with: "💩") }
    }

    @Test func outsidersCannotReact() async throws {
        let open = MockFixtures.GameID.open
        backend.receiveMessage(from: MockFixtures.alex, in: open, body: "Hi")
        await #expect(throws: DomainError.notFound) { try await backend.react(to: UUID(), with: "👍") }
    }

    @Test func blockedPeoplesReactionsAreHidden() async throws {
        let message = try await first()
        backend.receiveReaction("👍", from: MockFixtures.nina, to: message.id, in: going)
        #expect(try await first().reactions.count == 1)
        try await backend.block(userID: MockFixtures.nina.id)
        #expect(try await first().reactions.isEmpty)
    }

    @Test func gifsFollowTheSwitchAndSendOnce() async throws {
        let gif = ChatGIF(id: "abc123", width: 200, height: 150, title: "Happy dance")
        let clientID = UUID()
        let sent = try await backend.sendGIF(gameID: going, gif: gif, clientID: clientID)
        #expect(sent.body == "GIF · Happy dance")
        #expect(sent.gif?.id == "abc123")
        #expect(try await backend.sendGIF(gameID: going, gif: gif, clientID: clientID).id == sent.id)
        backend.gifsEnabled = false
        #expect(try await backend.fetchAppConfig().gifsEnabled == false)
        await #expect(throws: DomainError.gifsDisabled) {
            try await backend.sendGIF(gameID: going, gif: gif, clientID: UUID())
        }
    }

    @Test func sharingWorksBothWays() async throws {
        backend.receiveRead(by: MockFixtures.maya, in: going)
        #expect(try await backend.fetchMembers(gameID: going).map(\.id) == [MockFixtures.maya.id])
        _ = try await backend.setActivitySharing(false)
        #expect(try await backend.fetchMembers(gameID: going).isEmpty)
    }

    @Test func tagsCannotPassForStaff() async throws {
        #expect(try await backend.setFlair("  Always   early ") == "Always early")
        for tag in ["masUNO team", "Host", "Anfitrión"] {
            await #expect(throws: DomainError.flairReserved) { try await backend.setFlair(tag) }
        }
        for tag in ["pinche", String(repeating: "a", count: 21)] {
            await #expect(throws: DomainError.invalidText) { try await backend.setFlair(tag) }
        }
        #expect(try await backend.setFlair("  ") == nil)
    }
}

@MainActor
struct ChatSocialTests {
    let backend = MockBackend()
    let store: GameStore
    let going = MockFixtures.GameID.going
    let chat: ChatViewModel

    init() async {
        store = GameStore(
            games: backend, profiles: backend, safety: backend, chat: backend, catalog: backend,
            defaults: UserDefaults(suiteName: "ChatSocialTests.\(UUID().uuidString)")!
        )
        store.isChatEnabled = true
        store.areGIFsEnabled = true
        await store.load()
        chat = ChatViewModel(gameID: going)
        await chat.reload(in: store)
    }

    private func emoji(_ message: ChatMessage) -> [String] {
        let now = chat.messages.first { $0.id == message.id } ?? message
        return chat.reactions(to: now, in: store).map(\.emoji)
    }

    // MARK: Reactions

    @Test func reactingShowsBeforeTheServerAnswersAndTogglesOff() async throws {
        let message = try #require(chat.messages.first)
        backend.latency = .milliseconds(50)
        chat.react("👍", to: message, in: store)
        #expect(emoji(message) == ["👍"])
        try await waitUntil { chat.messages.first?.reactions.count == 1 }
        chat.react("👍", to: message, in: store)
        #expect(emoji(message).isEmpty)
        try await waitUntil { chat.messages.first?.reactions.isEmpty == true }
    }

    @Test func quickTapsSettleOnTheLast() async throws {
        let message = try #require(chat.messages.first)
        backend.latency = .milliseconds(30)
        for emoji in ["👍", "🔥", "😂"] { chat.react(emoji, to: message, in: store) }
        #expect(emoji(message) == ["😂"])
        try await waitUntil { chat.messages.first?.reactions.map(\.emoji) == ["😂"] }
        #expect(emoji(message) == ["😂"])
    }

    @Test func refusedReactionGoesBack() async throws {
        let message = try #require(chat.messages.first)
        backend.nextError = .offline
        chat.react("👍", to: message, in: store)
        try await waitUntil { emoji(message).isEmpty }
        #expect(store.notice != nil)
    }

    @Test func reactionBeforeTheRulesAsksForThem() async throws {
        let message = try #require(chat.messages.first)
        backend.resetChatRules()
        chat.react("👍", to: message, in: store)
        try await waitUntil { chat.asksForRules }
        #expect(emoji(message).isEmpty)
    }

    @Test func othersReactionsArriveLive() async throws {
        let message = try #require(chat.messages.first)
        let listening = Task { await chat.open(in: store) }
        try await Task.sleep(for: .milliseconds(80))
        backend.receiveReaction("🙌", from: MockFixtures.nina, to: message.id, in: going)
        try await waitUntil { emoji(message) == ["🙌"] }
        listening.cancel()
    }

    @Test func pillsGroupByEmojiInOrder() {
        let me = backend.me
        let groups = ReactionPills.groups([
            ChatReaction(person: MockFixtures.maya, emoji: "🔥"), ChatReaction(person: MockFixtures.sam, emoji: "👍"),
            ChatReaction(person: me, emoji: "🔥"),
        ], me: me.id)
        #expect(groups == [.init(emoji: "🔥", count: 2, isMine: true), .init(emoji: "👍", count: 1, isMine: false)])
    }

    // MARK: GIFs

    @Test func gifSendsAndRetriesOnce() async throws {
        backend.nextError = .offline
        chat.send(ChatGIF(id: "abc123", width: 200, height: 100, title: "Goal"), in: store)
        let pending = try #require(chat.pending.first)
        #expect(pending.gif != nil)
        try await waitUntil { chat.pending.first?.error != nil }
        chat.retry(pending.id, in: store)
        try await waitUntil { chat.pending.isEmpty }
        #expect(chat.messages.filter { $0.gif?.id == "abc123" }.count == 1)
    }

    // MARK: Read receipts and last active

    @Test func readReceiptsArriveLive() async throws {
        let mine = try #require(chat.receiptMessage(in: store))
        #expect(mine.sender.id == backend.me.id)
        let listening = Task { await chat.open(in: store) }
        try await Task.sleep(for: .milliseconds(80))
        backend.receiveRead(by: MockFixtures.maya, in: going)
        try await waitUntil { store.member(MockFixtures.maya.id, of: going)?.hasRead(mine) == true }
        listening.cancel()
    }

    @Test func receiptNamesUpToTwoThenCounts() async throws {
        let mine = try #require(chat.receiptMessage(in: store))
        let people = [MockFixtures.sam, MockFixtures.nina, MockFixtures.maya, MockFixtures.priya, backend.me]
        func text(_ readers: [PersonSummary]) -> String? {
            ChatViewModel.receiptText(
                for: mine, members: readers.map { ChatMember(id: $0.id, readAt: mine.createdAt) }, people: people
            )
        }
        #expect(text([]) == nil)
        #expect(text([MockFixtures.maya]) == "Read by Maya")
        #expect(text([MockFixtures.maya, MockFixtures.sam]) == "Read by Sam and Maya")
        #expect(text(Array(people.prefix(3))) == "Read by 3")
        #expect(text(Array(people.prefix(4))) == "Read by everyone")
        // Read before it was sent isn't read.
        #expect(ChatViewModel.receiptText(
            for: mine, members: [ChatMember(id: MockFixtures.maya.id, readAt: mine.createdAt.addingTimeInterval(-1))], people: people
        ) == nil)
    }

    @Test func turningSharingOffHidesEveryoneAndRollsBackOnFailure() async throws {
        backend.receiveRead(by: MockFixtures.maya, in: going)
        await store.loadMembers(going)
        #expect(store.members(of: going).count == 1)

        backend.nextError = .offline
        await store.setActivitySharing(false)
        #expect(store.profile?.sharesActivity == true)

        await store.setActivitySharing(false)
        #expect(store.profile?.sharesActivity == false)
        #expect(store.members(of: going).isEmpty)
        await store.loadMembers(going)
        #expect(store.members(of: going).isEmpty)
    }

    @Test func blockedPeopleAreNotShownAsActive() async throws {
        backend.receiveRead(by: MockFixtures.maya, in: going)
        await store.loadMembers(going)
        await store.block(MockFixtures.maya)
        #expect(store.member(MockFixtures.maya.id, of: going) == nil)
    }

    @Test func heartbeatOnlyWhileSharing() async throws {
        let beating = Task { await store.heartbeat() }
        try await waitUntil { backend.presenceTouches == 1 }
        beating.cancel()
        await beating.value
        await store.setActivitySharing(false)
        await store.heartbeat()
        #expect(backend.presenceTouches == 1)
    }

    @Test func activeForTwoAndAHalfMinutes() {
        let now = Date.now
        let member = { ChatMember(id: UUID(), lastActiveAt: now.addingTimeInterval(-$0)) }
        #expect(member(140).activityText(now: now) == "Active now")
        #expect(member(25 * 60).activityText(now: now)?.hasPrefix("Active 25") == true)
        #expect(ChatMember(id: UUID()).activityText(now: now) == nil)
    }

    // MARK: Chat tag

    @Test func savingATagShowsItEverywhere() async throws {
        await store.loadAttendees(going)
        let editor = ProfileEditorViewModel(profile: try #require(store.profile))
        #expect(editor.editsFlair)
        editor.flair = "Setter"
        #expect(await editor.save(in: store))
        #expect(store.profile?.flair == "Setter")
        #expect(store.attendees(of: going).first { $0.id == backend.me.id }?.person.flair == "Setter")
        // Saving the rest of the profile keeps it.
        #expect(try await backend.fetchMyProfile()?.flair == "Setter")
        #expect(store.profile?.sharesActivity == true)
    }

    @Test func reservedTagSaysWhyUnderTheField() async throws {
        let editor = ProfileEditorViewModel(profile: try #require(store.profile))
        editor.flair = "Host"
        #expect(await editor.save(in: store) == false)
        #expect(editor.flairError == DomainError.flairReserved.message)
        editor.flair = "Hosting champ"
        #expect(editor.flairError == nil)
    }

    @Test func tagsAreCutAtTwentyScalars() throws {
        let editor = ProfileEditorViewModel(profile: try #require(store.profile))
        editor.flair = String(repeating: "a", count: 30)
        #expect(editor.flair.count == 20)
        #expect(Flair.limited(String(repeating: "👨‍👩‍👧‍👦", count: 4)).count == 2)
    }
}

/// What 1.2's server sends and takes (`docs/API.md`, Chat in 1.2).
@MainActor
struct ChatSocialContractTests {
    @Test func messageRowCarriesReactionsTagAndGIF() throws {
        func message(_ extra: String) throws -> ChatMessage {
            let json = """
            {"id":"8866dace-f67a-4d74-a2e9-f2ae6fcf2a66","event_id":"9e6ead38-803f-4d9a-a023-2ee54b5f2946",
             "sender_id":"b0000000-0000-4000-8000-00000000000b","sender_first_name":"Bruno","sender_last_initial":"Y",
             "sender_grad_year":2026,"body":"GIF","client_id":"c145b8a9-4646-4694-bf35-5f4aa76d62d0",
             "created_at":"2026-11-10T19:48:49.015403-05:00"\(extra)}
            """
            return try JSONDecoder().decode(GameMessageRow.self, from: Data(json.utf8)).message
        }
        let full = try message("""
        ,"sender_flair":"Setter","gif_id":"abc123","gif_width":200,"gif_height":150,
        "reactions":[{"emoji":"👍","user_id":"a0000000-0000-4000-8000-00000000000a","first_name":"Ana","last_initial":"B","grad_year":2027}]
        """)
        #expect(full.sender.flair == "Setter")
        #expect(full.gif == ChatGIF(id: "abc123", width: 200, height: 150))
        #expect(full.reactions.map(\.person.displayName) == ["Ana B."])

        let old = try message("")
        #expect(old.gif == nil && old.reactions.isEmpty && old.sender.flair == nil)
        #expect(try message(#","gif_id":"../evil","gif_width":1,"gif_height":1"#).gif == nil)
    }

    @Test func memberRowBecomesAMember() throws {
        let json = #"[{"user_id":"a0000000-0000-4000-8000-00000000000a","read_at":null,"last_active_at":"2026-12-11T10:00:00.5+00:00"}]"#
        let member = try #require(try JSONDecoder().decode([ChatMemberRow].self, from: Data(json.utf8)).first).member
        #expect(member.readAt == nil)
        #expect(member.lastActiveAt != nil)
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    @Test func parametersMatchTheContract() throws {
        let gif = ChatGIF(id: "abc", width: 1, height: 2, title: "T")
        let sent = try object(SendMessageParams(gameID: UUID(), body: "GIF", clientID: UUID(), gif: gif))
        #expect(Set((try #require(sent["p_gif"] as? [String: Any])).keys) == ["id", "width", "height"])
        #expect(try object(ReactParams(messageID: UUID(), emoji: nil))["p_emoji"] is NSNull)
        #expect(try object(SetFlairParams(flair: nil))["p_flair"] is NSNull)
        #expect(try object(SetActivitySharingParams(on: true))["p_on"] as? Bool == true)
    }

    @Test func gifsAreOffUnlessTheServerSaysOn() throws {
        func config(_ json: String) throws -> AppConfig {
            AppConfig(rows: try JSONDecoder().decode([AppConfigRow].self, from: Data(json.utf8)))
        }
        #expect(!AppConfig.fallback.gifsEnabled)
        #expect(try config(#"[{"key":"gifs_enabled","value":true}]"#).gifsEnabled)
    }

    @Test func errorCodesTranslate() {
        #expect(DomainError(serverCode: "gifs_disabled") == .gifsDisabled)
        #expect(DomainError(serverCode: "flair_reserved") == .flairReserved)
    }
}

struct GIPHYTests {
    @Test func placeholdersAreNotKeys() {
        for key in [nil, "", "YOUR-GIPHY-KEY", "$(GIPHY_API_KEY)"] { #expect(GIPHYLibrary.usable(key) == nil) }
        #expect(GIPHYLibrary.usable("k1") == "k1")
    }

    @Test func blankSearchIsTrending() throws {
        let trending = try #require(GIPHYLibrary.searchURL("  ", offset: 0, key: "k", language: "en"))
        #expect(trending.path() == "/v1/gifs/trending")
        let search = try #require(GIPHYLibrary.searchURL("gol & más", offset: 24, key: "k", language: "es"))
        let items = try #require(URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(search.path() == "/v1/gifs/search")
        #expect(items.contains(URLQueryItem(name: "q", value: "gol & más")))
        #expect(items.contains(URLQueryItem(name: "rating", value: "pg")))
        #expect(items.contains(URLQueryItem(name: "offset", value: "24")))
    }

    @Test func mediaLinksOnlyTakeIDs() {
        #expect(GIPHYLibrary.mediaURL("abc123")?.host() == "media.giphy.com")
        for id in ["", "../x", "a/b", "a b", String(repeating: "a", count: 65)] { #expect(GIPHYLibrary.mediaURL(id) == nil) }
    }

    @Test func readsAPageAndSkipsBrokenItems() throws {
        let json = """
        {"data":[{"id":"a1","title":"Happy Dance GIF by Studio","images":{"fixed_width":{"width":"200","height":"113"}}},
                 {"id":"bad/id","images":{"fixed_width":{"width":"200","height":"113"}}},
                 {"id":"b2","title":"","images":{}},
                 {"id":"a1","images":{"fixed_width":{"width":"200","height":"113"}}}]}
        """
        let gifs = try GIPHYLibrary.gifs(in: Data(json.utf8))
        #expect(gifs.map(\.id) == ["a1"])
        #expect(gifs.first?.title == "Happy Dance")
    }
}
