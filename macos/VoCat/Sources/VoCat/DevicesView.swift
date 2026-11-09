import SwiftUI
import VoCatKit

/// Device list → detail, pushed inside the split view's detail column (the
/// system sidebar stays the only sidebar, as in macOS 26's own apps).
struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @State private var path: [Device.ID] = []
    @State private var adding = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(model.devices) { device in
                    NavigationLink(value: device.id) {
                        DeviceRow(device: device)
                    }
                }
            }
            .listStyle(.inset)
            .overlay {
                if model.devices.isEmpty {
                    ContentUnavailableView {
                        Label("还没有设备", systemImage: "simcard")
                    } description: {
                        Text("插入模组后点击“添加设备”。")
                    } actions: {
                        Button("添加设备") { adding = true }
                    }
                }
            }
            .navigationTitle("设备")
            .navigationSubtitle(summary)
            .toolbar {
                ToolbarItem {
                    Button {
                        adding = true
                    } label: {
                        Label("添加设备", systemImage: "plus")
                    }
                    .keyboardShortcut("n")
                    .help("添加设备")
                }
                RefreshToolbarItem()
            }
            .sheet(isPresented: $adding) {
                AddDeviceView { id in path = [id] }
            }
            .navigationDestination(for: Device.ID.self) { id in
                if let device = model.device(id: id) {
                    DeviceDetailView(device: device)
                } else {
                    ContentUnavailableView("设备已断开", systemImage: "simcard.slash")
                }
            }
        }
    }

    private var summary: String {
        let online = model.devices.filter(\.healthy).count
        return String(localized: "\(online)/\(model.devices.count) 台在线")
    }
}

struct DeviceRow: View {
    let device: Device

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "simcard.fill")
                .font(.title2)
                .foregroundStyle(device.displayStatus.color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).font(.headline)
                Text(rowSummary).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if device.vowifiRuntime?.smsReady == true {
                Label("VoWiFi", systemImage: "wifi").font(.caption).foregroundStyle(.secondary)
            }
            SignalLabel(dbm: device.modem?.signalDbm).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    private var rowSummary: String {
        var parts = [device.operatorName]
        if let mode = device.modem?.networkMode, !mode.isEmpty { parts.append(mode) }
        if let model = device.modem?.model, !model.isEmpty { parts.append(model) }
        return parts.joined(separator: " · ")
    }
}

struct DeviceDetailView: View {
    @Environment(AppModel.self) private var model
    let device: Device
    @State private var pendingFlightMode: Bool?
    @State private var changingFlightMode = false

