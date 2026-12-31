# OneReader Apple-Platform Design System

> This file is the visual source of truth for the native application. Page
> overrides live under `pages/` and document only intentional deviations.

**Project:** OneReader

**Platforms:** macOS, iOS, and iPadOS 26.1+

**Framework:** SwiftUI with narrow AppKit/UIKit/PDFKit bridges

**Updated:** 2026-12-31

## Implementation architecture

OneReader enforces a strict four-layer unidirectional UI architecture verified
automatically by `DesignSystemTokensAndBoundaryTests`:

1. `Sources/OneReader/Domain/`: pure value preference enums (`ReaderThemePreference`,
   `HighlightColor`, `ReaderFontFamily`) and `SearchSnippetMarkers`.
2. `Sources/OneReader/Design/Tokens/` (`DS` namespace + backward-compatible
   `ReaderTheme` / `ReaderChromeMetrics` facades): single-source 8-bit sRGB
   `RGBAColorSpec` / `AdaptiveColorSpec` tokens (`DS.Color.Chrome`,
   `DS.Color.CanvasPalette`, `DS.Color.Highlight`, `DS.Color.BookSpine`) that
   deterministically derive SwiftUI `Color`, native `NSColor`/`UIColor`, and
   WebKit CSS `#RRGGBB` / `rgba(...)`, alongside `DS.Space`, continuous squircle
   `DS.Radius`, `DS.Border`, `DS.Metrics`, and `DS.Typography`.
3. `Sources/OneReader/Design/Components/`: pure value-driven SwiftUI primitives
   with zero `AppModel`, persistence, agent, or rendering-framework coupling
   (`ReaderCard`, `.readerCard(...)`, `.readerFloatingBar()`, `ReaderNoticeBanner`,
   `ReaderStatusBadge`, `ReaderPillBadge`, `HighlightSwatchPicker`,
   `ReaderSectionHeading`, `ReaderPanelHeading`, `EditorialCover`,
   `LibraryContinuationLabel`, `ReaderAdaptiveActions`, `ReaderSurfaceCompactBar`,
   `ReaderSurfacePDFZoomControls`, `ReaderStatePlaceholder`, `SearchSnippetText`).
4. `Sources/OneReader/UI/`: seven feature directories (`Workspace/`, `Library/`,
   `Reader/`, `Inspector/`, `Notes/`, `Settings/`, `Surfaces/`) that bind state
   and compose `Design/Components/` with zero hardcoded RGB/Hex colors or raw
   `RoundedRectangle(cornerRadius:)` calls.

## Product character

OneReader should feel like a calm research desk: information-dense enough for
serious reading, but quieter than an IDE. The interface follows each platform's
navigation, toolbar, menu, focus, selection, and accessibility conventions.
Reading content is always more prominent than Agent Activity or chat.

## Color and materials

Use semantic platform colors before fixed RGB values so light mode, dark mode,
increased contrast, and native materials remain correct.

| Role | Design token (`DS` / facade) | Use |
| --- | --- | --- |
| App/background | `DS.Color.Chrome.window` (`ReaderTheme.window`) | Primary chrome surfaces |
| Grouped backdrop | `DS.Color.Chrome.grouped` (`ReaderTheme.grouped`) | Library & Notes canvas |
| Raised card | `DS.Color.Chrome.raised` (`ReaderTheme.raised`) | Actionable cards & headers |
| Reading canvas | `DS.Color.CanvasPalette` (`.system`, `.paper`, `.sepia`, `.dark`) | Shared across SwiftUI, TextKit, WebKit & Bilingual |
| Inline highlights | `DS.Color.Highlight` (5 colors) | Shared across swatch pickers, TextKit, PDFKit & WebKit |
| Primary text | `.primary` | Titles and body |
| Secondary text | `.secondary` | Metadata and hints |
| Selection/focus | `DS.Color.Chrome.brand` (`ReaderTheme.accent`) | Current source, unit, search hits, and controls |
| Completion | `DS.Color.Chrome.completed` (`.green`) | Completed units only |
| Warning/action | `DS.Color.Chrome.warning` (`ReaderTheme.highlight`) | Stale evidence and exceptional actions |
| Separator | `DS.Border.hairline` (`0.5 pt`) with semantic separator | Structural boundaries |

The app accent is a restrained teal. Orange is semantic, not decorative. Never
place body text directly on a saturated accent.

## Typography

- Use the system font so Dynamic Type, Chinese glyph fallback, and platform
  metrics work without bundled fonts.
- Reader body defaults to 17 pt with comfortable line spacing; iPhone and iPad
  text views opt into Dynamic Type.
- Interface text uses the active platform's standard metrics.
- Titles are system semibold; avoid oversized marketing typography.
- Monospaced text is reserved for revision IDs, locators, code, and source paths.

## Spacing and shape

Use a 4 pt base grid: 4, 8, 12, 16, 24, and 32 pt. Reading text uses a maximum
line width rather than filling a wide window. Corner radii are 6 pt for compact
controls and 10–12 pt for reading/evidence cards.

