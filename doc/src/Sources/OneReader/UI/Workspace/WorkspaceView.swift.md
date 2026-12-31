# `Sources/OneReader/UI/Workspace/WorkspaceView.swift`

Owns the Library-first Apple-platform composition, generic import surfaces,
toolbar actions, removal/large-import confirmations, and drag/drop.
Space/source rename and Space-deletion alerts are hosted here rather than on
the conditional Library sidebar. Their drafts live at workspace scope. A
presented compact navigation sheet owns the active alert presenter while the
root presenter is inactive, avoiding presentation from an obscured controller.
Lifecycle, common presentation, interaction, and platform presentation use bounded
computed-view expressions for Xcode 26.6 type checking; modifier order and all
state ownership remain on the same workspace.

One outer `NavigationSplitView` owns the leading context. Its sidebar shows
Library navigation while browsing, then replaces that content with reading
navigation when a Space opens. The detail therefore contains the reader and at
most one optional 338-point Reading Assistance panel, never four simultaneous
columns. The panel becomes a trailing overlay drawer below 760 points.
Regular-width iPad uses the shared in-layout workspace. Compact iPhone preserves
a full-width reader, uses one inline native navigation bar and a fixed four-item
bottom bar, and presents reading navigation and Reading Assistance in independent
sheets. `fileImporter` owns iOS/iPadOS selection;
the AppModel routes its result without adding format-specific entry points.
Its visibility binding is separate from the retained import purpose, and the
completion and cancellation callbacks are distinct. The custom import sheet's
`onDismiss` owns the handoff to the system picker. DEBUG tests may set the
picker's default directory to their generated UUID fixture directory; production
launches do not override the directory.
The scene lifecycle flushes the latest debounced reading position whenever it
leaves the active state, before suspension can discard it. Animation is
disabled when Reduce Motion is active. Search requests travel through a
host-owned reveal token: a hidden regular-width leading column is reopened, and
compact iPhone presents the navigation sheet, so toolbar and keyboard search
never change an invisible tab.

Each mounted workspace owns a stable reading-capture target. A narrow native
window observer activates that target only when its `NSWindow` or `UIWindow`
becomes key, keeping shared-model capture requests tied to the window the user
is actually reading.

The visual-refinement branch uses a 240-point ideal reading-navigation column
and quieter drawer elevation. Named navigation/Inspector tabs and adaptive
notes/import/OCR action groups use the [shared design system](../../Design/DesignSystem.md), but
the root still accepts only the host's available tabs. No visual policy may
re-enable a deferred feature, change a modal handoff, or replace native reader
gesture/position capture.
