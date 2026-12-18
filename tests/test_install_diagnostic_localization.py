"""Every install recovery branch must carry localized explanation and recovery prose.

The host bundle is LiveContainer's catalog; SideStore has no catalog at this pin.
A missing key falls back to "Some details are unavailable in the selected
language.", which is exactly what the device showed, so each branch is bound to
an exact catalog entry in every supported language.
"""
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SERVICE = ROOT / 'SideStoreSupport/SideStore.swift'
CATALOG = ROOT / 'Resources/Localizable.xcstrings'
LANGUAGES = ('en', 'he', 'ru', 'zh-Hans', 'zh-Hant')
ACTIONS = {'rebuildPackage', 'reviewProvisioning', 'reviewSigning', 'checkConnection',
           'reconcileDevice', 'reloadStatus'}
CASE = re.compile(r'case \.(\w+):')
RETURN = re.compile(r'return "((?:[^"\\]|\\.)*)"')


def install_recovery_switches(source):
    blocks = []
    for match in re.finditer(r'switch installContext\.recovery \{', source):
        depth, index = 1, match.end()
        while depth:
            depth += (source[index] == '{') - (source[index] == '}')
            index += 1
        blocks.append(source[match.start():index])
    return blocks


def branches(block):
    """Every returned prose string per branch, including guarded sub-branches."""
    starts = list(CASE.finditer(block))
    found = {}
    for position, match in enumerate(starts):
        end = starts[position + 1].start() if position + 1 < len(starts) else len(block)
        texts = RETURN.findall(block[match.end():end])
        if not texts:
            continue
        for text in texts:
            if '\\' in text:
                raise AssertionError('unexpected escape in install prose: ' + text)
        found[match.group(1)] = texts
    return found


class InstallDiagnosticLocalization(unittest.TestCase):
    def test_every_recovery_branch_has_localized_explanation_and_action(self):
        source = SERVICE.read_text(encoding='utf-8')
        # The retry-disposition switch returns finite enum values, not prose.
        switches = [block for block in install_recovery_switches(source) if branches(block)]
        # Exactly the explanation switch in message and the recovery switch.
        self.assertEqual(len(switches), 2, 'expected the explanation and recovery switches')
        catalog = json.loads(CATALOG.read_text(encoding='utf-8'))['strings']
        for block in switches:
            found = branches(block)
            # Every finite branch is present and no branch was silently dropped.
            self.assertEqual(set(found), ACTIONS, 'install recovery switch does not cover every branch')
            for action, texts in found.items():
                for text in texts:
                    with self.subTest(action=action, text=text):
                        self.assertIn(text, catalog)
                        for language in LANGUAGES:
                            unit = catalog[text]['localizations'].get(language, {}).get('stringUnit', {})
                            self.assertEqual(unit.get('state'), 'translated', language)
                            self.assertTrue(unit.get('value'), language)


    def test_reload_status_never_claims_a_finished_install_before_dispatch(self):
        source = SERVICE.read_text(encoding='utf-8')
        switches = [block for block in install_recovery_switches(source) if branches(block)]
        self.assertEqual(len(switches), 2)
        for block in switches:
            start = block.index('case .reloadStatus:')
            section = block[start:]
            # Pre-dispatch evidence is the only condition that may change the copy.
            guard = section.index('installContext.retry == .notRequired && installContext.dispatched != true')
            for misleading in ('finished the installation step', 'Do not repeat the installation'):
                if misleading in section:
                    self.assertGreater(section.index(misleading), guard,
                                       'pre-dispatch copy selected before its guard: ' + misleading)


if __name__ == '__main__':
    unittest.main(verbosity=2)
