import AppKit
import SwiftUI

/// The language the app's own interface uses. macOS reads the app's
/// AppleLanguages preference at launch, so a change applies after a relaunch;
/// "system" removes the override and follows System Settings.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case chinese = "zh-Hans"
    case english = "en"

    var id: Self { self }

    var label: LocalizedStringKey {
        switch self {
        case .system: "跟随系统"
        case .chinese: "中文"
        case .english: "English"
        }
    }

    private static let key = "AppleLanguages"

    /// The language chosen in this app's own preferences (not the global or
    /// command-line value UserDefaults would merge in).
    static var saved: AppLanguage {
        let domain = UserDefaults.standard.persistentDomain(forName: domainName)
        guard let first = (domain?[key] as? [String])?.first else { return .system }
        return allCases.first { $0 != .system && first.hasPrefix($0.rawValue) } ?? .system
    }

    static func save(_ language: AppLanguage) {
        if language == .system {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set([language.rawValue], forKey: key)
        }
    }

    /// What this run started with, to tell whether a relaunch is pending.
    static let atLaunch = saved

    private static var domainName: String {
        Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    }

    /// Starts a new instance and quits this one.
    @MainActor
    static func relaunch() {
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { _, error in
                if error == nil { Task { @MainActor in NSApp.terminate(nil) } }
            }
        } else if let executable = Bundle.main.executableURL {
            // A bare SwiftPM build: rerun the binary, minus any -AppleLanguages
            // override that would mask the new choice.
            var arguments = Array(CommandLine.arguments.dropFirst())
            if let index = arguments.firstIndex(of: "-AppleLanguages") {
                arguments.removeSubrange(index..<min(index + 2, arguments.count))
            }
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            if (try? process.run()) != nil { NSApp.terminate(nil) }
        }
    }
}

struct AppLanguageSection: View {
    @State private var language = AppLanguage.saved

    var body: some View {
        Section {
            Picker("界面语言", selection: $language) {
                ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
            }
            .onChange(of: language) { AppLanguage.save(language) }
            if language != AppLanguage.atLaunch {
                HStack {
                    Text("重新启动 Voneko 后生效。").foregroundStyle(.secondary)
                    Spacer()
                    Button("立即重新启动") { AppLanguage.relaunch() }
                }
            }
        } header: {
            Text("界面")
        } footer: {
            Text("跟随系统时使用“系统设置 → 通用 → 语言与地区”中的设置。").foregroundStyle(.secondary)
        }
    }
}
