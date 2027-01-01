import CloudKit
import Foundation

enum CloudKitRecordCodec {
    static let maximumMetadataBytes = 1_024 * 1_024

    private enum Field {
        static let schemaVersion = "schemaVersion"
        static let entityID = "entityID"
        static let updatedAt = "updatedAt"
        static let modifiedByDeviceID = "modifiedByDeviceID"
        static let isDeleted = "isDeleted"
        static let payloadJSON = "payloadJSON"
        static let blobDigest = "blobDigest"
        static let blobArchiveFormat = "blobArchiveFormat"
        static let blobArchiveSHA256 = "blobArchiveSHA256"
        static let blobEntryRelativePath = "blobEntryRelativePath"
        static let blobUncompressedByteCount = "blobUncompressedByteCount"
        static let blobRevisionKind = "blobRevisionKind"
        static let payloadAsset = "payloadAsset"
    }

    /// Metadata fields excluding `payloadAsset` (`CKAsset`), used by incremental zone delta
    /// queries so multi-megabyte snapshot blobs are never double-downloaded or echoed; genuinely
    /// missing local blobs are fetched on demand via `retryMissingBlobDownloadsIfNeeded`.
    static let metadataDesiredKeys: [CKRecord.FieldKey] = [
        Field.schemaVersion,
        Field.entityID,
        Field.updatedAt,
        Field.modifiedByDeviceID,
        Field.isDeleted,
        Field.payloadJSON,
        Field.blobDigest,
        Field.blobArchiveFormat,
        Field.blobArchiveSHA256,
        Field.blobEntryRelativePath,
        Field.blobUncompressedByteCount,
        Field.blobRevisionKind,
    ]

    static func isLiveSnapshotBlobWithoutAsset(_ record: CKRecord) -> Bool {
        record.recordType == SyncRecordType.snapshotBlob.rawValue
            && ((record[Field.isDeleted] as? Int64 ?? 0) == 0)
            && record[Field.payloadAsset] == nil
    }

