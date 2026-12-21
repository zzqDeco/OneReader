# v0.6.0 Reader UX, Native Agent Driver & Bilingual Reading Release

Status: Superseded

Superseded by: [v0.6.1 release](release-v0.6.1.plan.md) (`0.6.1 (11)`, `release/v0.6.1`)

Note: Immutable archive ref `release/v0.6.0` (`487d8a3`) halted during hosted Xcode 26.6 iOS Simulator validation ([Run #50797451290](https://github.com/zzqDeco/OneReader/actions/runs/50797451290)) before creating any `v0.6.0` tag or GitHub Release after exposing a SwiftUI 26 `GraphHost.invalidate()` Swift runtime exclusivity crash during synchronous dismantle position publication. Per immutable-archive rules, `release/v0.6.0` remains untouched; the fix landed on `main` and shipped as **`v0.6.1 (11)`**.

Branch: `chore/prepare-release-v0.6.0` → `main` → immutable archive `release/v0.6.0`

Dependencies:
- [Post-v0.5.1 UX and debt roadmap](reader-ux-and-debt-roadmap.plan.md):
  - Wave 1 ([PR #43](https://github.com/zzqDeco/OneReader/pull/43), `a940170`): in-document Find, multi-color inline highlights, contextual selection bar, `Aa` live appearance panel, and zoom/shortcuts.
  - Wave 2 ([PR #44](https://github.com/zzqDeco/OneReader/pull/44), `f4d40fa`): resizable sidebar, PDF/Web navigation polish, refresh and annotation UX.
  - Wave 3 ([PR #45](https://github.com/zzqDeco/OneReader/pull/45), `83a3ebe`): legacy debt and overly defensive behavior cleanup.
  - Wave 4 ([PR #46](https://github.com/zzqDeco/OneReader/pull/46), `d99ddc6`): reliability, storage maintenance, and performance hardening (Schema v17).
  - Wave 5 ([PR #47](https://github.com/zzqDeco/OneReader/pull/47), `3e28eca`): native `URLSession` Reading Agent driver replacing third-party SDKs (28 → 5 pins) and complete Ollama removal.
  - Wave 6 ([PR #48](https://github.com/zzqDeco/OneReader/pull/48), `d65c221`): unified `UI/Surfaces/`, `AppModel` / `LibraryDatabase` / `ContentBlobStore` decomposition, and paragraph-level Bilingual Reading launch (closes [Issue #25](https://github.com/zzqDeco/OneReader/issues/25)).
- [Bilingual reading](bilingual-reading.plan.md)

## Summary

Deliver OneReader **0.6.0 (10)** from trunk `main`, shipping the complete
six-wave reader UX, architecture consolidation, native `URLSession` Agent
driver, dependency slimming, and paragraph-level Bilingual Reading launch
(closing Issue #25).

## Contracts / Migration

- Version bump across `project.yml`, `Resources/Info.plist`,
  `Resources/Info-iOS.plist`, `Resources/Info-Share.plist`, and
  `OneReader.xcodeproj`: **0.5.1 (9) -> 0.6.0 (10)**.
- Schemas: Database schema **17**
  (`v17-drop-redundant-observation-source-index`), Adapter/Locator schema
  **1**, Agent runtime schema **6** (`Resources/ReleaseMetadata.plist`,
  verified by `ReleaseMetadataTests`).
- Dependency lock (`Package.resolved`) slimmed from **28 pins -> 5 pins**
  (`GRDB.swift`, `ZIPFoundation`, `SwiftSoup`, `swift-markdown`, `swift-cmark`).
- Ollama local/LAN provider support is completely removed; remote Providers
  use the native `URLSession` driver behind the Reading Agent privacy
  disclosure boundary.
- Paragraph-level Bilingual Reading (`AppModel.isBilingualReadingAvailable = true`)
  is enabled in the reading workspace and [Issue #25](https://github.com/zzqDeco/OneReader/issues/25)
  is closed.

## Acceptance Evidence

- **Integrated `main` baseline (`d65c221`)**:
  - All six Waves (`#43`–`#48`) merged cleanly to `main` with green hosted Xcode
    26.6 `CI / Native validation` (latest Wave 6 PR #48 [Run #50719525258](https://github.com/zzqDeco/OneReader/actions/runs/50719525258)).
- **Candidate `0.6.0 (10)` validation**:
  - Physical **iPhone 18 Pro Max** (`iOS 27.2.1`, build `24B156`, UDID and
    Personal Team redacted, isolated bundle
    `io.github.zzqDeco.OneReader.ImportZoomAcceptance`, empty-dict entitlements,
    `ONEREADER_CLOUDKIT_ENABLED=NO`; production app and Library untouched):
    - `OneReader-iOSLayoutTests`: **38 / 38 passed** (0 failures, 5.16 s),
      including `Wave6BilingualDeviceTests` (3/3 live `UIWindow` compact/regular
      Light/Sepia/Dark rendering for unified `TextPresentationSurface` /
      `ImagePresentationSurface`, multi-color inline highlights, in-document
      Find, Bilingual Reading disclosure/offline v13 cache/compact sheet
      handoff, and `.nativeCode` gating), `CloudSyncDeviceTests` (2/2),
      `ProgressiveEvidenceDeskDeviceTests` (2/2), `LocalOCRDeviceTests` (1/1),
      `NativePDFSelectionDeviceTests` (1/1), `OCRPresentationTests` (8/8),
      `PDFZoomControllerTests` (12/12), and `ReaderTextViewportTests` (9/9).
    - `OneReader-iOSUITests` compiled cleanly for device and universal Simulator
      (`build-for-testing`); on-device installation of the separate XCUITest
      runner app was skipped because Apple's Personal Team 3-installed-app
      device limit was reached (last full physical XCUITest baseline: `0.4.0 (7)`,
      18 / 18 passed).
  - Local `scripts/validate-native.sh && git diff --check` (**553 / 553**
    shared tests, 5-pin dependency lock, doc index, `0.6.0 (10)` metadata & 28
    icon slots, XcodeGen sync, `release/v0.6.0` release-gate fixtures, release
    build, Sandboxed macOS `.app` packaging/codesign/entitlements, and universal
    iPhone/iPad Simulator `build-for-testing`).
  - Hosted PR `CI / Native validation` on `chore/prepare-release-v0.6.0 -> main`,
    squash-merge to `main`, `main` push CI, immutable `release/v0.6.0` archive
    branch triggering `.github/workflows/release.yml`, automatic annotated
    `v0.6.0` tag + GitHub Release publication, and post-publication verification
    of all 6 downloaded DMG/ZIP/manifest/SHA-256 assets.

## Delivery Checklist

- [x] `main` includes Waves 1–6 (`#43`–`#48`, Schema v17, 5-pin lock, Issue `#25` closed)
- [x] Version `0.6.0 (10)`, `Wave6BilingualDeviceTests`, `OneReader.xcodeproj`, release notes, acceptance, and indexes synchronized
- [x] Physical iPhone `0.6.0 (10)` `OneReader-iOSLayoutTests` 38 / 38 passed
- [x] Local `scripts/validate-native.sh && git diff --check` passed
- [ ] Release prep PR squash-merged to `main` with green hosted PR & `main` CI
- [ ] Immutable `release/v0.6.0` cut from verified `main` tip; Release pipeline published annotated `v0.6.0` tag & GitHub Release; all 6 downloaded assets verified
