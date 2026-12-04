import SwiftUI

/// Save / unsave a game (E17): a small glass circle on the popup's sport header. The icon fills
/// and turns green when saved. (Game details has the same action in its ••• menu.)
struct BookmarkButton: View {
    @Environment(GameStore.self) private var store
    @Environment(AppViewModel.self) private var appViewModel
    var event: Game

    var body: some View {
        let isSaved = store.isSaved(event.id)

        Button {
            Self.toggle(event, store: store, appViewModel: appViewModel)
        } label: {
            BookmarkGlyph(isSaved: isSaved)
        }
        .buttonStyle(.plain)
        .padding(-4)
        .accessibilityLabel(isSaved ? "Remove bookmark" : "Bookmark")
        .sensoryFeedback(.selection, trigger: isSaved)
    }

    /// For a guest it asks them to make an account, like every other account action.
    static func toggle(_ event: Game, store: GameStore, appViewModel: AppViewModel) {
        if store.isGuest {
            appViewModel.requireAccount(.save)
            return
        }
        withAnimation(.snappy) { store.toggleSaved(event.id) }
    }
}

/// "Alert me" on a full plan, where "Count me in" would be: tells you in the app when someone
/// drops out. On a card, a popup or a list of plans; Event detail has its own, with a caption.
struct SpotAlertButton: View {
    @Environment(GameStore.self) private var store
    @Environment(AppViewModel.self) private var appViewModel
    var event: Game

    var body: some View {
        let isOn = store.hasSpotAlert(event.id)

        Button(isOn ? "Spot alert is on" : "Alert me") {
            // A guest is asked to make an account, as for a bookmark.
            if store.isGuest {
                appViewModel.requireAccount(.save)
            } else {
                withAnimation(.snappy) { store.toggleSpotAlert(event.id) }
            }
        }
        .pill(isOn ? .secondary : .primary)
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityLabel(isOn
            ? String.app("Spot alert is on, \(event.title)")
            : String.app("Alert me if a spot opens, \(event.title)"))
        .accessibilityInputLabels(isOn ? [Text("Spot alert is on")] : [Text("Alert me")])
        .accessibilityHint(isOn ? "Turns the spot alert off" : "Tells you when a spot opens")
    }
}

/// The bookmark's glass circle: the icon fills and turns green when saved. Also the practice
/// round's popup, where it's only a picture.
struct BookmarkGlyph: View {
    var isSaved = false

    var body: some View {
        Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(isSaved ? Theme.accent : Theme.ink)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 36, height: 36)
            .appGlass(in: .circle, interactive: true)
            // A 44 pt target around the 36 pt circle; the button's padding takes the room back,
            // so nothing moves (A11Y-19).
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }
}
