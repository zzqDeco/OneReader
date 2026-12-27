# OneReader

OneReader is a native Apple-platform all-in-one reader for macOS, iPhone, and
iPad. It turns heterogeneous material into a managed, searchable, locatable
reading space and starts with an empty Library: no example book, downloaded
document, account, or model is required.

Library 的“笔记中心”可跨空间查找书签、高亮和笔记，管理标签，并预览后导出
按来源分组的静态 Markdown。它完全离线工作；本机原文回链只适用于同一份
资料库，导出不会自动同步或覆盖外部编辑。详见[笔记中心](doc/notes-center.md)。

界面采用统一的原生阅读层级：资料库的继续阅读与书架、带文字的阅读导航、
可折叠的筛选与识别设置，以及窄屏下自动堆叠的操作。继续阅读、阅读工具栏
和笔记状态按可用宽度适配；笔记尚未载入时不冒充空结果。阅读画布和原生
滚动、缩放行为不变；完整 macOS 与物理 iPhone 真机回归记录见
[v0.6.1 发布说明](doc/release-v0.6.1.md) 与 [UI 优化记录](plan/native-ui-polish.plan.md)。

The Library core, source adapters, optional Reading Agent, and reading facts are
shared by all three platforms. SwiftUI adapts the shell to an iPhone drill-down
reader, an iPad split workspace, and a macOS window without introducing
Catalyst, a web shell, or a mobile-only schema.

## Run locally

Requirements:

- macOS, iOS, or iPadOS 26.1 or newer
- Xcode 26.6 with Swift tools 6.2
- XcodeGen 2.45.3 when regenerating the checked-in Xcode project
- Network access only when importing a remote source or using a remote Provider

```bash
swift run OneReaderApp
```

For iPhone or iPad, open `OneReader.xcodeproj` and run the `OneReader-iOS`
scheme, or build the unsigned universal Simulator app with:

```bash
scripts/build-ios-simulator.sh
```

The shared target remains iPad-capable, while release acceptance is currently
scoped to macOS and a connected physical iPhone; physical iPad acceptance is deferred.

### Quick capture and inbox

Add Materials can collect files or HTTPS links into **待整理**, or import and
open them directly. The native Library exposes **待整理 / 在读 / 已读 / 归档**,
search, multi-selection, retry and cancellation. Archive preserves content,
notes and actual reading progress; marking read does not jump to the last page.
Links can be received offline and wait for a foreground app/network connection.

The universal OneReader-Share target adds iPhone/iPad system sharing for URLs,
PDF/EPUB, images, HTML, Markdown, text and code. “已接收” means its receipt and
attachment are saved, not that download/indexing has completed. Both app and
extension require a matching App Group provisioning capability; configure
ONEREADER_CAPTURE_APP_GROUP for the signing team. No account/provider is
required. Physical Share Sheet acceptance and release distribution remain
separate gates; see [capture and inbox](doc/capture-inbox.md).

On iPhone, Add Materials opens the system Files picker. Selected files are
copied into the managed Library and remain readable after relaunch. PDF reading
starts at fit width and supports native two-finger zoom plus zoom-out, zoom-in,
and fit-width buttons; the displayed percentage follows the live zoom.
Narrow pages in mixed-width PDFs are aligned on page navigation and explicit
fit width without recentering ordinary scroll, pinch or position updates.
ProMotion-capable iPhones are opted into higher refresh rates; native adaptive
frame pacing and the device's power/thermal settings still determine the actual
rate. The app does not force a permanent 120 Hz rendering loop.
PDF reading-position captures and position-only saves are isolated from
whole-reader UI refreshes. Other formats retain their existing refresh behavior;
exact progress still persists and restores across material types.
Intermittent PDF smoothness is checked separately from import/zoom correctness.

