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

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarItem? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(SidebarItem.sections, id: \.1) { title, items in
                    Section(title) {
                        ForEach(items) { item in
                            Label(item.title, systemImage: item.systemImage)
                                .badge(item == .sms ? model.unreadSMS : 0)
                                .tag(item)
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
                detail(for: selection ?? .overview)
            }
        }
    }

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
        case .settings: SettingsView().navigationTitle("设置")
        default: ComingSoonView(item: item)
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

struct ComingSoonView: View {
    let item: SidebarItem

    var body: some View {
        ContentUnavailableView(item.title, systemImage: item.systemImage, description: Text("此页面将在后续版本中提供。"))
            .navigationTitle(item.title)
    }
}
