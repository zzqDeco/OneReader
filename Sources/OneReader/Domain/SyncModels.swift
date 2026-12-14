import CryptoKit
import Foundation

enum SyncRecordType: String, Codable, CaseIterable, Hashable, Sendable {
    case readingSpace = "ORReadingSpace"
    case source = "ORSource"
    case snapshot = "ORSnapshot"
    case snapshotBlob = "ORSnapshotBlob"
    case spaceSource = "ORSpaceSource"
    case readingProgress = "ORReadingProgress"
    case readingHistory = "ORReadingHistory"
    case annotation = "ORAnnotation"
    case annotationTag = "ORAnnotationTag"
    case annotationTagLink = "ORAnnotationTagLink"

    var keyPrefix: String {
        switch self {
        case .readingSpace: "space"
        case .source: "source"
        case .snapshot: "snapshot"
        case .snapshotBlob: "blob"
        case .spaceSource: "spaceSource"
        case .readingProgress: "progress"
        case .readingHistory: "history"
        case .annotation: "annotation"
        case .annotationTag: "tag"
        case .annotationTagLink: "tagLink"
        }
    }

    /// Dependency order for applying incoming remote records safely under foreign-key constraints.
    var applyOrder: Int {
        switch self {
        case .source: 0
        case .snapshot: 1
        case .snapshotBlob: 2
        case .readingSpace: 3
        case .spaceSource: 4
        case .readingProgress: 5
        case .readingHistory: 6
        case .annotationTag: 7
        case .annotation: 8
        case .annotationTagLink: 9
        }
    }

    static func fromKeyPrefix(_ prefix: String) -> SyncRecordType? {
        allCases.first { $0.keyPrefix == prefix }
    }
}

struct SyncRecordKey: Codable, Hashable, Sendable {
    let type: SyncRecordType
    let recordID: String

    var cloudRecordName: String {
        "\(type.keyPrefix):\(recordID)"
    }

    init(type: SyncRecordType, recordID: String) {
        self.type = type
        self.recordID = recordID
    }

    init?(cloudRecordName: String) {
        guard let separator = cloudRecordName.firstIndex(of: ":") else {
            return nil
        }
        let prefix = String(cloudRecordName[..<separator])
        let id = String(cloudRecordName[cloudRecordName.index(after: separator)...])
        guard !id.isEmpty, let type = SyncRecordType.fromKeyPrefix(prefix) else {
            return nil
        }
        self.type = type
        self.recordID = id
    }

    static func spaceSourceID(spaceID: String, sourceID: String) -> String {
        "\(spaceID)::\(sourceID)"
    }

    static func parseSpaceSourceID(_ id: String) -> (spaceID: String, sourceID: String)? {
        let parts = id.components(separatedBy: "::")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return nil
        }
        return (parts[0], parts[1])
    }

    static func tagLinkID(annotationID: String, tagID: String) -> String {
        "\(annotationID)::\(tagID)"
    }

    static func parseTagLinkID(_ id: String) -> (annotationID: String, tagID: String)? {
        let parts = id.components(separatedBy: "::")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return nil
        }
        return (parts[0], parts[1])
    }
}

enum SyncChangeKind: String, Codable, Sendable {
    case upsert
    case delete
}

struct SyncPendingChange: Codable, Equatable, Sendable {
    let key: SyncRecordKey
    let changeKind: SyncChangeKind
    let enqueuedAt: Date
    let mutationToken: String
    let retryCount: Int
    let lastError: String?
}

struct SyncTombstone: Codable, Equatable, Sendable {
    let key: SyncRecordKey
    let deletedAt: Date
    let deviceID: String
}

struct SyncRecordVersion: Codable, Equatable, Sendable {
    let key: SyncRecordKey
    let updatedAt: Date
    let deviceID: String
    let contentHash: String
    let systemFields: Data?
}

enum SyncBlobArchiveFormat: String, Codable, Sendable {
    case singleFile
    case zipDirectory
}

enum SyncBlobStateKind: String, Codable, Sendable {
    case localOnly
    case uploading
    case uploaded
    case missingLocal
    case downloading
    case available
    case failed
}

struct SyncBlobStateRecord: Codable, Equatable, Sendable {
    let digest: String
    let snapshotID: String?
    let state: SyncBlobStateKind
    let byteCount: Int64
    let updatedAt: Date
    let lastError: String?
    let isRetryable: Bool

