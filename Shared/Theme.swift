import SwiftUI

enum Theme {
    static let teal = Color(red: 0.41, green: 0.93, blue: 0.88)
    static let ink = Color(red: 0.035, green: 0.085, blue: 0.17)
    static let deep = Color(red: 0.07, green: 0.16, blue: 0.31)
    static let amber = Color(red: 1.0, green: 0.74, blue: 0.33)

    static var backdrop: some View {
        ZStack {
            ink
            RadialGradient(colors: [teal.opacity(0.22), .clear], center: .topTrailing, startRadius: 2, endRadius: 425)
            RadialGradient(colors: [Color.blue.opacity(0.26), .clear], center: .bottomLeading, startRadius: 1, endRadius: 450)
        }
    }
}

extension RefillPhase {
    var symbol: String {
        switch self {
        case .idle: return "circle.dashed"
        case .running: return "arrow.triangle.2.circlepath"
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .attention: return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .attention: return Theme.amber
        case .idle: return .secondary
        default: return Theme.teal
        }
    }
}

/// Ring that shows the remaining domestic allowance against the 25 GB tariff.
struct VolumeRing: View {
    let fraction: Double
    var lineWidth: CGFloat = 12

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.10), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.015, min(1, fraction)))
                .stroke(
                    AngularGradient(colors: [Theme.teal.opacity(0.45), Theme.teal], center: .center,
                                    startAngle: .degrees(0), endAngle: .degrees(360 * max(0.015, min(1, fraction)))),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}
