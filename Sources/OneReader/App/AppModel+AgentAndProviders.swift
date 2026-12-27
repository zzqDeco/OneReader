import Foundation

extension AppModel {
    func selectReadingUnit(_ unitID: String) {
        guard let graph = currentGraph,
              let unit = graph.units.first(where: { $0.id == unitID }),
              let locator = unit.fragments.first?.locator else { return }
        updateProgress { progress in
            progress.currentUnitID = unitID
            progress.currentPlanStepID = unitID
            if progress.state(for: unitID) == .unseen {
                progress.units[unitID] = UnitProgress(
                    unitID: unitID,
                    state: .reading,
                    fraction: 0.05,
                    updatedAt: .now
                )
            }
        }
        openLocator(locator)
    }

    func markReadingUnitComplete(_ unitID: String) {
        updateProgress { progress in
            progress.units[unitID] = UnitProgress(
                unitID: unitID,
                state: .completed,
                fraction: 1,
                updatedAt: .now
            )
            progress.currentPlanStepID = unitID
        }
    }

    func adoptPendingReadingPlan() {
        guard let database,
              let spaceID = selectedSpaceID,
              let graph = pendingGraphsBySpace[spaceID],
              let plan = pendingPlansBySpace[spaceID],
              graph.id == plan.graphID,
              graph.version == plan.graphVersion else { return }
        var progress = progressBySpace[spaceID] ?? .empty
        let validUnitIDs = Set(graph.units.map(\.id))
        progress.units = progress.units.filter { validUnitIDs.contains($0.key) }
        if progress.currentUnitID.map({ !validUnitIDs.contains($0) }) == true {
            progress.currentUnitID = nil
        }
        if progress.currentPlanStepID.map({ !validUnitIDs.contains($0) }) != false {
            progress.currentPlanStepID = plan.orderedUnitIDs.first
        }
        progress.graphVersion = graph.version
        if let goal = ReadingGoal(rawValue: plan.goal) {
            progress.activeGoal = goal
        }
        progress.lastActiveAt = .now
        do {
            try database.saveReadingProgress(progress, spaceID: spaceID)
            setReadingProgress(progress, for: spaceID)
            graphsBySpace[spaceID] = graph
            plansBySpace[spaceID] = plan
            pendingGraphsBySpace[spaceID] = nil
            pendingPlansBySpace[spaceID] = nil
        } catch {
            notice = AppNotice(title: "无法切换阅读路线", message: error.localizedDescription)
        }
    }

    func launchAgentPipeline() {
        guard spaceSupportsAgentEvidence else {
            notice = AppNotice(
                title: "当前空间没有可引用正文",
                message: "系统预览材料只支持整份材料的书签和笔记，暂时不能生成阅读结构。"
            )
            return
        }
        guard activeProvider != nil else {
            inspectorTab = .activity
            isInspectorPresented = true
            notice = AppNotice(
                title: "尚未配置模型",
                message: "基础阅读不需要模型；若要生成阅读结构与路线，请先在设置中配置并测试模型服务。"
            )
            return
        }
        agentTask?.cancel()
        guard let spaceID = selectedSpaceID else { return }
        let generation = workspaceGeneration
        agentTask = Task { [weak self] in
            await self?.executeIntentAgentPipeline(
                spaceID: spaceID,
                generation: generation,
                goal: nil,
                skipHighConfidenceRouting: nil
            )
        }
    }

    func askAgent(_ question: String) {
        let normalized = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, let spaceID = selectedSpaceID else { return }
        guard spaceSupportsAgentEvidence else {
            notice = AppNotice(
                title: "当前空间不支持证据问答",
                message: "至少需要一份能够读取正文并保存精确位置的材料。"
            )
            return
        }
        guard activeProvider != nil else {
            notice = AppNotice(title: "尚未配置模型", message: "请先在设置中配置模型服务。")
            return
        }
        evidenceAnswer = nil
        agentTask?.cancel()
        agentTask = Task { [weak self] in
            _ = await self?.runAgentTask(
                .answerWithEvidence,
                spaceID: spaceID,
                question: normalized
            )
        }
    }

