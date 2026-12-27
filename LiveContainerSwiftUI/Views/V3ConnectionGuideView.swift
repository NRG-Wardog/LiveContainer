import SwiftUI
import UIKit
import Darwin

@MainActor
enum V3VPNApp {
    /// Needs the localdevvpn entry in LSApplicationQueriesSchemes; without it iOS always says no.
    static var isInstalled: Bool { URL(string: "localdevvpn://").map { UIApplication.shared.canOpenURL($0) } ?? false }

    /// Any VPN app, on right now.
    static var isConnected: Bool {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return false }
        defer { freeifaddrs(first) }
        var current = first
        while let entry = current {
            if let address = entry.pointee.ifa_addr,
               V3VPNTunnel.isVPN(interface: String(cString: entry.pointee.ifa_name),
                                 isUp: entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                                 family: Int32(address.pointee.sa_family)) { return true }
            current = entry.pointee.ifa_next
        }
        return false
    }
}

/// Keeps the screen on for every notice and run that asks for it.
@MainActor
enum V3ScreenAwake {
    private static var awake = V3KeepAwake()
    static func hold() {
        let app = UIApplication.shared
        app.isIdleTimerDisabled = awake.appeared(idleTimerDisabled: app.isIdleTimerDisabled)
    }
    static func release() { UIApplication.shared.isIdleTimerDisabled = awake.disappeared() }
}

// V3_CONNECTION_GUIDE_V1: what to do about a connection problem, in order, with its links.
struct V3ConnectionHelp: View {
    let problem: V3ConnectionProblem
    let next: V3ConnectionNextStep
    var body: some View {
        let installed = V3VPNApp.isInstalled
        let steps = problem.steps(vpnAppInstalled: installed, then: next)
        V3NumberedSteps(steps: steps)
        V3ConnectionLinks(links: problem.links(vpnAppInstalled: installed))
        if problem == .vpnAppMissing { V3WireGuardTipView() }
    }
}

struct V3NumberedSteps: View {
    let steps: [String]
    var body: some View {
        ForEach(steps.indices, id: \.self) { index in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "\(index + 1).").foregroundColor(.secondary)
                V3LocalizedText(steps[index]).fixedSize(horizontal: false, vertical: true)
            }
            .font(.footnote)
            .accessibilityElement(children: .combine)
        }
    }
}

/// For everybody who uses WireGuard, or is about to.
struct V3WireGuardTipView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            V3LocalizedLabel(V3WireGuardTip.title, systemImage: "clock.badge.checkmark")
                .font(.subheadline.weight(.semibold))
            V3LocalizedText(V3WireGuardTip.text)
                .font(.footnote).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct V3ConnectionLinks: View {
    @Environment(\.locale) private var displayLocale
    let links: [V3ConnectionLink]
    var body: some View {
        ForEach(links, id: \.rawValue) { link in
            if let url = URL(string: link.address(language: .resolve(displayLocale.identifier))) {
                Link(destination: url) { V3LocalizedLabel(link.title, systemImage: link.icon) }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
            }
        }
    }
}

extension View {
    // V3_VPN_RETURN_V1: watches for the VPN while the problem is on the screen. The problem is nil
    // while nothing may start; "goOn" taps Try Again and says whether that was possible.
    @MainActor
    func goesOnWithVPN(after problem: V3ConnectionProblem?, waiting: Binding<Bool>, goOn: @escaping () -> Bool) -> some View {
        task(id: problem) { @MainActor in
            guard let vpn = V3VPNReturn(problem: problem, vpnConnected: V3VPNApp.isConnected, now: Date()) else { return }
            waiting.wrappedValue = true
            defer { waiting.wrappedValue = false }
            while !Task.isCancelled {
                switch vpn.next(vpnConnected: V3VPNApp.isConnected,
                                appActive: UIApplication.shared.applicationState == .active, now: Date()) {
                case .stop: return
                case .goOn: if goOn() { return }
                case .wait: break
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }
}

// V3_OPERATION_STEPS_V1: the steps of an install or refresh while it runs, and where it stopped.
struct V3OperationStepList: View {
    let steps: V3OperationSteps
    let state: String
    /// Shown instead of the usual notice while the person has to leave the app for a moment.
    var note = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(steps.steps, id: \.rawValue) { step in
                V3StepRow(title: step.title, mark: steps.mark(step, state: state))
            }
            if state == "working" {
                Group {
                    if note.isEmpty { V3KeepOpenNotice(text: "Keep the app open until this is finished.") }
                    else { V3LocalizedText(note) }
                }
                .font(.footnote).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("operation.steps")
    }
}

// One step of a sign-in, install or refresh.
struct V3StepRow: View {
    @Environment(\.locale) private var displayLocale
    @Environment(\.dynamicTypeSize) private var textSize
    let title: String
    let mark: V3SignInReport.Mark
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon
            if textSize.isAccessibilitySize {
                // Side by side, very large text would break inside a word.
                VStack(alignment: .leading, spacing: 2) { name; stopped }
                Spacer(minLength: 0)
            } else {
                name
                Spacer()
                stopped
            }
        }
        .font(.footnote.weight(mark == .current || mark == .stopped ? .semibold : .regular))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: V3Localization.prose(title, language: .resolve(displayLocale.identifier))))
        .accessibilityValue(Text(verbatim: V3Localization.prose(mark.title, language: .resolve(displayLocale.identifier))))
    }
    private var name: some View {
        V3LocalizedText(title).foregroundColor(mark == .waiting ? .secondary : .primary)
            .fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var stopped: some View {
        if mark == .stopped { V3LocalizedText(mark.title).foregroundColor(.orange) }
    }
    @ViewBuilder private var icon: some View {
        switch mark {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .current: Image(systemName: "arrow.forward.circle.fill").foregroundColor(.accentColor)
        case .stopped: Image(systemName: "exclamationmark.circle.fill").foregroundColor(.orange)
        case .waiting: Image(systemName: "circle").foregroundColor(.secondary)
        }
    }
}

// A name and its value: side by side, or below each other when very large text would break inside a word.
struct V3ValueRow<Value: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let name: Text
    let value: Value
    init(_ name: Text, @ViewBuilder value: () -> Value) {
        self.name = name
        self.value = value()
    }
    var body: some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) { name; value }.fixedSize(horizontal: false, vertical: true)
        } else {
            HStack { name; Spacer(); value }
        }
    }
}

// Shown only while something runs that a locked phone would end, so the screen stays on.
struct V3KeepOpenNotice: View {
    let text: String
    @State private var counted = false
    var body: some View {
        V3LocalizedText(text)
            .onAppear {
                guard !counted else { return }
                counted = true
                V3ScreenAwake.hold()
            }
            .onDisappear {
                guard counted else { return }
                counted = false
                V3ScreenAwake.release()
            }
    }
}
