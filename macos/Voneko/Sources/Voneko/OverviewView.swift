import Charts
import SwiftUI
import VonekoKit

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @State private var composeFrom: ComposeTarget?
    /// Room for the four host cards in one row; otherwise two by two.
    @State private var wide = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                summaryTiles
                devicesSection
                if let host = model.host {
                    hostSection(host)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                }
                if let system = model.system {
                    Text("Voneko \(system.version) · \(system.os ?? "")/\(system.architecture ?? "") · 运行 \(system.uptime ?? "—")")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(20)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 820 } action: { wide = $0 }
        .navigationTitle("概览")
        .navigationSubtitle(summary)
        .toolbar { RefreshToolbarItem { await model.refreshHost() } }
        .sheet(item: $composeFrom) { target in
            ComposeSheet(initialDeviceID: target.id) { contact in
                model.openSMSContact = contact.id
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refreshHost()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var summary: String {
        let devices = model.devices
        let online = devices.filter(\.healthy).count
        let vowifi = devices.filter { $0.vowifiRuntime?.smsReady == true }.count
        var parts = [String(localized: "\(online)/\(devices.count) 台设备在线")]
        if vowifi > 0 { parts.append(String(localized: "VoWiFi 就绪 \(vowifi)")) }
        if let limit = model.deviceLimit { parts.append(String(localized: "上限 \(limit)")) }
        return parts.joined(separator: " · ")
    }

    private var summaryTiles: some View {
        let devices = model.devices
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            SummaryTile(
                title: "设备在线",
                value: devices.filter(\.healthy).count,
                total: devices.count,
                systemImage: "simcard.fill",
                color: .green
            ) { model.openSection = .devices }
            SummaryTile(
                title: "VoWiFi 就绪",
                value: devices.filter { $0.vowifiRuntime?.smsReady == true }.count,
                systemImage: "wifi",
                color: .blue
            ) { model.openSection = .devices }
            SummaryTile(
                title: "未读短信",
                value: model.unreadSMS,
                systemImage: "message.fill",
                color: .orange
            ) { model.openSection = .sms }
            SummaryTile(
                title: "数据已连接",
                value: devices.filter { $0.networkConnected == true }.count,
                systemImage: "arrow.up.arrow.down",
                color: .purple
            ) { model.openSection = .devices }
        }
    }

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("设备").font(.headline)
                Spacer()
                if !model.devices.isEmpty {
                    Button("全部设备") { model.openSection = .devices }
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }
            if model.devices.isEmpty {
                ContentUnavailableView {
                    Label("还没有设备", systemImage: "simcard")
                } description: {
                    Text("插入模组后到“设备”页添加。")
                } actions: {
                    Button("前往设备") { model.openSection = .devices }
                }
                .vonekoCard()
            } else {
                LazyVGrid(columns: deviceColumns, spacing: 14) {
                    ForEach(model.devices) { device in
                        OverviewDeviceCard(device: device) { composeFrom = ComposeTarget(id: device.id) }
                    }
                }
            }
        }
    }

    /// A single device uses the full width instead of leaving half a row empty.
    private var deviceColumns: [GridItem] {
        model.devices.count == 1 ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 320), spacing: 14)]
    }

    @ViewBuilder
    private func hostSection(_ host: DashboardHost) -> some View {
        let perf = host.perf
        VStack(alignment: .leading, spacing: 10) {
            Text("这台 Mac").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: wide ? 4 : 2), spacing: 12) {
                MetricCard(title: "CPU", value: Format.percent(perf.cpuPercent), caption: host.host.cpuModel) {
                    Sparkline(samples: model.cpuHistory, color: .blue, maximum: 100)
                }
                MetricCard(
                    title: "内存",
                    value: Format.percent(perf.memoryPercent),
                    caption: "\(Format.bytes(perf.memoryUsedBytes)) / \(Format.bytes(perf.memoryTotalBytes))"
                ) {
                    UsageBar(percent: perf.memoryPercent, color: .purple)
                }
                MetricCard(
                    title: "磁盘",
                    value: Format.percent(perf.diskPercent),
                    caption: "\(Format.bytes(perf.diskUsedBytes)) / \(Format.bytes(perf.diskTotalBytes))"
                ) {
                    UsageBar(percent: perf.diskPercent, color: .teal)
                }
                MetricCard(
                    title: "网络",
                    value: "↓ \(Format.bitsPerSecond(perf.netRxBps))",
                    caption: "↑ \(Format.bitsPerSecond(perf.netTxBps))"
                ) {
                    Sparkline(samples: model.rxHistory, color: .green, maximum: nil)
                }
            }
        }
    }
}

