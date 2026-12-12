import Foundation

// Platform models only. Identity, authorization and rejection decisions come
// from the extracted production source in Fixture.swift.

struct FixtureCertificate: Equatable {
    let serial: String
    let data: Data
    let expiry: Date
    var serialNumber: String { serial }
}

final class ALTProvisioningProfile {
    var bundleIdentifier: String
    var expirationDate: Date
    var certificates: [FixtureCertificate]
    var teamIdentifier: String
    var uuid: String
    var data: Data

    init(bundleIdentifier: String, expirationDate: Date, certificates: [FixtureCertificate],
         teamIdentifier: String = "TEAM", uuid: String, data: Data) {
        self.bundleIdentifier = bundleIdentifier
        self.expirationDate = expirationDate
        self.certificates = certificates
        self.teamIdentifier = teamIdentifier
        self.uuid = uuid
        self.data = data
    }
}

final class InstalledExtension {
    var bundleIdentifier: String
    var resignedBundleIdentifier: String
    init(bundleIdentifier: String, resignedBundleIdentifier: String) {
        self.bundleIdentifier = bundleIdentifier
        self.resignedBundleIdentifier = resignedBundleIdentifier
    }
}

final class InstalledApp {
    var bundleIdentifier: String
    var resignedBundleIdentifier: String
    var appExtensions: [InstalledExtension]
    var expirationDate: Date
    init(bundleIdentifier: String, resignedBundleIdentifier: String,
         appExtensions: [InstalledExtension] = [], expirationDate: Date) {
        self.bundleIdentifier = bundleIdentifier
        self.resignedBundleIdentifier = resignedBundleIdentifier
        self.appExtensions = appExtensions
        self.expirationDate = expirationDate
    }
}

final class ALTApplication {
    var bundleIdentifier: String
    var appExtensions: [ALTApplication]
    init(bundleIdentifier: String, appExtensions: [ALTApplication] = []) {
        self.bundleIdentifier = bundleIdentifier
        self.appExtensions = appExtensions
    }
}

final class InstallAppOperationContext {
    var bundleIdentifier = "app"
    var targetBundleIdentifier = "app"
    var targetAppBundle: ALTApplication?
    var useMainProfile = false
    var validatedReuseMain = false
    var isPreservationRefresh = false
    var previouslyReusedExtensionIdentifiers: Set<String> = []
}

enum StoreApp {
    static let altstoreAppID = "com.SideStore.SideStore"
}

func debugLog(_ value: String) {}

struct ProfileSelection {
    let profiles: [ALTProvisioningProfile]
    let certificateSerial: String
    let certificateExpiry: Date
    let certificateData: Data
}
