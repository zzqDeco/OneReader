import Foundation

struct LibraryStoragePolicy: Sendable {
    static let production = LibraryStoragePolicy(
        largeImportThreshold: ApplicationSupportLayout.largeImportThreshold,
        minimumFreeCapacity: ApplicationSupportLayout.minimumFreeCapacity,
        capacityProvider: { rootURL in
            try ApplicationSupportLayout.availableCapacity(at: rootURL)
        }
    )

    let largeImportThreshold: Int64
    let minimumFreeCapacity: Int64
    private let capacityProvider: @Sendable (URL) throws -> Int64

    init(
        largeImportThreshold: Int64,
        minimumFreeCapacity: Int64,
        capacityProvider: @escaping @Sendable (URL) throws -> Int64
    ) {
        self.largeImportThreshold = largeImportThreshold
        self.minimumFreeCapacity = minimumFreeCapacity
        self.capacityProvider = capacityProvider
    }

    func availableCapacity(at rootURL: URL) throws -> Int64 {
        try capacityProvider(rootURL)
    }
}

struct ApplicationSupportLayout: Sendable {
    static let minimumFreeCapacity = CaptureStagingStore.minimumFreeCapacity
    static let largeImportThreshold = CaptureStagingStore.largeImportThreshold

    let rootURL: URL

    init(rootURL: URL? = nil) {
        if let rootURL {
            self.rootURL = rootURL.standardizedFileURL
            return
        }

        let discoveredBase = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
#if os(macOS)
        let fallbackBase = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
#else
        let fallbackBase = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
#endif
        let base = discoveredBase ?? fallbackBase
        self.rootURL = base.appendingPathComponent("OneReader", isDirectory: true)
    }

    var databaseURL: URL {
        rootURL.appendingPathComponent("Library.sqlite", isDirectory: false)
    }

    var sourcesURL: URL {
        rootURL.appendingPathComponent("Sources", isDirectory: true)
    }

    var snapshotsURL: URL {
        rootURL.appendingPathComponent("Snapshots", isDirectory: true)
    }

    var derivedURL: URL {
        rootURL.appendingPathComponent("Derived", isDirectory: true)
    }

    var artifactsURL: URL {
        rootURL.appendingPathComponent("Artifacts", isDirectory: true)
    }

    var legacyURL: URL {
        rootURL.appendingPathComponent("Legacy", isDirectory: true)
    }

    var stagingURL: URL {
        rootURL.appendingPathComponent(".Staging", isDirectory: true)
    }

    var removalRecoveryURL: URL {
        rootURL.appendingPathComponent(".RemovalRecovery", isDirectory: true)
    }

    var legacyProgressURL: URL {
        rootURL.appendingPathComponent("progress-v1.json", isDirectory: false)
    }

