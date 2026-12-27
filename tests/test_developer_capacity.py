"""Developer Services capacity and clone-install preflight contracts.

The Swift fixture compiles the production presentation policy with controlled
rows. It never contacts Apple or the SideStore service. Python contracts run
on every host; executing the fixture needs a Swift compiler.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HERE = Path(__file__).resolve().parent
POLICY = ROOT / 'LiveContainerSwiftUI/Utilities/V3SourceAppPresentation.swift'
SHELL = ROOT / 'LiveContainerSwiftUI/Views/V3UnifiedShell.swift'
MULTI = ROOT / 'LiveContainerSwiftUI/Views/Settings/LCMultiLCManagementView.swift'
LCUTILS = ROOT / 'LiveContainerSwiftUI/Utilities/LCUtils.m'
SWIFT = shutil.which('swiftc')

REQUIRED_CASES = [
    'free-parses', 'free-limit', 'free-upper-bound', 'paid-no-invented-limit',
    'paid-unknown', 'free-authority-ages-to-stale', 'missing-availability', 'negative-number',
    'boolean-is-not-a-number', 'nonfinite-date', 'unknown-authority',
    'reuse-team-suffix-case-insensitive', 'reuse-base', 'expired-not-reusable', 'expired-insufficient', 'new-main-insufficient',
    'exact-exactly-sufficient', 'unknown-decision', 'no-inventory-is-unknown',
    'extensions-two-missing', 'extensions-insufficient',
    'preflight-ready', 'preflight-stale-unknown', 'preflight-blocked',
    'preflight-unavailable', 'preflight-paid-no-active-apps', 'clone-packaging-no-extensions',
]


class DeveloperCapacityContract(unittest.TestCase):
    def test_capacity_is_wired_from_the_inventory_reply(self):
        source = SHELL.read_text(encoding='utf-8')
        self.assertIn('capacity = (appIDsResult["capacity"] as? [String: Any]).flatMap(V3DeveloperCapacity.init)', source)
        self.assertIn('capacity = nil', source)
        for label in ['Account Type', 'App ID Limit', 'Registered App IDs',
                      'Available App IDs', 'Active Sideloaded Apps', 'Inventory']:
            self.assertIn(label, source)
        # SideStore counts active apps for free accounts only. For others the row would always say 0.
        self.assertIn('if capacity.isFreeAccount { capacityRow("Active Sideloaded Apps", capacityActiveText(capacity)) }', source)
        # A missing capacity is never rendered as a zero.
        self.assertIn('Capacity unavailable. Reload Developer Data', source)

    def test_clone_preflight_is_read_only_and_stops_before_staging(self):
        source = MULTI.read_text(encoding='utf-8')
        start = source.index('private func readCloneCapacity()')
        end = source.index('func installAnotherLC', start)
        preflight = source[start:end]
        for forbidden in ['deleteAppID', 'revokeCertificate', 'removeAppExtensions', 'addAppID']:
            self.assertNotIn(forbidden, preflight)
        self.assertIn('V3ServiceBridge.shared.request(operation: "devAppIDs")', preflight)
        # The stop happens before archiveIPA/stageSharedIPA are reached.
        call = source.index('let preflight = await makeInstallPreflight(name: name)')
        self.assertLess(call, source.index('LCUtils.archiveIPA(withBundleName: name', call))
        self.assertIn('if preflight.blocks {', source)
        self.assertIn('if result == 3 { continue }', source)
        self.assertIn('Refresh Capacity', source)

    def test_installation_observation_is_shared_by_indicator_and_priority_list(self):
        source = MULTI.read_text(encoding='utf-8')
        # One observation owns canOpenURL for the management view.
        self.assertEqual(source.count('UIApplication.shared.canOpenURL'), 1)
        self.assertIn('private func refreshInstallationObservations()', source)
        self.assertIn('installedSchemes = Set(knownLiveContainers.map(\\.scheme).filter(isInstalled))', source)
        # Both the indicator and the priority list consume that observation.
        for scheme in ('livecontainer2', 'livecontainer3'):
            self.assertIn('detected: installedSchemes.contains("%s")' % scheme, source)
        self.assertIn('knownLiveContainers.filter { installedSchemes.contains($0.scheme) }', source)
        # It refreshes after installation, foreground activation and removal.
        appear = source.index('.onAppear {')
        foreground = source.index('.onForeground {')
        self.assertLess(appear, foreground)
        self.assertIn('refreshInstallationObservations()', source[appear:foreground])
        self.assertIn('refreshInstallationObservations()', source[foreground:])
        # The button no longer keeps a private, independently refreshed copy.
        button = source[source.index('struct InstallAnotherLCButton'):source.index('struct LCMultiLCManagementView')]
        self.assertNotIn('canOpenURL', button)
        self.assertNotIn('@State var detected', button)
        # Saved ordering is preserved for still-installed containers.
        self.assertIn('for rawScheme in savedSchemes {', source)
        # Detection refreshes must not rewrite the saved order: only an explicit
        # reorder persists it, so a temporarily undetected host keeps its place.
        reload_body = source[source.index('private func reloadLaunchPriorityItems()'):source.index('private func saveLaunchPriority()')]
        self.assertNotIn('saveLaunchPriority()', reload_body)
        move_start = source.index('.onMove { source, destination in')
        move = source[move_start:source.index('} header:', move_start)]
        self.assertIn('saveLaunchPriority()', move)

    def test_clone_packaging_removes_extensions(self):
        source = LCUTILS.read_text(encoding='utf-8')
        self.assertIn('[manager removeItemAtURL:[appBundlePath URLByAppendingPathComponent:@"PlugIns"] error:nil];', source)
        policy = POLICY.read_text(encoding='utf-8')
        self.assertIn('static let generatedCloneExtensionIdentifiers: [String] = []', policy)

    def test_no_fixed_limit_is_presented_for_unknown_accounts(self):
        policy = POLICY.read_text(encoding='utf-8')
        self.assertIn('case .unknown: lines.append("It is not known how many your Apple account has left. Apple decides when you install.")', policy)
        self.assertIn('Not published by Apple', SHELL.read_text(encoding='utf-8'))
        self.assertIn('Available is an upper bound', SHELL.read_text(encoding='utf-8'))

    def test_fixture_covers_every_required_scenario(self):
        cases = (HERE / 'fixtures/developer_capacity.swift').read_text(encoding='utf-8')
        for name in REQUIRED_CASES:
            self.assertIn('"%s"' % name, cases)

    def test_capacity_policy_executes(self):
        if SWIFT is None:
            if os.environ.get('REQUIRE_DEVELOPER_CAPACITY_TESTS') == '1':
                self.fail('Swift compiler required; developer capacity fixture NOT RUN')
            self.skipTest('swiftc unavailable; developer capacity fixture runs on macOS CI')
        with tempfile.TemporaryDirectory() as temporary:
            main = Path(temporary) / 'main.swift'
            main.write_text((HERE / 'fixtures/developer_capacity.swift').read_text(encoding='utf-8'))
            binary = Path(temporary) / 'developer-capacity'
            build = subprocess.run([SWIFT, str(POLICY), str(main), '-o', str(binary)],
                                   capture_output=True, text=True, timeout=180)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('DEVELOPER_CAPACITY_PASS cases=', run.stdout)


if __name__ == '__main__':
    unittest.main(verbosity=2)
