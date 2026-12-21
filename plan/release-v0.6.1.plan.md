# v0.6.1 Reader UX, Native Agent Driver, Bilingual Reading & Dismantle Safety Release

Status: Delivered

Branch: `fix/dismantle-exclusivity-v0.6.1` → `main` → immutable archive `release/v0.6.1`

Dependencies:
- [Post-v0.5.1 UX and debt roadmap](reader-ux-and-debt-roadmap.plan.md) (Waves 1–6: PRs `#43`–`#48`, closing [Issue #25](https://github.com/zzqDeco/OneReader/issues/25))
- [v0.6.0 release candidate (superseded before publication)](release-v0.6.0.plan.md)

## Summary

Deliver OneReader **0.6.1 (11)** from trunk `main`, shipping the complete
six-wave reader UX, architecture consolidation, native `URLSession` Agent
driver, dependency slimming (28 → 5 pins), Ollama removal, and paragraph-level
Bilingual Reading launch, together with a SwiftUI 26 hosting-view teardown
exclusivity fix across all presentation surfaces (`TextPresentationSurface`,
`PDFPresentationSurface` / `PDFViewportPositionObserver`, and
`ImagePresentationSurface`). This release supersedes the unpublished
`release/v0.6.0` archive ref (`487d8a3`), which halted in hosted Release
validation before tagging or publishing.

## Contracts / Migration

- Version bump across `project.yml`, `Resources/Info.plist`,
  `Resources/Info-iOS.plist`, `Resources/Info-Share.plist`, and
  `OneReader.xcodeproj`: **0.6.0 (10) -> 0.6.1 (11)**.
- Schemas: Database schema **17**
  (`v17-drop-redundant-observation-source-index`), Adapter/Locator schema
  **1**, Agent runtime schema **6** (`Resources/ReleaseMetadata.plist`,
  verified by `ReleaseMetadataTests`).
- Dependency lock (`Package.resolved`) remains **5 pins** (`GRDB.swift`,
  `ZIPFoundation`, `SwiftSoup`, `swift-markdown`, `swift-cmark`).
- Surface dismantle safety: `dismantleNSView` / `dismantleUIView` on
  `TextPresentationSurface`, `PDFPresentationSurface`, and
  `ImagePresentationSurface` now capture the final `ReadingPositionUpdate`
  synchronously from live views and hop `@Published` delivery onto the next
  `@MainActor` turn (`Task { @MainActor in ... }`) after `GraphHost.invalidate()`
  exits its exclusive write access, while keeping explicit
  `ReadingPositionCaptureSignal.requested` (`flushReadingPosition()`) captures
  synchronous.

## Acceptance Evidence

- **Candidate `0.6.1 (11)` validation**:
  - Physical **iPhone 18 Pro Max** (`iOS 27.2.1`, build `24B156`, UDID and
    Personal Team redacted, isolated bundle
    `io.github.zzqDeco.OneReader.ImportZoomAcceptance`, empty-dict entitlements,
    `ONEREADER_CLOUDKIT_ENABLED=NO`; production app and Library untouched):
    - `OneReader-iOSLayoutTests`: **38 / 38 passed** (0 failures), including
      `Wave6BilingualDeviceTests` (3/3 deterministically draining
      `_UIHostingView.__deallocating_deinit` under dirty scroll offsets with
      zero Swift exclusivity crashes and zero SQLite `vnode unlinked while in
      use` warnings).
    - `OneReader-iOSUITests` compiled cleanly (`build-for-testing`); on-device
      installation of the separate XCUITest runner app remains skipped due to
      Apple's Personal Team 3-installed-app device limit (last full physical
      XCUITest baseline: `0.4.0 (7)`, 18 / 18 passed).
  - Local `scripts/validate-native.sh && git diff --check` (**554 / 554**
    shared macOS tests including the new `NSHostingView` teardown exclusivity
    regression test, 5-pin dependency lock, doc index, `0.6.1 (11)` metadata &
    28 icon slots, XcodeGen sync, `release/v0.6.1` release-gate fixtures,
    release build, Sandboxed macOS `.app` packaging/codesign/entitlements, and
    universal iPhone/iPad Simulator `build-for-testing`).
  - Hosted PR `CI / Native validation`, squash-merge to `main`, `main` push
    CI, immutable `release/v0.6.1` archive ref triggering
    `.github/workflows/release.yml`, annotated `v0.6.1` tag + GitHub Release
    publication, and post-publication verification of all 6 downloaded
    DMG/ZIP/manifest/SHA-256 assets.

## Delivery Checklist

- [x] Fixed SwiftUI 26 `GraphHost.invalidate()` synchronous dismantle exclusivity across `TextPresentationSurface`, `PDFPresentationSurface`, and `ImagePresentationSurface`
- [x] Hardened iOS `Wave6BilingualDeviceTests` and added macOS `NSHostingView` teardown regression test
- [x] Version `0.6.1 (11)`, `OneReader.xcodeproj`, release notes, acceptance, and indexes synchronized
- [x] Physical iPhone `0.6.1 (11)` `OneReader-iOSLayoutTests` 38 / 38 passed
- [x] Local `scripts/validate-native.sh && git diff --check` passed (554 / 554 tests)
- [ ] Release PR squash-merged to `main` with green hosted PR & `main` CI
- [ ] Immutable `release/v0.6.1` cut from verified `main` tip; Release pipeline published annotated `v0.6.1` tag & GitHub Release; all 6 downloaded assets verified
