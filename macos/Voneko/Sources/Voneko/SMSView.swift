import SwiftUI
import VonekoKit

struct SMSView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: NavigationPath
    @State private var search = ""
    @State private var composing = false

    var body: some View {
        List {
            ForEach(filtered) { contact in
                NavigationLink(value: contact) {
                    ConversationRow(contact: contact, showDevice: model.devices.count > 1)
                }
            }
        }
        .listStyle(.inset)
        .overlay {
            if model.smsContacts.isEmpty {
                ContentUnavailableView("没有短信", systemImage: "message", description: Text("收到或发出的短信会显示在这里。"))
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: Text("搜索号码或内容"))
        .navigationTitle("短信")
        .onChange(of: model.openSMSContact, initial: true) {
            guard let id = model.openSMSContact else { return }
            if let contact = model.smsContacts.first(where: { $0.id == id }) { path = NavigationPath([contact]) }
            model.openSMSContact = nil
        }
        .navigationSubtitle(model.unreadSMS > 0 ? String(localized: "\(model.unreadSMS) 条未读") : "")
        .toolbar {
            ToolbarItem {
                Button {
                    composing = true
                } label: {
                    Label("新短信", systemImage: "square.and.pencil")
                }
                .keyboardShortcut("n")
                .disabled(model.devices.isEmpty)
            }
            RefreshToolbarItem { await model.refreshSMSContacts() }
        }
        .onChange(of: model.composeSMS, initial: true) {
            guard model.composeSMS else { return }
            composing = true
            model.composeSMS = false
        }
        .navigationDestination(for: SMSContact.self) { contact in
            ThreadView(contact: contact)
        }
        .sheet(isPresented: $composing) {
            ComposeSheet { contact in
                path = NavigationPath([contact])
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refreshSMSContacts()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var filtered: [SMSContact] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return model.smsContacts }
        return model.smsContacts.filter {
            $0.peer.localizedCaseInsensitiveContains(query)
                || ($0.displayName ?? "").localizedCaseInsensitiveContains(query)
                || ($0.lastMessage ?? "").localizedCaseInsensitiveContains(query)
        }
    }
}

extension SMSContact: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct ConversationRow: View {
    let contact: SMSContact
    let showDevice: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ContactAvatar(title: contact.title, peer: contact.peer)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(contact.title).font(.headline).lineLimit(1)
                    Spacer(minLength: 6)
                    if let date = contact.lastDate {
                        Text(date, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(contact.lastMessage ?? "")
                    .font(.subheadline)
                    .foregroundStyle(contact.unreadCount > 0 ? .primary : .secondary)
                    .lineLimit(2)
                if deviceName != nil || contact.unreadCount > 0 {
                    HStack(spacing: 6) {
                        if let deviceName {
                            Text(deviceName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        Spacer(minLength: 0)
                        if contact.unreadCount > 0 {
                            Text(contact.unreadCount, format: .number)
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(Color.accentColor, in: Capsule())
                                .accessibilityLabel(Text("\(contact.unreadCount) 条未读"))
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var deviceName: String? {
        guard showDevice, let name = contact.deviceName, !name.isEmpty else { return nil }
        return name
    }
}

struct ThreadView: View {
    @Environment(AppModel.self) private var model
    let contact: SMSContact
    @State private var messages: [SMSMessage] = []
    @State private var loadError: String?
    @State private var draft = ""
    @State private var sending = false
    @State private var sendStatus: String?
    @State private var confirmDeleteThread = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if let loadError {
                        Banner(message: loadError)
                    }
                    // Identified by message ID: scrollTo finds rows that are
                    // not created yet only through the ForEach's own IDs.
                    ForEach(MessageGrouping.rows(messages)) { row in
                        VStack(spacing: 2) {
                            if let date = row.message.date, row.startsDay {
                                DaySeparator(date: date)
                            }
                            MessageBubble(message: row.message, joinsPrevious: row.joinsPrevious, joinsNext: row.joinsNext)
                                .contextMenu {
                                    Button("拷贝") { copy(row.message.body ?? "") }
                                    Button("删除", role: .destructive) { Task { await delete(row.message) } }
                                }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: messages.last?.id) { _, last in
                if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
            }
        }
        .safeAreaInset(edge: .bottom) { composer }
        .navigationTitle(contact.title)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem {
                Button(role: .destructive) {
                    confirmDeleteThread = true
                } label: {
                    Label("删除会话", systemImage: "trash")
                }
            }
        }
        .confirmationDialog("删除与 \(contact.title) 的全部短信？", isPresented: $confirmDeleteThread) {
            Button("删除会话", role: .destructive) { Task { await deleteThread() } }
        } message: {
            Text("只删除 Voneko 中保存的记录，无法恢复。")
        }
        .task(id: contact.id) {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let name = contact.deviceName, !name.isEmpty { parts.append(name) }
        if let local = contact.localPhone, !local.isEmpty { parts.append(String(localized: "本机 \(Format.mask(local))")) }
        return parts.joined(separator: " · ")
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let sendStatus {
                Text(sendStatus).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
            }
            HStack(alignment: .bottom, spacing: 8) {
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    TextField("短信", text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...6)
                        .onSubmit { Task { await sendDraft() } }
                    if !draft.isEmpty {
                        Text(SMSLength.describe(draft))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .vonekoGlass(cornerRadius: 18)
                Button {
                    Task { await sendDraft() }
                } label: {
                    Image(systemName: sending ? "ellipsis" : "arrow.up")
                        .font(.body.weight(.semibold))
                        .frame(width: 22, height: 22)
                }
                .vonekoButton(prominent: true)
                .buttonBorderShape(.circle)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func load() async {
        do {
            messages = try await model.client.smsThread(contact)
            loadError = nil
        } catch is CancellationError {
        } catch {
            loadError = error.userMessage
        }
    }

    private func sendDraft() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true
        defer { sending = false }
        do {
            let result = try await model.client.sendSMS(SMSSendRequest(deviceId: contact.deviceId, phone: contact.peer, message: text))
            draft = ""
            sendStatus = SMSOutcome.describe(result)
            await load()
            await model.refreshSMSContacts()
        } catch {
            sendStatus = error.userMessage
        }
    }

    private func delete(_ message: SMSMessage) async {
        do {
            try await model.client.deleteSMS(id: message.id)
            messages.removeAll { $0.id == message.id }
            await model.refreshSMSContacts()
        } catch {
            loadError = error.userMessage
        }
    }

    private func deleteThread() async {
        do {
            try await model.client.deleteSMSThread(contact)
            await model.refreshSMSContacts()
            dismiss()
        } catch {
            loadError = error.userMessage
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Consecutive messages in the same direction within a few minutes form a
/// group: tighter spacing, joined corners, one timestamp at the end.
enum MessageGrouping {
    static let window: TimeInterval = 5 * 60

    struct Row: Identifiable {
        let message: SMSMessage
        let startsDay: Bool
        let joinsPrevious: Bool
        let joinsNext: Bool

        var id: SMSMessage.ID { message.id }
    }

    static func rows(_ messages: [SMSMessage]) -> [Row] {
        messages.indices.map { index in
            let message = messages[index]
            let previous = index > 0 ? messages[index - 1] : nil
            let next = index + 1 < messages.count ? messages[index + 1] : nil
            return Row(
                message: message,
                startsDay: !sameDay(previous, message),
                joinsPrevious: joins(previous, message),
                joinsNext: joins(message, next)
            )
        }
    }

    static func joins(_ first: SMSMessage?, _ second: SMSMessage?) -> Bool {
        guard let first, let second, first.isOutgoing == second.isOutgoing,
              let a = first.date, let b = second.date, sameDay(first, second)
        else { return false }
        return b.timeIntervalSince(a) < window
    }

    static func sameDay(_ first: SMSMessage?, _ second: SMSMessage?) -> Bool {
        guard let a = first?.date, let b = second?.date else { return false }
        return Calendar.current.isDate(a, inSameDayAs: b)
    }
}

struct DaySeparator: View {
    let date: Date

    var body: some View {
        Text(label)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
            .padding(.bottom, 6)
    }

    private var label: String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "今天 \(time)") }
        if calendar.isDateInYesterday(date) { return String(localized: "昨天 \(time)") }
        return date.formatted(.dateTime.month().day().weekday().hour().minute())
    }
}

struct MessageBubble: View {
    let message: SMSMessage
    var joinsPrevious = false
    var joinsNext = false

    var body: some View {
        HStack {
            if message.isOutgoing { Spacer(minLength: 60) }
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
                Group {
                    if message.decodeStatus == "failed" {
                        Label("无法解码此短信", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    } else {
                        Text(message.body ?? "")
                    }
                }
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .foregroundStyle(message.isOutgoing ? .white : .primary)
                .background(
                    message.isOutgoing ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.fill.secondary),
                    in: shape
                )
                // A message that did not go through says so even inside a group.
                if !joinsNext || (message.isOutgoing && SMSOutcome.needsAttention(message)) {
                    HStack(spacing: 4) {
                        if let date = message.date {
                            Text(date, format: .dateTime.hour().minute())
                        }
                        if message.isOutgoing, let state = SMSOutcome.deliveryLabel(message) {
                            Text("· \(state)")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 6)
                }
            }
            if !message.isOutgoing { Spacer(minLength: 60) }
        }
        .padding(.top, joinsPrevious ? 0 : 4)
    }

    /// Corners on the sender's side tighten where the bubble joins its neighbours.
    private var shape: UnevenRoundedRectangle {
        let large: CGFloat = 17
        let small: CGFloat = 5
        let top = joinsPrevious ? small : large
        let bottom = joinsNext ? small : large
        return message.isOutgoing
            ? UnevenRoundedRectangle(topLeadingRadius: large, bottomLeadingRadius: large, bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
            : UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: large, topTrailingRadius: large, style: .continuous)
    }
}

struct ComposeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let initialDeviceID: Device.ID?
    let onSent: (SMSContact) -> Void
    @State private var deviceID: String = ""
    @State private var phone = ""
    @State private var text = ""
    @State private var sending = false
    @State private var error: String?

    init(initialDeviceID: Device.ID? = nil, onSent: @escaping (SMSContact) -> Void) {
        self.initialDeviceID = initialDeviceID
        self.onSent = onSent
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("发送设备", selection: $deviceID) {
                    ForEach(model.devices) { device in
                        Text("\(device.name) · \(device.operatorName)").tag(device.id)
                    }
                }
                TextField("收件人号码", text: $phone)
                    .textContentType(.telephoneNumber)
                TextField("内容", text: $text, axis: .vertical)
                    .lineLimit(4...10)
                if !text.isEmpty {
                    Text(SMSLength.describe(text)).font(.caption).foregroundStyle(.secondary)
                }
                if let error {
                    Banner(message: error)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("新短信")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "正在发送…" : "发送") { Task { await send() } }
                        .disabled(!canSend)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 360)
        .onAppear {
            guard deviceID.isEmpty else { return }
            deviceID = initialDeviceID ?? model.devices.first(where: \.healthy)?.id ?? model.devices.first?.id ?? ""
        }
    }

    private var canSend: Bool {
        !sending && !deviceID.isEmpty
            && !phone.trimmingCharacters(in: .whitespaces).isEmpty
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() async {
        sending = true
        defer { sending = false }
        let number = phone.trimmingCharacters(in: .whitespaces)
        do {
            let result = try await model.client.sendSMS(SMSSendRequest(deviceId: deviceID, phone: number, message: text))
            guard result.accepted else {
                error = SMSOutcome.describe(result)
                return
            }
            await model.refreshSMSContacts()
            let contact = model.smsContacts.first { $0.deviceId == deviceID && $0.peer == number }
            dismiss()
            if let contact { onSent(contact) }
        } catch {
            self.error = error.userMessage
        }
    }
}

enum SMSOutcome {
    static func describe(_ result: SMSSendResult) -> String {
        let via = result.transport == "ims" ? String(localized: "经 IMS") : String(localized: "经蜂窝网络")
        switch result.outcome {
        case "delivered": return String(localized: "已送达（\(via)）")
        case "accepted_unconfirmed": return String(localized: "已提交，未收到送达回执（\(via)）")
        case "partial":
            return String(localized: "部分发送：\(result.partsAccepted ?? 0)/\(result.partsTotal ?? 0) 段被接受")
        default: return result.warning ?? String(localized: "发送失败")
        }
    }

    private static func state(_ message: SMSMessage) -> String? {
        [message.deliveryState, message.status].compactMap { $0 }.first { !$0.isEmpty && $0 != "unknown" }
    }

    /// The message was not, or not fully, sent.
    static func needsAttention(_ message: SMSMessage) -> Bool {
        switch state(message) {
        case "partially_accepted_by_modem", "region_blocked", "failed", "rejected_by_modem", "setup_failed": true
        default: false
        }
    }

    static func deliveryLabel(_ message: SMSMessage) -> String? {
        switch state(message) {
        case "delivered": return String(localized: "已送达")
        case "accepted_by_modem", "accepted_by_ims", "unconfirmed_without_reference", "reference_returned_without_final":
            return String(localized: "已发送")
        case "partially_accepted_by_modem": return String(localized: "部分发送")
        case "region_blocked": return String(localized: "地区受限")
        case "failed", "rejected_by_modem", "setup_failed": return String(localized: "发送失败")
        default: return nil
        }
    }
}

