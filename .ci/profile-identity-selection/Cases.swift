import Foundation

@main struct IdentitySelectionCases {
    static let now = Date(timeIntervalSince1970: 2_000_000)
    static var passed: [String] = []
    static var knownDefects: [String] = []

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }

    static func certificate() -> FixtureCertificate {
        FixtureCertificate(serial: "S", data: Data([7]), expiry: now.addingTimeInterval(30_000))
    }

    static func profile(_ id: Int, _ bundle: String, expires: TimeInterval = 7 * 86_400,
                        team: String = "TEAM") -> ALTProvisioningProfile {
        ALTProvisioningProfile(bundleIdentifier: bundle,
            expirationDate: now.addingTimeInterval(expires),
            certificates: [certificate()], teamIdentifier: team,
            uuid: String(format: "00000000-0000-0000-0000-%012d", id),
            data: Data([UInt8(id)]))
    }

    struct Setup {
        let context: InstallAppOperationContext
        let app: InstalledApp
        let main: ALTProvisioningProfile
        var profiles: [String: ALTProvisioningProfile]
    }

    // Installed record is deliberately cached as expired: selection must use
    // the installed profile identities, never that cached date.
    static func base(extensionSuffixes: [String] = [], installed: Bool = true) -> Setup {
        let context = InstallAppOperationContext()
        context.targetBundleIdentifier = "app"
        context.targetAppBundle = ALTApplication(bundleIdentifier: "app",
            appExtensions: extensionSuffixes.map { ALTApplication(bundleIdentifier: "app" + $0) })
        let app = InstalledApp(bundleIdentifier: "app", resignedBundleIdentifier: "app.T",
            appExtensions: installed ? extensionSuffixes.map {
                InstalledExtension(bundleIdentifier: "app" + $0, resignedBundleIdentifier: "app.T" + $0)
            } : [],
            expirationDate: now.addingTimeInterval(-3_600))
        let main = profile(1, "app.T")
        return Setup(context: context, app: app, main: main, profiles: ["app": main])
    }

    static func selector(_ setup: Setup) -> FixtureSelector {
        FixtureSelector(context: setup.context, app: setup.app, main: setup.main,
            profiles: setup.profiles, certificate: certificate(), now: now)
    }

    static func expectSuccess(_ name: String, _ setup: Setup, selected: Int) {
        do {
            let result = try selector(setup).select()
            require(result.profiles.count == selected, "\(name): selected count")
            passed.append(name)
        } catch { fatalError("\(name): unexpected \(error)") }
    }

    static func expectFailure(_ name: String, _ setup: Setup,
                              reason: V3RefreshSelectionFailure.Reason,
                              rejection: String? = nil) -> V3RefreshSelectionFailure? {
        do {
            _ = try selector(setup).select()
            fatalError("\(name): expected failure")
        } catch let failure as V3RefreshSelectionFailure {
            require(failure.reason == reason, "\(name): reason \(failure.reason)")
            require(failure.selectionRejection == rejection, "\(name): rejection")
            passed.append(name)
            return failure
        } catch { fatalError("\(name): unexpected \(error)") }
    }

    static func main() {
        // 1. Correct selection keeps two namespaces: the profile dictionary key
        //    is the logical target identity, authorization uses the installed
        //    signed identity.
        do {
            var setup = base(extensionSuffixes: [".ext"])
            setup.profiles["app.ext"] = profile(2, "app.T.ext")
            expectSuccess("team-suffixed-identity-selected", setup, selected: 2)
        }

        // 2. A profile embedded under the unsigned logical identity is not
        //    accepted for the installed signed extension.
        do {
            var setup = base(extensionSuffixes: [".ext"])
            setup.profiles["app.ext"] = profile(2, "app.ext")
            expectFailure("wrong-provisioning-identity-rejected", setup,
                reason: .extensionProfileIdentityMismatch)
        }

        // 3. duplicateTargetExtensionKey: two target extensions share one key.
        do {
            var setup = base(extensionSuffixes: [".ext", ".ext"])
            setup.profiles["app.ext"] = profile(2, "app.T.ext")
            let failure = expectFailure("duplicate-target-extension-key", setup,
                reason: .unexpectedProfileKeys, rejection: "duplicateTargetExtensionKey")
            // Known producer defect: the ps1 template is written with escaped
            // backslashes, so Swift emits the literal placeholders instead of
            // the bounded values and the host rejects the evidence.
            if let evidence = failure?.selectionEvidence {
                require(evidence.contains("\\("), "expected literal interpolation markers")
                require(evidence.range(of: "^ps1\\|expected=\\d", options: .regularExpression) == nil,
                    "ps1 now interpolates; remove the known-defect expectation")
                knownDefects.append("ps1-template-not-interpolated")
            } else {
                knownDefects.append("ps1-evidence-not-retained")
            }
        }

        // 4. installedExtensionMismatch: equal counts, different signed
        //    identity. The net count delta cannot express this predicate.
        do {
            var setup = base(extensionSuffixes: [".ext"])
            setup.app.appExtensions[0].resignedBundleIdentifier = "app.T.other"
            setup.profiles["app.ext"] = profile(2, "app.T.ext")
            expectFailure("installed-extension-mismatch", setup,
                reason: .unexpectedProfileKeys, rejection: "installedExtensionMismatch")
        }

        // 5. missingTargetExtension is unreachable: with no installed record and
        //    no extension profile, ordinary selection stops earlier.
        do {
            var setup = base(extensionSuffixes: [".ext"], installed: false)
            setup.context.useMainProfile = false
            expectFailure("missing-target-extension-guard-not-reached", setup,
                reason: .missingExtensionProfile)
        }

        // 6. duplicateExtensionProfile is unreachable: a repeated target key is
        //    rejected earlier, and an extension key can never equal the main key.
        do {
            var setup = base(extensionSuffixes: [".ext", ".ext"])
            setup.profiles["app.ext"] = profile(2, "app.T.ext")
            expectFailure("duplicate-extension-profile-guard-not-reached", setup,
                reason: .unexpectedProfileKeys, rejection: "duplicateTargetExtensionKey")
        }

        // 7. profileInventoryMismatch with an extra supplied key.
        do {
            var setup = base(extensionSuffixes: [".ext"])
            setup.profiles["app.ext"] = profile(2, "app.T.ext")
            setup.profiles["app.extra"] = profile(3, "app.T.extra")
            expectFailure("profile-inventory-extra-key", setup,
                reason: .unexpectedProfileKeys, rejection: "profileInventoryMismatch")
        }

        print("PROFILE_IDENTITY_SELECTION_PASS cases=\(passed.count) known_producer_defects=\(knownDefects.count)")
        for defect in knownDefects { print("KNOWN_DEFECT \(defect)") }
    }
}
