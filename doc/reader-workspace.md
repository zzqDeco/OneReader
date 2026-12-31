# Reader Workspace

Paragraph-level bilingual reading is enabled through Reading Assistance's
**双语** tab, the contextual selection bar (**译此段**), the appearance panel
(`Aa`), and macOS Reading menu shortcuts (`⇧⌘B` / `⇧⌘T`). Translations stay
strictly derived in the versioned v13 SQLite cache and return to immutable
original Locators for navigation and annotation. See
[bilingual reading](bilingual-reading.md).

## Product shape

OneReader opens as a Library, not a format picker or chat screen. A Reading
Space can contain one or more local files, directories, web snapshots, or
public GitHub snapshots. Adding material always starts with a generic Source;
the deterministic registry chooses the immediately readable presentation and
the optional Reading Agent may later propose additional structure.

The primary workspace contains:

- All Spaces, Inbox, Reading, Read, Archived, Recent, Processing, Favorites, and Space navigation while the
  Library is active;
- Outline, Sources, Route, and Search navigation in the same leading column
  after a Space opens;
- one central native reading surface;
- optional trailing Reading Assistance for notes, citations, factual run
  activity, and evidence-grounded questions.

The Agent never replaces the reading surface and basic reading never waits for
a Provider.

All workspace views consume the decoupled visual design system under
`Sources/OneReader/Design/Tokens/` (`DS.Color`, `DS.Space`, `DS.Radius`,
`DS.Border`, `DS.Metrics`, `DS.Typography`) and zero-`AppModel` primitives under
`Sources/OneReader/Design/Components/`, with feature views split cleanly across
`UI/Workspace/`, `UI/Library/`, `UI/Reader/`, `UI/Inspector/`, `UI/Notes/`,
`UI/Settings/`, and `UI/Surfaces/`. See
[Design System](../design-system/onereader/MASTER.md).

The Library also provides a native [notes center](notes-center.md) for global
Annotation search, tags, safe edits/deletions and static Markdown exports. It
shares the Inspector's original Annotation IDs and resolves the original
snapshot before navigation. When an Annotation or Q&A citation belongs to the
Source's current latest Snapshot, opening it enters live reading mode (`.live`)
so subsequent scrolling continues persisting reading progress without a
historical-review banner. When it belongs to an older Snapshot, opening it
enters read-only-progress historical preview (`.historicalPreview`), displays an
explicit action to return to the latest edition (plus a contextual return to
Notes Center when opened from there), and never overwrites the current edition's
reading position. Historical evidence is never relabeled as the current snapshot
merely to navigate successfully. When CloudKit sync advances a Source to a newer
Snapshot whose immutable blob is still downloading, the open reader pins to the
prior Snapshot using a separate `.syncPinned` display mode (preserving revision
consistency without showing the historical-note banner) and relocates smoothly
onto the latest edition once the blob arrives. Saving an old answer as a note
retains its original Locator and classifies it against the latest Snapshot: only
a resolved, still-present quote is marked relocated; missing or unverified
evidence is marked orphaned.

## Import and Processing

Drag/drop, Finder Open With, the system file picker, iOS/iPadOS Open In, system
sharing and URL paste can enter the durable capture coordinator. Add Materials
defaults to Inbox; Command-O and the explicit direct-reading option retain
immediate reading. A received task is durable before the host downloads or
imports it. See [capture and inbox](capture-inbox.md) for receipt recovery and
reversible Space organization. The import then commits a managed
Snapshot and installs a deterministic AdapterPlan. Index work is keyed by
Source ID, Snapshot ID, AdapterPlan ID, and a generation token. A second request
for the same plan attaches to the existing job; a new Snapshot or plan cancels
the obsolete generation and discards its late result.

On iOS the system file picker's presentation flag is independent of its pending
import purpose. Dismissing the picker must not discard that purpose: SwiftUI
closes the picker before delivering the selected URLs. Completion consumes the
purpose exactly once; cancellation clears it explicitly. Choosing a local file
from the Add Materials sheet first dismisses that sheet and opens the system
picker from its `onDismiss` callback, avoiding overlapping modal presentations.
The selected security-scoped URLs still pass through the normal atomic managed
import, including the existing-Space destination and reauthorization paths.
Only the app's Documents folder is exposed in Files; managed Library content
remains private in Application Support.