    init(
        digest: String,
        snapshotID: String?,
        state: SyncBlobStateKind,
        byteCount: Int64,
        updatedAt: Date,
        lastError: String?,
        isRetryable: Bool = true
    ) {
        self.digest = digest
        self.snapshotID = snapshotID
        self.state = state
        self.byteCount = byteCount
        self.updatedAt = updatedAt
        self.lastError = lastError
        self.isRetryable = isRetryable
    }
}

struct SyncSpaceSourcePayload: Codable, Equatable, Sendable {
    let spaceID: String
    let sourceID: String
    let position: Int
    let addedAt: Date
}

struct SyncReadingProgressPayload: Codable, Equatable, Sendable {
    let spaceID: String
    let progress: ReadingProgress
}

extension ReadingProgress {
    /// Returns the cross-device synced projection of `ReadingProgress`, stripping
    /// device-local reading graph / frozen plan activation fields (`graphVersion`,
    /// `currentUnitID`, `currentPlanStepID`) so every device keeps explicit local
    /// adoption control over its own reading graphs and routes.
    func cloudSyncedProjection() -> ReadingProgress {
        ReadingProgress(
            schemaVersion: schemaVersion,
            graphVersion: nil,
            activeGoal: activeGoal,
            currentUnitID: nil,
            currentPlanStepID: nil,
            units: units,
            sourcePositions: sourcePositions,
            sourceRoles: sourceRoles,
            lastActiveAt: lastActiveAt
        )
    }
}

struct SyncAnnotationTagPayload: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let normalizedName: String
    let createdAt: Date
    let updatedAt: Date

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case normalizedName
        case createdAt
        case updatedAt
    }

    init(
        id: String,
        name: String,
        normalizedName: String,
        createdAt: Date,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.normalizedName = normalizedName
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        normalizedName = try container.decode(String.self, forKey: .normalizedName)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
}

struct SyncAnnotationTagLinkPayload: Codable, Equatable, Sendable {
    let annotationID: String
    let tagID: String
}

struct SyncSnapshotBlobPayload: Codable, Equatable, Sendable {
    let digest: String
    let revisionKind: SourceRevisionKind
    let archiveFormat: SyncBlobArchiveFormat
    let entryRelativePath: String
    let uncompressedByteCount: Int64
    let archiveSHA256: String
    /// Local temporary file URL carrying the packed asset bytes during upload/download.
    /// Excluded from `contentHash` because temporary file paths differ across devices.
    let assetFileURL: URL?

    private enum CodingKeys: String, CodingKey {
        case digest
        case revisionKind
        case archiveFormat
        case entryRelativePath
        case uncompressedByteCount
        case archiveSHA256
    }

    init(
        digest: String,
        revisionKind: SourceRevisionKind,
        archiveFormat: SyncBlobArchiveFormat,
        entryRelativePath: String,
        uncompressedByteCount: Int64,
        archiveSHA256: String,
        assetFileURL: URL? = nil
    ) {
        self.digest = digest
        self.revisionKind = revisionKind
        self.archiveFormat = archiveFormat
        self.entryRelativePath = entryRelativePath
        self.uncompressedByteCount = uncompressedByteCount
        self.archiveSHA256 = archiveSHA256
        self.assetFileURL = assetFileURL
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        digest = try container.decode(String.self, forKey: .digest)
        revisionKind = try container.decode(SourceRevisionKind.self, forKey: .revisionKind)
        archiveFormat = try container.decode(SyncBlobArchiveFormat.self, forKey: .archiveFormat)
        entryRelativePath = try container.decode(String.self, forKey: .entryRelativePath)
        uncompressedByteCount = try container.decode(Int64.self, forKey: .uncompressedByteCount)
        archiveSHA256 = try container.decode(String.self, forKey: .archiveSHA256)
        assetFileURL = nil
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(digest, forKey: .digest)
        try container.encode(revisionKind, forKey: .revisionKind)
        try container.encode(archiveFormat, forKey: .archiveFormat)
        try container.encode(entryRelativePath, forKey: .entryRelativePath)
        try container.encode(uncompressedByteCount, forKey: .uncompressedByteCount)
        try container.encode(archiveSHA256, forKey: .archiveSHA256)
    }

