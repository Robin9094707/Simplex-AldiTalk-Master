import UIKit
import BackgroundTasks
import UserNotifications

/// Entry point for every check and refill: the app UI, widgets, controls,
/// Shortcuts and the automatic background refresh all go through here.
@MainActor
final class RefillService {
    static let shared = RefillService()

    enum Origin {
        case app, intent, automatic

        var label: String {
            switch self {
            case .app: return "App"
            case .intent: return "Widget / Kurzbefehl"
            case .automatic: return "Automatisch"
            }
        }
    }

    private var lastLoginNotice: Date?

    func refill(upToThree: Bool, origin: Origin) async -> RefillOutcome {
        await run(origin: origin, startText: upToThree ? "Füllt bis 3 GB auf …" : "Nachfüllen läuft …") { engine, deadline in
            await engine.refill(upToThree: upToThree, deadline: deadline, origin: origin.label)
        }
    }

    func check(origin: Origin) async -> RefillOutcome {
        await run(origin: origin, startText: "Prüft Restvolumen …") { engine, deadline in
            await engine.check(deadline: deadline, origin: origin.label)
        }
    }

    private func run(origin: Origin, startText: String,
                     _ work: (PortalEngine, Date) async -> RefillOutcome) async -> RefillOutcome {
        let engine = PortalEngine.shared
        let app = UIApplication.shared
        // Ask iOS for extra time so the run can finish when the app is not
        // visible (widget, control, Shortcuts, or the user leaves the app).
        let grant = BackgroundGrant { engine.expireNow() }
        defer { grant.end() }

        let foreground = app.applicationState == .active
        let budget: TimeInterval = foreground ? 150 : max(4, min(app.backgroundTimeRemaining - 4, 150))
        if !engine.working {
            SharedStore.status = RefillStatus(phase: .running, message: startText, date: Date(), loginRequired: false)
            SharedStore.reloadWidgets()
        }

        let outcome = await work(engine, Date().addingTimeInterval(budget))

        if outcome.kind != .busy {
            SharedStore.status = RefillStatus(phase: outcome.phase, message: outcome.message, date: Date(),
                                              loginRequired: outcome.kind == .loginRequired || outcome.kind == .verification)
            SharedStore.reloadWidgets()
        }
        notifyIfNeeded(outcome, origin: origin, visible: app.applicationState == .active)
        return outcome
    }

    private func notifyIfNeeded(_ outcome: RefillOutcome, origin: Origin, visible: Bool) {
        guard !visible, SharedStore.notify else { return }
        let title: String
        switch outcome.kind {
        case .booked:
            title = outcome.booked > 1 ? "\(outcome.booked) GB nachgefüllt" : "1 GB nachgefüllt"
        case .loginRequired, .verification:
            // Automatic runs remind at most every six hours.
            if origin == .automatic, let last = lastLoginNotice, Date().timeIntervalSince(last) < 6 * 3600 { return }
            lastLoginNotice = Date()
            title = "Anmeldung erforderlich"
        case .unconfirmed:
            title = "Buchung wird bestätigt"
        case .checked, .nothingToDo:
            if origin == .automatic { return }
            title = "Simplex"
        case .busy:
            return
        case .blocked, .failed:
            if origin == .automatic { return }
            title = "Nachfüllen nicht möglich"
        }
        Notifier.post(title: title, body: outcome.message)
    }
}

/// Wraps UIApplication background time; ends exactly once.
@MainActor
final class BackgroundGrant {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(onExpire: @escaping @MainActor () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: "Simplex-Nachfüllen") { [weak self] in
            MainActor.assumeIsolated {
                onExpire()
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

enum Notifier {
    static func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    static func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = "simplex.refill"
        let request = UNNotificationRequest(identifier: "simplex.refill.result", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

/// Opt-in automatic refill. iOS decides when (and whether) the app gets
/// background time; there is no fixed interval.
enum AutoRefill {
    static let identifier = "eu.simplex.alditalkmaster.refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            MainActor.assumeIsolated { handle(refresh) }
        }
    }

    static func schedule() {
        guard SharedStore.autoRefill else { cancel(); return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }

    @MainActor
    private static func handle(_ task: BGAppRefreshTask) {
        schedule()
        guard SharedStore.autoRefill else {
            task.setTaskCompleted(success: true)
            return
        }
        let work = Task { @MainActor in
            let outcome = await RefillService.shared.refill(upToThree: false, origin: .automatic)
            task.setTaskCompleted(success: outcome.kind != .failed)
        }
        task.expirationHandler = {
            work.cancel()
            Task { @MainActor in PortalEngine.shared.expireNow() }
        }
    }
}
