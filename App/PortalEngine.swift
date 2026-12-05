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

struct VolumeRecord: Codable {
    let label: String
    let date: Date
    let primaryMB: Double
    let totalMB: Double?
}

@MainActor
final class PortalEngine: NSObject, ObservableObject, WKNavigationDelegate {
    static let start = URL(string: "https://www.alditalk-kundenportal.de/portal/auth/uebersicht/")!
    private static let portalHosts = ["www.alditalk-kundenportal.de", "alditalk-kundenportal.de"]
    private static let loginHost = "login.alditalk-kundenbetreuung.de"
    private static let recordKey = "simplex.volume.v1"
    private static let pendingKey = "simplex.unconfirmed.v1"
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
    private let script = Bundle.main.url(forResource: "PortalProbe", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    @Published private(set) var portalPresented = false
    @Published private(set) var portalMessage = "Melde dich bei ALDI TALK an. Bei Erfolg schließt sich dieses Fenster."
    @Published private(set) var record: VolumeRecord?
    @Published private(set) var pending = false
    @Published private(set) var working = false
    @Published private(set) var loginNeeded = false
    @Published private(set) var verificationNeeded = false
    @Published private(set) var success = false
    @Published private(set) var message = "Melde dich zuerst über „Konto öffnen“ bei ALDI TALK an."

    override init() {
        super.init()
        pending = defaults.bool(forKey: Self.pendingKey)
        if let blob = defaults.data(forKey: Self.recordKey) {
            record = try? JSONDecoder().decode(VolumeRecord.self, from: blob)
        }
        if pending { message = "Eine frühere Buchung ist ungeklärt. Prüfe sie zuerst im Portal." }
        else if record != nil { message = "Letzter gespeicherter Stand. Zum Aktualisieren auf „Prüfen“ tippen." }
    }

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = data
        config.allowsInlineMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: .zero, configuration: config)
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
            message = pending ? "Angemeldet. Bitte prüfe die frühere Buchung im Portal."
                : "Erfolgreich angemeldet. Du kannst jetzt prüfen oder gratis nachbuchen."
            if closeOnSignIn {
                closePortal()
            } else {
                portalMessage = "Bei ALDI TALK angemeldet. Du kannst dein Konto hier ansehen."
            }
        case "login":
            portalMessage = "Melde dich bei ALDI TALK an. Wähle dort bei Bedarf „Angemeldet bleiben“."
        case "verification":
            portalMessage = "Schließe die erforderliche Prüfung direkt bei ALDI TALK ab."
        default: break
        }
    }

    func refresh() async {
        guard !working, !portalPresented else { return }
        working = true
        success = false
        loginNeeded = false
        verificationNeeded = false
        message = "Restvolumen wird geprüft …"
        defer { working = false }
        do {
            let state = try await requestState(fresh: true)
            apply(state)
            if pending, let baseline = defaults.object(forKey: Self.pendingKey + ".base") as? Double,
               state.kind == "ready", let amount = amountForPending(state), amount >= baseline + 768 {
                markConfirmed()
                success = true
                message = "Nachbuchung bestätigt. Jetzt \(state.label ?? "mehr Datenvolumen") im Inland."
            } else if pending && state.kind == "ready" {
                message = "Frühere Buchung ungeklärt. Bitte zuerst die Buchungsübersicht prüfen."
            }
        } catch { failure() }
    }

    func buy(upToThree: Bool = false) async {
        guard !working, !pending, !portalPresented else { return }
        working = true
        success = false
        loginNeeded = false
        verificationNeeded = false
        message = "Prüfe, ob die kostenlose Nachbuchung verfügbar ist …"
        defer { working = false }
        let ceiling = upToThree ? 3072 : 0
        var confirmed = 0
        do {
            for _ in 0..<(upToThree ? 3 : 1) {
                try Task.checkCancellation()
                let state = try await requestState(fresh: false, ceilingMB: ceiling)
                apply(state)
                guard state.kind == "ready", state.free == true, state.eligible == true,
                      let baseline = state.totalMB, baseline.isFinite else {
                    if confirmed > 0 && state.kind == "ready" {
                        success = true
                        message = summary(confirmed, state: state) +
                            (baselineAtCap(state) ? " Ein weiteres GB würde das 3-GB-Limit überschreiten."
                                                 : " Das Portal bietet kein weiteres passendes Gratis-GB an.")
                    } else if upToThree && state.kind == "ready" && baselineAtCap(state) {
                        message = "Ein weiteres GB würde das 3-GB-Limit überschreiten. Nichts gebucht."
                    }
                    return
                }
                guard UIApplication.shared.applicationState == .active else {
                    message = confirmed > 0 ? summary(confirmed, state: state) + " Vorgang im Hintergrund gestoppt."
                        : "Öffne die App, um die kostenlose Nachbuchung zu bestätigen."
                    return
                }

                // One in-flight click at most. Only proceed on a confirmed increase.
                pending = true
                defaults.set(baseline, forKey: Self.pendingKey + ".base")
                defaults.set(true, forKey: Self.pendingKey + ".combined")
                defaults.set(true, forKey: Self.pendingKey)
                let clicked = try await probe(book: true, ceilingMB: ceiling)
                if clicked.kind != "clicked" {
                    markConfirmed() // Explicitly no click, so no uncertain outcome.
                    apply(clicked)
                    if confirmed > 0 && clicked.kind == "notEligible" {
                        success = true
                        message = summary(confirmed, state: clicked) + " Kein weiteres Gratis-GB freigegeben."
                    }
                    return
                }
                let point = clicked.totalMB ?? baseline
                defaults.set(point, forKey: Self.pendingKey + ".base")
                message = "Warte auf die Bestätigung von ALDI TALK …"
                var verified: PortalState?
                for _ in 0..<18 {
                    try await Task.sleep(for: .milliseconds(500))
                    if let status = terminalState() { apply(status); return }
                    let after = try await probe(book: false, ceilingMB: ceiling)
                    if ["login", "verification", "blocked"].contains(after.kind) {
                        apply(after); return
                    }
                    if after.kind == "ready", let amount = after.totalMB, amount >= point + 768 {
                        verified = after
                        break
                    }
                }
                guard let after = verified else {
                    let prefix = confirmed > 0 ? "\(confirmed) GB bestätigt. " : ""
                    message = prefix + "Letzte Buchung nicht sicher bestätigt. Prüfe im Portal; kein erneuter Versuch."
                    return
                }
                save(after)
                markConfirmed()
                confirmed += 1
                success = true
                message = summary(confirmed, state: after)
                if upToThree && baselineAtCap(after) { return }
            }
        } catch { failure() }
    }

    private func baselineAtCap(_ state: PortalState) -> Bool {
        state.totalMB.map { $0 + 1024 > 3072 } ?? true
    }

    private func summary(_ count: Int, state: PortalState) -> String {
        if let total = state.totalMB { return "\(count) GB gratis nachgebucht. Inlandsvolumen: \(volumeLabel(total))." }
        return "\(count) GB gratis nachgebucht."
    }

    private func volumeLabel(_ mb: Double) -> String {
        if mb < 1024 { return "\(Int(mb.rounded())) MB" }
        let value = (mb / 1024).formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "de_DE")))
        return "\(value) GB"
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

    private func requestState(fresh: Bool, ceilingMB: Int = 0) async throws -> PortalState {
        try await prepare()
        let age = lastLoad.map { Date().timeIntervalSince($0) } ?? .infinity
        if !isOverview(light.url) || !lightReady || age > (fresh ? 12 : 30) {
            loadOverview()
            lastLoad = Date()
        }
        // At throttled speeds, let first-party WebKit finish; no repeated reloads.
        for _ in 0..<100 {
            try Task.checkCancellation()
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
                message = "Mindestens 1 GB vorhanden. Kein weiteres Gratis-GB für diese Aktion freigegeben."
            } else if state.buttonDetected == true && state.free != true {
                message = "1-GB-Knopf erkannt, aber kein sicherer Gratis-Hinweis. Es wurde nichts gebucht."
            } else if state.buttonDetected == true {
                message = "Der Gratis-Knopf ist gerade nicht freigegeben. Es wurde nichts gebucht."
            } else {
                message = "Kein eindeutiger 1-GB-Knopf in der Inland-Kachel. Es wurde nichts gebucht."
            }
        case "login":
            loginNeeded = true
            message = "ALDI TALK zeigt die Anmeldung. Tippe auf „Konto öffnen“, um dich anzumelden."
        case "verification":
            verificationNeeded = true
            message = "ALDI TALK verlangt eine Prüfung. Öffne das Konto; die App gibt keinen SMS-Code ein."
        case "blocked":
            message = "Das Portal hat den Zugriff verweigert oder begrenzt. Es erfolgt kein weiterer Versuch."
        case "slow":
            message = "Das Portal antwortet zu langsam. Es wurde nichts ausgelöst."
        default:
            message = "Die bekannte Inland-Kachel ist nicht eindeutig verfügbar. Es wurde nichts gebucht."
        }
    }

    private func save(_ state: PortalState) {
        guard let label = state.label, let amount = state.primaryMB, amount.isFinite, amount >= 0 else { return }
        let total = state.totalMB
        let shown = (total ?? amount) > amount ? volumeLabel(total ?? amount) : label
        let value = VolumeRecord(label: shown, date: Date(), primaryMB: amount, totalMB: total)
        record = value
        if let blob = try? JSONEncoder().encode(value) { defaults.set(blob, forKey: Self.recordKey) }
    }

    private func markConfirmed() {
        pending = false
        defaults.removeObject(forKey: Self.pendingKey)
        defaults.removeObject(forKey: Self.pendingKey + ".base")
        defaults.removeObject(forKey: Self.pendingKey + ".combined")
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
        defaults.removeObject(forKey: Self.recordKey)
        record = nil
        lastLoad = nil
        loginNeeded = true
        verificationNeeded = false
        success = false
        message = "Die lokale Sitzung wurde gelöscht."
        working = false
    }

    private func failure() {
        message = pending ? "Buchungsstatus offen. Bitte im Portal prüfen; kein erneuter Klick."
            : "Kein sicherer Zugriff auf die ALDI-TALK-Übersicht. Es wurde nichts gebucht."
    }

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
}
