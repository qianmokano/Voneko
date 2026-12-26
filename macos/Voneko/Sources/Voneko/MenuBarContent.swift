import SwiftUI
import VonekoKit

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Voneko").font(.headline)
                Spacer()
                connectionChip
            }
            if model.devices.isEmpty {
                Text(model.connection == .online ? "未发现设备" : model.finishingUpdate ? "正在完成更新…" : "服务未连接")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(spacing: 6) {
                    ForEach(model.devices) { device in
                        Button {
                            model.openDevice = device.id
                            open(.devices)
                        } label: {
                            deviceRow(device)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if model.unreadSMS > 0 {
                Button {
                    open(.sms)
                } label: {
                    HStack(spacing: 10) {
                        IconTile(systemImage: "message.fill", color: .orange, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(model.unreadSMS) 条未读短信").font(.callout.weight(.medium))
                            if let latest = model.smsContacts.first(where: { $0.unreadCount > 0 }) {
                                Text("\(latest.title)：\(latest.lastMessage ?? "")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(HoverHighlight(cornerRadius: 10))
            }
            Divider()
            HStack {
                Button("打开 Voneko") { open(nil) }
                    .vonekoButton(prominent: true)
                Button {
                    model.composeSMS = true
                    open(nil)
                } label: {
                    Label("新短信", systemImage: "square.and.pencil")
                }
                .vonekoButton()
                .disabled(model.devices.isEmpty)
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Label("退出 Voneko", systemImage: "power")
                }
                .labelStyle(.iconOnly)
                .vonekoButton()
                .help("退出 Voneko")
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func open(_ section: SidebarItem?) {
        if let section { model.openSection = section }
        openWindow(id: "main")
        NSApp.activate()
    }

    private func deviceRow(_ device: Device) -> some View {
        HStack(spacing: 10) {
            ModemIcon(status: device.displayStatus, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).font(.callout.weight(.medium)).lineLimit(1)
                Group {
                    if device.healthy {
                        summary(device)
                    } else {
                        Text("离线").foregroundStyle(.red)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            SignalBars(dbm: device.modem?.currentSignalDbm)
                .foregroundStyle(SignalQuality(dbm: device.modem?.currentSignalDbm)?.color ?? .secondary)
        }
        .padding(8)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .modifier(HoverHighlight(cornerRadius: 10))
    }

    @ViewBuilder
    private var connectionChip: some View {
        switch model.connection {
        case .online: StatusChip(title: "已连接", status: .good)
        case .connecting: StatusChip(title: "连接中", status: .neutral)
        case .daemonStopped where model.finishingUpdate: StatusChip(title: "更新中", status: .neutral)
        case .daemonStopped: StatusChip(title: "服务未运行", status: .bad)
        case .failed: StatusChip(title: "连接失败", status: .bad)
        }
    }

    private func summary(_ device: Device) -> Text {
        var parts = [device.operatorName]
        if let mode = device.modem?.networkMode, !mode.isEmpty, device.flightMode != true { parts.append(mode) }
        let text = Text(parts.joined(separator: " · "))
        guard let runtime = device.vowifiRuntime, device.vowifiEnabled == true else { return text }
        return Text("\(text) · VoWiFi \(Text(runtime.phaseTitle))")
    }
}
