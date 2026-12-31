# Visual Design System Decoupling & UI Hierarchy Plan

**Status:** Delivered

## Objective

Decouple OneReader's visual design system into a strict four-layer unidirectional
architecture (`Domain` value enums → `Design/Tokens/` three-target tokens →
`Design/Components/` zero-business-dependency primitives → `UI/<Feature>/`
feature views & `UI/Surfaces/` native bridges) with automated static boundary
enforcement.

## Delivered Scope

1. **Three-Target Design Tokens (`Sources/OneReader/Design/Tokens/`)**:
   - `DesignNamespace.swift`: `DS` namespace plus backward-compatible
     `ReaderTheme`, `EditorialPalette`, and `ReaderChromeMetrics` facades.
   - `DesignColorTokens.swift`: exact 8-bit `RGBAColorSpec` / `AdaptiveColorSpec`
     single source of truth deriving SwiftUI `Color`, native `NSColor`/`UIColor`,
     and WebKit CSS `#RRGGBB` / `rgba(...)` for chrome semantics (`DS.Color.Chrome`),
     all four reading canvas palettes (`DS.Color.CanvasPalette`), five inline
     highlight colors (`DS.Color.Highlight`), and deterministic book spine hues
     (`DS.Color.BookSpine`).
   - `DesignLayoutTokens.swift`: 4 pt `DS.Space` grid, continuous squircle
     `DS.Radius` shapes, `DS.Border` hairline/focus/spine tokens, and
     `DS.Metrics` sidebar/prose/touch-target metrics.
   - `DesignTypographyTokens.swift`: `DS.Typography.Chrome` scale and
     `DS.Typography.Prose` cross-engine font & web line-height calculators.
2. **Zero-Business-Dependency Component Library (`Sources/OneReader/Design/Components/`)**:
   - `ReaderCard.swift` (`ReaderCard`, `.readerCard(...)`, `.readerFloatingBar()`),
     `ReaderNoticeBanner.swift`, `ReaderBadgesAndChips.swift` (`ReaderStatusBadge`,
     `ReaderPillBadge`, `HighlightSwatchPicker`), `ReaderHeaders.swift`,
     `EditorialCover.swift`, `ReaderAdaptiveControls.swift`, and
     `ReaderStatePlaceholder.swift` (`ReaderStatePlaceholder`,
     `SearchSnippetFormatter`, `SearchSnippetText`).
   - Moved `SearchSnippetMarkers` to `Sources/OneReader/Domain/ReaderWorkspaceModels.swift`
     so `Design/` never depends on `Adapters/`.
3. **Seven Feature UI Subdirectories & Monolith Decomposition (`Sources/OneReader/UI/`)**:
   - Organized all views under `Workspace/`, `Library/`, `Reader/`,
     `Inspector/`, `Notes/`, `Settings/`, and `Surfaces/`, decomposing
     `WorkspaceView`, `LibraryHomeView`, `ReaderSurfaceView`,
     `ReaderInspectorView`, `NotesCenterView`, and `ReaderSettingsView` into
     focused files consuming `DS.*` tokens and `Design/Components/` primitives.
4. **Automated Token Parity & Static Architecture Boundary Gate**:
   - `Tests/OneReaderTests/DesignSystemTokensAndBoundaryTests.swift` enforces
     SwiftUI / AppKit-UIKit / Web CSS token parity, zero loose `.swift` files at
     the roots of `Design/` or `UI/`, zero upward business coupling in `Design/`,
     and zero hardcoded RGB/Hex literals or raw `RoundedRectangle(cornerRadius:)`
     in `UI/`.

## Verification

- `scripts/validate-native.sh` (SwiftPM pin lock, doc index, Apple platform
  metadata, XcodeGen project parity, release & entitlement gates, `git diff --check`,
  all `swift test` suites including `DesignSystemTokensAndBoundaryTests`,
  macOS `.app` packaging/codesign/entitlements, and universal iOS Simulator build).
