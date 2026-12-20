import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ImageAdapter: ProbingAdapter, RevisionAdapter, ListingAdapter, RenderingAdapter, ResolvingAdapter {
    static let id = "onereader.image"
    static let extensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "bmp", "tif", "tiff",
    ]
    let descriptor = AdapterDescriptor(id: id, version: "1.0.0", displayName: "原始图像",
        probeRule: AdapterProbeRule(
            filenameExtensions: extensions,
            mediaTypes: [
                "image/jpeg", "image/png", "image/heic", "image/heif",
                "image/webp", "image/bmp", "image/tiff",
            ],
            sourceOrigins: [.localFile, .remoteURL],
            magicPrefixes: []
        ),
        capabilities: [.probe, .revision, .list, .render, .resolve],
        limitations: ["原始图像没有文字层，可在本机识别后搜索和标注。"])

    static func isSingleFrameImage(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return false
        }
        return CGImageSourceGetCount(source) == 1
    }

    func probe(_ context: AdapterContext) async throws -> AdapterProbeMatch? {
        guard Self.extensions.contains(context.filenameExtension),
              Self.isSingleFrameImage(at: context.managedURL) else { return nil }
        return AdapterProbeMatch(adapterID: Self.id, confidence: 0.99,
            evidence: [ProbeEvidence(id: "image-format", adapterID: Self.id, rule: "imageio", detail: context.filenameExtension, confidence: 0.99)],
            reason: "ImageIO 可读取单张原始图像")
    }

    func verifyRevision(in context: AdapterContext) async throws {
        let digest = AdapterUtilities.sha256(try Data(contentsOf: context.managedURL, options: [.mappedIfSafe]))
        guard context.snapshot.revisionKind != .contentDigest || digest == context.snapshot.revision else {
            throw AdapterError.unsupportedContent("图像与托管快照不一致")
        }
    }

    func listContent(in context: AdapterContext, under locator: Locator?, limit: Int) async throws -> [ContentNode] {
        let mediaType = Self.mediaType(for: context.filenameExtension)
        return [ContentNode(id: locatorFor(context).stableID, title: context.source.displayName, kind: .page,
            locator: locatorFor(context), depth: 0, order: 0, mediaType: mediaType, isReadable: true)]
    }

    func presentation(in context: AdapterContext, at locator: Locator?) async throws -> PresentationDocument {
        let anchor = locator ?? locatorFor(context)
        try context.validate(anchor, adapterID: Self.id)
        let title = anchor.relativePath.map { ($0 as NSString).lastPathComponent } ?? context.source.displayName
        let mediaType = Self.mediaType(for: context.filenameExtension)
        return PresentationDocument(id: "presentation:\(anchor.stableID)", surface: .nativeImage, locator: anchor,
            title: title, mediaType: mediaType, content: nil,
            contentURL: context.managedURL, baseURL: nil, limitations: descriptor.limitations)
    }

    func resolve(_ locator: Locator, in context: AdapterContext) async throws -> LocatorResolution {
        guard locator.sourceID == context.source.id,
              locator.adapterID == Self.id,
              locator.schemaVersion == Locator.currentSchemaVersion else {
            throw AdapterError.invalidLocator("图像 Source、Adapter 或 schema 不匹配")
        }
        guard locator.snapshotID == context.snapshot.id else {
            return LocatorResolution(
                state: .orphaned,
                requested: locator,
                resolved: nil,
                reason: "原始图像快照已变更，几何位置不能自动迁移"
            )
        }
        try context.validate(locator, adapterID: Self.id)
        return LocatorResolution(state: .current, requested: locator, resolved: locator, reason: "原始图像快照一致")
    }

    private func locatorFor(_ context: AdapterContext) -> Locator {
        Locator(sourceID: context.source.id, snapshotID: context.snapshot.id, adapterID: Self.id,
                payload: ["pageIndex": "0"], structuralPath: "image/0")
    }

    static func mediaType(for fileExtension: String) -> String {
        let normalized = fileExtension.lowercased()
        if let mime = UTType(filenameExtension: normalized)?.preferredMIMEType {
            return mime
        }
        return normalized.isEmpty ? "image/png" : "image/\(normalized)"
    }
}
