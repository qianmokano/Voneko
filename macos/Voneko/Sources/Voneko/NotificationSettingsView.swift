import SwiftUI
import VonekoKit

/// Field layout for each notification channel, keyed exactly as the daemon
/// stores them (`internal/server/settings_api.go` notificationFields).
struct NotificationChannel: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case text(prompt: String = "")
        case secret
        case integer
        case toggle
        /// One string per line.
        case list
        /// Lines whose values are all secrets (each is masked when stored).
        case secretList
        case multiline
        /// `Name: value` per line.
        case headers
    }

    struct Field: Identifiable, Hashable, Sendable {
        let key: String
        let label: LocalizedStringResource
        let kind: Kind
        var hint: LocalizedStringResource?
        var id: String { key }

        static func == (lhs: Field, rhs: Field) -> Bool { lhs.key == rhs.key }
        func hash(into hasher: inout Hasher) { hasher.combine(key) }
    }

    let id: String
    let title: LocalizedStringResource
    let systemImage: String
    let color: Color
    let fields: [Field]
    let testable: Bool

    static func == (lhs: NotificationChannel, rhs: NotificationChannel) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    static let all: [NotificationChannel] = [
        NotificationChannel(id: "telegram", title: "Telegram", systemImage: "paperplane.fill", color: .blue, fields: [
            Field(key: "bot_token", label: "Bot Token", kind: .secret),
            Field(key: "chat_id", label: "Chat ID", kind: .text()),
            Field(key: "admin_id", label: "管理员 ID", kind: .text(prompt: String(localized: "可远程控制 Bot 的用户"))),
            Field(key: "base_url", label: "API 地址", kind: .text(prompt: "https://api.telegram.org")),
            Field(key: "proxy", label: "代理", kind: .text(prompt: "socks5://host:port")),
        ], testable: true),
        NotificationChannel(id: "email", title: "邮件", systemImage: "envelope.fill", color: .teal, fields: [
            Field(key: "smtp_host", label: "SMTP 服务器", kind: .text()),
            Field(key: "smtp_port", label: "端口", kind: .integer),
            Field(key: "use_ssl", label: "使用 SSL", kind: .toggle),
            Field(key: "username", label: "用户名", kind: .text()),
            Field(key: "password", label: "密码", kind: .secret),
            Field(key: "from_address", label: "发件人", kind: .text()),
            Field(key: "to_addresses", label: "收件人（每行一个）", kind: .list),
        ], testable: true),
        NotificationChannel(id: "webhook", title: "Webhook", systemImage: "link", color: .gray, fields: [
            Field(key: "urls", label: "URL（每行一个）", kind: .list),
            Field(key: "secret", label: "签名密钥", kind: .secret),
            Field(key: "timeout_ms", label: "超时（毫秒）", kind: .integer),
            Field(key: "retry_max", label: "最大重试", kind: .integer),
            Field(key: "headers", label: "请求头（Name: value）", kind: .headers),
            Field(key: "text_template", label: "文本模板", kind: .multiline),
            Field(
                key: "payload_template", label: "JSON 请求体模板", kind: .multiline,
                hint: "留空则使用默认格式。可用变量：{{event}}、{{title}}、{{message}}、{{number}}、{{content}}、{{time}}、{{device_label}} 等，例如 {\"text\": {{message}}}。"
            ),
        ], testable: true),
        NotificationChannel(id: "bark", title: "Bark", systemImage: "app.badge.fill", color: .red, fields: [
            Field(key: "urls", label: "URL（每行一个）", kind: .list),
            Field(key: "group", label: "分组", kind: .text()),
            Field(key: "icon", label: "图标 URL", kind: .text()),
            Field(key: "level", label: "级别", kind: .text(prompt: "active / timeSensitive / passive")),
            Field(key: "encryption_key", label: "加密密钥", kind: .secret, hint: "可选，16、24 或 32 个英文字符。需要在 Bark App 中设置相同的密钥，算法选 AES、CBC 和 pkcs7。"),
        ], testable: true),
        NotificationChannel(id: "meow", title: "MeoW", systemImage: "cat.fill", color: .orange, fields: [
            Field(key: "nickname", label: "昵称", kind: .text()),
            Field(key: "url", label: "URL", kind: .text()),
            Field(key: "img_url", label: "图片 URL", kind: .text()),
        ], testable: true),
        NotificationChannel(id: "pushplus", title: "PushPlus", systemImage: "bell.fill", color: .purple, fields: [
            Field(key: "token", label: "Token", kind: .secret),
            Field(key: "topic", label: "群组编码", kind: .text()),
            Field(key: "channel", label: "渠道", kind: .text(prompt: "wechat")),
        ], testable: false),
        NotificationChannel(id: "wecom", title: "企业微信", systemImage: "bubble.left.and.bubble.right.fill", color: .green, fields: [
            Field(key: "urls", label: "机器人 URL（每行一个）", kind: .secretList),
            Field(key: "payload_template", label: "消息模板", kind: .multiline),
        ], testable: true),
        NotificationChannel(id: "lark", title: "飞书", systemImage: "bird.fill", color: .indigo, fields: [
            Field(key: "url", label: "机器人 URL", kind: .secret),
            Field(key: "signing_enabled", label: "签名校验", kind: .toggle),
            Field(key: "secret", label: "签名密钥", kind: .secret),
            Field(key: "payload_template", label: "消息模板", kind: .multiline),
        ], testable: true),
        NotificationChannel(id: "qqbot", title: "QQ 机器人", systemImage: "bubble.left.and.text.bubble.right.fill", color: .cyan, fields: [
            Field(key: "app_id", label: "App ID", kind: .text()),
            Field(key: "app_secret", label: "AppSecret", kind: .secret),
            Field(key: "target_openid", label: "接收人 OpenID", kind: .text(prompt: String(localized: "绑定后自动填写"))),
            Field(key: "proxy", label: "代理", kind: .text(prompt: "http://host:port")),
        ], testable: true),
    ]
}

