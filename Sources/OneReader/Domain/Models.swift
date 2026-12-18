import Foundation

enum SourceOriginKind: String, Codable, CaseIterable, Sendable {
    case localFile
    case localDirectory
    case remoteURL
    case githubRepository
}

enum SourceManagedState: String, Codable, CaseIterable, Sendable {
    case processing
    case ready
    case failed
    case removed
}

struct Source: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var displayName: String
    let originKind: SourceOriginKind
    let originURL: URL?
    var managedState: SourceManagedState
    var latestSnapshotID: String?
    var failureReason: String?
    var isFavorite: Bool
    let createdAt: Date
    var updatedAt: Date

    init(
        id: String = UUID().uuidString.lowercased(),
        displayName: String,
        originKind: SourceOriginKind,
        originURL: URL?,
        managedState: SourceManagedState = .processing,
        latestSnapshotID: String? = nil,
        failureReason: String? = nil,
        isFavorite: Bool = false,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.displayName = displayName
        self.originKind = originKind
        self.originURL = originURL
        self.managedState = managedState
        self.latestSnapshotID = latestSnapshotID
        self.failureReason = failureReason
        self.isFavorite = isFavorite
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct ReadingSpace: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var title: String
    var isFavorite: Bool
    let createdAt: Date
    var updatedAt: Date
    var lastOpenedAt: Date?
    var organizationState: SpaceOrganizationState

    init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        isFavorite: Bool = false,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        lastOpenedAt: Date? = nil,
        organizationState: SpaceOrganizationState = .reading
    ) {
        self.id = id
        self.title = title
        self.isFavorite = isFavorite
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastOpenedAt = lastOpenedAt
        self.organizationState = organizationState
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, isFavorite, createdAt, updatedAt, lastOpenedAt, organizationState
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        isFavorite = try values.decode(Bool.self, forKey: .isFavorite)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        lastOpenedAt = try values.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        organizationState = try values.decodeIfPresent(SpaceOrganizationState.self, forKey: .organizationState) ?? .reading
    }
}

enum SourceRevisionKind: String, Codable, Sendable {
    case contentDigest
    case directoryTreeDigest
    case gitCommit
    case webSnapshot
    case unresolved
}

struct SourceSnapshot: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let sourceID: String
    let revision: String
    let revisionKind: SourceRevisionKind
    let digest: String
    let observedAt: Date
    let origin: URL?
    let managedRelativePath: String?
    let byteCount: Int64

    init(
        id: String,
        sourceID: String,
        revision: String,
        revisionKind: SourceRevisionKind,
        digest: String,
        observedAt: Date,
        origin: URL?,
        managedRelativePath: String?,
        byteCount: Int64
    ) {
        self.id = id
        self.sourceID = sourceID
        self.revision = revision
        self.revisionKind = revisionKind
        self.digest = digest
        self.observedAt = observedAt
        self.origin = origin
        self.managedRelativePath = managedRelativePath
        self.byteCount = byteCount
    }

    init(sourceID: String, revision: String, observedAt: Date, origin: URL?) {
        let kind: SourceRevisionKind = sourceID.hasPrefix("github:")
            ? .gitCommit
            : .contentDigest
        self.init(
            id: "\(sourceID)@\(revision)",
            sourceID: sourceID,
            revision: revision,
            revisionKind: revision.isEmpty ? .unresolved : kind,
            digest: revision,
            observedAt: observedAt,
            origin: origin,
            managedRelativePath: nil,
            byteCount: 0
        )
    }

    var isResolved: Bool {
        revisionKind != .unresolved && !revision.isEmpty
    }
}

struct TextQuote: Codable, Hashable, Sendable {
    let prefix: String?
    let exact: String
    let suffix: String?
}

struct Locator: Codable, Hashable, Sendable {
    static let currentSchemaVersion = 1

    let sourceID: String
    let snapshotID: String
    let adapterID: String
    let schemaVersion: Int
    let payload: [String: String]
    let structuralPath: String?
    let textQuote: TextQuote?
    let fingerprint: String?

