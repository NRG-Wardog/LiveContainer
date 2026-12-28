#!/usr/bin/env python3
"""Source-owned setup key coverage, boundary invariants and baseline regression. No builds."""
import argparse
import hashlib
import importlib.util
import json
import re
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('setup_generator', HERE / 'generate_setup_localization_fixture.py')
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)

BASELINE_REFRESH_TRUTH_KEYS = {
    'A previous installation may already have completed, but its result is unconfirmed. Check the app and its expiration before acknowledging that exact attempt. No new installation has started.',
    'Acknowledge this uncertain attempt?',
    'Certificate verification is unavailable. This does not mean the certificate was revoked. Check the connection and review this app’s verification status.',
    'I checked the app and its expiration',
    'Installation was acknowledged and the expected profiles were found, but expiration did not advance for every target. An imported profile may need renewal by its issuer.',
    'Installation was acknowledged, but renewed validity could not be confirmed. The operation will not be repeated automatically.',
    'Installation was acknowledged, but the observed profiles or validity did not match the expected result. The operation will not be repeated automatically.',
    'Installation was requested, but its result could not be confirmed. The operation will not be repeated automatically. Review device status before another action.',
    'Installed host profile expiration advanced',
    'Installed; expiration unchanged',
    'Profile renewal verified',
    'Profile renewal was verified for the attempted targets; %lld running app(s) were skipped. Future launch and certificate trust are not guaranteed.',
    'Refresh Results',
    'Renewal not confirmed',
    'Review the observed profile validity and signing setup before another action. No automatic retry will occur.',
    'The attempt or operation ownership changed. Nothing was cleared. Reload status before continuing.',
    'The backend finished, but the installation result or renewed validity remains unconfirmed. Check device status, then reconcile this attempt before another action.',
    'The expected profiles were found on the device, and the effective validity of every attempted target increased. This does not guarantee future app launch or certificate trust.',
    'The installation was requested, but its result could not be confirmed. It will not be repeated automatically.',
    'The installed host profile expiration advanced. Other attempted targets, if any, passed profile-store verification. This does not establish the host certificate lifetime or guarantee future app launch or certificate trust.',
    'The operation completed. Open the app to review verification and expiration.',
    'The previous refresh record is unavailable. If you have checked the installed app and its expiration, acknowledging this attempt clears the safety lock only. It does not confirm renewal or start another installation. Automatic refresh stays paused until a separate manual refresh is verified.',
    'The refresh result lacks the evidence needed to confirm renewed validity. Installation is not assumed and the operation will not be repeated automatically.',
    'The user acknowledged the previous uncertain attempt after checking device status. This is not verified renewal; no installation was repeated.',
    'User acknowledged uncertainty',
    'Your device check was acknowledged. No installation was repeated and renewal was not marked verified. Start a separate manual refresh only if needed. Automatic refresh remains paused until a new manual refresh is verified.',
}
RECOVERY_ACTION_KEYS = {'Cancel'}
# Product and vendor names that stay in English across locales.
# The plain words of a failure, and the ones that the reviewed renderer had for it.
PLAIN_SENTENCES = {
    'The refresh stopped at this step: %@. The exact cause is not known.':
        'Refresh failed during %@, but no safe underlying cause was available.',
    'SideStore could not start or finish this action: %@. The exact cause is not known.':
        'SideStore could not start or complete the requested %@ action. The exact underlying cause could not be safely identified.',
    'This request was cancelled: %@. It may already have taken effect, so check before you try again.':
        'The %@ request was cancelled. Its result may need reconciliation.',
}
BRAND_KEYS = {'JIT-Less', 'Wi-Fi', 'CoreDevice', 'LocalDevVPN'}
# Provider-owned VPN guidance: LiveContainer only presents instructions to
# verify in LocalDevVPN and iOS Settings; it cannot observe or change them.
LOCAL_VPN_SETUP_KEYS = {
    'LocalDevVPN',
    'Auto Connect',
    'Auto Connect is off by default in LocalDevVPN. Open LocalDevVPN, go to Settings and turn on Auto Connect on Launch so the tunnel reconnects when the app opens. It does not replace On Demand for a background refresh.',
    'On Demand',
    "LocalDevVPN installs its On Demand rule with the tunnel configuration. After one connection, confirm On Demand is on in iOS Settings > VPN & Device Management. The rule matches LocalDevVPN's Tunnel IP and Device IP, so SideStore's peer override must use the same Device IP. LiveContainer cannot read or change these provider-owned settings.",
    'Open LocalDevVPN',
    # Shown to people who use another VPN app.
    'Another VPN is connected. If installing or refreshing does not work, compare its settings with the guide on GitHub.',
}

# V3_ON_SCREEN_TEXT_V1: both text views hand the finished translation to this one helper. It only
# keeps "Wi-Fi" on one line and sets the direction of a line, and of an inserted part, with Hebrew letters.
ON_SCREEN_TEXT = r'''enum V3OnScreenText {
    /// "Wi-Fi" is never split at its hyphen. A line with Hebrew letters runs from right to left, also
    /// when it starts with an English name; iOS would take the direction of the line from that name.
    static func of(_ text: String, language: V3AppLanguage) -> String {
        let whole = text.replacingOccurrences(of: "Wi-Fi", with: "Wi\u{2011}Fi")
        guard language.isRightToLeft else { return whole }
        return whole.components(separatedBy: "\n").map { line in
            line.unicodeScalars.contains(where: isHebrew) ? "\u{200F}" + directed(line) : line
        }.joined(separator: "\n")
    }

    private static func isHebrew(_ scalar: Unicode.Scalar) -> Bool { ("\u{05D0}"..."\u{05EA}").contains(scalar) }

    /// iOS puts every inserted value between two invisible marks. It takes the direction of such a part
    /// from its first letters, but not from the parts inside it, so the commas of an inserted list were
    /// on the wrong side. A part with Hebrew letters runs like the line; an English name stays as it is.
    private static func directed(_ line: String) -> String {
        var scalars = Array(line.unicodeScalars), open: [(place: Int, hebrew: Bool)] = []
        func close() {
            let part = open.removeLast()
            guard part.hebrew else { return }
            if scalars[part.place] == "\u{2068}" { scalars[part.place] = "\u{2067}" }
            if !open.isEmpty { open[open.count - 1].hebrew = true }
        }
        for (place, scalar) in line.unicodeScalars.enumerated() {
            if ("\u{2066}"..."\u{2068}").contains(scalar) { open.append((place, false)) }
            else if scalar == "\u{2069}" { if !open.isEmpty { close() } }
            else if isHebrew(scalar), !open.isEmpty { open[open.count - 1].hebrew = true }
        }
        while !open.isEmpty { close() }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: scalars)
        return String(result)
    }
}'''
ON_SCREEN_RENDERERS = {
    'struct V3LocalizedText: View {': (
        '''        Text(verbatim: V3OnScreenText.of(value.rendered(language: .resolve(locale.identifier)),
                                         language: .resolve(locale.identifier)))
''', '''        Text(verbatim: value.rendered(language: .resolve(locale.identifier)))
'''),
    'struct V3LocalizedLabel: View {': (
        '''        Label { Text(verbatim: V3OnScreenText.of(V3Localization.prose(title, language: .resolve(locale.identifier)),
                                                 language: .resolve(locale.identifier))) }
''', '''        Label { Text(verbatim: V3Localization.prose(title, language: .resolve(locale.identifier))) }
'''),
}

def project_on_screen_text(source):
    for anchor, (current, before) in ON_SCREEN_RENDERERS.items():
        owner = g.block(source, anchor)
        assert owner.count(current) == 1, anchor
        source = source.replace(owner, owner.replace(current, before, 1), 1)
    return source

def project_reviewed_live_language_display(source, baseline):
    """Project only the exact reviewed live-state/bridge and picker wiring.

    The display renderer suffix remains byte-identical, including opaque-data
    and locale routing, except for the on-screen helper in the two text views.
    The language helper has separate live simulator/source controls;
    its exact digest here prevents this historical gate hiding arbitrary edits.
    """
    begin = '// V3_LIVE_HOST_LANGUAGE_BEGIN\n'
    end = '// V3_LIVE_HOST_LANGUAGE_END\n\n'
    assert source.count(begin) == source.count(end) == 1
    helper = begin + source.split(begin, 1)[1].split(end, 1)[0] + end
    assert hashlib.sha256(helper.encode()).hexdigest() == '64512146a7d8e06e751f5b04a7f13f6e7abe605c92533f28e3be563782d969c4'
    source = project_on_screen_text(source.replace(helper, '', 1))
    assert source.startswith('import SwiftUI\nimport UIKit\n\n')
    source = source.replace('import SwiftUI\nimport UIKit\n\n', 'import SwiftUI\n\n', 1)
    anchor = 'struct V3LanguageSettingsSection: View {'
    old_picker = g.block(baseline, anchor)
    replacements = [
        ('@AppStorage(V3AppLanguage.storageKey, store: V3Localization.hostDefaults) private var selection = V3AppLanguage.english.rawValue',
         '@ObservedObject private var languageState = V3HostLanguageState.shared'),
        ('get: { V3AppLanguage.resolve(selection).rawValue }', 'get: { languageState.selected.rawValue }'),
        ('set: { selection = V3AppLanguage.resolve($0).rawValue }', 'set: { languageState.select(V3AppLanguage.resolve($0)) }'),
    ]
    expected_picker = old_picker
    for old, new in replacements:
        assert expected_picker.count(old) == 1
        expected_picker = expected_picker.replace(old, new, 1)
    assert g.block(source, anchor) == expected_picker
    return source.replace(expected_picker, old_picker, 1)

