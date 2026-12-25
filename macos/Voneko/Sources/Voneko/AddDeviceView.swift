import SwiftUI
import VonekoKit

/// Devices → Add: scans the hardware, lists modems that aren't configured
/// yet, and adds the chosen one. A modem Voneko already knows (matched by IMEI
/// or USB location) is never offered again.
struct AddDeviceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Called with the new device's ID once it is saved.
    let added: (String) -> Void
    @State private var scan = DeviceScan()

    var body: some View {
        VStack(spacing: 0) {
            DeviceScanForm(scan: scan)
            Divider()
            HStack {
                Button {
                    Task { await scan.scan(model.client) }
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
                .disabled(scan.scanning || scan.saving)
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("添加") {
                    Task {
                        guard let id = await scan.save(model) else { return }
                        dismiss()
                        added(id)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!scan.canSave || model.atDeviceLimit)
            }
            .padding()
        }
        .frame(width: 520, height: 520)
        .navigationTitle("添加设备")
        .task { await scan.scan(model.client) }
    }
}
