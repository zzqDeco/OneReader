import CloudKit
import Foundation
import GRDB
@testable import OneReader
import XCTest
import ZIPFoundation

final class CloudKitSyncTests: XCTestCase {
    private var tempRoots: [URL] = []

    override func tearDown() {
        for root in tempRoots {
            try? FileManager.default.removeItem(at: root)
        }
        tempRoots.removeAll()
        super.tearDown()
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-SyncTest-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        tempRoots.append(url)
        return url
    }

    private func makeTestLibrary(name: String) throws -> (LibraryDatabase, ManagedLibrary) {
        let root = try makeTempDir(prefix: name)
        let db = try LibraryDatabase(rootURL: root)
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )
        let library = try ManagedLibrary(database: db, storagePolicy: policy)
        return (db, library)
    }

    private func makeFile(in directory: URL, name: String, contents: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    // MARK: - 1. Schema v15 Migration

    func testSchemaV15MigrationInitializesSyncMetadataAndDefaultsDisabled() throws {
        let (db, _) = try makeTestLibrary(name: "schema-v15")
        let metadata = try db.schemaMetadata()
        XCTAssertEqual(metadata["database_schema"], String(LibraryDatabase.schemaVersion))
        XCTAssertEqual(LibraryDatabase.schemaVersion, 17)
        XCTAssertFalse(try db.isCloudSyncEnabled())
        let deviceID = try db.syncDeviceID()
        XCTAssertNotNil(UUID(uuidString: deviceID))
        XCTAssertEqual(try db.syncDeviceID(), deviceID)
        XCTAssertEqual(try db.pendingSyncChangeCount(), 0)
    }

    // MARK: - 2. CloudKitRecordCodec Round-Trip & Untrusted Rejection

    func testCloudKitRecordCodecRoundTripAllRecordTypesAndRejectsUntrustedRecords() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let digest = String(repeating: "a", count: 64)
        let tempDir = try makeTempDir(prefix: "codec")
        let assetFile = try makeFile(in: tempDir, name: "payload.bin", contents: "hello-cloudkit")

        let locator = Locator(
            sourceID: "src-1",
            snapshotID: "snap-1",
            adapterID: "markdown",
            payload: ["path": "doc.md", "startLine": "1", "endLine": "3"],
            structuralPath: "doc.md",
            textQuote: TextQuote(prefix: nil, exact: "hello", suffix: nil),
            fingerprint: "fp-1"
        )

        let envelopes: [SyncEnvelope] = [
            SyncEnvelope(
                key: SyncRecordKey(type: .readingSpace, recordID: "space-1"),
                updatedAt: now,
                modifiedByDeviceID: "dev-a",
                payload: .readingSpace(
                    ReadingSpace(
                        id: "space-1",
                        title: "研究空间",
                        isFavorite: true,
                        createdAt: now,
                        updatedAt: now,
                        lastOpenedAt: now,
                        organizationState: .inbox
                    )
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .source, recordID: "src-1"),
                updatedAt: now,
                modifiedByDeviceID: "dev-a",
                payload: .source(
                    Source(
                        id: "src-1",
                        displayName: "Paper.pdf",
                        originKind: .localFile,
                        originURL: nil,
                        managedState: .ready,
                        latestSnapshotID: "snap-1",
                        isFavorite: false,
                        createdAt: now,
                        updatedAt: now
                    )
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .snapshot, recordID: "snap-1"),
                updatedAt: now,
                modifiedByDeviceID: "dev-a",
                payload: .snapshot(
                    SourceSnapshot(
                        id: "snap-1",
                        sourceID: "src-1",
                        revision: digest,
                        revisionKind: .contentDigest,
                        digest: digest,
                        observedAt: now,
                        origin: nil,
                        managedRelativePath: "Sources/aa/\(digest)/payload",
                        byteCount: 14
                    )
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .snapshotBlob, recordID: digest),
                updatedAt: now,
                modifiedByDeviceID: "dev-a",
                payload: .snapshotBlob(
                    SyncSnapshotBlobPayload(
                        digest: digest,
                        revisionKind: .contentDigest,
                        archiveFormat: .singleFile,
                        entryRelativePath: "payload",
                        uncompressedByteCount: 14,
                        archiveSHA256: digest,
                        assetFileURL: assetFile
                    )
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .spaceSource, recordID: SyncRecordKey.spaceSourceID(spaceID: "space-1", sourceID: "src-1")),
                updatedAt: now,
                modifiedByDeviceID: "dev-a",
                payload: .spaceSource(
                    SyncSpaceSourcePayload(spaceID: "space-1", sourceID: "src-1", position: 0, addedAt: now)
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .readingProgress, recordID: "space-1"),
                updatedAt: now,
                modifiedByDeviceID: "dev-a",
                payload: .readingProgress(
                    SyncReadingProgressPayload(
                        spaceID: "space-1",
                        progress: ReadingProgress(
                            activeGoal: .quickOverview,
                            sourcePositions: [
                                "src-1": SourcePosition(
                                    sourceID: "src-1",
                                    locator: locator,
                                    updatedAt: now,
                                    progressFraction: 0.42,
                                    granularity: .text,
                                    displayLabel: "第 1-3 行"
                                )
                            ],
                            sourceRoles: ["src-1": .reference],
                            lastActiveAt: now
                        )
                    )
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .readingHistory, recordID: "hist-1"),
                updatedAt: now,
                modifiedByDeviceID: "dev-a",
                payload: .readingHistory(
                    ReadingHistoryEntry(
                        id: "hist-1",
                        spaceID: "space-1",
                        sourceID: "src-1",
                        snapshotID: "snap-1",
                        locator: locator,
                        openedAt: now,
                        durationSeconds: 30
                    )
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .annotation, recordID: "ann-1"),
                updatedAt: now,
                modifiedByDeviceID: "dev-a",
                payload: .annotation(
                    Annotation(
                        id: "ann-1",
                        spaceID: "space-1",
                        sourceID: "src-1",
                        snapshotID: "snap-1",
                        kind: .highlight,
                        locator: locator,
                        anchorState: .current,
                        selectedText: "hello",
                        note: "关键结论",
                        color: "amber",
                        createdAt: now,
                        updatedAt: now
                    )
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .annotationTag, recordID: "tag-1"),
                updatedAt: now,
                modifiedByDeviceID: "dev-a",
                payload: .annotationTag(
                    SyncAnnotationTagPayload(id: "tag-1", name: "重点", normalizedName: "重点", createdAt: now)
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .annotationTagLink, recordID: SyncRecordKey.tagLinkID(annotationID: "ann-1", tagID: "tag-1")),
                updatedAt: now,
                modifiedByDeviceID: "dev-a",
                payload: .annotationTagLink(
                    SyncAnnotationTagLinkPayload(annotationID: "ann-1", tagID: "tag-1")
                )
            ),
        ]

        for envelope in envelopes {
            let ckRecord = try CloudKitRecordCodec.encode(envelope: envelope)
            let decoded = try CloudKitRecordCodec.decode(record: ckRecord)
            XCTAssertEqual(decoded.key, envelope.key)
            XCTAssertEqual(decoded.payload, envelope.payload)
            XCTAssertEqual(decoded.modifiedByDeviceID, envelope.modifiedByDeviceID)
            XCTAssertNotNil(decoded.systemFields)
            // Re-encoding using preserved systemFields succeeds.
            let reencoded = try CloudKitRecordCodec.encode(envelope: decoded)
            XCTAssertEqual(reencoded.recordID, ckRecord.recordID)
        }

        // Reject unsupported schema version
        let badSchemaRecord = try CloudKitRecordCodec.encode(envelope: envelopes[0])
        badSchemaRecord["schemaVersion"] = Int64(99) as CKRecordValue
        XCTAssertThrowsError(try CloudKitRecordCodec.decode(record: badSchemaRecord)) { error in
            XCTAssertEqual(error as? SyncError, .unsupportedSchema(99))
        }

        // Reject mismatched recordType vs prefix
        let mismatched = CKRecord(
            recordType: SyncRecordType.source.rawValue,
            recordID: CKRecord.ID(recordName: "space:abc", zoneID: CloudKitRecordCodec.zoneID())
        )
        XCTAssertThrowsError(try CloudKitRecordCodec.decode(record: mismatched))

        // Reject ORSnapshotBlob missing CKAsset
        let missingAsset = try CloudKitRecordCodec.encode(envelope: envelopes[3])
        missingAsset["payloadAsset"] = nil
        XCTAssertThrowsError(try CloudKitRecordCodec.decode(record: missingAsset))
    }

    // MARK: - 3. SnapshotBlobArchiver Integrity & Security Defenses

    func testSnapshotBlobArchiverSingleFileDirectoryBundleAndSecurityRejections() async throws {
        let (dbA, libA) = try makeTestLibrary(name: "blob-a")
        let (dbB, _) = try makeTestLibrary(name: "blob-b")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )
        let archiverA = SnapshotBlobArchiver(layout: dbA.layout, storagePolicy: policy)
        let archiverB = SnapshotBlobArchiver(layout: dbB.layout, storagePolicy: policy)

        let fixtureDir = try makeTempDir(prefix: "blob-fixtures")

        // A. Single file (standalone Markdown)
        let singleFile = try makeFile(in: fixtureDir, name: "single.md", contents: "# Standalone\nBody text.")
        let singleImport = try await libA.importLocalSource(at: singleFile)
        let packedSingle = try archiverA.pack(snapshot: singleImport.snapshot)
        XCTAssertEqual(packedSingle.archiveFormat, .singleFile)
        let singleAsset = try XCTUnwrap(packedSingle.assetFileURL)
        let installedSinglePath = try archiverB.install(blob: packedSingle, from: singleAsset)
        XCTAssertEqual(installedSinglePath, "Sources/\(singleImport.snapshot.digest.prefix(2))/\(singleImport.snapshot.digest)/payload")
        XCTAssertTrue(archiverB.hasVerifiedLocalBlob(digest: singleImport.snapshot.digest))

        // B. Local directory snapshot (sorted tree digest ZIP)
        let folder = fixtureDir.appendingPathComponent("project-dir", isDirectory: true)
        _ = try makeFile(in: folder, name: "README.md", contents: "# Project")
        _ = try makeFile(in: folder, name: "src/main.swift", contents: "print(42)")
        let dirImport = try await libA.importLocalSource(at: folder)
        let packedDir = try archiverA.pack(snapshot: dirImport.snapshot)
        XCTAssertEqual(packedDir.archiveFormat, .zipDirectory)
        let dirAsset = try XCTUnwrap(packedDir.assetFileURL)
        _ = try archiverB.install(blob: packedDir, from: dirAsset)
        XCTAssertTrue(archiverB.hasVerifiedLocalBlob(digest: dirImport.snapshot.digest))

        // C. Markdown with sibling referenced image resource (bundle digest ZIP)
        let bundleDir = fixtureDir.appendingPathComponent("md-bundle", isDirectory: true)
        _ = try makeFile(in: bundleDir, name: "fig.png", contents: "FAKEPNGDATA")
        let mdWithImage = try makeFile(in: bundleDir, name: "article.md", contents: "# Article\n![fig](fig.png)\n")
        let bundleImport = try await libA.importLocalSource(at: mdWithImage)
        let packedBundle = try archiverA.pack(snapshot: bundleImport.snapshot)
        XCTAssertEqual(packedBundle.archiveFormat, .zipDirectory)
        let bundleAsset = try XCTUnwrap(packedBundle.assetFileURL)
        _ = try archiverB.install(blob: packedBundle, from: bundleAsset)
        XCTAssertTrue(archiverB.hasVerifiedLocalBlob(digest: bundleImport.snapshot.digest))

        // D. Tampered payload rejected by archive SHA-256 check
        let (dbC, _) = try makeTestLibrary(name: "blob-c")
        let archiverC = SnapshotBlobArchiver(layout: dbC.layout, storagePolicy: policy)
        let tamperedFile = try makeFile(in: fixtureDir, name: "tampered.bin", contents: "TAMPERED BYTES")
        XCTAssertThrowsError(try archiverC.install(blob: packedSingle, from: tamperedFile)) { error in
            guard case SyncError.blobDigestMismatch = error else {
                return XCTFail("Expected blobDigestMismatch, got \(error)")
            }
        }
        XCTAssertFalse(archiverC.hasVerifiedLocalBlob(digest: singleImport.snapshot.digest))

        // E. Malicious zip-slip path (`../escape.txt`) rejected
        let evilZipURL = fixtureDir.appendingPathComponent("evil.zip")
        let evilArchive = try Archive(url: evilZipURL, accessMode: .create)
        let evilData = Data("escape".utf8)
        try evilArchive.addEntry(
            with: "../escape.txt",
            type: .file,
            uncompressedSize: Int64(evilData.count),
            provider: { position, size in
                evilData.subdata(in: Int(position)..<Int(position) + size)
            }
        )
        let evilZipSHA = try LocalSourceInspector.digestFile(evilZipURL).digest
        let evilPayload = SyncSnapshotBlobPayload(
            digest: String(repeating: "f", count: 64),
            revisionKind: .directoryTreeDigest,
            archiveFormat: .zipDirectory,
            entryRelativePath: "payload",
            uncompressedByteCount: Int64(evilData.count),
            archiveSHA256: evilZipSHA
        )
        XCTAssertThrowsError(try archiverC.install(blob: evilPayload, from: evilZipURL)) { error in
            guard case SyncError.unsafeBlobPath = error else {
                return XCTFail("Expected unsafeBlobPath, got \(error)")
            }
        }

        // F. Unsafe non-hex digest rejected
        let badDigestPayload = SyncSnapshotBlobPayload(
            digest: "../../etc/passwd",
            revisionKind: .contentDigest,
            archiveFormat: .singleFile,
            entryRelativePath: "payload",
            uncompressedByteCount: 10,
            archiveSHA256: String(repeating: "a", count: 64)
        )
        XCTAssertThrowsError(try archiverC.install(blob: badDigestPayload, from: singleAsset)) { error in
            guard case SyncError.unsafeBlobPath = error else {
                return XCTFail("Expected unsafeBlobPath, got \(error)")
            }
        }
    }

    // MARK: - 4. Two-Device Bidirectional End-to-End Sync (Mac <-> iPhone)

    func testTwoDeviceBidirectionalSyncTransfersSpacesSnapshotsBlobsNotesTagsAndProgress() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbMac, libMac) = try makeTestLibrary(name: "mac")
        let (dbPhone, _) = try makeTestLibrary(name: "iphone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let transportMac = InMemoryCloudSyncTransport(server: server, database: dbMac, storagePolicy: policy)
        let transportPhone = InMemoryCloudSyncTransport(server: server, database: dbPhone, storagePolicy: policy)
        let coordMac = SyncCoordinator(database: dbMac, transport: transportMac, storagePolicy: policy)
        let coordPhone = SyncCoordinator(database: dbPhone, transport: transportPhone, storagePolicy: policy)

        await coordMac.start()
        await coordPhone.start()

        // Mac imports a document and creates Space metadata, progress, highlight, note, and tag BEFORE enabling sync.
        let fixtureDir = try makeTempDir(prefix: "e2e-files")
        let mdFile = try makeFile(
            in: fixtureDir,
            name: "DistributedSystems.md",
            contents: "# Distributed Systems\n\nConsensus requires deterministic conflict resolution.\n"
        )
        let imported = try await libMac.importLocalSource(at: mdFile)
        try dbMac.renameSpace(id: imported.space.id, title: "分布式系统精读")
        try dbMac.setSpaceOrganization(.reading, spaceIDs: [imported.space.id])

        let locator = Locator(
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id,
            adapterID: "markdown",
            payload: ["path": "DistributedSystems.md", "startLine": "3", "endLine": "3"],
            structuralPath: "DistributedSystems.md",
            textQuote: TextQuote(prefix: nil, exact: "Consensus requires deterministic conflict resolution.", suffix: nil),
            fingerprint: "fp-ds-3"
        )
        let highlight = Annotation(
            id: "ann-mac-1",
            spaceID: imported.space.id,
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id,
            kind: .highlight,
            locator: locator,
            anchorState: .current,
            selectedText: "Consensus requires deterministic conflict resolution.",
            note: "核心不变量",
            color: "amber",
            createdAt: .now,
            updatedAt: .now
        )
        try dbMac.saveAnnotation(highlight)
        let tagID = try await dbMac.createNotesTag(name: "分布式")
        try await dbMac.editNote(id: highlight.id, expectedUpdatedAt: highlight.updatedAt, note: "核心不变量（已审）", tagIDs: [tagID])

        let progress = ReadingProgress(
            activeGoal: .systematic,
            sourcePositions: [
                imported.source.id: SourcePosition(
                    sourceID: imported.source.id,
                    locator: locator,
                    updatedAt: .now,
                    progressFraction: 0.65,
                    granularity: .text,
                    displayLabel: "第 3 行"
                )
            ],
            sourceRoles: [imported.source.id: .primary],
            lastActiveAt: .now
        )
        try dbMac.saveReadingProgress(progress, spaceID: imported.space.id)

        // Mac enables sync -> full backfill uploads everything.
        await coordMac.setEnabled(true)
        let macStatus = await coordMac.currentStatus()
        XCTAssertEqual(macStatus.pendingUploadCount, 0)
        XCTAssertEqual(macStatus.syncedBlobCount, 1)

        // iPhone enables sync -> pulls everything from server.
        await coordPhone.setEnabled(true)

        let phoneSpaces = try dbPhone.fetchSpaces()
        XCTAssertEqual(phoneSpaces.count, 1)
        XCTAssertEqual(phoneSpaces[0].title, "分布式系统精读")
        XCTAssertEqual(phoneSpaces[0].organizationState, .reading)

        let phoneSources = try dbPhone.fetchSources()
        XCTAssertEqual(phoneSources.count, 1)
        XCTAssertEqual(phoneSources[0].managedState, .ready)

        let phoneSnapshots = try dbPhone.fetchSnapshots(sourceID: imported.source.id)
        XCTAssertEqual(phoneSnapshots.count, 1)
        let syncedRelativePath = try XCTUnwrap(phoneSnapshots[0].managedRelativePath)
        let phonePayloadURL = try dbPhone.layout.url(forRelativePath: syncedRelativePath)
        XCTAssertEqual(try String(contentsOf: phonePayloadURL, encoding: .utf8), "# Distributed Systems\n\nConsensus requires deterministic conflict resolution.\n")

        let phoneProgress = try dbPhone.fetchReadingProgress(spaceID: imported.space.id)
        XCTAssertEqual(phoneProgress.sourcePositions[imported.source.id]?.progressFraction, 0.65)

        let phoneAnnotations = try dbPhone.fetchAnnotations(spaceID: imported.space.id)
        XCTAssertEqual(phoneAnnotations.count, 1)
        XCTAssertEqual(phoneAnnotations[0].note, "核心不变量（已审）")
        let phoneTags = try await dbPhone.notesTags()
        XCTAssertEqual(phoneTags.map(\.name), ["分布式"])

        // Now iPhone creates a new note and pushes back to Mac!
        let phoneNote = Annotation(
            id: "ann-iphone-2",
            spaceID: imported.space.id,
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id,
            kind: .note,
            locator: locator,
            anchorState: .current,
            selectedText: nil,
            note: "在 iPhone 通勤时补充的想法",
            color: nil,
            createdAt: .now.addingTimeInterval(5),
            updatedAt: .now.addingTimeInterval(5)
        )
        try dbPhone.saveAnnotation(phoneNote)
        await coordPhone.syncNow()
        await coordMac.syncNow()

        let macAnnotations = try dbMac.fetchAnnotations(spaceID: imported.space.id)
        XCTAssertEqual(Set(macAnnotations.map(\.id)), Set(["ann-mac-1", "ann-iphone-2"]))
        XCTAssertEqual(macAnnotations.first(where: { $0.id == "ann-iphone-2" })?.note, "在 iPhone 通勤时补充的想法")

        await coordMac.stop()
        await coordPhone.stop()
    }

    // MARK: - 5. Concurrent Offline Progress Merge & Tag Collision Convergence

    func testOfflineConcurrentProgressMergeAndDuplicateTagCollisionConvergeCleanly() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbMac, libMac) = try makeTestLibrary(name: "merge-mac")
        let (dbPhone, _) = try makeTestLibrary(name: "merge-phone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let coordMac = SyncCoordinator(
            database: dbMac,
            transport: InMemoryCloudSyncTransport(server: server, database: dbMac, storagePolicy: policy),
            storagePolicy: policy
        )
        let coordPhone = SyncCoordinator(
            database: dbPhone,
            transport: InMemoryCloudSyncTransport(server: server, database: dbPhone, storagePolicy: policy),
            storagePolicy: policy
        )
        await coordMac.start()
        await coordPhone.start()

        let fixtureDir = try makeTempDir(prefix: "merge-files")
        let doc1 = try makeFile(in: fixtureDir, name: "Chapter1.md", contents: "# Chapter 1\nContent one.")
        let doc2 = try makeFile(in: fixtureDir, name: "Chapter2.md", contents: "# Chapter 2\nContent two.")
        let imp1 = try await libMac.importLocalSource(at: doc1)
        let imp2 = try await libMac.importLocalSource(at: doc2, intoSpaceID: imp1.space.id)

        await coordMac.setEnabled(true)
        await coordPhone.setEnabled(true)

        // Both devices edit OFFLINE before syncing again:
        // Mac advances Source 1 progress and creates tag "重点" + annotation on Source 1.
        let t1 = Date.now.addingTimeInterval(10)
        let loc1 = Locator(sourceID: imp1.source.id, snapshotID: imp1.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"])
        try dbMac.saveReadingProgress(
            ReadingProgress(
                sourcePositions: [imp1.source.id: SourcePosition(sourceID: imp1.source.id, locator: loc1, updatedAt: t1, progressFraction: 0.4)],
                lastActiveAt: t1
            ),
            spaceID: imp1.space.id
        )
        let macTagID = try await dbMac.createNotesTag(name: "重点")
        let macAnn = Annotation(
            id: "ann-mac-offline",
            spaceID: imp1.space.id,
            sourceID: imp1.source.id,
            snapshotID: imp1.snapshot.id,
            kind: .note,
            locator: loc1,
            anchorState: .current,
            selectedText: nil,
            note: "Mac 离线笔记",
            color: nil,
            createdAt: t1,
            updatedAt: t1
        )
        try dbMac.saveAnnotation(macAnn)
        try await dbMac.editNote(id: macAnn.id, expectedUpdatedAt: macAnn.updatedAt, note: "Mac 离线笔记", tagIDs: [macTagID])

        // iPhone advances Source 2 progress and independently creates tag "重点" (different UUID!) + annotation on Source 2.
        let t2 = Date.now.addingTimeInterval(20)
        let loc2 = Locator(sourceID: imp2.source.id, snapshotID: imp2.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"])
        try dbPhone.saveReadingProgress(
            ReadingProgress(
                sourcePositions: [imp2.source.id: SourcePosition(sourceID: imp2.source.id, locator: loc2, updatedAt: t2, progressFraction: 0.85)],
                lastActiveAt: t2
            ),
            spaceID: imp1.space.id
        )
        let phoneTagID = try await dbPhone.createNotesTag(name: "重点")
        XCTAssertNotEqual(macTagID, phoneTagID)
        let phoneAnn = Annotation(
            id: "ann-phone-offline",
            spaceID: imp1.space.id,
            sourceID: imp2.source.id,
            snapshotID: imp2.snapshot.id,
            kind: .note,
            locator: loc2,
            anchorState: .current,
            selectedText: nil,
            note: "iPhone 离线笔记",
            color: nil,
            createdAt: t2,
            updatedAt: t2
        )
        try dbPhone.saveAnnotation(phoneAnn)
        try await dbPhone.editNote(id: phoneAnn.id, expectedUpdatedAt: phoneAnn.updatedAt, note: "iPhone 离线笔记", tagIDs: [phoneTagID])

        // Both sync (2 rounds to converge merged progress back to Mac).
        await coordMac.syncNow()
        await coordPhone.syncNow()
        await coordMac.syncNow()

        // Verify BOTH Source 1 (0.4) AND Source 2 (0.85) progress survive on BOTH devices!
        let macProgress = try dbMac.fetchReadingProgress(spaceID: imp1.space.id)
        let phoneProgress = try dbPhone.fetchReadingProgress(spaceID: imp1.space.id)
        XCTAssertEqual(macProgress.sourcePositions[imp1.source.id]?.progressFraction, 0.4)
        XCTAssertEqual(macProgress.sourcePositions[imp2.source.id]?.progressFraction, 0.85)
        XCTAssertEqual(phoneProgress.sourcePositions[imp1.source.id]?.progressFraction, 0.4)
        XCTAssertEqual(phoneProgress.sourcePositions[imp2.source.id]?.progressFraction, 0.85)

        // Verify BOTH annotations survive and tag collision converged to 1 canonical tag cleanly!
        XCTAssertEqual(Set(try dbMac.fetchAnnotations(spaceID: imp1.space.id).map(\.id)), Set(["ann-mac-offline", "ann-phone-offline"]))
        XCTAssertEqual(Set(try dbPhone.fetchAnnotations(spaceID: imp1.space.id).map(\.id)), Set(["ann-mac-offline", "ann-phone-offline"]))
        let convergedPhoneTags = try await dbPhone.notesTags()
        XCTAssertEqual(convergedPhoneTags.count, 1)
        XCTAssertEqual(convergedPhoneTags[0].name, "重点")

        await coordMac.stop()
        await coordPhone.stop()
    }

    // MARK: - 6. Tombstones, Detach-Source Space Migration & Out-Of-Order Delivery

    func testTombstonesOutOfOrderDeliveryAndLocalOnlyExclusion() async throws {
        let server = InMemoryCloudSyncServer()
        await server.setDeliverOutOfOrder(true)

        let (dbMac, libMac) = try makeTestLibrary(name: "tomb-mac")
        let (dbPhone, _) = try makeTestLibrary(name: "tomb-phone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let coordMac = SyncCoordinator(
            database: dbMac,
            transport: InMemoryCloudSyncTransport(server: server, database: dbMac, storagePolicy: policy),
            storagePolicy: policy
        )
        let coordPhone = SyncCoordinator(
            database: dbPhone,
            transport: InMemoryCloudSyncTransport(server: server, database: dbPhone, storagePolicy: policy),
            storagePolicy: policy
        )
        await coordMac.start()
        await coordPhone.start()

        // Seed strictly local-only data on Mac (Provider profile + access bookmark + capture receipt).
        try dbMac.saveProviderProfile(
            ProviderProfile(
                id: "secret-provider",
                displayName: "Private OpenAI",
                kind: .openAIResponses,
                endpoint: URL(string: "https://api.openai.com/v1"),
                modelID: "gpt-5",
                keychainReference: "keychain-secret-ref",
                isDefault: true,
                contextWindow: 128_000,
                timeoutSeconds: 60,
                capabilities: [],
                lastTestedAt: nil,
                lastTestSucceeded: nil,
                createdAt: .now,
                updatedAt: .now
            )
        )

        let fixtureDir = try makeTempDir(prefix: "tomb-files")
        let doc = try makeFile(in: fixtureDir, name: "Notes.md", contents: "# Notes\nLine two.")
        let imported = try await libMac.importLocalSource(at: doc)
        try dbMac.saveSourceAccessBookmark(Data("local-os-bookmark".utf8), sourceID: imported.source.id)

        let locator = Locator(sourceID: imported.source.id, snapshotID: imported.snapshot.id, adapterID: "markdown", payload: ["startLine": "1"])
        let ann = Annotation(
            id: "ann-delete-me",
            spaceID: imported.space.id,
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id,
            kind: .bookmark,
            locator: locator,
            anchorState: .current,
            selectedText: nil,
            note: "待删书签",
            color: nil,
            createdAt: .now,
            updatedAt: .now
        )
        try dbMac.saveAnnotation(ann)

        // Sync under OUT-OF-ORDER server delivery.
        await coordMac.setEnabled(true)
        await coordPhone.setEnabled(true)

        // Verify local-only ProviderProfile & access bookmark NEVER reached iPhone or CloudKit server!
        XCTAssertTrue(try dbPhone.fetchProviderProfiles().isEmpty)
        XCTAssertNil(try dbPhone.sourceAccessBookmark(sourceID: imported.source.id))
        let storedKeys = await server.allStoredKeys()
        XCTAssertTrue(storedKeys.allSatisfy { SyncRecordType.allCases.contains($0.type) })

        // Verify out-of-order delivery still converged the annotation cleanly!
        XCTAssertEqual(try dbPhone.fetchAnnotations(spaceID: imported.space.id).map(\.id), ["ann-delete-me"])

        // Delete annotation on Mac -> propagates tombstone to iPhone.
        try dbMac.deleteAnnotation(id: ann.id, spaceID: imported.space.id)
        await coordMac.syncNow()
        await coordPhone.syncNow()
        XCTAssertTrue(try dbPhone.fetchAnnotations(spaceID: imported.space.id).isEmpty)

        // Stale older upsert cannot resurrect the deleted annotation!
        let mergeEnginePhone = SyncMergeEngine(database: dbPhone, storagePolicy: policy)
        let staleUpsert = SyncEnvelope(
            key: SyncRecordKey(type: .annotation, recordID: ann.id),
            updatedAt: ann.updatedAt.addingTimeInterval(-60),
            modifiedByDeviceID: "stale-device",
            payload: .annotation(ann)
        )
        let applyResult = try mergeEnginePhone.apply(batch: SyncRemoteBatch(upserts: [staleUpsert]))
        XCTAssertEqual(applyResult.appliedCount, 0)
        XCTAssertTrue(try dbPhone.fetchAnnotations(spaceID: imported.space.id).isEmpty)

        // Reset sync state preserves all local Library records.
        await coordPhone.resetSyncState()
        XCTAssertEqual(try dbPhone.fetchSpaces().count, 1)
        XCTAssertEqual(try dbPhone.fetchSources().count, 1)

        await coordMac.stop()
        await coordPhone.stop()
    }

    // MARK: - 7. AppModel End-to-End Sync + Auto FTS Rebuild + Entitlement Degradation

    @MainActor
    func testAppModelSyncRebuildsLocalFTSAndDegradesSafelyWithoutEntitlement() async throws {
        let server = InMemoryCloudSyncServer()
        let rootA = try makeTempDir(prefix: "appmodel-a")
        let rootB = try makeTempDir(prefix: "appmodel-b")
        let rootNoEnt = try makeTempDir(prefix: "appmodel-no-ent")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let modelA = AppModel(
            libraryRootURL: rootA,
            syncTransportFactory: { db in
                InMemoryCloudSyncTransport(server: server, database: db, storagePolicy: policy)
            },
            automaticBootstrap: false
        )
        let modelB = AppModel(
            libraryRootURL: rootB,
            syncTransportFactory: { db in
                InMemoryCloudSyncTransport(server: server, database: db, storagePolicy: policy)
            },
            automaticBootstrap: false
        )
        let modelNoEnt = AppModel(
            libraryRootURL: rootNoEnt,
            automaticBootstrap: false
        )

        await modelA.bootstrap()
        await modelB.bootstrap()
        await modelNoEnt.bootstrap()

        // Model without CloudKit entitlement degrades safely to `.unavailable` on toggle.
        modelNoEnt.setCloudSyncEnabled(true)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertFalse(modelNoEnt.syncStatus.availability.isUsable)
        if case .unavailable = modelNoEnt.syncStatus.phase {
            // Expected graceful degradation.
        } else {
            XCTFail("Expected .unavailable phase without entitlement, got \(modelNoEnt.syncStatus.phase)")
        }

        // Model A imports a Markdown file with a unique search token and syncs.
        let fixtureDir = try makeTempDir(prefix: "appmodel-fixture")
        let mdFile = try makeFile(
            in: fixtureDir,
            name: "SyncSearch.md",
            contents: "# Synced Document\n\nQuantumPhoenixSyncToken lives inside this paragraph.\n"
        )
        let libA = try XCTUnwrap(modelA.managedLibrary)
        let imported = try await libA.importLocalSource(at: mdFile)
        try modelA.reloadLibraryState()

        await modelA.syncCoordinator?.setEnabled(true)
        await modelB.syncCoordinator?.setEnabled(true)

        // Wait briefly for Model B's handleSyncRemoteApplied to reload state and rebuild local FTS5!
        var foundFTS = false
        for _ in 0..<40 {
            if let dbB = modelB.database {
                let hits = (try? dbB.searchObservations(query: "QuantumPhoenixSyncToken")) ?? []
                if !hits.isEmpty {
                    foundFTS = true
                    break
                }
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(modelB.spaces.count, 1)
        XCTAssertEqual(modelB.sources.first?.id, imported.source.id)
        XCTAssertTrue(foundFTS, "Receiving device should automatically rebuild local FTS5 index for synced snapshot")

        await modelA.syncCoordinator?.stop()
        await modelB.syncCoordinator?.stop()
        await modelNoEnt.syncCoordinator?.stop()
    }

    // MARK: - 8. Detach-Source Standalone Space Sync & Debounced Auto-Push

    func testDetachUnsharedSourceSyncsStandaloneSpaceAndDebouncedEditAutoPushes() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbMac, libMac) = try makeTestLibrary(name: "detach-mac")
        let (dbPhone, _) = try makeTestLibrary(name: "detach-phone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )
        let fastConfig = SyncConfiguration(debounceSeconds: 0.08)

        let coordMac = SyncCoordinator(
            database: dbMac,
            transport: InMemoryCloudSyncTransport(server: server, database: dbMac, storagePolicy: policy),
            configuration: fastConfig,
            storagePolicy: policy
        )
        let coordPhone = SyncCoordinator(
            database: dbPhone,
            transport: InMemoryCloudSyncTransport(server: server, database: dbPhone, storagePolicy: policy),
            configuration: fastConfig,
            storagePolicy: policy
        )
        await coordMac.start()
        await coordPhone.start()

        let fixtureDir = try makeTempDir(prefix: "detach-files")
        let doc1 = try makeFile(in: fixtureDir, name: "Alpha.md", contents: "# Alpha\nImportant note target.")
        let doc2 = try makeFile(in: fixtureDir, name: "Beta.md", contents: "# Beta\nSecondary file.")
        let imp1 = try await libMac.importLocalSource(at: doc1)
        _ = try await libMac.importLocalSource(at: doc2, intoSpaceID: imp1.space.id)

        let loc1 = Locator(sourceID: imp1.source.id, snapshotID: imp1.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"])
        let ann = Annotation(
            id: "ann-survives-detach",
            spaceID: imp1.space.id,
            sourceID: imp1.source.id,
            snapshotID: imp1.snapshot.id,
            kind: .note,
            locator: loc1,
            anchorState: .current,
            selectedText: nil,
            note: "移出空间后必须保留并同步到手机",
            color: nil,
            createdAt: .now,
            updatedAt: .now
        )
        try dbMac.saveAnnotation(ann)

        await coordMac.setEnabled(true)
        await coordPhone.setEnabled(true)

        // Detach unshared doc1 from original space on Mac, then delete original space.
        // Do NOT manually call coordMac.syncNow() — verify the debounced local-mutation hook pushes automatically!
        _ = try dbMac.detachSourceFromSpace(sourceID: imp1.source.id, spaceID: imp1.space.id)
        try dbMac.deleteSpaceRecord(id: imp1.space.id)

        // Wait for debounced auto-push on Mac to drain pending uploads to 0.
        var macDrained = false
        for _ in 0..<30 {
            if await coordMac.currentStatus().pendingUploadCount == 0 {
                macDrained = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(macDrained, "Debounced local mutation observer should auto-push without manual syncNow()")

        // Phone pulls and verifies: original space deleted, standalone space exists, and annotation survived intact!
        await coordPhone.syncNow()
        let phoneSpaces = try dbPhone.fetchSpaces()
        XCTAssertEqual(phoneSpaces.count, 1)
        XCTAssertNotEqual(phoneSpaces[0].id, imp1.space.id)
        let survivingAnnotations = try dbPhone.fetchAnnotations(spaceID: phoneSpaces[0].id)
        XCTAssertEqual(survivingAnnotations.map(\.id), ["ann-survives-detach"])
        XCTAssertEqual(survivingAnnotations.first?.note, "移出空间后必须保留并同步到手机")

        await coordMac.stop()
        await coordPhone.stop()
    }

    // MARK: - 9. PR #38 Review Regression Tests (All 8 P1/P2 Fixes)

    func testInFlightMutationPreservedWhenUploadAckArrivesForOlderVersion() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbMac, libMac) = try makeTestLibrary(name: "inflight-mac")
        let (dbPhone, _) = try makeTestLibrary(name: "inflight-phone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let coordMac = SyncCoordinator(
            database: dbMac,
            transport: InMemoryCloudSyncTransport(server: server, database: dbMac, storagePolicy: policy),
            storagePolicy: policy
        )
        let coordPhone = SyncCoordinator(
            database: dbPhone,
            transport: InMemoryCloudSyncTransport(server: server, database: dbPhone, storagePolicy: policy),
            storagePolicy: policy
        )
        await coordMac.start()
        await coordPhone.start()

        let fixtureDir = try makeTempDir(prefix: "inflight-files")
        let doc = try makeFile(in: fixtureDir, name: "InFlight.md", contents: "# In-Flight\nBody.")
        let imp = try await libMac.importLocalSource(at: doc)
        let loc = Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "1"])
        let t0 = Date.now
        var ann = Annotation(
            id: "ann-inflight",
            spaceID: imp.space.id,
            sourceID: imp.source.id,
            snapshotID: imp.snapshot.id,
            kind: .note,
            locator: loc,
            anchorState: .current,
            selectedText: nil,
            note: "v1-uploading",
            color: nil,
            createdAt: t0,
            updatedAt: t0
        )
        try dbMac.saveAnnotation(ann)
        await coordMac.setEnabled(true)
        await coordPhone.setEnabled(true)

        // Mutate to v2, and inject a v3 local edit WHILE v2 is mid-upload on the server!
        let v2Date = t0.addingTimeInterval(5)
        let v3Date = t0.addingTimeInterval(10)
        ann.note = "v2-stale"
        ann.updatedAt = v2Date
        try dbMac.saveAnnotation(ann)

        let injectedOnce = LockBox(false)
        let v3Ann = Annotation(
            id: ann.id,
            spaceID: ann.spaceID,
            sourceID: ann.sourceID,
            snapshotID: ann.snapshotID,
            kind: ann.kind,
            locator: ann.locator,
            anchorState: ann.anchorState,
            selectedText: ann.selectedText,
            note: "v3-edited-while-uploading",
            color: ann.color,
            createdAt: ann.createdAt,
            updatedAt: v3Date
        )
        await server.setOnBeforeUpsert { key in
            guard key == SyncRecordKey(type: .annotation, recordID: "ann-inflight") else { return }
            let shouldInject = injectedOnce.withLock { already -> Bool in
                if already { return false }
                already = true
                return true
            }
            if shouldInject {
                try? dbMac.saveAnnotation(v3Ann)
            }
        }

        // First sync uploads v2; because v3 mutated the outbox while v2 was in flight,
        // the mismatching mutationToken keeps v3 in the outbox and the next pass/sync pushes v3!
        await coordMac.syncNow()
        await coordPhone.syncNow()
        let phoneNote = try dbPhone.fetchAnnotations(spaceID: imp.space.id).first?.note
        XCTAssertEqual(phoneNote, "v3-edited-while-uploading")

        await coordMac.stop()
        await coordPhone.stop()
    }

    func testFirstSyncAdoptsOlderRemoteReadingProgressAndPropagatesPrimaryRoleReset() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbMac, libMac) = try makeTestLibrary(name: "prog-adopt-mac")
        let (dbPhone, _) = try makeTestLibrary(name: "prog-adopt-phone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let coordMac = SyncCoordinator(
            database: dbMac,
            transport: InMemoryCloudSyncTransport(server: server, database: dbMac, storagePolicy: policy),
            storagePolicy: policy
        )
        let coordPhone = SyncCoordinator(
            database: dbPhone,
            transport: InMemoryCloudSyncTransport(server: server, database: dbPhone, storagePolicy: policy),
            storagePolicy: policy
        )
        await coordMac.start()
        await coordPhone.start()

        let fixtureDir = try makeTempDir(prefix: "prog-adopt-files")
        let doc = try makeFile(in: fixtureDir, name: "Goal.md", contents: "# Goal\nParagraph.")
        let imp = try await libMac.importLocalSource(at: doc)
        let loc = Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"])

        // Mac saves historical progress (1 hour in the past!) with non-default goal, graph/unit/plan, and .reference role.
        let oneHourAgo = Date.now.addingTimeInterval(-3_600)
        let initialProgress = ReadingProgress(
            graphVersion: "graph-v4",
            activeGoal: .review,
            currentUnitID: "unit-9",
            currentPlanStepID: "step-4",
            units: ["unit-9": UnitProgress(unitID: "unit-9", state: .reading, fraction: 0.5, updatedAt: oneHourAgo)],
            sourcePositions: [imp.source.id: SourcePosition(sourceID: imp.source.id, locator: loc, updatedAt: oneHourAgo, progressFraction: 0.5)],
            sourceRoles: [imp.source.id: .reference],
            lastActiveAt: oneHourAgo
        )
        try dbMac.saveReadingProgress(initialProgress, spaceID: imp.space.id)

        await coordMac.setEnabled(true)
        await coordPhone.setEnabled(true)

        // Device B had NO local reading_progress row: it MUST adopt remote activeGoal and roles
        // without treating synthetic `.empty` (Date.now) as a newer edit, while keeping device-local
        // graph/plan activation fields (`graphVersion`/`currentUnitID`/`currentPlanStepID`) nil
        // so graphs and routes always require explicit local adoption.
        let phoneInitial = try dbPhone.fetchReadingProgress(spaceID: imp.space.id)
        XCTAssertEqual(phoneInitial.activeGoal, .review)
        XCTAssertNil(phoneInitial.graphVersion)
        XCTAssertNil(phoneInitial.currentUnitID)
        XCTAssertNil(phoneInitial.currentPlanStepID)
        XCTAssertEqual(phoneInitial.role(for: imp.source.id), .reference)

        // Now Phone updates goal at a newer timestamp (with nil local graphVersion) and syncs
        // back to Mac: Mac MUST adopt the newer goal while preserving its own local graph route!
        var phoneUpdated = phoneInitial
        phoneUpdated.activeGoal = .quickOverview
        phoneUpdated.lastActiveAt = Date.now.addingTimeInterval(5)
        try dbPhone.saveReadingProgress(phoneUpdated, spaceID: imp.space.id)

        await coordPhone.syncNow()
        await coordMac.syncNow()

        let macAfterPhoneUpdate = try dbMac.fetchReadingProgress(spaceID: imp.space.id)
        XCTAssertEqual(macAfterPhoneUpdate.activeGoal, .quickOverview)
        XCTAssertEqual(macAfterPhoneUpdate.graphVersion, "graph-v4")
        XCTAssertEqual(macAfterPhoneUpdate.currentUnitID, "unit-9")
        XCTAssertEqual(macAfterPhoneUpdate.currentPlanStepID, "step-4")

        // Now Mac explicitly resets source role back to `.primary` (by removing key from `sourceRoles`).
        var resetProgress = macAfterPhoneUpdate
        resetProgress.sourceRoles[imp.source.id] = nil
        resetProgress.lastActiveAt = Date.now.addingTimeInterval(10)
        try dbMac.saveReadingProgress(resetProgress, spaceID: imp.space.id)

        await coordMac.syncNow()
        await coordPhone.syncNow()

        let phoneAfterReset = try dbPhone.fetchReadingProgress(spaceID: imp.space.id)
        XCTAssertEqual(phoneAfterReset.role(for: imp.source.id), .primary)
        XCTAssertNil(phoneAfterReset.sourceRoles[imp.source.id])

        await coordMac.stop()
        await coordPhone.stop()
    }

    func testTransientBlobInstallFailureRetriesAndRecoversOnSubsequentSync() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbMac, libMac) = try makeTestLibrary(name: "retry-blob-mac")
        let (dbPhone, _) = try makeTestLibrary(name: "retry-blob-phone")
        let fullPolicy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        // Phone initially reports 0 free bytes so blob install fails transiently.
        let freeSpace = LockBox<Int64>(0)
        let phonePolicy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 10_000,
            capacityProvider: { _ in freeSpace.withLock { $0 } }
        )

        let coordMac = SyncCoordinator(
            database: dbMac,
            transport: InMemoryCloudSyncTransport(server: server, database: dbMac, storagePolicy: fullPolicy),
            storagePolicy: fullPolicy
        )
        let coordPhone = SyncCoordinator(
            database: dbPhone,
            transport: InMemoryCloudSyncTransport(server: server, database: dbPhone, storagePolicy: phonePolicy),
            storagePolicy: phonePolicy
        )
        await coordMac.start()
        await coordPhone.start()

        let fixtureDir = try makeTempDir(prefix: "retry-blob-files")
        let doc = try makeFile(in: fixtureDir, name: "Recoverable.md", contents: "# Recoverable\nDisk full recovery.")
        let imp = try await libMac.importLocalSource(at: doc)
        await coordMac.setEnabled(true)

        // First sync on Phone fails blob installation due to insufficient free space,
        // even though zone sequence advances past the immutable blob record.
        await coordPhone.setEnabled(true)
        let failedBlob = try XCTUnwrap(try dbPhone.syncBlobState(digest: imp.snapshot.digest))
        XCTAssertEqual(failedBlob.state, .failed)
        XCTAssertTrue(failedBlob.isRetryable)
        XCTAssertEqual(try dbPhone.fetchSources().first?.managedState, .processing)

        // User frees disk space and runs a normal sync (NO resetSyncState needed!).
        freeSpace.withLock { $0 = 10 * 1024 * 1024 * 1024 }
        await coordPhone.syncNow()

        let recoveredBlob = try XCTUnwrap(try dbPhone.syncBlobState(digest: imp.snapshot.digest))
        XCTAssertEqual(recoveredBlob.state, .available)
        XCTAssertEqual(try dbPhone.fetchSources().first?.managedState, .ready)
        let phoneSnap = try XCTUnwrap(try dbPhone.fetchSnapshots(sourceID: imp.source.id).first)
        let relPath = try XCTUnwrap(phoneSnap.managedRelativePath)
        let installedText = try String(contentsOf: try dbPhone.layout.url(forRelativePath: relPath), encoding: .utf8)
        XCTAssertEqual(installedText, "# Recoverable\nDisk full recovery.")

        await coordMac.stop()
        await coordPhone.stop()
    }

    func testPartialSpaceMembershipDefersProgressAndTagAliasesPersistAcrossBatches() async throws {
        let (dbPhone, _) = try makeTestLibrary(name: "defer-alias-phone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )
        let mergeEngine = SyncMergeEngine(database: dbPhone, storagePolicy: policy)
        let now = Date.now
        let digest1 = String(repeating: "1", count: 64)
        let digest2 = String(repeating: "2", count: 64)

        let space = ReadingSpace(id: "sp-multi", title: "双材料空间", createdAt: now, updatedAt: now)
        let src1 = Source(id: "src-1", displayName: "One.md", originKind: .localFile, originURL: nil, managedState: .ready, latestSnapshotID: "snap-1", createdAt: now, updatedAt: now)
        let src2 = Source(id: "src-2", displayName: "Two.md", originKind: .localFile, originURL: nil, managedState: .ready, latestSnapshotID: "snap-2", createdAt: now, updatedAt: now)
        let snap1 = SourceSnapshot(id: "snap-1", sourceID: "src-1", revision: digest1, revisionKind: .contentDigest, digest: digest1, observedAt: now, origin: nil, managedRelativePath: nil, byteCount: 10)
        let snap2 = SourceSnapshot(id: "snap-2", sourceID: "src-2", revision: digest2, revisionKind: .contentDigest, digest: digest2, observedAt: now, origin: nil, managedRelativePath: nil, byteCount: 10)
        let loc1 = Locator(sourceID: "src-1", snapshotID: "snap-1", adapterID: "markdown", payload: ["startLine": "10"])
        let loc2 = Locator(sourceID: "src-2", snapshotID: "snap-2", adapterID: "markdown", payload: ["startLine": "20"])

        // Create local canonical tag "核心" with earlier timestamp.
        let canonicalLocalTagID = try await dbPhone.createNotesTag(name: "核心")

        // Batch 1: Space + Source 1 + Snapshot 1 + Membership 1 + Progress referencing BOTH Source 1 & Source 2
        // PLUS a colliding remote tag "核心" (later timestamp, losing ID "remote-losing-tag") + Annotation 1.
        let progress = ReadingProgress(
            sourcePositions: [
                "src-1": SourcePosition(sourceID: "src-1", locator: loc1, updatedAt: now, progressFraction: 0.3),
                "src-2": SourcePosition(sourceID: "src-2", locator: loc2, updatedAt: now, progressFraction: 0.7),
            ],
            lastActiveAt: now
        )
        let ann1 = Annotation(
            id: "ann-alias-1",
            spaceID: space.id,
            sourceID: src1.id,
            snapshotID: snap1.id,
            kind: .note,
            locator: loc1,
            anchorState: .current,
            selectedText: nil,
            note: "跨批次标签别名测试",
            color: nil,
            createdAt: now,
            updatedAt: now
        )
        let batch1 = SyncRemoteBatch(upserts: [
            SyncEnvelope(key: .init(type: .readingSpace, recordID: space.id), updatedAt: now, modifiedByDeviceID: "mac", payload: .readingSpace(space)),
            SyncEnvelope(key: .init(type: .source, recordID: src1.id), updatedAt: now, modifiedByDeviceID: "mac", payload: .source(src1)),
            SyncEnvelope(key: .init(type: .snapshot, recordID: snap1.id), updatedAt: now, modifiedByDeviceID: "mac", payload: .snapshot(snap1)),
            SyncEnvelope(key: .init(type: .spaceSource, recordID: SyncRecordKey.spaceSourceID(spaceID: space.id, sourceID: src1.id)), updatedAt: now, modifiedByDeviceID: "mac", payload: .spaceSource(.init(spaceID: space.id, sourceID: src1.id, position: 0, addedAt: now))),
            SyncEnvelope(key: .init(type: .readingProgress, recordID: space.id), updatedAt: now, modifiedByDeviceID: "mac", payload: .readingProgress(.init(spaceID: space.id, progress: progress))),
            SyncEnvelope(key: .init(type: .annotationTag, recordID: "remote-losing-tag"), updatedAt: now.addingTimeInterval(60), modifiedByDeviceID: "mac", payload: .annotationTag(.init(id: "remote-losing-tag", name: "核心", normalizedName: "核心", createdAt: now.addingTimeInterval(60)))),
            SyncEnvelope(key: .init(type: .annotation, recordID: ann1.id), updatedAt: now, modifiedByDeviceID: "mac", payload: .annotation(ann1)),
        ])
        let res1 = try mergeEngine.apply(batch: batch1)
        // Progress MUST be deferred (not truncated!) because src-2 has not arrived yet.
        XCTAssertGreaterThanOrEqual(res1.deferredCount, 1)
        XCTAssertTrue(try dbPhone.fetchReadingProgress(spaceID: space.id).sourcePositions.isEmpty)

        // Batch 2 (completely separate fetch batch!): Source 2 + Snapshot 2 + Membership 2
        // AND tag link referencing the losing tag ID "remote-losing-tag"!
        let batch2 = SyncRemoteBatch(upserts: [
            SyncEnvelope(key: .init(type: .source, recordID: src2.id), updatedAt: now, modifiedByDeviceID: "mac", payload: .source(src2)),
            SyncEnvelope(key: .init(type: .snapshot, recordID: snap2.id), updatedAt: now, modifiedByDeviceID: "mac", payload: .snapshot(snap2)),
            SyncEnvelope(key: .init(type: .spaceSource, recordID: SyncRecordKey.spaceSourceID(spaceID: space.id, sourceID: src2.id)), updatedAt: now, modifiedByDeviceID: "mac", payload: .spaceSource(.init(spaceID: space.id, sourceID: src2.id, position: 1, addedAt: now))),
            SyncEnvelope(key: .init(type: .annotationTagLink, recordID: SyncRecordKey.tagLinkID(annotationID: ann1.id, tagID: "remote-losing-tag")), updatedAt: now, modifiedByDeviceID: "mac", payload: .annotationTagLink(.init(annotationID: ann1.id, tagID: "remote-losing-tag"))),
        ])
        _ = try mergeEngine.apply(batch: batch2)

        // Deferred progress replayed with BOTH Source 1 AND Source 2 intact!
        let finalProgress = try dbPhone.fetchReadingProgress(spaceID: space.id)
        XCTAssertEqual(finalProgress.sourcePositions["src-1"]?.progressFraction, 0.3)
        XCTAssertEqual(finalProgress.sourcePositions["src-2"]?.progressFraction, 0.7)

        // Cross-batch tag link resolved through persisted `sync_tag_aliases` to canonicalLocalTagID!
        let fetchedEntry = try await dbPhone.notesEntry(id: ann1.id)
        let noteEntry = try XCTUnwrap(fetchedEntry)
        XCTAssertEqual(noteEntry.tags.map(\.id), [canonicalLocalTagID])
        XCTAssertEqual(try dbPhone.deferredSyncRecordCount(), 0)
    }

    func testResetSyncMetadataPreservesPendingTombstonesAndDrainsOver500Records() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbMac, libMac) = try makeTestLibrary(name: "reset-tranche-mac")
        let (dbPhone, _) = try makeTestLibrary(name: "reset-tranche-phone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let coordMac = SyncCoordinator(
            database: dbMac,
            transport: InMemoryCloudSyncTransport(server: server, database: dbMac, storagePolicy: policy),
            storagePolicy: policy
        )
        let coordPhone = SyncCoordinator(
            database: dbPhone,
            transport: InMemoryCloudSyncTransport(server: server, database: dbPhone, storagePolicy: policy),
            storagePolicy: policy
        )
        await coordMac.start()
        await coordPhone.start()

        let fixtureDir = try makeTempDir(prefix: "reset-tranche-files")
        let doc = try makeFile(in: fixtureDir, name: "Bulk.md", contents: "# Bulk\nLine 1.")
        let imp = try await libMac.importLocalSource(at: doc)
        let loc = Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "1"])
        let doomed = Annotation(
            id: "ann-deleted-before-reset",
            spaceID: imp.space.id,
            sourceID: imp.source.id,
            snapshotID: imp.snapshot.id,
            kind: .bookmark,
            locator: loc,
            anchorState: .current,
            selectedText: nil,
            note: "待删",
            color: nil,
            createdAt: .now,
            updatedAt: .now
        )
        try dbMac.saveAnnotation(doomed)
        await coordMac.setEnabled(true)
        await coordPhone.setEnabled(true)
        XCTAssertEqual(try dbPhone.fetchAnnotations(spaceID: imp.space.id).map(\.id), ["ann-deleted-before-reset"])

        // Delete `doomed` locally on Mac, then immediately reset sync state BEFORE pushing!
        try dbMac.deleteAnnotation(id: doomed.id, spaceID: imp.space.id)
        // Also seed 520 history entries (> 500 tranche limit) to prove full multi-tranche outbox drain.
        for idx in 0..<520 {
            try dbMac.recordReadingHistory(
                ReadingHistoryEntry(
                    id: "hist-bulk-\(idx)",
                    spaceID: imp.space.id,
                    sourceID: imp.source.id,
                    snapshotID: imp.snapshot.id,
                    locator: loc,
                    openedAt: Date.now.addingTimeInterval(Double(idx)),
                    durationSeconds: 1
                )
            )
        }

        await coordMac.resetSyncState()
        XCTAssertEqual(try dbMac.pendingSyncChangeCount(), 0, "All >500 pending records and retained tombstones must drain cleanly")

        await coordPhone.syncNow()
        XCTAssertTrue(
            try dbPhone.fetchAnnotations(spaceID: imp.space.id).isEmpty,
            "Tombstone retained across resetSyncState must still propagate deletion to iPhone"
        )

        await coordMac.stop()
        await coordPhone.stop()
    }

    // MARK: - 10. PR #38 Round-2 Review Regression Tests (All 5 P2 Fixes)

    func testThreeDeviceTransitiveTagAliasChainPreservedAcrossCanonicalReplacementAndCompetingRename() async throws {
        let (dbPhone, libPhone) = try makeTestLibrary(name: "tag-chain-phone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )
        let mergeEngine = SyncMergeEngine(database: dbPhone, storagePolicy: policy)
        let fixtureDir = try makeTempDir(prefix: "tag-chain-files")
        let doc = try makeFile(in: fixtureDir, name: "TagChain.md", contents: "# Tag Chain\nBody.")
        let imp = try await libPhone.importLocalSource(at: doc)
        let loc = Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "1"])
        let ann = Annotation(
            id: "ann-chain",
            spaceID: imp.space.id,
            sourceID: imp.source.id,
            snapshotID: imp.snapshot.id,
            kind: .note,
            locator: loc,
            anchorState: .current,
            selectedText: nil,
            note: "三端标签别名测试",
            color: nil,
            createdAt: .now,
            updatedAt: .now
        )
        try dbPhone.saveAnnotation(ann)

        let tA = Date.now.addingTimeInterval(-300) // Earliest -> canonical winner A
        let tB = Date.now.addingTimeInterval(-200) // Middle -> initially canonical B
        let tC = Date.now.addingTimeInterval(-100) // Latest -> aliased C -> B -> A

        // Step 1: Receive B (canonical) and C (aliased C -> B).
        _ = try mergeEngine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: .init(type: .annotationTag, recordID: "tag-B"),
                updatedAt: tB,
                modifiedByDeviceID: "dev-b",
                payload: .annotationTag(.init(id: "tag-B", name: "关键", normalizedName: "关键", createdAt: tB, updatedAt: tB))
            ),
            SyncEnvelope(
                key: .init(type: .annotationTag, recordID: "tag-C"),
                updatedAt: tC,
                modifiedByDeviceID: "dev-c",
                payload: .annotationTag(.init(id: "tag-C", name: "关键", normalizedName: "关键", createdAt: tC, updatedAt: tC))
            ),
        ]))

        // Step 2: Receive earlier-created A -> replaces B as canonical!
        // `C -> B` MUST redirect to `C -> A` BEFORE B is deleted (so ON DELETE CASCADE does not wipe C!).
        _ = try mergeEngine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: .init(type: .annotationTag, recordID: "tag-A"),
                updatedAt: tA,
                modifiedByDeviceID: "dev-a",
                payload: .annotationTag(.init(id: "tag-A", name: "关键", normalizedName: "关键", createdAt: tA, updatedAt: tA))
            ),
        ]))

        // Step 3: Later batch brings a tag link referencing C -> must resolve cleanly to A!
        _ = try mergeEngine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: .init(type: .annotationTagLink, recordID: SyncRecordKey.tagLinkID(annotationID: ann.id, tagID: "tag-C")),
                updatedAt: .now,
                modifiedByDeviceID: "dev-c",
                payload: .annotationTagLink(.init(annotationID: ann.id, tagID: "tag-C"))
            ),
        ]))
        let entry = try await dbPhone.notesEntry(id: ann.id)
        XCTAssertEqual(entry?.tags.map(\.id), ["tag-A"])

        // Step 4: Competing offline rename on tag-A — local rename happens AFTER stale remote rename!
        try dbPhone.setCloudSyncEnabled(true)
        try await dbPhone.renameNotesTag(id: "tag-A", name: "本地最新名")
        let staleRemoteRenameTime = Date.now.addingTimeInterval(-30)
        _ = try mergeEngine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: .init(type: .annotationTag, recordID: "tag-A"),
                updatedAt: staleRemoteRenameTime,
                modifiedByDeviceID: "dev-other",
                payload: .annotationTag(.init(id: "tag-A", name: "过期远端名", normalizedName: "过期远端名", createdAt: tA, updatedAt: staleRemoteRenameTime))
            ),
        ]))
        let tagsAfterStale = try await dbPhone.notesTags()
        XCTAssertEqual(tagsAfterStale.first(where: { $0.id == "tag-A" })?.name, "本地最新名")
        XCTAssertNotNil(try dbPhone.pendingSyncChange(for: .init(type: .annotationTag, recordID: "tag-A")))
    }

    func testStaleSnapshotRemotePositionCannotEraseValidCurrentLocalPosition() {
        let now = Date.now
        let validLocalLocator = Locator(sourceID: "src-1", snapshotID: "snap-new", adapterID: "markdown", payload: ["startLine": "42"])
        let staleRemoteLocator = Locator(sourceID: "src-1", snapshotID: "snap-old", adapterID: "markdown", payload: ["startLine": "99"])

        let local = ReadingProgress(
            graphVersion: "local-g1",
            activeGoal: .systematic,
            currentUnitID: "u-local",
            currentPlanStepID: "s-local",
            sourcePositions: [
                "src-1": SourcePosition(
                    sourceID: "src-1",
                    locator: validLocalLocator,
                    updatedAt: now.addingTimeInterval(-60),
                    progressFraction: 0.5
                )
            ],
            lastActiveAt: now.addingTimeInterval(-60)
        )
        let remote = ReadingProgress(
            graphVersion: "remote-missing-g9",
            activeGoal: .quickOverview,
            currentUnitID: "u-remote",
            currentPlanStepID: "s-remote",
            sourcePositions: [
                "src-1": SourcePosition(
                    sourceID: "src-1",
                    locator: staleRemoteLocator,
                    updatedAt: now.addingTimeInterval(300), // Newer wall-clock time, but OLD snapshot!
                    progressFraction: 0.9
                )
            ],
            lastActiveAt: now.addingTimeInterval(300)
        )

        let merged = SyncMergeEngine.mergeReadingProgress(
            local: local,
            remote: remote,
            localDeviceID: "dev-a",
            remoteDeviceID: "dev-b",
            validSnapshotBySourceID: ["src-1": "snap-new"]
        )

        // Valid current-snapshot local position MUST survive (never wiped by newer old-snapshot remote position)!
        XCTAssertEqual(merged.sourcePositions["src-1"]?.locator.snapshotID, "snap-new")
        XCTAssertEqual(merged.sourcePositions["src-1"]?.progressFraction, 0.5)
        // Device-local active graph/unit/step MUST NEVER be overwritten by remote progress!
        XCTAssertEqual(merged.graphVersion, "local-g1")
        XCTAssertEqual(merged.currentUnitID, "u-local")
        XCTAssertEqual(merged.currentPlanStepID, "s-local")
        // Valid non-graph goal update still syncs cleanly!
        XCTAssertEqual(merged.activeGoal, .quickOverview)
    }

    func testDisablingSyncMidFetchCancelsActiveSyncAndPreventsUpload() async throws {
        let (db, lib) = try makeTestLibrary(name: "cancel-sync")
        let fixtureDir = try makeTempDir(prefix: "cancel-files")
        let doc = try makeFile(in: fixtureDir, name: "SecretDraft.md", contents: "# Draft\nDo not upload after disable.")
        _ = try await lib.importLocalSource(at: doc)

        let transport = BlockingFetchTestTransport()
        let coordinator = SyncCoordinator(database: db, transport: transport)
        await coordinator.start()

        // Start enabling sync in a background task — it will suspend inside `transport.syncNow()`.
        let enableTask = Task {
            await coordinator.setEnabled(true)
        }
        await transport.waitUntilFetchStarted()

        // User disables sync while fetch is suspended in flight!
        await coordinator.setEnabled(false)
        await transport.releaseFetch()
        await enableTask.value

        let didUploadAfterStop = await transport.didAttemptSendAfterStop
        XCTAssertFalse(didUploadAfterStop, "Stopping/disabling sync must cancel in-flight sync before upload")
        let status = await coordinator.currentStatus()
        XCTAssertFalse(status.isEnabled)
        XCTAssertEqual(status.phase, .disabled)
        await coordinator.stop()
    }

    // MARK: - 14. Round-3 Regression Tests

    func testSpaceDeletionBeforeReassignedAnnotationBatchPreservesTagLinks() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbMac, libMac) = try makeTestLibrary(name: "reassign-tag-mac")
        let (dbPhone, _) = try makeTestLibrary(name: "reassign-tag-phone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let fixtureDir = try makeTempDir(prefix: "reassign-tag-files")
        let doc = try makeFile(in: fixtureDir, name: "Shared.md", contents: "# Shared\nTagged note survives space deletion.\n")
        let docOther = try makeFile(in: fixtureDir, name: "Other.md", contents: "# Other\nSecond space anchor.\n")
        let imp = try await libMac.importLocalSource(at: doc)
        let impSpace2 = try await libMac.importLocalSource(at: docOther)
        try dbMac.attachSourceToSpace(sourceID: imp.source.id, spaceID: impSpace2.space.id)

        let tagID = try await dbMac.createNotesTag(name: "KeepMe")
        let now = Date.now
        let ann = Annotation(
            id: "ann-shared-tagged",
            spaceID: imp.space.id,
            sourceID: imp.source.id,
            snapshotID: imp.snapshot.id,
            kind: .highlight,
            locator: Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"]),
            anchorState: .current,
            selectedText: "Tagged note",
            note: "Important",
            createdAt: now,
            updatedAt: now
        )
        try dbMac.saveAnnotation(ann)
        try await dbMac.editNote(id: ann.id, expectedUpdatedAt: ann.updatedAt, note: "Important", tagIDs: [tagID])

        let coordMac = SyncCoordinator(
            database: dbMac,
            transport: InMemoryCloudSyncTransport(server: server, database: dbMac, storagePolicy: policy)
        )
        let coordPhone = SyncCoordinator(
            database: dbPhone,
            transport: InMemoryCloudSyncTransport(server: server, database: dbPhone, storagePolicy: policy)
        )
        await coordMac.start()
        await coordPhone.start()
        await coordMac.setEnabled(true)
        await coordPhone.setEnabled(true)

        // Verify baseline: Phone has annotation in Space 1 linked to KeepMe.
        let fetchedPhoneInitial = try await dbPhone.notesEntry(id: ann.id)
        let phoneInitialNote = try XCTUnwrap(fetchedPhoneInitial)
        XCTAssertEqual(phoneInitialNote.tags.map(\.id), [tagID])

        // Mac deletes Space 1 -> annotation moves to Space 2 and its tag link MUST be re-enqueued.
        try dbMac.deleteSpaceRecord(id: imp.space.id)

        // Deliver Space 1 deletion FIRST to Phone (cascading annotation & tag links locally),
        // then deliver the reassigned annotation + re-enqueued tag link in a separate second batch!
        let phoneEngine = SyncMergeEngine(database: dbPhone, storagePolicy: policy)
        let macDeviceID = try dbMac.syncDeviceID()
        let spaceDeleteTombstone = SyncTombstone(
            key: SyncRecordKey(type: .readingSpace, recordID: imp.space.id),
            deletedAt: Date.now.addingTimeInterval(1),
            deviceID: macDeviceID
        )
        _ = try phoneEngine.apply(batch: SyncRemoteBatch(deletes: [spaceDeleteTombstone]))
        XCTAssertTrue(try dbPhone.fetchAnnotations(spaceID: imp.space.id).isEmpty)

        // Confirm Mac's outbox includes BOTH the moved annotation AND its tag link!
        let macPending = try dbMac.pendingSyncChanges()
        let expectedLinkKey = SyncRecordKey(
            type: .annotationTagLink,
            recordID: SyncRecordKey.tagLinkID(annotationID: ann.id, tagID: tagID)
        )
        XCTAssertTrue(macPending.contains { $0.key == expectedLinkKey && $0.changeKind == .upsert })

        // Now deliver Batch 2 containing the reassigned annotation and re-enqueued tag link.
        let movedAnnEnvelope = try XCTUnwrap(try dbMac.buildOutgoingSyncEnvelope(for: SyncRecordKey(type: .annotation, recordID: ann.id)))
        let tagLinkEnvelope = try XCTUnwrap(try dbMac.buildOutgoingSyncEnvelope(for: expectedLinkKey))
        _ = try phoneEngine.apply(batch: SyncRemoteBatch(upserts: [movedAnnEnvelope, tagLinkEnvelope]))

        let restoredAnnotations = try dbPhone.fetchAnnotations(spaceID: impSpace2.space.id)
        XCTAssertEqual(restoredAnnotations.map(\.id), [ann.id])
        let fetchedRestoredNote = try await dbPhone.notesEntry(id: ann.id)
        let restoredNote = try XCTUnwrap(fetchedRestoredNote)
        XCTAssertEqual(restoredNote.tags.map(\.id), [tagID], "Tag links on reassigned annotations must survive early remote Space deletion")

        await coordMac.stop()
        await coordPhone.stop()
    }

    func testSubSecondFractionalTimestampsPreserveLWWOrderingAcrossSyncCodecAndPersistence() async throws {
        // Legacy whole-second ISO-8601 remains decodable while microsecond timestamps round-trip losslessly.
        XCTAssertNotNil(SyncDateCoding.parse("2026-01-02T03:04:05Z"))
        let baseSecond = Date(timeIntervalSince1970: 1_760_000_000)
        let localTime = baseSecond.addingTimeInterval(0.100)
        let remoteTime = baseSecond.addingTimeInterval(0.900)
        let roundTrippedRemote = try XCTUnwrap(SyncDateCoding.parse(SyncDateCoding.format(remoteTime)))
        XCTAssertEqual(roundTrippedRemote.timeIntervalSince1970, remoteTime.timeIntervalSince1970, accuracy: 0.000_01)

        let (db, lib) = try makeTestLibrary(name: "subsecond-lww")
        let fixtureDir = try makeTempDir(prefix: "subsecond-files")
        let doc = try makeFile(in: fixtureDir, name: "Timing.md", contents: "# Timing\nLine 2\nLine 3\n")
        let imp = try await lib.importLocalSource(at: doc)

        let localLocator = Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"])
        let remoteLocator = Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "3"])

        var localProgress = ReadingProgress(lastActiveAt: localTime)
        localProgress.sourcePositions[imp.source.id] = SourcePosition(
            sourceID: imp.source.id,
            locator: localLocator,
            updatedAt: localTime,
            progressFraction: 0.25
        )
        try db.saveReadingProgress(localProgress, spaceID: imp.space.id)

        var remoteProgress = ReadingProgress(lastActiveAt: remoteTime)
        remoteProgress.sourcePositions[imp.source.id] = SourcePosition(
            sourceID: imp.source.id,
            locator: remoteLocator,
            updatedAt: remoteTime,
            progressFraction: 0.75
        )
        let encodedRecord = try CloudKitRecordCodec.encode(
            envelope: SyncEnvelope(
                key: SyncRecordKey(type: .readingProgress, recordID: imp.space.id),
                updatedAt: remoteTime,
                modifiedByDeviceID: "0000-older-lexicographic-device",
                payload: .readingProgress(SyncReadingProgressPayload(spaceID: imp.space.id, progress: remoteProgress))
            )
        )
        let decodedEnvelope = try CloudKitRecordCodec.decode(record: encodedRecord)
        let engine = SyncMergeEngine(database: db)
        _ = try engine.apply(batch: SyncRemoteBatch(upserts: [decodedEnvelope]))

        let converged = try db.fetchReadingProgress(spaceID: imp.space.id)
        XCTAssertEqual(converged.sourcePositions[imp.source.id]?.locator.payload["startLine"], "3")
        XCTAssertEqual(converged.sourcePositions[imp.source.id]?.progressFraction, 0.75)
    }

    func testCanonicalTagReplacementRemapsPendingLocalTagLinkUploadsToCanonicalID() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbA, libA) = try makeTestLibrary(name: "remap-link-a")
        let (dbB, _) = try makeTestLibrary(name: "remap-link-b")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let fixtureDir = try makeTempDir(prefix: "remap-link-files")
        let doc = try makeFile(in: fixtureDir, name: "Remap.md", contents: "# Remap\nCanonical tag link upload.\n")
        let imp = try await libA.importLocalSource(at: doc)

        let coordA = SyncCoordinator(
            database: dbA,
            transport: InMemoryCloudSyncTransport(server: server, database: dbA, storagePolicy: policy)
        )
        let coordB = SyncCoordinator(
            database: dbB,
            transport: InMemoryCloudSyncTransport(server: server, database: dbB, storagePolicy: policy)
        )
        await coordA.start()
        await coordB.start()
        await coordA.setEnabled(true)
        await coordB.setEnabled(true)

        // Device A creates earlier canonical tag `tagA("Focus")` and uploads it.
        let earlier = Date.now.addingTimeInterval(-120)
        let tagAEnvelope = SyncEnvelope(
            key: SyncRecordKey(type: .annotationTag, recordID: "tag-canonical-a"),
            updatedAt: earlier,
            modifiedByDeviceID: try dbA.syncDeviceID(),
            payload: .annotationTag(
                SyncAnnotationTagPayload(
                    id: "tag-canonical-a",
                    name: "Focus",
                    normalizedName: "focus",
                    createdAt: earlier,
                    updatedAt: earlier
                )
            )
        )
        _ = try await server.upsert(
            record: try CloudKitRecordCodec.encode(envelope: tagAEnvelope),
            key: tagAEnvelope.key
        )

        // Meanwhile offline Device B creates duplicate tag `tagB("Focus")` and links a new annotation to `tagB`.
        let tagBID = try await dbB.createNotesTag(name: "Focus")
        let now = Date.now
        let annB = Annotation(
            id: "ann-from-b",
            spaceID: imp.space.id,
            sourceID: imp.source.id,
            snapshotID: imp.snapshot.id,
            kind: .highlight,
            locator: Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"]),
            anchorState: .current,
            selectedText: "Canonical tag link upload.",
            note: "Created on B",
            createdAt: now,
            updatedAt: now
        )
        try dbB.saveAnnotation(annB)
        try await dbB.editNote(id: annB.id, expectedUpdatedAt: annB.updatedAt, note: "Created on B", tagIDs: [tagBID])

        // Device B syncs: fetches canonical `tag-canonical-a`, replaces `tagB`, remaps pending link
        // `ann-from-b::tagB` -> `ann-from-b::tag-canonical-a`, and uploads `ann-from-b` + remapped link.
        await coordB.syncNow()
        await coordA.syncNow()

        let fetchedNoteOnA = try await dbA.notesEntry(id: annB.id)
        let noteOnA = try XCTUnwrap(fetchedNoteOnA)
        XCTAssertEqual(noteOnA.tags.map(\.id), ["tag-canonical-a"], "Remapped canonical tag link must upload to other devices")

        await coordA.stop()
        await coordB.stop()
    }

    func testRenamedPreviouslyAliasedTagReconcilesAliasSoFutureLinksBindToRenamedTag() async throws {
        let (db, lib) = try makeTestLibrary(name: "reconcile-alias")
        let fixtureDir = try makeTempDir(prefix: "reconcile-alias-files")
        let doc = try makeFile(in: fixtureDir, name: "AliasRename.md", contents: "# Alias\nTag renamed offline.\n")
        let imp = try await lib.importLocalSource(at: doc)

        let now = Date.now
        let ann = Annotation(
            id: "ann-renamed-alias",
            spaceID: imp.space.id,
            sourceID: imp.source.id,
            snapshotID: imp.snapshot.id,
            kind: .highlight,
            locator: Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"]),
            anchorState: .current,
            selectedText: "Tag renamed offline.",
            createdAt: now,
            updatedAt: now
        )
        try db.saveAnnotation(ann)

        let engine = SyncMergeEngine(database: db)
        let t0 = Date.now.addingTimeInterval(-300)
        let t1 = Date.now.addingTimeInterval(-200)
        let t2 = Date.now.addingTimeInterval(-60)

        // Step 1: Canonical A("Focus") and duplicate B("Focus") converge -> alias `B -> A` is persisted.
        _ = try engine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: SyncRecordKey(type: .annotationTag, recordID: "tag-a"),
                updatedAt: t0,
                modifiedByDeviceID: "dev-a",
                payload: .annotationTag(
                    SyncAnnotationTagPayload(id: "tag-a", name: "Focus", normalizedName: "focus", createdAt: t0, updatedAt: t0)
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .annotationTag, recordID: "tag-b"),
                updatedAt: t1,
                modifiedByDeviceID: "dev-b",
                payload: .annotationTag(
                    SyncAnnotationTagPayload(id: "tag-b", name: "Focus", normalizedName: "focus", createdAt: t1, updatedAt: t1)
                )
            ),
        ]))

        // Step 2: Offline peer still using B renames B to unused name "Research" and links `ann -> B`.
        _ = try engine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: SyncRecordKey(type: .annotationTag, recordID: "tag-b"),
                updatedAt: t2,
                modifiedByDeviceID: "dev-b",
                payload: .annotationTag(
                    SyncAnnotationTagPayload(id: "tag-b", name: "Research", normalizedName: "research", createdAt: t1, updatedAt: t2)
                )
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .annotationTagLink, recordID: SyncRecordKey.tagLinkID(annotationID: ann.id, tagID: "tag-b")),
                updatedAt: t2,
                modifiedByDeviceID: "dev-b",
                payload: .annotationTagLink(SyncAnnotationTagLinkPayload(annotationID: ann.id, tagID: "tag-b"))
            ),
        ]))

        let fetchedAttachedNote = try await db.notesEntry(id: ann.id)
        let attachedNote = try XCTUnwrap(fetchedAttachedNote)
        XCTAssertEqual(attachedNote.tags.map(\.id), ["tag-b"], "Re-materializing a renamed aliased tag must clear its old alias so links bind to the renamed tag")
        XCTAssertEqual(attachedNote.tags.first?.name, "Research")
    }

    func testRemoteSourceDeletionPrunesObsoleteProgressPositionsSoSubsequentSavesSucceed() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbMac, libMac) = try makeTestLibrary(name: "prune-pos-mac")
        let (dbPhone, _) = try makeTestLibrary(name: "prune-pos-phone")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let fixtureDir = try makeTempDir(prefix: "prune-pos-files")
        let doc1 = try makeFile(in: fixtureDir, name: "Keep.md", contents: "# Keep\nLine 2\nLine 3\n")
        let doc2 = try makeFile(in: fixtureDir, name: "Remove.md", contents: "# Remove\nLine 2\n")
        let imp1 = try await libMac.importLocalSource(at: doc1)
        let imp2 = try await libMac.importLocalSource(at: doc2, intoSpaceID: imp1.space.id)

        var macProgress = ReadingProgress(lastActiveAt: Date.now)
        macProgress.sourcePositions[imp1.source.id] = SourcePosition(
            sourceID: imp1.source.id,
            locator: Locator(sourceID: imp1.source.id, snapshotID: imp1.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"]),
            updatedAt: Date.now,
            progressFraction: 0.4
        )
        macProgress.sourcePositions[imp2.source.id] = SourcePosition(
            sourceID: imp2.source.id,
            locator: Locator(sourceID: imp2.source.id, snapshotID: imp2.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"]),
            updatedAt: Date.now,
            progressFraction: 0.8
        )
        macProgress.sourceRoles[imp2.source.id] = .reference
        try dbMac.saveReadingProgress(macProgress, spaceID: imp1.space.id)

        let coordMac = SyncCoordinator(
            database: dbMac,
            transport: InMemoryCloudSyncTransport(server: server, database: dbMac, storagePolicy: policy)
        )
        let coordPhone = SyncCoordinator(
            database: dbPhone,
            transport: InMemoryCloudSyncTransport(server: server, database: dbPhone, storagePolicy: policy)
        )
        await coordMac.start()
        await coordPhone.start()
        await coordMac.setEnabled(true)
        await coordPhone.setEnabled(true)

        // Mac removes Source 2 and syncs (sending both updated progress and source deletion in one batch).
        _ = try await libMac.removeSource(id: imp2.source.id)
        await coordMac.syncNow()
        await coordPhone.syncNow()

        let phoneProgress = try dbPhone.fetchReadingProgress(spaceID: imp1.space.id)
        XCTAssertNil(phoneProgress.sourcePositions[imp2.source.id], "Deleted source position must be pruned from reading_progress")
        XCTAssertNil(phoneProgress.sourceRoles[imp2.source.id], "Deleted source role must be pruned from reading_progress")

        // Subsequent position save for surviving Source 1 MUST succeed without failing membership validation!
        var updatedPhoneProgress = phoneProgress
        updatedPhoneProgress.sourcePositions[imp1.source.id] = SourcePosition(
            sourceID: imp1.source.id,
            locator: Locator(sourceID: imp1.source.id, snapshotID: imp1.snapshot.id, adapterID: "markdown", payload: ["startLine": "3"]),
            updatedAt: Date.now.addingTimeInterval(5),
            progressFraction: 0.9
        )
        updatedPhoneProgress.lastActiveAt = Date.now.addingTimeInterval(5)
        XCTAssertNoThrow(try dbPhone.saveReadingProgress(updatedPhoneProgress, spaceID: imp1.space.id))

        await coordMac.stop()
        await coordPhone.stop()
    }

    @MainActor
    func testAppModelReloadsOrHistoricallyPinsOpenSourceWhenSyncedSnapshotChanges() async throws {
        let server = InMemoryCloudSyncServer()
        let rootA = try makeTempDir(prefix: "reload-snap-a")
        let rootB = try makeTempDir(prefix: "reload-snap-b")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let modelA = AppModel(
            libraryRootURL: rootA,
            syncTransportFactory: { db in
                InMemoryCloudSyncTransport(server: server, database: db, storagePolicy: policy)
            },
            automaticBootstrap: false
        )
        let modelB = AppModel(
            libraryRootURL: rootB,
            syncTransportFactory: { db in
                InMemoryCloudSyncTransport(server: server, database: db, storagePolicy: policy)
            },
            automaticBootstrap: false
        )
        await modelA.bootstrap()
        await modelB.bootstrap()

        let fixtureDir = try makeTempDir(prefix: "reload-snap-files")
        let doc = try makeFile(in: fixtureDir, name: "LiveDoc.md", contents: "# Version 1\nOriginal synced paragraph.\n")
        let libA = try XCTUnwrap(modelA.managedLibrary)
        let dbA = try XCTUnwrap(modelA.database)
        let impV1 = try await libA.importLocalSource(at: doc)
        try modelA.reloadLibraryState()

        await modelA.syncCoordinator?.setEnabled(true)
        await modelB.syncCoordinator?.setEnabled(true)

        // Open the synced Space and Source on Model B and wait for v1 presentation to become ready.
        modelB.openSpace(impV1.space.id)
        for _ in 0..<40 {
            if modelB.presentationDocument?.locator.snapshotID == impV1.snapshot.id { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(modelB.presentationDocument?.locator.snapshotID, impV1.snapshot.id)
        XCTAssertEqual(modelB.selectedSnapshot?.id, impV1.snapshot.id)

        // Phase 1: Simulate metadata-only sync where Source advances to `snap-v2` before its blob arrives.
        let dbB = try XCTUnwrap(modelB.database)
        let phase1Time = impV1.source.updatedAt.addingTimeInterval(0.01)
        let missingBlobSnapshot = SourceSnapshot(
            id: "snap-v2-pending-blob",
            sourceID: impV1.source.id,
            revision: "pending-v2-digest-0001",
            revisionKind: .contentDigest,
            digest: "pending-v2-digest-0001",
            observedAt: phase1Time,
            origin: impV1.source.originURL,
            managedRelativePath: "Sources/pe/pending-v2-digest-0001/LiveDoc.md",
            byteCount: 64
        )
        var advancedSource = impV1.source
        advancedSource.latestSnapshotID = missingBlobSnapshot.id
        advancedSource.updatedAt = phase1Time
        let mergeB = SyncMergeEngine(database: dbB, storagePolicy: policy)
        let pendingApply = try mergeB.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: SyncRecordKey(type: .snapshot, recordID: missingBlobSnapshot.id),
                updatedAt: missingBlobSnapshot.observedAt,
                modifiedByDeviceID: "device-remote",
                payload: .snapshot(missingBlobSnapshot)
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .source, recordID: advancedSource.id),
                updatedAt: advancedSource.updatedAt,
                modifiedByDeviceID: "device-remote",
                payload: .source(advancedSource)
            ),
        ]))
        let previousSnapID = modelB.presentationDocument?.locator.snapshotID
        try modelB.reloadLibraryState(preservingSelection: true)
        modelB.reconcileOpenSourceAfterSync(
            previousOpenSnapshotID: previousSnapID,
            newlyMaterializedSnapshotIDs: pendingApply.newlyMaterializedSnapshotIDs
        )

        // Because v2's blob is NOT on disk yet, Model B pins `selectedSnapshot` to v1 via
        // `.syncPinned` so presentation, selectedSnapshot, and bookmark creation stay
        // revision-consistent without showing a historical-note review banner.
        XCTAssertEqual(modelB.syncPinnedSnapshotID, impV1.snapshot.id)
        XCTAssertFalse(modelB.isAnnotationPreview)
        XCTAssertNil(modelB.annotationPreviewSnapshotID)
        XCTAssertEqual(modelB.selectedSnapshot?.id, impV1.snapshot.id)
        XCTAssertEqual(modelB.presentationDocument?.locator.snapshotID, impV1.snapshot.id)

        // Phase 2: Now Device A updates the real file on disk, refreshes Source -> real v2 + blob, and syncs!
        try await Task.sleep(nanoseconds: 50_000_000)
        try "# Version 2\nUpdated synced paragraph on Device A.\n".write(to: doc, atomically: true, encoding: .utf8)
        let candidateV2 = try await libA.stageLocalRefresh(sourceID: impV1.source.id)
        _ = try dbA.commitSnapshotRefreshAndInvalidateRuns(candidateV2.snapshot)
        await modelA.syncCoordinator?.syncNow()
        await modelB.syncCoordinator?.syncNow()

        // Wait for Model B's automatic sync reload to unpin and render the new v2 snapshot!
        for _ in 0..<50 {
            if modelB.presentationDocument?.locator.snapshotID == candidateV2.snapshot.id
                && modelB.syncPinnedSnapshotID == nil {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(modelB.syncPinnedSnapshotID)
        XCTAssertNil(modelB.annotationPreviewSnapshotID)
        XCTAssertEqual(modelB.selectedSnapshot?.id, candidateV2.snapshot.id)
        XCTAssertEqual(modelB.presentationDocument?.locator.snapshotID, candidateV2.snapshot.id)

        await modelA.syncCoordinator?.stop()
        await modelB.syncCoordinator?.stop()
    }

    // MARK: - 15. Round-4 Regression Tests

    func testCloudKitEntitlementPlistFlagParserHandlesStringsBooleansAndNumbers() {
        XCTAssertTrue(CloudKitEntitlementChecker.parsePlistBooleanFlag("YES"))
        XCTAssertTrue(CloudKitEntitlementChecker.parsePlistBooleanFlag(" yes "))
        XCTAssertTrue(CloudKitEntitlementChecker.parsePlistBooleanFlag("true"))
        XCTAssertTrue(CloudKitEntitlementChecker.parsePlistBooleanFlag("1"))
        XCTAssertTrue(CloudKitEntitlementChecker.parsePlistBooleanFlag(true))
        XCTAssertTrue(CloudKitEntitlementChecker.parsePlistBooleanFlag(NSNumber(value: 1)))

        XCTAssertFalse(CloudKitEntitlementChecker.parsePlistBooleanFlag("NO"))
        XCTAssertFalse(CloudKitEntitlementChecker.parsePlistBooleanFlag("false"))
        XCTAssertFalse(CloudKitEntitlementChecker.parsePlistBooleanFlag("0"))
        XCTAssertFalse(CloudKitEntitlementChecker.parsePlistBooleanFlag("$(ONEREADER_CLOUDKIT_ENABLED)"))
        XCTAssertFalse(CloudKitEntitlementChecker.parsePlistBooleanFlag(false))
        XCTAssertFalse(CloudKitEntitlementChecker.parsePlistBooleanFlag(NSNumber(value: 0)))
        XCTAssertFalse(CloudKitEntitlementChecker.parsePlistBooleanFlag(nil))

        let containerID = SyncConfiguration.defaultContainerID
        // Default non-CloudKit build (ONEREADER_CLOUDKIT_ENABLED=NO) stays safely unavailable.
        XCTAssertFalse(
            CloudKitEntitlementChecker.evaluateIOSAvailability(
                infoEnabled: false,
                embeddedProfile: .absent,
                containerID: containerID
            ).isUsable
        )
        // App Store distribution omits `embedded.mobileprovision` per Apple TN3125 -> allowed when enabled!
        XCTAssertEqual(
            CloudKitEntitlementChecker.evaluateIOSAvailability(
                infoEnabled: true,
                embeddedProfile: .absent,
                containerID: containerID
            ),
            .available(containerID: containerID)
        )
        // Personal Team / misconfigured embedded profile without CloudKit -> safely blocked!
        XCTAssertFalse(
            CloudKitEntitlementChecker.evaluateIOSAvailability(
                infoEnabled: true,
                embeddedProfile: .present("""
                    <?xml version="1.0" encoding="UTF-8"?>
                    <plist version="1.0"><dict>
                    <key>TeamName</key><string>CloudKit Spoof Lab</string>
                    <key>Entitlements</key><dict>
                        <key>application-identifier</key><string>TEAM123.io.github.zzqDeco.OneReader</string>
                    </dict>
                    </dict></plist>
                    """),
                containerID: containerID
            ).isUsable
        )
        XCTAssertFalse(
            CloudKitEntitlementChecker.evaluateIOSAvailability(
                infoEnabled: true,
                embeddedProfile: .unreadable,
                containerID: containerID
            ).isUsable
        )
        // Paid Team Development/TestFlight profile authorizing CloudKit + container -> available!
        let cmsAuthorizedProfile = """
            CMS-BINARY-HEADER\u{0001}
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
            <key>Entitlements</key><dict>
                <key>com.apple.developer.icloud-services</key>
                <array><string>CloudKit</string></array>
                <key>com.apple.developer.icloud-container-identifiers</key>
                <array><string>\(containerID)</string></array>
            </dict>
            </dict></plist>
            CMS-BINARY-TRAILER
            """
        XCTAssertEqual(
            CloudKitEntitlementChecker.evaluateIOSAvailability(
                infoEnabled: true,
                embeddedProfile: .present(cmsAuthorizedProfile),
                containerID: containerID
            ),
            .available(containerID: containerID)
        )
    }

    @MainActor
    func testRemovingLastSourceInOpenSpaceCancelsInFlightContentLoadAndLeavesEmptyState() async throws {
        let server = InMemoryCloudSyncServer()
        let rootA = try makeTempDir(prefix: "cancel-open-a")
        let rootB = try makeTempDir(prefix: "cancel-open-b")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let modelA = AppModel(
            libraryRootURL: rootA,
            syncTransportFactory: { db in
                InMemoryCloudSyncTransport(server: server, database: db, storagePolicy: policy)
            },
            automaticBootstrap: false
        )
        let modelB = AppModel(
            libraryRootURL: rootB,
            syncTransportFactory: { db in
                InMemoryCloudSyncTransport(server: server, database: db, storagePolicy: policy)
            },
            automaticBootstrap: false
        )
        await modelA.bootstrap()
        await modelB.bootstrap()

        let fixtureDir = try makeTempDir(prefix: "cancel-open-files")
        let doc = try makeFile(in: fixtureDir, name: "OnlyDoc.md", contents: "# Only\nWill be deleted mid-load.\n")
        let libA = try XCTUnwrap(modelA.managedLibrary)
        let imp = try await libA.importLocalSource(at: doc)
        try modelA.reloadLibraryState()

        await modelA.syncCoordinator?.setEnabled(true)
        await modelB.syncCoordinator?.setEnabled(true)

        // Start opening the Space & its only source (launching async `contentTask`),
        // then immediately remove the source remotely BEFORE `contentTask` publishes!
        modelB.openSpace(imp.space.id)
        XCTAssertEqual(modelB.selectedSourceID, imp.source.id)

        let dbB = try XCTUnwrap(modelB.database)
        let mergeB = SyncMergeEngine(database: dbB, storagePolicy: policy)
        let deletionApply = try mergeB.apply(batch: SyncRemoteBatch(deletes: [
            SyncTombstone(
                key: SyncRecordKey(type: .source, recordID: imp.source.id),
                deletedAt: Date.now.addingTimeInterval(2),
                deviceID: "device-a"
            )
        ]))
        try modelB.reloadLibraryState(preservingSelection: true)
        modelB.reconcileOpenSourceAfterSync(
            previousOpenSnapshotID: imp.snapshot.id,
            newlyMaterializedSnapshotIDs: deletionApply.newlyMaterializedSnapshotIDs
        )

        // Allow any cancelled or suspended load task to finish unwinding.
        try await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertNil(modelB.selectedSourceID)
        XCTAssertNil(modelB.presentationDocument, "Cancelled load for removed last source must never publish .ready(document)")
        XCTAssertNil(modelB.adapterPlan)
        XCTAssertTrue(modelB.contentNodes.isEmpty)
        if case .empty = modelB.presentationState {
            // Expected clean empty state.
        } else {
            XCTFail("Expected .empty presentationState after removing last source, got \(modelB.presentationState)")
        }

        await modelA.syncCoordinator?.stop()
        await modelB.syncCoordinator?.stop()
    }

    func testRemoteSourceDeletionInvalidatesLocalReadingGraphsPlansAndRouteActivation() async throws {
        let (db, lib) = try makeTestLibrary(name: "invalidate-route-on-delete")
        let fixtureDir = try makeTempDir(prefix: "invalidate-route-files")
        let doc1 = try makeFile(in: fixtureDir, name: "KeepRoute.md", contents: "# Keep\nBody 1.\n")
        let doc2 = try makeFile(in: fixtureDir, name: "DropRoute.md", contents: "# Drop\nBody 2.\n")
        let imp1 = try await lib.importLocalSource(at: doc1)
        let imp2 = try await lib.importLocalSource(at: doc2, intoSpaceID: imp1.space.id)

        let now = Date.now
        let unit2 = ReadingUnit(
            id: "unit-drop-2",
            title: "Drop Chapter",
            summary: "Deleted source unit",
            fragments: [
                SourceFragment(
                    id: "frag-2",
                    sourceID: imp2.source.id,
                    locator: Locator(sourceID: imp2.source.id, snapshotID: imp2.snapshot.id, adapterID: "markdown", payload: ["startLine": "1"]),
                    role: .evidence,
                    label: "Drop"
                )
            ],
            relations: [],
            estimatedMinutes: 5,
            importance: 0.8,
            confidence: 0.9,
            sourceOrder: 0,
            preferredPresentation: .markdown
        )
        let graph = ReadingGraph(
            id: "graph-local-1",
            version: "v-local-1",
            title: "Combined Route",
            sourceSnapshots: [imp1.snapshot, imp2.snapshot],
            units: [unit2],
            mapperID: "test",
            mapperVersion: "1",
            generatedAt: now
        )
        let plan = ReadingPlanDraft(
            id: "plan-local-1",
            schemaVersion: ReadingPlanDraft.currentSchemaVersion,
            graphID: graph.id,
            graphVersion: graph.version,
            goal: ReadingGoal.systematic.rawValue,
            orderedUnitIDs: [unit2.id],
            reasons: [unit2.id: "review"],
            createdAt: now
        )
        try db.saveReadingStructureForTesting(graph: graph, plan: plan, spaceID: imp1.space.id)

        let progress = ReadingProgress(
            graphVersion: graph.version,
            activeGoal: .systematic,
            currentUnitID: unit2.id,
            currentPlanStepID: unit2.id,
            units: [unit2.id: UnitProgress(unitID: unit2.id, state: .completed, fraction: 1.0, updatedAt: now)],
            lastActiveAt: now
        )
        try db.saveReadingProgress(progress, spaceID: imp1.space.id)

        // Apply remote source deletion for Source 2.
        let engine = SyncMergeEngine(database: db)
        let applyResult = try engine.apply(batch: SyncRemoteBatch(deletes: [
            SyncTombstone(
                key: SyncRecordKey(type: .source, recordID: imp2.source.id),
                deletedAt: now.addingTimeInterval(5),
                deviceID: "device-remote"
            )
        ]))
        XCTAssertTrue(applyResult.affectedSpaceIDs.contains(imp1.space.id))

        // Local graphs, plans, and route activation MUST be cleared so deleted source units vanish!
        XCTAssertNil(try db.latestReadingPlan(spaceID: imp1.space.id))
        XCTAssertNil(try db.readingGraph(id: graph.id))
        let afterProgress = try db.fetchReadingProgress(spaceID: imp1.space.id)
        XCTAssertNil(afterProgress.graphVersion)
        XCTAssertNil(afterProgress.currentUnitID)
        XCTAssertNil(afterProgress.currentPlanStepID)
        XCTAssertTrue(afterProgress.units.isEmpty)
    }

    func testSingleFileBlobInstallRejectsUnderstatedSizeExceedingLimitOrCapacityReserve() throws {
        let root = try makeTempDir(prefix: "singlefile-limit")
        let layout = ApplicationSupportLayout(rootURL: root)
        try FileManager.default.createDirectory(at: layout.sourcesURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: layout.stagingURL, withIntermediateDirectories: true)

        let payloadFile = root.appendingPathComponent("big-single.txt")
        let actualBytes = Data(repeating: 0x41, count: 4_096)
        try actualBytes.write(to: payloadFile)
        let digest = try LocalSourceInspector.digestFile(payloadFile).digest

        // Craft an untrusted blob whose declared `uncompressedByteCount` severely understates
        // the real 4,096-byte file as just 16 bytes, while matching SHA-256 digests.
        let understatedBlob = SyncSnapshotBlobPayload(
            digest: digest,
            revisionKind: .contentDigest,
            archiveFormat: .singleFile,
            entryRelativePath: "payload",
            uncompressedByteCount: 16,
            archiveSHA256: digest
        )

        // 1. Actual byte count exceeds configured archive size limit -> reject BEFORE copy!
        let smallLimitPolicy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 }
        )
        let strictLimitArchiver = SnapshotBlobArchiver(
            layout: layout,
            storagePolicy: smallLimitPolicy,
            maximumArchiveBytes: 1_024
        )
        XCTAssertThrowsError(try strictLimitArchiver.install(blob: understatedBlob, from: payloadFile)) { error in
            if case SyncError.blobArchiveLimitExceeded = error {
                // Expected rejection based on actual file size.
            } else {
                XCTFail("Expected SyncError.blobArchiveLimitExceeded, got \(error)")
            }
        }
        XCTAssertFalse(strictLimitArchiver.hasVerifiedLocalBlob(digest: digest))

        // 2. Actual byte count breaches free-space reserve despite small declared size -> reject BEFORE copy!
        let tightDiskPolicy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 2_048,
            capacityProvider: { _ in 3_072 } // Enough for declared 16B + 2048B reserve, NOT for real 4096B!
        )
        let tightDiskArchiver = SnapshotBlobArchiver(
            layout: layout,
            storagePolicy: tightDiskPolicy,
            maximumArchiveBytes: 1024 * 1024
        )
        XCTAssertThrowsError(try tightDiskArchiver.install(blob: understatedBlob, from: payloadFile)) { error in
            if case LibraryStorageError.insufficientFreeSpace = error {
                // Expected capacity rejection based on actual file size.
            } else {
                XCTFail("Expected LibraryStorageError.insufficientFreeSpace, got \(error)")
            }
        }
        XCTAssertFalse(tightDiskArchiver.hasVerifiedLocalBlob(digest: digest))
    }

    // MARK: - 16. Round-5 Regression Tests

    func testDeletingObsoleteAliasTagLinkPreservesCanonicalLinkWhenMergedOrUpsertedInBatch() async throws {
        let (db, lib) = try makeTestLibrary(name: "preserve-canonical-link-delete")
        let fixtureDir = try makeTempDir(prefix: "preserve-canonical-link-files")
        let doc = try makeFile(in: fixtureDir, name: "MergeTag.md", contents: "# Merge\nPreserves canonical link.\n")
        let imp = try await lib.importLocalSource(at: doc)

        let t0 = Date.now.addingTimeInterval(-300)
        let t1 = Date.now.addingTimeInterval(-200)
        let t2 = Date.now.addingTimeInterval(-60)
        let ann = Annotation(
            id: "ann-merged-tag",
            spaceID: imp.space.id,
            sourceID: imp.source.id,
            snapshotID: imp.snapshot.id,
            kind: .highlight,
            locator: Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "2"]),
            anchorState: .current,
            selectedText: "Preserves canonical link.",
            createdAt: t0,
            updatedAt: t0
        )
        try db.saveAnnotation(ann)

        let engine = SyncMergeEngine(database: db)
        // Step 1: Establish alias `tag-b -> tag-a` (both devices converged duplicate "Focus").
        _ = try engine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: SyncRecordKey(type: .annotationTag, recordID: "tag-a"),
                updatedAt: t0,
                modifiedByDeviceID: "dev-a",
                payload: .annotationTag(SyncAnnotationTagPayload(id: "tag-a", name: "Focus", normalizedName: "focus", createdAt: t0, updatedAt: t0))
            ),
            SyncEnvelope(
                key: SyncRecordKey(type: .annotationTag, recordID: "tag-b"),
                updatedAt: t1,
                modifiedByDeviceID: "dev-b",
                payload: .annotationTag(SyncAnnotationTagPayload(id: "tag-b", name: "Focus", normalizedName: "focus", createdAt: t1, updatedAt: t1))
            ),
        ]))

        // Step 2: Another device runs `renameNotesTag` merging `tag-b` into `tag-a` at t2,
        // producing `UPSERT ann::tag-a` (with ann.updatedAt = t0) + `DELETE ann::tag-b` (t2).
        _ = try engine.apply(batch: SyncRemoteBatch(
            upserts: [
                SyncEnvelope(
                    key: SyncRecordKey(type: .annotationTagLink, recordID: SyncRecordKey.tagLinkID(annotationID: ann.id, tagID: "tag-a")),
                    updatedAt: t0,
                    modifiedByDeviceID: "dev-b",
                    payload: .annotationTagLink(SyncAnnotationTagLinkPayload(annotationID: ann.id, tagID: "tag-a"))
                )
            ],
            deletes: [
                SyncTombstone(
                    key: SyncRecordKey(type: .annotationTagLink, recordID: SyncRecordKey.tagLinkID(annotationID: ann.id, tagID: "tag-b")),
                    deletedAt: t2,
                    deviceID: "dev-b"
                )
            ]
        ))

        let fetchedAfterMerge = try await db.notesEntry(id: ann.id)
        let entryAfterMerge = try XCTUnwrap(fetchedAfterMerge)
        XCTAssertEqual(entryAfterMerge.tags.map(\.id), ["tag-a"], "Deleting obsolete alias link in a tag-merge batch must NOT remove canonical link")

        // Step 3: Even in a subsequent batch, if `tag-b` itself was deleted (`renameNotesTag` tombstone),
        // a late `DELETE ann::tag-b` must still preserve canonical `ann::tag-a`.
        _ = try engine.apply(batch: SyncRemoteBatch(deletes: [
            SyncTombstone(key: SyncRecordKey(type: .annotationTag, recordID: "tag-b"), deletedAt: t2.addingTimeInterval(10), deviceID: "dev-b"),
            SyncTombstone(key: SyncRecordKey(type: .annotationTagLink, recordID: SyncRecordKey.tagLinkID(annotationID: ann.id, tagID: "tag-b")), deletedAt: t2.addingTimeInterval(10), deviceID: "dev-b"),
        ]))
        let fetchedAfterTagDelete = try await db.notesEntry(id: ann.id)
        let entryAfterTagDelete = try XCTUnwrap(fetchedAfterTagDelete)
        XCTAssertEqual(entryAfterTagDelete.tags.map(\.id), ["tag-a"])
    }

    @MainActor
    func testSyncAutoIndexingSkipsHistoricalSnapshotsAndPreservesCurrentSearchProjection() async throws {
        let root = try makeTempDir(prefix: "sync-index-latest-only")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )
        let model = AppModel(
            libraryRootURL: root,
            syncTransportFactory: { db in
                InMemoryCloudSyncTransport(server: InMemoryCloudSyncServer(), database: db, storagePolicy: policy)
            },
            automaticBootstrap: false
        )
        await model.bootstrap()

        let fixtureDir = try makeTempDir(prefix: "sync-index-files")
        let doc = try makeFile(in: fixtureDir, name: "MultiRev.md", contents: "# V1\nLegacyHistoricalOnlyToken\n")
        let lib = try XCTUnwrap(model.managedLibrary)
        let db = try XCTUnwrap(model.database)
        let impV1 = try await lib.importLocalSource(at: doc)

        try "# V2\nActiveLatestRevisionToken\n".write(to: doc, atomically: true, encoding: .utf8)
        let candidateV2 = try await lib.stageLocalRefresh(sourceID: impV1.source.id)
        _ = try db.commitSnapshotRefreshAndInvalidateRuns(candidateV2.snapshot)
        try model.reloadLibraryState()

        // Invoke sync indexing with BOTH current v2 AND historical v1 (v1 arrives after v2).
        await model.indexNewlyMaterializedSyncSnapshots([candidateV2.snapshot.id, impV1.snapshot.id])

        // Wait for current v2 indexing to complete.
        var foundLatest = false
        for _ in 0..<40 {
            let hits = (try? db.searchObservations(query: "ActiveLatestRevisionToken")) ?? []
            if !hits.isEmpty {
                foundLatest = true
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(foundLatest, "Current latest snapshot must remain indexed and searchable")
        XCTAssertNil(try db.fetchAdapterPlan(snapshotID: impV1.snapshot.id), "Historical synced snapshot must not trigger adapter preparation or cancel latest indexing")
        await model.syncCoordinator?.stop()
    }

    // MARK: - 17. Batch B Correctness Regression Tests

    func testSyncDeviceIDRecoversWhenMissingAndBuildOutgoingBlobRunsOutsideReadLock() async throws {
        let (db, lib) = try makeTestLibrary(name: "device-id-and-blob-lock")
        let fixtureDir = try makeTempDir(prefix: "device-id-files")
        let doc = try makeFile(in: fixtureDir, name: "Note.md", contents: "hello blob lock test")
        let imp = try await lib.importLocalSource(at: doc)

        try await db.pool.write { database in
            try database.execute(
                sql: "DELETE FROM sync_metadata WHERE key = ?",
                arguments: [LibraryDatabase.syncMetadataDeviceIDKey]
            )
        }
        let recovered = try db.syncDeviceID()
        XCTAssertNotNil(UUID(uuidString: recovered))
        XCTAssertEqual(try db.syncDeviceID(), recovered)

        try await db.pool.write { database in
            try database.execute(
                sql: "DELETE FROM sync_metadata WHERE key = ?",
                arguments: [LibraryDatabase.syncMetadataDeviceIDKey]
            )
        }
        var invokedOutsideReadLock = false
        let envelope = try db.buildOutgoingSyncEnvelope(
            for: SyncRecordKey(type: .snapshotBlob, recordID: imp.snapshot.digest),
            blobProvider: { snapshot in
                // GRDB forbids reentrant `pool.write` inside `pool.read`, so succeeding here
                // proves blob packing runs outside any SQLite reader lock.
                try db.pool.write { _ in }
                invokedOutsideReadLock = true
                return SyncSnapshotBlobPayload(
                    digest: snapshot.digest,
                    revisionKind: snapshot.revisionKind,
                    archiveFormat: .singleFile,
                    entryRelativePath: "payload",
                    uncompressedByteCount: snapshot.byteCount,
                    archiveSHA256: snapshot.digest
                )
            }
        )
        XCTAssertTrue(invokedOutsideReadLock)
        XCTAssertNotNil(envelope)
        XCTAssertNotNil(UUID(uuidString: try db.syncDeviceID()))
    }

    func testFetchDeferredSyncEnvelopesThrowsCorruptValueInsteadOfDropping() async throws {
        let (db, _) = try makeTestLibrary(name: "deferred-corrupt")
        try await db.pool.write { database in
            try database.execute(
                sql: """
                    INSERT INTO sync_deferred_records (record_type, record_id, payload_json, received_at)
                    VALUES ('ORAnnotation', 'corrupt-1', ?, ?)
                    """,
                arguments: [Data("{bad".utf8), Date.now]
            )
        }
        XCTAssertThrowsError(try db.fetchDeferredSyncEnvelopes()) { error in
            XCTAssertEqual(
                error as? LibraryDatabaseError,
                .corruptValue(
                    table: "sync_deferred_records",
                    column: "payload_json",
                    value: "ORAnnotation:corrupt-1"
                )
            )
        }
    }

    func testSyncEnvelopeIsNewerIsStrictTotalOrderOnIntegerMicroseconds() {
        let t0 = Date(timeIntervalSince1970: 1_760_000_000.000_000)
        let t1 = Date(timeIntervalSince1970: 1_760_000_000.000_300)
        let t2 = Date(timeIntervalSince1970: 1_760_000_000.000_600)

        // Previously non-transitive under the 0.0005s epsilon: (t0, z) > (t1, m) > (t2, a) > (t0, z).
        XCTAssertTrue(SyncEnvelope.isNewer(candidateDate: t2, candidateDeviceID: "a", than: t1, existingDeviceID: "m"))
        XCTAssertTrue(SyncEnvelope.isNewer(candidateDate: t1, candidateDeviceID: "m", than: t0, existingDeviceID: "z"))
        XCTAssertTrue(SyncEnvelope.isNewer(candidateDate: t2, candidateDeviceID: "a", than: t0, existingDeviceID: "z"))
        XCTAssertFalse(SyncEnvelope.isNewer(candidateDate: t0, candidateDeviceID: "z", than: t1, existingDeviceID: "m"))

        // Exact microsecond ties still break deterministically by lexicographical deviceID.
        XCTAssertTrue(SyncEnvelope.isNewer(candidateDate: t0, candidateDeviceID: "b", than: t0, existingDeviceID: "a"))
        XCTAssertFalse(SyncEnvelope.isNewer(candidateDate: t0, candidateDeviceID: "a", than: t0, existingDeviceID: "b"))
        XCTAssertFalse(SyncEnvelope.isNewer(candidateDate: t0, candidateDeviceID: "a", than: t0, existingDeviceID: "a"))
    }

    func testCorruptLocalReadingProgressIsPreservedWithoutRemoteOverwrite() async throws {
        let (db, lib) = try makeTestLibrary(name: "corrupt-progress-preserve")
        let fixtureDir = try makeTempDir(prefix: "corrupt-progress-files")
        let doc = try makeFile(in: fixtureDir, name: "Book.md", contents: "Chapter 1\n")
        let imp = try await lib.importLocalSource(at: doc)

        let corruptBytes = Data("not-valid-json".utf8)
        try await db.pool.write { database in
            try database.execute(
                sql: """
                    INSERT OR REPLACE INTO reading_progress (space_id, schema_version, payload_json, updated_at)
                    VALUES (?, ?, ?, ?)
                    """,
                arguments: [imp.space.id, ReadingProgress.currentSchemaVersion, corruptBytes, Date.now]
            )
        }

        let engine = SyncMergeEngine(database: db)
        let remoteProgress = ReadingProgress(activeGoal: .quickOverview, lastActiveAt: Date.now.addingTimeInterval(60))
        let result = try engine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: SyncRecordKey(type: .readingProgress, recordID: imp.space.id),
                updatedAt: remoteProgress.lastActiveAt,
                modifiedByDeviceID: "remote-device",
                payload: .readingProgress(SyncReadingProgressPayload(spaceID: imp.space.id, progress: remoteProgress))
            )
        ]))
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertEqual(result.errors.count, 1)

        let storedBytes = try await db.pool.read { database in
            try Data.fetchOne(
                database,
                sql: "SELECT payload_json FROM reading_progress WHERE space_id = ?",
                arguments: [imp.space.id]
            )
        }
        XCTAssertEqual(storedBytes, corruptBytes)
    }

    func testSnapshotBlobArchiverPackRespectsCustomMaximumArchiveBytesAndCleansUpOnError() async throws {
        let (db, lib) = try makeTestLibrary(name: "archiver-custom-limit")
        let fixtureDir = try makeTempDir(prefix: "archiver-limit-files")
        let singleFile = try makeFile(in: fixtureDir, name: "Single.txt", contents: String(repeating: "x", count: 64))
        let singleImport = try await lib.importLocalSource(at: singleFile)

        let dirURL = fixtureDir.appendingPathComponent("Folder", isDirectory: true)
        _ = try makeFile(in: dirURL, name: "a.txt", contents: String(repeating: "y", count: 64))
        let dirImport = try await lib.importLocalSource(at: dirURL)

        let stageDir = try makeTempDir(prefix: "archiver-limit-stage")
        let archiver = SnapshotBlobArchiver(layout: db.layout, maximumArchiveBytes: 16)

        XCTAssertThrowsError(try archiver.pack(snapshot: singleImport.snapshot, stagingDirectory: stageDir)) { error in
            if case SyncError.blobArchiveLimitExceeded = error {
            } else {
                XCTFail("Expected SyncError.blobArchiveLimitExceeded, got \(error)")
            }
        }
        XCTAssertThrowsError(try archiver.pack(snapshot: dirImport.snapshot, stagingDirectory: stageDir)) { error in
            if case SyncError.blobArchiveLimitExceeded = error {
            } else {
                XCTFail("Expected SyncError.blobArchiveLimitExceeded, got \(error)")
            }
        }
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(atPath: stageDir.path).isEmpty,
            "Failed pack must remove temporary zip archive"
        )
    }

    func testSyncCoordinatorCoalescesConcurrentTransportStarts() async throws {
        let (db, _) = try makeTestLibrary(name: "coalesce-start")
        try db.setCloudSyncEnabled(true)
        let transport = CountingStartTestTransport()
        let coordinator = SyncCoordinator(database: db, transport: transport)

        let first = Task { await coordinator.syncNow() }
        await transport.waitUntilStartEntered()
        let second = Task { await coordinator.handleSceneBecameActive() }
        try await Task.sleep(for: .milliseconds(50))
        let countWhileStarting = await transport.startCount
        XCTAssertEqual(countWhileStarting, 1)

        await transport.releaseStart()
        await first.value
        await second.value
        let finalCount = await transport.startCount
        XCTAssertEqual(finalCount, 1)
        await coordinator.stop()
    }

    func testTranslationCoderAcceptsFractionalAndWholeSecondISO8601() throws {
        struct DateBox: Codable, Equatable {
            let timestamp: Date
        }
        let whole = try JSONDecoder.translation.decode(
            DateBox.self,
            from: Data(#"{"timestamp":"2026-01-02T03:04:05Z"}"#.utf8)
        )
        let fractional = try JSONDecoder.translation.decode(
            DateBox.self,
            from: Data(#"{"timestamp":"2026-01-02T03:04:05.123456Z"}"#.utf8)
        )
        XCTAssertEqual(fractional.timestamp.timeIntervalSince(whole.timestamp), 0.123_456, accuracy: 0.000_001)
        let reencoded = try JSONEncoder.translation.encode(fractional)
        let roundTripped = try JSONDecoder.translation.decode(DateBox.self, from: reencoded)
        XCTAssertEqual(roundTripped.timestamp.timeIntervalSince1970, fractional.timestamp.timeIntervalSince1970, accuracy: 0.000_001)
    }

    func testSoftDeletePreservesServerSystemFieldsForSubsequentTagLinkReadd() async throws {
        let (db, lib) = try makeTestLibrary(name: "soft-delete-sf")
        try db.setCloudSyncEnabled(true)
        let dir = try makeTempDir(prefix: "soft-delete-sf")
        let doc = try makeFile(in: dir, name: "a.md", contents: "# A\nBody")
        let imp = try await lib.importLocalSource(at: doc)
        let t1 = Date.now.addingTimeInterval(-30)
        let t2 = Date.now.addingTimeInterval(-10)
        let sf1 = Data("ck-system-fields-v1".utf8)
        let sf2 = Data("ck-system-fields-v2-deleted".utf8)
        let ann = Annotation(
            id: "ann-sd-1",
            spaceID: imp.space.id,
            sourceID: imp.source.id,
            snapshotID: imp.snapshot.id,
            kind: .note,
            locator: Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "1"]),
            anchorState: .current,
            selectedText: nil,
            note: "note",
            color: nil,
            createdAt: t1,
            updatedAt: t1
        )
        try db.saveAnnotation(ann)
        let tagID = try await db.createNotesTag(name: "sync-tag")
        let linkKey = SyncRecordKey(
            type: .annotationTagLink,
            recordID: SyncRecordKey.tagLinkID(annotationID: ann.id, tagID: tagID)
        )
        try await db.pool.write { database in
            try database.execute(
                sql: "INSERT INTO annotation_tag_links (annotation_id, tag_id) VALUES (?, ?)",
                arguments: [ann.id, tagID]
            )
            try LibraryDatabase.saveSyncRecordVersion(
                SyncRecordVersion(key: linkKey, updatedAt: t1, deviceID: "dev-a", contentHash: "h1", systemFields: sf1),
                in: database
            )
        }

        let engine = SyncMergeEngine(database: db)
        let deleteResult = try engine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: linkKey,
                updatedAt: t2,
                modifiedByDeviceID: "dev-b",
                isDeleted: true,
                payload: nil,
                systemFields: sf2
            )
        ]))
        XCTAssertEqual(deleteResult.appliedCount, 1)
        let linkExistsAfterDelete = try await db.pool.read { database in
            try Bool.fetchOne(
                database,
                sql: "SELECT EXISTS(SELECT 1 FROM annotation_tag_links WHERE annotation_id = ? AND tag_id = ?)",
                arguments: [ann.id, tagID]
            ) == true
        }
        XCTAssertFalse(linkExistsAfterDelete)
        let savedVersion = try XCTUnwrap(try db.syncRecordVersion(for: linkKey))
        XCTAssertEqual(savedVersion.systemFields, sf2)
        XCTAssertEqual(savedVersion.contentHash, "")

        // Re-adding the tag link must pick up `sf2` on the outgoing envelope so CloudKit accepts overwrite.
        try await db.editNote(id: ann.id, expectedUpdatedAt: t1, note: "note", tagIDs: [tagID])
        let outgoing = try XCTUnwrap(try db.buildOutgoingSyncEnvelope(for: linkKey))
        XCTAssertEqual(outgoing.systemFields, sf2)
        XCTAssertFalse(outgoing.isDeleted)
    }

    func testReplayingOlderSoftDeletePreservesNewerPendingTagLinkUpsertAndRefreshesSystemFields() async throws {
        let (db, lib) = try makeTestLibrary(name: "soft-delete-race")
        try db.setCloudSyncEnabled(true)
        let dir = try makeTempDir(prefix: "soft-delete-race")
        let doc = try makeFile(in: dir, name: "a.md", contents: "# A\nBody")
        let imp = try await lib.importLocalSource(at: doc)
        let t1 = Date.now.addingTimeInterval(-30)
        let t2 = Date.now.addingTimeInterval(-10)
        let sf1 = Data("ck-system-fields-stale".utf8)
        let sf2 = Data("ck-system-fields-soft-delete".utf8)
        let ann = Annotation(
            id: "ann-race-1",
            spaceID: imp.space.id,
            sourceID: imp.source.id,
            snapshotID: imp.snapshot.id,
            kind: .note,
            locator: Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "1"]),
            anchorState: .current,
            selectedText: nil,
            note: "note",
            color: nil,
            createdAt: t1,
            updatedAt: t1
        )
        try db.saveAnnotation(ann)
        let tagID = try await db.createNotesTag(name: "race-tag")
        let linkKey = SyncRecordKey(
            type: .annotationTagLink,
            recordID: SyncRecordKey.tagLinkID(annotationID: ann.id, tagID: tagID)
        )
        try db.saveSyncRecordVersion(
            SyncRecordVersion(key: linkKey, updatedAt: t1, deviceID: "dev-a", contentHash: "h1", systemFields: sf1)
        )

        // Device A re-adds the tag link at t3 (~now > t2) while holding stale `sf1`.
        try await db.editNote(id: ann.id, expectedUpdatedAt: t1, note: "note", tagIDs: [tagID])

        // Replaying the server's older soft-delete (from `serverRecordChanged`) must keep the link
        // and pending upsert, and refresh `systemFields` to `sf2` for retry.
        let engine = SyncMergeEngine(database: db)
        let replay = try engine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: linkKey,
                updatedAt: t2,
                modifiedByDeviceID: "dev-b",
                isDeleted: true,
                payload: nil,
                systemFields: sf2
            )
        ]))
        XCTAssertEqual(replay.conflictsResolved, 1)
        XCTAssertEqual(replay.skippedCount, 1)
        let linkStillExists = try await db.pool.read { database in
            try Bool.fetchOne(
                database,
                sql: "SELECT EXISTS(SELECT 1 FROM annotation_tag_links WHERE annotation_id = ? AND tag_id = ?)",
                arguments: [ann.id, tagID]
            ) == true
        }
        XCTAssertTrue(linkStillExists)
        XCTAssertEqual(try db.pendingSyncChange(for: linkKey)?.changeKind, .upsert)
        XCTAssertNil(try db.syncTombstone(for: linkKey))
        XCTAssertEqual(try db.syncRecordVersion(for: linkKey)?.systemFields, sf2)
        XCTAssertEqual(try db.buildOutgoingSyncEnvelope(for: linkKey)?.systemFields, sf2)

        // Conversely, a backfill-enqueued pending upsert (enqueued_at = now, entity updated_at = t1 < t2)
        // must NOT resurrect a record deleted at t2, and must still save `sf2`.
        let staleTagID = try await db.createNotesTag(name: "stale-tag")
        let staleAnn = Annotation(
            id: "ann-stale-1",
            spaceID: imp.space.id,
            sourceID: imp.source.id,
            snapshotID: imp.snapshot.id,
            kind: .note,
            locator: Locator(sourceID: imp.source.id, snapshotID: imp.snapshot.id, adapterID: "markdown", payload: ["startLine": "1"]),
            anchorState: .current,
            selectedText: nil,
            note: "stale",
            color: nil,
            createdAt: t1,
            updatedAt: t1
        )
        try db.saveAnnotation(staleAnn)
        let staleKey = SyncRecordKey(
            type: .annotationTagLink,
            recordID: SyncRecordKey.tagLinkID(annotationID: staleAnn.id, tagID: staleTagID)
        )
        try await db.pool.write { database in
            try database.execute(
                sql: "INSERT INTO annotation_tag_links (annotation_id, tag_id) VALUES (?, ?)",
                arguments: [staleAnn.id, staleTagID]
            )
            try LibraryDatabase.enqueuePendingSyncChange(in: database, key: staleKey, kind: .upsert, at: .now)
        }
        let staleReplay = try engine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: staleKey,
                updatedAt: t2,
                modifiedByDeviceID: "dev-b",
                isDeleted: true,
                payload: nil,
                systemFields: sf2
            )
        ]))
        XCTAssertEqual(staleReplay.appliedCount, 1)
        XCTAssertNil(try db.pendingSyncChange(for: staleKey))
        XCTAssertEqual(try db.syncRecordVersion(for: staleKey)?.systemFields, sf2)
    }

    func testNewerLocalTombstonePreservesServerSystemFieldsAgainstOlderUpsertAndSoftDelete() async throws {
        let (db, lib) = try makeTestLibrary(name: "tombstone-sf")
        try db.setCloudSyncEnabled(true)
        let dir = try makeTempDir(prefix: "tombstone-sf")
        let doc = try makeFile(in: dir, name: "a.md", contents: "# A\nBody")
        let imp = try await lib.importLocalSource(at: doc)
        let t1 = Date.now.addingTimeInterval(-30)
        let t2 = Date.now.addingTimeInterval(-20)
        let t3 = Date.now.addingTimeInterval(-5)
        let sfUpsert = Data("ck-sf-older-upsert".utf8)
        let sfDelete = Data("ck-sf-older-delete".utf8)
        let key = SyncRecordKey(type: .readingSpace, recordID: imp.space.id)

        try await db.pool.write { database in
            try LibraryDatabase.recordLocalSyncDelete(in: database, key: key, at: t3)
        }

        let engine = SyncMergeEngine(database: db)
        let upsertConflict = try engine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: key,
                updatedAt: t1,
                modifiedByDeviceID: "dev-b",
                payload: .readingSpace(imp.space),
                systemFields: sfUpsert
            )
        ]))
        XCTAssertEqual(upsertConflict.skippedCount, 1)
        XCTAssertEqual(try db.pendingSyncChange(for: key)?.changeKind, .delete)
        XCTAssertEqual(try db.syncRecordVersion(for: key)?.systemFields, sfUpsert)

        let deleteConflict = try engine.apply(batch: SyncRemoteBatch(upserts: [
            SyncEnvelope(
                key: key,
                updatedAt: t2,
                modifiedByDeviceID: "dev-b",
                isDeleted: true,
                payload: nil,
                systemFields: sfDelete
            )
        ]))
        XCTAssertEqual(deleteConflict.skippedCount, 1)
        XCTAssertEqual(try db.pendingSyncChange(for: key)?.changeKind, .delete)
        XCTAssertEqual(try db.syncTombstone(for: key)?.deletedAt.timeIntervalSince1970 ?? 0, t3.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(try db.syncRecordVersion(for: key)?.systemFields, sfDelete)
    }

    func testColdStartRemoteBatchDeliveredDuringTransportStartIsAppliedNotDropped() async throws {
        let server = InMemoryCloudSyncServer()
        let (dbA, libA) = try makeTestLibrary(name: "coldstart-a")
        let (dbB, _) = try makeTestLibrary(name: "coldstart-b")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let dir = try makeTempDir(prefix: "coldstart-src")
        let docURL = try makeFile(in: dir, name: "coldstart.md", contents: "# Cold Start\n\nParagraph for cross-device sync.")
        let imported = try await libA.importLocalSource(at: docURL)

        let transportA1 = InMemoryCloudSyncTransport(server: server, database: dbA, storagePolicy: policy)
        let coordinatorA1 = SyncCoordinator(database: dbA, transport: transportA1, storagePolicy: policy)
        await coordinatorA1.start()
        await coordinatorA1.setEnabled(true)
        await coordinatorA1.syncNow()
        let sequenceAfterSeed = try await server.fetchChanges(sinceSequence: 0).newSequence
        await coordinatorA1.stop()

        let transportB = InMemoryCloudSyncTransport(server: server, database: dbB, storagePolicy: policy)
        let coordinatorB = SyncCoordinator(database: dbB, transport: transportB, storagePolicy: policy)
        await coordinatorB.start()
        await coordinatorB.setEnabled(true)
        await coordinatorB.syncNow()

        let syncedSpace = try XCTUnwrap(dbB.fetchSpaces().first { $0.id == imported.space.id })
        let syncedSource = try XCTUnwrap(dbB.fetchSources().first { $0.id == imported.source.id })
        let syncedSnapshotID = try XCTUnwrap(syncedSource.latestSnapshotID)
        let syncedSnapshot = try XCTUnwrap(dbB.fetchSnapshot(id: syncedSnapshotID))

        let later = Date.now.addingTimeInterval(5)
        let locator = Locator(
            sourceID: syncedSource.id,
            snapshotID: syncedSnapshot.id,
            adapterID: MarkdownAdapter.id,
            payload: ["path": "coldstart.md"],
            structuralPath: "Cold Start",
            textQuote: TextQuote(prefix: nil, exact: "Paragraph for cross-device sync.", suffix: nil),
            fingerprint: syncedSnapshot.digest
        )
        var progressB = try dbB.fetchReadingProgress(spaceID: syncedSpace.id)
        progressB.sourcePositions[syncedSource.id] = SourcePosition(
            sourceID: syncedSource.id,
            locator: locator,
            updatedAt: later,
            progressFraction: 0.88,
            granularity: .text,
            displayLabel: "88%"
        )
        progressB.lastActiveAt = later
        try dbB.saveReadingProgress(progressB, spaceID: syncedSpace.id)

        let annotationID = UUID().uuidString.lowercased()
        try dbB.saveAnnotation(
            Annotation(
                id: annotationID,
                spaceID: syncedSpace.id,
                sourceID: syncedSource.id,
                snapshotID: syncedSnapshot.id,
                kind: .highlight,
                locator: locator,
                anchorState: .current,
                selectedText: "Paragraph for cross-device sync.",
                note: "iPhone -> Mac cold-start highlight",
                color: HighlightColor.sage.rawValue,
                createdAt: later,
                updatedAt: later
            )
        )
        let savedAnnotation = try XCTUnwrap(dbB.fetchAnnotations(spaceID: syncedSpace.id).first { $0.id == annotationID })
        let tagID = try await dbB.createNotesTag(name: "cold-start-tag")
        try await dbB.editNote(
            id: savedAnnotation.id,
            expectedUpdatedAt: savedAnnotation.updatedAt,
            note: "iPhone -> Mac cold-start highlight",
            tagIDs: [tagID]
        )
        await coordinatorB.syncNow()
        await coordinatorB.stop()

        // Cold-start Device A with a transport that delivers remote changes during start()
        // and advances its change token before start() returns, matching CKSyncEngine's
        // automatic initial fetch on persisted state.
        let coldStartTransport = ColdStartAutoFetchTestTransport(
            server: server,
            initialSequence: sequenceAfterSeed
        )
        let coordinatorA2 = SyncCoordinator(database: dbA, transport: coldStartTransport, storagePolicy: policy)
        await coordinatorA2.start()

        let convergedProgress = try dbA.fetchReadingProgress(spaceID: imported.space.id)
        XCTAssertEqual(
            convergedProgress.sourcePositions[imported.source.id]?.progressFraction ?? -1,
            0.88,
            accuracy: 0.001
        )
        let convergedAnnotations = try dbA.fetchAnnotations(spaceID: imported.space.id)
        XCTAssertTrue(
            convergedAnnotations.contains {
                $0.id == annotationID && $0.note == "iPhone -> Mac cold-start highlight"
            }
        )
        let convergedTags = try await dbA.notesTags()
        XCTAssertTrue(convergedTags.contains { $0.normalizedName == "cold-start-tag" })

        await coordinatorA2.stop()
    }

    func testZoneChangeTokenMetadataPersistsPerZoneAndClearsOnSyncReset() throws {
        let (db, _) = try makeTestLibrary(name: "zone-token")
        let tokenA = Data("token-zone-a".utf8)
        let tokenB = Data("token-zone-b".utf8)

        XCTAssertNil(try db.loadSyncZoneChangeTokenData(zoneName: "OneReaderLibraryZone"))
        try db.saveSyncZoneChangeTokenData(tokenA, zoneName: "OneReaderLibraryZone")
        try db.saveSyncZoneChangeTokenData(tokenB, zoneName: "OneReaderLiveAcceptance_123")
        // Decoy metadata key that would have matched unescaped SQLite `LIKE 'zone_change_token_%'`.
        try db.pool.write { database in
            try database.execute(
                sql: "INSERT OR REPLACE INTO sync_metadata (key, value) VALUES (?, ?)",
                arguments: ["zone_change_tokenXkeep", Data("keep".utf8)]
            )
        }

        XCTAssertEqual(try db.loadSyncZoneChangeTokenData(zoneName: "OneReaderLibraryZone"), tokenA)
        XCTAssertEqual(try db.loadSyncZoneChangeTokenData(zoneName: "OneReaderLiveAcceptance_123"), tokenB)

        try db.resetCloudSyncMetadataPreservingLibrary()
        XCTAssertNil(try db.loadSyncZoneChangeTokenData(zoneName: "OneReaderLibraryZone"))
        XCTAssertNil(try db.loadSyncZoneChangeTokenData(zoneName: "OneReaderLiveAcceptance_123"))
        let preservedDecoy = try db.pool.read { database in
            try Data.fetchOne(
                database,
                sql: "SELECT value FROM sync_metadata WHERE key = ?",
                arguments: ["zone_change_tokenXkeep"]
            )
        }
        XCTAssertEqual(preservedDecoy, Data("keep".utf8))
    }

    func testStoppedOrDisabledCoordinatorRejectsRemoteBatchWithCancellation() async throws {
        let (db, _) = try makeTestLibrary(name: "reject-stale-batch")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )
        let transport = CapturingBatchTestTransport()
        let coordinator = SyncCoordinator(database: db, transport: transport, storagePolicy: policy)
        await coordinator.start()
        await coordinator.setEnabled(true)

        let rawAfterEnable = await transport.capturedBatchHandler()
        let capturedAfterEnable = try XCTUnwrap(rawAfterEnable)
        await coordinator.stop()
        do {
            _ = try await capturedAfterEnable(SyncRemoteBatch())
            XCTFail("Expected CancellationError when delivering remote batch after stop()")
        } catch is CancellationError {
            // Expected: prevents transport from advancing change tokens over dropped batches.
        }

        await coordinator.start()
        let rawAfterRestart = await transport.capturedBatchHandler()
        let capturedAfterRestart = try XCTUnwrap(rawAfterRestart)
        await coordinator.setEnabled(false)
        do {
            _ = try await capturedAfterRestart(SyncRemoteBatch())
            XCTFail("Expected CancellationError when delivering remote batch after setEnabled(false)")
        } catch is CancellationError {
            // Expected.
        }

        await coordinator.setEnabled(true)
        let rawBeforeReset = await transport.capturedBatchHandler()
        let capturedBeforeReset = try XCTUnwrap(rawBeforeReset)
        await coordinator.resetSyncState()
        do {
            _ = try await capturedBeforeReset(SyncRemoteBatch())
            XCTFail("Expected CancellationError when delivering remote batch from pre-reset generation")
        } catch is CancellationError {
            // Expected.
        }

        await coordinator.stop()
    }

    func testCloudKitRecordCodecMetadataDesiredKeysExcludeAssetAndDetectMetadataOnlyBlobRecords() throws {
        XCTAssertFalse(CloudKitRecordCodec.metadataDesiredKeys.contains("payloadAsset"))
        XCTAssertTrue(CloudKitRecordCodec.metadataDesiredKeys.contains("payloadJSON"))
        XCTAssertTrue(CloudKitRecordCodec.metadataDesiredKeys.contains("isDeleted"))

        let digest = String(repeating: "b", count: 64)
        let zoneID = CloudKitRecordCodec.zoneID(zoneName: "OneReaderLibraryZone")
        let blobRecordID = CloudKitRecordCodec.recordID(
            for: SyncRecordKey(type: .snapshotBlob, recordID: digest),
            zoneID: zoneID
        )

        let liveMetadataOnlyBlob = CKRecord(recordType: SyncRecordType.snapshotBlob.rawValue, recordID: blobRecordID)
        liveMetadataOnlyBlob["isDeleted"] = Int64(0) as CKRecordValue
        XCTAssertTrue(CloudKitRecordCodec.isLiveSnapshotBlobWithoutAsset(liveMetadataOnlyBlob))

        let softDeletedBlob = CKRecord(recordType: SyncRecordType.snapshotBlob.rawValue, recordID: blobRecordID)
        softDeletedBlob["isDeleted"] = Int64(1) as CKRecordValue
        XCTAssertFalse(CloudKitRecordCodec.isLiveSnapshotBlobWithoutAsset(softDeletedBlob))

        let tempDir = try makeTempDir(prefix: "desired-keys")
        let fileURL = try makeFile(in: tempDir, name: "blob.bin", contents: "bytes")
        let blobWithAsset = CKRecord(recordType: SyncRecordType.snapshotBlob.rawValue, recordID: blobRecordID)
        blobWithAsset["isDeleted"] = Int64(0) as CKRecordValue
        blobWithAsset["payloadAsset"] = CKAsset(fileURL: fileURL)
        XCTAssertFalse(CloudKitRecordCodec.isLiveSnapshotBlobWithoutAsset(blobWithAsset))

        let spaceRecord = CKRecord(
            recordType: SyncRecordType.readingSpace.rawValue,
            recordID: CloudKitRecordCodec.recordID(
                for: SyncRecordKey(type: .readingSpace, recordID: "space-1"),
                zoneID: zoneID
            )
        )
        spaceRecord["isDeleted"] = Int64(0) as CKRecordValue
        XCTAssertFalse(CloudKitRecordCodec.isLiveSnapshotBlobWithoutAsset(spaceRecord))
    }

    func testStaleGenerationStartFinishingDuringNewerStartDoesNotStopNewerGeneration() async throws {
        let (db, _) = try makeTestLibrary(name: "stale-start-teardown")
        let policy = LibraryStoragePolicy(
            largeImportThreshold: 500 * 1024 * 1024,
            minimumFreeCapacity: 1_024,
            capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )
        let transport = StaggeredGenerationStartTestTransport()
        let coordinator = SyncCoordinator(database: db, transport: transport, storagePolicy: policy)
        await coordinator.start()

        let gen1Task = Task {
            await coordinator.setEnabled(true)
        }
        await transport.waitUntilStartEntered(attempt: 1)

        await coordinator.setEnabled(false)
        let gen2Task = Task {
            await coordinator.setEnabled(true)
        }
        await transport.waitUntilStartEntered(attempt: 2)

        let stopCountWhenGen2Entered = await transport.stopCount()
        await transport.releaseStart(attempt: 1)
        await gen1Task.value

        let stopCountAfterGen1Completed = await transport.stopCount()
        XCTAssertEqual(stopCountAfterGen1Completed, stopCountWhenGen2Entered)

        await transport.releaseStart(attempt: 2)
        await gen2Task.value
        let activeAfterGen2 = await transport.isActive()
        XCTAssertTrue(activeAfterGen2)

        await coordinator.syncNow()
        let syncCount = await transport.syncNowCount()
        XCTAssertGreaterThanOrEqual(syncCount, 1)

        await coordinator.stop()
    }
}