def check(root, baseline, output):
    s, old = g.read_sources(root), g.read_sources(baseline)
    current, previous = g.coverage(s, old), g.coverage(old)
    assert not current['missing'], current['missing']
    assert {row['key'] for row in previous['missing'] if row['language'] in g.BASELINE_LANGUAGES} <= {'JIT-Less', 'Wi-Fi', 'CoreDevice'}
    overlay_keys = g.overlay_keys(s)
    assert g.local_refresh_keys(s) == g.CURRENT_LOCAL_REFRESH_KEYS
    assert len(overlay_keys) == len(g.connection_keys(s) | g.CURRENT_LOCAL_REFRESH_KEYS | {'Review the observed profile validity and signing setup before another action. No automatic retry will occur.'})
    assert set(current['retained_baseline_copy']) == g.RETAINED_BASELINE_KEYS
    assert set(previous['keys']) <= set(current['keys'])
    assert not set(current['retained_baseline_copy']) & set(g.coverage(s)['keys'])
    assert set(current['keys']) - set(previous['keys']) <= set(g.PAIRING_KEYS) | overlay_keys | BASELINE_REFRESH_TRUTH_KEYS | RECOVERY_ACTION_KEYS | LOCAL_VPN_SETUP_KEYS
    assert overlay_keys <= set(current['keys'])
    assert set(g.PAIRING_KEYS) <= set(current['keys'])
    assert s['ui'].count('Button("Cancel", role: .cancel) { uncertaintyTicket = nil }') == 2
    assert set(current['title_cases'].values()) == set(previous['by_section']['row_titles'])
    view = g.block(s['ui'], 'struct V3SetupAssistantView: View {')
    old_view = g.block(old['ui'], 'struct V3SetupAssistantView: View {')
    # Typed-title, bounded connection-evidence, and uncertain-refresh recovery
    # changes own only the exact snippets below. Every remaining Setup Assistant
    # byte must still match baseline; no broad method deletion or wildcard normalization.
    def normalize_owned_titles(source):
        # Live language switching binds the outer formatter even when the date
        # branch is absent. Normalize only this exact presentation-only addition.
        source = source.replace(
            'V3Localization.format("Last verified %@", V3Localization.date(date, date: .abbreviated, time: .shortened, language: V3AppLanguage.resolve(dateLocale.identifier)), language: .resolve(dateLocale.identifier))',
            'V3Localization.format("Last verified %@", V3Localization.date(date, date: .abbreviated, time: .shortened, language: V3AppLanguage.resolve(dateLocale.identifier)))')
        for case, title in current['title_cases'].items():
            source = source.replace('title: .' + case + ',', 'title: "' + title + '",')
        source = source.replace('title: V3SetupTitle,', 'title: String,')
        source = source.replace('Text(verbatim: title.localized(language: .resolve(dateLocale.identifier))).font(.headline)', 'V3LocalizedText(title).font(.headline)')
        source = source.replace('V3Localization.format("%@, %@", title.localized(language: .resolve(dateLocale.identifier)), V3Localization.prose(stateLabel(state.state), language: .resolve(dateLocale.identifier)), language: .resolve(dateLocale.identifier))', 'V3Localization.format("%@, %@", V3Localization.prose(title), V3Localization.prose(stateLabel(state.state)))')
        return source
    def normalize_connection_evidence(source):
        def replace_once(current, old):
            nonlocal source
            assert source.count(current) == 1, current
            source = source.replace(current, old, 1)
        replace_once('        .onReceive(NotificationCenter.default.publisher(for: Notification.Name(LiveContainerAutoRefreshScheduler.runStateChangedNotification))) { _ in\n            setup.refreshConnectionEvidence()\n        }\n', '')
        replace_once('if ["actionRequired", "detected", "failed"].contains(setup.tunnel.state), V3VPNApp.isInstalled {',
                     'if setup.tunnel.state == "actionRequired" {')
        # Without LocalDevVPN on the device, two texts do not tell people to enable it.
        vpn = '(vpnAppInstalled: V3VPNApp.isInstalled, vpnConnected: V3VPNApp.isConnected),\n'
        replace_once('state: setup.tunnel.forAnyVPN' + vpn + ' ' * 25 + 'destination: nil)', 'state: setup.tunnel, destination: nil)')
        replace_once('V3LocalizedLabel(item.shownTitle' + vpn + ' ' * 41 + 'systemImage:', 'V3LocalizedLabel(item.title, systemImage:')
        expected_core = 'private func coredeviceState() -> V3SetupStepState { setup.coreDevice }'
        assert g.block(source, 'private func coredeviceState()') == expected_core
        replace_once(expected_core, g.block(old_view, 'private func coredeviceState()'))
        replace_once('                    else if let owned = V3SetupConnectionCopy(rawValue: state.detail) {\n                        Text(verbatim: V3OnScreenText.of(V3Localization.string(owned.rawValue, language: .resolve(dateLocale.identifier)),\n                                                         language: .resolve(dateLocale.identifier)))\n                    } else { V3LocalizedText(state.detail.isEmpty ? stateLabel(state.state) : state.detail) }', '                    else { V3LocalizedText(state.detail.isEmpty ? stateLabel(state.state) : state.detail) }')
        replace_once('V3Localization.string(stateLabel(state.state), language: .resolve(dateLocale.identifier))',
                     'V3Localization.prose(stateLabel(state.state), language: .resolve(dateLocale.identifier))')
        # The list draws an arrow for a row that opens a screen, so the row has none of its own.
        row = 'rowContent(icon: icon, title: title, state: state'
        replace_once(' ' * 16 + row + ')\n', ' ' * 16 + row + ', linked: true)\n')
        replace_once(' ' * 12 + row + ')\n', ' ' * 12 + row + ', linked: false)\n')
        replace_once('title: V3SetupTitle, state: V3SetupStepState) -> some View {',
                     'title: V3SetupTitle, state: V3SetupStepState, linked: Bool) -> some View {')
        end = '        }\n        .accessibilityElement(children: .combine)\n'
        arrow = '''            if linked {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
'''
        replace_once('            Spacer()\n' + end, '            Spacer()\n' + arrow + end)
        replace_once('case "complete", "verified": return "checkmark.circle.fill"',
                     'case "complete": return "checkmark.circle.fill"')
        replace_once('case "complete", "verified": return .green', 'case "complete": return .green')
        replace_once('        case "verified": return "Verified"\n        case "detected": return "Detected"\n        case "notChecked": return "Not checked"\n', '')
        return source
    def normalize_uncertainty_recovery(source):
        def replace_once(current, old=''):
            nonlocal source
            assert source.count(current) == 1, current
            source = source.replace(current, old, 1)
        replace_once('    @State private var uncertaintyTicket: V3RefreshUncertaintyTicket?\n')
        replace_once('    @State private var showUncertaintyAcknowledgment = false\n')
        replace_once('    @State private var uncertaintyNotice = ""\n')
        replace_once('                if !uncertaintyNotice.isEmpty {\n                    V3LocalizedText(uncertaintyNotice)\n                        .font(.footnote)\n                        .foregroundColor(.orange)\n                }\n')
        replace_once('                    Button {\n                        startTestRefresh()\n                    } label: {',
                     '                    Button {\n                        setup.runTestRefresh(status: status)\n                    } label: {')
        expected_dialog = '''        .confirmationDialog("Acknowledge this uncertain attempt?", isPresented: $showUncertaintyAcknowledgment,
                            titleVisibility: .visible) {
            Button("I checked the app and its expiration") {
                guard let ticket = uncertaintyTicket else { return }
                uncertaintyNotice = LiveContainerAutoRefreshScheduler.acknowledgeUncertaintyAfterUserDeviceCheck(ticket)
                    ? "Your device check was acknowledged. No installation was repeated and renewal was not marked verified. Start a separate manual refresh only if needed. Automatic refresh remains paused until a new manual refresh is verified."
                    : "The attempt or operation ownership changed. Nothing was cleared. Reload status before continuing."
                uncertaintyTicket = nil
            }
            Button("Cancel", role: .cancel) { uncertaintyTicket = nil }
        } message: {
            if let ticket = uncertaintyTicket {
                V3LocalizedText(ticket.updatedAt == nil
                    ? V3RefreshUncertaintyAcknowledgmentPolicy.orphanedRecordMessage
                    : V3RefreshUncertaintyAcknowledgmentPolicy.blockedMessage)
                Text(verbatim: "run_id=" + ticket.runID)
            }
        }'''
        replace_once(expected_dialog)
        helper = g.block(source, 'private func startTestRefresh() {')
        expected_helper = '''private func startTestRefresh() {
        switch LiveContainerAutoRefreshScheduler.uncertaintyAdmission() {
        case .proceed:
            uncertaintyNotice = ""
            setup.runTestRefresh(status: status)
        case .acknowledge(let ticket):
            uncertaintyTicket = ticket
            showUncertaintyAcknowledgment = true
        case .blocked:
            uncertaintyNotice = V3RefreshUncertaintyAcknowledgmentPolicy.blockedMessage
        }
    }'''
        assert helper == expected_helper
        replace_once(helper)
        replace_once('        .listStyle(.insetGrouped)\n\n        .navigationTitle("Setup Assistant")',
                     '        .listStyle(.insetGrouped)\n        .navigationTitle("Setup Assistant")')
        replace_once('    }\n    \n    private func coredeviceState()',
                     '    }\n    private func coredeviceState()')
        return source
    def normalize_local_vpn_guidance(source):
        # Provider-owned VPN instructions and the enable/launch split are exact
        # reviewed additions. Remove only that bounded section, then restore the
        # historical helper so every unrelated Setup byte still has to match.
        def replace_once(current, old=''):
            nonlocal source
            assert source.count(current) == 1, current
            source = source.replace(current, old, 1)
        begin = '            // The provider owns its VPN configuration.'
        end = '            Section("Background Refresh") {'
        assert source.count(begin) == 1 and source.count(end) == 1
        start, stop = source.index(begin), source.index(end)
        removed = source[start:stop]
        for token in ['Section(LocalizedStringKey(V3VPNApp.isInstalled ? "LocalDevVPN" : "VPN Tunnel"))', 'Label("Auto Connect"', 'Label("On Demand"',
                      'openLocalVPN(enable: false)', 'Label("Open LocalDevVPN"',
                      # Its settings are shown only while the app is there; otherwise, how to get one.
                      'if V3VPNApp.isInstalled {', '''                    V3ConnectionLinks(links: [.guide])
                    // Both apps can be here. Who has this switch on uses WireGuard.
                    if settings.bools["enableEMPforWireguard"] == true { V3WireGuardTipView() }
                } else if V3VPNApp.isConnected {
                    V3LocalizedText("Another VPN is connected. If installing or refreshing does not work, compare its settings with the guide on GitHub.")
                        .font(.footnote)
                    V3LocalizedText(V3WireGuardTip.helper).font(.footnote)
                    V3ConnectionLinks(links: [.guide])
                    V3WireGuardTipView()
                } else { V3ConnectionHelp(problem: .vpnAppMissing, next: .checksItself) }
''']:
            assert removed.count(token) == 1, token
        source = source[:start] + source[stop:]
        # That section reads one setting, after the first answer of the service.
        replace_once('    @StateObject private var settings = V3SettingsStore()\n')
        replace_once('if await setup.reloadAndRecalculate(status: status) { await settings.load() }',
                     'await setup.reloadAndRecalculate(status: status)')
        replace_once(g.block(source, 'private func openLocalVPN'),
                     g.block(old_view, 'private func openLocalVPN'))
        return source
    def normalize_ui_acceptance_identifiers(source):
        # Stable UI-test identifiers are presentation-only additions. Remove
        # exactly the reviewed identifier uses so every other Setup byte still
        # has to match the delivered baseline.
        reviewed = [
            '                    // The identifier carries the rendered evidence state so a\n'
            '                    // UI test can assert it without reading localized labels.\n'
            '                    .accessibilityIdentifier("V3_SETUP_TUNNEL_EVIDENCE_\\(setup.tunnel.state)")\n',
            '        .accessibilityIdentifier("V3_SETUP_SCREEN")\n',
        ]
        for addition in reviewed:
            assert source.count(addition) == 1, addition
            source = source.replace(addition, '', 1)
        return source
    def normalize_page_direction(source):
        # The pairing page opens over the setup page. There it needs the direction of the chosen language
        # again, as every such page does. Exactly this line is the reviewed addition.
        page = '                    .navigationViewStyle(StackNavigationViewStyle())\n'
        addition = '                    .modifier(V3PageDirection())\n'
        assert source.count('V3PageDirection') == source.count(page + addition) == 1
        return source.replace(page + addition, page, 1)
    normalized = normalize_owned_titles(normalize_connection_evidence(normalize_local_vpn_guidance(normalize_uncertainty_recovery(normalize_ui_acceptance_identifiers(normalize_page_direction(view))))))
    assert normalized == normalize_owned_titles(old_view)
    # Prove a changed identifier is not erased by the exact identifier projection.
    changed_identifier = view.replace(
        '.accessibilityIdentifier("V3_SETUP_SCREEN")',
        '.accessibilityIdentifier("V3_SETUP_SCREEN_CHANGED")', 1)
    assert changed_identifier != view
    try:
        normalize_ui_acceptance_identifiers(changed_identifier)
    except AssertionError:
        pass
    else:
        raise AssertionError('Changed UI identifier escaped the exact projection')
    # Prove unrelated mutations are not erased by the narrow normalizer.
    assert normalize_owned_titles(normalize_connection_evidence(view.replace(
        'if setup.testRunning { setup.cancelTest() }', 'if setup.testRunning { }', 1))) != normalize_owned_titles(old_view)

    assert project_reviewed_live_language_display(s['display'], old['display']) == old['display']
    for anchor in ON_SCREEN_RENDERERS:
        assert g.block(project_on_screen_text(s['display']), anchor) == g.block(old['display'], anchor)
    assert g.block(s['localization'], 'enum V3OnScreenText {') == ON_SCREEN_TEXT
    # A changed live renderer must not disappear behind the helper projection.
    for before, changed in (
            ('value.rendered(language: .resolve(locale.identifier))', 'value.original'),
            ('V3OnScreenText.of(V3Localization.prose(title, ', 'V3OnScreenText.of(String(title.prefix(9)), '),
            ('icon: { Image(systemName: systemImage) }', 'icon: { Image(systemName: title) }')):
        changed_renderer = s['display'].replace(before, changed, 1)
        assert changed_renderer != s['display']
        try:
            assert project_reviewed_live_language_display(changed_renderer, old['display']) == old['display']
        except AssertionError:
            pass
        else:
            raise AssertionError('Changed renderer escaped the exact projection: ' + changed)
    # Helper changes also fail closed rather than being ignored wholesale.
    try:
        project_reviewed_live_language_display(s['display'].replace(
            'defaults.set(language.rawValue, forKey: V3AppLanguage.storageKey)',
            'UserDefaults.standard.set(language.rawValue, forKey: V3AppLanguage.storageKey)', 1), old['display'])
    except AssertionError:
        pass
    else:
        raise AssertionError('Changed host-language helper escaped the exact projection')
    try:
        project_reviewed_live_language_display(s['display'].replace(
            'import UIKit\n', 'import UIKit\nimport Foundation\n', 1), old['display'])
    except AssertionError:
        pass
    else:
        raise AssertionError('Unknown display prefix escaped the exact projection')
    # Russian adds exactly these two finite fail-closed messages, and two sentences with
    # a number or a state in them have their format. No other production renderer bytes
    # may change relative to the historical baseline.
    def normalize_russian_renderer(source):
        additions = [
            '        case .russian: return "Некоторые сведения недоступны на выбранном языке."\n',
            '"ru": "ID ошибки:", ',
            '''        // Two messages of a refresh name the step in the words of the code.
        "Refresh failed during refreshVerification, but no safe underlying cause was available.":
            "Refresh completion could not be verified from the installation results.",
        "Refresh failed during refreshVerification because an installed guest signature did not verify.":
            "The refresh is not complete: the signature of an installed guest app did not pass the check.",
''',
            r'''        // The question about extensions that need their own App IDs, without the names SideStore uses inside.
        "Separate Extension Profiles Required": "Extensions Need Their Own App IDs",
        "Keep All With Separate Profiles": "Keep All With Their Own App IDs",
        "Extensions that could not qualify for ReuseMain:": "These extensions cannot share the App ID of the app:",
''',
            r'''        // Failures without a known cause, and what to do then, in the words people use.
        "Apple sign-in failed for an unknown typed reason.":
            "The sign-in did not work. The app does not know why.",
        "The exact cause or retry safety could not be confirmed. Starting again creates a new attempt and may not resolve the previous failure.":
            "You can start one new sign-in. If it ends the same way, tap Copy Diagnostics and report it.",
        "Refresh failed, but no safe underlying cause was available.":
            "The refresh failed. The exact cause is not known.",
        "SideStore could not sign the selected app. The exact underlying cause could not be safely identified.":
            "SideStore could not sign the selected app. The exact cause is not known.",
        "SideStore could not validate the signing certificate. The exact underlying cause could not be safely identified.":
            "SideStore could not check the signing certificate. The exact cause is not known.",
        "SideStore could not sign the app locally. The exact underlying cause could not be safely identified.":
            "SideStore could not sign the app on this device. The exact cause is not known.",
        "SideStore could not sign the application. The exact underlying cause could not be safely identified.":
            "SideStore could not sign the app. The exact cause is not known.",
        "The exact underlying cause was not safely identified. Copy Diagnostics before trying this action again.":
            "The exact cause is not known. Tap Copy Diagnostics before you try again.",
        "Reload authoritative app status and expiration before taking another action. Completion may be uncertain.":
            "It may already be done. Reload the app list and check the expiration date before you try again.",
        "Check LocalDevVPN and the device connection, then retry explicitly. This failure alone does not prove invalid pairing.":
            "Check that Wi-Fi and your VPN app (LocalDevVPN or WireGuard) are on, then try again. Your pairing file may still be fine.",
        "Review Account and Signing, then explicitly retry. Never share credentials or private keys.":
            "Check Account & Signing, then try again. Never share your password or private keys.",
        "Check the app on the device, then reconcile this operation before trying again.":
            "First check the app on the device. Then confirm here that you checked it, before you try again.",
        "This operation is not marked safe to retry. Check the app and signing status before running it again.":
            "Do not try again right away. First check the app and Account & Signing.",
        "The service could not determine whether retry is safe. Check the app and signing status before deciding to retry.":
            "It is not clear whether trying again is safe. First check the app and Account & Signing.",
        "Installed but not acknowledged - check the app before retrying":
            "Installed, but not confirmed. Check the app before you try again.",
        "Change may have been applied - verify before retrying":
            "It may already be changed. Check the app before you try again.",
''',
            r'''        // The way to this device, the signing files, a stopped action and a refresh, in the words people use.
        "The CoreDevice tunnel could not be established.":
            "SideStore could not connect to this device.",
        "Could not connect to the device through CoreDevice.":
            "SideStore could not connect to this device.",
        "No usable device transport endpoint was selected.":
            "SideStore could not connect to this device.",
        "The device transport heartbeat is inactive.":
            "SideStore has no working connection to this device.",
        "The device transport opened, but the lockdownd connection failed.":
            "SideStore reached this device, but the connection to iOS failed.",
        "Device service discovery through RSD failed.":
            "SideStore reached this device, but could not find the iOS services it needs.",
        "The requested RSD device service could not be connected.":
            "SideStore reached this device, but could not open an iOS service it needs.",
        "The device connection opened, but the UniqueDeviceID request failed.":
            "SideStore reached this device, but could not read its device ID.",
        "Pairing parsing, validation, or a concrete device trust check failed.":
            "The pairing file could not be read, or this device does not accept it.",
        "SideStore could not start because the authoritative host container is unavailable.":
            "SideStore could not start because the data folder of this app is not available.",
        "Reopen LiveContainer and check that it can access its shared App Group container. Keep existing data intact and copy diagnostics if the host container is still unavailable.":
            "Close this app completely and open it again. Do not delete any data. If this continues, tap Copy Diagnostics.",
        "The embedded LiveProcess extension is missing or unavailable.":
            "The part of this app that runs SideStore is missing or not available.",
        "The combined app could not find its embedded LiveProcess extension. Confirm that the installed app is the combined LiveContainer + SideStore package; do not reset SideStore or guest data. Copy diagnostics if it continues.":
            "Check that the installed app is the one with LiveContainer and SideStore together, and that it was installed with its extensions. Do not reset SideStore or delete any data. If this continues, tap Copy Diagnostics.",
        "The embedded SideStore process could not be launched.":
            "SideStore could not be started inside this app.",
        "starting the LiveProcess extension":
            "starting SideStore",
        "Host container is unavailable":
            "The data folder of this app is not available",
        "Service storage preparation failed":
            "SideStore could not prepare its storage",
        "Embedded service discovery failed":
            "The part of this app that runs SideStore was not found",
        "Embedded service launch did not complete":
            "SideStore did not finish starting",
        "Service startup did not complete":
            "SideStore did not finish starting",
        "Service communication failed":
            "LiveContainer could not reach SideStore inside this app",
        "This startup request was cancelled. No underlying startup cause was confirmed.":
            "The start of SideStore was cancelled. The cause is not known.",
        "The expected startup response did not arrive in time. The exact cause is unknown; this does not prove a database, VPN, or account fault.":
            "SideStore did not answer in time. The exact cause is not known. This does not mean that your database, VPN or account has a problem.",
        "The startup response could not be validated. Its contents were not used to guess a cause.":
            "SideStore answered, but LiveContainer could not read the answer. The cause is not known.",
        "The startup connection was interrupted before readiness could be confirmed.":
            "The connection was interrupted before SideStore was ready.",
        "The service reported that startup is still pending. No terminal cause was reported.":
            "SideStore reported that it is still starting. It gave no reason.",
        "Startup failed at the indicated stage. No more specific safe cause was reported.":
            "SideStore could not start. The exact cause is not known.",
        "Copy Diagnostics to identify the failed stage. Keep existing data; do not reset or reinstall the app based on this result alone.":
            "Close this app completely and open it again. If this continues, tap Copy Diagnostics. Do not reset or reinstall the app, and do not delete any data.",
        "while preparing the app's provisioning data":
            "while preparing the signing files of the app",
        "preparing provisioning data":
            "preparing the signing files",
        "SideStore could not prepare provisioning data for signing.":
            "SideStore could not prepare the signing files for this app.",
        "SideStore could not prepare provisioning data for signing. The exact failed request could not be safely identified.":
            "SideStore could not prepare the signing files for this app. The exact cause is not known.",
        "SideStore could not sign the app locally.":
            "SideStore could not sign the app on this device.",
        "Select the app again so SideStore can rebuild its signed package.":
            "Choose the app again, so that SideStore can prepare it from the start.",
        "The provisioning service returned an invalid response during signing.":
            "SideStore could not read the answer of Apple's developer service.",
        "Copy Diagnostics, including the failed request step and server code. The correct recovery action is not yet known.":
            "It is not known yet what helps here. Tap Copy Diagnostics and report it.",
        "The connection to the provisioning service was interrupted during signing.":
            "The connection to Apple's developer service was interrupted.",
        "The provisioning service did not respond during signing.":
            "Apple's developer service did not answer.",
        "The signing flow could not reach the provisioning service.":
            "SideStore could not reach Apple's developer service.",
        "The provisioning service timed out for this request. Retry once. If it happens again, open Connection Settings.":
            "Check your internet connection and try again once. If it happens again, open Connection Settings.",
        "The provisioning service could not be reached for this request. Retry once. If it happens again, open Connection Settings.":
            "Check your internet connection and try again once. If it happens again, open Connection Settings.",
        "Copy Diagnostics and review the app's signing identity before retrying.":
            "Tap Copy Diagnostics, then check your certificate in Account & Signing before you try again.",
        "Copy Diagnostics and review the selected certificate and provisioning profiles before retrying.":
            "Tap Copy Diagnostics, then check your certificate and profiles in Account & Signing before you try again.",
        "The operation could not start, so the app pipeline did not run.":
            "The action could not start, so nothing was done.",
        "Check the device connection and LocalDevVPN, then start a new attempt. This step did not install anything.":
            "Check that Wi-Fi and your VPN app (LocalDevVPN or WireGuard) are on, then try again. Nothing was installed.",
        "Reload the installed app and its expiration. Nothing was installed, so review a new attempt only after that reload.":
            "Nothing was installed. Reload the app list and check the expiration date before you try again.",
        "Reload the installed app and its expiration. Do not repeat the installation unless a new attempt is actually needed.":
            "Reload the app list and check the app and its expiration date. Install it again only if that is needed.",
        "SideStore did not start the installation, so no installation result exists to confirm.":
            "SideStore did not start the installation, so nothing was installed.",
        "Reload installed app status and verify the device before starting another mutation. Do not repeat this operation until its state is known.":
            "First reload the app list and check the app on this device. Do not repeat this action before you know what happened.",
        "The staged IPA reference is invalid. Select the file again.":
            "The chosen IPA is no longer available. Choose it again.",
        "The staged IPA is no longer available. Select it again.":
            "The chosen IPA is no longer available. Choose it again.",
        "Choose the IPA again so SideStore can stage a fresh copy.":
            "Choose the IPA again. SideStore makes a fresh copy of it before the installation starts.",
        "Choose the IPA again. SideStore will copy it into private shared staging before starting installation.":
            "Choose the IPA again. SideStore makes a fresh copy of it before the installation starts.",
        "Secure file staging is full or unavailable. Finish the pending import and try again.":
            "This file could not be copied. Finish the import that is still open, then try again.",
        "Review the observed profile validity and signing setup before another action. No automatic retry will occur.":
            "Before you go on, check the expiration date of the app, and Account & Signing. Nothing is tried again automatically.",
        "The backend confirmed it stopped. Retry when you are ready to run this action again.":
            "SideStore has stopped this. Tap Retry when you want to start it again.",
        "The backend confirmed it stopped. Retry if you still need to complete this action.":
            "SideStore has stopped this. Tap Retry if you still need it.",
        "The operation session is no longer available, so its device result cannot be confirmed.":
            "SideStore no longer has a record of this action, so its result on this device cannot be confirmed.",
        "SideStore has not confirmed that the device operation stopped. The IPA and operation session were kept; retry cancellation or check device state before another install.":
            "SideStore has not confirmed that the installation stopped. The IPA was kept. Cancel again, or check the app on this device before you install again.",
        "No install session is available to cancel. Keep this screen open and reload operation status.":
            "There is no installation to cancel right now. Keep this screen open and reload the status.",
        "The operation was not confirmed as stopped, so its staged IPA was kept safely. Reconnect before cleanup.":
            "SideStore has not confirmed that the installation stopped, so the IPA was kept. Reload the status before you try again.",
        "SideStore could not confirm that the previous operation stopped. The staged IPA was kept safely.":
            "SideStore could not confirm that the previous action stopped. The IPA was kept.",
        "A previous operation is unresolved. Use the recovery banner at the top of SideStore to resume its status check or reconcile after checking the device.":
            "It is not clear yet how a previous action ended. In the notice at the top of SideStore, check it again or confirm that you checked this device.",
        "A previous request has an unresolved result. Inspect it in the recovery banner before repeating the action.":
            "It is not clear yet how a previous request ended. Check it in the notice at the top of SideStore before you try again.",
        "The recovery record cannot be read. Use the recovery banner after checking the device before starting another operation.":
            "SideStore cannot read how a previous action ended. Check this device first. Then confirm that in the notice at the top of SideStore, before you start something new.",
        "The readback shows this operation completed. Do not run it again.":
            "SideStore reports that this action is complete. Do not run it again.",
        "The readback shows this operation ended and the backend is settled. Verify the app, then start a new attempt if needed.":
            "SideStore reports that this action has ended. Check the app, then start again if needed.",
        "The readback could not prove the operation ended. It may still be running, so Retry remains closed.":
            "SideStore could not confirm that this action has ended. It may still be running, so you cannot try again yet.",
        "No authoritative result was retained.":
            "There is no reliable record of the result.",
        "The service prepared an operation but did not confirm dispatch. Check the device before clearing this hold.":
            "SideStore had prepared this, but did not confirm that it started. Check this device before you go on.",
        "SideStore rejected the reconciliation request. The hold may already be cleared; reload status before trying again.":
            "SideStore did not accept this confirmation. The notice may already be closed. Reload the status before you try again.",
        "SideStore rejected the refresh reconciliation. The hold may already be cleared; reload status before trying again.":
            "SideStore did not accept this confirmation. The notice may already be closed. Reload the status before you try again.",
        "The previous request was reconciled.":
            "The previous request is closed.",
        "The remote certificate may exist, but local storage was not verified. Check before trying again.":
            "Apple may already have created this certificate, but it may not be saved on this device. Check this before you try again.",
        "The service verified the requested result. The matching terminal record can be acknowledged.":
            "SideStore confirmed that this request was successful.",
        "The service did not observe the requested result. Check the account or device before clearing this hold.":
            "SideStore did not find the expected result. Check your account or this device before you close this notice.",
        "The service could not verify the result. Check the account or device before clearing this hold.":
            "SideStore could not check the result. Check your account or this device before you close this notice.",
        "The result needs a manual account or device check before the recovery hold can be cleared.":
            "SideStore cannot check this result itself. Check your account or this device before you close this notice.",
        "The service confirms this request was not dispatched. Clear the reservation only after reviewing it.":
            "SideStore confirmed that this request was never sent. Check that this is right before you close this notice.",
        "SideStore prepared the request but did not confirm dispatch. Inspect the result before retrying.":
            "SideStore had prepared this request, but did not confirm that it was sent. Check the result before you try again.",
        "The original reply is unavailable. Inspect the exact request before retrying.":
            "The answer to this request was lost. Check the result before you try again.",
        "LocalDevVPN was unavailable before refresh started.":
            "The refresh could not start because the VPN was off.",
        "Restore LocalDevVPN, then start a new refresh.":
            "Turn on your VPN app (LocalDevVPN or WireGuard), then start a new refresh.",
        "This refresh request belonged to an expired scheduler run and was not started.":
            "This refresh request was too old, so it was not started.",
        "This stale refresh request was not started. Return to Refresh and start a new refresh.":
            "This refresh request was too old, so it was not started. Start a new refresh.",
        "Return to Refresh and start a new refresh. This stale request did not reach SideStore or the device.":
            "Start a new refresh. The old request changed nothing on this device.",
        "Another refresh took the scheduler first. Wait for it to finish, then start Test Refresh again.":
            "Another refresh started first. Wait until it has finished, then start Test Refresh again.",
        "Open Refresh Manager to reconcile the run, then run Test Refresh again. Copy Diagnostics if the result remains missing.":
            "Open Refresh Manager and check this refresh, then start Test Refresh again. If the result is still missing, tap Copy Diagnostics.",
        "SideStore returned without sharing installation results with LiveContainer. Refresh is unconfirmed. Review Refresh history, app expiration, and account status before an explicit retry.":
            "SideStore did not say how the refresh ended, so it is not confirmed. Check the expiration dates, the refresh history and your account before you try again.",
        "LiveContainer received results for a different refresh attempt. This attempt could not be verified. Review Refresh history and app expiration; explicitly retry only after the previous attempt finishes.":
            "SideStore reported the result of a different refresh, so this one is not confirmed. Check the refresh history and the expiration dates. Try again only after the previous refresh has finished.",
        "SideStore returned no app installation results. No successful refresh was confirmed. Review eligible apps, account status, and Refresh history before an explicit retry.":
            "SideStore did not report a result for any app, so no refresh is confirmed. Check your apps, your account and the refresh history before you try again.",
        "The refresh could not verify the installed host profile because its handoff record or baseline is incomplete. Review Refresh history and app expiration before retrying.":
            "The refresh of LiveContainer itself could not be confirmed, because its record is incomplete. Check the refresh history and the expiration dates before you try again.",
        "Refresh was interrupted before its terminal result was recorded.":
            "The refresh was interrupted before its result was saved.",
        "Check the device before starting another refresh. If SideStore reports an unresolved refresh, reconcile it from the recovery banner.":
            "Check your apps on this device before you start another refresh. If the notice “A previous refresh may still be running” appears, confirm there that you checked.",
        "The monitoring window ended before a confirmed result. The refresh may still be running; nothing is confirmed.":
            "This took too long, so this screen stopped watching. The refresh may still be running. Nothing is confirmed yet.",
        "If a change was already dispatched, the result will be unconfirmed and must be verified before retrying.":
            "If something was already sent to this device, the result stays unclear. Check your apps before you try again.",
        "The service lost its refresh owner after the wait limit. Check the device before clearing the hold.":
            "SideStore lost track of this refresh. Check your apps on this device before you go on.",
        "Your device check was acknowledged. No installation was repeated and renewal was not marked verified. Start a separate manual refresh only if needed. Automatic refresh remains paused until a new manual refresh is verified.":
            "Your check was saved. Nothing was installed again, and this does not count as a renewal. Automatic refresh stays paused until a new refresh that you start is confirmed.",
        "Expiration observation is stale":
            "Expiration date may be outdated",
        "Open Account & Signing and start a new sign-in. SideStore will reconcile the current account before proceeding.":
            "Open Account & Signing and sign in again. SideStore checks the current account first.",
        "Reload Account & Signing to reconcile local storage before starting another sign-in. Keep existing account data and copy Diagnostics if this continues.":
            "Reload Account & Signing before you sign in again. Do not delete any data. If this continues, tap Copy Diagnostics.",
        "Reload Account & Signing to reconcile which Apple account is active before continuing. Do not assume Sign Out completed.":
            "Reload Account & Signing to see which Apple account is active. You may still be signed in.",
        "SideStore could not confirm the Sign Out outcome. Reload Account & Signing to reconcile which Apple account is active before continuing.":
            "SideStore could not confirm that you are signed out. Reload Account & Signing to see which Apple account is active.",
        "Retry (retryability unknown)":
            "Try Again (may not help)",
        "Try Catalog Again (retryability unknown)":
            "Load Again (may not help)",
        "Try Source Add Again (retryability unknown)":
            "Add the Source Again (may not help)",
''',
            r'''        // The refresh history can still hold what earlier versions wrote.
        "iOS ended the background execution window; refresh was not verified.":
            "iOS stopped this refresh before it was finished.",
        "No verified refresh for the expected deadline. The task may have been delayed, failed, or never launched.":
            "No refresh was confirmed by the chosen time. iOS may not have started it, or it did not work.",
        "Refresh was interrupted when LiveContainer closed before its result was recorded.":
            "LiveContainer closed while this refresh was running, so its result is not known. Check your apps and their expiration dates.",
''',
            r'''        // Automatic refresh, the result of a refresh, and what to do then.
        "The previous refresh result is uncertain. Automatic retries are paused. Review app status and expiration before explicitly retrying.":
            "No refresh can start until you have checked your apps.",
        "Checking SideStore refresh requirements. Success is not yet confirmed.":
            "You get another message as soon as the result is known.",
        "Refresh awaiting verification":
            "LiveContainer has to be opened again",
        "A host replacement is still pending. Reopen LiveContainer and check the installed profile before retrying.":
            "LiveContainer itself was refreshed. Close it completely and open it again, so that its new expiration date can be checked.",
        "Host refresh awaiting verification":
            "LiveContainer has to be opened again",
        "Reopen LiveContainer to check that its installed profile renewed.":
            "LiveContainer itself was refreshed. Close it completely and open it again, so that its new expiration date can be checked.",
        "host_handoff_awaiting_relaunch":
            "LiveContainer itself was refreshed. Close it completely and open it again, so that its new expiration date can be checked.",
        "LiveContainer refreshed its installed profile, but the new one could not be confirmed until you relaunch. Relaunch to finish verifying it.":
            "LiveContainer itself was refreshed. Close it completely and open it again, so that its new expiration date can be checked.",
        "LiveContainer could not read its previous installed profile, so a background refresh cannot be confirmed as having renewed it. Open Refresh History for details.":
            "LiveContainer could not compare its old and new expiration date, so its own refresh is not confirmed.",
        "LiveContainer refreshed, but its installed profile has not advanced yet. Relaunch LiveContainer, then check Refresh History.":
            "LiveContainer still has its old expiration date. Close it completely, open it again and look at the date.",
        "The installed host profile did not advance after replacement. Retry manually; no success was recorded.":
            "LiveContainer still has its old expiration date, so it was not refreshed. Tap Refresh All to try again.",
        "iOS did not register every background refresh task, so refreshes will not run on their own. Manual Refresh All still works.":
            "iOS did not allow background work for this installation, so nothing is refreshed by itself. Refresh All still works.",
        "iOS did not register every background task. Manual refresh remains available.":
            "iOS did not allow background work for this installation, so nothing is refreshed by itself. Refresh All still works.",
        "iOS would not accept the next scheduled background refresh. Refresh All still works now; check Settings for Background App Refresh.":
            "iOS did not accept the plan for the next refresh. Check in the iOS Settings that Background App Refresh is on for LiveContainer. Refresh All still works.",
        "This installation has missing or ambiguous background task identifiers. Reinstall a corrected build; manual refresh remains available.":
            "This installation cannot refresh by itself. Install LiveContainer again with the file from the project page. Refresh All still works.",
        "This installation is missing the processing or fetch background mode. Manual refresh remains available.":
            "This installation cannot refresh by itself. Install LiveContainer again with the file from the project page. Refresh All still works.",
        "LiveContainer could not open its shared refresh store, so scheduled refresh state is unavailable in this launch. Refresh All still works.":
            "LiveContainer cannot read its refresh plan right now, so nothing is refreshed by itself. Refresh All still works.",
        "A previous installation may already have completed, but its result is unconfirmed. Check the app and its expiration before acknowledging that exact attempt. No new installation has started.":
            "An earlier refresh was cut off, so its result is not known. Check that your apps still open and look at their expiration dates, then confirm that you checked them. Nothing new was started.",
        "The previous refresh record is unavailable. If you have checked the installed app and its expiration, acknowledging this attempt clears the safety lock only. It does not confirm renewal or start another installation. Automatic refresh stays paused until a separate manual refresh is verified.":
            "The record of an earlier refresh is missing. If you checked your apps and their expiration dates, you can confirm that here. Nothing is installed again. Automatic refresh stays paused until a refresh that you start is confirmed.",
        "Profile renewal verified":
            "Refreshed and confirmed",
        "Installed host profile expiration advanced":
            "Refreshed and confirmed",
        "Profile-only renewal verified":
            "Refreshed and confirmed",
        "Installed; expiration unchanged":
            "Installed, but the expiration date is the same",
        "Renewal not confirmed":
            "Not confirmed",
        "The expected profiles were found on the device, and the effective validity of every attempted target increased. This does not guarantee future app launch or certificate trust.":
            "This device confirmed the new expiration dates.",
        "The installed host profile expiration advanced. Other attempted targets, if any, passed profile-store verification. This does not establish the host certificate lifetime or guarantee future app launch or certificate trust.":
            "This device confirmed the new expiration dates.",
        "Profile-store expiration advanced while observed profile constraints were kept unchanged. Preservation-mode targets were not re-signed or replaced. This does not verify which profiles the app or its extensions use, future launch, or Keychain access.":
            "This device confirmed the new expiration dates.",
        "Installation was acknowledged and the expected profiles were found, but expiration did not advance for every target. An imported profile may need renewal by its issuer.":
            "The apps were installed, but not every expiration date is later than before.",
        "Installation was acknowledged, but renewed validity could not be confirmed. The operation will not be repeated automatically.":
            "The apps were installed, but their new expiration dates could not be confirmed. Nothing is repeated by itself.",
        "Installation was acknowledged, but the observed profiles or validity did not match the expected result. The operation will not be repeated automatically.":
            "The apps were installed, but the dates on this device are not the expected ones. Nothing is repeated by itself.",
        "Installation was requested, but its result could not be confirmed. The operation will not be repeated automatically. Review device status before another action.":
            "The installation was requested, but its result is not known. Check your apps and their expiration dates first. Nothing is repeated by itself.",
        "The refresh result lacks the evidence needed to confirm renewed validity. Installation is not assumed and the operation will not be repeated automatically.":
            "The result of this refresh could not be confirmed. Nothing is repeated by itself.",
''',
            r'''        DisplayFormat(key: "%@ comes with %lld extension(s), for example a widget or a share button.\n\nIf you do not need them, tap Remove All. The app itself is still installed.\n\nTo keep them, tap one of the Keep All buttons. Keep All (Register Each Extension) needs one App ID for each of them, and a free Apple account gets only 10 App IDs in 7 days. The other button lets them share the App ID of the app. This is experimental and does not work with every extension.", regex: try? NSRegularExpression(pattern: "^(.+?)\\ contains\\ ([0-9]+)\\ extension\\(s\\)\\.\\ Experimental\\ ReuseMain\\ is\\ for\\ ordinary\\ apps\\ only,\\ not\\ host\\ self\\-install\\ or\\ self\\-refresh\\.\\ If\\ all\\ [0-9]+\\ extensions\\ pass\\ compatibility\\ checks,\\ ReuseMain\\ may\\ avoid\\ up\\ to\\ [0-9]+\\ additional\\ App\\ IDs\\.\\ If\\ any\\ extension\\ fails,\\ this\\ version\\ uses\\ separate\\ profiles\\ for\\ all\\ [0-9]+\\ extensions,\\ avoiding\\ 0\\ additional\\ App\\ IDs\\.\\ Existing\\ App\\ IDs\\ may\\ already\\ be\\ registered;\\ these\\ are\\ estimates,\\ not\\ measured\\ savings\\.\\ Separate\\ profiles\\ require\\ confirmation\\.\\ Extension\\ behavior\\ still\\ needs\\ device\\ validation\\.\\ You\\ can\\ also\\ register\\ each\\ extension\\ or\\ choose\\ which\\ to\\ remove\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [false, true]),
        DisplayFormat(key: "• %@: %@", regex: try? NSRegularExpression(pattern: "^•\\ ([A-Za-z0-9._-]+|\\[unrecognized\\ extension\\ identifier\\]):\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, true], integerArguments: [false, false]),
        DisplayFormat(key: "%@; %@", regex: try? NSRegularExpression(pattern: "^(extension\\ identifier\\ is\\ outside\\ its\\ container|main\\ signing\\ identity\\ is\\ unavailable|extension\\ application\\ identifier\\ does\\ not\\ match|debug\\ capability\\ differs|keychain\\ groups\\ differ|app\\ groups\\ differ|required\\ capabilities\\ differ|main\\ profile\\ has\\ expired|custom\\ entitlement\\ overrides\\ require\\ separate\\ profiles|compatibility\\ could\\ not\\ be\\ established);\\ (.+?)$", options: [.dotMatchesLineSeparators]), localizeArguments: [true, true], integerArguments: [false, false]),
        DisplayFormat(key: "Each of the %lld extension(s) gets its own App ID instead. This can use up to %lld App ID(s). Nothing is removed. If you cancel, nothing is installed.", regex: try? NSRegularExpression(pattern: "^This\\ version\\ falls\\ back\\ as\\ a\\ group:\\ all\\ ([0-9]+)\\ extensions\\ stay\\ installed\\ and\\ use\\ separate\\ profiles\\.\\ This\\ fallback\\ avoids\\ 0\\ additional\\ App\\ IDs\\ and\\ may\\ require\\ up\\ to\\ ([0-9]+)\\ separate\\ App\\ IDs\\ \\(some\\ may\\ already\\ exist\\)\\.\\ No\\ extension\\ is\\ removed\\ and\\ no\\ required\\ capability\\ is\\ discarded\\.\\ Continue\\ with\\ separate\\ provisioning\\?$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [true, true]),
''',
            r'''        DisplayFormat(key: "This device is running iOS %@, but %@ requires iOS %@ or later.", regex: try? NSRegularExpression(pattern: "^This\\ device\\ is\\ running\\ iOS\\ (.+?),\\ but\\ (.+?)\\ requires\\ iOS\\ (.+?)\\ or\\ later\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false, false], integerArguments: [false, false, false]),
        DisplayFormat(key: "This device is running iOS %@, but %@ requires iOS %@ or earlier.", regex: try? NSRegularExpression(pattern: "^This\\ device\\ is\\ running\\ iOS\\ (.+?),\\ but\\ (.+?)\\ requires\\ iOS\\ (.+?)\\ or\\ earlier\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false, false], integerArguments: [false, false, false]),
        DisplayFormat(key: "This device is running iOS %@, but %@ does not support iOS %@.", regex: try? NSRegularExpression(pattern: "^This\\ device\\ is\\ running\\ iOS\\ (.+?),\\ but\\ (.+?)\\ does\\ not\\ support\\ iOS\\ (.+?)\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false, false], integerArguments: [false, false, false]),
''',
            r'''        DisplayFormat(key: "You checked this device yourself after a refresh with an unclear result. This does not prove a renewal, and nothing was installed again.", regex: try? NSRegularExpression(pattern: "^The\\ user\\ (?:checked\\ device\\ status\\ for\\ marked\\ run\\ [^\\ ]+,\\ but\\ its\\ terminal\\ record\\ was\\ unavailable|acknowledged\\ marked\\ run\\ [^\\ ]+\\ after\\ checking\\ device\\ status)\\.\\ This\\ is\\ not\\ verified\\ renewal;\\ no\\ installation\\ was\\ repeated\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [], integerArguments: []),
''',
            r'''        DisplayFormat(key: "This device confirmed the new expiration dates. Apps that were open were left out: %lld.", regex: try? NSRegularExpression(pattern: "^Profile\\ renewal\\ was\\ verified\\ for\\ the\\ attempted\\ targets;\\ (\\d+)\\ running\\ app\\(s\\)\\ were\\ skipped\\.\\ Future\\ launch\\ and\\ certificate\\ trust\\ are\\ not\\ guaranteed\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
''',
            r'''        DisplayFormat(key: "The refresh hold was cleared after your device check. Recovered run state: %@. No installation was repeated.", regex: try? NSRegularExpression(pattern: "^The\\ refresh\\ hold\\ was\\ cleared\\ after\\ your\\ device\\ check\\.\\ Recovered\\ run\\ state:\\ (.+?)\\.\\ No\\ installation\\ was\\ repeated\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [true], integerArguments: [false]),
''',
            r'''        DisplayFormat(key: "This needs %lld new App IDs.", regex: try? NSRegularExpression(pattern: "^This\\ needs\\ (\\d+)\\ new\\ App\\ IDs\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "Your Apple account has %lld left.", regex: try? NSRegularExpression(pattern: "^Your\\ Apple\\ account\\ has\\ (\\d+)\\ left\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "Your Apple account has at most %lld left.", regex: try? NSRegularExpression(pattern: "^Your\\ Apple\\ account\\ has\\ at\\ most\\ (\\d+)\\ left\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "Not enough App IDs: %lld needed, %lld left. With a free Apple account, each one is free again after 7 days.", regex: try? NSRegularExpression(pattern: "^Not\\ enough\\ App\\ IDs:\\ (\\d+)\\ needed,\\ (\\d+)\\ left\\.\\ With\\ a\\ free\\ Apple\\ account,\\ each\\ one\\ is\\ free\\ again\\ after\\ 7\\ days\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [true, true]),
        DisplayFormat(key: "Active apps: %lld of %lld", regex: try? NSRegularExpression(pattern: "^Active\\ apps:\\ (\\d+)\\ of\\ (\\d+)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false, false], integerArguments: [true, true]),
        DisplayFormat(key: "Active apps: %lld", regex: try? NSRegularExpression(pattern: "^Active\\ apps:\\ (\\d+)$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [true]),
        DisplayFormat(key: "%@ may be from an earlier version", regex: try? NSRegularExpression(pattern: "^(LiveContainer\\d)\\ may\\ be\\ from\\ an\\ earlier\\ version$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Open %@ once", regex: try? NSRegularExpression(pattern: "^Open\\ (LiveContainer\\d)\\ once$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Look at %@ in Settings, under Multiple LiveContainers. A copy from an earlier version can disturb automatic refresh.", regex: try? NSRegularExpression(pattern: "^Look\\ at\\ (LiveContainer\\d)\\ in\\ Settings,\\ under\\ Multiple\\ LiveContainers\\.\\ A\\ copy\\ from\\ an\\ earlier\\ version\\ can\\ disturb\\ automatic\\ refresh\\.$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Move %@ earlier", regex: try? NSRegularExpression(pattern: "^Move\\ (.+?)\\ earlier$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
        DisplayFormat(key: "Move %@ later", regex: try? NSRegularExpression(pattern: "^Move\\ (.+?)\\ later$", options: [.dotMatchesLineSeparators]), localizeArguments: [false], integerArguments: [false]),
''',
            r'''        // V3_PLAIN_SIGN_IN_V1: a sign-in, the storage that LiveContainer and SideStore share, and sources.
        "Apple authentication succeeded, but the local credential save could not be confirmed.":
            "Apple accepted the sign-in, but it is not known whether it was saved on this device.",
        "Apple authentication succeeded, but the sign-in credentials could not be saved on this device.":
            "Apple accepted the sign-in, but it could not be saved on this device.",
        "Authentication succeeded, but SideStore could not confirm that account and team activation was saved.":
            "Apple accepted the sign-in, but SideStore could not confirm that your account was saved.",
        "Authentication succeeded, but provisioning could not save the account or certificate on this device.":
            "Apple accepted the sign-in, but the account or the certificate could not be saved on this device.",
        "Reload Account & Signing before continuing. Keep the authenticated account and certificate; do not repeat Apple resource creation to repair local storage.":
            "Reload Account & Signing before you go on. Stay signed in, and do not create a new certificate.",
        "SideStore cannot safely accept another state-changing request yet.":
            "SideStore is still busy with earlier requests.",
        "SideStore could not start sign-in because it cannot safely reserve a response slot yet.":
            "The sign-in could not start, because SideStore is still busy with earlier requests.",
        "SideStore could not start the provisioning retry because it could not reserve a safe response slot.":
            "This could not start, because SideStore is still busy with earlier requests.",
        "Wait for SideStore to release earlier request results, reload status, then try again.":
            "Wait a moment, reload the status, then try again.",
        "Wait for SideStore to release earlier request results, check the current state, then retry this action.":
            "Wait a moment and check what has already changed, then try again.",
        "Wait for SideStore to release earlier request results, reload account status, then try again. No Apple credentials were submitted.":
            "Nothing was sent to Apple. Wait a moment, reload the status, then try again.",
        "SideStore did not start this sign-in attempt, so Apple authentication was not submitted.":
            "SideStore did not start this sign-in, so nothing was sent to Apple.",
        "Resolve the displayed prerequisite, then start sign-in again.":
            "Wait a moment, then start the sign-in again. If this continues, close LiveContainer completely and open it again.",
        "SideStore did not start the provisioning retry; the saved authentication session was not changed by this request.":
            "SideStore did not start this step. Your sign-in was not changed by it.",
        "Retry provisioning when the displayed prerequisite is ready.":
            "Wait a moment, then try this step again.",
        "SideStore could not encode its service response.":
            "SideStore could not send its answer to LiveContainer.",
        "SideStore could not encode the response for this request.":
            "SideStore could not send its answer to LiveContainer.",
        "Copy Diagnostics and report that the service could not encode its response. Repeating the same request will not help.":
            "Trying again will not help. Tap Copy Diagnostics and report this problem.",
        "Copy Diagnostics and report that the service reply exceeded the transfer limit. Repeating the same request will fail again.":
            "Trying again will not help. Tap Copy Diagnostics and report this problem.",
        "Copy Diagnostics and report the service reply-encoding failure. Repeating the same request will not fix it.":
            "Trying again will not help. Tap Copy Diagnostics and report this problem.",
        "The same request cannot fix this reply-encoding failure. Copy Diagnostics and report that the service could not encode its response.":
            "Trying again will not help. Tap Copy Diagnostics and report this problem.",
        "The service reply exceeded the transfer limit. Copy Diagnostics and report this response-size issue; repeating the same request will fail again.":
            "Trying again will not help. Tap Copy Diagnostics and report this problem.",
        "SideStore produced a response that is too large to transfer.":
            "The answer of SideStore is too large for LiveContainer.",
        "The connection to the embedded SideStore service was interrupted or unavailable.":
            "LiveContainer lost the connection to SideStore, or could not make one.",
        "The SideStore process has not finished preparing its service.":
            "SideStore has not finished starting yet.",
        "Check available storage and access to LiveContainer's shared App Group container. Keep existing data intact and copy diagnostics if preparation still fails.":
            "Check that this device has free storage, then open LiveContainer again. Do not delete any data. If this continues, tap Copy Diagnostics.",
        "LiveContainer could not create access to its internal shared SideStore folder. Check that the App Group container is available; copy diagnostics if the folder still cannot be accessed.":
            "LiveContainer could not open the folder that it shares with SideStore. Close LiveContainer completely and open it again. If this continues, tap Copy Diagnostics.",
        "LiveContainer could not open the shared store that its refresh state and the embedded SideStore service both use.":
            "LiveContainer could not open the storage that it shares with SideStore.",
        "SideStore could not start because its data bookmark could not be created.":
            "SideStore could not start, because LiveContainer could not open its data folder for it.",
        "Keep changes paused. Check that the combined app can access its shared App Group; copy Diagnostics for support. Clearing a record cannot repair unavailable storage.":
            "Do not install or refresh anything now. Close LiveContainer completely and open it again. If this continues, tap Copy Diagnostics and report this problem.",
        "Your response could not be delivered to the embedded service through the secure channel, so it was never sent to Apple. This is not an authentication failure.":
            "Your answer could not be passed on to SideStore, so it was never sent to Apple. Your password or code is not the problem.",
        "Your response never left this device, so no Apple password was sent. Re-sign or reinstall LiveContainer so its embedded service shares the app's secure storage group, then submit the response again.":
            "Nothing left this device. Install LiveContainer again over the present one, with the tool you used before. Do not delete it first. Then sign in again.",
        "Reload the source catalog. If it continues, copy the safe diagnostics.":
            "Reload the source. If this continues, tap Copy Diagnostics.",
        "Reload the catalog. If it continues, copy the safe diagnostics.":
            "Reload the list of apps. If this continues, tap Copy Diagnostics.",
        "SideStore returned an unreadable response while loading the source catalog.":
            "LiveContainer could not read SideStore's answer about this source.",
        "The SideStore service did not answer while loading this source catalog.":
            "SideStore did not answer while it was loading this source.",
        "The SideStore service is not ready to load this source yet.":
            "SideStore is not ready to load this source yet.",
        "The connection to the SideStore service was interrupted while loading the source.":
            "The connection to SideStore broke off while this source was loading.",
        "Wait for the SideStore service to become available, then reload the source.":
            "Wait a moment until SideStore is ready, then reload the source.",
        "SideStore could not update its own known-source safety list.":
            "SideStore could not load its own list of known sources.",
        "SideStore could not read its own known-source safety list.":
            "SideStore could not read its own list of known sources.",
        "Check the network, then retry from Sources. This error came from SideStore's known-source safety list, not the URL you entered.":
            "The address you entered is not the problem. Check your internet connection, then try again under Sources.",
        "Try again later. If SideStore keeps receiving unreadable safety-list data, copy Diagnostics and report it.":
            "Try again later. If this continues, tap Copy Diagnostics and report this problem.",
        "The configured Anisette server returned an unsuccessful response.":
            "The Anisette server answered with an error.",
        "Choose another configured Anisette server or report that its response could not be read.":
            "Choose another Anisette server. SideStore cannot read the answer of this one.",
        "The exact Anisette synchronization cause could not be safely identified. Check the configured server and copy Diagnostics.":
            "The exact cause is not known. Check your Anisette server. If this continues, tap Copy Diagnostics.",
        "Open Certificates and review the active certificate and provisioning profile.":
            "Open Certificates and check which certificate is in use.",
        "A required provisioning profile is not available for this app.":
            "Apple's permission file for this app is missing.",
        "The requested provisioning profile was unavailable. Keep the diagnostics before trying the install again.":
            "Try the installation again. If this continues, tap Copy Diagnostics.",
        "Apps with extensions may need multiple App IDs. Check App IDs for the selected team and retry when capacity is available. Repeating the install immediately or changing certificates will not free an App ID slot.":
            "An app with extensions can need several App IDs. With a free Apple account, each one is free again after 7 days. Trying again at once or changing certificates does not help.",
        "Check the network used by this request, then retry when the connection is stable. If a device operation still fails, run Connection Check.":
            "Check your internet connection, then try again. If this continues, run Connection Check.",
        "SideStore could not complete account authentication.":
            "SideStore could not finish the sign-in.",
        "Apple sign-in succeeded, but device provisioning did not complete.":
            "You are signed in, but this device is not completely set up yet.",
        "The sign-in attempt did not complete. SideStore reports authentication, but device provisioning is incomplete.":
            "This sign-in did not finish. You are signed in, but this device is not completely set up yet.",
        "The sign-in attempt timed out. SideStore reports authentication, but device provisioning is incomplete.":
            "This sign-in took too long. You are signed in, but this device is not completely set up yet.",
        "The sign-in attempt was cancelled. SideStore reports authentication, but device provisioning is incomplete.":
            "This sign-in was cancelled. You are signed in, but this device is not completely set up yet.",
        "The sign-in result remains unconfirmed. SideStore reports authentication, but device provisioning is incomplete.":
            "The result of this sign-in is not confirmed. You are signed in, but this device is not completely set up yet.",
        "The verification session expired. SideStore reports authentication, but device provisioning is incomplete.":
            "The time for the verification code is over. You are signed in, but this device is not completely set up yet.",
        "Apple ID sign-in succeeded, but provisioning did not finish before the session timed out.":
            "You are signed in, but setting up this device took too long.",
        "Apple ID signed in successfully. SideStore is still finishing provisioning.":
            "You are signed in. SideStore is still setting up this device.",
        "SideStore could not confirm the provisioning result.":
            "SideStore could not confirm that this device is completely set up.",
        "Apple ID is signed in, but SideStore could not confirm the provisioning result.":
            "You are signed in, but SideStore could not confirm that this device is completely set up.",
        "Another sign-in or provisioning attempt is already active.":
            "Another sign-in is already running.",
        "Another sign-in or provisioning attempt is still active. Wait for it to finish, then reload status before retrying provisioning.":
            "Another sign-in is already running. Wait until it has finished, then reload the status.",
        "Another sign-in or provisioning attempt is already active. Reload status after it finishes before retrying.":
            "Another sign-in is already running. Wait until it has finished, then reload the status.",
        "Another sign-in or provisioning attempt is still active. Wait for it to finish, then reload status.":
            "Another sign-in is already running. Wait until it has finished, then reload the status.",
        "Another Apple sign-in session is active. This request could not be matched to it. Wait for it to finish, then reload status.":
            "Another sign-in is already running. Wait until it has finished, then reload the status.",
        "another sign-in session is active. This request could not be matched to it. Wait for it to finish, then reload status.":
            "Another sign-in is already running. Wait until it has finished, then reload the status.",
        "Apple ID is signed in, but another sign-in session is active. This request could not be matched to it. Wait for it to finish, then reload status.":
            "You are signed in, but another sign-in is running. Wait until it has finished, then reload the status.",
        "Apple ID is signed in. Another sign-in or provisioning session is active; wait for it to finish before starting another account action.":
            "You are signed in, but another sign-in is running. Wait until it has finished, then reload the status.",
        "SideStore could not confirm the sign-in result. Cancel the unconfirmed session before starting another attempt.":
            "It is not known whether this sign-in worked. Cancel it before you start another one.",
        "SideStore confirmed account status but could not confirm whether this sign-in attempt finished. Cancel the unconfirmed session before starting another attempt.":
            "It is not known whether this sign-in worked. Cancel it before you start another one.",
        "Apple ID is signed in, but SideStore could not confirm the current verification or provisioning response. Cancel the unconfirmed session before starting another attempt.":
            "You are signed in, but the last step is not confirmed. Cancel this sign-in before you start another one.",
        "Cancel the unconfirmed sign-in before retrying provisioning.":
            "First cancel the sign-in whose result is not confirmed.",
        "SideStore no longer has the active sign-in session.":
            "This sign-in is no longer open.",
        "SideStore no longer has the active sign-in session. The current account and provisioning state could not be confirmed. Reload status before continuing.":
            "This sign-in is no longer open, and it is not known whether you are signed in. Reload the status before you go on.",
        "SideStore no longer has the active sign-in session and could not confirm the account state. Reload status before starting a new sign-in.":
            "This sign-in is no longer open, and it is not known whether you are signed in. Reload the status before you go on.",
        "The saved provisioning session is no longer available. Open Account & Signing to sign in again before retrying setup.":
            "Your sign-in is no longer saved. Sign in again with the same Apple ID, so that this device can be set up.",
        "The saved provisioning session is no longer available. Open Account & Signing to reauthenticate before retrying setup.":
            "Your sign-in is no longer saved. Sign in again with the same Apple ID, so that this device can be set up.",
        "Apple ID is signed in, but the saved provisioning session is unavailable. Open Account & Signing to sign in again before retrying setup.":
            "Your sign-in is no longer saved. Sign in again with the same Apple ID, so that this device can be set up.",
        "Apple ID is signed in, but the saved provisioning session is unavailable. Sign in again with the same Apple ID to finish setup.":
            "Your sign-in is no longer saved. Sign in again with the same Apple ID, so that this device can be set up.",
        "Signed in successfully, but SideStore could not reuse the saved Apple session to retry provisioning. Sign in again with this Apple ID before retrying setup.":
            "Your sign-in is no longer saved. Sign in again with the same Apple ID, so that this device can be set up.",
        "Retry Provisioning could not be confirmed. Your last confirmed state is still signed in. Reload status, then try again.":
            "The last known state is that you are signed in. Reload the status, then try again.",
        "The provisioning retry could not be started, and SideStore could not confirm the account state. Check Account & Signing, then reload status.":
            "This could not start, and it is not known whether you are signed in. Check Account & Signing, then reload the status.",
''',
            # A message of several sentences, each on its own line: a format could take the end of one and the
            # next line together for a name.
            r'''        // Lines that all have their own words are sentences of their own. A format could take the end of one and
        // the next line together for a name, and then nothing was left to show.
        if value.contains("\n") {
            let lines = value.components(separatedBy: "\n").map {
                translatedProse($0, language: language, bundle: bundle, depth: depth + 1)
            }
            if !lines.contains(where: { $0 == nil }) { return lines.compactMap { $0 }.joined(separator: "\n") }
        }
''',
        ]
        for addition in additions:
            assert source.count(addition) == 1, addition
            source = source.replace(addition, '', 1)
        # The step of the temporary trace is for the copied diagnostics. Without words of its own it was shown
        # as "Some details are unavailable", so the screen leaves it out.
        for line in ('translatedProse(withoutDiagnostics(value), language: language, bundle: bundle, depth: 0)',
                     '''    /// The step of a temporary trace belongs to the copied diagnostics. On the screen it was a line without words.
    private static func withoutDiagnostics(_ value: String) -> String {
        guard value.contains("DEBUG TEMPORARY ") else { return value }
        return value.components(separatedBy: "\\n").filter { !$0.hasPrefix("DEBUG TEMPORARY ") }.joined(separator: "\\n")
    }
'''):
            assert source.count(line) == 1, line
            source = source.replace(line, line.replace('withoutDiagnostics(value)', 'value') if line.startswith('translated') else '', 1)
        # Three sentences with a value in them have plainer words. What they match is the same.
        for words, known in PLAIN_SENTENCES.items():
            assert source.count('DisplayFormat(key: ' + json.dumps(words) + ', ') == 1, words
            source = source.replace('DisplayFormat(key: ' + json.dumps(words) + ', ', 'DisplayFormat(key: ' + json.dumps(known) + ', ', 1)
        # One sentence moved, unchanged, behind the messages that may end with it: the first
        # format that fits is used, and there it took "The retry could not start, ..." apart.
        moved = re.search(r'        DisplayFormat\(key: "The %@ request was cancelled\. [^\n]*\n', source).group()
        why = '        // After the messages above: they may end with this one, and the first pattern that fits is used.\n'
        before = '        DisplayFormat(key: "The network connection was lost during %@.", '
        assert source.count(why + moved) == source.count(moved) == source.count(before) == 1
        return source.replace(why + moved, '', 1).replace(before, moved + before, 1)
    renderer = normalize_russian_renderer(s['localization'][s['localization'].index('enum V3Localization {'):])
    baseline_renderer = old['localization'][old['localization'].index('enum V3Localization {'):]
    assert renderer == baseline_renderer
    assert normalize_russian_renderer(s['localization'].replace(
        'guard depth < 8 else { return nil }', 'guard depth < 9 else { return nil }', 1)
        [s['localization'].index('enum V3Localization {'):]) != baseline_renderer
    for anchor in ['enum V3Localization {', 'extension V3Localization {', 'struct V3DisplayMessage: LocalizedError, @unchecked Sendable {']:
        # Two separate V3Localization extensions exist; compare full suffix below.
        if anchor != 'extension V3Localization {':
            assert g.block(renderer, anchor) == g.block(old['localization'], anchor)
    assert renderer == baseline_renderer
    for anchor in ['private func setupRow(', 'private func rowContent(']:
        assert 'title: V3SetupTitle' in g.block(view, anchor)
    content = g.block(view, 'private func rowContent(')
    assert 'Text(verbatim: title.localized(language: .resolve(dateLocale.identifier)))' in content
    assert '.accessibilityLabel(V3Localization.format("%@, %@", title.localized(language: .resolve(dateLocale.identifier))' in content
    assert 'if state.detailIsOpaque { Text(state.detail) }' in content
    assert 'else { V3LocalizedText(state.detail.isEmpty ? stateLabel(state.state) : state.detail) }' in content
    assert 'V3LocalizedText(setup.verificationGuidance)' in view
    title_type = g.block(s['localization'], g.TITLE_ANCHOR)
    assert 'let value = V3Localization.string(rawValue, language: language, bundle: bundle)' in title_type
    assert 'if !value.isEmpty { return value }' in title_type
    assert 'let english = V3Localization.string(rawValue, language: .english, bundle: bundle)' in title_type
    assert 'return english.isEmpty ? rawValue : english' in title_type
    catalog, baseline_catalog = json.loads(s['catalog']), json.loads(old['catalog'])
    added = set(catalog['strings']) - set(baseline_catalog['strings'])
    # Only these fixed local messages may extend this catalog; never arbitrary error text.
    identity_keys = set(['The saved remote provider identity is invalid. It was not replaced.', 'The saved remote provider identity could not be verified in protected storage.', 'The active account or remote provider identity changed during this request.', 'This saved session needs one manual sign-in to confirm its provider identity.', 'Keep the saved identity unchanged and copy Diagnostics before retrying.', 'Open Account & Signing and sign in again. The local pairing file and certificates are kept.'])
    identity_producers = g.block(s['identity_diagnostics'], 'static func remoteIdentityMessage(') + g.block(s['identity_diagnostics'], 'static func remoteIdentityRecovery(')
    assert set(re.findall(r'return "([^"]+)"', identity_producers)) == identity_keys
    owned_oda_keys = {
        'Built-in On-Device libraries are checked against pinned vendor hashes before use.',
        'Custom On-Device source: HTTPS and an archive checksum are required. A supplied checksum does not verify who published the libraries.',
        'On-Device is unavailable for this sequence: its configured source must use HTTPS without embedded credentials or a URL fragment.',
        'On-Device is unavailable for this sequence because its private storage is unavailable.',
    }
    owned_notice = g.block(s['ui'], 'private var ownedODASourceNotice: String? {')
    assert set(re.findall(r'return "([^"]+)"', owned_notice)) == owned_oda_keys
    assert 'default: return nil' in owned_notice
    # Startup outcomes own exactly fourteen diagnostic strings. Bind the allowlist to the
    # actual finite producers, not to whatever happens to appear in the catalog.
    startup_messages = {
        'SideStore stopped startup because its private data layout could not be verified.',
        'SideStore stopped startup because conflicting saved data locations were found.',
        'SideStore could not access its required shared storage.',
        'SideStore could not open or prepare its saved database.',
        'SideStore database startup failed before readiness.',
        'SideStore could not read the installed host application bundle.',
        'SideStore could not read the host application provisioning profile.',
        'This build does not recognize the saved database model.',
        'No supported migration path was found for the saved database.',
        'Database migration reported a failure. The saved data state needs review.',
        'SideStore could not save its database changes during startup.',
    }
    startup_recovery = 'Open Operation Logs and copy the startup diagnostics. Keep the existing app and its data; do not delete, reset, or move its database as a workaround.'
    startup_logs_message = 'Service operation logs are unavailable because startup is not complete. Available safe startup diagnostics are shown below.'
    startup_keys = startup_messages | {startup_recovery, startup_logs_message, 'Startup Diagnostics'}
    assert len(startup_keys) == 14
    startup_producer = g.block(s['identity_diagnostics'], 'private var databaseStartupMessage: String? {')
    assert set(re.findall(r'return "([^"]+)"', startup_producer)) == startup_messages
    recovery = g.block(s['identity_diagnostics'], 'public var recovery: String {')
    startup_recovery_producer = g.block(recovery, 'if isTerminalDatabaseStartupFailure {')
    assert set(re.findall(r'return "([^"]+)"', startup_recovery_producer)) == {startup_recovery}
    startup_logs = g.block(s['ui'], 'struct V3LogsView: View {')
    assert 'Section("Startup Diagnostics") {' in startup_logs
    assert 'message = "' + startup_logs_message + '"' in startup_logs
    assert not g.catalog_missing(startup_keys, catalog['strings'])
    # Explicit reviewed card vocabulary, bound to the actual finite producer.
    # Neither arbitrary new source copy nor catalog additions expand this set.
    startup_card_keys = {
        'Copy Diagnostics and ask support to check the installed combined package. Keep the app and its data.',
        "Copy Diagnostics and ask support to check this installation's App Group configuration. Keep the app and its data.",
        'Copy Diagnostics and ask support to review the installed host profile. This does not prove that the account or certificate is invalid.',
        'Copy Diagnostics to identify the failed stage. Keep existing data; do not reset or reinstall the app based on this result alone.',
        'Database layout needs review',
        'Database loading failed',
        'Database migration failed',
        'Database migration reported a failure. The saved data state needs review.',
        'Database model is not recognized',
        'Database save failed',
        'Database selection or preparation failed. This result alone does not identify damaged data or an invalid account.',
        'Database startup failed',
        'Database upgrade path is unavailable',
        'Embedded service discovery failed',
        'Embedded service launch did not complete',
        'Host container is unavailable',
        'Host provisioning profile is unreadable',
        'Installed host bundle is unreadable',
        'Keep every existing copy. Copy Diagnostics; do not rename, merge, or delete database files yourself.',
        'Keep the existing data. Check available device storage and copy Diagnostics; do not clear data to retry.',
        'Keep the original data in place. Copy Diagnostics so support can review a safe upgrade path.',
        'Keep the original database. Copy Diagnostics and the observed startup stage before trying any recovery.',
        'Keep the original database. Copy Diagnostics so support can identify a compatible build; do not assume a downgrade is safe.',
        'No supported migration path was found for the saved database.',
        'Previous data location needs review',
        'Service communication failed',
        'Service startup did not complete',
        'Service storage preparation failed',
        'Shared storage is unavailable',
        'Shared-folder access could not be prepared',
        'SideStore could not access the shared App Group storage required for startup.',
        'SideStore could not read the host application provisioning profile.',
        'SideStore could not read the installed host application bundle.',
        'SideStore could not save its database changes during startup.',
        'Startup failed at the indicated stage. No more specific safe cause was reported.',
        'Startup problem',
        'Startup stopped because conflicting or unsupported database files were found. No database was selected automatically.',
        'Startup stopped because previous private data or a pending shared-storage migration was found.',
        'Stop manual file changes and keep all database files. Copy Diagnostics before another migration attempt.',
        'The expected startup response did not arrive in time. The exact cause is unknown; this does not prove a database, VPN, or account fault.',
        'The saved database did not finish opening or migrating successfully. The exact storage failure is not exposed.',
        'The service reported that startup is still pending. No terminal cause was reported.',
        'The startup connection was interrupted before readiness could be confirmed.',
        'The startup response could not be validated. Its contents were not used to guess a cause.',
        'This build does not recognize the saved database model.',
        'This startup request was cancelled. No underlying startup cause was confirmed.',
    }
    startup_card_producer = g.block(s['ui'], 'struct V3StartupDiagnosis: Equatable {')
    assert set(re.findall(r'(?:title|observation|action) = "([^"]+)"', startup_card_producer)) | {'Startup problem'} == startup_card_keys
    startup_card_view = g.block(s['ui'], 'struct V3StartupDiagnosisCard: View {')
    assert 'V3LocalizedLabel("Startup problem", systemImage:' in startup_card_view
    assert not g.catalog_missing(startup_card_keys, catalog['strings'])
    truth_bytes = (HERE.parent / 'refresh-truth/localization_keys.json').read_bytes()
    # Exact three-copy successor: recover the byte-pinned historical inventory,
    # rather than accepting a new hash or arbitrary additional localized keys.
    historical_truth_bytes = truth_bytes
    for old, new in g.OBSERVED_CONSTRAINT_COPY_REPLACEMENTS.items():
        assert truth_bytes.count(new.encode()) == 1 and old.encode() not in truth_bytes
        historical_truth_bytes = historical_truth_bytes.replace(new.encode(), old.encode())
    assert hashlib.sha256(historical_truth_bytes).hexdigest() == '9b1dcf7a088b3cfce7fef81f1e7d921347bd3efabdd157a443ae249ff7b26430'
    truth_keys = set(json.loads(truth_bytes))
    assert truth_keys == BASELINE_REFRESH_TRUTH_KEYS | g.PRESERVATION_LOCALIZATION_KEYS
    assert not g.catalog_missing({key for key in truth_keys if '%lld' not in key}, catalog['strings'])
    observation_bytes = (root / '.ci/refresh-observations/localization_keys.json').read_bytes()
    assert hashlib.sha256(observation_bytes).hexdigest() == 'b28ff28aacfde5d5b75c01b586527bc8efa5da388d6f1b0923533db49c91c4ec'
    observation_keys = set(json.loads(observation_bytes))
    assert len(observation_keys) == 22
    assert observation_keys - overlay_keys == set(g.LOCAL_REFRESH_REPLACEMENTS)
    assert observation_keys <= overlay_keys | set(g.LOCAL_REFRESH_REPLACEMENTS)
    replacement_bytes = (root / '.ci/legacy-replacement/localization_keys.json').read_bytes()
    assert hashlib.sha256(replacement_bytes).hexdigest() == 'ede98066b4c7f38ad38da1165e5aadeea7c3d0a15105bbe3ed5e52c7974563e3'
    replacement_keys = set(json.loads(replacement_bytes))
    assert len(replacement_keys) == 16 and not g.catalog_missing(replacement_keys, catalog['strings'])
    replacement_source = g.block(s['ui'], 'enum V3LegacyReplacementPolicy {') + g.block(s['ui'], 'struct V3LegacyReplacementAction: View {')
    assert all(json.dumps(key, ensure_ascii=False) in replacement_source for key in replacement_keys)
    # Three sign-in presentation strings only. These are outside the setup
    # inventory; bind this finite addition to the actual summary and disclosure.
    provider_prompt_keys = {
        'Advanced diagnostics',
        'Diagnostic provider sequence is enabled.',
        'Remote Mac is selected automatically for normal sign-in.',
    }
    provider_prompt = g.block(s['ui'], 'struct V3PromptSection: View {')
    provider_summary = g.block(provider_prompt, 'private var providerSelectionSummary: String? {')
    actual_provider_keys = set(re.findall(r'return "([^"]+)"', provider_summary))
    actual_provider_keys.update(re.findall(r'DisclosureGroup\("([^"]+)", isExpanded: \$advancedDiagnosticsExpanded\)', provider_prompt))
    assert actual_provider_keys == provider_prompt_keys
    assert not g.catalog_missing(provider_prompt_keys, catalog['strings'])
    # One finite result title, separate from the three prompt strings and setup
    # inventory. Bind the addition to the actual typed outcome and renderer.
    provider_result_keys = {'Refused by Apple'}
    provider_model = (root / 'LiveContainerSwiftUI/Models/V3DiagnosticProviderSequence.swift').read_text()
    provider_result = g.block(provider_model, 'struct V3DiagnosticProviderResult:')
    actual_rejection_keys = set(re.findall(r'case "providerRejectedInit": return "([^"]+)"', provider_result))
    assert actual_rejection_keys == provider_result_keys
    assert 'Text(V3Localization.string(result.title, language: .resolve(displayLocale.identifier)))' in s['ui']
    assert not g.catalog_missing(provider_result_keys, catalog['strings'])
    omitted_result_catalog = {key: value for key, value in catalog['strings'].items() if key not in provider_result_keys}
    missing_result = g.catalog_missing(provider_result_keys, omitted_result_catalog)
    assert {(row['key'], row['language']) for row in missing_result} == {
        (key, language) for key in provider_result_keys for language in g.LANGUAGES}
    assert len(missing_result) == len(provider_result_keys) * len(g.LANGUAGES)
    historical_connection_keys = {'Device connection verified by the latest successful refresh. This is not a live VPN check.', 'Refresh verified; CoreDevice transport was not independently recorded.'}
    # SSA refresh presentation: per-target outcomes, truthful monitor state,
    # cancellation, bounded portal diagnostics and the diagnostic preview.
    refresh_presentation_keys = {
        'Still Running...',
        'The monitoring window ended before a confirmed result. The refresh may still be running; nothing is confirmed.',
        'Check Again',
        'Cancel Refresh',
        'Cancellation Requested',
        'If a change was already dispatched, the result will be unconfirmed and must be verified before retrying.',
        'Preview',
        'Preview Diagnostics',
        'Refresh Diagnostics',
        'Refresh result: %@',
        'App was running and was skipped',
        'Preserved profile authority conflict',
        'Preserved profile evidence unavailable',
        'Certificate is not valid',
        'Expiration was shortened',
        'Expiration did not advance',
        'Installed but not acknowledged - check the app before retrying',
        'Change may have been applied - verify before retrying',
        'Failed: %@',
        'Refresh requested (%@). Waiting for the scheduler to report a result.',
        'Expires %@ (was %@)',
        'Export',
    }
    # Exact install-evidence explanation and recovery prose emitted by
    # CombinedFailure's install recovery switches. Each branch is named, so a
    # new string cannot enter the catalog without this review.
    install_evidence_keys = {
        'SideStore could not prepare the app package, so installation did not start.',
        'SideStore could not prepare provisioning data for signing.',
        'SideStore could not sign the app locally.',
        'SideStore could not transfer the app to the device, so installation did not start.',
        'SideStore could not confirm the installation result.',
        'SideStore finished the installation step but could not confirm the saved result.',
        'Select the app again so SideStore can rebuild its signed package.',
        'Copy Diagnostics and review the selected certificate and provisioning profiles before retrying.',
        "Copy Diagnostics and review the app's signing identity before retrying.",
        'Check the device connection and LocalDevVPN, then start a new attempt. This step did not install anything.',
        'Check whether the app is installed and whether its expiration changed before starting another attempt. Do not repeat the installation until its state is known.',
        'Reload the installed app and its expiration. Do not repeat the installation unless a new attempt is actually needed.',
        'SideStore did not start the installation, so no installation result exists to confirm.',
        'Reload the installed app and its expiration. Nothing was installed, so review a new attempt only after that reload.',
    }
    # Refresh session-data failures: the finite Remote Mac provider wording and
    # the one typed refresh cause. Each string is bound to its producer.
    session_data_keys = {
        'The saved Remote Mac identity is invalid. It was not replaced.',
        'The Remote Mac Anisette server no longer offers a supported Mac profile.',
        'SideStore could not get Anisette data from the Remote Mac server.',
        'Check the connection and try again later. If it keeps failing, reset the Remote Mac identity on the Anisette Servers screen, then sign out and sign in again. Your certificates and pairing file are kept.',
        'SideStore could not get the Anisette data it needs to reach Apple. This is not a certificate validation result.',
        'Open Account & Signing, check the Anisette settings and sign in again. Your certificates and pairing file are kept.',
        'The Anisette server no longer accepts the identity saved on this iPhone.',
        'Open Anisette Servers, tap Reset Remote Mac Identity, then sign out and sign in again. Your certificates and pairing file are kept.',
    }
    session_data_producers = (g.block(s['identity_diagnostics'], 'static func remoteAnisetteMessage(')
        + g.block(s['identity_diagnostics'], 'static func remoteAnisetteRecovery('))
    actual_session_data_keys = set(re.findall(r'return "([^"]+)"', session_data_producers))
    combined_failure = g.block(s['identity_diagnostics'], 'public struct CombinedFailure: Error, LocalizedError {')
    for anchor in ('public var message: String {', 'public var recovery: String {'):
        actual_session_data_keys.update(re.findall(r'case \.anisetteDataUnavailable:\s*return "([^"]+)"', g.block(combined_failure, anchor)))
    assert actual_session_data_keys == session_data_keys
    assert not g.catalog_missing(session_data_keys, catalog['strings'])
    # The owner-confirmed Remote Mac identity reset on the Anisette screen.
    identity_reset_keys = {
        'Remote Mac Identity',
        'Normal sign-in and refresh use a saved identity on the Remote Mac Anisette server.',
        'Reset Remote Mac Identity',
        'Reset Remote Mac Identity?',
        'Reset Identity',
        'Refresh will stop working until you sign out and sign in again. Apple may ask for a verification code and can refuse a new sign-in. Your certificates and pairing file are kept.',
        'Remote Mac identity reset. Sign out, then sign in again.',
    }
    anisette_view = g.block(s['ui'], 'struct V3AnisetteView: View {')
    identity_reset_section = g.block(anisette_view, 'Section("Remote Mac Identity") {')
    actual_identity_reset_keys = set(re.findall(r'(?:Section|Text|Button|confirmationDialog)\("([^"]+)"', identity_reset_section)) - {'Cancel'}
    actual_identity_reset_keys.update(re.findall(r'notice = operation == "anisetteRemoteReset" \? "([^"]+)"', anisette_view))
    assert actual_identity_reset_keys == identity_reset_keys
    assert identity_reset_section.count('await remote("anisetteRemoteReset")') == 1
    assert 'Button("Reset Identity", role: .destructive)' in identity_reset_section
    assert not g.catalog_missing(identity_reset_keys, catalog['strings'])
    # A rejected identity opens the screen that resets it, and Health names the
    # source sign-in uses. Every string is bound to its producer.
    route_keys = {
        'Open Anisette Servers', 'Sign-in Anisette', 'Remote Mac, saved identity (checked only when used)',
        'Sign-in required', 'On this iPhone', 'Not set up', 'Not available',
        'Anisette Servers counts an optional server list that Remote Mac sign-in does not use.',
    }
    actual_route_keys = set(re.findall(r'return "([^"]+)"', g.block(s['ui'], 'enum V3SignInAnisettePresentation {')))
    actual_route_keys.update(re.findall(r'case (?:\.openAnisetteServers|"anisette"): return "(Open [^"]+)"', s['ui']))
    actual_route_keys.update(re.findall(r'result\.append\(\("(Sign-in Anisette)",', s['ui']))
    actual_route_keys.update(re.findall(r'Text\("(Anisette Servers counts [^"]+)"\)', s['ui']))
    assert actual_route_keys == route_keys
    assert not g.catalog_missing(route_keys, catalog['strings'])
    # Advice and readback text is shown through the prose lookup, which replaces
    # an unregistered sentence with "Some details are unavailable".
    vpn_install_keys = {
        'LocalDevVPN is not connected. Turn it on, then try again.',
        'The installation starts again when you return with LocalDevVPN connected.',
        'SideStore could not find a usable local VPN connection, so the installation did not start.',
        'SideStore could not validate the local VPN connection, so the installation did not start.',
        'Check the LocalDevVPN connection and its SideStore peer configuration, then retry.',
        'The device connection is not ready. Check the pairing and LocalDevVPN, then retry.',
        'Check the app on the device, then reconcile this operation before trying again.',
        'The operation completed.', 'The operation ended without completing.',
        'The operation result is still uncertain.', 'No authoritative result was retained.',
        'The readback shows this operation completed. Do not run it again.',
        'The readback shows this operation ended and the backend is settled. Verify the app, then start a new attempt if needed.',
        'The readback could not prove the operation ended. It may still be running, so Retry remains closed.',
        'Check the app on the device before starting another operation.',
    }
    advice = g.block(s['ui'], 'struct V3OperationFailureDetails {')
    advice = g.block(advice, 'var recommendedAction: String {')
    readback = g.block(s['ui'], 'enum V3OperationReconciliationPolicy {')
    readiness = g.block(s['identity_diagnostics'], 'private var installReadinessVPNMessage: String? {')
    handoff = g.block(s['ui'], 'private func connectVPNAndRetry(')
    shown = set(re.findall(r'return (?:[A-Za-z]+ \?\? )?"([^"\\]* [^"\\]*)"', advice + readback + readiness))
    shown.update(re.findall(r'whatToDo = "([^"\\]+)"', handoff))
    assert vpn_install_keys <= shown, vpn_install_keys - shown
    assert not g.catalog_missing(shown, catalog['strings'])
    # The steps of a sign-in, their marks and counts, and the note about data
    # copied from the computer. All of it goes through the prose lookup.
    sign_in_report_keys = {
        'Prepare the sign-in', 'Apple lets the app in', 'Apple checks your Apple ID and password',
        'Verification code, if Apple asks for one', 'Save and finish setup',
        'Done', 'In progress', 'Stopped here', 'Not reached',
        'Keep the app open until the sign-in finishes.',
        'This sign-in uses the data from your computer.',
        'The sign-in data from your computer was not accepted.',
        'Try %@ of up to %@. Apple turned away %@ so far; the app keeps trying by itself.',
        'Tries Apple turned away: %@ (in %@ seconds).',
        'Connection or server problems: %@.',
        'Sign-in data from your computer is ready. This sign-in uses it first.',
        'The sign-in data from your computer cannot be used. Copy it again. You can still sign in without it.',
    }
    report_model = (root / 'LiveContainerSwiftUI/Models/V3SignInReport.swift').read_text()
    report_titles = g.block(report_model, 'enum Step: Int, CaseIterable {') + g.block(report_model, 'enum Mark {')
    report_views = ''.join(g.block(s['ui'], anchor) for anchor in (
        'struct V3SignInSteps: View {', 'private var computerSignInNotice: String? {'))
    actual_report_keys = set(re.findall(r'case \.\w+: return "([^"]+)"', report_titles))
    actual_report_keys.update(re.findall(r'"([^"\n]+\.)"', report_views))
    assert actual_report_keys == sign_in_report_keys, actual_report_keys ^ sign_in_report_keys
    guide_views = (root / 'LiveContainerSwiftUI/Views/V3ConnectionGuideView.swift').read_text(encoding='utf-8')
    step_row = g.block(guide_views, 'struct V3StepRow: View {')
    for shown in ('V3LocalizedText(title)', 'V3LocalizedText(mark.title)'):
        assert shown in step_row, shown
    assert 'V3LocalizedText(text)' in g.block(guide_views, 'struct V3KeepOpenNotice: View {')
    assert 'V3StepRow(title: step.title, mark: report.mark(step, state: state))' in report_views
    assert 'V3LocalizedText(notice)' in g.block(s['ui'], 'struct V3PromptSection: View {')
    assert not g.catalog_missing(sign_in_report_keys, catalog['strings'])
    # Apple's three refusals that arrive before a password is checked. Each has a
    # message and its own advice; none may fall back to the generic text.
    early_refusal_keys = {
        'Apple refused this sign-in before checking your password.',
        'Check the Apple ID address for a typo, then start one new sign-in. If the address is right, do not keep trying: a new password or more attempts will not help and can lock the account.',
        'Apple turned this sign-in away before checking your account or password.',
        'Your password is not the problem and nothing needs to be reset. Start a new sign-in later. If iLoader still signs in on your computer, this app can use its sign-in data: see Troubleshooting on the project page.',
        'Apple did not accept the sign-in data the app used. Your password is not the problem.',
        'Start one new sign-in. If Apple does not accept it again, open Anisette Servers in Settings, tap Reset Remote Mac Identity, and sign in once more.',
    }
    sign_in_policy = g.block(s['ui'], 'enum V3AuthTerminalFailureActionPolicy {')
    sign_in_message = g.block(s['ui'], 'static func failureMessage(from failure: [String: Any]) -> String {')
    refusal = r'"(?:signInRefusedBeforePassword|anisetteIdentityRefused|anisetteIdentityNotAccepted)":\s*return "([^"]+)"'
    actual_refusal_keys = set(re.findall(refusal, sign_in_policy + sign_in_message))
    assert actual_refusal_keys == early_refusal_keys, actual_refusal_keys ^ early_refusal_keys
    assert not g.catalog_missing(early_refusal_keys, catalog['strings'])
    # After On-Device or a configured server the page names Remote Mac, and both switches for On-Device
    # say when they matter.
    sign_in_way_out_keys = {
        'Sign In with Remote Mac',
        "Use Remote Mac, the app's normal way to sign in. The app asks for your password again. You do not need to reset anything.",
        'A normal sign-in uses Remote Mac, and so does every refresh after it, whether this is on or off. This switch only matters if you signed in another way.',
    }
    next_step = g.block(s['ui'], 'private func nextStep(kind: String?, retryable: Bool?)')
    actual_way_out_keys = {text for text in re.findall(r'"([^"\n]+)"', next_step) if ' ' in text}
    actual_way_out_keys.update(re.findall(r'static let switchNote = "([^"]+)"', g.block(s['ui'], 'enum V3SignInAnisettePresentation {')))
    assert actual_way_out_keys == sign_in_way_out_keys, actual_way_out_keys ^ sign_in_way_out_keys
    switch = 'V3ToggleRow(store: store, title: "On-Device Anisette", key: "useOnDeviceAnisette")\n'
    note = ' ' * 16 + 'V3LocalizedText(V3SignInAnisettePresentation.switchNote).font(.caption).foregroundColor(.secondary)\n'
    assert s['ui'].count(switch) == s['ui'].count(switch + note) == 2
    assert not g.catalog_missing(sign_in_way_out_keys, catalog['strings'])
    # A button or a page that these texts name has the same words there in every language.
    for name in ('Anisette Servers', 'Reset Remote Mac Identity'):
        naming, = (key for key in early_refusal_keys if name in key)
        for language in g.LANGUAGES:
            words = [catalog['strings'][key]['localizations'][language]['stringUnit']['value'] for key in (name, naming)]
            assert words[0] in words[1], (name, language)
    # What stops an install or refresh before it starts, what to do about it, and the
    # steps of the operation. All of it goes through the prose lookup.
    connection_guide_keys = {
        'No Wi-Fi', 'VPN app needed', 'LocalDevVPN is off', 'The VPN is on, but it does not work',
        'Pairing file not loaded', 'Pairing file not accepted', 'SideStore is not ready',
        'This device is not connected to Wi-Fi. Installing and refreshing apps does not work over mobile data.',
        'SideStore reaches this device through a small VPN app, LocalDevVPN. It is not installed, and no other VPN is connected.',
        'SideStore reaches this device through LocalDevVPN, and it is not connected.',
        'SideStore cannot reach this device through the VPN. Most likely the VPN settings are wrong, or a different VPN is on.',
        'SideStore needs the pairing file of this device, and none is loaded. It may be missing or damaged.',
        'SideStore cannot use the saved pairing file. It may be damaged, out of date, or from another device.',
        'SideStore could not start its connection to this device.',
        'Connect this device to Wi-Fi.',
        'Already set up WireGuard for this? Open it and turn on its tunnel.',
        'Had LocalDevVPN before? In the App Store, tap your photo, Apps & Purchase History, Your Apps, and download it again. Apple no longer offers it to new users.',
        'If not, use WireGuard from the App Store. The guide on GitHub shows how to set it up and turn it on.',
        'Open LocalDevVPN and tap Connect.',
        'Turn off every other VPN.',
        'Compare the VPN settings with the guide on GitHub, above all the two addresses.',
        'Using WireGuard? WireGuard EMP must be on in Settings, Installation and Signing Options.',
        'After changing WireGuard EMP, close this app completely and open it again.',
        'Let WireGuard turn on by itself',
        'In WireGuard, open the tunnel, tap Edit, turn on Wi-Fi under On-Demand Activation, and save. The tunnel is then on whenever this device uses Wi-Fi, so you do not have to open WireGuard before an install or refresh.',
        'Tap Open Pairing File and add the file.', 'Tap Open Pairing File and replace the file.',
        'Close this app completely, open it and start the install or refresh again.',
        'If this happens again, compare your setup with the guide on GitHub.',
        'Come back here and tap Try Again.', 'Start the install or refresh again.',
        'Come back here. It goes on by itself when the VPN is on.',
        'Come back here. This page checks again by itself.',
        'Another VPN is connected. If installing or refreshing does not work, compare its settings with the guide on GitHub.',
        'Open the Guide on GitHub', 'Get WireGuard on the App Store', 'Open LocalDevVPN',
        'Check Wi-Fi and the VPN', 'Get the app', 'Get the signing files from Apple', 'Sign the app',
        'Download the app', 'Prepare the app', 'Find Wi-Fi and the VPN',
        'Install the app on this device', 'Renew the app on this device', 'Connect to this device and renew the apps',
        'Check the new expiration dates',
        'Keep the app open until this is finished.',
        'If LocalDevVPN is off, it opens by itself. Come back here when it is connected.',
        'Nothing was changed on this device.', 'Try Again', 'Install App', 'The app was installed.', 'The app was updated.',
        'You can open it from the Home Screen. Renew it with Refresh All before it expires.',
        'The app was renewed, and this device has its new expiration date.', 'Result not confirmed',
        'Open the app from the Home Screen. If it does not open, install it again.',
    }
    guide_model = (root / 'LiveContainerSwiftUI/Models/V3ConnectionGuide.swift').read_text(encoding='utf-8')
    problem = g.block(guide_model, 'enum V3ConnectionProblem: String, CaseIterable {')
    link = g.block(guide_model, 'enum V3ConnectionLink: String, CaseIterable {')
    step = g.block(guide_model, 'enum Step: String {')
    actual_guide_keys = set(re.findall(r'return "([^"\\]+)"', ''.join(
        [g.block(owner, 'var title: String {') for owner in (problem, link, step)] + [g.block(problem, 'var message: String {')])))
    actual_guide_keys.update(re.findall(r'"([^"\\]+)"', g.block(problem, 'func steps(vpnAppInstalled: Bool) -> [String] {')))
    actual_guide_keys.update(re.findall(r'case \w+ = "([^"]+)"', g.block(guide_model, 'enum V3ConnectionNextStep: String, CaseIterable {')))
    wireguard_tip = dict(re.findall(r'static let (\w+) = "([^"]+)"', g.block(guide_model, 'enum V3WireGuardTip {')))
    assert set(wireguard_tip) == {'title', 'text', 'helper', 'restart'}, wireguard_tip
    actual_guide_keys.update(wireguard_tip.values())
    assert s['ui'].count('V3LocalizedText(V3WireGuardTip.restart)') == 1
    actual_guide_keys.update(re.findall(r'V3KeepOpenNotice\(text: "([^"]+)"\)', guide_views))
    sheet = g.block(s['ui'], 'struct V3OperationSheet: View {')
    refresh_button = g.block(s['ui'], 'struct V3RefreshAllButton: View {')
    actual_guide_keys.update(re.findall(r'note: steps\.current == \.network && V3VPNApp\.isInstalled\s+\? "([^"]+)" : ""\)', refresh_button))
    actual_guide_keys.update(re.findall(r'message = problem\.message \+ "\\n([^"\\]+)\\n" \+ failure\.diagnosticLabel', sheet))
    actual_guide_keys.update(re.findall(r'connectionProblem != nil \? "([^"]+)"', sheet + refresh_button))
    actual_guide_keys.update(re.findall(r'title: "([^"]+)"', g.block(s['ui'], 'func stagePickerIPA(')))
    # What a finished operation may say. The general advice before the switch is older than this guide.
    finished = g.block(sheet, 'private func showFinishedText(')
    finished = finished[finished.index('switch request.operation {'):]
    actual_guide_keys.update(re.findall(r'(?:message|whatToDo) = "([^"\\]+)"', finished))
    actual_guide_keys.update(re.findall(r'"(The app was \w+\.)"', finished))
    actual_guide_keys.update(re.findall(r'\? "([^"]+)" : outcome\.title', g.block(sheet, 'private var unconfirmedResult: String? {')))
    setup = g.block(s['ui'], 'struct V3SetupAssistantView: View {')
    actual_guide_keys.update(re.findall(r'\} else if V3VPNApp\.isConnected \{\s+V3LocalizedText\("([^"]+)"\)', setup))
    assert 'V3LocalizedLabel(unconfirmedResult, systemImage: "exclamationmark.circle")' in sheet
    assert actual_guide_keys == connection_guide_keys, actual_guide_keys ^ connection_guide_keys
    for shown in ('V3LocalizedText(steps[index])', 'V3LocalizedLabel(link.title, systemImage: link.icon)',
                  'V3StepRow(title: step.title, mark: steps.mark(step, state: state))', 'else { V3LocalizedText(note) }',
                  'V3LocalizedLabel(V3WireGuardTip.title, ', 'V3LocalizedText(V3WireGuardTip.text)'):
        assert guide_views.count(shown) == 1, shown
    for screen in (sheet, refresh_button):
        assert screen.count('V3LocalizedText(connectionProblem.title)') == 1
    assert not g.catalog_missing(connection_guide_keys, catalog['strings'])
    # V3_DEVICE_CHECK_V1: SideStore cannot tell how an operation ended, so the person looks at the app.
    device_check_keys = {
        'first': 'Check on the Home Screen whether the app is there and opens. Then tap Reconcile and confirm that you checked.',
        'waiting': 'SideStore has not finished this yet. Keep this screen open and wait a moment. If nothing changes, check on the Home Screen whether the app is there and opens, then tap Reconcile.',
        'closed': 'You checked this device, so this attempt is closed.',
        'unexplained': 'SideStore could not confirm the result itself.',
        'next': 'Tap Done. If the app is missing or does not open, start again.',
        'stopped': 'SideStore has stopped this. Tap Done. You can start it again any time.',
        'running': 'SideStore is still working on this. Keep this screen open, wait a moment and tap Reconcile again. If nothing changes for several minutes, close this app completely and open it again.',
        'notClosed': 'SideStore could not close this attempt yet. Wait a moment and tap Reconcile again. If that does not help, close this app completely and open it again.',
    }
    device_check = g.block(guide_model, 'enum V3DeviceCheck {')
    assert dict(re.findall(r'static let (\w+) = "([^"]+)"', device_check)) == device_check_keys
    for name in device_check_keys:
        shown_by = device_check if name in ('running', 'notClosed') else sheet
        assert re.search(r'V3DeviceCheck\.' + name + r'\b|\? running : notClosed', shown_by), name
    assert 'V3DeviceCheck.stillLocked(answered: ' in sheet
    # The buttons those texts name have exactly these words on the same screen.
    for button in ('"Reconcile"', '"Done"'):
        assert button in sheet, button
    device_check_keys = set(device_check_keys.values())
    unconfirmed_install_keys = {
        'SideStore sent the app to this device, but got no answer about the result.',
        'The installation finished, but the signature or expiration date on this device is not the expected one.',
        "The installation finished, but SideStore could not confirm the app's signature and expiration date.",
    }
    unconfirmed_install = g.block(s['identity_diagnostics'], 'public static func unconfirmedInstall(')
    assert set(re.findall(r'return "([^"]+)"', unconfirmed_install)) == unconfirmed_install_keys
    # The same evidence gives the same words, however the installation was started.
    assert sheet.count('V3DirectProfileVerificationPolicy.unconfirmedInstall(reply)') == 2
    assert finished.count('message = V3DirectProfileVerificationPolicy.unconfirmedInstall(reply)') == 1
    # V3_REFRESH_RESULT_TEXT_V1: the result of a refresh, app by app, was English in every language.
    refresh_result_keys = {
        '%@ of %@ verified', '%@ failed', '%@ unconfirmed', '%@ skipped',
        'Verified', 'Installed', 'Unconfirmed', 'Completed', 'Failed', 'Skipped',
        'LocalDevVPN is not connected', 'LocalDevVPN connection is not valid', 'Device connection is not ready',
        'Expired %@', 'Expires %@', 'Expires %@ (was %@)', 'Reported expiration %@ (not verified)', 'Previous expiration %@',
        'Refresh result: %@', 'Failed: %@', 'Still running, result not confirmed',
    }
    result_text = g.block(s['ui'], 'enum V3RefreshResultText {')
    attempt = g.block(s['ui'], 'struct V3RefreshAllAttemptState {')
    outcomes = re.findall(r'outcome(?: =|:) "(\w+)"', attempt)
    either, = re.findall(r'outcome = dispatched == "yes" && acknowledged != "yes" \? "(\w+)" : "(\w+)"', attempt)
    actual_result_keys = {word.capitalize() for word in [*outcomes, *either]}
    actual_result_keys.update(re.findall(r'"([^"]*%@[^"]*)"', result_text))
    actual_result_keys.update(re.findall(r'if failureKind == "\w+" \{ return "([^"]+)" \}', attempt))
    actual_result_keys.update(re.findall(r'V3Localization\.prose\("([^"]+)"', g.block(refresh_button, 'private var accessibilityValue: String {')))
    assert actual_result_keys == refresh_result_keys, actual_result_keys ^ refresh_result_keys
    assert not re.search(r'Text\((?:row\.(?:outcome|reason)|counts\.summary|expiration\.text)', refresh_button)
    assert not g.catalog_missing(refresh_result_keys, catalog['strings'])
    # Older texts without a translation until now. Those of the prose lookup were shown as
    # "Some details are unavailable", also in English. Each is bound to the code that shows it.
    late_keys = {
        'Text("{}")': [
            'Check the device before starting another refresh. If SideStore reports an unresolved refresh, reconcile it from the recovery banner.',
            'Updating a guest uses the existing replacement confirmation. Select the installed app to preserve its containers.',
            'Update Guest', 'Guest Installed', 'Provider sign-in results', 'No expiration', 'Expires in', 'Expiration unavailable',
            'Submit tries each selected provider at most once. It stops on success or an account error and pauses for verification. If cleanup is delayed, no next provider starts.',
            'Expired. Reload Developer Data to check slot availability.',
            'A pairing file is available. Use the placed file only if you intentionally placed it for this installation.'],
        'V3LocalizedText("{}")': [
            'Turning this off keeps all extensions. Existing upstream policies are preserved until you change this toggle.'],
        'Label("{}", ': ['Refresh this app to renew its installation.', 'Use Placed Pairing File'],
        'Button("{}")': ['Keep All (Experimental ReuseMain)', 'Close'],
        'Toggle("{}", ': ['Try providers in order'],
        'ProgressView("{}")': ['Checking placed pairing file...'],
        'title: "{}", key: "customizeAppExtensions"': ['Ask About App Extensions'],
        'V3Localization.format("{}", ': ['Installed guest version: %@'],
        'V3Localization.string("{}"': ['Expiration not verified'],
        'V3Localization.prose("{}"': ['Expiration observation is stale'],
        '? "{}"': [
            'SideStore rejected the reconciliation request. The hold may already be cleared; reload status before trying again.',
            'SideStore rejected the refresh reconciliation. The hold may already be cleared; reload status before trying again.',
            'Device setup pending', 'Sign-in is complete. Pairing is needed for refresh and installation.'],
        # The page with the data of the developer account.
        'capacityRow("{}", ': ['Account Type', 'App ID Limit', 'Registered App IDs', 'Available App IDs', 'Active Sideloaded Apps', 'Inventory'],
        'Text(loading ? "{}" : "Capacity unavailable. ': ['Loading capacity...'],
        ' : "{}")': ["Capacity unavailable. Reload Developer Data to read Apple's inventory."],
        'footer: {\n                Text("{}")': [
            'Available is an upper bound: expired or deleted App IDs may still occupy a slot. Apple does not publish a paid-account App ID limit.'],
        'V3Localization.format("{}", "': ['%@ per 7-day window', '%@ (%@ expired)', 'Up to %@', '%@ active (no limit reported)', '%@ of %@'],
        '?? V3Localization.string("{}", ': ['Not published by Apple'],
        ': state = "{}"': ['Authoritative', 'Cached', 'Stale'],
        'V3Localization.format("{}", shown,': ['%@ · synced %@'],
        # Texts that reach the screen through a variable.
        'auth.deviceSetupDeferred && !auth.isCancelling { return "{}" }': ['Signed in, device setup pending'],
        '?? "{}"\n    }': ['Reachable.'],
        'if guestHasUpdate(app) { return "{}" }': ['Update LiveContainer Guest'],
        '"Install as LiveContainer Guest" : "{}"': ['Install Source Version as Guest'],
        '"{}"\n    ]': [
            'Choose Use Placed Pairing File to validate and activate the placed file. This explicitly re-enables pairing after a reset.'],
    }
    for code, keys in late_keys.items():
        for key in keys:
            assert code.replace('{}', key) in s['ui'], key
    other_files = {
        'LiveContainerSwiftUI/App/AppDelegate.swift': {'notify(title: "{}", body: detail, kind: "uncertainty_blocked"': ['Refresh paused']},
        'LiveContainerSwiftUI/Models/V3DiagnosticProviderSequence.swift': {'": return "{}"\n': [
            'Signing in', 'Provider unavailable', 'Network unavailable', 'Deadline exceeded; waiting for cleanup'],
            'default: return "{}"\n        }\n    }\n    static func parse(': ['Stopped']},
        'LiveContainerSwiftUI/Views/Settings/LCMultiLCManagementView.swift': {'Text("{}")': ['Refresh Capacity']},
        'LiveContainerSwiftUI/Views/V3SecondaryContainerView.swift': {'Label("{}", ': ['Open LiveContainer']},
    }
    for name, codes in other_files.items():
        text = (root / name).read_bytes().decode('utf-8').replace('\r\n', '\n')
        for code, keys in codes.items():
            for key in keys:
                assert code.replace('{}', key) in text, (name, key)
    late_keys = set().union(*late_keys.values(), *(keys for codes in other_files.values() for keys in codes.values())) | {
        'The refresh hold was cleared after your device check. Recovered run state: %@. No installation was repeated.'}
    assert 'notice = "The refresh hold was cleared after your device check. Recovered run state: \\(recoveredState). No installation was repeated."' in s['ui']
    # LiveContainer2 and LiveContainer3 open shared apps and nothing else: what they are for, how an app gets
    # there, and what they answer when something belongs to the first LiveContainer.
    other_container_keys = {
        'This LiveContainer opens shared apps',
        'It lets you keep two apps open at the same time: one in LiveContainer and one here.',
        'Signing in, installing and refreshing stay in LiveContainer, the one you installed first.',
        'LiveContainer is not installed. Install it again to sign in, install or refresh apps.',
        'No shared apps yet',
        'Show an App Here', 'Show an App in Another LiveContainer',
        'In LiveContainer, open Apps.',
        'Under LiveContainer Guests, hold the app and tap Settings.',
        'Tap Convert to Shared App, then Move.',
        'Come back here. The app is now under Apps.',
        'Open the other LiveContainer. The app is under Apps there.',
        'The app stays in LiveContainer too and keeps its data. While it is open in one of them, tapping it in the other one takes you there.',
        'This is done in LiveContainer, the one you installed first. Open it to install, refresh or manage apps.',
        # A copy that an update of LiveContainer did not change, and one that nobody has opened yet.
        '%@ may be from an earlier version', 'Open %@ once',
        'An update of LiveContainer does not change it. Install it again above, then open it once. Its apps and data stay.',
        'After that, LiveContainer knows which version it is. If this notice stays, install it again above and open it once more. Its apps and data stay.',
    }
    other_container = (root / 'LiveContainerSwiftUI/Models/V3SecondaryContainer.swift').read_text(encoding='utf-8')
    other_container_views = (root / 'LiveContainerSwiftUI/Views/V3SecondaryContainerView.swift').read_text(encoding='utf-8')
    # Every text of the two guides is a sentence or a title of several words; schemes and hosts have no space.
    actual_container_keys = {text for text in re.findall(r'"([^"\n]*)"', ''.join(
        g.block(other_container, anchor) for anchor in ('enum V3SecondaryContainerGuide {', 'enum V3SharedAppGuide: CaseIterable {'))) if ' ' in text}
    actual_container_keys.update(re.findall(r'error = "([^"]+)" \+ "\\nError ID: SS-MULTI-D001"', g.block(s['ui'], 'func explainFirstLiveContainer() {')))
    copies = g.block(other_container, 'enum V3ContainerBuilds {')
    assert copies.count('isFromAnotherBuild ? "\\(name) may be from an earlier version" : "Open \\(name) once" }') == 1
    advice = re.findall(r'^ +[?:] "([^"\\]+)"$', g.block(copies, 'var advice: String {'), re.M)
    assert len(advice) == 2, advice
    actual_container_keys |= {'%@ may be from an earlier version', 'Open %@ once', *advice}
    assert actual_container_keys == other_container_keys, actual_container_keys ^ other_container_keys
    for shown in ('V3LocalizedLabel(V3SecondaryContainerGuide.title, ', 'V3LocalizedText(V3SecondaryContainerGuide.purpose)',
                  'V3LocalizedText(V3SecondaryContainerGuide.elsewhere)', 'V3LocalizedText(V3SecondaryContainerGuide.missing)',
                  'V3LocalizedText(V3SharedAppGuide.here.title)', 'V3NumberedSteps(steps: guide.steps)',
                  'V3LocalizedText(V3SharedAppGuide.afterwards)', 'V3LocalizedLabel(copy.title, ',
                  'V3LocalizedText(copy.advice)'):
        assert shown in other_container_views, shown
    assert 'V3LocalizedText(steps[index])' in g.block(guide_views, 'struct V3NumberedSteps: View {')
    assert 'V3LocalizedText(V3SharedAppGuide.elsewhere.title)' in (root / 'LiveContainerSwiftUI/Views/Settings/LCMultiLCManagementView.swift').read_text(encoding='utf-8')
    assert 'V3SecondaryContainerGuide.empty.loc' in (root / 'LiveContainerSwiftUI/Views/AppList/LCAppListView.swift').read_text(encoding='utf-8')
    assert not g.catalog_missing(other_container_keys, catalog['strings'])
    # Before another LiveContainer is installed: what that needs from the Apple account, and what is left there.
    copy_question_keys = {
        'This needs no new App ID.', 'This needs one new App ID.', 'This needs %lld new App IDs.',
        'Your Apple account has %lld left.', 'Your Apple account has at most %lld left.',
        'It is not known how many your Apple account has left. Apple decides when you install.',
        'Not enough App IDs: %lld needed, %lld left. With a free Apple account, each one is free again after 7 days.',
        'Active apps: %lld of %lld', 'Active apps: %lld',
        'How many App IDs your Apple account has left could not be checked. Tap Refresh Capacity to try again.',
        'The install could not be started.',
    }
    copies_page = (root / 'LiveContainerSwiftUI/Views/Settings/LCMultiLCManagementView.swift').read_text(encoding='utf-8')
    summary = g.block((root / 'LiveContainerSwiftUI/Utilities/V3SourceAppPresentation.swift').read_text(encoding='utf-8'), 'var summary: String {')
    actual_copy_keys = {re.sub(r'\\\([^()]*\)', '%lld', text) for text in re.findall(r'"((?:[^"\\]|\\[^n])*)"', summary)}
    assert ' of %lld' in actual_copy_keys
    actual_copy_keys = {text for text in actual_copy_keys if len(text) > 6} - {' of %lld'} | {'Active apps: %lld of %lld'}
    actual_copy_keys |= set(re.findall(r'v3Status\.error \?\? "([^"]+)"', copies_page))
    assert actual_copy_keys == copy_question_keys, actual_copy_keys ^ copy_question_keys
    for shown in ('V3Localization.prose($0.summary)', 'V3Localization.prose(preflight.summary)', 'V3Localization.prose(v3Status.error ?? '):
        assert copies_page.count(shown) == 1, shown
    for language in g.LANGUAGES:
        words = [catalog['strings'][key]['localizations'][language]['stringUnit']['value'] for key in (
            'Refresh Capacity', 'How many App IDs your Apple account has left could not be checked. Tap Refresh Capacity to try again.')]
        assert words[0] in words[1], language
    # Three sentences of the sign-in page were two halves that no screen could put together, a switch of the
    # Anisette servers read like one for the screen, and two buttons had only an English name for VoiceOver.
    sign_in_page_keys = {
        'SideStore could not confirm the provisioning result.',
        'Apple ID is signed in, but SideStore could not confirm the provisioning result.',
        'Apple ID is signed in, but another sign-in session is active. This request could not be matched to it. Wait for it to finish, then reload status.',
        'Use Only One Server', 'Move %@ earlier', 'Move %@ later',
    }
    for used in ('"SideStore could not confirm the provisioning result.\\n" +', '"Apple ID is signed in, but SideStore could not confirm the provisioning result.\\n" +',
                 'let accountState = authenticated ? "Apple ID is signed in, but " : ""',
                 'message: accountState + "another sign-in session is active. This request could not be matched to it. Wait for it to finish, then reload status."',
                 'V3ToggleRow(store: store, title: "Use Only One Server", key: "disableAnisetteRotation")'):
        assert s['ui'].count(used) == 1, used
    assert len(re.findall(r'\.accessibilityLabel\(Text\(verbatim: V3Localization\.prose\("Move [^\n]+ (?:earlier|later)", language: ', s['ui'])) == 2
    assert not g.catalog_missing(copy_question_keys | sign_in_page_keys, catalog['strings'])
    # V3_AUTOMATIC_REFRESH_V1: what automatic refresh is doing, what it needs and what it has done, and the
    # question that comes before an app cuts a refresh off.
    automatic_refresh_keys = {
        'With a free Apple account, once a week can be too late. Choose Daily.',
        'Refresh Postponed',
        'This device confirmed the new expiration dates. Apps that were open were left out: %lld.',
        'A refresh is running',
        'Paused, because one refresh was cut off',
        'LiveContainer has to be opened again',
        'Automatic refresh is off',
        'Paused until you refresh by hand',
        'iOS does not allow automatic refresh',
        'Low Power Mode is on',
        'No refresh for more than a day',
        'Automatic refresh is on',
        'Please keep LiveContainer open until it has finished.',
        'Its result is not known. Check that your apps still open and look at their expiration dates. Then confirm on the refresh page that you checked them.',
        'LiveContainer itself was refreshed. Close it completely and open it again, so that its new expiration date can be checked.',
        'With a free Apple account, apps stop opening 7 days after their last refresh. Turn this on, or refresh by hand in time.',
        'Tap Refresh All once. After a confirmed refresh, automatic refresh goes on by itself.',
        'Background App Refresh is off for LiveContainer. Turn it on in the iOS Settings.',
        'Background App Refresh is restricted on this device, for example by Screen Time.',
        'Until you turn it off, iOS does not start a refresh by itself.',
        'iOS did not start it, or it did not work. Refresh by hand now. The history shows what happened.',
        'iOS chooses the moment itself, usually at night while the phone is charging and nobody uses it.',
        'Last confirmed refresh',
        'None yet',
        'Last started by iOS',
        'Not yet',
        'Next refresh possible from',
        'At any time',
        'What automatic refresh needs',
        'Allow Background App Refresh for LiveContainer in the iOS Settings, and turn Low Power Mode off.',
        'Leave Wi-Fi on at night, and leave your VPN app (LocalDevVPN or WireGuard) connected.',
        'Let the phone charge at night. As soon as somebody uses it, iOS stops the refresh.',
        "Before you put the phone away, open LiveContainer's own screen, and do not close it in the app switcher. While another app is open in LiveContainer, no refresh can start.",
        'Apps that are open in LiveContainer2 are not in the way.',
        'Look at %@ in Settings, under Multiple LiveContainers. A copy from an earlier version can disturb automatic refresh.',
        'Refresh automatically',
        'How often',
        'Preferred time',
        'LiveContainer signs this app again when you open it.',
        'iOS did not allow background work for this installation, so nothing is refreshed by itself. Refresh All still works.',
        'iOS chooses the moment itself, so a refresh can come hours before or after this time.',
        'The refresh was requested. Its result appears in the history below.',
        'I Have Checked My Apps',
        'Ring an alarm when a refresh is missing',
        'If no refresh is confirmed for more than a day, LiveContainer tells you, between 9:00 and 21:00.',
        'What went wrong last time',
        'Open Anyway',
        'Wait',
        'If you open an app now, LiveContainer closes and the refresh stops in the middle. Please wait until the refresh has finished, then open the app.',
        'Automatic refresh started',
        'This refresh was stopped before it began, because you opened an app or left LiveContainer. Nothing was changed.',
        'No refresh was confirmed for more than a day. iOS may not have started it, or it did not work.',
        'No refresh was confirmed for more than a day. Open LiveContainer and refresh by hand, or look at the refresh history.',
        'iOS stopped this refresh before it began, for example because the phone was used. Nothing was changed. It is tried again later.',
        'iOS stopped this refresh in the middle, for example because the phone was used. Its result is not known, so automatic refresh is paused until you check your apps.',
        'LiveContainer closed before this refresh began. Nothing was changed.',
        'LiveContainer closed while this refresh was running, so its result is not known. Check your apps and their expiration dates.',
        'Started by you',
        'One app, started by you',
        'Started from the alarm',
        'Started by iOS',
        'Reminder',
        'Checked when LiveContainer opened',
        'Planning',
        'Continued after the VPN was turned on',
        'Started while LiveContainer was open',
        'Not confirmed',
        'LiveContainer itself was not refreshed',
        'LiveContainer refreshed, the other apps not confirmed',
        'Tried again by you',
        'You checked your apps',
        'The signature of one app is not valid',
        'Stopped by iOS',
        'Cut off, because LiveContainer closed',
        'Stopped before it began',
        'Not started, because an earlier refresh has to be checked first',
        'Not possible with this installation',
        'iOS did not allow background work',
        'iOS did not accept the plan',
        'iOS stopped this refresh before it was finished.',
        'No refresh was confirmed by the chosen time. iOS may not have started it, or it did not work.',
    }
    refresh_page = (root / 'LiveContainerSwiftUI/Views/Settings/LCEmbeddedSideStoreRefreshView.swift').read_text(encoding='utf-8')
    automatic = (root / 'LiveContainerSwiftUI/Models/V3AutomaticRefresh.swift').read_text(encoding='utf-8')
    automatic_views = (root / 'LiveContainerSwiftUI/Views/V3AutomaticRefreshView.swift').read_text(encoding='utf-8')
    app_list = (root / 'LiveContainerSwiftUI/Views/AppList/LCAppListView.swift').read_text(encoding='utf-8')
    host = (root / 'LiveContainerSwiftUI/App/AppDelegate.swift').read_text(encoding='utf-8')
    # Every text of the model is a sentence or a title of several words; the names of symbols have no space.
    actual_automatic_keys = {text.replace('\\($0)', '%@') for text in re.findall(r'"([^"\n]+)"', automatic) if ' ' in text}
    rows = re.findall(r'row\("([^"]+)", [^\n]+, none: "([^"]+)"\)', automatic_views)
    assert len(rows) == 3, rows
    actual_automatic_keys.update(text for row in rows for text in row)
    # Every way to start and every result that the scheduler writes down has its own words in the history.
    history = {name: dict(re.findall(r'"(\w+)": "([^"]+)"', words)) for name, words in re.findall(
        r'private static let (\w+): \[String: String\] = \[\n(.*?)\n    \]', g.block(refresh_page, 'enum LiveContainerRefreshHistoryPresentation {'), re.S)}
    assert set(history) == {'sources', 'results'}
    assert set(re.findall(r'(?:record\(|Work\(|markFailed\(runID: \w+, )source: "(\w+)"', host)) <= set(history['sources'])
    assert set(re.findall(r'\bresult: "(\w+)"', host)) <= set(history['results'])
    actual_automatic_keys.update([*history['sources'].values(), *history['results'].values()])
    actual_automatic_keys.update(re.findall(r'(?:Text|Toggle|Picker|DatePicker|Button)\("([^"\\]+)"', refresh_page))
    question = app_list[app_list.index('.alert("A refresh is running", isPresented: $refreshRunningAlert.show) {'):]
    question = question[:question.index('.alert(', 1)]
    actual_automatic_keys.update(re.findall(r'(?:alert|Button|Text)\("([^"]+)"', question))
    actual_automatic_keys.update(re.findall(r'Label\("(What went wrong [^"]+)"', s['ui']))
    # What the scheduler itself says when nobody is looking.
    actual_automatic_keys.update(re.findall(r'"((?:This refresh was stopped|iOS stopped this refresh|LiveContainer closed|No refresh was confirmed'
                                            r'|Automatic refresh started|Please keep LiveContainer open|LiveContainer signs this app again)[^"]*)"', host))
    # The state that VoiceOver reads on the refresh button.
    actual_automatic_keys.update(state.replace('_', ' ').title() for state in re.findall(r'defaults\.set\("([A-Z_]+)", forKey: healthStateKey\)', host))
    # Words for what earlier versions wrote into the history. The app no longer writes these messages.
    earlier = dict(re.findall(r'^        "([^"]+)":\n            "([^"]+)",$', s['localization'].split(
        '// The refresh history can still hold what earlier versions wrote.\n')[1].split('\n        // ')[0], re.M))
    assert len(earlier) == 3 and not any('"' + known + '"' in host + refresh_page for known in earlier), earlier
    actual_automatic_keys.update(earlier.values())
    # A sentence with a number in it is found by its format.
    actual_automatic_keys.update(re.findall(r'DisplayFormat\(key: "(This device confirmed [^"]+)"', s['localization']))
    actual_automatic_keys -= set(baseline_catalog['strings']) | refresh_presentation_keys | BASELINE_REFRESH_TRUTH_KEYS | set(g.PRESERVATION_LOCALIZATION_KEYS)
    assert actual_automatic_keys == automatic_refresh_keys, actual_automatic_keys ^ automatic_refresh_keys
    for shown in ('V3LocalizedLabel(state.title, systemImage: state.symbol)', 'V3LocalizedText(state.advice)',
                  'V3ValueRow(Text(LocalizedStringKey(title))) {', 'V3LocalizedText(none)'):
        assert automatic_views.count(shown) == 1, shown
    assert 'V3LocalizedText(V3AutomaticRefreshNeeds.title)' in refresh_page
    # How a refresh started and how it ended are one text, in the language of the screen.
    title = g.block(refresh_page, 'static func title(source: String?, result: String?, language: V3AppLanguage) -> String {')
    assert title.count('[sourceKey(source), resultKey(result)].map {') == title.count('V3Localization.prose($0, language: language)') == 1
    assert refresh_page.count('Text(verbatim: LiveContainerRefreshHistoryPresentation.title(') == 1
    assert not g.catalog_missing(automatic_refresh_keys, catalog['strings'])
    # A failure names the action or the step at which it stopped. In the catalog the name of the code has
    # readable words, in English too; without them "Some details are unavailable" replaced the sentence.
    failures = s['identity_diagnostics']
    failure_name_keys = set()
    for names in (re.search(r'private static let operations: Set<String> = \[("connect", [^\]]+)\]', failures).group(1),
                  re.search(r'static let allowedKinds: Set<String> = \[([^\]]+)\]', failures).group(1)):
        failure_name_keys |= set(re.findall(r'"(\w+)"', names))
    for names in re.findall(r'^ +case ([^\n]+)$', g.block(failures, 'public enum Stage: String, CaseIterable {'), re.M):
        failure_name_keys |= set(names.split(', '))
    # The two sentences of this step are shown in other words.
    failure_name_keys.remove('refreshVerification')
    scheduler = (root / 'LiveContainerSwiftUI/App/AppDelegate.swift').read_text(encoding='utf-8')
    aliases = re.search(r'displayAliases: \[String: String\] = \[\n(.*?)\n    \]\n', s['localization'], re.S).group(1)
    step_sentences = dict(re.findall(r'"(Refresh failed during [^"]+)":\s+"([^"]+)"', aliases))
    assert len(step_sentences) == 2
    assert not g.catalog_missing(set(step_sentences.values()), catalog['strings'])
    # The app still says the first one. The second one is only in the history of earlier versions.
    assert [sentence for sentence in step_sentences if '"' + sentence + '"' in scheduler] == [
        'Refresh failed during refreshVerification, but no safe underlying cause was available.']
    assert len(failure_name_keys) == 54, len(failure_name_keys)
    assert not g.catalog_missing(failure_name_keys, catalog['strings'])
    for name in failure_name_keys:
        words = catalog['strings'][name]['localizations']['en']['stringUnit']['value']
        assert not re.search('[a-z][A-Z]', words.replace('SideStore', '')), (name, words)
    # A sentence with a number or a name in it is found by its format. Each one has its translations.
    sentences = [json.loads(key) for key in re.findall(r'DisplayFormat\(key: ("(?:\\.|[^"\\])*")', s['localization'])]
    assert len(sentences) == len(set(sentences)) == 106, len(sentences)
    for key in sentences:
        for language in g.LANGUAGES:
            entry = catalog['strings'].get(key, {}).get('localizations', {}).get(language, {})
            assert set(entry) & {'stringUnit', 'variations', 'substitutions'}, (key, language)
    # V3_PLAIN_FAILURES_V1: failures, stopped actions and refreshes, and what to do then, in the words people use.
    plain_words = dict(re.findall(r'^        "([^"]+)":\n            "([^"]+)",$', aliases[aliases.index('// Failures without a known cause'):], re.M))
    assert len(plain_words) == 154 + 84, len(plain_words)
    failure_rows = g.block(s['ui'], 'struct V3RefreshAllAttemptState {')
    # SideStore says this one itself. Its source is not part of this repository.
    service_words = {'Apple sign-in failed for an unknown typed reason.'}
    assert service_words <= set(plain_words)
    # The sign-in page puts this one together from the two halves that sign_in_page_keys names above.
    joined_words = {'Apple ID is signed in, but another sign-in session is active. This request could not be matched to it. Wait for it to finish, then reload status.'}
    assert joined_words <= set(plain_words)
    for known in set(plain_words) - service_words - joined_words:
        # Two of them stand on a line of their own before a failure.
        assert any('"' + known + end in code for code in (s['ui'], failures, failure_rows, scheduler, refresh_page) for end in ('"', '\\n"')), known
    plain_failure_keys = set(plain_words.values()) | set(PLAIN_SENTENCES)
    assert not g.catalog_missing(plain_failure_keys, catalog['strings'])
    for key in plain_failure_keys:
        assert not re.search('underlying|authoritative|reconcil|acknowledg|explicitly|safely|transport|lockdown|RSD|CoreDevice|heartbeat'
                             '|LiveProcess|[Pp]rovisioning|staged|pipeline|container (?:is|package)|retryab|dispatch|backend|readback|terminal|scheduler', key), key
    # A button or a page that these texts name has the same words there in every language.
    for name, shown in {'Copy Diagnostics': 'Copy Diagnostics', 'Account and Signing': 'Account & Signing',
                        'Test Refresh': 'Test Refresh', 'Retry': 'Tap Retry', 'Refresh All': 'Refresh All',
                        'A previous refresh may still be running': 'A previous refresh may still be running'}.items():
        naming = [key for key in plain_failure_keys if shown in key]
        assert naming, name
        for language in set(g.LANGUAGES) - {'en'}:
            words = catalog['strings'][name]['localizations'][language]['stringUnit']['value']
            for key in naming:
                assert words in catalog['strings'][key]['localizations'][language]['stringUnit']['value'], (key, language)
    # V3_SIDESTORE_QUESTIONS_V1: SideStore asks about the extensions of an app and about the iOS version in its own
    # words, and two of its names for the same thing help nobody. The app says it in plain words; the formats and
    # the aliases above find them. The reasons for one extension stand in the format that joins them.
    reasons, = re.findall(r'DisplayFormat\(key: "%@; %@", regex: try\? NSRegularExpression\(pattern: "\^\(([^()]+)\);', s['localization'])
    question_keys = {reason.replace('\\\\ ', ' ') for reason in reasons.split('|')}
    assert len(question_keys) == 10, question_keys
    question_keys |= {words for name, words in re.findall(r'^        "([^"]+)": "([^"]+)",$', aliases, re.M)
                      if name.startswith(('Separate ', 'Keep All ', 'Extensions that '))}
    assert len(question_keys) == 13, question_keys
    question_keys |= {key for key in sentences if key in ('\u2022 %@: %@', '%@; %@') or key.startswith((
        '%@ comes with %lld extension(s)', 'Each of the %lld extension(s) ', 'This device is running iOS %@, but %@ ', 'You checked this device yourself '))}
    assert len(question_keys) == 21, question_keys
    # The error ID stands behind these two on a line of its own, and it is taken off before the lookup.
    guidance = g.block(s['ui'], 'enum V3AnisetteFailureGuidance {')
    guidance_keys = {json.loads('"' + text + '"') for text in re.findall(r'return "(What happened: [^"]+)\\n\\\(failure\.diagnosticLabel\)"', guidance)}
    assert len(guidance_keys) == 2, guidance_keys
    question_keys |= guidance_keys
    # The buttons that the question names have the same words there in every language.
    question, = (key for key in question_keys if key.startswith('%@ comes with '))
    for button in ('Remove All', 'Keep All (Register Each Extension)'):
        assert 'Button("' + button + '"' in s['ui'], button
        for language in g.LANGUAGES:
            words = [catalog['strings'][key]['localizations'][language]['stringUnit']['value'] for key in (button, question)]
            assert words[0] in words[1], (button, language)
    assert not g.catalog_missing(device_check_keys | unconfirmed_install_keys | late_keys | question_keys, catalog['strings'])
    allowed = BRAND_KEYS | set(g.PAIRING_KEYS) | identity_keys | overlay_keys | owned_oda_keys | startup_keys | startup_card_keys | truth_keys | RECOVERY_ACTION_KEYS | historical_connection_keys | replacement_keys | set(g.LOCAL_REFRESH_REPLACEMENTS) | set(g.OBSERVED_CONSTRAINT_COPY_REPLACEMENTS) | provider_prompt_keys | provider_result_keys | sign_in_way_out_keys | refresh_presentation_keys | install_evidence_keys | LOCAL_VPN_SETUP_KEYS | session_data_keys | identity_reset_keys | route_keys | vpn_install_keys | early_refusal_keys | sign_in_report_keys | connection_guide_keys | device_check_keys | unconfirmed_install_keys | refresh_result_keys | late_keys | other_container_keys | copy_question_keys | sign_in_page_keys | automatic_refresh_keys | question_keys | plain_failure_keys | failure_name_keys | set(step_sentences.values())
    assert added == allowed - set(baseline_catalog['strings']), added
    negative = g.catalog_missing(current['keys'], baseline_catalog['strings'])
    historical_negative = [row for row in negative if row['language'] in g.BASELINE_LANGUAGES]
    assert {row['key'] for row in historical_negative} == added & set(current['keys'])
    assert len(historical_negative) == len(added & set(current['keys'])) * len(g.BASELINE_LANGUAGES)
    # Independent Russian audit, 2026-10-25: reviewed corrections to inherited
    # Russian copy (including negation, certificate actions, plurals and data-loss
    # warnings). Pin the exact reviewed map; this is not a blanket locale waiver.
    reviewed_path = root / 'tests/fixtures/russian_reviewed_existing.json'
    reviewed_bytes = reviewed_path.read_bytes()
    assert hashlib.sha256(reviewed_bytes).hexdigest() == 'fd2259f2e1279d713d81dd24908fe1ff158e35ba0427d13a895ac9e5bc67711d'
    reviewed_russian = json.loads(reviewed_bytes)
    assert len(reviewed_russian) == 108
    for key, reviewed_value in reviewed_russian.items():
        assert catalog['strings'][key]['localizations']['ru'] == reviewed_value, key
    for key, baseline_row in baseline_catalog['strings'].items():
        candidate_row = json.loads(json.dumps(catalog['strings'][key]))
        # Permit additive Russian entries or the exact independently reviewed
        # corrections above. Every other locale and metadata field remains equal.
        if 'ru' not in baseline_row.get('localizations', {}):
            candidate_row.get('localizations', {}).pop('ru', None)
        elif key in reviewed_russian:
            assert candidate_row['localizations']['ru'] == reviewed_russian[key], key
            candidate_row['localizations']['ru'] = baseline_row['localizations']['ru']
        assert candidate_row == baseline_row, key
    assert not set(baseline_catalog['strings']) - set(catalog['strings'])
    truth_plural = 'Profile renewal was verified for the attempted targets; %lld running app(s) were skipped. Future launch and certificate trust are not guaranteed.'
    assert {key for key in truth_keys if '%lld' in key} == {truth_plural}
    for key in added:
        for language in g.LANGUAGES:
            if key == truth_plural:
                plural = catalog['strings'][key]['localizations'][language]['variations']['plural']
                assert set(plural) == ({'one','few','many','other'} if language == 'ru' else {'one','other'} if language in {'en','he'} else {'other'})
                assert all(row['stringUnit']['state'] == 'translated' and row['stringUnit']['value'].count('%lld') == 1 for row in plural.values())
                continue
            unit = catalog['strings'][key]['localizations'][language]['stringUnit']
            assert unit['state'] == 'translated' and unit['value']
            if key in failure_name_keys and language == 'en':
                continue # Checked above: words instead of the name in the code.
            if (key in BRAND_KEYS and language in g.BASELINE_LANGUAGES) or language == 'en':
                assert unit['value'] == key
            elif key not in BRAND_KEYS:
                assert unit['value'] != key
    # The existing finite Russian overlay remains fully translated, and Russian
    # is now also covered by all candidate renderer cases and mutation checks.
    for key in overlay_keys:
        unit = catalog['strings'][key]['localizations']['ru']['stringUnit']
        assert unit['state'] == 'translated' and unit['value'] and unit['value'] != key
    # Fail closed if a real source title/body loses ANY supported translation.
    mutation_checks = []
    for key in current['keys']:
        for language in g.LANGUAGES:
            localizations = catalog['strings'][key]['localizations']
            saved = localizations.pop(language)
            failure = g.catalog_missing(current['keys'], catalog['strings'])
            assert {'key': key, 'language': language} in failure
            localizations[language] = saved
            mutation_checks.append(key + '|' + language)
    # Keep the historical setup case counts unchanged. The separate startup
    # scope rejects each missing translation independently (14 diagnostic keys x 5 locales).
    startup_mutation_checks = []
    for key in sorted(startup_keys):
        for language in g.LANGUAGES:
            localizations = catalog['strings'][key]['localizations']
            saved = localizations.pop(language)
            failure = g.catalog_missing(startup_keys, catalog['strings'])
            assert {'key': key, 'language': language} in failure
            localizations[language] = saved
            startup_mutation_checks.append(key + '|' + language)
    assert len(startup_mutation_checks) == 70
    startup_card_mutation_checks = []
    for key in sorted(startup_card_keys):
        for language in g.LANGUAGES:
            localizations = catalog['strings'][key]['localizations']
            saved = localizations.pop(language)
            failure = g.catalog_missing(startup_card_keys, catalog['strings'])
            assert {'key': key, 'language': language} in failure
            localizations[language] = saved
            startup_card_mutation_checks.append(key + '|' + language)
    assert len(startup_card_mutation_checks) == 230
    # Separate replacement copy coverage does not change historical setup cases.
    for key in replacement_keys:
        for language in g.LANGUAGES:
            localizations = catalog['strings'][key]['localizations']
            saved = localizations.pop(language)
            assert {'key': key, 'language': language} in g.catalog_missing(replacement_keys, catalog['strings'])
            localizations[language] = saved
    # Exactly the reviewed setup messages have plainer words. One more, one less, other words or a
    # replacement that cannot be read must not pass.
    assert g.plain_words(s['localization'], current['keys']) == g.PLAIN_WORDS
    known, words = sorted(g.PLAIN_WORDS.items())[0]
    unknown = sorted(set(current['keys']) - set(g.PLAIN_WORDS))[0]
    entry = '        ' + json.dumps(known) + ':\n            ' + json.dumps(words) + ',\n'
    assert s['localization'].count(entry) == 1
    for changed in ('', entry.replace(words, words[:-1]), entry + entry.replace(known, unknown), entry + entry,
                    entry.replace('":\n', '": (').replace('",\n', '"),\n')):
        try:
            assert g.plain_words(s['localization'].replace(entry, changed, 1), current['keys']) == g.PLAIN_WORDS
        except AssertionError:
            pass
        else:
            raise AssertionError('Changed plain words escaped the exact pairs: ' + changed)
    manifest = g.generate(root, output, baseline)
    assert len(manifest['expected_case_names']) == len(set(manifest['expected_case_names'])) == manifest['expected_native_case_count']
    assert set(manifest['expected_case_names']) == set(g.expected_case_names(current | {'baseline_missing': negative}))
    inherited_copy_cases = {'actual-source-copy-' + language + '-' + key
        for language in g.LANGUAGES for key in previous['keys']}
    assert inherited_copy_cases <= set(manifest['expected_case_names'])
    fixture = (output / 'fixture.swift').read_text()
    assert fixture.startswith(s['localization'] + '\n')
    for token in ['URLSession.shared', 'import UIKit', 'import SwiftUI', 'dlopen(', 'SRPClient(']:
        assert token not in fixture, token
    for token in ['unknown-provider-fails-closed-', 'original-error-copy-unmodified-', 'baseline-reproduces-missing-owned-copy-', 'owned-title-english-fallback-', 'owned-title-source-fallback-', 'actual-schedule-format-']:
        assert token in fixture, token
    assert not (output / 'cases.json').exists()
    for name, digest in manifest['output_sha256'].items():
        assert hashlib.sha256((output / name).read_bytes()).hexdigest() == digest
    report = {
        'schema': 'setup-localization-static-contract-v1', 'status': 'pass',
        'baseline_key_coverage': 'fail_as_expected', 'baseline_missing': negative,
        'baseline_existing_source_missing': previous['missing'],
        'setup_view_except_typed_titles_and_exact_connection_overlay': 'byte_for_byte_unchanged',
        'exact_connection_scope_negative_control': 'unrelated_cancel_mutation_rejected',
        'overlay_keys': sorted(overlay_keys), 'overlay_russian_values': len(overlay_keys),
        'provider_prompt_keys': sorted(provider_prompt_keys),
        'provider_prompt_localized_values': len(provider_prompt_keys) * len(g.LANGUAGES),
        'startup_diagnosis_card_keys': sorted(startup_card_keys),
        'startup_card_missing_translation_mutation_cases': len(startup_card_mutation_checks),
        'startup_diagnostic_keys': sorted(startup_keys),
        'startup_missing_translation_mutation_cases': len(startup_mutation_checks),
        'reviewed_russian_corrections_sha256': hashlib.sha256(reviewed_bytes).hexdigest(),
        'reviewed_russian_correction_count': len(reviewed_russian),
        'retained_baseline_copy': current['retained_baseline_copy'],
        'inherited_source_copy_cases_retained': len(inherited_copy_cases),
        'pairing_keys': g.PAIRING_KEYS, 'identity_diagnostic_keys': sorted(identity_keys),
        'candidate_key_coverage': 'pass', 'key_count': current['key_count'],
        'localized_value_count': current['localized_value_count'],
        'missing_translation_mutation_cases': len(mutation_checks),
        'native_renderer_cases': 'generated_not_executed', 'swift_build': 'not_run',
        'expected_native_case_count': manifest['expected_native_case_count'],
        'strict_prose_and_original_copy': 'unchanged_except_exact_russian_fallback_and_two_format_additions',
        'display_renderer_bytes': 'unchanged_except_exact_on_screen_text',
        'live_language_helper_projection_sha256': '64512146a7d8e06e751f5b04a7f13f6e7abe605c92533f28e3be563782d969c4',
        'live_language_negative_mutations': 3,
        'source_sha256': manifest['source_sha256'], 'baseline_sha256': manifest['baseline_sha256']}
    (output / 'static-contract.json').write_text(json.dumps(report, indent=2) + '\n')
    print('SETUP_LOCALIZATION_STATIC_PASS baseline=fail_as_expected candidate=pass keys=' + str(current['key_count']) + ' localized_values=' + str(current['localized_value_count']) + ' swift_executed=false')

if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--candidate-root', '--livecontainer-root', dest='candidate_root', type=Path, required=True)
    p.add_argument('--baseline-root', type=Path, required=True)
    p.add_argument('--output', type=Path, required=True)
    a = p.parse_args()
    check(a.candidate_root, a.baseline_root, a.output)
