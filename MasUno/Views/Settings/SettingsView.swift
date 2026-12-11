import CoreLocation
import SwiftUI

/// Figma: "Settings" (341:2144): grouped cards, a colored icon tile on each row, and Sign out and
/// Delete account as glass pills. Notifications sit above Privacy & safety (E16). The calendar and
/// name-visibility rows are out (R7-5).
struct SettingsView: View {
    @Environment(AppViewModel.self) private var appViewModel
    @Environment(GameStore.self) private var store
    @Environment(PushNotificationService.self) private var push
    @Environment(LanguageSettings.self) private var language
    @Environment(AppearanceSettings.self) private var appearance
    @State private var prefQueue = NotificationPrefQueue()
    @State private var prefsLoaded = false
    @State private var prefsFailed = false
    @State private var confirmsSignOut = false
    @State private var confirmsDelete = false
    @State private var showsBuildNumber = false
    @State private var showsFeedback = false
    /// `props_leaderboard_opt_in`; nil until it loads (or if props are off).
    @State private var leaderboardOptIn: Bool?
    @State private var locationStatus = LocationService.authorizationStatus
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            // Side by side in open landscape, stacked otherwise. Spacing 10 keeps phones as they were.
            CardGrid(spacing: 10) {
                // One grid item, so the cards after them pair up as before in open landscape.
                VStack(alignment: .leading, spacing: 10) {
                    section("Language") {
                        choiceRow("App language", systemImage: "globe", color: Theme.accentSoft) {
                            menuPicker(
                                "App language", selection: Bindable(language).preference,
                                identifier: "app-language-picker", name: languageName
                            )
                        }
                    }
                    section("Appearance") {
                        choiceRow("Light or dark", systemImage: "circle.lefthalf.filled", color: Theme.you.opacity(0.55)) {
                            menuPicker(
                                "Appearance", selection: Bindable(appearance).preference,
                                identifier: "appearance-picker", name: appearanceName
                            )
                        }
                    }
                }

                section("Notifications") {
                    if push.authorizationStatus == .denied {
                        Button {
                            openURL(UIApplication.openSettingsURL)
                        } label: {
                            row(
                                "Notifications are off in iOS Settings",
                                subtitle: Text("Open Settings"),
                                systemImage: "bell.slash",
                                color: Theme.separator,
                                trailing: "arrow.up.forward"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    if prefsLoaded {
                        notificationSwitches
                    } else if prefsFailed {
                        Button {
                            Task { await loadPrefs() }
                        } label: {
                            row(
                                "Couldn't load notification settings",
                                subtitle: Text("Try again"),
                                systemImage: "arrow.clockwise",
                                color: Theme.separator,
                                trailing: nil
                            )
                        }
                        .buttonStyle(.plain)
                    } else {
                        // The same rows, as placeholders, so nothing under them moves when they load.
                        notificationSwitches
                            .redacted(reason: .placeholder)
                            .disabled(true)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text("Loading notification settings"))
                    }
                }

                section("Privacy & safety") {
                    // iOS owns the setting, so the row goes straight to it.
                    Button {
                        openURL(UIApplication.openSettingsURL)
                    } label: {
                        row(
                            "Location", subtitle: Text(locationSubtitle), systemImage: "mappin.and.ellipse",
                            color: Color(.sportVolleyball).opacity(0.45), trailing: "arrow.up.forward"
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens iPhone Settings")
                    if store.profile?.sharesActivity != nil { activitySwitch }
                    if leaderboardOptIn != nil { leaderboardSwitch }
                    NavigationLink(value: Route.blockedPeople) {
                        row("Blocked people", subtitle: Text(blockedSubtitle), systemImage: "nosign", color: Color(.person5).opacity(0.5))
                    }
                    NavigationLink(value: Route.guidelines) {
                        row("Community guidelines", subtitle: Text("What everyone agrees to"), systemImage: "checkmark.shield", color: Theme.accentSoft)
                    }
                }

                section("About") {
                    Link(destination: appViewModel.config.privacyURL) {
                        row("Privacy & Terms", subtitle: Text("Opens our website"), systemImage: "hand.raised", color: Theme.you.opacity(0.6), trailing: "arrow.up.forward")
                    }
                    .accessibilityHint("Opens in Safari")
                    Button {
                        showsFeedback = true
                    } label: {
                        row("Send feedback", subtitle: Text("Report a bug or share an idea"), systemImage: "bubble.left", color: Color(.sportSoccer).opacity(0.35))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("send-feedback")
                    if let mail = appViewModel.config.supportMailURL {
                        Link(destination: mail) {
                            row("Contact us", subtitle: Text(verbatim: appViewModel.config.supportEmail), systemImage: "envelope", color: Color(.person1).opacity(0.5), trailing: "arrow.up.forward")
                        }
                        .accessibilityHint("Opens Mail")
                    }
                    row("Version", subtitle: Text(verbatim: versionText), systemImage: "info", color: Theme.separator, trailing: nil)
                        .accessibilityElement(children: .combine)
                }

                // The third grid item, so it's one column wide and lands under Privacy & safety
                // when there are two.
                VStack(spacing: 14) {
                    Button("Sign out") { confirmsSignOut = true }
                        .pill(.quietDestructive)
                    Button("Delete account") { confirmsDelete = true }
                        .pill(.quietDestructive)
                }
                .padding(.top, 16)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, 24)
            .wideColumn()
        }
        .background(Theme.background)
        .navigationTitle(String.app("Settings"))
        .navigationBarTitleDisplayMode(.large)
        // Side by side: the preferences don't wait for the system's permission answer.
        .task { await push.refreshAuthorization() }
        .task { await loadPrefs() }
        .task { leaderboardOptIn = try? await store.propsLeaderboardOptIn() }
        .task { showsBuildNumber = !(await BuildChannel.isAppStore) }
        .onAppear {
            // Opened before: start from the account's last known settings, then refresh quietly.
            if !prefsLoaded, let known = push.lastKnownPrefs {
                prefQueue.replace(known)
                prefsLoaded = true
            }
            locationStatus = LocationService.authorizationStatus
            #if DEBUG
            switch UserDefaults.standard.string(forKey: "screen") {
            case "sign-out": confirmsSignOut = true
            case "delete-account": confirmsDelete = true
            case "feedback": showsFeedback = true
            default: break
            }
            #endif
        }
        // Back from iPhone Settings: show the new answer.
        .onChange(of: scenePhase) {
            locationStatus = LocationService.authorizationStatus
            if scenePhase == .active {
                Task {
                    await push.refreshAuthorization()
                    if prefsFailed { await loadPrefs() }
                }
            }
        }
        .sheet(isPresented: $showsFeedback) { FeedbackSheet() }
        .dialog(isPresented: $confirmsSignOut) {
            DialogCard(
                systemImage: "rectangle.portrait.and.arrow.right", tone: .destructive,
                title: Text("Sign out?"),
                message: Text("Your plans and saved spots stay put. Sign back in anytime with your school email."),
                confirm: DialogAction("Sign out") { Task { await appViewModel.signOut(store: store) } },
                cancel: DialogAction("Cancel")
            )
        }
        .dialog(isPresented: $confirmsDelete) {
            DialogCard(
                systemImage: "trash", tone: .destructive,
                title: Text("Delete your account?"),
                message: Text("We'll remove your profile, cancel the plans you host and give up your spots right away. People in your plans will see a spot open up."),
                footnote: Text("This can't be undone."),
                confirm: DialogAction("Delete account") { Task { await appViewModel.deleteAccount(store: store) } },
                cancel: DialogAction("Keep my account")
            )
        }
    }

    private var choiceLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 14))
    }