    var body: some View {
        Form {
            if let error = model.lastActionError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
            }
            Section("蜂窝网络") { cellular }
            Section {
                vowifi
            } header: {
                Text("VoWiFi")
            }
            Section("SIM") { sim }
            ESIMSection(device: device)
            Section("数据连接") { data }
            DeviceToolsSection(device: device)
        }
        .formStyle(.grouped)
        .navigationTitle(device.name)
        .navigationSubtitle(statusSubtitle)
        .toolbar {
            ToolbarItem {
                Toggle(isOn: Binding(
                    get: { device.flightMode ?? false },
                    set: { enabled in pendingFlightMode = enabled }
                )) {
                    Label("飞行模式", systemImage: "airplane")
                }
                .disabled(device.vowifiEnabled == true || changingFlightMode)
                .help(device.vowifiEnabled == true
                    ? String(localized: "VoWiFi 开启时飞行模式保持开启。关闭 VoWiFi 后可以切换。")
                    : String(localized: "打开或关闭模组的蜂窝射频"))
            }
            ToolbarItem {
                Toggle(isOn: Binding(
                    get: { device.vowifiEnabled ?? false },
                    set: { enabled in Task { await model.setVoWiFi(device, enabled: enabled) } }
                )) {
                    Label("VoWiFi", systemImage: "wifi")
                }
                .help("启用或关闭此设备的 VoWiFi")
            }
            RefreshToolbarItem()
        }
        .confirmationDialog(
            pendingFlightMode == true ? "打开飞行模式？" : "关闭飞行模式？",
            isPresented: Binding(get: { pendingFlightMode != nil }, set: { if !$0 { pendingFlightMode = nil } }),
            presenting: pendingFlightMode
        ) { enabled in
            Button(enabled ? "打开" : "关闭") {
                Task {
                    changingFlightMode = true
                    await model.setFlightMode(device, enabled: enabled)
                    changingFlightMode = false
                }
            }
        } message: { enabled in
            Text(enabled
                ? "模组会关闭蜂窝射频，蜂窝数据、通话和短信会中断。"
                : "模组会打开射频并注册蜂窝网络。漫游时可能产生费用。")
        }
    }

    private var statusSubtitle: String {
        var parts: [String] = [device.healthy ? String(localized: "在线") : String(localized: "离线")]
        switch device.registrationStateLabel {
        case "registered": parts.append(String(localized: "蜂窝已注册"))
        case "searching": parts.append(String(localized: "正在搜索网络"))
        case "denied": parts.append(String(localized: "注册被拒绝"))
        default: break
        }
        if device.flightMode == true { parts.append(String(localized: "飞行模式")) }
        if device.modem?.serviceBlocked == true { parts.append(String(localized: "服务受限")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var cellular: some View {
        let modem = device.modem
        if device.flightMode == true {
            // Radio off: the modem has no network, band or signal to report.
            LabeledValue(label: "SIM 归属运营商", value: modem?.homeCarrierName)
            Label(device.vowifiEnabled == true
                ? "射频已关闭（VoWiFi 模式），没有蜂窝信号。"
                : "射频已关闭（飞行模式），没有蜂窝信号。", systemImage: "airplane")
                .foregroundStyle(.secondary)
        } else {
            LabeledValue(label: "运营商", value: modem?.servingOperator ?? modem?.homeCarrierName)
            LabeledValue(label: "网络制式", value: modem?.networkDescription)
            LabeledValue(label: "频段", value: modem?.bandDescription)
            LabeledContent("信号") { SignalLabel(dbm: modem?.currentSignalDbm) }
            LabeledValue(label: "RSRP / RSRQ / SINR", value: modem?.lteMetrics)
        }
    }

    @ViewBuilder
    private var vowifi: some View {
        if let runtime = device.vowifiRuntime, device.vowifiEnabled == true {
            LabeledContent("状态") {
                Label {
                    Text(runtime.phaseTitle)
                } icon: {
                    Circle().fill(runtime.status.color).frame(width: 8, height: 8)
                }
            }
            HStack(spacing: 0) {
                ReadinessStep(title: "SIM", done: runtime.simReady)
                ReadinessStep(title: "接入", done: runtime.accessReady)
                ReadinessStep(title: "隧道", done: runtime.tunnelReady)
                ReadinessStep(title: "IMS", done: runtime.imsReady)
                ReadinessStep(title: "SMS", done: runtime.smsReady)
            }
            .frame(maxWidth: .infinity)
            LabeledValue(label: "ePDG", value: runtime.tunnel?.epdg)
            LabeledValue(label: "连接方式", value: runtime.tunnel?.proxyMode)
            LabeledValue(label: "运营商配置", value: runtime.carrierProfile)
            if let error = runtime.lastError, !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        } else {
            Text("VoWiFi 未启用。可在工具栏中打开。").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var sim: some View {
        let modem = device.modem
        LabeledValue(label: "状态", value: modem?.simInserted == true ? String(localized: "已插入") : String(localized: "未插入"))
        LabeledValue(label: "归属国家/地区", value: modem?.cardCountry ?? modem?.cardMcc)
        MaskedIdentifier(label: "手机号", value: modem?.phoneNumber)
        MaskedIdentifier(label: "ICCID", value: modem?.iccid)
        MaskedIdentifier(label: "IMSI", value: modem?.imsi)
        MaskedIdentifier(label: "IMEI", value: modem?.imei)
        LabeledValue(label: "eSIM 通道", value: device.esimTransport)
    }

    @ViewBuilder
    private var data: some View {
        LabeledValue(label: "状态", value: dataStatus)
        LabeledValue(label: "接口", value: device.interface)
        LabeledValue(label: "内网 IP", value: device.privateIp)
        LabeledValue(label: "公网 IP", value: device.publicIp)
        if let error = device.networkError, !error.isEmpty {
            Text(error).font(.caption).foregroundStyle(.red)
        }
    }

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
        .frame(maxWidth: .infinity)
    }
}

/// Toolbar refresh; on macOS 26 the system draws it as a glass button.
struct RefreshToolbarItem: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItem {
            Button {
                Task {
                    await model.refreshDevices()
                    await model.refreshDashboard()
                }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r")
        }
    }
}
