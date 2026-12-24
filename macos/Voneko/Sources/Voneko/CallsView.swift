import SwiftUI
import VonekoKit

extension IncomingCallAction {
    var title: LocalizedStringKey {
        switch self {
        case .ignore: "只记录来电"
        case .reject: "拒接"
        case .record: "接听并录音"
        }
    }
}

extension IncomingCallQuery.Filter {
    var title: LocalizedStringKey {
        switch self {
        case .all: "全部"
        case .recorded: "已录音"
        case .rejected: "已拒接"
        }
    }
}

extension IncomingCall {
    var callerTitle: String {
        guard let caller, !caller.isEmpty else { return String(localized: "未知号码") }
        return caller
    }

    var statusTitle: LocalizedStringKey {
        switch state {
        case .received: "收到来电"
        case .rejected: "已拒接"
        case .recording: "录音中"
        case .recorded: hasAudio ? "已录音" : "录音已清除"
        case .unsupported: "无法执行策略"
        case .canceled: "对方已挂断"
        case .failed: "处理失败"
        case nil: LocalizedStringKey(status)
        }
    }

    var chip: Voneko.Status {
        switch state {
        case .recorded: hasAudio ? .good : .neutral
        case .recording: .warning
        case .failed: .bad
        case .unsupported: .warning
        default: .neutral
        }
    }

    /// Why there is no recording to play.
    var explanation: LocalizedStringKey {
        switch state {
        case .recording: "通话结束后即可播放录音。"
        case .canceled: "对方在接听前挂断了电话。"
        case .unsupported: "当前设备或网络不支持这项来电策略。"
        case .rejected: "已按这张卡的策略拒接。"
        case .failed: policy == .record ? "没能保存这次来电的录音。" : "没能完成这次来电的处理。"
        case .recorded: "录音已清除，无法播放。"
        case .received, nil: policy == .ignore ? "已按这张卡的策略只记录来电。" : "正在处理这次来电。"
        }
    }

    var symbol: String {
        switch state {
        case .recorded where hasAudio, .recording: "recordingtape"
        case .rejected: "phone.down.fill"
        default: "phone.arrow.down.left.fill"
        }
    }
}

/// Incoming calls: a searchable, paged history.
struct CallsView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: NavigationPath
    @State private var query = IncomingCallQuery()
    @State private var search = ""
    @State private var calls: [IncomingCall] = []
    @State private var loaded = false
    @State private var hasMore = false
    @State private var loadingMore = false
    @State private var loadError: String?
    @State private var showSettings = false

    var body: some View {
        List {
            if let loadError, !calls.isEmpty { Banner(message: loadError) }
            ForEach(calls) { call in
                NavigationLink(value: call) {
                    CallRow(call: call, deviceName: deviceName(call))
                }
                .onAppear {
                    if call.id == calls.last?.id { Task { await loadMore() } }
                }
            }
            if loadingMore { LoadingRow() }
        }
        .listStyle(.inset)
        .overlay { placeholder }
        .searchable(text: $search, placement: .toolbar, prompt: Text("搜索号码或设备"))
        .navigationTitle("来电")
        .toolbar {
            ToolbarItem {
                Picker("筛选", selection: $query.filter) {
                    ForEach(IncomingCallQuery.Filter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if model.devices.count > 1 {
                ToolbarItem {
                    Picker("设备", selection: $query.deviceID) {
                        Text("所有设备").tag(String?.none)
                        ForEach(model.devices) { Text($0.name).tag(String?.some($0.id)) }
                    }
                    .pickerStyle(.menu)
                }
            }
            ToolbarItem {
                Button { showSettings = true } label: { Label("来电设置", systemImage: "slider.horizontal.3") }
                    .help("来电策略、录音保留时间和转写")
            }
            RefreshToolbarItem { await refresh() }
        }
        .navigationDestination(for: IncomingCall.self) { call in
            CallDetailView(call: call) { deleted in calls.removeAll { $0.id == deleted } }
        }
        .sheet(isPresented: $showSettings) { CallSettingsSheet() }
        .task(id: search) {
            // Wait for a pause in typing before asking the daemon.
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { query.search = search }
        }
        .task(id: query) {
            calls = []
            loaded = false
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        if calls.isEmpty {
            if let loadError {
                ContentUnavailableView("无法读取来电", systemImage: "exclamationmark.triangle", description: Text(loadError))
            } else if !loaded {
                ProgressView()
            } else if !query.search.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView.search(text: query.search)
            } else if query != IncomingCallQuery() {
                ContentUnavailableView("没有符合条件的来电", systemImage: "line.3.horizontal.decrease.circle")
            } else {
                ContentUnavailableView {
                    Label("没有来电", systemImage: "phone.arrow.down.left")
                } description: {
                    Text("收到的来电会显示在这里。可以为每张卡设置自动拒接或接听录音。")
                } actions: {
                    Button("来电设置…") { showSettings = true }.vonekoButton()
                }
            }
        }
    }

    private func deviceName(_ call: IncomingCall) -> String {
        model.device(id: call.deviceId)?.name ?? call.deviceId
    }

    private func refresh() async {
        let asked = query
        do {
            let page = try await model.client.incomingCalls(asked)
            guard asked == query, !Task.isCancelled else { return }
            let size = VonekoClient.callPageSize
            // Only the first page says whether there is more, unless older
            // pages are loaded already.
            if calls.count <= size || page.count < size { hasMore = page.count >= size }
            calls = IncomingCall.merge(calls, firstPage: page, pageSize: size)
            loaded = true
            loadError = nil
        } catch is CancellationError {
        } catch {
            if asked == query { loadError = error.userMessage }
        }
    }

    private func loadMore() async {
        guard hasMore, !loadingMore, let oldest = calls.last?.id else { return }
        loadingMore = true
        defer { loadingMore = false }
        let asked = query
        guard let page = try? await model.client.incomingCalls(asked, before: oldest), asked == query else { return }
        calls += page.filter { $0.id < (calls.last?.id ?? .max) }
        hasMore = page.count >= VonekoClient.callPageSize
    }
}

private struct CallRow: View {
    let call: IncomingCall
    let deviceName: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ContactAvatar(title: call.caller ?? "", peer: call.caller ?? "")
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(call.callerTitle).font(.headline).lineLimit(1)
                    Spacer(minLength: 6)
                    if let date = call.date {
                        Text(date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: call.symbol)
                        .foregroundStyle(call.chip == .neutral ? .secondary : call.chip.color)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Text(call.statusTitle)
                    if let length = call.durationMs, call.hasAudio {
                        Text(CallAudioPlayer.format(Double(length) / 1000)).monospacedDigit()
                    }
                    Text(verbatim: "·")
                    Text(deviceName).lineLimit(1)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                if let transcript = call.transcript, !transcript.isEmpty {
                    Text(transcript).font(.subheadline).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
