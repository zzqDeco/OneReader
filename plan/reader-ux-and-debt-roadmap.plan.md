# Post-v0.5.1 UX & Technical-Debt Remediation Roadmap

- Status: Active
- Base: `main` (`65bf225`, `v0.5.1 (9)`)

## Confirmed Product Decisions

1. **Bilingual Reading (Issue #25)**: Retain all underlying bilingual models, schema `v13` cache/persistence, `BilingualReadingModel`, `TranslationSourceBuilder`, `BilingualReadingView`, and tests throughout the debt-paydown waves (`Wave 1`–`Wave 6`). Avoid unnecessary hot-path overhead while `isBilingualReadingAvailable == false`. After debt paydown completes, polish and enable the Bilingual Reading UI entrypoints and close GitHub Issue `#25`.
2. **Ollama Removal**: Completely remove all Ollama support (both LAN and local loopback: `ProviderKind.ollama`, `OllamaFoundationModels`, `OllamaLanguageModel`, `NSLocalNetworkUsageDescription` and `NSAppTransportSecurity.NSAllowsLocalNetworking` in `project.yml` and `Resources/Info-iOS.plist`, settings UI, and docs/tests, with safe SQLite handling for any legacy `provider_kind = 'ollama'` row) in Wave 5 alongside `SwiftAgent` and `AnyFoundationModels` removal.

## Six-Wave Roadmap

- **Wave 1 (`feat/reader-ux-wave1` — PR #43, Delivered)**:
  - Explicit `RevisionDisplayMode` state machine (`.live`, `.historicalPreview`, `.syncPinned`) so current-snapshot notes/citations keep saving reading progress, historical previews offer explicit return to the latest edition and contextual Notes Center navigation, and CloudKit pending-blob pinning hides the historical preview banner and relocates position on arrival.
  - Non-interruptive highlighting (5 colors: `amber`, `sage`, `sky`, `rose`, `violet`, backwards-compatible with legacy `"yellow"`), inline highlight tap/click action bar across TextKit/PDFKit/WebKit, WebKit `TextQuote` `prefix`/`suffix` capture and duplicate-quote disambiguation, floating selection copy/native clear, and removal of footer character-count viewport jitter.
  - Reading typography & chrome: warm `sepia` (`护眼`) theme, prose font family (`serif`, `sansSerif`, `monospaced`), configurable line width up to `960 pt`, resilient `ReaderPreferences` decoding, reusable `Aa` appearance panel (popover on macOS/iPad, half-sheet on compact iPhone), and shared cross-platform `PDFZoomController` with macOS header zoom controls and `⌘+` / `⌘-` / `⌘0` shortcuts.
  - UI & Markdown export de-jargoning (human-readable `Locator.conciseDescription`, localized `NotesEntry.statusLabel`, localized OCR/route states, removing raw UUID prefixes from search hits, clean default Markdown export with opt-in `includeTechnicalMetadata`) plus single-source Space convergence (concise shelf/sidebar labels, synchronized favorites and rename).
- **Wave 2 (`feat/reader-ux-wave2` — PR #44, Delivered)**:
  - Real EPUB hierarchical TOC parsing (EPUB 3 `nav.xhtml` and EPUB 2 `toc.ncx` with spine fallback), book-wide character-weighted EPUB progress (preserving chapter-local `scrollFraction` for anchor restoration), intra-EPUB cross-chapter link navigation (`onereader-content:` + `#fragment` anchoring), and safe Presentation MathML (`<math>`) and static `<svg>` sanitization allowlist in `HTMLSanitizer`.
  - Multi-match `searchContent` with 32-character `prefix`/`suffix` `TextQuote` disambiguation across `EPUBAdapter`, `PDFAdapter` (including per-match page rects), `HTMLAdapter`, and `TextAdapterCore`, plus in-reader `⌘F` / `⌘G` / `⇧⌘G` / `Esc` Find Bar (`ReaderFindBar`) and WebKit `prefix`/`suffix` quote anchor matching.
  - Native Markdown intra-repo relative links (`onereader-link://relative/...`) and same-file `#anchor` heading jumps across macOS and iOS, `<br>` and safe plain-text `HTMLBlock` fallback (fail-closed source mapping), and line-mapped indented & blockquote-nested `CodeBlock` selection while keeping indented fences fail-closed.
  - `DirectoryAdapter` image routing to `ImageAdapter` (preserving hidden repository asset outline filtering while opening linked images natively in `OCRImagePresentation`), `RemoteSourceImporter` GitHub `/tree/<ref>` branch/tag resolution on import and refresh, preserved Inspector note/question drafts across 760pt resize/drawer toggle, removal of uninvited AI pipeline launches on import/refresh, Sync toolbar error inspection, and expanded OCR language choices.
- **Wave 3 (`chore/debt-hygiene-wave3` — PR-C, Active)**: Remove zero-caller dead symbols (`rollbackImport`, `requireCurrentSnapshot`, unused Sync batch wrappers, `ReaderCardModifier`/`readerCard()`/`deepTeal`, `SourceSnapshot.isResolved`, `PresentationKind.displayName`, `ReadingProgress.completedUnitIDs`, `UnitProgressState.previewed`/`.needsReview` with backwards-compatible decoding, and unread macOS `OneReaderCloudKitEnabled`), replace test-only sync transport in `AppModel+Sync` with `DisabledCloudSyncTransport`, move `InMemoryCloudSyncServer`/`InMemoryCloudSyncTransport`/`InMemoryProviderSecretStore` into `Tests/OneReaderTests/Support/` (shared with `OneReader-iOSLayoutTests`), `#if DEBUG`-gate test interlocks and iOS UI-test metrics, unify `executeAgentPipeline` into `executeIntentAgentPipeline`, rename `*V2.swift` files and `doc/src/` mirrors, guard disabled bilingual hot-path calls, prevent `swift test` window flashing and `/tmp` screenshot leaks, deduplicate native validation steps, single-source version metadata via `project.yml`, build and run `OneReader-iOSLayoutTests` on Simulator when an iOS 26.1+ runtime is installed, fix `check-doc-index.py` nested `doc/src/` validation, and refresh stale docs/indexes.
- **Wave 4 (PR-D)**: Replace dangerous `try?` swallows across sync/lifecycle/refresh/agent paths; address performance bottlenecks (EPUB manifest caching, 1-pass `HTMLSanitizer`, redundant SHA-256 passes, `LocalOCREngine` ANE/GPU & native-text pre-check, text probing & multi-encoding, single-`PDFDocument` indexing, keyed fetches); Schema `v17` index cleanup, real FTS5 `MATCH` hybrid in `NotesPersistence`, and orphan/soft-delete GC.
- **Wave 5 (PR-E)**: Remove `SwiftAgent`, `AnyFoundationModels`, `Vendor/swift-peer-connectivity`, `ProviderEndpointTransport` ObjC swizzling, and **all Ollama support**; build a lightweight native `URLSession` + `FoundationModels` driver; reduce `Package.resolved` pins; fix CJK token accounting and whitespace-normalized `hasObservation`.
- **Wave 6 (PR-F) & Bilingual Reading Launch (`#25`)**: Unify macOS/iOS `AdapterPresentationView` controllers under `UI/Surfaces/`, decompose `AppModel` and `LibraryDatabase` (with `ContentBlobStore` actor), then polish and enable Bilingual Reading UI entrypoints and close Issue `#25`.

## Wave Verification Gates

- `xcodegen generate --spec project.yml --project . --project-root . --quiet && scripts/check-xcode-project.sh`
- `swift test`
- `swift build --configuration release`
- `python3 scripts/check-doc-index.py`
- `python3 scripts/check-apple-platform-metadata.py`
- `scripts/build-ios-simulator.sh`
- `scripts/package-app.sh`
- `git diff --check`
