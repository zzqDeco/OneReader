import CryptoKit
import Foundation
import ZIPFoundation

struct SnapshotBlobArchiver: Sendable {
    let layout: ApplicationSupportLayout
    let storagePolicy: LibraryStoragePolicy
    let maximumArchiveBytes: Int64

    init(
        layout: ApplicationSupportLayout,
        storagePolicy: LibraryStoragePolicy = .production,
        maximumArchiveBytes: Int64 = SyncConfiguration.maximumArchiveBytes
    ) {
        self.layout = layout
        self.storagePolicy = storagePolicy
        self.maximumArchiveBytes = maximumArchiveBytes
    }

    static func isValidHexDigest(_ digest: String) -> Bool {
        digest.count == 64 && digest.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || (scalar.value >= 97 && scalar.value <= 102) // a-f
        }
    }

    static func canonicalManagedRelativePath(forDigest digest: String) throws -> String {
        guard isValidHexDigest(digest) else {
            throw SyncError.unsafeBlobPath(digest)
        }
        return "Sources/\(digest.prefix(2))/\(digest)/payload"
    }

    func containerURL(forDigest digest: String) throws -> URL {
        guard Self.isValidHexDigest(digest) else {
            throw SyncError.unsafeBlobPath(digest)
        }
        return layout.sourcesURL
            .appendingPathComponent(String(digest.prefix(2)), isDirectory: true)
            .appendingPathComponent(digest, isDirectory: true)
    }

    func hasVerifiedLocalBlob(digest: String, fileManager: FileManager = .default) -> Bool {
        guard let container = try? containerURL(forDigest: digest) else { return false }
        let payloadURL = container.appendingPathComponent("payload")
        guard fileManager.fileExists(atPath: payloadURL.path) else { return false }
        guard let actual = try? LocalSourceInspector.verifySyncedContainer(
            containerURL: container,
            expectedDigest: digest,
            fileManager: fileManager
        ) else {
            return false
        }
        return actual == digest
    }

    /// Packs a local managed snapshot container into a temporary staging asset suitable
    /// for `CKAsset` upload. Callers are responsible for removing `assetFileURL` after upload.
    func pack(
        snapshot: SourceSnapshot,
        stagingDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> SyncSnapshotBlobPayload {
        guard Self.isValidHexDigest(snapshot.digest) else {
            throw SyncError.unsafeBlobPath(snapshot.digest)
        }
        guard let relativePath = snapshot.managedRelativePath, !relativePath.isEmpty else {
            throw SyncError.missingManagedContent("快照 \(snapshot.id) 缺少托管路径")
        }
        let managedURL = try layout.url(forRelativePath: relativePath)
        guard fileManager.fileExists(atPath: managedURL.path) else {
            throw SyncError.missingManagedContent(relativePath)
        }
        let container = managedURL.deletingLastPathComponent()
        let stageRoot = stagingDirectory ?? layout.stagingURL.appendingPathComponent(
            "sync-upload",
            isDirectory: true
        )
        try fileManager.createDirectory(at: stageRoot, withIntermediateDirectories: true)

        let payloadValues = try managedURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        if payloadValues.isSymbolicLink == true {
            throw SyncError.unsafeBlobPath(relativePath)
        }

        let topLevelEntries = try fileManager.contentsOfDirectory(
            at: container,
            includingPropertiesForKeys: nil,
            options: []
        )
        let isStandaloneSingleFile = payloadValues.isRegularFile == true
            && topLevelEntries.count == 1
            && topLevelEntries[0].lastPathComponent == "payload"

        if isStandaloneSingleFile {
            let fileDigest = try LocalSourceInspector.digestFile(managedURL)
            guard fileDigest.digest == snapshot.digest else {
                throw SyncError.blobDigestMismatch(
                    expected: snapshot.digest,
                    actual: fileDigest.digest
                )
            }
            guard fileDigest.byteCount <= maximumArchiveBytes else {
                throw SyncError.blobArchiveLimitExceeded("单文件体积超过 \(maximumArchiveBytes) 字节上限")
            }
            let assetURL = stageRoot.appendingPathComponent(
                "blob-\(snapshot.digest.prefix(16))-\(UUID().uuidString.lowercased()).bin"
            )
            try fileManager.copyItem(at: managedURL, to: assetURL)
            return SyncSnapshotBlobPayload(
                digest: snapshot.digest,
                revisionKind: snapshot.revisionKind,
                archiveFormat: .singleFile,
                entryRelativePath: "payload",
                uncompressedByteCount: fileDigest.byteCount,
                archiveSHA256: fileDigest.digest,
                assetFileURL: assetURL
            )
        }

        // Pack entire container (`payload` directory or `payload` + sibling referenced resources)
        // into a deterministic sorted ZIP archive.
        let verifiedDigest = try LocalSourceInspector.verifySyncedContainer(
            containerURL: container,
            expectedDigest: snapshot.digest,
            fileManager: fileManager
        )
        guard verifiedDigest == snapshot.digest else {
            throw SyncError.blobDigestMismatch(
                expected: snapshot.digest,
                actual: verifiedDigest
            )
        }

        var enumerationError: Error?
        guard let enumerator = fileManager.enumerator(
            at: container,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw SyncError.missingManagedContent(container.path)
        }

        let containerComponents = container.standardizedFileURL.pathComponents
        let entries = enumerator.compactMap { $0 as? URL }.sorted { lhs, rhs in
            let l = lhs.standardizedFileURL.pathComponents.dropFirst(containerComponents.count).joined(separator: "/")
            let r = rhs.standardizedFileURL.pathComponents.dropFirst(containerComponents.count).joined(separator: "/")
            return l < r
        }
        if let enumerationError {
            throw enumerationError
        }
        guard entries.count <= SyncConfiguration.maximumArchiveEntries else {
            throw SyncError.blobArchiveLimitExceeded("条目数量超过 \(SyncConfiguration.maximumArchiveEntries) 上限")
        }

        let zipURL = stageRoot.appendingPathComponent(
            "blob-\(snapshot.digest.prefix(16))-\(UUID().uuidString.lowercased()).zip"
        )
        var succeeded = false
        defer {
            if !succeeded {
                try? fileManager.removeItem(at: zipURL)
            }
        }
        let archive = try Archive(url: zipURL, accessMode: .create)
        var totalUncompressedBytes: Int64 = 0

        for entryURL in entries {
            let relPath = entryURL.standardizedFileURL.pathComponents
                .dropFirst(containerComponents.count)
                .joined(separator: "/")
            guard Self.isSafeArchiveEntryPath(relPath) else {
                throw SyncError.unsafeBlobPath(relPath)
            }
            let values = try entryURL.resourceValues(forKeys: [
                .isRegularFileKey,
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .fileSizeKey,
            ])
            if values.isSymbolicLink == true {
                throw SyncError.unsafeBlobPath(relPath)
            }
            if values.isRegularFile == true {
                totalUncompressedBytes += Int64(values.fileSize ?? 0)
                guard totalUncompressedBytes <= maximumArchiveBytes else {
                    throw SyncError.blobArchiveLimitExceeded("解压体积超过 \(maximumArchiveBytes) 字节上限")
                }
            }
            if values.isDirectory == true || values.isRegularFile == true {
                try archive.addEntry(
                    with: relPath,
                    relativeTo: container,
                    compressionMethod: values.isDirectory == true ? .none : .deflate
                )
            }
        }

        let zipDigest = try LocalSourceInspector.digestFile(zipURL)
        succeeded = true
        return SyncSnapshotBlobPayload(
            digest: snapshot.digest,
            revisionKind: snapshot.revisionKind,
            archiveFormat: .zipDirectory,
            entryRelativePath: "payload",
            uncompressedByteCount: totalUncompressedBytes,
            archiveSHA256: zipDigest.digest,
            assetFileURL: zipURL
        )
    }

    /// Verifies and installs an untrusted downloaded sync blob asset into the local
    /// content-addressed `Sources/<prefix>/<digest>/` container.
    @discardableResult
    func install(
        blob: SyncSnapshotBlobPayload,
        from assetFileURL: URL,
        fileManager: FileManager = .default
    ) throws -> String {
        guard Self.isValidHexDigest(blob.digest) else {
            throw SyncError.unsafeBlobPath(blob.digest)
        }
        guard Self.isValidHexDigest(blob.archiveSHA256) else {
            throw SyncError.invalidRecord("快照资产摘要格式无效")
        }
        guard blob.uncompressedByteCount >= 0,
              blob.uncompressedByteCount <= maximumArchiveBytes else {
            throw SyncError.blobArchiveLimitExceeded("声明体积超出安全限制")
        }
        guard fileManager.fileExists(atPath: assetFileURL.path) else {
            throw SyncError.missingManagedContent(assetFileURL.lastPathComponent)
        }

        // Fast-path SHA-256 deduplication if an already verified copy exists locally.
        if hasVerifiedLocalBlob(digest: blob.digest, fileManager: fileManager) {
            return try Self.canonicalManagedRelativePath(forDigest: blob.digest)
        }

        let actualArchive = try LocalSourceInspector.digestFile(assetFileURL)
        guard actualArchive.digest == blob.archiveSHA256 else {
            throw SyncError.blobDigestMismatch(
                expected: blob.archiveSHA256,
                actual: actualArchive.digest
            )
        }
        guard actualArchive.byteCount <= maximumArchiveBytes else {
            throw SyncError.blobArchiveLimitExceeded("快照资产实际体积超出安全限制")
        }

        let requiredBytes = max(blob.uncompressedByteCount, actualArchive.byteCount)
        let availableBytes = try storagePolicy.availableCapacity(at: layout.rootURL)
        if availableBytes - requiredBytes < storagePolicy.minimumFreeCapacity {
            throw LibraryStorageError.insufficientFreeSpace(
                required: requiredBytes + storagePolicy.minimumFreeCapacity,
                available: availableBytes
            )
        }

        let stagingContainer = layout.stagingURL.appendingPathComponent(
            "sync-install-\(UUID().uuidString.lowercased())",
            isDirectory: true
        )
        try fileManager.createDirectory(at: stagingContainer, withIntermediateDirectories: true)
        defer {
            if fileManager.fileExists(atPath: stagingContainer.path) {
                try? fileManager.removeItem(at: stagingContainer)
            }
        }

        switch blob.archiveFormat {
        case .singleFile:
            let stagedPayload = stagingContainer.appendingPathComponent("payload")
            try fileManager.copyItem(at: assetFileURL, to: stagedPayload)

        case .zipDirectory:
            try extractSafeZip(
                from: assetFileURL,
                to: stagingContainer,
                availableBytes: availableBytes,
                fileManager: fileManager
            )
        }

        let actualContentDigest = try LocalSourceInspector.verifySyncedContainer(
            containerURL: stagingContainer,
            expectedDigest: blob.digest,
            fileManager: fileManager
        )
        guard actualContentDigest == blob.digest else {
            throw SyncError.blobDigestMismatch(
                expected: blob.digest,
                actual: actualContentDigest
            )
        }

        let targetContainer = try containerURL(forDigest: blob.digest)
        let targetParent = targetContainer.deletingLastPathComponent()
        try fileManager.createDirectory(at: targetParent, withIntermediateDirectories: true)

        if fileManager.fileExists(atPath: targetContainer.path) {
            if hasVerifiedLocalBlob(digest: blob.digest, fileManager: fileManager) {
                return try Self.canonicalManagedRelativePath(forDigest: blob.digest)
            }
            _ = try fileManager.replaceItemAt(
                targetContainer,
                withItemAt: stagingContainer,
                backupItemName: nil,
                options: []
            )
        } else {
            try fileManager.moveItem(at: stagingContainer, to: targetContainer)
        }

        return try Self.canonicalManagedRelativePath(forDigest: blob.digest)
    }

    private func extractSafeZip(
        from zipURL: URL,
        to destinationRoot: URL,
        availableBytes: Int64,
        fileManager: FileManager
    ) throws {
        let archive = try Archive(url: zipURL, accessMode: .read)
        let rootComponents = destinationRoot.standardizedFileURL.pathComponents
        var entryCount = 0
        var totalExtractedBytes: Int64 = 0

        for entry in archive {
            entryCount += 1
            guard entryCount <= SyncConfiguration.maximumArchiveEntries else {
                throw SyncError.blobArchiveLimitExceeded("压缩包条目数超出上限")
            }
            let normalizedPath = entry.path.hasSuffix("/")
                ? String(entry.path.dropLast())
                : entry.path
            guard Self.isSafeArchiveEntryPath(normalizedPath) else {
                throw SyncError.unsafeBlobPath(entry.path)
            }
            if entry.type == .symlink {
                throw SyncError.unsafeBlobPath(entry.path)
            }
            let targetURL = destinationRoot.appendingPathComponent(normalizedPath).standardizedFileURL
            guard targetURL.pathComponents.starts(with: rootComponents),
                  targetURL.pathComponents.count > rootComponents.count else {
                throw SyncError.unsafeBlobPath(entry.path)
            }

            if entry.type == .directory {
                try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            guard entry.type == .file else {
                throw SyncError.unsafeBlobPath(entry.path)
            }
            try fileManager.createDirectory(
                at: targetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            _ = fileManager.createFile(atPath: targetURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: targetURL)
            do {
                _ = try archive.extract(entry, skipCRC32: false) { chunk in
                    totalExtractedBytes += Int64(chunk.count)
                    guard totalExtractedBytes <= maximumArchiveBytes else {
                        throw SyncError.blobArchiveLimitExceeded("解压字节超出安全上限")
                    }
                    if availableBytes - totalExtractedBytes < storagePolicy.minimumFreeCapacity {
                        throw LibraryStorageError.insufficientFreeSpace(
                            required: totalExtractedBytes + storagePolicy.minimumFreeCapacity,
                            available: availableBytes
                        )
                    }
                    try handle.write(contentsOf: chunk)
                }
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
        }
    }

    static func isSafeArchiveEntryPath(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.contains("\\"),
              !path.unicodeScalars.contains(where: { $0.value == 0 }) else {
            return false
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return false }
        for segment in segments {
            if segment.isEmpty || segment == "." || segment == ".." {
                return false
            }
        }
        return true
    }
}
