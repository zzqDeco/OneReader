# Apple Platforms

## Target model

OneReader maintains one native product across macOS, iPhone, and iPad. The shared
Swift package target named `OneReader` owns domain contracts, GRDB persistence,
managed snapshots, deterministic adapters, the Reading Agent runtime, and most
SwiftUI views. `Apps/OneReaderApp/OneReaderAppMain.swift` is a thin executable
wrapper around the public `OneReaderScene`.

`project.yml` is the source of truth for two application targets:

| Target | Platform behavior |
| --- | --- |
| `OneReader-macOS` | native AppKit application, Sandbox, user-selected read/write for explicit notes export, client network entitlement |
| `OneReader-iOS` | native universal iPhone/iPad application with device families 1 and 2; Catalyst disabled |
| `OneReader-Share` | iOS/iPadOS Share Extension with bounded file/URL receipt; no Library or model linkage |

The iOS app embeds the Share Extension. Both use the same configurable App
Group for receipt-only staging and a small Space catalog. This capability must
be present in the team's provisioning profile; source entitlements alone are
not physical-device acceptance. See [capture and inbox](capture-inbox.md).

`OneReader.xcodeproj` is checked in so the app can be opened immediately, but it
must match a fresh XcodeGen rendering of `project.yml`. Both targets consume the
local `OneReader` package product and the same exact `Package.resolved` graph.
There is no copied mobile module, second database schema, or format-specific
mobile product mode.

The v0.3.2 release gate covers macOS and the connected physical iPhone. The
universal target remains compile-compatible with iPad, but physical iPad layout
and gesture acceptance is deferred by product decision and is not claimed by
this release.

## Adaptive application shell

The root is one `NavigationSplitView` on every platform. macOS and regular-width
iPad replace Library navigation with contextual reading navigation when a Space
opens, leaving a content-first reader plus optional Reading Assistance. iPhone
uses the system compact split-view collapse, presents Outline/Sources/Route/
Search in a navigation sheet, and presents notes, citations, activity, and
questions in a separate Reading Assistance sheet. Its reader uses one inline
system title and a stable four-action bottom bar. The reading content remains the
primary surface in every size class.

macOS alone owns menu commands, Settings scene, window presets, `NSOpenPanel`,
and Finder handoff. iOS/iPadOS expose equivalent import and settings actions in
the toolbar, use `fileImporter`, accept Open In URLs, and hand explicit external
links to `UIApplication`. iPad supports pointer, keyboard, drag/drop, split
screen, and all four orientations through native SwiftUI behavior.

## Import, storage, and removal

Each installation owns its own Application Support root and `Library.sqlite`.
Opt-in cross-device synchronization uses Apple's native CloudKit (`CKSyncEngine`)
against the user's private iCloud database (`OneReaderLibraryZone`) when signed
with a paid Apple Developer Team carrying `Resources/OneReader-CloudKit.entitlements`
(macOS) or `Resources/OneReader-iOS-CloudKit.entitlements` (iOS/iPadOS) and
`ONEREADER_CLOUDKIT_ENABLED=YES`. Default ad-hoc macOS Developer Preview and
Personal Team iOS builds omit CloudKit entitlements and degrade safely to
offline-only local storage without instantiating `CKContainer`; see
[CloudKit cross-device sync](cloud-sync.md). A selected URL is
accessed only while the Managed Library inspects and copies it into an immutable
content-addressed snapshot. Reading that managed snapshot never depends on the
original URL remaining authorized.

macOS stores a read-only security-scoped bookmark. iOS/iPadOS stores a minimal
bookmark when Foundation permits it; bookmark resolution and
`startAccessingSecurityScopedResource` are best-effort. If refresh cannot regain
the original, the app asks the user to select the exact source again. Bookmark
failure affects refresh only and never invalidates an already committed copy.
On iOS/iPadOS the Open Original action is therefore shown only for explicit
HTTP(S) origins. Local document-provider URLs are not handed back to
`UIApplication` after their picker authorization expires; the reader continues
to use its managed Snapshot and refresh uses reauthorization when necessary.

On macOS, exclusive managed bytes move to the user Trash before the database
removal transaction. iOS has no public Trash API, so the app first writes a
recovery manifest and atomically moves those bytes below the persistent
`.RemovalRecovery/` Application Support directory. It commits metadata removal
before deleting that record. A failed metadata transaction restores the copy;
if immediate restoration also fails, initialization retries from the durable
journal. A committed removal left behind by a crash is finalized instead. The
user-selected original is never modified.

## Native presentation bridges

PDFKit, controlled WebKit, and Quick Look exist on both native platforms but
use platform-specific representables. macOS uses `NSTextView`; iOS/iPadOS use
`UITextView`. Both surfaces share `NativeMarkdownRenderer` source mappings and
emit the same Snapshot-bound selection and position Locators. Web content uses
the same sanitizer, read-only scheme handler, no-source-script policy, and
explicit external-link handoff. Quick Look keeps its source-level capability
limit on every OS. PDF selection restoration prefers its recorded page rectangle
and validates the recovered selection against its exact quote before falling
back to page text, so repeated text on one page does not redirect the anchor to
the first occurrence.

