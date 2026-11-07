import SwiftUI
import VoCatKit

/// eSIM profiles on the device's eUICC, with switching. Reading the card
/// takes a few seconds, so it loads when the section appears.
struct ESIMSection: View {
    @Environment(AppModel.self) private var model
    let device: Device
    @State private var overview: ESIMOverview?
    @State private var loading = false
    @State private var error: String?
    @State private var pending: (card: ESIMCard, profile: ESIMProfile)?
    @State private var switching: String?

    var body: some View {
        Section {
            content
        } header: {
            HStack {
                Text("eSIM")
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button {
                    Task { await load() }
                } label: {
                    Label("重新读取", systemImage: "arrow.clockwise")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(loading || switching != nil)
                .help("重新读取 eSIM 配置文件")
            }
        }
        .task(id: device.id) { await load() }
        .confirmationDialog(
            pending.map { "切换到 \($0.profile.name)？" } ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
        ) {
            if let pending {
                Button("切换") { Task { await switchTo(pending.card, pending.profile) } }
            }
        } message: {
            Text("切换期间蜂窝网络和 VoWiFi 会中断约一分钟。")
        }
    }

    @ViewBuilder
    private var content: some View {
        if let switching {
            LabeledContent {
                ProgressView().controlSize(.small)
            } label: {
                Text("正在切换到 \(switching)…")
                Text("模组正在重新加载 SIM，请勿拔出设备。")
            }
        }
        if let error {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
        if let overview {
            if overview.available == false {
                Text(overview.reason ?? String(localized: "此 SIM 不支持 eSIM 管理。")).foregroundStyle(.secondary)
            } else if overview.profiles.allSatisfy({ $0.profiles.isEmpty }) {
                // The daemon reports an ordinary SIM (no eUICC) the same way.
                Text("未检测到 eSIM，或没有已安装的配置文件。").foregroundStyle(.secondary)
            }
            ForEach(overview.profiles) { card in
                if overview.profiles.count > 1 {
                    MaskedIdentifier(label: "EID", value: card.eid)
                }
                ForEach(card.profiles) { profile in
                    ProfileRow(profile: profile, busy: switching != nil) {
                        pending = (card, profile)
                    }
                }
            }
            if overview.profiles.count == 1, let eid = overview.profiles.first?.eid {
                MaskedIdentifier(label: "EID", value: eid)
            }
            if let free = overview.chipInfo?.eids?.first?.freeNvramBytes {
                LabeledValue(label: "剩余空间", value: Format.bytes(free))
            }
        } else if !loading, error == nil {
            Text("尚未读取。").foregroundStyle(.secondary)
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            overview = try await model.client.esimOverview(deviceID: device.id)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func switchTo(_ card: ESIMCard, _ profile: ESIMProfile) async {
        switching = profile.name
        defer { switching = nil }
        do {
            try await model.client.switchESIMProfile(deviceID: device.id, iccid: profile.iccid, aidHex: card.aidHex)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        await load()
        await model.refreshDevices()
    }
}

private struct ProfileRow: View {
    let profile: ESIMProfile
    let busy: Bool
    let enable: () -> Void

    var body: some View {
        LabeledContent {
            if profile.isEnabled {
                Label("已启用", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("启用", action: enable)
                    .disabled(busy)
            }
        } label: {
            Text(profile.name)
            Text([profile.serviceProviderName, Format.mask(profile.iccid)].compactMap { $0 }.joined(separator: " · "))
        }
    }
}
