import SwiftUI
import VoCatKit

/// Settings that belong to the SIM (by ICCID) plus the modem's IMS mode:
/// data APN profiles, the SIM's own number, MBN profile and VoLTE.
struct CardSettingsView: View {
    @Environment(AppModel.self) private var model
    let device: Device

    @State private var policy: CardPolicy?
    @State private var profiles: [CardAPNProfile] = []
    @State private var modemAPNs: [ModemAPN] = []
    @State private var ims: CellularIMSStatus?
    @State private var error: String?
    @State private var notice: String?
    @State private var busy = false
    @State private var editing: APNEditing?
    @State private var editingNumber = false
    @State private var numberText = ""
    @State private var pendingMBN: String?
    @State private var pendingIMS: String?
    @State private var confirmDeleteProfile: CardAPNProfile?

    static let mbnOptions: [(value: String, label: LocalizedStringKey)] = [
        ("", "自动（按卡的归属网络选择）"),
        ("OpenMkt-Commercial-CU", "中国联通 OpenMkt"),
        ("Volte_OpenMkt-Commercial-CMCC", "中国移动 VoLTE"),
        ("OpenMkt-Commercial-CT", "中国电信 OpenMkt"),
    ]

    var body: some View {
        Form {
            if iccid == nil {
                Section { Text("没有读到 SIM 卡。").foregroundStyle(.secondary) }
            }
            if let error {
                Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            } else if let notice {
                Section { Label(notice, systemImage: "checkmark.circle").foregroundStyle(.secondary) }
            }
            if let iccid {
                Section {
                    MaskedIdentifier(label: "ICCID", value: iccid)
                    LabeledContent("本机号码") {
                        HStack {
                            if let number = policy?.customPhoneNumber, !number.isEmpty {
                                MaskedValue(value: number)
                            } else {
                                Text("未设置").foregroundStyle(.secondary)
                            }
                            Button("修改…") {
                                numberText = policy?.customPhoneNumber ?? ""
                                editingNumber = true
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                } header: {
                    Text("SIM 卡")
                } footer: {
                    Text("SIM 没有写入号码时，可以手动填写，用于短信和通知中显示。这些设置跟随 SIM 卡，换到其他设备也会生效。")
                        .foregroundStyle(.secondary)
                }

                Section {
                    LabeledContent("当前 APN", value: currentAPNText)
                    ForEach(profiles) { profile in
                        apnRow(profile)
                    }
                    HStack {
                        if policy?.apn?.isEmpty == false {
                            Button("恢复模组默认") { Task { await update(CardPolicyChange(apn: "")) } }
                                .buttonStyle(.borderless)
                                .disabled(busy)
                        }
                        Spacer()
                        Button("添加 APN…") { editing = APNEditing(id: nil, draft: CardAPNProfileDraft(), hasPassword: false) }
                    }
                } header: {
                    Text("蜂窝数据 APN")
                } footer: {
                    Text("下次建立蜂窝数据连接时使用。").foregroundStyle(.secondary)
                }

                if !modemAPNs.isEmpty {
                    Section("模组中的 PDP 上下文") {
                        ForEach(modemAPNs) { apn in
                            LabeledContent("CID \(apn.cid)") {
                                Text([apn.apn.isEmpty ? "—" : apn.apn, apn.ipVersion].compactMap { $0 }.joined(separator: " · ")).monospaced()
                            }
                        }
                    }
                }

                Section {
                    Picker("MBN 配置", selection: Binding(
                        get: { policy?.mbnProfile ?? "" },
                        set: { value in if value != (policy?.mbnProfile ?? "") { pendingMBN = value } }
                    )) {
                        ForEach(Self.mbnOptions, id: \.value) { option in
                            Text(option.label).tag(option.value)
                        }
                        if let custom = policy?.mbnProfile, !custom.isEmpty, !Self.mbnOptions.contains(where: { $0.value == custom }) {
                            Text(custom).tag(custom)
                        }
                    }
                    .disabled(busy)
                } header: {
                    Text("运营商配置 (MBN)")
                } footer: {
                    Text("MBN 决定模组的 VoLTE、频段等运营商参数。插入此卡时立即生效，可能会重启模组。").foregroundStyle(.secondary)
                }
            }

            Section {
                if let ims {
                    Picker("模式", selection: Binding(
                        get: { ims.mode ?? "mbn_default" },
                        set: { value in if value != ims.mode { pendingIMS = value } }
                    )) {
                        Text("跟随 MBN").tag("mbn_default")
                        Text("强制开启").tag("force_enabled")
                        Text("强制关闭").tag("force_disabled")
                    }
                    .disabled(busy || ims.supported == false || ims.rebooting == true)
                    LabeledContent("IMS 注册", value: ims.registered == true ? String(localized: "已注册") : String(localized: "未注册"))
                    LabeledContent("支持 VoLTE", value: ims.voltecapable == true ? String(localized: "是") : String(localized: "否"))
                    LabeledContent("电路域 (CS)", value: ims.csRegistered == true ? String(localized: "已注册") : String(localized: "未注册"))
                    if ims.rebooting == true {
                        Label("模组正在重启以应用设置…", systemImage: "arrow.clockwise").foregroundStyle(.orange)
                    }
                } else {
                    Text("此模组不支持查询蜂窝 IMS。").foregroundStyle(.secondary)
                }
            } header: {
                Text("蜂窝 IMS (VoLTE)")
            } footer: {
                Text("只影响蜂窝网络下的 IMS，与 VoWiFi 无关。").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("SIM 卡设置")
        .navigationSubtitle(device.name)
        .toolbar { RefreshToolbarItem() }
        .task { await reload() }
        .sheet(item: $editing) { item in
            APNEditor(item: item) { draft in
                guard let iccid else { return }
                busy = true
                defer { busy = false }
                do {
                    _ = try await model.client.saveCardAPNProfile(iccid: iccid, id: item.id, draft)
                    error = nil
                    notice = String(localized: "已保存")
                } catch {
                    self.error = error.localizedDescription
                }
                await reload()
            }
        }
        .alert("本机号码", isPresented: $editingNumber) {
            TextField("+44…", text: $numberText)
            Button("保存") { Task { await update(CardPolicyChange(customPhoneNumber: numberText.trimmingCharacters(in: .whitespaces))) } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("留空则清除。")
        }
        .confirmationDialog(
            "切换 MBN 配置？",
            isPresented: Binding(get: { pendingMBN != nil }, set: { if !$0 { pendingMBN = nil } }),
            presenting: pendingMBN
        ) { value in
            Button("切换") { Task { await update(CardPolicyChange(mbnProfile: value)) } }
        } message: { _ in
            Text("此卡在设备中时会立即应用，模组可能重启，数据连接和通话会中断。")
        }
        .confirmationDialog(
            "修改蜂窝 IMS 模式？",
            isPresented: Binding(get: { pendingIMS != nil }, set: { if !$0 { pendingIMS = nil } }),
            presenting: pendingIMS
        ) { value in
            Button("修改") { Task { await setIMS(value) } }
        } message: { _ in
            Text("修改后模组可能重启约一分钟，期间无法收发短信。")
        }
        .confirmationDialog(
            "删除 APN “\(confirmDeleteProfile?.apn ?? "")”？",
            isPresented: Binding(get: { confirmDeleteProfile != nil }, set: { if !$0 { confirmDeleteProfile = nil } }),
            presenting: confirmDeleteProfile
        ) { profile in
            Button("删除", role: .destructive) { Task { await delete(profile) } }
        }
    }

    private var currentAPNText: String {
        guard let apn = policy?.apn, !apn.isEmpty else { return String(localized: "模组默认") }
        return "\(apn) · \(policy?.ipVersion ?? "IPV4V6")"
    }

    private func apnRow(_ profile: CardAPNProfile) -> some View {
        let inUse = profile.apn.caseInsensitiveCompare(policy?.apn ?? "") == .orderedSame
        let draft = APNEditing(id: profile.id, draft: CardAPNProfileDraft(profile), hasPassword: profile.hasPassword == true)
        return APNRow(
            profile: profile,
            inUse: inUse,
            use: { Task { await use(profile) } },
            edit: { editing = draft },
            delete: { confirmDeleteProfile = profile }
        )
        .disabled(busy)
    }

    private var iccid: String? {
        guard let value = device.modem?.iccid, !value.isEmpty else { return nil }
        return value
    }

    private func reload() async {
        do {
            if let iccid {
                policy = try await model.client.cardPolicy(iccid: iccid)
                profiles = try await model.client.cardAPNProfiles(iccid: iccid)
            }
            modemAPNs = (try? await model.client.modemAPNs(deviceID: device.id)) ?? []
            ims = try? await model.client.cellularIMS(deviceID: device.id)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func update(_ change: CardPolicyChange) async {
        guard let iccid else { return }
        busy = true
        defer { busy = false }
        do {
            policy = try await model.client.updateCardPolicy(iccid: iccid, change)
            error = nil
            notice = String(localized: "已保存")
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func use(_ profile: CardAPNProfile) async {
        await update(CardPolicyChange(apn: profile.apn, ipVersion: profile.ipVersion ?? "IPV4V6"))
    }

    private func delete(_ profile: CardAPNProfile) async {
        guard let iccid else { return }
        do {
            try await model.client.deleteCardAPNProfile(iccid: iccid, id: profile.id)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        await reload()
    }

    private func setIMS(_ mode: String) async {
        busy = true
        defer { busy = false }
        do {
            ims = try await model.client.setCellularIMS(deviceID: device.id, mode: mode)
            error = nil
            notice = ims?.rebooting == true ? String(localized: "已应用，模组正在重启。") : String(localized: "已应用")
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Shows a masked value that reveals on click.
struct MaskedValue: View {
    let value: String
    @State private var revealed = false

    var body: some View {
        Button {
            revealed.toggle()
        } label: {
            Text(revealed ? value : Format.mask(value)).monospaced()
        }
        .buttonStyle(.plain)
        .help(revealed ? Text("点击隐藏") : Text("点击显示"))
    }
}

private struct APNRow: View {
    let profile: CardAPNProfile
    let inUse: Bool
    let use: () -> Void
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.apn).monospaced()
                Text(details).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if inUse {
                Label("使用中", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
            } else {
                Button("使用", action: use)
            }
            Menu {
                Button("编辑…", action: edit)
                Button("删除", role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private var details: String {
        var parts = [profile.ipVersion ?? "IPV4V6"]
        if let auth = profile.authType, auth != "NONE" { parts.append(auth) }
        if let user = profile.username, !user.isEmpty { parts.append(user) }
        if let mcc = profile.mcc, !mcc.isEmpty { parts.append("\(mcc)\(profile.mnc ?? "")") }
        return parts.joined(separator: " · ")
    }
}

struct APNEditing: Identifiable {
    let id: Int64?
    var draft: CardAPNProfileDraft
    let hasPassword: Bool
}

private struct APNEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var item: APNEditing
    let onSave: (CardAPNProfileDraft) async -> Void
    @State private var password = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("APN", text: $item.draft.apn, prompt: Text("internet"))
                    Picker("IP 类型", selection: $item.draft.ipVersion) { ipChoices }
                    Picker("漫游时 IP 类型", selection: $item.draft.roamingIpVersion) { ipChoices }
                }
                Section("认证") {
                    Picker("方式", selection: $item.draft.authType) {
                        Text("无").tag("NONE")
                        Text("PAP").tag("PAP")
                        Text("CHAP").tag("CHAP")
                        Text("PAP 或 CHAP").tag("PAP_OR_CHAP")
                    }
                    if item.draft.authType != "NONE" {
                        TextField("用户名", text: $item.draft.username)
                        SecureField("密码", text: $password, prompt: Text(item.hasPassword ? "已保存，留空则不修改" : ""))
                    }
                }
                Section("高级") {
                    TextField("MCC", text: $item.draft.mcc, prompt: Text("可选"))
                    TextField("MNC", text: $item.draft.mnc, prompt: Text("可选"))
                    TextField("代理", text: $item.draft.proxy, prompt: Text("可选"))
                }
            }
            .formStyle(.grouped)
            .navigationTitle(item.id == nil ? "添加 APN" : "编辑 APN")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saving = true
                        var draft = item.draft
                        draft.password = password.isEmpty ? nil : password
                        if draft.authType == "NONE" && item.hasPassword { draft.clearPassword = true }
                        Task {
                            await onSave(draft)
                            dismiss()
                        }
                    }
                    .disabled(saving || item.draft.apn.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 440)
    }

    @ViewBuilder
    private var ipChoices: some View {
        Text("IPv4").tag("IP")
        Text("IPv6").tag("IPV6")
        Text("IPv4v6").tag("IPV4V6")
    }
}
