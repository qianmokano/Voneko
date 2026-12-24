import SwiftUI
import VonekoKit

enum TaskKind: String, CaseIterable, Identifiable {
    case sms, call, cellularAttach = "cellular_attach", publicIP = "public_ip"

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .sms: "发送短信"
        case .call: "拨打电话"
        case .cellularAttach: "蜂窝注册"
        case .publicIP: "获取公网 IP"
        }
    }

    var systemImage: String {
        switch self {
        case .sms: "message.fill"
        case .call: "phone.fill"
        case .cellularAttach: "antenna.radiowaves.left.and.right"
        case .publicIP: "globe"
        }
    }

    var color: Color {
        switch self {
        case .sms: .green
        case .call: .blue
        case .cellularAttach: .orange
        case .publicIP: .teal
        }
    }

    /// Cellular attach and public IP only make sense on the cellular network.
    var requiresCellular: Bool { self == .cellularAttach || self == .publicIP }
}

enum TaskRunStatus {
    static func title(_ status: String?) -> String {
        switch status {
        case "queued": String(localized: "排队中")
        case "running": String(localized: "运行中")
        case "succeeded", "success": String(localized: "成功")
        case "failed": String(localized: "失败")
        case "cancelled", "canceled": String(localized: "已取消")
        case "skipped": String(localized: "已跳过")
        case nil, "": String(localized: "尚未运行")
        case let other?: other
        }
    }

    static func status(_ status: String?) -> Status {
        switch status {
        case "succeeded", "success": .good
        case "failed": .bad
        case "running", "queued": .warning
        default: .neutral
        }
    }

    @MainActor static func chip(_ value: String?) -> StatusChip {
        StatusChip(title: "\(title(value))", status: status(value))
    }
}

struct AutomaticTasksView: View {
    @Environment(AppModel.self) private var model
    @State private var tasks: [AutomaticTask] = []
    @State private var runs: [AutomaticTaskRun] = []
    @State private var error: String?
    /// From `reload()`; `error` is from actions.
    @State private var loadError: String?
    @State private var editing: AutomaticTask?
    @State private var confirmDelete: AutomaticTask?
    @Binding var path: NavigationPath

    var body: some View {
        List {
            if let error {
                Banner(message: error) { self.error = nil }
            } else if let loadError {
                Banner(message: loadError) { self.loadError = nil }
            }
            ForEach(tasks) { task in
                NavigationLink(value: task.id) {
                    TaskRow(task: task, device: model.device(id: task.deviceId))
                }
                .contextMenu {
                    Button("立即运行") { Task { await run(task) } }
                    Button("编辑…") { editing = task }
                    Divider()
                    Button("删除…", role: .destructive) { confirmDelete = task }
                }
            }
        }
        .listStyle(.inset)
        .confirmationDialog(
            "删除“\(confirmDelete?.name ?? "")”？",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            presenting: confirmDelete
        ) { task in
            Button("删除", role: .destructive) { Task { await delete(task) } }
        }
        .overlay {
            if tasks.isEmpty && error == nil && loadError == nil {
                ContentUnavailableView {
                    Label("没有自动任务", systemImage: "clock.arrow.2.circlepath")
                } description: {
                    Text("按周期切换到指定 eSIM 配置并发送短信、拨打电话或注册网络，用来保持号码有效。")
                } actions: {
                    Button("新建任务") { editing = newTask() }
                        .vonekoButton(prominent: true)
                }
            }
        }
        .navigationTitle("自动任务")
        .navigationSubtitle(tasks.isEmpty ? "" : String(localized: "\(tasks.filter(\.enabled).count) 个已启用"))
        .navigationDestination(for: Int64.self) { id in
            if let task = tasks.first(where: { $0.id == id }) {
                TaskDetailView(
                    task: task,
                    runs: runs.filter { $0.taskId == id },
                    onEdit: { editing = task },
                    onRun: { await run(task) },
                    onDelete: {
                        await delete(task)
                        path = NavigationPath()
                    }
                )
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    editing = newTask()
                } label: {
                    Label("新建任务", systemImage: "plus")
                }
                .keyboardShortcut("n")
                .disabled(model.devices.isEmpty)
            }
            RefreshToolbarItem { await reload() }
        }
        .sheet(item: $editing) { task in
            TaskEditor(task: task) { saved in
                if let index = tasks.firstIndex(where: { $0.id == saved.id }) {
                    tasks[index] = saved
                } else {
                    tasks.append(saved)
                }
            }
        }
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private func newTask() -> AutomaticTask {
        let today = Date.now.formatted(.iso8601.year().month().day())
        var task = AutomaticTask(startDate: today)
        task.id = 0
        task.deviceId = model.devices.first?.id ?? ""
        return task
    }

