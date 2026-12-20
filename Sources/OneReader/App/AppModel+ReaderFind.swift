import Foundation
import PDFKit
import SwiftSoup

extension AppModel {
    private static let readerFindLimit = 500

    func presentReaderFind() {
        guard isReadingWorkspaceOpen, canSearchCurrentPresentation else { return }
        isReaderFindPresented = true
        readerFindFocusToken = UUID()
        if !readerFindQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           readerFindMatches.isEmpty {
            performReaderFind()
        }
    }

    func dismissReaderFind() {
        readerFindTask?.cancel()
        readerFindTask = nil
        readerFindGeneration = UUID()
        readerFindLastExecutedQuery = ""
        isReaderFindPresented = false
        readerFindMatches = []
        readerFindCurrentIndex = 0
        isReaderFindSearching = false
    }

    func resetReaderFindResults() {
        readerFindTask?.cancel()
        readerFindTask = nil
        readerFindGeneration = UUID()
        readerFindLastExecutedQuery = ""
        readerFindMatches = []
        readerFindCurrentIndex = 0
        isReaderFindSearching = false
    }

    func scheduleReaderFind() {
        readerFindTask?.cancel()
        let trimmed = readerFindQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            resetReaderFindResults()
            return
        }
        if trimmed != readerFindLastExecutedQuery {
            readerFindMatches = []
            readerFindCurrentIndex = 0
            readerFindLastExecutedQuery = ""
        }
        let findGen = UUID()
        readerFindGeneration = findGen
        readerFindTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return
            }
            guard let self, self.readerFindGeneration == findGen else { return }
            self.performReaderFind()
        }
    }

    func submitReaderFind() {
        let needle = readerFindQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else {
            resetReaderFindResults()
            return
        }
        if needle == readerFindLastExecutedQuery,
           !isReaderFindSearching,
           !readerFindMatches.isEmpty {
            selectNextReaderFindMatch()
        } else {
            performReaderFind()
        }
    }

    func performReaderFind() {
        readerFindTask?.cancel()
        let needle = readerFindQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty,
              isReadingWorkspaceOpen,
              let sourceID = selectedSourceID,
              let document = presentationDocument else {
            resetReaderFindResults()
            return
        }
        let workspace = workspaceGeneration
        let startPresentationToken = currentPresentationToken
        let findGen = UUID()
        readerFindGeneration = findGen
        isReaderFindSearching = true
        let activePlan = adapterPlan
        let activeCoordinator = coordinator
        let activeDocument = document
        readerFindTask = Task { [weak self] in
            guard let self else { return }
            do {
                let hits = try await Self.findMatches(
                    query: needle,
                    in: activeDocument,
                    plan: activePlan,
                    coordinator: activeCoordinator,
                    limit: Self.readerFindLimit
                )
                try Task.checkCancellation()
                guard self.workspaceGeneration == workspace,
                      self.selectedSourceID == sourceID,
                      self.currentPresentationToken == startPresentationToken,
                      self.readerFindGeneration == findGen else { return }
                self.isReaderFindSearching = false
                self.readerFindLastExecutedQuery = needle
                self.readerFindMatches = hits
                self.readerFindCurrentIndex = 0
                if let first = hits.first {
                    self.navigateToReaderFindMatch(first.locator)
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.workspaceGeneration == workspace,
                      self.selectedSourceID == sourceID,
                      self.currentPresentationToken == startPresentationToken,
                      self.readerFindGeneration == findGen else { return }
                self.isReaderFindSearching = false
                self.readerFindLastExecutedQuery = ""
                self.readerFindMatches = []
                self.readerFindCurrentIndex = 0
            }
        }
    }

    func selectNextReaderFindMatch() {
        guard !readerFindMatches.isEmpty else { return }
        readerFindCurrentIndex = (readerFindCurrentIndex + 1) % readerFindMatches.count
        navigateToReaderFindMatch(readerFindMatches[readerFindCurrentIndex].locator)
    }

    func selectPreviousReaderFindMatch() {
        guard !readerFindMatches.isEmpty else { return }
        readerFindCurrentIndex = (readerFindCurrentIndex - 1 + readerFindMatches.count) % readerFindMatches.count
        navigateToReaderFindMatch(readerFindMatches[readerFindCurrentIndex].locator)
    }

    private func navigateToReaderFindMatch(_ locator: Locator) {
        if let currentDoc = presentationDocument,
           Self.isSameLoadedFindDocument(currentDoc.locator, locator) {
            let updatedDocument = PresentationDocument(
                id: currentDoc.id,
                surface: currentDoc.surface,
                locator: locator,
                title: currentDoc.title,
                mediaType: currentDoc.mediaType,
                content: currentDoc.content,
                contentURL: currentDoc.contentURL,
                baseURL: currentDoc.baseURL,
                limitations: currentDoc.limitations
            )
            updateReadyPresentationDocument(updatedDocument)
            updateReadingPosition(locator)
            return
        }
        isNavigatingReaderFindMatch = true
        defer { isNavigatingReaderFindMatch = false }
        openLocator(locator)
    }

    private static func isSameLoadedFindDocument(
        _ current: Locator,
        _ target: Locator
    ) -> Bool {
        guard current.sourceID == target.sourceID,
              current.snapshotID == target.snapshotID,
              current.adapterID == target.adapterID,
              current.relativePath == target.relativePath else {
            return false
        }
        if current.adapterID == EPUBAdapter.id {
            return current.payload["href"] == target.payload["href"]
                && current.payload["spineIndex"] == target.payload["spineIndex"]
        }
        return true
    }

    private static func findMatches(
        query needle: String,
        in document: PresentationDocument,
        plan: AdapterPlan?,
        coordinator: AdapterCoordinator?,
        limit: Int
    ) async throws -> [ContentSearchHit] {
        switch document.surface {
        case .nativeText, .nativeCode:
            let content = document.content ?? ""
            let baseLocator = document.locator
            let title = document.title
            let worker = Task.detached(priority: .userInitiated) {
                try Self.findMatchesInText(
                    query: needle,
                    content: content,
                    baseLocator: baseLocator,
                    title: title,
                    limit: limit
                )
            }
            return try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
        case .nativeMarkdown:
            let content = document.content ?? ""
            let baseLocator = document.locator
            let title = document.title
            let worker = Task.detached(priority: .userInitiated) {
                try Self.findMatchesInMarkdown(
                    query: needle,
                    content: content,
                    baseLocator: baseLocator,
                    title: title,
                    limit: limit
                )
            }
            return try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
        case .pdfKit:
            if let plan,
               let coordinator,
               plan.capabilityRoutes[.search] == OCRAdapter.id {
                return try await coordinator.search(
                    plan: plan,
                    query: needle,
                    limit: limit,
                    preferIndex: false
                )
            }
            if let url = document.contentURL {
                let baseLocator = document.locator
                let title = document.title
                let worker = Task.detached(priority: .userInitiated) {
                    try Self.findMatchesInPDF(
                        query: needle,
                        url: url,
                        baseLocator: baseLocator,
                        title: title,
                        limit: limit
                    )
                }
                return try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
            }
            return []
        case .sanitizedWeb:
            if document.locator.adapterID == HTMLAdapter.id
                || document.locator.adapterID == WebSnapshotAdapter.id {
                let html = document.content ?? ""
                let baseLocator = document.locator
                let title = document.title
                let worker = Task.detached(priority: .userInitiated) {
                    try Self.findMatchesInHTML(
                        query: needle,
                        html: html,
                        baseLocator: baseLocator,
                        title: title,
                        limit: limit
                    )
                }
                return try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
            }
            guard let plan, let coordinator else { return [] }
            if plan.primaryAdapterID == DirectoryAdapter.id,
               document.locator.relativePath != nil {
                return try await coordinator.searchChild(
                    plan: plan,
                    locator: document.locator,
                    query: needle,
                    limit: limit
                )
            }
            guard plan.capabilityRoutes[.search] != nil else { return [] }
            return try await coordinator.search(
                plan: plan,
                query: needle,
                limit: limit,
                preferIndex: false
            )
        case .nativeImage:
            guard let plan,
                  let coordinator,
                  plan.capabilityRoutes[.search] != nil else { return [] }
            return try await coordinator.search(
                plan: plan,
                query: needle,
                limit: limit,
                preferIndex: false
            )
        case .quickLook:
            return []
        }
    }

    nonisolated static func findMatchesInHTML(
        query needle: String,
        html: String,
        baseLocator: Locator,
        title: String,
        limit: Int
    ) throws -> [ContentSearchHit] {
        guard !html.isEmpty,
              let plainText = try? SwiftSoup.parse(html).body()?.text(),
              !plainText.isEmpty else { return [] }
        var searchRange = plainText.startIndex..<plainText.endIndex
        var hits: [ContentSearchHit] = []
        while hits.count < limit,
              let range = plainText.range(of: needle, options: [.caseInsensitive], range: searchRange) {
            try Task.checkCancellation()
            let excerpt = AdapterUtilities.excerpt(from: plainText, matching: range)
            let prefixStart = plainText.index(
                range.lowerBound,
                offsetBy: -32,
                limitedBy: plainText.startIndex
            ) ?? plainText.startIndex
            let suffixEnd = plainText.index(
                range.upperBound,
                offsetBy: 32,
                limitedBy: plainText.endIndex
            ) ?? plainText.endIndex
            let prefixText = String(plainText[prefixStart..<range.lowerBound])
            let suffixText = String(plainText[range.upperBound..<suffixEnd])
            var payload = baseLocator.payload
            ["scrollFraction", "domPath", "outlineDOMPath", "fragment"].forEach { payload[$0] = nil }
            let locator = Locator(
                sourceID: baseLocator.sourceID,
                snapshotID: baseLocator.snapshotID,
                adapterID: baseLocator.adapterID,
                schemaVersion: baseLocator.schemaVersion,
                payload: payload,
                structuralPath: baseLocator.relativePath ?? baseLocator.structuralPath,
                textQuote: TextQuote(
                    prefix: prefixText.isEmpty ? nil : prefixText,
                    exact: String(plainText[range]),
                    suffix: suffixText.isEmpty ? nil : suffixText
                ),
                fingerprint: AdapterUtilities.sha256(excerpt)
            )
            hits.append(
                ContentSearchHit(
                    id: "\(locator.stableID):find:\(hits.count)",
                    sourceID: baseLocator.sourceID,
                    snapshotID: baseLocator.snapshotID,
                    adapterID: baseLocator.adapterID,
                    locator: locator,
                    title: title,
                    context: excerpt,
                    rank: 1 / Double(hits.count + 1)
                )
            )
            searchRange = range.upperBound..<plainText.endIndex
        }
        return hits
    }

    nonisolated static func findMatchesInMarkdown(
        query needle: String,
        content: String,
        baseLocator: Locator,
        title: String,
        limit: Int
    ) throws -> [ContentSearchHit] {
        guard !content.isEmpty else { return [] }
        try Task.checkCancellation()
        var renderer = NativeMarkdownRenderer(
            fontSize: 16,
            lineSpacing: 6,
            resourceRootURL: nil,
            documentBaseURL: nil
        )
        let rendered = renderer.render(content)
        let renderedText = rendered.string
        guard !renderedText.isEmpty else { return [] }
        var searchRange = renderedText.startIndex..<renderedText.endIndex
        var hits: [ContentSearchHit] = []
        let sourceUTF16 = content.utf16
        while hits.count < limit,
              let range = renderedText.range(of: needle, options: [.caseInsensitive], range: searchRange) {
            try Task.checkCancellation()
            let nsRenderedRange = NSRange(range, in: renderedText)
            let excerpt = AdapterUtilities.excerpt(from: renderedText, matching: range)
            let prefixStart = renderedText.index(
                range.lowerBound,
                offsetBy: -32,
                limitedBy: renderedText.startIndex
            ) ?? renderedText.startIndex
            let suffixEnd = renderedText.index(
                range.upperBound,
                offsetBy: 32,
                limitedBy: renderedText.endIndex
            ) ?? renderedText.endIndex
            let prefixText = String(renderedText[prefixStart..<range.lowerBound])
            let suffixText = String(renderedText[range.upperBound..<suffixEnd])
            var payload = baseLocator.payload
            ["positionKind", "textViewportOffsetY", "textViewportX", "renderedStartUTF16", "startUTF16", "endUTF16", "startLine"]
                .forEach { payload[$0] = nil }
            payload["renderedStartUTF16"] = String(nsRenderedRange.location)
            if let sourceRange = MarkdownSourceMap.sourceRange(
                forRenderedRange: nsRenderedRange,
                in: rendered
            ) {
                payload["startUTF16"] = String(sourceRange.location)
                payload["endUTF16"] = String(NSMaxRange(sourceRange))
                let clampedOffset = min(max(0, sourceRange.location), sourceUTF16.count)
                let utf16Index = sourceUTF16.index(sourceUTF16.startIndex, offsetBy: clampedOffset)
                let line = content[..<utf16Index].unicodeScalars.reduce(1) { count, scalar in
                    count + (scalar == "\n" ? 1 : 0)
                }
                payload["startLine"] = String(line)
            }
            let locator = Locator(
                sourceID: baseLocator.sourceID,
                snapshotID: baseLocator.snapshotID,
                adapterID: baseLocator.adapterID,
                schemaVersion: baseLocator.schemaVersion,
                payload: payload,
                structuralPath: baseLocator.relativePath ?? baseLocator.structuralPath,
                textQuote: TextQuote(
                    prefix: prefixText.isEmpty ? nil : prefixText,
                    exact: String(renderedText[range]),
                    suffix: suffixText.isEmpty ? nil : suffixText
                ),
                fingerprint: AdapterUtilities.sha256(excerpt)
            )
            hits.append(
                ContentSearchHit(
                    id: "\(locator.stableID):find:\(hits.count)",
                    sourceID: baseLocator.sourceID,
                    snapshotID: baseLocator.snapshotID,
                    adapterID: baseLocator.adapterID,
                    locator: locator,
                    title: title,
                    context: excerpt,
                    rank: 1 / Double(hits.count + 1)
                )
            )
            searchRange = range.upperBound..<renderedText.endIndex
        }
        return hits
    }

    nonisolated private static func findMatchesInText(
        query needle: String,
        content: String,
        baseLocator: Locator,
        title: String,
        limit: Int
    ) throws -> [ContentSearchHit] {
        guard !content.isEmpty else { return [] }
        var searchRange = content.startIndex..<content.endIndex
        var hits: [ContentSearchHit] = []
        var line = 1
        var countedUpTo = content.startIndex
        while hits.count < limit,
              let range = content.range(of: needle, options: [.caseInsensitive], range: searchRange) {
            try Task.checkCancellation()
            for scalar in content[countedUpTo..<range.lowerBound].unicodeScalars where scalar == "\n" {
                line += 1
            }
            countedUpTo = range.lowerBound
            let excerpt = AdapterUtilities.excerpt(from: content, matching: range)
            let prefixStart = content.index(
                range.lowerBound,
                offsetBy: -32,
                limitedBy: content.startIndex
            ) ?? content.startIndex
            let suffixEnd = content.index(
                range.upperBound,
                offsetBy: 32,
                limitedBy: content.endIndex
            ) ?? content.endIndex
            let prefixText = String(content[prefixStart..<range.lowerBound])
            let suffixText = String(content[range.upperBound..<suffixEnd])
            let nsRange = NSRange(range, in: content)
            var payload = baseLocator.payload
            ["positionKind", "textViewportOffsetY", "textViewportX", "renderedStartUTF16"]
                .forEach { payload[$0] = nil }
            payload["startLine"] = String(line)
            payload["startUTF16"] = String(nsRange.location)
            payload["endUTF16"] = String(NSMaxRange(nsRange))
            let locator = Locator(
                sourceID: baseLocator.sourceID,
                snapshotID: baseLocator.snapshotID,
                adapterID: baseLocator.adapterID,
                schemaVersion: baseLocator.schemaVersion,
                payload: payload,
                structuralPath: baseLocator.relativePath ?? baseLocator.structuralPath,
                textQuote: TextQuote(
                    prefix: prefixText.isEmpty ? nil : prefixText,
                    exact: String(content[range]),
                    suffix: suffixText.isEmpty ? nil : suffixText
                ),
                fingerprint: AdapterUtilities.sha256(excerpt)
            )
            hits.append(
                ContentSearchHit(
                    id: "\(locator.stableID):find:\(hits.count)",
                    sourceID: baseLocator.sourceID,
                    snapshotID: baseLocator.snapshotID,
                    adapterID: baseLocator.adapterID,
                    locator: locator,
                    title: title,
                    context: excerpt,
                    rank: 1 / Double(hits.count + 1)
                )
            )
            searchRange = range.upperBound..<content.endIndex
        }
        return hits
    }

    nonisolated private static func findMatchesInPDF(
        query needle: String,
        url: URL,
        baseLocator: Locator,
        title: String,
        limit: Int
    ) throws -> [ContentSearchHit] {
        guard let pdf = PDFDocument(url: url) else { return [] }
        var hits: [ContentSearchHit] = []
        for pageIndex in 0..<pdf.pageCount where hits.count < limit {
            try Task.checkCancellation()
            guard let page = pdf.page(at: pageIndex),
                  let text = page.string,
                  !text.isEmpty else { continue }
            var searchRange = text.startIndex..<text.endIndex
            var matchOrdinal = 0
            while hits.count < limit,
                  let range = text.range(of: needle, options: [.caseInsensitive], range: searchRange) {
                try Task.checkCancellation()
                let excerpt = AdapterUtilities.excerpt(from: text, matching: range)
                let prefixStart = text.index(
                    range.lowerBound,
                    offsetBy: -32,
                    limitedBy: text.startIndex
                ) ?? text.startIndex
                let suffixEnd = text.index(
                    range.upperBound,
                    offsetBy: 32,
                    limitedBy: text.endIndex
                ) ?? text.endIndex
                let prefixText = String(text[prefixStart..<range.lowerBound])
                let suffixText = String(text[range.upperBound..<suffixEnd])
                let nsRange = NSRange(range, in: text)
                var payload = baseLocator.payload
                ["positionKind", "viewportX", "viewportY", "viewportScreenX", "viewportScreenY", "rect"]
                    .forEach { payload[$0] = nil }
                payload["pageIndex"] = String(pageIndex)
                payload["pageTextStartUTF16"] = String(nsRange.location)
                payload["pageTextEndUTF16"] = String(NSMaxRange(nsRange))
                if let selection = page.selection(for: nsRange) {
                    let bounds = selection.bounds(for: page)
                    if !bounds.isNull, !bounds.isInfinite,
                       bounds.width.isFinite, bounds.height.isFinite,
                       bounds.width > 0, bounds.height > 0 {
                        payload["rect"] = [bounds.minX, bounds.minY, bounds.width, bounds.height]
                            .map { String(Double($0)) }
                            .joined(separator: ",")
                    }
                }
                let locator = Locator(
                    sourceID: baseLocator.sourceID,
                    snapshotID: baseLocator.snapshotID,
                    adapterID: baseLocator.adapterID == OCRAdapter.id ? PDFAdapter.id : baseLocator.adapterID,
                    schemaVersion: baseLocator.schemaVersion,
                    payload: payload,
                    structuralPath: "page/\(pageIndex)",
                    textQuote: TextQuote(
                        prefix: prefixText.isEmpty ? nil : prefixText,
                        exact: String(text[range]),
                        suffix: suffixText.isEmpty ? nil : suffixText
                    ),
                    fingerprint: AdapterUtilities.sha256(excerpt)
                )
                hits.append(
                    ContentSearchHit(
                        id: "\(locator.stableID):find:\(pageIndex):\(matchOrdinal)",
                        sourceID: baseLocator.sourceID,
                        snapshotID: baseLocator.snapshotID,
                        adapterID: locator.adapterID,
                        locator: locator,
                        title: "\(title) · 第 \(pageIndex + 1) 页",
                        context: excerpt,
                        rank: 1 / Double(hits.count + 1)
                    )
                )
                matchOrdinal += 1
                searchRange = range.upperBound..<text.endIndex
            }
        }
        return hits
    }

    func openPresentationLink(_ url: URL, from baseLocator: Locator) {
        let scheme = url.scheme?.lowercased()
        if scheme == "onereader-content" {
            openControlledWebLink(url, from: baseLocator)
            return
        }
        if scheme == "onereader-link" {
            openMarkdownRelativeLink(url, from: baseLocator)
        }
    }

    private func openControlledWebLink(_ url: URL, from baseLocator: Locator) {
        guard let targetLocator = resolveControlledWebLink(
            url,
            from: baseLocator,
            listedNodes: contentNodes
        ) else { return }
        openLocator(targetLocator)
    }

    func resolveControlledWebLink(
        _ url: URL,
        from baseLocator: Locator,
        listedNodes: [ContentNode]
    ) -> Locator? {
        guard let target = ControlledWebNavigationPolicy.internalSnapshotPath(
            for: url,
            snapshotID: baseLocator.snapshotID
        ) else { return nil }
        if baseLocator.adapterID == EPUBAdapter.id {
            if let fragment = target.fragment,
               let exactNode = listedNodes.first(where: { node in
                   node.locator.sourceID == baseLocator.sourceID
                       && node.locator.snapshotID == baseLocator.snapshotID
                       && node.locator.payload["href"] == target.path
                       && node.locator.payload["fragment"] == fragment
               }) {
                return exactNode.locator
            }
            if let spineNode = listedNodes.first(where: { node in
                node.locator.sourceID == baseLocator.sourceID
                    && node.locator.snapshotID == baseLocator.snapshotID
                    && node.locator.payload["href"] == target.path
            }) {
                var payload = spineNode.locator.payload
                payload.removeValue(forKey: "scrollFraction")
                payload.removeValue(forKey: "domPath")
                payload.removeValue(forKey: "outlineDOMPath")
                if let fragment = target.fragment, !fragment.isEmpty {
                    payload["fragment"] = fragment
                } else {
                    payload.removeValue(forKey: "fragment")
                }
                let structuralPath = target.fragment.flatMap { fragment in
                    spineNode.locator.payload["spineIndex"].map { "spine/\($0)/\(target.path)#\(fragment)" }
                } ?? spineNode.locator.structuralPath
                return Locator(
                    sourceID: spineNode.locator.sourceID,
                    snapshotID: spineNode.locator.snapshotID,
                    adapterID: spineNode.locator.adapterID,
                    schemaVersion: spineNode.locator.schemaVersion,
                    payload: payload,
                    structuralPath: structuralPath,
                    textQuote: nil,
                    fingerprint: spineNode.locator.fingerprint
                )
            }
            var payload: [String: String] = ["href": target.path]
            if let fragment = target.fragment, !fragment.isEmpty {
                payload["fragment"] = fragment
            }
            return Locator(
                sourceID: baseLocator.sourceID,
                snapshotID: baseLocator.snapshotID,
                adapterID: EPUBAdapter.id,
                payload: payload,
                structuralPath: target.fragment.map { "\(target.path)#\($0)" } ?? target.path
            )
        }

        if let matchingNode = listedNodes.first(where: { node in
            node.locator.sourceID == baseLocator.sourceID
                && node.locator.snapshotID == baseLocator.snapshotID
                && node.locator.relativePath == target.path
        }) {
            return Self.applyingFragment(target.fragment, to: matchingNode.locator)
        }

        guard adapterPlan?.primaryAdapterID == DirectoryAdapter.id
                || baseLocator.relativePath != nil else { return nil }
        let snapshotRoot = selectedSnapshot?.managedRelativePath.flatMap {
            try? database?.layout.url(forRelativePath: $0)
        }
        if let snapshotRoot {
            let standardizedRoot = snapshotRoot.standardizedFileURL
            let resolvedRoot = standardizedRoot.resolvingSymlinksInPath().standardizedFileURL
            let candidateURL = standardizedRoot.appendingPathComponent(target.path).standardizedFileURL
            let resolvedCandidate = candidateURL.resolvingSymlinksInPath().standardizedFileURL
            guard candidateURL.pathComponents.starts(with: standardizedRoot.pathComponents),
                  resolvedCandidate.pathComponents.starts(with: resolvedRoot.pathComponents),
                  resolvedCandidate.pathComponents.dropFirst(resolvedRoot.pathComponents.count)
                    == candidateURL.pathComponents.dropFirst(standardizedRoot.pathComponents.count),
                  let values = try? candidateURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
                  ),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                return nil
            }
        }
        let childAdapter = DirectoryAdapter.childAdapterID(for: target.path, rootURL: snapshotRoot)
        var payload: [String: String] = ["path": target.path]
        if childAdapter == ImageAdapter.id {
            payload["pageIndex"] = "0"
        }
        if let fragment = target.fragment, !fragment.isEmpty {
            payload["fragment"] = fragment
        }
        return Locator(
            sourceID: baseLocator.sourceID,
            snapshotID: baseLocator.snapshotID,
            adapterID: childAdapter,
            payload: payload,
            structuralPath: target.path
        )
    }

    private func openMarkdownRelativeLink(_ url: URL, from baseLocator: Locator) {
        let kind = url.host?.lowercased()
        if kind == "anchor" {
            let rawAnchor = (url.path.removingPercentEncoding ?? url.path)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rawAnchor.isEmpty else { return }
            openMarkdownHeadingAnchor(
                rawAnchor,
                relativePath: baseLocator.relativePath,
                baseLocator: baseLocator
            )
            return
        }
        guard kind == "relative" else { return }
        let relativePath = (url.path.removingPercentEncoding ?? url.path)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !relativePath.isEmpty else { return }
        let fragment = url.fragment.flatMap { raw -> String? in
            let decoded = (raw.removingPercentEncoding ?? raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return decoded.isEmpty ? nil : decoded
        }
        if let fragment,
           let headingNode = matchingHeadingNode(
            slugOrTitle: fragment,
            relativePath: relativePath,
            sourceID: baseLocator.sourceID,
            snapshotID: baseLocator.snapshotID
           ) {
            openLocator(headingNode.locator)
            return
        }
        if let fileNode = contentNodes.first(where: { node in
            node.locator.sourceID == baseLocator.sourceID
                && node.locator.snapshotID == baseLocator.snapshotID
                && node.locator.relativePath == relativePath
        }) {
            openLocator(Self.applyingFragment(fragment, to: fileNode.locator))
            return
        }
        let snapshotRoot = selectedSnapshot?.managedRelativePath.flatMap {
            try? database?.layout.url(forRelativePath: $0)
        }
        if let snapshotRoot {
            let standardizedRoot = snapshotRoot.standardizedFileURL
            let resolvedRoot = standardizedRoot.resolvingSymlinksInPath().standardizedFileURL
            let candidateURL = standardizedRoot.appendingPathComponent(relativePath).standardizedFileURL
            let resolvedCandidate = candidateURL.resolvingSymlinksInPath().standardizedFileURL
            guard candidateURL.pathComponents.starts(with: standardizedRoot.pathComponents),
                  resolvedCandidate.pathComponents.starts(with: resolvedRoot.pathComponents),
                  resolvedCandidate.pathComponents.dropFirst(resolvedRoot.pathComponents.count)
                    == candidateURL.pathComponents.dropFirst(standardizedRoot.pathComponents.count),
                  let values = try? candidateURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
                  ),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                return
            }
        }
        let childAdapter = DirectoryAdapter.childAdapterID(for: relativePath, rootURL: snapshotRoot)
        var payload: [String: String] = ["path": relativePath]
        if childAdapter == ImageAdapter.id {
            payload["pageIndex"] = "0"
        }
        if let fragment, !fragment.isEmpty {
            payload["fragment"] = fragment
        }
        let target = Locator(
            sourceID: baseLocator.sourceID,
            snapshotID: baseLocator.snapshotID,
            adapterID: childAdapter,
            payload: payload,
            structuralPath: relativePath
        )
        openLocator(target)
    }

    private static func applyingFragment(_ fragment: String?, to locator: Locator) -> Locator {
        guard let fragment, !fragment.isEmpty else { return locator }
        var payload = locator.payload
        ["positionKind", "textViewportOffsetY", "textViewportX", "renderedStartUTF16", "startUTF16", "endUTF16", "scrollFraction", "domPath", "outlineDOMPath"]
            .forEach { payload[$0] = nil }
        payload["fragment"] = fragment
        return Locator(
            sourceID: locator.sourceID,
            snapshotID: locator.snapshotID,
            adapterID: locator.adapterID,
            schemaVersion: locator.schemaVersion,
            payload: payload,
            structuralPath: locator.structuralPath,
            textQuote: nil,
            fingerprint: locator.fingerprint
        )
    }

    static func resolvingPendingMarkdownFragment(
        in document: PresentationDocument
    ) -> PresentationDocument {
        guard document.surface == .nativeMarkdown,
              let fragment = document.locator.payload["fragment"],
              !fragment.isEmpty,
              document.locator.textQuote == nil,
              let content = document.content,
              let resolvedLocator = markdownHeadingLocator(
                  forAnchor: fragment,
                  in: content,
                  baseLocator: document.locator
              ) else {
            return document
        }
        return PresentationDocument(
            id: document.id,
            surface: document.surface,
            locator: resolvedLocator,
            title: document.title,
            mediaType: document.mediaType,
            content: document.content,
            contentURL: document.contentURL,
            baseURL: document.baseURL,
            limitations: document.limitations
        )
    }

    private static func markdownHeadingLocator(
        forAnchor anchor: String,
        in content: String,
        baseLocator: Locator
    ) -> Locator? {
        let targetSlug = markdownHeadingSlug(anchor)
        var lineNumber = 1
        var cursor = content.startIndex
        while cursor < content.endIndex {
            let lineEnd = content[cursor...].firstIndex(where: \.isNewline) ?? content.endIndex
            let line = content[cursor..<lineEnd]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let headingText = trimmed.drop(while: { $0 == "#" })
                    .trimmingCharacters(in: .whitespaces)
                if !headingText.isEmpty,
                   (markdownHeadingSlug(headingText) == targetSlug
                    || headingText.caseInsensitiveCompare(anchor) == .orderedSame) {
                    var payload = baseLocator.payload
                    ["positionKind", "textViewportOffsetY", "textViewportX", "renderedStartUTF16", "startUTF16", "endUTF16", "fragment"]
                        .forEach { payload[$0] = nil }
                    payload["startLine"] = String(lineNumber)
                    if let headingRange = line.range(of: headingText) {
                        let nsRange = NSRange(headingRange, in: content)
                        payload["startUTF16"] = String(nsRange.location)
                        payload["endUTF16"] = String(NSMaxRange(nsRange))
                    }
                    return Locator(
                        sourceID: baseLocator.sourceID,
                        snapshotID: baseLocator.snapshotID,
                        adapterID: baseLocator.adapterID,
                        schemaVersion: baseLocator.schemaVersion,
                        payload: payload,
                        structuralPath: baseLocator.structuralPath,
                        textQuote: TextQuote(prefix: nil, exact: headingText, suffix: nil),
                        fingerprint: AdapterUtilities.sha256(headingText)
                    )
                }
            }
            if lineEnd < content.endIndex {
                cursor = content.index(after: lineEnd)
                if content[lineEnd] == "\r", cursor < content.endIndex, content[cursor] == "\n" {
                    cursor = content.index(after: cursor)
                }
            } else {
                cursor = content.endIndex
            }
            lineNumber += 1
        }
        return nil
    }

    private func openMarkdownHeadingAnchor(
        _ anchor: String,
        relativePath: String?,
        baseLocator: Locator
    ) {
        if let headingNode = matchingHeadingNode(
            slugOrTitle: anchor,
            relativePath: relativePath,
            sourceID: baseLocator.sourceID,
            snapshotID: baseLocator.snapshotID
        ) {
            openLocator(headingNode.locator)
            return
        }
        guard let content = presentationDocument?.content,
              let locator = Self.markdownHeadingLocator(
                  forAnchor: anchor,
                  in: content,
                  baseLocator: baseLocator
              ) else { return }
        openLocator(locator)
    }

    private func matchingHeadingNode(
        slugOrTitle: String,
        relativePath: String?,
        sourceID: String,
        snapshotID: String
    ) -> ContentNode? {
        let targetSlug = Self.markdownHeadingSlug(slugOrTitle)
        return contentNodes.first { node in
            guard node.locator.sourceID == sourceID,
                  node.locator.snapshotID == snapshotID,
                  node.kind == .section else { return false }
            if let relativePath, node.locator.relativePath != relativePath { return false }
            return Self.markdownHeadingSlug(node.title) == targetSlug
                || node.title.caseInsensitiveCompare(slugOrTitle) == .orderedSame
        }
    }

    static func markdownHeadingSlug(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result = ""
        var previousHyphen = false
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar == "-" {
                if !result.isEmpty && !previousHyphen {
                    result.append("-")
                    previousHyphen = true
                }
            } else if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" {
                result.unicodeScalars.append(scalar)
                previousHyphen = false
            }
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}
