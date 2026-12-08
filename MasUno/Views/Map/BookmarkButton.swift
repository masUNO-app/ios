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

/// "Count me in" on a card, a popup, a list or Event detail. While a join lockout runs (after
/// leaving too many plans right after joining them), it's "Join in 4:59" instead, greyed out and
/// counting down, like a locked phone's "Try again in 1 minute", and turns back by itself.
struct CountMeInButton: View {
    @Environment(GameStore.self) private var store
    var event: Game
    var action: () -> Void

    var body: some View {
        if store.isClosedToMe(event) {
            CampusOnlyButton(event: event)
        } else if let until = store.joinLock() {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if context.date < until {
                    locked(until: until, now: context.date)
                } else {
                    button
                }
            }
        } else {
            button
        }
    }

    private var button: some View {
        Button("Count me in", action: action)
            .pill(.primary)
            .accessibilityLabel(String.app("Count me in, \(event.title)"))
            .accessibilityInputLabels([Text("Count me in")])
    }

    private func locked(until: Date, now: Date) -> some View {
        let countdown = JoinLockout.countdown(until: until, now: now)
        return Button {} label: {
            // One line in a narrow popup (the Duo folded), digits that don't jitter as they count.
            Text(verbatim: String.app("Join in \(countdown)"))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
            .pill(.primary)
            .disabled(true)
            .accessibilityLabel(String.app("Joining is paused, \(event.title)"))
            .accessibilityValue(String.app("Opens in \(countdown)"))
            .accessibilityHint("You left a lot of plans right after joining")
    }
}

/// "Alert me" on a full plan, where "Count me in" would be: tells you in the app when someone
/// drops out. On a card, a popup or a list of plans; Event detail has its own, with a caption.
struct SpotAlertButton: View {
    @Environment(GameStore.self) private var store
    @Environment(AppViewModel.self) private var appViewModel
    var event: Game

    var body: some View {
        // No alert for a spot you couldn't take.
        if store.isClosedToMe(event) {
            CampusOnlyButton(event: event)
        } else {
            alertButton
        }
    }

    private var alertButton: some View {
        let isOn = store.hasSpotAlert(event.id)

        return Button(isOn ? "Spot alert is on" : "Alert me") {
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

/// Where "Count me in" or "Alert me" would be on a campus-only plan at another campus: "IIT
/// students only", greyed out.
struct CampusOnlyButton: View {
    var event: Game

    var body: some View {
        Button {} label: {
            Label {
                Text(verbatim: event.campusOnlyLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } icon: {
                Image(systemName: "lock.fill")
            }
        }
        .pill(.primary)
        .disabled(true)
        .accessibilityLabel(String.app("\(event.campusOnlyLabel), \(event.title)"))
        .accessibilityHint("Only students at the host's school can join")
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
