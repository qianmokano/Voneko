import SwiftUI
import UniformTypeIdentifiers
import VoCatKit

struct ExtensionsView: View {
    @Environment(AppModel.self) private var model
    @State private var error: String?
    @State private var notice: String?
    @State private var importing = false
    @State private var installingURL = false
    @State private var confirmUninstall: InstalledPlugin?
    @State private var busy = false

    var body: some View {
        Group {
            if !model.pluginsAvailable {
                ContentUnavailableView(
                    "插件需要开发者模式",
                    systemImage: "lock",
                    description: Text("插件可以在 VoCat 中添加页面并运行后台程序，只在开发者模式下提供。")
                )
            } else {
                list
            }
        }
        .navigationTitle("扩展")
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("从文件安装…") { importing = true }
                    Button("从网址安装…") { installingURL = true }
                } label: {
                    Label("安装插件", systemImage: "plus")
                }
                .disabled(!model.pluginsAvailable || busy)
            }
            RefreshToolbarItem()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.zip]) { result in
            Task { await install(file: result) }
        }
        .sheet(isPresented: $installingURL) {
            InstallURLSheet { plugin in
                notice = String(localized: "已安装 \(plugin.name) \(plugin.version)")
                Task { await model.refreshPlugins() }
            }
        }
        .confirmationDialog(
            "卸载“\(confirmUninstall?.name ?? "")”？",
            isPresented: Binding(get: { confirmUninstall != nil }, set: { if !$0 { confirmUninstall = nil } }),
            presenting: confirmUninstall
        ) { plugin in
            Button("卸载", role: .destructive) { Task { await uninstall(plugin) } }
        } message: { _ in
            Text("插件的文件和后台程序会被删除。")
        }
        .task { await model.refreshPlugins() }
    }

    private var list: some View {
        Form {
            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            } else if let notice {
                Section { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
            }
            if model.plugins.isEmpty {
                Section {
                    Text("没有安装插件。").foregroundStyle(.secondary)
                }
            }
            ForEach(model.plugins) { plugin in
                PluginSection(
                    plugin: plugin,
                    setEnabled: { enabled in Task { await setEnabled(plugin, enabled) } },
                    uninstall: { confirmUninstall = plugin }
                )
            }
            Section {
            } footer: {
                Text("插件页面可以调用 VoCat 的全部 API（读取短信、发送短信、修改设置），与网页版相同。只安装你信任的插件。")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func perform(_ action: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await action()
            error = nil
        } catch {
            self.error = error.localizedDescription
            notice = nil
        }
        await model.refreshPlugins()
    }

    private func setEnabled(_ plugin: InstalledPlugin, _ enabled: Bool) async {
        await perform { _ = try await model.client.setPlugin(id: plugin.id, enabled: enabled) }
    }

    private func uninstall(_ plugin: InstalledPlugin) async {
        await perform {
            try await model.client.uninstallPlugin(id: plugin.id)
            notice = String(localized: "已卸载 \(plugin.name)")
        }
    }

    private func install(file result: Result<URL, Error>) async {
        await perform {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let plugin = try await model.client.installPlugin(package: data, filename: url.lastPathComponent)
            notice = String(localized: "已安装 \(plugin.name) \(plugin.version)")
        }
    }
}

private struct PluginSection: View {
    let plugin: InstalledPlugin
    let setEnabled: (Bool) -> Void
    let uninstall: () -> Void

    var body: some View {
        Section {
            if let description = plugin.description, !description.isEmpty {
                Text(description).foregroundStyle(.secondary)
            }
            if let author = plugin.author, !author.isEmpty {
                LabeledContent("作者", value: author)
            }
            if let homepage = plugin.homepage, let url = URL(string: homepage), url.scheme == "https" {
                LabeledContent("主页") { Link(homepage, destination: url) }
            }
            let pages = plugin.contributions ?? []
            if !pages.isEmpty {
                LabeledContent("页面") {
                    Text(pages.map { "\($0.label) (\($0.location == "proxy" ? String(localized: "代理页") : String(localized: "侧边栏")))" }
                        .joined(separator: "、"))
                }
            }
            if let permissions = plugin.permissions, !permissions.isEmpty {
                LabeledContent("声明的权限", value: permissions.joined(separator: ", "))
            }
            if plugin.backendAvailable == true {
                LabeledContent("后台程序") {
                    if plugin.backendRunning == true {
                        Label("运行中", systemImage: "circle.fill").foregroundStyle(.green)
                    } else {
                        Text(plugin.enabled ? String(localized: "未运行") : String(localized: "已停用")).foregroundStyle(.secondary)
                    }
                }
                if let failure = plugin.backendError, !failure.isEmpty {
                    Text(failure).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            if let sha = plugin.sha256, !sha.isEmpty {
                LabeledContent("SHA-256") {
                    Text(sha.prefix(16) + "…").monospaced().textSelection(.enabled).help(sha)
                }
            }
            HStack {
                Spacer()
                Button("卸载", role: .destructive, action: uninstall)
                    .buttonStyle(.borderless)
            }
        } header: {
            HStack {
                Text(plugin.name).font(.headline)
                Text(plugin.version).foregroundStyle(.secondary)
                Spacer()
                Toggle("启用", isOn: Binding(get: { plugin.enabled }, set: { setEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }
}

private struct InstallURLSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onInstalled: (InstalledPlugin) -> Void
    @State private var url = ""
    @State private var sha256 = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("网址", text: $url, prompt: Text("https://example.com/plugin.zip"))
                    TextField("SHA-256", text: $sha256, prompt: Text("可选，用于校验下载的文件"))
                        .font(.system(.body, design: .monospaced))
                } footer: {
                    Text("只支持公网 HTTPS 地址。插件安装后会立即启用，它的后台程序也会启动。").foregroundStyle(.secondary)
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("从网址安装插件")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "正在安装…" : "安装") { Task { await install() } }
                        .disabled(busy || !url.lowercased().hasPrefix("https://"))
                }
            }
        }
        .frame(minWidth: 460, minHeight: 260)
    }

    private func install() async {
        busy = true
        defer { busy = false }
        do {
            let plugin = try await model.client.installPlugin(
                url: url.trimmingCharacters(in: .whitespaces),
                sha256: sha256.trimmingCharacters(in: .whitespaces).lowercased()
            )
            onInstalled(plugin)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
