# P0 Audit Remediation

Status: Delivered (PR #41 squash-merged to `main` as `fb1d8b1` on 2026-12-18)

Branch: `fix/p0-audit-remediation` (from `main` @ `e95795a`)

## Summary

Address the highest-severity correctness, data-safety, overly defensive behavior,
packaging, and documentation-privacy issues identified in the post-v0.5.0
full-codebase audit without changing the core product architecture or deferred
feature decisions (bilingual reading and `SwiftAgent` replacement remain
separate P1 decisions).

## Scope

1. **Packaging, metadata, and privacy**:
   - Expand `$(ONEREADER_CLOUDKIT_CONTAINER_ID)` and `$(ONEREADER_CLOUDKIT_ENABLED)`
     inside `scripts/package-app.sh` and fail if any unexpanded `$(` remains in
     the packaged `OneReader.app/Contents/Info.plist`.
   - Validate `Resources/Info-Share.plist` version/build/package-type inside
     `scripts/check-apple-platform-metadata.py`.
   - Redact personal device name, UDID, Apple Development identity, and Team ID
     from tracked Markdown docs; flip `plan/release-v0.5.0.plan.md` to `Delivered`.
2. **Persistence, CloudKit sync, and revision migration**:
   - Prevent `SyncPersistence.syncDeviceID` from executing `INSERT OR REPLACE`
     inside `pool.read`, and move `blobProvider(snapshot)` out of `pool.read`.
   - Log/surface corrupt deferred sync envelopes instead of silent `try?` drops.
   - Unify JSON date coding across `AgentPersistence` and `TranslationPersistence`
     with `SyncDateCoding` so fractional-second `ReadingGraph` / `AdapterPlan`
     rows decode cleanly.
   - Add `v16-ocr-foreign-key-cascade` migration so `ocr_*` tables define
     `ON DELETE CASCADE` (updating `Resources/ReleaseMetadata.plist` and schema
     checks).
   - Fix `LocalSourceInspector.verifySyncedContainer` no-op branch, check
     post-copy capacity before `commitImport` (and clean sync outbox entries on
     rollback), and stop `CaptureStagingStore.rejectSymlinks` from treating
     unexpected `destinationOfSymbolicLink` errors as safe.
   - Make `SyncEnvelope.isNewer` a strict total order on integer microseconds,
     preserve local `ReadingProgress` on decode failure, fail closed on canonical
     tag-link checks, pre-verify local blobs outside `database.pool.write`, and
     fix `SnapshotBlobArchiver.pack` byte-limit & cleanup paths.
   - Harden `CloudKitSyncTransport` (`sentRecordZoneChanges`, `fetchedRecordZoneChanges`,
     `failedRecordDeletes`, `lastSyncDate`, lock-free file removal),
     `SyncCoordinator` actor reentrancy, `AppModel+Sync` task cancellation,
     `AppModel.sourceRevisionMigrations` error propagation, and
     `AppModel.reloadLibraryState` progress preservation.
3. **Remote import, archives, adapters, and WebView/OCR presentation**:
   - Validate embedded IPv4 bytes for well-known NAT64 `64:ff9b::/96`, allow
     `198.18.0.0/15` TUN Fake-IP proxies, run DNS validation off the cooperative
     pool, and separate DNS resolution failure from SSRF `unsafeHost`.
   - Allow validated public HTTPS redirects and cross-host HTTPS CDN image
     caching for web page imports, support declared non-UTF-8 HTML charsets,
     narrow GitHub repository URL matching to repo roots and `/tree/<ref>`, and
     remove force-unwrapped `URL(string:)!` crashes.
   - Skip symlinks safely on GitHub repository archive extraction (keeping EPUB
     strict), stop percent-decoding raw ZIP filenames, handle benign leading `./`,
     and raise EPUB `expansionRatio` to `100` while keeping the byte limit.
   - Stop swallowing `CancellationError` in `AdapterRegistry` and `OCRAdapter`,
     stop silently reusing stale positional locators across changed revisions in
     `HTMLAdapter`/`WebSnapshotAdapter`/`PDFAdapter`, and return `.orphaned`
     instead of throwing `locatorSnapshotMismatch` in `ImageAdapter.resolve`.
   - Preserve `id`/`dir`/`lang` in `HTMLSanitizer`, allow same-document `#anchor`
     navigation in `ControlledWebPresentation`, update `ReadOnlyContentSchemeHandler`
     `rootURL` when `document.baseURL` changes, replace the single-boolean
     `__oneReaderApplyingAnchor` race with a reference-counted depth, and stop
     `OCRImagePresentation` from overwriting saved positions when layout times out.
4. **Agent runtime**:
   - Preserve safe host-owned reason codes (and safe `DecodingError` key slugs)
     in `ReadingTurnLoop` corrections and `AgentRedactor.publicError`, with a
     dedicated consecutive validation-retry cap.
   - Fix `BaseModelTranscriptSummarizer` token-vs-UTF-8-byte rejection.
   - Normalize whitespace/case/trailing punctuation on `ProviderConnectionTester`'s
     `"ok"` stream probe.
   - Allow zero-citation `EvidenceAnswer` when non-empty `limitations` explain
     missing evidence, and drop duplicate fragment validation in
     `AgentOutputValidator.validateGraphPatch`.

## Verification

- `python3 scripts/check-doc-index.py`
- `python3 scripts/check-apple-platform-metadata.py`
- `swift test` (including new/updated P0 regression tests)
- `scripts/validate-native.sh`
- Verify packaged `dist/OneReader.app/Contents/Info.plist` contains zero `$(`
  and `git diff --check` is clean.
