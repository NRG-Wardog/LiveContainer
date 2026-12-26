"""Expiration observation/reconciliation policy. Native Swift cases run when a
Swift toolchain is available; the source assertions always run."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SUPPORT = ROOT / "SideStoreSupport/SideStore.swift"
SWIFT = shutil.which("swiftc")


def block(source, anchor):
    start = source.index(anchor)
    position = source.index("{", start)
    depth = 1
    end = position + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


def expiration_policy():
    source = SUPPORT.read_text(encoding="utf-8")
    start = source.index("public enum V3ExpirationScope")
    last = block(source, "public enum V3ExpirationReconciliation")
    return source[start:source.index(last, start) + len(last)]


class ExpirationReconciliationTests(unittest.TestCase):
    @unittest.skipUnless(SWIFT, "Swift compiler unavailable; policy cases run on a Swift toolchain host")
    def test_policy_cases(self):
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            policy = work / "Policy.swift"
            policy.write_text("import Foundation\n" + expiration_policy())
            main = work / "main.swift"
            main.write_text((ROOT / "tests/fixtures/v3_expiration_reconciliation.swift").read_text())
            binary = work / "expiration"
            build = subprocess.run([SWIFT, str(policy), str(main), "-o", str(binary)],
                capture_output=True, text=True, timeout=180)
            self.assertEqual(build.returncode, 0, build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("EXPIRATION_RECONCILIATION_PASS", run.stdout)

    def test_policy_is_wired_into_presentation_and_cache_gate(self):
        shell = (ROOT / "LiveContainerSwiftUI/Views/V3UnifiedShell.swift").read_text()
        support = SUPPORT.read_text()
        # An expired app must read as expired, not as a relative future date.
        self.assertIn('Text("Expired")', shell)
        self.assertIn("V3ExpirationStatusText", shell)
        self.assertIn("app.expirationResolution(observedAt: status.updatedAt)", shell)
        # A terminal refresh row cannot promote an acknowledged operation.
        self.assertIn('row.outcome == "verified"', shell)
        # An unproven date says so, in the words of the language on the screen.
        self.assertIn('dated("Reported expiration %@ (not verified)", [date], language)', shell)
        self.assertIn('return (V3RefreshResultText.onlyReported(expires, language: language), .orange)', shell)
        # The manifest host proof is a cache update, gated by the policy.
        self.assertIn("V3ExpirationReconciliation.cacheUpdate(existing: previous", support)

    def test_policy_distinguishes_every_observation_kind(self):
        source = expiration_policy()
        for case in ("cachedMetadata", "installedProfileReadback", "verifiedPostRefresh", "certificateObservation"):
            self.assertIn("case " + case, source)
        self.assertIn("case host, mainApp, appExtension, certificate", source)
        # Acknowledgment alone is not a source of truth.
        self.assertNotIn("case acknowledged", source)
        self.assertNotIn("installAcknowledged", source)


if __name__ == '__main__':
    unittest.main(verbosity=2)
