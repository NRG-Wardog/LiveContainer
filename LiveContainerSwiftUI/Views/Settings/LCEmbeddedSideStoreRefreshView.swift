import SwiftUI
import Foundation
import SideStoreSupport

// LC_REFRESH_HISTORY_STORE_V1_BEGIN
/// Stable row identity is separate from display order: refresh events can be
/// prepended while the user is selecting or swiping an older entry.
struct LiveContainerRefreshHistoryEntry: Identifiable, Equatable {
    let id: String
    let values: [String: String]
}

/// The host scheduler writes history on MainActor too. These synchronous
/// read/modify/write operations cannot interleave with a host history append.
/// No network, timer, refresh request, or health-state mutation is involved.
@MainActor
enum LiveContainerRefreshHistoryStore {
    static let key = "liveContainerAutoRefreshHistory"
    static let didChange = Notification.Name("LiveContainerAutoRefreshHistoryChanged")

    private static func identified(_ entries: [[String: String]]) -> [[String: String]] {
        var used = Set<String>()
        return entries.map { entry in
            var value = entry
            if let id = value["id"], !id.isEmpty, used.insert(id).inserted {
                return value
            }
            var id = UUID().uuidString
            while !used.insert(id).inserted { id = UUID().uuidString }
            value["id"] = id
            return value
        }
    }

    private static func rows(_ entries: [[String: String]]) -> [LiveContainerRefreshHistoryEntry] {
        entries.compactMap { value in
            guard let id = value["id"] else { return nil }
            return LiveContainerRefreshHistoryEntry(id: id, values: value)
        }
    }

    static func entries(in defaults: UserDefaults) -> [LiveContainerRefreshHistoryEntry] {
        let previous = defaults.array(forKey: key) as? [[String: String]] ?? []
        let current = identified(previous)
        // Legacy and newly recorded events gain a persistent identity only
        // when this screen needs it. An unchanged read performs no write.
        if current != previous { defaults.set(current, forKey: key) }
        return rows(current)
    }

