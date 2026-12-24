import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import VonekoKit

/// Plays one recording. WAV, AMR and AMR-WB are all decoded by the system.
@MainActor
@Observable
final class CallAudioPlayer {
    private(set) var duration: TimeInterval = 0
    private(set) var playing = false
    var position: TimeInterval = 0
    private(set) var data: Data?
    @ObservationIgnored private var player: AVAudioPlayer?

    func load(_ data: Data) throws {
        stop()
        let player = try AVAudioPlayer(data: data)
        player.prepareToPlay()
        self.player = player
        self.data = data
        duration = player.duration
        position = 0
    }

    func toggle() {
        guard let player else { return }
        if playing {
            player.pause()
            playing = false
        } else {
            playing = player.play()
        }
    }

    func seek(to time: TimeInterval) {
        position = min(max(time, 0), duration)
        player?.currentTime = position
    }

    func stop() {
        player?.stop()
        playing = false
    }

    /// Follows the playback position until it stops.
    func follow() async {
        while playing, !Task.isCancelled {
            if let player {
                if player.isPlaying {
                    position = player.currentTime
                } else {
                    playing = false
                    position = 0
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct CallDetailView: View {
    private enum Deletion { case call, audio }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var call: IncomingCall
    @State private var player = CallAudioPlayer()
    @State private var audioError: String?
    @State private var error: String?
    @State private var notice: String?
    @State private var deleting: Deletion?
    @State private var busy = false
    let onDeleted: (Int64) -> Void

    init(call: IncomingCall, onDeleted: @escaping (Int64) -> Void) {
        _call = State(initialValue: call)
        self.onDeleted = onDeleted
    }

    var body: some View {
        Form {
            MessageSection(error: $error, notice: $notice)
            Section {
                HStack(spacing: 12) {
                    ContactAvatar(title: call.caller ?? "", peer: call.caller ?? "", size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(call.callerTitle).font(.title3.weight(.semibold)).textSelection(.enabled)
                        if let date = call.date {
                            Text(date, format: .dateTime.year().month().day().weekday().hour().minute().second())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    StatusChip(title: call.statusTitle, status: call.chip)
                }
                .padding(.vertical, 4)
            }
            recording
            transcript
            Section("详情") {
                LabeledContent("接收设备", value: model.device(id: call.deviceId)?.name ?? call.deviceId)
                LabeledContent("网络", value: call.environment == "vowifi" ? "VoWiFi" : String(localized: "蜂窝直连"))
                LabeledContent("来电策略") { Text(call.policy?.title ?? LocalizedStringKey(call.action)) }
                MaskedIdentifier(label: "ICCID", value: call.iccid)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(call.callerTitle)
        .toolbar {
            ToolbarItem {
                Button(role: .destructive) { deleting = .call } label: { Label("删除来电记录", systemImage: "trash") }
                    .disabled(call.inProgress || busy)
                    .help(call.inProgress ? "来电处理完后才能删除" : "删除来电记录")
            }
        }
        .confirmationDialog(
            deleting == .audio ? "删除这段录音？" : "删除这条来电记录？",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { target in
            Button("删除", role: .destructive) { Task { await delete(target) } }
        } message: { target in
            if target == .audio {
                Text("来电记录和已有的转写文本会保留。录音删除后无法恢复。")
            } else {
                Text("录音和转写文本会一并删除，无法恢复。")
            }
        }
        .task(id: call.hasAudio) { await loadAudio() }
        .task(id: call.isChanging) {
            while call.isChanging, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if let updated = try? await model.client.incomingCall(id: call.id) { call = updated }
            }
        }
        .task(id: player.playing) { await player.follow() }
        .onDisappear { player.stop() }
    }

    private var recording: some View {
        Section {
            if !call.hasAudio {
                Label(call.explanation, systemImage: call.symbol).foregroundStyle(.secondary)
            } else if let audioError {
                Banner(message: audioError)
            } else if player.data == nil {
                LoadingRow()
            } else {
                HStack(spacing: 12) {
                    Button { player.toggle() } label: {
                        Label(player.playing ? "暂停" : "播放", systemImage: player.playing ? "pause.circle.fill" : "play.circle.fill")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 30))
                            .symbolRenderingMode(.hierarchical)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
                    .keyboardShortcut(.space, modifiers: [])
                    Slider(
                        value: Binding(get: { player.position }, set: { player.seek(to: $0) }),
                        in: 0...max(player.duration, 0.1)
                    )
                    .labelsHidden()
                    .accessibilityLabel(Text("播放位置"))
                    Text(verbatim: "\(CallAudioPlayer.format(player.position)) / \(CallAudioPlayer.format(player.duration))")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            if call.hasAudio {
                HStack {
                    Button("存储…") { export() }.disabled(player.data == nil && audioError == nil)
                    Spacer()
                    Button("删除录音…", role: .destructive) { deleting = .audio }.foregroundStyle(.red).disabled(busy)
                }
                .buttonStyle(.borderless)
            }
        } header: {
            Text("录音")
        }
    }

    @ViewBuilder
    private var transcript: some View {
        if call.transcription != nil || !(call.transcript ?? "").isEmpty {
            Section {
                if let text = call.transcript, !text.isEmpty {
                    Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    switch call.transcription {
                    case .pending: Label("等待转写", systemImage: "clock").foregroundStyle(.secondary)
                    case .processing:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在转写…").foregroundStyle(.secondary)
                        }
                    case .failed: Banner(message: String(localized: "转写失败。"), status: .warning)
                    default: Text("没有识别到语音。").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("转写文本")
            }
        }
    }

    private func loadAudio() async {
        guard call.hasAudio else {
            player.stop()
            return
        }
        do {
            let data = try await model.client.incomingCallAudio(id: call.id)
            try player.load(data)
            audioError = nil
        } catch is CancellationError {
        } catch let failure as VonekoError {
            audioError = failure.userMessage
        } catch {
            audioError = String(localized: "无法播放这段录音。")
        }
    }

    private func export() {
        let format = call.audioFormat ?? "wav"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "call-\(call.id).\(format)"
        panel.allowedContentTypes = UTType(filenameExtension: format).map { [$0] } ?? []
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                // The player has no data when the system could not decode it.
                let data = if let loaded = player.data { loaded } else { try await model.client.incomingCallAudio(id: call.id) }
                try data.write(to: url)
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func delete(_ target: Deletion) async {
        busy = true
        defer { busy = false }
        do {
            switch target {
            case .audio:
                try await model.client.deleteIncomingCallAudio(id: call.id)
                player.stop()
                if let updated = try await model.client.incomingCall(id: call.id) { call = updated }
                notice = String(localized: "录音已删除")
            case .call:
                try await model.client.deleteIncomingCall(id: call.id)
                onDeleted(call.id)
                dismiss()
            }
            error = nil
        } catch VonekoError.api(409, _, _) {
            error = String(localized: "这通来电仍在处理中，请稍后再删除。")
        } catch VonekoError.api(404, _, _) where target == .call {
            // Already gone, e.g. removed by the retention limit.
            onDeleted(call.id)
            dismiss()
        } catch {
            self.error = error.userMessage
        }
    }
}
