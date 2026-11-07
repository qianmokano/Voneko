import SwiftUI
import VoCatKit

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("VoCat").font(.headline)
                Spacer()
                connectionChip
            }
            if model.devices.isEmpty {
                Text(model.connection == .online ? "未发现设备" : "服务未连接")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(model.devices) { device in
                    HStack(spacing: 8) {
                        Circle().fill(device.displayStatus.color).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.name).font(.callout.weight(.medium))
                            Text(summary(device)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        SignalLabel(dbm: device.modem?.signalDbm).font(.caption).labelStyle(.iconOnly)
                    }
                }
            }
            Divider()
            HStack {
                Button("打开 VoCat") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                .vocatButton(prominent: true)
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
                    .vocatButton()
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    @ViewBuilder
    private var connectionChip: some View {
        switch model.connection {
        case .online: StatusChip(title: "已连接", status: .good)
        case .connecting: StatusChip(title: "连接中", status: .neutral)
        case .daemonStopped: StatusChip(title: "服务未运行", status: .bad)
        case .failed: StatusChip(title: "连接失败", status: .bad)
        }
    }

    private func summary(_ device: Device) -> String {
        var parts = [device.operatorName]
        if let mode = device.modem?.networkMode, !mode.isEmpty { parts.append(mode) }
        if device.vowifiRuntime?.smsReady == true { parts.append("VoWiFi") }
        return parts.joined(separator: " · ")
    }
}
