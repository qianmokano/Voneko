import SwiftUI
import VonekoKit

/// Finds modems that aren't configured yet and adds the chosen one. Shared by
/// Devices → Add and the setup assistant.
@MainActor
@Observable
final class DeviceScan {
    private(set) var discovered: [DiscoveredDevice] = []
    private(set) var scanning = false
    private(set) var scanError: String?
    private(set) var selection: DiscoveredDevice.ID?
    var name = ""
    var deviceID = ""
    var deviceType = DeviceScan.defaultType
    var simPIN = ""
    private(set) var saving = false
    private(set) var saveError: String?

    static let defaultType = "pcie_ec20_ec25"
    static let types = ["pcie_ec20_ec25", "ml307", "dji_4g", "zxic", "wifi_410", "usb_sim_reader"]

    var available: [DiscoveredDevice] { discovered.filter { $0.configured != true } }
    var knownCount: Int { discovered.count - available.count }
    var selected: DiscoveredDevice? { available.first { $0.id == selection } }

    var canSave: Bool {
        guard let selected else { return false }
        return !saving && Self.validID(deviceID) && Self.issue(selected) == nil
    }

    /// Nothing can be added yet, but plugging in a modem or waiting for its
    /// probe to finish may change that.
    var worthRescanning: Bool { !available.contains { Self.issue($0) == nil } }

    func select(_ device: DiscoveredDevice) {
        selection = device.id
        saveError = nil
        deviceID = device.discoveryKey
        let type = device.deviceType.flatMap { $0.isEmpty ? nil : $0 }
            ?? (device.isReader ? "usb_sim_reader" : Self.defaultType)
        deviceType = Self.types.contains(type) ? type : Self.defaultType
        name = device.readerName.flatMap { $0.isEmpty ? nil : $0 } ?? DeviceConfigView.typeName(deviceType)
        simPIN = ""
    }

    func scan(_ client: VonekoClient) async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        do {
            show(try await client.discoveredDevices())
        } catch is CancellationError {
        } catch {
            scanError = error.userMessage
        }
    }

    /// Takes a scan's result; a lone new modem is selected right away.
    func show(_ devices: [DiscoveredDevice]) {
        discovered = devices
        scanError = nil
        if selected == nil {
            selection = nil
            if available.count == 1, let only = available.first { select(only) }
        }
    }

    /// Adds the selected modem and returns its device ID, or nil on failure.
    func save(_ model: AppModel) async -> String? {
        guard let device = selected, !saving else { return nil }
        saving = true
        defer { saving = false }
        let config = NewDeviceConfig(
            discovered: device,
            id: deviceID.trimmingCharacters(in: .whitespaces),
            name: name.trimmingCharacters(in: .whitespaces),
            deviceType: deviceType,
            simPin: device.isReader ? "" : simPIN
        )
        do {
            let created = try await model.client.createDevice(config)
            if let warning = created.warning, !warning.isEmpty {
                model.lastActionError = warning
            }
            await model.refreshDevices()
            return created.id
        } catch VonekoError.api(_, "device_exists", _) {
            saveError = String(localized: "已有设备使用这个 ID，请换一个。")
        } catch VonekoError.api(_, "device_not_found", _) {
            saveError = String(localized: "这个设备已断开，请重新扫描。")
            await scan(model.client)
        } catch {
            saveError = error.userMessage
        }
        return nil
    }

    // MARK: Helpers

    static func validID(_ value: String) -> Bool {
        let id = value.trimmingCharacters(in: .whitespaces)
        return (1...64).contains(id.count) && id.allSatisfy { char in
            char.isASCII && (char.isLetter || char.isNumber || char == "." || char == "_" || char == "-")
        }
    }

    /// Why a discovered device can't be added yet, if it can't.
    static func issue(_ device: DiscoveredDevice) -> String? {
        switch device.discoveryIssue ?? "" {
        case "at_probe_pending":
            return String(localized: "设备识别尚未完成，请稍后重新扫描。")
        case "at_port_missing":
            return String(localized: "已发现该模组，但没有找到 AT 端口。请检查模组的 USB 组态后重新扫描。")
        case "pcsc_service_unavailable", "pcsc_driver_missing":
            return String(localized: "已发现读卡器，但系统的智能卡服务不可用。")
        default:
            if device.degraded == true {
                return String(localized: "无法读取该设备的 IMEI，请重新插拔模组后再试。")
            }
            return nil
        }
    }
}

