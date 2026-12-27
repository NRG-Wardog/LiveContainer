import Foundation

// V3_SECONDARY_CONTAINER_V1: LiveContainer2 and LiveContainer3 open shared apps and nothing else.
// Signing in, installing and refreshing belong to the first LiveContainer, which has SideStore.
enum V3SecondaryContainerGuide {
    static let title = "This LiveContainer opens shared apps"
    static let purpose = "It lets you keep two apps open at the same time: one in LiveContainer and one here."
    static let elsewhere = "Signing in, installing and refreshing stay in LiveContainer, the one you installed first."
    static let missing = "LiveContainer is not installed. Install it again to sign in, install or refresh apps."
    static let empty = "No shared apps yet"

    /// Links to a page or an action of SideStore.
    static func belongsToFirst(_ url: URL) -> Bool {
        if ["http", "https", "sidestore"].contains(url.scheme?.lowercased() ?? "") { return true }
        switch url.host?.lowercased() {
        case "source", "setup", "refresh": return true
        case "livecontainer-launch":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return query.contains { $0.name == "bundle-name" && $0.value == "builtinSideStore" }
        default: return false
        }
    }
}

/// How an app gets into another LiveContainer. The steps name pages and buttons as the app does.
enum V3SharedAppGuide: CaseIterable {
    /// Read in the other LiveContainer, or in the first one.
    case here, elsewhere

    static let afterwards = "The app stays in LiveContainer too and keeps its data. While it is open in one of them, tapping it in the other one takes you there."

    var title: String {
        switch self {
        case .here: return "Show an App Here"
        case .elsewhere: return "Show an App in Another LiveContainer"
        }
    }

    var steps: [String] {
        [
            "In LiveContainer, open Apps.",
            "Under LiveContainer Guests, hold the app and tap Settings.",
            "Tap Convert to Shared App, then Move.",
            self == .here ? "Come back here. The app is now under Apps."
                : "Open the other LiveContainer. The app is under Apps there.",
        ]
    }
}

// V3_CONTAINER_BUILDS_V1: LiveContainer2 and LiveContainer3 are copies of this app. An update of LiveContainer does
// not change them, and a copy from an earlier version can write into the plan of automatic refresh.
enum V3ContainerBuilds {
    static let key = "LCContainerBuilds"

    /// A copy that did not write down the build of this app.
    struct Copy: Equatable, Identifiable {
        let name: String
        /// It wrote down another build. Without this it wrote down none: nobody has opened it yet, or it is from
        /// before copies did that. Only opening it tells the two apart.
        let isFromAnotherBuild: Bool
        var id: String { name }

        var title: String { isFromAnotherBuild ? "\(name) may be from an earlier version" : "Open \(name) once" }
        var advice: String {
            isFromAnotherBuild
                ? "An update of LiveContainer does not change it. Install it again above, then open it once. Its apps and data stay."
                : "After that, LiveContainer knows which version it is. If this notice stays, install it again above and open it once more. Its apps and data stay."
        }
    }

    static var own: String? { Bundle.main.object(forInfoDictionaryKey: "LCBuilderCommit") as? String }

    /// A copy writes down which build it is from, each time it starts.
    static func remember(_ build: String?, for scheme: String?, in store: UserDefaults) {
        guard let build, !build.isEmpty, let scheme = scheme?.lowercased(), scheme != "livecontainer" else { return }
        var builds = store.dictionary(forKey: key) as? [String: String] ?? [:]
        guard builds[scheme] != build else { return }
        builds[scheme] = build
        store.set(builds, forKey: key)
    }

    /// The installed copies that may be older than this app.
    static func older(than build: String?, installed: [String], in store: UserDefaults) -> [Copy] {
        guard let build, !build.isEmpty else { return [] }
        let builds = store.dictionary(forKey: key) as? [String: String] ?? [:]
        return installed.map { $0.lowercased() }.filter { $0 != "livecontainer" && builds[$0] != build }.map {
            Copy(name: $0.replacingOccurrences(of: "livecontainer", with: "LiveContainer"), isFromAnotherBuild: builds[$0] != nil)
        }
    }
}

/// The folder with the shared apps, compared with the list on the screen.
enum V3SharedAppFolder {
    struct Change: Equatable {
        let added: [String]
        let removed: Set<String>
    }

    /// An app that is being signed or started stays in the list until that is over.
    static func change(listed: Set<String>, busy: Set<String>, folder: [String]) -> Change {
        let apps = Set(folder.filter { $0.hasSuffix(".app") })
        return Change(added: apps.subtracting(listed).sorted(), removed: listed.subtracting(apps).subtracting(busy))
    }

    /// While an app is signed, its Info.plist carries another identifier and keeps its own one as
    /// LCBundleIdentifier. LCAppInfo would write that back in the middle of the signing.
    static func isReady(_ info: [String: Any]?) -> Bool {
        info?["CFBundleIdentifier"] is String && info?["LCBundleIdentifier"] == nil
    }

    /// The other LiveContainer opened the app first and gave it a data folder.
    static func hasDataFolder(_ saved: [String: Any]?) -> Bool {
        (saved?["LCContainers"] as? [[String: Any]])?.contains { ($0["folderName"] as? String)?.isEmpty == false } ?? false
    }
}
