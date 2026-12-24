import SwiftUI
import VonekoKit

/// The incoming call policy of one SIM. Saves as soon as it is changed.
struct IncomingCallPolicyPicker: View {
    @Environment(AppModel.self) private var model
    let iccid: String
    var label = Text("来电时")
    @State private var action: IncomingCallAction?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Group {
            if let action {
                Picker(selection: Binding(get: { action }, set: { value in Task { await save(value) } })) {
                    ForEach(IncomingCallAction.allCases) { Text($0.title).tag($0) }
                } label: {
                    label
                }
                .disabled(saving)
            } else if error == nil {
                LabeledContent { ProgressView().controlSize(.small) } label: { label }
            }
            if let error { Banner(message: error) }
        }
        .task(id: iccid) {
            do {
                action = try await model.client.incomingCallAction(iccid: iccid)
                error = nil
            } catch is CancellationError {
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func save(_ value: IncomingCallAction) async {
        guard value != action else { return }
        saving = true
        defer { saving = false }
        do {
            action = try await model.client.setIncomingCallAction(iccid: iccid, value)
            error = nil
        } catch {
            self.error = error.userMessage
        }
    }
}

struct IncomingCallPolicyFooter: View {
    var body: some View {
        Text("接听并录音会自动接听，最长录 5 分钟。VoWiFi 和部分移远模组支持录音。请先确认当地法律允许录音。")
            .foregroundStyle(.secondary)
    }
}

/// Everything about incoming calls in one place: the policy of each inserted
/// SIM, how long to keep recordings, and transcription.
struct CallSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft = SettingsDraft<VoiceSettings>()
    @State private var token = ""

    private static let retentionDays = [0, 7, 30, 90, 180, 365]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    let cards = model.devices.filter { !($0.modem?.iccid ?? "").isEmpty }
                    if cards.isEmpty {
                        EmptyRow(title: "没有读到 SIM 卡。", systemImage: "simcard")
                    }
                    ForEach(cards) { device in
                        IncomingCallPolicyPicker(iccid: device.modem?.iccid ?? "", label: Text(device.name))
                    }
                } header: {
                    Text("来电策略")
                } footer: {
                    IncomingCallPolicyFooter()
                }
                if let value = Binding($draft.value) {
                    Section {
                        retentionPicker("录音", selection: value.audioRetentionDays)
                        retentionPicker("来电记录", selection: value.historyRetentionDays)
                    } header: {
                        Text("保留时间")
                    } footer: {
                        Text("保存后，超过时间的内容会在一分钟内删除，无法恢复。删除来电记录时，录音和转写文本也会一起删除。")
                            .foregroundStyle(.secondary)
                    }
                    Section {
                        Toggle(isOn: value.transcriptionEnabled) {
                            Text("自动转写录音")
                            Text("新录音会上传到 Cloudflare Workers AI 识别，可能产生费用。")
                        }
                        if value.wrappedValue.transcriptionEnabled || !value.wrappedValue.cloudflareAccountId.isEmpty {
                            TextField("Cloudflare 账户 ID", text: value.cloudflareAccountId, prompt: Text("32 位十六进制字符"))
                            SecureField("API Token", text: $token, prompt: Text(keepsToken ? "已保存，留空则不修改" : ""))
                            Toggle("转写成功后删除录音", isOn: value.deleteAfterTranscription)
                        }
                    } header: {
                        Text("转写")
                    } footer: {
                        Text("Token 需要 Workers AI 权限，只保存在本机数据库中。关闭转写并清空账户 ID 可以删除它。")
                            .foregroundStyle(.secondary)
                    }
                    Section {
                        SaveBar(dirty: dirty, saving: draft.saving, error: draft.error, notice: draft.notice, revert: revert, canSave: valid) {
                            Task { await save() }
                        }
                    }
                } else if let error = draft.error {
                    Section { Banner(message: error) }
                } else {
                    Section { LoadingRow() }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("来电设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .frame(minWidth: 500, minHeight: 560)
        .interactiveDismissDisabled(dirty)
        .task { await draft.load { try await model.client.voiceSettings() } }
    }

    private var dirty: Bool { draft.dirty || !token.isEmpty }

    private var keepsToken: Bool {
        draft.saved?.hasCloudflareToken == true && draft.saved?.cloudflareAccountId == draft.value?.cloudflareAccountId
    }

    private var valid: Bool {
        guard let value = draft.value, let saved = draft.saved else { return false }
        return value.isValid(token: token, stored: saved)
    }

    private func retentionPicker(_ title: LocalizedStringKey, selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            // Keep a value set elsewhere (the API takes any number of days).
            ForEach((Self.retentionDays + [selection.wrappedValue]).uniqued(), id: \.self) { days in
                if days == 0 { Text("永久保留").tag(days) } else { Text("\(days) 天").tag(days) }
            }
        }
    }

    private func revert() {
        draft.revert()
        token = ""
    }

    private func save() async {
        await draft.save { try await model.client.saveVoiceSettings($0, token: token) }
        if draft.error == nil { token = "" }
    }
}

extension Array where Element == Int {
    func uniqued() -> [Int] { Set(self).sorted() }
}
