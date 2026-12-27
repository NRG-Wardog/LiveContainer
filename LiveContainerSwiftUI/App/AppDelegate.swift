import UIKit
import SwiftUI
import Intents
import Foundation
import BackgroundTasks
import SideStoreSupport
import UserNotifications

@objc class AppDelegate: UIResponder, UIApplicationDelegate {
        
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? ) -> Bool {
        application.shortcutItems = nil
        NotificationCenter.default.addObserver(forName: Notification.Name("V3TargetedRefreshResult"), object: nil, queue: .main) { notification in
            let result = notification.userInfo?["result"] as? String ?? "unknown"
            let detail = notification.userInfo?["detail"] as? String ?? ""
            Task { @MainActor in LiveContainerAutoRefreshScheduler.record(source: "manual_selected_app", result: result, detail: detail) }
        }
        // LC_REFRESH_HOST_V2
        UNUserNotificationCenter.current().delegate = self
        // V3_RUNTIME_SHARED_REFRESH_STORE_V1: the host owns the App Group
        // selection. Publish it before any shared refresh state is touched, so
        // the embedded service, which cannot see LiveContainer's Objective-C
        // helper, resolves the identical group instead of a packaged name.
        V3SharedAppGroup.publishRuntimeGroup(LCSharedUtils.appGroupID())
        // V3_CONTAINER_BUILDS_V1
        if V3ContainerPlacement.isSecondary {
            V3ContainerBuilds.remember(V3ContainerBuilds.own, for: LCUtils.appUrlScheme(), in: LCUtils.appGroupUserDefault)
        }
        LiveContainerAutoRefreshScheduler.register()
        LiveContainerAutoRefreshScheduler.recoverAfterLaunchOrResume()
        LiveContainerAutoRefreshScheduler.schedule()
        NotificationCenter.default.addObserver(forName: Notification.Name("LiveContainerAutoRefreshScheduleChanged"), object: nil, queue: .main) { _ in
            Task { @MainActor in LiveContainerAutoRefreshScheduler.scheduleChanged() }
        }
        NotificationCenter.default.addObserver(forName: Notification.Name("LiveContainerAutoRefreshRunNow"), object: nil, queue: .main) { notification in
            guard let request = V3ShortcutRefreshRequest(userInfo: notification.userInfo) else {
                NSLog("[V3_REFRESH] RUN_NOW_REJECTED reason=invalid_request_identity")
                return
            }
            let requestID = request.requestID
            let origin = request.origin
            Task { @MainActor in LiveContainerAutoRefreshScheduler.runNow(requestID: requestID, origin: origin) }
        }
        // USER_INITIATED_CANCEL: cancels the in-flight refresh work. It never
        // releases mutation ownership; a dispatched change stays uncertain
        // until it is reconciled against device state.
        NotificationCenter.default.addObserver(forName: Notification.Name("LiveContainerAutoRefreshCancel"), object: nil, queue: .main) { notification in
            let runID = notification.userInfo?["runID"] as? String ?? ""
            let requestID = notification.userInfo?["requestID"] as? String ?? ""
            Task { @MainActor in LiveContainerAutoRefreshScheduler.requestCancellation(runID: runID, requestID: requestID) }
        }
        NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                LiveContainerAutoRefreshScheduler.recoverAfterLaunchOrResume()
                LiveContainerAutoRefreshScheduler.screenBecameActive()
            }
        }
        NotificationCenter.default.addObserver(forName: UIScene.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                LiveContainerAutoRefreshScheduler.cancelWaitingStart()
                LiveContainerAutoRefreshScheduler.schedule()
            }
        }
        UserDefaults.standard.removeObject(forKey: "LCNeedToAcquireJIT")
        
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            // Fix launching app if user opens JIT waiting dialog and kills the app. Won't trigger normally.
            if DataManager.shared.model.isJITModalOpen && !UserDefaults.standard.bool(forKey: "LCKeepSelectedWhenQuit"){
                UserDefaults.standard.removeObject(forKey: "selected")
                UserDefaults.standard.removeObject(forKey: "selectedContainer")
            }
        }
        
        // allow new scene pop up as a new fullscreen window
        method_exchangeImplementations(
            class_getInstanceMethod(UIApplication.self, #selector(UIApplication.requestSceneSessionActivation(_ :userActivity:options:errorHandler:)))!,
            class_getInstanceMethod(UIApplication.self, #selector(UIApplication.hook_requestSceneSessionActivation(_:userActivity:options:errorHandler:)))!)

        // remove symbol caches if user upgraded iOS
        if let lastIOSBuildVersion = LCUtils.appGroupUserDefault.string(forKey: "LCLastIOSBuildVersion"),
           let currentVersion = UIDevice.current.buildVersion,
           lastIOSBuildVersion == currentVersion {
            
        } else {
            LCUtils.appGroupUserDefault.removeObject(forKey: "symbolOffsetCache")
            LCUtils.appGroupUserDefault.setValue(UIDevice.current.buildVersion, forKey: "LCLastIOSBuildVersion")
        }
        
        return true
    }
    
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
    
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        switch intent {
        case is ViewAppIntent: return ViewAppIntentHandler()
        default:
            return nil
        }
    }
}

// Foundation-only policy. Kept outside Python strings so swiftc checks the real code.
import Foundation

struct LiveContainerRefreshTaskIdentifiers: Equatable {
    let processing: String
    let watchdog: String

    static func resolve(info: [String: Any]) throws -> Self {
        let suffix = ".sidestore.automatic-refresh"
        let permitted = info["BGTaskSchedulerPermittedIdentifiers"] as? [String] ?? []
        let candidates = permitted.filter { $0.hasSuffix(suffix) }
        guard candidates.count == 1, Set(permitted).count == permitted.count,
              permitted.contains(candidates[0] + ".watchdog") else {
            throw NSError(domain: "LiveContainerRefresh.Configuration", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "This installation has missing or ambiguous background task identifiers. Reinstall a corrected build; manual refresh remains available."])
        }
        let modes = Set(info["UIBackgroundModes"] as? [String] ?? [])
        guard modes.contains("processing"), modes.contains("fetch") else {
            throw NSError(domain: "LiveContainerRefresh.Configuration", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "This installation is missing the processing or fetch background mode. Manual refresh remains available."])
        }
        // The installed allowlist is authoritative. An external signer may leave
        // these IDs unchanged OR rewrite them. Do not invent a team-qualified ID.
        return Self(processing: candidates[0], watchdog: candidates[0] + ".watchdog")
    }
}

struct LiveContainerRefreshPolicy {
    static let day: TimeInterval = 24 * 60 * 60

    /// How long before the chosen time a refresh may already run. iOS picks the moment itself, usually at
    /// night while the phone charges, so a morning target has to include the night before it.
    static func lead(frequency: String) -> TimeInterval {
        switch frequency {
        case "daily": return day / 2
        case "weekly": return day
        default: return 60 * 60
        }
    }

    /// When a refresh that has not come yet counts as missing: after whole days, because each of them had a
    /// night, and only between 9:00 and 21:00.
    static func overdueDate(wanted: Date, days: Double = 1, calendar: Calendar = .autoupdatingCurrent) -> Date {
        let date = wanted.addingTimeInterval(days * day)
        guard !(9..<21).contains(calendar.component(.hour, from: date)) else { return date }
        return calendar.nextDate(after: date, matching: DateComponents(hour: 9, minute: 0, second: 0),
                                 matchingPolicy: .nextTime) ?? date
    }

    /// The next moment to say so: once a day for as long as no refresh is confirmed.
    static func warningDate(wanted: Date, now: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        var days = max(1, (now.timeIntervalSince(wanted) / day).rounded(.down))
        while overdueDate(wanted: wanted, days: days, calendar: calendar) <= now { days += 1 }
        return overdueDate(wanted: wanted, days: days, calendar: calendar)
    }

    static func earliestUsefulDate(now: Date, deadline: Date, lead: TimeInterval,
                                   eligible: Date?, retry: Date?) -> Date {
        [now, deadline.addingTimeInterval(-lead), eligible ?? now, retry ?? now].max()!
    }

    static func workIsDue(now: Date, eligible: Date?, retry: Date?, pendingHandoff: Bool,
                          retryExhausted: Bool, manual: Bool) -> Bool {
        if pendingHandoff { return false }
        if manual { return true }
        if retryExhausted { return false }
        if let retry, retry > now { return false }
        if let eligible, eligible > now { return false }
        return true
    }

    static func retryDelay(failureCount: Int) -> TimeInterval? {
        let delays: [TimeInterval] = [5 * 60, 20 * 60, 60 * 60]
        guard (1...delays.count).contains(failureCount) else { return nil }
        return delays[failureCount - 1]
    }

    static func isUserActionFailure(_ error: NSError) -> Bool {
        // Classify by concrete domain/code, not by guessing from localized text.
        error.domain == "LiveContainerRefresh.Configuration" ||
        error.domain == "com.SideStore.Authentication" ||
        error.domain == "LiveContainerRefresh.UnsupportedOS"
    }
}

/// Thread-safe terminal claim shared by completion and expiration callbacks.
/// A late async completion must not call setTaskCompleted for a second time.
final class LiveContainerRefreshCompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    @discardableResult
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return false }
        finished = true
        return true
    }
}

/// Reads validity metadata from the installed, OS-signed host bundle, never
/// from SideStore's optimistic database result. This is metadata inspection,
/// NOT independent cryptographic validation of the CMS signer/certificate.
struct LiveContainerHostProfile {
    let identifier: String
    let uuid: String
    let expiration: Date

    static func read(at url: URL, expectedBundleID: String) throws -> Self {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= 2 * 1024 * 1024,
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try PropertyListSerialization.propertyList(
                  from: data.subdata(in: start.lowerBound..<end.upperBound), options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let identifier = entitlements["application-identifier"] as? String,
              let prefixes = plist["ApplicationIdentifierPrefix"] as? [String],
              prefixes.contains(where: { identifier == $0 + "." + expectedBundleID }),
              let uuid = plist["UUID"] as? String, !uuid.isEmpty,
              let expiration = plist["ExpirationDate"] as? Date else {
            throw NSError(domain: "LiveContainerRefresh.Verification", code: 1002,
                userInfo: [NSLocalizedDescriptionKey: "The installed host provisioning profile could not be read or its identity does not match. Refresh success has not been verified."])
        }
        return Self(identifier: identifier, uuid: uuid, expiration: expiration)
    }
}

import Network
import Darwin

// V3_VPN_HANDOFF_OWNER_BEGIN
// Pure owner used by the activation flow and its host-side interleaving harness.
// It also makes callbacks arriving after settlement harmless.
@MainActor
final class LiveContainerVPNActivationWaiter {
    enum Outcome: Equatable {
        case returned
        case openFailed
        case timedOut
        case cancelled
    }

    let runID: String
    private let onSettle: @MainActor (String, Outcome) -> Void
    private var continuation: CheckedContinuation<Outcome, Never>?
    private(set) var outcome: Outcome?

    init(runID: String, onSettle: @escaping @MainActor (String, Outcome) -> Void = { _, _ in }) {
        self.runID = runID
        self.onSettle = onSettle
    }

    func value() async -> Outcome {
        await withCheckedContinuation { continuation in
            if let outcome {
                continuation.resume(returning: outcome)
            } else {
                self.continuation = continuation
            }
        }
    }

    @discardableResult
    func settle(_ outcome: Outcome) -> Bool {
        guard self.outcome == nil else { return false }
        self.outcome = outcome
        onSettle(runID, outcome)
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: outcome)
        return true
    }
}

@MainActor
final class LiveContainerVPNActivationState {
    var leftHost = false
}

enum LiveContainerVPNReturnMarkerPolicy {
    static func marker(runID: String, requestedAt: Date) -> [String: Any]? {
        guard UUID(uuidString: runID)?.uuidString == runID else { return nil }
        return ["run_id": runID, "requested_at": requestedAt]
    }

    static func owner(in value: Any?) -> String? {
        guard let marker = value as? [String: Any],
              let runID = marker["run_id"] as? String,
              UUID(uuidString: runID)?.uuidString == runID,
              marker["requested_at"] is Date else { return nil }
        return runID
    }

    static func requestedAt(in value: Any?) -> Date? {
        if let marker = value as? [String: Any], owner(in: marker) != nil {
            return marker["requested_at"] as? Date
        }
        // A Date marker is the prior on-disk format. Consume it once so an
        // upgrade during VPN activation keeps its existing return behavior.
        return value as? Date
    }

    static func isSameMarker(_ first: Any?, _ second: Any?) -> Bool {
        if let firstOwner = owner(in: first),
           let secondOwner = owner(in: second) {
            let firstDate = (first as? [String: Any])?["requested_at"] as? Date
            let secondDate = (second as? [String: Any])?["requested_at"] as? Date
            return firstOwner == secondOwner && firstDate == secondDate
        }
        if owner(in: first) == nil, owner(in: second) == nil,
           let firstDate = first as? Date, let secondDate = second as? Date {
            return firstDate == secondDate
        }
        return false
    }

    static func isOwned(by runID: String, value: Any?) -> Bool {
        owner(in: value) == runID
    }

    static func shouldConsume(requestedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(requestedAt)
        return age >= 0 && age < 120
    }

    static func shouldResume(_ value: Any?, now: Date) -> Bool {
        guard let requestedAt = requestedAt(in: value) else { return false }
        return shouldConsume(requestedAt: requestedAt, now: now)
    }
}
// V3_VPN_HANDOFF_OWNER_END

// V3_VPN_REFRESH_RECOVERY_V1: interface presence is only an observation.
// A retry needs complete pre-mutation evidence from the real refresh pipeline;
// never infer a recoverable VPN failure from arbitrary native error text here.
enum LiveContainerVPNRefreshRecoveryPolicy {
    static func eligibleFailure(_ failure: CombinedFailure, runID: String) -> Bool {
        guard failure.operation == "refresh", failure.correlationID == runID,
              failure.stage == .command, failure.code == .failed,
              failure.sourceStep == .refreshReadiness, failure.safeCause == nil,
              failure.retryable != false else { return false }
        return namesMissingVPN(failure.signingContext)
    }

    /// The finite readiness observations that connecting LocalDevVPN can resolve.
    static func namesMissingVPN(_ context: [String: String]) -> Bool {
        let kind = context["refresh_failure_kind"]
        let reason = context["refresh_readiness_reason"]
        return (kind == "noVPN" && reason == "vpnUnavailable") ||
            (kind == "invalidVPN" && reason == "peerProbeFailed") ||
            (kind == "noDevice" && reason == "peerAddressUnavailable")
    }

    static func permitsRecovery(error: Error, runID: String, source: String,
                                hasBackgroundTask: Bool, activationAlreadyAttempted: Bool,
                                activeRunID: String?, expectedRunID: String?,
                                requestID: String?, activeRequestID: String?, record: [String: Any]?,
                                hostHandoffPending: Bool, uncertainMutationRunID: String?,
                                manifest: [String: Any]?) -> Bool {
        guard source == "manual", !hasBackgroundTask,
              !activationAlreadyAttempted, activeRunID == runID, expectedRunID == runID,
              let requestID, UUID(uuidString: requestID)?.uuidString == requestID,
              activeRequestID == requestID, let record,
              record["run_id"] as? String == runID, record["request_id"] as? String == requestID,
              record["state"] as? String == "running",
              !hostHandoffPending, uncertainMutationRunID == nil,
              let failure = error as? CombinedFailure, eligibleFailure(failure, runID: runID),
              let manifest, CombinedVerification.hasCompleteTerminalResults(manifest, runID: runID),
              manifest["host_handoff"] as? Bool != true,
              let entries = manifest["results"] as? [[String: Any]] else { return false }
        // A selected batch error alone cannot prove that another app was not
        // installed. Every attempted app must have the same safe early boundary.
        return entries.allSatisfy { entry in
            guard entry["success"] as? Bool == false,
                  let wire = entry["failure"] as? [String: Any],
                  wire["correlationID"] as? String == runID,
                  let failure = CombinedFailure.decode(wire, expectedID: runID) else { return false }
            return eligibleFailure(failure, runID: runID)
        }
    }

