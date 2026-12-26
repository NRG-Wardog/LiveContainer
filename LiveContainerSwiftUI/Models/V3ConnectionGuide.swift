import Foundation
import SideStoreSupport

// V3_CONNECTION_GUIDE_V1: what to tell a person when installing or refreshing cannot reach this
// device: the problem in plain words, what to do in order, and the links for it. It reads a
// finished failure. It proves nothing about the VPN and never starts or repeats an operation.
enum V3ConnectionProblem: String, CaseIterable {
    case wifi, vpnAppMissing, vpnOff, vpnSettings, pairingMissing, pairingRejected, notReady

    /// nil when the connection is not the reason, or when something on the device may already have
    /// changed. The failure then keeps its own message.
    init?(_ failure: CombinedFailure, vpnAppInstalled: Bool, vpnConnected: Bool) {
        let details = V3OperationFailureDetails(failure)
        let beforeTheFirstStep = failure.sourceStep == .refreshReadiness
        guard !details.requiresReconciliation else { return nil }
        // A pairing file is replaced, not tried again, so these two arrive as "not retryable".
        switch failure.safeCause {
        case .pairingRequired: self = .pairingMissing; return
        case .invalidPairingFile where beforeTheFirstStep: self = .pairingRejected; return
        default: break
        }
        guard details.retryDisposition != .blocked else { return nil }
        let notConnected: Self = vpnAppInstalled ? .vpnOff : .vpnAppMissing
        // iOS keeps tunnels of its own, and the service cannot tell them from a VPN. Only a VPN
        // that is connected can have the wrong settings.
        let notWorking: Self = vpnConnected ? .vpnSettings : notConnected
        switch failure.safeCause {
        case .wifiUnavailable: self = .wifi; return
        case .localDevVPNUnavailable where !vpnConnected: self = notConnected; return
        case nil: break
        default: return nil
        }
        guard beforeTheFirstStep else { return nil }
        switch failure.signingContext["refresh_failure_kind"] {
        case "noConnection": self = .wifi
        case "noVPN": self = notConnected
        case "invalidVPN": self = notWorking
        case "noDevice": self = failure.signingContext["refresh_readiness_reason"] == "peerAddressUnavailable"
            ? notWorking : .notReady
        case "pairingNotComplete": self = .pairingMissing
        case "invalidPairingFile": self = .pairingRejected
        case "minimuxerNotStarted", "notReachable", "timedOut": self = .notReady
        default: return nil
        }
    }

    /// The problem that is left after the app opened LocalDevVPN by itself without success.
    func afterActivation(_ error: Error) -> Self {
        let native = error as NSError
        guard native.domain == "LiveContainerRefresh.Network" else { return self }
        switch native.code {
        case 1: return .wifi
        case 2: return .vpnOff
        case 4: return self == .vpnAppMissing ? .vpnOff : self // It opened, so it is installed.
        default: return self
        }
    }

    var title: String {
        switch self {
        case .wifi: return "No Wi-Fi"
        case .vpnAppMissing: return "VPN app needed"
        case .vpnOff: return "LocalDevVPN is off"
        case .vpnSettings: return "The VPN is on, but it does not work"
        case .pairingMissing: return "Pairing file not loaded"
        case .pairingRejected: return "Pairing file not accepted"
        case .notReady: return "SideStore is not ready"
        }
    }

    var message: String {
        switch self {
        case .wifi: return "This device is not connected to Wi-Fi. Installing and refreshing apps does not work over mobile data."
        case .vpnAppMissing: return "SideStore reaches this device through a small VPN app, LocalDevVPN. It is not installed, and no other VPN is connected."
        case .vpnOff: return "SideStore reaches this device through LocalDevVPN, and it is not connected."
        case .vpnSettings: return "SideStore cannot reach this device through the VPN. Most likely the VPN settings are wrong, or a different VPN is on."
        case .pairingMissing: return "SideStore needs the pairing file of this device, and none is loaded. It may be missing or damaged."
        case .pairingRejected: return "SideStore cannot use the saved pairing file. It may be damaged, out of date, or from another device."
        case .notReady: return "SideStore could not start its connection to this device."
        }
    }

