import SwiftUI
import VonekoKit

/// The stored device configuration. Ports and paths are detected
/// automatically and shown read-only; the name and (for USB SIM readers)
/// the SIM PIN can be changed.
struct DeviceConfigView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let device: Device

    @State private var original: DeviceConfigDocument?
    @State private var name = ""
    @State private var pin = ""
    @State private var imei = ""
    @State private var saving = false
    @State private var error: String?
    @State private var notice: String?
    @State private var confirmDelete = false

    var body: some View {
        Form {
            DeviceMissingSection(device: device)
            if original == nil { MessageSection(error: $error) }
            if let config = original {
                Section {
                    TextField("名称", text: $name, prompt: Text(device.id))
                    LabeledContent("ID") { Text(device.id).monospaced().textSelection(.enabled) }
                    LabeledContent("设备类型", value: Self.typeName(config["device_type"]?.text))
                }
                if dirty || saving || error != nil || notice != nil {
                    Section {
                        SaveBar(dirty: dirty, saving: saving, error: error, notice: notice, revert: revert, canSave: imeiValid) { Task { await save() } }
                    }
                }
                Section {
                    LabeledContent("运行模式", value: (config["device_backend"]?.text ?? "").uppercased())
                    LabeledContent("eSIM 通道", value: (config["esim_transport"]?.text ?? "").uppercased())
                    ReadOnlyRow(label: "USB 路径", value: config["usb_path"]?.text)
                    ReadOnlyRow(label: "AT 端口", value: config["at_port"]?.text)
                    ReadOnlyRow(label: "控制设备", value: config["control_device"]?.text)
                    ReadOnlyRow(label: "网卡接口", value: config["interface"]?.text)
                } header: {
                    Text("连接")
                } footer: {
                    Text(backendFooter(config["device_backend"]?.text)).foregroundStyle(.secondary)
                }
                if config["device_type"]?.text == "usb_sim_reader" {
                    Section {
                        TextField("IMEI", text: $imei, prompt: Text("可选")).monospaced()
                    } footer: {
                        Text("读卡器自己没有 IMEI。部分运营商的 VoWiFi 需要它，可以填写你自己的手机或模组的 IMEI（15 位数字）。").foregroundStyle(.secondary)
                    }
                    Section {
                        SecureField("SIM PIN", text: $pin, prompt: Text(hasStoredPIN ? "已保存，留空则不修改" : "仅在 SIM 启用 PIN 时填写"))
                    } footer: {
                        Text("连续输错 PIN 会锁住 SIM 卡，需要 PUK 才能解锁。").foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button("删除设备…", role: .destructive) { confirmDelete = true }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.red)
                }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("设备配置")
        .navigationSubtitle(device.name)
        .task { await load() }
        .confirmationDialog("删除“\(device.name)”？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { Task { await delete() } }
        } message: {
            Text("只从 Voneko 中移除此设备及其配置，不会改动硬件。重新扫描时会再次发现它。")
        }
    }

    private var hasStoredPIN: Bool { original?["sim_pin"]?.text == SecretMask.value }

    private var dirty: Bool {
        guard let original else { return false }
        return name.trimmingCharacters(in: .whitespaces) != (original["name"]?.text ?? "") || !pin.isEmpty
            || trimmedIMEI != (original["modem_imei"]?.text ?? "")
    }

    private var trimmedIMEI: String { imei.trimmingCharacters(in: .whitespaces) }

    private var imeiValid: Bool {
        trimmedIMEI.isEmpty || (trimmedIMEI.count == 15 && trimmedIMEI.allSatisfy { $0.isASCII && $0.isNumber })
    }

    private func revert() {
        name = original?["name"]?.text ?? ""
        pin = ""
        imei = original?["modem_imei"]?.text ?? ""
        error = nil
    }

    private func load() async {
        do {
            let config = try await model.client.deviceConfig(id: device.id)
            original = config
            name = config["name"]?.text ?? ""
            pin = ""
            imei = config["modem_imei"]?.text ?? ""
            error = nil
        } catch {
            self.error = error.userMessage
        }
    }

    private func save() async {
        guard var config = original else { return }
        saving = true
        defer { saving = false }
        config["name"] = .string(name.trimmingCharacters(in: .whitespaces))
        // The mask (as read) keeps the stored PIN.
        if !pin.isEmpty { config["sim_pin"] = .string(pin) }
        if config["modem_imei"] != nil || !trimmedIMEI.isEmpty { config["modem_imei"] = .string(trimmedIMEI) }
        do {
            let saved = try await model.client.saveDeviceConfig(id: device.id, config)
            original = saved
            name = saved["name"]?.text ?? name
            pin = ""
            imei = saved["modem_imei"]?.text ?? ""
            error = nil
            notice = String(localized: "已保存")
            await model.refreshDevices()
        } catch {
            self.error = error.userMessage
        }
    }

    private func delete() async {
        do {
            try await model.client.deleteDevice(id: device.id)
            await model.refreshDevices()
            dismiss()
        } catch {
            self.error = error.userMessage
        }
    }

    private func backendFooter(_ backend: String?) -> LocalizedStringKey {
        switch backend {
        case "qmi": "QMI 负责驻网与数据会话；AT 负责 SIM/eSIM、射频、短信、通话和终端指令。"
        case "mbim": "MBIM 负责数据会话；AT 负责 SIM/eSIM、射频、短信、通话和终端指令。"
        case "pcsc": "通过 PC/SC 读卡器访问 SIM，只支持 VoWiFi 短信和通话。"
        default: "AT 模式通过串口管理驻网与数据会话。"
        }
    }

    static func typeName(_ type: String?) -> String {
        switch type {
        case "pcie_ec20_ec25": "Quectel EC20 / EC25"
        case "ml307": "ML307"
        case "dji_4g": "DJI 4G"
        case "wifi_410": "OpenStick 410"
        case "zxic": "ZXIC"
        case "usb_sim_reader": String(localized: "USB SIM 读卡器")
        case let other?: other
        case nil: "—"
        }
    }
}

private struct ReadOnlyRow: View {
    let label: LocalizedStringKey
    let value: String?

    var body: some View {
        LabeledContent(label) {
            Text(value?.isEmpty == false ? value! : "—")
                .monospaced()
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}

extension JSONValue {
    var text: String? {
        if case .string(let value) = self { return value }
        return nil
    }
}
