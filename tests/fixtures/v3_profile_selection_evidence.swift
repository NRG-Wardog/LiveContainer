import Foundation

// Executable contract cases. Compiled together with
// SideStoreSupport/V3ProfileSelectionEvidence.swift; no pipeline or device IO.

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

func evidence(expected: Int = 3, actual: Int = 2, missing: Int? = nil, unexpected: Int? = nil,
              identity: String = "duplicateTarget",
              cached: String = "2026-12-17T00:00:00Z",
              authoritative: String = "2026-12-10T00:00:00Z",
              source: String = "mixed", at: String = "2026-12-11T12:00:00Z",
              certificate: String = "valid", preservation: String = "notApplicable") -> String {
    let missing = missing ?? max(0, expected - actual)
    let unexpected = unexpected ?? max(0, actual - expected)
    return "ps1|expected=\(expected)|actual=\(actual)|missing=\(missing)|unexpected=\(unexpected)|identity=\(identity)|cached=\(cached)|authoritative=\(authoritative)|source=\(source)|at=\(at)|certificate=\(certificate)|preservation=\(preservation)"
}

// Every named invariant maps to exactly one identity token and parses.
let invariantCases: [(V3ProfileSelectionInvariant, String)] = [
    (.duplicateTargetExtensionKey, evidence()),
    (.installedExtensionMismatch, evidence(expected: 2, actual: 3, identity: "unexpectedInstalled")),
    (.missingTargetExtension, evidence(expected: 3, actual: 3, identity: "missingTarget")),
    (.duplicateExtensionProfile, evidence(expected: 3, actual: 2, identity: "duplicateProfile")),
    (.profileInventoryMismatch, evidence(expected: 3, actual: 4, identity: "inventoryMismatch")),
]
for (invariant, wire) in invariantCases {
    guard let parsed = V3ProfileSelectionEvidence(wire) else {
        preconditionFailure("did not parse \(invariant.rawValue)")
    }
    expect(parsed.isConsistent(withRejection: invariant.rawValue), "\(invariant.rawValue) identity mapping")
    expect(parsed.isConsistent(withRejection: nil) == (parsed.identity == .matched),
        "\(invariant.rawValue) orphan mapping")
}
expect(V3ProfileSelectionInvariant.missingTargetExtension.isReachable == false, "missing-target unreachable")
expect(V3ProfileSelectionInvariant.duplicateExtensionProfile.isReachable == false, "duplicate-profile unreachable")
expect(V3ProfileSelectionInvariant.duplicateTargetExtensionKey.isReachable, "duplicate-target reachable")
expect(V3ProfileSelectionInvariant.installedExtensionMismatch.isReachable, "installed-mismatch reachable")
expect(V3ProfileSelectionInvariant.profileInventoryMismatch.isReachable, "inventory-mismatch reachable")

// An inventory mismatch always has extra supplied keys because allowedKeys is
// a subset of the supplied keys, so its count delta is sufficient. The parser
// still accepts an equal-count row for forward compatibility.
let swappedInventory = V3ProfileSelectionEvidence(evidence(
    expected: 3, actual: 3, identity: "inventoryMismatch"))!
expect(V3ProfileSelectionInvariant.profileInventoryMismatch.countDeltaIsSufficient,
    "inventory mismatch count delta is sufficient")
expect(!V3ProfileSelectionInvariant.installedExtensionMismatch.countDeltaIsSufficient,
    "installed mismatch counts are not sufficient")

// An identity token from another invariant is not proof for this rejection.
let duplicateTarget = V3ProfileSelectionEvidence(evidence())!
expect(!duplicateTarget.isConsistent(withRejection: "profileInventoryMismatch"),
    "wrong identity for rejection must be rejected")
expect(!duplicateTarget.isConsistent(withRejection: "notAnInvariant"), "unknown rejection")

// Matched identity is only plausible with no count differences.
let matched = V3ProfileSelectionEvidence(evidence(
    expected: 1, actual: 1, identity: "matched", cached: "unavailable", source: "readback"))!
expect(matched.isConsistent(withRejection: nil) && matched.isPlausibleMatch, "matched identity")
expect(!V3ProfileSelectionEvidence(evidence(
    expected: 2, actual: 1, identity: "matched"))!.isPlausibleMatch, "matched identity with counts")

// Bounded shape: exact field order, unique fields, canonical UTC dates,
// consistent counts and source.
let invalid = [
    evidence().replacingOccurrences(of: "expected=3", with: "expected=03"),
    evidence().replacingOccurrences(of: "expected=3|actual=2", with: "actual=2|expected=3"),
    evidence(missing: 0),
    evidence(cached: "2026-12-17T00:00:00+00:00"),
    evidence(cached: "2026-12-17"),
    evidence(at: "not-a-date"),
    evidence(authoritative: "unavailable", source: "readback"),
    evidence(source: "cachedOnly"),
    evidence(identity: "somethingElse"),
    evidence(certificate: "revoked"),
    evidence(preservation: "authorizationPreserved"),
    evidence() + "|extra=1",
    evidence(expected: 1025, actual: 1025),
    String(repeating: "a", count: 321),
]
for (index, wire) in invalid.enumerated() {
    expect(V3ProfileSelectionEvidence(wire) == nil, "invalid evidence accepted at index \(index)")
}

// `unavailable` is the only non-date sentinel, and it must agree with the
// declared source.
let unavailableCached = V3ProfileSelectionEvidence(evidence(
    cached: "unavailable", source: "readback"))!
expect(unavailableCached.cached == nil && unavailableCached.authoritative != nil, "unavailable cached sentinel")
let unavailableAuthoritative = V3ProfileSelectionEvidence(evidence(
    authoritative: "unavailable", source: "cachedOnly"))!
expect(unavailableAuthoritative.cached != nil && unavailableAuthoritative.authoritative == nil,
    "unavailable authoritative sentinel")

print("PROFILE_SELECTION_EVIDENCE_PASS")
