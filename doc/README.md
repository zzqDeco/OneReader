# OneReader Documentation

`doc/` contains the current engineering truth for OneReader. Historical
implementation sequencing belongs in `plan/`.

## Start here

| Document | Purpose |
| --- | --- |
| [Architecture](architecture.md) | Runtime layers, dependency direction, and progressive materialization |
| [Apple platforms](apple-platforms.md) | Shared target model, native shells, import/storage permissions, and multiplatform validation |
| [Interfaces](interfaces.md) | Source, snapshot, locator, observation, unit, graph, plan, and progress contracts |
| [Source adapters](source-adapters.md) | Deterministic format routing, snapshots, presentation, search, and safety |
| [Local OCR](local-ocr.md) | Original-aligned local recognition, immutable OCR evidence and explicit job recovery |
| [Reading Agent runtime](reading-agent-runtime.md) | Single-agent lifecycle, providers, tools, budgets, validation, and persisted-intent recovery |
| [Bilingual reading](bilingual-reading.md) | Original-fragment mapping, bounded translation, privacy and offline cache |
| [Reader workspace](reader-workspace.md) | Native workspace, original-revision evidence, inline highlights, search, and adaptive layout |
| [全局笔记中心](notes-center.md) | Private annotation search, tags, original-snapshot review, and safe static Markdown export |
| [Quick capture and reading inbox](capture-inbox.md) | Durable receipts, Space organization, Share Extension and recovery boundaries |
| [CloudKit cross-device sync](cloud-sync.md) | Native `CKSyncEngine` sync, Schema v15, SHA-256 blob verification, conflict merge, and paid-team activation |
| [Acceptance](acceptance.md) | Automated/native acceptance and scoped frame-profile evidence |
| [v0.6.1 release notes](release-v0.6.1.md) | Bilingual reading (#25), in-document Find, multi-color highlights, live typography, native `URLSession` Agent driver (5-pin lock, Ollama removed), unified `UI/Surfaces/`, SwiftUI 26 dismantle exclusivity fix, Schema v17 |
| [v0.5.1 release notes](release-v0.5.1.md) | P0 audit remediation (Schema v16 OCR FK cascade, CloudKit sync, remote import/adapter/WebView, Agent diagnostics, expanded `Info.plist`) |
| [v0.5.0 release notes](release-v0.5.0.md) | Native CloudKit `CKSyncEngine` cross-device sync (Schema v15), trunk-based release archive pipeline, and distribution limits |
| [v0.4.0 release notes](release-v0.4.0.md) | Progressive Evidence Desk, local OCR, capture inbox, notes center, native UI polish, and distribution limits |
| [v0.3.3 release notes](release-v0.3.3.md) | Full-text search, file import/native zoom, PDF order/viewport repairs and distribution limits |
| [v0.3.2 release notes](release-v0.3.2.md) | Reading recovery maintenance release, validation provenance, and distribution limits |
| [Branching](branching.md) | Branch roles, pull-request flow, and promotion rules |
| [GitHub Actions](github-actions.md) | Hosted CI and release behavior |
| [Licensing](licensing.md) | Apache-2.0 policy, binary attribution, and dependency review |
| [Design system](../design-system/onereader/MASTER.md) | Native visual language and interaction rules |
| [Source notes](src/README.md) | Responsibilities of important source files |

## Documentation rules

- Keep current behavior and stable contracts in `doc/`.
- Keep implementation intent and branch-local decisions in `plan/`.
- Keep short source ownership notes in `doc/src/`.
- Update indexes when adding, moving, or retiring documents.
- Do not commit downloaded demonstration PDFs or repository content.
- Run `python3 scripts/check-doc-index.py` and `git diff --check` for docs-only
  changes.

## Related files

- [README](../README.md): product entry point and local commands.
- [AGENTS.md](../AGENTS.md): coding-agent and review rules.
- [Plan index](../plan/README.md): active and recently delivered plans.
