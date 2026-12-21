import CryptoKit
import Darwin
import Foundation
import OSLog
import SwiftSoup

struct RemovalRecoveryRecord: Codable, Equatable, Sendable {
    let id: String
    let sourceID: String
    let originalRelativePath: String
    let stagedRelativePath: String
}

enum RemovalRecoveryJournal {
    private static let manifestName = "record.json"

    static func stage(
        sourceID: String,
        originalURL: URL,
        layout: ApplicationSupportLayout,
        fileManager: FileManager
    ) throws -> RemovalRecoveryRecord {
        let id = UUID().uuidString.lowercased()
        let recordDirectory = try recordDirectory(id: id, layout: layout)
        let stagedURL = recordDirectory.appendingPathComponent(
            "managed-container",
            isDirectory: true
        )
        let record = RemovalRecoveryRecord(
            id: id,
            sourceID: sourceID,
            originalRelativePath: try layout.relativePath(for: originalURL),
            stagedRelativePath: try layout.relativePath(for: stagedURL)
        )
        try fileManager.createDirectory(
            at: recordDirectory,
            withIntermediateDirectories: true
        )
        do {
            let manifest = try JSONEncoder().encode(record)
            try manifest.write(
                to: recordDirectory.appendingPathComponent(manifestName),
                options: .atomic
            )
            try fileManager.moveItem(at: originalURL, to: stagedURL)
            return record
        } catch {
            try? fileManager.removeItem(at: recordDirectory)
            throw error
        }
    }

    static func restore(
        _ record: RemovalRecoveryRecord,
        layout: ApplicationSupportLayout,
        fileManager: FileManager
    ) throws {
        let recordDirectory = try recordDirectory(id: record.id, layout: layout)
        let originalURL = try layout.url(forRelativePath: record.originalRelativePath)
        let stagedURL = try layout.url(forRelativePath: record.stagedRelativePath)
        let originalExists = fileManager.fileExists(atPath: originalURL.path)
        let stagedExists = fileManager.fileExists(atPath: stagedURL.path)

        if stagedExists {
            guard !originalExists else {
                throw LibraryStorageError.removalRecoveryPending(record.id)
            }
            try fileManager.createDirectory(
                at: originalURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fileManager.moveItem(at: stagedURL, to: originalURL)
        } else if !originalExists {
            throw LibraryStorageError.removalRecoveryPending(record.id)
        }
        try fileManager.removeItem(at: recordDirectory)
    }

    static func finalize(
        _ record: RemovalRecoveryRecord,
        layout: ApplicationSupportLayout,
        fileManager: FileManager
    ) throws {
        let recordDirectory = try recordDirectory(id: record.id, layout: layout)
        if fileManager.fileExists(atPath: recordDirectory.path) {
            try fileManager.removeItem(at: recordDirectory)
        }
    }

    static func recoverPending(
        layout: ApplicationSupportLayout,
        activeSourceIDs: Set<String>,
        fileManager: FileManager
    ) throws {
        let entries = try fileManager.contentsOfDirectory(
            at: layout.removalRecoveryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }
        for entry in entries {
            let values = try entry.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw LibraryStorageError.removalRecoveryPending(entry.lastPathComponent)
            }
            let manifestURL = entry.appendingPathComponent(manifestName)
            let record: RemovalRecoveryRecord
            do {
                record = try JSONDecoder().decode(
                    RemovalRecoveryRecord.self,
                    from: Data(contentsOf: manifestURL)
                )
                guard record.id == entry.lastPathComponent else {
                    throw LibraryStorageError.removalRecoveryPending(entry.lastPathComponent)
                }
            } catch {
                throw LibraryStorageError.removalRecoveryPending(entry.lastPathComponent)
            }
            if activeSourceIDs.contains(record.sourceID) {
                try restore(record, layout: layout, fileManager: fileManager)
            } else {
                try finalize(record, layout: layout, fileManager: fileManager)
            }
        }
    }

