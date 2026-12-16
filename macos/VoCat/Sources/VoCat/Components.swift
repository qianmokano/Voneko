import SwiftUI
import VoCatKit

enum Status {
    case good, warning, bad, neutral

    var color: Color {
        switch self {
        case .good: .green
        case .warning: .orange
        case .bad: .red
        case .neutral: .secondary
        }
    }
}

struct StatusChip: View {
    let title: LocalizedStringKey
    let status: Status
    var systemImage: String?

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage).imageScale(.small)
            } else {
                Circle().fill(status.color).frame(width: 7, height: 7)
            }
            Text(title).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .foregroundStyle(status == .neutral ? .secondary : .primary)
        .vocatGlass(cornerRadius: 20, tint: status == .neutral ? nil : status.color)
    }
}

struct LabeledValue: View {
    let label: LocalizedStringKey
    let value: String?

    var body: some View {
        LabeledContent(label) {
            Text(value.flatMap { $0.isEmpty ? nil : $0 } ?? "—")
                .textSelection(.enabled)
                .monospacedDigit()
        }
    }
}

/// Shows a subscriber identifier with its middle digits hidden until clicked,
/// so screenshots and screen sharing don't leak IMEI/ICCID/IMSI by default.
struct MaskedIdentifier: View {
    let label: LocalizedStringKey
    let value: String?
    @State private var revealed = false

    var body: some View {
        LabeledContent(label) {
            if let value, !value.isEmpty {
                Button {
                    revealed.toggle()
                } label: {
                    Text(revealed ? value : Format.mask(value))
                        .monospaced()
                        .textSelection(.enabled)
                }
                .buttonStyle(.plain)
                .help(revealed ? Text("点击隐藏") : Text("点击显示"))
            } else {
                Text("—")
            }
        }
    }
}

struct SectionHeader: View {
    let title: LocalizedStringKey
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.headline)
            .padding(.bottom, 4)
    }
}

enum Format {
    static func mask(_ value: String) -> String {
        guard value.count > 6 else { return String(repeating: "•", count: value.count) }
        return value.prefix(3) + String(repeating: "•", count: value.count - 6) + value.suffix(3)
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .memory)
    }

    static func bitsPerSecond(_ bytesPerSecond: Double) -> String {
        let bits = bytesPerSecond * 8
        let units = ["bps", "Kbps", "Mbps", "Gbps"]
        var scaled = bits
        var index = 0
        while scaled >= 1000, index < units.count - 1 {
            scaled /= 1000
            index += 1
        }
        return String(format: index == 0 ? "%.0f %@" : "%.1f %@", scaled, units[index])
    }

    static func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value)
    }

    static func dbm(_ value: Int?) -> String? {
        value.map { "\($0) dBm" }
    }
}

extension Device {
    var displayStatus: Status {
        if !healthy { return .bad }
        if registrationStateLabel == "registered" || vowifiRuntime?.smsReady == true { return .good }
        return .warning
    }

    var operatorName: String {
        let name = modem?.operator ?? ""
        if !name.isEmpty { return name }
        if let home = modem?.homeCarrierName, !home.isEmpty { return home }
        return String(localized: "无运营商")
    }
}

extension VoWiFiRuntime {
    var status: Status {
        if smsReady == true { return .good }
        if let lastError, !lastError.isEmpty { return .bad }
        return enabled == true ? .warning : .neutral
    }

    var phaseTitle: LocalizedStringKey {
        switch phase {
        case "sms_ready": "SMS 就绪"
        case "ims_ready": "IMS 已注册"
        case "tunnel_ready": "隧道已建立"
        case "access_ready": "接入就绪"
        case "sim_ready": "SIM 就绪"
        case "disabled", "": "已关闭"
        case "failed": "失败"
        default: LocalizedStringKey(phase)
        }
    }
}

// MARK: Signal

/// Coarse quality bands for RSSI-style dBm (−113…−51).
enum SignalQuality {
    case excellent, good, fair, poor

    init?(dbm: Int?) {
        guard let dbm, dbm != 0 else { return nil }
        switch dbm {
        case (-75)...: self = .excellent
        case (-90) ..< (-75): self = .good
        case (-105) ..< (-90): self = .fair
        default: self = .poor
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .excellent: "信号极好"
        case .good: "信号良好"
        case .fair: "信号一般"
        case .poor: "信号弱"
        }
    }

    var color: Color {
        switch self {
        case .excellent, .good: .green
        case .fair: .orange
        case .poor: .red
        }
    }
}

struct SignalLabel: View {
    let dbm: Int?

    var body: some View {
        if let dbm, let quality = SignalQuality(dbm: dbm) {
            Label {
                Text("\(dbm) dBm").monospacedDigit()
            } icon: {
                SignalBars(dbm: dbm).foregroundStyle(quality.color)
            }
            .help(Text(quality.title))
        } else {
            Text("—")
        }
    }
}