When a directory or repository opens without a saved Locator, the reader
prefers a root README, then common index/summary/TOC names, before falling back
to the first readable child. Incidental license or asset files therefore do not
replace the book overview as the initial reading surface.

That preference is confined to a directory listing adapter. Sequential materials
use the adapter's native readable-node order: a new PDF starts at page 1 and an
EPUB starts at its spine head, regardless of outline titles, slashes, or index
filenames. Explicit navigation and existing saved positions still take priority;
the fix does not reset any previously saved position.

A failed item stays visible with its error and can be dismissed. Source removal
requires an explicit confirmation. An exclusive managed copy moves to macOS
Trash or a persistent transaction-safe iOS removal journal; the original
selected item is never modified. Failed iOS restoration is retried during the
next Library initialization rather than being abandoned in a temporary
directory. The
database transaction also detaches the Source, removes its annotations and
history, invalidates graphs/frozen routes, clears their unit/plan progress, and
cancels active Agent runs for every affected Space. If that transaction fails,
the host attempts to restore the managed copy from Trash.

Refreshing an existing Source stages a new immutable managed Snapshot under the
same Source identity, probes and indexes it independently, then commits the
revision and anchor migrations together. Exact structural/quote matches become
`relocated`; missing evidence becomes `orphaned`. The previous Snapshot and old
Locator are retained and are never rewritten to look current.

## Presentation surfaces

| Content | Surface | Native behavior |
| --- | --- | --- |
| PDF | PDFKit | continuous pages, selection, page Locator, zoom |
| Markdown | `swift-markdown` AST plus `NSTextView`/`UITextView` | selectable rich headings, lists, quotes, code, tables, same-file `#anchor` and contained intra-repo relative links |
| Text | `NSTextView`/`UITextView` | selectable, themed, bounded line width |
| Code | monospaced `NSTextView`/`UITextView` | selectable with horizontal scrolling |
| HTML/EPUB/web snapshot | controlled WKWebView | app-served sanitized bytes (including Presentation MathML and static SVG), intra-EPUB cross-chapter links, and explicit external-link handoff |
| Unknown file | Quick Look | source-level bookmark/note only, with the limitation shown |

PDF reading on both macOS and iOS/iPadOS uses the shared `PDFZoomController` and
starts at fit width. The PDF preference is a multiplier of that width (100%
means fit width), not an absolute one-point-to-one-point scale. Native PDFKit
owns the live pinch scale; reading-position publication and unrelated SwiftUI
updates never reapply the preference. A changed preference, viewport width, or
explicit zoom command is the only host-owned scale update. Width changes retain
the current relative zoom. PDF controls expose zoom out, the live percentage,
zoom in, and fit width; each command uses the current native scale and is
consumed once. Pinch zoom remains native and does not change persisted global
defaults.

The iOS bundle opts into ProMotion with
`CADisableMinimumFrameDurationOnPhone=true`. Native scroll views continue to let
UIKit/Core Animation choose the actual rate according to interaction, hardware,
power, and thermal policy; OneReader does not run a permanent 120 Hz display
link. High-refresh configuration is separate from rendering-hitch acceptance.
Physical-device performance tests record the OS scrolling/deceleration frame
rate and hitch metrics on generated PDF material; those numbers do not prove
every large or image-heavy document stays at 120 FPS.

PDF viewport captures retain their exact Locator without broadcasting that
capture through the global application model unless navigation availability
changes at a content boundary. Small position consumers observe a separate
deduplicated projection. The existing 350 ms save boundary still updates the
database and synchronous progress cache, but PDF position-only saves while reading
do not rebuild the whole reader or the hidden Library shelf. Library return,
route/unit changes and reloads publish normally. Source/Space transitions still
flush the exact position. Navigation buttons/shortcuts remain immediate, and
failed saves revert the badge to its durable position. This scoped notification
is limited to the active PDF's Source/Snapshot/Adapter identity; Markdown, text,
code, Web and Quick Look keep their existing global refresh behavior. It is a
performance boundary, not an assertion that every frame hitch has been eliminated.