    static func zoneID(zoneName: String = SyncConfiguration.zoneName) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }

    static func recordID(
        for key: SyncRecordKey,
        zoneID: CKRecordZone.ID = Self.zoneID()
    ) -> CKRecord.ID {
        CKRecord.ID(recordName: key.cloudRecordName, zoneID: zoneID)
    }

    static func key(from recordID: CKRecord.ID) throws -> SyncRecordKey {
        guard let parsed = SyncRecordKey(cloudRecordName: recordID.recordName) else {
            throw SyncError.invalidRecord("无法识别的 CloudKit 记录名：\(recordID.recordName)")
        }
        return parsed
    }

    static func encodeSystemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    static func decodeRecordFromSystemFields(_ data: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else {
            return nil
        }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }

    static func encode(
        envelope: SyncEnvelope,
        zoneID: CKRecordZone.ID = Self.zoneID()
    ) throws -> CKRecord {
        let ckRecordID = recordID(for: envelope.key, zoneID: zoneID)
        let record: CKRecord
        if let systemFields = envelope.systemFields,
           let restored = decodeRecordFromSystemFields(systemFields),
           restored.recordType == envelope.key.type.rawValue,
           restored.recordID == ckRecordID {
            record = restored
        } else {
            record = CKRecord(recordType: envelope.key.type.rawValue, recordID: ckRecordID)
        }

        record[Field.schemaVersion] = Int64(envelope.schemaVersion) as CKRecordValue
        record[Field.entityID] = envelope.key.recordID as CKRecordValue
        record[Field.updatedAt] = envelope.updatedAt as CKRecordValue
        record[Field.modifiedByDeviceID] = envelope.modifiedByDeviceID as CKRecordValue
        record[Field.isDeleted] = Int64(envelope.isDeleted ? 1 : 0) as CKRecordValue

        guard let payload = envelope.payload else {
            record[Field.payloadJSON] = nil
            record[Field.payloadAsset] = nil
            return record
        }

        guard payload.recordType == envelope.key.type else {
            throw SyncError.invalidRecord("编码载荷类型不匹配：\(envelope.key.cloudRecordName)")
        }

        let encoder = SyncDateCoding.makeEncoder()
        let payloadData = try encoder.encode(payload)
        guard payloadData.count <= maximumMetadataBytes else {
            throw SyncError.invalidRecord("同步记录元数据超出 1 MiB 限制：\(envelope.key.cloudRecordName)")
        }
        record[Field.payloadJSON] = payloadData as CKRecordValue

        if case .snapshotBlob(let blob) = payload {
            record[Field.blobDigest] = blob.digest as CKRecordValue
            record[Field.blobArchiveFormat] = blob.archiveFormat.rawValue as CKRecordValue
            record[Field.blobArchiveSHA256] = blob.archiveSHA256 as CKRecordValue
            record[Field.blobEntryRelativePath] = blob.entryRelativePath as CKRecordValue
            record[Field.blobUncompressedByteCount] = blob.uncompressedByteCount as CKRecordValue
            record[Field.blobRevisionKind] = blob.revisionKind.rawValue as CKRecordValue
            if let assetURL = blob.assetFileURL {
                record[Field.payloadAsset] = CKAsset(fileURL: assetURL)
            }
        }

        return record
    }

    static func decode(record: CKRecord) throws -> SyncEnvelope {
        guard let key = SyncRecordKey(cloudRecordName: record.recordID.recordName) else {
            throw SyncError.invalidRecord("非法 CloudKit recordName：\(record.recordID.recordName)")
        }
        guard key.type.rawValue == record.recordType else {
            throw SyncError.invalidRecord(
                "CloudKit recordType(\(record.recordType)) 与前缀(\(key.type.rawValue))不一致"
            )
        }
        guard let rawSchema = record[Field.schemaVersion] as? Int64 else {
            throw SyncError.invalidRecord("缺少 schemaVersion 字段")
        }
        let schemaVersion = Int(rawSchema)
        guard schemaVersion == SyncEnvelope.currentSchemaVersion else {
            throw SyncError.unsupportedSchema(schemaVersion)
        }
        guard let entityID = record[Field.entityID] as? String, entityID == key.recordID else {
            throw SyncError.invalidRecord("entityID 缺失或与 recordID 不一致")
        }
        guard let updatedAt = record[Field.updatedAt] as? Date else {
            throw SyncError.invalidRecord("缺少 updatedAt 字段")
        }
        guard let deviceID = record[Field.modifiedByDeviceID] as? String, !deviceID.isEmpty else {
            throw SyncError.invalidRecord("缺少 modifiedByDeviceID 字段")
        }
        let isDeleted = (record[Field.isDeleted] as? Int64 ?? 0) != 0
        let systemFields = encodeSystemFields(of: record)

        if isDeleted {
            return SyncEnvelope(
                schemaVersion: schemaVersion,
                key: key,
                updatedAt: updatedAt,
                modifiedByDeviceID: deviceID,
                isDeleted: true,
                payload: nil,
                systemFields: systemFields
            )
        }

        guard let payloadData = record[Field.payloadJSON] as? Data,
              payloadData.count <= maximumMetadataBytes else {
            throw SyncError.invalidRecord("缺少有效 payloadJSON：\(key.cloudRecordName)")
        }

        let decoder = SyncDateCoding.makeDecoder()
        var payload = try decoder.decode(SyncPayload.self, from: payloadData)
        guard payload.recordType == key.type else {
            throw SyncError.invalidRecord("解码后的 payload 类型与记录类型不匹配")
        }

        if case .snapshotBlob(let blob) = payload {
            guard let asset = record[Field.payloadAsset] as? CKAsset,
                  let assetURL = asset.fileURL else {
                throw SyncError.invalidRecord("ORSnapshotBlob 缺少有效 CKAsset：\(blob.digest)")
            }
            payload = .snapshotBlob(
                SyncSnapshotBlobPayload(
                    digest: blob.digest,
                    revisionKind: blob.revisionKind,
                    archiveFormat: blob.archiveFormat,
                    entryRelativePath: blob.entryRelativePath,
                    uncompressedByteCount: blob.uncompressedByteCount,
                    archiveSHA256: blob.archiveSHA256,
                    assetFileURL: assetURL
                )
            )
        }

        return SyncEnvelope(
            schemaVersion: schemaVersion,
            key: key,
            updatedAt: updatedAt,
            modifiedByDeviceID: deviceID,
            isDeleted: false,
            payload: payload,
            systemFields: systemFields
        )
    }
}
