import SwiftUI
import UIKit

/// 1.0 tokens, "Room for one more" (SPEC §7.7.2). The colors live in `Assets.xcassets` (Colors/
/// and AccentColor) as named color sets, so they match the Figma variables one-to-one. Views use
/// these, never raw colors. Each has a dark variant (derived in build 9, for Arianna to review); the
/// text, edge and accent colors have High Contrast variants for Increase Contrast (A11Y-17), light
/// and dark. Sport, person and You colors stay the same in dark mode, and so does the dark ink on
/// them (`inkOnColor()`).
enum Theme {
    // MARK: Colors

    /// The one action color: primary buttons, toggles, "You" tokens, focus rings. White label only here.
    static let accent = Color(.accent)
    /// Green text: "Who's going", Host tags, "Add a meet-up spot…", the celebrating headline.
    /// Fills stay `accent`, which is 4.3:1 on the background, short of AA for text (A11Y-15).
    static let accentText = Color(.accentText)
    /// Mint: secondary buttons ("Details", "Not now", "Leave").
    static let accentSoft = Color(.accentSoft)
    /// Screens and sheets.
    static let background = Color(.background)
    /// Cards, popups, dialogs, other people's chat bubbles.
    static let card = Color(.card)
    /// Secondary fills: safety notes, cancelled and past card headers.
    static let surface2 = Color(.surface2)
    /// Titles and body text. Also the label on every sport and person color.
    static let ink = Color(.ink)
    /// Secondary text at any size.
    static let muted = Color(.muted)
    /// Lighter secondary text, at any size: it passes AA on every surface (4.9:1 on the background),
    /// so footnotes, subtitles and the host line use it too.
    static let mutedLarge = Color(.mutedLarge)
    /// Leave game, Cancel game, Sign out, Delete account, as a fill under a white label.
    static let destructive = Color(.destructive)
    /// The same red as text or an icon ("Sign out" on glass, a destructive dialog's icon). Lighter
    /// in dark mode, where the fill's red is too dark to read on a dark surface.
    static let destructiveText = Color(.destructiveText)
    /// Field errors.
    static let error = Color(.error)
    /// The signed-in person, everywhere. Kept out of the other people's palette.
    static let you = Color(.you)
    /// Opaque row separators and the day pill.
    static let separator = Color(.rowSeparator)
    /// Hairline border on cards and fields: ink at 10%, and a solid 3:1 edge under Increase Contrast.
    static let hairline = Color(.hairline)
    /// White in light mode, under the host's note; the card color in dark mode.
    static let paper = Color(.paper)
    /// What shadows are made of: ink in light mode, black in dark mode, where they mostly vanish.
    static let shadowInk = Color(.shadowInk)
    /// Scrim behind a dialog: ink at 35%, black at 55% in dark mode.
    static let scrim = Color(.scrim)
    /// The fade behind the map's search bar: the map's own land color, so it washes the map out
    /// rather than laying a band over it. The background's color in light mode; the dark map's
    /// slate (`#344458`, picked from a dark map screenshot) in dark mode.
    static let mapFade = Color(.mapFade)

    // Derived from the tokens above.

    /// Soft drop shadow under pins and floating cards.
    static let shadow = shadowInk.opacity(0.18)
    /// Label color on `accent` and `destructive` fills, which keep a white label in dark mode too.
    static let onAccent = Color.white
    /// Soft red behind a destructive dialog's icon.
    static let destructiveSoft = destructiveText.opacity(0.12)
    /// A map pin that stands for several games: darker than the soccer and accent greens, so it
    /// reads as "more" rather than as one more game.
    static let groupPin = accent.mix(with: .black, by: 0.35)
    /// A full plan's pin: grey, so it reads as "happening, but no room" next to the sport colors.
    static let fullPin = Color(.mutedLarge).opacity(0.85)

    // MARK: Metrics

    enum Radius {
        /// Small tiles: settings icons, search results, map thumbnails.
        static let tile: CGFloat = 12
        /// Fields and grouped rows.
        static let field: CGFloat = 18
        /// Cards.
        static let card: CGFloat = 22
        /// Popups and dialogs.
        static let dialog: CGFloat = 30
        /// The content sheet over a court header.
        static let sheet: CGFloat = 26
    }

