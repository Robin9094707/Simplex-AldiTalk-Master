import Foundation
import WidgetKit

/// Last known data allowance, as read from the provider's overview.
struct VolumeRecord: Codable, Equatable {
    let label: String
    let date: Date
    let primaryMB: Double
    let totalMB: Double?

    var effectiveMB: Double { totalMB ?? primaryMB }
    var bonusMB: Double { max(0, effectiveMB - primaryMB) }
}

enum RefillPhase: String, Codable {
    case idle, running, success, info, attention
}

/// Result of the most recent check or refill, shared with the widgets.
struct RefillStatus: Codable, Equatable {
    var phase: RefillPhase
    var message: String
    var date: Date
    var loginRequired: Bool?

    /// A run that never reported back (app terminated) must not block the widget.
    var effectivePhase: RefillPhase {
        phase == .running && Date().timeIntervalSince(date) > 180 ? .idle : phase
    }
}

struct RefillLogEntry: Codable, Equatable, Identifiable {
    var id: UUID
    var date: Date
    var gigabytes: Int
    var origin: String
    var totalAfterMB: Double?
}

enum VolumeFormat {
    static func label(_ mb: Double) -> String {
        if mb < 1024 { return "\(Int(mb.rounded())) MB" }
        let value = (mb / 1024).formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "de_DE")))
        return "\(value) GB"
    }

    static func short(_ mb: Double) -> String {
        if mb < 1024 { return "\(Int(mb.rounded()))" }
        return (mb / 1024).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "de_DE")))
    }
}

/// Small, non-secret values shared between the app and its widgets.
/// Credentials and session cookies never pass through here.
enum SharedStore {
    static let appGroup = "group.eu.simplex.alditalkmaster"
    static let defaults = UserDefaults(suiteName: appGroup) ?? .standard
    static let tariffMB: Double = 25 * 1024

    private static let recordKey = "simplex.volume.v1"
    private static let statusKey = "simplex.status.v1"
    private static let historyKey = "simplex.history.v1"
    private static let autoKey = "simplex.auto.v1"
    private static let notifyKey = "simplex.notify.v1"

    static var record: VolumeRecord? {
        get { decode(recordKey) }
        set { encode(newValue, recordKey) }
    }

    static var status: RefillStatus? {
        get { decode(statusKey) }
        set { encode(newValue, statusKey) }
    }

    static var history: [RefillLogEntry] {
        get { decode(historyKey) ?? [] }
        set { encode(Array(newValue.prefix(30)), historyKey) }
    }

    static func log(gigabytes: Int, origin: String, totalAfterMB: Double?) {
        var list = history
        list.insert(RefillLogEntry(id: UUID(), date: Date(), gigabytes: gigabytes, origin: origin, totalAfterMB: totalAfterMB), at: 0)
        history = list
    }

    static var autoRefill: Bool {
        get { defaults.bool(forKey: autoKey) }
        set { defaults.set(newValue, forKey: autoKey) }
    }

    static var notify: Bool {
        get { defaults.object(forKey: notifyKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: notifyKey) }
    }

    static func reloadWidgets() {
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
    }

    private static func decode<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func encode<T: Encodable>(_ value: T?, _ key: String) {
        if let value, let blob = try? JSONEncoder().encode(value) {
            defaults.set(blob, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
