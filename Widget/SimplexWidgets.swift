import WidgetKit
import SwiftUI
import AppIntents

@main
struct SimplexWidgetBundle: WidgetBundle {
    var body: some Widget {
        VolumeWidget()
        RefillControl()
    }
}

// MARK: Timeline

struct VolumeEntry: TimelineEntry {
    let date: Date
    let record: VolumeRecord?
    let status: RefillStatus?

    var running: Bool { status?.effectivePhase == .running }
    var loginRequired: Bool { status?.loginRequired == true }
    var fraction: Double { record.map { $0.effectiveMB / SharedStore.tariffMB } ?? 0 }
    var volume: String { record.map { VolumeFormat.label($0.effectiveMB) } ?? "–" }

    static let sample = VolumeEntry(
        date: .now,
        record: VolumeRecord(label: "820 MB", date: .now, primaryMB: 820, totalMB: 820),
        status: RefillStatus(phase: .success, message: "1 GB gratis nachgefüllt.", date: .now, loginRequired: false))
}

struct VolumeProvider: TimelineProvider {
    func placeholder(in context: Context) -> VolumeEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (VolumeEntry) -> Void) {
        completion(context.isPreview && SharedStore.record == nil ? .sample : current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<VolumeEntry>) -> Void) {
        let entry = current()
        // While a run is in flight, refresh soon so a lost run cannot stick.
        let next = entry.running ? Date().addingTimeInterval(200) : Date().addingTimeInterval(30 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    private func current() -> VolumeEntry {
        VolumeEntry(date: .now, record: SharedStore.record, status: SharedStore.status)
    }
}

// MARK: Widget

struct VolumeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SimplexVolume", provider: VolumeProvider()) { entry in
            VolumeWidgetView(entry: entry)
        }
        .configurationDisplayName("Datenvolumen")
        .description("Restvolumen sehen und mit einem Tipp gratis nachfüllen – ohne die App zu öffnen.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct VolumeWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: VolumeEntry

    var body: some View {
        content
            .widgetURL(URL(string: entry.loginRequired ? "simplex://login" : "simplex://open"))
            .containerBackground(for: .widget) {
                if family == .systemSmall || family == .systemMedium {
                    Theme.backdrop
                } else {
                    Color.clear
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular: circular
        case .accessoryRectangular: rectangular
        case .accessoryInline: Text("\(entry.volume) · Simplex")
        case .systemMedium: medium
        default: small
        }
    }

    private var phase: RefillPhase { entry.status?.effectivePhase ?? .idle }

    private var statusLine: some View {
        Group {
            if entry.running {
                Text(entry.status?.message ?? "Nachfüllen läuft …")
            } else if entry.loginRequired {
                Text("Anmeldung nötig – tippen")
            } else if let status = entry.status, Date().timeIntervalSince(status.date) < 6 * 3600 {
                Text(status.message)
            } else if let record = entry.record {
                Text("Stand \(record.date, style: .time)")
            } else {
                Text("In der App anmelden")
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private var brandRow: some View {
        HStack(spacing: 5) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Theme.teal)
            Text("Simplex").font(.caption.weight(.bold))
            Spacer(minLength: 0)
            Image(systemName: phase.symbol)
                .font(.caption)
                .foregroundStyle(phase.tint)
        }
    }

    private func refillButton(compact: Bool) -> some View {
        Button(intent: RefillIntent()) {
            Label(entry.running ? "Läuft …" : "Nachfüllen", systemImage: "bolt.fill")
                .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.teal)
        .foregroundStyle(Theme.ink)
        .disabled(entry.running)
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            brandRow
            Spacer(minLength: 0)
            Text(entry.volume)
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.55)
                .lineLimit(1)
                .contentTransition(.numericText())
            statusLine.lineLimit(2)
            Spacer(minLength: 0)
            refillButton(compact: true)
        }
    }

    private var medium: some View {
        HStack(spacing: 16) {
            ZStack {
                VolumeRing(fraction: entry.fraction, lineWidth: 10)
                VStack(spacing: 0) {
                    Text(entry.volume)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    Text("von 25 GB").font(.caption2).foregroundStyle(.secondary)
                }
                .padding(14)
            }
            .frame(width: 112, height: 112)

            VStack(alignment: .leading, spacing: 6) {
                brandRow
                statusLine.lineLimit(3)
                Spacer(minLength: 0)
                refillButton(compact: false)
                Button(intent: CheckDataIntent()) {
                    Label("Prüfen", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Theme.teal)
                .disabled(entry.running)
            }
        }
    }

    private var circular: some View {
        Button(intent: RefillIntent()) {
            Gauge(value: min(1, max(0, entry.fraction))) {
                Image(systemName: "bolt.fill")
            } currentValueLabel: {
                Text(entry.record.map { VolumeFormat.short($0.effectiveMB) } ?? "–")
                    .minimumScaleFactor(0.5)
            }
            .gaugeStyle(.accessoryCircular)
        }
        .buttonStyle(.plain)
        .widgetAccentable()
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label("Simplex · Inland", systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption2.weight(.semibold))
                .widgetAccentable()
            Text(entry.volume)
                .font(.headline)
                .monospacedDigit()
            statusLine.lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Control Center

struct RefillControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "eu.simplex.alditalkmaster.refill") {
            ControlWidgetButton(action: RefillIntent()) {
                Label("Nachfüllen", systemImage: "bolt.fill")
            }
        }
        .displayName("Daten nachfüllen")
        .description("Bucht 1 GB gratis im Hintergrund, wenn ALDI TALK es anbietet.")
    }
}
