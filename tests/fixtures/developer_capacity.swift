import Foundation

// Controlled rows only: this fixture never contacts Apple or SideStore.
var checks = 0
func check(_ condition: Bool, _ name: String) {
    precondition(condition, name)
    checks += 1
}

let now = Date()

// Free account: the documented 10-App-ID policy plus the observed inventory.
let freeRow: [String: Any] = [
    "accountType": "free", "teamIdentifier": "TEAM123456", "applicableLimit": 10,
    "limitBasis": "freeAccountPolicy", "registeredAppIDs": 7, "expiredAppIDs": 1,
    "availabilityKind": "upperBound", "availableAppIDs": 4, "activeAppLimit": 3,
    "activeAppUsage": 2, "activeAppLimitIncludesExtensions": false,
    "observedAt": now, "authority": "authoritative"
]
let free = V3DeveloperCapacity(freeRow)
check(free != nil, "free-parses")
check(free?.applicableLimit == 10, "free-limit")
check(free?.availability == .upperBound(4), "free-upper-bound")
check(free?.registeredAppIDs == 7, "free-registered")
check(free?.expiredAppIDs == 1, "free-expired")
check(free?.activeAppLimit == 3, "free-active-limit")
check(free?.activeAppUsage == 2, "free-active-usage")
check(free?.authority == .authoritative, "free-authority")
check(free?.authority(at: now.addingTimeInterval(60)) == .authoritative, "free-authority-fresh")
check(free?.authority(at: now.addingTimeInterval(3600)) == .stale, "free-authority-ages-to-stale")
check(free?.isFreeAccount == true, "free-type")

// Paid/unknown limit: the field must be absent, never filled in.
let paid = V3DeveloperCapacity(["accountType": "individual", "availabilityKind": "unknown",
                                "unknownReason": "accountLimitNotPublished"])
check(paid != nil, "paid-parses")
check(paid?.applicableLimit == nil, "paid-no-invented-limit")
check(paid?.availability == .unknown("accountLimitNotPublished"), "paid-unknown")
check(paid?.isFreeAccount == false, "paid-type")

// Malformed rows are unavailable, not zero.
check(V3DeveloperCapacity([:]) == nil, "missing-everything")
check(V3DeveloperCapacity(["accountType": "free"]) == nil, "missing-availability")
check(V3DeveloperCapacity(["accountType": "free", "availabilityKind": "upperBound"]) == nil, "missing-number")
check(V3DeveloperCapacity(["accountType": "free", "availabilityKind": "upperBound", "availableAppIDs": -1]) == nil, "negative-number")
check(V3DeveloperCapacity(["accountType": "free", "availabilityKind": "upperBound", "availableAppIDs": true]) == nil, "boolean-is-not-a-number")
check(V3DeveloperCapacity(["accountType": "free", "availabilityKind": "unknown",
                           "observedAt": Date(timeIntervalSinceReferenceDate: .infinity)])?.observedAt == nil, "nonfinite-date")
check(V3DeveloperCapacity(["accountType": "free", "availabilityKind": "unknown",
                           "authority": "invented"])?.authority == .unavailable, "unknown-authority")

// Clone requirements: one main App ID satisfies both team-suffixed and plain
// candidates; extensions are independent.
let reuseTeam = V3CloneCapacityPolicy.plan(
    mainCandidates: ["com.kdt.LiveContainer2", "com.kdt.LiveContainer2.TEAM123456"],
    extensionIdentifiers: [], registeredBundleIDs: ["com.kdt.livecontainer2.team123456"],
    availability: .upperBound(3))
check(reuseTeam.reusableMain == "com.kdt.livecontainer2.team123456", "reuse-team-suffix-case-insensitive")
check(reuseTeam.requiredNewMain == 0, "reuse-main-no-new")
check(reuseTeam.missingCount == 0, "reuse-main-missing-zero")

let reuseBase = V3CloneCapacityPolicy.plan(
    mainCandidates: ["com.kdt.LiveContainer2", "com.kdt.LiveContainer2.TEAM123456"],
    extensionIdentifiers: [], registeredBundleIDs: ["com.kdt.LiveContainer2"],
    availability: .upperBound(3))
check(reuseBase.reusableMain == "com.kdt.LiveContainer2", "reuse-base")

let expiredReuse = V3CloneCapacityPolicy.plan(
    mainCandidates: ["com.kdt.LiveContainer2"],
    extensionIdentifiers: [], registeredBundleIDs: ["com.kdt.LiveContainer2"],
    expiredBundleIDs: ["com.kdt.LiveContainer2"],
    availability: .upperBound(0))
check(expiredReuse.reusableMain == nil, "expired-not-reusable")
check(expiredReuse.requiredNewMain == 1, "expired-counted-new")
check(expiredReuse.decision == .insufficient(required: 1, available: 0), "expired-insufficient")

let newMain = V3CloneCapacityPolicy.plan(
    mainCandidates: ["com.kdt.LiveContainer3"], extensionIdentifiers: [],
    registeredBundleIDs: [], availability: .upperBound(0))
check(newMain.requiredNewMain == 1, "new-main")
check(newMain.decision == .insufficient(required: 1, available: 0), "new-main-insufficient")

let exactly = V3CloneCapacityPolicy.plan(
    mainCandidates: ["com.kdt.LiveContainer3"], extensionIdentifiers: ["com.kdt.LiveContainer3.share"],
    registeredBundleIDs: ["com.kdt.LiveContainer3.share"], availability: .exact(1))