    init(
        sourceID: String,
        snapshotID: String,
        adapterID: String,
        schemaVersion: Int = currentSchemaVersion,
        payload: [String: String] = [:],
        structuralPath: String? = nil,
        textQuote: TextQuote? = nil,
        fingerprint: String? = nil
    ) {
        self.sourceID = sourceID
        self.snapshotID = snapshotID
        self.adapterID = adapterID
        self.schemaVersion = schemaVersion
        self.payload = payload
        self.structuralPath = structuralPath
        self.textQuote = textQuote
        self.fingerprint = fingerprint
    }

    var stableID: String {
        let payloadID = payload.keys.sorted().map { key in
            "\(key)=\(payload[key] ?? "")"
        }.joined(separator: "&")
        return "\(sourceID)@\(snapshotID):\(adapterID):v\(schemaVersion):\(payloadID)"
    }

    var conciseDescription: String {
        if let pageIndex = pdfPageIndex {
            return "第 \(pageIndex + 1) 页"
        }
        if let rawPath = relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawPath.isEmpty,
           rawPath != "." {
            let displayPath = Self.readableRelativePath(rawPath, adapterID: adapterID)
            if let range = lineRange {
                let lineLabel = range.lowerBound == range.upperBound
                    ? "第 \(range.lowerBound) 行"
                    : "第 \(range.lowerBound)–\(range.upperBound) 行"
                return "\(displayPath) · \(lineLabel)"
            }
            if let percent = scrollPercentageDescription {
                return "\(displayPath) · \(percent)"
            }
            return displayPath
        }
        if let range = lineRange {
            return range.lowerBound == range.upperBound
                ? "第 \(range.lowerBound) 行"
                : "第 \(range.lowerBound)–\(range.upperBound) 行"
        }
        if let structuralPath = structuralPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !structuralPath.isEmpty,
           !Self.isRawDOMSelector(structuralPath) {
            return structuralPath
        }
        if let percent = scrollPercentageDescription {
            return "阅读进度 \(percent)"
        }
        return adapterID == "onereader.quicklook" ? "来源位置" : "正文位置"
    }

    private var scrollPercentageDescription: String? {
        guard let fraction = payload["scrollFraction"].flatMap(Double.init),
              fraction.isFinite else { return nil }
        return "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    private static func readableRelativePath(_ path: String, adapterID: String) -> String {
        guard adapterID == "onereader.epub" else { return path }
        let ignoredPrefixes = ["OEBPS/", "OPS/", "EPUB/", "Text/", "xhtml/", "html/"]
        var cleaned = path
        while cleaned.hasPrefix("/") { cleaned.removeFirst() }
        var changed = true
        while changed {
            changed = false
            for prefix in ignoredPrefixes where cleaned.lowercased().hasPrefix(prefix.lowercased()) {
                cleaned = String(cleaned.dropFirst(prefix.count))
                changed = true
            }
        }
        let stem = (cleaned as NSString).deletingPathExtension
        return stem.isEmpty ? cleaned : stem
    }

    private static func isRawDOMSelector(_ value: String) -> Bool {
        let lower = value.lowercased()
        return lower == "body"
            || lower.hasPrefix("body >")
            || lower.hasPrefix("html >")
            || lower.contains(":nth-of-type(")
            || lower.contains(":nth-child(")
    }

    var relativePath: String? {
        payload["path"] ?? payload["href"]
    }

    var pdfPageIndex: Int? {
        payload["pageIndex"].flatMap(Int.init)
    }

    var lineRange: ClosedRange<Int>? {
        guard let start = payload["startLine"].flatMap(Int.init) else { return nil }
        let end = payload["endLine"].flatMap(Int.init) ?? start
        return start...max(start, end)
    }
}

struct Observation: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let sourceID: String
    let snapshotID: String
    let adapterID: String
    let locator: Locator
    let mediaType: String
    let content: String
    let contentReference: String?
    let contentDigest: String
    let truncated: Bool
    let observedAt: Date
}

enum FragmentRole: String, Codable, Sendable {
    case primary
    case example
    case evidence
    case reference
}

struct SourceFragment: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let sourceID: String
    let locator: Locator
    let role: FragmentRole
    let label: String
}

enum RelationType: String, Codable, Sendable {
    case follows
    case prerequisite
    case references
    case implements
    case deepens
    case optional
}

