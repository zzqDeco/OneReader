# `Sources/OneReader/Persistence/ContentBlobStore.swift`

Owns immutable content-addressed filesystem blob storage under
`ApplicationSupportLayout.sourcesURL`, transient staging under `.Staging/`,
rebuildable EPUB derived cleanup under `Derived/epub/`, `RemovalRecoveryJournal`
crash recovery, `LocalSourceInspector` SHA-256 and directory-tree digesting, and
aged orphan container garbage collection.

- `ContentBlobStore` actor serializes staging, single-pass stream copy+SHA-256
  verification (`LocalSourceInspector.copyAndDigestFile` with `O_CREAT | O_EXCL`),
  content deduplication, corrupt-payload self-healing replacement, and orphan
  container pruning (`pruneOrphanContainers(protectedDigests:now:minimumContainerAge:)`).
- Startup helpers (`recoverAndCleanStartup`) restore or finalize pending
  `.RemovalRecovery/` records before clearing abandoned staging and orphaned
  derived extraction directories.
- `ManagedLibrary` coordinates SQLite metadata transactions (`LibraryDatabase`)
  with `ContentBlobStore` so filesystem mutations remain atomic and never touch
  user-selected original files.
