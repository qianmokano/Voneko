import SwiftUI
import VoCatKit

/// HTTP/SOCKS5 proxies whose traffic leaves through a device's cellular
/// data connection. The daemon serves these only in developer mode.
struct ExportProxyView: View {
    @Environment(AppModel.self) private var model
    @State private var configs: [ExportProxyConfig] = []
    @State private var statuses: [String: ExportProxyStatus] = [:]
    @State private var error: String?
    @State private var locked = false
    @State private var editing: ExportDraft?
    @State private var confirmDelete: ExportProxyConfig?

    var body: some View {
        Group {
            if locked {
                ContentUnavailableView(
                    "导出代理需要开发者模式",
                    systemImage: "lock",
                    description: Text("导出代理会在本机开放一个经蜂窝数据出网的代理端口，只在开发者模式下提供。")
                )
            } else {
                content
            }
        }
        .navigationTitle("导出代理")
        .toolbar {
            ToolbarItem {
                Button {
                    editing = ExportDraft(config: ExportProxyConfig(deviceId: model.devices.first?.id ?? ""), isNew: true)
                } label: {
                    Label("新建导出代理", systemImage: "plus")
                }
                .disabled(locked || model.devices.isEmpty)
            }
            RefreshToolbarItem()
        }
        .sheet(item: $editing) { draft in
            ExportProxyEditor(draft: draft) { Task { await reload() } }
        }
        .confirmationDialog(
            "删除“\(confirmDelete?.name ?? "")”？",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            presenting: confirmDelete
        ) { config in
            Button("删除", role: .destructive) { Task { await delete(config) } }
        } message: { _ in
            Text("代理端口会立即关闭。")
        }
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var content: some View {
        Form {
            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
            Section {
                if configs.isEmpty {
                    Text("没有导出代理。").foregroundStyle(.secondary)
                }
                ForEach(configs) { config in
                    ExportRow(
                        config: config,
                        status: statuses[config.id],
                        device: model.device(id: config.deviceId),
                        edit: { editing = ExportDraft(config: config, isNew: false) },
                        delete: { confirmDelete = config }
                    )
                }
            } footer: {
                Text("设备需要开启蜂窝数据和数据漫游。监听 0.0.0.0 会让局域网内的其他设备也能使用此代理，请开启认证。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func reload() async {
        do {
            configs = try await model.client.exportProxies()
            statuses = Dictionary(uniqueKeysWithValues: try await model.client.exportProxyStatus().map { ($0.id, $0) })
            locked = false
            error = nil
        } catch VoCatError.api(_, "developer_mode_required", _) {
            locked = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete(_ config: ExportProxyConfig) async {
        do {
            try await model.client.deleteExportProxy(id: config.id)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        await reload()
    }
}

private struct ExportRow: View {
    let config: ExportProxyConfig
    let status: ExportProxyStatus?
    let device: Device?
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "circle.fill")
                .font(.system(size: 8))
                .foregroundStyle(dotColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(config.name.isEmpty ? config.id : config.name)
                Text([config.mode.uppercased(), status?.listen ?? "\(config.listenHost):\(config.listenPort)", device?.name ?? config.deviceId]
                    .joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let failure = status?.error, !failure.isEmpty {
                    Text(failure).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            Text(stateText).foregroundStyle(.secondary)
            Menu {
                Button("编辑…", action: edit)
                Button("删除", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private var dotColor: Color {
        if status?.running == true { return .green }
        if config.enabled { return .orange }
        return .secondary
    }

    private var stateText: String {
        if status?.running == true { return String(localized: "运行中") }
        if config.enabled { return String(localized: "未运行") }
        return String(localized: "已停用")
    }
}

struct ExportDraft: Identifiable {
    var config: ExportProxyConfig
    let isNew: Bool
    var id: String { isNew ? "new" : config.id }
}

private struct ExportProxyEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: ExportDraft
    let onSaved: () -> Void
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $draft.config.name, prompt: Text("蜂窝出口"))
                    Picker("设备", selection: $draft.config.deviceId) {
                        ForEach(model.devices) { device in
                            Text(device.name).tag(device.id)
                        }
                    }
                    Picker("协议", selection: $draft.config.mode) {
                        Text("SOCKS5").tag("socks5")
                        Text("HTTP").tag("http")
                    }
                    .pickerStyle(.segmented)
                    Toggle("启用", isOn: $draft.config.enabled)
                }
                Section("监听") {
                    Picker("范围", selection: $draft.config.listenHost) {
                        Text("仅本机 (127.0.0.1)").tag("127.0.0.1")
                        Text("局域网 (0.0.0.0)").tag("0.0.0.0")
                        if !["127.0.0.1", "0.0.0.0"].contains(draft.config.listenHost) {
                            Text(draft.config.listenHost).tag(draft.config.listenHost)
                        }
                    }
                    TextField("端口", value: $draft.config.listenPort, format: .number.grouping(.never))
                }
                Section {
                    Toggle("需要用户名和密码", isOn: $draft.config.authEnabled)
                    if draft.config.authEnabled {
                        TextField("用户名", text: $draft.config.username)
                        SecureField("密码", text: $password, prompt: Text(draft.isNew ? "" : "已保存，留空则不修改"))
                    }
                } header: {
                    Text("认证")
                } footer: {
                    if draft.config.listenHost == "0.0.0.0" && !draft.config.authEnabled {
                        Label("局域网内任何设备都能通过此代理使用你的蜂窝数据。", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(draft.isNew ? "新建导出代理" : "编辑导出代理")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "正在保存…" : "保存") { Task { await save() } }
                        .disabled(busy || draft.config.deviceId.isEmpty || !(1...65535).contains(draft.config.listenPort)
                            || (draft.config.authEnabled && draft.config.username.isEmpty))
                }
            }
        }
        .frame(minWidth: 440, minHeight: 460)
    }

    private func save() async {
        busy = true
        defer { busy = false }
        var config = draft.config
        // Empty keeps the stored password (the daemon reads back a mask).
        config.password = password
        if config.name.trimmingCharacters(in: .whitespaces).isEmpty {
            config.name = model.device(id: config.deviceId)?.name ?? config.mode.uppercased()
        }
        do {
            _ = try await model.client.saveExportProxy(config, isNew: draft.isNew)
            onSaved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
