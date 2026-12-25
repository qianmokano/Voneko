import ServiceManagement
import SwiftUI

/// The two launchd jobs Voneko.app ships and registers with SMAppService:
/// vonekod (a LaunchAgent, runs as the user) and voneko-netd (a LaunchDaemon,
/// runs as root and needs the user's approval in System Settings).
@MainActor
@Observable
final class BackgroundServices {
    enum Kind: CaseIterable, Identifiable {
        case agent, helper

        var id: Self { self }

        var detail: LocalizedStringKey {
            switch self {
            case .agent: "管理模组、收发短信、运行 VoWiFi。登录后自动启动，关闭窗口后继续运行。"
            case .helper: "以管理员权限创建隧道网卡和路由，VoWiFi 和蜂窝数据需要它。只接受 Voneko 服务的调用。"
            }
        }

        fileprivate var service: SMAppService {
            switch self {
            case .agent: .agent(plistName: "com.thekanojyo.voneko.agent.plist")
            case .helper: .daemon(plistName: "com.thekanojyo.voneko.netd.plist")
            }
        }
    }

    private(set) var statuses: [Kind: SMAppService.Status] = [:]
    private(set) var busy = false
    var error: String?

    /// SMAppService only works for the jobs inside an app bundle; a bare
    /// SwiftPM build talks to a daemon started by hand.
    var inAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// Running from the disk image, or from the read-only copy macOS makes of a
    /// quarantined app: services registered there vanish with it.
    let onReadOnlyVolume = (try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true

    init() { refresh() }

    func status(_ kind: Kind) -> SMAppService.Status { statuses[kind] ?? .notFound }

    var allEnabled: Bool { Kind.allCases.allSatisfy { status($0) == .enabled } }
    var needsApproval: Bool { Kind.allCases.contains { status($0) == .requiresApproval } }

    func refresh() {
        for kind in Kind.allCases { statuses[kind] = kind.service.status }
    }

    /// Registers every service that isn't yet. The helper then waits for
    /// approval in System Settings → General → Login Items.
    func enableAll() {
        for kind in Kind.allCases where status(kind) != .enabled { register(kind) }
    }

    func register(_ kind: Kind) {
        error = nil
        do {
            try kind.service.register()
        } catch {
            // The daemon reports "requires approval" as an error the first
            // time; the status below says so more clearly.
            if kind.service.status != .requiresApproval {
                self.error = String(localized: "无法启用\(String(localized: kind.titleResource))：\(error.localizedDescription)")
            }
        }
        refresh()
    }

    func unregister(_ kind: Kind) async {
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await kind.service.unregister()
        } catch {
            self.error = String(localized: "无法停用\(String(localized: kind.titleResource))：\(error.localizedDescription)")
        }
        refresh()
    }

    /// For a service that is enabled but doesn't answer.
    func restart(_ kind: Kind) async {
        await unregister(kind)
        if error == nil { register(kind) }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

extension BackgroundServices.Kind {
    var titleResource: LocalizedStringResource {
        switch self {
        case .agent: "Voneko 服务"
        case .helper: "网络助手"
        }
    }
}

extension SMAppService.Status {
    var label: LocalizedStringKey {
        switch self {
        case .enabled: "已启用"
        case .requiresApproval: "等待批准"
        case .notRegistered: "未启用"
        case .notFound: "未找到"
        @unknown default: "未知"
        }
    }

    var chip: Voneko.Status {
        switch self {
        case .enabled: .good
        case .requiresApproval: .warning
        default: .neutral
        }
    }
}

/// Settings → Background Services.
struct BackgroundServicesView: View {
    @Environment(BackgroundServices.self) private var services
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmDisable: BackgroundServices.Kind?

    var body: some View {
        Form {
            if !services.inAppBundle {
                Section {
                    Label("后台服务只能在 Voneko.app 中注册。当前是开发版本，请手动运行 voneko serve。", systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
            }
            if let error = services.error {
                Section { Banner(message: error) }
            }
            Section {
                ForEach(BackgroundServices.Kind.allCases) { kind in
                    ServiceRow(kind: kind, status: services.status(kind)) {
                        services.register(kind)
                    } disable: {
                        confirmDisable = kind
                    }
                    .disabled(!services.inAppBundle || services.busy)
                }
            } footer: {
                if services.needsApproval {
                    HStack {
                        Text("网络助手需要你在“系统设置 → 通用 → 登录项与扩展”中允许。").foregroundStyle(.secondary)
                        Spacer()
                        Button("打开系统设置") { services.openLoginItems() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { services.refresh() }
        .onChange(of: scenePhase) { if scenePhase == .active { services.refresh() } }
        .confirmationDialog(
            confirmDisable.map { Text("停用\(String(localized: $0.titleResource))？") } ?? Text(""),
            isPresented: Binding(get: { confirmDisable != nil }, set: { if !$0 { confirmDisable = nil } }),
            presenting: confirmDisable
        ) { kind in
            Button("停用", role: .destructive) { Task { await services.unregister(kind) } }
        } message: { kind in
            switch kind {
            case .agent: Text("短信转发、Telegram 和自动任务会停止，直到再次启用。")
            case .helper: Text("VoWiFi 和蜂窝数据连接会断开。")
            }
        }
    }
}

private struct ServiceRow: View {
    let kind: BackgroundServices.Kind
    let status: SMAppService.Status
    let enable: () -> Void
    let disable: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(
                systemImage: kind == .agent ? "bolt.horizontal.fill" : "lock.shield.fill",
                color: status == .enabled ? (kind == .agent ? .green : .blue) : .gray,
                size: 30
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.titleResource).fontWeight(.medium)
                Text(kind.detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            StatusChip(title: status.label, status: status.chip)
            if status == .enabled || status == .requiresApproval {
                Button("停用", action: disable)
            } else {
                Button("启用", action: enable)
            }
        }
    }
}
