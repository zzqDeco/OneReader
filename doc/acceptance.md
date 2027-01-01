# OneReader Acceptance

## Automated gates

| Gate | Command | Required |
| --- | --- | --- |
| Dependency lock | `python3 scripts/check-dependency-lock.py` | Yes |
| Domain, adapter, runtime, persistence, and app-model tests | `swift test` | Yes |
| Release compilation | `swift build --configuration release` | Yes |
| Documentation index | `python3 scripts/check-doc-index.py` | Yes |
| Apple target and icon metadata | `python3 scripts/check-apple-platform-metadata.py` | Yes |
| Generated Xcode project drift | `scripts/check-xcode-project.sh` | Yes |
| Generic iPhone/iPad Simulator SDK compilation (no device boot) | `scripts/build-ios-simulator.sh` | Yes |
| Sandboxed native app | `scripts/package-app.sh` | Yes |
| Signature and entitlements | `codesign --verify` plus Sandbox entitlement inspection | Yes |
| Release policy fixtures | `scripts/test-release-gates.sh` and `scripts/test-entitlement-gate.sh` | Yes |
| Whitespace | `git diff --check` | Yes |

`scripts/validate-native.sh` runs this same path locally and in hosted CI,
including the shared dependency-lock digest before and after both native builds.
Provider tests use fake models and injected URL protocols; CI receives no real
model secret.

## Live paid-team CloudKit Mac ↔ physical iPhone cross-device sync acceptance

On 2027-01-01, real Apple iCloud container `iCloud.io.github.zzqDeco.OneReader`
(`Development` environment) completed live two-way cross-device sync acceptance
between macOS and a connected physical `iPhone 18 Pro Max` via
`scripts/verify-live-cloudkit-sync.sh` (Run `20270101T132741Z`, local paid Team
signing configured exclusively in gitignored `Config/Local.xcconfig`; zero Team
ID, device UDID, or Apple ID committed):

- **Isolated ephemeral zone (`OneReaderLiveAcceptance_20270101T132741Z`)**:
  All live traffic ran inside temporary Libraries and an ephemeral record zone
  deleted automatically at teardown, leaving `OneReaderLibraryZone` and
  `~/Library/Application Support/OneReader` untouched.
- **Stage 1 (Mac → iCloud)**: Sandboxed CloudKit-signed `OneReader.app` passed
  entitlement and iCloud account checks, seeded all 10 synced `OR*` record types
  (`ORReadingSpace`, `ORSource`, `ORSnapshot`, `ORSnapshotBlob` + `CKAsset`,
  `ORSpaceSource`, `ORReadingProgress` at `42%`, `ORReadingHistory`, amber
  highlight `ORAnnotation`, `ORAnnotationTag` `cloudkit-mac`, and
  `ORAnnotationTagLink`), and drained the sync outbox (`pending=0, syncedBlobs=1`).
- **Stage 2 (Physical iPhone ← iCloud → iCloud, `3.513s`)**:
  `OneReader-iOSLayoutTests/LiveCloudKitCrossDeviceTests` pulled Mac's records
  and `CKAsset` from real iCloud, verified byte-exact SHA-256 Markdown snapshot
  bytes, favorite flag, `42%` progress, history, amber highlight, and
  `cloudkit-mac` tag, then mutated progress to `88%`, added a sage highlight
  with `cloudkit-iphone` tag, and drained its outbox (`pending=0`).
- **Stage 3 (Mac cold-start reopen ← iCloud)**: Reopened Stage 1's isolated Mac
  Library, pulled iPhone's mutations on the first poll (`progress=0.88`,
  `annotations=2`, `tags=["cloudkit-iphone", "cloudkit-mac"]`), and confirmed
  deletion of `OneReaderLiveAcceptance_20270101T132741Z`.
- **Live-hardware production fixes verified**: Explicit `Development` CloudKit
  container environment entitlements on macOS/iOS, `pendingDatabaseChanges`
  flushing in `CloudKitSyncTransport.syncNow()`, cold-start remote-batch race
  remediation in `SyncCoordinator` + `CloudKitSyncTransport`, and persisted
  per-zone `CKServerChangeToken` direct delta fetching so cold starts and manual
  syncs remain reliable without relying solely on best-effort APNs silent pushes.
