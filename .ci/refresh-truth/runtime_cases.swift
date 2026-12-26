let run = "11111111-1111-4111-8111-111111111111"
let other = "22222222-2222-4222-8222-222222222222"
func evidence(_ renewal: String = "extended", store: String = "matched", certificate: String = "valid", ack: Any = true, dispatched: Any = true) -> [String: Any] {
    ["version": 1, "mutationDispatched": dispatched, "installAcknowledged": ack, "profileStore": store, "renewal": renewal, "certificate": certificate]
}
func manifest(_ value: [String: Any]? = evidence(), success: Bool = true) -> [String: Any] {
    var entry: [String: Any] = ["bundle_id": "example.main", "success": success]
    if let value { entry["verification"] = value }
    return ["version": 2, "schema": "LiveContainerRefreshManifestV2", "run_id": run,
        "expected_ids": ["example.main"], "requested_ids": ["example.main"], "skipped_ids": [String](), "results": [entry]]
}
func expect(_ value: @autoclosure () -> Bool, _ name: String) {
    precondition(value(), name); print("PASS " + name)
}
expect(V3RefreshEvidencePolicy.outcome(manifest(), runID: run) == .renewed, "matched_extended_valid")
expect(V3RefreshEvidencePolicy.outcome(manifest(evidence("unchanged")), runID: run) == .installedUnchanged, "imported_unchanged")
expect(V3RefreshEvidencePolicy.outcome(manifest(evidence("shortened")), runID: run) == .verificationFailed, "shortened")
expect(V3RefreshEvidencePolicy.outcome(manifest(evidence("unknown", store: "mismatch")), runID: run) == .verificationFailed, "missing_or_mismatched")
expect(V3RefreshEvidencePolicy.outcome(manifest(evidence("unknown", store: "unavailable")), runID: run) == .acknowledgedUnverified, "readback_unavailable")
expect(V3RefreshEvidencePolicy.outcome(manifest(evidence(certificate: "unknown")), runID: run) == .acknowledgedUnverified, "certificate_unknown")
expect(V3RefreshEvidencePolicy.outcome(manifest(evidence(certificate: "invalid")), runID: run) == .verificationFailed, "certificate_invalid")
expect(V3RefreshEvidencePolicy.outcome(manifest(nil), runID: run) == .unconfirmed, "legacy_success_not_renewed")
expect(V3RefreshEvidencePolicy.outcome(manifest(), runID: UUID().uuidString) == .unconfirmed, "stale_run")
expect(V3RefreshProfileEvidence(evidence(ack: 1)) == nil, "integer_not_boolean")
var extra = evidence(); extra["profileBytes"] = "secret"
expect(V3RefreshProfileEvidence(extra) == nil, "reject_extra_fields")
var wrongVersion = evidence(); wrongVersion["version"] = true
expect(V3RefreshProfileEvidence(wrongVersion) == nil, "reject_boolean_version")
var reason = evidence(); reason["reason"] = "account@example.com"
expect(V3RefreshProfileEvidence(reason) == nil, "reject_unbounded_reason")
expect(V3RefreshProfileEvidence(evidence("extended", store: "unavailable")) == nil, "reject_contradictory_extension")
expect(V3RefreshEvidencePolicy.outcome(manifest(evidence(), success: false), runID: run) == .acknowledgedUnverified, "save_failure_not_green")
var mixed = manifest(); mixed["expected_ids"] = ["example.main", "example.other"]; mixed["requested_ids"] = ["example.main", "example.other"]
mixed["results"] = [["bundle_id": "example.main", "success": true, "verification": evidence()], ["bundle_id": "example.other", "success": true, "verification": evidence("unchanged")]]
expect(V3RefreshEvidencePolicy.outcome(mixed, runID: run) == .installedUnchanged, "all_targets_required")
func summary(_ outcome: String, renewed: Int = 0, ack: Int = 1) -> [String: Any] {
    ["version": 2, "schema": "LiveContainerRefreshManifestSummaryV2", "run_id": run, "verified": true,
     "expected_count": 1, "result_count": 1, "failed_count": 0, "skipped_count": 0, "requested_count": 1,
     "evidence_version": 1, "renewal_outcome": outcome, "renewed_count": renewed, "acknowledged_count": ack]
}
let request = "22222222-2222-4222-8222-222222222222"
func record(_ outcome: String, state: String = "failed", renewed: Int = 0) -> [String: Any] {
    ["run_id": run, "request_id": request, "state": state, "renewal_presentation": true, "terminal_intent": "verified", "health": "REFRESH_SUCCEEDED",
     "manifest_run_id": run, "manifest_summary": summary(outcome, renewed: renewed)]
}
expect(!V3RefreshAllTerminalEvidencePolicy.verifiedSummary(summary("installedUnchanged"), record: record("installedUnchanged", state: "completed"), runID: run), "summary_unchanged_not_green")
expect(V3RefreshAllTerminalEvidencePolicy.verifiedSummary(summary("renewed", renewed: 1), record: record("renewed", state: "completed", renewed: 1), runID: run), "summary_exact_renewal")
var legacySummary = summary("renewed", renewed: 1); legacySummary.removeValue(forKey: "evidence_version")
expect(!V3RefreshAllTerminalEvidencePolicy.verifiedSummary(legacySummary, record: record("renewed", state: "completed", renewed: 1), runID: run), "legacy_summary_not_green")
var attempt = V3RefreshAllAttemptState(); attempt.begin(requestID: request)
expect(attempt.observe(record("installedUnchanged")) && attempt.terminalMessage == V3RefreshRenewalOutcome.installedUnchanged.message, "same_session_unchanged_message")
expect(!attempt.observe(record("renewed", state: "completed", renewed: 1)), "late_callback_cannot_promote_terminal")
attempt.acknowledge(); attempt.begin(requestID: request)
expect(attempt.observe(record("acknowledgedUnverified")) && attempt.terminalMessage == V3RefreshRenewalOutcome.acknowledgedUnverified.message, "same_session_unknown_message")
expect(!V3HomeRefreshVerificationPolicy.isVerified(manifest: manifest(nil), ledger: [run: record("renewed", state: "completed", renewed: 1)], activeRunID: nil, hostHandoffPending: false, uncertainMutationRunID: nil), "home_legacy_manifest_not_green")
var contradiction = evidence(); contradiction["reason"] = "certificateRevoked"
expect(V3RefreshProfileEvidence(contradiction) == nil, "reject_contradictory_reason")
var badRecord = record("installedUnchanged"); var badSummary = summary("installedUnchanged"); badSummary["evidence_version"] = true; badRecord["manifest_summary"] = badSummary
expect(V3RefreshEvidencePolicy.recordedOutcome(badRecord, runID: run) == nil, "reject_boolean_summary_version")
expect(V3RefreshEvidencePolicy.failurePresentation(manifest(), runID: run, stage: "refreshVerification", code: "failed") == nil, "downstream_guest_failure_preserved")
expect(V3RefreshEvidencePolicy.failurePresentation(manifest(evidence(), success: false), runID: run, stage: "persistence", code: "failed") == nil, "database_failure_preserved")
expect(V3RefreshEvidencePolicy.failurePresentation(manifest(), runID: run, stage: "refreshVerification", code: "missingResult") == nil, "renewed_never_failure_success_copy")
expect(V3RefreshEvidencePolicy.outcome(manifest(evidence("unknown", store: "unavailable", certificate: "unknown", ack: false), success: false), runID: run) == .mutationUnconfirmed, "lost_ack_not_acknowledged")
expect(!V3RefreshEvidencePolicy.canClearUncertainty(manifest(evidence("unknown", store: "unavailable", certificate: "unknown", ack: false), success: false), runID: run), "lost_ack_retains_uncertainty")
expect(!V3RefreshEvidencePolicy.canClearUncertainty(manifest(nil), runID: run), "missing_evidence_retains_uncertainty")
expect(V3RefreshEvidencePolicy.canClearUncertainty(manifest(), runID: run), "all_ack_can_settle_mutation")
expect(V3RefreshProfileEvidence(evidence(dispatched: false)) == nil, "ack_requires_dispatch")
expect(!V3RefreshEvidencePolicy.isPreMutationFailure(stage: "installation", sourceStep: "provisioningProfileInstallation"), "native_exception_no_auto_retry")
expect(!V3RefreshEvidencePolicy.isPreMutationFailure(stage: "command", sourceStep: nil), "unknown_boundary_no_auto_retry")
expect(V3RefreshEvidencePolicy.isPreMutationFailure(stage: "command", sourceStep: "refreshReadiness"), "known_readiness_remains_recoverable")
var host = manifest(nil); host["expected_ids"] = [V3HostProfileRenewalProof.originalHostID]; host["requested_ids"] = [V3HostProfileRenewalProof.originalHostID]; host["host_handoff"] = true
host["results"] = [["bundle_id": V3HostProfileRenewalProof.originalHostID, "success": true]]
let observedAt = Date(timeIntervalSince1970: 100)
let baseline: [String: Any] = ["run_id": run, "installed_bundle_id": "signed.host", "identifier": "TEAM.signed.host", "expiration": Date(timeIntervalSince1970: 200)]
expect(V3HostProfileRenewalProof.record(in: &host, runID: run, baseline: baseline, installedBundleID: "signed.host", observedIdentifier: "TEAM.signed.host", observedExpiration: Date(timeIntervalSince1970: 300), observedAt: observedAt), "host_owned_observation_recorded")
expect(V3RefreshEvidencePolicy.outcome(host, runID: run) == .hostProfileAdvanced, "host_proof_separate_mode")
var wrongHost = host; wrongHost["results"] = [["bundle_id": "example.main", "success": true]]; wrongHost["expected_ids"] = ["example.main"]; wrongHost["requested_ids"] = ["example.main"]
expect(V3RefreshEvidencePolicy.outcome(wrongHost, runID: run) != .renewed, "host_proof_cannot_cover_other_app")
var badBaseline = baseline; badBaseline["run_id"] = UUID().uuidString
expect(!V3HostProfileRenewalProof.record(in: &host, runID: run, baseline: badBaseline, installedBundleID: "signed.host", observedIdentifier: "TEAM.signed.host", observedExpiration: Date(timeIntervalSince1970: 300), observedAt: observedAt), "old_baseline_rejected")
expect(!V3HostProfileRenewalProof.record(in: &host, runID: run, baseline: baseline, installedBundleID: "wrong.host", observedIdentifier: "TEAM.signed.host", observedExpiration: Date(timeIntervalSince1970: 300), observedAt: observedAt), "wrong_host_identity_rejected")
expect(!V3HostProfileRenewalProof.record(in: &host, runID: run, baseline: baseline, installedBundleID: "signed.host", observedIdentifier: "TEAM.signed.host", observedExpiration: Date(timeIntervalSince1970: 200), observedAt: observedAt), "unchanged_host_expiry_rejected")
let sanitized = CombinedVerification.sanitized(["liveContainerAutoRefreshVerification": host, "liveContainerAutoRefreshHostHandoffRunID":run, "liveContainerAutoRefreshHostHandoff":true], runID:run)
expect((sanitized["liveContainerAutoRefreshVerification"] as? [String:Any])?["host_profile_verification"] == nil, "remote_host_proof_dropped")
func sanitize(_ value: [String:Any]) -> [String:Any] { CombinedVerification.sanitized(["liveContainerAutoRefreshVerification":value],runID:run) }
let validSafe = sanitize(manifest())["liveContainerAutoRefreshVerification"] as! [String:Any]
expect(V3RefreshEvidencePolicy.outcome(validSafe,runID:run) == .renewed, "valid_wire_evidence_preserved")
let missingSafe = sanitize(manifest(nil))["liveContainerAutoRefreshVerification"] as! [String:Any]
expect(V3RefreshEvidencePolicy.outcome(missingSafe,runID:run) == .unconfirmed, "missing_wire_evidence_unconfirmed")
var duplicate = manifest(); let originalEntries = duplicate["results"] as! [[String:Any]]; duplicate["results"] = originalEntries + originalEntries
expect(sanitize(duplicate).isEmpty, "duplicate_results_rejected_at_wire")
var empty = manifest(); empty["results"] = [[String:Any]](); empty["expected_ids"] = [String]()
expect(sanitize(empty).isEmpty, "empty_manifest_rejected_at_wire")
var malformed = manifest(); malformed["results"] = [["bundle_id":"example.main","success":true,"verification":["version":true]]]
let malformedSafe = sanitize(malformed)["liveContainerAutoRefreshVerification"] as! [String:Any]
expect((malformedSafe["results"] as! [[String:Any]])[0]["verification"] == nil, "malformed_proof_dropped_at_wire")
expect(V3RefreshEvidencePolicy.outcome(malformedSafe,runID:run) == .unconfirmed, "malformed_wire_never_green")
let directLost: [String: Any] = ["state":"failed", "backendSettled":true, "verification":evidence("unknown",store:"unavailable",certificate:"unknown",ack:false)]
expect(V3DirectProfileVerificationPolicy.blocksRetry(directLost, operation:"refresh"), "direct_lostack_settled_no_retry")
expect(V3DirectProfileVerificationPolicy.requiresDeviceCheck(directLost, operation:"refresh"), "direct_lostack_devicecheck")
let directUnchanged: [String: Any] = ["state":"completed", "backendSettled":true, "verification":evidence("unchanged")]
expect(V3DirectProfileVerificationPolicy.outcome(directUnchanged, operation:"resign") == .installedUnchanged, "direct_resign_unchanged_not_renewal")
expect(V3DirectProfileVerificationPolicy.blocksRetry(directUnchanged, operation:"resign"), "direct_ack_no_blind_retry")
let directBefore: [String: Any] = ["state":"cancelled", "backendSettled":true, "verification":evidence("unknown",store:"unavailable",certificate:"unknown",ack:false,dispatched:false)]
expect(!V3DirectProfileVerificationPolicy.blocksRetry(directBefore, operation:"install"), "direct_predispatch_retry_allowed")
expect(V3DirectProfileVerificationPolicy.outcome(["state":"completed"],operation:"install") == .unconfirmed, "direct_old_success_unconfirmed")
expect(!V3DirectProfileVerificationPolicy.blocksRetry(directLost,operation:"delete"), "delete_contract_unchanged")
expect(V3DirectProfileVerificationPolicy.blocksRetry(["state":"cancelled", "backendSettled":true],operation:"install"), "direct_missing_postmutation_evidence_blocks")
expect(V3DirectProfileVerificationPolicy.stopTerminalPolling(directLost,operation:"refresh"), "settled_lostack_stops_loading")
var directPending = directLost; directPending["backendSettled"] = false
expect(!V3DirectProfileVerificationPolicy.stopTerminalPolling(directPending,operation:"refresh"), "running_backend_keeps_owned_poll")
let directReadbackUnknown: [String:Any] = ["state":"completed","backendSettled":true,"verification":evidence("unknown",store:"unavailable",certificate:"valid")]
expect(V3DirectProfileVerificationPolicy.stopTerminalPolling(directReadbackUnknown,operation:"refresh"), "settled_readback_unknown_finite")
let bookkeepingUnknown: [String:Any] = ["state":"failed", "backendSettled":true, "outcomeUnknown":true, "verification":evidence("extended")]
expect(V3DirectProfileVerificationPolicy.stopTerminalPolling(bookkeepingUnknown,operation:"refresh"), "settled_bookkeeping_unknown_finite")
expect(V3DirectProfileVerificationPolicy.requiresDeviceCheck(bookkeepingUnknown,operation:"refresh"), "bookkeeping_unknown_requires_check")
expect(V3DirectProfileVerificationPolicy.blocksRetry(bookkeepingUnknown,operation:"refresh"), "bookkeeping_unknown_no_replay")
expect(V3DirectProfileVerificationPolicy.stopTerminalPolling(["state":"failed","backendSettled":true,"outcomeUnknown":true,"verification":"malformed"],operation:"install"), "malformed_unknown_finite")
expect(!V3DirectProfileVerificationPolicy.requiresDeviceCheck(["state":"completed","outcomeUnknown":1,"verification":evidence("extended")],operation:"refresh"), "numeric_unknown_not_boolean")

