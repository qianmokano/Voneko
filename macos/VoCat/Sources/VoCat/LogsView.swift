import SwiftUI
import VoCatKit

enum LogLevel: String, CaseIterable, Identifiable {
    case debug, info, warn, error

    var id: Self { self }
    var rank: Int { Self.allCases.firstIndex(of: self)! }

    var title: LocalizedStringKey {
        switch self {
        case .debug: "调试"
        case .info: "信息"
        case .warn: "警告"
        case .error: "错误"
        }
    }

    var color: Color {
        switch self {
        case .debug: .secondary
        case .info: .blue
        case .warn: .orange
        case .error: .red
        }
    }

    init(entry: String) {
        switch entry.lowercased() {
        case "debug": self = .debug
        case "warn", "warning": self = .warn
        case "error", "fatal": self = .error
        default: self = .info
        }
    }
}

struct LogRow: Identifiable, Equatable {
    let id: Int
    let entry: LogEntry
    let level: LogLevel
    let date: Date?
    let detail: String

    init(id: Int, entry: LogEntry) {
        self.id = id
        self.entry = entry
        level = LogLevel(entry: entry.level)
        date = entry.date
        detail = entry.fields?.displayText ?? ""
    }
}

/// Recent history, then the live stream. The daemon filters the stream by
/// level; history is filtered here so switching level needs no refetch.
struct LogsView: View {
    @Environment(AppModel.self) private var model
    @State private var rows: [LogRow] = []
    @State private var minimum: LogLevel = .info
    @State private var search = ""
    @State private var paused = false
    @State private var live = false
    @State private var streamError: String?
    @State private var confirmClear = false
    @State private var nextID = 0
    @State private var pausedBuffer: [LogRow] = []

    static let maxRows = 2000

    var body: some View {
        ScrollViewReader { proxy in
            List(visible) { row in
                LogLine(row: row).id(row.id)
            }
            .listStyle(.plain)
            .font(.system(.callout, design: .monospaced))
            .onChange(of: rows.last?.id) { _, last in
                if !paused, let last { proxy.scrollTo(last, anchor: .bottom) }
            }
            .overlay {
                if visible.isEmpty {
                    if search.isEmpty {
                        ContentUnavailableView("暂无日志", systemImage: "list.bullet.rectangle")
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                }
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: Text("过滤日志"))
        .navigationTitle("日志")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem {
                Picker("级别", selection: $minimum) {
                    ForEach(LogLevel.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.menu)
                .help("显示此级别及以上的日志")
            }
            ToolbarItem {
                Button {
                    paused.toggle()
                    if !paused {
                        append(pausedBuffer)
                        pausedBuffer = []
                    }
                } label: {
                    Label(paused ? "继续" : "暂停", systemImage: paused ? "play.fill" : "pause.fill")
                }
                .help(paused ? "继续滚动显示新日志" : "暂停滚动，新日志会暂存")
            }
            ToolbarItem {
                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    Label("清除", systemImage: "trash")
                }
            }
        }
        .confirmationDialog("清除日志历史？", isPresented: $confirmClear) {
            Button("清除", role: .destructive) { Task { await clear() } }
        } message: {
            Text("删除后台保存的日志历史，无法恢复。")
        }
        .task(id: minimum) { await follow() }
    }

    private var visible: [LogRow] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return rows.filter { row in
            row.level.rank >= minimum.rank
                && (query.isEmpty
                    || row.entry.message.localizedCaseInsensitiveContains(query)
                    || row.detail.localizedCaseInsensitiveContains(query))
        }
    }

    private var subtitle: String {
        if let streamError { return streamError }
        if paused { return String(localized: "已暂停 · \(pausedBuffer.count) 条待显示") }
        return live ? String(localized: "实时") : String(localized: "正在连接…")
    }

    private func follow() async {
        live = false
        if rows.isEmpty, let history = try? await model.client.logHistory(lines: 500) {
            append(history.map(makeRow))
        }
        while !Task.isCancelled {
            do {
                for try await event in model.client.logStream(level: minimum.rawValue) {
                    switch event.event {
                    case "connected":
                        live = true
                        streamError = nil
                    case "log":
                        if let entry = try? event.decode(LogEntry.self) {
                            let row = makeRow(entry)
                            if paused { pausedBuffer.append(row) } else { append([row]) }
                        }
                    default:
                        break
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                streamError = error.localizedDescription
            }
            live = false
            // The stream ended (daemon restart or network change): reconnect.
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func makeRow(_ entry: LogEntry) -> LogRow {
        defer { nextID += 1 }
        return LogRow(id: nextID, entry: entry)
    }

    private func append(_ new: [LogRow]) {
        rows.append(contentsOf: new)
        if rows.count > Self.maxRows { rows.removeFirst(rows.count - Self.maxRows) }
    }

    private func clear() async {
        do {
            let _: EmptyResponse = try await model.client.send("DELETE", "/logs/history")
            rows = []
            pausedBuffer = []
        } catch {
            streamError = error.localizedDescription
        }
    }
}

struct LogLine: View {
    let row: LogRow

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(row.date.map { $0.formatted(.dateTime.hour().minute().second()) } ?? row.entry.time)
                .foregroundStyle(.secondary)
            Text(row.level.rawValue.uppercased())
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(row.level.color)
                .frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.entry.message)
                if !row.detail.isEmpty {
                    Text(row.detail).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .textSelection(.enabled)
        }
        .padding(.vertical, 1)
    }
}