    private func reload() async {
        do {
            tasks = try await model.client.automaticTasks().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            runs = try await model.client.automaticTaskRuns(limit: 100).runs ?? []
            loadError = nil
        } catch {
            loadError = error.userMessage
        }
    }

    private func run(_ task: AutomaticTask) async {
        do {
            let run = try await model.client.runAutomaticTask(id: task.id)
            runs.insert(run, at: 0)
            error = nil
        } catch {
            self.error = error.userMessage
        }
    }

    private func delete(_ task: AutomaticTask) async {
        do {
            try await model.client.deleteAutomaticTask(id: task.id)
            tasks.removeAll { $0.id == task.id }
            error = nil
        } catch {
            self.error = error.userMessage
        }
    }
}

extension AutomaticTask {
    var kind: TaskKind? { TaskKind(rawValue: taskType) }

    var scheduleText: String {
        intervalDays == 1
            ? String(localized: "每天 \(runTime)")
            : String(localized: "每 \(intervalDays) 天 \(runTime)")
    }
}

private struct TaskRow: View {
    let task: AutomaticTask
    let device: Device?

    var body: some View {
        ItemRow(
            title: task.name,
            subtitle: [device?.name ?? task.deviceId, task.scheduleText].joined(separator: " · "),
            systemImage: task.kind?.systemImage ?? "questionmark",
            color: task.kind?.color ?? .gray,
            active: task.enabled
        ) {
            VStack(alignment: .trailing, spacing: 4) {
                if !task.enabled {
                    StatusChip(title: "已停用", status: .neutral)
                } else {
                    TaskRunStatus.chip(task.lastStatus)
                    if let next = task.nextRun {
                        Text("下次 \(Text(next, format: .relative(presentation: .named)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct TaskDetailView: View {
    @Environment(AppModel.self) private var model
    let task: AutomaticTask
    let runs: [AutomaticTaskRun]
    let onEdit: () -> Void
    let onRun: () async -> Void
    let onDelete: () async -> Void
    @State private var confirmDelete = false
    @State private var running = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    IconTile(
                        systemImage: task.kind?.systemImage ?? "questionmark",
                        color: task.enabled ? task.kind?.color ?? .gray : .gray,
                        size: 44
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text(task.name).font(.title3.weight(.semibold)).lineLimit(1)
                        Text(task.kind?.title ?? LocalizedStringKey(task.taskType)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing, spacing: 4) {
                        TaskRunStatus.chip(task.lastStatus)
                        if let next = task.nextRun, task.enabled {
                            Text("下次 \(Text(next, format: .relative(presentation: .named)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
                if let error = task.lastError, !error.isEmpty {
                    Banner(message: error)
                }
            }
            Section("任务") {
                LabeledContent("设备", value: model.device(id: task.deviceId)?.name ?? task.deviceId)
                MaskedIdentifier(label: "配置 ICCID", value: task.profileIccid)
                LabeledContent("网络", value: task.environment == "vowifi" ? "VoWiFi" : String(localized: "蜂窝直连"))
                if let phone = task.payload.phone, !phone.isEmpty {
                    LabeledContent("号码", value: phone)
                }
                if let message = task.payload.message, !message.isEmpty {
                    LabeledContent("内容", value: message)
                }
                if let seconds = task.payload.durationSeconds, task.kind == .call {
                    LabeledContent("自动挂断", value: String(localized: "\(seconds) 秒后"))
                }
            }
            Section("计划") {
                LabeledContent("周期", value: task.scheduleText)
                LabeledContent("时区", value: task.timezone)
                if let next = task.nextRun, task.enabled {
                    LabeledContent("下次运行") { Text(next, format: .dateTime) }
                }
                if let last = task.lastRun {
                    LabeledContent("上次运行") { Text(last, format: .dateTime) }
                }
                LabeledContent("失败重试", value: String(localized: "\(task.retryCount) 次"))
                LabeledContent("完成后切回原配置", value: task.revertProfile ? String(localized: "是") : String(localized: "否"))
                LabeledContent("通知结果", value: task.notify ? String(localized: "是") : String(localized: "否"))
            }
            Section("运行记录") {
                if runs.isEmpty {
                    EmptyRow(title: "暂无记录", systemImage: "clock")
                }
                ForEach(runs) { run in
                    RunRow(run: run)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(task.name)
        .navigationSubtitle(task.enabled ? task.scheduleText : String(localized: "已停用"))
        .toolbar {
            ToolbarItem {
                Button {
                    running = true
                    Task {
                        await onRun()
                        running = false
                    }
                } label: {
                    Label("立即运行", systemImage: "play.fill")
                }
                .disabled(running)
                .help("立即排队运行一次，不影响下次计划时间")
            }
            ToolbarItem {
                Button(action: onEdit) { Label("编辑", systemImage: "pencil") }
            }
            ToolbarItem {
                Button(role: .destructive) { confirmDelete = true } label: { Label("删除", systemImage: "trash") }
            }
        }
        .confirmationDialog("删除“\(task.name)”？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { Task { await onDelete() } }
        }
    }
}

private struct RunRow: View {
    let run: AutomaticTaskRun

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TaskRunStatus.chip(run.status)
                if run.attempts > 1 {
                    Text("第 \(run.attempts) 次尝试").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let date = run.finished ?? run.scheduled {
                    Text(date, format: .dateTime.month().day().hour().minute()).foregroundStyle(.secondary)
                }
            }
            if let error = run.error, !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            } else if let output = run.output, !output.isEmpty {
                Text(output).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }
}

// MARK: Editor

private struct TaskEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var task: AutomaticTask
    let onSaved: (AutomaticTask) -> Void
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $task.name, prompt: Text("每月保号短信"))
                    Toggle("启用", isOn: $task.enabled)
                }
                Section("在哪里运行") {
                    DeviceProfileFields(deviceID: $task.deviceId, iccid: $task.profileIccid, aid: $task.profileAid)
                    Picker("网络", selection: $task.environment) {
                        Text("VoWiFi").tag("vowifi")
                        Text("蜂窝直连").tag("cellular")
                    }
                    .disabled(kind.requiresCellular)
                }
                Section("做什么") {
                    Picker("操作", selection: kindBinding) {
                        ForEach(availableKinds) { kind in
                            Label(kind.title, systemImage: kind.systemImage).tag(kind)
                        }
                    }
                    switch kind {
                    case .sms:
                        TextField("号码", text: payload(\.phone), prompt: Text("+44…"))
                        TextField("内容", text: payload(\.message), axis: .vertical)
                            .lineLimit(2...5)
                        Text(SMSLength.describe(task.payload.message ?? "")).font(.caption).foregroundStyle(.secondary)
                    case .call:
                        Label("已不再支持拨打电话，此任务不会运行。请改用其他操作，或删除此任务。", systemImage: "phone.down.fill")
                            .foregroundStyle(.secondary)
                        TextField("号码", text: payload(\.phone), prompt: Text("+44…"))
                        Stepper(value: durationBinding, in: 1...600, step: 5) {
                            LabeledContent("自动挂断", value: String(localized: "\(task.payload.durationSeconds ?? 10) 秒后"))
                        }
                    case .cellularAttach:
                        Text("注册到蜂窝网络后断开，不产生费用。").foregroundStyle(.secondary)
                    case .publicIP:
                        Text("连接蜂窝数据并记录出口公网 IP，会产生少量流量。").foregroundStyle(.secondary)
                    }
                }
                Section("计划") {
                    Stepper(value: $task.intervalDays, in: 1...365) {
                        LabeledContent("间隔", value: String(localized: "\(task.intervalDays) 天"))
                    }
                    DatePicker("开始日期", selection: startDate, displayedComponents: .date)
                    DatePicker("运行时间", selection: runTime, displayedComponents: .hourAndMinute)
                    LabeledContent("时区", value: task.timezone)
                    Stepper(value: $task.retryCount, in: 0...10) {
                        LabeledContent("失败重试", value: String(localized: "\(task.retryCount) 次"))
                    }
                    Toggle("完成后切回原配置", isOn: $task.revertProfile)
                    Toggle("通过通知渠道发送结果", isOn: $task.notify)
                }
                if let error {
                    Section {
                        Banner(message: error)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(task.id == 0 ? "新建自动任务" : "编辑自动任务")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "正在保存…" : "保存") { Task { await save() } }
                        .disabled(saving || !valid)
                }
            }
        }
        .frame(minWidth: 480, minHeight: 600)
    }

    private var kind: TaskKind { task.kind ?? .sms }

    private var availableKinds: [TaskKind] {
        let developer = model.system?.developer == true
        let reader = model.device(id: task.deviceId)?.deviceType == "usb_sim_reader"
        return TaskKind.allCases.filter { kind in
            if kind == .publicIP && !developer { return false }
            if reader && kind.requiresCellular { return false }
            // The daemon no longer places calls; old call tasks stay visible
            // so they can be changed to something else or deleted.
            if kind == .call && self.kind != .call { return false }
            return true
        }
    }

    private var kindBinding: Binding<TaskKind> {
        Binding(get: { kind }, set: { new in
            task.taskType = new.rawValue
            if new.requiresCellular { task.environment = "cellular" }
            if new == .call && task.payload.durationSeconds == nil { task.payload.durationSeconds = 10 }
        })
    }

    private func payload(_ key: WritableKeyPath<AutomaticTaskPayload, String?>) -> Binding<String> {
        Binding(get: { task.payload[keyPath: key] ?? "" }, set: { task.payload[keyPath: key] = $0 })
    }

    private var durationBinding: Binding<Int> {
        Binding(get: { task.payload.durationSeconds ?? 10 }, set: { task.payload.durationSeconds = $0 })
    }

    private var startDate: Binding<Date> {
        Binding(
            get: { Self.dayFormat.date(from: task.startDate) ?? .now },
            set: { task.startDate = Self.dayFormat.string(from: $0) }
        )
    }

    private var runTime: Binding<Date> {
        Binding(
            get: { Self.timeFormat.date(from: task.runTime) ?? .now },
            set: { task.runTime = Self.timeFormat.string(from: $0) }
        )
    }

    private static let dayFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let timeFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private var valid: Bool {
        guard !task.name.trimmingCharacters(in: .whitespaces).isEmpty, !task.deviceId.isEmpty, !task.profileIccid.isEmpty else {
            return false
        }
        switch kind {
        case .sms:
            return !(task.payload.phone ?? "").isEmpty && !(task.payload.message ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        case .call:
            return !(task.payload.phone ?? "").isEmpty
        case .cellularAttach, .publicIP:
            return true
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        var request = task
        // Only the active task type's payload fields are meaningful.
        switch kind {
        case .sms: request.payload.durationSeconds = nil
        case .call: request.payload.message = nil
        case .cellularAttach, .publicIP: request.payload = AutomaticTaskPayload()
        }
        do {
            onSaved(try await model.client.saveAutomaticTask(request))
            dismiss()
        } catch {
            self.error = error.userMessage
        }
    }
}
