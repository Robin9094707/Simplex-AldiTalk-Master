import SwiftUI
import AppIntents
import WebKit

struct SimplexShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefillIntent(),
            phrases: ["Daten nachfüllen mit \(.applicationName)", "\(.applicationName) nachfüllen"],
            shortTitle: "Nachfüllen",
            systemImageName: "bolt.fill"
        )
        AppShortcut(
            intent: CheckDataIntent(),
            phrases: ["Datenvolumen prüfen mit \(.applicationName)"],
            shortTitle: "Datenvolumen prüfen",
            systemImageName: "chart.bar.xaxis"
        )
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AutoRefill.register()
        AutoRefill.schedule()
        return true
    }
}

@main
struct SimplexAldiTalkApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup { Dashboard() }
    }
}

struct PortalDisplay: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct Dashboard: View {
    @ObservedObject private var model = PortalEngine.shared
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showInfo = false
    @State private var askClear = false
    @State private var askResetPending = false
    @State private var autoRefill = SharedStore.autoRefill
    @State private var notify = SharedStore.notify
    @State private var history = SharedStore.history

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    volumeCard
                    actions
                    statusCard
                    automationCard
                    if !history.isEmpty { historyCard }
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: 540)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .refreshable { await check() }
            .background { Theme.backdrop.ignoresSafeArea() }
            .navigationTitle("Simplex")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showInfo = true } label: { Label("Hilfe und Datenschutz", systemImage: "ellipsis.circle") }
                }
            }
        }
        .accessibilityHidden(model.portalPresented)
        .overlay(alignment: .topLeading) { portalOverlay }
        .preferredColorScheme(.dark)
        .tint(Theme.teal)
        .sensoryFeedback(.success, trigger: model.successCount)
        .task {
            if SharedStore.notify { await Notifier.requestAuthorization() }
        }
        .onOpenURL { url in
            if url.host == "login" { model.openPortal() }
        }
        .onChange(of: scene) { _, value in
            switch value {
            case .active:
                reloadLocal()
                // Fresh numbers on open, but only once a session exists.
                if let record = model.record, !model.loginNeeded, !model.working,
                   Date().timeIntervalSince(record.date) > 10 * 60 {
                    Task { await check() }
                }
            case .background:
                AutoRefill.schedule()
            default: break
            }
        }
        .onChange(of: model.working) { _, _ in reloadLocal() }
        .sheet(isPresented: $showInfo) { infoSheet }
        .confirmationDialog("Lokale Sitzung löschen?", isPresented: $askClear, titleVisibility: .visible) {
            Button("Sitzung löschen", role: .destructive) { Task { await model.eraseLocalSession() } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Entfernt die Sitzungsdaten und den letzten Datenstand aus dieser App. Es wird nichts am Tarif geändert.")
        }
        .confirmationDialog("Buchungsstatus geprüft?", isPresented: $askResetPending, titleVisibility: .visible) {
            Button("Nur lokale Sperre zurücksetzen") { model.clearPendingAfterReview() }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Simplex hebt die Sperre nach 10 Minuten selbst auf, wenn das Volumen nicht gestiegen ist. Setze sie nur zurück, wenn du die Buchung im Portal geprüft hast.")
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Label("ALDI TALK · DATENSPARMODUS", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.teal)
                Text("Dein Datenvolumen")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
        }
    }

    private var sessionChip: some View {
        let (text, symbol, color): (String, String, Color) =
            model.loginNeeded ? ("Anmeldung nötig", "person.crop.circle.badge.exclamationmark", Theme.amber)
            : model.verificationNeeded ? ("Prüfung nötig", "exclamationmark.shield", Theme.amber)
            : model.record == nil ? ("Nicht eingerichtet", "person.crop.circle.badge.questionmark", .secondary)
            : ("Verbunden", "checkmark.seal.fill", Theme.teal)
        return Label(text, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var volumeCard: some View {
        let record = model.record
        let fraction = record.map { $0.effectiveMB / SharedStore.tariffMB } ?? 0
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Restvolumen · Inland", systemImage: "cellularbars")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                sessionChip
            }
            HStack(spacing: 22) {
                ZStack {
                    VolumeRing(fraction: record == nil ? 0 : fraction, lineWidth: 13)
                    VStack(spacing: 2) {
                        Text(record.map { VolumeFormat.label($0.effectiveMB) } ?? "–")
                            .font(.system(size: 25, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .minimumScaleFactor(0.55)
                            .lineLimit(1)
                            .contentTransition(.numericText())
                        Text("von 25 GB")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(20)
                }
                .frame(width: 136, height: 136)
                .animation(reduceMotion ? nil : .spring(duration: 0.6), value: record?.effectiveMB)

                VStack(alignment: .leading, spacing: 10) {
                    if let record {
                        metric("Tarif Inland", VolumeFormat.label(record.primaryMB))
                        if record.bonusMB > 0 { metric("Inland & EU", VolumeFormat.label(record.bonusMB)) }
                        availability(record)
                        Text("Stand \(record.date.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Noch kein Datenstand")
                            .font(.subheadline.weight(.semibold))
                        Text("Tippe auf „Konto“ und melde dich einmal an.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 28))
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .accessibilityElement(children: .combine)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
        }
    }

    private func availability(_ record: VolumeRecord) -> some View {
        let open = record.effectiveMB < 1024
        return Label(open ? "Gratis-GB möglich" : "Ab unter 1 GB nachfüllbar",
                     systemImage: open ? "bolt.fill" : "clock")
            .font(.caption.weight(.semibold))
            .foregroundStyle(open ? Theme.teal : .secondary)
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button { Task { await refill(upToThree: false) } } label: {
                HStack(spacing: 10) {
                    if model.task == "refill" { ProgressView().tint(Theme.ink) }
                    else { Image(systemName: "bolt.fill") }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Jetzt nachfüllen").font(.headline)
                        Text("1 GB gratis · klappt auch im Hintergrund").font(.caption2).opacity(0.8)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(.glassProminent)
            .disabled(model.working)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { fillButton; checkButton; accountButton }
                VStack(spacing: 10) { fillButton; checkButton; accountButton }
            }
            if model.pending {
                Button("Buchung wird bestätigt · Sperre aufheben …") { askResetPending = true }
                    .font(.footnote.weight(.semibold))
                    .disabled(model.working)
            }
        }
    }

    private var fillButton: some View {
        Button { Task { await refill(upToThree: true) } } label: {
            Label(model.task == "fill" ? "Läuft …" : "Bis 3 GB", systemImage: "plus.circle")
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glass)
        .disabled(model.working)
    }

    private var checkButton: some View {
        Button { Task { await check() } } label: {
            Label(model.task == "check" ? "Prüft …" : "Prüfen", systemImage: "arrow.clockwise")
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glass)
        .disabled(model.working)
    }

    private var accountButton: some View {
        Button { model.openPortal() } label: {
            Label("Konto", systemImage: "person.crop.circle")
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glass)
        .disabled(model.working)
    }

    private var statusCard: some View {
        let phase: RefillPhase = model.working ? .running
            : (model.success ? .success
               : (model.pending || model.loginNeeded || model.verificationNeeded ? .attention : .info))
        return HStack(alignment: .top, spacing: 12) {
            if model.working { ProgressView().tint(Theme.teal) }
            else { Image(systemName: phase.symbol).foregroundStyle(phase.tint) }
            Text(model.message)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentTransition(.opacity)
        }
        .padding(14)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.message)
    }

    private var automationCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Im Hintergrund", systemImage: "sparkles")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Toggle(isOn: $autoRefill) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automatisch nachfüllen")
                    Text("Bucht 1 GB gratis, sobald weniger als 1 GB übrig ist. iOS bestimmt, wann die App Hintergrundzeit erhält.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: autoRefill) { _, value in
                SharedStore.autoRefill = value
                if value {
                    AutoRefill.schedule()
                    Task { await Notifier.requestAuthorization() }
                } else {
                    AutoRefill.cancel()
                }
            }
            Toggle(isOn: $notify) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mitteilungen")
                    Text("Ergebnis melden, wenn im Hintergrund nachgefüllt wurde.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .onChange(of: notify) { _, value in
                SharedStore.notify = value
                if value { Task { await Notifier.requestAuthorization() } }
            }
            Divider().opacity(0.4)
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "apps.iphone").foregroundStyle(Theme.teal).font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Ein Tipp vom Home-Bildschirm").font(.subheadline.weight(.semibold))
                    Text("Füge das Widget „Datenvolumen“ hinzu oder lege „Nachfüllen“ ins Kontrollzentrum. Ein Tipp startet das Nachfüllen – die App bleibt geschlossen. Auch als Kurzbefehl „Datenvolumen nachfüllen“.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .tint(Theme.teal)
        .padding(18)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 24))
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Zuletzt nachgefüllt", systemImage: "clock.arrow.circlepath")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(history.prefix(5)) { entry in
                HStack {
                    Image(systemName: "bolt.circle.fill").foregroundStyle(Theme.teal)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("+\(entry.gigabytes) GB · \(entry.origin)").font(.subheadline.weight(.medium))
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let total = entry.totalAfterMB {
                        Text(VolumeFormat.label(total)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(18)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 24))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Ohne eigenen Server", systemImage: "lock.shield")
            Text("Die Anmeldung bleibt auf diesem iPhone. Gebucht wird nur, was ALDI TALK ausdrücklich gratis anbietet. Nicht mit ALDI TALK verbunden.")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.bottom, 12)
    }

    private var portalOverlay: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if model.portalPresented {
                    HStack {
                        Text("Mein ALDI TALK").font(.headline)
                        Spacer()
                        Button("Schließen") { model.closePortal() }
                            .buttonStyle(.glass)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    Text(model.portalMessage)
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
                // Keep the same UIView identity when the login UI disappears.
                PortalDisplay(webView: model.portal)
                    .frame(width: model.portalPresented ? geometry.size.width : 390,
                           height: model.portalPresented ? nil : 760)
            }
            .frame(width: model.portalPresented ? geometry.size.width : nil,
                   height: model.portalPresented ? geometry.size.height : nil)
            .background {
                if model.portalPresented { Color(uiColor: .systemBackground).ignoresSafeArea() }
            }
            .opacity(model.portalPresented ? 1 : 0.001)
            .allowsHitTesting(model.portalPresented)
            .accessibilityHidden(!model.portalPresented)
        }
        .allowsHitTesting(model.portalPresented)
    }

    private var infoSheet: some View {
        NavigationStack {
            List {
                Section("Einrichten") {
                    Text("Tippe auf „Konto“, melde dich auf der offiziellen Seite an und aktiviere „Angemeldet bleiben“. Nach erkannter Anmeldung schließt sich das Fenster.")
                    Text("Danach funktioniert Nachfüllen über App, Widget, Kontrollzentrum und Kurzbefehle – auch ohne die App zu öffnen.")
                }
                Section("Hintergrund") {
                    Label("Widget „Datenvolumen“: Nachfüllen-Knopf", systemImage: "square.grid.2x2")
                    Label("Kontrollzentrum: „Nachfüllen“", systemImage: "switch.2")
                    Label("Kurzbefehle: „Datenvolumen nachfüllen“ und „prüfen“", systemImage: "square.stack.3d.up")
                    Text("Ein Lauf im Hintergrund hat nur etwa 30 Sekunden. Bei sehr langsamem Netz bricht Simplex sicher ab, ohne zu klicken. Eine bereits geklickte Buchung wird beim nächsten Prüfen bestätigt.")
                    Text("Im Datensparmodus werden Bilder, Medien und Webfonts des Portals nicht geladen.")
                }
                Section("Datenschutz") {
                    Text("Das offizielle Portal speichert seine Sitzung im lokalen WebKit-Speicher. Simplex liest oder exportiert keine Zugangsdaten und verwendet keine Analyse- oder eigenen Server. Das Widget sieht nur Restvolumen und Status.")
                    Button("Kundenportal manuell anzeigen") {
                        showInfo = false
                        model.openPortal(closeOnSignIn: false)
                    }
                    .disabled(model.working)
                    Button("Lokale Sitzung löschen", role: .destructive) {
                        showInfo = false
                        askClear = true
                    }
                    .disabled(model.working)
                }
            }
            .navigationTitle("Hilfe")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Fertig") { showInfo = false } } }
        }
    }

    // MARK: Actions

    private func refill(upToThree: Bool) async {
        _ = await RefillService.shared.refill(upToThree: upToThree, origin: .app)
        reloadLocal()
    }

    private func check() async {
        _ = await RefillService.shared.check(origin: .app)
        reloadLocal()
    }

    private func reloadLocal() {
        history = SharedStore.history
    }
}