Do not add decorative shadows to ordinary panels. Platform sheets, popovers,
menus, split views, and materials provide their own elevation.

## Application chrome

- Library controls belong to its section header, not a separate row of floating
  buttons. Continue Reading is the first book-related section; receiving/import
  status is explicit but quiet.
- Shelf covers use a semantic raised surface, a narrow stable-color spine, system
  title and SF Symbol. They are generated placeholders, not claimed real artwork.
  Do not repeat the same title beneath the cover or add drop shadows.
- Continue Reading measures useful copy width instead of fitting text into the
  space left by a fixed cover. Narrow/accessibility layouts place full wrapping
  title, resume and determinate progress below a small cover/action header. Shelf
  covers have a minimum ratio, not a fixed height that clips enlarged titles.
- Grouped background separates regions; raised surfaces contain an actionable
  card. Use a single hairline boundary rather than nested material cards.
- Navigation and assistance tabs use readable text. At accessibility Dynamic
  Type sizes they become native menu pickers instead of clipped segments.
- Notes retain a persistent native macOS export control. Common Space/type
  filters stay visible; optional Source/tags/time/order controls are disclosed,
  with an explicit count when hidden filters remain active.
- Destructive actions are independent controls and still require the existing
  confirmation. Never combine a row's open/edit/more actions for accessibility.
- iPhone action labels contain a minimum 44 pt hit area. Mac uses compact 28 pt
  action labels. Adaptive action groups stack before clipping and always stack
  at accessibility Dynamic Type sizes.
- Import does not summon the iPhone keyboard before the user chooses URL entry.
  Drag-and-drop advice is passive text, not a disabled pretend button.
- OCR keeps local-processing/privacy and accuracy limitations visible; advanced
  replacement policy, failure details and page provenance are explicit disclosures.
  The full evidence and version records are retained.

## Native interaction rules

- Use `NavigationSplitView`, `NavigationStack`, `List`, `ToolbarItem`,
  `Commands`, `sheet`, and `fileImporter` for standard behavior.
- Use SF Symbols only; labels pair an icon with text when meaning is not obvious.
- Selection remains visible with keyboard navigation.
- Every icon-only action has an accessibility label and help where supported.
- Avoid animation unless it explains continuity; respect Reduce Motion.
- Loading, empty, error, stale-revision, and completed states are explicit.
- Notes debounce is loading, not an empty search. Only the current query/revision
  may settle the display; loading/failure cannot masquerade as no saved notes.
- Ordinary annotation status is localized and distinguishes historical revision
  from anchor state. Raw IDs/Locator/status belong in explicit details, not the
  primary reading hierarchy; stored states and export metadata stay unchanged.
- Never use hover-only disclosure or touch gestures as the sole interaction.

## Adaptive layouts

| Context | Reference size | Behavior |
| --- | --- | --- |
| iPhone portrait | compact width | collapsed Library, full-width reader, navigation and Inspector sheets |
| iPad split/full screen | regular width | Library split plus reading navigation/content/Inspector |
| Mac compact | 900 × 650 | Library/sidebar + reader; Inspector drawer or hidden |
| Mac reading | 1440 × 900 | Library/sidebar + reader + trailing Inspector |

At constrained widths, preserve the reader before auxiliary inspection UI.
Never encode device names as layout rules; use horizontal size class and
measured content width.

Adaptive reader controls retain one content tree across width changes. Titles
and saved-position text wrap without dictating action-group width; narrow Mac
footers gain rows. The compact iPhone action grid gains rows before text or hit
targets clip. PDF adjustment/percentage and fit-width controls can separate into
rows without changing zoom requests or native gestures.

## App icon

- Use the full-square 1024 px master under `Design/AppIcon/`; the OS owns masks.
- Layered teal pages represent heterogeneous sources; the warm central path is
  both a reading route and a subtle numeral one.
- Keep the midnight field, book silhouette, and central path readable at 16 px.
- No text, border, device mockup, baked gloss, or separate mobile identity.
- Regenerate every AppIcon slot and the macOS `.icns` with
  `scripts/generate-app-icons.sh`; do not hand-edit derived images.

## Accessibility checklist

- Semantic labels and help on icon-only buttons.
- Full keyboard operation where a keyboard is present.
- System colors remain legible in light/dark and increased-contrast modes.
- Status is conveyed by text or symbol as well as color.
- Reader content remains selectable and scrollable.
- No fixed font family that breaks Chinese fallback.
- No geometry with negative sizes during split-view compression.

## Delivery checklist

- [ ] Light and dark appearance checked in native builds.
- [ ] iPhone compact, iPad regular/split, and Mac compact/reading layouts checked.
- [ ] PDF, Markdown/text/code, HTML/EPUB, and Quick Look surfaces checked.
- [ ] Icon checked at 16, 32, 60, 76, 128, 256, 512, and 1024 px.
- [ ] Progress survives relaunch.
- [ ] Stale revision is visible and cannot be silently treated as current.
- [ ] Keyboard, menu, pointer, and touch controls work where applicable.
- [ ] No AppKit/UIKit constraint or negative-geometry warnings during use.
