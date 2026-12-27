# Licensing and third-party attribution

OneReader source code is available under the unmodified Apache License 2.0 in
[`LICENSE`](../LICENSE). Public repository visibility is no longer the basis
for reuse permission; Apache-2.0 is the explicit project license.

## Distribution contract

The macOS packager places the project license, third-party summary, and every
available upstream license/NOTICE file for linked dependencies in
`OneReader.app/Contents/Resources/`. DMG and ZIP artifacts therefore carry the
same attribution payload as the app bundle. Settings -> **关于** also exposes
the Apache-2.0 license and the five locked third-party attributions directly in
the cross-platform app UI for macOS, iPhone, and iPad builds.

`release-manifest.json` records `license`, the SHA-256 of the project license,
and the SHA-256 of `THIRD_PARTY_NOTICES.md`. These values describe the exact
release commit and fail packaging when either source document is absent.

## Compatibility review

The locked runtime graph consists of five MIT, BSD-2-Clause, and
Apache-2.0-family packages (`GRDB.swift`, `ZIPFoundation`, `SwiftSoup`,
`swift-markdown`, and `swift-cmark`), all compatible with distributing
OneReader under Apache-2.0.
Every locked dependency includes an upstream license file copied verbatim into
the app bundle. The complete audited matrix is recorded in
[`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md).