Paragraph-level bilingual reading is available across Markdown, plain text,
sanitized HTML/EPUB, text PDFs, and OCR-recognized scanned PDFs/images through
the Reading Assistance **双语** tab, contextual selection bar (**译此段**),
appearance panel (`Aa`), and macOS **阅读** menu (`⇧⌘B` / `⇧⌘T`). It uses the
existing Reading Agent privacy disclosure and versioned offline SQLite cache
(Schema v13) without ever writing translated offsets back to source Locators.
See [bilingual reading](doc/bilingual-reading.md).

The local OCR feature adds explicit on-device recognition for scanned PDF pages and
single JPEG/PNG/HEIC images. Recognition results retain page regions and immutable versions;
native text remains preferred, and old notes are not rewritten. See [OCR behavior and limits](doc/local-ocr.md)
and [pending acceptance](plan/local-ocr.plan.md) before treating the feature as device-validated.

### Native CloudKit sync

OneReader supports opt-in cross-device synchronization between macOS and iPhone/iPad
via Apple's native `CKSyncEngine` in the user's private iCloud database (introduced in
Database Schema v15; current schema is v17), syncing Spaces, Sources, SHA-256 deduplicated immutable Snapshots,
reading progress/history, and annotations/tags while keeping API keys, local file
bookmarks, and FTS search indexes strictly device-local. Default ad-hoc macOS and
Personal Team iOS builds degrade safely to offline mode until signed with a paid
Apple Developer Team and CloudKit entitlements; see [CloudKit sync](doc/cloud-sync.md).

## Validate

```bash
scripts/validate-native.sh
```

To run the dedicated file-picker and PDF-zoom regressions on a connected,
unlocked physical iPhone:

```bash
ONEREADER_IOS_DEVICE_ID=<device-udid> \
ONEREADER_DEVELOPMENT_TEAM=<local-team-id> \
scripts/test-ios-device-import-zoom.sh
```

This installs an independent `OneReader Fix Preview` application and uses a
UUID-isolated test Library. It does not replace the production app or open its
Library, and it does not create or boot a Simulator. Results and screenshots
remain under the ignored `.onereader/acceptance/ios-import-pdf-zoom/` directory.
Set `ONEREADER_IOS_TEST_ALL=1` to include existing cross-format position recovery
and Library/text/Markdown/code touch regressions in the same isolated app.

The real 252-page public-book case is explicit local-only acceptance. Seed an
unchanged copy as `Documents/Release Public Book.pdf` in the independent
`io.github.zzqDeco.OneReader.ImportZoomAcceptance` app, then pass
`ONEREADER_IOS_PUBLIC_PDF_TEST=YES` to the device script (or as an xcodebuild
setting). It verifies the actual mounted
page count, first page, pinch/buttons, scrolling and relaunch. Without this
opt-in the public-book case is skipped; a release acceptance run must explicitly
enable it and report no skipped required case. Never commit the input PDF.

### Paid Apple Developer signing, notarization, and App Store export

Open-source builds and secret-free CI default to offline/unsigned-safe settings
in `Config/Base.xcconfig`. To enable paid-team automatic signing, native
CloudKit sync, and the App Group Share Extension locally without committing
credentials:

```bash
scripts/setup-local-signing.sh --team <PAID_TEAM_ID>
```

To run the unified isolated iPhone/iPad acceptance suite (`OneReader-iOSLayoutTests`
+ `OneReader-iOSUITests`):

```bash
ONEREADER_IOS_DEVICE_ID=<device-udid> \
ONEREADER_DEVELOPMENT_TEAM=<paid-team-id> \
scripts/test-ios-device.sh
```

To produce a Developer ID signed and Apple notarized macOS release locally, or
export a TestFlight / App Store Connect archive:

```bash
ONEREADER_SIGNING_MODE=developer-id scripts/package-app.sh
ONEREADER_NOTARIZE=1 ONEREADER_NOTARY_KEYCHAIN_PROFILE=<profile> scripts/package-release.sh

ONEREADER_DEVELOPMENT_TEAM=<paid-team-id> scripts/export-appstore.sh ios
ONEREADER_DEVELOPMENT_TEAM=<paid-team-id> scripts/export-appstore.sh macos
```