Native Markdown renders safe plain-text fallback for HTML blocks and `<br>` line
breaks (deliberately unmapped so selection stays fail-closed), and never fetches remote Markdown image URLs.
Contained relative Markdown links (such as `docs/guide.md` or `../assets/cover.png`)
and same-document `#heading` anchors navigate inside the active snapshot rather than being dropped.
Relative images are resolved from the Markdown document directory and then
confined to the same read-only Snapshot-root loader used by controlled WebKit.
This permits book layouts such as `docs/chapter.md -> ../assets/figure.png`
without permitting a path/symlink escape; MIME and 32 MiB limits still apply.
Image metadata is inspected before decode, source dimensions are
bounded to 16,384 pixels and 64 Mi pixels, and accepted images are downsampled
to a 4,096-pixel maximum decoded edge; unavailable or remote images keep a
readable alt-text placeholder. Rendered image attachments are deliberately
unlocatable text, so selection cannot fabricate an anchor. A position capture
that begins on an image instead uses that image's real Markdown source range,
or the nearest mapped text when no image range exists, so image-heavy chapters
do not retain a stale position. Tables use readable
bordered rows rather than tab-separated fallback text. Leaf text carries deterministic source UTF-16
attributes through heading, emphasis, list, and code styling. Mapping begins
from each `swift-markdown` AST leaf `SourceRange`; inline-code delimiters and
fenced-code delimiter/language lines are then removed before alignment. UTF-8
byte columns are converted to source UTF-16 offsets, and escape/entity
expansions retain the whole source token as their anchor. Link destinations,
code syntax, and omitted raw HTML are therefore never candidates for visible
text. A leaf installs mapping attributes only when every visible UTF-16 unit is
covered. Code-span newline normalization, indented fences, and indented code
blocks therefore drop the whole leaf map instead of exposing a partial or
syntax-anchored range. An explicit unavailable-map sentinel propagates that
failure through selections crossing either edge of the leaf, so an adjacent
mapped space cannot become a partial Locator. Selections map rendered ranges
back to exact source ranges and fail closed when no map exists. Positions prefer
the same exact mapping, but may use a real unavailable-leaf source range or
nearest mapped source run as a non-selection resume anchor; repeated text never
falls back to a first/unique-match guess.

Controlled WebKit resources are confined to the Snapshot root, reject symlinks
and unsupported MIME types, cap each resource at 32 MiB, and stream in 256 KiB
chunks with cancellation. Scheme callbacks and stop are serialized so no
response/data/finish/failure callback occurs after stop returns. Source
JavaScript, automatic navigation, and
cross-Snapshot loads remain disabled. The system reader theme follows the live
platform color scheme.
Nested HTML uses the same Snapshot resource root for sanitizer rewriting and
scheme resolution, so `chapters/page.html` can load a rewritten
`chapters/img/a.png` without duplicating the chapter path.

## Search, annotations, and progress

Search can target the current Source, current Space, or complete Library.
In the Library shelf, unified search queries matching Spaces, full-text indexed
Observations across the Library, and private Notes/Highlights in parallel, and
opening a hit jumps directly to its Space and Snapshot-bound Locator.
Results include title, source, Snapshot-bound Locator, and jump context. FTS5
snippets delimit matches with ASCII separators (`\u{001E}` / `\u{001F}`) rather
than literal brackets so citations like `[1]` and code like `items[0]` stay
intact while matched terms highlight visually in Library and Space search. The
FTS fast path has a bounded exact-substring fallback for unsegmented scripts.
Indexed hits derive a query-specific quote/range Locator while preserving PDF
page identity. Only the active AdapterPlan's completed projection is visible;
ordinary evidence reads are never indexed implicitly. Publication compares the
Snapshot/plan pair transactionally, and interrupted staging is discarded on
restart. When schema v9 replaces the legacy v8 FTS table, bootstrap enumerates
every active searchable AdapterPlan without requiring the user to open its
Space and schedules a deterministic projection rebuild.

