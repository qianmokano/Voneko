import SwiftUI
import VoCatKit

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case overview, devices, sms, automaticTasks, proxy, exportProxy, logs, extensions, settings

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .overview: "概览"
        case .devices: "设备"
        case .sms: "短信"
        case .automaticTasks: "自动任务"
        case .proxy: "代理"
        case .exportProxy: "导出代理"
        case .logs: "日志"
        case .extensions: "扩展"
        case .settings: "设置"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .devices: "simcard"
        case .sms: "message"
        case .automaticTasks: "clock.arrow.2.circlepath"
        case .proxy: "network"
        case .exportProxy: "point.3.connected.trianglepath.dotted"
        case .logs: "list.bullet.rectangle"
        case .extensions: "puzzlepiece.extension"
        case .settings: "gearshape"
        }
    }

    static var sections: [(LocalizedStringKey, [SidebarItem])] { [
        ("监控", [.overview, .devices, .sms]),
        ("网络", [.automaticTasks, .proxy, .exportProxy]),
        ("系统", [.logs, .extensions, .settings]),
    ] }
}

/// A sidebar destination: a built-in page or a plugin's page.
enum SidebarRoute: Hashable {
    case item(SidebarItem)
    case plugin(pluginID: String, contributionID: String)
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    @State private var selection: SidebarRoute? = .item(.overview)

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(SidebarItem.sections, id: \.1) { title, items in
                    Section(title) {
                        ForEach(items) { item in
                            Label(item.title, systemImage: item.systemImage)
                                .badge(item == .sms ? model.unreadSMS : 0)
                                .tag(SidebarRoute.item(item))
                        }
                    }
                }
                let pages = model.pluginContributions(at: "sidebar")
                if !pages.isEmpty {
                    Section("插件") {
                        ForEach(pages, id: \.contribution.id) { page in
                            Label(page.contribution.title(chinese: chinese), systemImage: "puzzlepiece")
                                .tag(SidebarRoute.plugin(pluginID: page.plugin.id, contributionID: page.contribution.id))
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            switch model.connection {
            case .daemonStopped:
                DaemonUnavailableView(socketPath: model.client.socketPath)
            case .failed(let message) where model.devices.isEmpty:
                DaemonUnavailableView(socketPath: model.client.socketPath, detail: message)
            case .connecting where model.devices.isEmpty:
                ProgressView("正在连接 VoCat 服务…")
            default:
                switch selection ?? .item(.overview) {
                case .item(let item):
                    detail(for: item)
                case .plugin(let pluginID, let contributionID):
                    PluginPageView(pluginID: pluginID, contributionID: contributionID)
                        .id("\(pluginID)/\(contributionID)")
                }
            }
        }
    }

    private var chinese: Bool { locale.language.languageCode?.identifier == "zh" }

    @ViewBuilder
    private func detail(for item: SidebarItem) -> some View {
        switch item {
        case .overview: OverviewView()
        case .devices: DevicesView()
        case .sms: SMSView()
        case .automaticTasks: AutomaticTasksView()
        case .proxy: ProxyView()
        case .exportProxy: ExportProxyView()
        case .logs: LogsView()
        case .extensions: ExtensionsView()
        case .settings: SettingsView().navigationTitle("设置")
        }
    }
}

struct DaemonUnavailableView: View {
    @Environment(AppModel.self) private var model
    let socketPath: String
    var detail: String?

    var body: some View {
        ContentUnavailableView {
            Label("VoCat 服务未运行", systemImage: "bolt.horizontal.circle")
        } description: {
            VStack(spacing: 6) {
                Text("无法连接后台服务。请确认 vocatd 已启动。")
                Text(socketPath).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        } actions: {
            Button("重试") { Task { await model.refreshDevices() } }
                .vocatButton(prominent: true)
        }
    }
}
