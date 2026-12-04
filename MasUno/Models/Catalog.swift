import Foundation

/// Everything the server says about kinds of plans and their activities (`activity_catalog`), as one
/// value: what `ActivityCatalog` keeps, `CatalogCache` saves, and `GameStore` shows.
nonisolated struct Catalog: Hashable, Sendable, Codable {
    var kinds: [ActivityKind]
    var activities: [Activity]
    /// When it came from the server. Nil for the built-in one.
    var fetchedAt: Date?

    init(kinds: [ActivityKind], activities: [Activity], fetchedAt: Date? = nil) {
        self.kinds = kinds
        // An activity without its own drawing takes its kind's, so a new kind's art comes from the server.
        self.activities = activities.map { activity in
            guard activity.art == nil, let kind = kinds.first(where: { $0.slug == activity.kind }) else { return activity }
            var resolved = activity
            resolved.art = kind.defaultArt
            return resolved
        }
        self.fetchedAt = fetchedAt
    }

    /// Before the first fetch, and when it fails with nothing cached: today's sports.
    static let builtIn = Catalog(kinds: ActivityKind.builtIn, activities: Activity.builtIn)

    func activity(slug: String) -> Activity? {
        activities.first { $0.slug == slug }
    }

    /// The kind for a slug; one this build has never seen still gets a name.
    func kind(_ slug: String) -> ActivityKind {
        kinds.first { $0.slug == slug } ?? .fallback(slug)
    }

    /// Activities split by kind, kinds in catalog order and each one's activities in the order given:
    /// Sports, then Esports. Kinds with nothing given are left out.
    func grouped(_ activities: [Activity]) -> [ActivityGroup] {
        var order: [String] = []
        var bySlug: [String: [Activity]] = [:]
        for activity in activities {
            if bySlug[activity.kind] == nil { order.append(activity.kind) }
            bySlug[activity.kind, default: []].append(activity)
        }
        return order
            .map { ActivityGroup(kind: kind($0), activities: bySlug[$0] ?? []) }
            .sorted { $0.kind.sortOrder < $1.kind.sortOrder }
    }
}

/// One kind's activities, under its own heading in the pickers and as its own run on Welcome.
nonisolated struct ActivityGroup: Identifiable, Hashable, Sendable {
    var kind: ActivityKind
    var activities: [Activity]
    var id: String { kind.slug }
}
