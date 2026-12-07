import Foundation
import Combine
import WebKit
import UIKit

struct PortalState: Decodable, Equatable {
    let kind: String
    let label: String?
    let primaryMB: Double?
    let bonusMB: Double?
    let eligible: Bool?
    let free: Bool?
    let buttonDetected: Bool?
    let totalMB: Double?
}

struct RefillOutcome {
    enum Kind { case booked, checked, nothingToDo, loginRequired, verification, busy, blocked, unconfirmed, failed }
    let kind: Kind
    let message: String
    var booked = 0

    var phase: RefillPhase {
        switch kind {
        case .booked: return .success
        case .checked, .nothingToDo, .busy: return .info
        default: return .attention
        }
    }
}

/// Drives the official portal in one WebKit view. The same view is used for
/// sign-in (visible) and for checks and bookings (hidden, also in background).
@MainActor
final class PortalEngine: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = PortalEngine()

    static let start = URL(string: "https://www.alditalk-kundenportal.de/portal/auth/uebersicht/")!
    private static let portalHosts = ["www.alditalk-kundenportal.de", "alditalk-kundenportal.de"]
    private static let loginHost = "login.alditalk-kundenbetreuung.de"
    private static let legacyRecordKey = "simplex.volume.v1"
    private static let pendingKey = "simplex.unconfirmed.v1"
    /// An unconfirmed click is released after this time if the allowance did not grow.
    private static let pendingRelease: TimeInterval = 10 * 60
    private let defaults = UserDefaults.standard
    private let data = WKWebsiteDataStore.default()
    // Login, status checks and booking run in the same live WebKit page.
    // The provider owns its session cookies, including HttpOnly cookies.
    private(set) lazy var portal = makeWebView()
    private var light: WKWebView { portal }
    private var resourceRules: WKContentRuleList?
    private var loginMonitor: Task<Void, Never>?
    private var closeOnSignIn = true
    private var navigationEpoch = 0
    private var activeNavigation: WKNavigation?
    private var lastLoad: Date?
    private var HTTPError: Int?
    private var lightReady = false
    private var didBlockNavigation = false
    private var deadline = Date.distantFuture
    private var origin = "App"
    private var timeLeft: TimeInterval { deadline.timeIntervalSinceNow }
    private let script = Bundle.main.url(forResource: "PortalProbe", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    @Published private(set) var portalPresented = false
    @Published private(set) var portalMessage = "Melde dich bei ALDI TALK an. Bei Erfolg schließt sich dieses Fenster."
    @Published private(set) var record: VolumeRecord?
    @Published private(set) var pending = false
    @Published private(set) var working = false
    @Published private(set) var task: String?
    @Published private(set) var loginNeeded = false
    @Published private(set) var verificationNeeded = false
    @Published private(set) var success = false
    @Published private(set) var successCount = 0
    @Published private(set) var message = "Melde dich zuerst über „Konto“ bei ALDI TALK an."

    private override init() {
        super.init()
        pending = defaults.bool(forKey: Self.pendingKey)
        if pending && defaults.object(forKey: Self.pendingKey + ".date") == nil {
            defaults.set(Date(), forKey: Self.pendingKey + ".date")
        }
        record = SharedStore.record
        if record == nil, let blob = defaults.data(forKey: Self.legacyRecordKey),
           let legacy = try? JSONDecoder().decode(VolumeRecord.self, from: blob) {
            record = legacy
            SharedStore.record = legacy
        }
        if pending { message = "Eine frühere Buchung wird noch bestätigt. Tippe auf „Prüfen“." }
        else if let status = SharedStore.status, status.effectivePhase != .idle, status.effectivePhase != .running {
            message = status.message
            loginNeeded = status.loginRequired == true
        } else if record != nil { message = "Bereit. Nachfüllen geht auch über das Widget, ohne die App zu öffnen." }
    }

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = data
        config.allowsInlineMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        // A real phone-sized frame lets the portal lay out even when the view
        // is not on screen (background runs from widgets and shortcuts).
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 760), configuration: config)
        view.navigationDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.scrollView.contentInsetAdjustmentBehavior = .never
        return view
    }

    // Only decorative resources are dropped; the site's authentication, styles
    // and booking logic are untouched. Full mode never uses these rules.
    private func prepare() async throws {
        if let resourceRules {
            light.configuration.userContentController.removeAllContentRuleLists()
            light.configuration.userContentController.add(resourceRules)
            return
        }
        let rules = """
        [
          {"trigger":{"url-filter":".*","resource-type":["image","media","font"]},"action":{"type":"block"}}
        ]
        """
        let compiled: WKContentRuleList = try await withCheckedThrowingContinuation { cont in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "simplex-lean-v1", encodedContentRuleList: rules) { rule, error in
                if let rule { cont.resume(returning: rule) }
                else { cont.resume(throwing: error ?? NSError(domain: "Simplex", code: 1)) }
            }
        }
        light.configuration.userContentController.add(compiled)
        resourceRules = compiled
    }

    private func isOverview(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", Self.portalHosts.contains(url.host ?? "") else { return false }
        return url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "portal/auth/uebersicht"
    }

    private func known(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil &&
        (url.port == nil || url.port == 443) &&
        (Self.portalHosts.contains(url.host ?? "") || url.host == Self.loginHost)
    }

    private func loadOverview() {
        HTTPError = nil
        didBlockNavigation = false
        lightReady = false
        navigationEpoch += 1
        activeNavigation = portal.load(URLRequest(url: Self.start, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 75))
    }

    // MARK: Visible sign-in

    func openPortal(closeOnSignIn: Bool = true) {
        guard !working, !portalPresented else { return }
        self.closeOnSignIn = closeOnSignIn
        // Keep the actual challenge page (including any ephemeral session state).
        let keepPage = verificationNeeded && portal.url.map(known) == true
        portal.configuration.userContentController.removeAllContentRuleLists()
        portalPresented = true
        portalMessage = keepPage ? "Schließe die erforderliche Prüfung direkt bei ALDI TALK ab."
            : "Melde dich bei ALDI TALK an. Bei Erfolg schließt sich dieses Fenster."
        if !keepPage { loadOverview() }
        loginMonitor?.cancel()
        loginMonitor = Task { [weak self] in
            while !Task.isCancelled {
                await self?.inspectVisiblePortal()
                do { try await Task.sleep(for: .milliseconds(650)) }
                catch { return }
            }
        }
    }

    func closePortal() {
        loginMonitor?.cancel()
        loginMonitor = nil
        portalPresented = false
    }

    private func inspectVisiblePortal() async {
        guard portalPresented, lightReady, !portal.isLoading, let before = portal.url else { return }
        let epoch = navigationEpoch
        guard let state = try? await probe(book: false, authOnly: true),
              portalPresented, !Task.isCancelled, epoch == navigationEpoch, portal.url == before else { return }
        switch state.kind {
        case "ready", "signedIn":
            // No token extraction or new request here. The exact WebView that
            // finished signing in becomes the check/booking WebView.
            lastLoad = Date()
            loginNeeded = false
            verificationNeeded = false
            success = true
            save(state)
            message = pending ? "Angemeldet. Die frühere Buchung wird beim nächsten Prüfen bestätigt."
                : "Erfolgreich angemeldet. Nachfüllen funktioniert jetzt auch über Widget und Kurzbefehl."
            SharedStore.status = RefillStatus(phase: .success, message: "Angemeldet.", date: Date(), loginRequired: false)
            SharedStore.reloadWidgets()
            if closeOnSignIn {
                closePortal()
            } else {
                portalMessage = "Bei ALDI TALK angemeldet. Du kannst dein Konto hier ansehen."
            }
        case "login":
            portalMessage = "Melde dich bei ALDI TALK an. Wähle dort „Angemeldet bleiben“, damit das Widget funktioniert."
        case "verification":
            portalMessage = "Schließe die erforderliche Prüfung direkt bei ALDI TALK ab."
        default: break
        }
    }

    // MARK: Check and refill

    /// Stops the current run at the next safe point (background time ran out).
    func expireNow() { deadline = .distantPast }

    func check(deadline: Date, origin: String) async -> RefillOutcome {
        if let busy = busyOutcome() { return busy }
        begin("check", "Restvolumen wird geprüft …", deadline: deadline, origin: origin)
        defer { end() }
        do {
            let state = try await requestState(fresh: true)
            apply(state)
            var note = ""
            switch resolvePending(state) {
            case .confirmed: return RefillOutcome(kind: .booked, message: message, booked: 1)
            case .held: return RefillOutcome(kind: .unconfirmed, message: message)
            case .released: note = message + " "
            case .none: break
            }
            guard state.kind == "ready" else { return outcome(for: state, confirmed: 0) }
            success = true
            message = note + checkSummary(state)
            return RefillOutcome(kind: .checked, message: message)
        } catch {
            failure()
            return RefillOutcome(kind: .failed, message: message)
        }
    }

    func refill(upToThree: Bool, deadline: Date, origin: String) async -> RefillOutcome {
        if let busy = busyOutcome() { return busy }
        begin(upToThree ? "fill" : "refill",
              upToThree ? "Fülle kostenlos bis 3 GB auf …" : "Prüfe, ob ein Gratis-GB verfügbar ist …",
              deadline: deadline, origin: origin)
        defer { end() }
        let ceiling = upToThree ? 3072 : 0
        var confirmed = 0
        do {
            for _ in 0..<(upToThree ? 3 : 1) {
                try Task.checkCancellation()
                let state = try await requestState(fresh: false, ceilingMB: ceiling)
                apply(state)
                switch resolvePending(state) {
                case .held: return RefillOutcome(kind: .unconfirmed, message: message, booked: confirmed)
                case .confirmed:
                    // The earlier click arrived after all; that was this refill.
                    confirmed += 1
                    if !upToThree { return RefillOutcome(kind: .booked, message: message, booked: confirmed) }
                    continue
                case .released, .none: break
                }
                guard state.kind == "ready", state.free == true, state.eligible == true,
                      let baseline = state.totalMB, baseline.isFinite else {
                    return outcome(for: state, confirmed: confirmed, upToThree: upToThree)
                }
                // Never click without enough time left to see the confirmation.
                guard timeLeft >= 12 else {
                    message = confirmed > 0
                        ? summary(confirmed, state: state) + " Für ein weiteres GB reichte die Hintergrundzeit nicht."
                        : "Zu wenig Hintergrundzeit für eine sichere Buchung. Es wurde nichts gebucht."
                    return RefillOutcome(kind: confirmed > 0 ? .booked : .nothingToDo, message: message, booked: confirmed)
                }

                message = upToThree ? "Buche Gratis-GB \(confirmed + 1) …" : "Buche 1 GB gratis …"
                setPending(baseline)
                let clicked = try await probe(book: true, ceilingMB: ceiling)
                if clicked.kind != "clicked" {
                    markConfirmed() // Explicitly no click, so no uncertain outcome.
                    apply(clicked)
                    return outcome(for: clicked, confirmed: confirmed, upToThree: upToThree)
                }
                let point = clicked.totalMB ?? baseline
                defaults.set(point, forKey: Self.pendingKey + ".base")
                message = "Warte auf die Bestätigung von ALDI TALK …"
                guard let after = try await awaitConfirmation(above: point, ceiling: ceiling) else {
                    let prefix = confirmed > 0 ? "\(confirmed) GB bestätigt. " : ""
                    message = prefix + "Die letzte Buchung ist noch nicht bestätigt. Simplex prüft sie beim nächsten Mal automatisch – kein erneuter Klick."
                    return RefillOutcome(kind: confirmed > 0 ? .booked : .unconfirmed, message: message, booked: confirmed)
                }
                save(after)
                markConfirmed()
                confirmed += 1
                SharedStore.log(gigabytes: 1, origin: origin, totalAfterMB: after.totalMB)
                success = true
                successCount += 1
                message = summary(confirmed, state: after)
                if upToThree && baselineAtCap(after) { break }
            }
            return RefillOutcome(kind: .booked, message: message, booked: confirmed)
        } catch {
            failure()
            if confirmed > 0 { message = summary(confirmed, state: nil) + " " + message }
            return RefillOutcome(kind: confirmed > 0 ? .booked : .failed, message: message, booked: confirmed)
        }
    }

    private func awaitConfirmation(above point: Double, ceiling: Int) async throws -> PortalState? {
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(500))
            if timeLeft <= 0 { return nil }
            if let status = terminalState() { apply(status); return nil }
            // The page may re-render or navigate right after the click.
            guard let after = try? await probe(book: false, ceilingMB: ceiling) else { continue }
            if ["login", "verification", "blocked"].contains(after.kind) { apply(after); return nil }
            if after.kind == "ready", let amount = after.totalMB, amount >= point + 768 { return after }
        }
        // Some portal states only show the new allowance after reloading.
        guard timeLeft >= 8 else { return nil }
        let reloaded = try await requestState(fresh: true, ceilingMB: ceiling, forceReload: true)
        if reloaded.kind == "ready", let amount = reloaded.totalMB, amount >= point + 768 { return reloaded }
        return nil
    }

    private enum PendingResolution { case none, confirmed, released, held }

    private func resolvePending(_ state: PortalState) -> PendingResolution {
        guard pending else { return .none }
        guard state.kind == "ready" || state.kind == "notEligible" else { return .held }
        if let base = defaults.object(forKey: Self.pendingKey + ".base") as? Double,
           let amount = amountForPending(state), amount >= base + 768 {
            let source = defaults.string(forKey: Self.pendingKey + ".origin") ?? origin
            markConfirmed()
            SharedStore.log(gigabytes: 1, origin: source, totalAfterMB: state.totalMB)
            success = true
            successCount += 1
            message = "Nachbuchung bestätigt. Jetzt \(VolumeFormat.label(amount)) im Inland."
            return .confirmed
        }
        let since = defaults.object(forKey: Self.pendingKey + ".date") as? Date ?? .distantPast
        if Date().timeIntervalSince(since) > Self.pendingRelease {
            markConfirmed()
            message = "Die letzte Buchung ist nicht angekommen. Sperre aufgehoben."
            return .released
        }
        message = "Die letzte Buchung wird noch bestätigt. Bitte in ein paar Minuten erneut prüfen."
        return .held
    }

    private func busyOutcome() -> RefillOutcome? {
        if working { return RefillOutcome(kind: .busy, message: "Simplex arbeitet bereits.") }
        if portalPresented { return RefillOutcome(kind: .busy, message: "Das Anmeldefenster ist geöffnet. Schließe es zuerst.") }
        return nil
    }

    private func begin(_ name: String, _ text: String, deadline: Date, origin: String) {
        working = true
        task = name
        success = false
        loginNeeded = false
        verificationNeeded = false
        message = text
        self.deadline = deadline
        self.origin = origin
    }

    private func end() {
        working = false
        task = nil
        deadline = .distantFuture
    }

    private func outcome(for state: PortalState, confirmed: Int, upToThree: Bool = false) -> RefillOutcome {
        switch state.kind {
        case "ready", "notEligible":
            if confirmed > 0 {
                success = true
                message = summary(confirmed, state: state) + (upToThree && baselineAtCap(state)
                    ? " Ein weiteres GB würde das 3-GB-Limit überschreiten."
                    : " Kein weiteres Gratis-GB freigegeben.")
                return RefillOutcome(kind: .booked, message: message, booked: confirmed)
            }
            if upToThree && state.kind == "ready" && state.eligible != true && baselineAtCap(state) {
                message = "Ein weiteres GB würde das 3-GB-Limit überschreiten. Nichts gebucht."
            }
            return RefillOutcome(kind: .nothingToDo, message: message)
        case "login": return RefillOutcome(kind: .loginRequired, message: message, booked: confirmed)
        case "verification": return RefillOutcome(kind: .verification, message: message, booked: confirmed)
        case "blocked": return RefillOutcome(kind: .blocked, message: message, booked: confirmed)
        default: return RefillOutcome(kind: confirmed > 0 ? .booked : .failed, message: message, booked: confirmed)
        }
    }

    private func baselineAtCap(_ state: PortalState) -> Bool {
        state.totalMB.map { $0 + 1024 > 3072 } ?? true
    }

    private func summary(_ count: Int, state: PortalState?) -> String {
        if let total = state?.totalMB { return "\(count) GB gratis nachgefüllt. Jetzt \(VolumeFormat.label(total)) im Inland." }
        return "\(count) GB gratis nachgefüllt."
    }

    private func checkSummary(_ state: PortalState) -> String {
        let amount = state.totalMB ?? state.primaryMB ?? 0
        let head = "Restvolumen \(VolumeFormat.label(amount))."
        if state.eligible == true { return head + " Ein Gratis-GB ist verfügbar." }
        if amount >= 1024 { return head + " Nachfüllen ist ab unter 1 GB möglich." }
        return head + " " + message
    }

    private func amountForPending(_ state: PortalState) -> Double? {
        // Older app versions stored primary allowance only.
        defaults.bool(forKey: Self.pendingKey + ".combined") ? state.totalMB : state.primaryMB
    }

    private func empty(_ kind: String) -> PortalState {
        PortalState(kind: kind, label: nil, primaryMB: nil, bonusMB: nil, eligible: nil, free: nil, buttonDetected: nil, totalMB: nil)
    }

    private func terminalState() -> PortalState? {
        if HTTPError != nil || didBlockNavigation { return empty("blocked") }
        return nil
    }

    private func requestState(fresh: Bool, ceilingMB: Int = 0, forceReload: Bool = false) async throws -> PortalState {
        try await prepare()
        let age = lastLoad.map { Date().timeIntervalSince($0) } ?? .infinity
        if forceReload || !isOverview(light.url) || !lightReady || age > (fresh ? 12 : 30) {
            loadOverview()
            lastLoad = Date()
        }
        // At throttled speeds, let first-party WebKit finish; no repeated reloads.
        for _ in 0..<100 {
            try Task.checkCancellation()
            if timeLeft <= 0 { return empty("slow") }
            if let state = terminalState() { return state }
            if lightReady && !light.isLoading {
                let state = try await probe(book: false, ceilingMB: ceilingMB)
                if ["ready", "login", "verification", "blocked"].contains(state.kind) { return state }
                if state.kind == "unsupported",
                   lastLoad.map({ Date().timeIntervalSince($0) > 10 }) == true { return state }
            }
            try await Task.sleep(for: .milliseconds(650))
        }
        return empty("slow")
    }

    private func probe(book: Bool, authOnly: Bool = false, ceilingMB: Int = 0) async throws -> PortalState {
        guard let url = light.url, known(url), let script, !book || isOverview(url) else { return empty("wrongPage") }
        let result = try await light.callAsyncJavaScript(script + "\nreturn run(shouldBook, detectAuth, capMB);",
            arguments: ["shouldBook": book, "detectAuth": authOnly, "capMB": ceilingMB], in: nil, contentWorld: .defaultClient)
        guard let raw = result as? String else { return empty("unsupported") }
        return try JSONDecoder().decode(PortalState.self, from: Data(raw.utf8))
    }

    private func apply(_ state: PortalState) {
        switch state.kind {
        case "ready", "notEligible":
            save(state)
            lastLoad = Date()
            if state.eligible == true {
                message = "Das Portal bietet ein kostenloses GB an."
            } else if let amount = state.primaryMB, amount + (state.bonusMB ?? 0) >= 1024 {
                message = "Mindestens 1 GB vorhanden – Nachfüllen ist erst unter 1 GB möglich. Nichts gebucht."
            } else if state.buttonDetected == true && state.free != true {
                message = "1-GB-Knopf erkannt, aber kein sicherer Gratis-Hinweis. Es wurde nichts gebucht."
            } else if state.buttonDetected == true {
                message = "Der Gratis-Knopf ist gerade nicht freigegeben. Es wurde nichts gebucht."
            } else {
                message = "Kein eindeutiger 1-GB-Knopf in der Inland-Kachel. Es wurde nichts gebucht."
            }
        case "login":
            loginNeeded = true
            message = "Anmeldung abgelaufen. Öffne Simplex und tippe auf „Konto“, um dich neu anzumelden."
        case "verification":
            verificationNeeded = true
            message = "ALDI TALK verlangt eine Prüfung. Öffne Simplex → „Konto“; die App gibt keinen SMS-Code ein."
        case "blocked":
            message = "Das Portal hat den Zugriff verweigert oder begrenzt. Es erfolgt kein weiterer Versuch."
        case "slow":
            message = timeLeft <= 0 ? "Die Zeit hat nicht gereicht – das Portal antwortete zu langsam. Es wurde nichts ausgelöst."
                : "Das Portal antwortet zu langsam. Es wurde nichts ausgelöst."
        default:
            message = "Die bekannte Inland-Kachel ist nicht eindeutig verfügbar. Es wurde nichts gebucht."
        }
    }

    private func save(_ state: PortalState) {
        guard let label = state.label, let amount = state.primaryMB, amount.isFinite, amount >= 0 else { return }
        let total = state.totalMB
        let shown = (total ?? amount) > amount ? VolumeFormat.label(total ?? amount) : label
        let value = VolumeRecord(label: shown, date: Date(), primaryMB: amount, totalMB: total)
        record = value
        SharedStore.record = value
    }

    private func setPending(_ baseline: Double) {
        pending = true
        defaults.set(baseline, forKey: Self.pendingKey + ".base")
        defaults.set(true, forKey: Self.pendingKey + ".combined")
        defaults.set(Date(), forKey: Self.pendingKey + ".date")
        defaults.set(origin, forKey: Self.pendingKey + ".origin")
        defaults.set(true, forKey: Self.pendingKey)
    }

    private func markConfirmed() {
        pending = false
        for suffix in ["", ".base", ".combined", ".date", ".origin"] {
            defaults.removeObject(forKey: Self.pendingKey + suffix)
        }
    }

    func clearPendingAfterReview() {
        guard !working else { return }
        markConfirmed()
        message = "Sperre zurückgesetzt. Es wurde nichts gebucht."
    }

    func eraseLocalSession() async {
        guard !working else { return }
        working = true
        closePortal()
        portal.stopLoading()
        navigationEpoch += 1
        activeNavigation = portal.loadHTMLString("", baseURL: nil)
        lightReady = false
        await data.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        defaults.removeObject(forKey: Self.legacyRecordKey)
        SharedStore.record = nil
        SharedStore.status = nil
        SharedStore.reloadWidgets()
        record = nil
        lastLoad = nil
        loginNeeded = true
        verificationNeeded = false
        success = false
        message = "Die lokale Sitzung wurde gelöscht."
        working = false
    }

    private func failure() {
        if timeLeft <= 0 {
            message = pending ? "Hintergrundzeit abgelaufen. Die Buchung wird beim nächsten Prüfen bestätigt."
                : "Hintergrundzeit abgelaufen. Es wurde nichts gebucht."
            return
        }
        message = pending ? "Buchungsstatus offen. Simplex prüft ihn beim nächsten Mal; kein erneuter Klick."
            : "Kein sicherer Zugriff auf die ALDI-TALK-Übersicht. Es wurde nichts gebucht."
    }

    // MARK: Navigation policy

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let target = action.request.url else { decisionHandler(.cancel); return }
        if action.targetFrame?.isMainFrame == false {
            decisionHandler((portalPresented && target.scheme == "https") || known(target) ? .allow : .cancel)
            return
        }
        if action.targetFrame == nil {
            decisionHandler(.cancel)
            if portalPresented && known(target) {
                activeNavigation = portal.load(action.request)
            }
            return
        }
        if target.absoluteString == "about:blank" || known(target) {
            decisionHandler(.allow)
        } else {
            if !portalPresented { didBlockNavigation = true }
            else { portalMessage = "Diese externe Seite wird nicht im Anmeldefenster geöffnet." }
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !portalPresented, response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
            HTTPError = http.statusCode
            decisionHandler(.cancel)
        } else { decisionHandler(.allow) }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        activeNavigation = navigation
        navigationEpoch += 1
        lightReady = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let navigation, navigation === activeNavigation { lightReady = true }
    }

    // iOS may end the web process while the app sleeps; reload on next use.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        lightReady = false
        lastLoad = nil
        navigationEpoch += 1
    }
}
