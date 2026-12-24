import SwiftUI
import VonekoKit

/// Operator selection and LTE cell lock for one modem.
struct RadioView: View {
    @Environment(AppModel.self) private var model
    let device: Device

    @State private var selection: OperatorSelection?
    @State private var cells: CellList?
    @State private var lock: CellLockStatus?
    @State private var error: String?
    @State private var notice: String?
    @State private var busy: String?
    @State private var scanning = false
    @State private var candidates: [OperatorCandidate] = []
    @State private var scanTask: Task<Void, Never>?
    @State private var pending: PendingRadioChange?

    var body: some View {
        Form {
            if radioOff && !device.isMissing {
                Section {
                    Label("射频已关闭（飞行模式或 VoWiFi 模式），扫描网络和小区信息不可用。", systemImage: "airplane")
                        .foregroundStyle(.secondary)
                }
            }
            DeviceMissingSection(device: device)
            MessageSection(error: $error, notice: $notice)

            if !device.isMissing {
                operatorSection
                cellSection
            }
        }
        .formStyle(.grouped)
        .navigationTitle("网络与运营商")
        .navigationSubtitle(device.name)
        .toolbar { RefreshToolbarItem { await reload() } }
        .task(id: device.isMissing) { await reload() }
        .onDisappear { scanTask?.cancel() }
        .confirmationDialog(
            pending?.title ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { change in
            Button(change.confirm) { Task { await apply(change) } }
        } message: { change in
            Text(change.message)
        }
    }

    private var operatorSection: some View {
        Section {
            LabeledContent("选网方式", value: selection.map { $0.mode == "manual" ? String(localized: "手动") : String(localized: "自动") } ?? "—")
            if let plmn = selection?.plmn, !plmn.isEmpty {
                LabeledContent("已选网络", value: plmn)
            }
            HStack {
                if busy != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("重新注册") { pending = .reregister }
                    .disabled(busy != nil || radioOff || device.isMissing)
                if selection?.mode == "manual" {
                    Button("恢复自动选网") { pending = .automatic }
                        .disabled(busy != nil)
                }
                Button(scanning ? "正在扫描…" : "扫描网络") { scan() }
                    .vonekoButton(prominent: true)
                    .disabled(scanning || busy != nil || radioOff || device.isMissing)
            }
            if scanning {
                Text("扫描通常需要 1–3 分钟，期间模组会暂时离网。").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(candidates) { candidate in
                CandidateRow(candidate: candidate) { rat in
                    pending = .manual(candidate, rat: rat)
                }
                .disabled(busy != nil)
            }
        } header: {
            Text("运营商")
        } footer: {
            Text("手动选网会锁定到所选网络，离开覆盖范围后不会自动切换。").foregroundStyle(.secondary)
        }
    }

    private var cellSection: some View {
        Section {
            LabeledContent("锁定") {
                if let target = lock?.target {
                    Text(verbatim: "EARFCN \(target.earfcn) · PCI \(target.pci)").monospaced()
                } else {
                    Text("未锁定").foregroundStyle(.secondary)
                }
            }
            if lock?.target != nil {
                HStack {
                    Spacer()
                    Button("解除锁定") { pending = .unlock }.disabled(busy != nil)
                }
            }
            ForEach(cells?.items ?? []) { cell in
                CellRow(cell: cell, locked: lock?.target == cell.target) {
                    pending = .lock(cell.target)
                }
                .disabled(busy != nil)
            }
            if (cells?.items ?? []).isEmpty {
                EmptyRow(title: radioOff ? "射频关闭时没有小区信息。" : "没有读到小区。", systemImage: "antenna.radiowaves.left.and.right.slash")
            }
        } header: {
            Text("LTE 小区")
        } footer: {
            if cells?.neighborsStatus == "unsupported" {
                Text("此模组固件不报告邻区，只显示服务小区。").foregroundStyle(.secondary)
            } else {
                Text("锁定后模组只驻留在该小区，信号变差也不会切换。").foregroundStyle(.secondary)
            }
        }
    }

    private var radioOff: Bool { device.flightMode == true }

    private func reload() async {
        // Unplugged: DeviceMissingSection says so; asking would only fail.
        guard !device.isMissing else {
            (selection, lock, cells, error) = (nil, nil, nil, nil)
            return
        }
        do {
            selection = try await model.client.operatorSelection(deviceID: device.id)
            lock = try? await model.client.cellLock(deviceID: device.id)
            cells = try? await model.client.cells(deviceID: device.id)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.userMessage
        }
    }

    private func scan() {
        scanning = true
        candidates = []
        error = nil
        notice = nil
        scanTask = Task {
            defer { scanning = false }
            do {
                for try await event in model.client.operatorScan(deviceID: device.id) where event.event == "operator_scan" {
                    let update = try event.decode(OperatorScanEvent.self)
                    switch update.status {
                    case "failed":
                        error = update.message ?? String(localized: "扫描失败")
                        return
                    case "running":
                        continue
                    default:
                        candidates = update.candidates ?? []
                        if candidates.isEmpty { notice = String(localized: "没有找到网络。") }
                        return
                    }
                }
            } catch is CancellationError {
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func apply(_ change: PendingRadioChange) async {
        busy = change.title
        defer { busy = nil }
        do {
            switch change {
            case .automatic:
                selection = try await model.client.selectOperator(deviceID: device.id, automatic: true)
            case .manual(let candidate, let rat):
                selection = try await model.client.selectOperator(deviceID: device.id, automatic: false, plmn: candidate.plmn, rat: rat)
            case .reregister:
                selection = try await model.client.reregisterOperator(deviceID: device.id)
            case .lock(let target):
                lock = try await model.client.setCellLock(deviceID: device.id, target)
            case .unlock:
                lock = try await model.client.setCellLock(deviceID: device.id, nil)
            }
            error = nil
            notice = String(localized: "已完成")
            cells = try? await model.client.cells(deviceID: device.id)
        } catch {
            self.error = error.userMessage
            notice = nil
        }
    }
}

private enum PendingRadioChange {
    case automatic, reregister, unlock
    case manual(OperatorCandidate, rat: String)
    case lock(CellLockTarget)

    var title: String {
        switch self {
        case .automatic: String(localized: "恢复自动选网？")
        case .reregister: String(localized: "重新注册网络？")
        case .unlock: String(localized: "解除小区锁定？")
        case .manual(let candidate, _): String(localized: "切换到 \(candidate.displayName)？")
        case .lock(let target): String(localized: "锁定到 EARFCN \(String(target.earfcn)) / PCI \(String(target.pci))？")
        }
    }

    var confirm: String {
        switch self {
        case .lock: String(localized: "锁定")
        case .unlock: String(localized: "解除")
        default: String(localized: "继续")
        }
    }

    var message: String {
        switch self {
        case .lock:
            String(localized: "模组会重新驻网，数据连接和通话会短暂中断。")
        case .manual(let candidate, let rat):
            String(localized: "模组会离网并注册到 \(candidate.plmn)\(rat.isEmpty ? "" : " (\(rat))")，可能需要一分钟。被拒绝时会失去服务，直到恢复自动选网。")
        default:
            String(localized: "模组会离网并重新搜索，数据连接和通话会短暂中断。")
        }
    }
}

private struct CandidateRow: View {
    let candidate: OperatorCandidate
    let select: (String) -> Void

    var body: some View {
        ItemRow(
            title: candidate.displayName,
            subtitle: [candidate.plmn, candidate.countryCode, candidate.rats?.joined(separator: "/")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
            systemImage: "antenna.radiowaves.left.and.right",
            color: .green,
            active: candidate.status != "forbidden"
        ) {
            switch candidate.status {
            case "current":
                StatusChip(title: "当前", status: .good)
            case "forbidden":
                StatusChip(title: "禁止接入", status: .bad)
            default:
                EmptyView()
            }
            let rats = candidate.rats ?? []
            if rats.count > 1 {
                Menu("选择") {
                    ForEach(rats, id: \.self) { rat in
                        Button(rat) { select(rat) }
                    }
                }
                .fixedSize()
            } else {
                Button("选择") { select(rats.first ?? "") }
                    .disabled(candidate.status == "current")
            }
        }
    }
}

private struct CellRow: View {
    let cell: CellInfo
    let locked: Bool
    let lock: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: "EARFCN \(cell.earfcn) · PCI \(cell.pci)").monospaced()
                    if cell.source == "serving" {
                        StatusChip(title: "服务小区", status: .good)
                    }
                }
                Text(metrics).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if locked {
                Image(systemName: "lock.fill").foregroundStyle(Color.accentColor)
            } else {
                Button("锁定", action: lock)
            }
        }
    }

    private var metrics: String {
        [
            cell.plmn,
            cell.rsrp.map { "RSRP \($0) dBm" },
            cell.rsrq.map { "RSRQ \($0) dB" },
            cell.sinr.map { "SINR \($0) dB" },
        ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