Bookmarks bind the current presentation Locator. Highlights require a real
selection and a presentation that supports structured anchors. Creating a
bookmark or highlight saves inline without forcing the trailing Reading
Assistance panel open; only explicit note creation opens the Inspector. Notes
can bind the selection or current position. Quick Look never advertises
structured highlight or AI evidence. Annotation rows show localized current,
relocated, or orphaned anchor state and distinguish historical snapshots from
the latest revision. The annotation editor keeps raw state and exact
Snapshot/Adapter/Locator metadata in an explicit technical details disclosure.
Active non-orphaned highlights support five colors (`amber`, `sage`, `sky`,
`rose`, `violet`, mapping legacy `"yellow"` to `amber`) and render
non-destructively in-place across native Markdown/text/code, PDFKit, and
controlled WebKit surfaces. Selecting text on the reading canvas exposes a
floating contextual bar for one-tap colored highlighting, copying, note-taking,
evidence Q&A, and native selection clearing; clicking or tapping an existing
inline highlight opens an inline bar to recolor, edit its note, copy, or delete
it. Controlled WebKit captures `prefix`/`suffix` quote context around selections
so repeated words can be disambiguated without guessing. Space annotation
queries include any Source currently attached to the Space so notes captured in
the Inbox remain visible when organized into a target Space. Spaces and Sources
can be renamed, shared Sources can be detached from a Space without deleting the
underlying Source or its annotations, Spaces can be deleted cleanly, and Sources
can be marked as primary or reference (when a Space contains multiple Sources)
so reference attachments do not dilute Space progress. Single-source Spaces
synchronize favorite state and matching source renames between the Space and its
sole Source.
Rename and Space-deletion alerts belong to the persistent workspace, not the
conditional Library sidebar. Compact iPhone navigation sheets present their
own lifecycle alert while the obscured root presenter is inactive.

PDF highlights with repeated exact text use a unique overlap with their saved
selection rectangle only within the identical Snapshot, including original
previews of relocated annotations. Across revisions,
neither the old page nor rectangle disambiguates a match; ambiguous quotes are
not painted. Controlled WebKit maps each unique quote across adjacent text
nodes, preserving inline emphasis/links and whitespace. It wraps each covered
text segment and merges overlapping ranges without replacing element markup;
clearing highlights restores the original text structure. Hidden/script text
cannot bridge a visible match.

Progress stores source position, per-unit completion, current frozen-plan step,
and reading history independently. Each Source position carries its immutable
Snapshot Locator, a presentation granularity, optional normalized fraction, and
a short resume label. Search and graph navigation resolve Locators before
presentation; annotation and Q&A evidence previews pin their original Snapshot.
Text and
Markdown surfaces select and scroll to the quote (using prefix/suffix context
to disambiguate repeats), WebKit scrolls to a validated DOM/quote anchor, and
PDFKit navigates to the recorded page and prefers its clipped selection rectangle
before quote-only fallback. A rect-derived selection is shown only when it
matches the stored exact quote, but the rect still determines the reading
position when repeated page text would make the first quote match ambiguous.
WebKit also stores a normalized scroll fraction as a fallback when structural
and quote relocation cannot find the old anchor.

All presentation surfaces emit one normalized position stream:

| Material | Recorded and restored position |
| --- | --- |
| PDF | exact Snapshot, page index, normalized page fraction, page anchor and macOS viewport placement; selection rectangles remain annotation anchors |
| Markdown, text, code | source UTF-16/range, line, quote/fingerprint, normalized text fraction |
| HTML and web snapshot | visible-element DOM path, nearest outline-heading DOM path, quote/fingerprint, normalized scroll fraction |
| EPUB | spine `href` plus the controlled-Web DOM/quote/fraction position |
| directory, local Git, GitHub | child relative path plus that child's text, PDF, or DOM position |
| Quick Look fallback | Source/Snapshot document-level last-open position only |

macOS PDF viewport positions include optional normalized screen placement for a
validated page-bounded anchor. This retains side/page-gap whitespace that page
coordinates alone cannot express, especially when a wide poster shares a
continuous document with narrower pages. Restoration first navigates to the
page anchor, then corrects the native clip bounds using converted coordinates
and AppKit's scroll constraints. At unchanged window geometry/zoom this retains
both horizontal and vertical placement; different viewport sizes apply the
normalized placement where native document bounds permit it. No gesture or
scroll delegate is replaced. Old viewport/page/rect positions remain readable
without migration, but their previously lost whitespace cannot be reconstructed.
Quote-bearing selections ignore and clear viewport-only metadata.