    private static func recordDirectory(
        id: String,
        layout: ApplicationSupportLayout
    ) throws -> URL {
        guard UUID(uuidString: id) != nil else {
            throw LibraryStorageError.removalRecoveryPending(id)
        }
        return layout.removalRecoveryURL.appendingPathComponent(id, isDirectory: true)
    }
}

struct StorageMaintenanceReport: Sendable, Equatable {
    let prunedTombstoneCount: Int
    let prunedContainerCount: Int
}

struct StoredContent: Sendable {
    let url: URL
    let containerURL: URL
    let createdContainer: Bool
    let reusedContent: Bool
}

struct LocalSourceInspection: Sendable {
    let displayName: String
    let isDirectory: Bool
    let digest: String
    let primaryRevision: String
    let byteCount: Int64
    let referencedResources: [LocalSourceResource]
}

struct LocalSourceResource: Sendable {
    let sourceURL: URL
    let relativePath: String
    let digest: String
    let byteCount: Int64
}

actor ContentBlobStore {
    private static let logger = Logger(
        subsystem: "io.github.zzqDeco.OneReader",
        category: "ContentBlobStore"
    )

    nonisolated let layout: ApplicationSupportLayout
    private let fileManager: FileManager

    init(
        layout: ApplicationSupportLayout,
        fileManager: FileManager = FileManager()
    ) {
        self.layout = layout
        self.fileManager = fileManager
    }

    func stageAndCommitContent(
        sourceURL: URL,
        inspection: LocalSourceInspection,
        existingRelativePath: String?
    ) throws -> StoredContent {
        if let existingRelativePath {
            let existingURL = try layout.url(forRelativePath: existingRelativePath)
            guard fileManager.fileExists(atPath: existingURL.path) else {
                throw LibraryStorageError.sourceUnavailable(existingURL.path)
            }
            try verifyManagedContent(existingURL, matches: inspection)
            return StoredContent(
                url: existingURL,
                containerURL: existingURL.deletingLastPathComponent(),
                createdContainer: false,
                reusedContent: true
            )
        }

        let digestPrefix = String(inspection.digest.prefix(2))
        let parentURL = layout.sourcesURL
            .appendingPathComponent(digestPrefix, isDirectory: true)
        let containerURL = parentURL
            .appendingPathComponent(inspection.digest, isDirectory: true)
        let managedURL = containerURL.appendingPathComponent(
            "payload",
            isDirectory: inspection.isDirectory
        )

        if fileManager.fileExists(atPath: managedURL.path) {
            do {
                try verifyManagedContent(managedURL, matches: inspection)
                return StoredContent(
                    url: managedURL,
                    containerURL: containerURL,
                    createdContainer: false,
                    reusedContent: true
                )
            } catch {
                // A fresh, verified staging copy below repairs a missing or
                // corrupted managed payload without changing Source identity.
            }
        }

        let stagingContainer = layout.stagingURL
            .appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        let stagedPayload = stagingContainer.appendingPathComponent(
            "payload",
            isDirectory: inspection.isDirectory
        )
        try fileManager.createDirectory(
            at: stagingContainer,
            withIntermediateDirectories: true,
            attributes: nil
        )

        do {
            if inspection.isDirectory {
                try fileManager.copyItem(at: sourceURL, to: stagedPayload)
                guard try LocalSourceInspector.verifyManagedPayload(
                    stagedPayload,
                    matches: inspection,
                    fileManager: fileManager
                ) else {
                    throw LibraryStorageError.sourceUnavailable(
                        "来源在托管复制期间发生变化：\(sourceURL.lastPathComponent)"
                    )
                }
            } else {
                let primary = try LocalSourceInspector.copyAndDigestFile(
                    from: sourceURL,
                    to: stagedPayload
                )
                guard primary.digest == inspection.primaryRevision else {
                    throw LibraryStorageError.sourceUnavailable(
                        "来源在托管复制期间发生变化：\(sourceURL.lastPathComponent)"
                    )
                }
                var totalStagedBytes = primary.byteCount
                for resource in inspection.referencedResources {
                    let destination = stagingContainer.appendingPathComponent(
                        resource.relativePath
                    )
                    guard destination.standardizedFileURL.pathComponents.starts(
                        with: stagingContainer.standardizedFileURL.pathComponents
                    ),
                          destination.standardizedFileURL != stagedPayload.standardizedFileURL else {
                        throw LibraryStorageError.referencedResourceOutsideSource(
                            resource.relativePath
                        )
                    }
                    try fileManager.createDirectory(
                        at: destination.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    let copiedResource = try LocalSourceInspector.copyAndDigestFile(
                        from: resource.sourceURL,
                        to: destination
                    )
                    guard copiedResource.digest == resource.digest else {
                        throw LibraryStorageError.sourceUnavailable(
                            "来源在托管复制期间发生变化：\(sourceURL.lastPathComponent)"
                        )
                    }
                    totalStagedBytes += copiedResource.byteCount
                }
                guard totalStagedBytes == inspection.byteCount else {
                    throw LibraryStorageError.sourceUnavailable(
                        "来源在托管复制期间发生变化：\(sourceURL.lastPathComponent)"
                    )
                }
            }

            try fileManager.createDirectory(
                at: parentURL,
                withIntermediateDirectories: true,
                attributes: nil
            )
            if fileManager.fileExists(atPath: containerURL.path) {
                do {
                    try verifyManagedContent(managedURL, matches: inspection)
                    try fileManager.removeItem(at: stagingContainer)
                    return StoredContent(
                        url: managedURL,
                        containerURL: containerURL,
                        createdContainer: false,
                        reusedContent: true
                    )
                } catch {
                    let replacedContainer = try fileManager.replaceItemAt(
                        containerURL,
                        withItemAt: stagingContainer,
                        backupItemName: nil,
                        options: []
                    ) ?? containerURL
                    let replacedManagedURL = replacedContainer.appendingPathComponent(
                        "payload",
                        isDirectory: inspection.isDirectory
                    )
                    if inspection.isDirectory {
                        try verifyManagedContent(replacedManagedURL, matches: inspection)
                    }
                    return StoredContent(
                        url: replacedManagedURL,
                        containerURL: replacedContainer,
                        createdContainer: false,
                        reusedContent: false
                    )
                }
            }
            try fileManager.moveItem(at: stagingContainer, to: containerURL)
            return StoredContent(
                url: managedURL,
                containerURL: containerURL,
                createdContainer: true,
                reusedContent: false
            )
        } catch {
            try? fileManager.removeItem(at: stagingContainer)
            throw error
        }
    }

    func reusableManagedPath(
        _ relativePath: String?,
        for inspection: LocalSourceInspection
    ) throws -> String? {
        guard let relativePath else { return nil }
        let managedURL = try layout.url(forRelativePath: relativePath)
        guard fileManager.fileExists(atPath: managedURL.path) else {
            return nil
        }
        do {
            try verifyManagedContent(managedURL, matches: inspection)
            return relativePath
        } catch let error as LibraryStorageError {
            if case .pathEscapesLibrary = error {
                throw error
            }
            return nil
        } catch {
            return nil
        }
    }

    func verifyManagedContent(
        _ managedURL: URL,
        matches inspection: LocalSourceInspection
    ) throws {
        guard try LocalSourceInspector.verifyManagedPayload(
            managedURL,
            matches: inspection,
            fileManager: fileManager
        ) else {
            throw LibraryStorageError.sourceUnavailable(
                "托管内容校验失败：\(managedURL.lastPathComponent)"
            )
        }
    }

    func removeStagedContainerIfCreated(_ stored: StoredContent) {
        guard stored.createdContainer else { return }
        try? removeContainerIfPresent(at: stored.containerURL)
    }

    func removeContainerIfPresent(at containerURL: URL) throws {
        if fileManager.fileExists(atPath: containerURL.path) {
            try fileManager.removeItem(at: containerURL)
        }
        let prefixDirectory = containerURL.deletingLastPathComponent()
        if prefixDirectory.standardizedFileURL != layout.sourcesURL.standardizedFileURL,
           (try? fileManager.contentsOfDirectory(atPath: prefixDirectory.path))?.isEmpty == true {
            try? fileManager.removeItem(at: prefixDirectory)
        }
    }

    func removeDerivedData(forSnapshotIDs snapshotIDs: [String]) {
        Self.removeDerivedData(
            forSnapshotIDs: snapshotIDs,
            layout: layout,
            fileManager: fileManager
        )
    }

    func pruneOrphanContainers(
        protectedDigests: Set<String>,
        now: Date = .now,
        minimumContainerAge: TimeInterval = 3600
    ) throws -> Int {
        try Self.pruneOrphanContainers(
            layout: layout,
            protectedDigests: protectedDigests,
            now: now,
            minimumContainerAge: minimumContainerAge,
            fileManager: fileManager
        )
    }

    nonisolated static func recoverAndCleanStartup(
        layout: ApplicationSupportLayout,
        activeSourceIDs: Set<String>,
        activeSnapshotIDs: Set<String>,
        fileManager: FileManager = .default
    ) throws {
        try RemovalRecoveryJournal.recoverPending(
            layout: layout,
            activeSourceIDs: activeSourceIDs,
            fileManager: fileManager
        )
        try removeAbandonedStaging(
            at: layout.stagingURL,
            fileManager: fileManager
        )
        let epubDerivedURL = layout.derivedURL.appendingPathComponent("epub", isDirectory: true)
        try removeAbandonedEPUBStaging(
            at: epubDerivedURL,
            fileManager: fileManager
        )
        try removeOrphanedEPUBDerived(
            at: epubDerivedURL,
            activeSnapshotIDs: activeSnapshotIDs,
            fileManager: fileManager
        )
    }

    nonisolated static func removeDerivedData(
        forSnapshotIDs snapshotIDs: [String],
        layout: ApplicationSupportLayout,
        fileManager: FileManager = .default
    ) {
        let namespaces = ["epub"]
        for snapshotID in snapshotIDs where isSafePathComponent(snapshotID) {
            for namespace in namespaces {
                let url = layout.derivedURL
                    .appendingPathComponent(namespace, isDirectory: true)
                    .appendingPathComponent(snapshotID, isDirectory: true)
                try? fileManager.removeItem(at: url)
            }
        }
    }

    nonisolated static func pruneOrphanContainers(
        layout: ApplicationSupportLayout,
        protectedDigests: Set<String>,
        now: Date,
        minimumContainerAge: TimeInterval,
        fileManager: FileManager = .default
    ) throws -> Int {
        // Never touch content containers if removal recovery still has pending records.
        if fileManager.fileExists(atPath: layout.removalRecoveryURL.path) {
            let pendingRecovery = try fileManager.contentsOfDirectory(
                at: layout.removalRecoveryURL,
                includingPropertiesForKeys: nil,
                options: []
            )
            if !pendingRecovery.isEmpty {
                return 0
            }
        }

        let sourcesURL = layout.sourcesURL
        guard fileManager.fileExists(atPath: sourcesURL.path) else { return 0 }

        var prunedContainers = 0
        let prefixEntries = try fileManager.contentsOfDirectory(
            at: sourcesURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        )
        for prefixEntry in prefixEntries {
            let prefixName = prefixEntry.lastPathComponent
            guard isLowercaseHex(prefixName, expectedLength: 2),
                  let prefixValues = try? prefixEntry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  prefixValues.isDirectory == true,
                  prefixValues.isSymbolicLink != true else {
                continue
            }
            let digestEntries = try fileManager.contentsOfDirectory(
                at: prefixEntry,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .contentModificationDateKey,
                    .creationDateKey,
                ],
                options: []
            )
            for digestEntry in digestEntries {
                let digestName = digestEntry.lastPathComponent
                guard isLowercaseHex(digestName, expectedLength: 64),
                      digestName.hasPrefix(prefixName),
                      !protectedDigests.contains(digestName),
                      let values = try? digestEntry.resourceValues(forKeys: [
                          .isDirectoryKey,
                          .isSymbolicLinkKey,
                          .contentModificationDateKey,
                          .creationDateKey,
                      ]),
                      values.isDirectory == true,
                      values.isSymbolicLink != true else {
                    continue
                }
                let referenceDate = values.contentModificationDate ?? values.creationDate ?? now
                guard now.timeIntervalSince(referenceDate) >= max(0, minimumContainerAge) else {
                    continue
                }
                do {
                    try fileManager.removeItem(at: digestEntry)
                    prunedContainers += 1
                } catch {
                    logger.warning(
                        "Failed to prune orphan container \(digestName, privacy: .public): \(error.localizedDescription, privacy: .public)"
                    )
                }
            }
            if let remaining = try? fileManager.contentsOfDirectory(atPath: prefixEntry.path),
               remaining.isEmpty {
                try? fileManager.removeItem(at: prefixEntry)
            }
        }
        return prunedContainers
    }

    private nonisolated static func removeAbandonedStaging(
        at stagingURL: URL,
        fileManager: FileManager
    ) throws {
        let entries = try fileManager.contentsOfDirectory(
            at: stagingURL,
            includingPropertiesForKeys: nil,
            options: []
        )
        for entry in entries {
            try fileManager.removeItem(at: entry)
        }
    }

    private nonisolated static func removeAbandonedEPUBStaging(
        at epubDerivedURL: URL,
        fileManager: FileManager
    ) throws {
        guard fileManager.fileExists(atPath: epubDerivedURL.path) else { return }
        let entries = try fileManager.contentsOfDirectory(
            at: epubDerivedURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        )
        for entry in entries where entry.lastPathComponent.hasPrefix(".staging-") {
            let values = try entry.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                continue
            }
            try fileManager.removeItem(at: entry)
        }
    }

    private nonisolated static func removeOrphanedEPUBDerived(
        at epubDerivedURL: URL,
        activeSnapshotIDs: Set<String>,
        fileManager: FileManager
    ) throws {
        guard fileManager.fileExists(atPath: epubDerivedURL.path) else { return }
        let entries = try fileManager.contentsOfDirectory(
            at: epubDerivedURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        )
        for entry in entries where !entry.lastPathComponent.hasPrefix(".staging-") {
            let values = try entry.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
            )
            if activeSnapshotIDs.contains(entry.lastPathComponent),
               values.isDirectory == true,
               values.isSymbolicLink != true {
                continue
            }
            try fileManager.removeItem(at: entry)
        }
    }

    private nonisolated static func isSafePathComponent(_ value: String) -> Bool {
        !value.isEmpty
            && value != "."
            && value != ".."
            && !value.contains("/")
            && !value.contains("\\")
            && !value.unicodeScalars.contains(where: { $0.value == 0 })
    }

    private nonisolated static func isLowercaseHex(_ value: String, expectedLength: Int) -> Bool {
        guard value.count == expectedLength else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar)
        }
    }
}

