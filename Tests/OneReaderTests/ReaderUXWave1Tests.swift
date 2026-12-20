import Foundation
import WebKit
import XCTest
@testable import OneReader

@MainActor
final class ReaderUXWave1Tests: XCTestCase {
    func testReaderPreferencesDecodesLegacyFiveFieldPayloadWithoutResetting() throws {
        let legacyJSON = #"""
        {
          "fontSize": 21,
          "lineWidth": 640,
          "lineSpacing": 11,
          "theme": "dark",
          "pdfScale": 1.4
        }
        """#
        let decoded = try JSONDecoder().decode(ReaderPreferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.fontSize, 21)
        XCTAssertEqual(decoded.lineWidth, 640)
        XCTAssertEqual(decoded.lineSpacing, 11)
        XCTAssertEqual(decoded.theme, .dark)
        XCTAssertEqual(decoded.pdfScale, 1.4)
        XCTAssertEqual(decoded.fontFamily, .serif)
        XCTAssertEqual(decoded.defaultHighlightColor, .amber)

        let full = ReaderPreferences(
            fontSize: 19,
            lineWidth: 880,
            lineSpacing: 9,
            theme: .sepia,
            pdfScale: 1.25,
            fontFamily: .sansSerif,
            defaultHighlightColor: .sage
        )
        let roundTripped = try JSONDecoder().decode(ReaderPreferences.self, from: JSONEncoder().encode(full))
        XCTAssertEqual(roundTripped, full)
    }

    func testHighlightColorResolutionMapsLegacyYellowAndAllFiveColors() {
        XCTAssertEqual(HighlightColor.resolved(from: nil), .amber)
        XCTAssertEqual(HighlightColor.resolved(from: "yellow"), .amber)
        XCTAssertEqual(HighlightColor.resolved(from: "amber"), .amber)
        XCTAssertEqual(HighlightColor.resolved(from: "green"), .sage)
        XCTAssertEqual(HighlightColor.resolved(from: "sage"), .sage)
        XCTAssertEqual(HighlightColor.resolved(from: "blue"), .sky)
        XCTAssertEqual(HighlightColor.resolved(from: "sky"), .sky)
        XCTAssertEqual(HighlightColor.resolved(from: "pink"), .rose)
        XCTAssertEqual(HighlightColor.resolved(from: "rose"), .rose)
        XCTAssertEqual(HighlightColor.resolved(from: "purple"), .violet)
        XCTAssertEqual(HighlightColor.resolved(from: "violet"), .violet)
        XCTAssertEqual(HighlightColor.resolved(from: "unknown-future"), .amber)
    }

    func testLocatorConciseDescriptionRemovesEngineeringJargon() {
        let singleFileLine = Locator(
            sourceID: "s", snapshotID: "sn", adapterID: MarkdownAdapter.id,
            payload: ["startLine": "7"]
        )
        XCTAssertEqual(singleFileLine.conciseDescription, "第 7 行")

        let singleFileRange = Locator(
            sourceID: "s", snapshotID: "sn", adapterID: MarkdownAdapter.id,
            payload: ["startLine": "7", "endLine": "12"]
        )
        XCTAssertEqual(singleFileRange.conciseDescription, "第 7–12 行")

        let epubChapter = Locator(
            sourceID: "s", snapshotID: "sn", adapterID: "onereader.epub",
            payload: ["href": "OPS/xhtml/chapter-03.xhtml", "scrollFraction": "0.4"]
        )
        XCTAssertEqual(epubChapter.conciseDescription, "chapter-03 · 40%")

        let rawDOM = Locator(
            sourceID: "s", snapshotID: "sn", adapterID: "onereader.web",
            structuralPath: "body > div:nth-of-type(2) > p:nth-of-type(5)"
        )
        XCTAssertEqual(rawDOM.conciseDescription, "正文位置")

        let domWithScroll = Locator(
            sourceID: "s", snapshotID: "sn", adapterID: "onereader.web",
            payload: ["scrollFraction": "0.72"],
            structuralPath: "body > p:nth-of-type(3)"
        )
        XCTAssertEqual(domWithScroll.conciseDescription, "阅读进度 72%")

        let repoFile = Locator(
            sourceID: "s", snapshotID: "sn", adapterID: "onereader.code",
            payload: ["path": "Sources/App.swift", "startLine": "42"]
        )
        XCTAssertEqual(repoFile.conciseDescription, "Sources/App.swift · 第 42 行")
    }

    func testAddHighlightAndBookmarkDoNotOpenInspectorAndRecolorPersists() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Wave1Highlight-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("notes.md")
        try Data("# Sample\n\nAlpha line to highlight cleanly.\n".utf8).write(to: fileURL)
        let suite = "Wave1Highlight.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()
        model.importLocalURLs([fileURL], destination: .newSpace)
        try await waitUntil { model.isReadingWorkspaceOpen && model.presentationDocument != nil }
        model.isInspectorPresented = false

        let docLocator = try XCTUnwrap(model.presentationDocument?.locator)
        let selectionLocator = Locator(
            sourceID: docLocator.sourceID,
            snapshotID: docLocator.snapshotID,
            adapterID: docLocator.adapterID,
            payload: docLocator.payload,
            textQuote: TextQuote(prefix: "Alpha line to ", exact: "highlight", suffix: " cleanly.")
        )
        model.currentSelection = ReaderSelection(text: "highlight", locator: selectionLocator)
        model.addHighlight(color: .sky)
        XCTAssertFalse(model.isInspectorPresented)
        let highlight = try XCTUnwrap(model.annotations.first(where: { $0.kind == .highlight }))
        XCTAssertEqual(highlight.color, HighlightColor.sky.rawValue)
        XCTAssertEqual(model.preferences.defaultHighlightColor, .sky)

        let beforeClear = model.clearSelectionRequestID
        model.clearActiveSelection()
        XCTAssertNil(model.currentSelection)
        XCTAssertNotEqual(model.clearSelectionRequestID, beforeClear)

        model.updateAnnotationColor(highlight.id, color: .rose)
        XCTAssertEqual(model.annotations.first(where: { $0.id == highlight.id })?.color, HighlightColor.rose.rawValue)

        model.addBookmark()
        XCTAssertFalse(model.isInspectorPresented)

        model.addNote("Explicit note opens inspector")
        XCTAssertTrue(model.isInspectorPresented)
        model.closeReadingWorkspace()
    }

    func testSingleSourceSpaceSyncsFavoriteAndRename() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Wave1SingleSpace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("Original.md")
        try Data("# Original\n\nBody.\n".utf8).write(to: fileURL)
        let suite = "Wave1SingleSpace.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()
        model.importLocalURLs([fileURL], destination: .newSpace)
        try await waitUntil { model.spaces.count == 1 && model.sources.count == 1 }

        let spaceID = try XCTUnwrap(model.spaces.first?.id)
        let sourceID = try XCTUnwrap(model.sources.first?.id)
        model.toggleSpaceFavorite(spaceID)
        XCTAssertTrue(model.spaces.first?.isFavorite == true)
        XCTAssertTrue(model.source(id: sourceID)?.isFavorite == true)

        model.toggleSourceFavorite(sourceID)
        XCTAssertFalse(model.spaces.first?.isFavorite == true)
        XCTAssertFalse(model.source(id: sourceID)?.isFavorite == true)

        model.renameSource(sourceID, displayName: "Renamed Book")
        XCTAssertEqual(model.source(id: sourceID)?.displayName, "Renamed Book")
        XCTAssertEqual(model.spaces.first?.title, "Renamed Book")
        model.closeReadingWorkspace()
    }

    func testWebHighlightDisambiguatesRepeatedQuoteWithContextAndFailsClosedWithoutContext() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let delegate = NavigationWaiter()
        webView.navigationDelegate = delegate
        let html = "<html><body><p>First alpha target one.</p><p>Second beta target two.</p></body></html>"
        try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }

        let locator = Locator(sourceID: "s", snapshotID: "sn", adapterID: "onereader.web")
        let ambiguous = Annotation(
            id: "hl-ambiguous", spaceID: "sp", sourceID: "s", snapshotID: "sn", kind: .highlight,
            locator: Locator(sourceID: "s", snapshotID: "sn", adapterID: "onereader.web",
                             textQuote: TextQuote(prefix: nil, exact: "target", suffix: nil)),
            anchorState: .current, selectedText: "target", note: nil, color: "amber",
            createdAt: .now, updatedAt: .now
        )
        let contextual = Annotation(
            id: "hl-contextual", spaceID: "sp", sourceID: "s", snapshotID: "sn", kind: .highlight,
            locator: Locator(sourceID: "s", snapshotID: "sn", adapterID: "onereader.web",
                             textQuote: TextQuote(prefix: "Second beta ", exact: "target", suffix: " two.")),
            anchorState: .current, selectedText: "target", note: nil, color: "violet",
            createdAt: .now, updatedAt: .now
        )

        let script = InlineHighlightSupport.webHighlightJavaScript(
            for: [ambiguous, contextual],
            documentLocator: locator
        )
        let count = try await webView.evaluateJavaScript(script) as? Int
        XCTAssertEqual(count, 1)

        let ids = try await webView.evaluateJavaScript(
            "Array.from(document.querySelectorAll('mark[data-onereader-highlight]')).map(m => m.getAttribute('data-onereader-highlight-id') + ':' + m.getAttribute('data-onereader-highlight-color') + ':' + m.parentElement.textContent)"
        ) as? [String]
        XCTAssertEqual(ids, ["hl-contextual:violet:Second beta target two."])
    }

    func testBeginEditingAnnotationCancelsAndClearsAcrossWorkspaceTransition() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Wave1EditGuard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("doc.md")
        try Data("# Title\n\nHighlighted phrase here.\n".utf8).write(to: fileURL)
        let suite = "Wave1EditGuard.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()
        model.importLocalURLs([fileURL], destination: .newSpace)
        try await waitUntil { model.isReadingWorkspaceOpen && model.presentationDocument != nil }
        let docLocator = try XCTUnwrap(model.presentationDocument?.locator)
        model.currentSelection = ReaderSelection(text: "Highlighted phrase", locator: docLocator)
        model.addHighlight(color: .amber)
        let highlight = try XCTUnwrap(model.annotations.first(where: { $0.kind == .highlight }))

        // Start async load and immediately close the reader workspace.
        model.beginEditingAnnotation(highlight)
        model.closeReadingWorkspace()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(model.editingAnnotationEntry)

        // Reopen, let editor load complete, then close and confirm editor entry clears.
        let spaceID = try XCTUnwrap(model.spaces.first?.id)
        model.openSpace(spaceID)
        try await waitUntil { model.isReadingWorkspaceOpen && model.presentationDocument != nil }
        model.beginEditingAnnotation(highlight)
        try await waitUntil { model.editingAnnotationEntry?.id == highlight.id }
        model.closeReadingWorkspace()
        XCTAssertNil(model.editingAnnotationEntry)
    }

    func testWebHighlightSplitsTouchingAndOverlappingRangesPreservingColorsAndHitTargets() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let delegate = NavigationWaiter()
        webView.navigationDelegate = delegate
        let html = "<html><body><p>alpha beta gamma</p></body></html>"
        try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            webView.loadHTMLString(html, baseURL: nil)
        }

        let locator = Locator(sourceID: "s", snapshotID: "sn", adapterID: "onereader.web")
        let first = Annotation(
            id: "hl-first", spaceID: "sp", sourceID: "s", snapshotID: "sn", kind: .highlight,
            locator: Locator(sourceID: "s", snapshotID: "sn", adapterID: "onereader.web",
                             textQuote: TextQuote(prefix: nil, exact: "alpha beta", suffix: nil)),
            anchorState: .current, selectedText: "alpha beta", note: nil, color: "amber",
            createdAt: .now, updatedAt: .now
        )
        let second = Annotation(
            id: "hl-second", spaceID: "sp", sourceID: "s", snapshotID: "sn", kind: .highlight,
            locator: Locator(sourceID: "s", snapshotID: "sn", adapterID: "onereader.web",
                             textQuote: TextQuote(prefix: nil, exact: "beta gamma", suffix: nil)),
            anchorState: .current, selectedText: "beta gamma", note: nil, color: "sky",
            createdAt: .now.addingTimeInterval(1), updatedAt: .now.addingTimeInterval(1)
        )

        let script = InlineHighlightSupport.webHighlightJavaScript(
            for: [first, second],
            documentLocator: locator
        )
        let count = try await webView.evaluateJavaScript(script) as? Int
        XCTAssertEqual(count, 2)

        let marks = try await webView.evaluateJavaScript(
            "Array.from(document.querySelectorAll('mark[data-onereader-highlight]')).map(m => m.textContent + '|' + m.getAttribute('data-onereader-highlight-id') + '|' + m.getAttribute('data-onereader-highlight-color'))"
        ) as? [String]
        XCTAssertEqual(marks, [
            "alpha |hl-first|amber",
            "beta|hl-second hl-first|sky",
            " gamma|hl-second|sky",
        ])
    }

    func testSharedSourceInSingleSourceSpaceAllowsTogglingSpaceFavoriteIndependently() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Wave1SharedFav-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileA = root.appendingPathComponent("Shared.md")
        let fileB = root.appendingPathComponent("Other.md")
        try Data("# Shared\n".utf8).write(to: fileA)
        try Data("# Other\n".utf8).write(to: fileB)
        let suite = "Wave1SharedFav.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()
        let library = try XCTUnwrap(model.managedLibrary)
        let database = try XCTUnwrap(model.database)
        let importedA = try await library.importLocalSource(at: fileA)
        let importedB = try await library.importLocalSource(at: fileB)
        try database.attachSourceToSpace(sourceID: importedA.source.id, spaceID: importedB.space.id)
        try database.updateSourceFavorite(id: importedA.source.id, isFavorite: true)
        try model.reloadLibraryState(preservingSelection: false)

        // Space A contains only the shared favorited source; it must stay independently toggleable.
        XCTAssertFalse(model.isExclusiveSingleSource(importedA.source.id, in: importedA.space.id))
        XCTAssertFalse(model.isSpaceEffectivelyFavorite(importedA.space.id))

        model.toggleSpaceFavorite(importedA.space.id)
        XCTAssertTrue(model.isSpaceEffectivelyFavorite(importedA.space.id))
        XCTAssertTrue(model.source(id: importedA.source.id)?.isFavorite == true)

        model.toggleSpaceFavorite(importedA.space.id)
        XCTAssertFalse(model.isSpaceEffectivelyFavorite(importedA.space.id))
        XCTAssertTrue(model.source(id: importedA.source.id)?.isFavorite == true)
    }

    func testSyncPinnedModeUpdatesLiveDisplayedPositionWithoutOverwritingDurableProgress() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Wave1SyncPinnedDisplay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("sync-doc.md")
        try Data((1...20).map { "Line \($0) content." }.joined(separator: "\n").utf8).write(to: fileURL)
        let suite = "Wave1SyncPinnedDisplay.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()
        let library = try XCTUnwrap(model.managedLibrary)
        let database = try XCTUnwrap(model.database)
        let imported = try await library.importLocalSource(at: fileURL)
        try model.reloadLibraryState(preservingSelection: false)
        model.openSpace(imported.space.id, preferredSourceID: imported.source.id)
        try await waitUntil { model.isReadingWorkspaceOpen && model.presentationDocument != nil }
        model.flushReadingPosition()

        let baselineProgress = try database.fetchReadingProgress(spaceID: imported.space.id)
        let missingBlobSnapshot = SourceSnapshot(
            id: "snap-missing-v2",
            sourceID: imported.source.id,
            revision: "rev-v2",
            revisionKind: .contentDigest,
            digest: "digest-v2",
            observedAt: Date().addingTimeInterval(5),
            origin: nil,
            managedRelativePath: "Sources/ab/missing-v2/sync-doc.md",
            byteCount: 128
        )
        try database.commitSnapshotRefreshForTesting(missingBlobSnapshot)
        try model.reloadLibraryState(preservingSelection: true)
        model.reconcileOpenSourceAfterSync(
            previousOpenSnapshotID: imported.snapshot.id,
            newlyMaterializedSnapshotIDs: []
        )

        XCTAssertEqual(model.syncPinnedSnapshotID, imported.snapshot.id)
        XCTAssertFalse(model.isAnnotationPreview)

        let scrolledLocator = Locator(
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id,
            adapterID: MarkdownAdapter.id,
            payload: ["path": "sync-doc.md", "startLine": "9"]
        )
        model.updateReadingPosition(
            ReadingPositionUpdate(
                locator: scrolledLocator,
                progressFraction: 0.75,
                granularity: .text,
                displayLabel: "第 9 行 · 75%"
            )
        )
        XCTAssertEqual(model.currentPositionDescription, "第 9 行 · 75%")
        XCTAssertEqual(model.readingPositionDisplayState.positionDescription, "第 9 行 · 75%")

        model.flushReadingPosition()
        let afterProgress = try database.fetchReadingProgress(spaceID: imported.space.id)
        XCTAssertEqual(afterProgress.sourcePositions[imported.source.id], baselineProgress.sourcePositions[imported.source.id])
        model.closeReadingWorkspace()
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(10)
        while !predicate() {
            if Date.now > deadline { XCTFail("Timed out waiting for condition"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private final class NavigationWaiter: NSObject, WKNavigationDelegate {
    var continuation: CheckedContinuation<Void, Error>?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}