    /// Icon tile, title and a menu of choices: App language, Light or dark.
    private func choiceRow(
        _ title: LocalizedStringKey, systemImage: String, color: Color, @ViewBuilder picker: () -> some View
    ) -> some View {
        HStack(spacing: 14) {
            IconTile(systemImage: systemImage, color: color)
            // The picker goes under the title at accessibility sizes (A11Y-06).
            choiceLayout {
                Text(title)
                    .font(.rounded(.body))
                    .foregroundStyle(Theme.ink)
                    // The menu picker under it would otherwise squeeze it to "…".
                    .fixedSize(horizontal: false, vertical: typeSize.isAccessibilitySize)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                picker()
            }
        }
        .padding(.horizontal, 14)
        // Room around the stacked picker at accessibility sizes; smaller sizes keep the row.
        .padding(.vertical, typeSize.isAccessibilitySize ? 8 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 58)
    }

    @ViewBuilder
    private func menuPicker<Choice: CaseIterable & Identifiable & Hashable>(
        _ label: LocalizedStringKey, selection: Binding<Choice>, identifier: String, name: @escaping (Choice) -> Text
    ) -> some View where Choice.AllCases: RandomAccessCollection {
        let picker = Picker(label, selection: selection) {
            ForEach(Choice.allCases) { name($0).tag($0) }
        }
        if typeSize.isAccessibilitySize {
            // The menu picker's own button cuts a wrapped choice to one line, so at accessibility
            // sizes the same choices hang off a label that wraps (A11Y-06).
            Menu {
                picker
            } label: {
                HStack(spacing: 6) {
                    name(selection.wrappedValue)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(.rounded(.subheadline))
                .foregroundStyle(Theme.ink)
            }
            .accessibilityLabel(Text(label))
            .accessibilityValue(name(selection.wrappedValue))
            .accessibilityIdentifier(identifier)
        } else {
            picker
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Theme.ink)
                .font(.rounded(.subheadline))
                .accessibilityIdentifier(identifier)
        }
    }

