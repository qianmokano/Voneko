import CoreImage.CIFilterBuiltins
import SwiftUI
import VonekoKit

/// Finds out which QQ user the bot messages. Scanning a code also sets up the
/// bot; with an App ID and secret already entered, sending the bot a one-time
/// code is enough. The daemon stores the result itself.
struct QQBotBindingSection: View {
    @Environment(AppModel.self) private var model
    /// The channel's possibly unsaved config.
    let config: () -> NotificationDocument
    let isBound: Bool
    let onBound: () async -> Void

    @State private var binding: QQBotBinding?
    @State private var starting = false
    @State private var error: String?

    var body: some View {
        Section {
            if let binding, binding.isActive {
                active(binding)
            } else {
                if let outcome { Banner(message: outcome.text, status: outcome.status) }
                LabeledContent {
                    HStack {
                        Button("扫码绑定…") { Task { await start(.qr) } }
                        Button("用绑定码…") { Task { await start(.code) } }
                    }
                    .disabled(starting)
                } label: {
                    Text(isBound ? "更换接收人" : "绑定接收人")
                }
            }
            if let error { Banner(message: error) { self.error = nil } }
        } header: {
            Text("接收人")
        } footer: {
            Text("扫码后选择机器人，会自动填好 App ID 和 AppSecret。绑定码适合已经填写了这两项的机器人。绑定成功后会自动保存。")
                .foregroundStyle(.secondary)
        }
        .task {
            // Pick up a binding that was started before this page was left.
            if let running = try? await model.client.qqBotBinding(), running.isActive { binding = running }
        }
        .task(id: binding?.isActive == true ? binding?.id : nil) { await follow() }
    }

    @ViewBuilder
    private func active(_ binding: QQBotBinding) -> some View {
        VStack(spacing: 12) {
            if let link = binding.qrUrl, !link.isEmpty {
                if let image = Self.qrCode(link) {
                    Image(nsImage: image)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 180, height: 180)
                        .padding(10)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityLabel(Text("QQ 绑定二维码"))
                }
                Text("用手机 QQ 扫描二维码，然后选择机器人。").multilineTextAlignment(.center)
            } else if let code = binding.code, binding.status == "waiting" {
                Text("在 QQ 中把这段绑定码私聊发给机器人：")
                CommandRow(command: code)
            }
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                if binding.status == "connecting" {
                    Text("正在连接 QQ 开放平台…")
                } else if let expiry = VonekoDate.parse(binding.expiresAt) {
                    Text("等待绑定，\(Text(expiry, style: .timer)) 后过期")
                }
            }
            .foregroundStyle(.secondary)
            Button("取消绑定") { Task { await cancel() } }.vonekoButton()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private var outcome: (text: String, status: Voneko.Status)? {
        switch binding?.status {
        case "bound": (String(localized: "已绑定，通知会发给这个 QQ 用户。"), .good)
        case "expired": (String(localized: "绑定已过期，请重新开始。"), .warning)
        case "failed": (String(localized: "绑定失败：\(binding?.error ?? "")"), .bad)
        default: nil
        }
    }

    private func start(_ mode: QQBotBinding.Mode) async {
        starting = true
        defer { starting = false }
        do {
            binding = try await model.client.startQQBotBinding(mode, config: config())
            error = nil
        } catch {
            self.error = error.userMessage
        }
    }

    private func follow() async {
        while let current = binding, current.isActive {
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { return }
            guard let updated = try? await model.client.qqBotBinding() else { continue }
            guard updated.id == current.id else {
                binding = nil
                return
            }
            binding = updated
            // A task of its own: this one is cancelled now that the binding
            // is no longer active.
            if updated.status == "bound" { Task { await onBound() } }
        }
    }

    private func cancel() async {
        guard let id = binding?.id else { return }
        do {
            try await model.client.cancelQQBotBinding(id: id)
            // It may have completed just before; `follow` is stopped by now.
            let final = try await model.client.qqBotBinding()
            binding = final
            if final?.status == "bound" { await onBound() }
        } catch {
            self.error = error.userMessage
        }
    }

    static func qrCode(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let bitmap = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        // One pixel per module; the view scales it without smoothing.
        return NSImage(cgImage: bitmap, size: output.extent.size)
    }
}
