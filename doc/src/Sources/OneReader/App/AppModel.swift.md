# `Sources/OneReader/App/AppModel.swift`

`AppModel` is organized into focused domain files within `Sources/OneReader/App/`:
`AppModel.swift` (published state, bootstrap, Space/Source opening, sync
reconciliation), `AppModel+ImportAndRefresh.swift` (import, refresh, removal,
indexing), `AppModel+ReadingPositionAndAnnotations.swift` (positions,
navigation, annotations, zoom, bilingual entrypoints),
`AppModel+AgentAndProviders.swift` (reading plans, Agent pipeline, Provider
profiles), plus `+Capture`, `+DeskLifecycle`, `+IntentAgent`, `+ReaderFind`,
`+Sync`, and `+UnifiedSearch`.

`isBilingualReadingAvailable` is enabled (`true`), exposing the Reading
Assistance **双语** tab, `canTranslateCurrentPresentation` capability gating
(`.nativeCode` and `.quickLook` remain non-translatable with explicit empty
states), contextual selection bar `"译此段"`, `Aa` appearance panel action, and
macOS `"阅读"` menu shortcuts (`⇧⌘B` / `⇧⌘T`). Bootstrap and Provider saves
refresh `bilingualReading` settings without triggering automatic translation or
network calls.

The notes-center hooks initialize the shared NotesCenterModel, refresh Inspector
annotations after edits, and resolve strict local routes. Original-snapshot
preview retains the requested snapshot, suppresses progress/history writes and
does not start indexing or Agent work. Normal source opening exits preview.
See [notes-center boundaries](../Persistence/NotesPersistence.swift.md).
`openEvidenceCitation` explicitly selects that original-Snapshot path for both
current and historical Q&A cards. `AppModel+IntentAgent` keeps the citation's
identity when saving a note and classifies old evidence using a resolved,
bounded read against the latest Snapshot. A path match alone does not prove the
quote survived. Async classification requires unchanged Space, workspace
generation and latest Snapshot before persistence.
Classification reuses the installed AdapterPlan (or a non-installing probe
candidate if absent); it cannot change the adopted plan or its search projection.

Capture recovery can suspend bootstrap. Strict local notes URLs received during
that interval wait for the owning bootstrap to finish; they never start a second
bootstrap or enter the generic capture queue. External file/HTTPS events keep the
capture receipt path, while explicit direct-open actions remain available.

DEBUG physical recovery tests validate a UUID launch namespace and bootstrap an
isolated Library/UserDefaults suite beside, not inside, the production Library.
Generated PDF/EPUB/HTML/Markdown material uses the normal managed import and
adapter path. Relaunch preserves Source/Snapshot identity and the same database;
invalid UUIDs fail closed without opening production storage. The legacy
automatic test that changed an existing user's reading progress has been
replaced by this isolated managed fixture.

Owns main-actor application orchestration:

Capture queue and inbox actions are composed through AppModel+Capture and the
host-only CaptureCoordinator. Isolated test/acceptance roots never read the
production App Group. Capture completion refreshes Library/index state without
stealing the current reading selection.

- empty-first-launch Library/Space/Source selection;
- generic local, drag/drop, Open With/Open In, URL, and GitHub import coordination;
- selected deterministic AdapterPlan, content tree, Observation, and native
  presentation;
- per-Source/Snapshot/AdapterPlan atomic indexing jobs with generation-based late-result
  discard;
- Space/Source/Library search (including unified Library search across Spaces,
  Observations, and private Notes), Locator jumps, annotations, inline canvas
  highlights, source roles (`primary` vs `reference`), Space/Source rename and
  detachment/deletion, progress, and history;
- Provider profile editing/testing, intent-driven Reading Agent route
  orchestration, and persisted Space evidence Q&A history with QA-to-note
  conversion;
- native notices, large-import confirmation, Source-removal confirmation, and
persisted reader preferences.

Platform-only entry points remain narrow: macOS creates an `NSOpenPanel`, while
iOS/iPadOS publishes a typed `PlatformFileImportPurpose` consumed by the root
`fileImporter`. Both paths rejoin at `importLocalURLs`; reauthorization is
single-selection and imports can be multi-selection.

The pending purpose and `isPlatformFileImporterPresented` are separate state.
The system may clear presentation before sending a successful selection;
only completion or explicit cancellation consumes the purpose. An import
requested from the custom sheet waits for `importSheetDidDismiss` before
presenting the picker. DEBUG import-flow fixtures generate Files-visible inputs
under a UUID in Documents but leave the isolated Library empty, so UI tests must
select and import through the real system picker rather than auto-importing.

`OriginalSourceOpenPolicy` keeps the external-source action honest: macOS may
open a local or remote origin, while iOS/iPadOS expose only HTTP(S) origins.
Expired document-provider file URLs never reach `UIApplication`; local reading
continues against the immutable managed Snapshot.

