import AppKit
import SwiftUI
import VonekoKit

/// First use: what Voneko is, the background services, the first modem. Each
/// step has one main button, bottom right, that does the next thing needed.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(BackgroundServices.self) private var services
    @State private var step: OnboardingStep
    @State private var scan = DeviceScan()
    @State private var addedID: Device.ID?
    @State private var legacyRunning = false
    /// The enabled daemon has had ample time to start.
    @State private var waitedLong = false

    init(step: OnboardingStep = .welcome) {
        _step = State(initialValue: step)
    }

    var body: some View {
        VStack(spacing: 0) {
            StepDots(current: step).padding(.top, 20)
            page
                .frame(maxWidth: 580, maxHeight: .infinity)
                .frame(maxWidth: .infinity)
            Divider()
            footer.padding(16)
        }
        .task(id: step) { await watch() }
        .task(id: setup == .starting) {
            guard setup == .starting else { return }
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { waitedLong = true }
        }
    }

    @ViewBuilder
    private var page: some View {
        switch step {
        case .welcome: WelcomePage()
        case .services: ServicesPage(setup: setup)
        case .device: DevicePage(scan: scan)
        case .finish: FinishPage(device: model.device(id: addedID) ?? model.devices.first)
        }
    }

    private var setup: ServiceSetup {
        ServiceSetup(.init(
            inAppBundle: services.inAppBundle,
            onReadOnlyVolume: services.onReadOnlyVolume,
            legacyRunning: legacyRunning,
            agent: services.status(.agent),
            helper: services.status(.helper),
            online: model.connection == .online,
            waitedLong: waitedLong
        ))
    }

    /// Follows what happens outside the app while a step waits for it:
    /// approval in System Settings, the daemon starting, a modem plugged in.
    private func watch() async {
        while !Task.isCancelled {
            switch step {
            case .services:
                services.refresh()
                if model.connection != .online {
                    legacyRunning = VonekoClient.legacyServiceIsRunning()
                    await model.refreshDevices()
                }
                try? await Task.sleep(for: .seconds(1))
            case .device:
                if model.devices.isEmpty, !scan.saving, scan.worthRescanning { await scan.scan(model.client) }
                try? await Task.sleep(for: .seconds(4))
            case .welcome, .finish:
                return
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if step == .services || step == .device {
                Button("上一步") { go(step == .device ? .services : .welcome) }.vonekoButton()
            }
            Spacer()
            secondary
            primary.keyboardShortcut(.defaultAction).vonekoButton(prominent: true)
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private var secondary: some View {
        switch step {
        case .welcome:
            Button("跳过设置") { model.finishOnboarding() }.vonekoButton()
        case .services where setup.canContinue:
            if setup != .ready { Button("以后再说") { go(.device) }.vonekoButton() }
        case .services:
            Button("跳过设置") { model.finishOnboarding() }.vonekoButton()
        case .device where model.devices.isEmpty:
            Button("稍后添加") { go(.finish) }.vonekoButton().disabled(scan.saving)
        case .device, .finish:
            EmptyView()
        }
    }

    @ViewBuilder
    private var primary: some View {
        switch step {
        case .welcome:
            Button("继续") { go(setup == .ready ? .device : .services) }
        case .services:
            servicesButton
        case .device where model.devices.isEmpty:
            Button(scan.saving ? "正在添加…" : "添加") {
                Task {
                    guard let id = await scan.save(model) else { return }
                    addedID = id
                    go(.finish)
                }
            }
            .disabled(!scan.canSave || model.atDeviceLimit)
        case .device:
            Button("继续") { go(.finish) }
        case .finish:
            Button("开始使用") { model.finishOnboarding() }
        }
    }

    @ViewBuilder
    private var servicesButton: some View {
        switch setup {
        case .notEnabled, .helperMissing:
            Button("启用后台服务") { services.enableAll() }
        case .agentNeedsApproval, .helperNeedsApproval:
            Button("打开系统设置") { services.openLoginItems() }
        case .needsInstall:
            Button("打开“应用程序”文件夹") { NSWorkspace.shared.open(URL(filePath: "/Applications")) }
        case .unreachable:
            Button("重新启动服务") {
                Task {
                    await services.restart(.agent)
                    waitedLong = false
                }
            }
            .disabled(services.busy)
        case .developer, .legacyRunning, .starting:
            Button("继续") {}.disabled(true)
        case .ready:
            Button("继续") { go(.device) }
        }
    }

    private func go(_ next: OnboardingStep) {
        withAnimation(.easeInOut(duration: 0.2)) { step = next }
    }
}

private struct StepDots: View {
    let current: OnboardingStep

    var body: some View {
        HStack(spacing: 7) {
            ForEach(OnboardingStep.allCases, id: \.self) { step in
                Capsule()
                    .fill(step.rawValue <= current.rawValue ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: step == current ? 22 : 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("第 \(current.rawValue + 1) 步，共 \(OnboardingStep.allCases.count) 步")
    }
}

/// Icon, title and one sentence at the top of a step.
private struct PageHeader<Icon: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    @ViewBuilder var icon: Icon

    var body: some View {
        VStack(spacing: 10) {
            icon
            Text(title).font(.title.weight(.semibold))
            Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
    }
}

// MARK: Welcome

private struct WelcomePage: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                PageHeader(title: "欢迎使用 Voneko", subtitle: "在 Mac 上使用蜂窝模组和 SIM 卡。设置只需几步。") {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 88, height: 88).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 14) {
                    feature("message.fill", .green, "收发短信", "在 Mac 上阅读和回复，也可以转发到 Telegram 等渠道。")
                    feature("wifi", .blue, "VoWiFi", "没有蜂窝信号时，经 Wi-Fi 连接运营商。")
                    feature("simcard.fill", .indigo, "管理模组和 eSIM", "查看信号、切换配置文件、共享蜂窝数据。")
                }
                .vonekoCard()
                VStack(alignment: .leading, spacing: 6) {
                    Text("使用前请了解").font(.headline)
                    Text("• 不支持中国大陆的 SIM 卡，也不能向 +86 号码发送短信。")
                    Text("• 只使用你本人拥有或已获授权的 SIM 卡和模组。")
                    Text("• 仅限许可协议允许的非商业用途。")
                    if let license = Self.license {
                        Button("查看许可协议") { NSWorkspace.shared.open(license) }.buttonStyle(.link)
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func feature(_ symbol: String, _ color: Color, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            IconTile(systemImage: symbol, color: color, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    /// Only in the app bundle.
    private static var license: URL? {
        Bundle.main.url(forResource: "LICENSE", withExtension: nil, subdirectory: "Licenses")
    }
}

// MARK: Services

private struct ServicesPage: View {
    @Environment(AppModel.self) private var model
    @Environment(BackgroundServices.self) private var services
    let setup: ServiceSetup

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                PageHeader(title: "启用后台服务", subtitle: "Voneko 在后台与模组通信，关闭窗口后也能继续收短信。") {
                    IconTile(systemImage: "bolt.horizontal.fill", color: .green, size: 60)
                }
                VStack(spacing: 14) {
                    row(.agent, "bolt.horizontal.fill", done: model.connection == .online)
                    Divider()
                    row(.helper, "lock.shield.fill", done: services.status(.helper) == .enabled)
                }
                .vonekoCard()
                VStack(spacing: 10) {
                    if let error = services.error { Banner(message: error) }
                    hint
                    if case .failed(let message) = model.connection {
                        Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func row(_ kind: BackgroundServices.Kind, _ symbol: String, done: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(systemImage: symbol, color: done ? .green : .gray, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.titleResource).fontWeight(.medium)
                Text(kind.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if done {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                    .accessibilityLabel("已启用")
            } else if kind == .agent, setup == .starting {
                ProgressView().controlSize(.small)
            } else if services.inAppBundle {
                StatusChip(title: services.status(kind).label, status: services.status(kind).chip)
            }
        }
    }

    @ViewBuilder
    private var hint: some View {
        switch setup {
        case .developer:
            note("后台服务只能在 Voneko.app 中注册。当前是开发版本，请手动运行 voneko serve。", .neutral)
        case .needsInstall:
            note("请先把 Voneko 拖到“应用程序”文件夹，退出当前的 Voneko，再从那里打开。直接从磁盘映像运行时，后台服务无法保留。", .warning)
        case .legacyRunning:
            note("旧版 VoCat 服务仍在运行，两者不能同时使用模组。请在 VoCat 的“设置 → 后台服务”中停用它并退出 VoCat，这里会自动继续。原有数据会自动复制过来。", .warning)
        case .notEnabled:
            note("启用时，macOS 会请你在系统设置中允许网络助手。", .neutral)
        case .agentNeedsApproval:
            note("请在“系统设置 → 通用 → 登录项与扩展”中允许 Voneko，然后回到这里。", .warning)
        case .starting:
            note("正在启动服务…", .neutral)
        case .unreachable:
            note("服务已启用，但没有响应。重新启动服务通常可以解决。", .warning)
        case .helperMissing:
            note("网络助手还没有启用。没有它也能添加设备，但 VoWiFi 和蜂窝数据无法使用。", .warning)
        case .helperNeedsApproval:
            note("还差一步：在“系统设置 → 通用 → 登录项与扩展”中允许 Voneko，然后回到这里。没有网络助手，VoWiFi 和蜂窝数据无法使用。", .warning)
        case .ready:
            note("后台服务已就绪。", .good)
        }
    }

    private func note(_ message: LocalizedStringResource, _ status: Status) -> some View {
        Banner(message: String(localized: message), status: status)
    }
}

// MARK: Device

private struct DevicePage: View {
    @Environment(AppModel.self) private var model
    let scan: DeviceScan

    var body: some View {
        VStack(spacing: 8) {
            if model.devices.isEmpty {
                PageHeader(title: "添加设备", subtitle: "插入 SIM 卡，然后用 USB 连接模组或读卡器。") { icon }
                DeviceScanForm(scan: scan, guided: true)
            } else {
                PageHeader(title: "设备已就绪", subtitle: "Voneko 中已有这些设备。以后可以在“设备”页添加更多。") { icon }
                List(model.devices) { DeviceRow(device: $0) }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .padding(.top, 8)
            }
        }
    }

    private var icon: some View { IconTile(systemImage: "simcard.fill", color: .indigo, size: 60) }
}

// MARK: Finish

private struct FinishPage: View {
    let device: Device?

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                PageHeader(
                    title: device == nil ? "可以开始了" : "设置完成",
                    subtitle: device == nil ? "连接模组后，在“设备”页添加它。" : "首次连接需要一点时间，可以先开始使用。"
                ) {
                    IconTile(systemImage: "checkmark", color: .green, size: 60)
                }
                if let device {
                    VStack(spacing: 10) {
                        DeviceRow(device: device)
                        if device.modem?.serviceBlocked == true {
                            Banner(message: String(localized: "这张 SIM 卡的服务受限。Voneko 不支持中国大陆的 SIM 卡。"), status: .warning)
                        } else if let runtime = device.vowifiRuntime, device.vowifiEnabled == true {
                            Divider()
                            VoWiFiStepper(runtime: runtime)
                            if let error = runtime.lastError, !error.isEmpty { Banner(message: error) }
                        }
                    }
                    .vonekoCard()
                }
                SMSNotificationRow().vonekoCard()
                HStack(spacing: 12) {
                    IconTile(systemImage: "menubar.arrow.up.rectangle", color: .blue, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("在菜单栏中随时查看").fontWeight(.medium)
                        Text("关闭窗口后，点按菜单栏中的猫头图标查看设备和未读短信。").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .vonekoCard()
            }
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
