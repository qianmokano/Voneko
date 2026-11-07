import SwiftUI
import VoCatKit

/// An eSIM profile (or the physical SIM) on one device.
struct ProfileChoice: Hashable, Identifiable {
    let iccid: String
    /// ISD-R AID of the card holding the profile; empty for a physical SIM.
    let aid: String
    let name: String
    let active: Bool

    var id: String { iccid }
    var label: String { "\(name) · \(Format.mask(iccid))" }
}

/// Loads a device's selectable profiles: every profile on its eUICC cards,
/// or the inserted SIM when the card is not an eUICC.
@MainActor
@Observable
final class ProfileCatalog {
    private(set) var choices: [ProfileChoice] = []
    private(set) var loading = false
    private(set) var error: String?
    private var loadedDevice: String?

    func load(device: Device?, client: VoCatClient) async {
        guard let device, device.id != loadedDevice else { return }
        loadedDevice = device.id
        loading = true
        defer { loading = false }
        var found: [ProfileChoice] = []
        do {
            let overview = try await client.esimOverview(deviceID: device.id)
            for card in overview.profiles {
                for profile in card.profiles {
                    found.append(ProfileChoice(
                        iccid: profile.iccid,
                        aid: card.aidHex,
                        name: profile.name.isEmpty ? (profile.serviceProviderName ?? profile.iccid) : profile.name,
                        active: profile.isEnabled
                    ))
                }
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        if found.isEmpty, let iccid = device.modem?.iccid, !iccid.isEmpty {
            found.append(ProfileChoice(iccid: iccid, aid: "", name: device.operatorName, active: true))
        }
        choices = found
    }

    func choice(iccid: String) -> ProfileChoice? {
        choices.first { $0.iccid == iccid }
    }
}

/// Device + profile pickers bound to an ICCID (and its card AID).
struct DeviceProfileFields: View {
    @Environment(AppModel.self) private var model
    @Binding var deviceID: String
    @Binding var iccid: String
    var aid: Binding<String>? = nil
    var profileName: Binding<String>? = nil
    @State private var catalog = ProfileCatalog()

    var body: some View {
        Picker("设备", selection: $deviceID) {
            if deviceID.isEmpty { Text("选择设备").tag("") }
            ForEach(model.devices) { device in
                Text(device.name).tag(device.id)
            }
        }
        Picker("SIM / eSIM 配置", selection: $iccid) {
            if catalog.choice(iccid: iccid) == nil {
                Text(iccid.isEmpty ? String(localized: "选择配置") : Format.mask(iccid)).tag(iccid)
            }
            ForEach(catalog.choices) { choice in
                Text(choice.active ? "\(choice.label) · \(String(localized: "当前"))" : choice.label).tag(choice.iccid)
            }
        }
        .disabled(deviceID.isEmpty || catalog.loading)
        .onChange(of: iccid) { _, new in
            guard let choice = catalog.choice(iccid: new) else { return }
            aid?.wrappedValue = choice.aid
            profileName?.wrappedValue = choice.name
        }
        .task(id: deviceID) {
            await catalog.load(device: model.device(id: deviceID), client: model.client)
            if iccid.isEmpty, let active = catalog.choices.first(where: \.active) ?? catalog.choices.first {
                iccid = active.iccid
                aid?.wrappedValue = active.aid
                profileName?.wrappedValue = active.name
            }
        }
        if catalog.loading {
            LabeledContent("") { ProgressView().controlSize(.small) }
        } else if let error = catalog.error, catalog.choices.isEmpty {
            Text(error).font(.caption).foregroundStyle(.red)
        }
    }
}
