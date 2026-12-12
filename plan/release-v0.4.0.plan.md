# v0.4.0 Progressive Evidence Desk & Local Reader Tools Release

Status: Delivered

Branch: `release/v0.4.0`

Dependencies:
- [Reader features integration](reader-features-integration.plan.md) (PR #33 merged to `dev` as `002ee65`)
- [Progressive Evidence Desk](progressive-evidence-desk.plan.md) (PR #35 merged to `dev` as `83c2364`)
- [Native reader UI polish](native-ui-polish.plan.md) (PR #34 merged to `dev` as `09973ee`)

## Summary

Deliver OneReader **0.4.0 (7)** from integrated `dev` (`09973ee`), uniting local
OCR, Quick Capture & Reading Inbox, Global Notes Center & Markdown export, the
Progressive Evidence Desk workflow, and Native Reader UI Polish, validated with
complete macOS tests/packaging and physical iPhone hardware tests before
promoting `dev` to `main` and publishing the immutable `v0.4.0` Developer
Preview release.

## Contracts/Migration

- Version bump across `project.yml`, `Resources/Info.plist`,
  `Resources/Info-iOS.plist`, `Resources/Info-Share.plist`,
  `OneReader.xcodeproj`, `scripts/check-apple-platform-metadata.py`, and
  `scripts/test-release-gates.sh`: **0.3.3 (6) -> 0.4.0 (7)**.
- Schemas: Database schema **14**, Adapter/Locator schema **1**, Agent runtime
  schema **6** (`Resources/ReleaseMetadata.plist` verified by
  `ReleaseMetadataTests`).
- Dependency lock (`Package.resolved`, 28 pins) unchanged.
- Bilingual reading remains deferred and hidden by host gate.

## Acceptance Evidence

- **Integrated `dev` baseline (`09973ee`)**:
  - PR #34 final head `3b8f66d` passed hosted CI [Run #48998783984](https://github.com/zzqDeco/OneReader/actions/runs/48998783984) (`Native validation`, Xcode 26.6, 427 shared tests, release build, Sandbox package/codesign/entitlements, universal iOS Simulator build).
  - Physical **iPhone 18 Pro Max** (`iOS 27.2.1`, isolated bundle `io.github.zzqDeco.OneReader.ImportZoomAcceptance`, Personal Team `92ULR275Z5` with empty-dict entitlements):
    - `OneReader-iOSLayoutTests`: **33 / 33 passed** (0 failures)
    - `OneReader-iOSUITests`: **18 / 18 passed** (0 failures; 1 opt-in unbundled public-PDF case skipped with `ONEREADER_IOS_PUBLIC_PDF_TEST=NO`).
    - Caught and fixed compact `LibraryHomeView` header wrapping (`12pt` compact spacing), bottom-search-bar occlusion when tapping row-2 shelf cards, and Capture Inbox default flow alignment in `FileImportAndPDFZoomUITests`.
- **Candidate `release/v0.4.0` validation**:
  - Local `scripts/validate-native.sh` (full 427 shared tests, release build, Sandbox packaging, strict codesign/entitlements, doc/metadata/project/release-gate checks, universal iOS Simulator build) and candidate physical iPhone regression re-verification at version `0.4.0 (7)`.
  - Protected `release/v0.4.0 -> dev` PR CI, `dev -> main` promotion PR CI, `main` push CI, annotated exact-main `v0.4.0` tag Release build, and post-publication downloaded DMG/ZIP checksum/signing/version verification.

## Delivery Checklist

- [x] Integrated `dev` includes PR #33, PR #35, and PR #34 with physical iPhone acceptance
- [x] Version `0.4.0 (7)`, `OneReader.xcodeproj`, release notes, and indexes synchronized
- [x] Local `scripts/validate-native.sh` and physical iPhone `0.4.0 (7)` verification run
- [ ] `release/v0.4.0` PR merged to `dev` with green hosted CI
- [ ] `dev -> main` promotion PR merged with green hosted CI and `main` push CI verified
- [ ] Annotated exact-main `v0.4.0` tag published and release assets verified