private actor CountingStartTestTransport: CloudSyncTransport {
    private(set) var startCount = 0
    private var startEntered = false
    private var enterContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    func checkAvailability() async -> SyncAvailability {
        .available(containerID: SyncConfiguration.defaultContainerID)
    }

    func start(
        onRemoteBatch: @escaping @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult,
        onStatusEvent: @escaping @Sendable (SyncPhase, Date?, String?) async -> Void
    ) async throws {
        startCount += 1
        startEntered = true
        enterContinuation?.resume()
        enterContinuation = nil
        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
        }
    }

    func waitUntilStartEntered() async {
        if startEntered { return }
        await withCheckedContinuation { continuation in
            enterContinuation = continuation
        }
    }

    func releaseStart() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    func stop() async {}
    func notifyPendingLocalChanges() async {}
    func syncNow() async throws {}
    func resetState() async throws {}
}

private actor BlockingFetchTestTransport: CloudSyncTransport {
    private var started = false
    private var fetchStartedContinuation: CheckedContinuation<Void, Never>?
    private var fetchReleaseContinuation: CheckedContinuation<Void, Never>?
    private var fetchHasStarted = false
    private(set) var didAttemptSendAfterStop = false

    func checkAvailability() async -> SyncAvailability {
        .available(containerID: SyncConfiguration.defaultContainerID)
    }

    func start(
        onRemoteBatch: @escaping @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult,
        onStatusEvent: @escaping @Sendable (SyncPhase, Date?, String?) async -> Void
    ) async throws {
        started = true
    }

    func stop() async {
        started = false
    }

    func notifyPendingLocalChanges() async {}

    func resetState() async throws {}

    func waitUntilFetchStarted() async {
        if fetchHasStarted { return }
        await withCheckedContinuation { continuation in
            fetchStartedContinuation = continuation
        }
    }

    func releaseFetch() {
        fetchReleaseContinuation?.resume()
        fetchReleaseContinuation = nil
    }

    func syncNow() async throws {
        fetchHasStarted = true
        fetchStartedContinuation?.resume()
        fetchStartedContinuation = nil

        await withCheckedContinuation { continuation in
            fetchReleaseContinuation = continuation
        }
        try Task.checkCancellation()
        guard started else { return }
        didAttemptSendAfterStop = true
    }
}

