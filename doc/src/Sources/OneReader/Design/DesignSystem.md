# `Sources/OneReader/Design/`

Owns OneReader's decoupled, zero-business-dependency visual design system,
enforced automatically by `DesignSystemTokensAndBoundaryTests`.

## Tokens (`Sources/OneReader/Design/Tokens/`)

- `DesignNamespace.swift`: defines the `DS` root namespace plus backward-compatible
  `ReaderTheme`, `EditorialPalette`, and `ReaderChromeMetrics` facades.
- `DesignColorTokens.swift`: defines exact 8-bit `RGBAColorSpec` and
  `AdaptiveColorSpec` single-source colors deriving SwiftUI `Color`, native
  `NSColor`/`UIColor`, and WebKit CSS `#RRGGBB` / `rgba(...)` for:
  - `DS.Color.Chrome` (window, grouped, paper, raised, mutedFill, brand, warning);
  - `DS.Color.CanvasPalette` (`.system`, `.paper`, `.sepia`, `.dark` shared by
    `AdapterPresentationView`, `ControlledWebPresentationSupport`, `ReaderSurfaceView`,
    and `BilingualReadingView`);
  - `DS.Color.Highlight` (5 inline highlight tones across pickers, TextKit, PDFKit,
    and Web DOM `<mark>` rules);
  - `DS.Color.BookSpine` (deterministic FNV-1a editorial spine palette).
- `DesignLayoutTokens.swift`: defines the 4 pt `DS.Space` grid, continuous
  squircle `DS.Radius` shapes (`DS.Radius.shape(_:)`), `DS.Border` hairline/focus
  metrics, and `DS.Metrics` sidebar/prose/touch-target measurements.
- `DesignTypographyTokens.swift`: defines `DS.Typography.Chrome` and
  `DS.Typography.Prose` font/line-height calculations.

## Components (`Sources/OneReader/Design/Components/`)

- `ReaderCard.swift`: `ReaderCard`, `.readerCard(...)`, and `.readerFloatingBar()`.
- `ReaderNoticeBanner.swift`: unified banner for historical snapshot preview,
  background CloudKit sync, Agent disclosure prompts, and operational notices.
- `ReaderBadgesAndChips.swift`: `ReaderStatusBadge`, `ReaderPillBadge`, and
  `HighlightSwatchPicker`.
- `ReaderHeaders.swift`: `ReaderSectionHeading` and `ReaderPanelHeading`.
- `EditorialCover.swift`: `EditorialCover`, `LibraryContinuationLabel`,
  `LibraryContinuationLayout`, and `ReaderProgressSummary`.
- `ReaderAdaptiveControls.swift`: `ReaderActionLabel`, `ReaderAdaptiveActions`,
  `ReaderSurfaceCompactAction`, `ReaderSurfaceAdaptiveActions`,
  `ReaderSurfaceCompactBar`, and `ReaderSurfacePDFZoomControls`.
- `ReaderStatePlaceholder.swift`: `ReaderStatePlaceholder`,
  `SearchSnippetFormatter`, and `SearchSnippetText`.

## Invariants

- Files under `Design/` never reference `AppModel`, `@EnvironmentObject`,
  persistence, adapters, agent sessions, `GRDB`, `WebKit`, or `PDFKit`.
- Feature views under `UI/` must consume `DS.*` tokens and `Design/Components/`
  primitives rather than hardcoded RGB/Hex colors or raw
  `RoundedRectangle(cornerRadius:)`.
