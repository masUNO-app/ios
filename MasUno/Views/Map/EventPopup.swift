import SwiftUI

/// Figma: "Popup" (341:2046) — the game card with a tail, opening from a pin on the map.
struct EventPopup: View {
    @Environment(GameStore.self) private var store
    @Environment(AppViewModel.self) private var appViewModel
    var event: Game
    var viewModel: EventMapViewModel
    /// Set when Leave is tapped, so the confirmation can name the game.
    @State private var leaving: Game?
    /// VoiceOver moves from the pin to the card's summary as the popup opens (A11Y-02).
    @AccessibilityFocusState private var isSummaryFocused: Bool

    var body: some View {
        PlanPopupCard(
            event: event, lineup: store.lineup(for: event),
            shortcuts: shortcuts, summaryFocus: $isSummaryFocused
        ) {
            // For a guest it asks them to make an account, like every other account action.
            BookmarkButton(event: event)
        } actions: {
            // Once you're in, Details and View game open the same screen.
            if event.isGoing, !event.isHostedByMe {
                Button("Leave") { leaving = event }
                    .pill(.secondary, expands: false)
                    .accessibilityLabel(String.app("Leave \(event.title)"))
                    .accessibilityInputLabels([Text("Leave")])
            } else {
                Button("Details") { appViewModel.path.append(.game(event.id)) }
                    .pill(.secondary, expands: false)
                    .accessibilityLabel(String.app("Details, \(event.title)"))
                    .accessibilityInputLabels([Text("Details")])
            }
            primaryAction
        }
        // Guest previews have no names to load.
        .task(id: event.id) {
            guard !event.hidesPeople else { return }
            await store.loadAttendees(event.id)
        }
        // The popup is its own annotation, drawn after the pin, so focus would stay on the pin.
        // Needs checking on a device with VoiceOver, on iOS 18 and 26+: that focus crosses
        // MapKit's annotation hosting. If it doesn't, announce instead from here, e.g.
        // `Announce.post("\(event.title) card. Swipe right for Count me in.")` (plan A11Y-02).
        .task(id: event.id) {
            // Read directly: annotation content doesn't inherit the map's environment.
            guard UIAccessibility.isVoiceOverRunning else { return }
            // After the grow animation (0.4 s).
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            isSummaryFocused = true
        }
        .leaveGameDialog($leaving)
        #if DEBUG
        // `-screen leave-warning`: the Leave dialog, once the join has gone through.
        .task(id: event.isGoing) {
            guard event.isGoing, UserDefaults.standard.string(forKey: "screen") == "leave-warning" else { return }
            try? await Task.sleep(for: .seconds(1))
            leaving = event
        }
        #endif
    }

    @ViewBuilder
    private var primaryAction: some View {
        if event.isHostedByMe {
            Button("Edit plan") { appViewModel.presentGameForm(editing: event.id) }
                .pill(.primary)
        } else if event.isGoing {
            Button("View plan") { appViewModel.path.append(.game(event.id)) }
                .pill(.primary)
                .accessibilityLabel(String.app("View plan, \(event.title)"))
                .accessibilityInputLabels([Text("View plan")])
        } else if event.isFull {
            // Full: look and bookmark, or hear when someone drops out. No joining.
            SpotAlertButton(event: event)
        } else {
            CountMeInButton(event: event) { appViewModel.joinAndOpen(event.id, in: store) }
        }
    }

    /// VoiceOver actions on the card's summary, for the bookmark, Leave and a full plan's alert.
    private var shortcuts: [GameCardShortcut] {
        var shortcuts = [GameCardShortcut(name: store.isSaved(event.id) ? String.app("Remove bookmark") : String.app("Bookmark")) {
            BookmarkButton.toggle(event, store: store, appViewModel: appViewModel)
        }]
        if event.isGoing, !event.isHostedByMe {
            shortcuts.append(GameCardShortcut(name: String.app("Leave")) { leaving = event })
        } else if event.isFull, !event.isGoing, !store.isGuest {
            let isOn = store.hasSpotAlert(event.id)
            shortcuts.append(GameCardShortcut(name: isOn ? String.app("Turn off spot alert") : String.app("Alert me if a spot opens")) {
                withAnimation(.snappy) { store.toggleSpotAlert(event.id) }
            })
        }
        return shortcuts
    }
}

/// The map popup's look (Figma "Popup", 341:2046): the floating plan card with its tail pointing
/// down at the pin. `EventPopup` fills it from the store; onboarding's practice round fills it
/// with a pretend plan, so the two can't drift apart.
struct PlanPopupCard<Accessory: View, Actions: View>: View {
    var event: Game
    var lineup: Lineup
    var now: Date = .now
    var shortcuts: [GameCardShortcut] = []
    var summaryFocus: AccessibilityFocusState<Bool>.Binding? = nil
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var actions: Actions

    /// From the popup's bottom edge (the tail's tip) down to its pin's point.
    static var lift: CGFloat { EventPin.selectedHeight + 6 }

    /// 16 pt from each side of the space it opens in (the screen on a phone, one side of a
    /// fold), as in the Figma; never wider than the Figma card.
    static func width(in available: CGFloat) -> CGFloat {
        min(max(available - 32, 280), 370)
    }

    var body: some View {
        VStack(spacing: 0) {
            GameCard(
                event: event, lineup: lineup,
                status: event.discoverLine(now: now), time: EventFormat.cardTime(event, now: now), isFloating: true,
                shortcuts: shortcuts, summaryFocus: summaryFocus
            ) {
                accessory
            } actions: {
                actions
            }
            // Its own height, whatever MapKit offers: squeezed, the host line cut to "…".
            .fixedSize(horizontal: false, vertical: true)

            CalloutTail()
                .fill(Theme.card)
                .frame(width: 28, height: 13)
                .shadow(color: Theme.shadowInk.opacity(0.12), radius: 3, y: 4)
                // Tucked under the card so the border doesn't show between them.
                .padding(.top, -1)
        }
        // Stops growing here, so the card still fits above its pin; Game details has the full
        // text at any size (A11Y-06). Arianna picks the cap. Before any dialog, which isn't capped.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}