Native text bridges keep one coalescer for a live-scroll burst and wait 150 ms
after its latest bounds change, so text layout, quote extraction,
observable-model mutation, and storage scheduling do not run on every display
frame. AppKit publishes immediately at live-scroll end; UIKit does so when drag
or deceleration ends. The normalized position stream then uses a 350 ms
persistence debounce. Before any Source/Space switch or inactive-scene flush,
the host asks the active bridge for its current sample. Text and PDF bridges
answer synchronously. Controlled WebKit evaluates a host-owned capture function
against the live document; its result remains bound to the prior Space, Source,
Snapshot, and presentation generation, so a Source/Space transition cannot make
the callback write into the new reading context. A Space transition issues that
capture once before changing context; opening the selected Source does not ask
the retired surface a second time. In a multi-window app session, the request is
also bound to the key window's presentation target and expected Source/Snapshot.
Claim is main-actor exclusive, so another mounted Web view cannot race the
active window's asynchronous result. WebKit records the visible element as the
restore anchor and the nearest preceding heading separately for outline
previous/next state. On the same Snapshot, the normalized fraction preserves the
exact viewport while DOM/quote evidence remains available for relocation. A
failed WebKit evaluation may fall back to the last normalized fraction, but
that fallback removes stale DOM path, outline path, quote, and fingerprint
evidence so restoration cannot jump to an old paragraph ahead of the saved
fraction. Native Markdown positions use the current source line ahead of any
stale heading path when deriving outline state. Reopening a Space restores its
most recently updated Source.
The reader footer shows the saved label, and Library cards show the latest
resume target plus aggregate Source reading fraction even when no Provider or
Reading Graph exists. Graph-unit completion remains a separate route fact and
is only the card's fallback when no Source fraction has been observed.

The Route view exposes unit completion plus reading history. Agent-generated graph/route revisions remain
pending while the reader is on a frozen plan; adopting a pending route is an
explicit action that migrates only still-valid progress.

Agent adapter routing runs per explicit current Source/Snapshot target before
scouting and graph materialization. Low-confidence proposals stay in Activity
for confirmation. Confirming, dismissing, or resuming continues from the next
persisted pipeline checkpoint; standalone questions and completed route
projections stop instead of starting the structure pipeline. Another wait stops
the pipeline again. Interrupted work can be explicitly abandoned, while stale
Provider or Source bindings terminate it automatically. Leaving a Space cancels
only the Run that owns the terminated event
stream, so a delayed A-to-B transition cannot cancel a newer Run after returning
to A.
Activity rows preserve redacted Source, Snapshot, Adapter, Locator digest, and
outbound byte-range metadata so the disclosure describes what was actually
sent without storing body text, paths, or notes.

## Native editorial hierarchy

The Library uses a quiet grouped background, one bounded continuation card,
and a scannable shelf of light semantic covers with a stable-color book spine.
The continuation percentage uses an explicitly linear, minimum-width progress
track, including at zero after returning from the reader; it does not change
which reading position or progress fraction is persisted.
The continuation card measures useful copy width; at narrow/accessibility
widths its full wrapping title, resume and progress move below a small cover/
action header. Shelf covers keep a minimum ratio but can grow with enlarged
titles instead of imposing a clipping fixed height.
Generated covers are placeholders, not extracted book artwork. The title lives
once on the cover, with source count/progress and organization below it. Larger
Dynamic Type switches to wider cards rather than squeezing two tall text blocks
into a compact shelf. It does not use decorative
gradients or dashboard-style metric cards. System sans-serif type belongs to application chrome; prose defaults to the
platform serif design and supports user-selectable `serif`, `sansSerif`, or
`monospaced` families alongside `system`, `paper`, `sepia`, and `dark` themes;
code remains monospaced. Configurable prose measure ranges from `520` to `960`
points across native and controlled-Web surfaces.

Opening a Space replaces Library navigation with its reading navigation rather
than nesting another column. Reading Assistance is collapsed by default and is
opened deliberately. User-facing chrome says 阅读空间、阅读辅助、引用 and 版本;
adapter names, digests, and identifiers live only in explicit run or citation
detail disclosures.

Library actions live beside its heading instead of preceding it as a floating
button. Reading navigation uses a 240-point ideal width and named tabs; the
Inspector uses the same named tab hierarchy. At accessibility Dynamic Type
sizes, these pickers use a native menu rather than clipped segments. Neither
view changes which tabs the host permits.

The notes center keeps Space/type filters immediately visible. Source, tags,
time and order live under More Filters, whose label reports active extra
filters even while collapsed. Results are quiet separate cards, with independent
selection, Return to Original, Edit and More controls. The persistent macOS
`notes-export` AppKit button stays in the content footer, with its existing
keyboard equivalent; it is not moved back into a toolbar. Pending debounce and
first loads show loading, not a false empty list. Settled read failures offer
retry; export/deletion are disabled while the current results are unsettled or
loading. Ordinary status is localized while exact anchor metadata remains in
the editor's details and existing export values remain unchanged.
Export scope, privacy options and captured preview remain separate native Form
sections. No export/persistence semantics change.

