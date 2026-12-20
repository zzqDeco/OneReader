#if os(macOS)
import AppKit
import WebKit
#endif
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
import ZIPFoundation
@testable import OneReader

@MainActor
final class ReaderUXWave2Tests: XCTestCase {
    // MARK: - 1. EPUB 3 Nav & EPUB 2 NCX TOC + Book-Wide Progress

    func testEPUB3NavTOCHierarchyUnreferencedSpineAndBookWideProgress() async throws {
        let root = try makeTempDir("EPUB3TOC")
        defer { try? FileManager.default.removeItem(at: root) }

        let epubURL = root.appendingPathComponent("book3.epub")
        let container = """
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let opf = """
        <package version="3.0" xmlns="http://www.idpf.org/opf" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Book Three</dc:title></metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="cover" href="text/cover.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="cover"/>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
          </spine>
        </package>
        """
        let nav = """
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
          <body>
            <nav epub:type="toc">
              <ol>
                <li>
                  <a href="text/ch1.xhtml">第一章 导论</a>
                  <ol>
                    <li><a href="text/ch1.xhtml#sec1-1">1.1 背景</a></li>
                  </ol>
                </li>
                <li>
                  <span>第二部分</span>
                  <ol>
                    <li><a href="text/ch2.xhtml">第二章 深入</a></li>
                  </ol>
                </li>
              </ol>
            </nav>
          </body>
        </html>
        """
        let cover = "<html><head><title>封面</title></head><body><p>Cover</p></body></html>"
        let ch1 = """
        <html><head><title>Raw 1</title></head><body>
          <h1>Intro</h1>
          <p>\(String(repeating: "A", count: 100))</p>
          <h2 id="sec1-1">Background</h2>
          <p>See <a href="ch2.xhtml#target">next chapter</a>.</p>
        </body></html>
        """
        let ch2 = """
        <html><head><title>Raw 2</title></head><body>
          <h1 id="target">Deep Dive</h1>
          <p>\(String(repeating: "B", count: 300))</p>
        </body></html>
        """
        try writeArchive(to: epubURL, entries: [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", container),
            ("OEBPS/content.opf", opf),
            ("OEBPS/nav.xhtml", nav),
            ("OEBPS/text/cover.xhtml", cover),
            ("OEBPS/text/ch1.xhtml", ch1),
            ("OEBPS/text/ch2.xhtml", ch2),
        ])

        let context = try makeAdapterContext(fileURL: epubURL, root: root)
        let adapter = EPUBAdapter()
        let nodes = try await adapter.listContent(in: context, under: nil, limit: 50)

        XCTAssertEqual(nodes.map(\.title), ["封面", "第一章 导论", "1.1 背景", "第二章 深入"])
        XCTAssertEqual(nodes.map(\.depth), [0, 0, 1, 1])
        XCTAssertEqual(nodes[2].locator.payload["fragment"], "sec1-1")
        XCTAssertEqual(nodes[2].kind, .section)

        // ReaderContentNavigation highlights the fragment-specific TOC node accurately.
        XCTAssertEqual(ReaderContentNavigation.index(of: nodes[2].locator, in: nodes), 2)

        // Book-wide character-weighted progress across chapters while preserving chapter-local scrollFraction.
        let ch2Locator = nodes[3].locator
        let halfCh2 = WebReadingPositionCapture.update(
            for: ch2Locator,
            path: "body > p:nth-of-type(1)",
            quote: "BBBB",
            fraction: 0.5
        )
        XCTAssertEqual(halfCh2.locator.payload["scrollFraction"], "0.500000")
        let bookOffset = Double(try XCTUnwrap(ch2Locator.payload["bookCharOffset"]))!
        let itemLen = Double(try XCTUnwrap(ch2Locator.payload["itemCharLength"]))!
        let totalLen = Double(try XCTUnwrap(ch2Locator.payload["bookCharTotal"]))!
        let expectedBookFraction = (bookOffset + 0.5 * itemLen) / totalLen
        XCTAssertEqual(try XCTUnwrap(halfCh2.progressFraction), expectedBookFraction, accuracy: 0.001)
        XCTAssertGreaterThan(try XCTUnwrap(halfCh2.progressFraction), 0.5)
        XCTAssertTrue(halfCh2.displayLabel?.contains("全书") == true)

        // Intra-EPUB link rewritten to onereader-content:/...#target
        let ch1Doc = try await adapter.presentation(in: context, at: nodes[1].locator)
        let ch1HTML = try XCTUnwrap(ch1Doc.content)
        XCTAssertTrue(ch1HTML.contains("onereader-content:/OEBPS/text/ch2.xhtml#target"), ch1HTML)
    }

    func testEPUB2NCXTOCHierarchyAndCrossChapterLinkNavigation() async throws {
        let root = try makeTempDir("EPUB2NCX")
        defer { try? FileManager.default.removeItem(at: root) }

        let epubURL = root.appendingPathComponent("book2.epub")
        let container = """
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let opf = """
        <package version="2.0" xmlns="http://www.idpf.org/2007/opf" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Book Two</dc:title></metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="c1"/>
            <itemref idref="c2"/>
          </spine>
        </package>
        """
        let ncx = """
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="np1" playOrder="1">
              <navLabel><text>Part One</text></navLabel>
              <content src="c1.xhtml"/>
              <navPoint id="np1-1" playOrder="2">
                <navLabel><text>Section 1A</text></navLabel>
                <content src="c1.xhtml#s1a"/>
              </navPoint>
            </navPoint>
            <navPoint id="np2" playOrder="3">
              <navLabel><text>Part Two</text></navLabel>
              <content src="c2.xhtml"/>
            </navPoint>
          </navMap>
        </ncx>
        """
        let c1 = "<html><body><h1>One</h1><h2 id=\"s1a\">1A</h2><a href=\"c2.xhtml#anchor2\">Go Two</a></body></html>"
        let c2 = "<html><body><h1 id=\"anchor2\">Two</h1><p>Second chapter body.</p></body></html>"
        try writeArchive(to: epubURL, entries: [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", container),
            ("OPS/book.opf", opf),
            ("OPS/toc.ncx", ncx),
            ("OPS/c1.xhtml", c1),
            ("OPS/c2.xhtml", c2),
        ])

        let libraryRoot = root.appendingPathComponent("Library")
        let suite = "OneReaderTests.Wave2.EPUB2.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(
            libraryRootURL: libraryRoot,
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore()
        )
        try await waitUntil { model.isBootstrapComplete }
        model.importLocalURLs([epubURL], destination: .newSpace)
        try await waitUntil(timeout: .seconds(8)) {
            model.presentationDocument != nil && !model.contentNodes.isEmpty
        }