check(exactly.missingCount == 1, "extension-reuse-missing-main")
check(exactly.decision == .sufficientExact, "exact-exactly-sufficient")

let unknown = V3CloneCapacityPolicy.plan(
    mainCandidates: ["com.kdt.LiveContainer3"], extensionIdentifiers: [],
    registeredBundleIDs: ["com.kdt.LiveContainer3"], availability: .unknown("inventoryUnavailable"))
check(unknown.decision == .unknown, "unknown-decision")

let noInventory = V3CloneCapacityPolicy.plan(
    mainCandidates: ["com.kdt.LiveContainer3"], extensionIdentifiers: [],
    registeredBundleIDs: nil, availability: .upperBound(3))
check(noInventory.decision == .unknown, "no-inventory-is-unknown")
check(noInventory.missingCount == 1, "no-inventory-does-not-reuse")

// Extension-dependent requirement: each embedded extension is one more App ID.
let withExtensions = V3CloneCapacityPolicy.plan(
    mainCandidates: ["com.kdt.LiveContainer"], extensionIdentifiers: [
        "com.kdt.LiveContainer.share", "com.kdt.LiveContainer.process", "com.kdt.LiveContainer.launch"],
    registeredBundleIDs: ["com.kdt.LiveContainer", "com.kdt.LiveContainer.share"],
    availability: .upperBound(1))
check(withExtensions.requiredNewExtensions == 2, "extensions-two-missing")
check(withExtensions.missingCount == 2, "extensions-total-missing")
check(withExtensions.decision == .insufficient(required: 2, available: 1), "extensions-insufficient")

// Preflight states.
let ready = V3CloneInstallPreflightPolicy.evaluate(cloneName: "LiveContainer2", capacity: free,
    registeredBundleIDs: ["com.kdt.LiveContainer2.TEAM123456"], extensionIdentifiers: [])
check(ready.state == .ready, "preflight-ready")
check(!ready.blocks, "preflight-ready-not-blocked")
check(!ready.offersRefresh, "preflight-ready-no-refresh")

let staleCapacity = V3DeveloperCapacity(freeRow.merging(["authority": "stale"]) { _, new in new })
let stale = V3CloneInstallPreflightPolicy.evaluate(cloneName: "LiveContainer2", capacity: staleCapacity,
    registeredBundleIDs: ["com.kdt.LiveContainer2"], extensionIdentifiers: [])
check(stale.state == .unknown, "preflight-stale-unknown")
check(stale.offersRefresh, "preflight-stale-offers-refresh")

let noCapacity = V3DeveloperCapacity(freeRow.merging(["availableAppIDs": 0]) { _, new in new })
let blocked = V3CloneInstallPreflightPolicy.evaluate(cloneName: "LiveContainer2", capacity: noCapacity,
    registeredBundleIDs: Array(repeating: "com.example.registered", count: 10), extensionIdentifiers: [])
check(blocked.state == .blocked, "preflight-blocked")
check(blocked.blocks, "preflight-blocks")
check(blocked.summary.hasPrefix("Not enough App IDs: 1 needed, 0 left."), "preflight-blocked-summary")
check(ready.summary.hasPrefix("This needs no new App ID."), "preflight-ready-summary")
let one = V3CloneInstallPreflightPolicy.evaluate(cloneName: "LiveContainer3", capacity: free,
    registeredBundleIDs: ["com.kdt.LiveContainer2"], extensionIdentifiers: [])
check(one.summary.hasPrefix("This needs one new App ID.\nYour Apple account has"), "preflight-one-summary")
let two = V3CloneInstallPreflightPolicy.evaluate(cloneName: "LiveContainer3", capacity: free,
    registeredBundleIDs: ["com.kdt.LiveContainer2"], extensionIdentifiers: ["com.kdt.LiveContainer3.share"])
check(two.summary.hasPrefix("This needs 2 new App IDs.\nYour Apple account has"), "preflight-two-summary")
check(ready.summary.hasSuffix("\nActive apps: 2 of 3"), "preflight-active-apps")
// SideStore counts active apps for free accounts only and sends 0 for the others. That 0 is no fact.
let paidRow = freeRow.merging(["accountType": "individual", "activeAppUsage": 0]) { _, new in new }
let paidQuestion = V3CloneInstallPreflightPolicy.evaluate(cloneName: "LiveContainer3", capacity: V3DeveloperCapacity(paidRow),
    registeredBundleIDs: [], extensionIdentifiers: [])
check(paidQuestion.state == .ready && paidQuestion.summary.hasPrefix("This needs one new App ID.\n"), "preflight-paid-summary")
check(!paidQuestion.summary.contains("Active apps"), "preflight-paid-no-active-apps")

let unavailable = V3CloneInstallPreflightPolicy.evaluate(cloneName: "LiveContainer3", capacity: nil,
    registeredBundleIDs: nil, extensionIdentifiers: [])
check(unavailable.state == .unavailable, "preflight-unavailable")
check(unavailable.offersRefresh, "preflight-unavailable-offers-refresh")
check(unavailable.summary.contains("could not be checked. Tap Refresh Capacity"), "preflight-unavailable-summary")

// The generated clone packaging strips PlugIns, so LC2/LC3 require no
// extension identifier; a full IPA with extensions is never assumed zero.
check(LCClonePackaging.generatedCloneExtensionIdentifiers.isEmpty, "clone-packaging-no-extensions")

print("DEVELOPER_CAPACITY_PASS cases=\(checks)")