enum SecretMask {
    /// `store.SecretMask` in the daemon.
    static let value = "********"
}

struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsDrafts.self) private var drafts
    @State private var stored: [String: NotificationDocument] = [:]
    @State private var selection: NotificationChannel = NotificationChannel.all[0]
    @State private var loadError: String?

    var body: some View {
        HStack(spacing: 0) {
            List(NotificationChannel.all, selection: Binding(get: { selection }, set: { if let value = $0 { selection = value } })) { channel in
                let enabled = stored[channel.id]?["enabled"] == .bool(true)
                HStack(spacing: 8) {
                    IconTile(systemImage: channel.systemImage, color: enabled ? channel.color : .gray, size: 22)
                    Text(channel.title).lineLimit(1)
                    Spacer()
                    if enabled {
                        Circle().fill(.green).frame(width: 7, height: 7).accessibilityLabel(Text("已启用"))
                    }
                }
                .tag(channel)
            }
            .listStyle(.inset)
            .frame(width: 180)

            Divider()

            Group {
                if let loadError {
                    ContentUnavailableView("无法读取通知设置", systemImage: "exclamationmark.triangle", description: Text(loadError))
                } else if let document = stored[selection.id] {
                    let channel = selection
                    ChannelEditor(draft: Binding(
                        get: { drafts.channels[channel.id] ?? ChannelDraft(channel: channel, original: document) },
                        set: { drafts.channels[channel.id] = $0 }
                    )) { updated in
                        // The daemon returns the stored (re-masked) documents.
                        stored = updated
                        drafts.channels[channel.id] = nil
                    }
                    .id(channel.id)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task {
            do {
                stored = try await model.client.notificationSettings()
                // Untouched channels follow the daemon; unsaved edits are kept.
                drafts.channels = drafts.channels.filter { $0.value.dirty }
                loadError = nil
            } catch {
                loadError = error.userMessage
            }
        }
    }
}

/// Unsaved edits of one channel.
///
/// Text fields edit `texts`; on save only fields whose text changed are
/// written into the document, so untouched masked secrets and fields this
/// UI does not show (Bark URL scopes) go back exactly as received.
struct ChannelDraft: Equatable {
    let channel: NotificationChannel
    /// The stored document the edits started from.
    let original: NotificationDocument
    var document: NotificationDocument
    var texts: [String: String]

    init(channel: NotificationChannel, original: NotificationDocument) {
        self.channel = channel
        self.original = original
        document = original
        texts = [:]
        for field in channel.fields {
            texts[field.key] = Self.displayText(field, original[field.key])
        }
    }

    /// Asks the daemon to forget the channel's stored secrets. Without it, an
    /// empty or masked secret means "unchanged".
    static let clearSecretsKey = "clear_secrets"

    var dirty: Bool { composed() != original }

    private static func displayText(_ field: NotificationChannel.Field, _ value: JSONValue?) -> String {
        switch (field.kind, value) {
        case (.secret, .string(let text)) where text == SecretMask.value: ""
        case (.secretList, _): ""
        case (_, .string(let text)?): text
        case (_, .number(let number)?): JSONValue.number(number).displayText
        case (.headers, .object(let headers)?):
            headers.keys.sorted().map { "\($0): \(headers[$0]!.displayText)" }.joined(separator: "\n")
        case (_, .array(let items)?): items.map(\.displayText).joined(separator: "\n")
        default: ""
        }
    }

    func composed() -> NotificationDocument {
        var document = document
        for field in channel.fields {
            let text = texts[field.key, default: ""]
            guard text != Self.displayText(field, original[field.key]) else { continue }
            let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            switch field.kind {
            case .text, .secret, .multiline:
                document[field.key] = .string(field.kind == .multiline ? text : text.trimmingCharacters(in: .whitespaces))
            case .integer:
                document[field.key] = Int(text.trimmingCharacters(in: .whitespaces)).map { .number(Double($0)) } ?? .null
            case .list, .secretList:
                document[field.key] = .array(lines.map(JSONValue.string))
            case .headers:
                var headers: [String: JSONValue] = [:]
                for line in lines {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { headers[name] = .string(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)) }
                }
                document[field.key] = .object(headers)
            case .toggle:
                break
            }
        }
        if document[Self.clearSecretsKey] != .bool(true) { document[Self.clearSecretsKey] = nil }
        return document
    }

    func isStoredSecret(_ field: NotificationChannel.Field) -> Bool {
        switch original[field.key] {
        case .string(let text): text == SecretMask.value
        case .array(let items): !items.isEmpty
        default: false
        }
    }

    func storedCount(_ field: NotificationChannel.Field) -> Int {
        if case .array(let items) = original[field.key] { return items.count }
        return 0
    }
}

private struct ChannelEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: ChannelDraft
    let onSaved: ([String: NotificationDocument]) -> Void

    @State private var saving = false
    @State private var testing = false
    @State private var status: (text: String, failed: Bool)?

    private var channel: NotificationChannel { draft.channel }

    var body: some View {
        let dirty = draft.dirty
        Form {
            Section {
                HStack(spacing: 12) {
                    IconTile(systemImage: channel.systemImage, color: draft.document["enabled"] == .bool(true) ? channel.color : .gray, size: 30)
                    Toggle("启用 \(String(localized: channel.title))", isOn: boolBinding("enabled")).fontWeight(.medium)
                }
            }
            if channel.id == "qqbot" {
                QQBotBindingSection(
                    config: { draft.composed() },
                    isBound: !(draft.original["target_openid"]?.text ?? "").isEmpty
                ) {
                    // The daemon stored the config together with the recipient.
                    if let updated = try? await model.client.notificationSettings() { onSaved(updated) }
                }
            }
            Section("配置") {
                ForEach(channel.fields) { field in
                    editor(for: field)
                    if channel.id == "bark", field.key == "encryption_key", draft.isStoredSecret(field) {
                        Toggle("移除已保存的密钥，改为不加密", isOn: boolBinding(ChannelDraft.clearSecretsKey))
                    }
                    if let hint = field.hint {
                        Text(hint).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            DeviceScopeSection(scope: deviceScope)
            Section {
                HStack {
                    if let status {
                        Banner(message: status.text, status: status.failed ? .bad : .good)
                    } else if dirty {
                        Text("有未保存的更改").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if channel.testable {
                        Button(testing ? "正在发送…" : "发送测试") { Task { await test() } }
                            .vonekoButton()
                            .disabled(testing)
                    }
                    if dirty || saving {
                        Button("还原") {
                            draft = ChannelDraft(channel: channel, original: draft.original)
                            status = nil
                        }
                        .vonekoButton()
                        .disabled(saving)
                        Button(saving ? "正在保存…" : "保存") { Task { await save() } }
                            .vonekoButton(prominent: true)
                            .disabled(saving || !dirty)
                            .keyboardShortcut("s")
                    }
                }
                .font(.callout)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func editor(for field: NotificationChannel.Field) -> some View {
        switch field.kind {
        case .text(let prompt):
            TextField(String(localized: field.label), text: textBinding(field), prompt: prompt.isEmpty ? nil : Text(verbatim: prompt))
        case .integer:
            TextField(String(localized: field.label), text: textBinding(field))
        case .secret:
            SecureField(String(localized: field.label), text: textBinding(field), prompt: Text(draft.isStoredSecret(field) ? "已保存，留空则不修改" : ""))
        case .toggle:
            Toggle(String(localized: field.label), isOn: boolBinding(field.key))
        case .list, .headers, .multiline:
            LabeledContent(String(localized: field.label)) {
                TextEditor(text: textBinding(field))
                    .font(.system(.callout, design: .monospaced))
                    .frame(minHeight: field.kind == .multiline ? 90 : 54)
                    .modifier(EditorField())
            }
        case .secretList:
            LabeledContent(String(localized: field.label)) {
                if draft.isStoredSecret(field) && draft.texts[field.key, default: ""].isEmpty {
                    Text("已保存 \(draft.storedCount(field)) 个，留空则不修改").foregroundStyle(.secondary)
                }
                TextEditor(text: textBinding(field))
                    .font(.system(.callout, design: .monospaced))
                    .frame(minHeight: 54)
                    .modifier(EditorField())
            }
        }
    }

    // Edits clear `status`, which was about the previous contents.

    private func edit(_ change: (inout ChannelDraft) -> Void) {
        var edited = draft
        change(&edited)
        guard edited != draft else { return }
        draft = edited
        status = nil
    }

    private func textBinding(_ field: NotificationChannel.Field) -> Binding<String> {
        Binding(get: { draft.texts[field.key, default: ""] }, set: { text in edit { $0.texts[field.key] = text } })
    }

    private func boolBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { draft.document[key] == .bool(true) },
            set: { on in edit { $0.document[key] = .bool(on) } }
        )
    }

    private var deviceScope: Binding<[String]?> {
        Binding(
            get: {
                guard case .array(let items) = draft.document["device_ids"] else { return nil }
                return items.compactMap { if case .string(let id) = $0 { id } else { nil } }
            },
            set: { ids in edit { $0.document["device_ids"] = ids.map { .array($0.map(JSONValue.string)) } ?? .null } }
        )
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            onSaved(try await model.client.saveNotification(channel: channel.id, draft.composed()))
            status = (String(localized: "已保存"), false)
        } catch {
            status = (error.userMessage, true)
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            try await model.client.testNotification(channel: channel.id, draft.composed())
            status = (String(localized: "测试消息已发送"), false)
        } catch {
            status = (error.userMessage, true)
        }
    }
}

/// Gives a TextEditor in a form a visible field to type in.
private struct EditorField: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .padding(6)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// `device_ids`: nil forwards every device; a list limits the channel.
private struct DeviceScopeSection: View {
    @Environment(AppModel.self) private var model
    @Binding var scope: [String]?

    var body: some View {
        Section("适用设备") {
            Toggle("所有设备", isOn: Binding(
                get: { scope == nil },
                set: { scope = $0 ? nil : model.devices.map(\.id) }
            ))
            if let ids = scope {
                ForEach(model.devices) { device in
                    Toggle(device.name, isOn: Binding(
                        get: { ids.contains(device.id) },
                        set: { on in scope = on ? ids + [device.id] : ids.filter { $0 != device.id } }
                    ))
                }
            }
        }
    }
}