// V3_OPERATION_RESULT_V1: finished is confirmed only when this device showed the result.
func finished(_ value: [String: Any]?, _ more: [String: Any] = [:]) -> [String: Any] {
    var reply: [String: Any] = ["state": "completed", "backendSettled": true]
    reply["verification"] = value
    return reply.merging(more) { _, new in new }
}
let installs = ["install", "installURL", "installSharedIPA", "update"], firstInstall = finished(evidence("unknown"))
func confirmed(_ reply: [String: Any], _ operations: [String] = installs) -> Bool {
    operations.allSatisfy { V3DirectProfileVerificationPolicy.confirms(reply, operation: $0) }
}
func neverConfirmed(_ reply: [String: Any], _ operations: [String] = installs + ["refreshApp"]) -> Bool {
    operations.allSatisfy { !V3DirectProfileVerificationPolicy.confirms(reply, operation: $0) }
}
expect(confirmed(firstInstall), "first_install_without_an_earlier_expiration_confirmed")
expect(confirmed(finished(evidence("extended"))) && confirmed(finished(evidence("unchanged"))), "reinstall_with_the_same_profile_confirmed")
expect(installs.allSatisfy { V3DirectProfileVerificationPolicy.outcome(firstInstall, operation: $0) == nil }, "confirmed_install_has_no_renewal_verdict")
expect(installs.allSatisfy { !V3DirectProfileVerificationPolicy.requiresDeviceCheck(firstInstall, operation: $0) }, "confirmed_install_needs_no_device_check")
expect(V3DirectProfileVerificationPolicy.blocksRetry(firstInstall, operation: "install"), "confirmed_install_is_never_repeated")
expect(neverConfirmed(finished(evidence("shortened"))), "shorter_validity_not_confirmed")
expect(neverConfirmed(finished(evidence("unknown", certificate: "unknown"))), "unknown_certificate_not_confirmed")
expect(neverConfirmed(finished(evidence("unknown", certificate: "invalid"))), "invalid_certificate_not_confirmed")
expect(neverConfirmed(finished(evidence("unknown", store: "unavailable"))), "missing_readback_not_confirmed")
expect(neverConfirmed(finished(evidence("unknown", store: "mismatch"))), "other_profile_not_confirmed")
expect(neverConfirmed(finished(nil)), "completed_alone_not_confirmed")
expect(neverConfirmed(finished(evidence(), ["outcomeUnknown": true])), "unknown_outcome_not_confirmed")
expect(neverConfirmed(finished(evidence(), ["outcomeUnknown": 0])), "malformed_unknown_not_confirmed")
expect(neverConfirmed(finished(evidence(), ["state": "failed"])), "failed_with_evidence_not_confirmed")
expect(V3DirectProfileVerificationPolicy.requiresDeviceCheck(finished(evidence("unknown", certificate: "unknown")), operation: "install"), "unconfirmed_install_keeps_its_device_check")
expect(!V3DirectProfileVerificationPolicy.requiresDeviceCheck(finished(evidence("unknown", certificate: "unknown")), operation: "installURL"), "unconfirmed_link_install_adds_no_hold")
expect(confirmed(finished(evidence()), ["refreshApp"]), "renewed_app_confirmed")
expect(V3DirectProfileVerificationPolicy.outcome(finished(evidence()), operation: "refreshApp") == .renewed, "renewed_app_outcome")
expect(neverConfirmed(firstInstall, ["refreshApp"]) && neverConfirmed(finished(evidence("unchanged")), ["refreshApp"]), "same_expiration_is_no_renewal")
expect(V3DirectProfileVerificationPolicy.outcome(finished(evidence("unchanged")), operation: "refreshApp") == .installedUnchanged, "unchanged_app_named")
expect(V3DirectProfileVerificationPolicy.outcome(finished(nil), operation: "refreshApp") == .unconfirmed, "app_without_evidence_unconfirmed")
expect(!V3DirectProfileVerificationPolicy.requiresDeviceCheck(finished(evidence("unknown", store: "unavailable")), operation: "refreshApp"), "unverified_app_adds_no_hold")
expect(V3DirectProfileVerificationPolicy.requiresDeviceCheck(directLost, operation: "refreshApp"), "app_installation_without_an_answer_needs_a_check")
expect(V3DirectProfileVerificationPolicy.blocksRetry(directLost, operation: "refreshApp"), "app_installation_without_an_answer_is_not_repeated")
expect(!V3DirectProfileVerificationPolicy.blocksRetry(["state": "cancelled", "backendSettled": true], operation: "refreshApp"), "app_refresh_that_never_started_may_run_again")
expect(!V3DirectProfileVerificationPolicy.blocksRetry(directBefore, operation: "refreshApp"), "app_refresh_before_dispatch_may_run_again")
expect(V3DirectProfileVerificationPolicy.confirms(finished(evidence()), operation: "refresh") && neverConfirmed(finished(evidence()), ["delete"]), "other_operations_keep_their_rule")
expect(V3DirectProfileVerificationPolicy.diagnostics(finished(evidence("unknown", certificate: "unknown"))) == "result_evidence=present acknowledged=yes profile_store=matched renewal=unknown certificate=unknown reason=none", "result_details_name_the_missing_part")
expect(V3DirectProfileVerificationPolicy.diagnostics(finished(["version": 1, "note": "account@example.com"])) == "result_evidence=missing", "result_details_repeat_no_free_text")

