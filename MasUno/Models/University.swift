import CoreLocation
import MapKit

/// How a campus signs its students in (SPEC §8.4). Raw values match `universities.sso_provider`.
nonisolated enum SSOProvider: String, Hashable, Codable, Sendable {
    case azure, google

    /// The query parameter that sends students straight to their school's page.
    var hintParameter: String {
        switch self {
        case .azure: "domain_hint"
        case .google: "hd"
        }
    }
}

/// A campus (a row in `universities`). masUNO launches at Tec, but nothing in the app is tied
/// to it: which campuses are open is data, so the launch campus can change without a release
/// (SPEC §8.10).
nonisolated struct University: Identifiable, Hashable, Codable, Sendable {
    /// Farther than this, the map stays on campus instead of following you (App Review is far from any campus).
    static let nearbyMeters: CLLocationDistance = 15_000
    static let mapSpan = MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)

    let id: UUID
    /// "Tec de Monterrey", on the Me card.
    var name: String
    /// "Tec", in copy like "Pickup games around Tec".
    var shortName: String
    /// "tec.mx", without the @.
    var emailDomain: String
    var centerLatitude: Double
    var centerLongitude: Double
    /// `nil` on the hidden demo campus, which only allowlisted accounts reach.
    var ssoProvider: SSOProvider?
    /// False once a campus closes: existing accounts still sign in, new ones can't.
    var signupEnabled = true
    /// Campuses that share a map ("chicagoland"): their students see and join each other's plans.
    /// Nil from a server before regions, where every campus is on its own.
    var regionName: String?

    var center: CLLocationCoordinate2D { .init(latitude: centerLatitude, longitude: centerLongitude) }
    var region: MKCoordinateRegion { .init(center: center, span: Self.mapSpan) }

    func isNearby(_ coordinate: CLLocationCoordinate2D) -> Bool {
        let here = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return here.distance(from: CLLocation(latitude: centerLatitude, longitude: centerLongitude)) <= Self.nearbyMeters
    }
}

/// A region's bubble on a zoomed-out map (`region_counts`, 1.0): how many plans there can still be
/// joined, at the middle of its campuses. Only a count, never a name or a place.
nonisolated struct RegionCount: Identifiable, Hashable, Sendable {
    var region: String
    var latitude: Double
    var longitude: Double
    var openCount: Int

    var id: String { region }
    var center: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    /// "chicagoland" → "Chicagoland", "rio-grande" → "Rio Grande".
    var name: String {
        region.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

extension RegionCount {
    /// "Chicagoland · 14 open".
    var label: String {
        openCount == 1 ? String.app("\(name) · 1 open") : String.app("\(name) · \(openCount) open")
    }
}

/// One cell of the heat layer (`plan_heat`, 1.0): about 500 m across, with how many plans in your
/// region were posted there this week. Built from plans, never from where people are.
nonisolated struct HeatCell: Hashable, Sendable {
    var latitude: Double
    var longitude: Double
    var weight: Int

    var center: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}
