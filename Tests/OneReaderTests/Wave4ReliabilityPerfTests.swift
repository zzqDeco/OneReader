import AppKit
import CoreGraphics
import CoreText
import Foundation
import GRDB
import PDFKit
import XCTest
import ZIPFoundation
@testable import OneReader

final class Wave4ReliabilityPerfTests: XCTestCase {
    private let unlimitedStoragePolicy = LibraryStoragePolicy(
        largeImportThreshold: .max,
        minimumFreeCapacity: 1_024,
        capacityProvider: { _ in 10 * 1_024 * 1_024 * 1_024 }
    )

    // MARK: - 1. AppleOnDeviceLanguageModel Tool-Call Envelope Strictness

    func testAppleOnDeviceModelRejectsMalformedToolCallEnvelopesInsteadOfPlainResponse() throws {
        // Unknown tool must throw unknownTool rather than degrading to plain-text response.
        let unknownToolJSON = """
            {"type":"tool_calls","calls":[{"id":"c1","name":"delete_everything","arguments":{}}]}
            """
        XCTAssertThrowsError(
            try AppleOnDeviceLanguageModel.convert(unknownToolJSON, allowedTools: ["read_fragment"])
        ) { error in
            XCTAssertEqual(error as? ReadingAgentError, .unknownTool("delete_everything"))
        }

        // Empty tool_calls array must throw invalidStructuredOutput rather than returning raw JSON.
        let emptyCallsJSON = """
            {"type":"tool_calls","calls":[]}
            """
        XCTAssertThrowsError(
            try AppleOnDeviceLanguageModel.convert(emptyCallsJSON, allowedTools: ["read_fragment"])
        ) { error in
            XCTAssertEqual(
                error as? ReadingAgentError,
                .invalidStructuredOutput("apple-empty-tool-calls")
            )
        }

        // Non-object arguments must throw invalidToolArguments rather than falling back to plain response.
        let nonObjectArgsJSON = """
            {"type":"tool_calls","calls":[{"id":"c1","name":"read_fragment","arguments":"not-an-object"}]}
            """
        XCTAssertThrowsError(
            try AppleOnDeviceLanguageModel.convert(nonObjectArgsJSON, allowedTools: ["read_fragment"])
        ) { error in
            XCTAssertEqual(
                error as? ReadingAgentError,
                .invalidToolArguments("apple-tool-arguments-not-object")
            )
        }

        // Missing response content must throw invalidStructuredOutput.
        let missingContentJSON = """
            {"type":"response"}
            """
        XCTAssertThrowsError(
            try AppleOnDeviceLanguageModel.convert(missingContentJSON, allowedTools: ["read_fragment"])
        ) { error in
            XCTAssertEqual(
                error as? ReadingAgentError,
                .invalidStructuredOutput("apple-missing-response-content")
            )
        }

        // Plain prose continues to convert cleanly as a response entry.
        let prose = try AppleOnDeviceLanguageModel.convert("Plain reading answer", allowedTools: ["read_fragment"])
        if case .response = prose {
            // Expected
        } else {
            XCTFail("Expected plain prose to decode as response entry")
        }
    }

    // MARK: - 2. CloudKitEntitlementChecker Structured Plist Parsing

