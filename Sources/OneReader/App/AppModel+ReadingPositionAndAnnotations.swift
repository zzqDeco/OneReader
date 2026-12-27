import Foundation

extension AppModel {
    func openNode(_ node: ContentNode) {
        openLocator(node.locator)
    }

    func updateReadyPresentationDocument(_ document: PresentationDocument) {
        presentationState = .ready(document)
    }

    func openBilingualReading(useSelection: Bool = false) {
        guard isBilingualReadingAvailable else { return }
        inspectorTab = .translation
        isInspectorPresented = true
        guard canTranslateCurrentPresentation else { return }
        if useSelection {
            guard currentSelection != nil else { return }
            prepareBilingualReading(useSelection: true)
        } else {
            prepareBilingualReading(useSelection: false)
        }
    }

    func openProviderSettings(dismissingCompactInspector: Bool = false) {
        selectedSettingsTab = .provider
        if dismissingCompactInspector, isInspectorPresented {
            pendingSettingsAfterInspectorDismiss = true
            isInspectorPresented = false
        } else {
            pendingSettingsAfterInspectorDismiss = false
            isSettingsSheetPresented = true
        }
    }

    func deferProviderSettingsUntilCompactSheetDismisses() {
        selectedSettingsTab = .provider
        pendingSettingsAfterInspectorDismiss = true
    }

    func completeCompactInspectorDismissal() {
        guard pendingSettingsAfterInspectorDismiss else { return }
        pendingSettingsAfterInspectorDismiss = false
        isSettingsSheetPresented = true
    }

    func prepareBilingualReading(useSelection: Bool) {
        guard let spaceID = selectedSpaceID, let document = presentationDocument,
              let plan = adapterPlan else { return }
        let current = currentPositionLocator ?? document.locator
        let chapterNodes = contentNodes.filter { $0.locator.relativePath == current.relativePath }
        let prior = chapterNodes.last { ($0.locator.lineRange?.lowerBound ?? Int.max) <= (current.lineRange?.lowerBound ?? 1) }
        let anchor = useSelection ? (currentSelection?.locator ?? current) : (prior?.locator ?? current)
        let next = chapterNodes.first { ($0.locator.lineRange?.lowerBound ?? 0) > (anchor.lineRange?.lowerBound ?? Int.max) }
        bilingualReading.prepare(
            spaceID: spaceID,
            document: document,
            locator: anchor,
            nextLocator: next?.locator,
            selection: useSelection ? currentSelection : nil,
            plan: plan,
            profile: activeProvider
        )
        inspectorTab = .translation
        isInspectorPresented = true
    }

    func returnToBilingualOriginal(_ segment: TranslationSegment, prepareAnnotation: Bool = false) {
        bilingualReading.originalReaderBecameActive()
        openLocator(segment.locator)
        if prepareAnnotation {
            currentSelection = ReaderSelection(text: segment.originalText, locator: segment.locator)
            inspectorTab = .annotations
        }
    }

    func openLocator(_ locator: Locator) {
        guard let spaceID = selectedSpaceID,
              sourceIDs(in: spaceID).contains(locator.sourceID) else { return }
        let mode: RevisionDisplayMode
        if case .historicalPreview(_, let origin) = revisionDisplayMode {
            mode = .historicalPreview(snapshotID: locator.snapshotID, origin: origin)
        } else if case .syncPinned(_, let pendingSnapshotID) = revisionDisplayMode {
            mode = .syncPinned(snapshotID: locator.snapshotID, pendingSnapshotID: pendingSnapshotID)
        } else {
            mode = .live
        }
        openSource(
            locator.sourceID,
            locator: locator,
            captureOutgoingPosition: true,
            revisionMode: mode
        )
    }

    func openEvidenceCitation(_ locator: Locator) {
        // A completed answer describes this immutable revision. Stay live when it
        // matches the current snapshot; pin to historical preview when older.
        let isLatest = source(id: locator.sourceID)?.latestSnapshotID == locator.snapshotID
        let mode: RevisionDisplayMode = isLatest
            ? .live
            : .historicalPreview(snapshotID: locator.snapshotID, origin: .evidenceCitation)
        openSource(
            locator.sourceID,
            locator: locator,
            captureOutgoingPosition: true,
            revisionMode: mode
        )
    }

