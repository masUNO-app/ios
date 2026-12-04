import CoreLocation
import SwiftUI

/// Figma "Sports event pin": a teardrop in the sport's color with its emoji, the people going
/// underneath, and a tag above ("Spot open" for two hours after an auto-repost, SPEC §7.6.11;
/// otherwise "Soon" within the hour). Selected, it grows over a halo and drops the tag and
/// people, which the popup shows instead; other pins dim while a popup is open.
struct EventPin: View {
    var event: Game
    /// Up to three people going, host first.
    var people: [PersonSummary]
    var now: Date
    var isSelected: Bool
    var isDimmed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let tagHeight: CGFloat = 26
    private static let markerSize = CGSize(width: 48, height: 60)
    /// From the marker's top to the pin's point.
    private static let tipY: CGFloat = 54
    private static let peopleSize: CGFloat = 24
    private static let spacing: CGFloat = 4
    private static let selectedScale: CGFloat = 1.24
    /// How far the selected pin's head rises above its point.
    static let selectedHeight: CGFloat = 53 * selectedScale

    var body: some View {
        VStack(spacing: Self.spacing) {
            if let tag {
                Text(verbatim: tag)
                    .font(.rounded(size: 13))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 10)
                    .frame(height: Self.tagHeight)
                    .appGlass(in: .capsule)
                    .opacity(isSelected ? 0 : 1)
            }

            PinMarker(color: event.activity.color) {
                Text(event.activity.emoji).font(.system(size: 24))
            }
            .frame(width: Self.markerSize.width, height: Self.markerSize.height, alignment: .top)
            .padding(.top, 1)
            .background(alignment: .top) {
                // Halo on the ground under the selected pin.
                Ellipse()
                    .fill(event.activity.color.opacity(0.22))
                    .overlay(Ellipse().strokeBorder(event.activity.color.opacity(0.55), lineWidth: 1.5))
                    .frame(width: 56, height: 20)
                    .offset(y: Self.tipY - 10)
                    .opacity(isSelected ? 1 : 0)
            }
            .scaleEffect(isSelected ? Self.selectedScale : 1, anchor: UnitPoint(x: 0.5, y: Self.tipY / Self.markerSize.height))

            TokenStack(people: people, maxVisible: 3, size: Self.peopleSize)
                .frame(height: Self.peopleSize)
                .opacity(isSelected ? 0 : 1)
        }
        .opacity(isDimmed ? 0.45 : 1)
        // Under Reduce Motion the selected pin still grows (it says which one), just at once (A11Y-18).
        .animation(reduceMotion ? nil : .snappy, value: isSelected)
        .animation(.snappy, value: isDimmed)
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel(Text("\(event.activity.name): \(event.title)"))
        .accessibilityValue(Text(verbatim: Self.accessibilityValue(for: event, now: now)))
        // Selection shows only as size and a halo.
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(Text(verbatim: isSelected ? "" : String.app("Shows the plan card")))
    }

    private var tag: String? {
        Self.tag(for: event, now: now)
    }

    /// A String rather than a key, so VoiceOver's value says the same as the tag.
    private static func tag(for event: Game, now: Date) -> String? {
        if event.isBumped(now: now) { return String.app("Spot open") }
        return event.isSoon(now: now) ? String.app("Soon") : nil
    }

    /// What the pin and its popup show besides the title: "Soon, Room for 4 more, Today, 7:35 PM,
    /// starts in 35 min". Commas instead of "·", as on the card summary.
    static func accessibilityValue(for event: Game, now: Date) -> String {
        [tag(for: event, now: now), event.discoverLine(now: now), EventFormat.cardTime(event, now: now)]
            .compactMap { $0?.replacingOccurrences(of: " · ", with: ", ") }
            .joined(separator: ", ")
    }

    /// Where the pin's point is within the annotation, so MapKit puts it on the coordinate
    /// rather than the bottom of the people row.
    static func anchor(for event: Game, now: Date) -> UnitPoint {
        let above = tag(for: event, now: now) == nil ? 0 : tagHeight + spacing
        let total = above + markerSize.height + 1 + spacing + peopleSize
        return UnitPoint(x: 0.5, y: (above + 1 + tipY) / total)
    }
}