private actor ColdStartAutoFetchTestTransport: CloudSyncTransport {
    private let server: InMemoryCloudSyncServer
    private var lastFetchedSequence: Int64
    private var onRemoteBatch: (@Sendable (SyncRemoteBatch) async throws -> SyncApplyResult)?

    init(server: InMemoryCloudSyncServer, initialSequence: Int64) {
        self.server = server
        self.lastFetchedSequence = initialSequence
    }

    func checkAvailability() async -> SyncAvailability {
        .available(containerID: SyncConfiguration.defaultContainerID)
    }

    func start(
        onRemoteBatch: @escaping @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult,
        onStatusEvent: @escaping @Sendable (SyncPhase, Date?, String?) async -> Void
    ) async throws {
        self.onRemoteBatch = onRemoteBatch
        let fetched = try await server.fetchChanges(sinceSequence: lastFetchedSequence)
        lastFetchedSequence = fetched.newSequence
        if !fetched.batch.upserts.isEmpty || !fetched.batch.deletes.isEmpty || fetched.batch.zoneWasReset {
            _ = try await onRemoteBatch(fetched.batch)
        }
    }

    func stop() async {
        onRemoteBatch = nil
    }

    func notifyPendingLocalChanges() async {}

    func syncNow() async throws {
        guard let onRemoteBatch else { return }
        let fetched = try await server.fetchChanges(sinceSequence: lastFetchedSequence)
        lastFetchedSequence = fetched.newSequence
        if !fetched.batch.upserts.isEmpty || !fetched.batch.deletes.isEmpty || fetched.batch.zoneWasReset {
            _ = try await onRemoteBatch(fetched.batch)
        }
    }

    func resetState() async throws {
        lastFetchedSequence = 0
    }
}