    func steps(vpnAppInstalled: Bool) -> [String] {
        switch self {
        case .wifi: return ["Connect this device to Wi-Fi."]
        case .vpnAppMissing: return [
            "Already set up WireGuard for this? Open it and turn on its tunnel.",
            "Had LocalDevVPN before? In the App Store, tap your photo, Apps & Purchase History, Your Apps, and download it again. Apple no longer offers it to new users.",
            "If not, use WireGuard from the App Store. The guide on GitHub shows how to set it up and turn it on."]
        case .vpnOff: return ["Open LocalDevVPN and tap Connect."]
        case .vpnSettings:
            let steps = ["Turn off every other VPN.",
                         "Compare the VPN settings with the guide on GitHub, above all the two addresses."]
            // WireGuard needs a helper in this app. It starts with the app, and after a long pause it
            // can be dead until the app starts again.
            return vpnAppInstalled ? steps : steps + [
                V3WireGuardTip.helper,
                "Close this app completely, open it and start the install or refresh again."]
        case .pairingMissing: return ["Tap Open Pairing File and add the file."]
        case .pairingRejected: return ["Tap Open Pairing File and replace the file."]
        case .notReady: return [
            "Close this app completely, open it and start the install or refresh again.",
            "If this happens again, compare your setup with the guide on GitHub."]
        }
    }

    /// The steps and how to go on after them. The pairing file has its own page, so the way there
    /// leaves this screen; and a closed app has nothing to come back to.
    func steps(vpnAppInstalled: Bool, then next: V3ConnectionNextStep) -> [String] {
        let steps = self.steps(vpnAppInstalled: vpnAppInstalled)
        switch self {
        case .notReady: return steps
        case .vpnSettings where !vpnAppInstalled: return steps
        case .pairingMissing, .pairingRejected: return steps + [V3ConnectionNextStep.startAgain.rawValue]
        default: return steps + [next.rawValue]
        }
    }

    /// False when the steps lead away from the screen that shows them.
    var canTryAgain: Bool { recoveryDestination == nil }

    /// No VPN was on. Once one is, the install or refresh can go on.
    var needsVPN: Bool { self == .vpnAppMissing || self == .vpnOff }

    /// Wi-Fi and the VPN are there; the way from there to this device is not.
    var isBeyondTheVPN: Bool { ![.wifi, .vpnAppMissing, .vpnOff].contains(self) }

    func links(vpnAppInstalled: Bool) -> [V3ConnectionLink] {
        switch self {
        case .wifi, .pairingMissing, .pairingRejected: return []
        case .vpnAppMissing: return [.wireGuard, .guide]
        case .vpnOff: return [.localDevVPN, .guide]
        case .vpnSettings: return vpnAppInstalled ? [.guide, .localDevVPN] : [.guide]
        case .notReady: return [.guide]
        }
    }

    var recoveryDestination: String? { self == .pairingMissing || self == .pairingRejected ? "pairing" : nil }

    /// For the technical details only.
    func diagnostics(vpnAppInstalled: Bool, vpnConnected: Bool) -> String {
        "connection_problem=\(rawValue) localdevvpn_installed=\(vpnAppInstalled ? "yes" : "no")"
            + " vpn_connected=\(vpnConnected ? "yes" : "no")"
    }
}

/// A VPN that can reach this device has an IPv4 address. The tunnels iOS keeps for itself do not.
/// This says that a VPN is on, not whose it is or that its settings are right.
enum V3VPNTunnel {
    static func isVPN(interface: String, isUp: Bool, family: Int32) -> Bool {
        interface.hasPrefix("utun") && isUp && family == AF_INET
    }
}

// V3_VPN_RETURN_V1: an install or refresh that stopped because no VPN was on goes on by itself once
// one is, whichever app it belongs to. That is Try Again without the tap: every check runs again.
struct V3VPNReturn {
    enum Step: Equatable { case wait, goOn, stop }
    static let patience: TimeInterval = 600
    private let start: Date

    /// nil when there is nothing to wait for. A VPN that is on already did not help.
    init?(problem: V3ConnectionProblem?, vpnConnected: Bool, now: Date) {
        guard problem?.needsVPN == true, !vpnConnected else { return nil }
        start = now
    }

    func next(vpnConnected: Bool, appActive: Bool, now: Date) -> Step {
        guard now >= start, now < start.addingTimeInterval(Self.patience) else { return .stop }
        return vpnConnected && appActive ? .goOn : .wait // iOS cuts off what starts behind another app.
    }
}

// V3_WIREGUARD_TIP_V1: this app cannot switch WireGuard on, but WireGuard can do it by itself. The
// names in the text are those of the WireGuard app in each language.
enum V3WireGuardTip {
    static let title = "Let WireGuard turn on by itself"
    static let text = "In WireGuard, open the tunnel, tap Edit, turn on Wi-Fi under On-Demand Activation, and save. The tunnel is then on whenever this device uses Wi-Fi, so you do not have to open WireGuard before an install or refresh."
    static let helper = "Using WireGuard? WireGuard EMP must be on in Settings, Installation and Signing Options."
    static let restart = "After changing WireGuard EMP, close this app completely and open it again."
}

