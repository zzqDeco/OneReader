# OneReader Plan Index

`plan/` stores active implementation plans and concise records for recently
delivered work. Stable behavior belongs in [doc/](../doc/README.md).

## Status definitions

| Status | Meaning |
| --- | --- |
| Active | Still being designed, implemented, or used as a live decision source |
| Delivered | Implemented and verified; retained for short-term review context |
| Absorbed | Stable behavior is fully owned by `doc/` and the plan can be retired |
| Superseded | Replaced by a newer product or technical plan; not current direction |
| Retire Candidate | Delivered history that can be removed after the retention window |

## Plans

| Document | Purpose | Status |
| --- | --- | --- |
| [Live Mac-to-iPhone CloudKit acceptance](live-cloudkit-cross-device-acceptance.plan.md) | Real CloudKit container provisioning (`iCloud.io.github.zzqDeco.OneReader`) and repeatable Mac ↔ iPhone end-to-end `CKSyncEngine` round-trip acceptance | Delivered |
| [Visual design system decoupling](visual-design-system.plan.md) | Four-layer visual design system (`Design/Tokens/`, `Design/Components/`, 7 `UI/` feature directories) with three-target color parity and static boundary tests | Delivered |
| [Commercial distribution and release UI polish](commercial-distribution-and-polish.plan.md) | Zero-leak paid Apple Developer signing layer, PrivacyInfo & store compliance, dual-mode notarized DMG & TestFlight export, Data Protection Keychain, and release-grade UI/UX polish | Delivered |
| [v0.6.1 release](release-v0.6.1.plan.md) | Version 0.6.1 (11) milestone release across Waves 1–6 (#43–#48), SwiftUI 26 dismantle exclusivity fix, physical iPhone acceptance, and immutable `release/v0.6.1` publication | Delivered |
| [v0.6.0 release](release-v0.6.0.plan.md) | Unpublished `0.6.0 (10)` candidate halted in hosted iOS Simulator Release validation before tagging; superseded by `v0.6.1 (11)` | Superseded |
| [Post-v0.5.1 UX and debt roadmap](reader-ux-and-debt-roadmap.plan.md) | Six-wave post-v0.5.1 reader UX, highlight, typography, debt-paydown, Ollama removal, and bilingual-launch roadmap | Delivered |
| [v0.5.1 release](release-v0.5.1.plan.md) | Version 0.5.1 (9) maintenance release preparation, macOS/simulator validation, and immutable `release/v0.5.1` archive publication | Delivered |
| [P0 audit remediation](p0-audit-remediation.plan.md) | Fix high-severity correctness, overly defensive network/adapter/agent, packaging, and privacy-redaction findings from the post-v0.5.0 audit | Delivered |
| [v0.5.0 release](release-v0.5.0.plan.md) | Version 0.5.0 (8) release preparation, macOS & physical iPhone acceptance, and first immutable `release/v0.5.0` archive publication | Delivered |
| [Trunk-based main and release archives](trunk-based-release-workflow.plan.md) | Retire `dev`, enforce linear-history `main` PRs, and switch releases to immutable `release/vX.Y.Z` archive branches | Delivered |
| [Native CloudKit sync](cloudkit-sync.plan.md) | Native `CKSyncEngine` cross-device full-library sync, Schema v15, SHA-256 blob assets, deterministic merge, and entitlement-safe UI | Delivered |
| [v0.4.0 release](release-v0.4.0.plan.md) | Version 0.4.0 (7) release preparation, physical iPhone & macOS acceptance, protected promotion, and asset verification | Delivered |
| [Native reader UI polish](native-ui-polish.plan.md) | Consistent macOS/iPhone Library, notes and reading-assistance visual refinement | Absorbed |
| [Progressive Evidence Desk](progressive-evidence-desk.plan.md) | Desk lifecycle, search, inline evidence, intent recovery, and PR #35 review repairs | Absorbed |
| [Reader features integration](reader-features-integration.plan.md) | Capture, notes and OCR delivery; retained bilingual implementation is deferred | Absorbed |
| [Bilingual reading](bilingual-reading.plan.md) | Paragraph translation, offline cache, reading-workspace entrypoints, and Issue #25 delivery | Absorbed |
| [全局笔记中心与 Markdown 导出](notes-center-export.plan.md) | Native cross-Library annotations, private search, tags, safe source links and static export | Absorbed |
| [Quick capture and reading inbox](capture-inbox.plan.md) | Durable capture receipts, native inbox organization and iPhone Share Extension | Absorbed |
| [Local OCR](local-ocr.plan.md) | Immutable local recognition, original-region reading and revision-safe evidence | Absorbed |
| [v0.3.3 reader maintenance release](release-v0.3.3.plan.md) | Candidate physical-iPhone regression, protected promotion, preview publication and downloaded-artifact verification | Delivered |
| [PDF native order and viewport recovery](pdf-native-order-viewport.plan.md) | First-page/spine ordering and complete zoomed mixed-width PDF viewport recovery; accepted into dev | Absorbed |
| [iPhone file import and PDF zoom](ios-import-pdf-zoom.plan.md) | Retained picker requests, native pinch, mixed-width canvas alignment and real-device regressions | Absorbed |
| [Markdown full-text search recovery](markdown-fulltext-index.plan.md) | Complete text indexing, existing-index rebuild, and anchored search acceptance for v0.3.3; accepted into dev | Absorbed |
| [v0.3.2 reading recovery release](release-v0.3.2.plan.md) | Protected promotion, Developer Preview publication, and downloaded-artifact verification | Delivered |
| [Cross-format reading recovery](cross-format-reading-recovery.plan.md) | Physical PDF/EPUB/HTML gestures and visible-position restoration against isolated managed Library data | Absorbed |
| [Native Editorial Reader](native-editorial-reader.plan.md) | Release-quality macOS/iPhone Library, reader chrome, typography, and Reading Assistance | Absorbed |
| [GitHub remote bootstrap](github-remote-bootstrap.plan.md) | Public repository, hosted validation, branch protection, and project governance | Absorbed |
| [Universal reading position](universal-reading-position.plan.md) | Cross-format resume positions, lifecycle-safe persistence, and Library progress | Absorbed |
| [Apple multiplatform reader](apple-multiplatform-v1.plan.md) | Shared macOS, iPhone, and iPad app, adaptive native UI, and app icon | Absorbed |
| [All-in-One Reader v1](all-in-one-reader-v1.plan.md) | Umbrella delivery plan for OneReader v0.2.0 | Absorbed |
| [Library core v2](library-core-v2.plan.md) | Managed sources, snapshots, GRDB, migration, and empty Library | Absorbed |
| [Source adapters v2](source-adapters-v2.plan.md) | Capability protocols, deterministic adapters, search, and presentations | Absorbed |
| [Reading Agent runtime](reading-agent-runtime.plan.md) | Single-agent loop, provider boundary, validation, audit, and recovery | Absorbed |
| [Native reader workspace](native-reader-workspace.plan.md) | Library-first native reading, annotations, history, routes, and accessibility | Absorbed |
| [macOS 26 release](macos26-release.plan.md) | Unified validation, Sandbox packaging, CI, and release artifacts | Absorbed |
| [Native reading-space MVP](native-reading-space-mvp.plan.md) | Historical GitHub/PDF vertical slice replaced by v0.2 | Superseded |

## Maintenance rules

- Add or update a narrow plan before non-trivial implementation.
- Keep the index synchronized in the same change.
- Move stable contracts into `doc/` when a plan is delivered.
- Keep ephemeral screenshots and local source material under `.onereader/`.
- Do not preserve long architecture explanations in both `plan/` and `doc/`.
