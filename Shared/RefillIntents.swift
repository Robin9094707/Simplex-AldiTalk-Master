import AppIntents

enum RefillAmount: String, AppEnum {
    case oneGB, upToThree

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Menge"
    static let caseDisplayRepresentations: [RefillAmount: DisplayRepresentation] = [
        .oneGB: "1 GB gratis",
        .upToThree: "Bis 3 GB gratis"
    ]
}

// LiveActivityIntent: when started from a widget or a control, iOS performs
// the intent in the app's own process (in the background, app stays closed).
// That process owns the WebKit session of the official portal.

struct RefillIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Datenvolumen nachfüllen"
    static let description = IntentDescription("Bucht im Hintergrund kostenloses Datenvolumen bei ALDI TALK nach, sofern das Portal es ausdrücklich gratis anbietet. Die App muss dafür nicht geöffnet werden.")
    static let openAppWhenRun = false

    @Parameter(title: "Menge", default: .oneGB)
    var amount: RefillAmount

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$amount) nachfüllen")
    }

    init() {}

    init(amount: RefillAmount) {
        self.amount = amount
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if WIDGET_EXTENSION
        return .result(dialog: "Simplex füllt im Hintergrund nach.")
        #else
        let outcome = await RefillService.shared.refill(upToThree: amount == .upToThree, origin: .intent)
        return .result(dialog: "\(outcome.message)")
        #endif
    }
}

struct CheckDataIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Datenvolumen prüfen"
    static let description = IntentDescription("Liest im Hintergrund das aktuelle Restvolumen aus dem ALDI-TALK-Kundenportal.")
    static let openAppWhenRun = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        #if WIDGET_EXTENSION
        return .result(dialog: "Simplex prüft im Hintergrund.")
        #else
        let outcome = await RefillService.shared.check(origin: .intent)
        return .result(dialog: "\(outcome.message)")
        #endif
    }
}
