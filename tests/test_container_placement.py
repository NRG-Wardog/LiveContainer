"""Multi-LiveContainer placement policy and secondary-container guards.

The gate must read positive identity only: a missing extension or a missing
embedded SideStore is a capability fact, so a damaged primary still reports its
real discovery error.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SHARED = ROOT / 'LiveContainerSwiftUI/Utilities/Shared.swift'
SHELL = ROOT / 'LiveContainerSwiftUI/Views/V3UnifiedShell.swift'
APP = ROOT / 'LiveContainerSwiftUI/App/AppDelegate.swift'
PAGES = ROOT / 'LiveContainerSwiftUI/Views/V3SecondaryContainerView.swift'
GUIDE = ROOT / 'LiveContainerSwiftUI/Models/V3SecondaryContainer.swift'


def placement_source():
    source = SHARED.read_text(encoding='utf-8')
    start = source.index('enum V3ContainerPlacement')
    return source[start:source.index('\n}', start) + 2]


class ContainerPlacementContract(unittest.TestCase):
    def test_identity_is_the_shipped_scheme_family_only(self):
        source = placement_source()
        cases = {}
        for line in source.splitlines():
            match = re.match(r'\s*case (.*?): return \.(\w+)', line)
            if match:
                for literal in re.findall(r'"([^"]+)"', match.group(1)):
                    cases[literal] = match.group(2)
        self.assertEqual(cases, {'livecontainer': 'primary',
                                  'livecontainer2': 'secondary',
                                  'livecontainer3': 'secondary'})
        # A default branch keeps every unexpected scheme on the primary path.
        self.assertIn('default: return .unknown', source)
        # Capability facts must never be identity inputs.
        for forbidden in ('PlugIns', 'sideStoreExist', 'LiveProcess', 'canOpenURL'):
            self.assertNotIn(forbidden, source)

    def test_central_service_entry_points_are_guarded(self):
        source = SHELL.read_text(encoding='utf-8')
        for anchor in ('func reload(manual: Bool = true) {',
                       'func reloadAndWait(manual: Bool = true) async -> V3ReloadOutcome {',
                       'func cleanupOrphanedStagedIPAs() async {',
                       'func perform(_ operation: String, target: String = "", title: String'):
            start = source.index(anchor)
            body = source[start:start + 900]
            self.assertIn('V3ContainerPlacement.isSecondary', body, anchor)

    def test_refresh_scheduling_belongs_to_the_primary(self):
        source = APP.read_text(encoding='utf-8')
        for anchor in ('static func register() {',
                       'static func recoverAfterLaunchOrResume() {',
                       'static func schedule() {',
                       'static func scheduleChanged() {',
                       'static func runNow(requestID: String? = nil, origin: String? = nil) {'):
            start = source.index(anchor)
            body = source[start:start + 500]
            self.assertIn('V3ContainerPlacement.isSecondary', body, anchor)

    def test_home_routes_instead_of_reporting_a_false_fault(self):
        self.assertIn('if V3ContainerPlacement.isSecondary { V3SecondaryHomeView() } else { V3HomeView() }',
                      SHELL.read_text(encoding='utf-8'))
        pages = PAGES.read_text(encoding='utf-8')

        def view(name):
            start = pages.index(f'struct {name}: View {{')
            return pages[start:pages.index('\n}', start)]
        self.assertIn('V3SecondaryContainerNotice()', view('V3SecondaryHomeView'))
        # The notice says what this LiveContainer is for, never that it is broken, and offers the first one.
        self.assertIn('V3OpenFirstLiveContainer()', view('V3SecondaryContainerNotice'))
        self.assertIn('URL(string: "livecontainer://")', view('V3OpenFirstLiveContainer'))
        guide = GUIDE.read_text(encoding='utf-8')
        words = ' '.join(re.findall(r'static let (?:title|purpose|elsewhere) = "([^"]+)"', guide))
        self.assertIn('LiveContainer, the one you installed first', words)
        self.assertNotRegex(words.lower(), 'error|fail|broken|damaged|missing|not work')


if __name__ == '__main__':
    unittest.main(verbosity=2)
