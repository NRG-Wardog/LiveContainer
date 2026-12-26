from pathlib import Path
import json
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SUPPORT = ROOT / 'SideStoreSupport/SideStore.swift'
SHELL = ROOT / 'LiveContainerSwiftUI/Views/V3UnifiedShell.swift'
APP = ROOT / 'LiveContainerSwiftUI/App/AppDelegate.swift'
HISTORY = ROOT / 'LiveContainerSwiftUI/Views/Settings/LCEmbeddedSideStoreRefreshView.swift'

def block(text, marker):
    start = text.index(marker)
    opening = text.index('{', start)
    depth = 1
    for end in range(opening + 1, len(text)):
        if text[end] == '{': depth += 1
        elif text[end] == '}': depth -= 1
        if depth == 0: return text[start:end+1]
    raise AssertionError(marker)

def validate_retry_admission(shell):
    """Inspect only the retry property; all three exclusions must fail closed first."""
    retry = block(shell, 'private var retryAllowed: Bool')
    match = re.match(r'private var retryAllowed: Bool\s*\{\s*guard ([^{}]*?) else\s*\{\s*return false\s*\}', retry, re.S)
    if match is None:
        raise AssertionError('Retry admission must start with a fail-closed guard')
    conditions = [value.strip() for value in match.group(1).split(',')]
    expected = {'request.operation != "legacyReplacement"', '!retryBlocked', '!profileMutationObserved'}
    if len(conditions) != len(expected) or set(conditions) != expected:
        raise AssertionError('Retry admission must retain replacement, uncertainty and mutation exclusions')
    readback = retry.index('if let reconciliationReadback')
    if 'guard request.recoverySessionID == nil else { return false }' not in retry[:readback]:
        raise AssertionError('Reconciliation retry admission must require a screen that knows its target')
    if 'guard !reconciling else { return false }' not in retry[:readback]:
        raise AssertionError('Reconciliation retry admission must require no active reconciliation')
    override = block(retry, 'if let reconciliationReadback')
    for condition in ['readbackSessionID == reconciliationSessionID',
                      'reconciliationReadbackGeneration == reconciliationGeneration',
                      'state == "failed"', '!isTransitioning',
                      'V3OperationReconciliationPolicy.mayStartNewAttempt(reconciliationReadback)']:
        if condition not in override:
            raise AssertionError('Reconciliation retry admission must require ' + condition)
    return retry

