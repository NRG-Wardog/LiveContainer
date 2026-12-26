#!/usr/bin/env python3
"""Extract real Foundation-only service -> nested IPC -> UI copy paths. Never performs authentication."""
import argparse, hashlib, json, re, shutil, subprocess
from pathlib import Path

def block(source, anchor):
    if source.count(anchor) != 1: raise ValueError(f'Nonunique anchor {anchor!r}: {source.count(anchor)}')
    start=source.index(anchor); end=source.index('{',start)+1; depth=1
    while depth:
        depth+=(source[end]=='{')-(source[end]=='}'); end+=1
    return source[start:end]

def pure_model(source):
    start=source.index('public struct CombinedRefreshTargetPlan:')
    last=block(source,'public enum V3DiagnosticPresentation {')
    return source[start:source.index(last,start)+len(last)]

def profile_selection_closure(model, host):
    # The shared model spans both owners: SideStore declares the rejection
    # invariant, LiveContainer owns the evidence parser it names. Compose the
    # maintained declarations only when the model references them but does not
    # already carry them; never substitute a fixture-local model. Repeat to a
    # fixed point because each declaration names the other.
    declarations=(('V3ProfileSelectionInvariant','public enum V3ProfileSelectionInvariant:'),
                  ('V3ProfileSelectionEvidence','public struct V3ProfileSelectionEvidence:'),
                  ('V3InstallRetryDisposition','public enum V3InstallRetryDisposition:'),
                  ('V3InstallOrigin','public enum V3InstallOrigin:'),
                  ('V3InstallRecoveryAction','public enum V3InstallRecoveryAction:'),
                  ('V3InstallEvidence','public struct V3InstallEvidence:'))
    added=True
    while added:
        added=False
        for name,signature in declarations:
            if name in model and signature not in model:
                model+='\n'+block(host,signature)+'\n'
                added=True
    return model


# No app, authentication, credential, filesystem or native behavior in these boundaries.
MAPPER_BOUNDARY_DOUBLES = r"""
public struct ALTAppleAPISession: Sendable {}
public struct ALTAccount: Sendable { let appleID: String }
public struct ALTTeam: Sendable { let account: ALTAccount; let route: String }
func syntheticSession(_ route: String) -> ALTAppleAPISession { ALTAppleAPISession() }
public final class DeveloperPortalProxy: @unchecked Sendable { public static let shared = DeveloperPortalProxy() }
enum AnisetteKit { enum AnisetteError: Error {
    case invalidArgument, loaderFailed(reason: String), symbolMissing(name: String), readFailure
    case invalidResponse(reason: String), adiError(code: Int32, description: String)
    case librariesNotFound(reason: String), httpError(statusCode: Int, message: String)
} }
"""

def owned_init_rejection_boundary(authentication):
    # Compile-only type closure for the actual account-error mapper. The live
    # source type owns a native context and its response classifier; this wire
    # harness must not mint that evidence or simulate provider authentication.
    # A no-case enum is uninhabited: no fixture can construct this boundary.
    actual = block(authentication, 'public struct OwnedODAInitialProviderRejection:')
    constants = re.findall(r'^    public static let serverCode = -[0-9]+$', actual, re.M)
    if len(constants) != 1:
        raise ValueError('Expected exactly one immutable owned-init server code')
    return ('// Compile-only uninhabited error boundary; never authentication evidence.\n'
            'enum OwnedODAInitialProviderRejection: Error {\n' + constants[0] + '\n}\n')

