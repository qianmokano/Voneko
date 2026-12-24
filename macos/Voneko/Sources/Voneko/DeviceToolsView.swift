import SwiftUI
import VonekoKit

/// Shortcuts to the per-device tools, shown under the device header.
struct DeviceToolGrid: View {
    let open: (DeviceTool) -> Void

    var body: some View {
        // Buttons, not NavigationLinks: inside a grouped Form every link would
        // get its own row chevron.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
            ForEach(DeviceTool.allCases) { tool in
                Button {
                    open(tool)
                } label: {
                    ToolTile(tool: tool)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 2)
    }
}

enum DeviceTool: CaseIterable, Identifiable, Hashable {
    case configuration, radio, card, e911, at, ussd

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .configuration: "设备配置"
        case .radio: "网络与运营商"
        case .card: "SIM 卡设置"
        case .e911: "E911 紧急地址"
        case .at: "AT 控制台"
        case .ussd: "USSD"
        }
    }

    var systemImage: String {
        switch self {
        case .configuration: "slider.horizontal.3"
        case .radio: "antenna.radiowaves.left.and.right"
        case .card: "simcard"
        case .e911: "staroflife.fill"
        case .at: "terminal"
        case .ussd: "number"
        }
    }

    var color: Color {
        switch self {
        case .configuration: .gray
        case .radio: .green
        case .card: .orange
        case .e911: .red
        case .at: Color(white: 0.3)
        case .ussd: .purple
        }
    }

    @MainActor @ViewBuilder
    func destination(_ device: Device) -> some View {
        switch self {
        case .configuration: DeviceConfigView(device: device)
        case .radio: RadioView(device: device)
        case .card: CardSettingsView(device: device)
        case .e911: E911View(device: device)
        case .at: ATConsoleView(device: device)
        case .ussd: USSDView(device: device)
        }
    }
}

private struct ToolTile: View {
    let tool: DeviceTool

    var body: some View {
        VStack(spacing: 6) {
            IconTile(systemImage: tool.systemImage, color: tool.color, size: 30)
            Text(tool.title)
                .font(.caption)
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .modifier(HoverHighlight(cornerRadius: 10))
    }
}

/// Above a console's input: why it is disabled while the modem is unplugged.
private struct MissingDeviceNote: View {
    let device: Device

    var body: some View {
        if device.isMissing {
            Label("模组未连接，暂时不能发送。", systemImage: "cable.connector")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: AT console

private struct ATTranscriptEntry: Identifiable {
    let id = UUID()
    let command: String
    var reply: ATReply?
    var error: String?
}

struct ATConsoleView: View {
    @Environment(AppModel.self) private var model
    let device: Device

    @State private var entries: [ATTranscriptEntry] = []
    @State private var command = ""
    @State private var running = false
    @State private var history: [String] = []
    @State private var historyIndex: Int?
    /// A command the daemon refused as disruptive, waiting for confirmation.
    @State private var unsafeCommand: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List(entries) { entry in
                    ATEntryView(entry: entry).id(entry.id)
                }
                .listStyle(.plain)
                .font(.system(.callout, design: .monospaced))
                .onChange(of: entries.last?.id) { _, last in
                    if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
                }
                .overlay {
                    if entries.isEmpty {
                        ContentUnavailableView(
                            "AT 控制台",
                            systemImage: "terminal",
                            description: Text("直接向模组发送 AT 命令。会中断连接的命令（如重启、切换飞行模式）需要再次确认。")
                        )
                    }
                }
            }

            MissingDeviceNote(device: device)
            HStack(spacing: 8) {
                TextField("AT 命令", text: $command, prompt: Text("AT+CSQ"))
                    .textFieldStyle(.plain)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit { run(command) }
                    .onKeyPress(.upArrow) { recall(-1) }
                    .onKeyPress(.downArrow) { recall(1) }
                    .disabled(running || device.isMissing)
                if running {
                    ProgressView().controlSize(.small)
                }
                Button("发送") { run(command) }
                    .vonekoButton(prominent: true)
                    .disabled(running || device.isMissing || command.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(10)
            .vonekoGlass(cornerRadius: 20)
            .padding(12)
        }
        .navigationTitle("AT 控制台")
        .navigationSubtitle(device.name)
        .toolbar {
            ToolbarItem {
                Button {
                    entries = []
                } label: {
                    Label("清除", systemImage: "trash")
                }
                .disabled(entries.isEmpty)
            }
        }
        .confirmationDialog(
            "此命令可能中断设备连接",
            isPresented: Binding(get: { unsafeCommand != nil }, set: { if !$0 { unsafeCommand = nil } }),
            presenting: unsafeCommand
        ) { pending in
            Button("仍然发送", role: .destructive) { run(pending, force: true) }
        } message: { pending in
            Text("“\(pending)” 可能会重启模组、切换射频或改变网络配置，正在进行的通话、短信和数据连接会受到影响。")
        }
        .onAppear { focused = true }
    }

    private func run(_ raw: String, force: Bool = false) {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !running else { return }
        if history.last != text { history.append(text) }
        historyIndex = nil
        command = ""
        running = true
        Task {
            defer {
                running = false
                focused = true
            }
            var entry = ATTranscriptEntry(command: text)
            do {
                entry.reply = try await model.client.executeAT(deviceID: device.id, command: text, force: force)
            } catch VonekoError.api(_, "unsafe_at_command", _) {
                unsafeCommand = text
                return
            } catch {
                entry.error = error.userMessage
            }
            entries.append(entry)
        }
    }

    private func recall(_ step: Int) -> KeyPress.Result {
        guard !history.isEmpty else { return .ignored }
        let next = (historyIndex ?? history.count) + step
        if next >= history.count {
            historyIndex = nil
            command = ""
        } else {
            historyIndex = max(0, next)
            command = history[historyIndex!]
        }
        return .handled
    }
}

private struct ATEntryView: View {
    let entry: ATTranscriptEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("›").foregroundStyle(.secondary)
                Text(entry.command).fontWeight(.semibold)
                Spacer()
                if let ms = entry.reply?.durationMs, ms > 0 {
                    Text("\(ms) ms").font(.caption).foregroundStyle(.tertiary)
                }
            }
            if let error = entry.error {
                Text(error).foregroundStyle(.red)
            }
            if let reply = entry.reply {
                let body = reply.lines
                if !body.isEmpty {
                    Text(body)
                }
                if let final = reply.final {
                    Text(final).foregroundStyle(reply.succeeded ? .green : .red)
                }
                ForEach(Array((reply.urcs ?? []).enumerated()), id: \.offset) { _, urc in
                    Text(urc).foregroundStyle(.orange)
                }
            }
        }
        .textSelection(.enabled)
        .padding(.vertical, 2)
    }
}

