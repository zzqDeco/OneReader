#if os(macOS)
import AppKit
#endif
import CoreGraphics
import Foundation
import SwiftUI
import XCTest
@testable import OneReader

@MainActor
final class Wave6ArchitectureAndBilingualTests: XCTestCase {
    // MARK: - ContentBlobStore Actor

    func testContentBlobStoreStagesDeduplicatesSelfHealsAndPrunesOrphans() async throws {
        let root = temporaryRoot("BlobStore")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let layout = ApplicationSupportLayout(rootURL: root.appendingPathComponent("Library"))
        try layout.prepare()
        let store = ContentBlobStore(layout: layout)

        let inputURL = root.appendingPathComponent("chapter.md")
        let body = Data("# Chapter\n\nContent-addressed blob store verification.\n".utf8)
        try body.write(to: inputURL)
        let inspection = try LocalSourceInspector.inspect(inputURL)

        let first = try await store.stageAndCommitContent(
            sourceURL: inputURL,
            inspection: inspection,
            existingRelativePath: nil
        )
        XCTAssertTrue(first.createdContainer)
        XCTAssertFalse(first.reusedContent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.url.path))

        let relativePath = try layout.relativePath(for: first.url)
        let reusable = try await store.reusableManagedPath(relativePath, for: inspection)
        XCTAssertEqual(reusable, relativePath)

        let deduplicated = try await store.stageAndCommitContent(
            sourceURL: inputURL,
            inspection: inspection,
            existingRelativePath: reusable
        )
        XCTAssertFalse(deduplicated.createdContainer)
        XCTAssertTrue(deduplicated.reusedContent)
        XCTAssertEqual(deduplicated.url, first.url)

        // Corrupt managed bytes and verify ContentBlobStore detects and self-heals on re-stage.
        try Data("corrupted".utf8).write(to: first.url)
        let afterCorruption = try await store.reusableManagedPath(relativePath, for: inspection)
        XCTAssertNil(afterCorruption)
        let repaired = try await store.stageAndCommitContent(
            sourceURL: inputURL,
            inspection: inspection,
            existingRelativePath: nil
        )
        XCTAssertFalse(repaired.reusedContent)
        XCTAssertEqual(try Data(contentsOf: repaired.url), body)

        // Seed an orphan 64-hex container older than the retention window and verify pruning skips protected digests.
        let orphanDigest = String(repeating: "a", count: 64)
        let orphanDir = layout.sourcesURL
            .appendingPathComponent("aa", isDirectory: true)
            .appendingPathComponent(orphanDigest, isDirectory: true)
        try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        try Data("orphan".utf8).write(to: orphanDir.appendingPathComponent("payload"))
        let agedDate = Date.now.addingTimeInterval(-7_200)
        try FileManager.default.setAttributes(
            [.modificationDate: agedDate],
            ofItemAtPath: orphanDir.path
        )

