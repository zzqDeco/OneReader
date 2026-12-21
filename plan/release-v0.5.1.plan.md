# v0.5.1 P0 Audit Remediation Release

Status: Delivered

Branch: `chore/prepare-release-v0.5.1` → `main` → immutable archive `release/v0.5.1`

Dependencies:
- [P0 audit remediation](p0-audit-remediation.plan.md) (PR #41 squash-merged to `main` as `fb1d8b1`)

## Summary

Deliver OneReader **0.5.1 (9)** from trunk `main`, shipping the full P0 audit
remediation batch (Schema v16, CloudKit soft-delete conflict safety, remote
import/adapter/WebView hardening, Agent runtime diagnostics, expanded macOS
packaged `Info.plist` CloudKit keys, and tracked-doc privacy redaction).

## Contracts / Migration

- Version bump across `project.yml`, `Resources/Info.plist`,
  `Resources/Info-iOS.plist`, `Resources/Info-Share.plist`,
  `OneReader.xcodeproj`, and `scripts/check-apple-platform-metadata.py`:
  **0.5.0 (8) -> 0.5.1 (9)**.
- Schemas: Database schema **16** (`v16-ocr-foreign-key-cascade`),
  Adapter/Locator schema **1**, Agent runtime schema **6**
  (`Resources/ReleaseMetadata.plist`).
- Dependency lock (`Package.resolved`, 28 pins) unchanged.
- Bilingual reading ([Issue #25](https://github.com/zzqDeco/OneReader/issues/25))
  remains deferred behind its host availability gate.

## Acceptance Evidence

- **Integrated `main` baseline (`fb1d8b1`)**:
  - PR #41 (`1547662` → squash `fb1d8b1`) passed hosted PR CI
    [Run #50143508753](https://github.com/zzqDeco/OneReader/actions/runs/50143508753)
    and 2 rounds of Codex review (0 remaining findings).
- **Candidate `0.5.1 (9)` validation**:
  - Local `scripts/validate-native.sh` (494/494 shared tests including 38/38
    `CloudKitSyncTests`, release build, Sandbox packaging/codesign/entitlements,
    expanded `Contents/Info.plist` verification, `release/v0.5.1` release-gate
    fixtures, universal iOS Simulator build) and `git diff --check`.
  - Physical iPhone hardware tests were not re-executed for this patch release
    (last baseline: `0.5.0 (8)`, 35/35 `OneReader-iOSLayoutTests`).
  - Hosted PR `CI / Native validation` on `chore/prepare-release-v0.5.1 -> main`,
    squash-merge to `main`, `main` push CI, immutable `release/v0.5.1` branch
    push triggering `.github/workflows/release.yml`, automatic annotated `v0.5.1`
    tag + GitHub Release creation, and post-publication downloaded DMG/ZIP
    checksum/codesign/Sandbox/version/Info.plist verification.

## Delivery Checklist

- [x] `main` includes PR #41 (P0 audit remediation, Schema v16)
- [x] Version `0.5.1 (9)`, `OneReader.xcodeproj`, release notes, acceptance, and indexes synchronized
- [x] Local `scripts/validate-native.sh` and `git diff --check` passed
- [x] Release prep PR (#42) squash-merged to `main` (`65bf225`) with green hosted CI
- [x] Immutable `release/v0.5.1` pushed from verified `main` tip (`65bf225`); Release pipeline ([Run #50158942180](https://github.com/zzqDeco/OneReader/actions/runs/50158942180)) published annotated `v0.5.1` tag & GitHub Release; downloaded DMG/ZIP assets verified
