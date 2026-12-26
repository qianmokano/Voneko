import SwiftUI
import VonekoKit

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case overview, devices, sms, calls, automaticTasks, proxy, exportProxy, logs, extensions, settings

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .overview: "概览"
        case .devices: "设备"
        case .sms: "短信"
        case .calls: "来电"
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
        case .calls: "phone.arrow.down.left"
        case .automaticTasks: "clock.arrow.2.circlepath"
        case .proxy: "network"
        case .exportProxy: "point.3.connected.trianglepath.dotted"
        case .logs: "list.bullet.rectangle"
        case .extensions: "puzzlepiece.extension"
        case .settings: "gearshape"
        }
    }

    static var sections: [(LocalizedStringKey, [SidebarItem])] { [
        ("监控", [.overview, .devices, .sms, .calls]),
        ("网络", [.automaticTasks, .proxy, .exportProxy]),
        ("系统", [.logs, .extensions, .settings]),
    ] }
}

/// A sidebar destination: a built-in page or a plugin's page.
enum SidebarRoute: Hashable {
    case item(SidebarItem)
    case plugin(pluginID: String, contributionID: String)
}

/// The main window: the setup assistant until it is done, then the app.
struct MainWindowView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.onboarding {
        case .undecided: ProgressView("正在连接 Voneko 服务…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .active: OnboardingView()
        case .finished: RootView()
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    @State private var selection: SidebarRoute? = .item(.overview)
    /// The detail column's one navigation stack. Pages push onto it; it is
    /// cleared when the page changes. (One NavigationStack per page, with
    /// different path types, crashes SwiftUI when switching pages while one
    /// is pushed: AnyNavigationPath comparisonTypeMismatch.)
    @State private var path = NavigationPath()

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { selection }, set: { select($0) })) {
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
            NavigationStack(path: $path) {
                detailContent
            }
        }
        .onChange(of: showsConnection) {
            // A pushed page would cover the connection screen, which is only
            // the stack's root.
            if showsConnection { path = NavigationPath() }
        }
        .onChange(of: model.openSMSContact, initial: true) {
            if model.openSMSContact != nil { select(.item(.sms)) }
        }
        .onChange(of: model.composeSMS, initial: true) {
            if model.composeSMS { select(.item(.sms)) }
        }
        .onChange(of: model.openSection, initial: true) {
            guard let section = model.openSection else { return }
            select(.item(section))
            model.openSection = nil
        }
    }

    /// Switches page and pops whatever the previous page had pushed. The new
    /// page may push straight away (e.g. to show a requested device).
    private func select(_ route: SidebarRoute?) {
        guard route != selection else { return }
        selection = route
        path = NavigationPath()
    }

    /// Whether `detailContent` shows the connection state instead of a page.
    private var showsConnection: Bool {
        switch model.connection {
        case .daemonStopped: true
        case .failed, .connecting: model.devices.isEmpty
        case .online: false
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch model.connection {
        case .daemonStopped:
            DaemonUnavailableView(socketPath: model.client.socketPath)
        case .failed(let message) where model.devices.isEmpty:
            DaemonUnavailableView(socketPath: model.client.socketPath, detail: message)
        case .connecting where model.devices.isEmpty:
            ProgressView("正在连接 Voneko 服务…")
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

    private var chinese: Bool { locale.language.languageCode?.identifier == "zh" }

    @ViewBuilder
    private func detail(for item: SidebarItem) -> some View {
        switch item {
        case .overview: OverviewView()
        case .devices: DevicesView(path: $path)
        case .sms: SMSView(path: $path)
        case .calls: CallsView(path: $path)
        case .automaticTasks: AutomaticTasksView(path: $path)
        case .proxy: ProxyView()
        case .exportProxy: ExportProxyView()
        case .logs: LogsView()
        case .extensions: ExtensionsView()
        case .settings: SettingsPage()
        }
    }
}

struct DaemonUnavailableView: View {
    @Environment(AppModel.self) private var model
    @Environment(BackgroundServices.self) private var services
    let socketPath: String
    var detail: String?

    var body: some View {
        if model.finishingUpdate, services.status(.agent) == .enabled {
            ContentUnavailableView {
                ProgressView()
                Text("正在完成更新…")
            } description: {
                Text("后台服务正在切换到新版本，通常不到一分钟。")
            }
        } else {
            unavailable
        }
    }

    private var unavailable: some View {
        ContentUnavailableView {
            Label("Voneko 服务未运行", systemImage: "bolt.horizontal.circle")
        } description: {
            VStack(spacing: 6) {
                if services.inAppBundle && services.status(.agent) != .enabled {
                    Text("Voneko 服务还没有启用。启用后它会在登录时自动运行，关闭窗口后继续收发短信。")
                } else if services.needsApproval {
                    Text("网络助手正在等待你在系统设置中批准。")
                } else {
                    Text("无法连接后台服务。请确认 vonekod 已启动。")
                }
                Text(socketPath).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            if let error = services.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } actions: {
            HStack {
                if services.inAppBundle && !services.allEnabled {
                    Button("启用后台服务") {
                        services.enableAll()
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            await model.refreshDevices()
                        }
                    }
                    .vonekoButton(prominent: true)
                    if services.needsApproval {
                        Button("打开系统设置") { services.openLoginItems() }
                    }
                } else if services.inAppBundle {
                    Button("重新启动服务") {
                        Task {
                            await services.restart(.agent)
                            try? await Task.sleep(for: .seconds(2))
                            await model.refreshDevices()
                        }
                    }
                    .vonekoButton()
                    .disabled(services.busy)
                }
                Button("重试") {
                    services.refresh()
                    Task { await model.refreshDevices() }
                }
                .vonekoButton(prominent: !services.inAppBundle || services.allEnabled)
            }
        }
    }
}