/// The device a compose sheet starts with.
struct ComposeTarget: Identifiable {
    let id: Device.ID
}

struct MetricCard<Accessory: View>: View {
    let title: LocalizedStringKey
    let value: String
    var caption: String?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let caption, !caption.isEmpty {
                    Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
            accessory.frame(height: 28)
        }
        .vonekoCard(padding: 12)
    }
}

struct Sparkline: View {
    let samples: [Sample]
    let color: Color
    let maximum: Double?

    var body: some View {
        Chart(samples) { sample in
            AreaMark(x: .value("t", sample.id), y: .value("v", sample.value))
                .foregroundStyle(color.opacity(0.18).gradient)
                .interpolationMethod(.monotone)
            LineMark(x: .value("t", sample.id), y: .value("v", sample.value))
                .foregroundStyle(color)
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...(maximum ?? max(samples.map(\.value).max() ?? 1, 1)))
        .chartXScale(domain: (samples.first?.id ?? 0)...max((samples.first?.id ?? 0) + AppModel.historyLength - 1, samples.last?.id ?? 1))
        .animation(.default, value: samples)
    }
}

struct OverviewDeviceCard: View {
    @Environment(AppModel.self) private var model
    let device: Device
    let compose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ModemIcon(status: device.displayStatus)
                VStack(alignment: .leading, spacing: 1) {
                    Text(device.name).font(.headline).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                StatusChip(title: device.healthy ? "在线" : "离线", status: device.healthy ? .good : .bad)
            }
            HStack(spacing: 8) {
                StatBox(title: "信号") { SignalLabel(dbm: device.modem?.currentSignalDbm) }
                StatBox(title: "运营商") { Text(device.healthy ? device.operatorName : "—") }
                StatBox(title: "网络") { Text(network) }
            }
            // One height for every state, so cards in a row line up.
            status.frame(minHeight: 34)
            Divider()
            HStack {
                Button(action: compose) {
                    Label("发短信", systemImage: "message")
                }
                .disabled(!device.healthy)
                Spacer()
                Button(action: open) {
                    HStack(spacing: 2) {
                        Text("详情")
                        Image(systemName: "chevron.right").imageScale(.small)
                    }
                }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .vonekoCard()
        .modifier(HoverHighlight())
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityAddTraits(.isButton)
    }

    private func open() {
        model.openDevice = device.id
        model.openSection = .devices
    }

    private var subtitle: String {
        [device.modem?.model, device.interface]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var network: String {
        guard device.healthy, device.flightMode != true else { return "—" }
        return [device.modem?.networkMode, device.modem?.radioBand]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
            .ifEmpty("—")
    }

    @ViewBuilder
    private var status: some View {
        if !device.healthy {
            Label("模组没有响应。检查 USB 连接，或打开详情查看原因。", systemImage: "exclamationmark.triangle.fill")
                .lineLimit(1)
                .font(.caption)
                .foregroundStyle(.secondary)
                .symbolRenderingMode(.multicolor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else if let runtime = device.vowifiRuntime, device.vowifiEnabled == true {
            VStack(spacing: 5) {
                HStack {
                    Text("VoWiFi").foregroundStyle(.secondary)
                    Spacer()
                    Text(runtime.phaseTitle).fontWeight(.medium).foregroundStyle(runtime.status.color)
                }
                .font(.caption)
                VoWiFiProgressBar(runtime: runtime)
            }
        } else if device.flightMode == true {
            Label("射频已关闭（飞行模式）", systemImage: "airplane")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Label(
                device.networkConnected == true ? "蜂窝数据已连接" : "蜂窝数据未连接",
                systemImage: "arrow.up.arrow.down"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

/// A small labelled value on a tinted background.
struct StatBox<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            content
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