extension AppModel {
    var atDeviceLimit: Bool {
        guard let deviceLimit else { return false }
        return devices.count >= deviceLimit
    }
}

/// The hardware list and the chosen modem's details.
struct DeviceScanForm: View {
    @Environment(AppModel.self) private var model
    @Bindable var scan: DeviceScan
    /// In the setup assistant: it rescans by itself, and the values Voneko
    /// already filled in are tucked away.
    var guided = false
    @State private var showsMore = false

    var body: some View {
        Form {
            hardwareSection
            if let device = scan.selected {
                detailsSection(device)
            }
            if let error = scan.saveError {
                Section { Banner(message: error) }
            }
        }
        .formStyle(.grouped)
    }

    private var hardwareSection: some View {
        Section {
            if let error = scan.scanError {
                Banner(message: error)
            } else if scan.available.isEmpty, guided {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在查找模组。用 USB 连接后，它会自动出现在这里。").foregroundStyle(.secondary)
                }
            } else if scan.scanning && scan.discovered.isEmpty {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在扫描…").foregroundStyle(.secondary)
                }
            } else if scan.available.isEmpty {
                Text("没有未添加的设备。插入新的模组后点击“重新扫描”。").foregroundStyle(.secondary)
            } else {
                ForEach(scan.available) { device in
                    DiscoveredRow(device: device, selected: device.id == scan.selection)
                        .contentShape(Rectangle())
                        .onTapGesture { scan.select(device) }
                }
            }
        } header: {
            Text("已发现的硬件")
        } footer: {
            if scan.knownCount > 0 {
                Text("另有 \(scan.knownCount) 台已添加的设备未列出。").foregroundStyle(.secondary)
            }
        }
    }

    private func detailsSection(_ device: DiscoveredDevice) -> some View {
        Section {
            if let issue = DeviceScan.issue(device) {
                Label(issue, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            TextField("名称", text: $scan.name)
            if !guided { identityFields }
            if !device.isReader {
                SecureField("SIM PIN（可选）", text: $scan.simPIN)
            }
            if guided {
                DisclosureGroup("更多选项", isExpanded: $showsMore) { identityFields }
            }
        } header: {
            Text("设备信息")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !scan.deviceID.isEmpty && !DeviceScan.validID(scan.deviceID) {
                    Text("设备 ID 只能包含 1–64 个字母、数字、点、下划线或连字符。").foregroundStyle(.red)
                }
                if model.atDeviceLimit {
                    Text("设备数量已达上限（\(model.deviceLimit ?? 0) 台）。").foregroundStyle(.red)
                } else {
                    Text("添加后模组先进入飞行模式，并通过 VoWiFi 接入。").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var identityFields: some View {
        TextField("设备 ID", text: $scan.deviceID)
            .monospaced()
        Picker("设备类型", selection: $scan.deviceType) {
            ForEach(DeviceScan.types, id: \.self) { type in
                Text(DeviceConfigView.typeName(type)).tag(type)
            }
        }
    }
}

private struct DiscoveredRow: View {
    let device: DiscoveredDevice
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(selected ? Color.accentColor : .secondary)
            IconTile(systemImage: device.isReader ? "creditcard.fill" : "simcard.fill", color: selected ? .blue : .gray, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).monospaced()
            }
            Spacer()
            if DeviceScan.issue(device) != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }

    private var title: String {
        if let reader = device.readerName, !reader.isEmpty { return reader }
        if let driver = device.driverName, !driver.isEmpty { return driver }
        return device.discoveryKey
    }

    private var subtitle: String {
        [device.usbID, device.usbPath, device.mode?.uppercased()]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
