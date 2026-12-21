# Third-party notices

OneReader is licensed under Apache-2.0. It incorporates or links against the
packages below. Their licenses apply to their own code and do not replace the
OneReader license.

The release packager copies the available upstream license and NOTICE files
into `OneReader.app/Contents/Resources/Licenses/`. Versions and revisions are
locked by `Package.resolved`.

| Package | Locked version | Upstream license |
| --- | --- | --- |
| GRDB.swift | 7.10.0 | MIT |
| ZIPFoundation | 0.9.20 | MIT |
| SwiftSoup | 2.13.9 | MIT |
| swift-markdown | 0.8.0 | Apache-2.0 with Runtime Library Exception |
| swift-cmark | 0.8.0 | BSD-2-Clause and MIT |

Every locked dependency ships an upstream license file copied verbatim into
`OneReader.app/Contents/Resources/Licenses/`. No unlinked transitive products
or local mirror shims remain in the SwiftPM graph.