    func testCloudKitEntitlementCheckerRequiresStructuredEntitlementsAndRejectsSubstringSpoofing() {
        let containerID = SyncConfiguration.defaultContainerID
        // Substring spoofing in TeamName + unrelated key must be rejected.
        let spoofedProfile = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
            <key>TeamName</key><string>CloudKit \(containerID)</string>
            <key>Entitlements</key><dict>
                <key>com.apple.developer.icloud-services</key><array><string>CloudDocuments</string></array>
            </dict>
            </dict></plist>
            """
        XCTAssertFalse(
            CloudKitEntitlementChecker.evaluateIOSAvailability(
                infoEnabled: true,
                embeddedProfile: .present(spoofedProfile),
                containerID: containerID
            ).isUsable
        )

        // CloudKit enabled in Entitlements but wrong container ID must be rejected.
        let wrongContainerProfile = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
            <key>Entitlements</key><dict>
                <key>com.apple.developer.icloud-services</key><array><string>CloudKit</string></array>
                <key>com.apple.developer.icloud-container-identifiers</key>
                <array><string>iCloud.com.example.OtherApp</string></array>
            </dict>
            </dict></plist>
            """
        XCTAssertFalse(
            CloudKitEntitlementChecker.evaluateIOSAvailability(
                infoEnabled: true,
                embeddedProfile: .present(wrongContainerProfile),
                containerID: containerID
            ).isUsable
        )

        // Wildcard container iCloud.* with CloudKit service authorizes cleanly.
        let wildcardProfile = """
            CMS-HEADER
            <plist version="1.0"><dict>
            <key>Entitlements</key><dict>
                <key>com.apple.developer.icloud-services</key><array><string>CloudKit</string></array>
                <key>com.apple.developer.icloud-container-identifiers</key>
                <array><string>iCloud.*</string></array>
            </dict>
            </dict></plist>
            CMS-TRAILER
            """
        XCTAssertEqual(
            CloudKitEntitlementChecker.evaluateIOSAvailability(
                infoEnabled: true,
                embeddedProfile: .present(wildcardProfile),
                containerID: containerID
            ),
            .available(containerID: containerID)
        )

        // Apple Development/Ad-Hoc wildcard allowlist profile encoding <string>*</string> scalars.
        let scalarWildcardProfile = """
            <plist version="1.0"><dict>
            <key>Entitlements</key><dict>
                <key>com.apple.developer.icloud-services</key><string>*</string>
                <key>com.apple.developer.icloud-container-identifiers</key><string>*</string>
            </dict>
            </dict></plist>
            """
        XCTAssertEqual(
            CloudKitEntitlementChecker.evaluateIOSAvailability(
                infoEnabled: true,
                embeddedProfile: .present(scalarWildcardProfile),
                containerID: containerID
            ),
            .available(containerID: containerID)
        )
    }

    // MARK: - 3. Persisted EPUB Manifest & 1-Pass HTMLSanitizer