/// Games whose pins would cover each other on screen share this one: a dark green pin with how
/// many, over a dot for each sport. Tapping it lists them (`EventMapView.groupPin`).
struct GroupPin: View {
    var games: [Game]
    var isDimmed: Bool

    private static let markerSize = CGSize(width: 48, height: 60)
    /// From the marker's top to the pin's point, as on `EventPin`.
    private static let tipY: CGFloat = 54
    private static let dotsHeight: CGFloat = 10
    private static let spacing: CGFloat = 4
    /// Puts the pin's point on the coordinate, as `EventPin.anchor` does.
    static let anchor = UnitPoint(x: 0.5, y: (1 + tipY) / (markerSize.height + 1 + spacing + dotsHeight))

    var body: some View {
        let sports = Array(Set(games.map(\.activity))).sorted { $0.sortOrder < $1.sortOrder }

        VStack(spacing: Self.spacing) {
            PinMarker(color: Theme.groupPin) {
                Text(verbatim: "\(games.count)")
                    .font(.rounded(size: 20, .bold))
                    .foregroundStyle(Theme.onAccent)
            }
            .frame(width: Self.markerSize.width, height: Self.markerSize.height, alignment: .top)
            .padding(.top, 1)

            HStack(spacing: 3) {
                ForEach(sports) { sport in
                    Circle()
                        .fill(sport.color)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        .frame(width: Self.dotsHeight, height: Self.dotsHeight)
                }
            }
            .frame(height: Self.dotsHeight)
        }
        .opacity(isDimmed ? 0.45 : 1)
        .animation(.snappy, value: isDimmed)
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel(Text("\(games.count) plans here"))
        // The sport dots are color only.
        .accessibilityValue(Text(verbatim: sports.map(\.name).formatted(.list(type: .and).locale(LanguageSettings.shared.locale))))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text(verbatim: String.app("Lists them")))
    }
}

/// "You" marker: your token in a soft halo with a green dot (Figma "User location pin").
struct UserPin: View {
    var name: String

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            MeToken(name: name, size: 42, ring: 3)
                .padding(14)
                .background(Theme.you.opacity(0.28), in: .circle)
            Circle()
                .fill(Theme.accent)
                .frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .offset(x: -11, y: -11)
        }
        .shadow(color: Theme.shadow.opacity(0.5), radius: 3, y: 2)
        .allowsHitTesting(false)
        .accessibilityLabel("You")
    }
}

/// A region on a zoomed-out map (1.0 map layers): its open plans and its name. Tap to zoom in.
struct RegionBubble: View {
    var region: RegionCount
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(verbatim: "\(region.openCount)")
                    .font(.rounded(size: 17, .bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 34, minHeight: 34)
                    .background(Theme.groupPin, in: .capsule)
                Text(verbatim: region.name)
                    .font(.rounded(.subheadline, .bold))
                    .foregroundStyle(Theme.ink)
            }
            .padding(.leading, 4)
            .padding(.trailing, 14)
            .padding(.vertical, 4)
            .background(Theme.card, in: .capsule)
            .shadow(color: Theme.shadow, radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: region.label))
        .accessibilityHint(Text("Zooms in"))
        .accessibilityIdentifier("region-bubble-\(region.region)")
    }
}

/// The heat layer's look: warmer and wider where more plans were posted this week.
enum HeatStyle {
    static let color = Color.orange

    /// At least the cell's own size, and a share of the screen's height so a hot spot still reads
    /// when the city is small.
    static func radius(_ weight: Int, screenMeters: CLLocationDistance) -> CLLocationDistance {
        let weight = Double(min(weight, 6))
        return max(260 + 60 * weight, screenMeters * (0.02 + 0.008 * weight))
    }

    static func opacity(_ weight: Int) -> Double {
        min(0.12 + 0.07 * Double(weight), 0.45)
    }
}