// MARK: USSD

private struct USSDExchange: Identifiable {
    enum Role { case user, network, failure }
    let id = UUID()
    let role: Role
    let text: String
}

struct USSDView: View {
    @Environment(AppModel.self) private var model
    let device: Device

    @State private var exchanges: [USSDExchange] = []
    @State private var input = ""
    @State private var sessionID: String?
    @State private var waiting = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(exchanges) { exchange in
                            USSDBubble(exchange: exchange).id(exchange.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: exchanges.last?.id) { _, last in
                    if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
                }
                .overlay {
                    if exchanges.isEmpty {
                        ContentUnavailableView(
                            "USSD",
                            systemImage: "number.square",
                            description: Text("输入运营商的 USSD 代码，例如 *100#。菜单式会话会保持打开，直接回复选项即可。")
                        )
                    }
                }
            }

            MissingDeviceNote(device: device)
            HStack(spacing: 8) {
                TextField(sessionID == nil ? "USSD 代码" : "回复", text: $input, prompt: Text(sessionID == nil ? "*100#" : "1"))
                    .textFieldStyle(.plain)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit(submit)
                    .disabled(waiting || device.isMissing)
                if waiting {
                    ProgressView().controlSize(.small)
                }
                if sessionID != nil {
                    Button("结束会话", role: .destructive) { Task { await cancel() } }
                        .vonekoButton()
                        .disabled(waiting)
                }
                Button(sessionID == nil ? "拨打" : "回复", action: submit)
                    .vonekoButton(prominent: true)
                    .disabled(waiting || device.isMissing || input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(10)
            .vonekoGlass(cornerRadius: 20)
            .padding(12)
        }
        .navigationTitle("USSD")
        .navigationSubtitle(sessionID == nil ? device.name : String(localized: "会话进行中"))
        .toolbar {
            ToolbarItem {
                Button {
                    exchanges = []
                } label: {
                    Label("清除", systemImage: "trash")
                }
                .disabled(exchanges.isEmpty || waiting)
            }
        }
        .onAppear { focused = true }
        .onDisappear {
            // Leaving with a menu open would keep the network session alive.
            if let sessionID {
                let client = model.client, deviceID = device.id
                Task { try? await client.cancelUSSD(deviceID: deviceID, sessionID: sessionID) }
            }
        }
    }

    private func submit() {
        let text = input.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !waiting else { return }
        input = ""
        exchanges.append(USSDExchange(role: .user, text: text))
        waiting = true
        Task {
            defer {
                waiting = false
                focused = true
            }
            do {
                let reply: USSDReply
                if let sessionID {
                    reply = try await model.client.continueUSSD(deviceID: device.id, sessionID: sessionID, input: text)
                } else {
                    reply = try await model.client.startUSSD(deviceID: device.id, command: text)
                }
                let message = reply.result.text?.trimmingCharacters(in: .whitespacesAndNewlines)
                exchanges.append(USSDExchange(
                    role: .network,
                    text: (message?.isEmpty == false ? message : reply.result.raw) ?? String(localized: "（无内容）")
                ))
                sessionID = reply.awaitingInput ? reply.sessionId : nil
            } catch {
                exchanges.append(USSDExchange(role: .failure, text: error.userMessage))
                sessionID = nil
            }
        }
    }

    private func cancel() async {
        guard let id = sessionID else { return }
        sessionID = nil
        do {
            try await model.client.cancelUSSD(deviceID: device.id, sessionID: id)
            exchanges.append(USSDExchange(role: .failure, text: String(localized: "会话已结束")))
        } catch {
            exchanges.append(USSDExchange(role: .failure, text: error.userMessage))
        }
    }
}

private struct USSDBubble: View {
    let exchange: USSDExchange

    var body: some View {
        HStack {
            if exchange.role == .user { Spacer(minLength: 60) }
            Text(exchange.text)
                .font(exchange.role == .user ? .system(.body, design: .monospaced) : .body)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .foregroundStyle(foreground)
                .background(background, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            if exchange.role != .user { Spacer(minLength: 60) }
        }
    }

    private var foreground: Color {
        switch exchange.role {
        case .user: .white
        case .network: .primary
        case .failure: .secondary
        }
    }

    private var background: AnyShapeStyle {
        switch exchange.role {
        case .user: AnyShapeStyle(Color.accentColor)
        case .network: AnyShapeStyle(.fill.secondary)
        case .failure: AnyShapeStyle(.clear)
        }
    }
}
