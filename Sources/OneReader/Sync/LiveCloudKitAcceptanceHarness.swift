#if DEBUG
import CloudKit
import Foundation
#if os(macOS)
import Darwin
#endif

/// Opt-in `#if DEBUG` live CloudKit round-trip acceptance harness verifying
/// real `Mac -> iCloud -> iPhone -> iCloud -> Mac` sync against an isolated
/// ephemeral record zone (`OneReaderLiveAcceptance_<runID>`) inside the real
/// container `iCloud.io.github.zzqDeco.OneReader`.
///
/// Never touches the user's production `OneReaderLibraryZone` or
/// `~/Library/Application Support/OneReader`. Never compiled into Release builds.
enum LiveCloudKitAcceptanceHarness {
    enum Failure: LocalizedError {
        case invalidRunID(String)
        case unavailable(String)
        case timeout(String)
        case verificationFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidRunID(let raw):
                "Invalid ONEREADER_LIVE_CLOUDKIT_RUN_ID: \(raw)"
            case .unavailable(let detail):
                "CloudKit unavailable: \(detail)"
            case .timeout(let detail):
                "Live CloudKit sync timed out: \(detail)"
            case .verificationFailed(let detail):
                "Live CloudKit verification failed: \(detail)"
            }
        }
    }

    struct Fixture {
        let runID: String
        let zoneName: String
        let spaceTitle: String
        let filename: String
        let markdownContent: String
        let macQuote: String
        let macNote: String
        let macTagName: String
        let macProgress: Double
        let iosQuote: String
        let iosNote: String
        let iosTagName: String
        let iosProgress: Double

        init(runID: String) throws {
            let trimmed = runID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.count <= 64,
                  trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
                throw Failure.invalidRunID(runID)
            }
            self.runID = trimmed
            self.zoneName = "OneReaderLiveAcceptance_\(trimmed)"
            self.spaceTitle = "Mac 跨端同步首验 \(trimmed)"
            self.filename = "live-sync-\(trimmed).md"
            self.macQuote = "Anchor quote for live CloudKit highlight sync."
            self.iosQuote = "Cross-device Mac to iPhone immutable snapshot verification."
            self.markdownContent = """
                # OneReader Live CloudKit Sync (\(trimmed))

                Paragraph 1: \(self.iosQuote)

                Paragraph 2: \(self.macQuote)
                """
            self.macNote = "Mac -> iPhone 真实 CloudKit 高亮批注 (\(trimmed))"
            self.macTagName = "cloudkit-mac"
            self.macProgress = 0.42
            self.iosNote = "iPhone -> Mac 真实 CloudKit 回传批注 (\(trimmed))"
            self.iosTagName = "cloudkit-iphone"
            self.iosProgress = 0.88
        }
    }

    private static let relaxedStoragePolicy = LibraryStoragePolicy(
        largeImportThreshold: 500 * 1024 * 1024,
        minimumFreeCapacity: 1_024,
        capacityProvider: { _ in 10 * 1024 * 1024 * 1024 }
    )

    static func configuration(for fixture: Fixture) -> SyncConfiguration {
        SyncConfiguration(
            containerID: SyncConfiguration.fromMainBundle().containerID,
            zoneName: fixture.zoneName,
            debounceSeconds: 0.2
        )
    }

    static func verifyEntitlementAndAccount(containerID: String) async throws -> String {
        let entitlement = CloudKitEntitlementChecker.checkEntitlement(containerID: containerID)
        guard entitlement.isUsable else {
            throw Failure.unavailable("Entitlement check failed: \(entitlement.summary)")
        }
        let container = CKContainer(identifier: containerID)
        let status = try await container.accountStatus()
        guard status == .available else {
            throw Failure.unavailable("CKContainer(\(containerID)).accountStatus() = \(status.rawValue)")
        }
        let userRecordID = try await container.userRecordID()
        let hashPrefix = String(AdapterUtilities.sha256(userRecordID.recordName).prefix(12))
        log("verified container=\(containerID) accountStatus=available accountHashPrefix=\(hashPrefix)")
        return hashPrefix
    }

    /// Stage 1 (Mac): Seeds an isolated temporary Library with all 10 synced `OR*`
    /// record types (Space, Source, Snapshot, SnapshotBlob CKAsset, SpaceSource,
    /// ReadingProgress, ReadingHistory, Highlight/Note Annotation, Tag, TagLink)
    /// and uploads them to the ephemeral CloudKit zone.
    static func seedFromMac(runID: String, libraryRootURL: URL) async throws {
        let fixture = try Fixture(runID: runID)
        let config = configuration(for: fixture)
        _ = try await verifyEntitlementAndAccount(containerID: config.containerID)

        let preflightZone = CKRecordZone(zoneName: fixture.zoneName)
        do {
            let (saveResults, _) = try await CKContainer(identifier: config.containerID)
                .privateCloudDatabase
                .modifyRecordZones(saving: [preflightZone], deleting: [])
            for (_, outcome) in saveResults {
                _ = try outcome.get()
            }
            log("preflight confirmed zone=\(fixture.zoneName) saved in Development environment")
        } catch {
            throw Failure.unavailable("Preflight modifyRecordZones failed: \(describeError(error))")
        }

        try? FileManager.default.removeItem(at: libraryRootURL)
        try FileManager.default.createDirectory(at: libraryRootURL, withIntermediateDirectories: true)

        let database = try LibraryDatabase(rootURL: libraryRootURL)
        let library = try ManagedLibrary(database: database, storagePolicy: relaxedStoragePolicy)

        let sourceInputURL = libraryRootURL.appendingPathComponent(fixture.filename)
        try Data(fixture.markdownContent.utf8).write(to: sourceInputURL)
        let imported = try await library.importLocalSource(at: sourceInputURL)
        try? FileManager.default.removeItem(at: sourceInputURL)

        try database.updateSpace(id: imported.space.id, title: fixture.spaceTitle, isFavorite: true)

        let baseLocator = Locator(
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id,
            adapterID: MarkdownAdapter.id,
            payload: [
                "path": fixture.filename,
                "startUTF16": "0",
                "endUTF16": String(fixture.markdownContent.utf16.count),
            ],
            structuralPath: "OneReader Live CloudKit Sync",
            textQuote: TextQuote(prefix: nil, exact: fixture.macQuote, suffix: nil),
            fingerprint: imported.snapshot.digest
        )

        var progress = try database.fetchReadingProgress(spaceID: imported.space.id)
        progress.sourcePositions[imported.source.id] = SourcePosition(
            sourceID: imported.source.id,
            locator: baseLocator,
            updatedAt: .now,
            progressFraction: fixture.macProgress,
            granularity: .text,
            displayLabel: "42%"
        )
        progress.lastActiveAt = .now
        try database.saveReadingProgress(progress, spaceID: imported.space.id)

        try database.recordReadingHistory(
            ReadingHistoryEntry(
                spaceID: imported.space.id,
                sourceID: imported.source.id,
                snapshotID: imported.snapshot.id,
                locator: baseLocator,
                openedAt: .now,
                durationSeconds: 12
            )
        )

        let now = Date.now
        let highlightID = UUID().uuidString.lowercased()
        try database.saveAnnotation(
            Annotation(
                id: highlightID,
                spaceID: imported.space.id,
                sourceID: imported.source.id,
                snapshotID: imported.snapshot.id,
                kind: .highlight,
                locator: baseLocator,
                anchorState: .current,
                selectedText: fixture.macQuote,
                note: fixture.macNote,
                color: HighlightColor.amber.rawValue,
                createdAt: now,
                updatedAt: now
            )
        )
        let savedAnnotation = try database.fetchAnnotations(spaceID: imported.space.id)
            .first { $0.id == highlightID }
        guard let savedAnnotation else {
            throw Failure.verificationFailed("Failed to reload seeded Mac highlight annotation")
        }
        let macTagID = try await database.createNotesTag(name: fixture.macTagName)
        try await database.editNote(
            id: savedAnnotation.id,
            expectedUpdatedAt: savedAnnotation.updatedAt,
            note: fixture.macNote,
            tagIDs: [macTagID]
        )

        let transport = CloudKitSyncTransport(
            configuration: config,
            database: database,
            storagePolicy: relaxedStoragePolicy
        )
        let coordinator = SyncCoordinator(
            database: database,
            transport: transport,
            configuration: config,
            storagePolicy: relaxedStoragePolicy
        )
        await coordinator.start()
        await coordinator.setEnabled(true)

        try await waitUntil(timeoutSeconds: 60, description: "Mac seed upload drain") {
            await coordinator.syncNow()
            if let syncError = try database.loadLastSyncError(), !syncError.isEmpty {
                log("mac-seed transient sync error: \(syncError)")
            }
            let pending = try database.pendingSyncChangeCount()
            let blobs = try database.syncBlobStats()
            log("mac-seed progress pending=\(pending) syncedBlobs=\(blobs.syncedCount) pendingBlobs=\(blobs.pendingCount)")
            return pending == 0 && blobs.syncedCount >= 1
        }

        await coordinator.stop()
        log("mac-seed complete zone=\(fixture.zoneName) spaceID=\(imported.space.id) sourceID=\(imported.source.id) digest=\(imported.snapshot.digest.prefix(12))")
    }

    /// Stage 2 (Physical iPhone): Pulls Mac's records + CKAsset blob from real iCloud,
    /// verifies byte-exact content, progress, history, highlight, and tag, then mutates
    /// progress to 88%, adds a sage highlight + iPhone tag, and uploads back to iCloud.
    static func pullMutateAndPushOnDevice(runID: String, libraryRootURL: URL) async throws {
        let fixture = try Fixture(runID: runID)
        let config = configuration(for: fixture)
        _ = try await verifyEntitlementAndAccount(containerID: config.containerID)

        try? FileManager.default.removeItem(at: libraryRootURL)
        try FileManager.default.createDirectory(at: libraryRootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: libraryRootURL) }

        let database = try LibraryDatabase(rootURL: libraryRootURL)
        let transport = CloudKitSyncTransport(
            configuration: config,
            database: database,
            storagePolicy: relaxedStoragePolicy
        )
        let coordinator = SyncCoordinator(
            database: database,
            transport: transport,
            configuration: config,
            storagePolicy: relaxedStoragePolicy
        )
        await coordinator.start()
        do {
            await coordinator.setEnabled(true)

            var syncedSpace: ReadingSpace?
            var syncedSource: Source?
            var syncedSnapshot: SourceSnapshot?

            try await waitUntil(timeoutSeconds: 75, description: "iPhone pull from Mac via iCloud") {
                await coordinator.syncNow()
                if let syncError = try database.loadLastSyncError(), !syncError.isEmpty {
                    log("ios-pull transient sync error: \(syncError)")
                }
                let spaces = try database.fetchSpaces()
                guard let space = spaces.first(where: { $0.title == fixture.spaceTitle }) else {
                    log("ios-pull waiting for space count=\(spaces.count)")
                    return false
                }
                let sources = try database.fetchSources()
                guard let source = sources.first(where: { $0.managedState == .ready }),
                      let snapshotID = source.latestSnapshotID,
                      let snapshot = try database.fetchSnapshot(id: snapshotID),
                      let relativePath = snapshot.managedRelativePath else {
                    log("ios-pull waiting for ready source/blob sources=\(sources.count)")
                    return false
                }
                let fileURL = try database.layout.url(forRelativePath: relativePath)
                guard FileManager.default.fileExists(atPath: fileURL.path) else {
                    log("ios-pull waiting for blob file on disk")
                    return false
                }
                let annotations = try database.fetchAnnotations(spaceID: space.id)
                let tags = try await database.notesTags()
                let history = try database.fetchReadingHistory(spaceID: space.id)
                let progress = try database.fetchReadingProgress(spaceID: space.id)
                let hasMacAnnotation = annotations.contains {
                    $0.note == fixture.macNote && $0.color == HighlightColor.amber.rawValue
                }
                let hasMacTag = tags.contains { $0.normalizedName == fixture.macTagName }
                let hasProgress = abs((progress.sourcePositions[source.id]?.progressFraction ?? -1) - fixture.macProgress) < 0.001
                log("ios-pull status space=1 readySource=1 annotations=\(annotations.count) tags=\(tags.count) history=\(history.count) progressMatch=\(hasProgress)")
                if hasMacAnnotation && hasMacTag && !history.isEmpty && hasProgress {
                    syncedSpace = space
                    syncedSource = source
                    syncedSnapshot = snapshot
                    return true
                }
                return false
            }

            guard let space = syncedSpace,
                  let source = syncedSource,
                  let snapshot = syncedSnapshot,
                  let relativePath = snapshot.managedRelativePath else {
                throw Failure.verificationFailed("Expected synced Space, Source, and Snapshot on iPhone")
            }

            guard space.isFavorite else {
                throw Failure.verificationFailed("Synced Space lost isFavorite=true on iPhone")
            }

            let managedURL = try database.layout.url(forRelativePath: relativePath)
            let syncedText = try String(contentsOf: managedURL, encoding: .utf8)
            guard syncedText == fixture.markdownContent else {
                throw Failure.verificationFailed("Synced Markdown bytes on iPhone did not match Mac source content")
            }

            // Mutate state on the physical iPhone and push back to CloudKit.
            let iosLocator = Locator(
                sourceID: source.id,
                snapshotID: snapshot.id,
                adapterID: MarkdownAdapter.id,
                payload: ["path": fixture.filename],
                structuralPath: "OneReader Live CloudKit Sync",
                textQuote: TextQuote(prefix: nil, exact: fixture.iosQuote, suffix: nil),
                fingerprint: snapshot.digest
            )

            var updatedProgress = try database.fetchReadingProgress(spaceID: space.id)
            let laterTimestamp = Date.now.addingTimeInterval(2)
            updatedProgress.sourcePositions[source.id] = SourcePosition(
                sourceID: source.id,
                locator: iosLocator,
                updatedAt: laterTimestamp,
                progressFraction: fixture.iosProgress,
                granularity: .text,
                displayLabel: "88%"
            )
            updatedProgress.lastActiveAt = laterTimestamp
            try database.saveReadingProgress(updatedProgress, spaceID: space.id)

            let iosAnnotationID = UUID().uuidString.lowercased()
            try database.saveAnnotation(
                Annotation(
                    id: iosAnnotationID,
                    spaceID: space.id,
                    sourceID: source.id,
                    snapshotID: snapshot.id,
                    kind: .highlight,
                    locator: iosLocator,
                    anchorState: .current,
                    selectedText: fixture.iosQuote,
                    note: fixture.iosNote,
                    color: HighlightColor.sage.rawValue,
                    createdAt: laterTimestamp,
                    updatedAt: laterTimestamp
                )
            )
            guard let savedIOSAnnotation = try database.fetchAnnotations(spaceID: space.id)
                .first(where: { $0.id == iosAnnotationID }) else {
                throw Failure.verificationFailed("Failed to reload newly created iPhone annotation")
            }
            let iosTagID = try await database.createNotesTag(name: fixture.iosTagName)
            try await database.editNote(
                id: savedIOSAnnotation.id,
                expectedUpdatedAt: savedIOSAnnotation.updatedAt,
                note: fixture.iosNote,
                tagIDs: [iosTagID]
            )

            try await waitUntil(timeoutSeconds: 60, description: "iPhone mutation push drain") {
                await coordinator.syncNow()
                if let syncError = try database.loadLastSyncError(), !syncError.isEmpty {
                    log("ios-push transient sync error: \(syncError)")
                }
                let pending = try database.pendingSyncChangeCount()
                log("ios-push progress pending=\(pending)")
                return pending == 0
            }

            await coordinator.stop()
            log("ios-pull-mutate-push complete zone=\(fixture.zoneName) spaceID=\(space.id) iosAnnotationID=\(iosAnnotationID)")
        } catch {
            await coordinator.stop()
            throw error
        }
    }

    /// Stage 3 (Mac): Re-opens Stage 1's isolated Mac Library, pulls iPhone's
    /// progress + highlight + tag from real iCloud, verifies convergence, and
    /// deletes the ephemeral CloudKit zone and temporary directory.
    static func verifyRoundTripAndCleanupOnMac(runID: String, libraryRootURL: URL) async throws {
        let fixture = try Fixture(runID: runID)
        let config = configuration(for: fixture)
        _ = try await verifyEntitlementAndAccount(containerID: config.containerID)

        let database = try LibraryDatabase(rootURL: libraryRootURL)
        let transport = CloudKitSyncTransport(
            configuration: config,
            database: database,
            storagePolicy: relaxedStoragePolicy
        )
        let coordinator = SyncCoordinator(
            database: database,
            transport: transport,
            configuration: config,
            storagePolicy: relaxedStoragePolicy
        )
        await coordinator.start()

        do {
            try await waitUntil(timeoutSeconds: 75, description: "Mac pull of iPhone mutations via iCloud") {
                await coordinator.syncNow()
                if let syncError = try database.loadLastSyncError(), !syncError.isEmpty {
                    log("mac-verify transient sync error: \(syncError)")
                }
                guard let space = try database.fetchSpaces().first(where: { $0.title == fixture.spaceTitle }),
                      let source = try database.fetchSources().first else {
                    return false
                }
                let progress = try database.fetchReadingProgress(spaceID: space.id)
                let fraction = progress.sourcePositions[source.id]?.progressFraction ?? -1
                let annotations = try database.fetchAnnotations(spaceID: space.id)
                let tags = try await database.notesTags()
                let hasMacHighlight = annotations.contains {
                    $0.note == fixture.macNote && $0.color == HighlightColor.amber.rawValue
                }
                let hasIOSHighlight = annotations.contains {
                    $0.note == fixture.iosNote && $0.color == HighlightColor.sage.rawValue
                }
                let tagNames = Set(tags.map(\.normalizedName))
                let hasBothTags = tagNames.contains(fixture.macTagName) && tagNames.contains(fixture.iosTagName)
                log("mac-verify progress=\(String(format: "%.2f", fraction)) annotations=\(annotations.count) tags=\(tagNames.sorted())")
                return abs(fraction - fixture.iosProgress) < 0.001
                    && annotations.count == 2
                    && hasMacHighlight
                    && hasIOSHighlight
                    && hasBothTags
            }
        } catch {
            await coordinator.stop()
            await deleteEphemeralZoneBestEffort(config: config)
            try? FileManager.default.removeItem(at: libraryRootURL)
            throw error
        }

        await coordinator.stop()
        await deleteEphemeralZoneBestEffort(config: config)
        try? FileManager.default.removeItem(at: libraryRootURL)
        log("mac-verify-and-cleanup complete zoneDeleted=\(fixture.zoneName)")
    }

    static func deleteEphemeralZoneBestEffort(config: SyncConfiguration) async {
        let zoneID = CloudKitRecordCodec.zoneID(zoneName: config.zoneName)
        do {
            let (_, deleteResults) = try await CKContainer(identifier: config.containerID)
                .privateCloudDatabase
                .modifyRecordZones(saving: [], deleting: [zoneID])
            for (_, outcome) in deleteResults {
                try outcome.get()
            }
            log("deleted ephemeral zone \(config.zoneName)")
        } catch {
            log("best-effort ephemeral zone deletion failed for \(config.zoneName): \(describeError(error))")
        }
    }