let ticket = V3RefreshUncertaintyTicket(runID: run, updatedAt: 1)
let orphanTicket = V3RefreshUncertaintyTicket(runID: run, updatedAt: nil)
let prior: [String: Any] = ["run_id":run,"state":"failed","updated_at":1.0]
switch V3RefreshUncertaintyAdmissionPolicy.decision(marker: nil, ticket: nil) {
case .proceed: expect(true, "no_marker_allows_manual_admission")
default: expect(false, "no_marker_allows_manual_admission")
}
switch V3RefreshUncertaintyAdmissionPolicy.decision(marker: run, ticket: ticket) {
case .acknowledge(let admitted): expect(admitted.runID == run, "exact_marker_requires_device_check")
default: expect(false, "exact_marker_requires_device_check")
}
switch V3RefreshUncertaintyAdmissionPolicy.decision(marker: run, ticket: orphanTicket) {
case .acknowledge(let admitted): expect(admitted.updatedAt == nil, "orphan_marker_allows_device_check")
default: expect(false, "orphan_marker_allows_device_check")
}
switch V3RefreshUncertaintyAdmissionPolicy.decision(marker: run, ticket: nil) {
case .blocked: expect(true, "orphan_marker_stays_fail_closed")
default: expect(false, "orphan_marker_stays_fail_closed")
}
expect(V3RefreshUncertaintyAdmissionPolicy.hasPendingMarker(run), "uncertainty_marker_blocks_new_runs")
expect(!V3RefreshUncertaintyAdmissionPolicy.hasPendingMarker(""), "empty_marker_does_not_block")
expect(V3RefreshUncertaintyAdmissionPolicy.retainsLedgerRecord(
    runID: run, activeRunID: nil, uncertainMutationRunID: run), "uncertain_run_record_is_retained")