class RefreshTruthTests(unittest.TestCase):
    def test_uncertain_refresh_lock_is_preserved_and_admitted_once(self):
        source, shell, app, _ = (p.read_text() for p in [SUPPORT, SHELL, APP, HISTORY])
        admission = block(source, 'public enum V3RefreshUncertaintyAdmissionPolicy')
        self.assertIn('guard let marker, !marker.isEmpty else { return .proceed }', admission)
        self.assertIn('guard let ticket, ticket.runID == marker else { return .blocked }', admission)
        self.assertIn('runID == uncertainMutationRunID', admission)
        save_record = block(app, 'private static func saveRunRecord(')
        self.assertIn('uncertainID = defaults.string(forKey: uncertainMutationKey)', save_record)
        self.assertIn('retainsLedgerRecord(', save_record)
        execute = block(app, 'private static func execute(')
        self.assertLess(execute.index('hasPendingMarker('), execute.index('guard let runID = beginRun('))
        self.assertNotIn('markFailed(runID: runID.uuidString, source: source, health: "REFRESH_UNCONFIRMED"', execute)
        ticket = block(app, 'static func uncertaintyTicket()')
        self.assertIn('let record = runLedger()[runID]', ticket)
        self.assertIn('updatedAt = nil', ticket)
        setup = block(shell, 'private func startTestRefresh()')
        self.assertIn('uncertaintyAdmission()', setup)
        self.assertIn('setup.runTestRefresh(status: status)', setup)
        self.assertIn('case .blocked:', setup)

    def test_production_gates_and_projections(self):
        source, shell, app, history = (p.read_text() for p in [SUPPORT, SHELL, APP, HISTORY])
        self.assertIn('V3RefreshProfileEvidence(entry["verification"])', source)
        failure = block(source, 'public static func failurePresentation(')
        for gate in ['failure.sourceStep == .refreshApplication', 'failure.stage == .command', 'evidence.installAcknowledged', '["mismatch", "unavailable"].contains(evidence.profileStore)']:
            self.assertIn(gate, failure)
        clearing = block(source, 'public static func canClearUncertainty(')
        self.assertIn('entry["success"] as? Bool == true && evidence.installAcknowledged', clearing)
        self.assertIn('evidence.profileStore == "matched" && evidence.certificate == "valid"', clearing)
        self.assertIn('item["verification"] = evidence.wire', source)
        self.assertIn('V3RefreshEvidencePolicy.outcome(manifest, runID: runID).isVerified', app)
        self.assertIn('let requiresExplicitRetry = mutationUnclear || terminalEvidence != nil ||', app)
        retry = validate_retry_admission(shell)
        for condition in ['request.operation != "legacyReplacement"', '!retryBlocked', '!profileMutationObserved']:
            with self.subTest(missing_retry_exclusion=condition):
                changed = retry.replace(condition, 'true', 1)
                with self.assertRaisesRegex(AssertionError, 'Retry admission must retain'):
                    validate_retry_admission(changed)
        with self.assertRaisesRegex(AssertionError, 'fail-closed guard'):
            validate_retry_admission(retry.replace('else { return false }', 'else { return true }', 1))
        for condition in ['request.recoverySessionID == nil', '!reconciling',
                          'readbackSessionID == reconciliationSessionID',
                          'reconciliationReadbackGeneration == reconciliationGeneration',
                          'V3OperationReconciliationPolicy.mayStartNewAttempt(reconciliationReadback)']:
            with self.subTest(missing_reconciliation_condition=condition):
                changed = retry.replace(condition, 'true', 1)
                with self.assertRaisesRegex(AssertionError, 'Reconciliation retry admission must require'):
                    validate_retry_admission(changed)
        self.assertIn('outcomeUnknown: V3OperationReplyFieldPolicy.outcomeUnknown(reply["outcomeUnknown"]) || profileMutationObserved', shell)
        self.assertIn('if let outcome = directRenewalOutcome, !outcome.isVerified', shell)
        hooks = (ROOT/'SideStoreSupport/SideStoreHooks.m').read_text()
        self.assertIn('return @"com.kdt.livecontainer";', hooks)
        self.assertIn('public static let originalHostID = "com.kdt.livecontainer"', source)
        self.assertIn('V3RefreshNotificationLocalization.translate = { V3Localization.string($0) }', app)
        callback=block(source,'    func add(_ request: UNNotificationRequest)')
        self.assertLess(callback.index('launchIDForCallbacks == self.identity'),callback.index('V3RefreshNotificationLocalization.localized(request)'))
        acknowledgement=block(app,'    static func acknowledgeUncertaintyAfterUserDeviceCheck(')
        self.assertLess(acknowledgement.index('defaults.set(true, forKey: manualOnlyAfterUncertaintyKey)'),acknowledgement.index('defaults.removeObject(forKey: uncertainMutationKey)'))
        for forbidden in ['performRefresh(', 'beginRun(', 'lastSuccessfulKey', 'satisfiedDeadlineKey', 'saveRunRecord(']: self.assertNotIn(forbidden,acknowledgement)
        self.assertNotIn('Previous mutation completion was uncertain. This user-requested attempt',app)
        self.assertIn('if defaults.string(forKey: "liveContainerAutoRefreshUncertainMutationRunID") != nil',shell)
        self.assertIn('summary["renewal_outcome"] = outcome.rawValue', app)
        self.assertIn('summary["acknowledged_count"]', app)
        self.assertIn('notify(title: evidenceOutcome?.title ?? "Refresh failed"', app)
        self.assertIn('result: evidenceOutcome?.rawValue ?? result', app)
        # Recovery actions are gated by the decoded failure's own disposition,
        # not by suppressing the whole failure when an unverified outcome exists.
        self.assertIn('guard let wire = value["failure"] as? [String: Any]', shell)
        self.assertIn('[.allowed, .unknown].contains(terminalFailure.retryDisposition)', shell)
        refresh_retry = block(block(shell, 'struct V3RefreshAllButton: View'), 'private func mayRetry(')
        self.assertIn('(terminalFailure.retryDisposition == .prerequisite && connectionProblem?.canTryAgain == true)', refresh_retry)
        self.assertIn('verification = V3SetupStepState(state: "failed", detail: outcome.message)', shell)
        for text in [shell, source]:
            self.assertIn('"renewal_outcome=\\(V3RefreshEvidencePolicy.recordedOutcome', text)
        for key in ['installedUnchanged','acknowledgedUnverified','verificationFailed','unconfirmed']:
            self.assertIn('"'+key+'":', history)
        for marker in ['enum V3RefreshAllTerminalEvidencePolicy', 'enum V3HomeRefreshVerificationPolicy', 'struct V3RefreshAllAttemptState']:
            self.assertEqual(block(source,marker), block(shell,marker), marker)

    def test_preservation_is_scoped_and_not_replacement(self):
        source, shell, app, history = (p.read_text() for p in [SUPPORT, SHELL, APP, HISTORY])
        self.assertNotIn('V3LegacyReplacementAction(app: app)', shell)
        self.assertIn('case .profileOnlyRenewed:', source)
        self.assertIn('This does not verify which profiles the app or its extensions use, future launch, or Keychain access.', source)
        self.assertIn('renewalOutcome == .renewed ? "verified" : renewalOutcome.rawValue', app)
        self.assertIn('"profileOnlyRenewed": "Profile-only renewal verified"', history)
        evidence = block(source, 'public struct V3RefreshProfileEvidence')
        self.assertIn('guard preservation == "authorizationPreserved" else { return nil }', evidence)
        self.assertIn('value["preservation"] = preservation', evidence)
        selection = block(source, "private var refreshSelectionPrecondition:")
        self.assertIn("stage == .signing && sourceStep == .provisioningProfileFetch && Self.preservationRefreshPreconditions.contains(token)", selection)
        self.assertIn("stage == .command && sourceStep == .refreshApplication", selection)

    def test_localization_coverage(self):
        catalog=json.loads((ROOT/'Resources/Localizable.xcstrings').read_text())['strings']
        keys=json.loads((Path(__file__).parent/'localization_keys.json').read_text())
        for key in keys:
            self.assertEqual(set(catalog[key]['localizations']),{'en','he','ru','zh-Hans','zh-Hant'})
            for locale, unit in catalog[key]['localizations'].items():
                def visit(value):
                    if 'stringUnit' in value:
                        self.assertEqual(value['stringUnit']['state'],'translated')
                        self.assertTrue(value['stringUnit']['value'])
                        self.assertEqual(value['stringUnit']['value'].count('%lld'),key.count('%lld'))
                    for child in value.values():
                        if isinstance(child,dict): visit(child)
                visit(unit)
        self.assertEqual(len(keys),len(set(keys)))

    @unittest.skipUnless(shutil.which('swiftc'), 'Native Swift execution required on macOS CI')
    def test_reconciliation_retry_admission_executes(self):
        source, shell = SUPPORT.read_text(), SHELL.read_text()
        program = 'import Foundation\n' + '\n'.join([
            block(source, 'enum V3OperationReconciliationReadback'),
            block(source, 'enum V3OperationReconciliationPolicy'),
            block(source, 'enum V3RetryDisposition'),
        ]) + '''
struct RetryRequest { let operation: String; var recoverySessionID: String? = nil }
struct RetryProblem { var canTryAgain = true }
struct RetryAttempt { var sessionID: String? }
struct RetryFailureContext { var retryDisposition: V3RetryDisposition }
struct RetrySheet {
    var request = RetryRequest(operation: "refresh")
    var retryBlocked = false
    var profileMutationObserved = false
    var state = "failed"
    var isTransitioning = false
    var reconciling = false
    var reconciliationReadback: V3OperationReconciliationReadback?
    var reconciliationReadbackSessionID: String?
    var reconciliationReadbackGeneration: UInt64 = 0
    var reconciliationGeneration: UInt64 = 0
    var uncertainSessionID: String?
    var attempt = RetryAttempt(sessionID: "SESSION-A")
    var sourceOffer: [String: String]?
    var failureContext = RetryFailureContext(retryDisposition: .allowed)
    var connectionProblem: RetryProblem?
''' + '\n'.join([
            block(shell, 'private var reconciliationSessionID: String?'),
            block(shell, 'private var retryAllowed: Bool'),
        ]) + r'''
}
extension RetrySheet {
    var admitted: Bool { retryAllowed }
}
var failures = 0
func checkAdmission(_ name: String, _ expected: Bool, _ configure: (inout RetrySheet) -> Void) {
    var sheet = RetrySheet()
    configure(&sheet)
    let actual = sheet.admitted
    if actual == expected { print("PASS \(name)") } else {
        print("FAIL \(name) expected=\(expected) actual=\(actual)")
        failures += 1
    }
}
checkAdmission("blocked_while_uncertain", false) {
    $0.reconciliationReadback = .uncertain
    $0.reconciliationReadbackSessionID = "SESSION-A"
}
checkAdmission("allowed_after_settled_failure", true) {
    $0.reconciliationReadback = .settledFailure
    $0.reconciliationReadbackSessionID = "SESSION-A"
}
checkAdmission("blocked_after_completed", false) {
    $0.reconciliationReadback = .completed
    $0.reconciliationReadbackSessionID = "SESSION-A"
}
checkAdmission("blocked_after_unavailable", false) {
    $0.reconciliationReadback = .unavailable
    $0.reconciliationReadbackSessionID = "SESSION-A"
}
checkAdmission("blocked_for_legacy_replacement", false) {
    $0.request = RetryRequest(operation: "legacyReplacement")
    $0.reconciliationReadback = .settledFailure
    $0.reconciliationReadbackSessionID = "SESSION-A"
}
checkAdmission("blocked_after_profile_mutation", false) {
    $0.profileMutationObserved = true
    $0.reconciliationReadback = .settledFailure
    $0.reconciliationReadbackSessionID = "SESSION-A"
}
checkAdmission("blocked_while_retry_blocked", false) {
    $0.retryBlocked = true
    $0.reconciliationReadback = .settledFailure
    $0.reconciliationReadbackSessionID = "SESSION-A"
}
checkAdmission("blocked_while_reconciling", false) {
    $0.reconciling = true
    $0.reconciliationReadback = .settledFailure
    $0.reconciliationReadbackSessionID = "SESSION-A"
}
checkAdmission("blocked_for_stale_readback", false) {
    $0.reconciliationGeneration = 1
    $0.reconciliationReadback = .settledFailure
    $0.reconciliationReadbackSessionID = "SESSION-A"
}
checkAdmission("blocked_for_other_session_readback", false) {
    $0.reconciliationReadback = .settledFailure
    $0.reconciliationReadbackSessionID = "SESSION-B"
}
// A connection problem on the screen opens a prerequisite, and nothing else.
for (name, disposition, explained, expected) in [
    ("prerequisite_without_its_steps", V3RetryDisposition.prerequisite, false, false),
    ("prerequisite_with_its_steps", .prerequisite, true, true),
    ("blocked_with_steps", .blocked, true, false), ("allowed_without_steps", .allowed, false, true),
    ("unknown_without_steps", .unknown, false, true)] {
    checkAdmission(name, expected) {
        $0.failureContext.retryDisposition = disposition
        $0.connectionProblem = explained ? RetryProblem() : nil
    }
}
checkAdmission("steps_that_lead_to_another_page", false) {
    $0.failureContext.retryDisposition = .prerequisite
    $0.connectionProblem = RetryProblem(canTryAgain: false)
}
// A screen reconnected to an earlier operation has lost its target, so it never starts another one.
for (name, configure) in [
    ("reconnected_after_a_failure", { (sheet: inout RetrySheet) in sheet.failureContext.retryDisposition = .allowed }),
    ("reconnected_after_a_cancellation", { sheet in sheet.state = "cancelled" }),
    ("reconnected_after_a_settled_readback", { sheet in
        sheet.reconciliationReadback = .settledFailure
        sheet.reconciliationReadbackSessionID = "SESSION-A"
    })] {
    checkAdmission(name + "_control", true, configure)
    checkAdmission(name, false) {
        configure(&$0)
        $0.request.recoverySessionID = "SESSION-A"
    }
}
for (name, exclude) in [
    ("steps_do_not_open_a_blocked_retry", { (sheet: inout RetrySheet) in sheet.retryBlocked = true }),
    ("steps_do_not_open_after_profile_mutation", { sheet in sheet.profileMutationObserved = true }),
    ("steps_do_not_open_a_legacy_replacement", { sheet in sheet.request = RetryRequest(operation: "legacyReplacement") }),
    ("steps_do_not_open_during_a_transition", { sheet in sheet.isTransitioning = true })] {
    checkAdmission(name, false) {
        $0.failureContext.retryDisposition = .prerequisite
        $0.connectionProblem = RetryProblem()
        exclude(&$0)
    }
}
if failures == 0 { print("RETRY_ADMISSION_RUNTIME_PASS") }
'''
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve(); swift = root/'main.swift'; binary = root/'retry-admission'
            swift.write_text(program)
            compiled = subprocess.run(['swiftc', str(swift), '-o', str(binary)],
                                      capture_output=True, text=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stdout + '\n' + compiled.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + '\n' + result.stderr)
            self.assertIn('RETRY_ADMISSION_RUNTIME_PASS', result.stdout)
            print(result.stdout)

    @unittest.skipUnless(shutil.which('swiftc'), 'Native Swift execution required on macOS CI')
    def test_actual_source_runtime(self):
        source, shell = SUPPORT.read_text(), SHELL.read_text()
        # Actual shared wire model: failed-row guidance must not use a decoder stub.
        start = source.index('public struct CombinedRefreshTargetPlan:')
        last = block(source, 'public enum V3DiagnosticPresentation {')
        model = source[start:source.index(last, start)+len(last)]
        snippets = [block(source, 'public struct V3AuthServiceSnapshot:'), model]
        snippets += [block(shell,marker) for marker in ['enum V3RefreshAllPhase','struct V3RefreshAllTargetRow','struct V3RefreshAllOutcomeCounts','enum V3RefreshAllTerminalEvidencePolicy','enum V3HomeRefreshVerificationPolicy','struct V3RefreshAllAttemptState']]
        program = 'import Foundation\nimport CoreFoundation\n' + '\n'.join(snippets) + '\n' + (Path(__file__).parent/'runtime_cases.swift').read_text()
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp).resolve(); swift=root/'main.swift'; binary=root/'cases'
            swift.write_text(program)
            compiled=subprocess.run(['swiftc',str(swift),'-o',str(binary)],capture_output=True,text=True,timeout=120)
            self.assertEqual(compiled.returncode,0,compiled.stdout+'\n'+compiled.stderr)
            result=subprocess.run([str(binary)],capture_output=True,text=True,timeout=30)
            self.assertEqual(result.returncode,0,result.stdout+'\n'+result.stderr)
            self.assertIn('REFRESH_TRUTH_RUNTIME_PASS',result.stdout)
            # An enum control can call expect in both switch arms, with the same
            # case name; only the selected arm is emitted. Check ordered case IDs
            # instead of counting only unindented calls or trusting the total.
            case_source = (Path(__file__).parent / 'runtime_cases.swift').read_text()
            names = re.findall(r',\s*"([a-z][a-z0-9_]+)"\)\s*$', case_source, re.M)
            expected = list(dict.fromkeys(names))
            actual = re.findall(r'^PASS ([a-z][a-z0-9_]+)$', result.stdout, re.M)
            self.assertEqual(actual, expected, result.stdout)
            print(result.stdout)

    @unittest.skipUnless(shutil.which('swiftc'), 'Native UserNotifications execution required on macOS CI')
    def test_actual_notification_forwarding(self):
        helper=block(SUPPORT.read_text(),'public enum V3RefreshNotificationLocalization')
        program='import Foundation\nimport UserNotifications\n@MainActor\n'+helper+'\n'+(Path(__file__).parent/'notification_cases.swift').read_text()
        catalog=json.loads((ROOT/'Resources/Localizable.xcstrings').read_text())['strings']
        keys=['Refresh Results','The operation completed. Open the app to review verification and expiration.']
        translations={lang:{key:catalog[key]['localizations'][lang]['stringUnit']['value'] for key in keys} for lang in ['en','he','ru','zh-Hans','zh-Hant']}
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp).resolve(); swift=root/'fixture.swift'; binary=root/'notification'; fixture=root/'catalog.json'
            swift.write_text(program); fixture.write_text(json.dumps(translations,ensure_ascii=False))
            compiled=subprocess.run(['swiftc','-parse-as-library',str(swift),'-o',str(binary)],capture_output=True,text=True,timeout=120)
            self.assertEqual(compiled.returncode,0,compiled.stdout+'\n'+compiled.stderr)
            result=subprocess.run([str(binary),str(fixture)],capture_output=True,text=True,timeout=30)
            self.assertEqual(result.returncode,0,result.stdout+'\n'+result.stderr)
            self.assertEqual(result.stdout.count('PASS '),7,result.stdout)
            self.assertIn('REFRESH_NOTIFICATION_RUNTIME_PASS',result.stdout)
            print(result.stdout)


    @unittest.skipUnless(shutil.which('swiftc'), 'Native two-module compilation required on macOS CI')
    def test_ticket_cross_module_visibility(self):
        source = SUPPORT.read_text()
        ticket = block(source, 'public struct V3RefreshUncertaintyTicket')
        policy = block(source, 'public enum V3RefreshUncertaintyAcknowledgmentPolicy')
        initializer = block(ticket, '    public init(runID: String, updatedAt: Double?)')
        app = APP.read_text()
        self.assertIn('let ticket = V3RefreshUncertaintyTicket(runID: runID, updatedAt: updatedAt)', app)
        self.assertIn('updatedAt = updated.doubleValue', app)
        program = (Path(__file__).parent/'ticket_module_cases.swift').read_text()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            for current in [False, True]:
                folder=root/('current' if current else 'before'); folder.mkdir()
                module=folder/'SideStoreSupport.swift'; client=folder/'main.swift'; obj=folder/'SideStoreSupport.o'; binary=folder/'cases'
                declaration=ticket if current else ticket.replace(initializer,'')
                module.write_text('import Foundation\nimport CoreFoundation\n'+declaration+'\n'+policy)
                client.write_text(program)
                command=['swiftc','-parse-as-library','-emit-object','-emit-module','-module-name','SideStoreSupport',str(module),'-emit-module-path',str(folder/'SideStoreSupport.swiftmodule'),'-o',str(obj)]
                compiled=subprocess.run(command,capture_output=True,text=True,timeout=120)
                self.assertEqual(compiled.returncode,0,compiled.stdout+'\n'+compiled.stderr)
                linked=subprocess.run(['swiftc','-I',str(folder),str(client),str(obj),'-o',str(binary)],capture_output=True,text=True,timeout=120)
                if not current:
                    self.assertNotEqual(linked.returncode,0,'Old internal memberwise initializer unexpectedly exported')
                    self.assertIn('inaccessible',linked.stderr)
                    continue
                self.assertEqual(linked.returncode,0,linked.stdout+'\n'+linked.stderr)
                result=subprocess.run([str(binary)],capture_output=True,text=True,timeout=30)
                self.assertEqual(result.returncode,0,result.stdout+'\n'+result.stderr)
                self.assertIn('TICKET_CROSS_MODULE_PASS',result.stdout)
                print(result.stdout)

if __name__ == '__main__': unittest.main()