struct UnitRelation: Codable, Hashable, Sendable {
    let targetUnitID: String
    let type: RelationType
    let weight: Double
    let confidence: Double
    let isHardConstraint: Bool
}

enum PresentationKind: String, Codable, CaseIterable, Sendable {
    case markdown
    case text
    case code
    case html
    case epub
    case pdf
    case quickLook
    case comparison

    var displayName: String {
        switch self {
        case .markdown: "Markdown"
        case .text: "文本"
        case .code: "代码"
        case .html: "HTML"
        case .epub: "EPUB"
        case .pdf: "PDF"
        case .quickLook: "Quick Look"
        case .comparison: "对照"
        }
    }
}

struct ReadingUnit: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let title: String
    let summary: String
    let fragments: [SourceFragment]
    let relations: [UnitRelation]
    let estimatedMinutes: Int
    let importance: Double
    let confidence: Double
    let sourceOrder: Int
    let preferredPresentation: PresentationKind

}

struct ReadingGraph: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let version: String
    let title: String
    let sourceSnapshots: [SourceSnapshot]
    let units: [ReadingUnit]
    let mapperID: String
    let mapperVersion: String
    let generatedAt: Date
}

enum ReadingGoal: String, Codable, CaseIterable, Identifiable, Sendable {
    case quickOverview
    case systematic
    case review

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .quickOverview: "快速了解"
        case .systematic: "系统阅读"
        case .review: "复习巩固"
        }
    }

    var compactDescription: String {
        switch self {
        case .quickOverview: "优先抓住高价值章节"
        case .systematic: "按材料原始顺序推进"
        case .review: "优先处理未完成单元"
        }
    }
}

enum UnitProgressState: String, Codable, Sendable {
    case unseen
    case previewed
    case reading
    case completed
    case skipped
    case needsReview

    var localizedTitle: String {
        switch self {
        case .unseen: "未开始"
        case .previewed: "已浏览"
        case .reading: "阅读中"
        case .completed: "已完成"
        case .skipped: "已跳过"
        case .needsReview: "待回顾"
        }
    }
}

struct UnitProgress: Codable, Hashable, Sendable {
    let unitID: String
    var state: UnitProgressState
    var fraction: Double
    var updatedAt: Date
}

enum ReadingPositionGranularity: String, Codable, Hashable, Sendable {
    case document
    case text
    case page
    case dom
}

struct ReadingPositionUpdate: Hashable, Sendable {
    let locator: Locator
    let progressFraction: Double?
    let granularity: ReadingPositionGranularity
    let displayLabel: String?

    init(
        locator: Locator,
        progressFraction: Double? = nil,
        granularity: ReadingPositionGranularity = .document,
        displayLabel: String? = nil
    ) {
        self.locator = locator
        if let progressFraction, progressFraction.isFinite {
            self.progressFraction = min(max(progressFraction, 0), 1)
        } else {
            self.progressFraction = nil
        }
        self.granularity = granularity
        let normalizedLabel = displayLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayLabel = normalizedLabel?.isEmpty == false ? normalizedLabel : nil
    }

    static func label(for locator: Locator, detail: String) -> String {
        let path = locator.payload["path"] ?? locator.payload["href"]
        guard let path,
              !path.isEmpty,
              path != "." else { return detail }
        return "\(path) · \(detail)"
    }
}

struct SourcePosition: Codable, Hashable, Sendable {
    let sourceID: String
    var locator: Locator
    var updatedAt: Date
    var progressFraction: Double? = nil
    var granularity: ReadingPositionGranularity? = nil
    var displayLabel: String? = nil

    var resolvedGranularity: ReadingPositionGranularity {
        granularity ?? .document
    }
}