    func prepare(fileManager: FileManager = .default) throws {
        for directory in [
            rootURL,
            sourcesURL,
            snapshotsURL,
            derivedURL,
            artifactsURL,
            legacyURL,
            stagingURL,
            removalRecoveryURL,
        ] {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: nil
            )
        }
    }

    func availableCapacity() throws -> Int64 {
        try Self.availableCapacity(at: rootURL)
    }

    static func availableCapacity(at rootURL: URL) throws -> Int64 {
        let values = try rootURL.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        if let important = values.volumeAvailableCapacityForImportantUsage {
            return important
        }
        if let available = values.volumeAvailableCapacity {
            return Int64(available)
        }
        return 0
    }

    func relativePath(for url: URL) throws -> String {
        let rootPath = rootURL.standardizedFileURL.pathComponents
        let candidatePath = url.standardizedFileURL.pathComponents
        guard candidatePath.starts(with: rootPath) else {
            throw LibraryStorageError.pathEscapesLibrary(url.path)
        }
        return candidatePath.dropFirst(rootPath.count).joined(separator: "/")
    }

    func url(forRelativePath path: String) throws -> URL {
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
            throw LibraryStorageError.pathEscapesLibrary(path)
        }
        let candidate = rootURL.appendingPathComponent(path).standardizedFileURL
        _ = try relativePath(for: candidate)
        return candidate
    }

    func computeStorageSummary(fileManager: FileManager = .default) -> LibraryStorageSummary {
        let managedBytes = Self.directorySize(at: sourcesURL, fileManager: fileManager)
            + Self.directorySize(at: snapshotsURL, fileManager: fileManager)
        let derivedBytes = Self.directorySize(at: derivedURL, fileManager: fileManager)
            + Self.directorySize(at: artifactsURL, fileManager: fileManager)
        let databaseBytes = Self.fileByteCount(at: databaseURL, fileManager: fileManager)
            + Self.fileByteCount(at: URL(fileURLWithPath: databaseURL.path + "-wal"), fileManager: fileManager)
            + Self.fileByteCount(at: URL(fileURLWithPath: databaseURL.path + "-shm"), fileManager: fileManager)
        return LibraryStorageSummary(
            managedBytes: managedBytes,
            derivedBytes: derivedBytes,
            databaseBytes: databaseBytes
        )
    }

    private static func fileByteCount(at url: URL, fileManager: FileManager) -> Int64 {
        guard fileManager.fileExists(atPath: url.path) else { return 0 }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        return Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
    }

    private static func directorySize(at url: URL, fileManager: FileManager) -> Int64 {
        guard fileManager.fileExists(atPath: url.path),
              let enumerator = fileManager.enumerator(
                  at: url,
                  includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey],
                  options: [.skipsHiddenFiles]
              ) else { return 0 }
        var total: Int64 = 0
        for case let entry as URL in enumerator {
            guard let values = try? entry.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey]
            ), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }
}

struct LibraryStorageSummary: Equatable, Sendable {
    var managedBytes: Int64 = 0
    var derivedBytes: Int64 = 0
    var databaseBytes: Int64 = 0

    var totalBytes: Int64 { managedBytes + derivedBytes + databaseBytes }
}

enum LibraryStorageError: LocalizedError, Equatable {
    case unsupportedSource(String)
    case sourceUnavailable(String)
    case sourceAccessRequiresAuthorization(String)
    case pathEscapesLibrary(String)
    case symbolicLinkNotAllowed(String)
    case referencedResourceOutsideSource(String)
    case largeImportRequiresConfirmation(Int64)
    case insufficientFreeSpace(required: Int64, available: Int64)
    case missingSpace(String)
    case missingSource(String)
    case trashDestinationUnavailable(String)
    case removalRecoveryPending(String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedSource(path):
            "不支持导入该来源：\(path)"
        case let .sourceUnavailable(path):
            "来源不可读取：\(path)"
        case let .sourceAccessRequiresAuthorization(name):
            "需要重新授权才能刷新本地来源：\(name)"
        case let .pathEscapesLibrary(path):
            "路径超出 OneReader 托管范围：\(path)"
        case let .symbolicLinkNotAllowed(path):
            "托管导入不跟随符号链接：\(path)"
        case let .referencedResourceOutsideSource(path):
            "正文引用的资源超出已授权目录：\(path)"
        case let .largeImportRequiresConfirmation(byteCount):
            "该来源约为 \(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file))，需要确认后才能导入。"
        case let .insufficientFreeSpace(required, available):
            "可用空间不足。需要保留 \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file))，当前可用 \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file))。"
        case let .missingSpace(id):
            "Reading Space 不存在：\(id)"
        case let .missingSource(id):
            "Source 不存在：\(id)"
        case let .trashDestinationUnavailable(path):
            "无法建立可恢复的托管副本移除位置：\(path)"
        case let .removalRecoveryPending(identifier):
            "来源移除未提交，托管副本正在等待安全恢复：\(identifier)"
        }
    }
}
