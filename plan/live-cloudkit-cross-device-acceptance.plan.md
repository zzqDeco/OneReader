# Live Mac-to-iPhone CloudKit Container Acceptance Plan

- **Status:** Delivered
- **Scope:** Paid Apple Developer Team container provisioning (`iCloud.io.github.zzqDeco.OneReader`), cross-device `Mac ↔ iCloud ↔ iPhone` real `CKSyncEngine` end-to-end verification, and repeatable opt-in acceptance tooling.

## Goals

1. Provision the real CloudKit container `iCloud.io.github.zzqDeco.OneReader` and matching macOS/iOS development entitlements locally via gitignored `Config/Local.xcconfig` (`DEVELOPMENT_TEAM` never committed).
2. Verify all 10 synced CloudKit record types (`ORReadingSpace`, `ORSource`, `ORSnapshot`, `ORSnapshotBlob` + `CKAsset` SHA-256 verification, `ORSpaceSource`, `ORReadingProgress`, `ORReadingHistory`, `ORAnnotation`, `ORAnnotationTag`, `ORAnnotationTagLink`) in a real two-way `Mac → iCloud → iPhone → iCloud → Mac` round-trip.
3. Isolate live acceptance traffic inside an ephemeral zone (`OneReaderLiveAcceptance_<RUN_ID>`) and isolated temporary Libraries so the user's production `OneReaderLibraryZone` and `~/Library/Application Support/OneReader` remain completely untouched, while seeding all 10 `OR*` record types into the container's CloudKit Development schema.
4. Keep default open-source / CI / offline builds 100% unaffected (`#if DEBUG` harness, empty `ONEREADER_LIVE_CLOUDKIT_RUN_ID` default skips live tests automatically, and `scripts/build-ios-simulator.sh` stays isolated from local `Config/Local.xcconfig`).

## Verification Gates

- `scripts/verify-live-cloudkit-sync.sh` passes all 3 stages across physical Mac and physical iPhone with clean ephemeral zone deletion.
- `scripts/validate-native.sh` passes cleanly with `Config/Local.xcconfig` present on disk.

## Delivery Record

- **Date:** 2027-01-01
- **Verified run:** `20270101T132741Z` against live container `iCloud.io.github.zzqDeco.OneReader` (`Development` environment) in ephemeral zone `OneReaderLiveAcceptance_20270101T132741Z` across physical Mac and physical `iPhone 18 Pro Max` (Team ID, device UDID, and personal Apple ID remain redacted and untracked).
- **Round-trip verified across all 10 `OR*` record types:**
  - Stage 1 (Mac → iCloud): created ephemeral zone, seeded isolated temporary Library with `ORReadingSpace` (`isFavorite=true`), `ORSource`, `ORSnapshot`, `ORSnapshotBlob` (`CKAsset`), `ORSpaceSource`, `ORReadingProgress` (`0.42`), `ORReadingHistory`, amber highlight `ORAnnotation`, `ORAnnotationTag` (`cloudkit-mac`), and `ORAnnotationTagLink`, and drained outbox (`pending=0, syncedBlobs=1`).
  - Stage 2 (Physical iPhone ← iCloud → iCloud, `3.513s`): pulled Mac's records and `CKAsset` from iCloud, verified byte-exact SHA-256 Markdown snapshot content, `isFavorite=true`, `42%` progress, reading history, amber highlight, and `cloudkit-mac` tag; mutated progress to `88%`, added sage highlight + `cloudkit-iphone` tag + link, and drained outbox (`pending=0`).
  - Stage 3 (Mac cold-start reopen ← iCloud): reopened Stage 1's isolated Library, pulled iPhone mutations on first poll (`progress=0.88`, `annotations=2`, `tags=["cloudkit-iphone", "cloudkit-mac"]`), and verified deletion of ephemeral zone `OneReaderLiveAcceptance_20270101T132741Z` and temporary directories. Production `OneReaderLibraryZone` and `~/Library/Application Support/OneReader` remained untouched.
- **Production fixes uncovered and resolved during live hardware verification:**
  - Added explicit `com.apple.developer.icloud-container-environment = Development` to `Resources/OneReader-CloudKit.entitlements` and `Resources/OneReader-iOS-CloudKit.entitlements` so macOS `cloudd` does not default local development builds to `Production` (while `-exportArchive` promotes App Store/TestFlight exports to `Production`).
  - Updated `CloudKitSyncTransport.syncNow()` to flush `engine.state.pendingDatabaseChanges` alongside `pendingRecordZoneChanges`.
  - Fixed a cold-start startup race in `SyncCoordinator` and `CloudKitSyncTransport` where automatic `CKSyncEngine` fetches arriving during `transport.start()` could be dropped while `isTransportStarted` was still `false`, advancing the change token past unapplied records; added deterministic regression coverage (`testColdStartRemoteBatchDeliveredDuringTransportStartIsAppliedNotDropped`).
  - Added a persisted per-zone `CKServerChangeToken` incremental pull (`CKDatabase.recordZoneChanges(inZoneWith:since:)`) inside `CloudKitSyncTransport.syncNow()` so cold starts, foreground activations, and manual syncs reliably pull remote changes even when best-effort APNs silent pushes were missed while the app was closed; added persistence/reset coverage (`testZoneChangeTokenMetadataPersistsPerZoneAndClearsOnSyncReset`).
  - Updated `scripts/test-ios-device*.sh` for Xcode 26.6 `devicectl` `Fidelity` column naming (with `Reality` fallback) and isolated `scripts/build-ios-simulator.sh` from local `Config/Local.xcconfig`.