        let pruned = try await store.pruneOrphanContainers(
            protectedDigests: [inspection.digest],
            now: .now,
            minimumContainerAge: 3_600
        )
        XCTAssertEqual(pruned, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: repaired.url.path))
    }

    func testContentBlobStoreStartupRecoveryRestoresActiveAndFinalizesRemoved() throws {
        let root = temporaryRoot("BlobStoreRecovery")
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = ApplicationSupportLayout(rootURL: root.appendingPathComponent("Library"))
        try layout.prepare()

        let activeContainer = layout.sourcesURL
            .appendingPathComponent("11", isDirectory: true)
            .appendingPathComponent(String(repeating: "1", count: 64), isDirectory: true)
        let removedContainer = layout.sourcesURL
            .appendingPathComponent("22", isDirectory: true)
            .appendingPathComponent(String(repeating: "2", count: 64), isDirectory: true)
        try FileManager.default.createDirectory(at: activeContainer, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: removedContainer, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: activeContainer.appendingPathComponent("payload"))
        try Data("drop".utf8).write(to: removedContainer.appendingPathComponent("payload"))

        _ = try RemovalRecoveryJournal.stage(
            sourceID: "source-active",
            originalURL: activeContainer,
            layout: layout,
            fileManager: .default
        )
        _ = try RemovalRecoveryJournal.stage(
            sourceID: "source-removed",
            originalURL: removedContainer,
            layout: layout,
            fileManager: .default
        )

        XCTAssertFalse(FileManager.default.fileExists(atPath: activeContainer.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: removedContainer.path))

        try ContentBlobStore.recoverAndCleanStartup(
            layout: layout,
            activeSourceIDs: ["source-active"],
            activeSnapshotIDs: [],
            fileManager: .default
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: activeContainer.appendingPathComponent("payload").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: removedContainer.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: layout.removalRecoveryURL.path).isEmpty)
    }

    // MARK: - Unified UI/Surfaces Helpers

    func testTextPresentationSupportDisambiguatesDuplicateQuotesAndBuildsSourceSelection() throws {
        let content = "Intro alpha target beta.\nMiddle gamma target delta.\n"
        let nsContent = content as NSString

        let quote = TextQuote(prefix: "gamma ", exact: "target", suffix: " delta")
        let matched = try XCTUnwrap(TextPresentationSupport.range(of: quote, in: nsContent))
        let secondOccurrence = nsContent.range(of: "target", options: .backwards)
        XCTAssertEqual(matched, secondOccurrence)

        let base = Locator(
            sourceID: "src-1",
            snapshotID: "snap-1",
            adapterID: PlainTextAdapter.id,
            payload: ["path": "notes.txt", "positionKind": "textViewport", "textViewportOffsetY": "12"]
        )
        let selection = try XCTUnwrap(TextPresentationSupport.makeSelection(
            renderedRange: matched,
            renderedValue: nsContent,
            baseLocator: base,
            kind: .text,
            sourceContent: content,
            attributedText: nil
        ))
        XCTAssertEqual(selection.text, "target")
        XCTAssertEqual(selection.locator.payload["startUTF16"], String(secondOccurrence.location))
        XCTAssertEqual(selection.locator.payload["endUTF16"], String(NSMaxRange(secondOccurrence)))
        XCTAssertEqual(selection.locator.payload["startLine"], "2")
        XCTAssertEqual(selection.locator.payload["endLine"], "2")
        XCTAssertNil(selection.locator.payload["positionKind"])
        XCTAssertNil(selection.locator.payload["textViewportOffsetY"])
        XCTAssertEqual(selection.locator.textQuote?.exact, "target")
        XCTAssertTrue(selection.locator.textQuote?.prefix?.hasSuffix("gamma ") == true)
        XCTAssertTrue(selection.locator.textQuote?.suffix?.hasPrefix(" delta") == true)
    }

    func testWebPresentationSupportStylesThemesAndEscapesScriptLiterals() {
        var sepiaPrefs = ReaderPreferences()
        sepiaPrefs.theme = .sepia
        sepiaPrefs.fontFamily = .serif
        sepiaPrefs.fontSize = 19

        let desktopHTML = ControlledWebPresentationSupport.styledHTML(
            "<html><head><title>Doc</title></head><body><p>Hello</p></body></html>",
            preferences: sepiaPrefs,
            colorScheme: .light,
            compactMetrics: false
        )
        XCTAssertTrue(desktopHTML.contains("#F4EDDC"))
        XCTAssertTrue(desktopHTML.contains("padding: 42px 40px 96px"))
        XCTAssertTrue(desktopHTML.contains("width: 100%; border-collapse: collapse"))

        let compactHTML = ControlledWebPresentationSupport.styledHTML(
            "<p>Hello</p>",
            preferences: sepiaPrefs,
            colorScheme: .dark,
            compactMetrics: true
        )
        XCTAssertTrue(compactHTML.contains("#161719"))
        XCTAssertTrue(compactHTML.contains("padding: 28px 22px 80px"))
        XCTAssertTrue(compactHTML.contains("display: block; max-width: 100%; overflow-x: auto"))

        let dangerous = "line\u{2028}sep\u{2029}</script><img onerror=alert(1)>"
        let escaped = ControlledWebPresentationSupport.javaScriptLiteral(dangerous)
        XCTAssertFalse(escaped.contains("\u{2028}"))
        XCTAssertFalse(escaped.contains("\u{2029}"))
        XCTAssertFalse(escaped.contains("</script>"))
        XCTAssertTrue(escaped.contains("\\u2028"))
        XCTAssertTrue(escaped.contains("\\u2029"))
        XCTAssertTrue(escaped.contains("\\u003c"))
        XCTAssertTrue(escaped.contains("\\u003e"))
        XCTAssertEqual(ControlledWebPresentationSupport.javaScriptLiteral(nil), "null")
    }

    func testImageViewportAnchorRestoresCrossPlatformTopEdgeParity() {
        let base = Locator(sourceID: "img-src", snapshotID: "img-snap", adapterID: ImageAdapter.id)
        let canvas = CGSize(width: 1200, height: 1000)
        let macViewport = CGSize(width: 600, height: 400)
        let iosViewport = CGSize(width: 390, height: 600)

        // Captured on macOS (unflipped): visible minY = 450, maxY = 850 -> top reading edge is 15% from top (anchorY = 0.85).
        let macCaptured = ImageViewportAnchor.locator(
            base: base,
            scale: 1.0,
            x: 0.1,
            y: 0.45,
            readingPoint: CGPoint(x: 0.1, y: 0.85)
        )
        let restoredOnMac = ImageViewportAnchor.restoredScrollOrigin(
            for: macCaptured,
            canvasSize: canvas,
            viewportSize: macViewport,
            isFlipped: false,
            initializeViewport: true,
            currentOrigin: .zero
        )
        XCTAssertEqual(restoredOnMac.x, 120, accuracy: 0.001)
        XCTAssertEqual(restoredOnMac.y, 450, accuracy: 0.001)

        // Synced to iOS (flipped): top reading edge must be 15% from top -> contentOffset.y = 150.
        let restoredOnIOS = ImageViewportAnchor.restoredScrollOrigin(
            for: macCaptured,
            canvasSize: canvas,
            viewportSize: iosViewport,
            isFlipped: true,
            initializeViewport: true,
            currentOrigin: .zero
        )
        XCTAssertEqual(restoredOnIOS.x, 120, accuracy: 0.001)
        XCTAssertEqual(restoredOnIOS.y, 150, accuracy: 0.001)

        // Captured on iOS (flipped): contentOffset.y = 200 -> top reading edge is 20% from top (anchorY = 0.80).
        let iosCaptured = ImageViewportAnchor.locator(
            base: base,
            scale: 1.0,
            x: 0.05,
            y: 0.20,
            readingPoint: CGPoint(x: 0.05, y: 0.80)
        )
        let syncedBackToMac = ImageViewportAnchor.restoredScrollOrigin(
            for: iosCaptured,
            canvasSize: canvas,
            viewportSize: macViewport,
            isFlipped: false,
            initializeViewport: true,
            currentOrigin: .zero
        )
        // macOS visible.maxY = 400 + 400 = 800 -> 20% from top of 1000px image!
        XCTAssertEqual(syncedBackToMac.y, 400, accuracy: 0.001)

        // Legacy locator without imageAnchorY keeps platform-native imageY fallback.
        let legacy = ImageViewportAnchor.locator(base: base, scale: 1.0, x: 0.2, y: 0.25)
        let legacyMac = ImageViewportAnchor.restoredScrollOrigin(
            for: legacy,
            canvasSize: CGSize(width: 1200, height: 900),
            viewportSize: CGSize(width: 400, height: 300),
            isFlipped: false,
            initializeViewport: true,
            currentOrigin: .zero
        )
        XCTAssertEqual(legacyMac.x, 240, accuracy: 0.001)
        XCTAssertEqual(legacyMac.y, 225, accuracy: 0.001)
    }

    // MARK: - Bilingual Reading Launch (#25)

    func testBilingualEntrypointsGateCodeAndQuickLookSurfaces() async throws {
        let root = temporaryRoot("BilingualCapability")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let mdFile = root.appendingPathComponent("prose.md")
        try Data("# Prose\n\nParagraph for bilingual translation.\n".utf8).write(to: mdFile)
        let swiftFile = root.appendingPathComponent("sample.swift")
        try Data("struct Demo { let value = 42 }\n".utf8).write(to: swiftFile)

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "Wave6Cap.\(UUID().uuidString)"))
        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()

        model.importLocalURLs([mdFile])
        try await waitUntil { model.presentationDocument?.surface == .nativeMarkdown }
        XCTAssertTrue(model.isBilingualReadingAvailable)
        XCTAssertTrue(model.canTranslateCurrentPresentation)
        XCTAssertTrue(model.availableInspectorTabs.contains(.translation))

        model.importLocalURLs([swiftFile])
        try await waitUntil { model.presentationDocument?.surface == .nativeCode }
        XCTAssertTrue(model.isBilingualReadingAvailable)
        XCTAssertFalse(model.canTranslateCurrentPresentation)
        XCTAssertTrue(model.availableInspectorTabs.contains(.translation))

        // Opening bilingual on a code view opens the Inspector tab cleanly without preparing segments.
        model.openBilingualReading(useSelection: false)
        XCTAssertEqual(model.inspectorTab, .translation)
        XCTAssertTrue(model.isInspectorPresented)
        XCTAssertTrue(model.bilingualReading.rows.isEmpty)
    }

    func testBilingualSelectionDisclosureOfflineCacheAndReturnToOriginal() async throws {
        let root = temporaryRoot("BilingualEndToEnd")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let mdFile = root.appendingPathComponent("essay.md")
        let markdown = "# Essay\n\nFirst paragraph with `code_token`.\n\nSecond paragraph for selection.\n"
        try Data(markdown.utf8).write(to: mdFile)

        let trace = Wave6TranslationTrace()
        let secrets = InMemoryProviderSecretStore()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "Wave6Bilingual.\(UUID().uuidString)"))
        let libraryRoot = root.appendingPathComponent("Library")
        let model = AppModel(
            libraryRootURL: libraryRoot,
            defaults: defaults,
            secretStore: secrets,
            agentDriverFactory: Wave6FakeTranslationFactory(trace: trace),
            automaticBootstrap: false
        )
        await model.bootstrap()

        let remoteProfile = ProviderProfile(
            displayName: "Remote Translator",
            kind: .openAIResponses,
            endpoint: URL(string: "https://example.invalid/v1"),
            modelID: "gpt-test",
            isDefault: true
        )
        model.saveProviderProfile(remoteProfile, secret: "sk-test-secret")
        try await waitUntil { model.providerProfiles.contains { $0.id == remoteProfile.id } }
        XCTAssertEqual(model.bilingualReading.settings?.providerProfileID, remoteProfile.id)
        let initialTraceCount = await trace.count
        XCTAssertEqual(initialTraceCount, 0)

        model.importLocalURLs([mdFile])
        try await waitUntil { model.presentationDocument?.surface == .nativeMarkdown }
        let docLocator = try XCTUnwrap(model.presentationDocument?.locator)

        // Selection flow: "译此段" opens bilingual tab and extracts ONLY the selected paragraph without calling model.
        let selectedText = "Second paragraph for selection."
        let range = (markdown as NSString).range(of: selectedText)
        let selectionLocator = Locator(
            sourceID: docLocator.sourceID,
            snapshotID: docLocator.snapshotID,
            adapterID: docLocator.adapterID,
            payload: [
                "path": docLocator.payload["path"] ?? "essay.md",
                "startUTF16": String(range.location),
                "endUTF16": String(NSMaxRange(range)),
            ],
            structuralPath: docLocator.structuralPath,
            textQuote: TextQuote(prefix: nil, exact: selectedText, suffix: nil),
            fingerprint: AdapterUtilities.sha256(selectedText)
        )
        model.currentSelection = ReaderSelection(text: selectedText, locator: selectionLocator)
        model.openBilingualReading(useSelection: true)
        try await waitUntil { !model.bilingualReading.isBusy && model.bilingualReading.rows.count == 1 }
        XCTAssertEqual(model.inspectorTab, .translation)
        XCTAssertTrue(model.isInspectorPresented)
        XCTAssertEqual(model.bilingualReading.rows[0].segment.originalText, selectedText)
        let preparedTraceCount = await trace.count
        XCTAssertEqual(preparedTraceCount, 0)

        // Remote provider must stop for explicit privacy disclosure before any model call.
        model.bilingualReading.translate()
        try await waitUntil { !model.bilingualReading.isBusy && model.bilingualReading.pendingDisclosureRunID != nil }
        let disclosureTraceCount = await trace.count
        XCTAssertEqual(disclosureTraceCount, 0)

        // Confirm disclosure -> translates once and commits to v13 cache.
        model.bilingualReading.confirmRemoteDisclosure()
        try await waitUntil { !model.bilingualReading.isBusy && model.bilingualReading.completedCount == 1 }
        let confirmedTraceCount = await trace.count
        XCTAssertEqual(confirmedTraceCount, 1)
        XCTAssertEqual(model.bilingualReading.rows[0].cached?.translatedText, "译文 " + selectedText)

        // Return to original for annotation preserves the original source Locator.
        let segment = model.bilingualReading.rows[0].segment
        model.returnToBilingualOriginal(segment, prepareAnnotation: true)
        XCTAssertEqual(model.inspectorTab, .annotations)
        XCTAssertEqual(model.currentSelection?.locator, segment.locator)
        XCTAssertEqual(model.currentSelection?.text, selectedText)

        // Offline reload in a fresh AppModel instance serves the cached translation with zero model calls.
        let offlineTrace = Wave6TranslationTrace()
        let reopened = AppModel(
            libraryRootURL: libraryRoot,
            defaults: defaults,
            secretStore: secrets,
            agentDriverFactory: Wave6FakeTranslationFactory(trace: offlineTrace),
            automaticBootstrap: false
        )
        await reopened.bootstrap()
        let spaceID = try XCTUnwrap(reopened.spaces.first?.id)
        reopened.openSpace(spaceID)
        try await waitUntil { reopened.presentationDocument?.surface == .nativeMarkdown }
        reopened.currentSelection = ReaderSelection(text: selectedText, locator: selectionLocator)
        reopened.openBilingualReading(useSelection: true)
        try await waitUntil { !reopened.bilingualReading.isBusy && reopened.bilingualReading.rows.count == 1 }
        XCTAssertEqual(reopened.bilingualReading.completedCount, 1)
        XCTAssertEqual(reopened.bilingualReading.rows[0].cached?.translatedText, "译文 " + selectedText)
        let offlineTraceCount = await offlineTrace.count
        XCTAssertEqual(offlineTraceCount, 0)
    }

    // MARK: - Wave 6 Review Regressions (P1 & P2)

    func testManagedLibraryConcurrentDuplicateImportAndRollbackPreservesCommittedBlob() async throws {
        let root = temporaryRoot("ManagedLibrarySerialization")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))
        let fileA = root.appendingPathComponent("shared-a.md")
        let fileB = root.appendingPathComponent("shared-b.md")
        let sharedBytes = Data("# Shared\n\nIdentical content digest for concurrency check.\n".utf8)
        try sharedBytes.write(to: fileA)
        try sharedBytes.write(to: fileB)

        // Library 1 commits the shared blob normally.
        let policyOK = LibraryStoragePolicy(
            largeImportThreshold: .max,
            minimumFreeCapacity: 0,
            capacityProvider: { _ in 100_000_000 }
        )
        let library = try ManagedLibrary(database: database, storagePolicy: policyOK)
        async let firstImport = library.importLocalSource(at: fileA)
        async let secondImport = library.importLocalSource(at: fileB)
        let (first, second) = try await (firstImport, secondImport)
        XCTAssertEqual(first.managedURL, second.managedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.managedURL.path))

        // Library 2 fails post-stage capacity check on the exact same digest; committed blob must survive.
        let calls = Wave6CallCounter()
        let failingPostStagePolicy = LibraryStoragePolicy(
            largeImportThreshold: .max,
            minimumFreeCapacity: 1_000,
            capacityProvider: { _ in
                calls.next() == 1 ? 100_000 : 100
            }
        )
        let constrainedLibrary = try ManagedLibrary(
            database: database,
            storagePolicy: failingPostStagePolicy
        )
        do {
            _ = try await constrainedLibrary.importLocalSource(at: fileA)
            XCTFail("Expected post-stage capacity failure")
        } catch LibraryStorageError.insufficientFreeSpace {
            // Expected rollback path.
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.managedURL.path))
        XCTAssertEqual(try Data(contentsOf: first.managedURL), sharedBytes)
    }

    func testOpenProviderSettingsDefersSheetUntilCompactInspectorDismisses() async throws {
        let root = temporaryRoot("CompactSettingsHandoff")
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "Wave6Compact.\(UUID().uuidString)"))
        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()

        // Compact iPhone: dismiss inspector sheet first, then present settings in onDismiss.
        model.isInspectorPresented = true
        model.isSettingsSheetPresented = false
        model.openProviderSettings(dismissingCompactInspector: true)
        XCTAssertEqual(model.selectedSettingsTab, .provider)
        XCTAssertFalse(model.isInspectorPresented)
        XCTAssertFalse(model.isSettingsSheetPresented)
        XCTAssertTrue(model.pendingSettingsAfterInspectorDismiss)

        model.completeCompactInspectorDismissal()
        XCTAssertFalse(model.pendingSettingsAfterInspectorDismiss)
        XCTAssertTrue(model.isSettingsSheetPresented)

        // Non-compact / already dismissed: opens settings sheet directly.
        model.isSettingsSheetPresented = false
        model.isInspectorPresented = true
        model.openProviderSettings(dismissingCompactInspector: false)
        XCTAssertTrue(model.isInspectorPresented)
        XCTAssertTrue(model.isSettingsSheetPresented)
        XCTAssertFalse(model.pendingSettingsAfterInspectorDismiss)
    }

    func testBilingualLifecycleResetsOnWorkspaceCloseAndSurfaceSwitchWhilePreservingSettings() async throws {
        let root = temporaryRoot("BilingualLifecycle")
        defer { try? FileManager.default.removeItem(at: root) }
        let repoDir = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try Data("# Guide\n\nReadable documentation paragraph.\n".utf8)
            .write(to: repoDir.appendingPathComponent("README.md"))
        try Data("struct Sample { let count = 1 }\n".utf8)
            .write(to: repoDir.appendingPathComponent("code.swift"))

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "Wave6Lifecycle.\(UUID().uuidString)"))
        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()

        let profile = ProviderProfile(
            displayName: "Configured Provider",
            kind: .openAIResponses,
            endpoint: URL(string: "https://example.invalid/v1"),
            modelID: "gpt-test",
            isDefault: true
        )
        model.saveProviderProfile(profile, secret: "sk-lifecycle-secret")
        try await waitUntil { model.providerProfiles.contains { $0.id == profile.id } }

        model.importLocalURLs([repoDir])
        try await waitUntil { model.presentationDocument?.surface == .nativeMarkdown }
        XCTAssertEqual(model.bilingualReading.settings?.providerProfileID, profile.id)

        model.openBilingualReading(useSelection: false)
        try await waitUntil { !model.bilingualReading.isBusy && !model.bilingualReading.rows.isEmpty }

        // Navigate within the same directory Source from README.md to code.swift (.nativeCode).
        let codeNode = try XCTUnwrap(
            model.contentNodes.first { $0.locator.relativePath == "code.swift" }
        )
        model.openNode(codeNode)
        try await waitUntil { model.presentationDocument?.surface == .nativeCode }
        XCTAssertFalse(model.canTranslateCurrentPresentation)
        XCTAssertTrue(model.bilingualReading.rows.isEmpty)
        XCTAssertEqual(model.bilingualReading.settings?.providerProfileID, profile.id)

        // Navigate back to README.md, load rows, then close workspace -> bilingual session resets cleanly.
        let readmeNode = try XCTUnwrap(
            model.contentNodes.first { $0.locator.relativePath == "README.md" }
        )
        model.openNode(readmeNode)
        try await waitUntil { model.presentationDocument?.surface == .nativeMarkdown }
        model.openBilingualReading(useSelection: false)
        try await waitUntil { !model.bilingualReading.isBusy && !model.bilingualReading.rows.isEmpty }

        model.closeReadingWorkspace()
        XCTAssertTrue(model.bilingualReading.rows.isEmpty)
        XCTAssertFalse(model.bilingualReading.hasActiveSession)
        XCTAssertEqual(model.bilingualReading.settings?.providerProfileID, profile.id)
    }

    func testWorkspaceInspectorWidensForBilingualTranslationOnWideCanvases() {
        XCTAssertEqual(
            WorkspaceView.inspectorColumnWidth(for: 1200, tab: .translation),
            540
        )
        XCTAssertGreaterThanOrEqual(
            WorkspaceView.inspectorColumnWidth(for: 1100, tab: .translation),
            481
        )
        XCTAssertEqual(
            WorkspaceView.inspectorColumnWidth(for: 1200, tab: .annotations),
            338
        )
        XCTAssertEqual(
            WorkspaceView.inspectorColumnWidth(for: 800, tab: .translation),
            338
        )
    }

    func testImageViewportAnchorMalformedAnchorFallsBackToImageYAndRespectsInsets() {
        let malformed = Locator(
            sourceID: "img-src",
            snapshotID: "img-snap",
            adapterID: ImageAdapter.id,
            payload: [
                "imageX": "0.25",
                "imageY": "0.30",
                "imageAnchorX": "",
                "imageAnchorY": "not-a-number",
            ]
        )
        let origin = ImageViewportAnchor.restoredScrollOrigin(
            for: malformed,
            canvasSize: CGSize(width: 1000, height: 1000),
            viewportSize: CGSize(width: 400, height: 400),
            isFlipped: true,
            initializeViewport: true,
            currentOrigin: .zero
        )
        XCTAssertEqual(origin.x, 250, accuracy: 0.001)
        XCTAssertEqual(origin.y, 300, accuracy: 0.001)

        // Bottom edge with bottom safe-area / bar inset allows scrolling past canvas - viewport up to +bottom inset.
        let bottomAnchor = Locator(
            sourceID: "img-src",
            snapshotID: "img-snap",
            adapterID: ImageAdapter.id,
            payload: ["imageX": "0.0", "imageY": "0.95"]
        )
        let insetOrigin = ImageViewportAnchor.restoredScrollOrigin(
            for: bottomAnchor,
            canvasSize: CGSize(width: 1000, height: 1000),
            viewportSize: CGSize(width: 400, height: 400),
            isFlipped: true,
            initializeViewport: true,
            currentOrigin: .zero,
            contentInsets: EdgeInsets(top: 64, leading: 0, bottom: 48, trailing: 0)
        )
        XCTAssertEqual(insetOrigin.y, 648, accuracy: 0.001)
    }

