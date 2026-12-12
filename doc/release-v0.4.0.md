# OneReader v0.4.0 release notes

Version: **0.4.0 (7)**. Distribution: macOS Developer Preview.
This release delivers the Progressive Evidence Desk workflow, local reader tools
(on-device OCR, Quick Capture & Reading Inbox, Global Notes Center & static
Markdown export), and unified native UI polish across macOS and iPhone. See the
[delivery plan](../plan/release-v0.4.0.plan.md).

## Highlights

### Progressive Evidence Desk (PR #35)

- **Desk lifecycle & cross-space notes**: Rename Reading Spaces and Sources
  directly from Library and Reader surfaces; detach Sources cleanly without
  losing notes (unshared detached Sources receive an independent Reading Space so
  deleting the original Space never cascades away their annotations); mark
  Sources as primary (`主读材料`) or reference (`参考附件`) so reference
  attachments do not dilute Space progress.
- **Unified Library search**: Search across Reading Spaces, full-text indexed
  content Observations, and private Notes/Highlights in one Library search flow,
  navigating straight to the exact anchored Locator.
- **Non-destructive inline canvas highlights & selection bar**: Render active
  non-orphaned highlights in-place across native Markdown/text/code (`NSTextView`
  / `UITextView`), `PDFKit`, and controlled `WKWebView` (EPUB/HTML/WebSnapshot)
  with strict Snapshot/revision anchoring, plus a contextual selection action bar
  for one-tap highlighting, note-taking, and evidence Q&A.
- **Intent-driven Reading Agent & QA-to-note loop**: Select a reading goal before
  generating a frozen reading route (skipping redundant adapter routing when
  deterministic confidence is already high), retain Space-level evidence Q&A
  history, and save verified answers and citations as grounded notes without
  overwriting adopted plans or historical Snapshot anchors.

### Local Reader Tools (PR #33)

- **Local on-device OCR**: Explicit Vision-based OCR for scanned PDF pages and
  JPEG/PNG/HEIC images with immutable OCR revisions, original-region navigation,
  and strict preservation of native text and existing notes.
- **Quick Capture & Reading Inbox**: Durable local capture queue with **待整理 /
  在读 / 已读 / 归档** organization, multi-selection, retry/cancellation, and the
  universal `OneReader-Share` iPhone/iPad Share Extension.
- **Global Notes Center & Markdown export**: Offline cross-Library search over
  bookmarks, highlights, and notes with tag management, original-snapshot review,
  local deep links (`onereader://`), and previewed static Markdown export.
- **Bilingual reading (deferred)**: Retained translation implementation and
  cache migrations remain behind a host availability gate and disabled in UI.

### Native UI Polish (PR #34)

- Quieter editorial spine covers, adaptive `LibraryContinuationLabel` with
  visible linear progress tracks, responsive reader headers/footers, compact
  iPhone header layout, localized `ReaderAnnotationStatusLabel` distinguishing
  current, historical, relocated, and orphaned anchor states, and generation-fenced
  `NotesCenterModel` read receipts.

## Evidence and compatibility

- Integrated `dev` (`09973ee`, carrying PR #33, PR #35, and PR #34) passes 427
  shared tests on macOS (`swift test`), release compilation, Sandboxed macOS
  packaging/codesign/entitlement verification, generic iPhone/iPad Simulator SDK
  compilation, and hosted Xcode 26.6 `Native validation`.
- Physical iPhone validation on connected **iPhone 18 Pro Max** (`iOS 27.2.1`,
  isolated preview identity `io.github.zzqDeco.OneReader.ImportZoomAcceptance`)
  passes **33/33 `OneReader-iOSLayoutTests`** and **18/18 `OneReader-iOSUITests`**
  (0 failures; optional unbundled 252-page public PDF case skipped unless
  explicitly seeded), covering local OCR, native PDF selection/zoom, Progressive
  Evidence Desk compact/regular light/dark rendering, cross-format reading
  position recovery, Files-picker capture import, and native touch scrolling.
- Database schema **14**, Adapter/Locator schema **1**, Agent runtime schema
  **6**, and the 28-pin dependency lock remain consistent with
  `Resources/ReleaseMetadata.plist`. Existing immutable snapshots, annotations,
  and local reading progress remain local and require no account or AI Provider.

## Distribution limits

- Ad-hoc signed and Sandbox-enabled; not Developer ID signed or notarized.
- DMG/ZIP plus SHA-256 sidecars and `release-manifest.json`; no signed iPhone
  IPA, TestFlight, or App Store distribution in this release.
- `OneReader-Share` App Group provisioning requires a paid Apple Developer Team
  capability; Personal Team local builds verify the app/test targets using
  isolated signing overrides.
- iPad remains in the universal target (`TARGETED_DEVICE_FAMILY=1,2`), but
  physical iPad acceptance remains deferred.
- Real PDF inputs, screenshots, device results, and credentials are not committed.