// V3_SETUP_ANY_VPN_V1: the setup guide says "Enable LocalDevVPN". Where that app is missing, new
// users cannot get it any more, so the guide then uses words that fit every VPN app.
extension V3SetupOutstandingItem {
    func shownTitle(vpnAppInstalled: Bool, vpnConnected: Bool) -> String {
        guard self == .tunnel, !vpnAppInstalled else { return title }
        return vpnConnected ? V3OperationSteps.Step.connection.title : V3ConnectionProblem.vpnAppMissing.title
    }
}

extension V3SetupStepState {
    func forAnyVPN(vpnAppInstalled: Bool, vpnConnected: Bool) -> V3SetupStepState {
        guard !vpnAppInstalled, let copy = V3SetupConnectionCopy(rawValue: detail) else { return self }
        var row = self
        switch copy {
        case .notDetected: row.detail = V3ConnectionProblem.vpnAppMissing.title
        case .detected: row.detail = V3SetupConnectionCopy.coreDeviceNotChecked.rawValue
        case .vpnNotReady: row.detail = (vpnConnected ? V3ConnectionProblem.vpnSettings : .vpnAppMissing).title
        default: break
        }
        return row
    }
}

/// How the person continues after the steps; every screen has its own way.
enum V3ConnectionNextStep: String, CaseIterable {
    case tryAgain = "Come back here and tap Try Again."
    case goesOnByItself = "Come back here. It goes on by itself when the VPN is on."
    case startAgain = "Start the install or refresh again."
    case checksItself = "Come back here. This page checks again by itself."
}

enum V3ConnectionLink: String, CaseIterable {
    case guide, wireGuard, localDevVPN

    var title: String {
        switch self {
        case .guide: return "Open the Guide on GitHub"
        case .wireGuard: return "Get WireGuard on the App Store"
        case .localDevVPN: return "Open LocalDevVPN"
        }
    }

    var icon: String {
        switch self {
        case .guide: return "book"
        case .wireGuard: return "arrow.down.app"
        case .localDevVPN: return "network"
        }
    }

    // Every README has the same "vpn" anchor above its VPN section.
    func address(language: V3AppLanguage) -> String {
        switch self {
        case .guide:
            let suffix = [V3AppLanguage.hebrew: ".he", .russian: ".ru", .simplifiedChinese: ".zh-CN",
                          .traditionalChinese: ".zh-TW"][language] ?? ""
            return "https://github.com/NRG-Wardog/sidestore-auto-refresh/blob/HEAD/README\(suffix).md#vpn"
        case .wireGuard: return "https://apps.apple.com/app/wireguard/id1441195209"
        case .localDevVPN: return "localdevvpn://"
        }
    }
}

/// Keeps the screen on while anything asks for it. The last one to go puts the setting back.
struct V3KeepAwake {
    private var notices = 0, before = false

    mutating func appeared(idleTimerDisabled: Bool) -> Bool {
        if notices == 0 { before = idleTimerDisabled }
        notices += 1
        return true
    }

    mutating func disappeared() -> Bool {
        notices -= 1
        return notices > 0 || before
    }
}

// V3_OPERATION_STEPS_V1: how far an install or refresh got, in steps a person can follow. It
// repeats what the service reported and never turns a start or a handoff into a success.
struct V3OperationSteps: Equatable {
    enum Step: String {
        case connection, app, download, preparation, signingFiles, signature, install, renewal, network, apps, expiration
        var title: String {
            switch self {
            case .connection: return "Check Wi-Fi and the VPN"
            case .app: return "Get the app"
            case .download: return "Download the app"
            case .preparation: return "Prepare the app"
            case .signingFiles: return "Get the signing files from Apple"
            case .signature: return "Sign the app"
            case .install: return "Install the app on this device"
            case .renewal: return "Renew the app on this device"
            case .network: return "Find Wi-Fi and the VPN"
            case .apps: return "Connect to this device and renew the apps"
            case .expiration: return "Check the new expiration dates"
            }
        }
    }
    let steps: [Step]
    private(set) var current: Step

    init?(operation: String) {
        switch operation {
        case "install", "installSharedIPA", "update":
            steps = [.connection, .app, .signingFiles, .signature, .install]
        // The app is downloaded from its link before the connection is checked.
        case "installURL": steps = [.download, .connection, .preparation, .signingFiles, .signature, .install]
        case "refreshApp": steps = [.connection, .signingFiles, .renewal]
        case "refreshAll": steps = [.network, .apps, .expiration]
        default: return nil
        }
        current = steps[0]
    }

