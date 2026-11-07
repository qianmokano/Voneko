import Charts
import SwiftUI
import VoCatKit

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                summaryBar
                if let host = model.host {
                    hostSection(host)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                }
                devicesSection
                if let system = model.system {
                    Text("VoCat \(system.version) · \(system.os ?? "")/\(system.architecture ?? "") · 运行 \(system.uptime ?? "—")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .navigationTitle("概览")
        .task {
            while !Task.isCancelled {
                await model.refreshHost()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refreshDashboard()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var summaryBar: some View {
        let devices = model.devices
        let online = devices.filter { $0.healthy }.count
        let vowifi = devices.filter { $0.vowifiRuntime?.smsReady == true }.count
        return GlassGroup(spacing: 10) {
            HStack(spacing: 10) {
                StatusChip(title: "设备 \(online)/\(devices.count) 在线", status: online == devices.count && !devices.isEmpty ? .good : .warning)
                StatusChip(title: "VoWiFi \(vowifi) 已就绪", status: vowifi > 0 ? .good : .neutral)
                if let limit = model.deviceLimit {
                    StatusChip(title: "设备上限 \(limit)", status: .neutral, systemImage: "number")
                }
            }
        }
    }

    @ViewBuilder
    private func hostSection(_ host: DashboardHost) -> some View {
        let perf = host.perf
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "主机", systemImage: "desktopcomputer")
            LazyVGrid(columns: columns, spacing: 14) {
                MetricCard(title: "CPU", value: Format.percent(perf.cpuPercent), caption: host.host.cpuModel) {
                    Sparkline(samples: model.cpuHistory, color: .blue, maximum: 100)
                }
                MetricCard(
                    title: "内存",
                    value: Format.percent(perf.memoryPercent),
                    caption: "\(Format.bytes(perf.memoryUsedBytes)) / \(Format.bytes(perf.memoryTotalBytes))"
                ) {
                    Gauge(value: min(perf.memoryPercent, 100), in: 0...100) {}.gaugeStyle(.accessoryLinear).tint(.purple)
                }
                MetricCard(
                    title: "磁盘",
                    value: Format.percent(perf.diskPercent),
                    caption: "\(Format.bytes(perf.diskUsedBytes)) / \(Format.bytes(perf.diskTotalBytes))"
                ) {
                    Gauge(value: min(perf.diskPercent, 100), in: 0...100) {}.gaugeStyle(.accessoryLinear).tint(.teal)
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

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "设备", systemImage: "simcard")
            if model.dashboardDevices.isEmpty {
                Text("未发现设备").foregroundStyle(.secondary).vocatCard()
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                    ForEach(model.dashboardDevices) { device in
                        DashboardDeviceCard(device: device)
                    }
                }
            }
        }
    }
}

struct MetricCard<Accessory: View>: View {
    let title: LocalizedStringKey
    let value: String
    var caption: String?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
            if let caption, !caption.isEmpty {
                Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            accessory.frame(height: 34)
        }
        .vocatCard()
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

struct DashboardDeviceCard: View {
    let device: DashboardDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name).font(.headline)
                    Text(device.model ?? device.deviceType ?? "").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                StatusChip(title: device.healthy ? "在线" : "离线", status: device.healthy ? .good : .bad)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    Text("运营商").foregroundStyle(.secondary)
                    Text(device.operator.flatMap { $0.isEmpty ? nil : $0 } ?? "—")
                }
                GridRow {
                    Text("网络").foregroundStyle(.secondary)
                    Text([device.networkMode, device.networkDuplex].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " ").ifEmpty("—"))
                }
                GridRow {
                    Text("信号").foregroundStyle(.secondary)
                    SignalLabel(dbm: device.signalDbm)
                }
            }
            .font(.callout)
            if let runtime = device.vowifiRuntime, runtime.enabled == true {
                StatusChip(title: "VoWiFi · \(Text(runtime.phaseTitle))", status: runtime.status, systemImage: "wifi")
            }
        }
        .vocatCard()
    }
}

struct SignalLabel: View {
    let dbm: Int?

    var body: some View {
        if let dbm, dbm != 0 {
            Label {
                Text("\(dbm) dBm").monospacedDigit()
            } icon: {
                Image(systemName: "cellularbars", variableValue: Self.level(dbm))
            }
        } else {
            Text("—")
        }
    }

    /// Maps RSSI-style dBm to 0…1 for the SF Symbol's variable value.
    static func level(_ dbm: Int) -> Double {
        min(max(Double(dbm + 113) / 62, 0), 1)
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