    // The actual scheduler uses this one-shot orchestration. Fixture closures
    // replace only external effects, not retry/cancellation decisions.
    @MainActor
    static func run(attempt: () async throws -> Void,
                    mayRecover: (Error) -> Bool,
                    activate: () async throws -> Void,
                    settle: () async throws -> Void,
                    prepareRetry: () throws -> Void) async throws {
        try Task.checkCancellation()
        do { try await attempt() }
        catch {
            try Task.checkCancellation()
            guard mayRecover(error) else { throw error }
            let stopped = error
            do { try await activate() }
            catch {
                // LocalDevVPN did not open, so nothing was tried. The first failure still says what
                // is wrong, also to a person who uses another VPN app.
                let native = error as NSError
                guard native.domain == "LiveContainerRefresh.Network", native.code == 3 else { throw error }
                throw stopped
            }
            try Task.checkCancellation()
            try await settle()
            try Task.checkCancellation()
            try prepareRetry()
            // Deliberately outside a retry loop. A second failure is final for
            // this attempt, regardless of whether it still describes the VPN.
            try await attempt()
        }
    }
}

// V3_INSTALL_VPN_RECOVERY_V1: an install that stopped at the device readiness
// check gets the refresh VPN step: one activation, then one new attempt.
enum LiveContainerVPNInstallRecoveryPolicy {
    static let operations: Set<String> = ["install", "installURL", "installSharedIPA", "update"]

    static func permitsRecovery(failure: CombinedFailure, requestOperation: String, sessionID: String,
                                backendSettled: Bool?, outcomeUnknown: Bool,
                                activationAlreadyAttempted: Bool, cancellationRequested: Bool,
                                activeRefreshRunID: String?) -> Bool {
        guard operations.contains(requestOperation), ["install", "update"].contains(failure.operation),
              !activationAlreadyAttempted, !cancellationRequested,
              // Never leave the app while a refresh owns the device.
              (activeRefreshRunID ?? "").isEmpty,
              backendSettled == true, !outcomeUnknown,
              failure.correlationID == sessionID,
              failure.stage == .command, failure.code == .failed,
              failure.sourceStep == .refreshReadiness, failure.safeCause == nil,
              failure.retryable != false,
              // This evidence is only valid when no mutation was admitted.
              failure.installContext?.retry == .notRequired else { return false }
        return LiveContainerVPNRefreshRecoveryPolicy.namesMissingVPN(failure.signingContext)
    }
}

enum LiveContainerVPNOnDemandReadinessPolicy {
    static func shouldDeferToOwnedProbe(isBackground: Bool, tunnelPresent: Bool,
                                       foregroundActivationAllowed: Bool) -> Bool {
        isBackground && !tunnelPresent && !foregroundActivationAllowed
    }
}

// V3_COLD_VPN_OBSERVATION_BEGIN
/// Interface observation is deliberately weaker than SideStore's owned device
/// readiness. This wait never opens a URL or dispatches/replays a refresh.
enum LiveContainerVPNPostActivationPolicy {
    struct Observation {
        let wifi: Bool?
        let tunnel: Bool
        let background: Bool
    }
    enum Outcome: Equatable { case observed, wifiUnavailable, tunnelUnavailable }
    static let budget: TimeInterval = 10
    static let interval: TimeInterval = 0.25

    @MainActor
    static func wait(now: () -> TimeInterval, observe: () -> Observation,
                     ownsRun: () -> Bool,
                     sleep: (UInt64) async throws -> Void) async throws -> Outcome {
        let start = now()
        guard start.isFinite else { throw CancellationError() }
        var lastWiFi: Bool?
        func expired() -> Outcome { lastWiFi == true ? .tunnelUnavailable : .wifiUnavailable }
        // The monotonic deadline is authoritative. This additional finite bound
        // also fails closed if an injected/broken clock never advances.
        for _ in 0..<128 {
            try Task.checkCancellation()
            guard ownsRun() else { throw CancellationError() }
            let elapsed = now() - start
            guard elapsed.isFinite, elapsed >= 0 else { throw CancellationError() }
            guard elapsed < budget else { return expired() }
            let observation = observe()
            lastWiFi = observation.wifi
            try Task.checkCancellation()
            guard ownsRun(), !observation.background else { throw CancellationError() }
            let observedElapsed = now() - start
            guard observedElapsed.isFinite, observedElapsed >= 0 else { throw CancellationError() }
            guard observedElapsed < budget else { return expired() }
            if observation.wifi == true && observation.tunnel { return .observed }
            let remaining = budget - observedElapsed
            try await sleep(UInt64(min(interval, remaining) * 1_000_000_000))
        }
        return expired()
    }
}

enum LiveContainerVPNPostActivationOwnership {
    static func matches(runID: String, requestID: String?, source: String,
                        inMemoryRunID: String?, storedRunID: String?, expectedRunID: String?,
                        storedRequestID: String?, record: [String: Any]?, gateFinished: Bool,
                        hostHandoffPending: Bool, uncertainMutationRunID: String?) -> Bool {
        guard !gateFinished, UUID(uuidString: runID)?.uuidString == runID,
              inMemoryRunID == runID, storedRunID == runID, expectedRunID == runID,
              storedRequestID == requestID, let record,
              record["run_id"] as? String == runID,
              record["request_id"] as? String == (requestID ?? ""),
              record["source"] as? String == source,
              record["state"] as? String == "running",
              !hostHandoffPending, uncertainMutationRunID == nil else { return false }
        return true
    }
}

@MainActor
final class LiveContainerVPNPathObservation {
    var wifi: Bool?
}
// V3_COLD_VPN_OBSERVATION_END

// One-shot checks owned by an actual refresh run. No idle monitoring.
@MainActor
enum LiveContainerNetworkPreflight {
    private static let pendingKey = "liveContainerPendingVPNRefresh"
    private static var defaults: UserDefaults { LiveContainerAutoRefreshScheduler.defaults }

    // Consume once on a fresh host launch; never replay an expired handoff.
    // The run identity is retained while a live owner exists and validated for
    // new-format markers. A recent legacy Date is consumed once for upgrades.
    static func consumePendingReturn() -> Bool {
        guard let value = defaults.object(forKey: pendingKey) else { return false }
        guard LiveContainerVPNReturnMarkerPolicy.requestedAt(in: value) != nil else {
            defaults.removeObject(forKey: pendingKey)
            return false
        }
        // Do not consume a newer run's marker if another process replaced it.
        guard LiveContainerVPNReturnMarkerPolicy.isSameMarker(
            value, defaults.object(forKey: pendingKey)) else { return false }
        defaults.removeObject(forKey: pendingKey)
        guard LiveContainerVPNReturnMarkerPolicy.shouldResume(value, now: Date()) else {
            print("[AUTO_REFRESH] LOCALDEVVPN_VERIFY_FAIL reason=expired_handoff")
            return false
        }
        return true
    }
    private static func failure(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "LiveContainerRefresh.Network", code: code,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func wifiAvailable() async -> Bool {
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        return await withCheckedContinuation { continuation in
            var completed = false
            func finish(_ available: Bool) {
                guard !completed else { return }
                completed = true
                monitor.cancel()
                continuation.resume(returning: available)
            }
            monitor.pathUpdateHandler = { path in
                let available = path.status == .satisfied && path.usesInterfaceType(.wifi)
                Task { @MainActor in finish(available) }
            }
            monitor.start(queue: DispatchQueue(label: "LiveContainer.WiFiPreflight"))
            // Bound a single pending OS path request; this is not a retry loop.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                finish(false)
            }
        }
    }

    static func hasTunnelInterface() -> Bool {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return false }
        defer { freeifaddrs(first) }
        var current = first
        while let entry = current {
            if String(cString: entry.pointee.ifa_name).hasPrefix("utun"),
               entry.pointee.ifa_flags & UInt32(IFF_UP) != 0 { return true }
            current = entry.pointee.ifa_next
        }
        return false
    }

    // V3_VPN_ACTIVATION_EVIDENCE_BEGIN
    /// Bounded, non-secret host evidence for one activation attempt. It records
    /// only what this process observed. It never claims provider identity,
    /// transport or CoreDevice/RSD readiness: the owned service pipeline decides
    /// those, and its manifest/failure remains the authoritative record.
    enum LiveContainerVPNActivationEvidence {
        static let recordKey = "vpn_activation"
        static let summaryKey = "vpn_activation_summary"
        static let schema = "LiveContainerVPNActivationEvidenceV1"
        static let keys = ["schema", "activation_requested", "activation_method",
                           "app_returned", "tunnel_observed", "settle_outcome",
                           "transport_ready", "final_admission"]

        static func merged(_ existing: [String: String]?,
                           _ update: [String: String]) -> [String: String] {
            var result = existing ?? [:]
            for (key, value) in update where keys.contains(key) {
                let filtered = value.filter { $0.isASCII && $0 != "\n" && $0 != "\r" }
                result[key] = String(filtered.prefix(64))
            }
            return result
        }

        static func summary(_ evidence: [String: String]?) -> String? {
            guard let evidence, evidence["schema"] == schema else { return nil }
            return keys.filter { $0 != "schema" }.map {
                "\($0)=\(evidence[$0] ?? "unknown")"
            }.joined(separator: " ")
        }

        /// What this process has observed before any activation decision.
        static func initial(tunnelPresent: Bool) -> [String: String] {
            ["activation_requested": "no", "activation_method": "none",
             "app_returned": "not_requested",
             "tunnel_observed": tunnelPresent ? "present" : "absent",
             "settle_outcome": "not_reached",
             "transport_ready": "not_recorded",
             "final_admission": "not_attempted"]
        }

        /// One foreground URL-scheme activation request. The final admission is
        /// recorded only when the attempt resolves.
        static func foregroundRequested() -> [String: String] {
            ["activation_requested": "yes", "activation_method": "url_scheme",
             "app_returned": "not_requested", "final_admission": "not_attempted"]
        }

        /// Admission of the original request after the VPN stage. Interface
        /// presence is an observation, never a claim of live transport: the
        /// owned pipeline still verifies provider identity and readiness.
        static func resumed(tunnelPresent: Bool) -> [String: String] {
            ["tunnel_observed": tunnelPresent ? "present" : "absent",
             "transport_ready": "owned_pipeline_pending",
             "final_admission": "resume_original_request"]
        }

        /// No admission: a preflight or activation failure stopped the run
        /// before any mutation.
        static func stopped() -> [String: String] {
            ["final_admission": "stop_before_mutation"]
        }
    }

    /// Merge host activation evidence into the exact active run record. This is
    /// diagnostic state only: it never authorizes a retry or a mutation, and a
    /// terminal record is never reopened.
    private static func recordActivation(_ fields: [String: String], runID: String) {
        guard UUID(uuidString: runID)?.uuidString == runID else { return }
        let key = LiveContainerAutoRefreshScheduler.runLedgerKey
        var ledger = defaults.dictionary(forKey: key) ?? [:]
        guard var record = ledger[runID] as? [String: Any],
              !["completed", "failed"].contains(record["state"] as? String ?? "") else { return }
        let stored = (record[LiveContainerVPNActivationEvidence.recordKey] as? [String: Any] ?? [:])
            .compactMapValues { $0 as? String }
        var update = fields
        update["schema"] = LiveContainerVPNActivationEvidence.schema
        let evidence = LiveContainerVPNActivationEvidence.merged(stored, update)
        record[LiveContainerVPNActivationEvidence.recordKey] = evidence
        record[LiveContainerVPNActivationEvidence.summaryKey] =
            LiveContainerVPNActivationEvidence.summary(evidence)
        record["updated_at"] = Date().timeIntervalSince1970
        ledger[runID] = record
        defaults.set(ledger, forKey: key)
    }

    private static func recordActiveActivation(_ fields: [String: String]) {
        guard let runID = defaults.string(forKey: LiveContainerAutoRefreshScheduler.activeRunKey) else { return }
        recordActivation(fields, runID: runID)
    }
    // V3_VPN_ACTIVATION_EVIDENCE_END

    /// Record that the original request is admitted again after a successful
    /// foreground activation. Interface presence stays an observation: the
    /// owned pipeline still decides transport readiness.
    static func recordResumedAdmission(runID: String) {
        recordActivation(LiveContainerVPNActivationEvidence.resumed(tunnelPresent: hasTunnelInterface()),
                         runID: runID)
    }

    /// `resumesRefresh` stores the marker that starts a refresh when the host is
    /// relaunched during the handoff. An install must never leave one behind.
    static func enableInForeground(runID: String, resumesRefresh: Bool = true) async throws {
        try Task.checkCancellation()
        guard UUID(uuidString: runID)?.uuidString == runID else { throw CancellationError() }
        recordActivation(LiveContainerVPNActivationEvidence.foregroundRequested(), runID: runID)
        guard UIApplication.shared.applicationState == .active,
              let scheme = UserDefaults.lcAppUrlScheme(), !scheme.isEmpty else {
            recordActivation(["final_admission": "stop_before_mutation"], runID: runID)
            print("[AUTO_REFRESH] LOCALDEVVPN_ACTIVATION_FAILED reason=foreground_or_callback_unavailable")
            throw failure(3, "Open LiveContainer in the foreground, then enable LocalDevVPN and retry refresh.")
        }
        var components = URLComponents(string: "localdevvpn://enable")!
        components.queryItems = [URLQueryItem(name: "scheme", value: scheme)]
        guard let url = components.url else { throw failure(3, "The LocalDevVPN activation link is unavailable.") }
        try Task.checkCancellation()
        guard let marker = LiveContainerVPNReturnMarkerPolicy.marker(runID: runID, requestedAt: Date()) else {
            throw CancellationError()
        }
        if resumesRefresh { defaults.set(marker, forKey: pendingKey) }
        var observers: [NSObjectProtocol] = []
        var timeout: DispatchWorkItem?
        let waiter = LiveContainerVPNActivationWaiter(runID: runID) { ownerRunID, _ in
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
            timeout?.cancel()
            timeout = nil
            Self.clearPendingReturn(ownedBy: ownerRunID)
        }
        let activationState = LiveContainerVPNActivationState()
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in activationState.leftHost = true }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                guard activationState.leftHost else { return }
                // A user can also return manually. Neither event proves VPN readiness.
                print("[AUTO_REFRESH] LOCALDEVVPN_RETURN_RECEIVED")
                waiter.settle(.returned)
            }
        })
        let timeoutWork = DispatchWorkItem {
            Task { @MainActor in waiter.settle(.timedOut) }
        }
        timeout = timeoutWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timeoutWork)
        print("[AUTO_REFRESH] LOCALDEVVPN_ENABLE_REQUESTED run_id=\(runID)")
        UIApplication.shared.open(url, options: [:]) { opened in
            Task { @MainActor in if !opened { waiter.settle(.openFailed) } }
        }
        let outcome = await withTaskCancellationHandler {
            await waiter.value()
        } onCancel: {
            Task { @MainActor in waiter.settle(.cancelled) }
        }
        if Task.isCancelled {
            waiter.settle(.cancelled)
            recordActivation(["app_returned": "cancelled",
                              "final_admission": "cancelled"], runID: runID)
            throw CancellationError()
        }
        switch outcome {
        case .returned:
            recordActivation(["app_returned": "returned"], runID: runID)
            return
        case .openFailed:
            recordActivation(["app_returned": "open_failed",
                              "final_admission": "stop_before_mutation"], runID: runID)
            print("[AUTO_REFRESH] LOCALDEVVPN_ACTIVATION_FAILED reason=open_failed")
            throw failure(3, "LiveContainer could not open LocalDevVPN. Open it, enable the connection, then retry refresh.")
        case .timedOut:
            recordActivation(["app_returned": "timed_out",
                              "final_admission": "stop_before_mutation"], runID: runID)
            print("[AUTO_REFRESH] LOCALDEVVPN_ACTIVATION_FAILED reason=return_timed_out")
            throw failure(4, "LocalDevVPN did not return before the activation wait ended. Return to LiveContainer and retry after enabling it.")
        case .cancelled:
            recordActivation(["app_returned": "cancelled",
                              "final_admission": "cancelled"], runID: runID)
            throw CancellationError()
        }
    }

    private static func clearPendingReturn(ownedBy runID: String) {
        guard LiveContainerVPNReturnMarkerPolicy.isOwned(
            by: runID, value: defaults.object(forKey: pendingKey)) else { return }
        defaults.removeObject(forKey: pendingKey)
    }

    static func settleAfterActivation(ownsRun: @escaping @MainActor () -> Bool) async throws {
        try Task.checkCancellation()
        guard ownsRun() else { throw CancellationError() }
        let observation = LiveContainerVPNPathObservation()
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        monitor.pathUpdateHandler = { path in
            let available = path.status == .satisfied && path.usesInterfaceType(.wifi)
            Task { @MainActor in observation.wifi = available }
        }
        monitor.start(queue: DispatchQueue(label: "LiveContainer.VPNActivationObservation"))
        defer { monitor.pathUpdateHandler = nil; monitor.cancel() }
        let outcome: LiveContainerVPNPostActivationPolicy.Outcome
        do {
            outcome = try await LiveContainerVPNPostActivationPolicy.wait(
                now: { ProcessInfo.processInfo.systemUptime },
                observe: { .init(wifi: observation.wifi, tunnel: hasTunnelInterface(),
                                 background: UIApplication.shared.applicationState == .background) },
                ownsRun: ownsRun,
                sleep: { try await Task.sleep(nanoseconds: $0) })
        } catch {
            recordActiveActivation(["settle_outcome": "cancelled",
                                    "final_admission": "cancelled"])
            throw error
        }
        try Task.checkCancellation()
        guard ownsRun() else { throw CancellationError() }
        switch outcome {
        case .observed:
            recordActiveActivation(["settle_outcome": "observed",
                                    "tunnel_observed": "present"])
            return // Never a provider identity or live transport proof.
        case .wifiUnavailable:
            recordActiveActivation(["settle_outcome": "wifi_unavailable",
                                    "tunnel_observed": "not_observed",
                                    "final_admission": "stop_before_mutation"])
            throw failure(1, "Wi-Fi was lost while enabling LocalDevVPN. Reconnect and retry.")
        case .tunnelUnavailable:
            recordActiveActivation(["settle_outcome": "tunnel_unavailable",
                                    "tunnel_observed": "absent",
                                    "final_admission": "stop_before_mutation"])
            throw failure(2, "No tunnel interface appeared after enabling LocalDevVPN. Open LocalDevVPN and retry refresh.")
        }
    }

    enum Disposition {
        case tunnelInterfaceObserved(activationAttempted: Bool)
        case deferredToOwnedProbe

        var activationAttempted: Bool {
            if case .tunnelInterfaceObserved(let attempted) = self { return attempted }
            return false
        }

        var ledgerStatus: String {
            switch self {
            case .tunnelInterfaceObserved: return "passed"
            case .deferredToOwnedProbe: return "deferred_to_owned_probe"
            }
        }
    }

    static func check(allowForegroundActivation: Bool, scheduledBackground: Bool, runID: String,
                      ownsRun: @escaping @MainActor () -> Bool) async throws -> Disposition {
        guard UUID(uuidString: runID)?.uuidString == runID else { throw CancellationError() }
        guard await wifiAvailable() else {
            print("[AUTO_REFRESH] WIFI_PREFLIGHT_FAIL reason=no_wifi_path")
            throw failure(1, "Wi-Fi is unavailable. Connect to Wi-Fi before refreshing.")
        }
        try Task.checkCancellation()
        guard ownsRun() else { throw CancellationError() }
        print("[AUTO_REFRESH] WIFI_PREFLIGHT_PASS")
        var activationAttempted = false
        var tunnelPresent = hasTunnelInterface()
        recordActivation(LiveContainerVPNActivationEvidence.initial(tunnelPresent: tunnelPresent), runID: runID)
        if !tunnelPresent, allowForegroundActivation {
            guard ownsRun() else { throw CancellationError() }
            activationAttempted = true
            do {
                try await enableInForeground(runID: runID)
                try await settleAfterActivation(ownsRun: ownsRun)
            } catch is CancellationError {
                recordActivation(["final_admission": "cancelled"], runID: runID)
                throw CancellationError()
            } catch {
                recordActivation(LiveContainerVPNActivationEvidence.stopped(), runID: runID)
                throw error
            }
            tunnelPresent = hasTunnelInterface()
            recordActivation(LiveContainerVPNActivationEvidence.resumed(tunnelPresent: tunnelPresent), runID: runID)
        }
        if LiveContainerVPNOnDemandReadinessPolicy.shouldDeferToOwnedProbe(
            isBackground: scheduledBackground,
            tunnelPresent: tunnelPresent,
            foregroundActivationAllowed: allowForegroundActivation) {
            guard ownsRun() else { throw CancellationError() }
            print("[AUTO_REFRESH] LOCALDEVVPN_ON_DEMAND_PROBE_START run_id=\(runID)")
            recordActivation(["activation_method": "on_demand",
                              "transport_ready": "owned_pipeline_pending",
                              "final_admission": "deferred_to_owned_probe"], runID: runID)
            return .deferredToOwnedProbe
        }
        guard tunnelPresent else {
            print("[AUTO_REFRESH] LOCALDEVVPN_VERIFY_FAIL reason=no_utun_interface")
            recordActivation(LiveContainerVPNActivationEvidence.stopped(), runID: runID)
            throw failure(2, "Open LiveContainer and enable LocalDevVPN to continue refresh.")
        }
        // Interface presence is not proof of provider identity or CoreDevice readiness.
        print("[AUTO_REFRESH] VPN_INTERFACE_PRESENT readiness=requires_coredevice_verification")
        recordActivation(LiveContainerVPNActivationEvidence.resumed(tunnelPresent: true), runID: runID)
        return .tunnelInterfaceObserved(activationAttempted: activationAttempted)
    }
}