- **Automated native gate**: `scripts/validate-native.sh` passes cleanly with
  `Config/Local.xcconfig` present on disk (including 40/40 `CloudKitSyncTests`
  and automatic skip of `LiveCloudKitCrossDeviceTests` when
  `ONEREADER_LIVE_CLOUDKIT_RUN_ID` is unset). Physical iPad hardware acceptance
  ([Issue #3](https://github.com/zzqDeco/OneReader/issues/3)) remains deferred.

## v0.6.1 integrated macOS & physical iPhone acceptance

On 2026-12-21, trunk `main` (carrying Waves 1–6 PRs `#43`–`#48`, Schema v17
`v17-index-hygiene-and-notes-fts`, native `URLSession` Agent driver
with 5-pin dependency lock and Ollama removal, unified `UI/Surfaces/`,
paragraph-level Bilingual Reading closing Issue `#25`, and the SwiftUI 26
`GraphHost.invalidate()` dismantle-exclusivity fix superseding unpublished
`release/v0.6.0`) completed native macOS and physical iPhone validation at
candidate version `0.6.1 (11)`:

- **macOS & shared validation**: Local `scripts/validate-native.sh` and hosted
  Xcode 26.6 `CI / Native validation` pass all **554 shared tests** (0 failures,
  including `NSHostingView` dirty-scroll teardown exclusivity regression),
  5-pin dependency lock verification, documentation index check, `0.6.1 (11)`
  Apple platform metadata (28 icon slots + `Info-Share.plist`), XcodeGen sync
  check, release compilation, Sandboxed macOS `.app` packaging with expanded
  CloudKit keys (zero unexpanded `$(` in `Contents/Info.plist`), strict ad-hoc
  signature and entitlement verification, `release/v0.6.1` release-gate
  fixtures, and universal iPhone/iPad Simulator `build-for-testing`
  (`OneReader-iOS` and `OneReader-Share`).
- **Physical iPhone (`iPhone 18 Pro Max`, `iOS 27.2.1`)**: Executed
  `OneReader-iOSLayoutTests` at version `0.6.1 (11)` using isolated preview
  identity `io.github.zzqDeco.OneReader.ImportZoomAcceptance` (Personal Team
  signing with empty-dict entitlements, `ONEREADER_CLOUDKIT_ENABLED=NO`;
  production app and Library untouched): **38 / 38 passed** (0 failures),
  including `Wave6BilingualDeviceTests` (3/3 live `UIWindow` compact and
  regular Light/Sepia/Dark rendering for unified text/image surfaces,
  multi-color inline highlights, in-document Find, Bilingual Reading remote
  disclosure / offline v13 SQLite cache / compact sheet dismissal handoff,
  `.nativeCode` gating, and deterministic `_UIHostingView` teardown under dirty
  scroll offsets), `CloudSyncDeviceTests` (2/2),
  `ProgressiveEvidenceDeskDeviceTests` (2/2), `LocalOCRDeviceTests` (1/1),
  `NativePDFSelectionDeviceTests` (1/1), `OCRPresentationTests` (8/8),
  `PDFZoomControllerTests` (12/12), and `ReaderTextViewportTests` (9/9).
- **XCUITest & deferred hardware note**: `OneReader-iOSUITests` compiled
  cleanly (`build-for-testing`); simultaneous installation of the separate
  XCUITest runner app on the physical iPhone hit Apple's Personal Team
  3-installed-app device cap (last full physical XCUITest baseline remains
  `0.4.0 (7)`, `18 / 18` passed). Live paid-team CloudKit server sync and
  physical iPad acceptance ([Issue #3](https://github.com/zzqDeco/OneReader/issues/3))
  remain deferred.

## v0.5.1 maintenance macOS & simulator acceptance

On 2026-12-18, trunk `main` (`fb1d8b1`, carrying PR #41 P0 audit remediation
and Schema v16 `v16-ocr-foreign-key-cascade`) completed native validation at
candidate version `0.5.1 (9)`:

- **macOS & shared validation**: Hosted PR #41 Xcode 26.6
  [CI 50143508753](https://github.com/zzqDeco/OneReader/actions/runs/50143508753)
  (and 2 rounds of Codex review with 0 remaining findings) plus candidate local
  `scripts/validate-native.sh` pass all **494 shared tests** (including
  **38 / 38 `CloudKitSyncTests`** covering soft-delete `systemFields`
  preservation and newer pending-upsert conflict reconciliation), release
  compilation, Sandboxed app packaging with expanded CloudKit keys (zero
  unexpanded `$(` in `Contents/Info.plist`), strict ad-hoc signature and
  entitlement verification, `release/v0.5.1` release-gate fixtures, and generic
  iPhone/iPad Simulator SDK compilation (`OneReader-iOS` and `OneReader-Share`).
- **Hardware baseline**: Physical iPhone hardware tests were not re-executed
  for this patch release; the last full physical iPhone baseline remains
  `0.5.0 (8)` (`35 / 35` `OneReader-iOSLayoutTests`, recorded below). Physical
  iPad acceptance and live paid-team CloudKit server sync remain deferred.

## v0.5.0 integrated macOS & physical iPhone acceptance

On 2026-12-15, trunk `main` (carrying PR #38 native CloudKit `CKSyncEngine`
cross-device sync / Schema v15 and PR #39 trunk-based `main` + immutable
`release/vX.Y.Z` release workflow) completed native macOS and physical iPhone
validation at candidate version `0.5.0 (8)`:

- **macOS & shared validation**: Hosted Xcode 26.6
  [CI 49285821284](https://github.com/zzqDeco/OneReader/actions/runs/49285821284)
  / [CI 49310558365](https://github.com/zzqDeco/OneReader/actions/runs/49310558365)
  and local `scripts/validate-native.sh` pass all **455 shared tests** (zero
  failures/skips, including **28 / 28 `CloudKitSyncTests`** covering Schema v15
  migration, multi-device conflict resolution, microsecond LWW ordering,
  transitive tag-alias convergence, SHA-256 single-file/ZIP blob security,
  in-flight mutation/cancellation fencing, open-source snapshot reload/pinning,
  and entitlement-safe offline degradation), release compilation, Sandboxed app
  packaging, strict ad-hoc signature and entitlement verification, updated
  `release/v0.5.0` release-gate fixtures, and generic iPhone/iPad Simulator SDK
  compilation.
- **Physical iPhone (`iPhone 18 Pro Max`)**: Executed `OneReader-iOSLayoutTests`
  at version `0.5.0 (8)` using isolated preview identity
  `io.github.zzqDeco.OneReader.ImportZoomAcceptance` (Personal Team signing with
  empty-dict entitlements, `ONEREADER_CLOUDKIT_ENABLED=NO`; production app and
  Library untouched): **35 / 35 passed** (0 failures, including
  `CloudSyncDeviceTests` 2/2 confirming crash-free entitlement checks,
  deterministic two-device iOS sync convergence, and Light/Dark Sync settings
  layout).
- Live Apple iCloud CloudKit server sync and signed App Group Share Extension
  distribution require a paid Apple Developer Program Team; physical iPad
  hardware acceptance remains deferred.

## v0.4.0 integrated macOS & physical iPhone acceptance

On 2026-12-13, integrated `dev` (`09973ee`, combining PR #33 local OCR / Capture
Inbox / Global Notes Center, PR #35 Progressive Evidence Desk, and PR #34 Native
Reader UI Polish) completed native macOS and physical iPhone acceptance prior to
`v0.4.0 (7)` release promotion:

- **macOS & shared validation**: Hosted Xcode 26.6
  [CI 48998783984](https://github.com/zzqDeco/OneReader/actions/runs/48998783984)
  and local `scripts/validate-native.sh` pass all **427 shared tests** (zero
  failures/skips), including mounted `NSWindow` live acceptance across Wide
  (`1440x900`) and Narrow (`900x650`) frames in Light/Dark modes, release
  compilation, Sandboxed app packaging, strict ad-hoc signature and entitlement
  verification, doc/metadata/project/release gates, and generic iPhone/iPad
  Simulator SDK compilation.
- **Physical iPhone (`iPhone 18 Pro Max`, `iOS 27.2.1`)**: Executed the full
  isolated preview suite (`io.github.zzqDeco.OneReader.ImportZoomAcceptance`,
  Personal Team signing with empty-dict entitlements; production app and Library
  untouched):
  - `OneReader-iOSLayoutTests`: **33 / 33 passed** (local Vision OCR, native PDF
    selection/zoom, Progressive Evidence Desk compact/regular light/dark live
    window rendering, and text viewport metrics).
  - `OneReader-iOSUITests`: **18 / 18 passed** (0 failures; optional unbundled
    252-page public PDF case skipped with `ONEREADER_IOS_PUBLIC_PDF_TEST=NO`),
    verifying compact Library/navigation lifecycle dialogs, cross-format position
    recovery across Space switches and relaunch, system Files-picker Capture
    Inbox import, live PDF pinch/buttons/fit-width/mixed-width restore, and
    native touch scrolling.
- Physical iPad hardware acceptance and signed paid-Team App Group Share Sheet
  distribution remain explicitly deferred.

## v0.3.3 exact-dev macOS integration

On 2026-10-12, PR #22 merged into dev as
`0aec9a232d744bcd1b6e4d84e4eb5c8f1546c480`. Its exact dev push
[CI 38199092477](https://github.com/zzqDeco/OneReader/actions/runs/38199092477)
passes 265 shared tests, zero failures, native packaging and metadata gates.
An independently identified Sandbox copy of that successful CI artifact uses
only the same public 252-page PDF and generated Markdown in its own container.

- Actual PDF cover/page 1, not a picker preview, is observed on first import.
- At 150% and 1440x900, normal quit/relaunch restores page 249/252 and actual
  horizontal/vertical page placement; cross-Space return preserves that plane.
- The user confirms slow/rapid actual PDF scrolling is normal. No quantitative
  frame-rate or zero-hitch measurement is inferred.
- Whole-Library search shows source/snapshot/context and the chosen Markdown
  marker-90 result is actually visible in the central text surface.
- Native AX Down/Up moves Markdown; normal relaunch returns the visible
  section-88 viewport and line 347, not merely a saved badge. Raw normalized
  scrollbars and transient search selections are not asserted invariant.
- Paper/Dark native PDF and Markdown remain readable at 1440x900 and actual
  900x702. Enlarged PDFs need horizontal panning in compact mode; actual native
  Right/Left actions are observed. Dark changes reader chrome, not source pages.
- Initial System / PDF100% / 17pt / 720pt / 7pt preferences are restored, then
  the independent App quits normally. Four production SQLite/WAL hashes match.

Sol max final-only review accepts these bounded gates without blockers. Raw
JPEG/AX, three independently recomputed image comparisons and hashes remain
in `.onereader/acceptance/v033-dev-pr22-integration-oct12/` in the primary
checkout. This is not untested 900x650, successful pointer gestures where only
AX actions were observed, iPhone/iPad, release or notarization acceptance.

The initial 0.3.3 (6) candidate `1e2a087` passes its own
[CI 38215012340](https://github.com/zzqDeco/OneReader/actions/runs/38215012340)
and the second full physical attempt (18 native + 18 UI, zero failures/skips).
Its seeded public-book case observes 252 actual PDFKit pages, pinch/buttons,
scrolling/persistence and relaunch Y within 16pt. Original PNG review nevertheless
finds a narrow first page horizontally shifted in the widest-page canvas.
A strengthened case reproduces pageMaxX 669.203pt in a 440pt viewport. This
blocks visual admission despite the earlier green suite. The narrow repair adds
actual page-edge containment (2pt tolerance) at initial and explicit fit plus
native pan-preservation tests. Fresh repaired-candidate, protected promotion and
published-artifact gates are recorded separately in the release PR/local journal.
The first physical attempt fails in automation bootstrap, not a reader test;
its automatically collected private-device diagnostic is not opened/uploaded.

## v0.3.3 macOS Markdown behavioral record

On 2026-10-10, the independent Sandbox acceptance app from exact
`4daf80643198a0cf8da586684061a7ca87cf6361` completed the requested Markdown
behavioral slice. From the separate generated HTML Space, whole-Library search
selected and visibly highlighted Markdown marker 90. Exposed native AX
Scroll Down/Up moved the body. Normal Cmd-Q, a new app process and Library
Continue Reading restored the same marker-93/sections-94–98 viewport without
another search/outline jump. Paper/Dark reader and controls were legible in
wide and compact captures. The user separately confirmed direct mouse/trackpad
up/down scrolling.

Retained paired screenshots/AX text and a verified screenshot SHA-256 manifest
are under ignored `.onereader/acceptance/v033-macos/oct10/`. Wide captures are
1440×900 logical points; compact captures are actually 900×702. The 650-point
content minimum plus native chrome prevents this from establishing a strict
900×650 outer-window pass. Automated wheel injection still returned
`noWindowsAvailable`; no automatic wheel, frame-rate, all-format, VoiceOver,
Reduce Motion, or global OS appearance-transition acceptance is inferred.
Closing Settings interrupted controller observation, restored by foreground
handoff; no app/controller root cause was established. Initial HTML output was
blank before it visibly rendered during Search; the timing remains undiagnosed.

The identity-modified ad-hoc signed copy is not a byte-identical release
artifact. Its executable hash/signature stayed valid; all four fresh production
DB/WAL hashes matched through cleanup. Follow System was restored through the
App UI and the isolated App quit normally. Sol max approved the bounded visible
evidence, and [PR #20](https://github.com/zzqDeco/OneReader/pull/20) merged to
dev at `45e44ec77c45560fc15ad7144682b0a05ca8a327`. This does not replace
combined-build or release-artifact acceptance.

## iPhone file import and PDF zoom regressions

`scripts/test-ios-device-import-zoom.sh` requires an available physical iPhone
and a command-line development team. It builds an independent app identity,
`io.github.zzqDeco.OneReader.ImportZoomAcceptance`, leaving the production app
and its managed Library untouched. No Simulator is created or booted.
The physical-device harness accepts CoreDevice's connected/available states
and suppresses automatic personal-device diagnostics with
`-collect-test-diagnostics never`; normal assertions, logs and screenshots stay
enabled. Device result bundles are not public uploads.

The dedicated device suite tests real PDFView layout/scale ownership and actual
system-picker selection, cancellation, retry, existing-Space import, relaunch,
native two-finger zoom, and zoom-out/zoom-in/fit-width buttons. The fixture only
generates Files-visible inputs; the empty Library cannot become readable until
the system picker completes the normal import. PDF assertions use independently
observed native scale, page count, page/viewport width and displayed horizontal
page edges, not preferences or stored progress.
Result bundles retain screenshots for each transition. The corresponding shared
AppModel regressions reproduce SwiftUI's dismissal-before-completion ordering.
The same suite records OS PDF scrolling/deceleration performance metrics, and a
host-plist test plus metadata gate check ProMotion opt-in. A passing benchmark
on generated material is not a claim of constant 120 FPS for arbitrary Sources.
The zoomed-scroll pressure case alternates slow/fast gestures and pauses past
the position-capture/save delays, then checks the mounted scale independently.

2026-10-10 acceptance, implementation commit
`8a448c1f1b517ed24b5290b42cadb9545c09de8c`, physical iPhone 18 Pro Max
(iPhone19,7), iOS 27.0.1, local Xcode 27 beta 6:

- `native-validation-8a448c1.log` passed 238 shared tests, release build,
  Sandbox/signature/entitlement, dependency, docs, metadata, generated-project
  and release gates, plus generic iOS SDK compilation without a Simulator boot.
- `device-final/device-tests.xcresult` passed 18 native tests and 15 UI cases:
  five Files-import/PDF-zoom cases, six cross-format position-recovery cases,
  and four Library/text/Markdown/code touch cases.
- `device-pressure.xcresult` reran the 18 native tests and passed the additional
  zoomed-PDF repeated-scroll/pause case. It proved actual viewport movement,
  matching persisted page/geometry, preserved native scale, and working fit
  width. There are 16 distinct passing physical UI cases across these bundles.
- Before ProMotion plist opt-in, with the zoom runtime repair already applied,
  the short generated-PDF OS scroll metric averaged 86.083 FPS. After opt-in it
  averaged 85.848 FPS in `device-04` and 86.143 FPS in `device-final`; these short
  cases recorded no hitch. The longer zoomed case averaged 82.986 FPS and
  recorded two 8.333 ms hitches across six measured iterations (mean hitch ratio
  1.230 ms/s). Passing functional assertions does not constitute smoothness
  acceptance.

Logs, xcresults and transition screenshots remain under ignored
`.onereader/acceptance/ios-import-pdf-zoom/`. The attempted follow-up frame trace
was blocked before test launch by a lost CoreDevice connection; it is not a
passing profiling result or an app failure. The original app/Library have not
been replaced, including its newer unmerged index migration.

After the physical connection was restored, `device-profile-02.xcresult` passed
the same six-iteration scroll/pause test (81.996 FPS and no OS-scroll hitch).
The simultaneous `pdf-hitches-02.trace` nevertheless recorded 13 frame hitches
of 8.333–25 ms over 85.504 seconds. Ten were marked as potentially expensive
app updates (7.66–18.51 ms), with frame-correlated SwiftUI/AttributeGraph work
after global live-position or durable-progress publication. One explicit
viewport-capture chain led through the published Locator setter into a 17.7 ms
app update. The other three had sub-1.11 ms app updates; the trace does not prove
the same cause for them. There was no thermal escalation or >33 ms potential
hang. The OS-scroll metric and frame trace cover different events and must not
be treated as interchangeable hitch counts.

A first experiment isolated only live Locators and their badge. Its pressure
test passed, but costly frames still coincided with global progress saves.
It did not establish an overall smoothness improvement. A subsequent experiment
also isolates position-only durability while reading, with the exact cache,
350 ms save/flush boundary, immediate navigation availability, failure fallback
and Library return covered by four additional model regressions. Its 242 shared
tests and native validation passed, but the full physical gate exposed a
cross-format regression, described below. Generated Debug fixtures with Instruments are
not a substitute for non-test scrolling of real, image-heavy PDFs.

`device-position-isolation-v3.xcresult` passed the same pressure case. Its OS
scroll metric averaged 82.356 FPS and reported two 8.333 ms hitches; there is no
claimed average-FPS gain. The simultaneous `pdf-position-isolation-v3.trace`
completed over 81.084 seconds with three 8.333 ms frame hitches. All three app
updates were 0.770–1.053 ms, none marked expensive, and no thermal escalation or
>33 ms potential hang was recorded.

`hitch-trace-comparison.jsonl` compares the fully captured measured iterations
2–6 in every recording, excluding warm-up, the partially captured first
iteration and final controls:

| Variant | Recorded measured interval | Frame hitches | Expensive app updates | Total hitch time |
| --- | --- | --- | --- | --- |
| Before isolation | 62.35 s | 11 | 8 | approximately 125 ms |
| Live-Locator-only experiment | 63.71 s | 9 | 9 | approximately 125 ms |
| Live plus position-save isolation | 61.72 s | 3 | 0 | approximately 25 ms |

This controlled run supports retaining the scoped notification change; it does
not classify the remaining render/display delays, prove a fixed refresh rate,
or establish smoothness for every real PDF. The raw recordings and bounded XML
exports remain local; no user PDF or private notification content is committed.

The broad experiment's final physical suite retained all 34 cases: 32 passed,
including 18 native tests and every import/pinch/button/pressure case. EPUB
second-spine Library-back failed amid notification interruptions and passed on
the separate unchanged recheck. Managed Markdown's first drag remained at
`y=0` twice despite native content height 9,892 pt versus a 747 pt viewport.
With only the two notification-isolation code files restored to `fc8350e`, the
same fixture, original gesture and recovery assertions passed on the same
iPhone (`device-markdown-before-isolation.xcresult`). This establishes a strong
regression association, not a proven TextKit internal cause.

The retained implementation therefore limits quiet live/durable updates to the
active PDF's matching Source/Snapshot/Adapter. Other surfaces keep both original
global refreshes. A fifth model regression explicitly protects the non-PDF
contract; the PDF-specific test uses a real generated PDF, not a text surface.
`device-pdf-scoped-recovery.xcresult` passes EPUB second-spine and the unchanged
Markdown movement/persistence/relaunch gate. The final
`device-pdf-scoped-final/device-tests.xcresult` passes all 34 tests (18 native,
16 UI), with zero failures or skips. It includes all six cross-format recovery
cases, real Files import/cancel/retry/add-to-Space, native pinch/buttons,
mixed-width relaunch, zoomed scroll/pause pressure and four complete-workspace
touch cases. The OS metrics report 85.973 FPS for short scroll and 82.446 FPS
for pressure, with zero OS-scroll hitches; frame-level results remain a separate
gate. `native-validation-pdf-scope.log` passes all 243 shared tests plus release,
Sandbox signature/entitlement, dependency/doc/metadata/project/release checks
and generic iOS SDK compilation. No Simulator was created or booted. Sol max
code review approves the PDF-only boundary, not an unmeasured all-document
smoothness claim.

The first PDF-only 90-second recording failed while saving with `No space left
on device` (exit 134). Its partial `pdf-scoped-final.trace` is not usable
performance evidence. Only this failed recording's temporary files and verified
inactive OneReader build caches were removed; original materials, Git state,
test results, active device build and prior valid recordings remain intact.

The successful retry `pdf-scoped-short-02.trace` is a complete 61.188-second
Animation Hitches + Time Profiler recording attached to the isolated preview
process. It contains one 8.333 ms frame hitch, a 0.913 ms app update, a 4.77 ms
render, no expensive-update markers, nominal thermal state and no >33 ms hang.
Position capture and durable saves are present in the CPU samples; they were
not disabled to obtain the result. The remaining gesture/render/display delay
is not claimed to have a fully proven internal cause. The accompanying pressure
test passes, averages 83.064 FPS and reports one 8.333 ms OS-scroll hitch.

`hitch-trace-pdf-scoped-comparison.jsonl` restricts both recordings to fully
captured measured iterations 1–3, excluding initial warm-up and final controls:

| Variant | Matched measured interval | Frame hitches | Expensive app updates | Total hitch time |
| --- | --- | --- | --- | --- |
| Before isolation | 35.96 s | 5 | 4 | approximately 66.7 ms |
| Retained PDF-only isolation | 36.22 s | 1 | 0 | approximately 8.3 ms |

This supports removal of the measured application notification hotspot. The
shorter recording does not capture measured iterations 4–6; the earlier
five-iteration experiment is kept separate, not presented as this final code's
result. It cannot establish zero hitches, permanent 120 FPS or performance for
arbitrary real PDFs. `native-validation-pdf-scope-final.log` repeats all 243
shared tests and the complete native validation after the final PDF regression
uses valid viewport/rect payloads.

## v0.3.1 Native Editorial Reader record

Runtime implementation commit
`e3440e91cf25d186477dc196bf6bc41646fad5e6`, version 0.3.1 (4), replaces the
engineering shell with the editorial Library and focused reader while closing
the observed macOS scroll hitch. The old text bridge reacted to every visible
bounds change by deriving a Locator and publishing observable state; that could
schedule persistence and another SwiftUI update while TextKit was laying out the
same long document. Render updates could also re-derive complete presentation
identity and replace attributed content more often than necessary.

The implementation now keeps one 150 ms coalescer for a complete live-scroll
burst, captures immediately when live scrolling ends, and debounces database
writes for 350 ms. Immutable `PresentationDocument.id` values guard expensive
rendering, while AppKit enables non-contiguous TextKit layout. WebKit performs
exact host-owned capture only on demand. A Space transition captures the outgoing
surface once and binds a delayed result to that old Space/Source/Snapshot; it
cannot be rebound to the incoming Space. Web/EPUB positions keep the exact visible
DOM element separate from the nearest outline heading and preserve the normalized
viewport fraction. Markdown navigation uses the current source line ahead of a
stale heading path. The current commit also binds capture to the key window's
presentation target and outgoing Source/Snapshot. A main-actor-exclusive claim
prevents another mounted Web view from racing the asynchronous result. Native
Markdown position capture now remains valid when the viewport begins on an
image or another deliberately unselectable leaf, while selection stays strict.
Directory books resolve parent-relative assets from the Markdown document
directory and then enforce immutable Snapshot-root containment.

Exact-head evidence:

- local Xcode 27 beta 6 `scripts/validate-native.sh` passed 227 tests, including
  real `WKWebView` capture/reload/restore, delayed cross-Space capture, and a
  two-Web-view target-exclusivity case; the same run passed release compilation,
  Sandbox packaging, codesign/entitlement checks, generated-project drift,
  documentation/release gates, and generic iPhone/iPad SDK compilation;
- hosted Xcode 26.6
  [`Native validation`](https://github.com/zzqDeco/OneReader/actions/runs/33836235962)
  passed on exact branch head `c6dc636df44f077e48d71528b870dd7fafcdbc77`
  with 227 tests, release compilation,
  Sandbox packaging, codesign/entitlement checks, generated-project drift,
  documentation/release gates, and generic iPhone/iPad SDK compilation;
- `.onereader/acceptance/ui-redesign-macos-library-exact-f043198.png` records
  the latest exact 900-pixel-wide macOS Library layout at predecessor `f043198`.
  The current commit changes capture identity and Markdown position/resource
  handling without changing that UI. Reader and wide/narrow
  visual baselines at ancestor `57e8d81cff537a55a48a89bf20bf20ce623046a1`
  remain under the same local directory; later commits changed position and
  navigation behavior, not the editorial layout;
- the 1 ms interval sample
  `.onereader/acceptance/ui-redesign-macos-scroll-exact.sample.txt` at that
  layout ancestor contains no stack occurrence of whole-content SHA work,
  `publishPosition`, `saveReadingProgress`, or `setAttributedString`. Its
  remaining active reader work is system TextKit/AppKit layout. This proves the
  application-owned per-frame path was removed; it is not a synthetic FPS claim.

No Simulator device was created or booted. Generic Simulator SDK compilation is
a build gate only and does not substitute for the physical-device record.

On 2026-09-04, branch head `c6dc636` was built for `generic/platform=iOS` with
Xcode 27 beta 6 as a thin arm64 iPhoneOS application. Version 0.3.1 (4) passed
strict on-disk signature verification with a local Apple Development signing
identity and Personal Team (identifiers redacted). It was installed over the existing
`io.github.zzqDeco.OneReader` application on the paired iPhone 13 Pro Max,
launched successfully, and its process remained present on a later device
process query. Xcode 27 `devicectl device capture screenshot` then produced the
1,284 x 2,778 physical-device Library image
`.onereader/acceptance/ui-redesign-iphone-exact-c6dc636.png`, which was visually
inspected. The final Sol max review conclusion for this head was `APPROVE`.

### iPhone native-reader touch-scroll correction

Runtime implementation commit
`f05eaf8e707e6b9f1e6a3ece08b86310129268cf` replaces the nested iOS text
viewport wrapper with the native `UITextView` as SwiftUI's represented view.
Plain text, rendered Markdown, and code now own their touch gesture surface and
maintain explicit vertical and, for code, horizontal scroll ranges. Large-file
height and code-width bounds are scanned off the main actor; the real worker is
cancellable, stale generations cannot publish, and reduced bounds reset the
corresponding `contentSize` axis after rotation, reflow, or font changes.

The branch adds physical-device-only layout and XCUITest gates. Deterministic
Library, text, Markdown, and code fixtures use real swipe gestures and assert
stable offsets instead of screenshot differences. The optional existing-
Library case swipes a real managed Markdown Source, terminates the process,
relaunches it, and independently checks the restored scroll offset plus the
currently visible source anchor; reading the stored Locator alone is not
treated as restoration evidence.

At this implementation commit, local Xcode 27 beta 6 validation passes 228
shared tests, release compilation, Sandbox packaging and entitlement checks,
project/document/release gates, and generic Simulator SDK compilation without
creating or booting a Simulator. Generic iOS-device `build-for-testing`
compiles the App, nine layout tests, and five UI tests; the arm64 Release
device-SDK build also passes. Hosted Xcode 26.6 run
[`33857965037`](https://github.com/zzqDeco/OneReader/actions/runs/33857965037)
passes the exact implementation SHA with the same 228 tests and complete native
validation gate.

The same implementation source was then exercised on the paired physical
iPhone 13 Pro Max running iOS 27.0 beta (build `24A5424a`) with Xcode 27 beta 6.
The native-layout target passed 9/9 tests and the real-touch target passed 5/5
tests, with zero failures, skips, expected failures, or runtime warnings. The
touch run covered Library vertical scrolling, native text and Markdown
vertical scrolling, code vertical and horizontal scrolling, and the existing
managed README Space. The README case performed a real swipe, terminated and
relaunched the App, then proved that the stored semantic anchor advanced, the
restored visual offset was nonzero, and the independently derived visible
source anchor advanced. The exact result bundles are retained locally as
`.onereader/acceptance/iphone-layout-exact-f05eaf8.xcresult` and
`.onereader/acceptance/iphone-touch-exact-f05eaf8.xcresult`. After acceptance,
the normal OneReader App was relaunched, the rebuildable XCUITest runner was
removed, and the main App plus Library data were preserved. Sol max's final
review conclusion for this source tree is `APPROVE`.

## iPhone physical-device record

On 2026-09-01 and 2026-09-02, implementation commit `3572f91` was built,
signed, installed, and launched on a wired iPhone 13 Pro Max running iOS 27.0
beta (build `24A5424a`). The device was paired, booted, Developer Mode was
enabled, and Developer Disk Image services were available.

- Every Simulator device instance was deleted before physical-device testing.
  Installed Simulator runtimes remain available to Xcode, but the generic SDK
  compilation gate did not create or boot a Simulator device.
- Xcode produced an arm64 Debug application with Bundle ID
  `io.github.zzqDeco.OneReader`, version 0.3.0 (3), and an automatically managed
  development signature. The personal development Team is supplied only on the
  local command line and is not stored in the project.
- The first install attempt reached the device and was rejected only because a
  free development profile already tracked three applications. The removable
  `PixSigilUITests-Runner` test artifact was uninstalled; PixSigil, EasyNote,
  and their data were not removed. Xcode recreates that Runner on the next
  PixSigil UI-test run.
- OneReader then installed successfully. The first launch request was rejected
  while the device was locked; after unlock, the same signed application
  launched successfully and its OneReader process remained present across
  repeated device-process checks several minutes apart.
- ScreenCaptureKit could not start the local device-view capture, so no physical
  screenshot is claimed. This record proves physical build, signing, install,
  launch, and process survival; it does not substitute a screenshot for visual
  layout acceptance.
- No physical iPad was connected. iPadOS evidence for this delivery is limited
  to the shared universal target, device-family metadata, complete iPad icon
  slots, and successful generic iPhone/iPad SDK compilation. A regular-width
  physical iPad walkthrough remains explicitly unrecorded.

On 2026-09-02, four representative inputs were then exercised through the
installed iPhone application's Open In URL path: a generated Markdown file, a
generated sanitized-HTML fixture, a public research PDF, and a generated RTF
file for the unknown-file fallback. Device-container inspection after the app
finished each import proved four immutable managed payloads and four committed
Source/Snapshot/AdapterPlan triples:

- Markdown selected `onereader.markdown` at confidence 0.98 and published two
  search documents;
- HTML selected `onereader.html` at confidence 0.98 and published one search
  document;
- PDF selected `onereader.pdf` at confidence 1.0 and published nine page search
  documents;
- RTF selected `onereader.quicklook` at confidence 0.1 and deliberately
  published no Observation or search document.

Runtime implementation commit
`8aaf8f920abaa12b5cbd417b87f2131693c2ac65` was rebuilt, signed, installed over
that Library, and launched again on the same connected iPhone. The same exact
commit received the first final Sol max review approval; no source file or Team
identifier is used as mutable evidence. The four persisted Sources remained in the
managed Library after replacement installation. Four Reading History rows and
four durable source-position records carry Markdown heading, sanitized DOM,
PDF page, and Quick Look Locators respectively, proving each import progressed
through presentation selection and position publication. This is device
evidence for import, managed snapshots, deterministic routing, indexing
capability gates, presentation entry, application replacement, relaunch, and
persistence. Screen-level PDF/text pixels, selection and annotation gestures,
compact-layout pixels, and physical iPad behavior remain unclaimed.

The Sol max Reviewer returned `APPROVE` with no P0, P1, or P2 finding. It
independently confirmed that the mobile original-source policy, PDF page-rect
restore, persistent removal recovery, capability-limited fixture routing, and
evidence boundaries close the prior findings. The only P3 recommendation was
to place the implementation SHA directly in this durable record; the paragraph
above applies that recommendation. A final delivery-metadata-only commit is
revalidated and reinstalled before handoff without changing runtime sources.

### Universal reading-position record

On 2026-09-02, implementation commit
`dc87f405bc6bae9c45aad93f0ead442dcc89bb9e` was built from the
`OneReader-iOS` application scheme with Xcode 27 beta 6 (build `27A5252f`) and
the iOS 27 SDK. The signed version 0.3.0 (3) application was installed and
launched on the same connected iPhone 13 Pro Max running iOS 27.0 beta (build
`24A5424a`). The personal development Team was provided only as a command-line
override and remains absent from the project.

The running application imported
`https://raw.githubusercontent.com/xiaolai/time-as-a-friend/master/README.md`
through its public Open In URL path. Device-container inspection proved a new
immutable remote Source and Snapshot plus a durable `reading_progress` row.
After terminating the process and launching the app again, a second device
container read showed the same Source/Snapshot position republished with:

- adapter `onereader.markdown` and text granularity;
- `README.md`, line 1, UTF-16 source/rendered offsets, heading structural path,
  exact quote context, and Snapshot-bound fingerprint;
- display label `README.md · 第 1 行 · 0%` and normalized fraction
  `0.0010395010395010396`.

This is physical-device evidence for import, presentation callback, debounced
SQLite persistence, terminated-process restart, Locator restoration, and
position remeasurement. The complete automated suite covers PDF page/rect,
HTML/web/EPUB DOM and fraction, Markdown/text/code ranges, directory/repository
child identity, Quick Look document checkpoints, stale presentation rejection,
and refresh relocation. Quick Look still does not claim private preview page or
scroll state. No physical iPad was connected, so iPadOS physical gesture and
regular-width layout acceptance remains unrecorded.

The exact implementation commit passed 204 tests. The final Sol max reviewer
returned `APPROVE` with no P0, P1, P2, or P3 finding and confirmed no new
concurrency, persistence, refresh-recovery, or reading-position regression.
The final documentation/tooling-only head passed the complete native validation
path with Xcode 27 beta 6 and
`ONEREADER_IOS_DESTINATION=generic/platform=iOS`. Xcode
26.6 separately passed every stable gate through macOS packaging, codesign, and
Sandbox entitlement validation; its local default Simulator stage was not
available because no current Simulator runtime is installed, and none was
downloaded. Hosted CI/release remains pinned to Xcode 26.6 and its default
unsigned Simulator target. No Simulator device was created or booted; the
Simulator device list was empty after validation.

## Fixture and contract coverage

### Cross-format physical recovery gate (v0.3.2)

The physical UI suite now uses a fresh UUID-isolated managed Library for each
recovery case. It performs actual local import and adapter preparation for
generated PDF, EPUB, HTML, and Markdown files. Each case retains that same
Library across process relaunch; malformed UUIDs cannot fall through to the
production Library. The former opt-in automatic test against a user's existing
Space is replaced by the isolated managed Markdown case.

The suite covers same-page and later-page PDF destinations, HTML, both EPUB
spine items, and Markdown. It separately waits for persistence and compares
the actual native viewport before/after Space switches and relaunch. PDF
observations use both live page coordinates; Web observations use native content
offset/fraction and the actual loaded DOM document title (not the persisted
spine Locator); Markdown also checks the independently derived visible source
offset. Screenshots are retained at the scrolled and restored states.

Runtime implementation `df4ba5a70774848e6d60bf55b106185ca4b51c64` passed the
complete **10/10 physical UI suite** on 2026-09-05: all six recovery cases plus
the four existing Library/text/Markdown/code touch-scroll regressions. The
device was an iPhone 13 Pro Max running iOS 27.0 (`24A5424a`), built with Xcode
27.0 (`27A5252f`) at `/Applications/Xcode.app/Contents/Developer`. Retained local
evidence:

- `.onereader/acceptance/cross-format-device-df4ba5a.xcresult`: 10 passed,
  zero failures, zero skipped, no runtime warnings;
- `.onereader/acceptance/cross-format-device-df4ba5a-attachments/`: 18 retained
  screenshots across scrolled, Space-restored, and process-restored states;
  PDF, Markdown, and second-spine EPUB restoration screenshots were visually
  checked against their scrolled states;
- `.onereader/acceptance/cross-format-post-layout-validation.log`: 234 shared
  tests passed, release build, Sandbox packaging/codesign/entitlements, project
  drift, documentation/release policy, and generic iPhoneOS compilation passed;
- hosted [CI / Native validation](https://github.com/zzqDeco/OneReader/actions/runs/33952657065)
  passed on this exact runtime implementation;
- final Sol max review: `APPROVE`, no P0/P1/P2 blockers;
- production `Library.sqlite` and `Library.sqlite-wal` copied before and after
  the isolated UI runs were byte-identical (`cmp` succeeded). These private
  copies and all generated fixtures remain local and untracked.

PDF destinations now wait for nonzero native layout. Native text positions use
source-anchor line-relative offsets instead of only making a range visible.
Six deterministic PDF tests cover all four rotations, both page coordinates,
within-page capture, lifecycle targeting, teardown, malformed geometry, and
deferred single-shot restoration. The generated six-page PDF was additionally
checked with `pdfinfo` and its first full page rendered for visual inspection.

The predecessor `17ebd694` had passed native CI but only 2/6 physical recovery
cases: PDF returned to the top, Markdown shifted its viewport, and the
second-spine EPUB test had its Done tap intercepted by AssistiveTouch. Its
failed result and screen recordings remain separate from the passing evidence.
The test now taps an unobscured button location and verifies sheet dismissal;
device accessibility settings were not changed.

The supplemental hosted-layout gate is now complete. On 2026-09-05, checkout
`b86a98c54193b91b579c0ac62cbedda5d43fe87f` reran the exact same built runtime
and test bundle on the unlocked physical iPhone: **9/9 hosted layout tests
passed**, zero failures/skips/runtime warnings. That checkout differs from
runtime commit `df4ba5a` only in documentation. The host uses
`TEST_RUNNER_ONEREADER_UI_TEST_FIXTURE=text-scroll`, and the destination is
explicitly `platform=iOS,arch=arm64`. Evidence is retained at
`.onereader/acceptance/cross-format-layout-b86a98c-unlocked.xcresult` and its
adjacent `.log`; test execution finished at 2026-09-05 16:06:14 +08:00.
Production SQLite and WAL were copied again after the hosted tests and remain
byte-identical to the pre-test copies. No OneReader test process or UI Runner
remained on the device, and the main App/Library were preserved before the
window was handed back to the other task.

The earlier `.onereader/acceptance/cross-format-layout-df4ba5a.xcresult`
continues to record a cancelled device-lock preflight, not a test pass.
[CI](https://github.com/zzqDeco/OneReader/actions/runs/33953525971) also passed
on documentation checkout `b86a98c`. All runtime and physical gates for
[PR #15](https://github.com/zzqDeco/OneReader/pull/15) are now complete; subsequent
documentation-only commits still receive their own required CI check. No
merge, new tag, distribution, or Simulator boot was performed. This record
does not change the released v0.3.1 evidence above.

### Deterministic contracts

Generated, non-copyrighted fixtures exercise PDF, EPUB, Markdown, text, code,
HTML, directories, web snapshots, public GitHub archives, remote documents,
and unknown-file Quick Look routing. Adapter tests cover every declared
capability and current/relocated Locator behavior. Security cases cover ZIP
traversal, symlinks, expansion limits, Unicode/case collisions, HTML active
content, private-address and plain-HTTP rejection, redirect/origin boundaries,
bounded text loading, and local resource escape.
Controlled WebKit resource tests additionally cover MIME denial, the 32 MiB
ceiling, chunk bounds, symlink escape, and stop-before-next-chunk cancellation.

Runtime tests use fake model sessions to cover the five task shapes, exact
Snapshot manifests, low-confidence waiting, Provider disclosure, budgets,
four-read concurrency, ordered reinjection, cancellation, late output,
interruption/resume, Artifact spill, four-stage projection, endpoint isolation,
stream limits, redaction, and transactional structured-output validation.
Routing tests require one explicit Source/Snapshot target, resume from the next
Source checkpoint after confirmation/dismissal, and prove that a terminated UI
stream cannot cancel a replacement Run. Recovery tests persist pipeline
provenance and prove disclosure/interrupted evidence answers stop after the
answer, scout/materialize resume at the next phase, delayed explicit
cancellation is Run-ID scoped, and an interrupted Run can be abandoned.

Persistence and workspace tests cover atomic import, digest deduplication,
legacy backup, FTS rebuild and Chinese substring fallback, annotation and
progress round trips, metadata-free progress decoding, invalid position
fraction rejection, Quick Look capability gating, preferences, index-job
deduplication, rich position restore, immediate Source-switch and lifecycle
flush, same-Source child generation rejection, Source refresh/debounce
interleaving with metadata remeasurement, historical Snapshot rejection,
refresh failure recovery on both sides of the commit boundary, platform
import-purpose selection, injected security-scope balancing, the macOS bookmark
database/renewal contract, pending frozen-plan adoption, Space generation
isolation, and crash-safe Agent state. They do not claim a document-provider
bookmark lifecycle walkthrough on physical iOS hardware.
Schema-v9 tests prove ordinary evidence Observations remain outside search,
late superseded-plan publication loses the active-plan CAS, directory indexes
expand every PDF page and EPUB spine item, repeated Markdown text maps to exact
source ranges, and WebKit emits no callback after stop returns. A real v8
fixture proves bootstrap rebuilds global search without opening the migrated
Space. Markdown mapping fixtures exclude link destinations, raw HTML, inline
backtick delimiters, code fences, and repeated language identifiers while
preserving escapes, entities, and UTF-8-to-UTF-16 offsets. Normalized multiline
code spans and indented fences prove incomplete or syntax-anchored leaf maps are
discarded wholesale; left/right cross-leaf selections prove adjacent mapped
spaces cannot become partial Locators. AppModel coverage proves a Provider
mutation immediately removes an invalidated interrupted Run from Inspector state;
nested HTML fixtures prove sanitizer and presentation use one Snapshot resource root.
Removal recovery coverage forces both the metadata transaction and immediate
restore to fail, then proves the next Library initialization restores the
managed container from a durable journal. PDF anchor coverage rejects malformed
rectangles, clips valid geometry to the page, and gives a recorded page rectangle
priority over ambiguous quote-only fallback. Mobile source-action coverage
exposes explicit HTTP(S) origins but never presents a stale document-provider
file URL as an openable original.

## macOS v0.2 baseline record

On 2026-09-01 the ad-hoc signed Sandbox app was exercised with a managed
snapshot of `xiaolai/time-as-a-friend` and its included PDFs. Local acceptance
material remains outside Git:

- the public GitHub repository imported as one Source and one Reading Space;
  Processing completed with no duplicate index job left behind;
- the directory tree composed Markdown, image, and PDF child adapters; Chinese
  Markdown rendered in a selectable native surface;
- the included `first-edition.pdf` opened through PDFKit in both wide and
  900 x 650 windows;
- searching `时间管理` returned accessible rows with Source and context, and a
  result jumped back to the anchored Markdown document;
- a PDF bookmark, Markdown exact-quote highlight, and anchored note survived
  application relaunch with `current` anchor state;
- 1440 x 900 and 900 x 650 layouts were exercised with the Inspector visible;
  the compact Inspector used its overlay presentation without an AppKit
  constraint loop;
- the deep reading theme and 120 percent PDF scale were changed through native
  Settings; the accessibility tree exposed Library, navigation, search,
  Inspector, annotation, and toolbar labels.

No model was configured during this walkthrough. Reading, search, annotation,
history, and restart recovery therefore provide explicit no-Provider evidence.

## Release-only acceptance

Release-reference fixtures prove an annotated `vX.Y.Z` tag must be exactly the
checkout and `origin/main` tip, while lightweight and behind-tip tags fail.
Entitlement fixtures prove Sandbox, network client, and user-selected read-only
access are required, and user-selected read-write access fails. A local dry run
produced a valid DMG and ZIP whose SHA-256 sidecars and manifest verified; the
manifest records database schema 9, adapter schema 1, Agent runtime schema 5,
ad-hoc signing, Sandbox, and unnotarized state.

The workflow contract makes manual dispatch artifact-only and refuses to
overwrite an existing GitHub Release. The public repository protects `main` and
`dev` with pull requests, administrator enforcement, immutable history, and the
required `Native validation` check.

On 2026-09-05, annotated `v0.3.1` was published from protected
`main@d45d73a836d200d053f8b0fbf17e118cd5896c8e`. Main CI
[`33867621471`](https://github.com/zzqDeco/OneReader/actions/runs/33867621471)
and independent tag Release
[`33941769373`](https://github.com/zzqDeco/OneReader/actions/runs/33941769373)
passed all 228 shared tests and the complete validation bundle. The
[public release](https://github.com/zzqDeco/OneReader/releases/tag/v0.3.1)
contains DMG, ZIP, a manifest, and their three SHA-256 sidecars.

Post-publication download verification passed every sidecar. Manifest tag,
commit, version, schema, dependency-lock, license, and notice digests matched
the exact tag. The ZIP application is arm64, version 0.3.1 (4), minimum macOS
26.1; its strict signature and Sandbox entitlement checks pass. The DMG mounted
read-only and contained the identical application tree. Both include the
Apache-2.0 license, third-party notices, and 29 upstream license/notice files.
The verification image was ejected afterward.

The release is explicitly ad-hoc signed and not notarized. iPhone test evidence
does not imply an iOS binary, TestFlight, App Store, or physical iPad release.
