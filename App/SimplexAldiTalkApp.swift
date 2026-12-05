import SwiftUI
import AppIntents
import WebKit

extension Notification.Name {
    static let simplexShortcut = Notification.Name("simplex.shortcut.request")
}

enum ShortcutRequest: String {
    case check, book
    static let key = "simplex.shortcut.pending"
    func send() {
        UserDefaults.standard.set(rawValue, forKey: Self.key)
        NotificationCenter.default.post(name: .simplexShortcut, object: nil)
    }
}

struct CheckDataIntent: AppIntent {
    static let title: LocalizedStringResource = "Datenvolumen prüfen"
    static let description = IntentDescription("Öffnet Simplex und prüft das Restvolumen bei ALDI TALK.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        ShortcutRequest.check.send()
        return .result()
    }
}

struct OpenTopUpIntent: AppIntent {
    static let title: LocalizedStringResource = "Gratis-Nachbuchung öffnen"
    static let description = IntentDescription("Öffnet die Nachbuchung in Simplex. Bestätige dort den kostenlosen Vorgang.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        ShortcutRequest.book.send()
        return .result()
    }
}

struct SimplexShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CheckDataIntent(),
            phrases: ["Datenvolumen prüfen mit \(.applicationName)"],
            shortTitle: "Datenvolumen prüfen",
            systemImageName: "chart.bar.xaxis"
        )
        AppShortcut(
            intent: OpenTopUpIntent(),
            phrases: ["Gratis-Daten mit \(.applicationName)"],
            shortTitle: "Gratis-GB öffnen",
            systemImageName: "bolt.circle"
        )
    }
}

@main
struct SimplexAldiTalkApp: App {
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
    @StateObject private var model = PortalEngine()
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showInfo = false
    @State private var askBook = false
    @State private var askFill = false
    @State private var askClear = false
    @State private var askResetPending = false