The app creates no demo Source and performs no background example-network call.
Import always commits through `ManagedLibrary`; format-specific presentation
begins only after a committed Snapshot exists. Opening a Source while its
post-import index is already running attaches UI state to the existing job
instead of starting a competing task. A newer Snapshot cancels the old
generation and cannot accept its late result. A directory/repository without a
saved position opens its root README or common index/summary document before an
incidental readable file.
That ranking is gated by the plan's directory listing route, not merely a
Locator path or title. Other adapters use `ContentNode.order` with stable ties,
so PDF pages and EPUB spine items cannot be reordered by README/index names or
outline labels. Saved positions and explicit navigation continue to bypass the
default choice; no progress data is reset by this repair.

The model never writes Agent output directly. It delegates runs to the runtime,
loads committed graphs/plans/activity, and exposes only host-validated results.
Continuous presentation updates are retained as a pending rich Source position
and debounced for 350 ms. `AppModel` synchronously flushes that pending update
before Source/Space transitions; the root scene invokes the same flush when it
leaves the active lifecycle state. The Library exposes the latest resume label
and uses aggregate Source fractions without requiring a graph, while unit and
plan progress remain independent. Opening the same Locator preserves its
fraction/granularity metadata instead of replacing it with a bare document
position.

The exact live `currentPositionLocator` is not globally published on every PDF
capture. Bookmark, note and navigation actions still read it synchronously; geometry is never
discarded merely because its human-readable label is unchanged. A separate
`ReadingPositionDisplayState` publishes deduplicated label changes and the
current durable position to small position consumers. `progressBySpace` is a
synchronous cache, updated only through `setReadingProgress`. Successful
PDF position-only saves while reading do not broadcast to the whole workspace or
hidden Library shelf; the local projection reconciles the badge and DEBUG
persistence receipt. Returning to Library publishes its already-current cache.
Route/unit mutations, reloads and saves outside the reader still publish
globally. Quiet updates must match the active PDF's Source, Snapshot and Adapter;
all non-PDF captures/saves retain the original global refresh contract. Capture,
save/flush timing, source/version guards and Library progress
semantics are unchanged. A first/last-content
navigation availability change still broadcasts immediately so reader buttons
and menu shortcuts never wait for a database save. A failed save resets the
badge to durable progress; removing the last selected Source clears it.

The model tracks the key window's presentation target. A boundary capture is
addressed to that target and carries the outgoing Source/Snapshot identity;
only an exclusive matching claim can complete it. Position and selection
callbacks from another mounted window are ignored until that window becomes
key.

Each mounted presentation receives the current host-owned generation token.
Navigation to another child within the same Source and Source revision refresh
both replace that token and remount the surface; callbacks and pending debounce
writes must still match it before they can update progress.

Space transitions cancel search, position, content, and Agent work, then require
both the captured Space ID and workspace generation before any result can be
published. Opening a Space restores its most recent persisted position.

The product Agent pipeline routes every current Snapshot before scouting. A
low-confidence plan waits for confirmation; confirm/dismiss/resume continues at
the next persisted pipeline checkpoint, while standalone evidence answers and
completed route projection stop. The model captures the exact active Run ID for
explicit cancellation. Intent continuations carry the persisted goal and
`skipHighConfidenceRouting` through every remaining phase, including after
remote disclosure, interrupted scout/materialize, and an adapter decision.
They never reread a changed sidebar goal. The model also exposes
an auditable abandon action for interrupted
work, and lets Provider/Source invalidation remove unrecoverable recovery
prompts. Profile saves, persisted connection tests, and Space Provider overrides
reload the selected Space's Run/Activity cache after database invalidation, so
the Inspector cannot retain a stale resume action. Space
transitions rely on Run-ID-bound stream termination rather than an unscoped
delayed session cancel. Completed graph/route revisions are
loaded as pending while the reader remains on a frozen plan; adoption and valid
progress migration require an explicit user action. Source refresh stages and
probes new bytes under the existing Source identity, resolves annotation and
position anchors, and commits the new Snapshot plus migration states atomically.
Resolved position migrations retain the relocated Locator but clear fraction,
granularity, and display label until the revised presentation emits fresh
measurements; unresolved positions are removed rather than rebound to stale
bytes.

Refresh invalidates the mounted presentation before the revision transaction.
If failure occurs before commit, the previous Locator is reopened against the
still-current Snapshot. If commit succeeds but preparing the new presentation
fails, Library state is reloaded and the new Snapshot is retried; a repeated
failure becomes an explicit unavailable surface rather than indefinite loading.

Bootstrap also enumerates every active searchable AdapterPlan that lacks a
completed schema-v9 projection and schedules background indexing without
opening its Space.

Activity maps persisted redacted metadata into the Inspector, including Source,
Snapshot, Adapter, Locator digest, and outbound byte range for read tools.