    static func == (lhs: SyncSnapshotBlobPayload, rhs: SyncSnapshotBlobPayload) -> Bool {
        lhs.digest == rhs.digest
            && lhs.revisionKind == rhs.revisionKind
            && lhs.archiveFormat == rhs.archiveFormat
            && lhs.entryRelativePath == rhs.entryRelativePath
            && lhs.uncompressedByteCount == rhs.uncompressedByteCount
            && lhs.archiveSHA256 == rhs.archiveSHA256
    }
}

enum SyncPayload: Codable, Equatable, Sendable {
    case readingSpace(ReadingSpace)
    case source(Source)
    case snapshot(SourceSnapshot)
    case snapshotBlob(SyncSnapshotBlobPayload)
    case spaceSource(SyncSpaceSourcePayload)
    case readingProgress(SyncReadingProgressPayload)
    case readingHistory(ReadingHistoryEntry)
    case annotation(Annotation)
    case annotationTag(SyncAnnotationTagPayload)
    case annotationTagLink(SyncAnnotationTagLinkPayload)

    var recordType: SyncRecordType {
        switch self {
        case .readingSpace: .readingSpace
        case .source: .source
        case .snapshot: .snapshot
        case .snapshotBlob: .snapshotBlob
        case .spaceSource: .spaceSource
        case .readingProgress: .readingProgress
        case .readingHistory: .readingHistory
        case .annotation: .annotation
        case .annotationTag: .annotationTag
        case .annotationTagLink: .annotationTagLink
        }
    }
}

struct SyncEnvelope: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let key: SyncRecordKey
    let updatedAt: Date
    let modifiedByDeviceID: String
    let isDeleted: Bool
    let payload: SyncPayload?
    let systemFields: Data?

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        key: SyncRecordKey,
        updatedAt: Date,
        modifiedByDeviceID: String,
        isDeleted: Bool = false,
        payload: SyncPayload?,
        systemFields: Data? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.key = key
        self.updatedAt = updatedAt
        self.modifiedByDeviceID = modifiedByDeviceID
        self.isDeleted = isDeleted
        self.payload = payload
        self.systemFields = systemFields
    }

    func contentHash() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(
            HashMaterial(
                schemaVersion: schemaVersion,
                key: key,
                isDeleted: isDeleted,
                payload: payload
            )
        )
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Deterministic LWW ordering: newer `updatedAt` wins, breaking sub-millisecond ties
    /// by lexicographically higher `deviceID`.
    static func isNewer(
        candidateDate: Date,
        candidateDeviceID: String,
        than existingDate: Date,
        existingDeviceID: String
    ) -> Bool {
        let lhs = candidateDate.timeIntervalSince1970
        let rhs = existingDate.timeIntervalSince1970
        if abs(lhs - rhs) > 0.0005 {
            return lhs > rhs
        }
        return candidateDeviceID > existingDeviceID
    }

    private struct HashMaterial: Encodable {
        let schemaVersion: Int
        let key: SyncRecordKey
        let isDeleted: Bool
        let payload: SyncPayload?
    }
}

struct SyncRemoteBatch: Sendable {
    let upserts: [SyncEnvelope]
    let deletes: [SyncTombstone]
    let zoneWasReset: Bool

    init(
        upserts: [SyncEnvelope] = [],
        deletes: [SyncTombstone] = [],
        zoneWasReset: Bool = false
    ) {
        self.upserts = upserts
        self.deletes = deletes
        self.zoneWasReset = zoneWasReset
    }
}

struct SyncApplyResult: Equatable, Sendable {
    var appliedCount: Int = 0
    var skippedCount: Int = 0
    var deferredCount: Int = 0
    var conflictsResolved: Int = 0
    var newlyMaterializedSnapshotIDs: [String] = []
    var affectedSpaceIDs: Set<String> = []
    var errors: [String] = []
}

enum SyncAvailability: Equatable, Sendable {
    case available(containerID: String)
    case missingEntitlement(reason: String)
    case accountUnavailable(reason: String)

    var isUsable: Bool {
        if case .available = self { return true }
        return false
    }

    var summary: String {
        switch self {
        case .available(let containerID):
            "iCloud 可用（\(containerID)）"
        case .missingEntitlement(let reason):
            reason
        case .accountUnavailable(let reason):
            reason
        }
    }
}

