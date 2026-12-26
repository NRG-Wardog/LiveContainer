import SwiftUI
import UIKit

@MainActor
enum V3VPNApp {
    /// Needs the localdevvpn entry in LSApplicationQueriesSchemes; without it iOS always says no.
    static var isInstalled: Bool { URL(string: "localdevvpn://").map { UIApplication.shared.canOpenURL($0) } ?? false }
}

// V3_CONNECTION_GUIDE_V1: what to do about a connection problem, in order, with its links.
struct V3ConnectionHelp: View {
    let problem: V3ConnectionProblem
    let next: V3ConnectionNextStep
    var body: some View {
        let steps = problem.steps + [next.rawValue]
        ForEach(steps.indices, id: \.self) { index in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "\(index + 1).").foregroundColor(.secondary)
                V3LocalizedText(steps[index]).fixedSize(horizontal: false, vertical: true)
            }
            .font(.footnote)
            .accessibilityElement(children: .combine)
        }
        V3ConnectionLinks(links: problem.links(vpnAppInstalled: V3VPNApp.isInstalled))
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
    let title: String
    let mark: V3SignInReport.Mark
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon
            V3LocalizedText(title).foregroundColor(mark == .waiting ? .secondary : .primary)
            Spacer()
            if mark == .stopped { V3LocalizedText(mark.title).foregroundColor(.orange) }
        }
        .font(.footnote.weight(mark == .current || mark == .stopped ? .semibold : .regular))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: V3Localization.prose(title, language: .resolve(displayLocale.identifier))))
        .accessibilityValue(Text(verbatim: V3Localization.prose(mark.title, language: .resolve(displayLocale.identifier))))
    }
    @ViewBuilder private var icon: some View {
        switch mark {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .current: Image(systemName: "arrow.right.circle.fill").foregroundColor(.accentColor)
        case .stopped: Image(systemName: "exclamationmark.circle.fill").foregroundColor(.orange)
        case .waiting: Image(systemName: "circle").foregroundColor(.secondary)
        }
    }
}

// Shown only while something runs that a locked phone would end, so the screen stays on.
struct V3KeepOpenNotice: View {
    @MainActor private static var awake = V3KeepAwake()
    let text: String
    @State private var counted = false
    var body: some View {
        V3LocalizedText(text)
            .onAppear {
                guard !counted else { return }
                counted = true
                let app = UIApplication.shared
                app.isIdleTimerDisabled = Self.awake.appeared(idleTimerDisabled: app.isIdleTimerDisabled)
            }
            .onDisappear {
                guard counted else { return }
                counted = false
                UIApplication.shared.isIdleTimerDisabled = Self.awake.disappeared()
            }
    }
}