    func askAboutCurrentSelection(_ promptPrefix: String = "请结合这段原文解释其核心含义与上下文论据：") {
        guard let selection = currentSelection else { return }
        let quote = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty else { return }
        inspectorTab = .ask
        isInspectorPresented = true
        let prefix = promptPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = prefix.isEmpty ? "「\(quote)」" : "\(prefix)\n「\(quote)」"
        askAgent(question)
    }

    func cancelAgentRun() {
        let runID = activeAgentRunID ?? agentRuns.first {
            $0.state == .queued || $0.state == .running
        }?.id
        let spaceID = activeAgentRunSpaceID ?? selectedSpaceID
        agentTask?.cancel()
        guard let runtime = agentRuntime, let spaceID, let runID else { return }
        Task {
            if let session = try? await runtime.session(forSpaceID: spaceID) {
                await session.cancel(runID: runID)
            }
            loadAgentActivity(spaceID: spaceID)
        }
    }

    func confirmWaitingAgentRun() {
        guard let run = waitingAgentRun,
              let database,
              let runtime = agentRuntime,
              let attentionKind = waitingAgentAttentionKind,
              let request = try? database.request(forRunID: run.id) else { return }
        let generation = workspaceGeneration
        agentTask?.cancel()
        agentTask = Task { [weak self] in
            guard let self else { return }
            do {
                let session = try await runtime.session(forSpaceID: run.spaceID)
                let resumedState: AgentRunState
                switch attentionKind {
                case .disclosure:
                    try database.acknowledgeRemoteDisclosure(runID: run.id)
                    let handle = try await session.resume(runID: run.id)
                    await consume(
                        handle: handle,
                        spaceID: run.spaceID,
                        generation: generation
                    )
                    resumedState = try database.agentRunState(runID: handle.runID) ?? .failed
                case .adapterCandidate:
                    _ = try await session.confirmAdapterCandidate(runID: run.id)
                    loadAgentActivity(spaceID: run.spaceID)
                    if selectedSpaceID == run.spaceID, let selectedSourceID {
                        openSource(selectedSourceID)
                    }
                    resumedState = .completed
                case .interrupted:
                    let handle = try await session.resume(runID: run.id)
                    await consume(
                        handle: handle,
                        spaceID: run.spaceID,
                        generation: generation
                    )
                    resumedState = try database.agentRunState(runID: handle.runID) ?? .failed
                }
                guard selectedSpaceID == run.spaceID,
                      workspaceGeneration == generation,
                      resumedState == .completed else { return }
                startIndexingAdapterPlan(for: request, spaceID: run.spaceID)
                await continueAgentPipeline(
                    after: request,
                    spaceID: run.spaceID,
                    generation: generation
                )
            } catch {
                if selectedSpaceID == run.spaceID {
                    notice = AppNotice(title: "无法继续阅读辅助任务", message: error.localizedDescription)
                }
            }
        }
    }

