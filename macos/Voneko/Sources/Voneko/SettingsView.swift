import SwiftUI
import VonekoKit

enum SettingsTab: CaseIterable, Identifiable {
    case general, messaging, notifications, mcp, services

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .general: "通用"
        case .messaging: "短信与 VoWiFi"
        case .notifications: "通知"
        case .mcp: "MCP"
        case .services: "后台服务"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .messaging: "message"
        case .notifications: "bell.badge"
        case .mcp: "point.3.filled.connected.trianglepath.dotted"
        case .services: "gearshape.2"
        }
    }

    @MainActor @ViewBuilder
    var content: some View {
        switch self {
        case .general: GeneralSettingsView()
        case .messaging: MessagingSettingsView()
        case .notifications: NotificationSettingsView()
        case .mcp: MCPSettingsView()
        case .services: BackgroundServicesView()
        }
    }
}

/// The Settings window (⌘,), with the system's toolbar tabs.
struct SettingsView: View {
    @State private var drafts = SettingsDrafts()

    var body: some View {
        TabView {
            ForEach(SettingsTab.allCases) { tab in
                Tab(tab.title, systemImage: tab.systemImage) { tab.content }
            }
        }
        .environment(drafts)
        .frame(minWidth: 560, minHeight: 440)
    }
}

/// The sidebar's Settings page. A TabView inside the split view's detail
/// column draws its tabs over the toolbar edge, so this page has its own.
struct SettingsPage: View {
    @State private var tab = SettingsTab.general
    @State private var drafts = SettingsDrafts()

    var body: some View {
        VStack(spacing: 0) {
            // The English titles don't fit as segments in the smallest window.
            ViewThatFits(in: .horizontal) {
                picker.pickerStyle(.segmented).fixedSize()
                picker.pickerStyle(.menu).fixedSize()
            }
            .padding(.vertical, 12)
            tab.content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(drafts)
        .navigationTitle("设置")
    }

    private var picker: some View {
        Picker("设置", selection: $tab) {
            ForEach(SettingsTab.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
    }
}

/// Edits of every settings tab. Owned above the tabs, because a tab's own
/// state does not survive switching to another one.
@MainActor
@Observable
final class SettingsDrafts {
    let preferences = SettingsDraft<UIPreferences>()
    let logging = SettingsDraft<LoggingSettings>()
    let sms = SettingsDraft<SMSSettings>()
    let vowifi = SettingsDraft<VoWiFiSettings>()
    /// By channel ID; only channels the user has touched.
    var channels: [String: ChannelDraft] = [:]
}

/// Load → edit → save state shared by the simple settings forms.
@MainActor
@Observable
final class SettingsDraft<Value: Equatable & Sendable> {
    var value: Value?
    private(set) var saved: Value?
    var error: String?
    var saving = false
    var notice: String?

    var dirty: Bool { value != saved }

    func revert() {
        value = saved
        error = nil
        notice = nil
    }

    /// Runs each time the form appears; unsaved edits are kept.
    func load(_ fetch: () async throws -> Value) async {
        guard !dirty, !saving else { return }
        notice = nil
        do {
            let fetched = try await fetch()
            // The user may have started editing or saving meanwhile.
            guard !dirty, !saving else { return }
            value = fetched
            saved = fetched
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.userMessage
        }
    }

    func save(_ store: (Value) async throws -> Value) async {
        guard let value else { return }
        saving = true
        defer { saving = false }
        do {
            let stored = try await store(value)
            self.value = stored
            saved = stored
            error = nil
            notice = String(localized: "已保存")
        } catch {
            self.error = error.userMessage
        }
    }
}

/// The save row of a form. It appears once something changed (or there is a
/// result to report), so an untouched form has no idle buttons.
struct SaveBar: View {
    let dirty: Bool
    let saving: Bool
    let error: String?
    let notice: String?
    var revert: (() -> Void)?
    /// Off while the edited values could not be saved.
    var canSave = true
    let save: () -> Void

    var body: some View {
        if dirty || saving || error != nil || notice != nil {
            HStack {
                if let error {
                    Banner(message: error)
                } else if dirty {
                    Text("有未保存的更改").foregroundStyle(.secondary)
                } else if let notice {
                    Banner(message: notice, status: .good)
                }
                Spacer()
                if dirty || saving {
                    if let revert {
                        Button("还原", action: revert).vonekoButton().disabled(saving)
                    }
                    Button(saving ? "正在保存…" : "保存", action: save)
                        .vonekoButton(prominent: true)
                        .disabled(!dirty || saving || !canSave)
                        .keyboardShortcut("s")
                }
            }
            .font(.callout)
        }
    }
}

/// Stands in for a form's fields until they are loaded.
struct LoadingRow: View {
    var body: some View {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 6)
    }
}

// MARK: General

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsDrafts.self) private var drafts