        XCTAssertEqual(model.contentNodes.map(\.title), ["Part One", "Section 1A", "Part Two"])
        XCTAssertEqual(model.contentNodes.map(\.depth), [0, 1, 0])

        let base = try XCTUnwrap(model.presentationDocument?.locator)
        let crossChapterURL = try XCTUnwrap(URL(string: "onereader-content:/OPS/c2.xhtml#anchor2"))
        let parsed = try XCTUnwrap(
            ControlledWebNavigationPolicy.internalSnapshotPath(
                for: crossChapterURL,
                snapshotID: base.snapshotID
            )
        )
        XCTAssertEqual(parsed.path, "OPS/c2.xhtml")
        XCTAssertEqual(parsed.fragment, "anchor2")

        model.openPresentationLink(crossChapterURL, from: base)
        try await waitUntil(timeout: .seconds(8)) {
            model.presentationDocument?.locator.payload["href"] == "OPS/c2.xhtml"
        }
        XCTAssertEqual(model.presentationDocument?.locator.payload["fragment"], "anchor2")
    }

    // MARK: - 2. Safe Presentation MathML & Static SVG in HTMLSanitizer

    func testHTMLSanitizerPreservesMathAndStaticSVGWhileStrippingActiveVectors() throws {
        let html = """
        <!doctype html>
        <html><body>
          <math display="block" onclick="alert(1)">
            <mfrac><mi>a</mi><mi>b</mi></mfrac>
            <maction actiontype="toggle"><mi>bad</mi></maction>
          </math>
          <svg viewBox="0 0 120 60" width="120" height="60" onload="evil()">
            <defs>
              <linearGradient id="g1" gradientUnits="userSpaceOnUse">
                <stop offset="0%" stop-color="#0F766E"/>
              </linearGradient>
            </defs>
            <rect x="0" y="0" width="120" height="60" fill="url(#g1)" onclick="steal()"/>
            <use href="#g1"/>
            <use href="https://evil.example/payload.svg#x"/>
            <use xlink:href="javascript:alert(1)"/>
            <foreignObject><div>hidden</div></foreignObject>
            <animate attributeName="x" from="0" to="10"/>
            <script>alert('xss')</script>
          </svg>
          <img src="data:image/svg+xml,<svg onload=alert(1)/>"/>
        </body></html>
        """
        let sanitized = try HTMLSanitizer.sanitize(html, baseURL: nil)
        let out = sanitized.documentHTML

        XCTAssertTrue(out.contains("<math"), out)
        XCTAssertTrue(out.contains("<mfrac>"), out)
        XCTAssertTrue(out.contains("<svg"), out)
        XCTAssertTrue(out.contains("viewBox=\"0 0 120 60\""), out)
        XCTAssertTrue(out.contains("<linearGradient"), out)
        XCTAssertTrue(out.contains("gradientUnits=\"userSpaceOnUse\""), out)
        XCTAssertTrue(out.contains("href=\"#g1\""), out)

        XCTAssertFalse(out.lowercased().contains("<script"), out)
        XCTAssertFalse(out.lowercased().contains("foreignobject"), out)
        XCTAssertFalse(out.lowercased().contains("<animate"), out)
        XCTAssertFalse(out.lowercased().contains("<maction"), out)
        XCTAssertFalse(out.lowercased().contains("onload"), out)
        XCTAssertFalse(out.lowercased().contains("onclick"), out)
        XCTAssertFalse(out.lowercased().contains("xlink:href"), out)
        XCTAssertFalse(out.contains("evil.example"), out)
        XCTAssertFalse(out.lowercased().contains("data:image/svg"), out)
    }

    func testHTMLSanitizerRejectsLinksThroughSymlinkedDirectories() throws {
        let root = try makeTempDir("HTMLSymlinkEscape")
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshotDir = root.appendingPathComponent("snapshot", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outsideDir.appendingPathComponent("secret.txt"))
        try FileManager.default.createSymbolicLink(
            at: snapshotDir.appendingPathComponent("alias"),
            withDestinationURL: outsideDir
        )
        let docURL = snapshotDir.appendingPathComponent("index.html")
        let html = #"<html><body><a href="alias/secret.txt">Escape</a><img src="alias/secret.txt"></body></html>"#
        try Data(html.utf8).write(to: docURL)

        let sanitized = try HTMLSanitizer.sanitize(
            html,
            baseURL: nil,
            managedDocumentURL: docURL,
            managedResourceRoot: snapshotDir
        )
        XCTAssertFalse(sanitized.documentHTML.contains("secret.txt"), sanitized.documentHTML)
        XCTAssertFalse(sanitized.documentHTML.contains("href="), sanitized.documentHTML)
        XCTAssertFalse(sanitized.documentHTML.contains("src="), sanitized.documentHTML)
    }

    func testOCRAdapterForwardsRequestedLimitToNativePDFFallbackSearch() async throws {
        let root = try makeTempDir("OCRNativeLimit")
        defer { try? FileManager.default.removeItem(at: root) }
        let pdfURL = root.appendingPathComponent("many.pdf")
        let pages = ["Scanned cover"] + (1...25).map { "Native token entry \($0)." }
        try writePDF(to: pdfURL, pages: pages)

        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))
        let library = try ManagedLibrary(
            database: database,
            storagePolicy: LibraryStoragePolicy(
                largeImportThreshold: .max,
                minimumFreeCapacity: 0,
                capacityProvider: { _ in .max }
            )
        )
        let imported = try await library.importLocalSource(at: pdfURL)
        let job = OCRJob(
            id: "job-ocr-limit",
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id,
            pageIndices: [0],
            settings: OCRSettings(),
            engineVersion: "apple-vision-test",
            completedPages: [],
            failedPages: [],
            state: .running,
            createdAt: .now,
            updatedAt: .now
        )
        try database.startOCRJob(job)
        let page0 = OCRPage(
            pageIndex: 0,
            inputDigest: imported.snapshot.digest,
            geometry: OCRGeometry(
                bounds: CGRect(x: 0, y: 0, width: 612, height: 792),
                pixelWidth: 612,
                pixelHeight: 792,
                transform: .identity
            ),
            spans: [
                OCRSpan(
                    id: "span-0",
                    text: "Recognized header",
                    confidence: 0.99,
                    bounds: OCRRectangle(CGRect(x: 40, y: 600, width: 200, height: 24)),
                    order: 0
                )
            ],
            usesNativeText: false
        )
        _ = try database.saveOCRPage(page0, jobID: job.id)
        _ = try XCTUnwrap(try database.finishOCRJob(job.id, state: .completed))

        let managedURL = try database.layout.url(
            forRelativePath: try XCTUnwrap(imported.snapshot.managedRelativePath)
        )
        let context = AdapterContext(
            source: imported.source,
            snapshot: imported.snapshot,
            managedURL: managedURL,
            contentRootURL: managedURL,
            derivedRootURL: database.layout.derivedURL,
            declaredMediaType: "application/pdf"
        )
        let hits = try await OCRAdapter(database: database).searchContent(
            in: context,
            query: "token",
            limit: 50
        )
        XCTAssertEqual(hits.count, 25)
    }

    // MARK: - 3. Multi-Match Search & In-Reader ⌘F Find Bar

    func testMultiMatchSearchInEPUBAndPDFIncludesContextAndDistinctIDs() async throws {
        let root = try makeTempDir("MultiMatch")
        defer { try? FileManager.default.removeItem(at: root) }

        // Multi-match EPUB
        let epubURL = root.appendingPathComponent("multi.epub")
        let container = """
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        let opf = """
        <package version="3.0" xmlns="http://www.idpf.org/2007/opf" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Multi</dc:title></metadata>
          <manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="c1"/></spine>
        </package>
        """
        let body = "<html><body><p>Alpha needle beta. Gamma needle delta. Epsilon needle zeta.</p></body></html>"
        try writeArchive(to: epubURL, entries: [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", container),
            ("content.opf", opf),
            ("c1.xhtml", body),
        ])
        let epubCtx = try makeAdapterContext(fileURL: epubURL, root: root)
        let epubHits = try await EPUBAdapter().searchContent(in: epubCtx, query: "needle", limit: 20)
        XCTAssertEqual(epubHits.count, 3)
        XCTAssertEqual(Set(epubHits.map(\.id)).count, 3)
        XCTAssertTrue(epubHits[0].locator.textQuote?.prefix?.contains("Alpha") == true)
        XCTAssertTrue(epubHits[1].locator.textQuote?.prefix?.contains("Gamma") == true)
        XCTAssertTrue(epubHits[2].locator.textQuote?.prefix?.contains("Epsilon") == true)

        // Multi-match PDF
        let pdfURL = root.appendingPathComponent("multi.pdf")
        try writePDF(to: pdfURL, pages: [
            "First token here and second token later on page one.",
            "Third token appears on page two.",
        ])
        let pdfCtx = try makeAdapterContext(fileURL: pdfURL, root: root)
        let pdfHits = try await PDFAdapter().searchContent(in: pdfCtx, query: "token", limit: 20)
        XCTAssertEqual(pdfHits.count, 3)
        XCTAssertEqual(Set(pdfHits.map(\.id)).count, 3)
        XCTAssertEqual(pdfHits[0].locator.pdfPageIndex, 0)
        XCTAssertEqual(pdfHits[1].locator.pdfPageIndex, 0)
        XCTAssertEqual(pdfHits[2].locator.pdfPageIndex, 1)
        XCTAssertNotNil(pdfHits[0].locator.payload["rect"])
        XCTAssertNotEqual(pdfHits[0].locator.payload["pageTextStartUTF16"], pdfHits[1].locator.payload["pageTextStartUTF16"])
    }

    func testInReaderFindBarNavigatesMatchesAndDismissesCleanly() async throws {
        let root = try makeTempDir("ReaderFind")
        defer { try? FileManager.default.removeItem(at: root) }

        let mdURL = root.appendingPathComponent("notes.md")
        try Data("# Guide\n\nAlpha keyword one.\n\nBeta keyword two.\n\nGamma keyword three.\n".utf8).write(to: mdURL)

        let suite = "OneReaderTests.Wave2.Find.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore()
        )
        try await waitUntil { model.isBootstrapComplete }
        model.importLocalURLs([mdURL], destination: .newSpace)
        try await waitUntil(timeout: .seconds(8)) {
            model.presentationDocument != nil && model.activePendingImportCount == 0
        }

        let tokenBeforeFind = model.currentPresentationToken
        model.presentReaderFind()
        XCTAssertTrue(model.isReaderFindPresented)
        model.readerFindQuery = "keyword"
        model.performReaderFind()
        try await waitUntil(timeout: .seconds(5)) {
            !model.isReaderFindSearching && model.readerFindMatches.count == 3
        }
        XCTAssertEqual(model.readerFindCurrentIndex, 0)
        XCTAssertEqual(model.currentPresentationToken, tokenBeforeFind)
        XCTAssertTrue(model.readerFindMatches[0].locator.textQuote?.prefix?.contains("Alpha") == true)
        XCTAssertTrue(model.currentPositionLocator?.textQuote?.prefix?.contains("Alpha") == true)

        model.selectNextReaderFindMatch()
        XCTAssertEqual(model.readerFindCurrentIndex, 1)
        XCTAssertEqual(model.currentPresentationToken, tokenBeforeFind)
        XCTAssertTrue(model.readerFindMatches[1].locator.textQuote?.prefix?.contains("Beta") == true)
        XCTAssertTrue(model.currentPositionLocator?.textQuote?.prefix?.contains("Beta") == true)

        model.selectPreviousReaderFindMatch()
        XCTAssertEqual(model.readerFindCurrentIndex, 0)

        model.selectPreviousReaderFindMatch()
        XCTAssertEqual(model.readerFindCurrentIndex, 2)
        XCTAssertTrue(model.currentPositionLocator?.textQuote?.prefix?.contains("Gamma") == true)

        // Editing the query and submitting before the 150ms debounce runs the new query instead of stepping stale results.
        model.readerFindQuery = "Gamma"
        model.scheduleReaderFind()
        XCTAssertTrue(model.readerFindMatches.isEmpty)
        model.submitReaderFind()
        try await waitUntil(timeout: .seconds(5)) {
            !model.isReaderFindSearching && model.readerFindMatches.count == 1
        }
        XCTAssertEqual(model.readerFindMatches[0].locator.textQuote?.exact, "Gamma")

        model.dismissReaderFind()
        XCTAssertFalse(model.isReaderFindPresented)
        XCTAssertTrue(model.readerFindMatches.isEmpty)
    }

    // MARK: - 4. Markdown Relative Links, HTML Fallback & Indented/Nested Code Mapping

    func testMarkdownRelativeLinksHTMLFallbackAndNestedCodeMapping() throws {
        let root = try makeTempDir("MarkdownLinks")
        defer { try? FileManager.default.removeItem(at: root) }
        let docsDir = root.appendingPathComponent("docs", isDirectory: true)
        let assetsDir = root.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        try Data("# Target\n".utf8).write(to: docsDir.appendingPathComponent("guide.md"))
        try writePNG(to: assetsDir.appendingPathComponent("diagram.png"))

        let source = """
        # Top

        Jump to [Guide](guide.md#intro) or [Diagram](../assets/diagram.png) or [Local](#top).

        Line one<br/>Line two

        <details><summary>Summary Text</summary><p>Hidden detail</p></details>

            let indented = 42
            let second = 99

        > ```swift
        > let nested = "ok"
        > ```
        """
        var renderer = NativeMarkdownRenderer(
            fontSize: 17,
            lineSpacing: 5,
            resourceRootURL: root,
            documentBaseURL: docsDir
        )
        let rendered = renderer.render(source)
        let renderedNS = rendered.string as NSString
        let sourceNS = source as NSString

        let guideRange = renderedNS.range(of: "Guide")
        let guideLink = try XCTUnwrap(rendered.attribute(.link, at: guideRange.location, effectiveRange: nil) as? URL)
        XCTAssertEqual(guideLink.absoluteString, "onereader-link://relative/docs/guide.md#intro")

        let diagramRange = renderedNS.range(of: "Diagram")
        let diagramLink = try XCTUnwrap(rendered.attribute(.link, at: diagramRange.location, effectiveRange: nil) as? URL)
        XCTAssertEqual(diagramLink.absoluteString, "onereader-link://relative/assets/diagram.png")

        let localRange = renderedNS.range(of: "Local")
        let localLink = try XCTUnwrap(rendered.attribute(.link, at: localRange.location, effectiveRange: nil) as? URL)
        XCTAssertEqual(localLink.absoluteString, "onereader-link://anchor/top")

        // <br/> renders a newline and HTMLBlock renders readable plain text while staying unmapped.
        XCTAssertTrue(rendered.string.contains("Line one\nLine two"), rendered.string)
        XCTAssertTrue(rendered.string.contains("Summary Text"), rendered.string)
        let summaryRange = renderedNS.range(of: "Summary Text")
        XCTAssertNil(MarkdownSourceMap.sourceRange(forRenderedRange: summaryRange, in: rendered))

        // Indented 4-space code block maps exactly to source range.
        let indentedRendered = renderedNS.range(of: "let indented = 42")
        let indentedSource = try XCTUnwrap(MarkdownSourceMap.sourceRange(forRenderedRange: indentedRendered, in: rendered))
        XCTAssertEqual(sourceNS.substring(with: indentedSource), "let indented = 42")

        // Blockquote-nested unindented fenced code block maps cleanly to source range.
        let nestedRendered = renderedNS.range(of: "let nested = \"ok\"")
        let nestedSource = try XCTUnwrap(MarkdownSourceMap.sourceRange(forRenderedRange: nestedRendered, in: rendered))
        XCTAssertEqual(sourceNS.substring(with: nestedSource), "let nested = \"ok\"")
    }

    // MARK: - 5. Directory Image Routing Without Polluting Outline

    func testDirectoryAdapterRoutesImagesToImageAdapterAndHidesFromDocumentOutline() async throws {
        let root = try makeTempDir("DirectoryImages")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let assets = repo.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try Data("# Repo\n\nSee [Cover](assets/cover.png).\n".utf8)
            .write(to: repo.appendingPathComponent("README.md"))
        try writePNG(to: assets.appendingPathComponent("cover.png"))

        XCTAssertEqual(DirectoryAdapter.childAdapterID(for: "assets/cover.png"), ImageAdapter.id)
        XCTAssertEqual(DirectoryAdapter.childAdapterID(for: "assets/photo.webp"), ImageAdapter.id)

        let libraryRoot = root.appendingPathComponent("Library")
        let suite = "OneReaderTests.Wave2.DirImg.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(
            libraryRootURL: libraryRoot,
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore()
        )
        try await waitUntil { model.isBootstrapComplete }
        model.importLocalURLs([repo], destination: .newSpace)
        try await waitUntil(timeout: .seconds(8)) {
            model.presentationDocument != nil && !model.contentNodes.isEmpty
        }

        // Repository outline excludes assets/cover.png while README stays visible.
        let outline = ReaderContentNavigation.outlineNodes(from: model.contentNodes)
        XCTAssertFalse(outline.contains { $0.locator.relativePath == "assets/cover.png" })
        XCTAssertTrue(outline.contains { $0.locator.relativePath == "README.md" })

        // Clicking Markdown relative link to assets/cover.png opens native image surface.
        let base = try XCTUnwrap(model.presentationDocument?.locator)
        let imageLink = try XCTUnwrap(URL(string: "onereader-link://relative/assets/cover.png"))
        model.openPresentationLink(imageLink, from: base)
        try await waitUntil(timeout: .seconds(8)) {
            model.presentationDocument?.surface == .nativeImage
        }
        XCTAssertEqual(model.presentationDocument?.title, "cover.png")
        XCTAssertEqual(model.presentationDocument?.locator.relativePath, "assets/cover.png")
    }

    func testDirectoryWithImagesBuildsFullTextIndexAndRoutesMultiFrameTIFFToQuickLook() async throws {
        let root = try makeTempDir("DirectoryImageIndexAndTIFF")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        let assets = repo.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try Data("# Indexable Guide\n\nContains searchable needle_alpha_token in prose.\n".utf8)
            .write(to: repo.appendingPathComponent("README.md"))
        try writePNG(to: assets.appendingPathComponent("single.png"))
        try writeMultiFrameTIFF(to: assets.appendingPathComponent("multi.tiff"), frames: 2)

        XCTAssertEqual(
            DirectoryAdapter.childAdapterID(for: "assets/single.png", rootURL: repo),
            ImageAdapter.id
        )
        XCTAssertEqual(
            DirectoryAdapter.childAdapterID(for: "assets/multi.tiff", rootURL: repo),
            QuickLookAdapter.id
        )
        XCTAssertEqual(
            DirectoryAdapter.childAdapterID(for: "assets/unknown.tiff"),
            QuickLookAdapter.id
        )

        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))
        let library = try ManagedLibrary(
            database: database,
            storagePolicy: LibraryStoragePolicy(
                largeImportThreshold: .max,
                minimumFreeCapacity: 0,
                capacityProvider: { _ in .max }
            )
        )
        let imported = try await library.importLocalSource(at: repo)
        let coordinator = AdapterCoordinator(database: database, registry: try AdapterRegistry.standard(database: database))
        let plan = try await coordinator.prepare(sourceID: imported.source.id, snapshotID: imported.snapshot.id)
        let nodes = try await coordinator.list(plan: plan, limit: 100)
        XCTAssertEqual(
            nodes.first { $0.locator.relativePath == "assets/single.png" }?.locator.adapterID,
            ImageAdapter.id
        )
        XCTAssertEqual(
            nodes.first { $0.locator.relativePath == "assets/multi.tiff" }?.locator.adapterID,
            QuickLookAdapter.id
        )

        // Indexing a directory containing images and multi-frame TIFFs must complete cleanly.
        try await coordinator.index(plan: plan)
        let hits = try await coordinator.search(plan: plan, query: "needle_alpha_token", limit: 10)
        XCTAssertFalse(hits.isEmpty)
        XCTAssertEqual(hits.first?.locator.relativePath, "README.md")
    }

    func testSameDocumentNavigationClearsOrRestartsInFlightFindWithoutStuckSpinner() async throws {
        let root = try makeTempDir("SameDocFindCancel")
        defer { try? FileManager.default.removeItem(at: root) }
        let mdURL = root.appendingPathComponent("long.md")
        let paragraphs = (1...200).map { "Section \($0) contains repeated_keyword_marker for testing." }
            .joined(separator: "\n\n")
        try Data("# Top\n\n\(paragraphs)\n\n## Tail\n\nEnd section.\n".utf8).write(to: mdURL)

        let suite = "OneReaderTests.Wave2.SameDocFind.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore()
        )
        try await waitUntil { model.isBootstrapComplete }
        model.importLocalURLs([mdURL], destination: .newSpace)
        try await waitUntil(timeout: .seconds(8)) {
            model.presentationDocument != nil && !model.contentNodes.isEmpty
        }

        model.presentReaderFind()
        model.readerFindQuery = "repeated_keyword_marker"
        model.performReaderFind()
        XCTAssertTrue(model.isReaderFindSearching)

        // Immediately jump to another heading within the same document while the find scan is in flight.
        let tailNode = try XCTUnwrap(model.contentNodes.first { $0.title == "Tail" })
        model.openNode(tailNode)

        try await waitUntil(timeout: .seconds(8)) {
            !model.isReaderFindSearching && model.readerFindMatches.count == 200
        }
        XCTAssertFalse(model.isReaderFindSearching)
    }

    // MARK: - 6. RemoteSourceImporter /tree/<ref> Resolution on Import & Refresh

    func testGitHubTreeRefResolvesRequestedBranchOnImportAndRefresh() async throws {
        let root = try makeTempDir("GitHubTreeRef")
        defer { try? FileManager.default.removeItem(at: root) }
        let archiveV1 = try makeGitHubArchive(root: root, name: "v1.zip", body: "# Release 1.0 v1")
        let archiveV2 = try makeGitHubArchive(root: root, name: "v2.zip", body: "# Release 1.0 v2")
        let commit1 = String(repeating: "1", count: 40)
        let commit2 = String(repeating: "2", count: 40)

        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))
        let library = try ManagedLibrary(
            database: database,
            storagePolicy: LibraryStoragePolicy(
                largeImportThreshold: .max,
                minimumFreeCapacity: 0,
                capacityProvider: { _ in .max }
            )
        )

        let coordinate = try RemoteSourceImporter.parseGitHubCoordinate(
            from: try XCTUnwrap(URL(string: "https://github.com/owner/repo/tree/release/1.0"))
        )
        XCTAssertEqual(coordinate.requestedRef, "release/1.0")

        let state = LockedBox((commit: commit1, archive: archiveV1, paths: [String]()))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wave2MockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        Wave2MockURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
            let snapshot = state.withLock { box -> (String, Data) in
                box.paths.append(path)
                return (box.commit, box.archive)
            }
            if url.host == "api.github.com", path == "/repos/owner/repo" {
                let data = Data(#"{"name":"repo","default_branch":"main"}"#.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, data)
            }
            if url.host == "api.github.com", path == "/repos/owner/repo/commits/release%2F1.0" {
                let data = Data("{\"sha\":\"\(snapshot.0)\"}".utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, data)
            }
            if url.host == "codeload.github.com", path == "/owner/repo/zip/\(snapshot.0)" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/zip"])!, snapshot.1)
            }
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { Wave2MockURLProtocol.handler = nil }

        let importer = RemoteSourceImporter(library: library, session: session, hostValidator: { _ in })
        let treeURL = try XCTUnwrap(URL(string: "https://github.com/owner/repo/tree/release/1.0"))
        let imported = try await importer.importGitHubRepository(from: treeURL)
        XCTAssertEqual(imported.snapshot.revision, commit1)

        // Refresh should also resolve commits/release%2F1.0 rather than falling back to default_branch.
        state.withLock { box in
            box.commit = commit2
            box.archive = archiveV2
        }
        let candidate = try await importer.stageRefresh(source: imported.source)
        XCTAssertEqual(candidate.snapshot.revision, commit2)
        try await library.discardRefreshCandidate(candidate)

        let requestedPaths = state.withLock { $0.paths }
        XCTAssertEqual(
            requestedPaths.filter { $0 == "/repos/owner/repo/commits/release%2F1.0" }.count,
            2
        )
        XCTAssertFalse(requestedPaths.contains("/repos/owner/repo/commits/main"))
    }

    // MARK: - 7. Preserved Inspector Drafts & No Uninvited AI on Import

    func testInspectorDraftsSurviveResizeAndImportDoesNotAutoLaunchAgent() async throws {
        let root = try makeTempDir("DraftsAndNoAutoAI")
        defer { try? FileManager.default.removeItem(at: root) }

        let libraryRoot = root.appendingPathComponent("Library")
        let database = try LibraryDatabase(rootURL: libraryRoot)
        let secrets = InMemoryProviderSecretStore()
        _ = await secrets.save(secret: "sk-wave2-test", reference: "wave2-key")
        let profile = ProviderProfile(
            id: "wave2-test-provider",
            displayName: "Wave2 Mock",
            kind: .openAIResponses,
            endpoint: URL(string: "https://api.openai.com/v1"),
            modelID: "mock-model",
            keychainReference: "wave2-key",
            isDefault: true
        )
        try database.saveProviderProfile(profile)

        let invocationCounter = LockedBox(0)
        let suite = "OneReaderTests.Wave2.NoAI.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(
            libraryRootURL: libraryRoot,
            defaults: defaults,
            secretStore: secrets,
            agentDriverFactory: CountingAgentDriverFactory(counter: invocationCounter)
        )
        try await waitUntil { model.isBootstrapComplete }

        let mdURL = root.appendingPathComponent("manual.md")
        try Data("# Manual\n\nCore reading must stay local.\n".utf8).write(to: mdURL)
        model.importLocalURLs([mdURL], destination: .newSpace)
        try await waitUntil(timeout: .seconds(8)) {
            model.presentationDocument != nil && model.activePendingImportCount == 0
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(invocationCounter.withLock { $0 }, 0, "Importing a file must not auto-invoke the AI agent")

        // Drafts persist on AppModel across inspector toggle and clear on workspace transition.
        model.inspectorNoteDraft = "Draft note content"
        model.inspectorQuestionDraft = "Draft question content"
        model.isInspectorPresented = false
        model.isInspectorPresented = true
        XCTAssertEqual(model.inspectorNoteDraft, "Draft note content")
        XCTAssertEqual(model.inspectorQuestionDraft, "Draft question content")

        model.closeReadingWorkspace()
        XCTAssertEqual(model.inspectorNoteDraft, "")
        XCTAssertEqual(model.inspectorQuestionDraft, "")
    }

    // MARK: - 8. Codex Review Regression Coverage (Directory HTML Multi-Match, Cross-File Markdown Fragment, Find Invalidation, Cross-Element Web Anchor)

    func testDirectoryHTMLMultiMatchFindInvalidatesOnSwitchAndMarkdownFragmentResolvesInTargetFile() async throws {
        let root = try makeTempDir("DirHTMLAndFragment")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try Data("# Home\n\nSee [Deep](guide.md#deep-section).\n".utf8)
            .write(to: repo.appendingPathComponent("README.md"))
        try Data("# Guide\n\nIntro paragraph.\n\n## Deep Section\n\nDetails here.\n".utf8)
            .write(to: repo.appendingPathComponent("guide.md"))
        try Data("<html><body><p>Alpha token one.</p><p>Beta token two.</p><p>Gamma token three.</p></body></html>".utf8)
            .write(to: repo.appendingPathComponent("page.html"))
        try Data("<html><body><h2 id=\"intro\">Intro</h2><p>Target HTML section.</p></body></html>".utf8)
            .write(to: repo.appendingPathComponent("other.html"))

        let suite = "OneReaderTests.Wave2.CodexFixes.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore()
        )
        try await waitUntil { model.isBootstrapComplete }
        model.importLocalURLs([repo], destination: .newSpace)
        try await waitUntil(timeout: .seconds(8)) {
            model.presentationDocument?.locator.relativePath == "README.md" && !model.contentNodes.isEmpty
        }

        // Cross-file Markdown link with fragment preserves fragment and resolves heading in guide.md.
        let readmeBase = try XCTUnwrap(model.presentationDocument?.locator)
        model.openPresentationLink(
            try XCTUnwrap(URL(string: "onereader-link://relative/guide.md#deep-section")),
            from: readmeBase
        )
        try await waitUntil(timeout: .seconds(8)) {
            model.presentationDocument?.locator.relativePath == "guide.md"
        }
        XCTAssertEqual(model.presentationDocument?.locator.textQuote?.exact, "Deep Section")

        // Open child HTML file in directory and verify multi-match find finds all 3 occurrences.
        let htmlNode = try XCTUnwrap(model.contentNodes.first { $0.locator.relativePath == "page.html" })
        model.openNode(htmlNode)
        try await waitUntil(timeout: .seconds(8)) {
            model.presentationDocument?.locator.relativePath == "page.html"
        }

        model.presentReaderFind()
        model.readerFindQuery = "token"
        model.performReaderFind()
        try await waitUntil(timeout: .seconds(5)) {
            !model.isReaderFindSearching && model.readerFindMatches.count == 3
        }
        XCTAssertTrue(model.readerFindMatches[1].locator.textQuote?.prefix?.contains("Beta") == true)

        // Local directory HTML link with #fragment preserves fragment even when absent from loaded contentNodes (>2,000 entry truncation).
        let htmlBase = try XCTUnwrap(model.presentationDocument?.locator)
        let htmlFragmentLink = try XCTUnwrap(
            URL(string: "onereader-content:/other.html#intro")
        )
        let synthesized = try XCTUnwrap(
            model.resolveControlledWebLink(htmlFragmentLink, from: htmlBase, listedNodes: [])
        )
        XCTAssertEqual(synthesized.relativePath, "other.html")
        XCTAssertEqual(synthesized.adapterID, HTMLAdapter.id)
        XCTAssertEqual(synthesized.payload["fragment"], "intro")

        model.openPresentationLink(htmlFragmentLink, from: htmlBase)
        try await waitUntil(timeout: .seconds(5)) {
            model.presentationDocument?.locator.relativePath == "other.html"
        }
        XCTAssertEqual(model.presentationDocument?.locator.payload["fragment"], "intro")

        // HTML reader find searches only visible <body> text and excludes <head><title>.
        let titleOnlyHTML = "<!doctype html><html><head><title>HeadOnlySecretTitle</title></head><body><p>Visible body prose</p></body></html>"
        let titleHits = try AppModel.findMatchesInHTML(
            query: "HeadOnlySecretTitle",
            html: titleOnlyHTML,
            baseLocator: htmlBase,
            title: "other.html",
            limit: 50
        )
        XCTAssertTrue(titleHits.isEmpty)
        let bodyHits = try AppModel.findMatchesInHTML(
            query: "Visible body",
            html: titleOnlyHTML,
            baseLocator: htmlBase,
            title: "other.html",
            limit: 50
        )
        XCTAssertEqual(bodyHits.count, 1)

        // Switching to another document in the same directory invalidates old find results.
        let readmeNode = try XCTUnwrap(model.contentNodes.first { $0.locator.relativePath == "README.md" })
        model.openNode(readmeNode)
        try await waitUntil(timeout: .seconds(5)) {
            model.presentationDocument?.locator.relativePath == "README.md"
        }
        XCTAssertTrue(model.readerFindMatches.isEmpty)
    }

    func testMarkdownFindSearchesRenderedTextAndExcludesRawLinkURLs() throws {
        let content = """
        # Title

        Read the [Visible Guide](https://hidden.example/secret-slug) and **bold** phrase.
        """
        let baseLocator = Locator(
            sourceID: "src-md",
            snapshotID: "snap-md",
            adapterID: MarkdownAdapter.id,
            payload: ["path": "doc.md"]
        )
        let hiddenHits = try AppModel.findMatchesInMarkdown(
            query: "secret-slug",
            content: content,
            baseLocator: baseLocator,
            title: "doc.md",
            limit: 50
        )
        XCTAssertTrue(hiddenHits.isEmpty, "Raw Markdown link destinations must not appear as rendered find hits")

        let labelHits = try AppModel.findMatchesInMarkdown(
            query: "Visible Guide",
            content: content,
            baseLocator: baseLocator,
            title: "doc.md",
            limit: 50
        )
        XCTAssertEqual(labelHits.count, 1)
        XCTAssertEqual(labelHits[0].locator.textQuote?.exact, "Visible Guide")
        XCTAssertNotNil(labelHits[0].locator.payload["startUTF16"])
        XCTAssertNotNil(labelHits[0].locator.payload["renderedStartUTF16"])

        let formattedHits = try AppModel.findMatchesInMarkdown(
            query: "bold phrase",
            content: content,
            baseLocator: baseLocator,
            title: "doc.md",
            limit: 50
        )
        XCTAssertEqual(formattedHits.count, 1)
        XCTAssertEqual(formattedHits[0].locator.textQuote?.exact, "bold phrase")
    }

    func testGitHubTreeSubdirectoryUnderNonDefaultBranchResolvesLongestValidRefPrefix() async throws {
        let root = try makeTempDir("GitHubBranchSubdir")
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try makeGitHubArchive(root: root, name: "feature.zip", body: "# Feature Docs")
        let featureCommit = String(repeating: "f", count: 40)

        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))
        let library = try ManagedLibrary(
            database: database,
            storagePolicy: LibraryStoragePolicy(
                largeImportThreshold: .max,
                minimumFreeCapacity: 0,
                capacityProvider: { _ in .max }
            )
        )

        let paths = LockedBox([String]())
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wave2MockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        Wave2MockURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
            paths.withLock { $0.append(path) }
            if url.host == "api.github.com", path == "/repos/owner/repo" {
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                    Data(#"{"name":"repo","default_branch":"main"}"#.utf8)
                )
            }
            if url.host == "api.github.com", path == "/repos/owner/repo/commits/feature" {
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                    Data("{\"sha\":\"\(featureCommit)\"}".utf8)
                )
            }
            if url.host == "codeload.github.com", path == "/owner/repo/zip/\(featureCommit)" {
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/zip"])!,
                    archive
                )
            }
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { Wave2MockURLProtocol.handler = nil }

        let importer = RemoteSourceImporter(library: library, session: session, hostValidator: { _ in })
        let subdirURL = try XCTUnwrap(URL(string: "https://github.com/owner/repo/tree/feature/docs"))
        let imported = try await importer.importGitHubRepository(from: subdirURL)
        XCTAssertEqual(imported.snapshot.revision, featureCommit)

        let requested = paths.withLock { $0 }
        XCTAssertTrue(requested.contains("/repos/owner/repo/commits/feature%2Fdocs"))
        XCTAssertTrue(requested.contains("/repos/owner/repo/commits/feature"))
        XCTAssertFalse(requested.contains("/repos/owner/repo/commits/main"))
    }

#if os(macOS)
    func testWebAnchorScriptMatchesAcrossBlockAndInlineElementBoundaries() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        let nav = Wave2WebNavProbe()
        webView.navigationDelegate = nav
        webView.loadHTMLString(
            "<html><body><p>alpha</p><p>beta</p><p>he<b>llo</b> world</p><p>line1<br>line2</p></body></html>",
            baseURL: nil
        )
        try await waitUntil(timeout: .seconds(5)) { nav.didFinish }

        let crossBlockLocator = Locator(
            sourceID: "s",
            snapshotID: "snap",
            adapterID: HTMLAdapter.id,
            textQuote: TextQuote(prefix: nil, exact: "alpha beta", suffix: nil)
        )
        _ = try await webView.evaluateJavaScript(ControlledWebPresentation.anchorScript(for: crossBlockLocator))
        let blockSelected = try await webView.evaluateJavaScript("window.getSelection().toString()") as? String
        XCTAssertEqual(
            blockSelected?.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " "),
            "alpha beta"
        )

        let inlineLocator = Locator(
            sourceID: "s",
            snapshotID: "snap",
            adapterID: HTMLAdapter.id,
            textQuote: TextQuote(prefix: nil, exact: "hello world", suffix: nil)
        )
        _ = try await webView.evaluateJavaScript(ControlledWebPresentation.anchorScript(for: inlineLocator))
        let inlineSelected = try await webView.evaluateJavaScript("window.getSelection().toString()") as? String
        XCTAssertEqual(inlineSelected, "hello world")

        let brLocator = Locator(
            sourceID: "s",
            snapshotID: "snap",
            adapterID: HTMLAdapter.id,
            textQuote: TextQuote(prefix: nil, exact: "line1 line2", suffix: nil)
        )
        _ = try await webView.evaluateJavaScript(ControlledWebPresentation.anchorScript(for: brLocator))
        let brSelected = try await webView.evaluateJavaScript("window.getSelection().toString()") as? String
        XCTAssertEqual(
            brSelected?.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " "),
            "line1 line2"
        )
    }
#endif

    // MARK: - Helpers

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-Wave2-\(name)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeAdapterContext(fileURL: URL, root: URL) throws -> AdapterContext {
        let data = try Data(contentsOf: fileURL)
        let digest = AdapterUtilities.sha256(data)
        let source = Source(
            id: "src-\(UUID().uuidString.lowercased())",
            displayName: fileURL.lastPathComponent,
            originKind: .localFile,
            originURL: fileURL,
            managedState: .ready,
            latestSnapshotID: "snap-1"
        )
        let snapshot = SourceSnapshot(
            id: "snap-1",
            sourceID: source.id,
            revision: digest,
            revisionKind: .contentDigest,
            digest: digest,
            observedAt: .now,
            origin: fileURL,
            managedRelativePath: fileURL.lastPathComponent,
            byteCount: Int64(data.count)
        )
        let derived = root.appendingPathComponent("Derived", isDirectory: true)
        try FileManager.default.createDirectory(at: derived, withIntermediateDirectories: true)
        return AdapterContext(
            source: source,
            snapshot: snapshot,
            managedURL: fileURL,
            contentRootURL: fileURL,
            derivedRootURL: derived,
            declaredMediaType: nil
        )
    }

    private func writeArchive(to url: URL, entries: [(String, String)]) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for (path, text) in entries {
            let bytes = Data(text.utf8)
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(bytes.count),
                compressionMethod: .none
            ) { position, size in
                bytes.subdata(in: Int(position)..<min(Int(position) + size, bytes.count))
            }
        }
    }

    private func makeGitHubArchive(root: URL, name: String, body: String) throws -> Data {
        let url = root.appendingPathComponent(name)
        try writeArchive(to: url, entries: [("repo-sha/README.md", body)])
        return try Data(contentsOf: url)
    }

    private func writePDF(to url: URL, pages: [String]) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            XCTFail("Failed to create CGContext for PDF fixture")
            return
        }
        for pageText in pages {
            context.beginPDFPage(nil)
#if os(macOS)
            let graphics = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            (pageText as NSString).draw(
                in: CGRect(x: 40, y: 600, width: 520, height: 140),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14)]
            )
            NSGraphicsContext.restoreGraphicsState()
#endif
            context.endPDFPage()
        }
        context.closePDF()
    }

    private func writePNG(to url: URL) throws {
#if os(macOS)
        let image = NSImage(size: NSSize(width: 24, height: 24))
        image.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 24, height: 24).fill()
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)
#endif
    }

    private func writeMultiFrameTIFF(to url: URL, frames: Int) throws {
#if os(macOS)
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.tiff.identifier as CFString,
            frames,
            nil
        ) else {
            XCTFail("Failed to create multi-frame TIFF destination")
            return
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        for index in 0..<frames {
            guard let context = CGContext(
                data: nil,
                width: 16,
                height: 16,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { continue }
            context.setFillColor(red: index == 0 ? 0.2 : 0.8, green: 0.4, blue: 0.6, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            if let image = context.makeImage() {
                CGImageDestinationAddImage(destination, image, nil)
            }
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
#endif
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertTrue(condition(), "Timed out waiting for condition")
    }
}

#if os(macOS)
@MainActor
private final class Wave2WebNavProbe: NSObject, WKNavigationDelegate {
    var didFinish = false
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        didFinish = true
    }
}
#endif

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private final class Wave2MockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handlerLock = NSLock()
    private nonisolated(unsafe) static var storage: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { handlerLock.withLock { storage } }
        set { handlerLock.withLock { storage = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private struct CountingAgentDriverFactory: ReadingAgentDriverFactory {
    let counter: LockedBox<Int>

    func makeDriver(context: AgentDriverContext) throws -> any ReadingAgentModelDriver {
        counter.withLock { $0 += 1 }
        return CountingAgentModelDriver(counter: counter)
    }
}

private struct CountingAgentModelDriver: ReadingAgentModelDriver {
    let counter: LockedBox<Int>

    func generate(
        _ request: AgentModelRequest,
        runtime: ReadingToolRuntime,
        previousTranscript: Data?
    ) async throws -> AgentModelResult {
        counter.withLock { $0 += 1 }
        throw CancellationError()
    }
}
