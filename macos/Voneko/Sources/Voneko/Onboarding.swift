import ServiceManagement
import VonekoKit

/// Whether the main window shows the setup assistant.
enum OnboardingPhase {
    /// Never set up as far as this app knows; waiting to hear from the daemon.
    case undecided
    case active
    case finished

    /// Whether this Mac needs the assistant; nil while that can't be told.
    /// Someone who already has devices never sees it.
    static func isNeeded(connection: ConnectionState, hasDevices: Bool) -> Bool? {
        switch connection {
        case .connecting: nil
        case .online: !hasDevices
        case .daemonStopped, .failed: true
        }
    }
}

enum OnboardingStep: Int, CaseIterable {
    case welcome, services, device, finish
}

/// What stands between the user and working background services. The assistant
/// shows one explanation and one button for each.
enum ServiceSetup: Equatable {
    /// A bare SwiftPM build: the daemon is started by hand.
    case developer
    /// Running from the disk image.
    case needsInstall
    /// The service from before the rename holds the modem.
    case legacyRunning
    case notEnabled
    /// Turned off in System Settings → Login Items.
    case agentNeedsApproval
    case starting
    /// Enabled for a while and still not answering.
    case unreachable
    /// The daemon works; without the helper there is no VoWiFi or data.
    case helperMissing
    case helperNeedsApproval
    case ready

    struct Input {
        var inAppBundle = true
        var onReadOnlyVolume = false
        var legacyRunning = false
        var agent = SMAppService.Status.notRegistered
        var helper = SMAppService.Status.notRegistered
        var online = false
        var waitedLong = false
    }

    init(_ input: Input) {
        if input.online && (!input.inAppBundle || input.helper == .enabled) {
            self = .ready
        } else if !input.inAppBundle {
            self = .developer
        } else if input.onReadOnlyVolume {
            self = .needsInstall
        } else if input.online {
            self = input.helper == .requiresApproval ? .helperNeedsApproval : .helperMissing
        } else if input.legacyRunning {
            self = .legacyRunning
        } else if input.agent == .requiresApproval {
            self = .agentNeedsApproval
        } else if input.agent != .enabled {
            self = .notEnabled
        } else {
            self = input.waitedLong ? .unreachable : .starting
        }
    }

    /// Devices can be added; the helper may follow later.
    var canContinue: Bool {
        switch self {
        case .ready, .helperMissing, .helperNeedsApproval: true
        default: false
        }
    }
}
