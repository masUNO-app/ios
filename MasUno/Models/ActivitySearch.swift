import Foundation

/// Finding an activity by typing (Make a plan's Activity field): case, accents and punctuation don't
/// matter, so "csgo" finds CS:GO and "padel" finds Pádel.
nonisolated enum ActivitySearch {
    /// The activities that match, best first: the name starts with it, then a word in it does, then
    /// it's anywhere in the name. Ties keep the order given. Everything, as given, for no query.
    static func matches(_ query: String, in activities: [Activity], name: (Activity) -> String) -> [Activity] {
        let needle = fold(query)
        guard !needle.isEmpty else { return activities }
        let squeezed = squeeze(needle)
        let ranked = activities.enumerated().compactMap { index, activity -> (rank: Int, index: Int, activity: Activity)? in
            let label = fold(name(activity))
            let rank: Int? = if label.hasPrefix(needle) || squeeze(label).hasPrefix(squeezed) {
                0
            } else if label.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(needle) }) {
                1
            } else if label.contains(needle) || squeeze(label).contains(squeezed) || activity.slug.contains(squeezed) {
                2
            } else {
                nil
            }
            return rank.map { ($0, index, activity) }
        }
        return ranked.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.map(\.activity)
    }

    /// The rest of `name` after what's been typed, when the name starts with it: "rant" for "Valo".
    /// Nil when it doesn't, or there's nothing left to add.
    static func completion(of query: String, to name: String) -> String? {
        let folded = fold(query)
        guard !folded.isEmpty, fold(name).hasPrefix(folded), name.count > query.count else { return nil }
        return String(name.dropFirst(query.count))
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Letters and digits only: "cs:go" → "csgo".
    private static func squeeze(_ text: String) -> String {
        String(text.unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init))
    }
}