expect(!V3RefreshUncertaintyAdmissionPolicy.retainsLedgerRecord(
    runID: other, activeRunID: nil, uncertainMutationRunID: run), "unrelated_run_record_remains_prunable")
func mayAcknowledge(ticket: V3RefreshUncertaintyTicket = ticket, marker: String? = run,
                    priorRecord: [String: Any]? = prior, active: String? = nil,
                    handoff: Bool = false, direct: Bool = false) -> Bool {
    V3RefreshUncertaintyAcknowledgmentPolicy.canAcknowledge(ticket: ticket, marker: marker, record: priorRecord, activeRunID: active, hostHandoffPending: handoff, directClaimPresent: direct)
}
expect(mayAcknowledge(), "exact_prior_usercheck_allowed")
expect(!mayAcknowledge(marker: UUID().uuidString), "wrongrun_usercheck_rejected")
expect(!mayAcknowledge(marker: nil), "double_ack_rejected")
expect(mayAcknowledge(ticket: orphanTicket, priorRecord: nil), "orphan_exact_usercheck_allowed")
expect(!mayAcknowledge(ticket: orphanTicket), "orphan_ticket_rejects_reappeared_record")
expect(!mayAcknowledge(priorRecord: nil), "exact_ticket_rejects_missing_record")
var newer = prior; newer["updated_at"] = 2.0
expect(!mayAcknowledge(priorRecord:newer), "stale_view_rejected")
expect(!mayAcknowledge(active:UUID().uuidString), "concurrent_run_rejected")
expect(!mayAcknowledge(handoff:true), "pending_host_rejected")
expect(!mayAcknowledge(direct:true), "direct_owner_rejected")
expect(!mayAcknowledge(ticket: orphanTicket, priorRecord: nil, active: UUID().uuidString), "orphan_concurrent_run_rejected")
expect(!V3RefreshUncertaintyAcknowledgmentPolicy.mayRunAutomatically(manualOnlyAfterAcknowledgment:true), "acknowledgment_never_automatic_retry")
print("REFRESH_TRUTH_RUNTIME_PASS")