// Injected into the LiveContainer host, not its embedded SideStore executable.
// There is no timer, persistent network probe, or permanently running task.
@MainActor
enum LiveContainerAutoRefreshScheduler {
    // V3_RUNTIME_SHARED_REFRESH_STORE_V1: every key below is read by the
    // embedded service, the background run and the service's verification
    // manifest, so it is cross-process state. It lives in the one runtime App
    // Group the host selected and published. `.standard` and a nil suite would
    // each silently split the host and the service across two private stores,
    // which is exactly how a refresh result stopped matching its run.
    static let sharedStoreAvailable = V3SharedRefreshStore.isAvailable
    /// Reads must not trap on a launch that cannot open the shared store. The
    /// quarantine store is unique per process and unopenable by the service, so
    /// a reader can render without its values being mistaken for shared state.
    /// Every mutating entry point still refuses to run through `requireSharedStore`.
    static let defaults: UserDefaults = V3SharedRefreshStore.defaults
    static let sharedStoreUnavailableMessage = V3SharedRefreshStore.unavailableMessage
    static let enabledKey = "liveContainerAutoRefreshEnabled"
    static let frequencyKey = "liveContainerAutoRefreshFrequency"
    static let weekdayKey = "liveContainerAutoRefreshWeekday"
    static let minutesKey = "liveContainerAutoRefreshMinutes"
    static let lastResultKey = "liveContainerAutoRefreshLastResult"
    static let lastDateKey = "liveContainerAutoRefreshLastDate"
    static let historyKey = "liveContainerAutoRefreshHistory"
    static let earliestEligibleKey = "liveContainerAutoRefreshEarliestEligibleAt"
    static let deadlineKey = "liveContainerAutoRefreshTargetDeadline"
    static let nextRetryKey = "liveContainerAutoRefreshNextRetryAt"
    /// iOS started a refresh, and iOS woke the app for any reason.
    static let lastTaskKey = "liveContainerAutoRefreshLastTaskTrigger"
    static let lastWakeKey = "liveContainerAutoRefreshLastWake"
    static let lastAttemptKey = "liveContainerAutoRefreshLastAttempt"
    static let activeRunKey = "liveContainerAutoRefreshActiveRunID"
    static let directRunClaimKey = V3DirectRefreshRunClaimPolicy.defaultsKey
    static let activeManualRequestKey = "liveContainerAutoRefreshActiveRequestID"
    static let activeManualOriginKey = "liveContainerAutoRefreshActiveManualOrigin"
    static let activeManualOriginRunKey = "liveContainerAutoRefreshActiveManualOriginRunID"
    static let retryCountKey = "liveContainerAutoRefreshRetryCount"
    static let currentRunFailureKey = "liveContainerAutoRefreshCurrentRunFailure"
    static let hostHandoffKey = "liveContainerAutoRefreshHostHandoff"
    static let hostHandoffRunKey = "liveContainerAutoRefreshHostHandoffRunID"
    static let hostHandoffStartedKey = "liveContainerAutoRefreshHostHandoffStartedAt"
    static let hostPreviousExpirationKey = "liveContainerAutoRefreshHostPreviousExpiration"
    static let verificationKey = "liveContainerAutoRefreshVerification"
    static let runLedgerKey = "liveContainerAutoRefreshRunLedger"
    static let expectedRunKey = "liveContainerAutoRefreshExpectedRunID"
    static let hostVerifiedKey = "liveContainerAutoRefreshHostVerifiedAfterRelaunch"
    static let strategyKey = "liveContainerAutoRefreshStrategy"
    static let alarmScheduledKey = "liveContainerAutoRefreshAlarmScheduled"
    static let alarmDeadlineKey = "liveContainerAutoRefreshAlarmDeadline"
    static let healthStateKey = "liveContainerAutoRefreshHealthState"
    static let lastErrorKey = "liveContainerAutoRefreshLastError"
    static let lastSuccessfulKey = "liveContainerAutoRefreshLastSuccessfulRefresh"
    static let hostBaselineKey = "liveContainerAutoRefreshInstalledHostBaseline"
    static let satisfiedDeadlineKey = "liveContainerAutoRefreshSatisfiedDeadline"
    static let warnedDeadlineKey = "liveContainerAutoRefreshWarnedDeadline"
    /// The target of the oldest refresh that is still missing. The target itself moves on when its tries are used up.
    static let wantedKey = "liveContainerAutoRefreshWantedSince"
    static let configurationKey = "liveContainerAutoRefreshConfiguration"
    static let retryExhaustedKey = "liveContainerAutoRefreshRetryExhausted"
    static let uncertainMutationKey = "liveContainerAutoRefreshUncertainMutationRunID"
    static let manualOnlyAfterUncertaintyKey = "liveContainerAutoRefreshManualOnlyAfterUncertainty"
    static let runStateChangedNotification = "LiveContainerAutoRefreshRunStateChanged"
    static let planChangedNotification = Notification.Name("LiveContainerAutoRefreshPlanChanged")

    // V3_FAILURE_GUIDANCE_V1: lastErrorKey is rendered as red product copy on
    // Home, under a "Last Refresh Warning" heading. It used to hold
    // error.localizedDescription, which for a bridged NSError is a numeric
    // domain and code that means nothing to a reader, and it also held opaque
    // snake_case tokens. Each of these states now says what happened and what
    // remains true, and the raw error text stays in the log and the run record.
    static let hostRelaunchUnverifiedMessage =
        "LiveContainer refreshed its installed profile, but the new one could not be confirmed until you relaunch. Relaunch to finish verifying it." + "\nError ID: SS-VERIFY-D052"
    static let hostBaselineUnavailableMessage =
        "LiveContainer could not read its previous installed profile, so a background refresh cannot be confirmed as having renewed it. Open Refresh History for details." + "\nError ID: SS-VERIFY-D053"
    static let hostExpirationNotAdvancedMessage =
        "LiveContainer refreshed, but its installed profile has not advanced yet. Relaunch LiveContainer, then check Refresh History." + "\nError ID: SS-VERIFY-D054"
    static let schedulerConfigurationMessage =
        "iOS did not register every background refresh task, so refreshes will not run on their own. Manual Refresh All still works." + "\nError ID: SS-CMD-D055"
    static let backgroundSubmitFailedMessage =
        "iOS would not accept the next scheduled background refresh. Refresh All still works now; check Settings for Background App Refresh." + "\nError ID: SS-CMD-D056"
    static let maximumRunLedgerEntries = 32
    static let warningIdentifier = "LiveContainerAutoRefresh.deadline"
    static let coalescingWindow: TimeInterval = 60
    /// Between two tries while LiveContainer is open.
    static let openScreenRetryDelay: TimeInterval = 60 * 60
    /// How long LiveContainer's own screen has to stay open before a refresh that is due starts by itself.
    static var openScreenDelay: TimeInterval = 10
    static let guestSignatureMessage = "LiveContainer signs this app again when you open it."
    static let postponedMessage =
        "This refresh was stopped before it began, because you opened an app or left LiveContainer. Nothing was changed."

    private static var identifiers: LiveContainerRefreshTaskIdentifiers?
    private static var processingRegistered = false
    private static var watchdogRegistered = false
    private static var registered = false
    private static var sharedStoreUnavailableReported = false
    private static var activeRun: UUID?
    // Capture the real host before LiveContainer changes Bundle.main for guests.
    private static var hostBundle: Bundle?

    /// V3_RUNTIME_SHARED_REFRESH_STORE_V1: refresh state is cross-process state.
    /// When the runtime App Group cannot be opened, the operation is refused
    /// instead of being written to a store the embedded service and the
    /// background run can never read. The refusal is typed and recoverable: the
    /// process stays alive, manual Refresh All still reaches the service, and the
    /// user is told once instead of being shown a scheduler that appears idle.
    @discardableResult
    static func requireSharedStore() -> Bool {
        guard !sharedStoreAvailable else { return true }
        defaults.set(sharedStoreUnavailableMessage, forKey: lastErrorKey)
        defaults.set("SHARED_STORE_UNAVAILABLE", forKey: healthStateKey)
        // schedule() runs on every background transition, so the refusal is
        // reported once per launch. The stored keys stay set, so the settings
        // screen and Home still show the reason.
        if !sharedStoreUnavailableReported {
            sharedStoreUnavailableReported = true
            print("[LIVE_CONTAINER_REFRESH] SHARED_STORE_UNAVAILABLE operation_refused=1")
            notify(title: "Scheduled refresh unavailable",
                   body: sharedStoreUnavailableMessage, kind: "shared_store_unavailable")
        }
        NotificationCenter.default.post(name: Notification.Name(runStateChangedNotification), object: nil)
        return false
    }