    func testEPUBAdapterPersistsAndReloadsManifestWithoutReparsingSourceXML() async throws {
        let root = try makeTemporaryRoot(prefix: "OneReader-Wave4-EPUB")
        defer { try? FileManager.default.removeItem(at: root) }
        let epubURL = root.appendingPathComponent("book.epub")
        try createMinimalEPUB(at: epubURL)

        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))
        let library = try ManagedLibrary(database: database, storagePolicy: unlimitedStoragePolicy)
        let imported = try await library.importLocalSource(at: epubURL)
        let context = AdapterContext(
            source: imported.source,
            snapshot: imported.snapshot,
            managedURL: imported.managedURL,
            derivedRootURL: database.layout.derivedURL
        )
        let adapter = EPUBAdapter()

        let firstNodes = try await adapter.listContent(in: context, under: nil, limit: 20)
        XCTAssertEqual(firstNodes.count, 1)

        let sanitizedDir = database.layout.derivedURL
            .appendingPathComponent("epub", isDirectory: true)
            .appendingPathComponent(imported.snapshot.id, isDirectory: true)
            .appendingPathComponent(".onereader-sanitized", isDirectory: true)
        let manifestURL = sanitizedDir.appendingPathComponent("manifest-v1.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifestURL.path))

        // Remove container.xml from the extracted derived directory to prove the second call
        // loads directly from manifest-v1.json in O(1) without re-parsing container.xml / OPF.
        let extractedContainerXML = database.layout.derivedURL
            .appendingPathComponent("epub", isDirectory: true)
            .appendingPathComponent(imported.snapshot.id, isDirectory: true)
            .appendingPathComponent("META-INF/container.xml")
        try FileManager.default.removeItem(at: extractedContainerXML)

        let secondNodes = try await adapter.listContent(in: context, under: nil, limit: 20)
        XCTAssertEqual(secondNodes.map(\.locator.stableID), firstNodes.map(\.locator.stableID))
        let obs = try await adapter.readFragment(in: context, at: secondNodes[0].locator, maxCharacters: 4_096)
        XCTAssertTrue(obs.content.contains("Manifest cached chapter text"))
    }

    func testOnePassHTMLSanitizerRewritesContainedLinksAndStripsUnsafeElements() throws {
        let root = try makeTemporaryRoot(prefix: "OneReader-Wave4-HTML")
        defer { try? FileManager.default.removeItem(at: root) }
        let docDir = root.appendingPathComponent("chapters", isDirectory: true)
        let imgDir = root.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)
        let chapter1 = docDir.appendingPathComponent("c1.html")
        let chapter2 = docDir.appendingPathComponent("c2.html")
        let pic = imgDir.appendingPathComponent("diagram.png")
        try Data("<html><body>ok</body></html>".utf8).write(to: chapter2)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: pic)

        let html = """
            <html><head><title>One Pass</title></head>
            <body>
              <script>alert('xss')</script>
              <a href="c2.html#sec-2" onclick="evil()">Next</a>
              <img src="../images/diagram.png">
              <a href="../../etc/passwd">Escape</a>
            </body></html>
            """
        let sanitized = try HTMLSanitizer.sanitize(
            html,
            baseURL: chapter1,
            managedDocumentURL: chapter1,
            managedResourceRoot: root
        )
        XCTAssertFalse(sanitized.documentHTML.contains("<script"))
        XCTAssertFalse(sanitized.documentHTML.contains("onclick"))
        XCTAssertTrue(sanitized.documentHTML.contains("onereader-content:/chapters/c2.html#sec-2"))
        XCTAssertTrue(sanitized.documentHTML.contains("onereader-content:/images/diagram.png"))
        XCTAssertFalse(sanitized.documentHTML.contains("etc/passwd"))
    }

    // MARK: - 4. Bounded 64 KiB Text Probe & Multi-Encoding Decode

    func testTextProbeHandlesMultiByteCharacterAcross64KiBBoundaryAndMultiEncodings() throws {
        let root = try makeTemporaryRoot(prefix: "OneReader-Wave4-Text")
        defer { try? FileManager.default.removeItem(at: root) }

        // Put a 3-byte UTF-8 CJK character straddling byte 65,535..65,537 (exact 64 KiB boundary).
        let boundaryURL = root.appendingPathComponent("boundary.txt")
        var boundaryData = Data(repeating: 0x61, count: TextAdapterCore.probePrefixBytes - 1)
        boundaryData.append(Data("汉边界测试".utf8))
        try boundaryData.write(to: boundaryURL)
        try TextAdapterCore.probeText(boundaryURL)
        let loadedBoundary = try TextAdapterCore.loadText(boundaryURL)
        XCTAssertTrue(loadedBoundary.hasSuffix("汉边界测试"))

        // GB18030 Simplified Chinese text decodes cleanly without UTF-8.
        let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        ))
        let gbURL = root.appendingPathComponent("gb18030.txt")
        let gbOriginal = "中文古籍测试：一行白鹭上青天"
        let gbData = try XCTUnwrap(gbOriginal.data(using: gbEncoding))
        try gbData.write(to: gbURL)
        try TextAdapterCore.probeText(gbURL)
        XCTAssertEqual(try TextAdapterCore.loadText(gbURL), gbOriginal)

        // UTF-16LE with BOM decodes cleanly even though UTF-16 contains 0x00 bytes.
        let utf16URL = root.appendingPathComponent("utf16le.txt")
        let utf16Original = "UTF-16 读书笔记"
        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append(try XCTUnwrap(utf16Original.data(using: .utf16LittleEndian)))
        try utf16Data.write(to: utf16URL)
        try TextAdapterCore.probeText(utf16URL)
        XCTAssertEqual(try TextAdapterCore.loadText(utf16URL), utf16Original)

        // Shift-JIS Japanese text decodes cleanly.
        let sjisEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.shiftJIS.rawValue)
        ))
        let sjisURL = root.appendingPathComponent("sjis.txt")
        let sjisOriginal = "日本語のテキスト読込"
        let sjisData = try XCTUnwrap(sjisOriginal.data(using: sjisEncoding))
        try sjisData.write(to: sjisURL)
        try TextAdapterCore.probeText(sjisURL)
        XCTAssertEqual(try TextAdapterCore.loadText(sjisURL), sjisOriginal)

        // Windows-1252 Western accented text & smart quotes decode cleanly (including short “Café” / «é»).
        for sample in ["Café résumé — “OneReader”", "“Café”", "«é»"] {
            let cp1252URL = root.appendingPathComponent("cp1252-\(UUID().uuidString).txt")
            let cp1252Data = try XCTUnwrap(sample.data(using: .windowsCP1252))
            try cp1252Data.write(to: cp1252URL)
            try TextAdapterCore.probeText(cp1252URL)
            XCTAssertEqual(try TextAdapterCore.loadText(cp1252URL), sample)
        }

        // Valid UTF-8 containing a literal U+FFFD replacement character must remain UTF-8 (never mojibake).
        let fffdURL = root.appendingPathComponent("literal-fffd.txt")
        let fffdOriginal = "UTF-8 literal replacement symbol: \u{FFFD} stays intact."
        try Data(fffdOriginal.utf8).write(to: fffdURL)
        try TextAdapterCore.probeText(fffdURL)
        XCTAssertEqual(try TextAdapterCore.loadText(fffdURL), fffdOriginal)

        // Exact 64 KiB file with corrupt trailing UTF-8 sequence must fail probeText too.
        let exact64kCorruptURL = root.appendingPathComponent("exact64k-corrupt.txt")
        var exact64kData = Data(repeating: 0x61, count: TextAdapterCore.probePrefixBytes - 1)
        exact64kData.append(0x81) // invalid UTF-8 and invalid Windows-1252 byte
        try exact64kData.write(to: exact64kCorruptURL)
        XCTAssertThrowsError(try TextAdapterCore.probeText(exact64kCorruptURL))

        // Binary file with NUL bytes is rejected as unreadableText.
        let binURL = root.appendingPathComponent("binary.txt")
        try Data([0x48, 0x65, 0x00, 0x6C, 0x6F]).write(to: binURL)
        XCTAssertThrowsError(try TextAdapterCore.probeText(binURL)) { error in
            if case AdapterError.unreadableText = error {
                // Expected
            } else {
                XCTFail("Expected AdapterError.unreadableText, got \(error)")
            }
        }
    }

    // MARK: - 5. Scroll-Invariant OCRPDFOverlay & Pre-Raster Native PDF OCR Check

    @MainActor
    func testOCRPDFOverlayDoesNotRebuildWhenOnlyScrollViewportChanges() {
        let provider = OCRPDFOverlayProvider()
        let pdfView = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let revision = OCRRevision(
            id: "rev-1",
            sourceID: "src-1",
            snapshotID: "snap-1",
            jobID: "job-1",
            engineVersion: VisionOCREngine.engineVersion,
            settings: OCRSettings(),
            pages: [],
            createdAt: .now
        )
        let scrollA = Locator(
            sourceID: "src-1",
            snapshotID: "snap-1",
            adapterID: PDFAdapter.id,
            payload: ["pageIndex": "0", "viewportX": "10", "viewportY": "100"]
        )
        let scrollB = Locator(
            sourceID: "src-1",
            snapshotID: "snap-1",
            adapterID: PDFAdapter.id,
            payload: ["pageIndex": "0", "viewportX": "10", "viewportY": "260"]
        )
        provider.install(in: pdfView, revision: revision, selectable: false, locator: scrollA) { _ in }
        XCTAssertEqual(provider.installGeneration, 1)

        // Scrolling changes viewportY only -> overlay provider must NOT tear down / rebuild.
        provider.install(in: pdfView, revision: revision, selectable: false, locator: scrollB) { _ in }
        XCTAssertEqual(provider.installGeneration, 1)

        // Toggling selectable mode MUST trigger an overlay refresh.
        provider.install(in: pdfView, revision: revision, selectable: true, locator: scrollB) { _ in }
        XCTAssertEqual(provider.installGeneration, 2)
    }

    func testVisionOCREngineNativeTextPDFPageReturnsValidatedNativeMetadataWithoutRaster() async throws {
        let root = try makeTemporaryRoot(prefix: "OneReader-Wave4-NativeOCR")
        defer { try? FileManager.default.removeItem(at: root) }
        let pdfURL = root.appendingPathComponent("native.pdf")
        try createTextPDF(at: pdfURL, pages: ["Native PDF text page zero."])

        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))
        let library = try ManagedLibrary(database: database, storagePolicy: unlimitedStoragePolicy)
        let imported = try await library.importLocalSource(at: pdfURL)
        let context = AdapterContext(
            source: imported.source,
            snapshot: imported.snapshot,
            managedURL: imported.managedURL,
            derivedRootURL: database.layout.derivedURL
        )

        let page = try await VisionOCREngine().recognize(
            context: context,
            pageIndex: 0,
            settings: OCRSettings(languages: ["en-US"], replaceNativeText: false)
        )
        XCTAssertTrue(page.usesNativeText)
        XCTAssertTrue(page.spans.isEmpty)
        XCTAssertTrue(page.geometry.isValid)
        XCTAssertEqual(
            page.inputDigest,
            AdapterUtilities.sha256("pdf-native:\(imported.snapshot.digest):0")
        )
    }

    // MARK: - 6. PDFAdapter IndexingAdapter & Keyed Database Lookups

    func testPDFAdapterSinglePassIndexingAndKeyedDatabaseLookups() async throws {
        let root = try makeTemporaryRoot(prefix: "OneReader-Wave4-PDFIndex")
        defer { try? FileManager.default.removeItem(at: root) }
        let pdfURL = root.appendingPathComponent("standalone.pdf")
        try createTextPDF(at: pdfURL, pages: [
            "Alpha standalone first page evidence.",
            "Beta standalone second page evidence.",
        ])

        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))
        let library = try ManagedLibrary(database: database, storagePolicy: unlimitedStoragePolicy)
        let imported = try await library.importLocalSource(at: pdfURL)

        // Keyed lookups return exact matches and respect includeRemoved.
        XCTAssertEqual(try database.fetchSource(id: imported.source.id)?.id, imported.source.id)
        XCTAssertNil(try database.fetchSource(id: "non-existent-source"))
        XCTAssertEqual(
            try database.fetchSnapshot(id: imported.snapshot.id, sourceID: imported.source.id)?.id,
            imported.snapshot.id
        )
        XCTAssertNil(try database.fetchSnapshot(id: imported.snapshot.id, sourceID: "wrong-source"))
        XCTAssertEqual(try database.fetchSpace(id: imported.space.id)?.id, imported.space.id)

        let coordinator = try AdapterCoordinator.standard(database: database)
        let plan = try await coordinator.prepareAndIndex(
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id
        )
        XCTAssertEqual(plan.primaryAdapterID, PDFAdapter.id)
        XCTAssertEqual(try database.searchDocumentCount(planID: plan.id, adapterID: PDFAdapter.id), 2)
        let hit = try XCTUnwrap(database.searchObservations(query: "Beta standalone").first)
        XCTAssertEqual(hit.locator.pdfPageIndex, 1)
        XCTAssertEqual(hit.title, "第 2 页")
    }

    // MARK: - 7. Schema v17 Index Hygiene, FTS5 Trigram Notes Search, & Storage GC

    func testSchemaV17IndexHygieneTrigramNotesSearchAndStorageMaintenanceGC() async throws {
        let root = try makeTemporaryRoot(prefix: "OneReader-Wave4-SchemaV17")
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))

        // Verify Schema v17 metadata, dropped duplicate indexes, and 11 new FK/query indexes.
        XCTAssertEqual(try database.schemaMetadata()["database_schema"], "17")
        let indexNames = try await database.pool.read { db in
            Set(try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'"))
        }
        for dropped in [
            "agent_events_run_sequence",
            "agent_context_snapshots_run_sequence",
            "agent_model_call_metrics_run_round",
        ] {
            XCTAssertFalse(indexNames.contains(dropped), "Duplicate index \(dropped) should be dropped in v17")
        }
        for expected in [
            "space_sources_by_source",
            "adapter_plans_by_snapshot",
            "adapter_plans_by_source",
            "reading_graphs_by_space",
            "reading_plans_by_space",
            "reading_plans_by_graph",
            "annotations_by_snapshot",
            "reading_history_by_space_opened",
            "reading_history_by_source",
            "reading_history_by_snapshot",
            "agent_artifacts_by_run",
        ] {
            XCTAssertTrue(indexNames.contains(expected), "Expected v17 index \(expected) to exist")
        }

        // Verify FTS5 trigram query plan uses VIRTUAL TABLE INDEX and supports mid-word/CJK/2-char queries.
        let fileURL = root.appendingPathComponent("sample.txt")
        try Data("Sample note content".utf8).write(to: fileURL)
        let library = try ManagedLibrary(database: database, storagePolicy: unlimitedStoragePolicy)
        let imported = try await library.importLocalSource(at: fileURL)
        let note = Annotation(
            id: UUID().uuidString.lowercased(),
            spaceID: imported.space.id,
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id,
            kind: .note,
            locator: Locator(
                sourceID: imported.source.id,
                snapshotID: imported.snapshot.id,
                adapterID: PlainTextAdapter.id,
                payload: ["path": imported.source.displayName]
            ),
            anchorState: .current,
            selectedText: "OneReader 架构说明",
            note: "私有笔记 a_b% ' 中文",
            createdAt: .now,
            updatedAt: .now
        )
        try database.saveAnnotation(note)

        let planDetails = try await database.pool.read { db in
            try Row.fetchAll(
                db,
                sql: "EXPLAIN QUERY PLAN SELECT annotation_id FROM annotation_note_search WHERE annotation_note_search MATCH ?",
                arguments: ["\"Reader\""]
            ).map { $0["detail"] as String }
        }
        XCTAssertTrue(
            planDetails.contains { $0.contains("VIRTUAL TABLE INDEX") },
            "Expected FTS5 trigram VIRTUAL TABLE INDEX in plan, got \(planDetails)"
        )

        // >= 3-scalar mid-word English, CJK, and punctuation queries all match via FTS5 trigram.
        let midWordPage = try await database.notesPage(query: NotesQuery(search: "Reader"))
        XCTAssertEqual(midWordPage.totalCount, 1)
        let cjkThreePage = try await database.notesPage(query: NotesQuery(search: "私有笔"))
        XCTAssertEqual(cjkThreePage.totalCount, 1)
        let punctPage = try await database.notesPage(query: NotesQuery(search: "a_b% '"))
        XCTAssertEqual(punctPage.totalCount, 1)
        // 2-scalar CJK query matches via substring fallback.
        let cjkTwoPage = try await database.notesPage(query: NotesQuery(search: "中文"))
        XCTAssertEqual(cjkTwoPage.totalCount, 1)
        // >= 3-scalar query containing NUL byte safely uses substring fallback without SQLite FTS syntax error.
        let nulQueryPage = try await database.notesPage(query: NotesQuery(search: "abc\0def"))
        XCTAssertEqual(nulQueryPage.totalCount, 0)

        // Verify Storage Maintenance GC: tombstones + orphan containers.
        let now = Date.now
        let oldDate = now.addingTimeInterval(-100 * 24 * 3600)
        let recentDate = now.addingTimeInterval(-5 * 24 * 3600)
        try await database.pool.write { db in
            try db.execute(
                sql: "INSERT INTO sync_tombstones (record_type, record_id, deleted_at, device_id) VALUES ('ORAnnotation', 'old-settled', ?, 'dev')",
                arguments: [oldDate]
            )
            try db.execute(
                sql: "INSERT INTO sync_tombstones (record_type, record_id, deleted_at, device_id) VALUES ('ORAnnotation', 'old-pending', ?, 'dev')",
                arguments: [oldDate]
            )
            try db.execute(
                sql: "INSERT INTO sync_pending_changes (record_type, record_id, change_kind, enqueued_at, mutation_token) VALUES ('ORAnnotation', 'old-pending', 'delete', ?, 'tok')",
                arguments: [oldDate]
            )
            try db.execute(
                sql: "INSERT INTO sync_tombstones (record_type, record_id, deleted_at, device_id) VALUES ('ORAnnotation', 'recent-settled', ?, 'dev')",
                arguments: [recentDate]
            )
        }

        let fm = FileManager.default
        let orphanAgedDigest = "aa" + String(repeating: "1", count: 62)
        let orphanFreshDigest = "bb" + String(repeating: "2", count: 62)
        let blobProtectedDigest = "cc" + String(repeating: "3", count: 62)
        let orphanAgedDir = database.layout.sourcesURL
            .appendingPathComponent("aa", isDirectory: true)
            .appendingPathComponent(orphanAgedDigest, isDirectory: true)
        let orphanFreshDir = database.layout.sourcesURL
            .appendingPathComponent("bb", isDirectory: true)
            .appendingPathComponent(orphanFreshDigest, isDirectory: true)
        let blobProtectedDir = database.layout.sourcesURL
            .appendingPathComponent("cc", isDirectory: true)
            .appendingPathComponent(blobProtectedDigest, isDirectory: true)
        let syntheticFixtureFile = database.layout.sourcesURL.appendingPathComponent("fixture.pdf")

        for dir in [orphanAgedDir, orphanFreshDir, blobProtectedDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("payload".utf8).write(to: dir.appendingPathComponent("payload"))
        }
        try Data("synthetic".utf8).write(to: syntheticFixtureFile)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: orphanAgedDir.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: blobProtectedDir.path)
        try await database.pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO sync_blob_states (digest, snapshot_id, state, byte_count, updated_at)
                    VALUES (?, NULL, 'uploading', 7, ?)
                    """,
                arguments: [blobProtectedDigest, now]
            )
        }

        let report = try await library.performStorageMaintenance(
            now: now,
            minimumContainerAge: 3600,
            tombstoneRetention: 90 * 24 * 3600
        )
        XCTAssertEqual(report.prunedTombstoneCount, 1)
        XCTAssertEqual(report.prunedContainerCount, 1)

        let remainingTombstones = try await database.pool.read { db in
            Set(try String.fetchAll(db, sql: "SELECT record_id FROM sync_tombstones"))
        }
        XCTAssertEqual(remainingTombstones, ["old-pending", "recent-settled"])
        XCTAssertFalse(fm.fileExists(atPath: orphanAgedDir.path))
        XCTAssertTrue(fm.fileExists(atPath: orphanFreshDir.path))
        XCTAssertTrue(fm.fileExists(atPath: blobProtectedDir.path))
        XCTAssertTrue(fm.fileExists(atPath: syntheticFixtureFile.path))
        XCTAssertTrue(fm.fileExists(atPath: imported.managedURL.path))
    }

    func testReferencedSiblingNamedPayloadNeverOverwritesManagedPrimaryDocument() async throws {
        let root = try makeTemporaryRoot(prefix: "OneReader-Wave4-PayloadCollision")
        defer { try? FileManager.default.removeItem(at: root) }
        let docDir = root.appendingPathComponent("Input", isDirectory: true)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        let markdownURL = docDir.appendingPathComponent("note.md")
        let siblingPayloadURL = docDir.appendingPathComponent("payload")
        let markdownBody = "# Title\n\n![collision](payload)\n"
        try Data(markdownBody.utf8).write(to: markdownURL)
        try Data("EVIL-SIBLING-BYTES".utf8).write(to: siblingPayloadURL)

        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))
        let library = try ManagedLibrary(database: database, storagePolicy: unlimitedStoragePolicy)
        let imported = try await library.importLocalSource(at: markdownURL)

        let storedBytes = try Data(contentsOf: imported.managedURL)
        XCTAssertEqual(String(decoding: storedBytes, as: UTF8.self), markdownBody)
        XCTAssertEqual(AdapterUtilities.sha256(storedBytes), imported.snapshot.revision)
    }

    func testDirectoryChildPDFSinglePassIndexingPreservesRelativePath() async throws {
        let root = try makeTemporaryRoot(prefix: "OneReader-Wave4-DirPDF")
        defer { try? FileManager.default.removeItem(at: root) }
        let inputDir = root.appendingPathComponent("Repo", isDirectory: true)
        let refsDir = inputDir.appendingPathComponent("references", isDirectory: true)
        try FileManager.default.createDirectory(at: refsDir, withIntermediateDirectories: true)
        try createTextPDF(at: refsDir.appendingPathComponent("manual.pdf"), pages: [
            "Directory PDF first page alpha.",
            "Directory PDF second page omega.",
        ])

        let database = try LibraryDatabase(rootURL: root.appendingPathComponent("Library"))
        let library = try ManagedLibrary(database: database, storagePolicy: unlimitedStoragePolicy)
        let imported = try await library.importLocalSource(at: inputDir)
        let coordinator = try AdapterCoordinator.standard(database: database)
        let plan = try await coordinator.prepareAndIndex(
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id
        )

        XCTAssertEqual(plan.primaryAdapterID, DirectoryAdapter.id)
        XCTAssertEqual(try database.searchDocumentCount(planID: plan.id, adapterID: PDFAdapter.id), 2)
        let hit = try XCTUnwrap(database.searchObservations(query: "second page omega").first)
        XCTAssertEqual(hit.adapterID, PDFAdapter.id)
        XCTAssertEqual(hit.locator.payload["path"], "references/manual.pdf")
        XCTAssertEqual(hit.locator.pdfPageIndex, 1)
        XCTAssertEqual(hit.locator.structuralPath, "references/manual.pdf::page/1")
    }

    // MARK: - Helpers

    private func makeTemporaryRoot(prefix: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func createTextPDF(at url: URL, pages: [String]) throws {
        let consumer = try XCTUnwrap(CGDataConsumer(url: url as CFURL))
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let writer = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for text in pages {
            writer.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 18),
                .foregroundColor: NSColor.black,
            ]))
            writer.textPosition = CGPoint(x: 48, y: 720)
            CTLineDraw(line, writer)
            writer.endPDFPage()
        }
        writer.closePDF()
    }

    private func createMinimalEPUB(at url: URL) throws {
        let archive = try Archive(url: url, accessMode: .create)
        func add(_ path: String, _ content: String) throws {
            let data = Data(content.utf8)
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: path == "mimetype" ? .none : .deflate
            ) { position, size in
                let start = Int(position)
                return data[start..<min(data.count, start + size)]
            }
        }
        try add("mimetype", "application/epub+zip")
        try add("META-INF/container.xml", """
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """)
        try add("OEBPS/content.opf", """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:title>Wave 4 EPUB</dc:title>
              </metadata>
              <manifest>
                <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine>
                <itemref idref="ch1"/>
              </spine>
            </package>
            """)
        try add("OEBPS/text/ch1.xhtml", """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter One</title></head>
            <body><h1>Chapter One</h1><p>Manifest cached chapter text.</p></body></html>
            """)
    }
}
