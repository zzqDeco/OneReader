# `Sources/OneReader/Adapters/AdapterCoordinator.swift`

Reconstructs managed contexts via keyed SQLite lookups, validates selected adapters, and orchestrates
active-plan-bound atomic search projection. Text and PDF index hooks bypass per-node
re-reads (opening each `PDFDocument` once across standalone and directory-child PDFs);
directory children receive their path-scoped context. EPUB child
nodes retain spine identity.
OCR-aware preparation retries up to three times if a recognition layer changes between
probe and transactional plan activation. Search rejects a stale OCR-bound plan, while
explicit historical reads/resolution remain available for evidence and annotations.

`SearchIndexGate` is process-wide, cancellable, FIFO, and allows one active
Source index, not one per actor instance. Queued work has no staging generation.
Cancellation racing with slot acquisition releases the acquired slot.
`SearchIndexWriter` serializes staging and rejects truncated observations,
fragment/byte overflow, and insufficient capacity. A sentinel node detects
truncated directory/page/spine listings. Limits and retry policy are documented
in `doc/source-adapters.md`; failure cleanup and final publication remain
generation/active-plan guarded database transactions.

Quick Look is explicitly skipped because it offers no structured text. Other
adapter errors cannot silently skip readable content and publish a partial index.
