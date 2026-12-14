# OneReader v0.5.0 release notes

Version: **0.5.0 (8)**. Distribution: macOS Developer Preview.
This release introduces native opt-in Apple CloudKit (`CKSyncEngine`)
cross-device Library sync (Schema v15) across macOS, iPhone, and iPad while
keeping local-first offline reading and safe entitlement-gated degradation for
ad-hoc and Personal Team builds, and establishes the trunk-based `main` +
immutable `release/vX.Y.Z` archive release workflow. See the
[delivery plan](../plan/release-v0.5.0.plan.md) and
[CloudKit sync specification](cloud-sync.md).

## Highlights

### Native CloudKit Cross-Device Sync (PR #38, Schema v15)

- **Opt-in `CKSyncEngine` private-database sync (`OneReaderLibraryZone`)**:
  Synchronizes Reading Spaces (including inbox/reading/read/archived
  organization state), Sources, immutable SHA-256 deduplicated Snapshots and
  managed file/directory `CKAsset` blobs, Space-to-Source memberships,
  field-level `ReadingProgress` (`SourcePosition`, `UnitProgress`, primary vs.
  reference `sourceRoles`, reading goal), reading history, annotations
  (bookmarks, highlights, notes), and annotation tags/links with tombstone
  deletion precedence.
- **Strictly local-only boundary**: AI provider profiles, Keychain API secrets,
  privacy disclosure records, OS security-scoped file bookmarks, Reading Agent
  runs/transcripts/artifacts, Share Extension staging payloads, device-local
  `reading_graphs`/`reading_plans` (including `graphVersion` / `currentUnitID` /
  `currentPlanStepID`), and rebuildable FTS5 search indexes never leave the
  device. Synced snapshots automatically rebuild local FTS5 search projections
  for the active latest snapshot on receiving devices.
- **Untrusted remote verification & conflict safety**:
  - `CloudKitRecordCodec` validates record prefixes, schemas, and 1 MiB metadata
    limits with lossless microsecond RFC3339 timestamps (`SyncDateCoding`).
  - `SnapshotBlobArchiver` verifies archive SHA-256, rejects symlinks and path
    traversal, enforces size limits and disk free-space reserves against actual
    asset bytes before copying/extracting, and recomputes content/directory
    digests before promoting immutable blobs into `Sources/<prefix>/<digest>/`.
  - `SyncMergeEngine` uses per-mutation `mutation_token` compare-and-clear
    outbox semantics, durable retry for transient blob install failures,
    transitive `sync_tag_aliases` convergence across multi-device duplicate tags
    and offline renames, revision-safe `SourcePosition` filtering, and
    transactional route/progress cleanup on remote source deletion.
  - `AppModel+Sync` automatically reloads an open source when a newer synced
    snapshot arrives on disk or pins the displayed historical revision until its
    blob finishes downloading, and cancels in-flight loads when the last source
    in a Space is removed remotely.
- **Entitlement-safe degradation & native Sync UI**:
  - `CloudKitEntitlementChecker` verifies macOS `SecTask` entitlements and iOS
    `OneReaderCloudKitEnabled` + App Store (`TN3125`) / embedded provisioning
    before instantiating `CKContainer`, so ad-hoc macOS Developer Preview and
    Personal Team iOS builds degrade safely to offline mode with explicit status
    in Settings → **「同步」**, the Library toolbar indicator, and `⌘⇧R`.

### Trunk-Based `main` & Immutable Release Archive Workflow (PR #39)

- Retired the `dev` integration branch (`main` is now the single ongoing
  development branch with linear-history squash/rebase PR merges).
- Switched `.github/workflows/release.yml`, `scripts/validate-release-ref.sh`,
  and `scripts/test-release-gates.sh` to cut releases from permanent immutable
  `release/vX.Y.Z` archive branches matching the exact verified `main` tip and
  `Resources/Info.plist` version, automatically creating the permanent annotated
  `vX.Y.Z` tag and GitHub Release after native validation and SHA-256
  verification.

## Evidence and compatibility

- Integrated `main` (`ab559d5`, carrying PR #38 and PR #39) and the `0.5.0 (8)`
  release candidate pass **455 / 455 shared tests** on macOS (`swift test`,
  including **28 / 28 `CloudKitSyncTests`**), release compilation, Sandboxed
  macOS packaging/codesign/entitlement verification, updated `release/v0.5.0`
  release-gate fixtures, documentation index (106 Markdown files), Apple
  metadata (28 icon slots), XcodeGen drift check, generic iPhone/iPad Simulator
  SDK compilation, and hosted Xcode 26.6 `Native validation`.
- Physical iPhone validation on connected **iPhone 18 Pro Max** (`0.5.0 (8)`,
  isolated preview identity `io.github.zzqDeco.OneReader.ImportZoomAcceptance`,
  Personal Team signing with empty-dict entitlements) passes
  **35 / 35 `OneReader-iOSLayoutTests`** (0 failures, including
  `CloudSyncDeviceTests` 2/2 confirming crash-free entitlement degradation,
  two-device iOS sync convergence, and Light/Dark Sync settings layout).
- Database schema **15** (forward-only `v15-cloudkit-sync` migration preserving
  all existing v14 Libraries, snapshots, annotations, and local reading
  progress), Adapter/Locator schema **1**, Agent runtime schema **6**, and the
  28-pin dependency lock remain consistent with `Resources/ReleaseMetadata.plist`.

## Distribution limits

- Ad-hoc signed and Sandbox-enabled; not Developer ID signed or notarized.
- DMG/ZIP plus SHA-256 sidecars and `release-manifest.json`; no signed iPhone
  IPA, TestFlight, or App Store distribution in this release.
- Live Apple iCloud CloudKit server sync and `OneReader-Share` App Group
  provisioning require a paid Apple Developer Program Team and matching
  CloudKit/App-Group signing (`ONEREADER_CLOUDKIT_ENABLED=YES`, see
  [doc/cloud-sync.md](cloud-sync.md)); default ad-hoc macOS and Personal Team
  iOS builds degrade safely to 100% offline mode.
- iPad remains in the universal target (`TARGETED_DEVICE_FAMILY=1,2`), while
  physical iPad acceptance remains deferred ([Issue #3](https://github.com/zzqDeco/OneReader/issues/3)).
- Real PDF inputs, screenshots, device results, and credentials are not committed.
