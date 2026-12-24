import SwiftUI
import VonekoKit
import WebKit

/// Registers the emergency (E911) address US carriers require before they
/// allow Wi-Fi Calling. Works with the device's active SIM.
struct E911View: View {
    @Environment(AppModel.self) private var model
    let device: Device

    @State private var session: E911Session?
    @State private var opening = false
    @State private var busy = false
    @State private var error: String?
    @State private var notUS = false
    @State private var address = E911Address()
    @State private var candidates: [E911Candidate] = []
    @State private var chosen: Int?
    @State private var termsAccepted = false
    @State private var portalHTML: PortalPage?

    var body: some View {
        Form {
            if notUS {
                Section {
                    Label("E911 地址只适用于美国运营商的 SIM 卡。", systemImage: "info.circle").foregroundStyle(.secondary)
                }
            }
            DeviceMissingSection(device: device)
            MessageSection(error: $error)
            if session == nil && !notUS {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        IconTile(systemImage: DeviceTool.e911.systemImage, color: DeviceTool.e911.color, size: 34)
                        Text("美国运营商要求先登记紧急呼叫地址，才会开通 Wi-Fi 通话。Voneko 会用 SIM 卡向运营商认证并读取当前登记的地址。")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        if opening { ProgressView().controlSize(.small) }
                        Spacer()
                        Button(opening ? "正在连接运营商…" : "连接运营商") { Task { await open() } }
                            .vonekoButton(prominent: true)
                            .disabled(opening || device.isMissing)
                    }
                }
            }
            if let session {
                carrierSection(session)
                if session.id != nil, session.carrier.method == "att_nsds" {
                    addressSection
                    if !candidates.isEmpty { candidatesSection(session) }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("E911 紧急地址")
        .navigationSubtitle(device.name)
        .sheet(item: $portalHTML) { page in
            NavigationStack {
                CarrierPortalView(html: page.html)
                    .navigationTitle(session?.carrier.name ?? "")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                portalHTML = nil
                                Task { await refresh() }
                            }
                        }
                    }
            }
            .frame(minWidth: 760, minHeight: 620)
        }
        .onDisappear {
            if let id = session?.id {
                let client = model.client, deviceID = device.id
                Task { try? await client.closeE911(deviceID: deviceID, session: id) }
            }
        }
    }

    @ViewBuilder
    private func carrierSection(_ session: E911Session) -> some View {
        Section {
            LabeledContent("运营商", value: session.carrier.name)
            if let status = session.status {
                LabeledContent("登记地址") {
                    if let current = status.address {
                        Text(current.singleLine).multilineTextAlignment(.trailing).textSelection(.enabled)
                    } else {
                        Text("未登记").foregroundStyle(.secondary)
                    }
                }
                LabeledContent("状态") {
                    if status.confirmed == true {
                        Label("运营商已确认", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    } else {
                        Text(status.addressStatus ?? String(localized: "未确认")).foregroundStyle(.orange)
                    }
                }
                if status.wifiCalling == true {
                    LabeledContent("Wi-Fi 通话", value: String(localized: "已开通"))
                }
            }
            if let setupError = session.setupError {
                Text(setupError).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if let help = session.carrier.helpUrl.flatMap(URL.init(string:)) {
                    Link("帮助", destination: help)
                }
                if session.id == nil, let portal = session.carrier.portalUrl.flatMap(URL.init(string:)) {
                    Link("在运营商网站登记", destination: portal)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if session.id != nil {
                    Button("刷新") { Task { await refresh() } }.disabled(busy)
                }
                if session.portalAvailable == true {
                    Button("打开运营商页面") { Task { await openPortal() } }
                        .vonekoButton(prominent: true)
                        .disabled(busy)
                }
            }
            if session.reconnectScheduled == true {
                Text("已确认，VoWiFi 正在重新连接以开通 Wi-Fi 通话。").font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text("运营商")
        } footer: {
            if session.carrier.verified == false {
                Text("此运营商的登记流程尚未用真实 SIM 验证过。").foregroundStyle(.secondary)
            }
        }
    }

    private var addressSection: some View {
        Section {
            TextField("街道", text: $address.street, prompt: Text("1 Main St"))
            TextField("单元/门牌", text: $address.unit, prompt: Text("可选"))
            TextField("城市", text: $address.city)
            TextField("州", text: $address.state, prompt: Text("CA"))
            TextField("邮编", text: $address.zip, prompt: Text("94016"))
            HStack {
                Spacer()
                Button("核验地址") { Task { await verify() } }
                    .disabled(busy || address.street.isEmpty || address.city.isEmpty || address.state.count != 2 || address.zip.count < 5)
            }
        } header: {
            Text("更新地址")
        } footer: {
            Text("运营商会核验地址并给出标准写法，确认后才会提交。").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func candidatesSection(_ session: E911Session) -> some View {
        Section("运营商建议的地址") {
            Picker("地址", selection: $chosen) {
                ForEach(Array(candidates.enumerated()), id: \.offset) { index, candidate in
                    Text(candidate.address.singleLine + (candidate.match == true ? " ✓" : "")).tag(Optional(index))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if let terms = session.terms, !terms.isEmpty {
                ScrollView {
                    Text(terms).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                Toggle("我已阅读并同意运营商的紧急呼叫条款", isOn: $termsAccepted)
            }
            HStack {
                Spacer()
                Button("提交给运营商") { Task { await submit() } }
                    .vonekoButton(prominent: true)
                    .disabled(busy || chosen == nil || (session.terms?.isEmpty == false && !termsAccepted))
            }
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await action()
            error = nil
        } catch VonekoError.api(_, "e911_expired", _) {
            session = nil
            error = String(localized: "运营商会话已过期，请重新连接。")
        } catch {
            self.error = error.userMessage
        }
    }

    private func open() async {
        opening = true
        defer { opening = false }
        do {
            session = try await model.client.openE911(deviceID: device.id)
            if let current = session?.status?.address { address = current }
            error = nil
        } catch VonekoError.api(_, "e911_not_us", _) {
            notUS = true
            error = nil
        } catch {
            self.error = error.userMessage
        }
    }

    private func refresh() async {
        guard let id = session?.id else { return }
        await perform { session = try await model.client.refreshE911(deviceID: device.id, session: id) }
    }

    private func verify() async {
        guard let id = session?.id else { return }
        await perform {
            candidates = try await model.client.verifyE911(deviceID: device.id, session: id, address: address)
            chosen = candidates.firstIndex { $0.match == true } ?? (candidates.isEmpty ? nil : 0)
            if candidates.isEmpty { error = String(localized: "运营商没有找到这个地址。") }
        }
    }

    private func submit() async {
        guard let id = session?.id, let chosen else { return }
        await perform {
            session = try await model.client.submitE911(deviceID: device.id, session: id, candidateIndex: chosen, termsAccepted: termsAccepted)
            candidates = []
        }
    }

    private func openPortal() async {
        guard let id = session?.id else { return }
        await perform { portalHTML = PortalPage(html: try await model.client.e911PortalPage(deviceID: device.id, session: id)) }
    }
}

struct PortalPage: Identifiable {
    let id = UUID()
    let html: String
}

/// Shows the daemon's hand-off page, which forwards to the carrier's own
/// registration form. Nothing is persisted.
struct CarrierPortalView: NSViewRepresentable {
    let html: String

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.loadHTMLString(html, baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}
}