    private func languageName(_ preference: LanguageSettings.Preference) -> Text {
        switch preference {
        case .system: Text("Device language")
        case .en: Text(verbatim: "English")
        case .es: Text(verbatim: "Español")
        }
    }

    private func appearanceName(_ preference: AppearanceSettings.Preference) -> Text {
        switch preference {
        case .system: Text("System")
        case .light: Text("Light")
        case .dark: Text("Dark")
        }
    }

    /// The six switches and their notes, in one column: loaded, or as the loading placeholder.
    private var notificationSwitches: some View {
        VStack(spacing: 0) {
            preference("Plans that match your interests", key: \.interestMatch, systemImage: "heart", color: Color(.sportSoccer).opacity(0.35))
            preference("A spot opens up", key: \.spotOpen, systemImage: "person.badge.plus", color: Color(.person4).opacity(0.45))
            preference("Plan reminders", key: \.reminders, systemImage: "clock", color: Color(.person1).opacity(0.5))
            preference("Updates on plans you host", key: \.hosting, systemImage: "megaphone", color: Color(.sportBasketball).opacity(0.35))
            preference("Group chat messages", key: \.chat, systemImage: "bubble.left.and.bubble.right", color: Color(.sportVolleyball).opacity(0.45))
            // Mentions have no switch: they notify even with this one off (NOTIF §3.5).
            Text("You're still notified when someone mentions you.")
                .font(.rounded(.footnote))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            preference("Tips to get out there", key: \.winback, systemImage: "sparkles", color: Theme.you.opacity(0.55))
            Text("Cancellations, changes and You're in are always on.")
                .font(.rounded(.footnote))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
        }
    }

    private func loadPrefs() async {
        prefsFailed = false
        let edits = prefQueue.edits
        do {
            let fresh = try await push.fetchPrefs()
            // A switch flipped while this read was on its way is newer; its own save wins.
            if prefQueue.edits == edits { prefQueue.replace(fresh) }
            prefsLoaded = true
        } catch {
            // Settings already on screen (from the last visit) stay; only a first load offers a retry.
            if !prefsLoaded { prefsFailed = true }
        }
    }

    private var locationSubtitle: LocalizedStringKey {
        switch locationStatus {
        case .authorizedWhenInUse, .authorizedAlways: "While using the app"
        case .denied, .restricted: "Off"
        default: "Not set"
        }
    }

    private var blockedSubtitle: LocalizedStringKey {
        switch store.blockedPeople.count {
        case 0: "No one"
        case 1: "1 person"
        default: "\(store.blockedPeople.count) people"
        }
    }

    /// "1.0 (1)" everywhere but the public App Store, where it's just "1.0". It starts without the
    /// build so an App Store install never flashes it.
    private var versionText: String {
        guard showsBuildNumber else { return AppConfig.currentVersion }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(AppConfig.currentVersion) (\(build))"
    }

