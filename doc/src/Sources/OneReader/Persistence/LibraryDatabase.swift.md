# `Sources/OneReader/Persistence/LibraryDatabase.swift`

Owns the GRDB `DatabasePool`, WAL/foreign-key setup, transactional
source/snapshot/Space commits, schema metadata, and core row decoders, alongside
focused sibling persistence modules:

- `LibraryDatabaseMigrations.swift`: ordered schema migrations `v1`–`v17`,
  `migrationManifest(kind:)`, and `LegacyProgressMigration`.
- `ObservationSearchPersistence.swift`: `AdapterPlan` active-plan/OCR binding,
  raw `Observation` writes, atomic FTS5 search staging/publication, and search
  queries.
- `SourceRevisionCoordinator.swift`: `ManagedRemovalPlan`, revision migration
  batches, and the `SourceRevisionCoordinator` Agent-session refresh barrier.

It also computes shared-content-aware removal plans and commits Source removal
with Space detachment, annotation/history cleanup, graph/plan invalidation,
progress reset, active-Run cancellation, and durable Agent-generation
advancement in one transaction.

Migration v11 and capture claims live in CapturePersistence. commitImport
fences capture attempts and records job result IDs in the source transaction;
it does not allow a replay to insert a second Source.

The integrated migration order is capture v11, notes v12, then translation v13.
DB v13 delegates to `TranslationPersistence.registerTranslationMigration` for
versioned derived translation cache and Agent runtime schema 6. No old Run,
source content, annotation or progress is rewritten by that additive migration.

Adapter plans and Observations are encoded with stable JSON settings. Schema v7
introduced atomic index staging. Schema v9 separates raw evidence Observations
from `search_documents`, records one active AdapterPlan per Snapshot, keys index
runs by Snapshot plus plan ID, and publishes only after an active-plan
compare-and-swap. Startup drops interrupted staging so a partial or superseded
plan can never be mistaken for current searchable data.
OCR adds a second compare-and-swap boundary: plan activation and every index transition
must match the active OCR revision in the same transaction. Completed historical indexes
cannot be reactivated after partial or full recognition publishes a new layer. Startup
invalidates pre-fix stale active pointers without deleting old plans, revisions or evidence.
Agent plan finalization uses the same guard.
After a v8-to-v9 migration, active searchable plans without a completed
projection are queryable as deterministic rebuild work. App bootstrap schedules
all of them, so global search recovers without opening each Space.
Search joins active Source state so a removed Source cannot remain visible
through stale FTS rows. When FTS `unicode61` produces no match, a bounded
active-search-projection substring query supplies exact Chinese/unsegmented-script
results without scanning a managed repository tree. Every returned hit derives
a query-specific quote/range Locator and preserves format identity such as a PDF
page.

Schema v10 clears only derived search projections, staging, and completion runs
so bootstrap rebuilds earlier heading-only Markdown indexes. It leaves evidence,
source identities, annotations, progress JSON, and history untouched. Text hits
add each chunk's absolute UTF-16/line base, quote complete composed characters,
and deduplicate by source/snapshot/adapter/path/range before the 20-hit limit.
GRDB row cursors are consumed inside their read access; reusable Row objects do
not escape or accumulate as an array.

The independently registered v12 notes migration adds tag relationships, a
private Annotation search projection and a local Library route identity. It
does not copy Annotation facts or change source search. See
[notes persistence](NotesPersistence.swift.md).

It records Provider Keychain references but never API keys. A legacy progress
file is moved only after database migration succeeds and is explicitly marked
as not bound to new objects.

Schema v6 marks transcript rows as complete or partial-failure audit data and
model-call metrics as succeeded, failed, or cancelled. These immutable failure
records never become the mutable resumable session transcript. Migration tests
open a real v5 database with existing transcript/metric rows, verify default
backfill through v6, and prove unknown enum values fail closed.

`SourceRevisionCoordinator` is the Agent-session refresh barrier. Product
refresh stages the managed revision and resolves anchors first; the final
database transaction inserts the immutable Snapshot, advances the Source,
stores relocated/orphaned annotation states and position migrations, and
invalidates stale Agent runs. The coordinator first invalidates in-memory Agent
sessions for affected Spaces; that transaction also cancels persisted
active/waiting/interrupted runs, supersedes candidates, records events, and increments
durable generations.

When a Source position resolves against the staged Snapshot, the transaction
rebinds its Locator but clears the old normalized fraction, granularity, and
display label until the new presentation measures the revised content. An
unresolved position is cleared, while the old Snapshot and historical Locators
remain immutable. Normal progress saves accept only the Source's current
`latest_snapshot_id`, providing a final compare-and-set boundary against late
historical callbacks.

Schema v8 adds Source-keyed security-scoped bookmark storage. Import can insert
the bookmark in the same transaction as Source/Snapshot/Space identity; Source
removal deletes it even though the historical Source row remains marked
removed.

Schema v14 through v17 extend the additive migration sequence without rewriting
historical sources or snapshots: v14 adds local OCR revisions, jobs, draft
pages, and active-revision pointers (`OCRPersistence`); v15 adds native
CloudKit sync state, outbox, tombstones, record versions, deferred envelopes,
and blob-state tables (`SyncPersistence`); v16 (`v16-ocr-foreign-key-cascade`
in `OCRPersistence`) recreates `ocr_jobs`, `ocr_job_pages`, `ocr_revisions`, and
`ocr_active` with `ON DELETE CASCADE` foreign keys so Source and Snapshot
deletion never violates OCR foreign-key constraints; and v17
(`v17-index-hygiene-and-notes-fts`) drops three redundant indexes covered by
`UNIQUE` constraints, adds eleven missing foreign-key/query indexes, and upgrades
`annotation_note_search` to FTS5 `trigram` tokenization. Keyed lookups
(`fetchSource(id:)`, `fetchSnapshot(id:sourceID:)`, `fetchSpace(id:)`) avoid
full-table scans on hot paths.