    /// V3_SECONDARY_REFRESH_OWNERSHIP_V1: every LiveContainer in this App Group
    /// opens the same refresh store, but only the primary one has the built-in
    /// SideStore that can run a refresh. Opening a second LiveContainer must not
    /// report the primary's running refresh as interrupted, judge its pending
    /// host handoff, or start, schedule or record a run of its own. Each entry
    /// point below checks the placement before it opens the shared store.
    ///
    /// An earlier version let a second LiveContainer submit background work.
    /// iOS keeps those requests across an app update and ends an app it starts
    /// for a task without a handler, so both handlers are still registered and
    /// finish at once; that is not a refresh result. Only this app's own
    /// requests, reminder and alarm are withdrawn here.
    private static func withdrawSecondaryBackgroundWork(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        if let own = try? LiveContainerRefreshTaskIdentifiers.resolve(info: info) {
            for identifier in [own.processing, own.watchdog] {
                _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
                    task.setTaskCompleted(success: true)
                }
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            }
        }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [warningIdentifier])
        if #available(iOS 26.1, *) { LiveContainerAutoRefreshAlarmProvider.withdrawInSecondaryContainer() }
        print("[LIVE_CONTAINER_REFRESH] SECONDARY_CONTAINER own_background_work_withdrawn=1 shared_store_untouched=1")
    }

    static func requestNotificationPermission() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            print("[LIVE_CONTAINER_REFRESH] NOTIFICATION_PERMISSION granted=\(granted)")
        } catch {
            print("[LIVE_CONTAINER_REFRESH] NOTIFICATION_PERMISSION_FAIL error=\(error.localizedDescription)")
        }
    }

    static func requestNotificationPermissionFromUserAction() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .denied {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                _ = await UIApplication.shared.open(url)
            }
            return
        }
        await requestNotificationPermission()
    }

    private static func notify(title: String, body: String, kind: String,
                               runID: String? = nil, requestID: String? = nil, origin: String? = nil) {
        // Only the answer to something a person asked for makes a sound. What happens by itself, mostly at
        // night, is there to read later.
        let asked = requestID != nil
        let inUse = UIApplication.shared.applicationState == .active
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                print("[LIVE_CONTAINER_REFRESH] NOTIFICATION_SKIPPED kind=\(kind) reason=not_authorized")
                return
            }
            let content = UNMutableNotificationContent()
            // Render only the outgoing display. Stored history/protocol messages remain unchanged.
            let language = V3AppLanguage.selected
            content.title = V3OnScreenText.of(V3Localization.prose(title, language: language), language: language)
            content.body = V3OnScreenText.of(V3Localization.prose(body, language: language), language: language)
            content.sound = asked ? .default : nil
            if !asked, !inUse { content.interruptionLevel = .passive }
            var identity: [String: String] = ["kind": kind]
            if let runID { identity["run_id"] = runID }
            if let requestID { identity["request_id"] = requestID }
            if let origin { identity["origin"] = origin }
            content.userInfo = identity
            // Messages about one refresh replace each other, so that only the latest one is left to read.
            let identifier = "LiveContainerAutoRefresh." + (runID == nil ? kind : "run")
            center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
                if let error {
                    print("[LIVE_CONTAINER_REFRESH] NOTIFICATION_FAIL kind=\(kind) error=\(error.localizedDescription)")
                } else {
                    // Accepted by notification service, not proof the user saw it.
                    print("[LIVE_CONTAINER_REFRESH] NOTIFICATION_PASS kind=\(kind)")
                }
            }
        }
    }

    static func record(source: String, result: String, detail: String = "") {
        // V3_SECONDARY_REFRESH_OWNERSHIP_V1: the history belongs to the primary.
        guard !V3ContainerPlacement.isSecondary else { return }
        let now = Date()
        // Keep a trailing stable Error ID when bounding the detail: it is the
        // correlation the history row and support report need. Truncating the
        // whole string used to cut the ID off long failures.
        let boundedDetail: String
        if detail.count <= 300 {
            boundedDetail = detail
        } else if let range = detail.range(of: "\nError ID: ", options: .backwards) {
            let identifier = String(detail[range.lowerBound...].prefix(80))
            boundedDetail = String(detail[..<range.lowerBound].prefix(max(0, 300 - identifier.count))) + identifier
        } else {
            boundedDetail = String(detail.prefix(300))
        }
        let entry = ["date": ISO8601DateFormatter().string(from: now), "source": source,
                     "result": result, "detail": boundedDetail]
        var history = defaults.array(forKey: historyKey) as? [[String: String]] ?? []
        history.insert(entry, at: 0)
        defaults.set(Array(history.prefix(50)), forKey: historyKey)
        defaults.set(result, forKey: lastResultKey)
        defaults.set(now, forKey: lastDateKey)
        NotificationCenter.default.post(name: Notification.Name("LiveContainerAutoRefreshHistoryChanged"), object: nil)
    }

    private static func compactWorkIsDue(now: Date, manual: Bool = false) -> Bool {
        guard manual || (defaults.string(forKey: uncertainMutationKey) == nil &&
            V3RefreshUncertaintyAcknowledgmentPolicy.mayRunAutomatically(manualOnlyAfterAcknowledgment: defaults.bool(forKey: manualOnlyAfterUncertaintyKey))) else { return false }
        return LiveContainerRefreshPolicy.workIsDue(now: now,
            eligible: defaults.object(forKey: earliestEligibleKey) as? Date,
            retry: defaults.object(forKey: nextRetryKey) as? Date,
            pendingHandoff: defaults.bool(forKey: hostHandoffKey),
            retryExhausted: defaults.bool(forKey: retryExhaustedKey), manual: manual)
    }

    private static func observeMissedDeadline(now: Date) {
        guard let wanted = missingSince(), now > LiveContainerRefreshPolicy.overdueDate(wanted: wanted),
              (defaults.object(forKey: warnedDeadlineKey) as? Date) != wanted else { return }
        defaults.set(wanted, forKey: warnedDeadlineKey)
        defaults.set("REFRESH_DEADLINE_MISSED", forKey: healthStateKey)
        record(source: "watchdog", result: "missed_window",
               detail: "No refresh was confirmed for more than a day. iOS may not have started it, or it did not work.")
        print("[LIVE_CONTAINER_REFRESH] MISSED_BACKGROUND_REFRESH wanted_since=\(wanted.timeIntervalSince1970)")
    }

    /// The time for which a refresh is still missing. nil while automatic refresh is off, and right after a
    /// confirmed refresh.
    static func missingSince() -> Date? {
        guard defaults.bool(forKey: enabledKey), let deadline = defaults.object(forKey: deadlineKey) as? Date,
              (defaults.object(forKey: satisfiedDeadlineKey) as? Date) != deadline else { return nil }
        return defaults.object(forKey: wantedKey) as? Date ?? deadline
    }

    /// When the reminder and the optional alarm are due.
    static func warningDate(now: Date = Date()) -> Date? {
        missingSince().map { LiveContainerRefreshPolicy.warningDate(wanted: $0, now: now) }
    }

    static func uncertaintyTicket() -> V3RefreshUncertaintyTicket? {
        guard let runID = defaults.string(forKey: uncertainMutationKey),
              UUID(uuidString: runID)?.uuidString == runID else { return nil }
        let record = runLedger()[runID]
        let updatedAt: Double?
        if let record {
            guard let updated = record["updated_at"] as? NSNumber,
                  CFGetTypeID(updated) != CFBooleanGetTypeID(), updated.doubleValue.isFinite else { return nil }
            updatedAt = updated.doubleValue
        } else {
            updatedAt = nil
        }
        let ticket = V3RefreshUncertaintyTicket(runID: runID, updatedAt: updatedAt)
        return canAcknowledgeUncertainty(ticket) ? ticket : nil
    }
    static func uncertaintyAdmission() -> V3RefreshUncertaintyAdmissionPolicy.Decision {
        let marker = defaults.string(forKey: uncertainMutationKey)
        // A refresh that is running has the same mark as one that was cut off. It is no open question.
        if let activeRun, marker == activeRun.uuidString { return .proceed }
        let ticket = V3RefreshUncertaintyAdmissionPolicy.hasPendingMarker(marker) ? uncertaintyTicket() : nil
        return V3RefreshUncertaintyAdmissionPolicy.decision(marker: marker, ticket: ticket)
    }
    private static func canAcknowledgeUncertainty(_ ticket: V3RefreshUncertaintyTicket) -> Bool {
        // A crashed direct caller can leave an expired claim behind. Waiting
        // for beginRun to reap it deadlocks recovery: the uncertainty lock is
        // checked before beginRun. Use the same live-owner test as admission.
        let directClaim = defaults.dictionary(forKey: directRunClaimKey)
        let liveDirectClaim = V3DirectRefreshRunClaimPolicy.isActive(
            runID: directClaim?["run_id"] as? String, deadline: directClaim?["deadline"] as? Date)
        return V3RefreshUncertaintyAcknowledgmentPolicy.canAcknowledge(ticket: ticket,
            marker: defaults.string(forKey: uncertainMutationKey), record: runLedger()[ticket.runID],
            activeRunID: activeRun?.uuidString ?? defaults.string(forKey: activeRunKey),
            hostHandoffPending: defaults.bool(forKey: hostHandoffKey),
            directClaimPresent: liveDirectClaim)
    }
    @discardableResult
    static func acknowledgeUncertaintyAfterUserDeviceCheck(_ ticket: V3RefreshUncertaintyTicket) -> Bool {
        guard canAcknowledgeUncertainty(ticket) else { return false }
        // Hold automatic work BEFORE releasing this exact marker. This is user acknowledgment,
        // not device verification; no success date, deadline, ledger result or mutation is changed.
        defaults.set(true, forKey: manualOnlyAfterUncertaintyKey)
        defaults.removeObject(forKey: nextRetryKey)
        defaults.set(true, forKey: retryExhaustedKey)
        defaults.removeObject(forKey: uncertainMutationKey)
        record(source: "manual", result: "user_acknowledged_uncertainty",
            detail: ticket.updatedAt == nil
                ? "The user checked device status for marked run \(ticket.runID), but its terminal record was unavailable. This is not verified renewal; no installation was repeated."
                : "The user acknowledged marked run \(ticket.runID) after checking device status. This is not verified renewal; no installation was repeated.")
        return true
    }

    private static func runLedger() -> [String: [String: Any]] {
        (defaults.dictionary(forKey: runLedgerKey) ?? [:]).compactMapValues { $0 as? [String: Any] }
    }

    private static func terminalManifestSummary(_ manifest: [String: Any]?, runID: String,
                                               verified: Bool) -> [String: Any] {
        guard let manifest, manifest["run_id"] as? String == runID else {
            return ["version": 2, "schema": "LiveContainerRefreshManifestSummaryV2",
                    "run_id": runID, "verified": verified,
                    "expected_count": 0, "result_count": 0,
                    "failed_count": 0, "skipped_count": 0, "requested_count": 0]
        }
        let expected = manifest["expected_ids"] as? [String] ?? []
        let results = manifest["results"] as? [[String: Any]] ?? []
        let failed = results.filter { ($0["success"] as? Bool) == false }.count
        let skipped = manifest["skipped_ids"] as? [String] ?? []
        var summary: [String: Any] = ["version": 2,
            "schema": "LiveContainerRefreshManifestSummaryV2", "run_id": runID,
            "verified": verified, "expected_count": expected.count,
            "result_count": results.count, "failed_count": failed,
            "skipped_count": skipped.count,
            "requested_count": (manifest["requested_ids"] as? [String] ?? []).count]
        if let outcome = V3RefreshEvidencePolicy.terminalOutcome(manifest, runID: runID) {
            summary["evidence_version"] = 1
            summary["renewal_outcome"] = outcome.rawValue
            summary["profile_store_verified_count"] = results.filter { V3RefreshProfileEvidence($0["verification"])?.isRenewed == true }.count
            summary["host_replacement_verified_count"] = results.filter { V3HostProfileRenewalProof.matches(manifest, entry: $0, runID: runID) }.count
            summary["renewed_count"] = results.filter { V3RefreshProfileEvidence($0["verification"])?.isRenewed == true || V3HostProfileRenewalProof.matches(manifest, entry: $0, runID: runID) }.count
            summary["acknowledged_count"] = results.filter { V3RefreshProfileEvidence($0["verification"])?.installAcknowledged == true || V3HostProfileRenewalProof.matches(manifest, entry: $0, runID: runID) }.count
        }
        summary["target_diagnostics"] = V3RefreshTargetDiagnostics.rows(manifest, runID: runID)
        summary["target_presentation"] = V3RefreshTargetPresentation.rows(manifest, runID: runID)
        if CombinedVerification.hasCompleteTerminalResults(manifest, runID: runID),
           let observation = V3RefreshTransportObservation.validated(manifest["transport_observation"]) { summary["transport_observation"] = observation }
        if let verifiedAt = manifest["date"] as? Date { summary["verified_at"] = verifiedAt }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        for key in ["requested_ids", "expected_ids", "skipped_ids"] {
            guard let values = manifest[key] as? [String] else { continue }
            summary[key] = values.prefix(64).map { value in
                String(value.filter { character in
                    character.unicodeScalars.allSatisfy { allowed.contains($0) }
                }.prefix(160))
            }
        }
        return summary
    }

    private static func saveRunRecord(_ record: [String: Any], runID: String) {
        var ledger = runLedger()
        ledger[runID] = record
        if ledger.count > maximumRunLedgerEntries {
            let activeID = defaults.string(forKey: activeRunKey)
            let uncertainID = defaults.string(forKey: uncertainMutationKey)
            let removable = ledger.compactMap { key, value -> (String, TimeInterval)? in
                guard !V3RefreshUncertaintyAdmissionPolicy.retainsLedgerRecord(
                    runID: key, activeRunID: activeID, uncertainMutationRunID: uncertainID) else { return nil }
                let updated = value["updated_at"] as? TimeInterval ?? value["started_at"] as? TimeInterval ?? 0
                return (key, updated)
            }.sorted { $0.1 < $1.1 }
            for (key, _) in removable.prefix(ledger.count - maximumRunLedgerEntries) {
                ledger.removeValue(forKey: key)
            }
        }
        defaults.set(ledger, forKey: runLedgerKey)
    }

    private static func recordNetworkPreflight(_ status: String, runID: String) {
        guard var record = runLedger()[runID],
              !["completed", "failed"].contains(record["state"] as? String ?? "") else { return }
        record["network_preflight"] = status
        record["updated_at"] = Date().timeIntervalSince1970
        saveRunRecord(record, runID: runID)
    }

    private static func publishRunState(_ state: String, runID: String, requestID: String?, origin: String? = nil) {
        var identity: [String: String] = ["run_id": runID, "state": state]
        if let requestID { identity["request_id"] = requestID }
        if let origin { identity["origin"] = origin }
        NotificationCenter.default.post(name: Notification.Name(runStateChangedNotification), object: nil,
                                         userInfo: identity)
    }

    private static func beginRun(source: String, manual: Bool, requestID: String? = nil,
                                 manualOrigin: String? = nil) -> UUID? {
        guard activeRun == nil else { return nil }
        if let directClaim = defaults.dictionary(forKey: directRunClaimKey) {
            if V3DirectRefreshRunClaimPolicy.isActive(
                runID: directClaim["run_id"] as? String,
                deadline: directClaim["deadline"] as? Date) {
                return nil
            }
            defaults.removeObject(forKey: directRunClaimKey)
        }
        if !manual, let last = defaults.object(forKey: lastAttemptKey) as? Date,
           Date().timeIntervalSince(last) < coalescingWindow { return nil }
        let id = UUID()
        let correlation = V3RefreshRunCorrelation.make(source: source, manual: manual,
            requestID: requestID, manualOrigin: manualOrigin, runID: id)
        let runID = correlation.runID
        let correlatedRequestID = correlation.requestID
        let origin = correlation.origin
        activeRun = id
        if let correlatedRequestID {
            defaults.set(correlatedRequestID, forKey: activeManualRequestKey)
            defaults.set(origin, forKey: activeManualOriginKey)
            defaults.set(runID, forKey: activeManualOriginRunKey)
        } else {
            defaults.removeObject(forKey: activeManualRequestKey)
            defaults.removeObject(forKey: activeManualOriginKey)
            defaults.removeObject(forKey: activeManualOriginRunKey)
        }
        defaults.set(runID, forKey: expectedRunKey)
        defaults.set(Date(), forKey: lastAttemptKey)
        defaults.removeObject(forKey: verificationKey)
        defaults.removeObject(forKey: currentRunFailureKey)
        defaults.removeObject(forKey: lastErrorKey)
        defaults.set(false, forKey: hostVerifiedKey)
        defaults.set("REFRESH_IN_PROGRESS", forKey: healthStateKey)
        saveRunRecord(["run_id": runID, "request_id": correlatedRequestID ?? "", "origin": origin,
                       "source": source, "state": "running",
                       "network_preflight": "pending",
                       "started_at": Date().timeIntervalSince1970,
                       "updated_at": Date().timeIntervalSince1970], runID: runID)
        defaults.set(runID, forKey: activeRunKey)
        // Snapshot actual installed host metadata before the refresh engine can
        // optimistically update its database. Absence never becomes success.
        if let bundle = hostBundle, let bundleID = bundle.bundleIdentifier,
           let profile = try? LiveContainerHostProfile.read(
               at: bundle.bundleURL.appendingPathComponent("embedded.mobileprovision"), expectedBundleID: bundleID) {
            defaults.set(["run_id": id.uuidString, "identifier": profile.identifier,
                          "uuid": profile.uuid, "expiration": profile.expiration, "installed_bundle_id": bundleID], forKey: hostBaselineKey)
        } else {
            defaults.removeObject(forKey: hostBaselineKey)
        }
        print("[LIVE_CONTAINER_REFRESH] RUN_BEGIN source=\(source) origin=\(origin) run_id=\(runID) request_id=\(correlatedRequestID ?? "none")")
        publishRunState("running", runID: runID, requestID: correlatedRequestID, origin: origin)
        if manual {
            notify(title: "Refresh started", body: "Checking SideStore refresh requirements. Success is not yet confirmed.",
                   kind: "started", runID: runID, requestID: correlatedRequestID, origin: origin)
        } else if source == "launch_or_resume" {
            notify(title: "Automatic refresh started", body: "Please keep LiveContainer open until it has finished.",
                   kind: "started", runID: runID, origin: origin)
        }
        return id
    }

    private static func endRun(_ id: UUID) {
        guard activeRun == id || defaults.string(forKey: activeRunKey) == id.uuidString else { return }
        if activeRun == id { activeRun = nil }
        if defaults.string(forKey: activeRunKey) == id.uuidString {
            defaults.removeObject(forKey: activeRunKey)
            defaults.removeObject(forKey: activeManualRequestKey)
        }
        if defaults.string(forKey: activeManualOriginRunKey) == id.uuidString {
            defaults.removeObject(forKey: activeManualOriginKey)
            defaults.removeObject(forKey: activeManualOriginRunKey)
        }
        if defaults.string(forKey: expectedRunKey) == id.uuidString {
            defaults.removeObject(forKey: expectedRunKey)
        }
    }

    private static func performRefresh(runID: UUID) async throws {
        guard #available(iOS 17.0, *) else {
            throw NSError(domain: "LiveContainerRefresh.UnsupportedOS", code: 17,
                userInfo: [NSLocalizedDescriptionKey: "This combined refresh bridge requires iOS 17 or later. Refresh was not started. Review app expiration and account status; copy these diagnostics if you need assistance."])
        }
        try Task.checkCancellation()
        print("[LIVE_CONTAINER_REFRESH] REFRESH_ATTEMPT_STARTED run_id=\(runID.uuidString)")
        try await LiveContainerRefreshBridge.refreshAllApps(runID: runID)
        try Task.checkCancellation()
        print("[LIVE_CONTAINER_REFRESH] REFRESH_PIPELINE_RETURNED run_id=\(runID.uuidString)")
    }

    private static func ownsNetworkPreflight(runID: UUID, requestID: String?, source: String,
                                             gateFinished: Bool) -> Bool {
        LiveContainerVPNPostActivationOwnership.matches(runID: runID.uuidString,
            requestID: requestID, source: source, inMemoryRunID: activeRun?.uuidString,
            storedRunID: defaults.string(forKey: activeRunKey),
            expectedRunID: defaults.string(forKey: expectedRunKey),
            storedRequestID: defaults.string(forKey: activeManualRequestKey),
            record: runLedger()[runID.uuidString], gateFinished: gateFinished,
            hostHandoffPending: defaults.bool(forKey: hostHandoffKey),
            uncertainMutationRunID: defaults.string(forKey: uncertainMutationKey))
    }

    private static func performRefreshWithVPNRecovery(runID: UUID, source: String,
                                                       hasBackgroundTask: Bool,
                                                       activationAlreadyAttempted: Bool,
                                                       requestID: String?,
                                                       ownsNetworkRun: @escaping @MainActor () -> Bool) async throws {
        try await LiveContainerVPNRefreshRecoveryPolicy.run(attempt: {
            try await performRefresh(runID: runID)
            // Some canonical refresh failures are returned in the terminal
            // manifest rather than thrown by the AppIntent wrapper.
            let verification = verifyRefreshManifest(runID: runID.uuidString)
            if !verification.hostHandoff, let failure = verification.failure { throw failure }
        }, mayRecover: { error in
            LiveContainerVPNRefreshRecoveryPolicy.permitsRecovery(error: error,
                runID: runID.uuidString, source: source, hasBackgroundTask: hasBackgroundTask,
                activationAlreadyAttempted: activationAlreadyAttempted,
                activeRunID: activeRun?.uuidString == runID.uuidString
                    ? defaults.string(forKey: activeRunKey) : nil,
                expectedRunID: defaults.string(forKey: expectedRunKey),
                requestID: requestID, activeRequestID: defaults.string(forKey: activeManualRequestKey),
                record: runLedger()[runID.uuidString],
                hostHandoffPending: defaults.bool(forKey: hostHandoffKey),
                uncertainMutationRunID: defaults.string(forKey: uncertainMutationKey),
                manifest: defaults.dictionary(forKey: verificationKey))
        }, activate: {
            print("[LIVE_CONTAINER_REFRESH] VPN_RECOVERY_BEGIN run_id=\(runID.uuidString) reason=proven_pre_mutation_readiness")
            try await LiveContainerNetworkPreflight.enableInForeground(runID: runID.uuidString)
        }, settle: {
            try await LiveContainerNetworkPreflight.settleAfterActivation(ownsRun: ownsNetworkRun)
        }, prepareRetry: {
            // Ownership may change across the external handoff. Never reuse an
            // old failure as evidence for a new run or an uncertain mutation.
            guard activeRun == runID, defaults.string(forKey: activeRunKey) == runID.uuidString,
                  defaults.string(forKey: expectedRunKey) == runID.uuidString,
                  defaults.string(forKey: activeManualRequestKey) == requestID,
                  let record = runLedger()[runID.uuidString],
                  record["run_id"] as? String == runID.uuidString,
                  record["request_id"] as? String == requestID,
                  record["state"] as? String == "running",
                  !defaults.bool(forKey: hostHandoffKey),
                  defaults.string(forKey: uncertainMutationKey) == nil else { throw CancellationError() }
            defaults.removeObject(forKey: verificationKey)
            print("[LIVE_CONTAINER_REFRESH] VPN_RECOVERY_RECHECK run_id=\(runID.uuidString) retry=1")
            LiveContainerNetworkPreflight.recordResumedAdmission(runID: runID.uuidString)
        })
    }

    private static func verifyRefreshManifest(runID: String) -> (verified: Bool, hostHandoff: Bool, reason: String, failure: CombinedFailure?) {
        let pending = defaults.bool(forKey: hostHandoffKey) && !defaults.bool(forKey: hostVerifiedKey)
        if let manifest = defaults.dictionary(forKey: verificationKey), manifest["run_id"] as? String == runID {
            let record = runLedger()[runID] ?? [:]
            func ids(_ key: String) -> String {
                ((manifest[key] as? [String]) ?? []).prefix(64).joined(separator: ",")
            }
            let requestID = record["request_id"] as? String ?? ""
            let origin = record["origin"] as? String ?? "unknown"
            print("[LIVE_CONTAINER_REFRESH] MANIFEST run_id=\(runID) request_id=\(requestID) origin=\(origin) requested_ids=\(ids("requested_ids")) expected_ids=\(ids("expected_ids")) skipped_ids=\(ids("skipped_ids"))")
        }
        guard let manifest = defaults.dictionary(forKey: verificationKey) else {
            print("[LIVE_CONTAINER_REFRESH] VERIFICATION_FAILED reason=manifest_missing run_id=\(runID)")
            return (false, pending, "SideStore returned without sharing installation results with LiveContainer. Refresh is unconfirmed. Review Refresh history, app expiration, and account status before an explicit retry.",
                    CombinedFailure(operation: "refresh", stage: .refreshVerification, code: .missingResult, id: runID))
        }
        guard manifest["run_id"] as? String == runID else {
            print("[LIVE_CONTAINER_REFRESH] VERIFICATION_FAILED reason=run_mismatch expected_run=\(runID)")
            return (false, pending, "LiveContainer received results for a different refresh attempt. This attempt could not be verified. Review Refresh history and app expiration; explicitly retry only after the previous attempt finishes.",
                    CombinedFailure(operation: "refresh", stage: .refreshVerification, code: .staleResult, id: runID))
        }
        guard let results = manifest["results"] as? [[String: Any]], !results.isEmpty else {
            print("[LIVE_CONTAINER_REFRESH] VERIFICATION_FAILED reason=results_empty run_id=\(runID)")
            return (false, pending, "SideStore returned no app installation results. No successful refresh was confirmed. Review eligible apps, account status, and Refresh history before an explicit retry.",
                    CombinedFailure(operation: "refresh", stage: .refreshVerification, code: .missingResult, id: runID))
        }
        guard CombinedVerification.hasCompleteTerminalResults(manifest, runID: runID) else {
            return (false, pending, "SideStore returned incomplete installation results. No successful refresh was confirmed.",
                    CombinedFailure(operation: "refresh", stage: .refreshVerification, code: .missingResult, id: runID))
        }
        let failedResults = results.filter { ($0["success"] as? Bool) != true }
        if !failedResults.isEmpty {
            // Persisted raw error text is not a safe diagnostic boundary. Decode only
            // the bounded, allowlisted, current-run envelope; never display its fallback text.
            let failures = failedResults.compactMap { entry in
                (entry["failure"] as? [String: Any]).flatMap { CombinedFailure.decode($0, expectedID: runID) }
            }
            // A later app's concrete user-action failure must not be hidden by an earlier
            // retryable/unknown failure when the scheduler considers retrying the batch.
            let failure = failures.first { $0.retryable == false || $0.stage == .authentication || $0.code == .cancelled }
                ?? failures.first
                ?? CombinedFailure(operation: "refresh", stage: .refreshVerification, code: .missingResult, id: runID)
            return (false, pending, String(failure.localizedDescription.prefix(2048)), failure)
        }
        if pending { return (false, true, "host_handoff_awaiting_relaunch", nil) }
        let outcome = V3RefreshEvidencePolicy.outcome(manifest, runID: runID)
        guard outcome.isVerified else {
            // Installation may already have committed. A verification failure never authorizes replay.
            return (false, false, outcome.message, CombinedFailure(operation: "refresh", stage: .refreshVerification,
                code: .missingResult, id: runID, retryable: false))
        }
        return (true, false, "verified_profile_store_and_expiration", nil)
    }

    private static func structuredRefreshFailure(_ error: Error, runID: String) -> CombinedFailure {
        if let failure = error as? CombinedFailure {
            guard failure.operation == "refresh", failure.correlationID == runID else {
                return CombinedFailure(operation: "refresh", stage: .refreshVerification,
                                       code: .staleResult, id: runID)
            }
            return failure
        }
        let native = error as NSError
        if native.domain == "LiveContainerRefresh.Network", (1...4).contains(native.code) {
            let cause: CombinedFailure.SafeCause = native.code == 1 ? .wifiUnavailable : .localDevVPNUnavailable
            let code: CombinedFailure.Code = native.code == 3 ? .unavailable :
                (native.code == 4 ? .timedOut : .failed)
            return CombinedFailure(operation: "refresh", stage: .network, code: code, id: runID,
                                   underlying: native, retryable: true, safeCause: cause)
        }
        if native.domain == "LiveContainerRefresh.Verification" {
            return CombinedFailure(operation: "refresh", stage: .refreshVerification,
                                   code: .missingResult, id: runID, underlying: native)
        }
        return CombinedFailure.capture(error, operation: "refresh", stage: .command, id: runID)
    }

    private static func markRunVerifying(runID: String, manifest: [String: Any]? = nil) {
        guard var record = runLedger()[runID],
              !["completed", "failed"].contains(record["state"] as? String ?? "") else { return }
        if let manifest {
            guard manifest["run_id"] as? String == runID else { return }
            // Commit this run's manifest before clearing its active ownership.
            record["manifest"] = manifest
        }
        record["state"] = "verifying"
        record["updated_at"] = Date().timeIntervalSince1970
        saveRunRecord(record, runID: runID)
        let requestID = record["request_id"] as? String
        let origin = record["origin"] as? String
        publishRunState("verifying", runID: runID, requestID: requestID?.isEmpty == true ? nil : requestID,
                        origin: origin)
    }

    @discardableResult
    private static func markVerified(runID: String, source: String, detail: String) -> Bool {
        if let uncertain = defaults.string(forKey: uncertainMutationKey), uncertain != runID { return false }
        guard let manifest = defaults.dictionary(forKey: verificationKey),
              manifest["run_id"] as? String == runID,
              var runRecord = runLedger()[runID],
              !["completed", "failed"].contains(runRecord["state"] as? String ?? "") else { return false }
        guard V3RefreshEvidencePolicy.outcome(manifest, runID: runID).isVerified else { return false }
        guard activeRun == nil || activeRun?.uuidString == runID else { return false }
        if let storedActive = defaults.string(forKey: activeRunKey), storedActive != runID { return false }

        // The verified manifest is durable and keyed to this exact run before
        // the scheduler relinquishes active ownership.
        runRecord["manifest"] = manifest
        runRecord["state"] = "verifying"
        runRecord["terminal_intent"] = "verified"
        runRecord["updated_at"] = Date().timeIntervalSince1970
        saveRunRecord(runRecord, runID: runID)

        if let activeRun { endRun(activeRun) }
        else if defaults.string(forKey: activeRunKey) == runID, let id = UUID(uuidString: runID) { endRun(id) }
        defaults.removeObject(forKey: hostHandoffKey)
        defaults.removeObject(forKey: hostHandoffRunKey)
        defaults.removeObject(forKey: hostHandoffStartedKey)
        defaults.removeObject(forKey: hostBaselineKey)

        let requestValue = runRecord["request_id"] as? String ?? ""
        let requestID = requestValue.isEmpty ? nil : requestValue
        let origin = runRecord["origin"] as? String
        let skippedCount = (manifest["skipped_ids"] as? [String])?.count ?? 0
        let renewalOutcome = V3RefreshEvidencePolicy.outcome(manifest, runID: runID)
        let terminalDetail = skippedCount == 0 ? renewalOutcome.message :
            (renewalOutcome == .profileOnlyRenewed ? renewalOutcome.message + "\n" : "") +
            "Profile renewal was verified for the attempted targets; \(skippedCount) running app(s) were skipped. Future launch and certificate trust are not guaranteed."
        if defaults.string(forKey: uncertainMutationKey) == runID { defaults.removeObject(forKey: uncertainMutationKey) }
        defaults.set(Date().addingTimeInterval(6 * 60 * 60), forKey: earliestEligibleKey)
        defaults.removeObject(forKey: nextRetryKey)
        defaults.set(0, forKey: retryCountKey)
        defaults.set(false, forKey: retryExhaustedKey)
        defaults.set(false, forKey: manualOnlyAfterUncertaintyKey)
        defaults.set("REFRESH_SUCCEEDED", forKey: healthStateKey)
        defaults.set(Date(), forKey: lastSuccessfulKey)
        defaults.removeObject(forKey: lastErrorKey)
        if let deadline = defaults.object(forKey: deadlineKey) as? Date {
            defaults.set(deadline, forKey: satisfiedDeadlineKey)
        }
        // Publish the authoritative terminal ledger only after the run marker
        // is cleared and verified health is durable. A crash before this write
        // is recovered from terminal_intent=verified and the saved manifest.
        runRecord["state"] = "completed"
        runRecord["message"] = terminalDetail
        runRecord["health"] = "REFRESH_SUCCEEDED"
        runRecord["manifest_run_id"] = runID
        runRecord["manifest_summary"] = terminalManifestSummary(manifest, runID: runID, verified: true)
        runRecord.removeValue(forKey: "manifest")
        runRecord["terminal_at"] = Date().timeIntervalSince1970
        runRecord["updated_at"] = Date().timeIntervalSince1970
        saveRunRecord(runRecord, runID: runID)
        record(source: source, result: renewalOutcome == .renewed ? "verified" : renewalOutcome.rawValue, detail: terminalDetail)
        cancelDeadlineProtection()
        publishRunState("completed", runID: runID, requestID: requestID, origin: origin)
        notify(title: "Refresh completed", body: terminalDetail, kind: "verified", runID: runID,
               requestID: requestID, origin: origin)
        return true
    }

    @discardableResult
    private static func markFailed(runID: String, source: String, health: String,
                                   failure: CombinedFailure? = nil, message: String? = nil,
                                   result: String = "failure") -> Bool {
        guard var runRecord = runLedger()[runID],
              !["completed", "failed"].contains(runRecord["state"] as? String ?? ""),
              activeRun == nil || activeRun?.uuidString == runID else { return false }
        if let storedActive = defaults.string(forKey: activeRunKey), storedActive != runID { return false }
        if let manifest = defaults.dictionary(forKey: verificationKey), manifest["run_id"] as? String == runID {
            runRecord["manifest"] = manifest
            runRecord["state"] = "verifying"
            runRecord["updated_at"] = Date().timeIntervalSince1970
            saveRunRecord(runRecord, runID: runID)
        }
        let requestValue = runRecord["request_id"] as? String ?? ""
        let requestID = requestValue.isEmpty ? nil : requestValue
        let origin = runRecord["origin"] as? String
        let suppliedFailureMatches = failure.map {
            $0.operation == "refresh" && $0.correlationID == runID
        } ?? true
        let structured: CombinedFailure
        if let failure, suppliedFailureMatches {
            structured = failure
        } else if failure != nil {
            structured = CombinedFailure(operation: "refresh", stage: .refreshVerification,
                                         code: .staleResult, id: runID)
        } else {
            structured = CombinedFailure(operation: "refresh", stage: .refreshVerification, id: runID)
        }
        let currentManifest = (runRecord["manifest"] as? [String: Any]) ?? defaults.dictionary(forKey: verificationKey)
        let evidenceOutcome = V3RefreshEvidencePolicy.failurePresentation(currentManifest, runID: runID,
            stage: structured.stage.rawValue, code: structured.code.rawValue)
        runRecord["renewal_presentation"] = evidenceOutcome != nil
        if let currentManifest, currentManifest["run_id"] as? String == runID {
            runRecord["manifest"] = currentManifest
        }
        let safeMessage = V3DiagnosticPresentation.label(
            String((evidenceOutcome?.message ?? (suppliedFailureMatches ? message : nil) ?? structured.safeMessage).prefix(2048)), context: .refresh)
        // Persist a terminal intent before releasing the run marker. If iOS
        // stops LiveContainer between the release and final ledger write,
        // startup recovery can complete this exact failure instead of leaving
        // an orphaned running/verifying row.
        runRecord["terminal_intent"] = "failed"
        runRecord["state"] = "failing"
        runRecord["message"] = safeMessage
        runRecord["health"] = health
        runRecord["failure"] = structured.wire
        runRecord["active_run_id"] = "none"
        runRecord["manifest_run_id"] = ((runRecord["manifest"] as? [String: Any])?["run_id"] as? String) ?? "unknown"
        runRecord["source"] = source
        runRecord["result"] = evidenceOutcome?.rawValue ?? result
        runRecord["updated_at"] = Date().timeIntervalSince1970
        saveRunRecord(runRecord, runID: runID)
        if let activeRun { endRun(activeRun) }
        else if defaults.string(forKey: activeRunKey) == runID, let id = UUID(uuidString: runID) { endRun(id) }

        var terminalFailure: [String: Any] = [
            "run_id": runID, "request_id": requestValue, "origin": origin ?? "unknown",
            "source": source, "network_preflight": runRecord["network_preflight"] as? String ?? "unknown",
            "active_run_id": "none", "health": health,
            "manifest_run_id": runRecord["manifest_run_id"] as? String ?? "unknown",
            "message": safeMessage, "safe_message": safeMessage, "failure": structured.wire
        ]
        for (wireKey, recordKey) in [
            ("operation", "operation"), ("stage", "stage"), ("code", "code"),
            ("correlationID", "correlation"), ("underlyingDomain", "underlying_domain"),
            ("underlyingCode", "underlying_code"), ("safeCause", "safe_cause"),
            ("sourceStep", "source_step")
        ] {
            if let value = structured.wire[wireKey] { terminalFailure[recordKey] = value }
        }
        terminalFailure["retryable"] = structured.retryable.map { $0 as Any } ?? "unknown"
        defaults.set(terminalFailure, forKey: currentRunFailureKey)
        defaults.set(health, forKey: healthStateKey)
        defaults.set(safeMessage, forKey: lastErrorKey)
        runRecord["state"] = "failed"
        runRecord["manifest_summary"] = terminalManifestSummary(
            runRecord["manifest"] as? [String: Any], runID: runID, verified: false)
        runRecord.removeValue(forKey: "manifest")
        runRecord["terminal_at"] = Date().timeIntervalSince1970
        runRecord["updated_at"] = Date().timeIntervalSince1970
        saveRunRecord(runRecord, runID: runID)
        record(source: source, result: evidenceOutcome?.rawValue ?? result, detail: safeMessage)
        publishRunState("failed", runID: runID, requestID: requestID, origin: origin)
        notify(title: evidenceOutcome?.title ?? "Refresh failed", body: safeMessage, kind: "failed", runID: runID,
               requestID: requestID, origin: origin)
        return true
    }

    private static func clearHostHandoffState(runID: String? = nil) {
        if let runID, defaults.string(forKey: hostHandoffRunKey) != runID { return }
        defaults.removeObject(forKey: hostHandoffKey)
        defaults.removeObject(forKey: hostHandoffRunKey)
        defaults.removeObject(forKey: hostHandoffStartedKey)
        defaults.removeObject(forKey: hostBaselineKey)
    }

    // A crash can happen after the terminal ledger/health is committed but
    // before the host-handoff metadata is removed. Reconcile that durable
    // terminal record first so a later profile check cannot rewrite failure
    // health back to HOST_REFRESH_AWAITING_RELAUNCH.
    private static func restoreTerminalHostHandoffIfNeeded() -> Bool {
        guard let runID = defaults.string(forKey: hostHandoffRunKey),
              let record = runLedger()[runID],
              let state = record["state"] as? String,
              ["completed", "failed"].contains(state) else { return false }
        if let health = record["health"] as? String { defaults.set(health, forKey: healthStateKey) }
        if state == "failed", let message = record["message"] as? String, !message.isEmpty {
            defaults.set(message, forKey: lastErrorKey)
        } else {
            defaults.removeObject(forKey: lastErrorKey)
        }
        clearHostHandoffState(runID: runID)
        return true
    }

    private static func verifyPendingHostHandoff() {
        guard activeRun == nil, defaults.bool(forKey: hostHandoffKey) else { return }
        if let uncertain = defaults.string(forKey: uncertainMutationKey), uncertain != defaults.string(forKey: hostHandoffRunKey) { return }
        if restoreTerminalHostHandoffIfNeeded() { return }
        guard let baseline = defaults.dictionary(forKey: hostBaselineKey),
              let runID = baseline["run_id"] as? String,
              runID == defaults.string(forKey: hostHandoffRunKey),
              let previous = baseline["expiration"] as? Date,
              let bundle = hostBundle, let bundleID = bundle.bundleIdentifier else {
            defaults.set(true, forKey: retryExhaustedKey)
            let message = "The refresh could not verify the installed host profile because its handoff record or baseline is incomplete. Review Refresh history and app expiration before retrying." + "\nError ID: SS-VERIFY-D057"
            if let runID = defaults.string(forKey: hostHandoffRunKey),
               UUID(uuidString: runID) != nil,
               runLedger()[runID] != nil {
                let failure = CombinedFailure(operation: "refresh", stage: .refreshVerification,
                    code: .missingResult, id: runID, retryable: false)
                if markFailed(runID: runID, source: "relaunch", health: "HOST_REFRESH_UNVERIFIED",
                    failure: failure, message: message, result: "host_baseline_unavailable") {
                    clearHostHandoffState(runID: runID)
                    return
                }
                if restoreTerminalHostHandoffIfNeeded() { return }
                // Preserve the handoff record if a different active run still
                // owns refresh state; do not clear another run's evidence.
                return
            }
            defaults.set("HOST_REFRESH_UNVERIFIED", forKey: healthStateKey)
            defaults.set(message, forKey: lastErrorKey)
            clearHostHandoffState()
            record(source: "relaunch", result: "host_unverified", detail: message)
            return
        }
        do {
            let current = try LiveContainerHostProfile.read(
                at: bundle.bundleURL.appendingPathComponent("embedded.mobileprovision"), expectedBundleID: bundleID)
            guard current.expiration > previous, current.expiration > Date() else {
                defaults.set("HOST_REFRESH_AWAITING_RELAUNCH", forKey: healthStateKey)
                defaults.set(Self.hostExpirationNotAdvancedMessage, forKey: lastErrorKey)
                print("[LIVE_CONTAINER_REFRESH] HOST_REFRESH_UNVERIFIED reason=installed_profile_expiration_not_advanced")
                if let started = defaults.object(forKey: hostHandoffStartedKey) as? Date,
                   Date().timeIntervalSince(started) >= 180 {
                    defaults.set(true, forKey: retryExhaustedKey)
                    let message = "The installed host profile did not advance after replacement. Retry manually; no success was recorded." + "\nError ID: SS-VERIFY-D058"
                    let failed = markFailed(runID: runID, source: "relaunch", health: "HOST_REFRESH_FAILED",
                        failure: CombinedFailure(operation: "refresh", stage: .refreshVerification,
                            code: .timedOut, id: runID, retryable: true),
                        message: message, result: "host_refresh_failed")
                    if failed { clearHostHandoffState(runID: runID) }
                    else { _ = restoreTerminalHostHandoffIfNeeded() }
                }
                return
            }
            guard var manifest = defaults.dictionary(forKey: verificationKey),
                  V3HostProfileRenewalProof.record(in: &manifest, runID: runID, baseline: baseline,
                    installedBundleID: bundleID, observedIdentifier: current.identifier,
                    observedExpiration: current.expiration, observedAt: Date()) else {
                // Incomplete/wrong-run baseline or host mapping never borrows another app's evidence.
                let failed = markFailed(runID: runID, source: "relaunch", health: "HOST_REFRESH_UNVERIFIED",
                    failure: CombinedFailure(operation: "refresh", stage: .refreshVerification,
                        code: .missingResult, id: runID, retryable: false),
                    message: Self.hostRelaunchUnverifiedMessage, result: "host_baseline_unavailable")
                if failed { clearHostHandoffState(runID: runID) }
                return
            }
            defaults.set(manifest, forKey: verificationKey)
            defaults.set(true, forKey: hostVerifiedKey)
            print("[LIVE_CONTAINER_REFRESH] HOST_REFRESH_VERIFIED evidence=installed_profile_expiration_advanced")
            let batch = verifyRefreshManifest(runID: runID)
            if batch.verified {
                markVerified(runID: runID, source: "relaunch", detail: "LiveContainer's installed profile renewed; all requested app results were confirmed.")
            } else {
                // Host profile renewal is only one part of the run. Persist a
                // terminal failure for the batch if its per-app manifest is
                // absent or incomplete; never announce refresh success here.
                let failure = batch.failure ?? CombinedFailure(operation: "refresh",
                    stage: .refreshVerification, code: .missingResult, id: runID, retryable: false)
                let failed = markFailed(runID: runID, source: "relaunch", health: "REFRESH_FAILED",
                    failure: failure, message: batch.reason, result: "host_verified_batch_unconfirmed")
                if failed { clearHostHandoffState(runID: runID) }
                else { _ = restoreTerminalHostHandoffIfNeeded() }
            }
        } catch {
            defaults.set("HOST_REFRESH_AWAITING_RELAUNCH", forKey: healthStateKey)
            // lastErrorKey is rendered as product copy on Home. A bridged error
            // description is a numeric domain and code there, so the raw text
            // stays in the log and the user gets something readable.
            defaults.set(Self.hostRelaunchUnverifiedMessage, forKey: lastErrorKey)
            print("[LIVE_CONTAINER_REFRESH] HOST_REFRESH_UNVERIFIED error=\(error.localizedDescription)")
        }
    }

    private static func verifyGuestSignatures() -> Bool {
        // Guests are not standalone InstalledApps and are never re-signed here. Some have no signature of
        // LiveContainer at all: without its certificate, or when the person or the kind of app rules it out.
        guard LCSharedUtils.certificatePassword() != nil else { return true }
        let guests = DataManager.shared.model.apps + DataManager.shared.model.hiddenApps
        for guest in guests where !guest.appInfo.dontSign && !guest.appInfo.is32bit {
            guard let path = guest.appInfo.bundlePath(), let executable = Bundle(path: path)?.executableURL,
                  executable.path.withCString({ checkCodeSignature($0) }) else {
                print("[LIVE_CONTAINER_REFRESH] GUEST_SIGNATURE_INVALID bundle_id=\(guest.appInfo.bundleIdentifier())")
                return false
            }
        }
        return true
    }

    private static func execute(source: String, task: BGTask? = nil, manualRequestID: String? = nil,
                                manualOrigin: String? = nil,
                                gate: LiveContainerRefreshCompletionGate = LiveContainerRefreshCompletionGate(),
                                work: Work? = nil) async {
        // V3_SECONDARY_REFRESH_OWNERSHIP_V1: a refresh runs in the primary only.
        guard !V3ContainerPlacement.isSecondary else {
            if gate.claim() { task?.setTaskCompleted(success: true) }
            print("[LIVE_CONTAINER_REFRESH] NO_OP source=\(source) reason=secondary_container")
            return
        }
        if !requireSharedStore() {
            task?.setTaskCompleted(success: false)
            return
        }
        guard !gate.isFinished, !Task.isCancelled else { return }
        let manual = source == "manual" || source == "alarm_action" || source == "vpn_return"
        let now = Date()
        print("[LIVE_CONTAINER_REFRESH] TASK_TRIGGERED source=\(source) at=\(now.timeIntervalSince1970)")
        let startedByIOS = source == "bgprocessing" || source == "bgapprefresh"
        if startedByIOS { defaults.set(now, forKey: lastWakeKey) }
        observeMissedDeadline(now: now)
        // iOS may suspend the app as soon as its task has ended. The answer therefore comes last, after the
        // result is written down and the next task is requested.
        var answer: Bool?
        defer { if let answer { task?.setTaskCompleted(success: answer) } }
        func finish(_ success: Bool) {
            if gate.claim() { answer = success }
        }
        guard manual || defaults.bool(forKey: enabledKey) else { finish(true); return }
        func alreadyRunning() async {
            print("[LIVE_CONTAINER_REFRESH] RUN_COALESCED source=\(source)")
            if manual {
                record(source: source, result: "coalesced", detail: "A refresh is already running. Wait for it to finish before retrying.")
                notify(title: "Refresh already running", body: "A refresh is already running. Wait for it to finish before retrying.", kind: "coalesced",
                       requestID: manualRequestID)
            }
            if task != nil, let other = activeWork?.running, let otherID = activeRun?.uuidString {
                // That refresh stops when iOS suspends the app, and iOS may do that once this task has ended.
                // So the task stays open until the refresh is done, and answers for it.
                await other.value
                finish(runLedger()[otherID]?["state"] as? String == "completed")
            } else {
                finish(true)
            }
            if task != nil { schedule() }
        }
        // Before anything else: the mark of a refresh that is running looks like the one of a refresh that was cut off.
        if activeRun != nil { await alreadyRunning(); return }
        if startedByIOS { advanceTarget(now: now) }
        guard compactWorkIsDue(now: now, manual: manual) else {
            if manual, defaults.bool(forKey: hostHandoffKey) {
                notify(title: "Refresh awaiting verification", body: "A host replacement is still pending. Reopen LiveContainer and check the installed profile before retrying.", kind: "host_handoff",
                       requestID: manualRequestID)
            }
            print("[LIVE_CONTAINER_REFRESH] NO_OP source=\(source)")
            finish(true)
            if task != nil { schedule() }
            return
        }
        if source == "bgapprefresh" {
            print("[LIVE_CONTAINER_REFRESH] WATCHDOG_DUE action=resubmit_bgprocessing")
            schedule()
            finish(true)
            return
        }
        if V3RefreshUncertaintyAdmissionPolicy.hasPendingMarker(
            defaults.string(forKey: uncertainMutationKey)) {
            let detail = V3RefreshUncertaintyAcknowledgmentPolicy.blockedMessage
            let uncertainRunID = defaults.string(forKey: uncertainMutationKey)
            record(source: source, result: "blocked_unconfirmed_run", detail: detail)
            if manual {
                notify(title: "Refresh paused", body: detail, kind: "uncertainty_blocked",
                       runID: uncertainRunID, requestID: manualRequestID, origin: manualOrigin)
            }
            print("[LIVE_CONTAINER_REFRESH] RUN_BLOCKED reason=uncertain_mutation source=\(source)")
            finish(false)
            return
        }
        guard let runID = beginRun(source: source, manual: manual, requestID: manualRequestID,
                                   manualOrigin: manualOrigin) else {
            await alreadyRunning()
            return
        }
        activeWork = work
        work?.runID = runID
        if source == "bgprocessing" { defaults.set(now, forKey: lastTaskKey) }
        // Locking the phone would cut this refresh off. iOS's own task needs no screen.
        if task == nil { V3ScreenAwake.hold() }
        defer {
            if task == nil { V3ScreenAwake.release() }
            if activeWork === work { activeWork = nil }
            schedule()
        }
        // From here on another request stands by, in case iOS ends the whole app during this refresh.
        if startedByIOS { schedule() }
        let correlatedRequestValue = defaults.string(forKey: activeManualRequestKey) ?? ""
        let correlatedRequestID = correlatedRequestValue.isEmpty ? nil : correlatedRequestValue
        let correlatedOrigin = runLedger()[runID.uuidString]?["origin"] as? String
        do {
            print("[LIVE_CONTAINER_REFRESH] NETWORK_PREFLIGHT_START run_id=\(runID.uuidString) request_id=\(correlatedRequestID ?? "none") origin=\(correlatedOrigin ?? "unknown") source=\(source)")
            let ownsNetworkRun: @MainActor () -> Bool = {
                ownsNetworkPreflight(runID: runID, requestID: correlatedRequestID,
                    source: source, gateFinished: gate.isFinished)
            }
            let preflight = try await LiveContainerNetworkPreflight.check(
                allowForegroundActivation: manual && source != "vpn_return" && task == nil,
                scheduledBackground: source == "bgprocessing" && task is BGProcessingTask,
                runID: runID.uuidString, ownsRun: ownsNetworkRun)
            try Task.checkCancellation()
            guard ownsNetworkRun() else { throw CancellationError() }
            recordNetworkPreflight(preflight.ledgerStatus, runID: runID.uuidString)
            let extraTime = task == nil ? ExtraTime { stepAside() } : nil
            defer { extraTime?.end() }
            let preflightMarker = preflight.ledgerStatus == "deferred_to_owned_probe"
                ? "NETWORK_PREFLIGHT_DEFERRED" : "NETWORK_PREFLIGHT_PASS"
            print("[LIVE_CONTAINER_REFRESH] \(preflightMarker) run_id=\(runID.uuidString) request_id=\(correlatedRequestID ?? "none") origin=\(correlatedOrigin ?? "unknown")")
            try await performRefreshWithVPNRecovery(runID: runID, source: source,
                hasBackgroundTask: task != nil, activationAlreadyAttempted: preflight.activationAttempted,
                requestID: correlatedRequestID, ownsNetworkRun: ownsNetworkRun)
            markRunVerifying(runID: runID.uuidString,
                             manifest: defaults.dictionary(forKey: verificationKey))
            let verification = verifyRefreshManifest(runID: runID.uuidString)
            if verification.hostHandoff {
                guard gate.claim() else { return }
                waitForReopening(runID, source: source, reason: verification.reason)
                // Completion of this handler is not a claim of refresh success.
                answer = false
            } else if verification.verified {
                let guestsValid = verifyGuestSignatures()
                try Task.checkCancellation()
                guard gate.claim() else { return }
                guard markVerified(runID: runID.uuidString, source: source, detail: "All requested installed-app results were confirmed.") else {
                    let failure = CombinedFailure(operation: "refresh", stage: .refreshVerification,
                        code: .missingResult, id: runID.uuidString)
                    _ = markFailed(runID: runID.uuidString, source: source, health: "REFRESH_FAILED",
                                   failure: failure,
                                   message: "Refresh failed during refreshVerification, but no safe underlying cause was available.")
                    answer = false
                    return
                }
                print("[LIVE_CONTAINER_REFRESH] REFRESH_RESULT run_id=\(runID.uuidString) success=true verified=true")
                answer = true
                if !guestsValid {
                    // A refresh does not sign the apps inside LiveContainer, so this is news of its own and does
                    // not undo a result that this device confirmed.
                    record(source: source, result: "guest_signature_invalid", detail: Self.guestSignatureMessage)
                    notify(title: "The signature of one app is not valid", body: Self.guestSignatureMessage,
                           kind: "guest_invalid", requestID: correlatedRequestID)
                }
            } else {
                if let failure = verification.failure { throw failure }
                throw NSError(domain: "LiveContainerRefresh.Verification", code: 1001,
                    userInfo: [NSLocalizedDescriptionKey: verification.reason])
            }
        } catch {
            // Capture ownership before claiming completion; a cancelled or replaced
            // preflight cannot grant permission to schedule another run.
            let ownsFailedPreflight = !Task.isCancelled && ownsNetworkPreflight(
                runID: runID, requestID: correlatedRequestID, source: source,
                gateFinished: gate.isFinished)
            guard gate.claim() else { return } // Expiration already recorded the outcome.
            let preflightPending = runLedger()[runID.uuidString]?["network_preflight"] as? String == "pending"
            if preflightPending {
                recordNetworkPreflight("failed", runID: runID.uuidString)
            }
            let nsError = error as NSError
            // By day Wi-Fi or the VPN is often off. A try on the open screen does not count for the night.
            let counts = source != "launch_or_resume"
            let count = defaults.integer(forKey: retryCountKey) + (counts ? 1 : 0)
            defaults.set(count, forKey: retryCountKey)
            let failure = structuredRefreshFailure(error, runID: runID.uuidString)
            // Normalize known preflight errors before deciding whether replay is safe.
            // A matching NSError after preflight is not evidence of no mutation.
            let knownPreflightFailure = ownsFailedPreflight && preflightPending && nsError.domain == "LiveContainerRefresh.Network" && (1...4).contains(nsError.code)
            let structured: CombinedFailure? = (error is CombinedFailure || knownPreflightFailure) ? failure : nil
            // This is a conservative scheduling policy, not a claim that an unknown
            // authentication retryability has become false in the authoritative error.
            let terminalEvidence = V3RefreshEvidencePolicy.terminalOutcome(defaults.dictionary(forKey: verificationKey), runID: runID.uuidString)
            let mutationUnclear = structured.map { !V3RefreshEvidencePolicy.isPreMutationFailure(stage: $0.stage.rawValue, sourceStep: $0.sourceStep?.rawValue) } ?? true
            let requiresExplicitRetry = mutationUnclear || terminalEvidence != nil || structured?.retryable == false || structured?.stage == .authentication || structured?.code == .cancelled
            if defaults.string(forKey: uncertainMutationKey) == nil,
               !requiresExplicitRetry,
               !(error is CancellationError), !LiveContainerRefreshPolicy.isUserActionFailure(nsError),
               let delay = counts ? LiveContainerRefreshPolicy.retryDelay(failureCount: count) : openScreenRetryDelay {
                defaults.set(Date().addingTimeInterval(delay), forKey: nextRetryKey)
            } else {
                defaults.removeObject(forKey: nextRetryKey)
                defaults.set(true, forKey: retryExhaustedKey)
            }
            let networkState = failure.safeCause == .wifiUnavailable ? "WIFI_UNAVAILABLE" :
                (failure.safeCause == .localDevVPNUnavailable ? "VPN_UNAVAILABLE" :
                 (failure.stage == .network ? "REFRESH_FAILED" : "REFRESH_FAILED"))
            let safeMessage = failure.safeMessage
            _ = markFailed(runID: runID.uuidString, source: source, health: networkState,
                           failure: failure, message: safeMessage)
            print("[LIVE_CONTAINER_REFRESH] REFRESH_RESULT run_id=\(runID.uuidString) success=false verified=false \(failure.technicalDetails)")
            answer = false
        }
    }

    // USER_INITIATED_CANCEL: one started piece of refresh work. A cancel request cancels the same
    // task the BGTask expiration handler cancels.
    private final class Work {
        let source: String
        let requestID: String?
        let task: BGTask?
        let gate = LiveContainerRefreshCompletionGate()
        var running: Task<Void, Never>?
        var runID: UUID?
        init(source: String, requestID: String? = nil, task: BGTask? = nil) {
            self.source = source
            self.requestID = requestID
            self.task = task
        }
    }
    /// The work that owns the active run, and the one that was started last. Work that finds another refresh
    /// running only says so. It never takes the place of the refresh that a person can stop.
    private static var activeWork: Work?
    private static var latestWork: Work?
    private static var waitingStart: DispatchWorkItem?

    @discardableResult
    private static func start(_ work: Work, _ body: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let running = Task { @MainActor in await body() }
        work.running = running
        latestWork = work
        return running
    }

    static func requestCancellation(runID: String, requestID: String) {
        let activeRun = defaults.string(forKey: activeRunKey) ?? ""
        // A stale UI attempt must not cancel a different run. Identity is the
        // exact run, or the exact request before the run ID exists.
        let matchesRun = !runID.isEmpty && runID == activeRun
        let requested = [activeWork, latestWork].compactMap { $0 }
            .first { !requestID.isEmpty && $0.requestID == requestID }
        guard let running = (matchesRun ? activeWork : requested)?.running, !running.isCancelled else {
            print("[LIVE_CONTAINER_REFRESH] CANCEL_IGNORED run_id=\(runID) request_id=\(requestID) active=\(activeRun)")
            return
        }
        print("[LIVE_CONTAINER_REFRESH] CANCEL_REQUESTED run_id=\(runID.isEmpty ? "unknown" : runID)")
        running.cancel()
    }

    /// Whoever leaves LiveContainer during a refresh still leaves it about half a minute to finish.
    @MainActor
    private final class ExtraTime {
        private var id = UIBackgroundTaskIdentifier.invalid
        init(whenUsedUp: @escaping @MainActor () -> Void) {
            id = UIApplication.shared.beginBackgroundTask(withName: "LiveContainer refresh") { [weak self] in
                // UIKit calls this on the main thread and suspends the app after it.
                MainActor.assumeIsolated {
                    whenUsedUp()
                    self?.end()
                }
            }
        }
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    /// Nothing of this refresh can have reached the device. SideStore sets the mark right before it sends the first
    /// thing, and the mark goes away again only together with a result.
    private static func hasSentNothing(_ runID: String) -> Bool {
        defaults.string(forKey: uncertainMutationKey) == nil &&
            defaults.dictionary(forKey: verificationKey)?["run_id"] as? String != runID
    }

    /// LiveContainer itself was refreshed. Only a new start can confirm that.
    private static func waitForReopening(_ run: UUID, source: String, reason: String) {
        let request = runLedger()[run.uuidString]?["request_id"] as? String ?? ""
        let origin = runLedger()[run.uuidString]?["origin"] as? String
        endRun(run)
        defaults.set("HOST_REFRESH_AWAITING_RELAUNCH", forKey: healthStateKey)
        record(source: source, result: "host_handoff_awaiting_relaunch", detail: reason)
        publishRunState("verifying", runID: run.uuidString, requestID: request.isEmpty ? nil : request, origin: origin)
        notify(title: "Host refresh awaiting verification", body: "Reopen LiveContainer to check that its installed profile renewed.",
               kind: "host_handoff", runID: run.uuidString, requestID: request.isEmpty ? nil : request, origin: origin)
    }

    /// Ends a refresh that has sent nothing yet, and leaves it due. A refresh that a person asked for only
    /// ends this way when that person said so. false: a refresh is still running, and nothing was changed.
    @discardableResult
    private static func stepAside(evenIfAsked: Bool = false) -> Bool {
        guard let id = activeRun, let work = activeWork, var run = runLedger()[id.uuidString],
              evenIfAsked || work.source == "launch_or_resume" || work.source == "bgprocessing",
              hasSentNothing(id.uuidString), work.gate.claim() else { return false }
        work.running?.cancel()
        run["state"] = "failed"
        run["terminal_intent"] = "failed"
        run["result"] = "postponed"
        run["health"] = "REFRESH_POSTPONED"
        run["message"] = postponedMessage
        run["terminal_at"] = Date().timeIntervalSince1970
        run["updated_at"] = Date().timeIntervalSince1970
        saveRunRecord(run, runID: id.uuidString)
        endRun(id)
        defaults.set("REFRESH_POSTPONED", forKey: healthStateKey)
        record(source: work.source, result: "postponed", detail: postponedMessage)
        publishRunState("failed", runID: id.uuidString, requestID: work.requestID, origin: run["origin"] as? String)
        schedule()
        work.task?.setTaskCompleted(success: false)
        return true
    }

    /// An app that opens ends LiveContainer, and a running refresh with it. A refresh that started by itself
    /// and has sent nothing yet steps aside. For any other one the person has to decide.
    static func mayCloseForAnApp() -> Bool {
        cancelWaitingStart()
        return activeRun == nil || stepAside()
    }
    /// The person decided to open the app. A refresh that has sent nothing ends properly then, so that nothing
    /// has to be checked later.
    static func closeForAnApp() { stepAside(evenIfAsked: true) }

    private static func handle(_ task: BGTask, source: String) {
        let work = Work(source: source, task: task)
        let gate = work.gate
        let running = start(work) { await execute(source: source, task: task, gate: gate, work: work) }
        task.expirationHandler = {
            // Claim the end first, so that the work does not write its cancellation down as a failure.
            let ended = gate.claim()
            running.cancel()
            guard ended else { return }
            Task { @MainActor in
                // A refresh that this task only waited for keeps its own result.
                var confirmed = false
                if let run = work.runID, run == activeRun { confirmed = recordExpiration(of: run, source: source) }
                schedule()
                task.setTaskCompleted(success: confirmed)
            }
        }
    }

    /// Writes down what is known at the moment iOS takes its time back. true: the refresh was confirmed before that.
    private static func recordExpiration(of run: UUID, source: String) -> Bool {
        let id = run.uuidString
        let hasResult = defaults.dictionary(forKey: verificationKey)?["run_id"] as? String == id
        let result = hasResult ? verifyRefreshManifest(runID: id) : nil
        if let result, result.verified {
            return markVerified(runID: id, source: source, detail: result.reason)
        }
        if let result, result.hostHandoff {
            waitForReopening(run, source: source, reason: result.reason)
            return false
        }
        let sentNothing = hasSentNothing(id)
        let count = defaults.integer(forKey: retryCountKey) + 1
        defaults.set(count, forKey: retryCountKey)
        if sentNothing, let delay = LiveContainerRefreshPolicy.retryDelay(failureCount: count) {
            defaults.set(Date().addingTimeInterval(delay), forKey: nextRetryKey)
        } else { defaults.set(true, forKey: retryExhaustedKey) }
        if let failure = result?.failure {
            _ = markFailed(runID: id, source: source, health: "REFRESH_FAILED", failure: failure, message: failure.safeMessage)
            return false
        }
        let failure = CombinedFailure(operation: "refresh", stage: .refreshVerification,
            code: .timedOut, id: id, retryable: true)
        let detail = sentNothing
            ? "iOS stopped this refresh before it began, for example because the phone was used. Nothing was changed. It is tried again later."
            : "iOS stopped this refresh in the middle, for example because the phone was used. Its result is not known, so automatic refresh is paused until you check your apps."
        _ = markFailed(runID: id, source: source, health: "REFRESH_INTERRUPTED", failure: failure,
                       message: detail + "\n" + failure.diagnosticLabel, result: "expired")
        return false
    }

    private static func recoverOrphanedRunLedger() {
        let ledger = runLedger()
        for (runID, record) in ledger {
            let currentState = record["state"] as? String ?? "unknown"
            if ["completed", "failed"].contains(currentState) { continue }
            let storedManifest = record["manifest"] as? [String: Any]
            let sharedManifest = defaults.dictionary(forKey: verificationKey)
            let manifest = storedManifest ?? (sharedManifest?["run_id"] as? String == runID ? sharedManifest : nil)
            let manifestIsComplete = manifest.map {
                $0["run_id"] as? String == runID &&
                    CombinedVerification.hasCompleteTerminalResults($0, runID: runID)
            } ?? false
            let hostHandoffPending = defaults.bool(forKey: hostHandoffKey) &&
                defaults.string(forKey: hostHandoffRunKey) == runID
            guard let action = V3RefreshTerminalRecoveryPolicy.action(
                state: record["state"] as? String ?? "unknown",
                terminalIntent: record["terminal_intent"] as? String,
                manifestIsComplete: manifestIsComplete,
                hostHandoffPending: hostHandoffPending) else { continue }

            switch action {
            case .finalizeVerified:
                guard let manifest else { continue }
                defaults.set(manifest, forKey: verificationKey)
                if V3RefreshEvidencePolicy.outcome(manifest, runID: runID).isVerified {
                    _ = markVerified(runID: runID, source: "relaunch_recovery",
                        detail: "All requested installed-app results were confirmed before LiveContainer closed.")
                } else {
                    _ = markFailed(runID: runID, source: "relaunch_recovery", health: "REFRESH_FAILED",
                        failure: CombinedFailure(operation: "refresh", stage: .refreshVerification,
                            code: .missingResult, id: runID, retryable: false),
                        message: V3RefreshEvidencePolicy.outcome(manifest, runID: runID).message)
                }
            case .finalizeFailed:
                let failure = (record["failure"] as? [String: Any]).flatMap {
                    CombinedFailure.decode($0, expectedID: runID)
                }
                _ = markFailed(runID: runID,
                    source: record["source"] as? String ?? "relaunch_recovery",
                    health: record["health"] as? String ?? "REFRESH_FAILED",
                    failure: failure, message: record["message"] as? String,
                    result: record["result"] as? String ?? "failure")
            case .markInterrupted:
                if defaults.string(forKey: activeRunKey) == runID { continue }
                _ = markFailed(runID: runID, source: "relaunch_recovery", health: "REFRESH_INTERRUPTED",
                    failure: CombinedFailure(operation: "refresh", stage: .refreshVerification,
                        code: .interrupted, id: runID, retryable: true),
                    message: "Refresh was interrupted before its terminal result was recorded.",
                    result: "interrupted")
            }
        }
    }

    static func register() {
        guard !registered else { return }
        // V3_SECONDARY_REFRESH_OWNERSHIP_V1
        guard !V3ContainerPlacement.isSecondary else {
            registered = true
            withdrawSecondaryBackgroundWork()
            return
        }
        guard requireSharedStore() else { return }
        registered = true
        V3RefreshNotificationLocalization.translate = { V3Localization.string($0) }
        hostBundle = Bundle.main
        recoverOrphanedRunLedger()
        // A durable marker from a terminated process is not a live mutex.
        if let interruptedRunID = defaults.string(forKey: activeRunKey) {
            // Until the network check has passed, SideStore was not asked for anything. Such a run leaves
            // nothing to check and does not pause automatic refresh.
            let sentNothing = runLedger()[interruptedRunID]?["network_preflight"] as? String == "pending" &&
                defaults.string(forKey: uncertainMutationKey) != interruptedRunID
            if !sentNothing { defaults.set(interruptedRunID, forKey: uncertainMutationKey) }
            defaults.removeObject(forKey: activeRunKey)
            defaults.removeObject(forKey: activeManualRequestKey)
            defaults.removeObject(forKey: activeManualOriginKey)
            defaults.removeObject(forKey: activeManualOriginRunKey)
            defaults.removeObject(forKey: expectedRunKey)
            let failure = CombinedFailure(operation: "refresh", stage: .refreshVerification,
                code: .interrupted, id: interruptedRunID, retryable: true)
            let detail = sentNothing ? "LiveContainer closed before this refresh began. Nothing was changed."
                : "LiveContainer closed while this refresh was running, so its result is not known. Check your apps and their expiration dates."
            if !markFailed(runID: interruptedRunID, source: "relaunch", health: "REFRESH_INTERRUPTED",
                           failure: failure, message: detail + "\n" + failure.diagnosticLabel,
                           result: "interrupted") {
                defaults.set("REFRESH_INTERRUPTED", forKey: healthStateKey)
                record(source: "relaunch", result: "interrupted", detail: "The previous process ended before recording completion.")
            }
        }
        do {
            let resolved = try LiveContainerRefreshTaskIdentifiers.resolve(info: hostBundle?.infoDictionary ?? [:])
            identifiers = resolved
            processingRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: resolved.processing, using: nil) { task in
                Task { @MainActor in handle(task, source: "bgprocessing") }
            }
            watchdogRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: resolved.watchdog, using: nil) { task in
                Task { @MainActor in handle(task, source: "bgapprefresh") }
            }
            print("[LIVE_CONTAINER_REFRESH] REGISTER_PASS processing=\(processingRegistered) watchdog=\(watchdogRegistered) task_id=\(resolved.processing)")
            if !processingRegistered || !watchdogRegistered {
                record(source: "scheduler", result: "registration_limited", detail: "iOS did not register every background task. Manual refresh remains available.")
            }
        } catch {
            defaults.set("foreground_recovery_only", forKey: strategyKey)
            defaults.set(Self.schedulerConfigurationMessage, forKey: lastErrorKey)
            record(source: "scheduler", result: "configuration_failed", detail: error.localizedDescription)
        }
    }

    static func requestRefreshNow() async {
        let requestID = UUID().uuidString
        let work = Work(source: "alarm_action", requestID: requestID)
        let running = start(work) {
            await execute(source: "alarm_action", manualRequestID: requestID, manualOrigin: "deadlineAlarm",
                          gate: work.gate, work: work)
        }
        await withTaskCancellationHandler { await running.value } onCancel: { running.cancel() }
    }
    static func runNow(requestID: String? = nil, origin: String? = nil) {
        // V3_SECONDARY_REFRESH_OWNERSHIP_V1
        guard !V3ContainerPlacement.isSecondary else { return }
        let work = Work(source: "manual", requestID: requestID)
        start(work) {
            // Manual refresh must reach scheduler admission promptly. The
            // system permission dialog is requested only by the explicit
            // notification-settings action, not as part of a refresh request.
            verifyPendingHostHandoff()
            await execute(source: "manual", manualRequestID: requestID, manualOrigin: origin,
                          gate: work.gate, work: work)
        }
    }

    static func recoverAfterLaunchOrResume() {
        // V3_SECONDARY_REFRESH_OWNERSHIP_V1
        guard !V3ContainerPlacement.isSecondary else { return }
        guard activeRun == nil else { return }
        guard requireSharedStore() else { return }
        // This only settles what happened before. iOS also starts the app without a screen, to give it time for
        // a refresh. That time comes with iOS's own task: a refresh that started here would run without it.
        verifyPendingHostHandoff()
        observeMissedDeadline(now: Date())
    }

    /// LiveContainer's own screen is in front. A refresh that is due does not have to wait for the night then.
    /// But most people come here to open an app, which ends LiveContainer. So it waits a moment first.
    static func screenBecameActive() {
        // V3_SECONDARY_REFRESH_OWNERSHIP_V1
        guard !V3ContainerPlacement.isSecondary else { return }
        guard activeRun == nil else { return }
        guard requireSharedStore() else { return }
        cancelWaitingStart()
        if LiveContainerNetworkPreflight.consumePendingReturn() {
            let work = Work(source: "vpn_return")
            start(work) { await execute(source: "vpn_return", gate: work.gate, work: work) }
            return
        }
        if isDueOnOpenScreen(now: Date()) { startSoon() }
    }

    private static func startSoon() {
        let waiting = DispatchWorkItem {
            MainActor.assumeIsolated {
                waitingStart = nil
                guard activeRun == nil, UIApplication.shared.applicationState == .active,
                      isDueOnOpenScreen(now: Date()) else { return }
                guard !hasToWait else { startSoon(); return }
                let work = Work(source: "launch_or_resume")
                start(work) { await execute(source: "launch_or_resume", gate: work.gate, work: work) }
            }
        }
        waitingStart = waiting
        DispatchQueue.main.asyncAfter(deadline: .now() + openScreenDelay, execute: waiting)
    }

    /// SideStore does one thing at a time, an app that is being opened may end LiveContainer in a moment, and
    /// two refreshes within a minute count as one.
    private static var hasToWait: Bool {
        let model = DataManager.shared.model
        let last = defaults.object(forKey: lastAttemptKey) as? Date
        return V3ServiceBridge.shared.isMutating || (model.apps + model.hiddenApps).contains { $0.isAppRunning } ||
            last.map { Date().timeIntervalSince($0) < coalescingWindow } == true
    }

    static func cancelWaitingStart() {
        waitingStart?.cancel()
        waitingStart = nil
    }

    /// Before the time iOS may use for it, only a refresh that is already missing starts.
    private static func isDueOnOpenScreen(now: Date) -> Bool {
        guard defaults.bool(forKey: enabledKey), defaults.object(forKey: earliestEligibleKey) != nil else { return false }
        let deadline = advanceTarget(now: now)
        guard compactWorkIsDue(now: now) else { return false }
        return now >= min(missingSince() ?? deadline, deadline.addingTimeInterval(-lead))
    }

    static func scheduleChanged() {
        // V3_SECONDARY_REFRESH_OWNERSHIP_V1
        guard !V3ContainerPlacement.isSecondary else { return }
        guard requireSharedStore() else { return }
        cancelDeadlineProtection()
        defaults.removeObject(forKey: deadlineKey)
        defaults.removeObject(forKey: satisfiedDeadlineKey)
        defaults.removeObject(forKey: wantedKey)
        defaults.set(false, forKey: retryExhaustedKey)
        defaults.set(0, forKey: retryCountKey)
        schedule()
        if defaults.bool(forKey: enabledKey) {
            Task { @MainActor in await requestNotificationPermission(); schedule() }
        }
    }

    static func cancelDeadlineProtection() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [warningIdentifier])
        if #available(iOS 26.1, *), defaults.bool(forKey: alarmScheduledKey) {
            LiveContainerAutoRefreshAlarmProvider.cancelIfAvailable()
        }
    }

    private static func scheduleDeadlineWarning(_ deadline: Date) {
        guard deadline > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = V3Localization.prose("Automatic refresh needs checking")
        content.body = V3Localization.prose("No refresh was confirmed for more than a day. Open LiveContainer and refresh by hand, or look at the refresh history.")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, deadline.timeIntervalSinceNow), repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: warningIdentifier, content: content, trigger: trigger)) { error in
            if let error { print("[LIVE_CONTAINER_REFRESH] DEADLINE_WARNING_FAIL error=\(error.localizedDescription)") }
        }
    }

    static func schedule() {
        // V3_SECONDARY_REFRESH_OWNERSHIP_V1
        guard !V3ContainerPlacement.isSecondary else { return }
        guard requireSharedStore() else { return }
        defer { NotificationCenter.default.post(name: planChangedNotification, object: nil) }
        guard defaults.bool(forKey: enabledKey) else {
            if let ids = identifiers {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: ids.processing)
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: ids.watchdog)
            }
            cancelDeadlineProtection()
            defaults.set("disabled", forKey: strategyKey)
            return
        }
        let now = Date()
        observeMissedDeadline(now: now)
        let deadline = advanceTarget(now: now)
        let warning = warningDate(now: now)
        if let warning { scheduleDeadlineWarning(warning) } // Pre-scheduled; does not require a future app wake.
        defaults.set(processingRegistered ? "native_without_alarmkit" : "foreground_recovery_only", forKey: strategyKey)
        if let ids = identifiers, var earliest = nextStart(now: now) {
            // During a refresh this request only stands by.
            if activeRun != nil { earliest = max(earliest, now.addingTimeInterval(30 * 60)) }
            let request = BGProcessingTaskRequest(identifier: ids.processing)
            request.requiresNetworkConnectivity = true
            request.requiresExternalPower = false
            request.earliestBeginDate = earliest
            do {
                try BGTaskScheduler.shared.submit(request)
                print("[LIVE_CONTAINER_REFRESH] SCHEDULE_PASS target_deadline=\(deadline.timeIntervalSince1970) earliest_begin=\(earliest.timeIntervalSince1970)")
            } catch {
                defaults.set(Self.backgroundSubmitFailedMessage, forKey: lastErrorKey)
                record(source: "scheduler", result: "bgprocessing_submit_failed", detail: error.localizedDescription)
            }
            // A watchdog is one bounded opportunity, not a repeated polling job.
            if watchdogRegistered, deadline > now {
                let watchdog = BGAppRefreshTaskRequest(identifier: ids.watchdog)
                watchdog.earliestBeginDate = deadline
                do { try BGTaskScheduler.shared.submit(watchdog) }
                catch { record(source: "scheduler", result: "bgapprefresh_submit_failed", detail: error.localizedDescription) }
            }
        }
        if #available(iOS 26.1, *), let warning {
            Task { @MainActor in await LiveContainerAutoRefreshAlarmProvider.scheduleIfAvailable(deadline: warning) }
        }
    }

    /// iOS accepted this app's task. Without that, nothing can start by itself.
    static var isPossible: Bool { processingRegistered }

    /// From when iOS may start the next refresh by itself. nil while automatic refresh is off, not possible, or
    /// waits for a person.
    static func nextStart(now: Date) -> Date? {
        guard isPossible, defaults.bool(forKey: enabledKey), let deadline = defaults.object(forKey: deadlineKey) as? Date,
              defaults.string(forKey: uncertainMutationKey) == nil,
              !defaults.bool(forKey: manualOnlyAfterUncertaintyKey), !defaults.bool(forKey: hostHandoffKey) else { return nil }
        let earliest = LiveContainerRefreshPolicy.earliestUsefulDate(now: now, deadline: deadline, lead: lead,
            eligible: defaults.object(forKey: earliestEligibleKey) as? Date,
            retry: defaults.object(forKey: nextRetryKey) as? Date)
        guard defaults.bool(forKey: retryExhaustedKey) else { return earliest }
        // The tries for this target are used up. The next target gets its own time, without a visit to the app.
        return max(earliest, deadline, nextDate(after: deadline).addingTimeInterval(-lead))
    }

    /// The time by which a refresh is wanted. It moves on after a confirmed refresh, and when it has passed and
    /// its tries are used up.
    @discardableResult
    private static func advanceTarget(now: Date) -> Date {
        let current = defaults.object(forKey: deadlineKey) as? Date
        let satisfied = current != nil && current == defaults.object(forKey: satisfiedDeadlineKey) as? Date
        if let current, !satisfied, !(defaults.bool(forKey: retryExhaustedKey) && current < now) { return current }
        var from = now
        if satisfied, frequency != "interval", let confirmed = defaults.object(forKey: lastSuccessfulKey) as? Date {
            // A refresh shortly before the chosen time counts for that time.
            from = max(now, confirmed.addingTimeInterval(lead))
        }
        let next = nextDate(after: from)
        defaults.set(next, forKey: deadlineKey)
        defaults.removeObject(forKey: satisfiedDeadlineKey)
        if satisfied || current == nil { defaults.set(next, forKey: wantedKey) }
        else if defaults.object(forKey: wantedKey) == nil { defaults.set(current, forKey: wantedKey) }
        // Initial schedule creation must not erase a just-recorded failure/backoff.
        if current != nil {
            defaults.removeObject(forKey: nextRetryKey)
            defaults.set(false, forKey: retryExhaustedKey)
            defaults.set(0, forKey: retryCountKey)
        }
        return next
    }

    private static var frequency: String { defaults.string(forKey: frequencyKey) ?? "interval" }
    private static var lead: TimeInterval { LiveContainerRefreshPolicy.lead(frequency: frequency) }

    private static func nextDate(after now: Date) -> Date {
        if frequency == "interval" { return now.addingTimeInterval(6 * 60 * 60) }
        let minutes = max(0, min(1439, defaults.object(forKey: minutesKey) as? Int ?? 600))
        var parts = DateComponents(hour: minutes / 60, minute: minutes % 60, second: 0)
        if frequency == "weekly" { parts.weekday = max(1, min(7, defaults.object(forKey: weekdayKey) as? Int ?? 2)) }
        return Calendar.autoupdatingCurrent.nextDate(after: now, matching: parts, matchingPolicy: .nextTime,
            repeatedTimePolicy: .first) ?? now.addingTimeInterval(6 * 60 * 60)
    }
}

class SceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject { // Make SceneDelegate conform ObservableObject
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        self.window = (scene as? UIWindowScene)?.keyWindow
    }
    
}


@objc extension UIApplication {
    
    func hook_requestSceneSessionActivation(
        _ sceneSession: UISceneSession?,
        userActivity: NSUserActivity?,
        options: UIScene.ActivationRequestOptions?,
        errorHandler: ((any Error) -> Void)? = nil
    ) {
        var newOptions = options
        if newOptions == nil {
            newOptions = UIScene.ActivationRequestOptions()
        }
        newOptions!._setRequestFullscreen(UIScreen.main.bounds == self.keyWindow!.bounds)
        self.hook_requestSceneSessionActivation(sceneSession, userActivity: userActivity, options: newOptions, errorHandler: errorHandler)
    }
    
}

public class ViewAppIntentHandler: NSObject, ViewAppIntentHandling
{
    public func provideAppOptionsCollection(for intent: ViewAppIntent, with completion: @escaping (INObjectCollection<App>?, Error?) -> Void)
    {
        completion(INObjectCollection(items:[]), nil)
    }
}

// Existing embedded notification handling remains in SideStoreSupport.
extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