// Preservation is a scoped claim, not a substitute for mutation/readback evidence.
var preserved = evidence()
preserved["preservation"] = "authorizationPreserved"
expect(V3RefreshProfileEvidence(preserved)?.wire["preservation"] as? String == "authorizationPreserved", "preservation_roundtrip")
expect(V3RefreshEvidencePolicy.outcome(manifest(preserved), runID: run) == .profileOnlyRenewed, "preservation_scoped_outcome")
expect(V3DirectProfileVerificationPolicy.outcome(["verification": preserved], operation: "refresh") == .profileOnlyRenewed, "preservation_direct_outcome")
expect(V3RefreshRenewalOutcome.profileOnlyRenewed.isVerified && V3RefreshRenewalOutcome.profileOnlyRenewed.message.contains("observed profile constraints were kept unchanged") && V3RefreshRenewalOutcome.profileOnlyRenewed.message.contains("future launch, or Keychain access"), "preservation_profile_store_verified")
expect(V3RefreshAllTerminalEvidencePolicy.verifiedSummary(summary("profileOnlyRenewed", renewed: 1), record: record("profileOnlyRenewed", state: "completed", renewed: 1), runID: run), "preservation_summary_scoped_success")
var preservationUnknown = preserved; preservationUnknown["preservation"] = "appLaunchVerified"
expect(V3RefreshProfileEvidence(preservationUnknown) == nil, "preservation_unknown_rejected")
var preservationWrongType = preserved; preservationWrongType["preservation"] = true
expect(V3RefreshProfileEvidence(preservationWrongType) == nil, "preservation_type_rejected")
var preservationUnchanged = evidence("unchanged"); preservationUnchanged["preservation"] = "authorizationPreserved"
expect(V3RefreshEvidencePolicy.outcome(manifest(preservationUnchanged), runID: run) == .installedUnchanged, "preservation_does_not_promote_unchanged")
var preservationUnconfirmed = evidence("unknown", store: "unavailable", ack: false); preservationUnconfirmed["preservation"] = "authorizationPreserved"
expect(V3RefreshEvidencePolicy.outcome(manifest(preservationUnconfirmed), runID: run) == .mutationUnconfirmed, "preservation_lost_ack_not_success")
expect(V3DirectProfileVerificationPolicy.blocksRetry(["verification": preservationUnconfirmed], operation: "refresh"), "preservation_lost_ack_blocks_retry")
var preservationBadCertificate = evidence(certificate: "invalid"); preservationBadCertificate["preservation"] = "authorizationPreserved"
expect(V3RefreshEvidencePolicy.outcome(manifest(preservationBadCertificate), runID: run) == .verificationFailed, "preservation_does_not_promote_bad_certificate")

