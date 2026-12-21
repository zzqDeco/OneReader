import Foundation
import GRDB
import OSLog

struct ManagedImportResult: Sendable {
    let space: ReadingSpace
    let source: Source
    let snapshot: SourceSnapshot
    let managedURL: URL
    let reusedContent: Bool
    let authorizationWarning: String?
}

struct ManagedRefreshCandidate: Sendable {
    let source: Source
    let previousSnapshotID: String
    let snapshot: SourceSnapshot
    let managedURL: URL
    let reusedContent: Bool
    let changed: Bool
    fileprivate let createdContainerURL: URL?
}

actor ManagedLibrary {
    typealias TrashHandler = @Sendable (URL) throws -> URL
    typealias RemovalRecoveryRestoreHandler = @Sendable (
        RemovalRecoveryRecord,
        ApplicationSupportLayout,
        FileManager
    ) throws -> Void

    private static let logger = Logger(
        subsystem: "io.github.zzqDeco.OneReader",
        category: "ManagedLibrary"
    )

    let database: LibraryDatabase
    let blobStore: ContentBlobStore
    private let fileManager: FileManager
    private let storagePolicy: LibraryStoragePolicy
    private let trashHandler: TrashHandler
    private let usesPersistentRemovalRecovery: Bool
    private let removalRecoveryRestoreHandler: RemovalRecoveryRestoreHandler
    private var isStorageMutationLocked = false
    private var storageMutationWaiters: [CheckedContinuation<Void, Never>] = []

    private func withStorageLock<T>(
        _ operation: () async throws -> T
    ) async rethrows -> T {
        while isStorageMutationLocked {
            await withCheckedContinuation { continuation in
                storageMutationWaiters.append(continuation)
            }
        }
        isStorageMutationLocked = true
        defer {
            isStorageMutationLocked = false
            if !storageMutationWaiters.isEmpty {
                let next = storageMutationWaiters.removeFirst()
                next.resume()
            }
        }
        return try await operation()
    }

    init(
        database: LibraryDatabase,
        fileManager: FileManager = .default,
        storagePolicy: LibraryStoragePolicy = .production,
        trashHandler: @escaping TrashHandler = ManagedLibrary.moveToTrash,
        usesPersistentRemovalRecovery: Bool = ManagedLibrary.platformUsesPersistentRemovalRecovery,
        removalRecoveryRestoreHandler: @escaping RemovalRecoveryRestoreHandler = {
            record, layout, fileManager in
            try RemovalRecoveryJournal.restore(
                record,
                layout: layout,
                fileManager: fileManager
            )
        }
    ) throws {
        self.database = database
        self.blobStore = ContentBlobStore(layout: database.layout)
        self.fileManager = fileManager
        self.storagePolicy = storagePolicy
        self.trashHandler = trashHandler
        self.usesPersistentRemovalRecovery = usesPersistentRemovalRecovery
        self.removalRecoveryRestoreHandler = removalRecoveryRestoreHandler
        try ContentBlobStore.recoverAndCleanStartup(
            layout: database.layout,
            activeSourceIDs: Set(try database.fetchSources().map(\.id)),
            activeSnapshotIDs: database.activeSnapshotIDs(),
            fileManager: fileManager
        )
        do {
            _ = try Self.runStorageMaintenance(
                database: database,
                fileManager: fileManager,
                now: .now,
                minimumContainerAge: 3600,
                tombstoneRetention: 90 * 24 * 3600
            )
        } catch {
            Self.logger.warning(
                "Startup storage maintenance skipped after non-fatal error: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    @discardableResult
    func performStorageMaintenance(
        now: Date = .now,
        minimumContainerAge: TimeInterval = 3600,
        tombstoneRetention: TimeInterval = 90 * 24 * 3600
    ) async throws -> StorageMaintenanceReport {
        try await withStorageLock {
            let tombstoneCutoff = now.addingTimeInterval(-max(0, tombstoneRetention))
            let prunedTombstones = try database.pruneAgedSyncTombstones(olderThan: tombstoneCutoff)
            let protectedDigests = try database.protectedManagedContentDigests()
            let prunedContainers = try await blobStore.pruneOrphanContainers(
                protectedDigests: protectedDigests,
                now: now,
                minimumContainerAge: minimumContainerAge
            )
            return StorageMaintenanceReport(
                prunedTombstoneCount: prunedTombstones,
                prunedContainerCount: prunedContainers
            )
        }
    }

    func importLocalSource(
        at sourceURL: URL,
        intoSpaceID spaceID: String? = nil,
        allowLargeImport: Bool = false,
        capture: CaptureImportContext? = nil
    ) async throws -> ManagedImportResult {
        if let capture, let existing = try existingCaptureImport(capture) { return existing }
        guard sourceURL.isFileURL else {
            throw LibraryStorageError.unsupportedSource(sourceURL.absoluteString)
        }

        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let accessBookmark: Data?
        let authorizationWarning: String?
        do {
            accessBookmark = try sourceURL.bookmarkData(
                options: Self.bookmarkCreationOptions,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            authorizationWarning = nil
        } catch {
            accessBookmark = nil
            authorizationWarning = "未能保存持久读取授权；刷新此本地来源时可能需要重新选择原文件。"
        }
        let inspection = try await Task.detached(priority: .userInitiated) {
            try LocalSourceInspector.inspect(sourceURL)
        }.value

        return try await importInspectedSource(
            at: sourceURL,
            inspection: inspection,
            displayName: inspection.displayName,
            originKind: inspection.isDirectory ? .localDirectory : .localFile,
            originURL: capture == nil ? sourceURL.standardizedFileURL : nil,
            revisionKind: inspection.isDirectory ? .directoryTreeDigest : .contentDigest,
            revision: inspection.primaryRevision,
            intoSpaceID: spaceID,
            allowLargeImport: allowLargeImport,
            accessBookmark: capture == nil ? accessBookmark : nil,
            authorizationWarning: capture == nil ? authorizationWarning : nil,
            capture: capture
        )
    }

    func importFetchedSource(
        at stagedSourceURL: URL,
        displayName: String,
        originKind: SourceOriginKind,
        originURL: URL,
        revisionKind: SourceRevisionKind,
        revision: String? = nil,
        intoSpaceID spaceID: String? = nil,
        allowLargeImport: Bool = false,
        capture: CaptureImportContext? = nil
    ) async throws -> ManagedImportResult {
        if let capture, let existing = try existingCaptureImport(capture) { return existing }
        guard stagedSourceURL.isFileURL,
              originKind == .remoteURL || originKind == .githubRepository else {
            throw LibraryStorageError.unsupportedSource(originURL.absoluteString)
        }
        let inspection = try await Task.detached(priority: .userInitiated) {
            try LocalSourceInspector.inspect(stagedSourceURL)
        }.value
        let normalizedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await importInspectedSource(
            at: stagedSourceURL,
            inspection: inspection,
            displayName: normalizedName.isEmpty ? inspection.displayName : normalizedName,
            originKind: originKind,
            originURL: originURL,
            revisionKind: revisionKind,
            revision: revision ?? inspection.digest,
            intoSpaceID: spaceID,
            allowLargeImport: allowLargeImport,
            capture: capture
        )
    }

    /// The same local inspector validates sidecars for direct and captured imports.
    func receiveLocalCapture(
        at sourceURL: URL,
        store: CaptureStagingStore,
        targetSpaceID: String?,
        allowLargeImport: Bool = false
    ) async throws -> CaptureReceipt {
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if didAccess { sourceURL.stopAccessingSecurityScopedResource() } }
        let inspection = try await Task.detached(priority: .userInitiated) {
            try LocalSourceInspector.inspect(sourceURL)
        }.value
        return try store.receiveFile(
            sourceURL,
            targetSpaceID: targetSpaceID,
            allowLargeImport: allowLargeImport,
            companions: inspection.referencedResources.map { ($0.sourceURL, $0.relativePath) }
        )
    }

    func existingCaptureImport(_ context: CaptureImportContext) throws -> ManagedImportResult? {
        try database.validateCaptureClaim(context)
        guard let job = try database.captureJob(context.jobID),
              let sourceID = job.sourceID else { return nil }
        guard let source = try database.fetchSource(id: sourceID),
              let snapshot = try job.snapshotID.flatMap({ try database.fetchSnapshot(id: $0, sourceID: sourceID) }),
              let space = try job.spaceID.flatMap({ try database.fetchSpace(id: $0) }),
              let path = snapshot.managedRelativePath else { throw CaptureError.importedSourceRemoved }
        let url = try database.layout.url(forRelativePath: path)
        guard fileManager.fileExists(atPath: url.path) else { throw CaptureError.missingPayload }
        return ManagedImportResult(
            space: space,
            source: source,
            snapshot: snapshot,
            managedURL: url,
            reusedContent: true,
            authorizationWarning: nil
        )
    }

    func stageLocalRefresh(
        sourceID: String,
        allowLargeImport: Bool = false
    ) async throws -> ManagedRefreshCandidate {
        guard let source = try database.fetchSource(id: sourceID),
              source.managedState == .ready,
              let originURL = source.originURL,
              source.originKind == .localFile || source.originKind == .localDirectory else {
            throw LibraryStorageError.missingSource(sourceID)
        }
        let authorizedURL: URL
        var bookmarkIsStale = false
        if let bookmark = try database.sourceAccessBookmark(sourceID: sourceID) {
            do {
                authorizedURL = try URL(
                    resolvingBookmarkData: bookmark,
                    options: Self.bookmarkResolutionOptions,
                    relativeTo: nil,
                    bookmarkDataIsStale: &bookmarkIsStale
                )
            } catch {
                throw LibraryStorageError.sourceAccessRequiresAuthorization(
                    source.displayName
                )
            }
        } else {
            authorizedURL = originURL
        }
        let didAccess = authorizedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { authorizedURL.stopAccessingSecurityScopedResource() }
        }
        if bookmarkIsStale {
            do {
                let renewed = try authorizedURL.bookmarkData(
                    options: Self.bookmarkCreationOptions,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                try database.saveSourceAccessBookmark(renewed, sourceID: sourceID)
            } catch {
                Self.logger.warning(
                    "Failed to persist renewed bookmark for source \(sourceID, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
            }
        }
        guard fileManager.isReadableFile(atPath: authorizedURL.path) else {
            throw LibraryStorageError.sourceAccessRequiresAuthorization(
                source.displayName
            )
        }
        let inspection = try await Task.detached(priority: .userInitiated) {
            try LocalSourceInspector.inspect(authorizedURL)
        }.value
        guard inspection.isDirectory == (source.originKind == .localDirectory) else {
            throw LibraryStorageError.unsupportedSource("来源的文件/目录类型已改变")
        }
        return try await stageInspectedRefresh(
            source: source,
            sourceURL: authorizedURL,
            inspection: inspection,
            revisionKind: inspection.isDirectory ? .directoryTreeDigest : .contentDigest,
            revision: inspection.primaryRevision,
            allowLargeImport: allowLargeImport
        )
    }

    func authorizeLocalSource(sourceID: String, selectedURL: URL) throws {
        guard let source = try database.fetchSource(id: sourceID),
              let originURL = source.originURL,
              source.originKind == .localFile || source.originKind == .localDirectory,
              selectedURL.standardizedFileURL == originURL.standardizedFileURL else {
            throw LibraryStorageError.unsupportedSource("请选择原来的本地来源")
        }
        let didAccess = selectedURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { selectedURL.stopAccessingSecurityScopedResource() }
        }
        let bookmark = try selectedURL.bookmarkData(
            options: Self.bookmarkCreationOptions,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        try database.saveSourceAccessBookmark(bookmark, sourceID: sourceID)
    }

    func stageFetchedRefresh(
        sourceID: String,
        at stagedSourceURL: URL,
        revisionKind: SourceRevisionKind,
        revision: String? = nil,
        allowLargeImport: Bool = false
    ) async throws -> ManagedRefreshCandidate {
        guard let source = try database.fetchSource(id: sourceID),
              source.managedState == .ready,
              source.originKind == .remoteURL || source.originKind == .githubRepository else {
            throw LibraryStorageError.missingSource(sourceID)
        }
        let inspection = try await Task.detached(priority: .userInitiated) {
            try LocalSourceInspector.inspect(stagedSourceURL)
        }.value
        return try await stageInspectedRefresh(
            source: source,
            sourceURL: stagedSourceURL,
            inspection: inspection,
            revisionKind: revisionKind,
            revision: revision ?? inspection.digest,
            allowLargeImport: allowLargeImport
        )
    }

    func discardRefreshCandidate(_ candidate: ManagedRefreshCandidate) async throws {
        try await withStorageLock {
            guard candidate.changed,
                  let containerURL = candidate.createdContainerURL,
                  try database.existingManagedPath(forDigest: candidate.snapshot.digest) == nil else {
                return
            }
            try await blobStore.removeContainerIfPresent(at: containerURL)
        }
    }

    private func stageInspectedRefresh(
        source: Source,
        sourceURL: URL,
        inspection: LocalSourceInspection,
        revisionKind: SourceRevisionKind,
        revision: String,
        allowLargeImport: Bool
    ) async throws -> ManagedRefreshCandidate {
        try await withStorageLock {
            guard !revision.isEmpty, revisionKind != .unresolved,
                  let previousSnapshotID = source.latestSnapshotID,
                  let previous = try database.fetchSnapshot(id: previousSnapshotID, sourceID: source.id) else {
                throw LibraryStorageError.unsupportedSource("来源缺少可刷新的当前 Snapshot")
            }
            if previous.revision == revision,
               previous.revisionKind == revisionKind,
               previous.digest == inspection.digest,
               let relativePath = previous.managedRelativePath {
                return ManagedRefreshCandidate(
                    source: source,
                    previousSnapshotID: previousSnapshotID,
                    snapshot: previous,
                    managedURL: try database.layout.url(forRelativePath: relativePath),
                    reusedContent: true,
                    changed: false,
                    createdContainerURL: nil
                )
            }
            if inspection.byteCount > storagePolicy.largeImportThreshold,
               !allowLargeImport {
                throw LibraryStorageError.largeImportRequiresConfirmation(inspection.byteCount)
            }
            let existingRelativePath = try await blobStore.reusableManagedPath(
                try database.existingManagedPath(forDigest: inspection.digest),
                for: inspection
            )
            let additionalBytes = existingRelativePath == nil ? inspection.byteCount : 0
            let capacity = try storagePolicy.availableCapacity(at: database.layout.rootURL)
            let projectedCapacity = capacity - additionalBytes
            guard projectedCapacity >= storagePolicy.minimumFreeCapacity else {
                throw LibraryStorageError.insufficientFreeSpace(
                    required: storagePolicy.minimumFreeCapacity,
                    available: max(0, projectedCapacity)
                )
            }
            let stored = try await blobStore.stageAndCommitContent(
                sourceURL: sourceURL,
                inspection: inspection,
                existingRelativePath: existingRelativePath
            )
            let now = Date.now
            let snapshotID = UUID().uuidString.lowercased()
            let snapshot = SourceSnapshot(
                id: snapshotID,
                sourceID: source.id,
                revision: revision,
                revisionKind: revisionKind,
                digest: inspection.digest,
                observedAt: now,
                origin: source.originURL,
                managedRelativePath: try database.layout.relativePath(for: stored.url),
                byteCount: inspection.byteCount
            )
            var refreshedSource = source
            refreshedSource.latestSnapshotID = snapshotID
            refreshedSource.updatedAt = now
            return ManagedRefreshCandidate(
                source: refreshedSource,
                previousSnapshotID: previousSnapshotID,
                snapshot: snapshot,
                managedURL: stored.url,
                reusedContent: stored.reusedContent,
                changed: true,
                createdContainerURL: stored.createdContainer ? stored.containerURL : nil
            )
        }
    }

    private func importInspectedSource(
        at sourceURL: URL,
        inspection: LocalSourceInspection,
        displayName: String,
        originKind: SourceOriginKind,
        originURL: URL?,
        revisionKind: SourceRevisionKind,
        revision: String,
        intoSpaceID spaceID: String?,
        allowLargeImport: Bool,
        accessBookmark: Data? = nil,
        authorizationWarning: String? = nil,
        capture: CaptureImportContext? = nil
    ) async throws -> ManagedImportResult {
        try await withStorageLock {
            try Task.checkCancellation()
            if let capture, let existing = try existingCaptureImport(capture) { return existing }
            guard !revision.isEmpty, revisionKind != .unresolved else {
                throw LibraryStorageError.unsupportedSource("来源缺少不可变 revision")
            }

            if inspection.byteCount > storagePolicy.largeImportThreshold,
               !allowLargeImport {
                throw LibraryStorageError.largeImportRequiresConfirmation(inspection.byteCount)
            }

            let space: ReadingSpace
            let createsSpace: Bool
            if let spaceID {
                guard let existing = try database.fetchSpace(id: spaceID) else {
                    throw LibraryStorageError.missingSpace(spaceID)
                }
                space = existing
                createsSpace = false
            } else {
                let title = (displayName as NSString).deletingPathExtension
                space = ReadingSpace(
                    title: title.isEmpty ? displayName : title,
                    organizationState: capture == nil ? .reading : .inbox
                )
                createsSpace = true
            }

            let recordedRelativePath = try database.existingManagedPath(
                forDigest: inspection.digest
            )
            let existingRelativePath = try await blobStore.reusableManagedPath(
                recordedRelativePath,
                for: inspection
            )
            let additionalBytes = existingRelativePath == nil ? inspection.byteCount : 0
            let capacity = try storagePolicy.availableCapacity(at: database.layout.rootURL)
            let projectedCapacity = capacity - additionalBytes
            guard projectedCapacity >= storagePolicy.minimumFreeCapacity else {
                throw LibraryStorageError.insufficientFreeSpace(
                    required: storagePolicy.minimumFreeCapacity,
                    available: max(0, projectedCapacity)
                )
            }

            let stored = try await blobStore.stageAndCommitContent(
                sourceURL: sourceURL,
                inspection: inspection,
                existingRelativePath: existingRelativePath
            )

            let removeUnreferencedStagedContainer: () async -> Void = {
                if (try? self.database.existingManagedPath(forDigest: inspection.digest)) == nil {
                    await self.blobStore.removeStagedContainerIfCreated(stored)
                }
            }

            let remainingCapacity: Int64
            do {
                remainingCapacity = try storagePolicy.availableCapacity(at: database.layout.rootURL)
            } catch {
                await removeUnreferencedStagedContainer()
                throw error
            }
            guard remainingCapacity >= storagePolicy.minimumFreeCapacity else {
                await removeUnreferencedStagedContainer()
                throw LibraryStorageError.insufficientFreeSpace(
                    required: storagePolicy.minimumFreeCapacity,
                    available: remainingCapacity
                )
            }

            let now = Date.now
            let sourceID = UUID().uuidString.lowercased()
            let snapshotID = UUID().uuidString.lowercased()
            let source = Source(
                id: sourceID,
                displayName: displayName,
                originKind: originKind,
                originURL: originURL,
                managedState: .ready,
                latestSnapshotID: snapshotID,
                createdAt: now,
                updatedAt: now
            )
            let snapshot: SourceSnapshot
            do {
                snapshot = SourceSnapshot(
                    id: snapshotID,
                    sourceID: sourceID,
                    revision: revision,
                    revisionKind: revisionKind,
                    digest: inspection.digest,
                    observedAt: now,
                    origin: originURL,
                    managedRelativePath: try database.layout.relativePath(for: stored.url),
                    byteCount: inspection.byteCount
                )
                try database.commitImport(
                    source: source,
                    snapshot: snapshot,
                    space: space,
                    createsSpace: createsSpace,
                    accessBookmark: accessBookmark,
                    capture: capture
                )
            } catch {
                await removeUnreferencedStagedContainer()
                throw error
            }

            return ManagedImportResult(
                space: space,
                source: source,
                snapshot: snapshot,
                managedURL: stored.url,
                reusedContent: stored.reusedContent,
                authorizationWarning: authorizationWarning
            )
        }
    }

    func removeSource(id sourceID: String) async throws -> [String: Int] {
        try await withStorageLock {
            let plan = try database.removalPlan(sourceID: sourceID)
            var movedItems: [(original: URL, trashed: URL)] = []
            var recoveryRecords: [RemovalRecoveryRecord] = []

            do {
                for relativePath in plan.exclusiveManagedRelativePaths {
                    let managedURL = try database.layout.url(forRelativePath: relativePath)
                    let containerURL = managedURL.deletingLastPathComponent()
                    guard fileManager.fileExists(atPath: containerURL.path) else {
                        continue
                    }
                    if usesPersistentRemovalRecovery {
                        recoveryRecords.append(
                            try RemovalRecoveryJournal.stage(
                                sourceID: sourceID,
                                originalURL: containerURL,
                                layout: database.layout,
                                fileManager: fileManager
                            )
                        )
                    } else {
                        let trashedURL = try trashHandler(containerURL)
                        movedItems.append((containerURL, trashedURL))
                    }
                }
                let generations = try database.commitRemoval(sourceID: sourceID)
                await blobStore.removeDerivedData(forSnapshotIDs: plan.snapshotIDs)
                for record in recoveryRecords {
                    do {
                        try RemovalRecoveryJournal.finalize(
                            record,
                            layout: database.layout,
                            fileManager: fileManager
                        )
                    } catch {
                        Self.logger.error(
                            "Committed removal left recovery cleanup pending: \(record.id, privacy: .public)"
                        )
                    }
                }
                return generations
            } catch {
                var recoveryFailures: [String] = []
                for record in recoveryRecords.reversed() {
                    do {
                        try removalRecoveryRestoreHandler(
                            record,
                            database.layout,
                            fileManager
                        )
                    } catch {
                        recoveryFailures.append(record.id)
                    }
                }
                for (index, item) in movedItems.reversed().enumerated() {
                    do {
                        try fileManager.createDirectory(
                            at: item.original.deletingLastPathComponent(),
                            withIntermediateDirectories: true,
                            attributes: nil
                        )
                        try fileManager.moveItem(at: item.trashed, to: item.original)
                    } catch {
                        recoveryFailures.append("trash-\(index + 1)")
                    }
                }
                if !recoveryFailures.isEmpty {
                    throw LibraryStorageError.removalRecoveryPending(
                        recoveryFailures.joined(separator: ",")
                    )
                }
                throw error
            }
        }
    }

    private static func runStorageMaintenance(
        database: LibraryDatabase,
        fileManager: FileManager,
        now: Date,
        minimumContainerAge: TimeInterval,
        tombstoneRetention: TimeInterval
    ) throws -> StorageMaintenanceReport {
        let tombstoneCutoff = now.addingTimeInterval(-max(0, tombstoneRetention))
        let prunedTombstones = try database.pruneAgedSyncTombstones(olderThan: tombstoneCutoff)
        let protectedDigests = try database.protectedManagedContentDigests()
        let prunedContainers = try ContentBlobStore.pruneOrphanContainers(
            layout: database.layout,
            protectedDigests: protectedDigests,
            now: now,
            minimumContainerAge: minimumContainerAge,
            fileManager: fileManager
        )
        return StorageMaintenanceReport(
            prunedTombstoneCount: prunedTombstones,
            prunedContainerCount: prunedContainers
        )
    }

    private nonisolated static func moveToTrash(_ url: URL) throws -> URL {
#if os(macOS)
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
        guard let resultingURL else {
            throw LibraryStorageError.trashDestinationUnavailable(url.path)
        }
        return resultingURL as URL
#else
        throw LibraryStorageError.trashDestinationUnavailable(url.lastPathComponent)
#endif
    }

    private nonisolated static var platformUsesPersistentRemovalRecovery: Bool {
#if os(iOS)
        true
#else
        false
#endif
    }

    private nonisolated static var bookmarkCreationOptions: URL.BookmarkCreationOptions {
#if os(macOS)
        [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
#else
        [.minimalBookmark]
#endif
    }

    private nonisolated static var bookmarkResolutionOptions: URL.BookmarkResolutionOptions {
#if os(macOS)
        [.withSecurityScope, .withoutUI]
#else
        [.withoutUI]
#endif
    }
}
