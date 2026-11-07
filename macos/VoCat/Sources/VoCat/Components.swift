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
