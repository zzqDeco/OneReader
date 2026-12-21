# OneReader v0.6.1 release notes

Version: **0.6.1 (11)**. Distribution: macOS Developer Preview.
This milestone release is the first published `0.6.x` Developer Preview
(superseding the unpublished `release/v0.6.0` candidate that halted in hosted
iOS Simulator validation before tagging). It delivers the complete six-wave
post-v0.5.1 UX, architecture-consolidation, and technical-debt roadmap
([PRs #43–#48](https://github.com/zzqDeco/OneReader/pulls?q=is%3Apr+is%3Amerged),
closing [Issue #25](https://github.com/zzqDeco/OneReader/issues/25)),
introducing paragraph-level Bilingual Reading, in-document Find, multi-color
highlights, live typography controls, a native `URLSession` Reading Agent
driver (slimming SwiftPM dependencies from 28 pins to 5 and removing Ollama
support), unified cross-platform presentation surfaces with SwiftUI 26
dismantle-exclusivity safety, and Database Schema **17**
(`v17-drop-redundant-observation-source-index`). See the
[delivery plan](../plan/release-v0.6.1.plan.md) and the
[post-v0.5.1 roadmap](../plan/reader-ux-and-debt-roadmap.plan.md).

## Highlights

### Paragraph-Level Bilingual Reading Launch (PR #48, Closes #25)

- **Explicit, user-triggered entrypoints**: Enabled paragraph-level bilingual
  reading (`AppModel.isBilingualReadingAvailable = true`) across Markdown, plain
  text, sanitized HTML/EPUB, text PDFs, and OCR-recognized scanned PDFs/images
  via the Reading Assistance **双语** tab, the contextual selection bar
  (**译此段**), the live appearance panel (`Aa` -> **打开双语对照**), and the
  macOS **阅读** menu (`⇧⌘B` bilingual comparison / `⇧⌘T` translate selection).
- **Adaptive layout & reading theme cohesion**: Matches the reader's active
  theme (System, Paper, Sepia, Dark), font family, font size, and line spacing;
  automatically widens the Inspector column on wide macOS/iPad workspaces
  (`>= 960 pt`) so original and translated paragraphs sit side by side while
  compact widths and iPhone stack cleanly as interleaved cards.
- **Privacy, offline cache & original-only evidence**: Reuses the single
  Reading Agent privacy disclosure gate before any outbound call, caches
  results offline in Database Schema v13 (`translation_cache`), gates
  `.nativeCode` and `.quickLook` surfaces with clear empty states, provides a
  direct Provider configuration shortcut with safe compact-sheet dismissal
  handoff on iPhone, and never writes translated character offsets as source
  `Locator`s.

### Reader UX, Highlights, Typography & Navigation (PRs #43, #44)

- **In-document Find**: Added live in-document find bar (`⌘F`, `⌘G`, `⇧⌘G`)
  with match stepping and surface-aware availability across text, Markdown,
  code, PDF, and controlled WebKit presentations.
- **Multi-color inline highlights & floating action bars**: Added 5 semantic
  highlight swatches (`amber`, `sage`, `sky`, `rose`, `violet`), an adaptive
  contextual selection pill (with horizontal scroll fallback on compact widths),
  and an active highlight popover bar for recoloring, editing notes, copying,
  and deletion.
- **Live appearance panel (`Aa`) & resizable sidebar**: Added real-time theme,
  font family, font size, line spacing, and line width controls plus
  user-resizable sidebar columns and refined PDF/Web zoom & navigation polish.

### Native URLSession Agent Driver, Dependency Slimming & Reliability (PRs #45, #46, #47)

- **Native `URLSession` Agent driver & Ollama removal**: Replaced third-party
  Swift AI SDKs with a native `URLSession` SSE/JSON driver supporting OpenAI
  Responses, OpenAI Chat Completions, and Anthropic Messages, completely
  removed Ollama support, and reduced `Package.resolved` from **28 pins to 5
  core packages** (`GRDB.swift`, `ZIPFoundation`, `SwiftSoup`,
  `swift-markdown`, `swift-cmark`).
- **Storage maintenance & Schema v17**: Added periodic aged sync-tombstone and
  orphan managed-blob container pruning (`performStorageMaintenance`),
  hardened concurrency/indexing/sync reliability, removed legacy dead code and
  overly defensive fallbacks, and introduced forward-only Database Schema **17**
  (`v17-drop-redundant-observation-source-index`).

### Unified `UI/Surfaces/`, SwiftUI 26 Dismantle Safety & Core Decomposition (PR #48, v0.6.1)

- **Cross-platform presentation unification & SwiftUI 26 teardown safety**:
  Slimmed `AdapterPresentationView.swift` to the shared registry/router and
  consolidated macOS and iOS controllers under `Sources/OneReader/UI/Surfaces/`
  (`WebPresentationSurface`, `PDFPresentationSurface`,
  `TextPresentationSurface`, `ImagePresentationSurface`,
  `QuickLookPresentationSurface`). Unified cross-platform image top-edge
  restoration (`ImageViewportAnchor.restoredScrollOrigin`) with malformed-anchor
  fallback and scroll-inset headroom. Deferred dismantle-time position
  publication onto the next `@MainActor` turn (`captureForDismantle` /
  `publishPositionForDismantle`) across text, PDF, and image surfaces so
  SwiftUI 26 `GraphHost.invalidate()` teardown never hits a synchronous
  `@Published` Swift exclusivity crash.
- **Focused ownership boundaries**: Decomposed `AppModel`
  (`+ImportAndRefresh`, `+ReadingPositionAndAnnotations`,
  `+AgentAndProviders`) and `LibraryDatabase` (`LibraryDatabaseMigrations`,
  `ObservationSearchPersistence`, `SourceRevisionCoordinator`), and extracted
  `actor ContentBlobStore` serialized under `ManagedLibrary`'s FIFO async
  storage lock with SQLite reference protection on rollback.

## Evidence and compatibility

- Candidate `0.6.1 (11)` passes **554 / 554 shared tests** on macOS (`swift test`,
  including `NSHostingView` teardown exclusivity regression), 5-pin dependency
  lock validation, documentation index check, Apple metadata check (28 icon
  slots + `Info-Share.plist`), XcodeGen sync check, `release/v0.6.1`
  release-gate fixtures, release compilation, Sandboxed macOS `.app`
  packaging/codesign/entitlements verification (zero unexpanded `$(` in
  `Contents/Info.plist`), generic iPhone/iPad Simulator `build-for-testing`,
  and hosted Xcode 26.6 `CI / Native validation` + iOS Simulator `OneReader-iOSLayoutTests`.
- **Physical iPhone acceptance (`iPhone 18 Pro Max`, `iOS 27.2.1`)**: Executed
  `OneReader-iOSLayoutTests` at candidate version `0.6.1 (11)` under isolated
  preview bundle `io.github.zzqDeco.OneReader.ImportZoomAcceptance` (Personal
  Team empty-dict entitlements, `ONEREADER_CLOUDKIT_ENABLED=NO`; production app
  and Library untouched): **38 / 38 passed** (0 failures), including
  **3 / 3 `Wave6BilingualDeviceTests`** verifying live compact/regular
  Light/Sepia/Dark windows, unified text/image surfaces, multi-color inline
  highlights, in-document Find, Bilingual Reading disclosure/offline v13 cache,
  compact sheet dismissal handoff, `.nativeCode` gating, and deterministic
  `_UIHostingView` deallocation under dirty scroll offsets. `OneReader-iOSUITests`
  compiled cleanly (`build-for-testing`); on-device installation of the
  separate XCUITest runner bundle was skipped due to Apple's Personal Team
  3-installed-app device limit (last full physical XCUITest baseline: `0.4.0 (7)`,
  18 / 18 passed).
- Database schema **17** (`v17-drop-redundant-observation-source-index`,
  preserving all existing v15/v16 Libraries), Adapter/Locator schema **1**,
  Agent runtime schema **6**, and the 5-pin dependency lock match
  `Resources/ReleaseMetadata.plist`.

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
