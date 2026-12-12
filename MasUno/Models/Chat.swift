import Foundation

/// A message in a game's group chat (`game_messages`, SPEC §7.6.9 and Appendix A).
nonisolated struct ChatMessage: Identifiable, Hashable, Sendable {
    static let bodyLimit = 1000
    /// The server closes a chat this long after its game ends.
    static let closesAfterEnd: TimeInterval = 24 * 3600

    let id: UUID
    var gameID: UUID
    var sender: PersonSummary
    var body: String
    /// The ID the sender's phone gave this send, so a retry never posts twice.
    var clientID: UUID
    var createdAt: Date
    /// Original server timestamp for lossless pagination filters; nil for local/mock messages.
    var serverCreatedAt: String? = nil
    /// The people it mentions ("@Maya C."), as the server kept them. Empty from servers before mentions.
    var mentions: [UUID] = []
    /// One per person, oldest first (1.2). Reactions from people in a block with you are left out.
    var reactions: [ChatReaction] = []
    /// Set on a GIF (1.2); `body` is then its title, for VoiceOver, notifications and older builds.
    var gif: ChatGIF?
}

/// Someone's reaction to a message.
nonisolated struct ChatReaction: Identifiable, Hashable, Sendable {
    /// The six the server takes (`private.chat_reactions`), in the order the menu shows them.
    static let choices = ["👍", "❤️", "😂", "😮", "🙌", "🔥"]

    var person: PersonSummary
    var emoji: String

    /// One reaction per person per message.
    var id: UUID { person.id }
}

/// A GIPHY GIF. Only its ID travels: the app builds the link, so a message can't point it elsewhere.
nonisolated struct ChatGIF: Identifiable, Hashable, Sendable {
    let id: String
    var width: Int
    var height: Int
    /// What GIPHY calls it, "Happy dance". Empty on one read back from a message.
    var title = ""

    /// What the message says where the GIF can't show: "GIF · Happy dance".
    var caption: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "GIF" : "GIF · \(name.prefix(100))"
    }

    /// GIPHY's IDs, and the only thing the server and app accept as one.
    static func isValid(id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }
}

/// Someone else in a chat who shares their activity (`chat_members`, 1.2). People who turned that
/// off, or are on an older build, aren't in the list, and neither is anyone while yours is off.
nonisolated struct ChatMember: Identifiable, Hashable, Sendable {
    /// The app checks in about once a minute and chats re-read on the same beat.
    static let activeWindow: TimeInterval = 150

    let id: UUID
    /// When they last read this chat.
    var readAt: Date?
    /// When they last had the app open; nil after a week.
    var lastActiveAt: Date?

    func isActive(now: Date = .now) -> Bool {
        lastActiveAt.map { now.timeIntervalSince($0) < Self.activeWindow } ?? false
    }

    func hasRead(_ message: ChatMessage) -> Bool {
        readAt.map { $0 >= message.createdAt } ?? false
    }
}

/// The tag beside your name in chats and Who's going (1.2). The server checks it again (`set_flair`).
nonisolated enum Flair {
    /// In Unicode scalars, as Postgres counts characters: a joined emoji is several.
    static let limit = 20

    /// One line, no spaces around it; nil for none.
    static func tidy(_ text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// Cut to the limit without splitting an emoji.
    static func limited(_ text: String) -> String {
        var text = text
        while text.unicodeScalars.count > limit { text.removeLast() }
        return text
    }
}

/// What a game's chat channel says changed. It carries no content: the app reads the rows itself.
nonisolated enum ChatUpdate: Hashable, Sendable {
    /// Subscription became usable; subsequent reconnects require a catch-up read.
    case connected
    /// Transport is reconnecting or unavailable; polling becomes the fallback.
    case disconnected
    /// A new message.
    case message
    /// A new system row: someone joined or left, or the host changed or cancelled the game.
    case activity
    /// Someone reacted to this message, or took a reaction back.
    case reaction(UUID)
    /// Someone read the latest messages.
    case read
}

extension Game {
    /// Whether you can still post: you're in the game, it isn't cancelled, and it ended under 24 hours ago.
    func isChatOpen(now: Date = .now) -> Bool {
        isGoing && !isCancelled && now < endsAt.addingTimeInterval(ChatMessage.closesAfterEnd)
    }
}
