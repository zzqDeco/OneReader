# `Sources/OneReader/UI/Surfaces/`

Unifies the macOS AppKit and iOS/iPadOS UIKit native presentation bridges behind
shared cross-platform coordinators and helpers while keeping platform views
narrow:

- `WebPresentationSurface.swift`: single `ControlledWebPresentation` struct with
  thin `NSViewRepresentable` / `UIViewRepresentable` conformances backed by one
  shared `WebPresentationCoordinator`, `ControlledWebPresentationSupport`
  (theme/font/responsive CSS, safely escaped `javaScriptLiteral` handling
  `U+2028`/`U+2029`/`<`/`>`, anchor/selection/position bridges),
  `ControlledWebNavigationPolicy`, `ReadOnlyContentResourceLoader`, and
  `ReadOnlyContentSchemeHandler`.
- `PDFPresentationSurface.swift`: single `ManagedPDFPresentation` struct and
  shared `PDFPresentationCoordinator` for PDFKit rendering, `PDFZoomController`,
  `OCRPDFOverlayProvider`, inline highlights, and viewport position observation.
- `TextPresentationSurface.swift`: shared `TextPresentationSupport` (quote
  context disambiguation, Markdown source-map target resolution, source-range
  selection builder) plus platform `NativeSelectableTextPresentation` bridges
  (`NSTextView` on macOS, `UITextView` + `ReaderTextLayoutMetrics` on iOS).
- `ImagePresentationSurface.swift`: native `OCRImagePresentation`,
  `ImageAnchorApplication`, and `ImageViewportAnchor` including
  `restoredScrollOrigin` for cross-platform top-reading-edge parity via
  `imageAnchorX`/`imageAnchorY` with legacy `imageX`/`imageY` fallback.
- `QuickLookPresentationSurface.swift`: macOS `QLPreviewView` and iOS
  `QLPreviewController` bridges for document-level Quick Look fallback.