#if os(macOS)
    @MainActor
    private static var hasScheduledStage = false

    @MainActor
    static func scheduleMacProcessStage() {
        guard !hasScheduledStage else { return }
        let env = ProcessInfo.processInfo.environment
        guard let stage = env["ONEREADER_LIVE_CLOUDKIT_STAGE"], !stage.isEmpty else { return }
        hasScheduledStage = true
        let runID = env["ONEREADER_LIVE_CLOUDKIT_RUN_ID"] ?? ""
        let libraryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-LiveCloudKit-\(runID)", isDirectory: true)
        Task {
            do {
                switch stage {
                case "mac-seed":
                    try await seedFromMac(runID: runID, libraryRootURL: libraryRoot)
                case "mac-verify-and-cleanup":
                    try await verifyRoundTripAndCleanupOnMac(runID: runID, libraryRootURL: libraryRoot)
                case "mac-cleanup":
                    let fixture = try Fixture(runID: runID)
                    await deleteEphemeralZoneBestEffort(config: configuration(for: fixture))
                    try? FileManager.default.removeItem(at: libraryRoot)
                default:
                    throw Failure.verificationFailed("Unknown ONEREADER_LIVE_CLOUDKIT_STAGE: \(stage)")
                }
                print("LIVE_CLOUDKIT_STAGE_OK stage=\(stage) runID=\(runID)")
                fflush(stdout)
                fflush(stderr)
                Darwin.exit(0)
            } catch {
                fputs("LIVE_CLOUDKIT_STAGE_ERROR stage=\(stage) runID=\(runID) error=\(describeError(error))\n", stderr)
                fflush(stdout)
                fflush(stderr)
                Darwin.exit(1)
            }
        }
    }
#endif

    private static func waitUntil(
        timeoutSeconds: Double,
        description: String,
        predicate: @escaping () async throws -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        while true {
            if try await predicate() {
                return
            }
            if ContinuousClock.now >= deadline {
                throw Failure.timeout(description)
            }
            try await Task.sleep(for: .milliseconds(1_500))
        }
    }

    private static func describeError(_ error: any Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain)(\(nsError.code)): \(nsError.localizedDescription) | userInfo=\(nsError.userInfo)"
    }

    private static func log(_ message: String) {
        print("[LIVE-CLOUDKIT] \(message)")
        fflush(stdout)
    }
}
#endif
