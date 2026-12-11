import Foundation

/// The signed-in student (`my_profile`). Only you see `lastName` and `interests` (SPEC §8.8).
nonisolated struct Profile: Identifiable, Hashable, Sendable {
    let id: UUID
    var firstName: String
    var lastName: String
    var gradYear: Int
    var university: University
    var interests: [Activity]
    /// When you agreed to "Before you chat". Nil until then; the server asks for it before your first message.
    var chatRulesAcceptedAt: Date?
    /// The beta tester badge (N37): set once, the first time you open a TestFlight build signed in.
    var isBetaTester = false
    /// When joining opens again, while a join lockout runs (`JoinLockout`). Only `my_profile` reads carry it.
    var joinLockedUntil: Date?
    /// Strikes in the last 24 hours: leaves soon after joining.
    var joinStrikes = 0
    /// The tag others see beside your name (1.2).
    var flair: String?
    /// "Read receipts and last active" in Settings (1.2). Nil on a server from before it.
    var sharesActivity: Bool?

    var fullName: String { "\(firstName) \(lastName)" }

    /// How others see you.
    var summary: PersonSummary {
        PersonSummary(
            id: id, firstName: firstName, lastInitial: String(lastName.prefix(1)).uppercased(), gradYear: gradYear,
            isBetaTester: isBetaTester, flair: flair
        )
    }
}

/// The join lockout, as the server runs it (`20261206000100_join_lockout.sql`): leaving a plan
/// less than 2 hours after joining it is a strike, unless it was cancelled or the host changed its
/// time or place since. The first 3 in 24 hours are free; then joining locks for 5 minutes, 15
/// minutes, an hour, and a day from the 7th on. The app uses this to warn before a leave that
/// would lock; the server decides.
nonisolated enum JoinLockout {
    /// Leaving within this long of joining is a strike.
    static let strikeWindow: TimeInterval = 2 * 3600
    static let freeStrikes = 3
    /// A day without a strike starts the count over.
    static let resetAfter: TimeInterval = 24 * 3600

    /// How long the nth strike in a row locks joining for; zero for the free ones.
    static func duration(forStrike strike: Int) -> TimeInterval {
        switch strike {
        case ...freeStrikes: 0
        case 4: 5 * 60
        case 5: 15 * 60
        case 6: 3600
        default: 24 * 3600
        }
    }

    /// Whether leaving `game` now would be a strike, as far as the app can tell. It can't see a
    /// host's change from here, so it may warn when the server wouldn't count it.
    static func isStrike(leaving game: Game, now: Date = .now) -> Bool {
        guard game.myRole == .player, !game.isCancelled, let joined = game.myJoinedAt else { return false }
        return now.timeIntervalSince(joined) < strikeWindow
    }

    /// "4:59", or "1:04:59" past an hour, for "Join in 4:59".
    static func countdown(until: Date, now: Date = .now) -> String {
        let seconds = max(Int(until.timeIntervalSince(now).rounded(.up)), 0)
        let hours = seconds / 3600, minutes = seconds / 60 % 60, rest = seconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }

    /// "5 min", "15 min", "1 hr", "24 hr": a lock's length in the leave warning.
    @MainActor static func label(for duration: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.allowedUnits = duration >= 3600 ? [.hour] : [.minute]
        var calendar = Calendar.current
        calendar.locale = LanguageSettings.shared.locale
        formatter.calendar = calendar
        return formatter.string(from: duration) ?? ""
    }
}

/// What `complete_profile` takes: Set up profile and Edit profile & interests.
nonisolated struct ProfileInput: Hashable, Sendable {
    static let nameLimit = 30

    var firstName: String
    var lastName: String
    var gradYear: Int
    /// At least one.
    var interests: [Activity]
    var locale = "en"
}

/// The checks Set up profile and Edit profile share.
extension ProfileInput {
    enum NameProblem: Equatable {
        case missing
        /// Caught by `TextFilter`.
        case unfriendly
    }

    /// The parts of Make it yours and Edit profile that can have a problem, in screen order.
    enum Field: Hashable, CaseIterable {
        case firstName, lastName, flair, interests
    }

    /// Class years to pick from: this year through six years out.
    static func classYears(now: Date = .now) -> [Int] {
        let year = Calendar.current.component(.year, from: now)
        return Array(year...(year + 6))
    }

    /// What's wrong with a first or last name, if anything. Each screen words the message.
    static func nameProblem(_ name: String) -> NameProblem? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return .missing }
        return TextFilter.isFriendly(name) ? nil : .unfriendly
    }
}

/// The name the school's sign-in gave us, as a starting point: students can edit it.
nonisolated struct SuggestedName: Hashable, Sendable {
    var first: String
    var last: String

    init(first: String, last: String) {
        self.first = first
        self.last = last
    }

    /// `metadata` is the string values of the Supabase user's `user_metadata`. Prefers separate
    /// first and last names, then splits a full name at the first space. B21 confirms the keys.
    init?(metadata: [String: String]) {
        let value = { (key: String) in metadata[key]?.trimmingCharacters(in: .whitespaces) ?? "" }
        if !value("given_name").isEmpty, !value("family_name").isEmpty {
            self.init(first: value("given_name"), last: value("family_name"))
            return
        }
        let full = value("full_name").isEmpty ? value("name") : value("full_name")
        let parts = full.split(separator: " ", maxSplits: 1).map(String.init)
        guard let first = parts.first else { return nil }
        self.init(first: first, last: parts.count > 1 ? parts[1] : "")
    }
}
