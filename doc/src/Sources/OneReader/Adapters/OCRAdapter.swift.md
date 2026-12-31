# OCR and original-image boundaries

- `Domain/OCRModels.swift`: immutable revision/page/span contracts, finite original-space
  geometry, source-bound Locators and bounded recognition settings. Every page carries
  its own host-stamped engine/settings/job/time provenance; legacy pages decode unknown.
- `Adapters/LocalOCREngine.swift`: serial local Vision recognition using Apple Vision's
  optimal Neural Engine/GPU/CPU devices, pre-raster native PDF text detection,
  EXIF-normalized image decoding, original PDF crop/rotation transforms, cancellable
  per-page timeout tasks, and file-stamp-guarded revision verification.
- `Adapters/OCRAdapter.swift`: revision-explicit evidence reads, source-aligned search,
  native/OCR page deduplication (reusing one `PDFDocument` across native pages during
  indexing) and original presentation routing.
- `Adapters/ImageAdapter.swift`: immediate native image presentation without inventing text.
- `Persistence/OCRPersistence.swift`: migration v14, page staging, immutable publication,
  generation/snapshot validation, active-index invalidation and old evidence retention.
  Partial reruns carry unchanged pages with unchanged provenance. Explicit resume validates
  the prior stored job before moving draft pages without re-stamping them.
- `Persistence/LibraryDatabase.swift`: transactional active-OCR comparison guards plan
  activation and index begin/stage/publish; startup removes stale active pointers only.
- `UI/Surfaces/NativePDFSelectionAnchor.swift`: native PDFKit selections always use a native PDF
  locator, preserving source/path identity while removing OCR and viewport/text offsets.
- `UI/Reader/OCRReaderControls.swift`: local recognition scope, progress, retry, version selection
  and selectable recognized text. No provider calls are made here.
- `UI/Reader/OCRPDFOverlay.swift`: bounded-to-visible-page OCR regions owned by PDFKit; only explicit
  selection mode hit-tests. Coordinates are converted by PDFKit, never persisted from screen.
- `UI/Surfaces/ImagePresentationSurface.swift`: native image magnification and original-image position
  persistence; decode is cached by managed URL, not repeated on position changes.
  Capture discards derived offsets and adds a canonical original-image reading
  point (`imageAnchorX`/`imageAnchorY`) from the measured viewport, which
  `ImageViewportAnchor.restoredScrollOrigin` uses for cross-platform top-edge
  parity while retaining `imageX`/`imageY` fallback for legacy locators.

See [OCR behavior](../../../../local-ocr.md) and
[implementation/acceptance](../../../../../plan/local-ocr.plan.md).