struct ReadingProgress: Codable, Hashable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var graphVersion: String?
    var activeGoal: ReadingGoal
    var currentUnitID: String?
    var currentPlanStepID: String?
    var units: [String: UnitProgress]
    var sourcePositions: [String: SourcePosition]
    var sourceRoles: [String: SpaceSourceRole]
    var lastActiveAt: Date

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case graphVersion
        case activeGoal
        case currentUnitID
        case currentPlanStepID
        case units
        case sourcePositions
        case sourceRoles
        case lastActiveAt
    }

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        graphVersion: String? = nil,
        activeGoal: ReadingGoal = .systematic,
        currentUnitID: String? = nil,
        currentPlanStepID: String? = nil,
        units: [String: UnitProgress] = [:],
        sourcePositions: [String: SourcePosition] = [:],
        sourceRoles: [String: SpaceSourceRole] = [:],
        lastActiveAt: Date = .now
    ) {
        self.schemaVersion = schemaVersion
        self.graphVersion = graphVersion
        self.activeGoal = activeGoal
        self.currentUnitID = currentUnitID
        self.currentPlanStepID = currentPlanStepID
        self.units = units
        self.sourcePositions = sourcePositions
        self.sourceRoles = sourceRoles
        self.lastActiveAt = lastActiveAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        graphVersion = try container.decodeIfPresent(String.self, forKey: .graphVersion)
        activeGoal = try container.decode(ReadingGoal.self, forKey: .activeGoal)
        currentUnitID = try container.decodeIfPresent(String.self, forKey: .currentUnitID)
        currentPlanStepID = try container.decodeIfPresent(String.self, forKey: .currentPlanStepID)
        units = try container.decode([String: UnitProgress].self, forKey: .units)
        sourcePositions = try container.decode([String: SourcePosition].self, forKey: .sourcePositions)
        sourceRoles = try container.decodeIfPresent([String: SpaceSourceRole].self, forKey: .sourceRoles) ?? [:]
        lastActiveAt = try container.decode(Date.self, forKey: .lastActiveAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encodeIfPresent(graphVersion, forKey: .graphVersion)
        try container.encode(activeGoal, forKey: .activeGoal)
        try container.encodeIfPresent(currentUnitID, forKey: .currentUnitID)
        try container.encodeIfPresent(currentPlanStepID, forKey: .currentPlanStepID)
        try container.encode(units, forKey: .units)
        try container.encode(sourcePositions, forKey: .sourcePositions)
        if !sourceRoles.isEmpty {
            try container.encode(sourceRoles, forKey: .sourceRoles)
        }
        try container.encode(lastActiveAt, forKey: .lastActiveAt)
    }

    static var empty: ReadingProgress {
        ReadingProgress(
            schemaVersion: currentSchemaVersion,
            graphVersion: nil,
            activeGoal: .systematic,
            currentUnitID: nil,
            currentPlanStepID: nil,
            units: [:],
            sourcePositions: [:],
            sourceRoles: [:],
            lastActiveAt: .now
        )
    }

    func state(for unitID: String) -> UnitProgressState {
        units[unitID]?.state ?? .unseen
    }

    func role(for sourceID: String) -> SpaceSourceRole {
        sourceRoles[sourceID] ?? .primary
    }

    var completedUnitIDs: Set<String> {
        Set(
            units.values
                .filter { $0.state == .completed }
                .map(\.unitID)
        )
    }
}

struct ReadingHistoryEntry: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let spaceID: String
    let sourceID: String?
    let snapshotID: String?
    let locator: Locator?
    let openedAt: Date
    let durationSeconds: Double

    init(
        id: String = UUID().uuidString.lowercased(),
        spaceID: String,
        sourceID: String?,
        snapshotID: String?,
        locator: Locator?,
        openedAt: Date = .now,
        durationSeconds: Double = 0
    ) {
        self.id = id
        self.spaceID = spaceID
        self.sourceID = sourceID
        self.snapshotID = snapshotID
        self.locator = locator
        self.openedAt = openedAt
        self.durationSeconds = max(0, durationSeconds)
    }
}

enum AdapterCapability: String, Codable, CaseIterable, Hashable, Sendable {
    case probe
    case revision
    case list
    case read
    case search
    case render
    case resolve
}

struct AdapterProbeRule: Codable, Hashable, Sendable {
    var filenameExtensions: Set<String>
    var mediaTypes: Set<String>
    var sourceOrigins: Set<SourceOriginKind>
    var magicPrefixes: [Data]

