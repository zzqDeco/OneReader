#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Combine
import Foundation
import OSLog
import UniformTypeIdentifiers

struct AppNotice: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

enum ReaderSearchScope: String, CaseIterable, Identifiable, Sendable {
    case source
    case space
    case library

    var id: String { rawValue }

    var title: String {
        switch self {
        case .source: "当前来源"
        case .space: "当前空间"
        case .library: "整个资料库"
        }
    }
}

enum AgentRunAttentionKind: Equatable, Sendable {
    case disclosure
    case adapterCandidate
    case interrupted
}

enum PlatformFileImportPurpose: Equatable, Sendable {
    case add(ImportDestination)
    case reauthorize(sourceID: String)

    var allowsMultipleSelection: Bool {
        if case .add = self { return true }
        return false
    }
}

enum OriginalSourceOpenPolicy {
    static func allows(_ url: URL?, onMobile: Bool) -> Bool {
        guard let url else { return false }
        guard onMobile else { return true }
        let scheme = url.scheme?.lowercased()
        return scheme == "https" || scheme == "http"
    }
}

struct PendingReadingPosition {
    let id: UUID
    let spaceID: String
    let presentationToken: UUID
    let update: ReadingPositionUpdate
}

struct ReadingPositionCaptureContext {
    let spaceID: String
    let sourceID: String
    let snapshotID: String
    let presentationToken: UUID
    let requestedAt: Date
}

/// Small PDF position consumers observe this projection, not the entire
/// workspace. Other surfaces keep their existing refresh contract.
/// Exact Locators and durable progress remain owned by AppModel.
@MainActor
final class ReadingPositionDisplayState: ObservableObject {
    @Published private(set) var positionDescription: String?
    @Published private(set) var durablePosition: SourcePosition?

    func update(_ description: String?) {
        guard positionDescription != description else { return }
        positionDescription = description
    }

    func updateDurablePosition(_ position: SourcePosition?) {
        guard durablePosition != position else { return }
        durablePosition = position
    }
}

enum ReaderSettingsTab: String, Hashable, Sendable {
    case appearance
    case provider
    case sync
    case about
}

@MainActor
final class AppModel: ObservableObject {
    static let logger = Logger(
        subsystem: "io.github.zzqDeco.OneReader",
        category: "AppModel"
    )

    let ocrController = OCRReaderController()
    @Published var isOCRPanelPresented = false
    @Published var ocrTextSelectionEnabled = false
    @Published var ocrDisplayRevision: OCRRevision?
    @Published var spaces: [ReadingSpace] = []
    @Published var sources: [Source] = []
    @Published var snapshots: [SourceSnapshot] = []
    @Published var sourceIDsBySpace: [String: [String]] = [:]
    var progressBySpace: [String: ReadingProgress] = [:]
    @Published var graphsBySpace: [String: ReadingGraph] = [:]
    @Published var plansBySpace: [String: ReadingPlanDraft] = [:]
    @Published var pendingGraphsBySpace: [String: ReadingGraph] = [:]
    @Published var pendingPlansBySpace: [String: ReadingPlanDraft] = [:]
    @Published var providerProfiles: [ProviderProfile] = []

    @Published var selectedCollection: LibraryCollection = .allSpaces
    @Published var selectedSpaceID: String?
    @Published var selectedSourceID: String?
    @Published var isReadingWorkspaceOpen = false
    @Published var navigationTab: WorkspaceNavigationTab = .outline
    @Published var readerNavigationRequestID = UUID()
    @Published var inspectorTab: ReaderInspectorTab = .annotations
    @Published var isInspectorPresented = false
    @Published var isNotesCenterPresented = false
    @Published var notesCenter: NotesCenterModel?
    @Published var revisionDisplayMode: RevisionDisplayMode = .live
    var notesOpenGeneration = UUID()
    var pendingNotesOpenURL: URL?

