import UIKit
import UserNotifications

/// Receives the APNs token and notification taps. SwiftUI owns this object through
/// `@UIApplicationDelegateAdaptor`. `PushNotificationService` does the work on the main actor.
nonisolated final class NotificationCenterBridge: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let serviceBox = ServiceBox()

    /// The delegate has to exist before `didFinishLaunching` returns. A cold-launch tap can arrive
    /// before the SwiftUI task connects the service, so that tap is kept and replayed.
    nonisolated func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        MainActor.assumeIsolated {
            // Before the delegate is set, so a background action has a service without a scene.
            let push = AppLaunch.services.push
            _ = serviceBox.install(push)
            push.registerCategories()
            UNUserNotificationCenter.current().delegate = self
        }
        return true
    }

    /// Called once the app has built its services. The real app installs the service before the
    /// delegate is set, so this replay is empty there. It stays for a `connect` that runs first.
    @MainActor
    func connect(_ service: PushNotificationService) async {
        let waiting = serviceBox.install(service)
        UNUserNotificationCenter.current().delegate = self
        service.registerCategories()
        for tap in waiting {
            await service.handle(action: tap.action, payload: tap.payload, reply: tap.reply)
        }
    }

    nonisolated func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        let service = serviceBox.current()
        Task { @MainActor in
            await service?.didRegister(token: token)
        }
    }

    nonisolated func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: any Error
    ) {
        let service = serviceBox.current()
        Task { @MainActor in
            service?.didFailToRegister(error)
        }
    }

    // The completion-handler forms, not the async ones. With the async forms UIKit's completion runs
    // on whatever thread the method finished on (after the "opened" request, a background one),
    // and opening the app from a notification crashed. `finishOnMain` hands it back on the main
    // thread. Marking the class `@MainActor` instead traps on iOS's own queue check.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let payload = NotificationPayload(userInfo: notification.request.content.userInfo)
        let service = serviceBox.current()
        finishOnMain({ service?.presentationOptions(for: payload) ?? [.banner, .sound, .list] }, completion: completionHandler)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        let payload = NotificationPayload(userInfo: response.notification.request.content.userInfo)
        let reply = (response as? UNTextInputNotificationResponse)?.userText
        let tap = PendingTap(action: action, payload: payload, reply: reply)
        finishOnMain({ await self.perform(tap) }, completion: completionHandler)
    }

    /// A background launch has not restored the session yet. A foreground tap already has one.
    @MainActor
    private func perform(_ tap: PendingTap) async {
        // Opening the UI queues its route through launch. Only background actions need
        // a restored session here; launch already restores it for a normal tap.
        let needsRestore = tap.action != UNNotificationDefaultActionIdentifier
            && AppLaunch.services.auth.state == .loading
        await handleNotificationTap(
            drop: AppViewModel.isSignOutPending(),
            restoreSession: needsRestore,
            box: serviceBox,
            tap: tap,
            restore: { await AppLaunch.services.auth.restoreSession() }
        ) { service, tap in
            await service.handle(action: tap.action, payload: tap.payload, reply: tap.reply)
        }
    }
}

/// Runs `work` on the main actor, then calls a UIKit completion handler with its result there, once.
/// UIKit calls the notification delegate on its own queue and expects its completion on the main
/// thread.
nonisolated func finishOnMain<Value: Sendable>(
    _ work: @escaping @MainActor @Sendable () async -> Value,
    completion: @escaping (Value) -> Void
) {
    let done = MainThreadCompletion(completion)
    Task { @MainActor in
        done(await work())
    }
}

/// Carries a completion handler that isn't `Sendable` to the main actor, where it's called.
nonisolated final class MainThreadCompletion<Value>: @unchecked Sendable {
    private let completion: (Value) -> Void

    init(_ completion: @escaping (Value) -> Void) {
        self.completion = completion
    }

    @MainActor func callAsFunction(_ value: Value) {
        completion(value)
    }
}

/// Runs a tap. A sign-out that is still dropping its token is ignored. The session is restored
/// only while launch has not finished, so a foreground tap is not held up on a profile read.
@MainActor
func handleNotificationTap(
    drop: Bool = false,
    restoreSession: Bool,
    box: ServiceBox,
    tap: PendingTap,
    restore: @escaping @MainActor () async -> Void = {},
    handle: @escaping @MainActor (PushNotificationService, PendingTap) async -> Void
) async {
    guard !drop else { return }
    if restoreSession { await restore() }
    if let service = box.service(for: tap) {
        await handle(service, tap)
    }
}

/// A tap that arrived before the service existed. Only the decoded, sendable payload is kept.
nonisolated struct PendingTap: Sendable {
    let action: String
    let payload: NotificationPayload?
    let reply: String?
}

/// Lets the nonisolated delegate callbacks reach the main-actor service.
/// `didFinishLaunching` installs the service before the delegate is set, so a tap can't
/// arrive first in the app. The queue stays for a `connect` that runs before that install.
/// Nonisolated so the bridge can create it outside the main actor.
nonisolated final class ServiceBox: @unchecked Sendable {
    nonisolated(unsafe) private var service: PushNotificationService?
    private var pending: [PendingTap] = []
    private let lock = NSLock()

    /// Stores the service and returns taps that arrived before it.
    func install(_ service: PushNotificationService) -> [PendingTap] {
        lock.lock()
        defer { lock.unlock() }
        self.service = service
        let waiting = pending
        pending = []
        return waiting
    }

    func current() -> PushNotificationService? {
        lock.lock()
        defer { lock.unlock() }
        return service
    }

    /// The service, when it exists. Otherwise keeps the tap for `install`.
    func service(for tap: PendingTap) -> PushNotificationService? {
        lock.lock()
        defer { lock.unlock() }
        if let service { return service }
        pending.append(tap)
        return nil
    }
}