private actor CapturingBatchTestTransport: CloudSyncTransport {
    private var batchHandler: (@Sendable (SyncRemoteBatch) async throws -> SyncApplyResult)?

    func checkAvailability() async -> SyncAvailability {
        .available(containerID: SyncConfiguration.defaultContainerID)
    }

    func start(
        onRemoteBatch: @escaping @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult,
        onStatusEvent: @escaping @Sendable (SyncPhase, Date?, String?) async -> Void
    ) async throws {
        batchHandler = onRemoteBatch
    }

    func capturedBatchHandler() -> (@Sendable (SyncRemoteBatch) async throws -> SyncApplyResult)? {
        batchHandler
    }

    func stop() async {}
    func notifyPendingLocalChanges() async {}
    func syncNow() async throws {}
    func resetState() async throws {}
}

private actor StaggeredGenerationStartTestTransport: CloudSyncTransport {
    private var startAttempt = 0
    private var enteredAttempts: Set<Int> = []
    private var enteredWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var releaseWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var preReleasedAttempts: Set<Int> = []
    private var stops = 0
    private var active = false
    private var syncs = 0

    func checkAvailability() async -> SyncAvailability {
        .available(containerID: SyncConfiguration.defaultContainerID)
    }

    func start(
        onRemoteBatch: @escaping @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult,
        onStatusEvent: @escaping @Sendable (SyncPhase, Date?, String?) async -> Void
    ) async throws {
        startAttempt += 1
        let attempt = startAttempt
        active = true
        enteredAttempts.insert(attempt)
        enteredWaiters.removeValue(forKey: attempt)?.resume()
        if !preReleasedAttempts.remove(attempt).isNil {
            return
        }
        await withCheckedContinuation { continuation in
            releaseWaiters[attempt] = continuation
        }
    }

    func waitUntilStartEntered(attempt: Int) async {
        if enteredAttempts.contains(attempt) { return }
        await withCheckedContinuation { continuation in
            enteredWaiters[attempt] = continuation
        }
    }

    func releaseStart(attempt: Int) {
        if let continuation = releaseWaiters.removeValue(forKey: attempt) {
            continuation.resume()
        } else {
            preReleasedAttempts.insert(attempt)
        }
    }

    func stop() async {
        stops += 1
        active = false
    }

    func stopCount() -> Int { stops }
    func isActive() -> Bool { active }
    func syncNowCount() -> Int { syncs }

    func notifyPendingLocalChanges() async {}

    func syncNow() async throws {
        guard active else {
            throw SyncError.missingEntitlement("stopped")
        }
        syncs += 1
    }

    func resetState() async throws {}
}

private extension Optional {
    var isNil: Bool { self == nil }
}

private final class LockBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