    @Published var adapterPlan: AdapterPlan?
    @Published var contentNodes: [ContentNode] = []
    @Published var presentationState: ReaderPresentationState = .empty
    @Published var currentObservation: Observation?
    @Published var annotations: [Annotation] = []
    @Published var history: [ReadingHistoryEntry] = []
    @Published var activity: [ReaderActivityItem] = []
    @Published var agentRuns: [AgentRun] = []
    @Published var evidenceAnswer: EvidenceAnswer?
    @Published var currentSelection: ReaderSelection? {
        didSet {
            if currentSelection?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                activeHighlightID = nil
            }
        }
    }
    @Published var activeHighlightID: String?
    @Published var editingAnnotationEntry: NotesEntry?
    @Published var clearSelectionRequestID = UUID()
    @Published var externalPDFZoomRequest: PDFZoomRequest?
    let readingPositionDisplayState = ReadingPositionDisplayState()
    let bilingualReading = BilingualReadingModel()
    var currentPositionLocator: Locator? {
        willSet {
            // Navigation controls and menu shortcuts must change immediately
            // at the first/last content boundary, even if a save later fails.
            let before = ReaderContentNavigation.availability(
                at: currentPositionLocator ?? presentationDocument?.locator, in: contentNodes
            )
            let after = ReaderContentNavigation.availability(
                at: newValue ?? presentationDocument?.locator, in: contentNodes
            )
            if !isolatesPDFPositionUpdates(for: newValue)
                || before.previous != after.previous || before.next != after.next {
                objectWillChange.send()
            }
        }
        didSet {
            refreshReadingPositionDisplay()
        }
    }

    @Published var searchText = ""
    @Published var searchScope: ReaderSearchScope = .space
    @Published var searchResults: [ContentSearchHit] = []
    @Published var isSearching = false
    @Published var isReaderFindPresented = false
    @Published var readerFindQuery = ""
    @Published var readerFindFocusToken = UUID()
    @Published var readerFindMatches: [ContentSearchHit] = []
    @Published var readerFindCurrentIndex = 0
    @Published var isReaderFindSearching = false
    var readerFindTask: Task<Void, Never>?
    var readerFindGeneration = UUID()
    var readerFindLastExecutedQuery = ""
    var isNavigatingReaderFindMatch = false
    @Published var inspectorNoteDraft = ""
    @Published var inspectorQuestionDraft = ""
    @Published var unifiedSearchResults = UnifiedLibrarySearchResults()
    @Published var isUnifiedSearching = false
    var unifiedSearchTask: Task<Void, Never>?
    @Published var selectedReadingGoal: ReadingGoal = .systematic
    @Published var customReadingGoalText = ""
    @Published var evidenceQAHistory: [CompletedEvidenceQA] = []
    @Published var spacePendingDeletion: ReadingSpace?
    @Published var spacePendingRename: ReadingSpace?
    @Published var sourcePendingRename: Source?

    @Published var pendingImports: [PendingImport] = []
    @Published var captureJobs: [CaptureJob] = []
    @Published var librarySearchText = ""
    @Published var isReceivingCaptures = 0
    @Published var activeCaptureJobID: String?
    var captureCoordinator: CaptureCoordinator?
    var captureQueueTask: Task<Void, Never>?
    var captureItemTask: Task<CapturePreparedResult?, Never>?
    var captureQueueNeedsRun = false
    var pendingExternalCaptureURLs: [URL] = []
    var pendingCaptureScopedURLs: [URL] = []
    @Published var refreshingSourceIDs: Set<String> = []
    @Published var largeImportConfirmation: LargeImportConfirmation?
    @Published var pendingSourceRemoval: Source?
    @Published var isBootstrapComplete = false
    @Published var isImportSheetPresented = false
    @Published var platformFileImportPurpose: PlatformFileImportPurpose?
    @Published var isPlatformFileImporterPresented = false
    @Published var notice: AppNotice?

    @Published var preferences: ReaderPreferences {
        didSet { Self.save(preferences: preferences, defaults: defaults) }
    }
    @Published var providerTestInFlightID: String?
    @Published var providerTestResult: ProviderConnectionTest?
    @Published var syncStatus: SyncStatusSnapshot = .initial
    @Published var storageSummary = LibraryStorageSummary()
    @Published var isRunningStorageMaintenance = false
    @Published var lastStorageMaintenanceMessage: String?
    @Published var selectedSettingsTab: ReaderSettingsTab = .appearance
    @Published var isSettingsSheetPresented = false
    var pendingSettingsAfterInspectorDismiss = false

    let libraryRootURL: URL?
    let defaults: UserDefaults
    let presentationRegistry = PresentationRegistry.standard
    let secretStore: any ProviderSecretStore
    let agentDriverFactory: any ReadingAgentDriverFactory
    let syncTransportFactory: (@Sendable (LibraryDatabase) -> any CloudSyncTransport)?
    var syncCoordinator: SyncCoordinator?
    var syncLifecycleTask: Task<Void, Never>?
    var database: LibraryDatabase?
    var managedLibrary: ManagedLibrary?
    var registry: AdapterRegistry?
    var coordinator: AdapterCoordinator?
    var remoteImporter: RemoteSourceImporter?
    var agentRuntime: ReadingAgentRuntime?

    var deterministicActivityBySpace: [String: [ReaderActivityItem]] = [:]
    var contentGeneration = UUID()
    var workspaceGeneration = UUID()
    var contentTask: Task<Void, Never>?
    var searchTask: Task<Void, Never>?
    var inspectorAnnotationOpenTask: Task<Void, Never>?
    var inspectorAnnotationOpenID = UUID()
    var annotationEditorLoadTask: Task<Void, Never>?
    var annotationEditorGeneration = UUID()
    var positionSaveTask: Task<Void, Never>?
    var pendingPositionUpdate: PendingReadingPosition?
    var pinnedPositionDisplayLabel: String?
    var activeReadingPositionCaptureTargetID = UUID()
    var importTasks: [UUID: Task<Void, Never>] = [:]
    var refreshTasks: [String: Task<Void, Never>] = [:]
    var agentTask: Task<Void, Never>?
    var activeAgentRunID: String?
    var activeAgentRunSpaceID: String?
    var indexTasks: [String: Task<Void, Never>] = [:]
    var indexSnapshotIDs: [String: String] = [:]
    var indexPlanIDs: [String: String] = [:]
    var indexGenerations: [String: UUID] = [:]
    var pendingIndexImportIDs: [String: Set<String>] = [:]

    init(
        libraryRootURL: URL? = nil,
        defaults: UserDefaults = .standard,
        secretStore: any ProviderSecretStore = KeychainProviderSecretStore(),
        agentDriverFactory: any ReadingAgentDriverFactory = DefaultReadingAgentDriverFactory(),
        syncTransportFactory: (@Sendable (LibraryDatabase) -> any CloudSyncTransport)? = nil,
        automaticBootstrap: Bool = true
    ) {
        self.libraryRootURL = libraryRootURL
        self.defaults = defaults
        self.secretStore = secretStore
        self.agentDriverFactory = agentDriverFactory
        self.syncTransportFactory = syncTransportFactory
        preferences = Self.loadPreferences(defaults: defaults)
        if automaticBootstrap {
            Task { [weak self] in
                await self?.bootstrap()
            }
        }
    }

    deinit {
        contentTask?.cancel()
        searchTask?.cancel()
        readerFindTask?.cancel()
        inspectorAnnotationOpenTask?.cancel()
        annotationEditorLoadTask?.cancel()
        unifiedSearchTask?.cancel()
        positionSaveTask?.cancel()
        syncLifecycleTask?.cancel()
        importTasks.values.forEach { $0.cancel() }
        refreshTasks.values.forEach { $0.cancel() }
        agentTask?.cancel()
        indexTasks.values.forEach { $0.cancel() }
        captureQueueTask?.cancel()
        captureItemTask?.cancel()
        pendingCaptureScopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
    }

    var visibleSpaces: [ReadingSpace] {
        let candidates = spaces.filter { space in
            (selectedCollection == .archived || space.organizationState != .archived)
                && (librarySearchText.isEmpty || space.title.localizedStandardContains(librarySearchText)
                    || sourceIDs(in: space.id).contains { source(id: $0)?.displayName.localizedStandardContains(librarySearchText) == true })
        }
        switch selectedCollection {
        case .allSpaces:
            return candidates
        case .recent:
            return candidates
                .filter { $0.lastOpenedAt != nil }
                .sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
        case .processing:
            return candidates.filter { space in
                sourceIDs(in: space.id).contains { sourceID in
                    source(id: sourceID)?.managedState == .processing
                } || agentRuns.contains {
                    $0.spaceID == space.id && ($0.state == .queued || $0.state == .running)
                }
            }
        case .favorites:
            return candidates.filter { space in
                space.isFavorite || sourceIDs(in: space.id).contains {
                    source(id: $0)?.isFavorite == true
                }
            }
        case .inbox: return candidates.filter { $0.organizationState == .inbox }
        case .reading: return candidates.filter { $0.organizationState == .reading }
        case .read: return candidates.filter { $0.organizationState == .read }
        case .archived: return candidates.filter { $0.organizationState == .archived }
        }
    }

    var selectedSpace: ReadingSpace? {
        guard let selectedSpaceID else { return nil }
        return spaces.first { $0.id == selectedSpaceID }
    }

    var selectedSource: Source? {
        guard let selectedSourceID else { return nil }
        return source(id: selectedSourceID)
    }

    var pinnedSnapshotID: String? {
        revisionDisplayMode.pinnedSnapshotID
    }

    var annotationPreviewSnapshotID: String? {
        guard case .historicalPreview(let snapshotID, _) = revisionDisplayMode else { return nil }
        return snapshotID
    }

    var syncPinnedSnapshotID: String? {
        guard case .syncPinned(let snapshotID, _) = revisionDisplayMode else { return nil }
        return snapshotID
    }

    var historicalPreviewOrigin: HistoricalPreviewOrigin? {
        guard case .historicalPreview(_, let origin) = revisionDisplayMode else { return nil }
        return origin
    }

    var selectedSnapshot: SourceSnapshot? {
        guard let source = selectedSource,
              let snapshotID = pinnedSnapshotID ?? source.latestSnapshotID else { return nil }
        return snapshots.first { $0.id == snapshotID }
    }

    var isAnnotationPreview: Bool { annotationPreviewSnapshotID != nil }

    var isPinnedToNonLatestSnapshot: Bool { pinnedSnapshotID != nil }

    var activeHighlightAnnotation: Annotation? {
        guard let activeHighlightID, let sourceID = selectedSourceID else { return nil }
        return annotations.first { $0.id == activeHighlightID && $0.sourceID == sourceID }
    }

    var presentationDocument: PresentationDocument? {
        guard case .ready(let document) = presentationState else { return nil }
        return document
    }

    var presentationDescriptor: PresentationSurfaceDescriptor? {
        if presentationDocument?.surface == .nativeImage {
            let hasText = ocrDisplayRevision?.pages.contains(where: { !$0.usesNativeText && !$0.spans.isEmpty }) == true
            return PresentationSurfaceDescriptor(
                id: .nativeImage,
                supportsTextSelection: hasText,
                supportsStructuredHighlight: hasText,
                supportsFind: hasText,
                limitation: hasText ? "识别文字可能有误，请对照原图核实" : "原始图像没有文字层，可在本机识别后搜索和标注"
            )
        }
        return presentationDocument.flatMap { presentationRegistry.descriptor(for: $0.surface) }
    }

    var currentGraph: ReadingGraph? {
        selectedSpaceID.flatMap { graphsBySpace[$0] }
    }

    var currentPlan: ReadingPlanDraft? {
        selectedSpaceID.flatMap { plansBySpace[$0] }
    }

    var pendingPlan: ReadingPlanDraft? {
        selectedSpaceID.flatMap { pendingPlansBySpace[$0] }
    }

    var currentProgress: ReadingProgress {
        guard let selectedSpaceID else { return .empty }
        return progressBySpace[selectedSpaceID] ?? .empty
    }

    var currentPresentationToken: UUID {
        contentGeneration
    }

    var currentPositionDescription: String? {
        if isAnnotationPreview, let locator = currentPositionLocator {
            let detail = pinnedPositionDisplayLabel ?? Self.positionDescription(for: locator)
            return "原快照回看 · \(detail)"
        }
        if syncPinnedSnapshotID != nil, let locator = currentPositionLocator {
            return pinnedPositionDisplayLabel ?? Self.positionDescription(for: locator)
        }
        guard let sourceID = selectedSourceID else { return nil }
        if let pendingPositionUpdate,
           pendingPositionUpdate.spaceID == selectedSpaceID,
           pendingPositionUpdate.update.locator.sourceID == sourceID {
            return pendingPositionUpdate.update.displayLabel
                ?? Self.positionDescription(for: pendingPositionUpdate.update.locator)
        }
        guard let position = currentProgress.sourcePositions[sourceID] else { return nil }
        return position.displayLabel ?? Self.positionDescription(for: position.locator)
    }

    var selectedSpaceSources: [Source] {
        guard let selectedSpaceID else { return [] }
        return sourceIDs(in: selectedSpaceID).compactMap(source(id:))
    }

    var canSearchCurrentPresentation: Bool {
        presentationDescriptor?.supportsFind == true
    }

    var canCreateHighlight: Bool {
        presentationDescriptor?.supportsStructuredHighlight == true
            && currentSelection?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    var currentSourceHighlights: [Annotation] {
        guard let sourceID = selectedSourceID else { return [] }
        let activeSnapshotID = selectedSnapshot?.id
        let previewingHistoricalSnapshot = isPinnedToNonLatestSnapshot
        return annotations.filter { annotation in
            guard annotation.sourceID == sourceID,
                  annotation.locator.sourceID == sourceID,
                  annotation.anchorState != .orphaned,
                  annotation.kind == .highlight || annotation.selectedText?.isEmpty == false else {
                return false
            }
            guard let activeSnapshotID else { return true }
            if previewingHistoricalSnapshot {
                return annotation.snapshotID == activeSnapshotID
                    && annotation.locator.snapshotID == activeSnapshotID
            }
            return (annotation.snapshotID == activeSnapshotID
                && annotation.locator.snapshotID == activeSnapshotID)
                || annotation.anchorState == .relocated
        }
    }

    var spaceSupportsSearch: Bool {
        selectedSpaceID.map { capabilityAvailable(.search, in: $0) } == true
    }

    var spaceSupportsAgentEvidence: Bool {
        selectedSpaceID.map { capabilityAvailable(.read, in: $0) } == true
    }

    var availableNavigationTabs: [WorkspaceNavigationTab] {
        WorkspaceNavigationTab.allCases.filter { tab in
            switch tab {
            case .outline, .sources: true
            case .route: spaceSupportsAgentEvidence
            case .search: spaceSupportsSearch
            }
        }
    }

    var isBilingualReadingAvailable: Bool { true }

    var canTranslateCurrentPresentation: Bool {
        guard isBilingualReadingAvailable, let document = presentationDocument else { return false }
        switch document.surface {
        case .nativeMarkdown, .nativeText, .sanitizedWeb, .pdfKit, .nativeImage:
            return true
        case .nativeCode, .quickLook:
            return false
        }
    }

    var availableInspectorTabs: [ReaderInspectorTab] {
        ReaderInspectorTab.allCases.filter { tab in
            switch tab {
            case .annotations, .activity: true
            case .translation: isBilingualReadingAvailable
            case .evidence, .ask: spaceSupportsAgentEvidence
            }
        }
    }

    var activeProvider: ProviderProfile? {
        guard let database, let selectedSpaceID else {
            return providerProfiles.first(where: \.isDefault) ?? providerProfiles.first
        }
        return (try? database.providerProfile(forSpaceID: selectedSpaceID))
    }

    var waitingAgentRun: AgentRun? {
        agentRuns.first { $0.state == .waitingForUser || $0.state == .interrupted }
    }

    var isEvidenceQARunning: Bool {
        agentRuns.contains {
            $0.task == .answerWithEvidence && ($0.state == .queued || $0.state == .running)
        }
    }

    func singleSourceKindLabel(_ source: Source) -> String {
        switch source.originKind {
        case .githubRepository: return "GitHub 仓库"
        case .remoteURL: return "网页快照"
        case .localDirectory: return "本地目录"
        case .localFile:
            let ext = (source.displayName as NSString).pathExtension.lowercased()
            switch ext {
            case "pdf": return "PDF"
            case "epub": return "EPUB"
            case "md", "markdown", "mdown", "mkd": return "Markdown"
            case "txt", "text": return "纯文本"
            case "html", "htm", "xhtml": return "网页"
            case "png", "jpg", "jpeg", "heic", "webp": return "图像"
            case "swift", "py", "js", "ts", "rs", "go", "c", "h", "cpp", "java", "kt", "json", "yaml", "yml":
                return "代码"
            default: return "本地文件"
            }
        }
    }

    func spaceSourceSummary(for spaceID: String, includeProgress: Bool = false) -> String {
        let spaceSources = sourceIDs(in: spaceID).compactMap(source(id:))
        let base: String
        if spaceSources.count == 1, let sole = spaceSources.first {
            base = singleSourceKindLabel(sole)
        } else {
            base = "\(spaceSources.count) 个来源"
        }
        guard includeProgress else { return base }
        let progress = Int(progressFraction(for: spaceID) * 100)
        return progress > 0 ? "\(base) · \(progress)%" : base
    }

    func refreshStorageSummary() {
        guard let layout = database?.layout else { return }
        Task { [weak self] in
            let summary = await Task.detached(priority: .utility) {
                layout.computeStorageSummary()
            }.value
            await MainActor.run {
                self?.storageSummary = summary
            }
        }
    }

    func performManualStorageMaintenance() async {
        guard let managedLibrary, let layout = database?.layout, !isRunningStorageMaintenance else {
            return
        }
        isRunningStorageMaintenance = true
        defer { isRunningStorageMaintenance = false }
        do {
            let report = try await managedLibrary.performStorageMaintenance()
            let summary = await Task.detached(priority: .utility) {
                layout.computeStorageSummary()
            }.value
            storageSummary = summary
            if report.prunedContainerCount == 0 && report.prunedTombstoneCount == 0 {
                lastStorageMaintenanceMessage = "资料库存储状态良好，没有需要清理的孤立缓存或过期墓碑。"
            } else {
                lastStorageMaintenanceMessage = "已清理 \(report.prunedContainerCount) 个孤立容器、\(report.prunedTombstoneCount) 条过期同步墓碑。"
            }
        } catch {
            lastStorageMaintenanceMessage = "存储维护失败：\(error.localizedDescription)"
        }
    }

    var waitingAgentAttentionKind: AgentRunAttentionKind? {
        guard let run = waitingAgentRun else { return nil }
        if run.errorCategory == "disclosure-required" { return .disclosure }
        if let output = try? database?.agentOutput(runID: run.id),
           output.disposition == "waitingForUser",
           case .adapterPlan = output.output {
            return .adapterCandidate
        }
        return run.state == .interrupted ? .interrupted : nil
    }

    var activePendingImportCount: Int {
        pendingImports.filter { $0.state.isActive }.count
    }

    func sourceIDs(in spaceID: String) -> [String] {
        sourceIDsBySpace[spaceID] ?? []
    }

    func source(id: String) -> Source? {
        sources.first { $0.id == id }
    }

    func progressFraction(for spaceID: String) -> Double {
        let progress = progressBySpace[spaceID] ?? .empty
        let sourceIDs = sourceIDs(in: spaceID)
        let primarySourceIDs = sourceIDs.filter { progress.role(for: $0) == .primary }
        let effectiveSourceIDs = primarySourceIDs.isEmpty ? sourceIDs : primarySourceIDs
        let sourceFractions = effectiveSourceIDs.compactMap {
            progress.sourcePositions[$0]?.progressFraction
        }
        if !sourceFractions.isEmpty, !effectiveSourceIDs.isEmpty {
            return sourceFractions.reduce(0, +) / Double(effectiveSourceIDs.count)
        }
        guard let graph = graphsBySpace[spaceID], !graph.units.isEmpty else { return 0 }
        let completed = graph.units.reduce(into: 0) { result, unit in
            if progress.state(for: unit.id) == .completed { result += 1 }
        }
        return Double(completed) / Double(graph.units.count)
    }

    func resumeDescription(for spaceID: String) -> String? {
        guard let position = (progressBySpace[spaceID] ?? .empty).sourcePositions.values
            .filter({ sourceIDs(in: spaceID).contains($0.sourceID) })
            .max(by: { $0.updatedAt < $1.updatedAt }),
              let source = source(id: position.sourceID) else { return nil }
        let detail = position.displayLabel ?? Self.positionDescription(for: position.locator)
        return "\(source.displayName) · \(detail)"
    }

    func bootstrap() async {
        guard !isBootstrapComplete else { return }
        do {
            let database = try LibraryDatabase(rootURL: libraryRootURL)
            let managedLibrary = try ManagedLibrary(database: database)
            let registry = try AdapterRegistry.standard(database: database)
            let coordinator = AdapterCoordinator(database: database, registry: registry)
            let remoteImporter = RemoteSourceImporter(library: managedLibrary)
            let toolHost = ReadingToolHost(
                database: database,
                coordinator: coordinator,
                registry: registry
            )
            let validator = AgentOutputValidator(database: database, registry: registry)
            let runtime = ReadingAgentRuntime(
                database: database,
                toolHost: toolHost,
                validator: validator,
                secretStore: secretStore,
                driverFactory: agentDriverFactory
            )
            self.database = database
            ocrController.configure(database: database)
            self.managedLibrary = managedLibrary
            self.registry = registry
            self.coordinator = coordinator
            self.remoteImporter = remoteImporter
            self.agentRuntime = runtime
            bilingualReading.configure(
                database: database,
                coordinator: coordinator,
                runtime: runtime,
                defaults: defaults
            )
            self.notesCenter = NotesCenterModel(database: database, onMutation: { [weak self] in
                self?.loadAnnotations()
            }, onOpen: { [weak self] entry in
                try await self?.openNotesEntry(entry)
            })
            let sharedCapture: CaptureStagingStore?
            // Isolated test/acceptance Libraries never access production handoffs.
            if libraryRootURL == nil {
#if os(iOS)
                sharedCapture = try? CaptureStagingStore.shared()
#else
                sharedCapture = nil
#endif
            } else { sharedCapture = nil }
            let captures = CaptureCoordinator(
                database: database,
                library: managedLibrary,
                remoteImporter: remoteImporter,
                adapters: coordinator,
                sharedStaging: sharedCapture
            )
            self.captureCoordinator = captures
            if try await captures.recover() > 0 {
                notice = AppNotice(
                    title: "部分收集记录需要检查",
                    message: "不完整的接收副本已保留，其他材料仍可继续处理。请从原 App 重新分享受影响的项目。"
                )
            }
            reloadCaptureJobs()
            try reloadLibraryState()
            try schedulePendingSearchIndexRebuilds()
            configureSync(database: database)
        } catch {
            notice = AppNotice(title: "资料库无法打开", message: error.localizedDescription)
        }
        isBootstrapComplete = true
        if captureCoordinator != nil && !pendingExternalCaptureURLs.isEmpty {
            let urls = pendingExternalCaptureURLs
            pendingExternalCaptureURLs.removeAll()
            captureURLs(urls)
        }
        resumeCaptures()
        if let url = pendingNotesOpenURL {
            pendingNotesOpenURL = nil
            handleOpenURL(url)
        }
    }

    func selectCollection(_ collection: LibraryCollection) {
        selectedCollection = collection
        closeReadingWorkspace()
    }

    func openSpace(_ spaceID: String, preferredSourceID: String? = nil) {
        guard spaces.contains(where: { $0.id == spaceID }) else { return }
        transitionWorkspace(to: spaceID)
        selectedSpaceID = spaceID
        isReadingWorkspaceOpen = true
        navigationTab = .outline
        do {
            try database?.updateSpace(id: spaceID, openedAt: .now)
            try reloadLibraryState(preservingSelection: true)
            try loadSpaceState(spaceID: spaceID)
        } catch {
            notice = AppNotice(title: "无法打开阅读空间", message: error.localizedDescription)
        }
        let progress = progressBySpace[spaceID] ?? .empty
        let mostRecentPositionSourceID = progress.sourcePositions.values
            .filter { sourceIDs(in: spaceID).contains($0.sourceID) }
            .max(by: { $0.updatedAt < $1.updatedAt })?
            .sourceID
        let candidate = preferredSourceID.flatMap { id in
            sourceIDs(in: spaceID).contains(id) ? id : nil
        } ?? mostRecentPositionSourceID ?? sourceIDs(in: spaceID).first
        if let candidate {
            openSource(
                candidate,
                locator: progress.sourcePositions[candidate]?.locator,
                captureOutgoingPosition: false
            )
        } else {
            selectedSourceID = nil
            currentPositionLocator = nil
            presentationState = .empty
        }
    }

    func closeReadingWorkspace() {
        transitionWorkspace(to: nil)
        contentTask?.cancel()
        selectedSpaceID = nil
        selectedSourceID = nil
        currentPositionLocator = nil
        isReadingWorkspaceOpen = false
        presentationState = .empty
    }

    func openSource(_ sourceID: String, locator: Locator? = nil) {
        openSource(
            sourceID,
            locator: locator,
            captureOutgoingPosition: true
        )
    }

    func openSource(
        _ sourceID: String,
        locator: Locator?,
        captureOutgoingPosition: Bool,
        revisionMode: RevisionDisplayMode = .live,
        allowLocatorFallback: Bool = false
    ) {
        guard let spaceID = selectedSpaceID,
              sourceIDs(in: spaceID).contains(sourceID),
              let source = source(id: sourceID),
              let database,
              let coordinator else { return }

        let effectiveMode: RevisionDisplayMode
        switch revisionMode {
        case .historicalPreview(let snapID, _) where snapID == source.latestSnapshotID:
            effectiveMode = .live
        default:
            effectiveMode = revisionMode
        }
        guard let snapshotID = effectiveMode.pinnedSnapshotID ?? source.latestSnapshotID else { return }

        if captureOutgoingPosition {
            flushReadingPosition()
        }
        revisionDisplayMode = effectiveMode
        activeHighlightID = nil
        cancelPendingAnnotationEditorLoad()
        let requestedLocator = locator ?? currentProgress.sourcePositions[sourceID]?.locator
        if isBilingualReadingAvailable || bilingualReading.hasActiveSession {
            bilingualReading.sourceWillChange(
                spaceID: spaceID,
                sourceID: sourceID,
                snapshotID: snapshotID,
                subpath: requestedLocator?.relativePath ?? requestedLocator?.payload["href"]
            )
        }
        let previousLocator = presentationDocument?.locator
        let scopeChanged = selectedSourceID != sourceID
            || selectedSnapshot?.id != snapshotID
            || previousLocator?.relativePath != requestedLocator?.relativePath
            || (previousLocator?.adapterID == EPUBAdapter.id
                && requestedLocator?.payload["href"] != nil
                && previousLocator?.payload["href"] != requestedLocator?.payload["href"])
        if selectedSourceID != sourceID || selectedSnapshot?.id != snapshotID {
            ocrController.reset()
            ocrTextSelectionEnabled = false
        }
        var shouldRestartReaderFind = false
        if !isNavigatingReaderFindMatch {
            if scopeChanged {
                resetReaderFindResults()
            } else if isReaderFindSearching {
                shouldRestartReaderFind = isReaderFindPresented
                    && !readerFindQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                readerFindTask?.cancel()
                readerFindTask = nil
                readerFindGeneration = UUID()
                isReaderFindSearching = false
            }
        }
        selectedSourceID = sourceID
        if let revisionID = requestedLocator?.payload["ocrRevisionID"] {
            ocrDisplayRevision = try? database.ocrRevision(id: revisionID, sourceID: sourceID, snapshotID: snapshotID)
        } else {
            ocrDisplayRevision = try? database.activeOCRRevision(snapshotID: snapshotID)
        }
        pinnedPositionDisplayLabel = nil
        currentPositionLocator = nil
        presentationState = .loading
        currentObservation = nil
        currentSelection = nil
        contentNodes = []
        adapterPlan = nil
        contentTask?.cancel()
        contentGeneration = UUID()
        let generation = contentGeneration
        appendActivity(
            spaceID: spaceID,
            phase: "探测来源",
            message: "正在验证托管快照并选择基础适配器。",
            state: .running
        )

        contentTask = Task { [weak self] in
            guard let self else { return }
            do {
                let plan: AdapterPlan
                if let existing = try database.fetchAdapterPlan(snapshotID: snapshotID) {
                    plan = existing
                } else {
                    plan = try await coordinator.prepare(
                        sourceID: sourceID,
                        snapshotID: snapshotID
                    )
                }
                try Task.checkCancellation()
                let nodes: [ContentNode]
                if plan.capabilityRoutes[.list] != nil {
                    nodes = try await coordinator.list(plan: plan, limit: 2_000)
                } else {
                    nodes = []
                }
                let target = try await resolvedTarget(
                    requestedLocator,
                    allowFallbackOnOrphaned: locator == nil || allowLocatorFallback,
                    plan: plan,
                    nodes: nodes,
                    coordinator: coordinator
                )
                let document = try await coordinator.render(plan: plan, locator: target)
                var observation: Observation?
                if plan.capabilityRoutes[.read] != nil {
                    observation = try? await coordinator.read(
                        plan: plan,
                        locator: document.locator,
                        maxCharacters: 65_536
                    )
                }
                try Task.checkCancellation()
                guard generation == contentGeneration else { return }
                let finalDocument = Self.resolvingPendingMarkdownFragment(in: document)
                adapterPlan = plan
                contentNodes = nodes
                presentationState = .ready(finalDocument)
                currentObservation = observation
                if isBilingualReadingAvailable || bilingualReading.hasActiveSession {
                    if canTranslateCurrentPresentation {
                        bilingualReading.sourceWillChange(
                            spaceID: spaceID,
                            sourceID: sourceID,
                            snapshotID: snapshotID,
                            subpath: finalDocument.locator.relativePath ?? finalDocument.locator.payload["href"]
                        )
                    } else {
                        bilingualReading.resetSession()
                    }
                }
                if isReaderFindPresented, !canSearchCurrentPresentation {
                    dismissReaderFind()
                } else if shouldRestartReaderFind {
                    performReaderFind()
                }
                if !availableNavigationTabs.contains(navigationTab) {
                    navigationTab = .outline
                }
                if !availableInspectorTabs.contains(inspectorTab) {
                    inspectorTab = .annotations
                }
                if plan.capabilityRoutes[.search] == nil, searchScope == .source {
                    searchScope = .space
                    searchResults = []
                }
                loadAnnotations()
                recordPositionAndHistory(locator: finalDocument.locator)
                appendActivity(
                    spaceID: spaceID,
                    phase: "选择适配器",
                    message: "基础阅读界面已准备好。",
                    state: .completed
                )
                if effectiveMode == .live {
                    startIndexing(plan: plan, spaceID: spaceID)
                }
            } catch is CancellationError {
                return
            } catch {
                guard generation == contentGeneration else { return }
                presentationState = .unavailable(error.localizedDescription)
                appendActivity(
                    spaceID: spaceID,
                    phase: "选择适配器",
                    message: "基础适配器无法呈现该来源。",
                    state: .failed
                )
            }
        }
    }

    func performSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()
        guard !query.isEmpty else {
            searchResults = []
            isSearching = false
            return
        }
        isSearching = true
        let generation = workspaceGeneration
        let spaceID = selectedSpaceID
        let scope = searchScope
        let sourcePlan = adapterPlan
        searchTask = Task { [weak self] in
            guard let self, let database else { return }
            do {
                let results: [ContentSearchHit]
                switch scope {
                case .library:
                    results = try database.searchObservations(query: query, limit: 20)
                case .source:
                    guard let plan = sourcePlan, let coordinator else {
                        results = []
                        break
                    }
                    results = try await coordinator.search(plan: plan, query: query, limit: 20)
                case .space:
                    guard let spaceID else {
                        results = []
                        break
                    }
                    results = try await searchSpace(
                        spaceID: spaceID,
                        query: query,
                        limit: 20
                    )
                }
                try Task.checkCancellation()
                guard generation == workspaceGeneration,
                      selectedSpaceID == spaceID else { return }
                searchResults = results
            } catch is CancellationError {
                return
            } catch {
                guard generation == workspaceGeneration,
                      selectedSpaceID == spaceID else { return }
                notice = AppNotice(title: "搜索失败", message: error.localizedDescription)
            }
            if generation == workspaceGeneration, selectedSpaceID == spaceID {
                isSearching = false
            }
        }
    }