Every bridge publishes the same `ReadingPositionUpdate` contract with Locator,
granularity, optional fraction, and display label. SwiftUI flushes the pending
debounced update when the scene leaves `.active`; `AppModel` also flushes before
Source and Space changes. Native text and PDF capture synchronously. WebKit uses
the same host-installed JavaScript capture function on macOS and iOS, and the
host persists its asynchronous result against the captured prior Space/Source
context even if navigation has already changed the visible generation. Failed
evaluation stores only a safe fraction fallback and never pairs it with stale
DOM evidence. The bridge keeps the exact visible-element DOM path separate from
the nearest preceding outline-heading path, and same-Snapshot restoration uses
the captured normalized fraction after resolving the evidence. Space changes
send one capture request before changing context, so a retired Web view cannot
be rebound to the incoming Space. This lifecycle behavior is shared by macOS,
iPhone, and iPad rather than implemented as platform-specific persistence.
Quick Look publishes only document granularity because neither platform exposes
a stable public API for the system preview's internal page or scroll state.

The host supplies a presentation-generation token to every bridge callback and
remounts the presentation when it changes. This applies even when the Source ID
is unchanged, such as directory child navigation or EPUB spine navigation, and
prevents a delayed callback from a retired surface from becoming current.

Platform branches must remain below the presentation and application-shell
boundary. A platform-specific adapter ID, Locator schema, graph, progress model,
Provider protocol, or Agent tool would violate the shared-product contract.

## Permissions and privacy

- macOS entitlements allow App Sandbox, outbound client network, and read/write
  access only to user-selected locations for explicit notes export. Imported
  materials still use read-only bookmarks and are never edited. The export
  writes only a new child directory of the destination chosen for that run;
  broad absolute-path and home-relative write exceptions remain forbidden.
- iOS/iPadOS add no private entitlement and no local-network or ATS local
  networking exception. File access comes from the document picker; ordinary
  client networking follows the platform sandbox and HTTPS-only remote Provider
  policy.
- Provider secrets remain in the device Keychain (preferring the entitlements-backed
  Data Protection Keychain on signed macOS builds with automatic legacy migration
  and safe fallback for ad-hoc/test processes). Source bytes leave a device only
  after the existing endpoint-bound Provider disclosure.
- `Resources/PrivacyInfo.xcprivacy` is bundled into `OneReader-macOS`,
  `OneReader-iOS`, and `OneReader-Share`, declaring `NSPrivacyTracking = false`
  and Required Reason API categories (`E174.1` disk space, `C617.1` container
  file timestamps, and `CA92.1` app UserDefaults). Both `Info.plist` and
  `Info-iOS.plist` declare `ITSAppUsesNonExemptEncryption = false` and
  `LSApplicationCategoryType = public.app-category.productivity`.

## Build and validation

Signing defaults live in checked-in `Config/Base.xcconfig`, which optionally
includes gitignored `Config/Local.xcconfig` (`#include? "Local.xcconfig"`). Run
`scripts/setup-local-signing.sh` to activate a paid Apple Developer Team,
CloudKit, and App Group locally without committing Team IDs or credentials.
Run `scripts/generate-xcode-project.sh` after changing `project.yml`, then commit
the regenerated project and plists together. `scripts/check-xcode-project.sh`
recreates the project in a temporary same-named root (excluding `Local.xcconfig`)
and rejects drift. `scripts/check-apple-platform-metadata.py` verifies platform
declarations, bundle/version/compliance metadata, `PrivacyInfo.xcprivacy`, and
every icon slot.

`scripts/package-app.sh` compiles `Assets.xcassets -> Assets.car`, bundles
`PrivacyInfo.xcprivacy`, enables Hardened Runtime (`--options runtime`), and
supports both `ONEREADER_SIGNING_MODE=adhoc` (default for secret-free validation)
and `ONEREADER_SIGNING_MODE=developer-id` (with optional embedded macOS
`.provisionprofile` and Production CloudKit entitlements).
`scripts/export-appstore.sh` archives and exports `OneReader-iOS` or
`OneReader-macOS` for TestFlight and App Store Connect using
`Config/ExportOptions-AppStore.plist`. `scripts/test-ios-device.sh` runs both
`OneReader-iOSLayoutTests` and `OneReader-iOSUITests` against an isolated
acceptance Bundle ID and App Group on a connected paid-team device.

`scripts/build-ios-simulator.sh` defaults to an unsigned universal iPhone/iPad
Simulator build with dependency versions constrained by `Package.resolved`.
Physical-first local validation can instead set
`ONEREADER_IOS_DESTINATION=generic/platform=iOS`; this compiles the same
universal target against the device SDK without creating or booting a Simulator
device. The authoritative `scripts/validate-native.sh` additionally runs all
shared tests, a SwiftPM Release build, macOS Sandbox packaging,
signature/entitlement checks, documentation gates, and lock-digest checks. CI
uses the default Simulator destination and the same script; real Provider
credentials are never present.

Hosted CI and release remain pinned to Xcode 26.6. A user-local Xcode 27 beta is
used only when an attached iOS 27 beta device is ineligible under the stable
toolchain; that device-only evidence does not constitute a hosted Xcode 27
migration.
