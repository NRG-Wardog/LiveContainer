import Foundation

// Executable policy cases. Compiled together with
// SideStoreSupport/V3ExpirationReconciliation.swift; no UIKit or device IO.

let now = Date(timeIntervalSince1970: 2_000_000)
let hour: TimeInterval = 3600
let day: TimeInterval = 24 * hour

func readback(_ scope: V3ExpirationScope, _ expiration: Date, at observedAt: Date = now,
              identity: Bool = true, source: V3ExpirationSource = .installedProfileReadback,
              runID: String? = nil) -> V3ExpirationObservation {
    V3ExpirationObservation(scope: scope, source: source, identifier: "com.example.target",
        expiration: expiration, observedAt: observedAt, identityVerified: identity, runID: runID)
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

// 1. Cached metadata is valid but the installed profile has expired. The
//    readback wins and the stale cache is reported as a conflict.
let cachedValidActualExpired = V3ExpirationReconciliation.resolve(
    cached: now.addingTimeInterval(7 * day), cachedObservedAt: now,
    observations: [readback(.mainApp, now.addingTimeInterval(-hour))], now: now)
expect(cachedValidActualExpired.validity == .expired, "cached valid must not hide an expired profile")
expect(cachedValidActualExpired.isExpired && cachedValidActualExpired.needsRecovery, "expired app needs recovery")
expect(cachedValidActualExpired.cachedMetadataConflicts, "cache/readback conflict must be visible")
expect(cachedValidActualExpired.hasAuthoritativeReadback, "installed readback is authoritative")

// 2. Cached metadata says expired but the exact installed profile is valid.
//    Authoritative evidence wins in this direction too.
let cachedExpiredActualValid = V3ExpirationReconciliation.resolve(
    cached: now.addingTimeInterval(-day), cachedObservedAt: now,
    observations: [readback(.mainApp, now.addingTimeInterval(7 * day))], now: now)
expect(cachedExpiredActualValid.validity == .verified, "authoritative valid readback must win over stale cache")
expect(cachedExpiredActualValid.cachedMetadataConflicts, "inverse conflict must be visible")

// 3. The signing certificate expires before the profile. The certificate caps
//    the aggregate even when the profile readback is fresh and valid.
let certificateExpired = V3ExpirationReconciliation.resolve(
    cached: now.addingTimeInterval(7 * day),
    observations: [readback(.mainApp, now.addingTimeInterval(7 * day)),
                   readback(.certificate, now.addingTimeInterval(-hour), source: .certificateObservation)],
    now: now)
expect(certificateExpired.validity == .expired, "expired certificate must expire the target")
expect(certificateExpired.certificateLimited && certificateExpired.limitingScope == .certificate,
    "certificate must be the limiting observation")
let certificateCaps = V3ExpirationReconciliation.resolve(
    observations: [readback(.mainApp, now.addingTimeInterval(30 * day)),
                   readback(.certificate, now.addingTimeInterval(10 * day), source: .certificateObservation)],
    now: now)
expect(certificateCaps.validity == .verified && certificateCaps.effectiveExpiration == now.addingTimeInterval(10 * day),
    "certificate must cap a longer profile")

// 4. A required extension expires before the main app. The aggregate is the
//    shortest lifetime and names the extension.
let extensionExpired = V3ExpirationReconciliation.resolve(
    cached: now.addingTimeInterval(7 * day),
    observations: [readback(.mainApp, now.addingTimeInterval(7 * day)),
                   readback(.appExtension, now.addingTimeInterval(-hour))],
    now: now)
expect(extensionExpired.validity == .expired, "expired extension must expire the app")
expect(extensionExpired.limitingScope == .appExtension, "extension must be the limiting observation")

// 5. Missing authoritative profile: cached metadata alone is never verified.
let missingAuthoritative = V3ExpirationReconciliation.resolve(
    cached: now.addingTimeInterval(7 * day), cachedObservedAt: now, observations: [], now: now)
expect(missingAuthoritative.validity == .unverified, "cached-only expiration is not verified")
expect(!missingAuthoritative.hasAuthoritativeReadback && missingAuthoritative.needsRecovery,
    "cached-only must require recovery")
expect(V3ExpirationReconciliation.resolve(cached: nil, observations: [], now: now).validity == .unavailable,
    "no observation must be unavailable")

// 6. Stale observation: a future readback older than the maximum age cannot
//    claim validity, and cannot update the cache.
let stale = V3ExpirationReconciliation.resolve(
    observations: [readback(.mainApp, now.addingTimeInterval(7 * day), at: now.addingTimeInterval(-hour))],
    now: now)
expect(stale.validity == .stale, "stale future readback must not verify")
expect(V3ExpirationReconciliation.cacheUpdate(existing: nil,
    observation: readback(.mainApp, now.addingTimeInterval(7 * day), at: now.addingTimeInterval(-hour)),
    now: now) == .keep(.staleObservation), "stale observation must not update cache")
let staleButPast = V3ExpirationReconciliation.resolve(
    cached: now.addingTimeInterval(7 * day),
    observations: [readback(.mainApp, now.addingTimeInterval(-hour), at: now.addingTimeInterval(-hour))],
    now: now)
expect(staleButPast.validity == .expired, "a stale past observation still proves expiry")

// 7. Expired-app recovery: the readback may replace the optimistic cache with
//    the shorter, true date.
let expiredObservation = readback(.mainApp, now.addingTimeInterval(-hour))
expect(V3ExpirationReconciliation.cacheUpdate(existing: now.addingTimeInterval(7 * day),
    observation: expiredObservation, now: now) == .update(now.addingTimeInterval(-hour)),
    "authoritative readback may shorten a wrong cache")

// 8. Cache updates never come from metadata or acknowledgment alone.
let verifiedRun = UUID().uuidString
expect(V3ExpirationReconciliation.cacheUpdate(existing: nil,
    observation: readback(.mainApp, now.addingTimeInterval(day), source: .cachedMetadata),
    now: now) == .keep(.cachedMetadataOnly), "cached metadata cannot update cache")
expect(V3ExpirationReconciliation.cacheUpdate(existing: nil,
    observation: readback(.mainApp, now.addingTimeInterval(day), source: .verifiedPostRefresh),
    now: now) == .keep(.runUnverified), "post-refresh without exact run is not verification")
expect(V3ExpirationReconciliation.cacheUpdate(existing: nil,
    observation: readback(.mainApp, now.addingTimeInterval(day), source: .verifiedPostRefresh, runID: verifiedRun),
    now: now) == .update(now.addingTimeInterval(day)), "exact run post-refresh may update cache")
expect(V3ExpirationReconciliation.cacheUpdate(existing: nil,
    observation: readback(.mainApp, now.addingTimeInterval(day), identity: false),
    now: now) == .keep(.identityUnverified), "unverified identity cannot update cache")

// 9. Terminal row classification never promotes an acknowledged operation.
expect(V3ExpirationReconciliation.rowState(expiration: now.addingTimeInterval(day),
    outcomeVerified: true, now: now) == .verified, "verified future row")
expect(V3ExpirationReconciliation.rowState(expiration: now.addingTimeInterval(day),
    outcomeVerified: false, now: now) == .unverified, "acknowledged future row is unverified")
expect(V3ExpirationReconciliation.rowState(expiration: now.addingTimeInterval(-day),
    outcomeVerified: true, now: now) == .expired, "past row is expired even when marked verified")
expect(V3ExpirationReconciliation.rowState(expiration: nil,
    outcomeVerified: true, now: now) == .unavailable, "missing row date is unavailable")

// 10. Host scope stays distinct.
let host = V3ExpirationReconciliation.resolve(
    cached: now.addingTimeInterval(day),
    observations: [readback(.host, now.addingTimeInterval(-hour))], now: now)
expect(host.validity == .expired && host.limitingScope == .host, "host readback scope")

print("EXPIRATION_RECONCILIATION_PASS")