    /// Phases that belong to more than one step move nothing.
    mutating func advance(to phase: V3OperationPhase) {
        switch phase {
        case .downloadingIPA: move(to: .app)
        case .preparing, .preparingIPA: move(to: .app); move(to: .preparation)
        case .preparingSigning, .fetchingProvisioningProfile: move(to: .signingFiles)
        case .signing: move(to: .signature)
        case .transferringToDevice, .installing: move(to: .install)
        case .refreshing: move(to: .renewal)
        default: break
        }
    }

    /// The run record of Refresh All. Its own look at the network passes with the tunnels of iOS too,
    /// so finding the VPN also needs a connected one.
    mutating func advance(record: [String: Any], vpnConnected: Bool) {
        if vpnConnected, ["passed", "deferred_to_owned_probe"].contains(record["network_preflight"] as? String ?? "") { move(to: .apps) }
        if record["state"] as? String == "verifying" { move(to: .expiration) }
    }

    /// A short step can fail between two status checks, so the failure's own place counts too.
    mutating func stop(at failure: CombinedFailure, problem: V3ConnectionProblem?) {
        if steps.contains(.network) {
            if let problem {
                current = problem.isBeyondTheVPN ? .apps : .network
                return
            }
            // The work on the apps begins only when the network is there. A result that is missing or
            // cannot be checked (.refreshVerification) proves no renewal, so it moves nothing.
            if [.authentication, .provisioning, .signing, .filePreparation, .installation].contains(failure.stage) { move(to: .apps) }
            return
        }
        switch failure.sourceStep {
        // Checked again before the first app is touched.
        case .refreshReadiness: if steps.contains(.connection) { current = .connection }
        case .fetchTeams, .fetchCertificate, .activateCertificate, .registerDevice, .provisioningProfileFetch,
             .certificateValidation, .certificateSelection, .appIDLookup, .appIDRegistration,
             .appIDCapabilitiesUpdate, .appGroupLookup, .appGroupRegistration, .appGroupAssignment,
             .provisioningProfileRetrieval, .provisioningProfileCreation, .provisioningProfileUpdate:
            move(to: .signingFiles)
        case .localCodeSigning: move(to: .signature)
        case .provisioningProfileInstallation, .refreshApplication: move(to: .renewal)
        default:
            if ["transport", "installationDispatch", "acknowledgment", "verification",
                "reconciliation"].contains(failure.installContext?.boundary ?? "") { move(to: .install) }
        }
    }

    func mark(_ step: Step, state: String) -> V3SignInReport.Mark {
        guard state != "completed" else { return .done }
        let place = steps.firstIndex(of: step) ?? 0, reached = steps.firstIndex(of: current) ?? 0
        if place != reached { return place < reached ? .done : .waiting }
        return state == "working" ? .current : .stopped
    }

    private mutating func move(to step: Step) {
        guard let next = steps.firstIndex(of: step), let reached = steps.firstIndex(of: current),
              next > reached else { return }
        current = step
    }
}

// V3_DEVICE_CHECK_V1: SideStore cannot tell how an operation ended, so the person looks at the app.
enum V3DeviceCheck {
    static let first = "Check on the Home Screen whether the app is there and opens. Then tap Reconcile and confirm that you checked."
    static let waiting = "SideStore has not finished this yet. Keep this screen open and wait a moment. If nothing changes, check on the Home Screen whether the app is there and opens, then tap Reconcile."
    static let closed = "You checked this device, so this attempt is closed."
    static let unexplained = "SideStore could not confirm the result itself."
    static let next = "Tap Done. If the app is missing or does not open, start again."
    /// Cancelled before SideStore had begun. There is no Retry button then, so the text names none.
    static let stopped = "SideStore has stopped this. Tap Done. You can start it again any time."
    static let running = "SideStore is still working on this. Keep this screen open, wait a moment and tap Reconcile again. If nothing changes for several minutes, close this app completely and open it again."
    static let notClosed = "SideStore could not close this attempt yet. Wait a moment and tap Reconcile again. If that does not help, close this app completely and open it again."

    /// SideStore accepted the check and nothing says that the work still goes on. This ends the
    /// attempt, as the start page does. It is neither a success nor a reason to repeat anything.
    static func closes(accepted: Bool, answered: Bool, settled: Bool?) -> Bool {
        accepted && (!answered || settled == true)
    }
    static func stillLocked(answered: Bool, settled: Bool?) -> String {
        answered && settled != true ? running : notClosed
    }
}
