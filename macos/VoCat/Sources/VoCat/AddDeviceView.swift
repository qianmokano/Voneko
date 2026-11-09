import SwiftUI
import VoCatKit

/// Devices → Add: scans the hardware, lists modems that aren't configured
/// yet, and adds the chosen one. A modem VoCat already knows (matched by IMEI
/// or USB location) is never offered again.
struct AddDeviceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Called with the new device's ID once it is saved.
    let added: (String) -> Void

    @State private var discovered: [DiscoveredDevice] = []
    @State private var scanning = false
    @State private var scanError: String?
    @State private var selection: DiscoveredDevice.ID?
    @State private var name = ""
    @State private var deviceID = ""
    @State private var deviceType = AddDeviceView.defaultType
    @State private var simPIN = ""
    @State private var saving = false
    @State private var saveError: String?

    static let defaultType = "pcie_ec20_ec25"
    static let types = ["pcie_ec20_ec25", "ml307", "dji_4g", "zxic", "wifi_410", "usb_sim_reader"]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                hardwareSection
                if let device = selectedDevice {
                    detailsSection(device)
                }
                if let saveError {
                    Section { Label(saveError, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Button {
                    Task { await scan() }
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
                .disabled(scanning || saving)
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("添加") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
            .padding()
        }
        .frame(width: 520, height: 520)
        .navigationTitle("添加设备")
        .task { await scan() }
    }

    // MARK: Sections

    private var hardwareSection: some View {
        Section {
            if scanning && discovered.isEmpty {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在扫描…").foregroundStyle(.secondary)
                }
            } else if let scanError {
                Label(scanError, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            } else if available.isEmpty {
                Text("没有未添加的设备。插入新的模组后点击“重新扫描”。").foregroundStyle(.secondary)
            } else {
                ForEach(available) { device in
                    DiscoveredRow(device: device, selected: device.id == selection)
                        .contentShape(Rectangle())
                        .onTapGesture { select(device) }
                }
            }
        } header: {
            Text("已发现的硬件")
        } footer: {
            if knownCount > 0 {
                Text("另有 \(knownCount) 台已添加的设备未列出。").foregroundStyle(.secondary)
            }
        }
    }

    private func detailsSection(_ device: DiscoveredDevice) -> some View {
        Section {
            if let issue = Self.issue(device) {
                Label(issue, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            TextField("名称", text: $name)
            TextField("设备 ID", text: $deviceID)
                .monospaced()
            Picker("设备类型", selection: $deviceType) {
                ForEach(Self.types, id: \.self) { type in
                    Text(DeviceConfigView.typeName(type)).tag(type)
                }
            }
            if !device.isReader {
                SecureField("SIM PIN（可选）", text: $simPIN)
            }
        } header: {
            Text("设备信息")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !deviceID.isEmpty && !Self.validID(deviceID) {
                    Text("设备 ID 只能包含 1–64 个字母、数字、点、下划线或连字符。").foregroundStyle(.red)
                }
                if atLimit {
                    Text("设备数量已达上限（\(model.deviceLimit ?? 0) 台）。").foregroundStyle(.red)
                } else {
                    Text("添加后模组先进入飞行模式，并通过 VoWiFi 接入。").foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: State

    private var available: [DiscoveredDevice] { discovered.filter { $0.configured != true } }
    private var knownCount: Int { discovered.count - available.count }
    private var selectedDevice: DiscoveredDevice? { available.first { $0.id == selection } }

    private var atLimit: Bool {
        guard let limit = model.deviceLimit else { return false }
        return model.devices.count >= limit
    }

    private var canSave: Bool {
        guard let device = selectedDevice else { return false }
        return !saving && !atLimit && Self.validID(deviceID) && Self.issue(device) == nil
    }

    private func select(_ device: DiscoveredDevice) {
        selection = device.id
        saveError = nil
        deviceID = device.discoveryKey
        let type = device.deviceType.flatMap { $0.isEmpty ? nil : $0 }
            ?? (device.isReader ? "usb_sim_reader" : Self.defaultType)
        deviceType = Self.types.contains(type) ? type : Self.defaultType
        name = device.readerName.flatMap { $0.isEmpty ? nil : $0 } ?? DeviceConfigView.typeName(deviceType)
        simPIN = ""
    }

    private func scan() async {
        scanning = true
        defer { scanning = false }
        do {
            discovered = try await model.client.discoveredDevices()
            scanError = nil
            if selectedDevice == nil {
                selection = nil
                if available.count == 1, let only = available.first { select(only) }
            }
        } catch {
            scanError = error.localizedDescription
        }
    }

    private func save() async {
        guard let device = selectedDevice else { return }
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
            dismiss()
            added(created.id)
        } catch VoCatError.api(_, "device_exists", _) {
            saveError = String(localized: "已有设备使用这个 ID，请换一个。")
        } catch VoCatError.api(_, "device_not_found", _) {
            saveError = String(localized: "这个设备已断开，请重新扫描。")
            await scan()
        } catch {
            saveError = error.localizedDescription
        }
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

private struct DiscoveredRow: View {
    let device: DiscoveredDevice
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(selected ? Color.accentColor : .secondary)
            Image(systemName: device.isReader ? "creditcard" : "simcard.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).monospaced()
            }
            Spacer()
            if AddDeviceView.issue(device) != nil {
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
