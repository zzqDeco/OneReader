import Foundation
import SwiftSoup

struct SanitizedHTML: Sendable {
    struct Heading: Sendable {
        let title: String
        let level: Int
        let selector: String
    }

    let title: String
    let documentHTML: String
    let plainText: String
    let headings: [Heading]
}

enum HTMLSanitizer {
    static func sanitize(
        _ html: String,
        baseURL: URL?,
        managedDocumentURL: URL? = nil,
        managedResourceRoot: URL? = nil
    ) throws -> SanitizedHTML {
        do {
            let preparedHTML: String
            if let managedDocumentURL, let managedResourceRoot {
                preparedHTML = try rewriteManagedResources(
                    in: html,
                    documentURL: managedDocumentURL,
                    rootURL: managedResourceRoot
                )
            } else {
                preparedHTML = html
            }
            let document = try SwiftSoup.parse(preparedHTML, baseURL?.absoluteString ?? "")
            let title = try document.title().trimmingCharacters(in: .whitespacesAndNewlines)
            try document.select(
                "script,style,iframe,frame,object,embed,form,input,button,textarea,select,video,audio,link,meta,base,foreignobject,animate,animatemotion,animatetransform,set,maction,annotation-xml"
            ).remove()
            try scrubUnsafeAttributes(in: document)
            let whitelist = try buildWhitelist()
            let cleanBaseURI: String
            if let scheme = baseURL?.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                cleanBaseURI = baseURL?.absoluteString ?? ""
            } else {
                cleanBaseURI = ""
            }
            let bodyHTML = try document.body()?.html() ?? ""
            let rawCleanedBody = try SwiftSoup.clean(
                bodyHTML,
                cleanBaseURI,
                whitelist
            ) ?? ""
            let cleanedBody = restoreCanonicalSVGCasing(in: rawCleanedBody)
            let cleanedDocument = try SwiftSoup.parseBodyFragment(
                cleanedBody,
                baseURL?.absoluteString ?? ""
            )
            let headings = try cleanedDocument.select("h1,h2,h3,h4,h5,h6").array().map {
                SanitizedHTML.Heading(
                    title: try $0.text(),
                    level: Int(String($0.tagName().dropFirst())) ?? 1,
                    selector: try stableDOMPath(for: $0)
                )
            }
            let plainText = try cleanedDocument.text()
            let escapedTitle = escape(title.isEmpty ? "OneReader" : title)
            let wrapped = """
                <!doctype html>
                <html>
                <head>
                  <meta charset="utf-8">
                  <meta name="viewport" content="width=device-width, initial-scale=1">
                  <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src onereader-content: data:; style-src 'unsafe-inline'; font-src onereader-content:; media-src 'none'; script-src 'none'; connect-src 'none'; frame-src 'none';">
                  <title>\(escapedTitle)</title>
                </head>
                <body>\(cleanedBody)</body>
                </html>
                """
            return SanitizedHTML(
                title: title,
                documentHTML: wrapped,
                plainText: plainText,
                headings: headings
            )
        } catch {
            throw AdapterError.unsafeHTML(error.localizedDescription)
        }
    }

    static func stableDOMPath(for element: Element) throws -> String {
        var parts: [String] = []
        var current: Element? = element
        while let node = current {
            let tag = node.tagName().lowercased()
            if tag == "body" { break }
            var index = 1
            var sibling = try node.previousElementSibling()
            while let candidate = sibling {
                if candidate.tagName().lowercased() == tag { index += 1 }
                sibling = try candidate.previousElementSibling()
            }
            parts.insert("\(tag):nth-of-type(\(index))", at: 0)
            current = node.parent()
        }
        guard !parts.isEmpty else { return "body" }
        return "body > " + parts.joined(separator: " > ")
    }

    private static func rewriteManagedResources(
        in html: String,
        documentURL: URL,
        rootURL: URL
    ) throws -> String {
        let document = try SwiftSoup.parse(html)
        let root = rootURL.standardizedFileURL
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let baseDirectory = documentURL.deletingLastPathComponent().standardizedFileURL
        func isContainedRegularFile(_ candidate: URL) -> Bool {
            guard candidate.pathComponents.starts(with: root.pathComponents) else { return false }
            let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedCandidate.pathComponents.starts(with: resolvedRoot.pathComponents),
                  resolvedCandidate.pathComponents.dropFirst(resolvedRoot.pathComponents.count)
                    == candidate.pathComponents.dropFirst(root.pathComponents.count),
                  let values = try? candidate.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
                  ),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                return false
            }
            return true
        }
        for element in try document.select("[src]").array() {
            let raw = try element.attr("src")
            if raw.lowercased().hasPrefix("data:") { continue }
            guard URL(string: raw)?.scheme == nil, !raw.hasPrefix("/"), !raw.contains("\\") else {
                try element.removeAttr("src")
                continue
            }
            let fragmentFree = raw.split(separator: "#", maxSplits: 1)
                .first.map(String.init) ?? raw
            let queryFree = fragmentFree.split(separator: "?", maxSplits: 1)
                .first.map(String.init) ?? fragmentFree
            let decoded = queryFree.removingPercentEncoding ?? queryFree
            let resourceURL = baseDirectory.appendingPathComponent(decoded).standardizedFileURL
            guard isContainedRegularFile(resourceURL) else {
                try element.removeAttr("src")
                continue
            }
            let relativePath = resourceURL.pathComponents
                .dropFirst(root.pathComponents.count)
                .joined(separator: "/")
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "?#")
            let encodedPath = relativePath.split(separator: "/").map {
                String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0)
            }.joined(separator: "/")
            try element.attr("src", "onereader-content:/\(encodedPath)")
        }
        for element in try document.select("a[href]").array() {
            let raw = try element.attr("href").trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty || raw.hasPrefix("#") { continue }
            let lowered = raw.lowercased()
            if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") { continue }
            if lowered.hasPrefix("javascript:") || lowered.hasPrefix("data:")
                || lowered.hasPrefix("vbscript:") || lowered.hasPrefix("file:")
                || raw.hasPrefix("/") || raw.contains("\\") {
                try element.removeAttr("href")
                continue
            }
            if let scheme = URL(string: raw)?.scheme?.lowercased(), !scheme.isEmpty {
                if scheme != "mailto" {
                    try element.removeAttr("href")
                }
                continue
            }
            let fragmentParts = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let beforeFragment = String(fragmentParts[0])
            let rawFragment = fragmentParts.count == 2 ? String(fragmentParts[1]) : nil
            let queryFree = beforeFragment.split(separator: "?", maxSplits: 1)
                .first.map(String.init) ?? beforeFragment
            guard !queryFree.isEmpty else { continue }
            let decoded = queryFree.removingPercentEncoding ?? queryFree
            let resourceURL = baseDirectory.appendingPathComponent(decoded).standardizedFileURL
            guard isContainedRegularFile(resourceURL) else {
                try element.removeAttr("href")
                continue
            }
            let relativePath = resourceURL.pathComponents
                .dropFirst(root.pathComponents.count)
                .joined(separator: "/")
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "?#")
            let encodedPath = relativePath.split(separator: "/").map {
                String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0)
            }.joined(separator: "/")
            var rewritten = "onereader-content:/\(encodedPath)"
            if let rawFragment, !rawFragment.isEmpty {
                let decodedFragment = rawFragment.removingPercentEncoding ?? rawFragment
                let encodedFragment = decodedFragment.addingPercentEncoding(
                    withAllowedCharacters: .urlFragmentAllowed
                ) ?? decodedFragment
                rewritten += "#\(encodedFragment)"
            }
            try element.attr("href", rewritten)
        }
        return try document.outerHtml()
    }

    private static let mathMLTags: [String] = [
        "math", "mrow", "mi", "mn", "mo", "mtext", "mspace", "ms", "mfrac", "msqrt", "mroot",
        "mstyle", "merror", "mpadded", "mphantom", "mfenced", "menclose", "msub", "msup", "msubsup",
        "munder", "mover", "munderover", "mmultiscripts", "mprescripts", "none", "mtable", "mtr",
        "mlabeledtr", "mtd", "semantics", "annotation",
    ]

    private static let mathMLAttributes: [String] = [
        "display", "xmlns", "mathvariant", "mathsize", "mathcolor", "mathbackground",
        "displaystyle", "scriptlevel", "linethickness", "stretchy", "symmetric", "maxsize",
        "minsize", "largeop", "movablelimits", "accent", "accentunder", "columnalign", "rowalign",
        "columnspacing", "rowspacing", "columnlines", "rowlines", "frame", "framespacing",
        "equalrows", "equalcolumns", "open", "close", "separators", "notation", "width", "height",
        "depth", "lspace", "rspace", "voffset", "encoding",
    ]

    private static let staticSVGTags: [String] = [
        "svg", "g", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon",
        "text", "tspan", "defs", "clippath", "lineargradient", "radialgradient", "stop",
        "pattern", "mask", "marker", "symbol", "use", "title", "desc",
    ]

    private static let staticSVGAttributes: [String] = [
        "xmlns", "viewbox", "width", "height", "preserveaspectratio", "x", "y", "x1", "y1",
        "x2", "y2", "cx", "cy", "r", "rx", "ry", "d", "points", "transform", "fill",
        "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin",
        "stroke-dasharray", "stroke-dashoffset", "stroke-miterlimit", "stroke-opacity", "opacity",
        "clip-path", "clip-rule", "mask", "marker-start", "marker-mid", "marker-end",
        "gradientunits", "gradienttransform", "spreadmethod", "offset", "stop-color",
        "stop-opacity", "patternunits", "patterntransform", "markerwidth", "markerheight",
        "refx", "refy", "orient", "text-anchor", "dominant-baseline", "font-size", "font-family",
        "font-weight", "font-style", "dx", "dy",
    ]

    private static func buildWhitelist() throws -> Whitelist {
        let whitelist = try Whitelist.relaxed()
            .addAttributes(":all", "id", "dir", "lang")
            .addProtocols("a", "href", "#", "onereader-content")
            .addProtocols("img", "src", "onereader-content", "data")
            .preserveRelativeLinks(true)
        for tag in mathMLTags {
            try whitelist.addTags(tag)
            for attribute in mathMLAttributes {
                try whitelist.addAttributes(tag, attribute)
            }
        }
        for tag in staticSVGTags {
            try whitelist.addTags(tag)
            for attribute in staticSVGAttributes {
                try whitelist.addAttributes(tag, attribute)
            }
        }
        try whitelist.addAttributes("use", "href")
        return whitelist
    }

    private static func scrubUnsafeAttributes(in document: Document) throws {
        for element in try document.getAllElements().array() {
            let tag = element.tagName().lowercased()
            if let attributes = element.getAttributes() {
                let keysToRemove = attributes.compactMap { attr -> String? in
                    let key = attr.getKey()
                    let lowered = key.lowercased()
                    if lowered.hasPrefix("on") || lowered == "xlink:href" {
                        return key
                    }
                    if tag == "img", lowered == "src",
                       attr.getValue().trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased().hasPrefix("data:image/svg") {
                        return key
                    }
                    return nil
                }
                for key in keysToRemove {
                    try element.removeAttr(key)
                }
            }
            if tag == "use" || tag == "image" || tag == "feimage" {
                let rawHref = try element.attr("href").trimmingCharacters(in: .whitespacesAndNewlines)
                if tag != "use" || !rawHref.hasPrefix("#") {
                    try element.removeAttr("href")
                }
            }
        }
        for svg in try document.select("svg").array() {
            for anchor in try svg.select("a").array() {
                let rawHref = try anchor.attr("href").trimmingCharacters(in: .whitespacesAndNewlines)
                let lowered = rawHref.lowercased()
                if !rawHref.hasPrefix("#") && !lowered.hasPrefix("onereader-content:") {
                    try anchor.removeAttr("href")
                }
            }
        }
    }

    private static func restoreCanonicalSVGCasing(in html: String) -> String {
        guard html.range(of: "<svg", options: [.caseInsensitive]) != nil else { return html }
        var result = html
        let replacements: [(String, String)] = [
            (" viewbox=", " viewBox="),
            (" preserveaspectratio=", " preserveAspectRatio="),
            (" gradientunits=", " gradientUnits="),
            (" gradienttransform=", " gradientTransform="),
            (" spreadmethod=", " spreadMethod="),
            (" patternunits=", " patternUnits="),
            (" patterntransform=", " patternTransform="),
            (" markerwidth=", " markerWidth="),
            (" markerheight=", " markerHeight="),
            (" refx=", " refX="),
            (" refy=", " refY="),
            ("<clippath", "<clipPath"),
            ("</clippath>", "</clipPath>"),
            ("<lineargradient", "<linearGradient"),
            ("</lineargradient>", "</linearGradient>"),
            ("<radialgradient", "<radialGradient"),
            ("</radialgradient>", "</radialGradient>"),
        ]
        for (lowered, canonical) in replacements {
            result = result.replacingOccurrences(of: lowered, with: canonical)
        }
        return result
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

struct HTMLAdapter: ProbingAdapter, RevisionAdapter, ListingAdapter, ReadingAdapter,
    SearchingAdapter, RenderingAdapter, ResolvingAdapter
{
    static let id = "onereader.html"
    private static let extensions: Set<String> = ["html", "htm", "xhtml"]

    let descriptor = AdapterDescriptor(
        id: id,
        version: "1.0.0",
        displayName: "Sanitized HTML",
        probeRule: AdapterProbeRule(
            filenameExtensions: extensions,
            mediaTypes: ["text/html", "application/xhtml+xml"],
            sourceOrigins: [.localFile, .remoteURL]
        ),
        capabilities: Set(AdapterCapability.allCases),
        limitations: ["脚本、表单、内嵌框架和自动网络请求被禁用"]
    )

    func probe(_ context: AdapterContext) async throws -> AdapterProbeMatch? {
        guard !TextAdapterCore.isDirectory(context.managedURL) else { return nil }
        let extensionMatches = Self.extensions.contains(context.filenameExtension)
        let mediaMatches = context.declaredMediaType.map {
            descriptor.probeRule.mediaTypes.contains($0)
        } ?? false
        guard extensionMatches || mediaMatches else { return nil }
        let html = try TextAdapterCore.loadText(context.managedURL)
        _ = try HTMLSanitizer.sanitize(html, baseURL: context.source.originURL)
        return AdapterProbeMatch(
            adapterID: descriptor.id,
            confidence: 0.98,
            evidence: [
                ProbeEvidence(
                    id: "\(descriptor.id):html",
                    adapterID: descriptor.id,
                    rule: extensionMatches ? "filename-extension" : "media-type",
                    detail: extensionMatches ? context.filenameExtension : context.declaredMediaType ?? "",
                    confidence: 0.98
                )
            ],
            reason: "HTML 可解析并可净化为受控文档"
        )
    }

    func verifyRevision(in context: AdapterContext) async throws {
        try TextAdapterCore.verifyRevision(context)
    }

    func listContent(
        in context: AdapterContext,
        under locator: Locator?,
        limit: Int
    ) async throws -> [ContentNode] {
        let sanitized = try sanitized(context)
        if sanitized.headings.isEmpty {
            return try TextAdapterCore.list(
                context,
                adapterID: descriptor.id,
                kind: .document,
                limit: limit
            )
        }
        return sanitized.headings.prefix(max(1, limit)).enumerated().map { order, heading in
            let locator = Locator(
                sourceID: context.source.id,
                snapshotID: context.snapshot.id,
                adapterID: descriptor.id,
                payload: [
                    "path": TextAdapterCore.locatorPath(context),
                    "domPath": heading.selector,
                ],
                structuralPath: heading.selector,
                textQuote: TextQuote(prefix: nil, exact: heading.title, suffix: nil),
                fingerprint: AdapterUtilities.sha256(heading.title)
            )
            return ContentNode(
                id: locator.stableID,
                title: heading.title,
                kind: .section,
                locator: locator,
                depth: max(0, heading.level - 1),
                order: order,
                mediaType: "text/html",
                isReadable: true
            )
        }
    }

    func readFragment(
        in context: AdapterContext,
        at locator: Locator,
        maxCharacters: Int
    ) async throws -> Observation {
        try context.validate(locator, adapterID: descriptor.id)
        let sanitized = try sanitized(context)
        var content = sanitized.plainText
        if let quote = locator.textQuote?.exact,
           let range = content.range(of: quote, options: [.caseInsensitive]) {
            content = AdapterUtilities.excerpt(from: content, matching: range, radius: 1_000)
        }
        return AdapterUtilities.makeObservation(
            context: context,
            adapterID: descriptor.id,
            locator: locator,
            mediaType: "text/plain; source=text/html",
            content: content,
            maxCharacters: maxCharacters
        )
    }

    func searchContent(
        in context: AdapterContext,
        query: String,
        limit: Int
    ) async throws -> [ContentSearchHit] {
        let sanitized = try sanitized(context)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var range = sanitized.plainText.startIndex..<sanitized.plainText.endIndex
        var hits: [ContentSearchHit] = []
        while hits.count < limit,
              let match = sanitized.plainText.range(
                of: needle,
                options: [.caseInsensitive],
                range: range
              ) {
            try Task.checkCancellation()
            let excerpt = AdapterUtilities.excerpt(from: sanitized.plainText, matching: match)
            let prefixStart = sanitized.plainText.index(
                match.lowerBound,
                offsetBy: -32,
                limitedBy: sanitized.plainText.startIndex
            ) ?? sanitized.plainText.startIndex
            let suffixEnd = sanitized.plainText.index(
                match.upperBound,
                offsetBy: 32,
                limitedBy: sanitized.plainText.endIndex
            ) ?? sanitized.plainText.endIndex
            let prefixText = String(sanitized.plainText[prefixStart..<match.lowerBound])
            let suffixText = String(sanitized.plainText[match.upperBound..<suffixEnd])
            let locator = Locator(
                sourceID: context.source.id,
                snapshotID: context.snapshot.id,
                adapterID: descriptor.id,
                payload: ["path": TextAdapterCore.locatorPath(context)],
                structuralPath: TextAdapterCore.locatorPath(context),
                textQuote: TextQuote(
                    prefix: prefixText.isEmpty ? nil : prefixText,
                    exact: String(sanitized.plainText[match]),
                    suffix: suffixText.isEmpty ? nil : suffixText
                ),
                fingerprint: AdapterUtilities.sha256(excerpt)
            )
            hits.append(
                ContentSearchHit(
                    id: "\(locator.stableID):\(hits.count)",
                    sourceID: context.source.id,
                    snapshotID: context.snapshot.id,
                    adapterID: descriptor.id,
                    locator: locator,
                    title: sanitized.title.isEmpty ? context.source.displayName : sanitized.title,
                    context: excerpt,
                    rank: 1 / Double(hits.count + 1)
                )
            )
            range = match.upperBound..<sanitized.plainText.endIndex
        }
        return hits
    }

    func presentation(
        in context: AdapterContext,
        at locator: Locator?
    ) async throws -> PresentationDocument {
        let sanitized = try sanitized(context)
        let resolvedLocator = locator ?? TextAdapterCore.rootLocator(
            context,
            adapterID: descriptor.id
        )
        try context.validate(resolvedLocator, adapterID: descriptor.id)
        return PresentationDocument(
            id: "presentation:\(resolvedLocator.stableID)",
            surface: .sanitizedWeb,
            locator: resolvedLocator,
            title: sanitized.title.isEmpty ? context.source.displayName : sanitized.title,
            mediaType: "text/html",
            content: sanitized.documentHTML,
            contentURL: nil,
            baseURL: resourceRoot(for: context),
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
            throw AdapterError.invalidLocator("HTML Source、Adapter 或 schema 不匹配")
        }
        if locator.snapshotID == context.snapshot.id {
            return LocatorResolution(
                state: .current,
                requested: locator,
                resolved: locator,
                reason: "Snapshot 与 Locator 一致"
            )
        }
        let sanitized = try sanitized(context)
        guard let exact = locator.textQuote?.exact, !exact.isEmpty else {
            return LocatorResolution(
                state: .orphaned,
                requested: locator,
                resolved: nil,
                reason: "新 Snapshot 缺少可验证的精确 quote"
            )
        }
        guard sanitized.plainText.contains(exact) else {
            return LocatorResolution(
                state: .orphaned,
                requested: locator,
                resolved: nil,
                reason: "新 Snapshot 中精确 quote 不匹配"
            )
        }
        let domPath = locator.payload["domPath"]
        let domMatches: Bool
        if let domPath, !domPath.isEmpty {
            let document = try SwiftSoup.parse(sanitized.documentHTML)
            domMatches = (try? document.select(domPath).array())?.contains {
                (try? $0.text())?.contains(exact) == true
            } ?? false
        } else {
            domMatches = false
        }
        var payload = locator.payload
        if !domMatches {
            payload.removeValue(forKey: "domPath")
        }
        let relocated = Locator(
            sourceID: context.source.id,
            snapshotID: context.snapshot.id,
            adapterID: descriptor.id,
            payload: payload,
            structuralPath: domMatches ? locator.structuralPath : TextAdapterCore.locatorPath(context),
            textQuote: locator.textQuote,
            fingerprint: locator.fingerprint
        )
        return LocatorResolution(
            state: .relocated,
            requested: locator,
            resolved: relocated,
            reason: domMatches ? "DOM path 与精确 quote 均匹配" : "精确 quote 仍存在"
        )
    }

    private func sanitized(_ context: AdapterContext) throws -> SanitizedHTML {
        let root = resourceRoot(for: context)
        return try HTMLSanitizer.sanitize(
            TextAdapterCore.loadText(context.managedURL),
            baseURL: context.source.originURL,
            managedDocumentURL: context.managedURL,
            managedResourceRoot: root
        )
    }

    private func resourceRoot(for context: AdapterContext) -> URL {
        TextAdapterCore.isDirectory(context.contentRootURL)
            ? context.contentRootURL
            : context.managedURL.deletingLastPathComponent()
    }
}