    /// "Read receipts and last active" (1.2). Off works both ways, so the subtitle says so.
    private var activitySwitch: some View {
        Toggle(isOn: Binding(
            get: { store.profile?.sharesActivity ?? true },
            set: { on in Task { await store.setActivitySharing(on) } }
        )) {
            HStack(spacing: 14) {
                IconTile(systemImage: "eye", color: Color(.person4).opacity(0.45))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Read receipts and last active")
                        .font(.rounded(.body))
                        .foregroundStyle(Theme.ink)
                    Text("When it's off, you won't see other people's either")
                        .font(.rounded(.footnote))
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .tint(Theme.accent)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 58)
        .accessibilityIdentifier("activity-sharing")
    }

    /// "Show me on the leaderboard" (props, 1.0). Off by default; your own rank shows either way.
    private var leaderboardSwitch: some View {
        Toggle(isOn: Binding(
            get: { leaderboardOptIn ?? false },
            set: { newValue in
                let previous = leaderboardOptIn
                leaderboardOptIn = newValue
                Task {
                    do {
                        try await store.setPropsLeaderboardOptIn(newValue)
                    } catch {
                        leaderboardOptIn = previous
                        store.notice = (error as? DomainError)?.message ?? DomainError.unknown("").message
                    }
                }
            }
        )) {
            HStack(spacing: 14) {
                IconTile(systemImage: "trophy", color: Color(.person1).opacity(0.5))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Show me on the leaderboard")
                        .font(.rounded(.body))
                        .foregroundStyle(Theme.ink)
                    Text("Top teammates on campus, by props")
                        .font(.rounded(.footnote))
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .tint(Theme.accent)
        .padding(.horizontal, 14)
        .padding(.vertical, typeSize.isAccessibilitySize ? 8 : 0)
        .frame(minHeight: 58)
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.rounded(.footnote, .bold))
                .foregroundStyle(Theme.ink)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { rows() }
                .padding(.vertical, 6)
                .cardSurface()
        }
    }

    /// Icon tile, title over subtitle, and a chevron (or another symbol, or nothing).
    private func preference(
        _ title: LocalizedStringKey, key: WritableKeyPath<NotificationPrefs, Bool>, systemImage: String, color: Color
    ) -> some View {
        Toggle(isOn: Binding(
            get: { prefQueue.displayed[keyPath: key] },
            set: { newValue in
                prefQueue.set(key, to: newValue, send: { snapshot in
                    try await push.setPrefs(snapshot)
                }, onFailure: { error in
                    store.notice = error.message
                })
            }
        )) {
            HStack(spacing: 14) {
                IconTile(systemImage: systemImage, color: color)
                Text(title)
                    .font(.rounded(.body))
                    .foregroundStyle(Theme.ink)
            }
        }
        .tint(Theme.accent)
        .padding(.horizontal, 14)
        // Room around wrapped titles at accessibility sizes; smaller sizes keep their rows.
        .padding(.vertical, typeSize.isAccessibilitySize ? 8 : 0)
        .frame(minHeight: 58)
    }

    private func row(
        _ title: LocalizedStringKey, subtitle: Text, systemImage: String, color: Color,
        trailing: String? = "chevron.right"
    ) -> some View {
        HStack(spacing: 14) {
            IconTile(systemImage: systemImage, color: color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.rounded(.body))
                    .foregroundStyle(Theme.ink)
                subtitle
                    .font(.rounded(.footnote))
                    .foregroundStyle(Theme.muted)
            }
            // Wraps at accessibility sizes, where one line would cut most of it off (A11Y-06).
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let trailing {
                RowAccessory(systemImage: trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, typeSize.isAccessibilitySize ? 8 : 0)
        .frame(minHeight: 58)
        .contentShape(.rect)
    }
}

/// The four rules everyone agrees to in onboarding (SPEC §7.5).
struct CommunityGuidelinesView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("masUNO works because people show up and play nice.")
                    .font(.rounded(.body))
                    .foregroundStyle(Theme.muted)
                CommunityRules()
                    .padding(18)
                    .cardSurface()
                SafetyNote(text: "Anything feel off? You can report or block anyone from a plan's Who's going list.")
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 4)
            .readableColumn(alignment: .leading)
        }
        .background(Theme.background)
        .navigationTitle(String.app("Community guidelines"))
        .navigationBarTitleDisplayMode(.large)
    }
}
