"""Host-side VPN activation evidence and provider-configuration setup copy.

Source-contract checks always run. The pure evidence policy is compiled and
executed only when a Swift compiler is available; a missing toolchain is a skip,
never a pass. No VPN, NetworkExtension provider, device or transport is
exercised here.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP_DELEGATE = ROOT / "LiveContainerSwiftUI/App/AppDelegate.swift"
SHELL = ROOT / "LiveContainerSwiftUI/Views/V3UnifiedShell.swift"
SUPPORT = ROOT / "SideStoreSupport/SideStore.swift"
BEGIN = "// V3_VPN_ACTIVATION_EVIDENCE_BEGIN"
END = "// V3_VPN_ACTIVATION_EVIDENCE_END"

EVIDENCE_HARNESS = r'''
enum LiveContainerAutoRefreshScheduler {
    static let defaults = UserDefaults.standard
    static let runLedgerKey = "fixture.runLedger"
    static let activeRunKey = "fixture.activeRun"
}
extension LiveContainerNetworkPreflight {
    static func fixtureRecord(_ fields: [String: String], runID: String) {
        recordActivation(fields, runID: runID)
    }
    static func fixtureRecordActive(_ fields: [String: String]) {
        recordActiveActivation(fields)
    }
}

@main
struct VPNEvidenceHarness {
    @MainActor static func main() {
        var merged = LiveContainerNetworkPreflight.LiveContainerVPNActivationEvidence.merged(nil, [
            "schema": "LiveContainerVPNActivationEvidenceV1",
            "activation_method": "url_scheme",
            "final_admission": "resume_original_request",
            "unknown_key": "dropped",
            "app_returned": "returned\nSECRET localdevvpn://callback?scheme=secret 10.7.0.1",
        ])
        // Only declared keys enter the record, and every value is ASCII-bounded.
        precondition(merged["unknown_key"] == nil)
        precondition(merged["activation_method"] == "url_scheme")
        precondition(merged["app_returned"] != nil)
        precondition(merged["app_returned"]!.count <= 64)
        precondition(!merged["app_returned"]!.contains("\n"))
        // A later stage updates its own field without erasing earlier ones.
        merged = LiveContainerNetworkPreflight.LiveContainerVPNActivationEvidence.merged(merged,
            ["final_admission": "stop_before_mutation"])
        precondition(merged["activation_method"] == "url_scheme")
        precondition(merged["final_admission"] == "stop_before_mutation")
        // A summary exists only for a complete schema and uses fixed key order.
        precondition(LiveContainerNetworkPreflight.LiveContainerVPNActivationEvidence.summary(nil) == nil)
        precondition(LiveContainerNetworkPreflight.LiveContainerVPNActivationEvidence.summary(
            ["final_admission": "cancelled"]) == nil)
        let summary = LiveContainerNetworkPreflight.LiveContainerVPNActivationEvidence.summary(merged)!
        precondition(summary.hasPrefix("activation_requested="))
        precondition(summary.contains("final_admission=stop_before_mutation"))
        precondition(!summary.contains("unknown_key"))

        // The real merge writes into the exact active run record, never a
        // terminal one, and keeps a bounded summary beside the fields.
        let defaults = LiveContainerAutoRefreshScheduler.defaults
        let runID = UUID().uuidString
        defaults.removeObject(forKey: LiveContainerAutoRefreshScheduler.runLedgerKey)
        defaults.set([runID: ["run_id": runID, "state": "running"]],
                     forKey: LiveContainerAutoRefreshScheduler.runLedgerKey)
        defaults.set(runID, forKey: LiveContainerAutoRefreshScheduler.activeRunKey)
        LiveContainerNetworkPreflight.fixtureRecord(
            ["activation_requested": "yes", "activation_method": "url_scheme"], runID: runID)
        LiveContainerNetworkPreflight.fixtureRecordActive(["app_returned": "returned"])
        var record = defaults.dictionary(forKey: LiveContainerAutoRefreshScheduler.runLedgerKey)?[runID] as? [String: Any]
        var evidence = record?["vpn_activation"] as? [String: Any]
        precondition(evidence?["activation_method"] as? String == "url_scheme")
        precondition(evidence?["app_returned"] as? String == "returned")
        precondition((record?["vpn_activation_summary"] as? String)?.contains("app_returned=returned") == true)
        defaults.set([runID: ["run_id": runID, "state": "failed",
                              "vpn_activation": ["app_returned": "timed_out"]]],
                     forKey: LiveContainerAutoRefreshScheduler.runLedgerKey)
        LiveContainerNetworkPreflight.fixtureRecord(["app_returned": "returned"], runID: runID)
        record = defaults.dictionary(forKey: LiveContainerAutoRefreshScheduler.runLedgerKey)?[runID] as? [String: Any]
        evidence = record?["vpn_activation"] as? [String: Any]
        precondition(evidence?["app_returned"] as? String == "timed_out", "terminal record was reopened")
        print("VPN_ACTIVATION_EVIDENCE_PASS")
    }
}
'''


class VPNActivationEvidenceTests(unittest.TestCase):
    def source(self):
        return APP_DELEGATE.read_text(encoding="utf-8")

    def policy(self):
        source = self.source()
        self.assertEqual(source.count(BEGIN), 1, "evidence block must be unique")
        self.assertEqual(source.count(END), 1, "evidence block must be unique")
        return source.split(BEGIN, 1)[1].split(END, 1)[0]

    def test_evidence_policy_executes(self):
        compiler = shutil.which("swiftc")
        if not compiler:
            self.skipTest("swiftc unavailable; execution runs on a Swift toolchain host")
        body = ("import Foundation\n@MainActor\nenum LiveContainerNetworkPreflight {\n"
                "    private static var defaults: UserDefaults { LiveContainerAutoRefreshScheduler.defaults }\n"
                + self.policy() + "\n}\n" + EVIDENCE_HARNESS)
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "evidence.swift"
            binary = Path(directory) / "evidence"
            source.write_text(body, encoding="utf-8")
            compiled = subprocess.run(
                [compiler, "-swift-version", "5", "-parse-as-library", str(source), "-o", str(binary)],
                text=True, capture_output=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)
            result = subprocess.run([str(binary)], text=True, capture_output=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("VPN_ACTIVATION_EVIDENCE_PASS", result.stdout)

    def test_activation_flow_records_each_bounded_outcome(self):
        source = self.source()
        preflight = source[source.index("enum LiveContainerNetworkPreflight {"):]
        for field in ("activation_requested", "activation_method", "app_returned",
                      "tunnel_observed", "settle_outcome", "transport_ready",
                      "final_admission"):
            self.assertIn('"' + field + '"', preflight, field)
        for value in ("url_scheme", "on_demand", "returned", "open_failed", "timed_out",
                      "cancelled", "resume_original_request", "stop_before_mutation",
                      "deferred_to_owned_probe", "owned_pipeline_pending"):
            self.assertIn(value, preflight, value)
        # The supported provider request stays the official enable URL with the
        # host callback scheme, and the return wait stays bounded.
        self.assertIn('URLComponents(string: "localdevvpn://enable")', preflight)
        self.assertIn('URLQueryItem(name: "scheme", value: scheme)', preflight)
        self.assertIn(".now() + 30", preflight)
        self.assertIn("withTaskCancellationHandler", preflight)
        # Evidence itself never stores the callback scheme value or provider copy.
        evidence = self.policy()
        self.assertNotIn("lcAppUrlScheme", evidence)
        self.assertNotIn("provider_message", evidence)
        self.assertIn("prefix(64)", evidence)

    def test_activation_evidence_reaches_diagnostics(self):
        shell = SHELL.read_text(encoding="utf-8")
        support = SUPPORT.read_text(encoding="utf-8")
        self.assertIn('lines.append("VPN activation: "', shell)
        self.assertIn('record["vpn_activation_summary"]', shell)
        for copy in (shell, support):
            self.assertIn('activationScalar("activation_method")', copy)
            self.assertIn('activationScalar("app_returned")', copy)
            self.assertIn('activationScalar("final_admission")', copy)

    def test_setup_assistant_documents_provider_owned_configuration(self):
        shell = SHELL.read_text(encoding="utf-8")
        self.assertIn("Auto Connect is off by default in LocalDevVPN", shell)
        self.assertIn("On Demand", shell)
        self.assertIn("openLocalVPN(enable: false)", shell)
        self.assertIn("LiveContainer cannot read or change these provider-owned settings", shell)
        self.assertIn('URL(string: "localdevvpn://")', shell)


if __name__ == "__main__":
    unittest.main()