    /// Full-width pill button height.
    static let buttonHeight: CGFloat = 50
    /// Screen side margin.
    static let gutter: CGFloat = 20
    /// Widest a phone-sized column gets on big screens (iPad, iPhone Duo unfolded).
    static let columnWidth: CGFloat = 560
    /// Widest a screen of cards gets (`wideColumn()`): two `CardGrid` columns at most.
    static let wideColumnWidth: CGFloat = 1000
    /// Narrowest a `CardGrid` column gets: a folded iPhone Duo's column, so phones get one.
    static let cardMinWidth: CGFloat = 340

    // MARK: UIKit appearance

    /// Rounded type for the bars and controls SwiftUI hands to UIKit (SPEC §7.7.2, R7-10).
    static func applyAppearance() {
        let ink = UIColor(resource: .ink)
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.font: UIFont.rounded(.largeTitle, weight: .bold), .foregroundColor: ink]
        bar.titleTextAttributes = [.font: UIFont.rounded(.headline, weight: .bold), .foregroundColor: ink]

        // Me · Going / Hosting: mint track, card-white selection. In dark mode the selection is a
        // brighter mint, since the card color there is as dark as the track and hides the choice.
        let segmented = UISegmentedControl.appearance()
        segmented.backgroundColor = UIColor(resource: .accentSoft)
        segmented.selectedSegmentTintColor = UIColor(resource: .segmentThumb)
        let font = UIFont.rounded(.footnote, weight: .bold)
        segmented.setTitleTextAttributes([.foregroundColor: UIColor(resource: .muted), .font: font], for: .normal)
        segmented.setTitleTextAttributes([.foregroundColor: ink, .font: font], for: .selected)
    }
}

extension UIFont {
    /// SF Pro Rounded at a text style's size, following Dynamic Type.
    static func rounded(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        // `scaledFont(for:)` scales from the default size (Large), so start there; the current
        // size's font would be scaled twice at any other text size.
        let defaultSize = UIFont.preferredFont(
            forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
        let base = UIFont.systemFont(ofSize: defaultSize, weight: weight)
        let descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        return UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont(descriptor: descriptor, size: 0))
    }
}

extension Font {
    /// SF Pro Rounded in a text style. Body copy is medium, as in the Figma.
    static func rounded(_ style: Font.TextStyle, _ weight: Font.Weight = .medium) -> Font {
        .system(style, design: .rounded, weight: weight)
    }

    /// A fixed size, for text inside tokens and pins that scale with their circle.
    static func rounded(size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

extension View {
    /// For a color drawn at part opacity (`muted` icons, soft fills): the opacity given, or full
    /// strength under Increase Contrast (A11Y-17), which the color's own variant can't reach.
    func contrastOpacity(_ opacity: Double) -> some View {
        modifier(ContrastOpacity(opacity: opacity))
    }

    /// For content on a sport, person or You color: the fills keep their light values in dark mode,
    /// so what's on them keeps its light colors too (dark ink, light glass). Ink on every sport color.
    func inkOnColor(_ isOn: Bool = true) -> some View {
        modifier(InkOnColor(isOn: isOn))
    }

    /// Card surface: `card` fill, rounded corners, hairline border.
    func cardSurface(radius: CGFloat = Theme.Radius.card) -> some View {
        background(Theme.card, in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.hairline))
    }

    /// Keeps a phone-width column on big screens: centered, or `.leading` under a large title for
    /// a screen that's one list or one text.
    func readableColumn(alignment: Alignment = .center) -> some View {
        frame(maxWidth: Theme.columnWidth).frame(maxWidth: .infinity, alignment: alignment)
    }

    /// For screens made of cards: fills the width up to `wideColumnWidth`, so a `CardGrid` can
    /// put cards side by side, and the content starts under the large title.
    func wideColumn() -> some View {
        frame(maxWidth: Theme.wideColumnWidth).frame(maxWidth: .infinity)
    }
}

extension Color {
    /// Art-only colors (court lines and fills). Everything else comes from the asset catalog.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

private struct InkOnColor: ViewModifier {
    var isOn: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, isOn ? .light : colorScheme)
    }
}

private struct ContrastOpacity: ViewModifier {
    var opacity: Double
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.opacity(contrast == .increased ? 1 : opacity)
    }
}
