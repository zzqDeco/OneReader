# OneReader v0.5.1 release notes

Version: **0.5.1 (9)**. Distribution: macOS Developer Preview.
This maintenance release delivers the P0 audit remediation batch
([PR #41](https://github.com/zzqDeco/OneReader/pull/41), merged to `main` as
`fb1d8b1`), fixing high-severity correctness, data-safety, overly defensive
network/adapter/agent, macOS packaging, and documentation-privacy issues found
in the post-v0.5.0 codebase audit, plus forward-only Database Schema **16**
(`v16-ocr-foreign-key-cascade`). See the
[delivery plan](../plan/release-v0.5.1.plan.md) and the
[P0 audit remediation plan](../plan/p0-audit-remediation.plan.md).

## Highlights

### Persistence, CloudKit Sync & Revision Migrations (PR #41, Schema v16)

- **Read-only transaction & lock safety**: Separated pure read-only
  `existingSyncDeviceID(in:)` so `syncDeviceID()` never runs
  `INSERT OR REPLACE` inside `DatabasePool.read` (`SQLITE_READONLY`); moved
  `blobProvider(snapshot)` ZIP packing out of `pool.read`; pre-verified local
  snapshot blobs outside `database.pool.write` in `SyncMergeEngine`; logged and
  surfaced corrupt deferred sync envelopes instead of silently dropping them.
- **Unified JSON date coding & Schema v16**: Standardized `AgentPersistence`
  and `TranslationPersistence` onto `SyncDateCoding` (supporting both 6-digit
  fractional and whole-second ISO-8601) and added forward-only migration
  `v16-ocr-foreign-key-cascade` (`DatabaseSchemaVersion = 16`) rebuilding all
  four `ocr_*` tables with `ON DELETE CASCADE` while preserving existing rows.
- **Managed storage & capture hardening**: Fixed the no-op digest check in
  `LocalSourceInspector.verifySyncedContainer`; validated `spaceID` and
  post-copy free disk capacity before `commitImport` (pruning empty prefix
  directories and cleaning sync outbox/blob rows on rollback); switched
  `CaptureStagingStore.rejectSymlinks` to `lstat` + `S_IFLNK` so `EACCES` and
  `ELOOP` are surfaced instead of treated as non-symlinks.
- **Sync LWW & soft-delete conflict safety**: Replaced the non-transitive
  `0.0005` s epsilon in `SyncEnvelope.isNewer` with a strict total order on
  integer microseconds `(micros, deviceID)`; preserved local `ReadingProgress`
  on decode failure; failed closed on canonical tag-link checks; switched
  outgoing CloudKit deletes to soft-delete envelopes preserving authentic
  `(deletedAt, deviceID)` while preserving server `systemFields` and
  reconciling newer pending local upserts/tombstones atomically in
  `SyncMergeEngine.apply`; tracked `InFlightSubmission` metadata so saves whose
  `CKRecord` omits `CKAsset.fileURL` do not re-upload indefinitely; surfaced
  delete/decode failures without overwriting `lastSyncDate`; coalesced
  concurrent `SyncCoordinator` starts; cancelled prior `syncLifecycleTask`
  handles before reassignment; enforced `self.maximumArchiveBytes` and `defer`
  cleanup in `SnapshotBlobArchiver.pack`.
- **Revision migration safety**: Made `AppModel.sourceRevisionMigrations`
  `async throws` so database errors or cancellation abort before committing an
  unmigrated snapshot instead of marking valid annotations `.orphaned`, and
  preserved cached `progressBySpace` on `reloadLibraryState` read errors.

### Remote Import, Archives, Adapters & Presentation (PR #41)

- **Practical SSRF/network validation**: Validated embedded IPv4 bytes for
  well-known NAT64 `64:ff9b::/96` (keeping private embedded IPv4 and local-use
  `64:ff9b:1::/48` blocked), allowed `198.18.0.0/15` consumer TUN Fake-IP proxy
  ranges, moved blocking `getaddrinfo` checks off the Swift concurrency
  cooperative pool, and separated `dnsResolutionFailed` from `unsafeHost`.
- **Redirects, CDN images, charsets & GitHub URLs**: Allowed validated
  cross-host HTTPS redirects (keeping GitHub API/archive requests pinned) and
  cross-host HTTPS CDN image caching within existing size budgets; decoded
  declared non-UTF-8 HTML charsets (including `gbk`/`gb18030`); narrowed GitHub
  repository matching to repo roots and `/tree/<ref>`; replaced force-unwrapped
  `URL(string:)!` calls with throwing `URLComponents` construction.
- **Archives, adapters & locator integrity**: Skipped symlinks safely during
  GitHub archive extraction and `DirectoryAdapter` enumeration (keeping EPUB
  and `ManagedLibrary` strict); raised EPUB `expansionRatio` to `100` while
  keeping hard byte limits; stopped percent-decoding raw ZIP filenames and
  normalized leading `./`; stopped swallowing `CancellationError` in
  `AdapterRegistry` and `OCRAdapter`; stopped silently reusing stale positional
  locators across changed revisions in `HTMLAdapter`, `WebSnapshotAdapter`, and
  `PDFAdapter` (adding unique cross-page quote relocation in `PDFAdapter`);
  returned `.orphaned` instead of throwing in `ImageAdapter.resolve`; routed
  non-PDF OCR fallback presentations to `ImageAdapter`.
- **WebView & OCR image presentation**: Preserved safe `id`, `dir`, `lang`, and
  `#` fragment links in `HTMLSanitizer`; allowed same-document `#anchor`
  navigation in `ControlledWebPresentation`; dynamically updated
  `ReadOnlyContentSchemeHandler`'s `rootURL` when `document.baseURL` changes;
  replaced the single-boolean `__oneReaderApplyingAnchor` race with a
  DOM-clobbering-safe ref-counted `__oneReaderAnchorDepth` plus initial-anchor
  suppression; removed the `QLPreviewView(...)!` force unwrap; prevented
  `OCRImagePresentation` from overwriting saved positions when layout polling
  times out.

### Reading Agent Runtime, Packaging & Docs (PR #41)

- **Safe diagnostic codes & retry cap**: Added `AgentRedactor.safeReasonCode(for:)`
  (`^[a-z0-9][a-z0-9-]{0,63}$`) to preserve safe host-owned reason codes (and
  secret-free `DecodingError` key slugs) in `ReadingTurnLoop` corrections and
  `publicError`, capped consecutive validation retries at `3`, fixed
  `BaseModelTranscriptSummarizer`'s token-vs-UTF-8-byte ceiling, normalized
  whitespace/case/trailing `.`/`!` on `ProviderConnectionTester`'s `"ok"`
  streaming probe, allowed zero-citation `EvidenceAnswer` when non-empty
  `limitations` explain missing evidence, and removed duplicate fragment
  validation in `validateGraphPatch`.
- **Packaging & metadata**: Expanded `$(ONEREADER_CLOUDKIT_CONTAINER_ID)` and
  `$(ONEREADER_CLOUDKIT_ENABLED)` inside `scripts/package-app.sh` and enforced
  zero unexpanded `$(` variables in the packaged `OneReader.app/Contents/Info.plist`;
  added `Resources/Info-Share.plist` validation to
  `scripts/check-apple-platform-metadata.py`.
- **Privacy redaction**: Redacted personal device name, UDID, Apple Development
  signing identity, and Team ID from tracked Markdown documentation.

## Evidence and compatibility

- Integrated `main` (`fb1d8b1`, PR #41, 2 rounds of Codex review with 0
  remaining findings) and the `0.5.1 (9)` release candidate pass **494 / 494
  shared tests** on macOS (`swift test`, including **38 / 38
  `CloudKitSyncTests`**), release compilation, Sandboxed macOS
  packaging/codesign/entitlement verification (with expanded CloudKit keys and
  zero unexpanded `$(` in `Contents/Info.plist`), `release/v0.5.1` release-gate
  fixtures, documentation index (109 Markdown files), Apple metadata (28 icon
  slots + `Info-Share.plist`), XcodeGen drift check, generic iPhone/iPad
  Simulator SDK compilation, and hosted Xcode 26.6 `Native validation`.
- Database schema **16** (forward-only `v16-ocr-foreign-key-cascade` migration
  preserving all existing v15 Libraries and OCR rows), Adapter/Locator schema
  **1**, Agent runtime schema **6**, and the 28-pin dependency lock remain
  consistent with `Resources/ReleaseMetadata.plist`.
- **Hardware acceptance note**: This patch release was validated on macOS plus
  generic iPhone/iPad Simulator SDK compilation (`OneReader-iOS` and
  `OneReader-Share`); physical iPhone hardware tests were not re-executed for
  `0.5.1 (9)` (last recorded full physical iPhone baseline is `0.5.0 (8)`,
  35/35 `OneReader-iOSLayoutTests`).

## Distribution limits

- Ad-hoc signed and Sandbox-enabled; not Developer ID signed or notarized.
- DMG/ZIP plus SHA-256 sidecars and `release-manifest.json`; no signed iPhone
  IPA, TestFlight, or App Store distribution in this release.
- Live Apple iCloud CloudKit server sync and `OneReader-Share` App Group
  provisioning require a paid Apple Developer Program Team and matching
  CloudKit/App-Group signing (`ONEREADER_CLOUDKIT_ENABLED=YES`, see
  [doc/cloud-sync.md](cloud-sync.md)); default ad-hoc macOS and Personal Team
  iOS builds degrade safely to 100% offline mode.
- Ollama endpoints remain restricted to loopback hosts (`requiresLoopback: true`)
  until non-loopback remote disclosure semantics and contract tests are updated.
- iPad remains in the universal target (`TARGETED_DEVICE_FAMILY=1,2`), while
  physical iPad acceptance remains deferred ([Issue #3](https://github.com/zzqDeco/OneReader/issues/3)).
- Real PDF inputs, screenshots, device results, and credentials are not committed.