#if os(macOS)
    func testHostingViewDeallocationWithDirtyTextScrollDefersPositionWithoutExclusivityTrap() async throws {
        let root = temporaryRoot("MacDismantleExclusivity")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let paragraphs = (1...80).map { "Paragraph \($0): Verifying safe dismantle deferral without GraphHost exclusivity conflicts." }
        let mdFile = root.appendingPathComponent("long.md")
        try Data(paragraphs.joined(separator: "\n\n").utf8).write(to: mdFile)

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "Wave6Dismantle.\(UUID().uuidString)"))
        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()
        model.importLocalURLs([mdFile])
        try await waitUntil { model.presentationDocument?.surface == .nativeMarkdown }

        let targetID = UUID()
        model.activateReadingPositionCaptureTarget(targetID)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        var host: NSHostingView<AnyView>? = NSHostingView(
            rootView: AnyView(
                ReaderSurfaceView()
                    .environment(\.readingPositionCaptureTargetID, targetID)
                    .environmentObject(model)
            )
        )
        window.contentView = host
        host?.frame = window.contentLayoutRect
        host?.needsLayout = true
        host?.layoutSubtreeIfNeeded()

        func findTextView(in view: NSView?) -> NSTextView? {
            guard let view else { return nil }
            if let tv = view as? NSTextView { return tv }
            for sub in view.subviews {
                if let found = findTextView(in: sub) { return found }
            }
            return nil
        }

        try await waitUntil {
            guard let tv = findTextView(in: host) else { return false }
            return !tv.string.isEmpty && tv.bounds.height > 100
        }
        // Let initial anchor settle so dismantle runs with !textView.isApplyingAnchor.
        try await Task.sleep(for: .milliseconds(100))

        let textView = try XCTUnwrap(findTextView(in: host))
        textView.scroll(NSPoint(x: 0, y: 360))
        let beforeDismantleOffset = model.currentPositionLocator?.payload["startUTF16"]

        // Dismantle NSHostingView synchronously while scroll position is dirty -> GraphHost.invalidate()
        // must NOT trap on @Published mutation, and deferred Task delivers the captured position cleanly.
        window.contentView = nil
        host = nil
        window.close()
        try await waitUntil { model.currentPositionLocator?.payload["startUTF16"] != nil }

        let afterDismantleOffset = model.currentPositionLocator?.payload["startUTF16"]
        XCTAssertNotNil(afterDismantleOffset)
        if let before = beforeDismantleOffset.flatMap(Int.init),
           let after = afterDismantleOffset.flatMap(Int.init) {
            XCTAssertGreaterThanOrEqual(after, before)
        }
    }
