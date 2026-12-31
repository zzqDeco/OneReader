# Architecture

## Product boundary

OneReader exposes heterogeneous material as an explorable, locatable content
space. The reader operates on virtual reading units without forcing PDFs,
webpages, EPUBs, directories, or repositories into one physical format.

The [notes center](notes-center.md) is a Library projection over the existing
Annotation identity, with separate tag relationships and a private search
projection. It never becomes another note fact store or an implicit input to
the Reading Agent. Local source routes resolve exact snapshots without imports
or network side effects; static export is a user-authorized host write.

## Runtime layers

```text
User-selected Source
    ↓
Staging copy + digest/tree revision
    ↓
Immutable managed SourceSnapshot
    ↓
Capability probe + AdapterPlan
    ↓
Observation + SourceFragment
    ↓
ReadingGraph + frozen ReadingPlan
    ↓
Native reader + local annotations/progress/history
```

Deterministic adapters are the availability boundary. An optional Reading Agent
may propose adapter combinations and graph patches, but it does not own source
fetching, storage, database writes, or basic readability.

## Reading Agent runtime

Each Reading Space has one long-lived `ReadingAgentSession` actor. A session
starts bounded turn loops for adapter routing, scouting, graph materialization,
route projection, or evidence answers. Runs stream ordered factual events while
their complete transcript, projected model context, artifacts, structured
output, and lifecycle state remain durable in the Library database.

OneReader's native `NativeToolLoop` and `NativeProviderClients` own typed
generation, SSE streaming, and tool-loop mechanics directly over `URLSession`
and Apple `FoundationModels` with zero third-party agent SDK dependencies.
OneReader owns the generation/snapshot-manifest token, budgets, four-read
concurrency gate, hard context projection, Provider endpoint transport,
recovery, validation, and every database transaction. The
only model-visible tools list/inspect/read/search/resolve existing managed
content; there is no shell, source fetch, write, dispatch, MCP, Skill, or
sub-agent surface. See [Reading Agent runtime](reading-agent-runtime.md).

## Native composition

- SwiftUI owns application structure, adaptive navigation, Inspector,
  selection, loading state, focus, and accessibility.
- AppKit bridges macOS open panels, Finder Open With, Quick Look, menu commands,
  and window behavior. UIKit bridges iPhone/iPad document import, native text,
  Quick Look, and explicit external-app handoff.
- PDFKit owns PDF layout, zoom, selection, and page navigation.
- WebKit displays only sanitized, app-served EPUB/HTML content.
- Foundation `URLSession` owns remote source fetches outside the Agent runtime.
- GRDB `DatabasePool` owns migrations, WAL concurrency, FTS5 indexes, and
  serialized transactions.

Every platform uses one outer `NavigationSplitView`. Its leading column switches
between Library navigation and open-Space Outline/Sources/Route/Search; those
contexts are never stacked into simultaneous sidebars. The detail owns content
and optional Reading Assistance. macOS changes assistance to a drawer when its
detail width is constrained. iPhone presents reading navigation and assistance
as independent sheets so content remains primary. Platform shells do not fork
Library, adapter, Locator, progress, graph, or Agent contracts. See
[Apple platforms](apple-platforms.md).

## Managed Library

The app's sandboxed Application Support `OneReader/` directory contains:

- `Library.sqlite` for durable metadata and indexes;
- `Sources/` and `Snapshots/` for immutable managed content;
- `Derived/` for rebuildable extraction, sanitization, and thumbnails;
- `Artifacts/` for large Agent/tool results;
- `Legacy/` for migration backups;
- `.Staging/` for incomplete internal imports;
- `.RemovalRecovery/` for durable, host-owned iOS/iPadOS removal rollback
  manifests and staged managed containers.
- Capture/ for durable host-only inbox handoff payloads; acknowledged readable
  payloads are cleaned up without removing the database receipt.

The [capture coordinator](capture-inbox.md) is ahead of the existing import
pipeline. Its independent App Group staging holds receipts/payloads and a small
Space catalog, not SQLite, provider data or managed Library files. Schema v11
adds capture jobs and one organization state per Space. Import result IDs and
the Source/Snapshot/Space transaction commit atomically, fencing late cancelled
attempts and resuming interrupted jobs without duplicate identity.

Local import copies into staging, calculates and rechecks a SHA-256 or stable
directory-tree digest, then moves the complete staging directory to a
content-addressed final path. Source, snapshot, and Space membership rows commit
in one database transaction. Reimporting identical content creates no second
byte copy.

