import SwiftUI
import VonekoKit

/// Device list → detail, pushed inside the split view's detail column (the
/// system sidebar stays the only sidebar, as in macOS 26's own apps).
struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: NavigationPath
    @State private var adding = false

    var body: some View {
        List {
            ForEach(model.devices) { device in
                NavigationLink(value: DeviceRoute.device(device.id)) {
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
            AddDeviceView { id in path = NavigationPath([DeviceRoute.device(id)]) }
        }
        .onChange(of: model.openDevice, initial: true) {
            guard let id = model.openDevice else { return }
            path = NavigationPath([DeviceRoute.device(id)])
            model.openDevice = nil
        }
        .navigationDestination(for: DeviceRoute.self) { route in
            if let device = model.device(id: route.deviceID) {
                switch route {
                case .device:
                    DeviceDetailView(device: device) { tool in path.append(DeviceRoute.tool(device.id, tool)) }
                case .tool(_, let tool):
                    tool.destination(device)
                }
            } else {
                ContentUnavailableView("设备已断开", systemImage: "cable.connector.slash")
            }
        }
    }

    private var summary: String {
        let online = model.devices.filter(\.healthy).count
        return String(localized: "\(online)/\(model.devices.count) 台在线")
    }
}

/// A page on the devices stack: a device's detail or one of its tools.
enum DeviceRoute: Hashable {
    case device(Device.ID)
    case tool(Device.ID, DeviceTool)

    var deviceID: Device.ID {
        switch self {
        case .device(let id), .tool(let id, _): id
        }
    }
}

struct DeviceRow: View {
    let device: Device

    var body: some View {
        HStack(spacing: 12) {
            ModemIcon(status: device.displayStatus, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).font(.headline)
                Text(rowSummary).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if !device.healthy {
                StatusChip(title: "离线", status: .bad)
            } else if let runtime = device.vowifiRuntime, device.vowifiEnabled == true {
                StatusChip(title: "VoWiFi · \(Text(runtime.phaseTitle))", status: runtime.status, systemImage: "wifi")
            } else if device.flightMode == true {
                StatusChip(title: "飞行模式", status: .neutral, systemImage: "airplane")
            }
            if let dbm = device.modem?.currentSignalDbm, !device.isMissing {
                SignalLabel(dbm: dbm).font(.caption).foregroundStyle(.secondary)
            }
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
    /// Pushes a tool page for this device.
    let openTool: (DeviceTool) -> Void
    @State private var pendingFlightMode: Bool?
    @State private var changingFlightMode = false
    @State private var changingVoWiFi = false
    @State private var composing = false

    var body: some View {
        Form {
            MessageSection(error: Bindable(model).lastActionError)
            Section { hero }
            DeviceMissingSection(device: device)
            Section { DeviceToolGrid(open: openTool) }
            if !device.isMissing || device.vowifiEnabled == true {
                Section("VoWiFi") { vowifi }
            }
            // Unplugged, the modem has no readings: rows of dashes say nothing.
            if !device.isMissing {
                Section("蜂窝网络") { cellular }
            }
            if !device.isMissing || device.modem?.iccid?.isEmpty == false {
                Section("SIM") { sim }
            }
            if !device.isMissing {
                ESIMSection(device: device)
                Section("数据连接") { data }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(device.name)
        .navigationSubtitle(statusSubtitle)
        .toolbar {
            ToolbarItem {
                Button {
                    composing = true
                } label: {
                    Label("发短信", systemImage: "square.and.pencil")
                }
                .disabled(!device.healthy)
                .help("用此设备发短信")
            }
            RefreshToolbarItem()
        }
        .sheet(isPresented: $composing) {
            ComposeSheet(initialDeviceID: device.id) { contact in
                model.openSMSContact = contact.id
            }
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

    // MARK: Header

    private var hero: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                ModemIcon(status: device.displayStatus, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name).font(.title2.weight(.semibold)).lineLimit(1)
                    if !identity.isEmpty {
                        Text(identity).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    chips.padding(.top, 5)
                }
                Spacer(minLength: 12)
                signal
            }
            Divider()
            HStack(spacing: 0) {
                HeroToggle(
                    title: "飞行模式",
                    caption: flightCaption,
                    systemImage: "airplane",
                    color: .orange,
                    isOn: Binding(
                        get: { device.flightMode ?? false },
                        set: { pendingFlightMode = $0 }
                    )
                )
                .disabled(device.vowifiEnabled == true || changingFlightMode || !device.healthy)
                .help(device.vowifiEnabled == true
                    ? String(localized: "VoWiFi 开启时飞行模式保持开启。关闭 VoWiFi 后可以切换。")
                    : String(localized: "打开或关闭模组的蜂窝射频"))
                Divider().padding(.horizontal, 12)
                HeroToggle(
                    title: "VoWiFi",
                    caption: vowifiCaption,
                    systemImage: "wifi",
                    color: .blue,
                    isOn: Binding(
                        get: { device.vowifiEnabled ?? false },
                        set: { enabled in
                            Task {
                                changingVoWiFi = true
                                await model.setVoWiFi(device, enabled: enabled)
                                changingVoWiFi = false
                            }
                        }
                    )
                )
                // Turning it off must work without the modem.
                .disabled(changingVoWiFi || (!device.healthy && device.vowifiEnabled != true))
                .help("启用或关闭此设备的 VoWiFi")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private var identity: String {
        [device.modem?.model, device.modem?.firmware]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var chips: some View {
        HStack(spacing: 6) {
            StatusChip(title: device.healthy ? "在线" : "离线", status: device.healthy ? .good : .bad)
            switch device.registrationStateLabel {
            case "registered": StatusChip(title: "蜂窝已注册", status: .good)
            case "searching": StatusChip(title: "正在搜索网络", status: .warning)
            case "denied": StatusChip(title: "注册被拒绝", status: .bad)
            default: EmptyView()
            }
            if device.modem?.serviceBlocked == true {
                StatusChip(title: "服务受限", status: .bad)
            }
            if let runtime = device.vowifiRuntime, device.vowifiEnabled == true {
                StatusChip(title: "VoWiFi · \(Text(runtime.phaseTitle))", status: runtime.status, systemImage: "wifi")
            }
        }
    }

    @ViewBuilder
    private var signal: some View {
        let dbm = device.modem?.currentSignalDbm
        VStack(alignment: .trailing, spacing: 3) {
            if let dbm, let quality = SignalQuality(dbm: dbm) {
                SignalBars(dbm: dbm).font(.title2).foregroundStyle(quality.color)
                Text("\(dbm) dBm").font(.title3.weight(.semibold)).monospacedDigit()
                Text(quality.title).font(.caption).foregroundStyle(.secondary)
            } else if device.flightMode == true {
                Image(systemName: "airplane").font(.title2).foregroundStyle(.secondary)
                Text("射频已关闭").font(.caption).foregroundStyle(.secondary)
            } else {
                SignalBars(dbm: nil).font(.title2).foregroundStyle(.tertiary)
                Text("无信号").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var flightCaption: Text {
        if !device.healthy { return Text("设备离线，状态未知") }
        if device.vowifiEnabled == true { return Text("VoWiFi 开启时保持开启") }
        return device.flightMode == true ? Text("蜂窝射频已关闭") : Text("蜂窝射频已打开")
    }

    private var vowifiCaption: Text {
        if let runtime = device.vowifiRuntime, device.vowifiEnabled == true { return Text(runtime.phaseTitle) }
        return Text("经 Wi-Fi 收发短信")
    }

    // MARK: Sections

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
            VoWiFiStepper(runtime: runtime).frame(maxWidth: .infinity)
            LabeledValue(label: "ePDG", value: runtime.tunnel?.epdg)
            LabeledValue(label: "连接方式", value: runtime.tunnel?.proxyMode)
            LabeledValue(label: "运营商配置", value: runtime.carrierProfile)
            if let error = runtime.lastError, !error.isEmpty {
                Banner(message: error)
            }
        } else {
            Text("VoWiFi 未启用。打开上方的 VoWiFi 开关后，经 Wi-Fi 收发短信。").foregroundStyle(.secondary)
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
            Banner(message: error)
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

/// A switch with an icon and a one-line explanation, for the device header.
private struct HeroToggle: View {
    let title: LocalizedStringKey
    let caption: Text
    let systemImage: String
    let color: Color
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 10) {
            IconTile(systemImage: systemImage, color: isEnabled ? color : .gray, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                caption.font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle(isOn: $isOn) { Text(title) }
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .frame(maxWidth: .infinity)
    }
}

/// Toolbar refresh; on macOS 26 the system draws it as a glass button.
struct RefreshToolbarItem: ToolbarContent {
    @Environment(AppModel.self) private var model
    /// Reloads what the page itself fetched, besides the device list.
    var reload: (() async -> Void)?

    var body: some ToolbarContent {
        ToolbarItem {
            Button {
                Task {
                    await model.refreshDevices()
                    await reload?()
                }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r")
            .help("刷新")
        }
    }
}
