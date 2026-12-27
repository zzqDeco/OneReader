#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import UniformTypeIdentifiers

extension AppModel {
    func presentLocalSourceImporter(destination: ImportDestination = .inbox) {
#if os(macOS)
        let panel = NSOpenPanel()
        panel.title = "添加到 OneReader"
        panel.prompt = "导入"
        panel.message = "选择 PDF、EPUB、Markdown、文本、HTML、代码文件或目录"
        panel.allowedContentTypes = [.item]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.resolvesAliases = false
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            Task { @MainActor [weak self] in
                self?.importLocalURLs(panel.urls, destination: destination)
            }
        }
#else
        requestPlatformFileImport(.add(destination))
#endif
    }

    func requestPlatformFileImport(_ purpose: PlatformFileImportPurpose) {
        guard platformFileImportPurpose == nil else { return }
        platformFileImportPurpose = purpose
        if isImportSheetPresented {
            // The root presents the picker only after this sheet has dismissed.
            isImportSheetPresented = false
        } else {
            isPlatformFileImporterPresented = true
        }
    }

    func importSheetDidDismiss() {
        if platformFileImportPurpose != nil {
            isPlatformFileImporterPresented = true
        }
    }

    func cancelPlatformFileImport() {
        isPlatformFileImporterPresented = false
        platformFileImportPurpose = nil
    }

    func completePlatformFileImport(_ result: Result<[URL], any Error>) {
        guard let purpose = platformFileImportPurpose else { return }
        isPlatformFileImporterPresented = false
        platformFileImportPurpose = nil
        switch result {
        case .failure(let error):
            notice = AppNotice(title: "无法读取所选材料", message: error.localizedDescription)
        case .success(let urls):
            switch purpose {
            case .add(let destination):
                importLocalURLs(urls, destination: destination)
            case .reauthorize(let sourceID):
                guard let selectedURL = urls.first,
                      let managedLibrary else { return }
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await managedLibrary.authorizeLocalSource(
                            sourceID: sourceID,
                            selectedURL: selectedURL
                        )
                        refreshSource(sourceID)
                    } catch {
                        notice = AppNotice(
                            title: "无法授权来源",
                            message: error.localizedDescription
                        )
                    }
                }
            }
        }
    }

    func importLocalURLs(
        _ urls: [URL],
        destination: ImportDestination = .newSpace,
        allowLargeImport: Bool = false
    ) {
        if destination == .inbox {
            captureURLs(urls, allowLargeImport: allowLargeImport)
            return
        }
        guard !urls.isEmpty else { return }
        let taskID = UUID()
        importTasks[taskID] = Task { [weak self] in
            guard let self else { return }
            defer { importTasks[taskID] = nil }
            for url in urls {
                guard !Task.isCancelled else { return }
                await importOne(
                    .local(url),
                    destination: destination,
                    allowLargeImport: allowLargeImport
                )
            }
        }
    }

    func importRemoteURL(
        _ url: URL,
        destination: ImportDestination = .newSpace,
        allowLargeImport: Bool = false
    ) {
        if destination == .inbox {
            captureURLs([url], allowLargeImport: allowLargeImport)
            return
        }
        let taskID = UUID()
        importTasks[taskID] = Task { [weak self] in
            guard let self else { return }
            defer { importTasks[taskID] = nil }
            await importOne(
                .remote(url),
                destination: destination,
                allowLargeImport: allowLargeImport
            )
        }
    }

    func confirmLargeImport() {
        guard let confirmation = largeImportConfirmation else { return }
        largeImportConfirmation = nil
        switch confirmation.request {
        case .local(let url):
            if confirmation.destination == .inbox {
                captureURLs([url], allowLargeImport: true)
            } else {
                importLocalURLs(
                    [url],
                    destination: confirmation.destination,
                    allowLargeImport: true
                )
            }
        case .remote(let url):
            if confirmation.destination == .inbox {
                captureURLs([url], allowLargeImport: true)
            } else {
                importRemoteURL(
                    url,
                    destination: confirmation.destination,
                    allowLargeImport: true
                )
            }
        }
    }

    func handleOpenURL(_ url: URL) {
        if url.scheme?.lowercased() == NotesLocalRoute.scheme {
            let route: NotesLocalRoute
            do { route = try NotesLocalRoute(url: url) }
            catch {
                notice = AppNotice(title: "无法打开笔记回链", message: error.localizedDescription)
                return
            }
            // Capture recovery suspends bootstrap. A cold notes link waits for
            // that owner instead of starting a second Library/bootstrap flow.
            guard isBootstrapComplete else {
                pendingNotesOpenURL = url
                return
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    guard let database else { throw NotesError.differentLibrary }
                    let entry = try await database.notesEntry(route: route)
                    try await openNotesEntry(entry, origin: .externalRoute)
                } catch {
                    notice = AppNotice(title: "无法打开笔记回链", message: error.localizedDescription)
                }
            }
        } else if url.isFileURL {
            captureURLs([url])
        } else if url.scheme?.lowercased() == "https" {
            captureURLs([url])
        } else {
            notice = AppNotice(title: "无法打开", message: "OneReader 只接受本地材料或 HTTPS URL。")
        }
    }

    func requestSourceRemoval(_ sourceID: String) {
        pendingSourceRemoval = source(id: sourceID)
    }

    func refreshSource(_ sourceID: String) {
        guard refreshTasks[sourceID] == nil,
              let source = source(id: sourceID),
              let managedLibrary,
              let remoteImporter,
              let coordinator,
              let database,
              let agentRuntime else { return }
        refreshingSourceIDs.insert(sourceID)
        refreshTasks[sourceID] = Task { [weak self] in
            guard let self else { return }
            defer {
                refreshingSourceIDs.remove(sourceID)
                refreshTasks[sourceID] = nil
            }
            var candidate: ManagedRefreshCandidate?
            var revisionLease: SourceRevisionRefreshLease?
            var committed = false
            var recoveryLocator: Locator?
            do {
                appendActivityForSource(
                    sourceID: sourceID,
                    phase: "刷新来源",
                    message: "正在保存新的阅读版本。",
                    state: .running
                )
                switch source.originKind {
                case .localFile, .localDirectory:
                    candidate = try await managedLibrary.stageLocalRefresh(sourceID: sourceID)
                case .remoteURL, .githubRepository:
                    candidate = try await remoteImporter.stageRefresh(source: source)
                }
                guard let candidate else { return }
                guard candidate.changed else {
                    appendActivityForSource(
                        sourceID: sourceID,
                        phase: "刷新来源",
                        message: "来源内容没有变化，继续使用当前阅读版本。",
                        state: .completed
                    )
                    return
                }

                recoveryLocator = cancelIndexingForRevision(sourceID: sourceID)
                revisionLease = try await agentRuntime.beginSourceRevisionRefresh(
                    sourceID: sourceID
                )
                let migrations = try await sourceRevisionMigrations(
                    candidate: candidate,
                    coordinator: coordinator,
                    database: database
                )
                let generations = try database.commitSnapshotRefreshAndInvalidateRuns(
                    candidate.snapshot,
                    migrations: migrations
                )
                committed = true
                if let revisionLease {
                    await agentRuntime.completeSourceRevisionRefresh(
                        lease: revisionLease,
                        generations: generations
                    )
                }
                revisionLease = nil

                try reloadLibraryState(preservingSelection: true)
                for spaceID in try database.spaceIDs(containing: sourceID) {
                    setReadingProgress(try database.fetchReadingProgress(spaceID: spaceID), for: spaceID)
                }
                let plan = try await coordinator.prepare(
                    sourceID: sourceID,
                    snapshotID: candidate.snapshot.id
                )
                if let spaceID = selectedSpaceID,
                   sourceIDs(in: spaceID).contains(sourceID) {
                    try loadSpaceState(spaceID: spaceID)
                    startIndexing(plan: plan, spaceID: spaceID)
                    if selectedSourceID == sourceID { openSource(sourceID) }
                }
                appendActivityForSource(
                    sourceID: sourceID,
                    phase: "刷新来源",
                    message: "新阅读版本已保存；旧引用已重新定位或标记为待确认。",
                    state: .completed
                )
            } catch is CancellationError {
                if let revisionLease {
                    await agentRuntime.abortSourceRevisionRefresh(lease: revisionLease)
                }
                if let candidate, !committed {
                    try? await managedLibrary.discardRefreshCandidate(candidate)
                }
                restorePresentationAfterRefreshFailure(
                    sourceID: sourceID,
                    previousLocator: recoveryLocator,
                    committed: committed,
                    message: "来源刷新已取消；已恢复可用版本。"
                )
            } catch {
                if let revisionLease {
                    await agentRuntime.abortSourceRevisionRefresh(lease: revisionLease)
                }
                if let candidate, !committed {
                    try? await managedLibrary.discardRefreshCandidate(candidate)
                }
                restorePresentationAfterRefreshFailure(
                    sourceID: sourceID,
                    previousLocator: recoveryLocator,
                    committed: committed,
                    message: committed
                        ? "新阅读版本已保存，但暂时无法呈现。"
                        : "刷新失败；已恢复上一个可用阅读版本。"
                )
                appendActivityForSource(
                    sourceID: sourceID,
                    phase: "刷新来源",
                    message: "来源刷新失败。",
                    state: .failed
                )
                if case LibraryStorageError.sourceAccessRequiresAuthorization = error {
                    presentRefreshReauthorization(for: source)
                } else {
                    notice = AppNotice(
                        title: "无法刷新来源",
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    private func presentRefreshReauthorization(for source: Source) {
#if os(macOS)
        guard let originURL = source.originURL else { return }
        let panel = NSOpenPanel()
        panel.title = "重新授权本地来源"
        panel.prompt = "授权并刷新"
        panel.message = "请选择原来的来源：\(source.displayName)"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = source.originKind == .localDirectory
        panel.canChooseFiles = source.originKind == .localFile
        panel.resolvesAliases = false
        panel.directoryURL = originURL.deletingLastPathComponent()
        panel.begin { [weak self] response in
            guard response == .OK, let selectedURL = panel.url else { return }
            Task { @MainActor [weak self] in
                guard let self, let managedLibrary else { return }
                do {
                    try await managedLibrary.authorizeLocalSource(
                        sourceID: source.id,
                        selectedURL: selectedURL
                    )
                    refreshSource(source.id)
                } catch {
                    notice = AppNotice(
                        title: "无法授权来源",
                        message: error.localizedDescription
                    )
                }
            }
        }
#else
        requestPlatformFileImport(.reauthorize(sourceID: source.id))
#endif
    }

    func confirmSourceRemoval() {
        guard let source = pendingSourceRemoval else { return }
        pendingSourceRemoval = nil
        removeSource(source.id)
    }

    func dismissPendingImport(_ pendingID: String) {
        removePending(id: pendingID)
    }

    func removeSource(_ sourceID: String) {
        guard let managedLibrary else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                if let agentRuntime {
                    let lease = try await agentRuntime.beginSourceRevisionRefresh(
                        sourceID: sourceID
                    )
                    do {
                        let generations = try await managedLibrary.removeSource(id: sourceID)
                        await agentRuntime.completeSourceRevisionRefresh(
                            lease: lease,
                            generations: generations
                        )
                    } catch {
                        await agentRuntime.abortSourceRevisionRefresh(lease: lease)
                        throw error
                    }
                } else {
                    _ = try await managedLibrary.removeSource(id: sourceID)
                }
                try reloadLibraryState(preservingSelection: true)
                if let selectedSpaceID {
                    try loadSpaceState(spaceID: selectedSpaceID)
                }
                if selectedSourceID == sourceID {
                    contentTask?.cancel()
                    selectedSourceID = selectedSpaceID.flatMap { sourceIDs(in: $0).first }
                    if let selectedSourceID { openSource(selectedSourceID) }
                    else {
                        presentationState = .empty
                        currentPositionLocator = nil
                        bilingualReading.resetSession()
                    }
                }
            } catch {
                notice = AppNotice(title: "无法移除来源", message: error.localizedDescription)
            }
        }
    }

    func openOriginalSource() {
        guard canOpenOriginalSource,
              let url = selectedSource?.originURL else { return }
#if os(macOS)
        NSWorkspace.shared.open(url)
#else
        UIApplication.shared.open(url)
#endif
    }

    var canOpenOriginalSource: Bool {
#if os(iOS)
        let onMobile = true
#else
        let onMobile = false
#endif
        return OriginalSourceOpenPolicy.allows(
            selectedSource?.originURL,
            onMobile: onMobile
        )
    }

    func importOne(
        _ request: ReaderImportRequest,
        destination: ImportDestination,
        allowLargeImport: Bool
    ) async {
        guard let managedLibrary, let remoteImporter else {
            notice = AppNotice(title: "资料库尚未就绪", message: "请稍后重试。")
            return
        }
        var pending = PendingImport(displayName: request.displayName, state: .copying)
        pendingImports.append(pending)
        let destinationSpaceID = destination == .currentSpace ? selectedSpaceID : nil
        do {
            let result: ManagedImportResult
            switch request {
            case .local(let url):
                result = try await managedLibrary.importLocalSource(
                    at: url,
                    intoSpaceID: destinationSpaceID,
                    allowLargeImport: allowLargeImport
                )
            case .remote(let url):
                result = try await remoteImporter.importSource(
                    from: url,
                    intoSpaceID: destinationSpaceID,
                    allowLargeImport: allowLargeImport
                )
            }
            pending.state = .adapting
            replacePending(pending)
            try reloadLibraryState(preservingSelection: true)
            openSpace(result.space.id, preferredSourceID: result.source.id)
            isImportSheetPresented = false
            if let authorizationWarning = result.authorizationWarning {
                appendActivity(
                    spaceID: result.space.id,
                    phase: "来源授权",
                    message: authorizationWarning,
                    state: .attention
                )
            }
            pending.state = .indexing
            replacePending(pending)
            if let coordinator {
                let plan = try await coordinator.prepare(
                    sourceID: result.source.id,
                    snapshotID: result.snapshot.id
                )
                startIndexing(plan: plan, spaceID: result.space.id, pendingID: pending.id)
            } else {
                removePending(id: pending.id)
            }
        } catch let error as LibraryStorageError {
            if case .largeImportRequiresConfirmation(let byteCount) = error,
               !allowLargeImport {
                removePending(id: pending.id)
                largeImportConfirmation = LargeImportConfirmation(
                    request: request,
                    destination: destination,
                    byteCount: byteCount
                )
                return
            }
            pending.state = .failed(error.localizedDescription)
            replacePending(pending)
            notice = AppNotice(title: "导入失败", message: error.localizedDescription)
        } catch is CancellationError {
            removePending(id: pending.id)
        } catch {
            pending.state = .failed(error.localizedDescription)
            replacePending(pending)
            notice = AppNotice(title: "导入失败", message: error.localizedDescription)
        }
    }

    func startIndexing(
        plan: AdapterPlan,
        spaceID: String,
        pendingID: String? = nil
    ) {
        guard plan.capabilityRoutes[.search] != nil else {
            if let pendingID { removePending(id: pendingID) }
            return
        }
        if indexTasks[plan.sourceID] != nil,
           indexSnapshotIDs[plan.sourceID] == plan.snapshotID,
           indexPlanIDs[plan.sourceID] == plan.id {
            if let pendingID {
                pendingIndexImportIDs[plan.sourceID, default: []].insert(pendingID)
            }
            return
        }
        if indexTasks[plan.sourceID] != nil {
            indexTasks[plan.sourceID]?.cancel()
            finishPendingIndexImports(sourceID: plan.sourceID)
        }
        if let pendingID {
            pendingIndexImportIDs[plan.sourceID, default: []].insert(pendingID)
        }
        if pendingID == nil,
           (try? database?.isObservationIndexComplete(
               snapshotID: plan.snapshotID,
               planID: plan.id
           )) == true {
            return
        }

        let generation = UUID()
        indexGenerations[plan.sourceID] = generation
        indexSnapshotIDs[plan.sourceID] = plan.snapshotID
        indexPlanIDs[plan.sourceID] = plan.id
        appendActivity(
            spaceID: spaceID,
            phase: "建索引",
            message: "正在后台建立可搜索观察索引。",
            state: .running
        )
        indexTasks[plan.sourceID] = Task { [weak self] in
            guard let self, let coordinator else { return }
            var outcome: ReaderActivityItem.State?
            do {
                try await coordinator.index(plan: plan)
                outcome = .completed
            } catch is CancellationError {
                // A newer Snapshot or app teardown owns the next state.
            } catch {
                outcome = .attention
            }
            guard indexGenerations[plan.sourceID] == generation else { return }
            if let outcome {
                appendActivity(
                    spaceID: spaceID,
                    phase: "建索引",
                    message: outcome == .completed
                        ? "全文索引已就绪。"
                        : "索引未完成；基础阅读仍可使用。",
                    state: outcome
                )
            }
            finishPendingIndexImports(sourceID: plan.sourceID)
            indexTasks[plan.sourceID] = nil
            indexSnapshotIDs[plan.sourceID] = nil
            indexPlanIDs[plan.sourceID] = nil
            indexGenerations[plan.sourceID] = nil
        }
    }

    func finishPendingIndexImports(sourceID: String) {
        let ids = pendingIndexImportIDs.removeValue(forKey: sourceID) ?? []
        pendingImports.removeAll { ids.contains($0.id) }
    }

    func schedulePendingSearchIndexRebuilds() throws {
        guard let database else { return }
        let plans = try database.adapterPlansRequiringSearchIndex()
        for plan in plans {
            guard let spaceID = try database.spaceIDs(containing: plan.sourceID).first else {
                continue
            }
            startIndexing(plan: plan, spaceID: spaceID)
        }
    }

    func startIndexingAdapterPlan(
        for request: AgentRunRequest,
        spaceID: String
    ) {
        guard request.task == .routeAdapters,
              let sourceID = request.targetSourceID,
              let snapshotID = request.targetSnapshotID,
              let plan = try? database?.fetchAdapterPlan(snapshotID: snapshotID),
              plan.sourceID == sourceID,
              plan.snapshotID == snapshotID else { return }
        startIndexing(plan: plan, spaceID: spaceID)
    }

    private func cancelIndexingForRevision(sourceID: String) -> Locator? {
        indexTasks[sourceID]?.cancel()
        indexTasks[sourceID] = nil
        indexSnapshotIDs[sourceID] = nil
        indexPlanIDs[sourceID] = nil
        indexGenerations[sourceID] = UUID()
        finishPendingIndexImports(sourceID: sourceID)
        if selectedSourceID == sourceID {
            flushReadingPosition()
            let recoveryLocator = currentProgress.sourcePositions[sourceID]?.locator
                ?? currentPositionLocator
                ?? presentationDocument?.locator
            contentGeneration = UUID()
            contentTask?.cancel()
            presentationState = .loading
            currentObservation = nil
            currentSelection = nil
            currentPositionLocator = nil
            contentNodes = []
            adapterPlan = nil
            return recoveryLocator
        }
        return nil
    }

    private func restorePresentationAfterRefreshFailure(
        sourceID: String,
        previousLocator: Locator?,
        committed: Bool,
        message: String
    ) {
        guard selectedSourceID == sourceID else { return }
        presentationState = .unavailable(message)
        if committed {
            do {
                try reloadLibraryState(preservingSelection: true)
                if let spaceID = selectedSpaceID {
                    try loadSpaceState(spaceID: spaceID)
                }
                guard source(id: sourceID)?.latestSnapshotID != nil else { return }
                openSource(sourceID)
            } catch {
                presentationState = .unavailable(message)
            }
        } else if source(id: sourceID)?.latestSnapshotID != nil {
            openSource(sourceID, locator: previousLocator)
        }
    }

    private func sourceRevisionMigrations(
        candidate: ManagedRefreshCandidate,
        coordinator: AdapterCoordinator,
        database: LibraryDatabase
    ) async throws -> SourceRevisionMigrationBatch {
        try Task.checkCancellation()
        let spaceIDs = try database.spaceIDs(containing: candidate.source.id)
        var annotationMigrations: [AnnotationRevisionMigration] = []
        var positionMigrations: [SourcePositionRevisionMigration] = []
        for spaceID in spaceIDs {
            try Task.checkCancellation()
            let sourceAnnotations = try database.fetchAnnotations(
                spaceID: spaceID,
                sourceID: candidate.source.id
            )
            for annotation in sourceAnnotations {
                let resolution = try await resolveStagedForRevisionMigration(
                    annotation.locator,
                    candidate: candidate,
                    coordinator: coordinator
                )
                let state: AnnotationAnchorState = resolution?.resolved == nil
                    ? .orphaned
                    : .relocated
                annotationMigrations.append(
                    AnnotationRevisionMigration(
                        annotationID: annotation.id,
                        state: state
                    )
                )
            }
            let progress = try database.fetchReadingProgress(spaceID: spaceID)
            guard let position = progress.sourcePositions[candidate.source.id] else { continue }
            let resolution = try await resolveStagedForRevisionMigration(
                position.locator,
                candidate: candidate,
                coordinator: coordinator
            )
            positionMigrations.append(
                SourcePositionRevisionMigration(
                    spaceID: spaceID,
                    sourceID: candidate.source.id,
                    resolvedLocator: resolution?.resolved
                )
            )
        }
        return SourceRevisionMigrationBatch(
            annotations: annotationMigrations,
            positions: positionMigrations
        )
    }

    private func resolveStagedForRevisionMigration(
        _ locator: Locator,
        candidate: ManagedRefreshCandidate,
        coordinator: AdapterCoordinator
    ) async throws -> LocatorResolution? {
        try Task.checkCancellation()
        do {
            return try await coordinator.resolveStaged(
                locator,
                source: candidate.source,
                snapshot: candidate.snapshot,
                managedURL: candidate.managedURL
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AdapterError {
            switch error {
            case .resourceOutsideSource,
                 .adapterNotRegistered,
                 .capabilityUnavailable,
                 .unsupportedContent,
                 .invalidLocator,
                 .locatorSourceMismatch,
                 .locatorSnapshotMismatch,
                 .locatorAdapterMismatch,
                 .unsupportedLocatorSchema,
                 .unreadableText:
                return nil
            default:
                throw error
            }
        }
    }

    private func replacePending(_ pending: PendingImport) {
        guard let index = pendingImports.firstIndex(where: { $0.id == pending.id }) else { return }
        pendingImports[index] = pending
    }

    private func removePending(id: String) {
        pendingImports.removeAll { $0.id == id }
    }
}