For a single Markdown or HTML file, the snapshot also copies referenced regular
files below the selected parent directory. The immutable snapshot digest covers
the primary file and referenced resources, while `revision` retains the primary
file digest used by its format adapter. References that escape the authorized
directory or traverse a symlink are rejected.

Import capacity is checked through an injectable policy: production requires
confirmation above 4 GiB and preserves at least 2 GiB free after commit, while
tests use byte-scale limits. A deduplicated import is charged zero additional
managed bytes. Directory digests include package descendants and fail if any
entry cannot be enumerated, so an unreadable subtree cannot alias a complete
tree.

Removing a Source first stages only exclusively owned content-addressed
containers in a reversible location, then marks the Source removed and detaches
Space membership in one database transaction. macOS uses the user Trash;
iOS/iPadOS use one persistent recovery record per container because those
platforms have no public Trash API, and finalize it after a successful commit.
On startup an active Source causes any interrupted move to be restored, while a
Source already marked removed causes the leftover recovery record to be
finalized. A corrupt or unresolvable record fails Library initialization closed
instead of silently exposing a Source whose managed bytes are missing. That
same commit removes Source-bound annotations and
history, clears the Source position, invalidates graphs/frozen plans and their
unit/plan progress, and cancels active Agent runs while advancing each affected
session generation. If metadata commit and immediate restoration both fail,
the original database error is replaced with a recovery-pending error and the
durable record is retried on next initialization. Shared bytes remain until the
final active Source reference is removed; the user-selected original is never
touched.

The database schema records sources, snapshots, Space membership, adapter
plans, raw observations, plan-bound search projections, graphs/plans,
annotations, progress/history, Provider
profiles, Agent runs/events/artifacts, and migration facts. Provider secrets
are represented only by Keychain references.

Schema v8 stores platform bookmark data separately from Source identity for
local file/directory refresh across Sandbox launches. macOS creates a read-only
security-scoped bookmark; iOS/iPadOS create a minimal bookmark and treat access
as best-effort. The bookmark is never exposed to an adapter or Agent and is
deleted when the Source is removed. If bookmark creation or resolution fails,
the managed Snapshot remains readable and refresh asks for explicit native
reauthorization.

Schema v9 separates evidence Observations from the user-visible search
projection. One active AdapterPlan is selected per Snapshot. Index staging and
publication are keyed by both Snapshot and plan ID, and final publication uses
an active-plan compare-and-swap. A late index from a superseded plan cannot
replace current search results, while ordinary Agent/tool reads remain durable
evidence without becoming global FTS content. The v8 migration intentionally
discards the unbound legacy FTS projection; application bootstrap then finds
all active searchable plans without completed v9 projections and rebuilds them
in the background, including Spaces the user has not opened.

Schema v10 invalidates derived indexes again to replace heading-only Markdown
projections with complete bounded text chunks. A process-wide one-Source FIFO,
node/fragment/byte limits, capacity checks, and sentinel overflow detection bound
rebuild work. Failed or truncated work stays incomplete, with no mutation of
source evidence, annotations, positions, or history. See [source adapters](source-adapters.md)
for the current limits and explicit range/overlap contracts.

`progress-v1.json` is not decoded into new identities. After the first database
migration succeeds, it is atomically moved to `Legacy/` and recorded in
`migration_manifest` with `boundToNewObjects=false`. All current annotations,
progress, history, graphs, and plans live only in `Library.sqlite`; there is no
parallel live JSON progress store.

## Revision and evidence rules

- GitHub snapshots bind to an exact commit SHA when the API is available.
- Managed files bind to a content digest; directories bind to a sorted tree
  digest.
- Locators include source, snapshot, adapter, schema, structural/quote anchors,
  and fingerprints.
- A refreshed source creates a new snapshot. Old locators remain historical and
  can become relocated or orphaned; they are never rewritten as current.
- Every generated ReadingUnit retains at least one real SourceFragment.

## Trust boundaries

- Source content is untrusted data and never becomes a system instruction.
- Deterministic reading requires no token, account, or API key.
- Local bytes do not leave the device unless the user authorizes a remote
  Provider destination for that Reading Space. Consent binds the canonical endpoint, so
  changing a profile destination invalidates the old acknowledgment.
- Network source fetchers and model Providers are separate clients and
  allowlists. Each remote Provider client receives a dedicated, leased
  ephemeral `URLSession` configured exclusively with `ProviderEndpointURLProtocol`
  (`ProviderEndpointTransportLease.makeScopedSession(timeout:)`) with no ObjC
  runtime swizzling; `URLSessionConfiguration.default` is never modified. The
  guard rejects out-of-scope requests after profile switches or lease expiry
  and refuses all redirects before response or streaming data reaches the client.
