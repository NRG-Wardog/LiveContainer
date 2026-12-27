import SwiftUI
import UIKit
import Combine
import SideStoreSupport

// V3_AUTOMATIC_REFRESH_V1: the state of automatic refresh, on its own page and on Home.
extension V3AutomaticRefreshFacts {
    /// Only reads what LiveContainer has written down and what iOS says. Nothing starts here.
    @MainActor
    static func now(_ date: Date = Date()) -> Self {
        typealias Scheduler = LiveContainerAutoRefreshScheduler
        let defaults = Scheduler.defaults
        var facts = Self()
        facts.isOn = defaults.bool(forKey: Scheduler.enabledKey)
        facts.isPossible = Scheduler.isPossible
        facts.isRunning = defaults.string(forKey: Scheduler.activeRunKey) != nil
        facts.hasUnknownResult = V3RefreshUncertaintyAdmissionPolicy.hasPendingMarker(
            defaults.string(forKey: Scheduler.uncertainMutationKey))
        facts.waitsForRefreshByHand = defaults.bool(forKey: Scheduler.manualOnlyAfterUncertaintyKey)
        facts.waitsForReopening = defaults.bool(forKey: Scheduler.hostHandoffKey)
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: facts.backgroundRefresh = .allowed
        case .restricted: facts.backgroundRefresh = .restricted
        default: facts.backgroundRefresh = .off
        }
        facts.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        facts.isMissing = Scheduler.missingSince().map { LiveContainerRefreshPolicy.overdueDate(wanted: $0) < date } ?? false
        facts.nextStart = Scheduler.nextStart(now: date)
        facts.lastConfirmed = defaults.object(forKey: Scheduler.lastSuccessfulKey) as? Date
        facts.lastStartByIOS = defaults.object(forKey: Scheduler.lastTaskKey) as? Date
        return facts
    }
}

extension V3AutomaticRefreshNeeds {
    /// Needs the livecontainer2 entry in LSApplicationQueriesSchemes; without it iOS always says no.
    @MainActor
    static var anotherLiveContainerIsInstalled: Bool {
        URL(string: "livecontainer2://").map { UIApplication.shared.canOpenURL($0) } ?? false
    }

    @MainActor
    static var copiesToLookAt: [String] {
        let installed = ["livecontainer2", "livecontainer3"].filter {
            URL(string: $0 + "://").map { UIApplication.shared.canOpenURL($0) } ?? false
        }
        return V3ContainerBuilds.older(than: V3ContainerBuilds.own, installed: installed, in: LCUtils.appGroupUserDefault).map(\.name)
    }
}

extension LiveContainerAutoRefreshScheduler {
    /// For somebody who helps: the plan, what iOS allows, and how the last refreshes went. Only states, times
    /// and counts, no names of accounts, devices or apps.
    static func planDiagnostics(now: Date = Date()) -> [String] {
        let facts = V3AutomaticRefreshFacts.now(now)
        let format = ISO8601DateFormatter()
        func time(_ date: Date?) -> String { date.map(format.string(from:)) ?? "none" }
        func stored(_ key: String) -> String { time(defaults.object(forKey: key) as? Date) }
        func seconds(_ value: Any?) -> Double { value as? Double ?? 0 }
        var lines = [
            "auto_refresh_state=\(V3AutomaticRefreshState(facts).rawValue)",
            "scheduled_enabled=\(facts.isOn)",
            "frequency=\(defaults.string(forKey: frequencyKey) ?? "interval")",
            "now=\(time(now)) target=\(stored(deadlineKey)) wanted_since=\(stored(wantedKey)) next_start=\(time(facts.nextStart))",
            "last_start_by_ios=\(time(facts.lastStartByIOS)) last_wake_by_ios=\(stored(lastWakeKey)) last_attempt=\(stored(lastAttemptKey)) last_confirmed=\(time(facts.lastConfirmed))",
            "tries=\(defaults.integer(forKey: retryCountKey)) tries_used_up=\(defaults.bool(forKey: retryExhaustedKey)) next_retry=\(stored(nextRetryKey))",
            "background_task_registered=\(facts.isPossible) background_app_refresh=\(facts.backgroundRefresh.rawValue) low_power_mode=\(facts.lowPowerMode) strategy=\(defaults.string(forKey: strategyKey) ?? "none")",
            "waits_for_check=\(facts.hasUnknownResult) waits_for_refresh_by_hand=\(facts.waitsForRefreshByHand) waits_for_reopening=\(facts.waitsForReopening)",
        ]
        let runs = (defaults.dictionary(forKey: runLedgerKey) ?? [:]).values.compactMap { $0 as? [String: Any] }
            .sorted { seconds($0["started_at"]) > seconds($1["started_at"]) }
        for run in runs.prefix(6) {
            let began = seconds(run["started_at"]), ended = seconds(run["terminal_at"])
            let failure = (run["failure"] as? [String: Any]).flatMap {
                CombinedFailure.decode($0, expectedID: run["run_id"] as? String ?? "")
            }
            lines.append("run=\(time(Date(timeIntervalSince1970: began))) source=\(run["source"] as? String ?? "unknown")"
                + " state=\(run["state"] as? String ?? "unknown") result=\(run["result"] as? String ?? "none")"
                + " network=\(run["network_preflight"] as? String ?? "unknown")"
                + " seconds=\(ended > began ? String(Int(ended - began)) : "unknown") error_id=\(failure?.diagnosticCode ?? "none")")
        }
        return lines
    }
}

