import Foundation
import PDFKit

struct PDFAdapter: ProbingAdapter, RevisionAdapter, ListingAdapter, IndexingAdapter,
    ReadingAdapter, SearchingAdapter, RenderingAdapter, ResolvingAdapter
{
    static let id = "onereader.pdf"

    let descriptor = AdapterDescriptor(
        id: id,
        version: "1.0.0",
        displayName: "PDFKit",
        probeRule: AdapterProbeRule(
            filenameExtensions: ["pdf"],
            mediaTypes: ["application/pdf"],
            sourceOrigins: [.localFile, .remoteURL],
            magicPrefixes: [Data("%PDF-".utf8)]
        ),
        capabilities: Set(AdapterCapability.allCases),
        limitations: ["扫描件没有文本时不提供 OCR"]
    )

    func probe(_ context: AdapterContext) async throws -> AdapterProbeMatch? {
        guard !TextAdapterCore.isDirectory(context.managedURL) else { return nil }
        let handle = try FileHandle(forReadingFrom: context.managedURL)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: 5) ?? Data()
        let extensionMatches = context.filenameExtension == "pdf"
        let magicMatches = prefix.starts(with: Data("%PDF-".utf8))
        guard extensionMatches || magicMatches else { return nil }
        guard PDFDocument(url: context.managedURL) != nil else {
            throw AdapterError.unsupportedContent("PDFKit 无法打开文件")
        }
        let confidence = magicMatches ? 1.0 : 0.96
        return AdapterProbeMatch(
            adapterID: descriptor.id,
            confidence: confidence,
            evidence: [
                ProbeEvidence(
                    id: "\(descriptor.id):pdf-signature",
                    adapterID: descriptor.id,
                    rule: magicMatches ? "magic-prefix" : "filename-extension",
                    detail: magicMatches ? "%PDF-" : context.filenameExtension,
                    confidence: confidence
                )
            ],
            reason: "PDF signature 或扩展名通过，PDFKit 可打开"
        )
    }

    func verifyRevision(in context: AdapterContext) async throws {
        guard context.snapshot.revisionKind == .contentDigest else { return }
        let data = try Data(contentsOf: context.managedURL, options: [.mappedIfSafe])
        guard AdapterUtilities.sha256(data) == context.snapshot.revision else {
            throw AdapterError.unsupportedContent("PDF digest 与 Snapshot 不一致")
        }
    }

    func listContent(
        in context: AdapterContext,
        under locator: Locator?,
        limit: Int
    ) async throws -> [ContentNode] {
        let document = try loadDocument(context)
        let outlinedTitles = outlineTitles(in: document)
        return (0..<document.pageCount)
            .prefix(max(1, limit))
            .enumerated()
            .map { order, pageIndex in
                let outline = outlinedTitles[pageIndex]
                let title = outline?.title ?? "第 \(pageIndex + 1) 页"
                let locator = pageLocator(
                    context,
                    pageIndex: pageIndex,
                    title: title
                )
                return ContentNode(
                    id: locator.stableID,
                    title: title,
                    kind: .page,
                    locator: locator,
                    depth: outline?.depth ?? 0,
                    order: order,
                    mediaType: "application/pdf",
                    isReadable: true
                )
            }
    }

    func indexContent(
        in context: AdapterContext,
        emit: @Sendable (Observation) async throws -> Void
    ) async throws {
        let document = try loadDocument(context)
        let outlinedTitles = outlineTitles(in: document)
        for pageIndex in 0..<document.pageCount {
            try Task.checkCancellation()
            let title = outlinedTitles[pageIndex]?.title ?? "第 \(pageIndex + 1) 页"
            let locator = pageLocator(context, pageIndex: pageIndex, title: title)
            let text = document.page(at: pageIndex)?.string ?? ""
            let observation = AdapterUtilities.makeObservation(
                context: context,
                adapterID: descriptor.id,
                locator: locator,
                mediaType: "text/plain; source=application/pdf",
                content: text,
                maxCharacters: 1_000_000,
                contentReference: context.snapshot.managedRelativePath
            )
            try await emit(observation)
        }
    }

    func readFragment(
        in context: AdapterContext,
        at locator: Locator,
        maxCharacters: Int
    ) async throws -> Observation {
        try context.validate(locator, adapterID: descriptor.id)
        let document = try loadDocument(context)
        let pageIndex = locator.pdfPageIndex ?? 0
        guard pageIndex >= 0,
              pageIndex < document.pageCount,
              let page = document.page(at: pageIndex) else {
            throw AdapterError.invalidLocator("PDF 页码超出范围")
        }
        let text = page.string ?? ""
        return AdapterUtilities.makeObservation(
            context: context,
            adapterID: descriptor.id,
            locator: locator,
            mediaType: "text/plain; source=application/pdf",
            content: text,
            maxCharacters: maxCharacters,
            contentReference: context.snapshot.managedRelativePath
        )
    }

    func searchContent(
        in context: AdapterContext,
        query: String,
        limit: Int
    ) async throws -> [ContentSearchHit] {
        try await searchContent(
            in: context,
            query: query,
            limit: limit,
            excludedPageIndices: []
        )
    }

    func searchContent(
        in context: AdapterContext,
        query: String,
        limit: Int,
        excludedPageIndices: Set<Int>
    ) async throws -> [ContentSearchHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, limit > 0 else { return [] }
        let document = try loadDocument(context)
        var hits: [ContentSearchHit] = []
        for pageIndex in 0..<document.pageCount where hits.count < limit {
            try Task.checkCancellation()
            if excludedPageIndices.contains(pageIndex) { continue }
            guard let page = document.page(at: pageIndex),
                  let text = page.string,
                  !text.isEmpty else {
                continue
            }
            var searchRange = text.startIndex..<text.endIndex
            var matchOrdinal = 0
            while hits.count < limit,
                  let range = text.range(of: needle, options: [.caseInsensitive], range: searchRange) {
                try Task.checkCancellation()
                let quote = AdapterUtilities.excerpt(from: text, matching: range)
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
                var payload: [String: String] = [
                    "pageIndex": String(pageIndex),
                    "pageTextStartUTF16": String(nsRange.location),
                    "pageTextEndUTF16": String(NSMaxRange(nsRange)),
                ]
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
                    sourceID: context.source.id,
                    snapshotID: context.snapshot.id,
                    adapterID: descriptor.id,
                    payload: payload,
                    structuralPath: "page/\(pageIndex)",
                    textQuote: TextQuote(
                        prefix: prefixText.isEmpty ? nil : prefixText,
                        exact: String(text[range]),
                        suffix: suffixText.isEmpty ? nil : suffixText
                    ),
                    fingerprint: AdapterUtilities.sha256(quote)
                )
                hits.append(
                    ContentSearchHit(
                        id: "\(locator.stableID):search:\(pageIndex):\(matchOrdinal)",
                        sourceID: context.source.id,
                        snapshotID: context.snapshot.id,
                        adapterID: descriptor.id,
                        locator: locator,
                        title: "第 \(pageIndex + 1) 页",
                        context: quote,
                        rank: 1 / Double(hits.count + 1)
                    )
                )
                matchOrdinal += 1
                searchRange = range.upperBound..<text.endIndex
            }
        }
        return hits
    }

    func presentation(
        in context: AdapterContext,
        at locator: Locator?
    ) async throws -> PresentationDocument {
        _ = try loadDocument(context)
        let resolvedLocator = locator ?? pageLocator(context, pageIndex: 0, title: nil)
        try context.validate(resolvedLocator, adapterID: descriptor.id)
        return PresentationDocument(
            id: "presentation:\(resolvedLocator.stableID)",
            surface: .pdfKit,
            locator: resolvedLocator,
            title: context.source.displayName,
            mediaType: "application/pdf",
            content: nil,
            contentURL: context.managedURL,
            baseURL: nil,
            limitations: descriptor.limitations
        )
    }

    func resolve(
        _ locator: Locator,
        in context: AdapterContext
    ) async throws -> LocatorResolution {
        guard locator.sourceID == context.source.id,
              locator.adapterID == descriptor.id,
              locator.schemaVersion == Locator.currentSchemaVersion else {
            throw AdapterError.invalidLocator("PDF Source、Adapter 或 schema 不匹配")
        }
        if locator.snapshotID == context.snapshot.id {
            try context.validate(locator, adapterID: descriptor.id)
            return LocatorResolution(
                state: .current,
                requested: locator,
                resolved: locator,
                reason: "Snapshot 与 Locator 一致"
            )
        }
        guard let quote = locator.textQuote?.exact, !quote.isEmpty else {
            return LocatorResolution(
                state: .orphaned,
                requested: locator,
                resolved: nil,
                reason: "新 Snapshot 缺少可验证的精确 quote"
            )
        }
        let document = try loadDocument(context)
        let originalPageIndex = locator.pdfPageIndex
        if let pageIndex = originalPageIndex,
           pageIndex >= 0,
           pageIndex < document.pageCount,
           document.page(at: pageIndex)?.string?.contains(quote) == true {
            let relocated = Locator(
                sourceID: context.source.id,
                snapshotID: context.snapshot.id,
                adapterID: descriptor.id,
                payload: locator.payload,
                structuralPath: locator.structuralPath,
                textQuote: locator.textQuote,
                fingerprint: locator.fingerprint
            )
            return LocatorResolution(
                state: .relocated,
                requested: locator,
                resolved: relocated,
                reason: "页码与 quote 在新 Snapshot 中仍有效"
            )
        }
        var matchingPages: [Int] = []
        for candidateIndex in 0..<document.pageCount where candidateIndex != originalPageIndex {
            try Task.checkCancellation()
            if document.page(at: candidateIndex)?.string?.contains(quote) == true {
                matchingPages.append(candidateIndex)
                if matchingPages.count > 1 { break }
            }
        }
        guard matchingPages.count == 1, let relocatedPageIndex = matchingPages.first else {
            return LocatorResolution(
                state: .orphaned,
                requested: locator,
                resolved: nil,
                reason: matchingPages.isEmpty
                    ? "新 Snapshot 中未找到匹配的精确 quote"
                    : "新 Snapshot 中存在多个匹配页，无法唯一重定位"
            )
        }
        var payload = locator.payload
        payload["pageIndex"] = String(relocatedPageIndex)
        for key in [
            "rect", "rects", "positionKind",
            "viewportX", "viewportY", "viewportScreenX", "viewportScreenY",
            "pageTextStartUTF16", "pageTextEndUTF16", "startUTF16", "endUTF16",
        ] {
            payload.removeValue(forKey: key)
        }
        let relocated = Locator(
            sourceID: context.source.id,
            snapshotID: context.snapshot.id,
            adapterID: descriptor.id,
            payload: payload,
            structuralPath: "page/\(relocatedPageIndex)",
            textQuote: locator.textQuote,
            fingerprint: locator.fingerprint
        )
        return LocatorResolution(
            state: .relocated,
            requested: locator,
            resolved: relocated,
            reason: "精确 quote 已在新 Snapshot 的第 \(relocatedPageIndex + 1) 页重新定位"
        )
    }

    private func loadDocument(_ context: AdapterContext) throws -> PDFDocument {
        guard let document = PDFDocument(url: context.managedURL) else {
            throw AdapterError.unsupportedContent("PDFKit 无法打开托管 Snapshot")
        }
        return document
    }

    private func outlineTitles(in document: PDFDocument) -> [Int: (title: String, depth: Int)] {
        var outlinedTitles: [Int: (title: String, depth: Int)] = [:]
        if let root = document.outlineRoot {
            var entries: [(title: String, pageIndex: Int, depth: Int)] = []
            collectOutline(root, document: document, depth: 0, entries: &entries)
            for entry in entries where outlinedTitles[entry.pageIndex] == nil {
                outlinedTitles[entry.pageIndex] = (entry.title, entry.depth)
            }
        }
        return outlinedTitles
    }

    private func pageLocator(
        _ context: AdapterContext,
        pageIndex: Int,
        title: String?
    ) -> Locator {
        var payload = ["pageIndex": String(pageIndex)]
        var structuralPath = "page/\(pageIndex)"
        if context.contentRootURL.standardizedFileURL != context.managedURL.standardizedFileURL {
            let relativePath = TextAdapterCore.locatorPath(context)
            payload["path"] = relativePath
            structuralPath = "\(relativePath)::page/\(pageIndex)"
        }
        return Locator(
            sourceID: context.source.id,
            snapshotID: context.snapshot.id,
            adapterID: descriptor.id,
            payload: payload,
            structuralPath: structuralPath,
            textQuote: title.map { TextQuote(prefix: nil, exact: $0, suffix: nil) },
            fingerprint: nil
        )
    }

    private func collectOutline(
        _ outline: PDFOutline,
        document: PDFDocument,
        depth: Int,
        entries: inout [(title: String, pageIndex: Int, depth: Int)]
    ) {
        for index in 0..<outline.numberOfChildren {
            guard let child = outline.child(at: index) else { continue }
            if let page = child.destination?.page,
               let title = child.label?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty {
                let pageIndex = document.index(for: page)
                if pageIndex >= 0 {
                    entries.append((title, pageIndex, depth))
                }
            }
            collectOutline(child, document: document, depth: depth + 1, entries: &entries)
        }
    }
}