    func dismissWaitingAgentRun() {
        guard let run = waitingAgentRun,
              waitingAgentAttentionKind == .adapterCandidate,
              let database,
              let request = try? database.request(forRunID: run.id),
              let runtime = agentRuntime else { return }
        let generation = workspaceGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let session = try await runtime.session(forSpaceID: run.spaceID)
                try await session.dismissAdapterCandidate(runID: run.id)
                loadAgentActivity(spaceID: run.spaceID)
                await continueAgentPipeline(
                    after: request,
                    spaceID: run.spaceID,
                    generation: generation
                )
            } catch {
                if selectedSpaceID == run.spaceID {
                    notice = AppNotice(title: "无法保留基础方案", message: error.localizedDescription)
                }
            }
        }
    }

    func abandonInterruptedAgentRun() {
        guard let run = waitingAgentRun,
              waitingAgentAttentionKind == .interrupted,
              let runtime = agentRuntime else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let session = try await runtime.session(forSpaceID: run.spaceID)
                try await session.abandon(runID: run.id)
                loadAgentActivity(spaceID: run.spaceID)
            } catch {
                if selectedSpaceID == run.spaceID {
                    notice = AppNotice(title: "无法放弃阅读辅助任务", message: error.localizedDescription)
                }
            }
        }
    }

    func saveProviderProfile(_ profile: ProviderProfile, secret: String?) {
        guard let database else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                var revised = profile
                if let secret,
                   !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    revised.keychainReference = try await secretStore.save(
                        secret: secret,
                        reference: profile.keychainReference
                    )
                }
                if revised.kind.requiresSecret, revised.keychainReference == nil {
                    throw ReadingAgentError.secretMissing
                }
                try database.saveProviderProfile(revised)
                providerProfiles = try database.fetchProviderProfiles()
                refreshSelectedAgentActivityAfterProviderMutation()
            } catch {
                notice = AppNotice(title: "无法保存模型服务", message: error.localizedDescription)
            }
        }
    }

    func deleteProviderProfile(_ profileID: String) {
        guard let database else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let keychainReference = try database.deleteProviderProfile(id: profileID)
                if let keychainReference {
                    try? await secretStore.delete(reference: keychainReference)
                }
                if providerTestResult?.profileID == profileID {
                    providerTestResult = nil
                }
                if providerTestInFlightID == profileID {
                    providerTestInFlightID = nil
                }
                providerProfiles = try database.fetchProviderProfiles()
                refreshSelectedAgentActivityAfterProviderMutation()
            } catch {
                notice = AppNotice(title: "无法删除模型服务", message: error.localizedDescription)
            }
        }
    }

    func testProvider(_ profile: ProviderProfile, secret: String?) {
        guard let database else { return }
        providerTestInFlightID = profile.id
        providerTestResult = nil
        Task { [weak self] in
            guard let self else { return }
            let hasUnsavedSecret = secret?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty == false
            var effectiveSecret = secret
            if effectiveSecret?.isEmpty != false,
               let reference = profile.keychainReference {
                effectiveSecret = try? await secretStore.secret(for: reference)
            }
            let tester = ProviderConnectionTester(database: database)
            let savedProfile = (try? database.fetchProviderProfiles())?
                .first(where: { $0.id == profile.id })
            let shouldPersist = ProviderConnectionTester.shouldPersistResult(
                draft: profile,
                saved: savedProfile,
                hasUnsavedSecret: hasUnsavedSecret
            )
            let result = await tester.test(
                profile: profile,
                secret: effectiveSecret,
                persistResult: shouldPersist
            )
            providerTestResult = result
            providerTestInFlightID = nil
            providerProfiles = (try? database.fetchProviderProfiles()) ?? providerProfiles
            refreshSelectedAgentActivityAfterProviderMutation()
        }
    }

    func setProviderOverride(_ profileID: String?) {
        guard let database, let spaceID = selectedSpaceID else { return }
        do {
            try database.setProviderOverride(profileID: profileID, forSpaceID: spaceID)
            refreshSelectedAgentActivityAfterProviderMutation(affecting: spaceID)
        } catch {
            notice = AppNotice(title: "无法切换模型服务", message: error.localizedDescription)
        }
    }

    func updateProgress(_ mutation: (inout ReadingProgress) -> Void) {
        guard let database, let spaceID = selectedSpaceID else { return }
        var progress = progressBySpace[spaceID] ?? .empty
        mutation(&progress)
        progress.lastActiveAt = .now
        do {
            try database.saveReadingProgress(progress, spaceID: spaceID)
            setReadingProgress(progress, for: spaceID)
        } catch {
            notice = AppNotice(title: "无法保存阅读进度", message: error.localizedDescription)
        }
    }

    func executeAgentPipelineAfterScout(
        spaceID: String,
        generation: UUID,
        goal: String? = nil,
        skipHighConfidenceRouting: Bool? = nil
    ) async {
        guard await runAgentTask(
            .materializeGraph,
            spaceID: spaceID,
            pipeline: .readingStructure,
            goal: goal,
            skipHighConfidenceRouting: skipHighConfidenceRouting,
            generation: generation
        ) == .completed else { return }
        await executeAgentPipelineAfterMaterialize(
            spaceID: spaceID,
            generation: generation,
            goal: goal ?? ReadingGoal.systematic.rawValue,
            skipHighConfidenceRouting: skipHighConfidenceRouting
        )
    }

    func executeAgentPipelineAfterMaterialize(
        spaceID: String,
        generation: UUID,
        goal: String = "systematic",
        skipHighConfidenceRouting: Bool? = nil
    ) async {
        _ = await runAgentTask(
            .projectRoute,
            spaceID: spaceID,
            pipeline: .readingStructure,
            goal: goal,
            skipHighConfidenceRouting: skipHighConfidenceRouting,
            generation: generation
        )
    }

    private func continueAgentPipeline(
        after request: AgentRunRequest,
        spaceID: String,
        generation: UUID
    ) async {
        guard request.pipeline == .readingStructure else { return }
        switch request.task {
        case .routeAdapters:
            await executeIntentAgentPipeline(
                spaceID: spaceID,
                generation: generation,
                goal: request.goal,
                skipHighConfidenceRouting: request.skipHighConfidenceRouting ?? (request.goal != nil ? true : nil),
                routingAfterSourceID: request.targetSourceID
            )
        case .scoutSpace:
            await executeAgentPipelineAfterScout(
                spaceID: spaceID,
                generation: generation,
                goal: request.goal,
                skipHighConfidenceRouting: request.skipHighConfidenceRouting
            )
        case .materializeGraph:
            await executeAgentPipelineAfterMaterialize(
                spaceID: spaceID,
                generation: generation,
                goal: request.goal ?? ReadingGoal.systematic.rawValue,
                skipHighConfidenceRouting: request.skipHighConfidenceRouting
            )
        case .projectRoute, .answerWithEvidence, .translateFragments:
            return
        }
    }

    func runAgentTask(
        _ kind: AgentTaskKind,
        spaceID: String,
        pipeline: AgentPipelineKind? = nil,
        goal: String? = nil,
        skipHighConfidenceRouting: Bool? = nil,
        question: String? = nil,
        targetSourceID: String? = nil,
        targetSnapshotID: String? = nil,
        generation: UUID? = nil
    ) async -> AgentRunState? {
        guard let database, let runtime = agentRuntime else { return nil }
        let uiGeneration = generation ?? workspaceGeneration
        guard selectedSpaceID == spaceID,
              workspaceGeneration == uiGeneration else { return .cancelled }
        do {
            let manifest = try database.currentSnapshotManifest(spaceID: spaceID)
            let request = AgentRunRequest(
                spaceID: spaceID,
                task: kind,
                pipeline: pipeline,
                goal: goal,
                skipHighConfidenceRouting: skipHighConfidenceRouting,
                question: question,
                targetSourceID: targetSourceID,
                targetSnapshotID: targetSnapshotID,
                expectedSnapshotIDs: Set(manifest.values),
                snapshotManifest: manifest
            )
            let session = try await runtime.session(forSpaceID: spaceID)
            let handle = try await session.start(request)
            await consume(handle: handle, spaceID: spaceID, generation: uiGeneration)
            let state = try database.agentRunState(runID: handle.runID)
            if state == .completed {
                startIndexingAdapterPlan(for: request, spaceID: spaceID)
            }
            return state
        } catch is CancellationError {
            return .cancelled
        } catch {
            if selectedSpaceID == spaceID, workspaceGeneration == uiGeneration {
                loadAgentActivity(spaceID: spaceID)
            }
            if !(error is ReadingAgentError),
               selectedSpaceID == spaceID,
               workspaceGeneration == uiGeneration {
                notice = AppNotice(title: "阅读辅助任务失败", message: error.localizedDescription)
            }
            return nil
        }
    }

    func consume(
        handle: AgentRunHandle,
        spaceID: String,
        generation: UUID
    ) async {
        activeAgentRunID = handle.runID
        activeAgentRunSpaceID = spaceID
        defer {
            if activeAgentRunID == handle.runID {
                activeAgentRunID = nil
                activeAgentRunSpaceID = nil
            }
        }
        do {
            for try await _ in handle.events {
                if selectedSpaceID == spaceID, workspaceGeneration == generation {
                    loadAgentActivity(spaceID: spaceID)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if selectedSpaceID == spaceID, workspaceGeneration == generation {
                loadAgentActivity(spaceID: spaceID)
            }
        }
        guard let database else { return }
        guard selectedSpaceID == spaceID,
              workspaceGeneration == generation else { return }
        if let output = try? database.agentOutput(runID: handle.runID)?.output,
           case .evidenceAnswer(let answer) = output {
            evidenceAnswer = answer
            loadEvidenceQAHistory(spaceID: spaceID)
            inspectorTab = .ask
            isInspectorPresented = true
        }
        try? refreshReadingStructureState(spaceID: spaceID)
        loadAgentActivity(spaceID: spaceID)
    }

    func loadEvidenceQAHistory(spaceID: String) {
        guard let database else {
            evidenceQAHistory = []
            return
        }
        let runs = (try? database.fetchAgentRuns(spaceID: spaceID)) ?? []
        var items: [CompletedEvidenceQA] = []
        for run in runs where run.task == .answerWithEvidence && run.state == .completed {
            guard let request = try? database.request(forRunID: run.id),
                  let question = request.question?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !question.isEmpty,
                  let record = try? database.agentOutput(runID: run.id),
                  case .evidenceAnswer(let answer) = record.output else { continue }
            items.append(
                CompletedEvidenceQA(
                    id: run.id,
                    runID: run.id,
                    spaceID: spaceID,
                    question: question,
                    answer: answer,
                    createdAt: run.finishedAt ?? run.createdAt
                )
            )
        }
        if selectedSpaceID == spaceID {
            evidenceQAHistory = items
            if evidenceAnswer == nil {
                evidenceAnswer = items.first?.answer
            }
        }
    }

    func appendActivity(
        spaceID: String,
        phase: String,
        message: String,
        state: ReaderActivityItem.State
    ) {
        deterministicActivityBySpace[spaceID, default: []].append(
            ReaderActivityItem(phase: phase, message: message, state: state)
        )
        if selectedSpaceID == spaceID { loadAgentActivity(spaceID: spaceID) }
    }

    func appendActivityForSource(
        sourceID: String,
        phase: String,
        message: String,
        state: ReaderActivityItem.State
    ) {
        guard let database else { return }
        let spaceIDs = (try? database.spaceIDs(containing: sourceID)) ?? []
        for spaceID in spaceIDs {
            appendActivity(
                spaceID: spaceID,
                phase: phase,
                message: message,
                state: state
            )
        }
    }

    func capabilityAvailable(
        _ capability: AdapterCapability,
        in spaceID: String
    ) -> Bool {
        guard let database else { return false }
        return sourceIDs(in: spaceID).contains { sourceID in
            guard let snapshotID = source(id: sourceID)?.latestSnapshotID else { return false }
            if selectedSourceID == sourceID,
               adapterPlan?.snapshotID == snapshotID {
                return adapterPlan?.capabilityRoutes[capability] != nil
            }
            return (try? database.fetchAdapterPlan(snapshotID: snapshotID))?
                .capabilityRoutes[capability] != nil
        }
    }

    func loadAgentActivity(spaceID: String) {
        guard let database else { return }
        let runs = (try? database.fetchAgentRuns(spaceID: spaceID)) ?? []
        var mapped = deterministicActivityBySpace[spaceID] ?? []
        for run in runs.reversed() {
            let events = (try? database.fetchAgentEvents(runID: run.id)) ?? []
            mapped.append(contentsOf: events.map { event in
                ReaderActivityItem(
                    id: event.id,
                    phase: event.phase,
                    message: event.message,
                    state: Self.activityState(for: event.kind),
                    date: event.createdAt,
                    metadata: event.metadata
                )
            })
        }
        guard selectedSpaceID == spaceID else { return }
        agentRuns = runs
        activity = mapped.sorted { $0.date < $1.date }
    }

    func refreshSelectedAgentActivityAfterProviderMutation(
        affecting spaceID: String? = nil
    ) {
        if let activeRunID = activeAgentRunID,
           (spaceID == nil || activeAgentRunSpaceID == spaceID),
           let state = try? database?.agentRunState(runID: activeRunID),
           state != .queued && state != .running {
            agentTask?.cancel()
        }
        if let selectedSpaceID, spaceID == nil || spaceID == selectedSpaceID {
            loadAgentActivity(spaceID: selectedSpaceID)
        }
        if spaceID == nil || spaceID == selectedSpaceID,
           isBilingualReadingAvailable || bilingualReading.hasActiveSession {
            bilingualReading.providerDidChange(activeProvider)
        }
    }

    func refreshReadingStructureState(spaceID: String) throws {
        guard let database else { return }
        var progress: ReadingProgress
        if let cached = progressBySpace[spaceID] {
            progress = cached
        } else {
            progress = try database.fetchReadingProgress(spaceID: spaceID)
        }
        let latestPlan = try database.latestReadingPlan(spaceID: spaceID)
        let latestGraph = try latestPlan.flatMap { try database.readingGraph(id: $0.graphID) }

        if let activeVersion = progress.graphVersion,
           let activeGraph = try database.readingGraph(
                spaceID: spaceID,
                version: activeVersion
            ),
           let activePlan = try database.readingPlan(
                spaceID: spaceID,
                graphVersion: activeVersion
            ) {
            graphsBySpace[spaceID] = activeGraph
            plansBySpace[spaceID] = activePlan
            if let latestPlan,
               let latestGraph,
               latestPlan.graphVersion == latestGraph.version,
               latestGraph.version != activeVersion {
                pendingGraphsBySpace[spaceID] = latestGraph
                pendingPlansBySpace[spaceID] = latestPlan
            } else {
                pendingGraphsBySpace[spaceID] = nil
                pendingPlansBySpace[spaceID] = nil
            }
            return
        }

        guard let latestPlan,
              let latestGraph,
              latestPlan.graphVersion == latestGraph.version else {
            graphsBySpace[spaceID] = nil
            plansBySpace[spaceID] = nil
            pendingGraphsBySpace[spaceID] = nil
            pendingPlansBySpace[spaceID] = nil
            return
        }
        progress.graphVersion = latestGraph.version
        if let goal = ReadingGoal(rawValue: latestPlan.goal) {
            progress.activeGoal = goal
        }
        progress.lastActiveAt = .now
        try database.saveReadingProgress(progress, spaceID: spaceID)
        setReadingProgress(progress, for: spaceID)
        graphsBySpace[spaceID] = latestGraph
        plansBySpace[spaceID] = latestPlan
        pendingGraphsBySpace[spaceID] = nil
        pendingPlansBySpace[spaceID] = nil
    }

    private static func activityState(for kind: AgentEventKind) -> ReaderActivityItem.State {
        switch kind {
        case .queued: .pending
        case .phase, .modelRound, .toolStarted: .running
        case .toolFinished, .artifactCreated, .validation, .completed: .completed
        case .waitingForUser, .cancelled, .interrupted: .attention
        case .failed: .failed
        }
    }
}
