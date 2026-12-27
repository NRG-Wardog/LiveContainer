import Foundation

// V3_AUTOMATIC_REFRESH_V1: what automatic refresh is doing right now, in words people use.
struct V3AutomaticRefreshFacts: Equatable {
    enum BackgroundRefresh: String { case allowed, off, restricted }

    var isOn = false
    /// iOS accepted the background work of this installation.
    var isPossible = true
    var isRunning = false
    /// A refresh was cut off after something had been sent. Until a person has checked it, nothing else starts.
    var hasUnknownResult = false
    /// The person has checked it. One confirmed refresh by hand has to come first.
    var waitsForRefreshByHand = false
    /// LiveContainer itself was refreshed, which only a new start can confirm.
    var waitsForReopening = false
    var backgroundRefresh = BackgroundRefresh.allowed
    var lowPowerMode = false
    var isMissing = false
    var nextStart: Date?
    var lastConfirmed: Date?
    var lastStartByIOS: Date?
}

enum V3AutomaticRefreshState: String, CaseIterable {
    case running, unknownResult, reopen, off, impossible, refreshByHand, notAllowed, restricted, lowPower, missing, on

    /// The reason that has to be solved first. What a person has to do comes before what only takes time.
    init(_ facts: V3AutomaticRefreshFacts) {
        if facts.isRunning { self = .running }
        else if facts.hasUnknownResult { self = .unknownResult }
        else if facts.waitsForReopening { self = .reopen }
        else if !facts.isOn { self = .off }
        else if !facts.isPossible { self = .impossible }
        else if facts.waitsForRefreshByHand { self = .refreshByHand }
        else if facts.backgroundRefresh == .off { self = .notAllowed }
        else if facts.backgroundRefresh == .restricted { self = .restricted }
        else if facts.lowPowerMode { self = .lowPower }
        else if facts.isMissing { self = .missing }
        else { self = .on }
    }

    var title: String {
        switch self {
        case .running: return "A refresh is running"
        case .unknownResult: return "Paused, because one refresh was cut off"
        case .reopen: return "LiveContainer has to be opened again"
        case .off: return "Automatic refresh is off"
        case .refreshByHand: return "Paused until you refresh by hand"
        case .impossible, .notAllowed, .restricted: return "iOS does not allow automatic refresh"
        case .lowPower: return "Low Power Mode is on"
        case .missing: return "No refresh for more than a day"
        case .on: return "Automatic refresh is on"
        }
    }

    var advice: String {
        switch self {
        case .running:
            return "Please keep LiveContainer open until it has finished."
        case .unknownResult:
            return "Its result is not known. Check that your apps still open and look at their expiration dates. Then confirm on the refresh page that you checked them."
        case .reopen:
            return "LiveContainer itself was refreshed. Close it completely and open it again, so that its new expiration date can be checked."
        case .off:
            return "With a free Apple account, apps stop opening 7 days after their last refresh. Turn this on, or refresh by hand in time."
        case .refreshByHand:
            return "Tap Refresh All once. After a confirmed refresh, automatic refresh goes on by itself."
        case .impossible:
            return "iOS did not allow background work for this installation, so nothing is refreshed by itself. Refresh All still works."
        case .notAllowed:
            return "Background App Refresh is off for LiveContainer. Turn it on in the iOS Settings."
        case .restricted:
            return "Background App Refresh is restricted on this device, for example by Screen Time."
        case .lowPower:
            return "Until you turn it off, iOS does not start a refresh by itself."
        case .missing:
            return "iOS did not start it, or it did not work. Refresh by hand now. The history shows what happened."
        case .on:
            return "iOS chooses the moment itself, usually at night while the phone is charging and nobody uses it."
        }
    }

    var symbol: String {
        switch self {
        case .running: return "arrow.triangle.2.circlepath"
        case .on: return "checkmark.circle.fill"
        case .off: return "pause.circle"
        default: return "exclamationmark.triangle.fill"
        }
    }

    var needsAttention: Bool { ![.running, .on, .off].contains(self) }
}

/// What has to be true at night. iOS decides about the rest.
enum V3AutomaticRefreshNeeds {
    static let title = "What automatic refresh needs"

    /// `copies` are the names of other LiveContainers that may be from an earlier version.
    static func steps(hasAnotherLiveContainer: Bool, copies: [String] = []) -> [String] {
        [
            "Allow Background App Refresh for LiveContainer in the iOS Settings, and turn Low Power Mode off.",
            "Leave Wi-Fi on at night, and leave your VPN app (LocalDevVPN or WireGuard) connected.",
            "Let the phone charge at night. As soon as somebody uses it, iOS stops the refresh.",
            "Before you put the phone away, open LiveContainer's own screen, and do not close it in the app switcher. While another app is open in LiveContainer, no refresh can start.",
        ] + (hasAnotherLiveContainer ? ["Apps that are open in LiveContainer2 are not in the way."] : [])
          + copies.map { "Look at \($0) in Settings, under Multiple LiveContainers. A copy from an earlier version can disturb automatic refresh." }
    }
}