    func openInspectorAnnotation(_ annotation: Annotation) {
        guard isReadingWorkspaceOpen,
              let spaceID = selectedSpaceID else { return }
        inspectorAnnotationOpenTask?.cancel()
        inspectorAnnotationOpenID = UUID()
        let requestID = inspectorAnnotationOpenID
        let workspace = workspaceGeneration
        inspectorAnnotationOpenTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.inspectorAnnotationOpenID == requestID {
                    self.inspectorAnnotationOpenTask = nil
                }
            }
            do {
                let entry = try await self.notesEntry(for: annotation)
                try Task.checkCancellation()
                guard self.isReadingWorkspaceOpen,
                      self.selectedSpaceID == spaceID,
                      self.workspaceGeneration == workspace,
                      self.inspectorAnnotationOpenID == requestID,
                      let entry else { return }
                try await self.openNotesEntry(entry, origin: .workspaceAnnotation)
            } catch is CancellationError {
                return
            } catch {
                guard self.isReadingWorkspaceOpen,
                      self.selectedSpaceID == spaceID,
                      self.workspaceGeneration == workspace,
                      self.inspectorAnnotationOpenID == requestID else { return }
                self.notice = AppNotice(title: "无法打开标注", message: error.localizedDescription)
            }
        }
    }

    func exitHistoricalPreview() {
        guard let sourceID = selectedSourceID, isAnnotationPreview else { return }
        let resumeLocator = currentPositionLocator
        openSource(
            sourceID,
            locator: resumeLocator,
            captureOutgoingPosition: false,
            revisionMode: .live,
            allowLocatorFallback: true
        )
    }

    func openNotesCenter() { isNotesCenterPresented = true }

    func notesEntry(for annotation: Annotation) async throws -> NotesEntry? {
        try await database?.notesEntry(id: annotation.id)
    }

    func openNotesEntry(_ staleEntry: NotesEntry, origin: HistoricalPreviewOrigin = .notesCenter) async throws {
        notesOpenGeneration = UUID()
        let generation = notesOpenGeneration
        let workspace = workspaceGeneration
        guard let database, let coordinator,
              let entry = try await database.notesEntry(id: staleEntry.id),
              entry.annotation.sourceID == staleEntry.annotation.sourceID,
              entry.annotation.snapshotID == staleEntry.annotation.snapshotID,
              entry.sourceAvailable else {
            throw NotesError.unavailableSource
        }
        let targetSpaceID: String
        if try database.sourceIDs(in: entry.annotation.spaceID).contains(entry.annotation.sourceID) {
            targetSpaceID = entry.annotation.spaceID
        } else if let fallbackSpaceID = try database.spaceIDs(containing: entry.annotation.sourceID).first {
            targetSpaceID = fallbackSpaceID
        } else {
            throw NotesError.unavailableSource
        }
        let annotation = entry.annotation
        // Always resolve against the annotation's immutable snapshot first so
        // historical evidence is never silently relabeled against a newer edition.
        let resolution = try await coordinator.resolve(annotation.locator, against: annotation.snapshotID)
        try Task.checkCancellation()
        guard notesOpenGeneration == generation, workspaceGeneration == workspace else { throw CancellationError() }
        guard resolution.state != .orphaned, let locator = resolution.resolved else {
            throw AdapterError.invalidLocator("原快照定位失败：\(resolution.reason)。保留的摘录与笔记仍可查看。")
        }
        transitionWorkspace(to: targetSpaceID)
        selectedSpaceID = targetSpaceID
        isReadingWorkspaceOpen = true
        navigationTab = .outline
        try reloadLibraryState(preservingSelection: true)
        try loadSpaceState(spaceID: targetSpaceID)
        isNotesCenterPresented = false
        let isLatest = source(id: annotation.sourceID)?.latestSnapshotID == annotation.snapshotID
        let mode: RevisionDisplayMode = isLatest
            ? .live
            : .historicalPreview(snapshotID: annotation.snapshotID, origin: origin)
        openSource(
            annotation.sourceID,
            locator: locator,
            captureOutgoingPosition: false,
            revisionMode: mode
        )
    }

    func revealReaderNavigation(_ tab: WorkspaceNavigationTab) {
        navigationTab = tab
        readerNavigationRequestID = UUID()
    }

    func openSearchHit(_ hit: ContentSearchHit) {
        if selectedSpaceID.map({ sourceIDs(in: $0).contains(hit.sourceID) }) != true,
           let targetSpaceID = spaces.first(where: {
               sourceIDs(in: $0.id).contains(hit.sourceID)
           })?.id {
            openSpace(targetSpaceID, preferredSourceID: hit.sourceID)
        }
        openLocator(hit.locator)
    }

    func updateReadingPosition(_ locator: Locator) {
        updateReadingPosition(
            Self.inferredPositionUpdate(for: locator),
            presentationToken: currentPresentationToken
        )
    }

    func updateReadingPosition(_ update: ReadingPositionUpdate) {
        updateReadingPosition(update, presentationToken: currentPresentationToken)
    }

    func updateBilingualReadingPosition(_ locator: Locator) {
        let source = BilingualProgressMapping.sourceLocator(locator, surface: presentationDocument?.surface)
        bilingualReading.recordUserReading(source)
        updateReadingPosition(
            Self.inferredPositionUpdate(for: source),
            presentationToken: currentPresentationToken,
            fromBilingual: true
        )
    }

    func activateReadingPositionCaptureTarget(_ targetID: UUID) {
        guard activeReadingPositionCaptureTargetID != targetID else { return }
        activeReadingPositionCaptureTargetID = targetID
    }

    func isActiveReadingPositionCaptureTarget(_ targetID: UUID) -> Bool {
        activeReadingPositionCaptureTargetID == targetID
    }

    func updateReadingPosition(
        _ update: ReadingPositionUpdate,
        presentationToken: UUID,
        fromBilingual: Bool = false
    ) {
        let locator = update.locator
        if isPinnedToNonLatestSnapshot {
            guard presentationToken == contentGeneration,
                  selectedSourceID == locator.sourceID,
                  pinnedSnapshotID == locator.snapshotID else { return }
            pinnedPositionDisplayLabel = update.displayLabel
            currentPositionLocator = locator
            return
        }
        guard presentationToken == contentGeneration,
              let spaceID = selectedSpaceID,
              let source = selectedSource,
              source.id == locator.sourceID,
              source.latestSnapshotID == locator.snapshotID else { return }
        if !fromBilingual, (isBilingualReadingAvailable || bilingualReading.hasActiveSession) {
            bilingualReading.originalReaderBecameActive()
        }
        let saveID = UUID()
        pendingPositionUpdate = PendingReadingPosition(
            id: saveID,
            spaceID: spaceID,
            presentationToken: presentationToken,
            update: update
        )
        currentPositionLocator = locator
        positionSaveTask?.cancel()
        let generation = workspaceGeneration
        positionSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            guard let self,
                  generation == workspaceGeneration,
                  presentationToken == contentGeneration,
                  selectedSpaceID == spaceID,
                  selectedSourceID == locator.sourceID,
                  pendingPositionUpdate?.id == saveID else { return }
            pendingPositionUpdate = nil
            positionSaveTask = nil
            persistSourcePosition(update, spaceID: spaceID)
        }
    }

    func flushReadingPosition() {
        guard !isPinnedToNonLatestSnapshot else { return }
        flushPendingReadingPosition()
        // A hidden original surface must not overwrite genuine translated reading with its stale viewport.
        if let anchor = bilingualReading.lastReadLocator,
           anchor.sourceID == selectedSourceID,
           anchor.snapshotID == selectedSource?.latestSnapshotID { return }
        let captureContext: ReadingPositionCaptureContext? = selectedSpaceID.flatMap { spaceID in
            guard let source = selectedSource,
                  let snapshotID = source.latestSnapshotID else { return nil }
            return ReadingPositionCaptureContext(
                spaceID: spaceID,
                sourceID: source.id,
                snapshotID: snapshotID,
                presentationToken: contentGeneration,
                requestedAt: .now
            )
        }
        guard let captureContext else { return }
        let captureRequest = ReadingPositionCaptureRequest(
            targetID: activeReadingPositionCaptureTargetID,
            sourceID: captureContext.sourceID,
            snapshotID: captureContext.snapshotID
        ) { [weak self] update in
            guard let self, let update else { return }
            persistCapturedReadingPosition(update, context: captureContext)
        }
        NotificationCenter.default.post(
            name: ReadingPositionCaptureSignal.requested,
            object: captureRequest
        )
        flushPendingReadingPosition()
        if !captureRequest.isClaimed {
            captureRequest.cancelIfUnclaimed()
        }
    }

    func flushPendingReadingPosition() {
        positionSaveTask?.cancel()
        positionSaveTask = nil
        guard let pendingPositionUpdate else { return }
        self.pendingPositionUpdate = nil
        let locator = pendingPositionUpdate.update.locator
        guard pendingPositionUpdate.presentationToken == contentGeneration,
              selectedSpaceID == pendingPositionUpdate.spaceID,
              selectedSourceID == locator.sourceID,
              source(id: locator.sourceID)?.latestSnapshotID == locator.snapshotID else {
            return
        }
        persistSourcePosition(
            pendingPositionUpdate.update,
            spaceID: pendingPositionUpdate.spaceID
        )
    }

    func persistCapturedReadingPosition(
        _ update: ReadingPositionUpdate,
        context: ReadingPositionCaptureContext
    ) {
        let locator = update.locator
        guard locator.sourceID == context.sourceID,
              locator.snapshotID == context.snapshotID,
              sourceIDs(in: context.spaceID).contains(context.sourceID),
              source(id: context.sourceID)?.latestSnapshotID == context.snapshotID else {
            return
        }
        if selectedSpaceID == context.spaceID,
           selectedSourceID == context.sourceID,
           contentGeneration != context.presentationToken {
            return
        }
        if let existing = progressBySpace[context.spaceID]?
            .sourcePositions[context.sourceID],
           existing.updatedAt > context.requestedAt {
            return
        }
        let position = SourcePosition(
            sourceID: context.sourceID,
            locator: locator,
            updatedAt: .now,
            progressFraction: update.progressFraction,
            granularity: update.granularity,
            displayLabel: update.displayLabel
        )
        persistSourcePosition(position, spaceID: context.spaceID)
        if selectedSpaceID == context.spaceID,
           selectedSourceID == context.sourceID,
           contentGeneration == context.presentationToken {
            currentPositionLocator = locator
        }
    }

    func recordPositionAndHistory(locator: Locator) {
        guard let database, let spaceID = selectedSpaceID else { return }
        currentPositionLocator = locator
        guard !isPinnedToNonLatestSnapshot else { return }
        let existing = currentProgress.sourcePositions[locator.sourceID]
        if var existing, existing.locator == locator {
            existing.updatedAt = .now
            persistSourcePosition(existing, spaceID: spaceID)
        } else {
            persistSourcePosition(
                Self.inferredPositionUpdate(for: locator),
                spaceID: spaceID
            )
        }
        let entry = ReadingHistoryEntry(
            spaceID: spaceID,
            sourceID: locator.sourceID,
            snapshotID: locator.snapshotID,
            locator: locator
        )
        do {
            try database.recordReadingHistory(entry)
            history = try database.fetchReadingHistory(spaceID: spaceID, limit: 100)
        } catch {
            // A failed history write must never make the current presentation unreadable.
        }
    }

    private func persistSourcePosition(_ update: ReadingPositionUpdate, spaceID: String) {
        let locator = update.locator
        persistSourcePosition(
            SourcePosition(
                sourceID: locator.sourceID,
                locator: locator,
                updatedAt: .now,
                progressFraction: update.progressFraction,
                granularity: update.granularity,
                displayLabel: update.displayLabel
            ),
            spaceID: spaceID
        )
    }

    private func persistSourcePosition(_ position: SourcePosition, spaceID: String) {
        guard let database else { return }
        var progress = progressBySpace[spaceID] ?? .empty
        progress.sourcePositions[position.sourceID] = position
        progress.lastActiveAt = .now
        do {
            try database.saveReadingProgress(progress, spaceID: spaceID)
            let isolatesPDFPosition = selectedSpaceID == spaceID
                && isolatesPDFPositionUpdates(for: position.locator)
            setReadingProgress(progress, for: spaceID, publishesGlobally: !isolatesPDFPosition)
        } catch {
            if selectedSpaceID == spaceID, selectedSourceID == position.sourceID {
                let saved = currentProgress.sourcePositions[position.sourceID]
                readingPositionDisplayState.update(saved.map {
                    $0.displayLabel ?? Self.positionDescription(for: $0.locator)
                })
            }
            notice = AppNotice(title: "无法保存阅读位置", message: error.localizedDescription)
        }
    }

    func refreshReadingPositionDisplay() {
        let hasLivePosition = currentPositionLocator != nil
        readingPositionDisplayState.update(hasLivePosition ? currentPositionDescription : nil)
        readingPositionDisplayState.updateDurablePosition(
            hasLivePosition ? selectedSourceID.flatMap { currentProgress.sourcePositions[$0] } : nil
        )
    }

    private var activeReadingLocator: Locator? {
        currentPositionLocator ?? presentationDocument?.locator
    }

    func selectPreviousNode() {
        let nodes = ReaderContentNavigation.readableNodes(from: contentNodes)
        guard let locator = activeReadingLocator,
              let index = ReaderContentNavigation.index(of: locator, in: nodes),
              index > 0 else { return }
        openNode(nodes[index - 1])
    }

    func selectNextNode() {
        let nodes = ReaderContentNavigation.readableNodes(from: contentNodes)
        guard let locator = activeReadingLocator,
              let index = ReaderContentNavigation.index(of: locator, in: nodes),
              index + 1 < nodes.count else { return }
        openNode(nodes[index + 1])
    }

    var canSelectPreviousNode: Bool {
        ReaderContentNavigation.availability(
            at: activeReadingLocator,
            in: contentNodes
        ).previous
    }

    var canSelectNextNode: Bool {
        ReaderContentNavigation.availability(
            at: activeReadingLocator,
            in: contentNodes
        ).next
    }

    func addBookmark() {
        saveAnnotation(kind: .bookmark, selectedText: nil, note: nil)
    }

    func addHighlight(color: HighlightColor? = nil) {
        guard let selection = currentSelection,
              !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let color {
            preferences.defaultHighlightColor = color
        }
        saveAnnotation(
            kind: .highlight,
            locator: selection.locator,
            selectedText: selection.text,
            note: nil,
            color: (color ?? preferences.defaultHighlightColor).rawValue
        )
    }

    func updateAnnotationColor(_ annotationID: String, color: HighlightColor) {
        guard let database,
              var target = annotations.first(where: { $0.id == annotationID }) else { return }
        target.color = color.rawValue
        target.updatedAt = .now
        preferences.defaultHighlightColor = color
        do {
            try database.saveAnnotation(target)
            loadAnnotations()
            notesCenter?.invalidate()
        } catch {
            notice = AppNotice(title: "无法更新高亮颜色", message: error.localizedDescription)
        }
    }

    func clearActiveSelection() {
        currentSelection = nil
        activeHighlightID = nil
        clearSelectionRequestID = UUID()
    }

    func cancelPendingAnnotationEditorLoad() {
        annotationEditorLoadTask?.cancel()
        annotationEditorLoadTask = nil
        annotationEditorGeneration = UUID()
        editingAnnotationEntry = nil
    }

    func beginEditingAnnotation(_ annotation: Annotation) {
        guard isReadingWorkspaceOpen,
              let spaceID = selectedSpaceID,
              let sourceID = selectedSourceID,
              annotation.sourceID == sourceID else { return }
        annotationEditorLoadTask?.cancel()
        annotationEditorGeneration = UUID()
        let editGeneration = annotationEditorGeneration
        let workspace = workspaceGeneration
        let presentation = contentGeneration
        annotationEditorLoadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.annotationEditorGeneration == editGeneration {
                    self.annotationEditorLoadTask = nil
                }
            }
            do {
                let entry = try await self.notesEntry(for: annotation)
                try Task.checkCancellation()
                guard self.isReadingWorkspaceOpen,
                      self.selectedSpaceID == spaceID,
                      self.selectedSourceID == sourceID,
                      self.workspaceGeneration == workspace,
                      self.contentGeneration == presentation,
                      self.annotationEditorGeneration == editGeneration else { return }
                self.editingAnnotationEntry = entry
            } catch is CancellationError {
                return
            } catch {
                guard self.isReadingWorkspaceOpen,
                      self.selectedSpaceID == spaceID,
                      self.selectedSourceID == sourceID,
                      self.workspaceGeneration == workspace,
                      self.contentGeneration == presentation,
                      self.annotationEditorGeneration == editGeneration else { return }
                self.notice = AppNotice(title: "无法读取标注", message: error.localizedDescription)
            }
        }
    }

    func zoomInReader() {
        guard isReadingWorkspaceOpen else { return }
        if presentationDocument?.surface == .pdfKit {
            externalPDFZoomRequest = PDFZoomRequest(action: .zoomIn)
        } else {
            preferences.fontSize = min(30, preferences.fontSize + 1)
        }
    }

    func zoomOutReader() {
        guard isReadingWorkspaceOpen else { return }
        if presentationDocument?.surface == .pdfKit {
            externalPDFZoomRequest = PDFZoomRequest(action: .zoomOut)
        } else {
            preferences.fontSize = max(12, preferences.fontSize - 1)
        }
    }

    func resetReaderZoom() {
        guard isReadingWorkspaceOpen else { return }
        if presentationDocument?.surface == .pdfKit {
            externalPDFZoomRequest = PDFZoomRequest(action: .fitWidth)
        } else {
            preferences.fontSize = 17
        }
    }

    func addNote(_ text: String) {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        saveAnnotation(
            kind: .note,
            locator: currentSelection?.locator ?? currentPositionLocator,
            selectedText: currentSelection?.text,
            note: normalized
        )
    }

    func deleteAnnotation(_ annotation: Annotation) {
        guard let database else { return }
        Task {
            do {
                try await database.deleteNotes([annotation.id: annotation.updatedAt])
                loadAnnotations()
                notesCenter?.invalidate()
            } catch {
                notice = AppNotice(title: "无法删除标注", message: error.localizedDescription)
            }
        }
    }

    func saveAnnotation(
        kind: AnnotationKind,
        locator explicitLocator: Locator? = nil,
        selectedText: String?,
        note: String?,
        color explicitColor: String? = nil
    ) {
        guard let database,
              let spaceID = selectedSpaceID,
              let source = selectedSource,
              let snapshot = selectedSnapshot,
              let document = presentationDocument else { return }
        let locator: Locator
        if let explicitLocator {
            locator = explicitLocator
        } else if document.surface == .quickLook {
            locator = Locator(
                sourceID: source.id,
                snapshotID: snapshot.id,
                adapterID: document.locator.adapterID,
                payload: [:],
                structuralPath: nil,
                textQuote: nil,
                fingerprint: snapshot.digest
            )
        } else {
            locator = currentPositionLocator ?? document.locator
        }
        let resolvedColor: String? = kind == .highlight
            ? (explicitColor ?? preferences.defaultHighlightColor.rawValue)
            : nil
        let annotation = Annotation(
            id: UUID().uuidString.lowercased(),
            spaceID: spaceID,
            sourceID: source.id,
            snapshotID: snapshot.id,
            kind: kind,
            locator: locator,
            anchorState: .current,
            selectedText: selectedText,
            note: note,
            color: resolvedColor,
            createdAt: .now,
            updatedAt: .now
        )
        do {
            try database.saveAnnotation(annotation)
            loadAnnotations()
            notesCenter?.invalidate()
            if kind == .note {
                inspectorTab = .annotations
                isInspectorPresented = true
            }
        } catch {
            notice = AppNotice(title: "无法保存标注", message: error.localizedDescription)
        }
    }

    func loadAnnotations() {
        guard let database, let spaceID = selectedSpaceID else {
            annotations = []
            return
        }
        do {
            annotations = try database.fetchAnnotations(spaceID: spaceID)
        } catch {
            notice = AppNotice(title: "无法读取标注", message: error.localizedDescription)
        }
    }

    func isExclusiveSingleSource(_ sourceID: String, in spaceID: String) -> Bool {
        guard sourceIDs(in: spaceID) == [sourceID] else { return false }
        if let database, let containing = try? database.spaceIDs(containing: sourceID) {
            return containing == [spaceID]
        }
        var containingCount = 0
        for candidate in spaces where sourceIDs(in: candidate.id).contains(sourceID) {
            containingCount += 1
            if containingCount > 1 { return false }
        }
        return containingCount == 1
    }

    func isSpaceEffectivelyFavorite(_ spaceID: String) -> Bool {
        guard let space = spaces.first(where: { $0.id == spaceID }) else { return false }
        if space.isFavorite { return true }
        let ids = sourceIDs(in: spaceID)
        if ids.count == 1,
           let soleID = ids.first,
           isExclusiveSingleSource(soleID, in: spaceID),
           source(id: soleID)?.isFavorite == true {
            return true
        }
        return false
    }

    func toggleSpaceFavorite(_ spaceID: String) {
        guard spaces.contains(where: { $0.id == spaceID }), let database else { return }
        let ids = sourceIDs(in: spaceID)
        let nextFavorite = !isSpaceEffectivelyFavorite(spaceID)
        do {
            try database.updateSpace(id: spaceID, isFavorite: nextFavorite)
            if ids.count == 1,
               let soleSourceID = ids.first,
               try database.spaceIDs(containing: soleSourceID) == [spaceID] {
                try database.updateSourceFavorite(id: soleSourceID, isFavorite: nextFavorite)
            }
            try reloadLibraryState(preservingSelection: true)
        } catch {
            notice = AppNotice(title: "无法更新收藏", message: error.localizedDescription)
        }
    }

    func toggleSourceFavorite(_ sourceID: String) {
        guard let source = source(id: sourceID), let database else { return }
        let nextFavorite = !source.isFavorite
        do {
            try database.updateSourceFavorite(id: sourceID, isFavorite: nextFavorite)
            let containingSpaces = try database.spaceIDs(containing: sourceID)
            if containingSpaces.count == 1,
               let soleSpaceID = containingSpaces.first,
               sourceIDs(in: soleSpaceID) == [sourceID] {
                try database.updateSpace(id: soleSpaceID, isFavorite: nextFavorite)
            }
            try reloadLibraryState(preservingSelection: true)
        } catch {
            notice = AppNotice(title: "无法更新收藏", message: error.localizedDescription)
        }
    }

    static func inferredPositionUpdate(for locator: Locator) -> ReadingPositionUpdate {
        if let pageIndex = locator.payload["pageIndex"].flatMap(Int.init) {
            return ReadingPositionUpdate(
                locator: locator,
                granularity: .page,
                displayLabel: ReadingPositionUpdate.label(
                    for: locator,
                    detail: "第 \(pageIndex + 1) 页"
                )
            )
        }
        if let line = locator.payload["startLine"].flatMap(Int.init) {
            return ReadingPositionUpdate(
                locator: locator,
                granularity: .text,
                displayLabel: ReadingPositionUpdate.label(
                    for: locator,
                    detail: "第 \(line) 行"
                )
            )
        }
        if locator.payload["domPath"] != nil || locator.payload["scrollFraction"] != nil {
            let fraction = locator.payload["scrollFraction"].flatMap(Double.init)
            let detail = fraction.map { "阅读到 \(Int(min(max($0, 0), 1) * 100))%" }
                ?? "网页位置"
            return ReadingPositionUpdate(
                locator: locator,
                progressFraction: fraction,
                granularity: .dom,
                displayLabel: ReadingPositionUpdate.label(for: locator, detail: detail)
            )
        }
        let detail = locator.adapterID == QuickLookAdapter.id
            ? "已打开（系统预览仅支持来源级位置）"
            : "已打开"
        return ReadingPositionUpdate(
            locator: locator,
            granularity: .document,
            displayLabel: ReadingPositionUpdate.label(for: locator, detail: detail)
        )
    }

    static func positionDescription(for locator: Locator) -> String {
        inferredPositionUpdate(for: locator).displayLabel ?? "已记录"
    }
}
