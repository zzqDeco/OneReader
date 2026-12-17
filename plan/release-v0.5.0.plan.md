# v0.5.0 Native CloudKit Sync & Immutable Archive Release

Status: Delivered

Branch: `chore/prepare-release-v0.5.0` → `main` → immutable archive `release/v0.5.0`

Dependencies:
- [Native CloudKit sync](cloudkit-sync.plan.md) (PR #38 merged to `main` as `a82506e`)
- [Trunk-based main and release archives](trunk-based-release-workflow.plan.md) (PR #39 squash-merged to `main` as `ab559d5`)

## Summary

Deliver OneReader **0.5.0 (8)** from trunk `main`, shipping native opt-in Apple
CloudKit (`CKSyncEngine`) cross-device sync (Schema v15) and serving as the
first end-to-end verification of the immutable `release/vX.Y.Z` archive release
pipeline.

## Contracts / Migration

- Version bump across `project.yml`, `Resources/Info.plist`,
  `Resources/Info-iOS.plist`, `Resources/Info-Share.plist`,
  `OneReader.xcodeproj`, and `scripts/check-apple-platform-metadata.py`:
  **0.4.0 (7) -> 0.5.0 (8)**.
- Schemas: Database schema **15** (`v15-cloudkit-sync`), Adapter/Locator schema
  **1**, Agent runtime schema **6** (`Resources/ReleaseMetadata.plist` verified
  by `ReleaseMetadataTests`).
- Dependency lock (`Package.resolved`, 28 pins) unchanged.
- Bilingual reading ([Issue #25](https://github.com/zzqDeco/OneReader/issues/25))
  remains deferred behind its host availability gate.

## Acceptance Evidence

- **Integrated `main` baseline (`ab559d5`)**:
  - PR #38 (`a82506e`) passed hosted `main` push CI [Run #49285821284](https://github.com/zzqDeco/OneReader/actions/runs/49285821284) and 5 rounds of review (0 remaining findings).
  - PR #39 (`ab559d5`) passed hosted `main` push CI [Run #49310558365](https://github.com/zzqDeco/OneReader/actions/runs/49310558365) (0 findings).
- **Candidate `0.5.0 (8)` validation**:
  - Physical **iPhone 18 Pro Max** (UDID redacted, isolated bundle `io.github.zzqDeco.OneReader.ImportZoomAcceptance`, Personal Team (redacted), `ONEREADER_CLOUDKIT_ENABLED=NO`):
    - `OneReader-iOSLayoutTests`: **35 / 35 passed** (0 failures, including `CloudSyncDeviceTests` 2/2).
  - Local `scripts/validate-native.sh && git diff --check` (455/455 shared tests, release build, Sandbox packaging/codesign/entitlements, release-gate fixtures for `release/v0.5.0`, universal iOS Simulator build).
  - Hosted PR `CI / Native validation` on `chore/prepare-release-v0.5.0 -> main`, squash-merge to `main`, `main` push CI, immutable `release/v0.5.0` branch push triggering `.github/workflows/release.yml`, automatic annotated `v0.5.0` tag + GitHub Release creation, and post-publication downloaded DMG/ZIP checksum/codesign/Sandbox/version verification.

## Delivery Checklist

- [x] `main` includes PR #38 (CloudKit sync, Schema v15) and PR #39 (trunk-based workflow)
- [x] Version `0.5.0 (8)`, `OneReader.xcodeproj`, release notes, acceptance, and indexes synchronized
- [x] Physical iPhone `0.5.0 (8)` `OneReader-iOSLayoutTests` 35/35 passed
- [x] Local `scripts/validate-native.sh && git diff --check` passed
- [x] Release prep PR (#40) squash-merged to `main` (`e95795a`) with green hosted CI ([PR Run #49336741489](https://github.com/zzqDeco/OneReader/actions/runs/49336741489), [`main` Run #49340507842](https://github.com/zzqDeco/OneReader/actions/runs/49340507842)) and review (0 findings)
- [x] Immutable `release/v0.5.0` pushed from verified `main` tip (`e95795a`); Release pipeline ([Run #49347217313](https://github.com/zzqDeco/OneReader/actions/runs/49347217313)) published annotated `v0.5.0` tag & GitHub Release; all 6 downloaded assets verified