let preservedSafe = sanitize(manifest(preserved))["liveContainerAutoRefreshVerification"] as! [String:Any]
expect(V3RefreshEvidencePolicy.outcome(preservedSafe, runID: run) == .profileOnlyRenewed, "preservation_sanitizer_keeps_scope")
var mixedPreserved = mixed
mixedPreserved["results"] = [["bundle_id": "example.main", "success": true, "verification": preserved], ["bundle_id": "example.other", "success": true, "verification": evidence()]]
expect(V3RefreshEvidencePolicy.outcome(mixedPreserved, runID: run) == .profileOnlyRenewed, "preservation_mixed_results_keep_scope")

var mixedHostPreserved = host
mixedHostPreserved["expected_ids"] = [V3HostProfileRenewalProof.originalHostID, "example.main"]
mixedHostPreserved["requested_ids"] = [V3HostProfileRenewalProof.originalHostID, "example.main"]
mixedHostPreserved["results"] = [["bundle_id": V3HostProfileRenewalProof.originalHostID, "success": true], ["bundle_id": "example.main", "success": true, "verification": preserved]]
expect(V3RefreshEvidencePolicy.outcome(mixedHostPreserved, runID: run) == .profileOnlyRenewed, "preservation_mixed_host_keeps_scope")

// Native post-dispatch failure retains its ACK without enabling another mutation.
func acknowledgedNativeFailure(_ store: String, step: CombinedFailure.SourceStep = .refreshApplication) -> [String: Any] {
    var value = manifest(evidence("unknown", store: store, certificate: "unknown"), success: false)
    var rows = value["results"] as! [[String: Any]]
    rows[0]["failure"] = CombinedFailure(operation: "refresh", stage: .command, code: .failed, id: run, sourceStep: step).wire
    value["results"] = rows
    return value
}
let nativeMismatch = acknowledgedNativeFailure("mismatch")
let nativeUnavailable = acknowledgedNativeFailure("unavailable")
expect(V3RefreshEvidencePolicy.failurePresentation(nativeMismatch, runID: run, stage: "command", code: "failed") == .verificationFailed, "native_ack_mismatch_failure_guidance")
expect(V3RefreshEvidencePolicy.failurePresentation(nativeUnavailable, runID: run, stage: "command", code: "failed") == .acknowledgedUnverified, "native_ack_unavailable_failure_guidance")
expect(!V3RefreshEvidencePolicy.canClearUncertainty(nativeMismatch, runID: run), "native_ack_mismatch_retains_hold")
expect(!V3RefreshEvidencePolicy.canClearUncertainty(nativeUnavailable, runID: run), "native_ack_unavailable_retains_hold")
expect(!V3RefreshEvidencePolicy.canClearUncertainty(manifest(evidence(), success: false), runID: run), "native_ack_persistence_failure_retains_hold")
expect(V3RefreshEvidencePolicy.canClearUncertainty(manifest(evidence("unchanged")), runID: run), "verified_unchanged_can_settle")
expect(V3RefreshEvidencePolicy.failurePresentation(nativeMismatch, runID: run, stage: "persistence", code: "failed") == nil, "native_mismatch_does_not_hide_persistence")
expect(V3RefreshEvidencePolicy.failurePresentation(acknowledgedNativeFailure("mismatch", step: .refreshReadiness), runID: run, stage: "command", code: "failed") == nil, "native_mismatch_wrong_source_not_promoted")
expect(V3RefreshEvidencePolicy.failurePresentation(nativeMismatch, runID: UUID().uuidString, stage: "command", code: "failed") == nil, "native_mismatch_stale_run_not_promoted")
