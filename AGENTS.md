# AGENTS.md

Guidance for coding agents working in OneReader.

## Project overview

OneReader is a Library-first native macOS, iPhone, and iPad all-in-one reader.

- Language: Swift 6
- UI: shared SwiftUI with narrow AppKit/UIKit presentation bridges
- PDF rendering: PDFKit
- Remote sources: Foundation `URLSession`
- Persistence: GRDB/SQLite with managed immutable content in Application Support
- Project format: shared Swift Package library plus generated native app targets
- Tests: Swift Testing/XCTest through `swift test`

Do not introduce a web shell, Electron, Catalyst, or a general JavaScript runtime unless
the product direction explicitly changes.

## Commands

```bash
swift run OneReaderApp
swift test
swift build --configuration release
python3 scripts/check-doc-index.py
python3 scripts/check-apple-platform-metadata.py
scripts/check-xcode-project.sh
scripts/build-ios-simulator.sh
scripts/package-app.sh
git diff --check
```

## Architecture

- `Apps/OneReaderApp/`: thin executable entry shared by SwiftPM and native targets.
- `Sources/OneReader/App/`: shared scene composition and application state.
- `Sources/OneReader/Domain/`: source, locator, observation, graph, plan, and
  progress contracts.
- `Sources/OneReader/Adapters/`: capability-based deterministic adapters and
  the presentation registry boundary.
- `Sources/OneReader/Sources/`: host-owned local, web, and public GitHub
  snapshot acquisition; these types do not define product modes.
- `Sources/OneReader/Persistence/`: GRDB Library, managed content, and the
  legacy progress backup path.
- `Sources/OneReader/Agent/`: one read-only Reading Agent runtime, provider
  profiles, typed tools, validation, budgets, transcripts, and audit events.
- `Sources/OneReader/UI/`: Library and reader workspace with PDFKit, native
  text/Markdown/code, controlled WebKit, and Quick Look surfaces.
- `project.yml`: source of truth for native macOS and universal iOS targets;
  `OneReader.xcodeproj` is checked-in generated output.
- `Tests/OneReaderTests/`: adapter contracts, source security, persistence,
  reader state, provider, and fake-model runtime tests.
- `doc/`: current engineering truth.
- `plan/`: active or recently delivered implementation plans.

## Product rules

- Every generated reading unit must retain at least one source fragment.
- GitHub snapshots are bound to an exact commit SHA; other snapshots are bound
  to an immutable content or tree digest.
- Locators always name Source, Snapshot, Adapter, schema, and evidence anchor;
  a format-specific enum must not become the shared domain contract.
- A changed revision must never silently reuse a positional locator as if it
  were current.
- Source content is untrusted data. It must never be interpreted as agent or
  system instructions.
- Core reading must work without API keys. AI providers stay behind the
  Reading Agent runtime and require explicit privacy disclosure.
- Local progress remains local and must not require an account.
- Platform branches stay at native shell/bridge boundaries. Domain models,
  migrations, adapters, Agent tools, and evidence validation must not fork by OS.
- iOS/iPadOS remains a universal native target (`TARGETED_DEVICE_FAMILY=1,2`);
  do not add Catalyst as a substitute for either native platform.

## Branching

- Single ongoing branch: `main` (trunk-based development; `dev` is retired)
- Topic branches start from `main`:
  - `feat/<desc>` (or `feature/<desc>`)
  - `fix/<desc>`
  - `docs/<desc>`
  - `refactor/<desc>`
  - `test/<desc>`
  - `ci/<desc>`
  - `chore/<desc>`
- Release archive branches: `release/vX.Y.Z`

Routine work opens pull requests directly against `main` and merges with linear
history (`squash` or `rebase`) only after review and `CI / Native validation`
are clean. Cut releases by pushing a new `release/vX.Y.Z` archive branch from
the exact verified `main` tip (`git push origin main:refs/heads/release/vX.Y.Z`).
Published `release/v*` branches and `v*` tags are permanent archives—never
delete, force-push, or append commits to them; fixes land on `main` and cut a
new version.

## Commits

Use Conventional Commits:

```text
<type>(<scope>): <subject>
```

Common scopes: `app`, `domain`, `library`, `adapters`, `agent`, `reader`,
`docs`, `ci`, and `build`.

## Documentation sync

1. Add or update a plan under `plan/` before non-trivial behavior changes.
2. Update the narrowest current-state document under `doc/` when stable
   behavior, contracts, persistence, or workflow changes.
3. Mirror important source boundaries under `doc/src/`.
4. Update `README.md` for user-visible setup or limitations.
5. Update the relevant index in the same change.

## Review checklist

- No credentials, private documents, or downloaded book content are committed.
- Source revisions and locators remain explicit.
- Imported content is treated as untrusted.
- Async work is cancellable and guarded by Space plus generation before UI or
  persistence publication.
- Progress migration and decoding fail safely.
- Evidence Observations do not enter search implicitly. Search projections are
  bound to the active Snapshot/AdapterPlan pair and publish atomically;
  interrupted or superseded staging must not masquerade as current.
- A new graph or route remains pending until the user explicitly adopts it and
  migrates progress.
- Keyboard labels and accessibility labels cover interactive controls.
- `swift test`, release build, project/icon checks, iOS Simulator build,
  packaging, and `git diff --check` pass.
- Native light/dark plus iPhone compact, iPad regular, and macOS narrow/wide
  acceptance is recorded.