OCR keeps on-device processing and accuracy limitations in its main section.
Advanced native-text replacement, unfinished-page reasons and per-page
provenance are named disclosures; the underlying evidence and revisions are
unchanged. The OCR panel uses a fixed preferred size only on macOS, so iPhone
content follows the native sheet and safe area. Import's iPhone keyboard opens
only when the user chooses URL entry; macOS retains immediate keyboard focus.

Shared action labels carry their minimum hit area inside the actual button
label (44 points on iPhone, 28 on Mac). Multi-action groups use an adaptive
horizontal/vertical layout and separate accessibility children. They never
merge open, edit or destructive controls into one combined accessibility action.
This refinement leaves source rendering, reader gestures, PDF scale, source
Locators, cache, model disclosure and progress capture untouched.
Reader header/footer reflow retains one action tree. Flexible titles and saved
position text do not dictate the entire action group's width; Mac footer groups
gain rows at constrained widths instead of clipping controls.

Directory outlines filter actual image and font media rather than directory
names. A readable `assets/README.md` therefore stays visible, while cover bytes
remain out of the reading sequence. Previous/next uses that same readable node
set, so sequential navigation cannot enter an item hidden from the outline.
Navigation resolves exact Locators first, then format discriminators such as PDF
page, EPUB spine, DOM path, structural heading, fingerprint/quote, and nearest
preceding Markdown line. A relative path is used alone only when it identifies
one node; multiple headings in one Markdown or HTML file therefore cannot all
collapse to the first outline item. Previous/next controls are disabled at the
resolved sequence boundaries.

## Responsive and accessible behavior

macOS uses a 338-point trailing Reading Assistance panel at wide sizes and a
dismissible drawer below a 760-point detail width, preserving the reader at the
900 x 650 minimum. Regular-width iPad uses the same adaptive split workspace.
Compact-width iPhone keeps the reader full width and presents
Outline/Sources/Route/Search and Reading Assistance in separate medium/large
sheets. It has one system inline navigation title and one stable safe-area footer with
minimum-44-point actions: directory, previous item, next item, appearance (`Aa`
half-sheet), and notes, plus OCR when available. The action grid gains rows at constrained widths
or enlarged Dynamic Type. There is no second custom title bar or horizontally
scrolling toolbar. PDF adds dedicated zoom controls immediately above that bar;
adjustment/percentage and fit width can stack. Other presentations do not show
PDF-only controls. Interactive PDF controls have at least 44-point targets and
explicit accessibility labels. Shared Mac-mounted layout tests do not prove
physical-iPhone Dynamic Type scaling or touch/gesture acceptance.

macOS commands expose import, Space import, return to Library (`⇧⌘L`), search,
previous/next content, bookmark, highlight, bilingual reading (`⇧⌘B` / `⇧⌘T`),
zoom/font sizing (`⌘=`, `⌘-`, `⌘0`), and the 900 x 650 / 1440 x 900 window
presets; external Finder file opens coalesce into the active workspace window.
When the split sidebar is collapsed on macOS or regular-width iPad, a leading
toolbar button keeps Return to Library one click away. iPhone and iPad expose
import, reading navigation, search, Reading Assistance, and Settings in the
toolbar (including regular-width iPad while reading) and preserve
hardware-keyboard shortcuts where the platform supports them. Settings provides
appearance defaults (including default highlight color and typography reset),
Provider profile creation/testing/deletion, CloudKit sync diagnostics, and an
**关于** tab with storage footprint maintenance, privacy disclosures, and
in-app Apache-2.0 / third-party attributions. A toolbar or keyboard search
request also reveals a hidden navigation column (or the compact navigation
sheet) before selecting Search. Controls and search results have explicit
accessibility labels, text is selectable, and animation honors Reduce Motion.
Reader theme, font size, line width, line spacing, default highlight color, and
PDF scale persist across launches.

The Open Original control is capability honest. macOS can hand its saved local
origin to Finder; iOS/iPadOS show the control only for explicit HTTP(S) origins.
An expired local document-provider URL is never displayed as usable. Managed
Snapshots remain readable and refresh requests exact native reauthorization.