    init(
        filenameExtensions: Set<String> = [],
        mediaTypes: Set<String> = [],
        sourceOrigins: Set<SourceOriginKind> = [],
        magicPrefixes: [Data] = []
    ) {
        self.filenameExtensions = filenameExtensions
        self.mediaTypes = mediaTypes
        self.sourceOrigins = sourceOrigins
        self.magicPrefixes = magicPrefixes
    }
}

struct AdapterDescriptor: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let version: String
    let displayName: String
    let probeRule: AdapterProbeRule
    let capabilities: Set<AdapterCapability>
    let limitations: [String]
}

struct ProbeEvidence: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let adapterID: String
    let rule: String
    let detail: String
    let confidence: Double
}

struct AdapterPlan: Identifiable, Codable, Hashable, Sendable {
    static let currentSchemaVersion = 1

    let id: String
    let schemaVersion: Int
    let sourceID: String
    let snapshotID: String
    let primaryAdapterID: String
    let auxiliaryAdapterIDs: [String]
    let capabilityRoutes: [AdapterCapability: String]
    let evidence: [ProbeEvidence]
    let confidence: Double
    let reason: String
    let isUserOverride: Bool
    let createdAt: Date
}

enum AnnotationKind: String, Codable, CaseIterable, Sendable {
    case bookmark
    case highlight
    case note
}

enum AnnotationAnchorState: String, Codable, Sendable {
    case current
    case relocated
    case orphaned
}

struct Annotation: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let spaceID: String
    let sourceID: String
    let snapshotID: String
    let kind: AnnotationKind
    var locator: Locator
    var anchorState: AnnotationAnchorState
    var selectedText: String?
    var note: String?
    var color: String?
    let createdAt: Date
    var updatedAt: Date
}

struct GraphPatch: Identifiable, Codable, Hashable, Sendable {
    static let currentSchemaVersion = 1

    let id: String
    let schemaVersion: Int
    let graphID: String
    let baseGraphVersion: String?
    let snapshotIDs: Set<String>
    let upsertUnits: [ReadingUnit]
    let removeUnitIDs: Set<String>
    let generatedAt: Date
}

enum AgentRunState: String, Codable, CaseIterable, Sendable {
    case queued
    case running
    case waitingForUser
    case completed
    case failed
    case cancelled
    case interrupted
}

enum AgentTaskKind: String, Codable, CaseIterable, Sendable {
    case routeAdapters
    case scoutSpace
    case materializeGraph
    case projectRoute
    case answerWithEvidence
    case translateFragments
}

struct AgentRun: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let spaceID: String
    let task: AgentTaskKind
    let generation: Int
    var state: AgentRunState
    let providerProfileID: String?
    let providerDestinationIdentity: String?
    let providerRevisionIdentity: String?
    let createdAt: Date
    var startedAt: Date?
    var finishedAt: Date?
    var errorCategory: String?

    init(
        id: String,
        spaceID: String,
        task: AgentTaskKind,
        generation: Int,
        state: AgentRunState,
        providerProfileID: String?,
        providerDestinationIdentity: String? = nil,
        providerRevisionIdentity: String? = nil,
        createdAt: Date,
        startedAt: Date?,
        finishedAt: Date?,
        errorCategory: String?
    ) {
        self.id = id
        self.spaceID = spaceID
        self.task = task
        self.generation = generation
        self.state = state
        self.providerProfileID = providerProfileID
        self.providerDestinationIdentity = providerDestinationIdentity
        self.providerRevisionIdentity = providerRevisionIdentity
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.errorCategory = errorCategory
    }
}

enum AgentEventKind: String, Codable, CaseIterable, Sendable {
    case queued
    case phase
    case modelRound
    case toolStarted
    case toolFinished
    case artifactCreated
    case validation
    case waitingForUser
    case completed
    case cancelled
    case interrupted
    case failed
}

struct AgentEvent: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let runID: String
    let sequence: Int
    let kind: AgentEventKind
    let phase: String
    let message: String
    let metadata: [String: String]
    let createdAt: Date
}

struct AgentArtifact: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let runID: String
    let digest: String
    let mediaType: String
    let relativePath: String
    let byteCount: Int64
    let summary: String
    let createdAt: Date
}