    static func delete(ids: Set<String>, in defaults: UserDefaults) {
        guard !ids.isEmpty else { return }
        // Never write the view's possibly stale array back over newer events.
        let previous = defaults.array(forKey: key) as? [[String: String]] ?? []
        let current = identified(previous).filter { !ids.contains($0["id"] ?? "") }
        guard current != previous else { return }
        defaults.set(current, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func clear(in defaults: UserDefaults) {
        guard defaults.object(forKey: key) != nil else { return }
        defaults.removeObject(forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
// LC_REFRESH_HISTORY_STORE_V1_END

// Stable display keys for app-owned history protocol tokens. Never rewrite stored history.
enum LiveContainerRefreshHistoryPresentation {
    private static let sources: [String: String] = [
        "manual": "Started by you",
        "manual_selected_app": "One app, started by you",
        "alarm_action": "Started from the alarm",
        "bgapprefresh": "Started by iOS",
        "bgprocessing": "Started by iOS",
        "watchdog": "Reminder",
        "relaunch": "Checked when LiveContainer opened",
        "relaunch_recovery": "Checked when LiveContainer opened",
        "scheduler": "Planning",
        "vpn_return": "Continued after the VPN was turned on",
        "launch_or_resume": "Started while LiveContainer was open",
    ]
    private static let results: [String: String] = [
        "verified": "Profile renewal verified",
        "renewed": "Profile renewal verified",
        "hostProfileAdvanced": "Installed host profile expiration advanced",
        "profileOnlyRenewed": "Profile-only renewal verified",
        "installedUnchanged": "Installed; expiration unchanged",
        "acknowledgedUnverified": "Renewal not confirmed",
        "verificationFailed": "Renewal not confirmed",
        "unconfirmed": "Renewal not confirmed",
        "mutationUnconfirmed": "Renewal not confirmed",
        "failure": "Failed",
        "failed": "Failed",
        "completed": "Completed",
        "missed_window": "No refresh for more than a day",
        "host_baseline_unavailable": "Not confirmed",
        "host_unverified": "Not confirmed",
        "host_refresh_failed": "LiveContainer itself was not refreshed",
        "host_verified_batch_unconfirmed": "LiveContainer refreshed, the other apps not confirmed",
        "coalesced": "Refresh already running",
        "explicit_retry": "Tried again by you",
        "user_acknowledged_uncertainty": "You checked your apps",
        "host_handoff_awaiting_relaunch": "LiveContainer has to be opened again",
        "guest_signature_invalid": "The signature of one app is not valid",
        "expired": "Stopped by iOS",
        "interrupted": "Cut off, because LiveContainer closed",
        "postponed": "Stopped before it began",
        "blocked_unconfirmed_run": "Not started, because an earlier refresh has to be checked first",
        "configuration_failed": "Not possible with this installation",
        "registration_limited": "iOS did not allow background work",
        "bgprocessing_submit_failed": "iOS did not accept the plan",
        "bgapprefresh_submit_failed": "iOS did not accept the plan",
    ]
    static func sourceKey(_ token: String?) -> String { sources[token ?? ""] ?? "Unknown" }
    static func resultKey(_ token: String?) -> String { results[token ?? ""] ?? "Unknown" }
    /// How it started and how it ended, as one text: next to each other the two became narrow columns, and long
    /// ones were cut off. Each part keeps its own direction, also when it has an English name in it.
    static func title(source: String?, result: String?, language: V3AppLanguage) -> String {
        let parts = [sourceKey(source), resultKey(result)].map {
            "\u{2068}" + V3Localization.prose($0, language: language) + "\u{2069}"
        }
        return V3OnScreenText.of(parts.joined(separator: " - "), language: language)
    }
}

@MainActor
struct LCEmbeddedSideStoreRefreshView: View {
    @Environment(\.locale) private var dateLocale

    // V3_RUNTIME_SHARED_REFRESH_STORE_V1: this screen renders the same keys the
    // embedded service writes, so it binds to the one runtime App Group store
    // rather than a fixed suite name. When that store is unavailable the screen
    // says so instead of showing an empty schedule that looks disabled.
    private let defaults = V3SharedRefreshStore.defaults
    private var sharedStoreUnavailable: Bool { !V3SharedRefreshStore.isAvailable }
    @Environment(\.layoutDirection) private var layoutDirection
    // V3_REFRESH_PREREQUISITE_POLICY_V1: nil-default key so a missing store hides
    // the gate instead of trapping. An unknown pairing status never blocks.
    @Environment(\.v3StatusStore) private var v3Status
    @State private var history: [LiveContainerRefreshHistoryEntry] = []
    @State private var isSelectingHistory = false
    @State private var selectedHistoryIDs: Set<String> = []
    @State private var showClearHistoryConfirmation = false
    @State private var uncertaintyTicket: V3RefreshUncertaintyTicket?
    @State private var showUncertaintyAcknowledgment = false
    @State private var uncertaintyNotice = ""
    @State private var showDiagnosticsPreview = false
    @State private var copied = false
    @State private var manualRefreshRequest: String?
    @AppStorage("liveContainerAutoRefreshUncertainMutationRunID", store: V3SharedRefreshStore.defaults) private var uncertainMutation = ""
    @AppStorage("liveContainerAutoRefreshLastError", store: V3SharedRefreshStore.defaults) private var lastError = ""
    @AppStorage("liveContainerAutoRefreshHealthState", store: V3SharedRefreshStore.defaults) private var healthState = "UNKNOWN"
    @AppStorage("liveContainerAutoRefreshEnabled", store: V3SharedRefreshStore.defaults) private var enabled = false
    @AppStorage("liveContainerAutoRefreshFrequency", store: V3SharedRefreshStore.defaults) private var frequency = "interval"
    @AppStorage("liveContainerAutoRefreshWeekday", store: V3SharedRefreshStore.defaults) private var weekday = 2
    @AppStorage("liveContainerAutoRefreshMinutes", store: V3SharedRefreshStore.defaults) private var minutes = 600

    private var time: Binding<Date> {
        Binding(get: {
            Calendar.autoupdatingCurrent.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        }, set: { value in
            let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: value)
            minutes = (parts.hour ?? 10) * 60 + (parts.minute ?? 0)
            notifyScheduleChanged()
        })
    }

    var body: some View {
        Form {
            V3TargetedRefreshSection()
            if sharedStoreUnavailable {
                Section("Scheduled Refresh Unavailable") {
                    V3LocalizedText(V3SharedRefreshStore.unavailableMessage).font(.footnote)
                    Text("Relaunch LiveContainer after reinstalling or re-signing. Manual Refresh All still works.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section("Status") {
                V3AutomaticRefreshReader { facts in
                    V3AutomaticRefreshStatusView(facts: facts)
                    // While a refresh runs, the same mark only says that it has sent something.
                    if !uncertainMutation.isEmpty, !facts.isRunning {
                        V3LocalizedText("The previous refresh result is uncertain. Automatic retries are paused. Review app status and expiration before explicitly retrying." + "\nError ID: SS-VERIFY-D098")
                            .font(.caption).foregroundColor(.orange)
                        Button("I Have Checked My Apps", action: reviewUncertainty)
                    }
                }
                if !uncertaintyNotice.isEmpty {
                    V3LocalizedText(uncertaintyNotice).font(.footnote).foregroundColor(.orange)
                }
                if !lastError.isEmpty {
                    // An open question about a refresh is already explained above.
                    if uncertainMutation.isEmpty {
                        V3LocalizedText(V3DiagnosticPresentation.label(lastError, context: .refresh)).font(.caption).foregroundColor(.red)
                    }
                }
                // Also without an error: when iOS never starts a refresh, there is none.
                Button(LocalizedStringKey(copied ? "Copied" : "Copy Refresh Diagnostics")) {
                    UIPasteboard.general.string = refreshDiagnostics()
                    copied = true
                }
                Button("Preview Diagnostics") { showDiagnosticsPreview = true }
            }
            Section {
                // V3_REFRESH_PREREQUISITE_POLICY_V1: manual refresh uses the same
                // authoritative prerequisite contract as Home Refresh All, Setup
                // Assistant Test Refresh, and targeted refresh. A known-missing
                // pairing file is reported as such and no mutation is started.
                if manualRefreshBlocked {
                    Text("A pairing file is required before this device can be refreshed.")
                        .font(.footnote)
                    Text("Place or import a valid pairing file, then try again.")
                        .font(.caption).foregroundColor(.secondary)
                }
                V3AutomaticRefreshReader { facts in
                    Button(action: notifyManualRefresh) { Label("Refresh All", systemImage: "arrow.clockwise") }
                        .disabled(manualRefreshBlocked)
                        .disabled(manualRefreshRequest != nil || facts.isRunning)
                }
                if manualRefreshRequest != nil {
                    Text("The refresh was requested. Its result appears in the history below.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section("Automatic Refresh") {
                Toggle("Refresh automatically", isOn: Binding(get: { enabled }, set: { enabled = $0; notifyScheduleChanged() }))
                    .disabled(sharedStoreUnavailable)
                Picker("How often", selection: Binding(get: { frequency }, set: { frequency = $0; notifyScheduleChanged() })) {
                    Text("Every six hours").tag("interval")
                    Text("Daily").tag("daily")
                    Text("Weekly").tag("weekly")
                }.disabled(!enabled)
                if frequency == "weekly" {
                    Picker("Weekday", selection: Binding(get: { weekday }, set: { weekday = $0; notifyScheduleChanged() })) {
                        ForEach(1...7, id: \.self) { day in Text(V3Localization.weekdayName(day, language: V3AppLanguage.resolve(dateLocale.identifier))).tag(day) }
                    }.disabled(!enabled)
                    Text("With a free Apple account, once a week can be too late. Choose Daily.")
                        .font(.caption).foregroundColor(.secondary)
                }
                if frequency != "interval" {
                    DatePicker("Preferred time", selection: time, displayedComponents: .hourAndMinute).disabled(!enabled)
                    V3LocalizedText("iOS chooses the moment itself, so a refresh can come hours before or after this time.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section {
                V3NumberedSteps(steps: V3AutomaticRefreshNeeds.steps(
                    hasAnotherLiveContainer: V3AutomaticRefreshNeeds.anotherLiveContainerIsInstalled,
                    copyMayBeOld: V3AutomaticRefreshNeeds.copyMayBeOld))
            } header: {
                V3LocalizedText(V3AutomaticRefreshNeeds.title)
            }
            Section("Notifications") {
                Button("Allow refresh notifications") {
                    // Once iOS has a no, only its Settings can change that, so the button opens them.
                    Task { @MainActor in await LiveContainerAutoRefreshScheduler.requestNotificationPermissionFromUserAction(); LiveContainerAutoRefreshScheduler.schedule() }
                }
                if #available(iOS 26.1, *) {
                    Button("Ring an alarm when a refresh is missing") {
                        Task { @MainActor in await LiveContainerAutoRefreshAlarmProvider.requestAuthorization() }
                    }
                }
                Text("If no refresh is confirmed for more than a day, LiveContainer tells you, between 9:00 and 21:00.")
                    .font(.caption).foregroundColor(.secondary)
            }
            historySection
        }
        .navigationTitle("SideStore refresh")
        .onAppear {
            reloadHistory()
            copied = false
        }
        .onReceive(NotificationCenter.default.publisher(for: LiveContainerRefreshHistoryStore.didChange).receive(on: RunLoop.main)) { _ in
            reloadHistory()
            manualRefreshRequest = nil
        }
        .onChange(of: healthState) { _ in manualRefreshRequest = nil }
        .confirmationDialog("Acknowledge this uncertain attempt?", isPresented: $showUncertaintyAcknowledgment, titleVisibility: .visible) {
            Button("I checked the app and its expiration") {
                guard let ticket = uncertaintyTicket else { return }
                uncertaintyNotice = LiveContainerAutoRefreshScheduler.acknowledgeUncertaintyAfterUserDeviceCheck(ticket)
                    ? "Your device check was acknowledged. No installation was repeated and renewal was not marked verified. Start a separate manual refresh only if needed. Automatic refresh remains paused until a new manual refresh is verified."
                    : "The attempt or operation ownership changed. Nothing was cleared. Reload status before continuing."
                uncertaintyTicket = nil
            }
            Button("Cancel", role: .cancel) { uncertaintyTicket = nil }
        } message: {
            if let ticket = uncertaintyTicket {
                V3LocalizedText(ticket.updatedAt == nil
                    ? V3RefreshUncertaintyAcknowledgmentPolicy.orphanedRecordMessage
                    : V3RefreshUncertaintyAcknowledgmentPolicy.blockedMessage)
            }
        }
        .confirmationDialog("Clear all refresh history?", isPresented: $showClearHistoryConfirmation, titleVisibility: .visible) {
            Button("Clear All", role: .destructive) { clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes history entries only. Refresh settings and the current signing status are not changed.")
        }
        .sheet(isPresented: $showDiagnosticsPreview) {
            V3DiagnosticPreviewSheet(title: "Refresh Diagnostics", text: refreshDiagnostics())
        }
    }

    // The scheduled path is the hardest to reproduce: prefer the authoritative
    // run record's bounded details over repeating the visible label.
    private func refreshDiagnostics() -> String {
        let visible = V3DiagnosticPresentation.label(lastError, context: .refresh)
        var technical: [String] = []
        if let record = latestRunRecord() {
            if let runID = record["run_id"] as? String {
                technical.append("run_id=\(runID)")
                let copied = V3RefreshTargetDiagnostics.copiedDetails(record, runID: runID)
                if !copied.isEmpty { technical.append(copied) }
            }
            technical.append("state=\(record["state"] as? String ?? "unknown")")
            technical.append("health=\(record["health"] as? String ?? healthState)")
            if let wire = record["failure"] as? [String: Any],
               let runID = record["run_id"] as? String,
               let failure = CombinedFailure.decode(wire, expectedID: runID) {
                technical.append("recovery_action=\(V3OperationFailureDetails(failure).recommendedAction)")
            }
        }
        if technical.isEmpty {
            technical = [
                "health=\(healthState)",
                "last_error=\(lastError.isEmpty ? "none" : lastError)",
                "uncertain_mutation=\(uncertainMutation.isEmpty ? "none" : uncertainMutation)",
            ]
        }
        technical += LiveContainerAutoRefreshScheduler.planDiagnostics()
        return V3DiagnosticCopy.details(visibleMessage: visible, technical: technical.joined(separator: "\n"))
    }

    private func latestRunRecord() -> [String: Any]? {
        guard let ledger = defaults.dictionary(forKey: "liveContainerAutoRefreshRunLedger") else { return nil }
        return ledger.values.compactMap { $0 as? [String: Any] }
            .sorted { left, right in
                let l = (left["updated_at"] as? TimeInterval) ?? (left["started_at"] as? TimeInterval) ?? 0
                let r = (right["updated_at"] as? TimeInterval) ?? (right["started_at"] as? TimeInterval) ?? 0
                return l > r
            }
            .first
    }

    private var historySection: some View {
        Section {
            if !history.isEmpty {
                HStack {
                    Button {
                        withAnimation {
                            isSelectingHistory.toggle()
                            if !isSelectingHistory { selectedHistoryIDs.removeAll() }
                        }
                    } label: { V3LocalizedText(isSelectingHistory ? "Done" : "Select") }
                    Spacer()
                    Button("Clear All", role: .destructive) { showClearHistoryConfirmation = true }
                }
                // Keep buttons independently tappable inside the same Form row.
                .buttonStyle(.borderless)
                if isSelectingHistory {
                    HStack {
                        V3LocalizedText("\(selectedHistoryIDs.count) selected").foregroundColor(.secondary)
                        Spacer()
                        Button("Delete Selected", role: .destructive, action: deleteSelectedHistory)
                            .disabled(selectedHistoryIDs.isEmpty)
                    }
                    .buttonStyle(.borderless)
                }
            }
            if history.isEmpty {
                Text("No refreshes recorded").foregroundColor(.secondary)
            }
            // The scheduler already caps retention at 50. Do not hide the older
            // 30 entries from selection while Clear All still deletes them.
            ForEach(history) { entry in historyRow(entry) }
        } header: {
            Text("History")
        } footer: {
            Text("Swipe right to reveal Delete, or use Select to delete several entries. Deleting history does not change refresh status or scheduled tasks.")
        }
    }

    @ViewBuilder
    private func historyRow(_ entry: LiveContainerRefreshHistoryEntry) -> some View {
        if isSelectingHistory {
            Button { toggleSelection(entry.id) } label: { historyContent(entry) }
                .buttonStyle(.plain)
                .accessibilityValue(Text(verbatim: V3Localization.prose(selectedHistoryIDs.contains(entry.id) ? "Selected" : "Not selected", language: .resolve(dateLocale.identifier))))
                .accessibilityAddTraits(selectedHistoryIDs.contains(entry.id) ? [.isSelected] : [])
        } else {
            historyContent(entry)
                // Preserve a physical rightward gesture in LTR and RTL layouts.
                .swipeActions(edge: layoutDirection == .rightToLeft ? .trailing : .leading, allowsFullSwipe: false) {
                    Button(role: .destructive) { deleteHistoryEntry(id: entry.id) } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                .accessibilityAction(named: Text("Delete")) { deleteHistoryEntry(id: entry.id) }
        }
    }

    private func historyContent(_ entry: LiveContainerRefreshHistoryEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if isSelectingHistory {
                Image(systemName: selectedHistoryIDs.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(selectedHistoryIDs.contains(entry.id) ? .accentColor : .secondary)
                    .font(.title3)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: LiveContainerRefreshHistoryPresentation.title(
                    source: entry.values["source"], result: entry.values["result"], language: .resolve(dateLocale.identifier)))
                    .fixedSize(horizontal: false, vertical: true)
                if let rawDate = entry.values["date"], let date = ISO8601DateFormatter().date(from: rawDate) {
                    Text(V3Localization.date(date, date: .abbreviated, time: .shortened, language: .resolve(dateLocale.identifier)))
                        .font(.caption).foregroundColor(.secondary)
                } else if let rawDate = entry.values["date"] {
                    // Older non-ISO entries remain an explicit diagnostic timestamp.
                    Text(verbatim: rawDate).font(.caption).foregroundColor(.secondary)
                }
                if let detail = entry.values["detail"], !detail.isEmpty {
                    V3LocalizedText(detail).font(.caption2).foregroundColor(.secondary)
                    DisclosureGroup("Technical details") {
                        Text(verbatim: detail).font(.caption2).textSelection(.enabled)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .contentShape(Rectangle())
    }

    private func toggleSelection(_ id: String) {
        if selectedHistoryIDs.contains(id) { selectedHistoryIDs.remove(id) }
        else { selectedHistoryIDs.insert(id) }
    }

    private func notifyScheduleChanged() {
        NotificationCenter.default.post(name: Notification.Name("LiveContainerAutoRefreshScheduleChanged"), object: nil)
    }

    // V3_REFRESH_PREREQUISITE_POLICY_V1: one policy, evaluated before the
    // scheduler notification. A nil store (this view can be presented outside the
    // inherited environment) is treated as unknown, which never blocks.
    private var manualRefreshBlocked: Bool {
        guard let status = v3Status else { return false }
        return V3PairingPresentationPolicy.state(
            statusConnected: status.connected, pairingStatus: status.pairing) == .unsatisfied
    }

    private func reviewUncertainty() {
        switch LiveContainerAutoRefreshScheduler.uncertaintyAdmission() {
        case .proceed:
            uncertaintyNotice = ""
        case .acknowledge(let ticket):
            uncertaintyNotice = ""
            uncertaintyTicket = ticket
            showUncertaintyAcknowledgment = true
        case .blocked:
            uncertaintyNotice = V3RefreshUncertaintyAcknowledgmentPolicy.blockedMessage
        }
    }

    private func notifyManualRefresh() {
        guard case .proceed = LiveContainerAutoRefreshScheduler.uncertaintyAdmission() else {
            reviewUncertainty()
            return
        }
        uncertaintyNotice = ""
        // Defence in depth: the button is already disabled, and this guard makes
        // it impossible for any caller to post a mutation for a known-missing
        // pairing file.
        guard !manualRefreshBlocked else { return }
        let requestID = UUID().uuidString
        NotificationCenter.default.post(name: Notification.Name("LiveContainerAutoRefreshRunNow"), object: nil,
                                        userInfo: ["requestID": requestID, "origin": "refreshManager"])
        manualRefreshRequest = requestID
    }

    private func deleteHistoryEntry(id: String) {
        withAnimation {
            LiveContainerRefreshHistoryStore.delete(ids: [id], in: defaults)
            reloadHistory()
        }
    }

    private func deleteSelectedHistory() {
        withAnimation {
            LiveContainerRefreshHistoryStore.delete(ids: selectedHistoryIDs, in: defaults)
            selectedHistoryIDs.removeAll()
            isSelectingHistory = false
            reloadHistory()
        }
    }

    private func clearHistory() {
        withAnimation {
            LiveContainerRefreshHistoryStore.clear(in: defaults)
            selectedHistoryIDs.removeAll()
            isSelectingHistory = false
            reloadHistory()
        }
    }

    private func reloadHistory() {
        history = LiveContainerRefreshHistoryStore.entries(in: defaults)
        selectedHistoryIDs.formIntersection(Set(history.map(\.id)))
        if history.isEmpty { isSelectingHistory = false }
    }
}