enum SyncPhase: Equatable, Sendable {
    case disabled
    case unavailable(String)
    case idle
    case syncing(detail: String)
    case error(message: String, retryable: Bool)

    var isSyncing: Bool {
        if case .syncing = self { return true }
        return false
    }
}

struct SyncStatusSnapshot: Equatable, Sendable {
    var isEnabled: Bool
    var availability: SyncAvailability
    var phase: SyncPhase
    var containerID: String
    var deviceID: String
    var lastSyncedAt: Date?
    var pendingUploadCount: Int
    var pendingBlobCount: Int
    var syncedBlobCount: Int
    var syncedBlobBytes: Int64
    var deferredRecordCount: Int
    var lastError: String?

    static let initial = SyncStatusSnapshot(
        isEnabled: false,
        availability: .missingEntitlement(reason: "正在检查 iCloud 同步能力…"),
        phase: .disabled,
        containerID: SyncConfiguration.defaultContainerID,
        deviceID: "",
        lastSyncedAt: nil,
        pendingUploadCount: 0,
        pendingBlobCount: 0,
        syncedBlobCount: 0,
        syncedBlobBytes: 0,
        deferredRecordCount: 0,
        lastError: nil
    )

    var shortLabel: String {
        switch phase {
        case .disabled:
            "同步未开启"
        case .unavailable:
            "同步不可用"
        case .idle:
            if pendingUploadCount > 0 {
                "待同步 \(pendingUploadCount)"
            } else {
                "已同步"
            }
        case .syncing:
            "同步中…"
        case .error:
            "同步异常"
        }
    }

    var systemImage: String {
        switch phase {
        case .disabled:
            "icloud"
        case .unavailable:
            "icloud.slash"
        case .idle:
            pendingUploadCount > 0 ? "icloud.and.arrow.up" : "checkmark.icloud"
        case .syncing:
            "arrow.triangle.2.circlepath.icloud"
        case .error:
            "exclamationmark.icloud"
        }
    }
}

struct SyncConfiguration: Equatable, Sendable {
    static let defaultContainerID = "iCloud.io.github.zzqDeco.OneReader"
    static let zoneName = "OneReaderLibraryZone"
    static let metadataBatchLimit = 100
    static let blobBatchLimit = 4
    static let maximumArchiveBytes: Int64 = 512 * 1024 * 1024
    static let maximumArchiveEntries = 20_000

    let containerID: String
    let zoneName: String
    let debounceSeconds: TimeInterval

    init(
        containerID: String = Self.defaultContainerID,
        zoneName: String = Self.zoneName,
        debounceSeconds: TimeInterval = 2.0
    ) {
        self.containerID = containerID
        self.zoneName = zoneName
        self.debounceSeconds = debounceSeconds
    }

    static func fromMainBundle() -> SyncConfiguration {
        let configured = Bundle.main.object(forInfoDictionaryKey: "OneReaderCloudKitContainerID") as? String
        let trimmed = configured?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolved: String
        if !trimmed.isEmpty, !trimmed.contains("$(") {
            resolved = trimmed
        } else {
            resolved = defaultContainerID
        }
        return SyncConfiguration(containerID: resolved)
    }
}

enum SyncError: LocalizedError, Equatable, Sendable {
    case unsupportedSchema(Int)
    case invalidRecord(String)
    case missingEntitlement(String)
    case accountUnavailable(String)
    case blobDigestMismatch(expected: String, actual: String)
    case unsafeBlobPath(String)
    case blobArchiveLimitExceeded(String)
    case missingManagedContent(String)
    case transportFailure(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let version):
            "不支持的同步记录版本 v\(version)。"
        case .invalidRecord(let detail):
            "远端同步记录无效：\(detail)"
        case .missingEntitlement(let reason):
            reason
        case .accountUnavailable(let reason):
            reason
        case .blobDigestMismatch(let expected, let actual):
            "同步快照摘要校验失败（预期 \(expected.prefix(12))，实际 \(actual.prefix(12))）。"
        case .unsafeBlobPath(let path):
            "同步快照包含非法路径，已拒绝导入：\(path)"
        case .blobArchiveLimitExceeded(let reason):
            "同步快照超出安全体积或条目限制：\(reason)"
        case .missingManagedContent(let detail):
            "找不到要同步的本地托管文件：\(detail)"
        case .transportFailure(let detail):
            "CloudKit 同步失败：\(detail)"
        }
    }
}