def main():
    p=argparse.ArgumentParser(description=__doc__)
    for name in ['sources','sidestore-root','livecontainer-root','sidesign-root','output','auth-cases','profile-cases','registration-cases']:
        p.add_argument('--'+name,type=Path,required=name=='output')
    p.add_argument('--run',action='store_true'); a=p.parse_args()
    ss=a.sidestore_root or a.sources/'SideStore'; lc=a.livecontainer_root or a.sources/'LiveContainer'
    sign=a.sidesign_root or ss/'Dependencies/SideSign'
    paths={'service':ss/'AltStore/AppDelegate.swift','host':lc/'SideStoreSupport/SideStore.swift',
           'ui':lc/'LiveContainerSwiftUI/Views/V3UnifiedShell.swift',
           'operation':ss/'SideStore/Core/Operations/StandaloneOperations/SignInOperation.swift',
           'collector':sign/'Sources/Models/AuthenticationDiagnosticTrace.swift',
           'authentication':sign/'Sources/DeveloperPortal/Authentication.swift',
           'provenance':sign/'Sources/Models/AuthenticationHeaderProvenance.swift','constants':sign/'Sources/Constants.swift',
           'operation_errors':ss/'SideStore/Core/Operations/Errors/OperationError.swift',
           'portal_errors':sign/'Sources/Models/Errors.swift',
           'portal_observers':sign/'Sources/DeveloperPortal/DeveloperPortalAPI.swift',
           'anisette_errors':sign/'Sources/Anisette/AnisetteDataManager.swift',
           'archive_errors':sign/'Sources/Archiver/Archive.swift',
           'remote_errors':sign/'Sources/Anisette/ILoaderRemoteAnisette.swift',
           'minimuxer_mapping':ss/'SideStore/Core/DeviceApi/MinimuxerWrapper.swift',
           'registration_doubles':ss/'.ci/iloader-onboarding-scope/RegistrationDoubles.swift',
           'registration_cases':ss/'.ci/iloader-onboarding-scope/RegistrationCases.swift'}
    s={k:v.read_text() for k,v in paths.items()}
    finish=block(s['service'],'private func finish(id: String, response: [String: Any]) -> Bool')
    previous=block(s['service'],'func handleSignInResult(')
    assert 'V3AuthDiagnosticExport.terminal(' in finish and 'authenticationDiagnosticTrace.snapshot()' in finish
    assert 'V3AuthDiagnosticExport.previousFailure(' in previous and 'authenticationDiagnosticTrace.snapshot()' in previous
    assert 'AuthenticationDiagnosticTrace.current ?? AuthenticationDiagnosticTrace()' in s['operation']
    assert 'AuthenticationDiagnosticTrace.$current.withValue' in s['operation']
    assert 'UIPasteboard.general.string = auth.diagnostics(for: failure)' in s['ui']
    # The plain-words report goes on top; the complete technical text always follows it.
    copied=block(s['ui'],'func diagnostics(for failure: [String: Any]) -> String {')
    assert 'let details = Self.failureDetails(from: failure)\n        guard let signInReport else { return details }' in copied
    assert copied.rstrip('}').rstrip().endswith('+\n            "\\n\\nTECHNICAL DETAILS\\n" + details')
    for anchor in ['public struct V3ProvisioningCauseDiagnostic {','struct V3ProvisioningCauseError:',
                   'extension V3ProvisioningCauseDiagnostic {','public struct V3AuthenticationRequestSnapshot {','public struct V3AuthenticationHeaderProvenance {',
                   'public struct V3AuthenticationProviderObservation {','public enum V3AuthenticationDiagnostics {',
                   'public static func validatedSigningContext(']:
        assert block(s['service'],anchor)==block(s['host'],anchor),anchor
    assert block(s['service'],'public static func validatedEncodedSnapshot(')==block(s['collector'],'public static func validatedEncodedSnapshot(')
    for owner in ['service','host']:
        assert block(s[owner],'enum V3AuthFailureDiagnosticsPolicy {')==block(s['ui'],'enum V3AuthFailureDiagnosticsPolicy {')
    prelude='import Foundation\nimport CoreFoundation\n#if canImport(FoundationNetworking)\nimport FoundationNetworking\n#endif\n'
    wire=block(s['host'],'enum V3WireContract {')
    limit=re.findall(r'    static let responseLimit = [0-9_]+',wire); assert len(limit)==1
    operations=re.search(r'    static let operations: Set<String> = \[.*?\]', wire, re.S)
    assert operations is not None
    primitive='enum V3WireContract {\n'+limit[0]+'\n'+operations.group(0)+'\n'+block(wire,'static func strictBool(')+'\n'+block(wire,'static func strictInt(')+'\n}\n'
    service=prelude+profile_selection_closure(pure_model(s['service']), s['host'])+'\n'+primitive
    for anchor in ['enum V3AuthFailureDiagnosticsPolicy {','enum V3ResponseClassifier {','struct V3EncodedServiceResponse {','enum V3ResponseEncoder {']:
        service+=block(s['service'],anchor)+'\n'
    # Actual public constants are extracted, never substituted or used for requests.
    service+='enum Constants {\n'+block(s['constants'],'public enum GrandSlam {')+'\nstatic let defaultAccountRepairMessage = "Synthetic account repair message"\n}\n'
    # Real producer, original error enums, original account mapper, original guidance.
    # Only Apple/device side-effect boundaries and unused native error types are doubles.
    for key, anchor in [('operation_errors','public enum OperationError:'),
                        ('portal_errors','public enum DeveloperPortalError:'),
                        ('portal_errors','public struct AuthenticationResponseContext:'),
                        ('portal_errors','public enum ServerError:'),
                        ('portal_observers','public enum SideSignPortalDiagnostics {'),
                        ('remote_errors','public enum ILoaderRemoteError:')]:
        service+=block(s[key],anchor)+'\n'
    service+='enum SideSign {\n'+block(s['anisette_errors'],'public enum AnisetteError:')+'\nenum Archive {\n'+block(s['archive_errors'],'public enum Error:')+'\n}\n}\n'
    service+=MAPPER_BOUNDARY_DOUBLES+owned_init_rejection_boundary(s['authentication'])+s['registration_doubles']+'\n'
    service+=block(s['minimuxer_mapping'],'extension MinimuxerError {')+'\n'
    for anchor in ['enum V3AuthFailureKind:', 'struct V3ProvisioningReauthenticationIdentityError:',
                   'func v3ClassifyAuthError(', 'func v3IsAuthCancellation(', 'func v3AnisetteAttemptContext(',
                   'func v3AccountOperationFailure(', 'func v3CaptureAuthFailure(', 'func v3AccountUnderlyingError(',
                   'func v3OperationErrorGuidance(']:
        service+=block(s['service'],anchor)+'\n'
    marker='// V3_PROVISIONING_CAUSE_PRODUCER_V1:'
    assert s['operation'].count(marker)==1
    service+=s['operation'][s['operation'].index(marker):]+'\n'
    register=block(s['operation'],'private func registerCurrentDevice(')
    service+='final class RegistrationFixtureOperation {\nfunc debugLog(_ message: String) {}\n'+register+'\nfunc fixtureRegister(team: ALTTeam, session: ALTAppleAPISession) async throws -> ALTDevice { try await registerCurrentDevice(for: team, session: session) }\n}\n'
    service+=s['registration_cases']+'\n'

    here=Path(__file__).resolve().parent
    service+=(here/'service_harness.swift').read_text()
    host=prelude+pure_model(s['host'])+'\n'+primitive+block(s['host'],'enum V3CatalogRequestContext {')+'\n'
    for anchor in ['enum V3AuthFailureDiagnosticsPolicy {','enum V3AuthTimeoutDiagnosticRetentionPolicy {']:
        host+=block(s['ui'],anchor)+'\n'
    host+='enum V3ServiceBridge {\n'+block(wire,'static func strictBool(')+'\n'+block(wire,'static func strictInt(')+'\n}\n'
    copy=block(s['ui'],'static func failureDetails(from failure: [String: Any])')
    assert 'V3AuthFailureDiagnosticsPolicy.render(' in copy
    host+='enum V3AuthStore {\n'+copy+'\n}\n'
    terminal=block(s['ui'],'if ["completed", "authenticatedProvisioningIncomplete", "failed", "timedOut", "promptExpired", "cancelled"].contains(state) {')
    assert 'twoFactorTransientStep = nil' in terminal
    host+='\nfunc applyActualTerminalPresentation(state: String, transient: String?) -> (String?, Bool) {\nvar twoFactorTransientStep = transient\nvar provisioningRetryBlockedByActiveSession = true\nstruct Attempt { mutating func clear() {} }; var currentAttemptFailure = Attempt()\n'+terminal+'\nreturn (twoFactorTransientStep, provisioningRetryBlockedByActiveSession)\n}\n'
    host+=(here/'host_harness.swift').read_text()
    a.output.mkdir(parents=True,exist_ok=True)
    (a.output/'service.swift').write_text(service); (a.output/'host.swift').write_text(host)
    def digest(path): return hashlib.sha256(path.read_bytes()).hexdigest()
    manifest={'input_sha256':{k:digest(v) for k,v in paths.items()},'generated_sha256':{n:digest(a.output/n) for n in ['service.swift','host.swift']},
              'status':'generated_not_compiled','routes':['actual service previousFailure','actual service terminal','actual binary plist encoder',
              'actual host nested result classifier','actual CombinedFailure.decode','actual UI render and copy body','strict pc1 malformed/dense context','actual registerCurrentDevice and account mapper']}
    (a.output/'sources.json').write_text(json.dumps(manifest,indent=2)+'\n')
    if a.run:
        swift=shutil.which('swiftc')
        if not swift: raise SystemExit('Swift unavailable; compile and execution NOT RUN')
        if not a.auth_cases or not a.profile_cases or not a.registration_cases: raise SystemExit('--run requires auth, profile and registration producer exports')
        for name in ['service','host']: subprocess.run([swift,'-swift-version','5',str(a.output/(name+'.swift')),'-o',str(a.output/name)],check=True)
        fixture=a.output/'wire-cases.plist'
        subprocess.run([str(a.output/'service'),str(fixture),str(a.auth_cases),str(a.profile_cases),str(a.registration_cases)],check=True)
        subprocess.run([str(a.output/'host'),str(fixture)],check=True)
        manifest['status']='fake_service_host_copy_passed'; (a.output/'sources.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print('WIRE_FIXTURE_COMPILED_AND_EXECUTED' if a.run else 'WIRE_FIXTURE_GENERATED')
if __name__=='__main__': main()