#if os(macOS)
    func resizeMainWindow(width: CGFloat, height: CGFloat) {
        guard let window = NSApp.keyWindow ?? NSApp.windows.first else { return }
        var frame = window.frame
        frame.size = NSSize(width: width, height: height)
        if let screen = window.screen {
            frame.origin.x = screen.visibleFrame.midX - width / 2
            frame.origin.y = screen.visibleFrame.midY - height / 2
        }
        window.setFrame(
            frame,
            display: true,
            animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
    }
#endif

    private func resolvedTarget(
        _ requested: Locator?,
        allowFallbackOnOrphaned: Bool = false,
        plan: AdapterPlan,
        nodes: [ContentNode],
        coordinator: AdapterCoordinator
    ) async throws -> Locator? {
        guard let requested else {
            return preferredDefaultNode(in: nodes, listingAdapterID: plan.capabilityRoutes[.list])?.locator
        }
        guard requested.snapshotID != plan.snapshotID else { return requested }
        let resolution = try await coordinator.resolve(requested, against: plan.snapshotID)
        switch resolution.state {
        case .current, .relocated:
            return resolution.resolved
        case .orphaned:
            if allowFallbackOnOrphaned {
                return preferredDefaultNode(in: nodes, listingAdapterID: plan.capabilityRoutes[.list])?.locator
            }
            throw AdapterError.invalidLocator("旧引用在当前阅读版本中无法恢复")
        }
    }

    private func preferredDefaultNode(in nodes: [ContentNode], listingAdapterID: String?) -> ContentNode? {
        let readable = nodes.filter(\.isReadable)
        if listingAdapterID == DirectoryAdapter.id {
            return readable.min { Self.defaultNodeRank($0) < Self.defaultNodeRank($1) }
        }
        return readable.min { $0.order < $1.order }
    }

    private static func defaultNodeRank(_ node: ContentNode) -> (Int, Int, String) {
        let path = node.locator.relativePath ?? node.title
        let components = path.split(separator: "/")
        let name = components.last.map(String.init)?.lowercased() ?? path.lowercased()
        let preferred: [String: Int] = [
            "readme.md": 0,
            "readme.markdown": 1,
            "readme": 2,
            "index.md": 3,
            "index.html": 4,
            "summary.md": 5,
            "toc.md": 6,
        ]
        let rank: Int
        if let preferredRank = preferred[name] {
            rank = preferredRank
        } else if node.locator.adapterID == ImageAdapter.id || node.locator.adapterID == QuickLookAdapter.id {
            rank = 200
        } else {
            rank = 100
        }
        return (rank, components.count, path.lowercased())
    }

    private func searchSpace(
        spaceID: String,
        query: String,
        limit: Int
    ) async throws -> [ContentSearchHit] {
        guard let coordinator, let database else { return [] }
        var results: [ContentSearchHit] = []
        for sourceID in sourceIDs(in: spaceID) {
            try Task.checkCancellation()
            guard let source = source(id: sourceID), let snapshotID = source.latestSnapshotID else {
                continue
            }
            let plan: AdapterPlan
            if let existing = try database.fetchAdapterPlan(snapshotID: snapshotID) {
                plan = existing
            } else {
                plan = try await coordinator.prepare(
                    sourceID: sourceID,
                    snapshotID: snapshotID
                )
            }
            guard plan.capabilityRoutes[.search] != nil else { continue }
            let remaining = max(1, limit - results.count)
            results.append(contentsOf: try await coordinator.search(
                plan: plan,
                query: query,
                limit: remaining
            ))
            if results.count >= limit { break }
        }
        return Array(results.sorted { $0.rank > $1.rank }.prefix(limit))
    }

    func transitionWorkspace(to _: String?) {
        flushReadingPosition()
        notesOpenGeneration = UUID()
        inspectorAnnotationOpenTask?.cancel()
        inspectorAnnotationOpenTask = nil
        inspectorAnnotationOpenID = UUID()
        cancelPendingAnnotationEditorLoad()
        revisionDisplayMode = .live
        activeHighlightID = nil
        workspaceGeneration = UUID()
        contentGeneration = UUID()
        contentTask?.cancel()
        searchTask?.cancel()
        dismissReaderFind()
        inspectorNoteDraft = ""
        inspectorQuestionDraft = ""
        positionSaveTask?.cancel()
        agentTask?.cancel()
        currentSelection = nil
        pinnedPositionDisplayLabel = nil
        currentPositionLocator = nil
        evidenceAnswer = nil
        evidenceQAHistory = []
        searchResults = []
        isSearching = false
        pendingSettingsAfterInspectorDismiss = false
        bilingualReading.resetSession()
    }

    func setReadingProgress(
        _ progress: ReadingProgress?,
        for spaceID: String,
        publishesGlobally: Bool = true
    ) {
        if publishesGlobally { objectWillChange.send() }
        progressBySpace[spaceID] = progress
        refreshReadingPositionDisplay()
    }

    func isolatesPDFPositionUpdates(for locator: Locator?) -> Bool {
        guard isReadingWorkspaceOpen,
              let document = presentationDocument, document.surface == .pdfKit,
              let locator,
              selectedSourceID == locator.sourceID,
              document.locator.sourceID == locator.sourceID,
              document.locator.snapshotID == locator.snapshotID,
              document.locator.adapterID == locator.adapterID else { return false }
        return true
    }

    func loadSpaceState(spaceID: String) throws {
        guard let database else { return }
        let progress = try database.fetchReadingProgress(spaceID: spaceID)
        setReadingProgress(progress, for: spaceID)
        selectedReadingGoal = progress.activeGoal
        try refreshReadingStructureState(spaceID: spaceID)
        annotations = try database.fetchAnnotations(spaceID: spaceID)
        history = try database.fetchReadingHistory(spaceID: spaceID, limit: 100)
        loadAgentActivity(spaceID: spaceID)
        loadEvidenceQAHistory(spaceID: spaceID)
        if isBilingualReadingAvailable || bilingualReading.hasActiveSession {
            bilingualReading.providerDidChange(activeProvider)
        }
    }

    func reloadLibraryState(preservingSelection: Bool = false) throws {
        guard let database else { return }
        spaces = try database.fetchSpaces()
        sources = try database.fetchSources()
        snapshots = try database.fetchSnapshots()
        sourceIDsBySpace = try Dictionary(uniqueKeysWithValues: spaces.map { space in
            (space.id, try database.sourceIDs(in: space.id))
        })
        providerProfiles = try database.fetchProviderProfiles()
        if isBilingualReadingAvailable || bilingualReading.hasActiveSession {
            bilingualReading.providerDidChange(activeProvider)
        }
        notesCenter?.invalidate()
        for space in spaces {
            do {
                let progress = try database.fetchReadingProgress(spaceID: space.id)
                setReadingProgress(progress, for: space.id)
            } catch {
                Self.logger.error(
                    "Failed to reload reading progress for space \(space.id, privacy: .public); preserving cached value: \(error.localizedDescription, privacy: .public)"
                )
            }
            try? refreshReadingStructureState(spaceID: space.id)
        }
        let allRuns = try database.fetchAgentRuns()
        if selectedSpaceID == nil {
            agentRuns = allRuns
        }
        guard preservingSelection else { return }
        if let selectedSpaceID, !spaces.contains(where: { $0.id == selectedSpaceID }) {
            closeReadingWorkspace()
        }
    }

    func reconcileOpenSourceAfterSync(
        previousOpenSnapshotID: String?,
        newlyMaterializedSnapshotIDs: [String]
    ) {
        guard let spaceID = selectedSpaceID,
              let openSourceID = selectedSourceID,
              let database else {
            return
        }

        let spaceSourceIDs = sourceIDs(in: spaceID)
        guard spaceSourceIDs.contains(openSourceID) else {
            positionSaveTask?.cancel()
            pendingPositionUpdate = nil
            pinnedPositionDisplayLabel = nil
            revisionDisplayMode = .live
            if let nextSourceID = spaceSourceIDs.first {
                openSource(nextSourceID, locator: nil, captureOutgoingPosition: false)
            } else {
                contentTask?.cancel()
                contentGeneration = UUID()
                selectedSourceID = nil
                adapterPlan = nil
                contentNodes = []
                presentationState = .empty
                currentObservation = nil
                currentSelection = nil
                currentPositionLocator = nil
                ocrController.reset()
                ocrTextSelectionEnabled = false
                ocrDisplayRevision = nil
            }
            return
        }

        guard let activeSource = source(id: openSourceID),
              let latestSnapshotID = activeSource.latestSnapshotID else {
            return
        }

        let latestSnapshot = snapshots.first { $0.id == latestSnapshotID }
        let latestContentAvailable: Bool = {
            guard let relativePath = latestSnapshot?.managedRelativePath,
                  !relativePath.isEmpty,
                  let url = try? database.layout.url(forRelativePath: relativePath) else {
                return false
            }
            return FileManager.default.fileExists(atPath: url.path)
        }()

        let snapshotChanged = previousOpenSnapshotID != nil && previousOpenSnapshotID != latestSnapshotID
        let blobJustMaterialized = newlyMaterializedSnapshotIDs.contains(latestSnapshotID)
            && presentationDocument?.locator.snapshotID != latestSnapshotID

        if latestContentAvailable {
            if (snapshotChanged && revisionDisplayMode == .live)
                || syncPinnedSnapshotID != nil
                || (blobJustMaterialized && revisionDisplayMode == .live) {
                let resumeLocator = currentPositionLocator
                positionSaveTask?.cancel()
                pendingPositionUpdate = nil
                pinnedPositionDisplayLabel = nil
                revisionDisplayMode = .live
                openSource(
                    openSourceID,
                    locator: resumeLocator,
                    captureOutgoingPosition: false,
                    revisionMode: .live,
                    allowLocatorFallback: true
                )
            }
        } else if snapshotChanged,
                  revisionDisplayMode == .live,
                  let previousOpenSnapshotID,
                  snapshots.contains(where: { $0.id == previousOpenSnapshotID }) {
            positionSaveTask?.cancel()
            if pendingPositionUpdate?.update.locator.sourceID == openSourceID {
                pinnedPositionDisplayLabel = pendingPositionUpdate?.update.displayLabel
            }
            pendingPositionUpdate = nil
            revisionDisplayMode = .syncPinned(
                snapshotID: previousOpenSnapshotID,
                pendingSnapshotID: latestSnapshotID
            )
            refreshReadingPositionDisplay()
        }
    }

    func reloadCaptureLibrary() {
        do { try reloadLibraryState(preservingSelection: true); reloadCaptureJobs() }
        catch { notice = AppNotice(title: "无法更新资料库", message: CaptureCoordinator.safeMessage(for: error)) }
    }

    func applyCaptureResult(_ result: CapturePreparedResult) {
        reloadCaptureLibrary()
        startIndexing(plan: result.plan, spaceID: result.imported.space.id)
    }

    private static func loadPreferences(defaults: UserDefaults) -> ReaderPreferences {
        guard let data = defaults.data(forKey: ReaderPreferences.defaultsKey),
              let preferences = try? JSONDecoder().decode(ReaderPreferences.self, from: data) else {
            return ReaderPreferences()
        }
        return preferences
    }

    private static func save(preferences: ReaderPreferences, defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(preferences) {
            defaults.set(data, forKey: ReaderPreferences.defaultsKey)
        }
    }

#if DEBUG && os(iOS)
    @Published private(set) var recoveryUITestReady = false

    var importUITestDirectory: URL? {
        guard ProcessInfo.processInfo.environment["ONEREADER_UI_TEST_IMPORT_FLOW"] == "1",
              let rawID = ProcessInfo.processInfo.environment["ONEREADER_UI_TEST_RECOVERY_ID"],
              let runID = UUID(uuidString: rawID) else { return nil }
        return ReaderRecoveryUITestFixture.pickerDirectory(for: runID)
    }

    static func makeRecoveryUITestFixture(rawID: String) -> AppModel {
        guard let runID = UUID(uuidString: rawID) else {
            let model = AppModel(automaticBootstrap: false)
            model.notice = AppNotice(title: "Recovery fixture failed", message: "A valid UUID is required; production Library was not opened.")
            model.isBootstrapComplete = true
            return model
        }
        let root = ReaderRecoveryUITestFixture.root(for: runID)
        UIApplication.shared.isIdleTimerDisabled = true
        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library", isDirectory: true),
            defaults: UserDefaults(suiteName: "OneReader.RecoveryUITest.\(runID.uuidString)")!,
            automaticBootstrap: false
        )
        Task {
            await model.bootstrap()
            do {
                if ProcessInfo.processInfo.environment["ONEREADER_UI_TEST_IMPORT_FLOW"] == "1" {
                    try ReaderRecoveryUITestFixture.preparePickerMaterials(for: runID)
                } else {
                    let urls = try ReaderRecoveryUITestFixture.materials(in: root)
                    for url in urls where !model.sources.contains(where: {
                        $0.displayName == url.lastPathComponent
                    }) {
                        await model.importOne(.local(url), destination: .newSpace, allowLargeImport: false)
                    }
                }
                model.closeReadingWorkspace()
                model.recoveryUITestReady = true
            } catch {
                model.notice = AppNotice(title: "Recovery fixture failed", message: error.localizedDescription)
            }
        }
        return model
    }

    static func recoveryUITestPersistenceMetrics(for position: SourcePosition?) -> String {
        guard let position else { return "pending" }
        let locator = position.locator
        let fields = [
            "source": locator.sourceID,
            "snapshot": locator.snapshotID,
            "adapter": locator.adapterID,
            "path": locator.payload["href"] ?? locator.payload["path"] ?? "",
            "page": locator.payload["pageIndex"] ?? "",
            "rect": locator.payload["rect"] ?? "",
            "viewportY": locator.payload["viewportY"] ?? "",
            "start": locator.payload["startUTF16"] ?? "",
            "dom": locator.payload["domPath"] ?? "",
            "fraction": String(position.progressFraction ?? -1),
        ]
        guard let data = try? JSONEncoder().encode(fields) else { return "pending" }
        return String(decoding: data, as: UTF8.self)
    }

    static func makeUITestFixture(named name: String) -> AppModel {
        precondition(["library-scroll", "text-scroll", "markdown-scroll", "code-scroll"].contains(name), "Unknown UI test fixture")
        UIApplication.shared.isIdleTimerDisabled = true
        let model = AppModel(automaticBootstrap: false)
        model.installUITestFixture(named: name)
        return model
    }

    private func installUITestFixture(named name: String) {
        if name == "library-scroll" {
            spaces = (0..<18).map { index in
                ReadingSpace(
                    id: "ui-library-\(index)",
                    title: String(format: "Scroll Book %02d", index + 1),
                    lastOpenedAt: index == 0 ? .now : nil
                )
            }
            sources = spaces.map { space in
                Source(
                    id: "ui-source-\(space.id)",
                    displayName: "\(space.title).md",
                    originKind: .localFile,
                    originURL: nil,
                    managedState: .ready,
                    latestSnapshotID: "ui-snapshot-\(space.id)"
                )
            }
            sourceIDsBySpace = Dictionary(uniqueKeysWithValues: zip(spaces, sources).map { pair in
                (pair.0.id, [pair.1.id])
            })
            isBootstrapComplete = true
            return
        }

        let isCodeFixture = name == "code-scroll"
        let isMarkdownFixture = name == "markdown-scroll"
        let spaceID = "ui-reader-space"
        let sourceID = "ui-reader-source"
        let snapshotID = "ui-reader-snapshot"
        let locator = Locator(
            sourceID: sourceID,
            snapshotID: snapshotID,
            adapterID: isCodeFixture
                ? "onereader.code"
                : (isMarkdownFixture ? "onereader.markdown" : "onereader.text"),
            payload: [
                "path": isCodeFixture
                    ? "fixture.swift"
                    : (isMarkdownFixture ? "fixture.md" : "fixture.txt"),
            ]
        )
        let content: String
        if isCodeFixture {
            content = (0..<160).map { index in
                "let value\(index) = \"horizontal marker \(index) "
                    + String(repeating: "0123456789", count: 120)
                    + " END-\(index)\""
            }.joined(separator: "\n")
        } else if isMarkdownFixture {
            content = (0..<180).map { index in
                """
                ## Reading section \(index + 1)

                This Markdown fixture verifies that rendered headings, emphasis, links, and paragraphs remain vertically scrollable inside the complete OneReader workspace. **Marker \(index + 1)** keeps every section observable.

                - Evidence anchor \(index + 1)
                - Reading position \(index + 1)
                """
            }.joined(separator: "\n\n")
        } else {
            content = (0..<900).map { index in
                "Reading line \(index + 1): this deterministic fixture verifies real vertical touch scrolling through the complete OneReader workspace."
            }.joined(separator: "\n\n")
        }
        let space = ReadingSpace(id: spaceID, title: "Touch Scroll Fixture", lastOpenedAt: .now)
        let source = Source(
            id: sourceID,
            displayName: isCodeFixture
                ? "fixture.swift"
                : (isMarkdownFixture ? "fixture.md" : "fixture.txt"),
            originKind: .localFile,
            originURL: nil,
            managedState: .ready,
            latestSnapshotID: snapshotID
        )
        let snapshot = SourceSnapshot(
            id: snapshotID,
            sourceID: sourceID,
            revision: "ui-test",
            revisionKind: .contentDigest,
            digest: "ui-test",
            observedAt: .now,
            origin: nil,
            managedRelativePath: nil,
            byteCount: Int64(content.utf8.count)
        )
        spaces = [space]
        sources = [source]
        snapshots = [snapshot]
        sourceIDsBySpace = [spaceID: [sourceID]]
        selectedSpaceID = spaceID
        selectedSourceID = sourceID
        isReadingWorkspaceOpen = true
        presentationState = .ready(
            PresentationDocument(
                id: "ui-reader-document",
                surface: isCodeFixture
                    ? .nativeCode
                    : (isMarkdownFixture ? .nativeMarkdown : .nativeText),
                locator: locator,
                title: isCodeFixture
                    ? "Code Touch Scroll"
                    : (isMarkdownFixture ? "Markdown Touch Scroll" : "Text Touch Scroll"),
                mediaType: isCodeFixture
                    ? "text/x-swift"
                    : (isMarkdownFixture ? "text/markdown" : "text/plain"),
                content: content,
                contentURL: nil,
                baseURL: nil,
                limitations: []
            )
        )
        isBootstrapComplete = true
    }
