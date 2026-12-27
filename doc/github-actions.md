# GitHub Actions

## CI

`.github/workflows/ci.yml` runs for:

- pushes to `main`;
- pull requests targeting `main`;
- manual dispatch.

Ordinary topic-branch pushes do not create duplicate hosted builds. Opening or
updating a pull request against `main` provides the required hosted signal.

The workflow uses commit-pinned official checkout and artifact actions, then
delegates repository verification to `scripts/validate-native.sh`. The same
script is the local and Release build gate. It:

1. checks out complete history;
2. selects Xcode 26.6 explicitly on the ARM64 `macos-26` image and reports the
   Swift/Xcode toolchain;
3. runs `swift package resolve`, then verifies the exact 5 committed dependency
   pins and a byte-unchanged `Package.resolved`;
4. verifies Apple platform metadata, all 28 AppIcon slots, and that the checked
   Xcode project exactly regenerates from `project.yml`;
5. runs whitespace and documentation-index checks;
6. runs `swift test` and builds the SwiftPM release configuration;
7. assembles and verifies an ad-hoc signed, sandboxed macOS `.app` bundle;
8. builds the unsigned universal iPhone/iPad Simulator target with Xcode 26.6;
9. repeats the lock digest checks after every build/package phase;
10. validates release-ref rejection fixtures and schema metadata;
11. uploads separate macOS Developer Preview and iOS Simulator artifacts.

Both CI and Release install the official XcodeGen 2.45.3 release archive and
verify its pinned SHA-256 before use. The exact version, also encoded in
`project.yml` and enforced by the project-drift check, prevents a newer
Homebrew formula from silently changing the checked-in project. Concurrency
cancels superseded runs for the same pull request or branch. Permissions are
read-only and CI receives no Provider secret.

## Release

`.github/workflows/release.yml` runs when a new immutable `release/vX.Y.Z`
archive branch is pushed from verified `main`, or on manual dry runs
(`workflow_dispatch`).

For a release branch push it rejects:

- updates or force-pushes to an already-published `release/v*` branch;
- branch names not matching canonical SemVer `release/vX.Y.Z`;
- a release commit that does not exactly match the `origin/main` tip;
- a version whose `vX.Y.Z` tag or GitHub Release already exists;
- a version that does not match `Resources/Info.plist` (`CFBundleShortVersionString`).

It repeats the authoritative native gate (`scripts/validate-native.sh`), then
runs in secret-aware dual mode:

- **Developer ID + Notarization mode**: when repository secrets
  `APPLE_DEVELOPER_ID_CERT_BASE64`, `APPLE_DEVELOPER_ID_CERT_PASSWORD`,
  `APP_STORE_CONNECT_API_KEY_BASE64`, `APP_STORE_CONNECT_API_KEY_ID`, and
  `APP_STORE_CONNECT_API_ISSUER_ID` (plus optional
  `APPLE_MACOS_PROVISIONING_PROFILE_BASE64`) are configured, the workflow
  imports the certificate into an ephemeral Keychain (deleted in `if: always()`),
  re-packages `dist/OneReader.app` with `ONEREADER_SIGNING_MODE=developer-id`,
  submits both the `.app` and DMG (containing `/Applications`) to `xcrun notarytool`,
  staples and validates both tickets (`xcrun stapler` + `spctl`), and publishes
  `OneReader vX.Y.Z` with `signing: "developer-id"` and `notarized: true`.
- **Developer Preview fallback**: when signing secrets are absent (such as on
  forks or dry runs), it packages ad-hoc signed, Hardened Runtime, sandboxed
  Developer Preview DMG (with `/Applications` symlink) and ZIP artifacts,
  SHA-256 sidecars, and `release-manifest.json` (`signing: "ad-hoc"`,
  `notarized: false`), publishing an explicitly unnotarized prerelease.

Manual dispatch only uploads a dry-run bundle. Publication runs in a separate
`ubuntu-latest` job with `contents: write`, re-verifies artifact checksums and
archive immutability, creates the permanent annotated `vX.Y.Z` tag at the exact
release SHA, and refuses to overwrite an existing Release.

## Repository settings

The public remote is
[`zzqDeco/OneReader`](https://github.com/zzqDeco/OneReader). It keeps `main` as
the default and sole ongoing development branch (`dev` is retired), Issues and
Projects enabled, Wiki disabled, and GitHub secret scanning plus push protection
enabled.

`main` requires pull requests, linear history (`squash` or `rebase`; merge
commits disabled), and a strict `Native validation` check bound to the GitHub
Actions app. The policy applies to administrators and disallows force pushes and
deletion. Active rulesets restrict `release/v*` branch creation to elevated
roles and make published `release/v*` branches and `v*` tags immutable (blocking
updates, force pushes, and deletion); GitHub Actions release publication creates
the permanent `v*` tag directly when a validated `release/vX.Y.Z` branch is
pushed. Release CI still independently enforces the `origin/main` tip and
metadata version gates; branch or tag protection does not replace that content
gate.
