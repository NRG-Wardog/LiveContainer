import Foundation

// V3_SIGN_IN_REPORT_V1: where a sign-in stands, in steps a person can follow. The service counts
// and this only reads: the screen shows it, and the copied diagnostics start with it. It holds no
// account data, identity or server answer, and nothing is decided from it.
struct V3SignInReport: Equatable {
    enum Step: Int, CaseIterable {
        case prepare = 1, opening, password, code, finishing
        var title: String {
            switch self {
            case .prepare: return "Prepare the sign-in"
            case .opening: return "Apple lets the app in"
            case .password: return "Apple checks your Apple ID and password"
            case .code: return "Verification code, if Apple asks for one"
            case .finishing: return "Save and finish setup"
            }
        }
    }
    enum Mark {
        case done, current, stopped, waiting
        var title: String {
            switch self {
            case .done: return "Done"
            case .current: return "In progress"
            case .stopped: return "Stopped here"
            case .waiting: return "Not reached"
            }
        }
    }
    // Where the data came from that Apple first asks for. Only the copied report names it.
    enum Origin: String {
        case saved, kept, computer, new
        var title: String {
            switch self {
            case .saved: return "saved on this device"
            case .kept: return "kept from an earlier sign-in"
            case .computer: return "copied from the computer"
            case .new: return "new"
            }
        }
    }
    // Only a Remote Mac sign-in tries more than once by itself.
    struct Search: Equatable {
        let tries: Int, limit: Int, refused: Int, serverFailures: Int
        let first: Origin, current: Origin
    }
    let step: Step
    let seconds: Int
    let search: Search?

    init?(_ wire: Any?) {
        guard let wire = wire as? [String: Any], wire["version"] as? Int == 1,
              let step = (wire["step"] as? Int).flatMap(Step.init(rawValue:)),
              let seconds = wire["seconds"] as? Int, seconds >= 0 else { return nil }
        self.step = step
        self.seconds = seconds
        guard wire["tries"] != nil else { search = nil; return }
        guard let tries = wire["tries"] as? Int, let limit = wire["limit"] as? Int,
              let refused = wire["refused"] as? Int, let failures = wire["serverFailures"] as? Int,
              let first = (wire["first"] as? String).flatMap(Origin.init(rawValue:)),
              let current = (wire["current"] as? String).flatMap(Origin.init(rawValue:)),
              (1...max(1, limit)).contains(tries), (0...tries).contains(refused), failures >= 0 else { return nil }
        search = Search(tries: tries, limit: limit, refused: refused, serverFailures: failures,
                        first: first, current: current)
    }

    func mark(_ other: Step, state: String) -> Mark {
        if other.rawValue < step.rawValue { return .done }
        if other.rawValue > step.rawValue { return .waiting }
        return state == "working" ? .current : .stopped
    }

    // English in every app language, like the technical details that follow it.
    func text(state: String, reason: String, advice: String?, build: String, system: String) -> String {
        let ending = ["timedOut": "Timed out", "promptExpired": "Timed out", "cancelled": "Cancelled"][state] ?? "Stopped"
        var lines = ["SIGN-IN REPORT", "\(ending) at step \(step.rawValue) of \(Step.allCases.count): \(step.title)"]
        lines += Step.allCases.map { "  \($0.rawValue). \($0.title): \(mark($0, state: state).title)" }
        lines.append("Reason: \(reason)")
        if let advice { lines.append("What to do: \(advice)") }
        if let search {
            lines.append("Tries: \(search.tries) of up to \(search.limit), turned away by Apple: \(search.refused), connection or server problems: \(search.serverFailures)")
            lines.append("Data used: first \(search.first.title), last \(search.current.title)")
        }
        lines.append("Time: \(seconds) seconds")
        lines.append("App build: \(build), iOS \(system)")
        return lines.joined(separator: "\n")
    }
}