    private let teal = Color(red: 0.41, green: 0.93, blue: 0.88)
    private let ink = Color(red: 0.035, green: 0.085, blue: 0.17)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    brand
                    volume
                    actions
                    status
                    footer
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .background {
                ZStack {
                    ink
                    RadialGradient(colors: [teal.opacity(0.20), .clear], center: .topTrailing, startRadius: 2, endRadius: 425)
                    RadialGradient(colors: [.blue.opacity(0.24), .clear], center: .bottomLeading, startRadius: 1, endRadius: 450)
                }
                .ignoresSafeArea()
            }
            .navigationTitle("Simplex")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showInfo = true } label: { Label("Hilfe und Datenschutz", systemImage: "ellipsis.circle") }
                }
            }
        }
        .accessibilityHidden(model.portalPresented)
        .overlay(alignment: .topLeading) {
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
        .preferredColorScheme(.dark)
        .tint(teal)
        .task { handleShortcut() }
        .onReceive(NotificationCenter.default.publisher(for: .simplexShortcut)) { _ in
            if scene == .active { handleShortcut() }
        }
        .onChange(of: scene) { _, value in
            if value == .active { handleShortcut() }
        }
        .onChange(of: model.portalPresented) { _, isOpen in
            if !isOpen && scene == .active { handleShortcut() }
        }
        .sheet(isPresented: $showInfo) { infoSheet }
        .confirmationDialog("1 GB gratis nachbuchen?", isPresented: $askBook, titleVisibility: .visible) {
            Button("Kostenlosen Vorgang starten") { Task { await model.buy() } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Simplex prüft dein Restvolumen und die Freigabe. Gebucht wird nur, wenn ALDI TALK genau 1 GB kostenlos anbietet.")
        }
        .confirmationDialog("Bis 3 GB auffüllen?", isPresented: $askFill, titleVisibility: .visible) {
            Button("Kostenloses Auffüllen starten") { Task { await model.buy(upToThree: true) } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Maximal 3 GB Restvolumen. Jedes Gratis-GB wird erst bestätigt, bevor das nächste geprüft wird. Es werden keine kostenpflichtigen Pakete gestartet.")
        }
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
            Text("Setze die Sperre erst zurück, wenn du im Kundenportal geprüft hast, ob die letzte Buchung angekommen ist.")
        }
    }

    private var brand: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("MOBILFUNK · DATENSPARMODUS", systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(teal)
            Text("Dein Datencheck")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Restvolumen im Blick. Gratis nachbuchen, wenn du es brauchst.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var volume: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Restvolumen · Inland", systemImage: "cellularbars")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(model.record?.label ?? "–")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .monospacedDigit()
                .accessibilityLabel(model.record?.label ?? "Noch kein Datenstand")
            let value = model.record.map { min(1, max(0, ($0.totalMB ?? $0.primaryMB) / (25 * 1024))) } ?? 0
            ProgressView(value: value)
                .tint(teal)
                .accessibilityLabel("Anteil am 25-GB-Inlandstarif")
            if let date = model.record?.date {
                Text("Stand: \(date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .privacySensitive()
            } else {
                Text("Noch kein Datenstand gespeichert")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 28))
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .accessibilityElement(children: .combine)
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button { askBook = true } label: {
                Label("1 GB gratis nachbuchen", systemImage: "bolt.fill")
                    .frame(maxWidth: .infinity, minHeight: 39)
                    .font(.headline)
            }
            .buttonStyle(.glassProminent)
            .disabled(model.working || model.pending)
            Button { askFill = true } label: {
                Label("Bis 3 GB gratis auffüllen", systemImage: "plus.circle")
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.glass)
            .disabled(model.working || model.pending)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { checkButton; portalButton }
                VStack(spacing: 12) { checkButton; portalButton }
            }
            if model.pending {
                Button("Buchungsübersicht geprüft …") { askResetPending = true }
                    .font(.footnote.weight(.semibold))
            }
        }
    }

    private var checkButton: some View {
        Button { Task { await model.refresh() } } label: {
            Label("Prüfen", systemImage: "arrow.clockwise")
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.glass)
        .disabled(model.working)
    }

    private var portalButton: some View {
        Button { model.openPortal() } label: {
            Label("Konto öffnen", systemImage: "person.crop.circle")
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.glass)
        .disabled(model.working)
    }

    private var status: some View {
        HStack(alignment: .top, spacing: 12) {
            if model.working { ProgressView().tint(teal) }
            else {
                Image(systemName: model.success ? "checkmark.circle.fill" :
                      (model.pending || model.verificationNeeded ? "exclamationmark.triangle" : "info.circle"))
                    .foregroundStyle(model.pending ? .orange : teal)
            }
            Text(model.message)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.working)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Ohne eigenen Server", systemImage: "lock.shield")
            Text("Die Anmeldung bleibt auf diesem iPhone. Nicht mit ALDI TALK verbunden.")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.bottom, 12)
    }

    private var infoSheet: some View {
        NavigationStack {
            List {
                Section("Einrichten") {
                    Text("Öffne „Konto öffnen“ im WLAN, melde dich auf der offiziellen Seite an und aktiviere dort bei Bedarf „Angemeldet bleiben“. Nach erkannter Anmeldung schließt sich das Fenster. Danach kannst du prüfen oder nachbuchen.")
                    Text("Im Datensparmodus werden Bilder, Medien und Webfonts des Portals nicht geladen. Ohne funktionierende Internetverbindung ist keine Buchung möglich.")
                }
                Section("Kurzbefehle") {
                    Label("Datenvolumen prüfen", systemImage: "chart.bar.xaxis")
                    Label("Gratis-Nachbuchung öffnen", systemImage: "bolt.circle")
                    Text("Beide Aktionen öffnen die App. Nachbuchung braucht deine Bestätigung. iOS bietet keinen verlässlichen Fünf-Minuten-Takt im Hintergrund.")
                }
                Section("Datenschutz") {
                    Text("Das offizielle Portal speichert seine Sitzung im lokalen WebKit-Speicher. Simplex liest oder exportiert keine Zugangsdaten und verwendet keine Analyse- oder eigenen Server.")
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

    private func handleShortcut() {
        guard !model.portalPresented, let raw = UserDefaults.standard.string(forKey: ShortcutRequest.key),
              let request = ShortcutRequest(rawValue: raw) else { return }
        UserDefaults.standard.removeObject(forKey: ShortcutRequest.key)
        switch request {
        case .check: Task { await model.refresh() }
        case .book:
            if model.pending { askResetPending = true }
            else if !model.working { askBook = true }
        }
    }
}