An ad-hoc signed, Hardened Runtime, sandboxed macOS Developer Preview is
written to `dist/OneReader.app` by default; the universal iPhone/iPad Simulator
product is written under `.onereader/DerivedData-iOS/`.

After validation, `scripts/package-release.sh` creates a DMG (with `/Applications`
drag link) and ZIP with SHA-256 sidecars and `release-manifest.json`. It does
not publish, tag, or push anything.

## Current architecture

The v0.6.1 Developer Preview unites paragraph-level bilingual reading
(Issue #25), in-document Find, multi-color inline highlights, live `Aa`
typography controls, the Progressive Evidence Desk workflow (Space/Source
lifecycle, unified Library search, contextual selection bar, and intent-driven
Reading Agent Q&A-to-note loop powered by a native `URLSession` driver with
5 locked dependencies), native `CKSyncEngine` CloudKit sync, local on-device
OCR, Quick Capture & Reading Inbox, Global Notes Center with static Markdown
export, and unified cross-platform `UI/Surfaces/`. See the
[v0.6.1 release notes](doc/release-v0.6.1.md) for evidence, current schema
versions (17/1/6), and distribution boundaries. Prior release notes remain
available in [v0.5.1](doc/release-v0.5.1.md), [v0.5.0](doc/release-v0.5.0.md),
[v0.4.0](doc/release-v0.4.0.md), [v0.3.3](doc/release-v0.3.3.md), and
[v0.3.2](doc/release-v0.3.2.md).

- Shared SwiftUI domain/application module with native AppKit and UIKit shells
- Checked-in Xcode project generated from `project.yml`; no Catalyst target
- Empty Library with per-installation managed storage under Application Support
- GRDB migrations, WAL, atomic FTS5 observation indexes, and immutable source snapshots
- Atomic local/remote import, SHA-256 or directory-tree revision, and content deduplication
- PDF, EPUB, Markdown, text, code, HTML, web, directory/repository, and Quick Look adapters
- Public GitHub exact-SHA snapshots and bounded same-origin webpage snapshots
- PDFKit, native selectable rich Markdown/text/code, sanitized read-only WebKit,
  and Quick Look presentations on macOS and UIKit
- Library/Space/Source search with full-text Markdown/text/code chunks, FTS5,
  overlap deduplication, and a bounded Chinese substring fallback
- Bookmarks, exact-quote highlights, notes, source/unit/plan progress, and history
- iPhone drill-down navigation plus iPad/macOS split workspace and Inspector
- Injectable 4 GiB confirmation/2 GiB reserve policy; macOS Trash and
  transaction-safe iOS sandbox removal
- Legacy progress backup under `Legacy/` without false identity migration
- Source, adapter, locator, evidence, graph, annotation, and Agent audit contracts
- Optional single Reading Agent with seven read-only tools and host-owned commits
- Dedicated fail-closed Provider sessions, endpoint-bound disclosure, and Keychain secrets
- Snapshot-bound locators with explicit current, relocated, or orphaned resolution
- Best-effort platform bookmarks for local Source refresh; managed snapshots
  remain readable without the original authorization
- One generated app icon system for macOS, iPhone, iPad, and App Store slots

## Project management

- `main`: single ongoing trunk branch (stable, releasable; `dev` retired)
- topic branches: cut from `main` and squash/rebase-merged back by pull request
- `release/vX.Y.Z`: permanent immutable release archives cut from verified `main`
- `doc/`: current engineering truth
- `plan/`: active and recently delivered implementation intent
- `doc/src/`: source-boundary notes mirroring important code paths

See [the development workflow](doc/branching.md), [current documentation](doc/README.md),
and [the plan index](plan/README.md).

## License

OneReader is licensed under the [Apache License 2.0](LICENSE). Dependency
licenses and binary attribution behavior are documented in
[third-party notices](THIRD_PARTY_NOTICES.md) and the
[licensing contract](doc/licensing.md).
