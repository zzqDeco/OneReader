# `Sources/OneReader/Persistence/ManagedLibrary.swift`

Coordinates SQLite metadata transactions (`LibraryDatabase`), free-space policy,
platform security-scoped bookmarks, and immutable content storage delegated to
the `ContentBlobStore` actor (see [Content blob store](ContentBlobStore.swift.md)).

Capture imports reuse the same inspector, sidecar rules, digest storage and
transaction. An optional attempt token records the Source/Snapshot/Space IDs
atomically with the capture job and reuses them after interruption. Captured
temporary file URLs are not persisted as refreshable original-source URLs.
The post-copy capacity rollback clears capture result IDs and current FTS rows
with the source transaction.

Owns local file/directory inspection, streaming SHA-256 and tree digests,
single-pass stream copy+SHA-256 staging verification for regular files,
content-addressed storage, digest deduplication, free-space enforcement,
safe aged sync-tombstone and orphan container maintenance GC
(`performStorageMaintenance`), and the source/snapshot/Space commit boundary.

Single Markdown/HTML files discover referenced local resources before staging.
Only regular, non-symlink files below the selected parent are copied. Their
paths and digests participate in the snapshot digest; the primary file digest
remains the adapter revision. Local and remote fetchers share the same private
commit path, so origin type never bypasses atomic import or capacity policy.

Refresh uses a separate staging path that retains the existing Source identity.
It verifies the complete replacement container, reports an unchanged digest
without creating a Snapshot, and exposes only an immutable candidate for the
adapter/anchor validation phase. Failed candidates are discarded; the database
becomes current only in the later refresh transaction.

Local import creates a read-only security-scoped bookmark on macOS or a minimal
Foundation bookmark on iOS/iPadOS while the user-picked URL is authorized.
Refresh resolves the platform bookmark and balances every successful access
with `stopAccessingSecurityScopedResource`.
Bookmark creation failure does not discard a valid managed import; it returns an
Activity warning that refresh may need reauthorization. Missing legacy
authorization or stale-bookmark renewal failure is surfaced to the AppModel for
native re-selection of the exact original path.

The actor serializes imports and managed-source removal. It rejects symlinks
during directory ingestion, includes package descendants in tree identity, and
uses an injectable capacity policy so large-import confirmation, reserve-space,
and dedup charging remain deterministic under test.

Removal sends only exclusively owned content-addressed containers to macOS
Trash or an iOS persistent rollback journal, keeps shared bytes, and never
deletes the selected original. Each iOS record stores root-relative original
and staged paths before the same-volume move. iOS discards staged bytes only
after the metadata commit succeeds. A failed metadata commit restores already
moved containers; if that immediate restore fails, the record remains under
`.RemovalRecovery/` and the next actor initialization restores it for an active
Source. A record whose Source is already removed is finalized. Invalid UUIDs,
root-relative paths, record-directory symlinks, or manifests fail initialization
closed. The metadata transaction
also clears Source-bound reader state and invalidates affected Agent sessions;
the returned durable generations synchronize the in-memory runtime before its
revision barrier is released.

If a database record points to missing or corrupted managed bytes, a reimport
stages and verifies a fresh copy. The complete content container, including
referenced resources, is replaced as one same-volume unit, preserving the
immutable path used by existing snapshots.

Removal also reclaims rebuildable EPUB extraction directories keyed first by
the Source's Snapshot ID and, for directory children, by a relative-path digest.
Startup reconciles the EPUB derived namespace against
active database Snapshots, reclaiming any late extraction that raced with
Source removal. Durable original and managed-source removal semantics stay
separate from this cache cleanup.
