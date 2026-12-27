# Commercial Distribution Standardization & Release-Grade UI Polish

- Status: Delivered
- Base: `main` (`be423db`, `v0.6.1 (11)`)

## Goals

Upgrade OneReader from an ad-hoc / Personal Team Developer Preview setup to a
paid Apple Developer Program commercial distribution architecture (covering
both Developer ID notarized macOS DMG/ZIP releases and TestFlight / App Store
Connect archives for macOS, iPhone, and iPad), while keeping open-source forks
and secret-free PR CI 100% functional out of the box, and elevate key UI/UX
surfaces to commercial release quality.

## Deliverables

1. **Zero-Leak Signing Layer (`Config/`)**:
   - Checked-in `Config/Base.xcconfig` defining overridable bundle, App Group,
     CloudKit, and entitlements defaults, optionally including gitignored
     `Config/Local.xcconfig` (`#include? "Local.xcconfig"`).
   - `Config/Local.xcconfig.example` template and `scripts/setup-local-signing.sh`
     so paid-team developers activate full CloudKit + App Group signing locally
     without ever committing Team IDs or credentials.
   - Checked-in `Config/ExportOptions-DeveloperID.plist` and
     `Config/ExportOptions-AppStore.plist` templates.
2. **Store & Privacy Compliance (`Resources/`, `project.yml`)**:
   - App-level `Resources/PrivacyInfo.xcprivacy` bundled into `OneReader-macOS`,
     `OneReader-iOS`, and `OneReader-Share` declaring `NSPrivacyTracking = false`
     and Required Reason APIs (`E174.1`, `C617.1`, `CA92.1`).
   - `ITSAppUsesNonExemptEncryption = false`,
     `LSApplicationCategoryType = public.app-category.productivity`,
     `NSHumanReadableCopyright`, and `CFBundleIconName = AppIcon`.
   - Production CloudKit entitlements (`Resources/OneReader-CloudKit-Production.entitlements`,
     `Resources/OneReader-iOS-CloudKit-Production.entitlements`) matching Apple's
     Production CloudKit & APNs requirements.
3. **Dual-Mode Packaging, Notarization, App Store Export & Unified Device Tests**:
   - `scripts/package-app.sh`: compiles `Assets.xcassets -> Assets.car` via
     `xcrun actool`, bundles `PrivacyInfo.xcprivacy`, enforces Hardened Runtime
     (`--options runtime`), and supports `ONEREADER_SIGNING_MODE=adhoc|developer-id`
     (with optional embedded `.provisionprofile` + production CloudKit entitlements).
   - `scripts/package-release.sh`: adds standard `/Applications` symlink inside
     DMG via `hdiutil create`, supports optional `xcrun notarytool` + `xcrun stapler`
     + `spctl` validation when `ONEREADER_NOTARIZE=1`, and emits accurate signing
     and notarization state in `release-manifest.json`.
   - `scripts/export-appstore.sh` for TestFlight / App Store Connect archive/export.
   - Unified `scripts/test-ios-device.sh` running both `OneReader-iOSLayoutTests`
     and `OneReader-iOSUITests` under an isolated acceptance identity and fixing
     `unavailable` device filtering across device scripts.
   - Secret-aware dual-mode `.github/workflows/release.yml` and expanded
     `scripts/check-app-entitlements.sh` / `scripts/check-apple-platform-metadata.py`.
4. **Backend Hardening**:
   - Entitled macOS Data Protection Keychain (`kSecUseDataProtectionKeychain`)
     with silent legacy migration and graceful fallback for ad-hoc/test binaries.
   - macOS single-window external URL/file open handling (`handlesExternalEvents`),
     consistent `.inbox` routing in `confirmLargeImport()`, `ProviderProfile`
     deletion with default promotion and Keychain cleanup, and storage footprint
     maintenance reporting.
5. **Release-Grade UI/UX Polish**:
   - Restore Settings button on regular-width iPad while reading and add
     collapsed-sidebar `"返回资料库"` toolbar & menu (`⇧⌘L`) entrypoints.
   - Unify `LibrarySidebarView` single-source format labels and effective
     favorites parity, fix conflicting `⌘O` shortcut, and surface live sync state.
   - Replace destructive `[` / `]` FTS5 snippet stripping with ASCII separator
     markers (`\u{001E}` / `\u{001F}`) and bold teal `SearchSnippetFormatter`
     highlighting that preserves literal brackets.
   - Upgrade Settings with Provider deletion + status badges, default highlight
     color + typography reset, and a new **关于** tab (version, storage metrics +
     maintenance action, privacy summary, and in-app Apache-2.0 / third-party
     open-source attributions).
   - Add inline active-Q&A progress/cancel banner and direct `"配置模型…"`
     shortcuts in `ReaderInspectorView` & `ReaderNavigationSidebar`, and make
     `OneReader-Share` a 1-tap auto-completing save flow on full success.

## Verification Gates

- `scripts/generate-xcode-project.sh`
- `scripts/validate-native.sh`
- `scripts/package-release.sh` (plus DMG mount check confirming `/Applications` symlink)
- `git diff --check`
