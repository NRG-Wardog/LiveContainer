"""Strict profile-selection evidence contract. Native Swift cases run when a
Swift toolchain is available; the source assertions always run."""
from pathlib import Path
import os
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


def selection_policy():
    source = SUPPORT.read_text(encoding="utf-8")
    start = source.index("public enum V3ProfileSelectionInvariant")
    last = block(source, "public struct V3ProfileSelectionEvidence")
    return source[start:source.index(last, start) + len(last)]


def sidestore_root():
    """Exact owner checkout when provided; never a copy fallback."""
    roots = []
    if os.environ.get("MAINTAINED_SIDESTORE_TEST_SOURCE"):
        roots.append(Path(os.environ["MAINTAINED_SIDESTORE_TEST_SOURCE"]))
    roots += [ROOT.parent / "SideStore", ROOT.parent / "SideStore-integration",
              ROOT.parents[2] / "sources" / "SideStore"]
    for root in roots:
        if (root / "SideStore/Core/Operations/PipelineOperations/RefreshAppOperation.swift").is_file():
            return root
    return None


def sidestore_operation_source():
    root = sidestore_root()
    if root is None:
        return None
    return (root / "SideStore/Core/Operations/PipelineOperations/RefreshAppOperation.swift").read_text(
        encoding="utf-8", errors="replace")


class ProfileSelectionEvidenceTests(unittest.TestCase):
    @unittest.skipUnless(SWIFT, "Swift compiler unavailable; contract cases run on a Swift toolchain host")
    def test_contract_cases(self):
        with tempfile.TemporaryDirectory() as temp:
            work = Path(temp)
            policy = work / "Policy.swift"
            policy.write_text("import Foundation\n" + selection_policy())
            main = work / "main.swift"
            main.write_text((ROOT / "tests/fixtures/v3_profile_selection_evidence.swift").read_text())
            binary = work / "selection"
            build = subprocess.run([SWIFT, str(policy), str(main), "-o", str(binary)],
                capture_output=True, text=True, timeout=180)
            self.assertEqual(build.returncode, 0, build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("PROFILE_SELECTION_EVIDENCE_PASS", run.stdout)

    def test_every_named_invariant_has_one_identity(self):
        source = selection_policy()
        for invariant in ("duplicateTargetExtensionKey", "installedExtensionMismatch",
                          "missingTargetExtension", "duplicateExtensionProfile",
                          "profileInventoryMismatch"):
            self.assertIn("case " + invariant, source)
        for identity in ("duplicateTarget", "unexpectedInstalled", "missingTarget",
                         "duplicateProfile", "inventoryMismatch"):
            self.assertIn("return ." + identity, source)

    def test_unreachable_guards_are_documented(self):
        source = selection_policy()
        self.assertIn("self != .missingTargetExtension && self != .duplicateExtensionProfile", source)
        self.assertIn("cannot throw them", source)

    def test_host_accepts_and_presents_the_exact_wire_shape(self):
        source = SUPPORT.read_text(encoding="utf-8")
        self.assertIn("profileSelectionEvidencePattern", source)
        self.assertIn("validProfileSelectionEvidence", source)
        self.assertIn('case "profile_selection_evidence":', source)
        # The validated identity reaches the bounded target row and the UI.
        self.assertIn('row["selectionRejection"] = invariant.rawValue', source)
        self.assertIn('row["selectionIdentity"] = parsed.identity.rawValue', source)
        self.assertIn('row["selectionCounts"]', source)
        shell = (ROOT / "LiveContainerSwiftUI/Views/V3UnifiedShell.swift").read_text()
        self.assertIn("V3ProfileSelectionInvariant(rawValue: rejection)", shell)

    def test_shared_declarations_remain_byte_equal(self):
        root = sidestore_root()
        if root is None:
            self.skipTest("SideStore checkout unavailable; mirror equality runs with the pinned owner")
        peer = (root / "AltStore/AppDelegate.swift").read_text(encoding="utf-8", errors="replace")
        host = SUPPORT.read_text(encoding="utf-8")
        for anchor in ("public struct CombinedFailure:",
                       "public struct V3RefreshProfileEvidence {",
                       "public static func validatedSigningContext("):
            self.assertEqual(block(host, anchor), block(peer, anchor), anchor)
        for anchor in ("public static let selectionRejectionKinds: Set<String> = [",
                       "public static let profileSelectionEvidencePattern =",
                       "public static func validProfileSelectionEvidence(",
                       "public static let refreshSelectionPreconditions: Set<String> =",
                       "public static let preservationRefreshPreconditions: Set<String> ="):
            def statement(source, anchor=anchor):
                start = source.index(anchor)
                return source[start:source.index("\n", start)]
            self.assertEqual(statement(host), statement(peer), anchor)
        shell = (ROOT / "LiveContainerSwiftUI/Views/V3UnifiedShell.swift").read_text(encoding="utf-8")
        for anchor in ("struct V3RefreshAllTargetRow:", "private static func targetReason("):
            self.assertEqual(block(shell, anchor), block(peer, anchor), anchor)

    def test_source_identity_construction_inventory(self):
        source = sidestore_operation_source()
        if source is None:
            self.skipTest("SideStore checkout unavailable; exact source inventory runs with the pinned owner")
        normalized = " ".join(source.split())
        # Expected/actual inputs at each of the five rejection sites.
        for expression in (
            'throw selectionFailure(.unexpectedProfileKeys, rejection: "duplicateTargetExtensionKey", evidence: selectionEvidence(targetAppBundle.appExtensions.count, targetSignedIDs.count, "duplicateTarget"))',
            'throw selectionFailure(.unexpectedProfileKeys, rejection: "installedExtensionMismatch", evidence: selectionEvidence(targetSignedIDs.count, app.appExtensions.count, "unexpectedInstalled"))',
            'throw selectionFailure(.unexpectedProfileKeys, rejection: "missingTargetExtension", evidence: selectionEvidence(targetExtensionKeys.count, targetSignedIDs.count, "missingTarget"))',
            'throw selectionFailure(.unexpectedProfileKeys, rejection: "duplicateExtensionProfile", evidence: selectionEvidence(targetExtensionKeys.count, allowedKeys.count, "duplicateProfile"))',
            'guard Set(profiles.keys) == allowedKeys else { throw selectionFailure(.unexpectedProfileKeys, rejection: "profileInventoryMismatch", evidence: selectionEvidence(allowedKeys.count, profiles.count, "inventoryMismatch")) }',
        ):
            self.assertIn(expression, normalized)
        # The target key is the logical target identity plus the extension
        # suffix; the signed identity is the installed resigned parent plus the
        # same suffix. They are deliberately different namespaces.
        self.assertIn('let key = context.targetBundleIdentifier + suffix', normalized)
        self.assertIn('let signedID = app.resignedBundleIdentifier + suffix', normalized)
        self.assertIn('guard targetSignedIDs.updateValue(signedID, forKey: key) == nil', normalized)
        self.assertIn('let key = try extensionProfileKey(ext, main: app)', normalized)
        self.assertIn('guard let signedID = targetSignedIDs[key], ext.resignedBundleIdentifier == signedID, installedExtensions.updateValue(ext, forKey: key) == nil', normalized)
        # Exact-equality authority checks are not weakened.
        self.assertIn('guard Set(profiles.keys) == allowedKeys', normalized)
        self.assertIn('guard suppliedUUIDs == selectedUUIDs', normalized)


if __name__ == '__main__':
    unittest.main(verbosity=2)