#endif

    // MARK: - Helpers

    private func temporaryRoot(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-Wave6-\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    private func waitUntil(
        timeout: Duration = .seconds(8),
        _ predicate: @escaping () async throws -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while try await !predicate() {
            if ContinuousClock.now >= deadline {
                XCTFail("Condition did not become true within \(timeout)")
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}

private actor Wave6TranslationTrace {
    private(set) var ids: [String] = []
    var count: Int { ids.count }
    func record(_ id: String) { ids.append(id) }
}

private final class Wave6CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

private struct Wave6FakeTranslationFactory: ReadingAgentDriverFactory {
    let trace: Wave6TranslationTrace
    func makeDriver(context: AgentDriverContext) -> any ReadingAgentModelDriver {
        Wave6FakeTranslationDriver(trace: trace, context: context)
    }
}

private struct Wave6FakeTranslationDriver: ReadingAgentModelDriver {
    let trace: Wave6TranslationTrace
    let context: AgentDriverContext

    func generate(
        _ request: AgentModelRequest,
        runtime: ReadingToolRuntime,
        previousTranscript: Data?
    ) async throws -> AgentModelResult {
        _ = try await context.budget.consumeModelRound()
        let segments = try XCTUnwrap(request.request.translation?.segments)
        for segment in segments {
            await trace.record(segment.id)
        }
        return AgentModelResult(
            output: .translation(
                TranslationDraft(
                    schemaVersion: 1,
                    segments: segments.map {
                        TranslationDraft.Segment(
                            id: $0.id,
                            originalDigest: $0.originalDigest,
                            translatedText: "译文 " + $0.modelText
                        )
                    }
                )
            ),
            usage: nil
        )
    }
}