#endif
}

extension AppModel {
    var canUseLocalOCR: Bool {
        guard let source = selectedSource, source.originKind == .localFile || source.originKind == .remoteURL else { return false }
        return presentationDocument?.surface == .pdfKit || presentationDocument?.surface == .nativeImage
    }

    func showLocalOCR() {
        guard let database, let source = selectedSource, let snapshot = selectedSnapshot,
              let relative = snapshot.managedRelativePath,
              let url = try? database.layout.url(forRelativePath: relative) else { return }
        ocrController.load(
            context: AdapterContext(
                source: source,
                snapshot: snapshot,
                managedURL: url,
                derivedRootURL: database.layout.derivedURL
            )
        )
        isOCRPanelPresented = true
    }

    func startLocalOCR(pages: [Int], settings: OCRSettings, resume: OCRJob? = nil) {
        guard let sourceID = selectedSourceID, let snapshotID = selectedSnapshot?.id else { return }
        ocrController.start(pages: pages, settings: settings, resume: resume) { [weak self] revision in
            guard let self, let coordinator else { return }
            do {
                _ = try await coordinator.prepare(sourceID: sourceID, snapshotID: snapshotID)
                if selectedSourceID == sourceID, selectedSnapshot?.id == snapshotID {
                    let active = try database?.activeOCRRevision(snapshotID: snapshotID)
                    ocrDisplayRevision = revision ?? active
                    openSource(sourceID)
                }
            } catch { notice = AppNotice(title: "识别结果未启用", message: error.localizedDescription) }
        }
    }

    func selectLocalOCRRevision(_ revision: OCRRevision) {
        guard let database else { return }
        do {
            try database.selectOCRRevision(revision.id, snapshotID: revision.snapshotID)
            Task { [weak self] in
                guard let self, let coordinator else { return }
                do {
                    _ = try await coordinator.prepare(sourceID: revision.sourceID, snapshotID: revision.snapshotID)
                    if selectedSourceID == revision.sourceID {
                        ocrDisplayRevision = revision
                        openSource(revision.sourceID)
                    }
                } catch { notice = AppNotice(title: "无法切换识别版本", message: error.localizedDescription) }
            }
        } catch { notice = AppNotice(title: "无法切换识别版本", message: error.localizedDescription) }
    }

    func selectOCRSpan(revision: OCRRevision, page: OCRPage, span: OCRSpan) {
        let locator = revision.locator(page: page, span: span)
        openLocator(locator)
        currentSelection = ReaderSelection(text: span.text, locator: locator)
    }
}