enum LocalSourceInspector {
    static func inspect(_ url: URL, fileManager: FileManager = .default) throws -> LocalSourceInspection {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
        ]
        let values = try url.resourceValues(forKeys: keys)
        if values.isSymbolicLink == true {
            throw LibraryStorageError.symbolicLinkNotAllowed(url.path)
        }
        guard values.isRegularFile == true || values.isDirectory == true else {
            throw LibraryStorageError.unsupportedSource(url.path)
        }

        let result: (digest: String, primaryRevision: String, byteCount: Int64,
            resources: [LocalSourceResource])
        if values.isDirectory == true {
            let directory = try inspectDirectory(url, fileManager: fileManager)
            result = (directory.digest, directory.digest, directory.byteCount, [])
        } else {
            let primary = try digestFile(url)
            let resources = try referencedResources(
                for: url,
                primaryByteCount: primary.byteCount,
                fileManager: fileManager
            )
            let digest = resources.isEmpty
                ? primary.digest
                : bundleDigest(primaryDigest: primary.digest, resources: resources)
            result = (
                digest,
                primary.digest,
                primary.byteCount + resources.reduce(0) { $0 + $1.byteCount },
                resources
            )
        }
        return LocalSourceInspection(
            displayName: url.lastPathComponent,
            isDirectory: values.isDirectory == true,
            digest: result.digest,
            primaryRevision: result.primaryRevision,
            byteCount: result.byteCount,
            referencedResources: result.resources
        )
    }

    static func verifyManagedPayload(
        _ managedURL: URL,
        matches inspection: LocalSourceInspection,
        fileManager: FileManager
    ) throws -> Bool {
        if inspection.isDirectory {
            let candidate = try inspectDirectory(managedURL, fileManager: fileManager)
            return candidate.digest == inspection.digest
                && candidate.byteCount == inspection.byteCount
        }
        let primary = try digestFile(managedURL)
        guard primary.digest == inspection.primaryRevision else { return false }
        let container = managedURL.deletingLastPathComponent()
        var verifiedResources: [LocalSourceResource] = []
        for resource in inspection.referencedResources {
            let url = container.appendingPathComponent(resource.relativePath).standardizedFileURL
            guard url.pathComponents.starts(with: container.standardizedFileURL.pathComponents),
                  fileManager.fileExists(atPath: url.path) else {
                return false
            }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return false }
            let candidate = try digestFile(url)
            guard candidate.digest == resource.digest,
                  candidate.byteCount == resource.byteCount else { return false }
            verifiedResources.append(
                LocalSourceResource(
                    sourceURL: url,
                    relativePath: resource.relativePath,
                    digest: candidate.digest,
                    byteCount: candidate.byteCount
                )
            )
        }
        let digest = verifiedResources.isEmpty
            ? primary.digest
            : bundleDigest(primaryDigest: primary.digest, resources: verifiedResources)
        return digest == inspection.digest
    }

    /// Cryptographically verifies a staged snapshot container extracted from an
    /// untrusted sync blob against its declared content or directory-tree digest.
    static func verifySyncedContainer(
        containerURL: URL,
        expectedDigest: String,
        fileManager: FileManager = .default
    ) throws -> String {
        let payloadURL = containerURL.appendingPathComponent("payload")
        let payloadValues = try payloadURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        if payloadValues.isSymbolicLink == true {
            throw LibraryStorageError.symbolicLinkNotAllowed("payload")
        }
        if payloadValues.isDirectory == true {
            let result = try inspectDirectory(payloadURL, fileManager: fileManager)
            guard result.digest == expectedDigest else {
                throw SyncError.blobDigestMismatch(expected: expectedDigest, actual: result.digest)
            }
            return result.digest
        }
        guard payloadValues.isRegularFile == true else {
            throw LibraryStorageError.unsupportedSource("payload")
        }
        let primary = try digestFile(payloadURL)
        var enumerationError: Error?
        guard let enumerator = fileManager.enumerator(
            at: containerURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: [],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw LibraryStorageError.sourceUnavailable(containerURL.path)
        }
        var siblingResources: [LocalSourceResource] = []
        for case let entry as URL in enumerator {
            let rel = relativePath(of: entry, root: containerURL)
            if rel == "payload" || rel.isEmpty { continue }
            let values = try entry.resourceValues(forKeys: [
                .isRegularFileKey,
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ])
            if values.isSymbolicLink == true {
                throw LibraryStorageError.symbolicLinkNotAllowed(rel)
            }
            if values.isRegularFile == true {
                let file = try digestFile(entry)
                siblingResources.append(
                    LocalSourceResource(
                        sourceURL: entry,
                        relativePath: rel,
                        digest: file.digest,
                        byteCount: file.byteCount
                    )
                )
            }
        }
        if let enumerationError {
            throw enumerationError
        }
        let actualDigest = siblingResources.isEmpty
            ? primary.digest
            : bundleDigest(primaryDigest: primary.digest, resources: siblingResources)
        guard actualDigest == expectedDigest else {
            throw SyncError.blobDigestMismatch(expected: expectedDigest, actual: actualDigest)
        }
        return actualDigest
    }

    private static func inspectDirectory(
        _ rootURL: URL,
        fileManager: FileManager
    ) throws -> (digest: String, byteCount: Int64) {
        var enumerationError: Error?
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [
                .isRegularFileKey,
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .fileSizeKey,
            ],
            options: [],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw LibraryStorageError.sourceUnavailable(rootURL.path)
        }

        let entries = enumerator.compactMap { $0 as? URL }.sorted {
            relativePath(of: $0, root: rootURL) < relativePath(of: $1, root: rootURL)
        }
        if let enumerationError {
            throw enumerationError
        }
        var hasher = SHA256()
        var totalBytes: Int64 = 0
        for entry in entries {
            let values = try entry.resourceValues(forKeys: [
                .isRegularFileKey,
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ])
            let path = relativePath(of: entry, root: rootURL)
            if values.isSymbolicLink == true {
                throw LibraryStorageError.symbolicLinkNotAllowed(path)
            }
            update(&hasher, string: path)
            if values.isDirectory == true {
                update(&hasher, string: "directory")
            } else if values.isRegularFile == true {
                update(&hasher, string: "file")
                let file = try digestFile(entry)
                update(&hasher, string: file.digest)
                totalBytes += file.byteCount
            } else {
                throw LibraryStorageError.unsupportedSource(path)
            }
        }
        return (hex(hasher.finalize()), totalBytes)
    }

    static func copyAndDigestFile(
        from sourceURL: URL,
        to destinationURL: URL
    ) throws -> (digest: String, byteCount: Int64) {
        let reader = try FileHandle(forReadingFrom: sourceURL)
        defer { try? reader.close() }
        let fd = Darwin.open(destinationURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw LibraryStorageError.sourceUnavailable(
                "无法独占创建托管临时文件：\(destinationURL.lastPathComponent)"
            )
        }
        let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var succeeded = false
        defer {
            try? writer.close()
            if !succeeded {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }
        var hasher = SHA256()
        var byteCount: Int64 = 0
        while true {
            let data = try reader.read(upToCount: 1_048_576) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
            try writer.write(contentsOf: data)
            byteCount += Int64(data.count)
        }
        succeeded = true
        return (hex(hasher.finalize()), byteCount)
    }

    static func digestFile(_ url: URL) throws -> (digest: String, byteCount: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var byteCount: Int64 = 0
        while true {
            let data = try handle.read(upToCount: 1_048_576) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
            byteCount += Int64(data.count)
        }
        return (hex(hasher.finalize()), byteCount)
    }

    private static func referencedResources(
        for sourceURL: URL,
        primaryByteCount: Int64,
        fileManager: FileManager
    ) throws -> [LocalSourceResource] {
        guard primaryByteCount <= 32 * 1_024 * 1_024 else { return [] }
        let ext = sourceURL.pathExtension.lowercased()
        guard ["html", "htm", "xhtml", "md", "markdown", "mdown", "mkd"]
            .contains(ext),
              let text = try? TextAdapterCore.loadText(sourceURL, maximumBytes: 32 * 1_024 * 1_024) else {
            return []
        }
        let references: [String]
        if ["html", "htm", "xhtml"].contains(ext) {
            let document = try SwiftSoup.parse(text, sourceURL.absoluteString)
            var values: [String] = []
            for selectorAndAttribute in [
                ("img[src]", "src"),
                ("source[src]", "src"),
                ("video[poster]", "poster"),
                ("link[rel=stylesheet][href]", "href"),
            ] {
                values.append(contentsOf: try document
                    .select(selectorAndAttribute.0)
                    .array()
                    .map { try $0.attr(selectorAndAttribute.1) })
            }
            references = values
        } else {
            let regex = try NSRegularExpression(
                pattern: #"!\[[^\]]*\]\(\s*<?([^\s)>]+)>?(?:\s+[^)]*)?\)"#
            )
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            references = regex.matches(in: text, range: range).compactMap { match in
                Range(match.range(at: 1), in: text).map { String(text[$0]) }
            }
        }

        let authorizedRoot = sourceURL.deletingLastPathComponent().standardizedFileURL
        var seen = Set<String>()
        var resources: [LocalSourceResource] = []
        for rawReference in references {
            let withoutFragment = rawReference.split(separator: "#", maxSplits: 1)
                .first.map(String.init) ?? rawReference
            let withoutQuery = withoutFragment.split(separator: "?", maxSplits: 1)
                .first.map(String.init) ?? withoutFragment
            let decoded = withoutQuery.removingPercentEncoding ?? withoutQuery
            if decoded.isEmpty || decoded.hasPrefix("data:") || decoded.hasPrefix("#") {
                continue
            }
            if URL(string: decoded)?.scheme != nil { continue }
            guard !decoded.hasPrefix("/"), !decoded.contains("\\") else {
                throw LibraryStorageError.referencedResourceOutsideSource(rawReference)
            }
            let candidate = authorizedRoot.appendingPathComponent(decoded).standardizedFileURL
            guard candidate.pathComponents.starts(with: authorizedRoot.pathComponents) else {
                throw LibraryStorageError.referencedResourceOutsideSource(rawReference)
            }
            let relativePath = candidate.pathComponents
                .dropFirst(authorizedRoot.pathComponents.count)
                .joined(separator: "/")
            guard !relativePath.isEmpty,
                  relativePath != "payload",
                  seen.insert(relativePath).inserted else { continue }
            guard fileManager.fileExists(atPath: candidate.path) else { continue }
            let values = try candidate.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            )
            guard values.isSymbolicLink != true else {
                throw LibraryStorageError.symbolicLinkNotAllowed(relativePath)
            }
            guard values.isRegularFile == true else { continue }
            let digest = try digestFile(candidate)
            resources.append(
                LocalSourceResource(
                    sourceURL: candidate,
                    relativePath: relativePath,
                    digest: digest.digest,
                    byteCount: digest.byteCount
                )
            )
        }
        return resources.sorted { $0.relativePath < $1.relativePath }
    }

    private static func bundleDigest(
        primaryDigest: String,
        resources: [LocalSourceResource]
    ) -> String {
        var hasher = SHA256()
        update(&hasher, string: "primary")
        update(&hasher, string: primaryDigest)
        for resource in resources.sorted(by: { $0.relativePath < $1.relativePath }) {
            update(&hasher, string: resource.relativePath)
            update(&hasher, string: resource.digest)
        }
        return hex(hasher.finalize())
    }

    private static func relativePath(of url: URL, root: URL) -> String {
        let rootComponents = root.standardizedFileURL.pathComponents
        return url.standardizedFileURL.pathComponents
            .dropFirst(rootComponents.count)
            .joined(separator: "/")
    }

    private static func update(_ hasher: inout SHA256, string: String) {
        let data = Data(string.utf8)
        var length = UInt64(data.count).bigEndian
        withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
        hasher.update(data: data)
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
