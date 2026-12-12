# Profile identity selection (source-extracted)

This fixture keeps the real identity construction from
`SideStore/Core/Operations/PipelineOperations/RefreshAppOperation.swift`:

- the `V3RefreshSelectionFailure` rejection type and its bounded `ps1` evidence,
- `selectionFailure`, `extensionProfileKey`, `authorizationFailure` and `authorizes`,
- the target/signed key construction and all five `unexpectedProfileKeys` guards,
- the exact-equality profile inventory and UUID authority checks.

Only platform models (`ALTProvisioningProfile`, `InstalledApp`,
`InstalledExtension`, `ALTApplication`, the operation context) and the legacy
host reuse proof are doubles. No Apple account, signing, portal request or
device IO is performed.

Run with a root that contains `SideStore/`:

```sh
.ci/profile-identity-selection/run.sh "$ROOT_WITH_SideStore" "$OUTPUT"
```

`Fixture.swift` is generated; `source-receipt.json` records the source and
fixture hashes. `swift_execution` is written only by `run.sh` after the fixture
actually runs.

## Observed cases

- team-suffixed installed identity selects by logical key and authorizes by
  installed signed ID,
- a profile under the unsigned logical identity is rejected,
- `duplicateTargetExtensionKey` rejects before mutation,
- `installedExtensionMismatch` reports equal expected/actual counts,
- `missingTargetExtension` is unreachable (ordinary selection stops at
  `missingExtensionProfile` first),
- `duplicateExtensionProfile` is unreachable (a repeated key is rejected
  earlier and an extension key can never equal the main key),
- `profileInventoryMismatch` reports an extra supplied profile.

## Known producer defect

The `ps1` return string in `RefreshAppOperation.selectionEvidence` uses
`\\(` instead of `\(` for every interpolation. Swift therefore emits the
literal template (`identity=\(identity)`), the host pattern rejects it, and
`profile_selection_evidence` is dropped from the failure facts. The rejection
token (`profile_selection_rejection`) is unaffected. The fixture records this
as `KNOWN_DEFECT ps1-template-not-interpolated`; after the producer is fixed
the known-defect expectation must be removed.