/// Reads the facts again as soon as one of them can have changed.
@MainActor
struct V3AutomaticRefreshReader<Content: View>: View {
    @State private var facts = V3AutomaticRefreshFacts.now()
    private let content: (V3AutomaticRefreshFacts) -> Content
    init(@ViewBuilder content: @escaping (V3AutomaticRefreshFacts) -> Content) { self.content = content }

    private let changes = Publishers.MergeMany([
        Notification.Name(LiveContainerAutoRefreshScheduler.runStateChangedNotification),
        LiveContainerAutoRefreshScheduler.planChangedNotification,
        LiveContainerRefreshHistoryStore.didChange,
        UIApplication.didBecomeActiveNotification,
        UIApplication.backgroundRefreshStatusDidChangeNotification,
        Notification.Name.NSProcessInfoPowerStateDidChange,
    ].map { NotificationCenter.default.publisher(for: $0) }).receive(on: RunLoop.main)

    var body: some View {
        content(facts)
            .onAppear { facts = .now() }
            .onReceive(changes) { _ in facts = .now() }
    }
}

/// What it does, what to do about it, and the times that show whether iOS plays along.
struct V3AutomaticRefreshStatusView: View {
    @Environment(\.locale) private var dateLocale
    let facts: V3AutomaticRefreshFacts
    /// Home shows the advice only when there is something to do.
    var isSummary = false

    var body: some View {
        let state = V3AutomaticRefreshState(facts)
        VStack(alignment: .leading, spacing: 4) {
            V3LocalizedLabel(state.title, systemImage: state.symbol)
                .foregroundColor(state.needsAttention ? .orange : .primary)
            if !isSummary || state.needsAttention {
                V3LocalizedText(state.advice)
                    .font(.footnote).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        if state == .notAllowed, let settings = URL(string: UIApplication.openSettingsURLString) {
            Button { UIApplication.shared.open(settings) } label: { Label("Open Settings", systemImage: "gearshape") }
        }
        row("Last confirmed refresh", facts.lastConfirmed, none: "None yet")
        if facts.isOn {
            if !isSummary { row("Last started by iOS", facts.lastStartByIOS, none: "Not yet") }
            if [.on, .lowPower, .notAllowed, .restricted, .missing].contains(state) {
                row("Next refresh possible from", facts.nextStart.flatMap { $0 > Date() ? $0 : nil }, none: "At any time")
            }
        }
    }

    private func row(_ title: String, _ date: Date?, none: String) -> some View {
        V3ValueRow(Text(LocalizedStringKey(title))) {
            Group {
                if let date {
                    Text(verbatim: V3Localization.date(date, date: .abbreviated, time: .shortened,
                                                       language: .resolve(dateLocale.identifier)))
                } else { V3LocalizedText(none) }
            }
            .foregroundColor(.secondary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}