    var body: some View {
        @Bindable var preferences = drafts.preferences
        @Bindable var logging = drafts.logging
        Form {
            AppLanguageSection()
            UpdateSection()
            Section { SMSNotificationRow() }
            Section {
                if let binding = Binding($preferences.value) {
                    Picker("通知语言", selection: binding.language) {
                        Text("中文").tag("zh")
                        Text("English").tag("en")
                    }
                } else if preferences.error == nil {
                    LoadingRow()
                }
                SaveBar(dirty: preferences.dirty, saving: preferences.saving, error: preferences.error, notice: preferences.notice, revert: preferences.revert) {
                    Task { await preferences.save { value in
                        try await model.client.savePreferences(value)
                        return value
                    } }
                }
            } header: {
                Text("后台服务")
            } footer: {
                Text("后台服务生成的通知、Telegram 消息和错误提示使用此语言。").foregroundStyle(.secondary)
            }
            Section {
                if let binding = Binding($logging.value) {
                    Picker("记录级别", selection: binding.level) {
                        Text("调试").tag("debug")
                        Text("信息").tag("info")
                        Text("警告").tag("warn")
                        Text("错误").tag("error")
                    }
                    Picker("保留", selection: binding.mode) {
                        Text("不限").tag("unlimited")
                        Text("按条数").tag("count")
                        Text("按天数").tag("days")
                    }
                    if binding.wrappedValue.mode == "count" {
                        Stepper(value: binding.count, in: 100...(binding.wrappedValue.maxLogs ?? 1_000_000), step: 1000) {
                            LabeledContent("最多保留", value: String(localized: "\(binding.wrappedValue.count) 条"))
                        }
                    }
                    if binding.wrappedValue.mode == "days" {
                        Stepper(value: binding.days, in: 1...365) {
                            LabeledContent("保留天数", value: String(localized: "\(binding.wrappedValue.days) 天"))
                        }
                    }
                    if let stored = binding.wrappedValue.storedLogs {
                        LabeledContent("已保存", value: String(localized: "\(stored) 条"))
                    }
                } else if logging.error == nil {
                    LoadingRow()
                }
                SaveBar(dirty: logging.dirty, saving: logging.saving, error: logging.error, notice: logging.notice, revert: logging.revert) {
                    Task { await logging.save { try await model.client.saveLoggingSettings($0) } }
                }
            } header: {
                Text("日志")
            }
        }
        .formStyle(.grouped)
        .task {
            await preferences.load { try await model.client.preferences() }
            await logging.load { try await model.client.loggingSettings() }
        }
    }
}

// MARK: SMS & VoWiFi

struct MessagingSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsDrafts.self) private var drafts

    var body: some View {
        @Bindable var sms = drafts.sms
        @Bindable var vowifi = drafts.vowifi
        Form {
            Section {
                if let binding = Binding($sms.value) {
                    Toggle(isOn: binding.autoClearModemStorage) {
                        Text("自动清理模组短信存储")
                        Text("短信保存到 Voneko 后从 SIM/模组中删除，避免存储写满后无法收信。")
                    }
                    if let enabled = Binding(binding.autoDeleteOtpEnabled), let minutes = Binding(binding.autoDeleteOtpTtlMinutes) {
                        Toggle(isOn: enabled) {
                            Text("自动删除验证码短信")
                            Text("只删除收到的验证码短信。保存后，已经超时的会立即删除，无法恢复。")
                        }
                        if enabled.wrappedValue {
                            Picker("收到多久后删除", selection: minutes) {
                                ForEach(([10, 60, 360, 1440, 10080, 43200] + [minutes.wrappedValue]).uniqued(), id: \.self) { value in
                                    Text(Duration.seconds(value * 60), format: .units(allowed: [.days, .hours, .minutes], width: .wide)).tag(value)
                                }
                            }
                        }
                    }
                } else if sms.error == nil {
                    LoadingRow()
                }
                SaveBar(dirty: sms.dirty, saving: sms.saving, error: sms.error, notice: sms.notice, revert: sms.revert) {
                    Task { await sms.save { try await model.client.saveSMSSettings($0) } }
                }
            } header: {
                Text("短信")
            }

            Section {
                if let binding = Binding($vowifi.value) {
                    TextField("IMS APN", text: binding.imsApn, prompt: Text("ims"))
                    Toggle(isOn: binding.mtuCompatibility) {
                        Text("MTU 兼容模式")
                        Text("隧道丢包或大包超时时开启，会降低 IMS 报文的最大长度。")
                    }
                } else if vowifi.error == nil {
                    LoadingRow()
                }
                SaveBar(dirty: vowifi.dirty, saving: vowifi.saving, error: vowifi.error, notice: vowifi.notice, revert: vowifi.revert) {
                    Task { await vowifi.save { try await model.client.saveVoWiFiSettings($0) } }
                }
            } header: {
                Text("VoWiFi")
            } footer: {
                Text("修改后需重新连接 VoWiFi 才会生效。").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            await sms.load { try await model.client.smsSettings() }
            await vowifi.load { try await model.client.vowifiSettings() }
        }
    }
}

// MARK: MCP

struct MCPSettingsView: View {
    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(systemImage: "point.3.filled.connected.trianglepath.dotted", color: .indigo, size: 34)
                    Text("Voneko 通过 MCP 向 Claude 等 AI 助手开放设备、短信和 eSIM 工具。助手经本机的 voneko 命令连接后台服务，不经过网络端口。")
                        .foregroundStyle(.secondary)
                }
            }
            Section("完整权限") {
                CommandRow(command: "claude mcp add voneko -- \(Self.cliPath) mcp")
            }
            Section {
                CommandRow(command: "claude mcp add voneko-readonly -- \(Self.cliPath) mcp --read-only")
            } header: {
                Text("只读")
            } footer: {
                Text("只读模式只提供查询类工具，不能发短信、切换 eSIM 或修改设置。").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// The bundled CLI once Voneko is installed; `voneko` on PATH otherwise.
    static var cliPath: String {
        let bundled = Bundle.main.bundleURL.appending(path: "Contents/Helpers/voneko").path(percentEncoded: false)
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        let installed = "/Applications/Voneko.app/Contents/Helpers/voneko"
        if FileManager.default.isExecutableFile(atPath: installed) { return installed }
        return "voneko"
    }
}

struct CommandRow: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack {
            Text(command)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    copied = false
                }
            } label: {
                Label(copied ? "已拷贝" : "拷贝", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .vonekoButton()
        }
    }
}