struct SignalBars: View {
    let dbm: Int?

    var body: some View {
        Image(systemName: "cellularbars", variableValue: dbm.map(Self.level) ?? 0)
    }

    /// Maps RSSI-style dBm to 0…1 for the SF Symbol's variable value.
    static func level(_ dbm: Int) -> Double {
        min(max(Double(dbm + 113) / 62, 0), 1)
    }
}

// MARK: Device identity

/// Rounded tile with a SIM glyph; grey when the modem is unreachable.
struct ModemIcon: View {
    let status: Status
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: "simcard.fill")
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: status == .bad ? [Color(white: 0.6), Color(white: 0.45)] : [.indigo, .blue],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// Small rounded colored tile behind an SF Symbol, as in System Settings.
struct IconTile: View {
    let systemImage: String
    let color: Color
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: VoWiFi readiness

extension VoWiFiRuntime {
    var readiness: [(title: LocalizedStringKey, done: Bool)] {
        [
            ("SIM", simReady == true),
            ("接入", accessReady == true),
            ("隧道", tunnelReady == true),
            ("IMS", imsReady == true),
            ("SMS", smsReady == true),
        ]
    }

    /// The first step not reached yet, nil once SMS is ready.
    var pendingStep: Int? { readiness.firstIndex { !$0.done } }

    var failed: Bool { !(lastError ?? "").isEmpty }
}

/// Five segments that fill as VoWiFi comes up; the stuck step is orange (red on error).
struct VoWiFiProgressBar: View {
    let runtime: VoWiFiRuntime

    var body: some View {
        let steps = runtime.readiness
        HStack(spacing: 3) {
            ForEach(steps.indices, id: \.self) { index in
                Capsule().fill(color(index, done: steps[index].done)).frame(height: 5)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(runtime.phaseTitle))
    }

    private func color(_ index: Int, done: Bool) -> Color {
        if done { return .green }
        if index == runtime.pendingStep { return runtime.failed ? .red : .orange }
        return .primary.opacity(0.1)
    }
}

/// Connected steps with labels, for the device detail.
struct VoWiFiStepper: View {
    let runtime: VoWiFiRuntime

    var body: some View {
        let steps = runtime.readiness
        HStack(alignment: .top, spacing: 0) {
            ForEach(steps.indices, id: \.self) { index in
                if index > 0 {
                    Capsule()
                        .fill(steps[index].done ? Color.green : Color.primary.opacity(0.12))
                        .frame(height: 2)
                        .padding(.top, 10)
                }
                VStack(spacing: 5) {
                    marker(index, done: steps[index].done)
                    Text(steps[index].title).font(.caption2).foregroundStyle(.secondary)
                }
                .frame(width: 40)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement()
        .accessibilityLabel(Text(runtime.phaseTitle))
    }

    @ViewBuilder
    private func marker(_ index: Int, done: Bool) -> some View {
        if done {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.green, in: Circle())
        } else if index == runtime.pendingStep {
            let color: Color = runtime.failed ? .red : .orange
            Image(systemName: runtime.failed ? "xmark" : "ellipsis")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 22, height: 22)
                .background(color.opacity(0.15), in: Circle())
                .overlay(Circle().strokeBorder(color, lineWidth: 1.5))
        } else {
            Circle().fill(Color.primary.opacity(0.1)).frame(width: 22, height: 22)
        }
    }
}

// MARK: Cards

/// Accent outline while the pointer is over a clickable card.
struct HoverHighlight: ViewModifier {
    var cornerRadius: CGFloat = 14
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(hovering ? 0.55 : 0), lineWidth: 1)
            }
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// A count with an icon that jumps to the page it summarises.
struct SummaryTile: View {
    let title: LocalizedStringKey
    let value: Int
    var total: Int?
    let systemImage: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(systemImage: systemImage, color: color, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(value, format: .number)
                            .font(.title2.weight(.semibold))
                            .contentTransition(.numericText())
                        if let total {
                            Text(verbatim: "/ \(total)").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .monospacedDigit()
                    Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .vocatCard(padding: 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(HoverHighlight())
    }
}

// MARK: Contacts

/// Initial (or a person glyph for bare numbers) on a color picked from the number.
struct ContactAvatar: View {
    let title: String
    let peer: String
    var size: CGFloat = 34

    private static let palette: [Color] = [.orange, .green, .blue, .indigo, .purple, .pink, .teal, .red]

    var body: some View {
        ZStack {
            Circle().fill(color.gradient)
            if let initial {
                Text(initial).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white)
            } else {
                Image(systemName: "person.fill").font(.system(size: size * 0.45)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var initial: String? {
        // "#WeChat" → "W"; a bare number has no letter and gets the glyph.
        title.first(where: \.isLetter).map { String($0).uppercased() }
    }

    /// Stable across launches (String.hashValue is seeded per process).
    private var color: Color {
        let hash = peer.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Self.palette[hash % Self.palette.count]
    }
}
