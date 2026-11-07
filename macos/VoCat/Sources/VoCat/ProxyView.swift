import SwiftUI
import VoCatKit

/// VoWiFi front proxies: SOCKS5 upstreams, per-profile bindings and
/// per-country rules. A profile binding wins; a matching country rule
/// creates a binding the first time that profile connects.
struct ProxyView: View {
    @Environment(AppModel.self) private var model
    @State private var proxies: [UpstreamProxy] = []
    @State private var bindings: [ProfileProxyBinding] = []
    @State private var rules: [CountryRule] = []
    @State private var countries: [ProxyCountry] = []
    @State private var probes: [String: ProxyProbe] = [:]
    @State private var probing: Set<String> = []
    @State private var error: String?
    @State private var notice: String?
    @State private var editingProxy: ProxyDraft?
    @State private var addingBinding = false
    @State private var addingRule = false
    @State private var confirmDisable: UpstreamProxy?
    @State private var confirmDelete: UpstreamProxy?
    @State private var openPanel: PluginPanel?

    var body: some View {
        Form {
            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            } else if let notice {
                Section { Label(notice, systemImage: "info.circle").foregroundStyle(.secondary) }
            }

            Section {
                if proxies.isEmpty {
                    Text("还没有前置代理。").foregroundStyle(.secondary)
                }
                ForEach(proxies) { proxy in
                    ProxyRow(
                        proxy: proxy,
                        probeResult: probes[proxy.id],
                        probing: probing.contains(proxy.id),
                        boundCount: bindings.filter { $0.upstreamProxyId == proxy.id }.count,
                        setEnabled: { enabled in
                            if !enabled && bindings.contains(where: { $0.upstreamProxyId == proxy.id }) {
                                confirmDisable = proxy
                            } else {
                                Task { await setEnabled(proxy, enabled) }
                            }
                        },
                        runProbe: { Task { await probe(proxy) } },
                        edit: { editingProxy = ProxyDraft(proxy: proxy, isNew: false) },
                        delete: { confirmDelete = proxy }
                    )
                }
            } header: {
                HStack {
                    Text("前置代理")
                    Spacer()
                    Button("添加…") { editingProxy = ProxyDraft(proxy: UpstreamProxy(), isNew: true) }
                        .buttonStyle(.link)
                }
            } footer: {
                Text("VoWiFi 隧道通过 SOCKS5 代理连接运营商，代理必须支持 UDP。").foregroundStyle(.secondary)
            }

            Section {
                if bindings.isEmpty {
                    Text("没有绑定的配置。").foregroundStyle(.secondary)
                }
                ForEach(bindings) { binding in
                    BindingRow(
                        binding: binding,
                        device: model.device(id: binding.deviceId),
                        proxy: proxies.first { $0.id == binding.upstreamProxyId },
                        unbind: { Task { await unbind(binding) } }
                    )
                }
            } header: {
                HStack {
                    Text("按 SIM / eSIM 配置")
                    Spacer()
                    Button("绑定…") { addingBinding = true }
                        .buttonStyle(.link)
                        .disabled(!proxies.contains(where: \.enabled))
                }
            } footer: {
                Text("绑定优先于国家规则。按国家规则匹配的配置首次连接时会自动生成绑定。").foregroundStyle(.secondary)
            }

            Section {
                if rules.isEmpty {
                    Text("没有国家规则。").foregroundStyle(.secondary)
                }
                ForEach(rules) { rule in
                    RuleRow(
                        rule: rule,
                        country: countries.first { $0.countryCode == rule.countryCode },
                        proxy: proxies.first { $0.id == rule.upstreamProxyId },
                        setEnabled: { enabled in Task { await saveRule(rule.countryCode, rule.upstreamProxyId, enabled) } },
                        delete: { Task { await deleteRule(rule) } }
                    )
                }
            } header: {
                HStack {
                    Text("按国家")
                    Spacer()
                    Button("添加…") { addingRule = true }
                        .buttonStyle(.link)
                        .disabled(proxies.isEmpty)
                }
            } footer: {
                Text("按 SIM 归属国（MCC）为没有绑定的配置选择代理。").foregroundStyle(.secondary)
            }

            let panels = model.pluginContributions(at: "proxy")
            if !panels.isEmpty {
                Section("插件") {
                    ForEach(panels, id: \.contribution.id) { panel in
                        Button {
                            openPanel = PluginPanel(pluginID: panel.plugin.id, contributionID: panel.contribution.id)
                        } label: {
                            LabeledContent {
                                Image(systemName: "arrow.up.forward.app")
                            } label: {
                                Label(panel.contribution.label, systemImage: "puzzlepiece")
                                Text(panel.plugin.name)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("代理")
        .sheet(item: $openPanel) { panel in
            NavigationStack {
                PluginPageView(pluginID: panel.pluginID, contributionID: panel.contributionID)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("完成") { openPanel = nil } }
                    }
            }
            .frame(minWidth: 720, minHeight: 520)
        }
        .toolbar { RefreshToolbarItem() }
        .task { await reload() }
        .sheet(item: $editingProxy) { draft in
            ProxyEditor(draft: draft) { result in
                probes[result.proxy?.id ?? draft.proxy.id] = result.probe
                notice = result.message
                Task { await reload() }
            }
        }
        .sheet(isPresented: $addingBinding) {
            BindingEditor(proxies: proxies.filter(\.enabled)) { change in
                report(change)
                Task { await reload() }
            }
        }
        .sheet(isPresented: $addingRule) {
            RuleEditor(countries: countries, proxies: proxies, existing: Set(rules.map(\.countryCode))) { code, proxyID in
                Task { await saveRule(code, proxyID, true) }
            }
        }
        .confirmationDialog(
            "停用“\(confirmDisable?.name ?? "")”？",
            isPresented: Binding(get: { confirmDisable != nil }, set: { if !$0 { confirmDisable = nil } }),
            presenting: confirmDisable
        ) { proxy in
            Button("停用", role: .destructive) { Task { await setEnabled(proxy, false) } }
        } message: { _ in
            Text("绑定到此代理的配置不会改为直连，它们的 VoWiFi 会连接失败，直到重新启用代理或解除绑定。")
        }
        .confirmationDialog(
            "删除“\(confirmDelete?.name ?? "")”？",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            presenting: confirmDelete
        ) { proxy in
            Button("删除", role: .destructive) { Task { await delete(proxy) } }
        } message: { _ in
            Text("使用此代理的绑定和国家规则也会失效。")
        }
    }

    private func reload() async {
        do {
            async let proxies = model.client.upstreamProxies()
            async let bindings = model.client.profileProxyBindings()
            async let rules = model.client.countryRules()
            (self.proxies, self.bindings, self.rules) = try await (proxies, bindings, rules)
            if countries.isEmpty { countries = try await model.client.proxyCountries() }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        do {
            try await action()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        await reload()
    }

    private func report(_ change: ProxyRouteChange) {
        if let failure = change.reconnectError {
            error = String(localized: "已保存，但 VoWiFi 未能重新连接：\(failure)")
        } else if change.reconnectRequested == true {
            notice = String(localized: "已保存，VoWiFi 正在通过新路由重新连接。")
        }
    }

    private func setEnabled(_ proxy: UpstreamProxy, _ enabled: Bool) async {
        await perform { report(try await model.client.setUpstreamProxy(id: proxy.id, enabled: enabled)) }
    }

    private func delete(_ proxy: UpstreamProxy) async {
        await perform { try await model.client.deleteUpstreamProxy(id: proxy.id) }
    }

    private func probe(_ proxy: UpstreamProxy) async {
        probing.insert(proxy.id)
        defer { probing.remove(proxy.id) }
        do {
            let result = try await model.client.probeUpstreamProxy(id: proxy.id)
            probes[proxy.id] = result.probe
            notice = result.message
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func unbind(_ binding: ProfileProxyBinding) async {
        await perform { report(try await model.client.unbindProfiles(iccids: [binding.iccid], from: binding.upstreamProxyId)) }
    }

    private func saveRule(_ code: String, _ proxyID: String, _ enabled: Bool) async {
        await perform { _ = try await model.client.saveCountryRule(countryCode: code, proxyID: proxyID, enabled: enabled) }
    }

    private func deleteRule(_ rule: CountryRule) async {
        await perform { try await model.client.deleteCountryRule(countryCode: rule.countryCode) }
    }
}

// MARK: Rows

private struct ProxyRow: View {
    let proxy: UpstreamProxy
    let probeResult: ProxyProbe?
    let probing: Bool
    let boundCount: Int
    let setEnabled: (Bool) -> Void
    let runProbe: () -> Void
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(proxy.name.isEmpty ? proxy.id : proxy.name)
                Text([proxy.addr, boundCount > 0 ? String(localized: "\(boundCount) 个配置") : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if probing {
                ProgressView().controlSize(.small)
            } else if let probeResult {
                ProbeBadge(probe: probeResult)
            }
            Menu {
                Button("检测连通性", action: runProbe)
                Button("编辑…", action: edit)
                Divider()
                Button("删除", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Toggle("", isOn: Binding(get: { proxy.enabled }, set: { setEnabled($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

struct ProbeBadge: View {
    let probe: ProxyProbe

    var body: some View {
        Group {
            if probe.readyForVoWiFi {
                Label(probe.roundTripMs.map { "UDP · \($0) ms" } ?? "UDP", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if probe.handshakeOk == true {
                Label("不支持 UDP", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Label("不可用", systemImage: "xmark.circle.fill").foregroundStyle(.red)
            }
        }
        .font(.caption)
        .help(probe.error ?? probe.hint ?? "")
    }
}

private struct BindingRow: View {
    let binding: ProfileProxyBinding
    let device: Device?
    let proxy: UpstreamProxy?
    let unbind: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                Text([Format.mask(binding.iccid), device?.name ?? binding.deviceId].joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Label(proxy.map { $0.name.isEmpty ? $0.id : $0.name } ?? binding.upstreamProxyId, systemImage: "arrow.triangle.branch")
                .foregroundStyle(proxy?.enabled == false ? .red : .secondary)
                .help(proxy?.enabled == false ? Text("代理已停用，此配置的 VoWiFi 会连接失败") : Text(""))
            Button("解除", role: .destructive, action: unbind)
                .buttonStyle(.borderless)
        }
    }

    /// Bindings created from a country rule carry the ICCID as their name.
    private var displayName: String {
        guard let name = binding.profileName, !name.isEmpty, name != binding.iccid else {
            return String(localized: "按国家规则生成")
        }
        return name
    }
}

private struct RuleRow: View {
    let rule: CountryRule
    let country: ProxyCountry?
    let proxy: UpstreamProxy?
    let setEnabled: (Bool) -> Void
    let delete: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(country?.countryName ?? rule.countryName ?? rule.countryCode)
                Text(["\(rule.countryCode)", country.map { "MCC " + $0.mccs.joined(separator: ", ") }].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Label(proxy.map { $0.name.isEmpty ? $0.id : $0.name } ?? rule.upstreamProxyId, systemImage: "arrow.triangle.branch")
                .foregroundStyle(.secondary)
            Button("删除", role: .destructive, action: delete)
                .buttonStyle(.borderless)
            Toggle("", isOn: Binding(get: { rule.enabled }, set: { setEnabled($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

// MARK: Editors

struct ProxyDraft: Identifiable {
    var proxy: UpstreamProxy
    let isNew: Bool
    var id: String { isNew ? "new" : proxy.id }
}

private struct ProxyEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: ProxyDraft
    let onSaved: (ProxyProbeResult) -> Void
    @State private var password = ""
    @State private var busy = false
    @State private var probe: ProxyProbe?
    @State private var message: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $draft.proxy.name, prompt: Text("家庭宽带"))
                    TextField("ID", text: $draft.proxy.id, prompt: Text("home"))
                        .disabled(!draft.isNew)
                        .help("1–64 个字母、数字、点、下划线或连字符，创建后不能修改")
                    TextField("地址", text: $draft.proxy.addr, prompt: Text("127.0.0.1:1080"))
                    TextField("用户名", text: $draft.proxy.username, prompt: Text("可选"))
                    SecureField("密码", text: $password, prompt: Text(hasStoredPassword ? "已保存，留空则不修改" : "可选"))
                    Toggle("启用", isOn: $draft.proxy.enabled)
                }
                Section {
                    HStack {
                        if let probe {
                            ProbeBadge(probe: probe)
                        }
                        if let message {
                            Text(message).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("检测") { Task { await test() } }
                            .vocatButton()
                            .disabled(busy || draft.proxy.addr.isEmpty)
                    }
                    if let hint = probe?.error ?? (probe?.readyForVoWiFi == false ? probe?.hint : nil) {
                        Text(hint).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                } footer: {
                    Text("检测会经代理做一次真实的 UDP DNS 查询；保存时也会自动检测。").foregroundStyle(.secondary)
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(draft.isNew ? "添加前置代理" : "编辑前置代理")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "正在保存…" : "保存") { Task { await save() } }
                        .disabled(busy || draft.proxy.id.isEmpty || draft.proxy.addr.isEmpty)
                }
            }
        }
        .frame(minWidth: 460, minHeight: 440)
    }

    private var hasStoredPassword: Bool { !draft.isNew && draft.proxy.password == SecretMask.value }

    /// The mask keeps the stored password; anything typed replaces it.
    private var outgoing: UpstreamProxy {
        var proxy = draft.proxy
        proxy.password = password.isEmpty ? (hasStoredPassword ? SecretMask.value : "") : password
        return proxy
    }

    private func test() async {
        busy = true
        defer { busy = false }
        do {
            let result = try await model.client.probeUpstreamProxy(id: draft.proxy.id, draft: outgoing)
            probe = result.probe
            message = result.message
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            onSaved(try await model.client.saveUpstreamProxy(outgoing, isNew: draft.isNew))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct BindingEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let proxies: [UpstreamProxy]
    let onSaved: (ProxyRouteChange) -> Void
    @State private var deviceID = ""
    @State private var iccid = ""
    @State private var profileName = ""
    @State private var proxyID = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DeviceProfileFields(deviceID: $deviceID, iccid: $iccid, profileName: $profileName)
                    Picker("前置代理", selection: $proxyID) {
                        ForEach(proxies) { proxy in
                            Text(proxy.name.isEmpty ? proxy.id : proxy.name).tag(proxy.id)
                        }
                    }
                } footer: {
                    Text("如果该配置正在使用 VoWiFi，会立即通过新代理重新连接。").foregroundStyle(.secondary)
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("绑定配置到代理")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("绑定") { Task { await save() } }
                        .disabled(busy || deviceID.isEmpty || iccid.isEmpty || proxyID.isEmpty)
                }
            }
        }
        .frame(minWidth: 440, minHeight: 300)
        .onAppear {
            deviceID = model.devices.first?.id ?? ""
            proxyID = proxies.first?.id ?? ""
        }
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            let binding = ProfileProxyBinding(deviceId: deviceID, iccid: iccid, profileName: profileName, upstreamProxyId: proxyID)
            onSaved(try await model.client.bindProfiles([binding], to: proxyID))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct RuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    let countries: [ProxyCountry]
    let proxies: [UpstreamProxy]
    let existing: Set<String>
    let onSave: (String, String) -> Void
    @State private var countryCode = ""
    @State private var proxyID = ""
    @State private var search = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("国家或地区") {
                    TextField("搜索", text: $search, prompt: Text("名称、代码或 MCC"))
                    Picker("国家或地区", selection: $countryCode) {
                        Text("选择").tag("")
                        ForEach(filtered) { country in
                            Text("\(country.countryName) (\(country.countryCode))").tag(country.countryCode)
                        }
                    }
                    .pickerStyle(.menu)
                }
                Section {
                    Picker("前置代理", selection: $proxyID) {
                        ForEach(proxies) { proxy in
                            Text(proxy.name.isEmpty ? proxy.id : proxy.name).tag(proxy.id)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("添加国家规则")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        onSave(countryCode, proxyID)
                        dismiss()
                    }
                    .disabled(countryCode.isEmpty || proxyID.isEmpty)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 280)
        .onAppear { proxyID = proxies.first?.id ?? "" }
    }

    private var filtered: [ProxyCountry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return countries
            .filter { !existing.contains($0.countryCode) }
            .filter { country in
                query.isEmpty
                    || country.countryName.localizedCaseInsensitiveContains(query)
                    || country.countryCode.localizedCaseInsensitiveContains(query)
                    || country.mccs.contains { $0.hasPrefix(query) }
            }
            .sorted { $0.countryName.localizedStandardCompare($1.countryName) == .orderedAscending }
    }
}

struct PluginPanel: Identifiable {
    let pluginID: String
    let contributionID: String
    var id: String { pluginID + "/" + contributionID }
}