- Staging cleanup can remove only internal rebuildable data, never a selected
  original or committed Source.
- Database initialization and legacy migration run off the main actor. A failed
  database initialization surfaces a blocking Library notice and installs no
  persistence authority; the app never overwrites unread state with an empty
  replacement.
- There is no bundled fallback book. Network failure must remain visible and
  must not fabricate a revision or content.

## Deterministic adapters and remote ingestion

The standard registry provides PDF, EPUB, Markdown, text, code, HTML, web
snapshot, directory, and Quick Look adapters. Each independently declares and
implements Probe, Revision, List, Read, Search, Render, and Resolve capabilities;
Quick Look intentionally declares only probe, render, and source-level resolve.

Remote ingestion routes public GitHub URLs to an exact-SHA archive fetch and
other public-address HTTPS URLs by response media type. HTML becomes a managed web snapshot
with bounded same-origin resources; direct PDF, EPUB, Markdown, text, and
unknown documents become managed immutable files. Redirect, archive, HTML, and
resource boundaries are enforced before an adapter sees the snapshot. See
[Source adapters](source-adapters.md).

## Native reader workspace

The first launch is an empty Library. Drag/drop, Open, Open With, and URL paste
all enter one import coordinator; format selection is never a product-level
choice. A Source can enter a new Space or join the active Space. Deterministic
indexing is deduplicated per Source/Snapshot/AdapterPlan generation, so opening a newly
imported Source cannot race a second index job and leave Processing stuck.

Native PDFKit, selectable Markdown/text/code, controlled WebKit, native OCR
image, and Quick Look presentations share one cross-platform routing layer in
`UI/Surfaces/AdapterPresentationView.swift` backed by unified surface bridges
under `UI/Surfaces/` (`WebPresentationSurface`, `PDFPresentationSurface`,
`TextPresentationSurface`, `ImagePresentationSurface`, and
`QuickLookPresentationSurface`). Visual styling is decoupled under
`Sources/OneReader/Design/Tokens/` (`DS` single-source color, layout, and
typography tokens driving SwiftUI, AppKit/UIKit, and WebKit CSS) and
`Sources/OneReader/Design/Components/` (zero-`AppModel` primitives), while
feature views are partitioned across `UI/Workspace/`, `UI/Library/`,
`UI/Reader/`, `UI/Inspector/`, `UI/Notes/`, `UI/Settings/`, and `UI/Surfaces/`. Search results, annotations,
history, source positions, ReadingUnits, and frozen plan steps retain their
snapshot-bound Locators. Presentation-specific callbacks normalize into one
host-owned position update containing Locator, granularity, optional fraction,
and display label. AppModel (`AppModel.swift` plus `+ImportAndRefresh`,
`+ReadingPositionAndAnnotations`, `+AgentAndProviders`, `+Capture`,
`+DeskLifecycle`, `+IntentAgent`, `+ReaderFind`, `+Sync`, and `+UnifiedSearch`)
debounces scroll writes, flushes pending state at Source/Space and
scene-lifecycle boundaries, and restores the most recent Source without
involving the Reading Agent. Persistence separates SQLite metadata/migrations
(`LibraryDatabase.swift`, `LibraryDatabaseMigrations.swift`,
`ObservationSearchPersistence.swift`, `SourceRevisionCoordinator.swift`) from
content-addressed immutable blob staging and orphan GC (`ContentBlobStore`
actor under `ContentBlobStore.swift` coordinated by `ManagedLibrary`). Quick
Look remains explicitly document-granular. Reader preferences persist
independently in `UserDefaults`; all Library facts remain in GRDB. See
[Reader workspace](reader-workspace.md).

The v0.3 target adds native iPhone/iPad shells, checked generated project
metadata, and shared icon assets without changing the v0.2 reading contracts.
Schema v15 adds opt-in native CloudKit (`CKSyncEngine`) cross-device sync over
the local GRDB Library and SHA-256 content-addressed snapshots while keeping
Provider secrets, local file access bookmarks, capture staging, Agent runs, and
rebuildable FTS indexes strictly device-local; see [CloudKit sync](cloud-sync.md).
Schema v16 (`v16-ocr-foreign-key-cascade`) rebuilds the `ocr_*` tables with
`ON DELETE CASCADE` so hard source/snapshot deletions remain referentially clean.
Schema v17 (`v17-index-hygiene-and-notes-fts`) drops three redundant indexes
covered by `UNIQUE` constraints, adds eleven missing foreign-key and hot-query
indexes, and upgrades `annotation_note_search` to FTS5 `trigram` tokenization.
Collaboration, third-party plugins, model-controlled file writes, mobile store
distribution, and notarization remain outside this milestone.
