from pathlib import Path
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[2]
HOST=ROOT/'SideStoreSupport/SideStore.swift'
UI=ROOT/'LiveContainerSwiftUI/Views/V3UnifiedShell.swift'
APP=ROOT/'LiveContainerSwiftUI/App/AppDelegate.swift'
spec=importlib.util.spec_from_file_location('wire_extract',ROOT/'.ci/comprehensive-diagnostics/generate_wire_fixture.py')
g=importlib.util.module_from_spec(spec);spec.loader.exec_module(g)
class ObservationTests(unittest.TestCase):
    def test_source_bindings(self):
        host,ui,app=HOST.read_text(),UI.read_text(),APP.read_text()
        sanitizer=g.block(host,'public enum CombinedVerification {')
        self.assertIn('V3RefreshTransportObservation.validated(manifest["transport_observation"])',sanitizer)
        self.assertNotIn('host_profile_verification',sanitizer)
        summary=g.block(app,'    private static func terminalManifestSummary(')
        self.assertIn('V3RefreshTargetDiagnostics.rows(manifest, runID: runID)',summary)
        policy=g.block(ui,'enum V3SetupConnectionEvidencePolicy {')
        self.assertIn('V3RefreshTransportObservation.recorded(in: record, runID: runID)',policy)
        self.assertNotIn('verifiedSummary(',policy)
        for text in [host,ui]:self.assertIn('V3RefreshTargetDiagnostics.copiedDetails(record, runID: runID)',text)
        failure=g.block(host,'public struct CombinedFailure:')
        self.assertIn('sourceStep == .refreshApplication',failure)
        self.assertIn('context.removeValue(forKey: "refresh_target_scope")',failure)
    def test_conflict_wire_is_bounded_and_mirrored(self):
        source=HOST.read_text();failure=g.block(source,'public struct CombinedFailure:')
        self.assertIn('public static let preservationConflictKinds:', failure)
        self.assertIn('fields["local_precondition"] != "preservationAuthorityConflict"', failure)
        self.assertIn('fields["refresh_failure_kind"] != "invalidParameters"', failure)
        sanitizer=g.block(failure,'public static func validatedSigningContext(')
        self.assertLess(sanitizer.index('supplied.removeValue(forKey: "preservation_conflict")'), sanitizer.index('V3AuthenticationDiagnostics.sanitizingContext'))
        rows=g.block(source,'public enum V3RefreshTargetDiagnostics {')
        self.assertIn('expected.prefix(maximumTargets).enumerated()', rows)
        self.assertIn('failure?.stage == .signing && failure?.sourceStep == .provisioningProfileFetch', rows)
        self.assertIn('rowKeys.isSubset(of: Set(row.keys))', rows)
        self.assertIn('rowKeys.union(optionalRowKeys)', rows)
        self.assertIn('"selectionRejection",', rows)
        self.assertIn('"selectionIdentity",', rows)
        self.assertIn('"selectionCounts"', rows)
        self.assertIn('parsed.isConsistent(withRejection: rejection)', rows)
        self.assertIn('validatedSelectionCounts', rows)
        import os
        peer=Path(os.environ.get('SIDESTORE_SOURCE_ROOT',str(ROOT.parent/'SideStore')))/'AltStore/AppDelegate.swift'
        self.assertEqual(failure,g.block(peer.read_text(),'public struct CombinedFailure:'))
        self.assertEqual(g.block(source, 'public struct V3CMSSignerDiagnostic {'), g.block(peer.read_text(), 'public struct V3CMSSignerDiagnostic {'))
        diagnostic = g.block(source, 'public struct V3CMSSignerDiagnostic {')
        self.assertIn('encoded.utf8.count <= 200', diagnostic)
        self.assertIn('fields.count == 9', diagnostic)
        self.assertIn('fields[6] == "failed"', diagnostic)
        self.assertIn('fields[7] == "unchecked", fields[8] == "unknown"', diagnostic)
        self.assertLess(sanitizer.index('supplied.removeValue(forKey: V3CMSSignerDiagnostic.contextKey)'), sanitizer.index('V3AuthenticationDiagnostics.sanitizingContext'))
        self.assertIn('guard fields.count <= 20', sanitizer)
        self.assertIn('public static let appleProfileOriginKinds:', failure)
        self.assertIn('origin.utf8.count > 32', sanitizer)
        self.assertIn('fields["local_precondition"] != "preservationEvidenceUnavailable"', sanitizer)
        self.assertLess(sanitizer.index('supplied.removeValue(forKey: "apple_profile_origin")'), sanitizer.index('V3AuthenticationDiagnostics.sanitizingContext'))



    def test_localization(self):
        keys=json.loads((Path(__file__).parent/'localization_keys.json').read_text())
        catalog=json.loads((ROOT/'Resources/Localizable.xcstrings').read_text())['strings']
        self.assertEqual(len(keys),len(set(keys)))
        for key in keys:
            self.assertEqual(set(catalog[key]['localizations']),{'en','he','ru','zh-Hans','zh-Hant'})
            for entry in catalog[key]['localizations'].values():
                self.assertEqual(entry['stringUnit']['state'],'translated');self.assertTrue(entry['stringUnit']['value'])
    def fixture_source(self):
        host,ui=HOST.read_text(),UI.read_text()
        source='import Foundation\nimport CoreFoundation\n'+g.pure_model(host)+'\n'
        source+='\n'.join(g.block(ui,x) for x in ['struct V3SetupStepState:', 'enum V3SetupConnectionCopy:', 'enum V3SetupConnectionEvidencePolicy {'])
        source+='\nenum ActualSummary {\n'+g.block(APP.read_text(),'    private static func terminalManifestSummary(').replace('private static','static',1)+'\n}\n'
        peer=Path(os.environ.get('SIDESTORE_SOURCE_ROOT',str(ROOT.parent/'SideStore')))
        source+='\n'+g.block((peer/'SideStore/Core/Operations/PipelineOperations/RefreshAppOperation.swift').read_text(), 'struct V3RefreshSelectionFailure:')+'\n'
        # Exercise the actual NSError bridge, not a manually nil-safeCause model.
        pipeline=(peer/'SideStore/Core/Operations/PipelineExecutor.swift').read_text()
        doubles=(peer/'tests/refresh_failure/pipeline_harness.swift').read_text()
        for anchor in ['enum DeveloperPortalError:', 'enum ServerError:']:
            source+='\n'+g.block(doubles,anchor)+'\n'
        for anchor in ['func lcSafeSigningCause(', 'func lcStructuredSigningFailure(']:
            source+='\n'+g.block(pipeline,anchor)+'\n'
        source+='\n'+g.block(ui,'enum V3RefreshAllFailureDiagnostics {')+'\n'
        cases=(Path(__file__).parent/'cases.swift').read_text();source+='\n'+cases
        return source,cases

    def test_real_signing_bridge_source_closure(self):
        source,cases=self.fixture_source()
        peer=Path(os.environ.get('SIDESTORE_SOURCE_ROOT',str(ROOT.parent/'SideStore')))
        pipeline=(peer/'SideStore/Core/Operations/PipelineExecutor.swift').read_text()
        for anchor in ['func lcSafeSigningCause(', 'func lcStructuredSigningFailure(']:
            self.assertEqual(source.count(g.block(pipeline,anchor)),1)
        self.assertEqual(source.count(g.block(UI.read_text(),'enum V3RefreshAllFailureDiagnostics {')),1)
        self.assertIn('lcStructuredSigningFailure(cmsProducer, stage: "signing"',cases)
        self.assertIn('CombinedFailure.capture(cmsMarked, operation: "refresh"',cases)
        self.assertIn('CombinedVerification.sanitized(["liveContainerAutoRefreshVerification": cmsBridgeManifest]',cases)
        self.assertIn('V3RefreshAllFailureDiagnostics.text(requestID: other',cases)
        self.assertIn('cms_signer_sha256=unknown',cases)
        self.assertIn('lcStructuredSigningFailure(producer, stage: "signing"',cases)
        self.assertIn('CombinedFailure.capture(marked, operation: "refresh"',cases)
        self.assertIn('appleProfileOrigin: kind',cases)
        self.assertIn('origin_all_nine_actual_producer_wrapper_manifest_whole_log',cases)


    @unittest.skipUnless(shutil.which('swiftc'),'Actual source Swift execution requires macOS CI')
    def test_actual_source(self):
        source,cases=self.fixture_source()
        with tempfile.TemporaryDirectory() as temporary:
            root=Path(temporary).resolve();swift=root/'main.swift';binary=root/'cases';swift.write_text(source)
            result=subprocess.run(['swiftc',str(swift),'-o',str(binary)],capture_output=True,text=True,timeout=180)
            self.assertEqual(result.returncode,0,result.stdout+'\n'+result.stderr)
            result=subprocess.run([str(binary)],capture_output=True,text=True,timeout=30)
            self.assertEqual(result.returncode,0,result.stdout+'\n'+result.stderr)
            self.assertEqual(result.stdout.count('PASS '),sum(line.startswith('check(') for line in cases.splitlines()))
            self.assertIn('REFRESH_OBSERVATIONS_PASS',result.stdout);print(result.stdout)
if __name__=='__main__':unittest.main()
