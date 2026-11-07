import SwiftUI
import VoCatKit

struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Device.ID?

    var body: some View {
        HSplitView {
            List(model.devices, selection: $selection) { device in
                DeviceRow(device: device).tag(device.id)
            }
            .frame(minWidth: 240, idealWidth: 280, maxWidth: 360)
            .overlay {
                if model.devices.isEmpty {
                    ContentUnavailableView("未发现设备", systemImage: "simcard", description: Text("插入模组后会自动出现在这里。"))
                }
            }

            Group {
                if let device = model.device(id: selection) {
                    DeviceDetailView(device: device)
                } else {
                    ContentUnavailableView("选择一个设备", systemImage: "sidebar.left")
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("设备")
        .onAppear {
            if selection == nil { selection = model.devices.first?.id }
        }
        .onChange(of: model.devices.map(\.id)) { _, ids in
            if selection == nil || !ids.contains(selection!) { selection = ids.first }
        }
    }
}

struct DeviceRow: View {
    let device: Device

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "simcard.fill")
                .font(.title3)
                .foregroundStyle(device.displayStatus.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).font(.body.weight(.medium))
                HStack(spacing: 6) {
                    Text(device.operatorName)
                    if let mode = device.modem?.networkMode, !mode.isEmpty { Text(mode) }
                    if device.vowifiRuntime?.smsReady == true { Image(systemName: "wifi") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

struct DeviceDetailView: View {
    @Environment(AppModel.self) private var model
    let device: Device

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let error = model.lastActionError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.callout)
                }
                cellularCard
                vowifiCard
                simCard
                dataCard
            }
            .padding(20)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(device.name).font(.title.weight(.semibold))
                if let model = device.modem?.model, !model.isEmpty {
                    Text(model).foregroundStyle(.secondary)
                }
            }
            GlassGroup {
                HStack(spacing: 8) {
                    StatusChip(title: device.healthy ? "在线" : "离线", status: device.healthy ? .good : .bad)
                    StatusChip(title: registrationTitle, status: device.registrationStateLabel == "registered" ? .good : .neutral)
                    if device.flightMode == true {
                        StatusChip(title: "飞行模式", status: .neutral, systemImage: "airplane")
                    }
                    if device.modem?.serviceBlocked == true {
                        StatusChip(title: "服务受限", status: .bad, systemImage: "hand.raised")
                    }
                }
            }
        }
    }

    private var registrationTitle: LocalizedStringKey {
        switch device.registrationStateLabel {
        case "registered": "蜂窝已注册"
        case "searching": "正在搜索网络"
        case "denied": "注册被拒绝"
        default: "蜂窝未注册"
        }
    }

    private var cellularCard: some View {
        let modem = device.modem
        return VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "蜂窝网络", systemImage: "antenna.radiowaves.left.and.right")
            LabeledValue(label: "运营商", value: device.operatorName)
            LabeledValue(label: "网络制式", value: [modem?.networkMode, modem?.networkDuplex].compactMap { $0 }.joined(separator: " "))
            LabeledValue(label: "频段", value: modem?.radioBand.map { band in
                modem?.radioChannel.map { "\(band) · \($0)" } ?? band
            })
            LabeledContent("信号") { SignalLabel(dbm: modem?.signalDbm) }
            LabeledValue(label: "RSRP / RSRQ / SINR", value: [
                modem?.signalRsrp.map { "\($0)" },
                modem?.signalRsrq.map { "\($0)" },
                modem?.signalSinr.map { "\($0)" },
            ].map { $0 ?? "—" }.joined(separator: " / "))
        }
        .vocatCard()
    }

    private var vowifiCard: some View {
        let runtime = device.vowifiRuntime
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionHeader(title: "VoWiFi", systemImage: "wifi")
                Spacer()
                Toggle("启用 VoWiFi", isOn: Binding(
                    get: { device.vowifiEnabled ?? false },
                    set: { enabled in Task { await model.setVoWiFi(device, enabled: enabled) } }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }
            if let runtime, device.vowifiEnabled == true {
                StatusChip(title: runtime.phaseTitle, status: runtime.status)
                HStack(spacing: 14) {
                    ReadinessStep(title: "SIM", done: runtime.simReady)
                    ReadinessStep(title: "接入", done: runtime.accessReady)
                    ReadinessStep(title: "隧道", done: runtime.tunnelReady)
                    ReadinessStep(title: "IMS", done: runtime.imsReady)
                    ReadinessStep(title: "SMS", done: runtime.smsReady)
                }
                .padding(.vertical, 4)
                LabeledValue(label: "ePDG", value: runtime.tunnel?.epdg)
                LabeledValue(label: "连接方式", value: runtime.tunnel?.proxyMode)
                LabeledValue(label: "运营商配置", value: runtime.carrierProfile)
                if let error = runtime.lastError, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            } else {
                Text("VoWiFi 未启用。").foregroundStyle(.secondary)
            }
        }
        .vocatCard()
    }

    private var simCard: some View {
        let modem = device.modem
        return VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "SIM", systemImage: "simcard")
            LabeledValue(label: "状态", value: modem?.simInserted == true ? String(localized: "已插入") : String(localized: "未插入"))
            LabeledValue(label: "归属国家/地区", value: modem?.cardCountry ?? modem?.cardMcc)
            MaskedIdentifier(label: "手机号", value: modem?.phoneNumber)
            MaskedIdentifier(label: "ICCID", value: modem?.iccid)
            MaskedIdentifier(label: "IMSI", value: modem?.imsi)
            MaskedIdentifier(label: "IMEI", value: modem?.imei)
            LabeledValue(label: "eSIM 通道", value: device.esimTransport)
        }
        .vocatCard()
    }

    private var dataCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "数据连接", systemImage: "arrow.up.arrow.down")
            LabeledValue(label: "状态", value: dataStatus)
            LabeledValue(label: "接口", value: device.interface)
            LabeledValue(label: "内网 IP", value: device.privateIp)
            LabeledValue(label: "公网 IP", value: device.publicIp)
            if let error = device.networkError, !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .vocatCard()
    }
}

extension DeviceDetailView {
    var dataStatus: String {
        if device.networkConnected == true { return String(localized: "已连接") }
        switch device.networkPhase {
        case "starting": return String(localized: "正在连接")
        case "stopping": return String(localized: "正在断开")
        case "recovering": return String(localized: "正在恢复")
        case "disabled": return String(localized: "已关闭")
        case "failed": return String(localized: "连接失败")
        default: return String(localized: "未连接")
        }
    }
}

struct ReadinessStep: View {
    let title: LocalizedStringKey
    let done: Bool?

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: done == true ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(done == true ? .green : .secondary)
                .font(.title3)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(minWidth: 40)
    }
}
