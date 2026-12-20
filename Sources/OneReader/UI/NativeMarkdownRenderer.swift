#if os(macOS)
import AppKit
private typealias PlatformFont = NSFont
private typealias PlatformColor = NSColor
#else
import UIKit
private typealias PlatformFont = UIFont
private typealias PlatformColor = UIColor
#endif
import Markdown
import ImageIO
import SwiftSoup

private enum PlatformFontTrait {
    case bold
    case italic
}

private extension PlatformColor {
    static var readerLabel: PlatformColor {
#if os(macOS)
        .labelColor
#else
        .label
#endif
    }

    static var readerSecondaryLabel: PlatformColor {
#if os(macOS)
        .secondaryLabelColor
#else
        .secondaryLabel
#endif
    }

    static var readerQuaternaryLabel: PlatformColor {
#if os(macOS)
        .quaternaryLabelColor
#else
        .quaternaryLabel
#endif
    }

    static var readerLink: PlatformColor {
#if os(macOS)
        .linkColor
#else
        .link
#endif
    }

    static var readerSeparator: PlatformColor {
#if os(macOS)
        .separatorColor
#else
        .separator
#endif
    }
}

/// Converts untrusted Markdown into a native, selectable attributed document.
/// Raw HTML and image payloads are never executed or fetched here.
struct NativeMarkdownRenderer: MarkupVisitor {
    typealias Result = NSMutableAttributedString

    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let fontFamily: ReaderFontFamily
    let resourceRootURL: URL?
    let documentBaseURL: URL?
    let maximumImageWidth: CGFloat
    private var sourceIndex: MarkdownUTF16SourceIndex?

    static let maximumSourceImageDimension = 16_384
    static let maximumSourceImagePixels = 64 * 1_024 * 1_024
    static let maximumDecodedImageDimension = 4_096

    struct ImageDecodePlan: Equatable {
        let thumbnailPixelSize: Int
    }

    init(
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        fontFamily: ReaderFontFamily = .serif,
        resourceRootURL: URL? = nil,
        documentBaseURL: URL? = nil,
        maximumImageWidth: CGFloat = 680
    ) {
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
        self.fontFamily = fontFamily
        self.resourceRootURL = resourceRootURL
        self.documentBaseURL = documentBaseURL
        self.maximumImageWidth = maximumImageWidth
    }

    static func imageDecodePlan(
        pixelWidth: Int,
        pixelHeight: Int,
        maximumImageWidth: CGFloat
    ) -> ImageDecodePlan? {
        guard pixelWidth > 0,
              pixelHeight > 0,
              pixelWidth <= maximumSourceImageDimension,
              pixelHeight <= maximumSourceImageDimension,
              pixelWidth <= maximumSourceImagePixels / pixelHeight,
              maximumImageWidth.isFinite,
              maximumImageWidth > 0 else { return nil }
        let target = Int(ceil(maximumImageWidth * 2))
        return ImageDecodePlan(
            thumbnailPixelSize: min(
                maximumDecodedImageDimension,
                max(1, target)
            )
        )
    }

    static func imageDisplaySize(
        pixelWidth: CGFloat,
        pixelHeight: CGFloat,
        maximumImageWidth: CGFloat
    ) -> CGSize? {
        guard pixelWidth.isFinite,
              pixelHeight.isFinite,
              maximumImageWidth.isFinite,
              pixelWidth > 0,
              pixelHeight > 0,
              maximumImageWidth > 0 else { return nil }
        let scale = min(1, maximumImageWidth / pixelWidth)
        return CGSize(width: pixelWidth * scale, height: pixelHeight * scale)
    }

    static func resizeImageAttachments(
        in storage: NSMutableAttributedString,
        maximumImageWidth: CGFloat
    ) {
        guard maximumImageWidth.isFinite, maximumImageWidth > 0 else { return }
        var replacements: [(NSRange, NSTextAttachment)] = []
        storage.enumerateAttribute(
            .attachment,
            in: storage.fullRange,
            options: []
        ) { value, range, _ in
            guard let attachment = value as? NSTextAttachment,
                  let image = attachment.image,
                  let size = imageDisplaySize(
                      pixelWidth: image.size.width,
                      pixelHeight: image.size.height,
                      maximumImageWidth: maximumImageWidth
                  ), abs(attachment.bounds.width - size.width) >= 0.5
                    || abs(attachment.bounds.height - size.height) >= 0.5 else { return }
            attachment.bounds = CGRect(origin: .zero, size: size)
            replacements.append((range, attachment))
        }
        guard !replacements.isEmpty else { return }
        storage.beginEditing()
        for (range, attachment) in replacements {
            storage.addAttribute(.attachment, value: attachment, range: range)
        }
        storage.endEditing()
    }

    mutating func render(_ source: String) -> NSAttributedString {
        sourceIndex = MarkdownUTF16SourceIndex(source: source)
        let document = Markdown.Document(parsing: source)
        let result = visit(document)
        trimTrailingNewlines(result)
        return result
    }

    mutating func defaultVisit(_ markup: any Markup) -> NSMutableAttributedString {
        renderChildren(of: markup)
    }

    mutating func visitDocument(_ document: Markdown.Document) -> NSMutableAttributedString {
        renderChildren(of: document)
    }

    mutating func visitText(_ text: Markdown.Text) -> NSMutableAttributedString {
        mappedAttributed(
            text.string,
            sourceRange: text.range,
            decodesMarkdownText: true
        )
    }

    mutating func visitHeading(_ heading: Heading) -> NSMutableAttributedString {
        let result = renderChildren(of: heading)
        trimTrailingNewlines(result)
        result.append(attributed("\n"))
        let scale: CGFloat
        switch heading.level {
        case 1: scale = 1.72
        case 2: scale = 1.42
        case 3: scale = 1.20
        default: scale = 1.06
        }
        result.addAttributes(
            [
                .font: readerSerifFont(
                    ofSize: fontSize * scale,
                    weight: heading.level <= 2 ? .bold : .semibold
                ),
                .paragraphStyle: paragraphStyle(
                    paragraphSpacingBefore: heading.level <= 2 ? 18 : 12,
                    paragraphSpacing: heading.level <= 2 ? 12 : 8
                ),
            ],
            range: result.fullRange
        )
        return result
    }

    mutating func visitParagraph(_ paragraph: Paragraph) -> NSMutableAttributedString {
        let result = renderChildren(of: paragraph)
        trimTrailingNewlines(result)
        result.append(attributed("\n"))
        result.addAttribute(
            .paragraphStyle,
            value: paragraphStyle(paragraphSpacing: 10),
            range: result.fullRange
        )
        return result
    }

    mutating func visitStrong(_ strong: Strong) -> NSMutableAttributedString {
        applyingFontTrait(.bold, to: renderChildren(of: strong))
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) -> NSMutableAttributedString {
        applyingFontTrait(.italic, to: renderChildren(of: emphasis))
    }

    mutating func visitStrikethrough(
        _ strikethrough: Strikethrough
    ) -> NSMutableAttributedString {
        let result = renderChildren(of: strikethrough)
        result.addAttribute(
            .strikethroughStyle,
            value: NSUnderlineStyle.single.rawValue,
            range: result.fullRange
        )
        return result
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) -> NSMutableAttributedString {
        mappedAttributed(
            inlineCode.code,
            sourceUTF16Range: sourceIndex?.inlineCodeContentRange(
                for: inlineCode.range,
                rendered: inlineCode.code
            ),
            unavailableSourceUTF16Range: sourceIndex?.utf16Range(for: inlineCode.range),
            decodesMarkdownText: false,
            attributes: [
                .font: PlatformFont.monospacedSystemFont(
                    ofSize: max(11, fontSize - 1),
                    weight: .regular
                ),
                .backgroundColor: PlatformColor.readerQuaternaryLabel,
            ]
        )
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> NSMutableAttributedString {
        let code = codeBlock.code.trimmingCharacters(in: .newlines)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: PlatformFont.monospacedSystemFont(
                ofSize: max(11, fontSize - 2),
                weight: .regular
            ),
            .foregroundColor: PlatformColor.readerLabel,
            .backgroundColor: PlatformColor.readerQuaternaryLabel,
            .paragraphStyle: paragraphStyle(
                paragraphSpacingBefore: 8,
                paragraphSpacing: 12,
                firstLineHeadIndent: 12,
                headIndent: 12,
                tailIndent: -12
            ),
        ]
        let result: NSMutableAttributedString
        if let contentRange = sourceIndex?.codeBlockContentRange(for: codeBlock.range) {
            result = mappedAttributed(
                code,
                sourceUTF16Range: contentRange,
                unavailableSourceUTF16Range: sourceIndex?.utf16Range(for: codeBlock.range),
                decodesMarkdownText: false,
                attributes: attributes
            )
        } else if let sourceIndex,
                  let blockRange = sourceIndex.lineAlignedUTF16Range(for: codeBlock.range) {
            let runs = MarkdownLeafSourceMapper.codeBlockLineRuns(
                rendered: code,
                source: sourceIndex.source,
                sourceRange: blockRange
            )
            let candidate = NSMutableAttributedString(string: code, attributes: attributes)
            if !code.isEmpty,
               MarkdownLeafSourceMapper.fullyCovers(
                   renderedUTF16Length: (code as NSString).length,
                   runs: runs
               ) {
                for run in runs {
                    candidate.addAttributes(
                        [
                            .oneReaderSourceUTF16Start: run.source.location,
                            .oneReaderSourceUTF16End: NSMaxRange(run.source),
                        ],
                        range: run.rendered
                    )
                }
            } else {
                markSourceMappingUnavailable(
                    candidate,
                    sourceRange: sourceIndex.utf16Range(for: codeBlock.range)
                )
            }
            result = candidate
        } else {
            result = mappedAttributed(
                code,
                sourceUTF16Range: nil,
                unavailableSourceUTF16Range: sourceIndex?.utf16Range(for: codeBlock.range),
                decodesMarkdownText: false,
                attributes: attributes
            )
        }
        result.append(attributed("\n"))
        return result
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) -> NSMutableAttributedString {
        let result = renderChildren(of: blockQuote)
        trimTrailingNewlines(result)
        result.insert(attributed("│  "), at: 0)
        result.append(attributed("\n"))
        result.addAttributes(
            [
                .foregroundColor: PlatformColor.readerSecondaryLabel,
                .paragraphStyle: paragraphStyle(
                    paragraphSpacingBefore: 8,
                    paragraphSpacing: 10,
                    firstLineHeadIndent: 8,
                    headIndent: 24,
                    tailIndent: -8
                ),
            ],
            range: result.fullRange
        )
        return result
    }

    mutating func visitUnorderedList(
        _ unorderedList: UnorderedList
    ) -> NSMutableAttributedString {
        renderList(unorderedList, startIndex: nil)
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) -> NSMutableAttributedString {
        renderList(orderedList, startIndex: Int(orderedList.startIndex))
    }

    mutating func visitListItem(_ listItem: ListItem) -> NSMutableAttributedString {
        renderChildren(of: listItem)
    }

    mutating func visitLink(_ link: Link) -> NSMutableAttributedString {
        let result = renderChildren(of: link)
        guard let destination = link.destination?.trimmingCharacters(in: .whitespacesAndNewlines),
              !destination.isEmpty else {
            return result
        }
        let targetURL: URL?
        if let url = URL(string: destination),
           let scheme = url.scheme?.lowercased() {
            targetURL = (scheme == "https" || scheme == "http") ? url : nil
        } else if destination.hasPrefix("#") {
            let rawAnchor = String(destination.dropFirst())
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawAnchor.isEmpty {
                var allowed = CharacterSet.urlPathAllowed
                allowed.remove(charactersIn: "/?#")
                let encoded = (rawAnchor.removingPercentEncoding ?? rawAnchor)
                    .addingPercentEncoding(withAllowedCharacters: allowed) ?? rawAnchor
                targetURL = URL(string: "onereader-link://anchor/\(encoded)")
            } else {
                targetURL = nil
            }
        } else {
            targetURL = resolveRelativeLinkURL(for: destination)
        }
        guard let targetURL else { return result }
        result.addAttributes(
            [
                .link: targetURL,
                .foregroundColor: PlatformColor.readerLink,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ],
            range: result.fullRange
        )
        return result
    }

    mutating func visitImage(_ image: Image) -> NSMutableAttributedString {
        let alt = renderChildren(of: image)
        trimTrailingNewlines(alt)
        if let attachment = imageAttachment(for: image.source) {
            let result = NSMutableAttributedString(attachment: attachment)
            if !alt.string.isEmpty {
                let caption = attributed("\n\(alt.string)\n")
                caption.addAttributes(
                    [
                        .font: PlatformFont.systemFont(ofSize: max(11, fontSize - 2)),
                        .foregroundColor: PlatformColor.readerSecondaryLabel,
                        .paragraphStyle: paragraphStyle(paragraphSpacing: 10),
                    ],
                    range: caption.fullRange
                )
                result.append(caption)
            }
            markSourceMappingUnavailable(
                result,
                sourceRange: sourceIndex?.utf16Range(for: image.range)
            )
            return result
        }
        let result = attributed("［")
        result.append(alt.string.isEmpty ? attributed("图片暂不可用") : alt)
        result.append(attributed("］"))
        result.addAttributes(
            [
                .font: PlatformFont.systemFont(ofSize: max(11, fontSize - 1)),
                .foregroundColor: PlatformColor.readerSecondaryLabel,
            ],
            range: result.fullRange
        )
        return result
    }

    mutating func visitTable(_ table: Table) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(string: "")
        result.append(renderTableRow(Array(table.head.cells), isHeader: true))
        for row in table.body.rows {
            result.append(renderTableRow(Array(row.cells), isHeader: false))
        }
        result.append(attributed("\n"))
        return result
    }

    mutating func visitSoftBreak(_ softBreak: SoftBreak) -> NSMutableAttributedString {
        attributed(" ")
    }

    mutating func visitLineBreak(_ lineBreak: LineBreak) -> NSMutableAttributedString {
        attributed("\n")
    }

    mutating func visitThematicBreak(
        _ thematicBreak: ThematicBreak
    ) -> NSMutableAttributedString {
        NSMutableAttributedString(
            string: "────────────────────────\n",
            attributes: [
                .font: PlatformFont.systemFont(ofSize: max(10, fontSize - 3)),
                .foregroundColor: PlatformColor.readerSeparator,
                .paragraphStyle: paragraphStyle(
                    paragraphSpacingBefore: 10,
                    paragraphSpacing: 10
                ),
            ]
        )
    }

    mutating func visitHTMLBlock(_ html: HTMLBlock) -> NSMutableAttributedString {
        let extracted = (try? HTMLSanitizer.sanitize(html.rawHTML, baseURL: nil).plainText)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !extracted.isEmpty else {
            return NSMutableAttributedString(string: "")
        }
        let result = attributed(extracted + "\n")
        result.addAttributes(
            [
                .foregroundColor: PlatformColor.readerSecondaryLabel,
                .paragraphStyle: paragraphStyle(paragraphSpacing: 10),
            ],
            range: result.fullRange
        )
        markSourceMappingUnavailable(
            result,
            sourceRange: sourceIndex?.utf16Range(for: html.range)
        )
        return result
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) -> NSMutableAttributedString {
        let trimmed = inlineHTML.rawHTML
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if trimmed == "<br>" || trimmed == "<br/>" || trimmed == "<br />" {
            let result = attributed("\n")
            markSourceMappingUnavailable(
                result,
                sourceRange: sourceIndex?.utf16Range(for: inlineHTML.range)
            )
            return result
        }
        return NSMutableAttributedString(string: "")
    }

    mutating func visitTableRow(_ tableRow: Table.Row) -> NSMutableAttributedString {
        let result = renderChildren(of: tableRow)
        trimTrailingCharacters(CharacterSet(charactersIn: "\t"), in: result)
        result.append(attributed("\n"))
        return result
    }

    mutating func visitTableCell(_ tableCell: Table.Cell) -> NSMutableAttributedString {
        renderChildren(of: tableCell)
    }

    private mutating func renderTableRow(
        _ cells: [Table.Cell],
        isHeader: Bool
    ) -> NSMutableAttributedString {
        let row = attributed("│ ")
        for (index, cell) in cells.enumerated() {
            var body = renderChildren(of: cell)
            trimTrailingNewlines(body)
            if isHeader { body = applyingFontTrait(.bold, to: body) }
            row.append(body)
            row.append(attributed(index == cells.count - 1 ? " │\n" : " │ "))
        }
        row.addAttributes(
            [
                .backgroundColor: PlatformColor.readerQuaternaryLabel,
                .paragraphStyle: paragraphStyle(
                    paragraphSpacing: isHeader ? 2 : 0,
                    firstLineHeadIndent: 8,
                    headIndent: 8,
                    tailIndent: -8
                ),
            ],
            range: row.fullRange
        )
        return row
    }

    private func resolveRelativeLinkURL(for destination: String) -> URL? {
        guard let resourceRootURL,
              !destination.hasPrefix("/"),
              !destination.hasPrefix("~"),
              !destination.contains("://") else { return nil }
        let fragmentParts = destination.split(
            separator: "#",
            maxSplits: 1,
            omittingEmptySubsequences: false
        )
        let beforeFragment = String(fragmentParts[0])
        let rawFragment = fragmentParts.count == 2 ? String(fragmentParts[1]) : nil
        let pathPart = beforeFragment.split(
            separator: "?",
            maxSplits: 1,
            omittingEmptySubsequences: false
        )[0]
        guard let decoded = String(pathPart).removingPercentEncoding,
              !decoded.isEmpty,
              !decoded.hasPrefix("/"),
              !decoded.hasPrefix("~"),
              !decoded.contains("\\") else { return nil }
        let root = resourceRootURL.standardizedFileURL.resolvingSymlinksInPath()
        let documentBase = (documentBaseURL ?? root)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard documentBase.pathComponents.starts(with: root.pathComponents) else {
            return nil
        }
        let requested = documentBase
            .appendingPathComponent(decoded)
            .standardizedFileURL
        guard requested.pathComponents.starts(with: root.pathComponents),
              requested.resolvingSymlinksInPath() == requested,
              FileManager.default.fileExists(atPath: requested.path) else {
            return nil
        }
        let relativeComponents = Array(requested.pathComponents.dropFirst(root.pathComponents.count))
        guard !relativeComponents.isEmpty else { return nil }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        let encodedPath = relativeComponents.map {
            $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0
        }.joined(separator: "/")
        var components = URLComponents()
        components.scheme = "onereader-link"
        components.host = "relative"
        components.percentEncodedPath = "/" + encodedPath
        if let rawFragment, !rawFragment.isEmpty {
            let decodedFragment = rawFragment.removingPercentEncoding ?? rawFragment
            components.fragment = decodedFragment
        }
        return components.url
    }

    private func imageAttachment(for source: String?) -> NSTextAttachment? {
        guard let source,
              let resourceRootURL,
              !source.hasPrefix("/"),
              !source.hasPrefix("~"),
              !source.contains("://") else { return nil }
        let path = source
            .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        guard let decoded = String(path).removingPercentEncoding,
              !decoded.hasPrefix("/"),
              !decoded.hasPrefix("~"),
              !decoded.contains("\\") else { return nil }
        let root = resourceRootURL.standardizedFileURL.resolvingSymlinksInPath()
        let documentBase = (documentBaseURL ?? root)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard documentBase.pathComponents.starts(with: root.pathComponents) else {
            return nil
        }
        let requested = documentBase
            .appendingPathComponent(decoded, isDirectory: false)
            .standardizedFileURL
        guard requested.pathComponents.starts(with: root.pathComponents) else {
            return nil
        }
        let components = Array(requested.pathComponents.dropFirst(root.pathComponents.count))
        guard !components.isEmpty else { return nil }

        var request = URLComponents()
        request.scheme = "onereader-content"
        request.host = "local"
        request.path = "/" + components.joined(separator: "/")
        guard let requestURL = request.url,
              let resource = try? ReadOnlyContentResourceLoader(rootURL: resourceRootURL)
                .resolve(requestURL: requestURL),
              resource.mediaType.hasPrefix("image/") else { return nil }
        guard let source = CGImageSourceCreateWithURL(
            resource.fileURL as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
            as? [CFString: Any],
              let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              let plan = Self.imageDecodePlan(
                  pixelWidth: pixelWidth,
                  pixelHeight: pixelHeight,
                  maximumImageWidth: maximumImageWidth
              ),
              let decoded = CGImageSourceCreateThumbnailAtIndex(
                  source,
                  0,
                  [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: plan.thumbnailPixelSize,
                      kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary
              ), decoded.width > 0, decoded.height > 0 else { return nil }
        let decodedWidth = CGFloat(decoded.width)
        let decodedHeight = CGFloat(decoded.height)
        guard let displaySize = Self.imageDisplaySize(
            pixelWidth: decodedWidth,
            pixelHeight: decodedHeight,
            maximumImageWidth: maximumImageWidth
        ) else { return nil }
#if os(macOS)
        let image = NSImage(
            cgImage: decoded,
            size: NSSize(width: decodedWidth, height: decodedHeight)
        )
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(
            x: 0,
            y: 0,
            width: displaySize.width,
            height: displaySize.height
        )
#else
        let attachment = NSTextAttachment()
        attachment.image = UIImage(cgImage: decoded)
        attachment.bounds = CGRect(
            x: 0,
            y: 0,
            width: displaySize.width,
            height: displaySize.height
        )
#endif
        return attachment
    }

    private mutating func renderChildren(
        of markup: any Markup
    ) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(string: "")
        for child in markup.children {
            result.append(visit(child))
        }
        return result
    }

    private mutating func renderList(
        _ markup: any Markup,
        startIndex: Int?
    ) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(string: "")
        var itemIndex = startIndex ?? 1
        for child in markup.children {
            guard let item = child as? ListItem else { continue }
            let body = visitListItem(item)
            trimTrailingNewlines(body)
            let prefix = startIndex == nil ? "•  " : "\(itemIndex).  "
            body.insert(attributed(prefix), at: 0)
            body.append(attributed("\n"))
            body.addAttribute(
                .paragraphStyle,
                value: paragraphStyle(
                    paragraphSpacing: 4,
                    firstLineHeadIndent: 8,
                    headIndent: 28,
                    tailIndent: -8
                ),
                range: body.fullRange
            )
            result.append(body)
            itemIndex += 1
        }
        result.append(attributed("\n"))
        return result
    }

    private func attributed(_ string: String) -> NSMutableAttributedString {
        NSMutableAttributedString(
            string: string,
            attributes: [
                .font: readerSerifFont(ofSize: fontSize),
                .foregroundColor: PlatformColor.readerLabel,
            ]
        )
    }

    private mutating func mappedAttributed(
        _ string: String,
        sourceRange: SourceRange?,
        decodesMarkdownText: Bool,
        attributes: [NSAttributedString.Key: Any]? = nil
    ) -> NSMutableAttributedString {
        mappedAttributed(
            string,
            sourceUTF16Range: sourceIndex?.utf16Range(for: sourceRange),
            unavailableSourceUTF16Range: sourceIndex?.utf16Range(for: sourceRange),
            decodesMarkdownText: decodesMarkdownText,
            attributes: attributes
        )
    }

    private mutating func mappedAttributed(
        _ string: String,
        sourceUTF16Range: NSRange?,
        unavailableSourceUTF16Range: NSRange? = nil,
        decodesMarkdownText: Bool,
        attributes: [NSAttributedString.Key: Any]? = nil
    ) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(
            string: string,
            attributes: attributes ?? [
                .font: readerSerifFont(ofSize: fontSize),
                .foregroundColor: PlatformColor.readerLabel,
            ]
        )
        guard !string.isEmpty else { return result }
        guard let sourceIndex,
              let sourceUTF16Range else {
            markSourceMappingUnavailable(
                result,
                sourceRange: unavailableSourceUTF16Range
            )
            return result
        }
        let runs = MarkdownLeafSourceMapper.runs(
            rendered: string,
            source: sourceIndex.source,
            sourceRange: sourceUTF16Range,
            decodesMarkdownText: decodesMarkdownText
        )
        guard MarkdownLeafSourceMapper.fullyCovers(
            renderedUTF16Length: (string as NSString).length,
            runs: runs
        ) else {
            markSourceMappingUnavailable(
                result,
                sourceRange: unavailableSourceUTF16Range ?? sourceUTF16Range
            )
            return result
        }
        for run in runs {
            result.addAttributes(
                [
                    .oneReaderSourceUTF16Start: run.source.location,
                    .oneReaderSourceUTF16End: NSMaxRange(run.source),
                ],
                range: run.rendered
            )
        }
        return result
    }

    private func markSourceMappingUnavailable(
        _ result: NSMutableAttributedString,
        sourceRange: NSRange?
    ) {
        guard result.length > 0 else { return }
        var attributes: [NSAttributedString.Key: Any] = [
            .oneReaderSourceMappingUnavailable: true,
        ]
        if let sourceRange {
            attributes[.oneReaderSourceUTF16Start] = sourceRange.location
            attributes[.oneReaderSourceUTF16End] = NSMaxRange(sourceRange)
        }
        result.addAttributes(attributes, range: result.fullRange)
    }

    private func paragraphStyle(
        paragraphSpacingBefore: CGFloat = 0,
        paragraphSpacing: CGFloat = 0,
        firstLineHeadIndent: CGFloat = 0,
        headIndent: CGFloat = 0,
        tailIndent: CGFloat = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacingBefore = paragraphSpacingBefore
        style.paragraphSpacing = paragraphSpacing
        style.firstLineHeadIndent = firstLineHeadIndent
        style.headIndent = headIndent
        style.tailIndent = tailIndent
        style.lineBreakMode = .byWordWrapping
        return style
    }

    private func applyingFontTrait(
        _ trait: PlatformFontTrait,
        to result: NSMutableAttributedString
    ) -> NSMutableAttributedString {
        let snapshot = NSAttributedString(attributedString: result)
        snapshot.enumerateAttribute(.font, in: snapshot.fullRange) { value, range, _ in
            let font = (value as? PlatformFont) ?? PlatformFont.systemFont(ofSize: fontSize)
#if os(macOS)
            let mask: NSFontTraitMask = trait == .bold ? .boldFontMask : .italicFontMask
            let converted = NSFontManager.shared.convert(font, toHaveTrait: mask)
#else
            var symbolicTraits = font.fontDescriptor.symbolicTraits
            symbolicTraits.insert(trait == .bold ? .traitBold : .traitItalic)
            let descriptor = font.fontDescriptor.withSymbolicTraits(symbolicTraits)
                ?? font.fontDescriptor
            let converted = PlatformFont(descriptor: descriptor, size: font.pointSize)
#endif
            result.addAttribute(.font, value: converted, range: range)
        }
        return result
    }

    private func readerSerifFont(
        ofSize size: CGFloat,
        weight: PlatformFont.Weight = .regular
    ) -> PlatformFont {
        switch fontFamily {
        case .monospaced:
            return PlatformFont.monospacedSystemFont(ofSize: size, weight: weight)
        case .sansSerif:
            return PlatformFont.systemFont(ofSize: size, weight: weight)
        case .serif:
            let system = PlatformFont.systemFont(ofSize: size, weight: weight)
            guard let descriptor = system.fontDescriptor.withDesign(.serif) else {
                return system
            }
#if os(macOS)
            return PlatformFont(descriptor: descriptor, size: size) ?? system
#else
            return PlatformFont(descriptor: descriptor, size: size)
#endif
        }
    }

    private func trimTrailingNewlines(_ value: NSMutableAttributedString) {
        trimTrailingCharacters(.newlines, in: value)
    }

    private func trimTrailingCharacters(
        _ characters: CharacterSet,
        in value: NSMutableAttributedString
    ) {
        while let scalar = value.string.unicodeScalars.last,
              characters.contains(scalar) {
            let string = value.string as NSString
            let range = string.rangeOfComposedCharacterSequence(at: string.length - 1)
            value.deleteCharacters(in: range)
        }
    }
}

private struct MarkdownUTF16SourceIndex {
    let source: String
    private let lineStartUTF8Offsets: [Int]
    private let utf8Count: Int

    init(source: String) {
        self.source = source
        let bytes = Array(source.utf8)
        var starts = [0]
        for (offset, byte) in bytes.enumerated() where byte == 0x0A {
            starts.append(offset + 1)
        }
        lineStartUTF8Offsets = starts
        utf8Count = bytes.count
    }

    func utf16Range(for range: SourceRange?) -> NSRange? {
        guard let range,
              let lower = utf16Offset(for: range.lowerBound),
              let upper = utf16Offset(for: range.upperBound),
              upper >= lower else { return nil }
        return NSRange(location: lower, length: upper - lower)
    }

    func lineAlignedUTF16Range(for range: SourceRange?) -> NSRange? {
        guard let range,
              let lineStart = utf16Offset(for: SourceLocation(line: range.lowerBound.line, column: 1, source: range.lowerBound.source)),
              let upper = utf16Offset(for: range.upperBound),
              upper >= lineStart else { return nil }
        return NSRange(location: lineStart, length: upper - lineStart)
    }

    func inlineCodeContentRange(
        for range: SourceRange?,
        rendered: String
    ) -> NSRange? {
        guard let fullRange = utf16Range(for: range) else { return nil }
        let value = source as NSString
        guard NSMaxRange(fullRange) <= value.length else { return nil }
        let raw = value.substring(with: fullRange) as NSString
        guard raw.length >= 2, raw.character(at: 0) == 0x60 else { return nil }

        var openingLength = 0
        while openingLength < raw.length, raw.character(at: openingLength) == 0x60 {
            openingLength += 1
        }
        var closingStart = raw.length
        while closingStart > openingLength, raw.character(at: closingStart - 1) == 0x60 {
            closingStart -= 1
        }
        guard raw.length - closingStart == openingLength,
              closingStart >= openingLength else { return nil }
        var contentStart = openingLength
        var contentEnd = closingStart
        let content = NSRange(
            location: contentStart,
            length: contentEnd - contentStart
        )
        guard raw.rangeOfCharacter(
            from: .newlines,
            options: [],
            range: content
        ).location == NSNotFound else { return nil }

        if contentEnd - contentStart >= 2,
           raw.character(at: contentStart) == 0x20,
           raw.character(at: contentEnd - 1) == 0x20 {
            let allSpaces = (contentStart..<contentEnd).allSatisfy {
                raw.character(at: $0) == 0x20
            }
            if !allSpaces {
                contentStart += 1
                contentEnd -= 1
            }
        }
        let normalizedRange = NSRange(
            location: contentStart,
            length: contentEnd - contentStart
        )
        guard raw.substring(with: normalizedRange) == rendered else { return nil }
        return NSRange(
            location: fullRange.location + normalizedRange.location,
            length: normalizedRange.length
        )
    }

    func codeBlockContentRange(for range: SourceRange?) -> NSRange? {
        guard let fullRange = utf16Range(for: range) else { return nil }
        let value = source as NSString
        guard NSMaxRange(fullRange) <= value.length else { return nil }
        guard fullRange.location == 0
                || value.character(at: fullRange.location - 1) == 0x0A
                || value.character(at: fullRange.location - 1) == 0x0D else {
            // swift-markdown may exclude opening-fence indentation from its range.
            return nil
        }
        let raw = value.substring(with: fullRange) as NSString
        let lines = Self.lineRanges(in: raw)
        guard let openingLine = lines.first else { return fullRange }
        let openingContent = Self.contentRange(of: openingLine, in: raw)
        var cursor = openingContent.location
        var leadingSpaces = 0
        while cursor < NSMaxRange(openingContent),
              raw.character(at: cursor) == 0x20,
              leadingSpaces < 4 {
            leadingSpaces += 1
            cursor += 1
        }
        guard leadingSpaces == 0,
              cursor < NSMaxRange(openingContent),
              raw.character(at: cursor) == 0x60 || raw.character(at: cursor) == 0x7E else {
            // Indented blocks and indented fences normalize structural spaces.
            return nil
        }
        let fenceCharacter = raw.character(at: cursor)
        var openingFenceLength = 0
        while cursor + openingFenceLength < NSMaxRange(openingContent),
              raw.character(at: cursor + openingFenceLength) == fenceCharacter {
            openingFenceLength += 1
        }
        guard openingFenceLength >= 3 else { return nil }

        let contentStart = NSMaxRange(openingLine)
        var contentEnd = raw.length
        for line in lines.dropFirst().reversed() {
            let lineContent = Self.contentRange(of: line, in: raw)
            var closingCursor = lineContent.location
            var closingLeadingSpaces = 0
            while closingCursor < NSMaxRange(lineContent),
                  raw.character(at: closingCursor) == 0x20,
                  closingLeadingSpaces < 4 {
                closingLeadingSpaces += 1
                closingCursor += 1
            }
            guard closingLeadingSpaces <= 3 else { continue }
            var closingFenceLength = 0
            while closingCursor + closingFenceLength < NSMaxRange(lineContent),
                  raw.character(at: closingCursor + closingFenceLength) == fenceCharacter {
                closingFenceLength += 1
            }
            guard closingFenceLength >= openingFenceLength else { continue }
            let suffixStart = closingCursor + closingFenceLength
            let suffixRange = NSRange(
                location: suffixStart,
                length: NSMaxRange(lineContent) - suffixStart
            )
            guard Self.containsOnlyHorizontalWhitespace(suffixRange, in: raw) else { continue }
            contentEnd = line.location
            break
        }
        guard contentEnd >= contentStart else { return nil }
        return NSRange(
            location: fullRange.location + contentStart,
            length: contentEnd - contentStart
        )
    }

    private static func lineRanges(in value: NSString) -> [NSRange] {
        guard value.length > 0 else { return [] }
        var result: [NSRange] = []
        var start = 0
        while start < value.length {
            var end = start
            while end < value.length,
                  value.character(at: end) != 0x0A,
                  value.character(at: end) != 0x0D {
                end += 1
            }
            if end < value.length {
                if value.character(at: end) == 0x0D,
                   end + 1 < value.length,
                   value.character(at: end + 1) == 0x0A {
                    end += 2
                } else {
                    end += 1
                }
            }
            result.append(NSRange(location: start, length: end - start))
            start = end
        }
        return result
    }

    private static func contentRange(of line: NSRange, in value: NSString) -> NSRange {
        var end = NSMaxRange(line)
        if end > line.location, value.character(at: end - 1) == 0x0A {
            end -= 1
        }
        if end > line.location, value.character(at: end - 1) == 0x0D {
            end -= 1
        }
        return NSRange(location: line.location, length: end - line.location)
    }

    private static func containsOnlyHorizontalWhitespace(
        _ range: NSRange,
        in value: NSString
    ) -> Bool {
        guard range.length > 0 else { return true }
        for offset in range.location..<NSMaxRange(range) {
            let character = value.character(at: offset)
            if character != 0x20, character != 0x09 { return false }
        }
        return true
    }

    private func utf16Offset(for location: SourceLocation) -> Int? {
        guard location.line > 0,
              location.line <= lineStartUTF8Offsets.count,
              location.column > 0 else { return nil }
        let byteOffset = lineStartUTF8Offsets[location.line - 1] + location.column - 1
        guard byteOffset >= 0, byteOffset <= utf8Count else { return nil }
        let utf8 = source.utf8
        let utf8Index = utf8.index(utf8.startIndex, offsetBy: byteOffset)
        guard let stringIndex = String.Index(utf8Index, within: source) else { return nil }
        return stringIndex.utf16Offset(in: source)
    }
}

private enum MarkdownLeafSourceMapper {
    struct Run {
        let rendered: NSRange
        let source: NSRange
    }

    static func runs(
        rendered: String,
        source: String,
        sourceRange: NSRange,
        decodesMarkdownText: Bool
    ) -> [Run] {
        let sourceValue = source as NSString
        let renderedValue = rendered as NSString
        guard sourceRange.location != NSNotFound,
              NSMaxRange(sourceRange) <= sourceValue.length else { return [] }
        let raw = sourceValue.substring(with: sourceRange) as NSString
        var sourceOffset = 0
        var renderedOffset = 0
        var result: [Run] = []

        while sourceOffset < raw.length, renderedOffset < renderedValue.length {
            let renderedCharacterRange = renderedValue.rangeOfComposedCharacterSequence(
                at: renderedOffset
            )
            let renderedCharacter = renderedValue.substring(with: renderedCharacterRange)

            if decodesMarkdownText,
               raw.character(at: sourceOffset) == 0x5C,
               sourceOffset + 1 < raw.length {
                let escapedRange = raw.rangeOfComposedCharacterSequence(at: sourceOffset + 1)
                if raw.substring(with: escapedRange) == renderedCharacter {
                    result.append(Run(
                        rendered: renderedCharacterRange,
                        source: NSRange(
                            location: sourceRange.location + sourceOffset,
                            length: NSMaxRange(escapedRange) - sourceOffset
                        )
                    ))
                    sourceOffset = NSMaxRange(escapedRange)
                    renderedOffset = NSMaxRange(renderedCharacterRange)
                    continue
                }
            }

            if decodesMarkdownText,
               raw.character(at: sourceOffset) == 0x26,
               let entity = entityRun(
                   raw: raw,
                   sourceOffset: sourceOffset,
                   rendered: renderedValue,
                   renderedOffset: renderedOffset,
                   sourceBase: sourceRange.location
               ) {
                result.append(entity.run)
                sourceOffset = entity.nextSourceOffset
                renderedOffset = entity.nextRenderedOffset
                continue
            }

            let sourceCharacterRange = raw.rangeOfComposedCharacterSequence(at: sourceOffset)
            if raw.substring(with: sourceCharacterRange) == renderedCharacter {
                result.append(Run(
                    rendered: renderedCharacterRange,
                    source: NSRange(
                        location: sourceRange.location + sourceCharacterRange.location,
                        length: sourceCharacterRange.length
                    )
                ))
                sourceOffset = NSMaxRange(sourceCharacterRange)
                renderedOffset = NSMaxRange(renderedCharacterRange)
            } else {
                sourceOffset = NSMaxRange(sourceCharacterRange)
            }
        }
        return result
    }

    static func codeBlockLineRuns(
        rendered: String,
        source: String,
        sourceRange: NSRange
    ) -> [Run] {
        let sourceValue = source as NSString
        let renderedValue = rendered as NSString
        guard renderedValue.length > 0,
              sourceRange.location != NSNotFound,
              NSMaxRange(sourceRange) <= sourceValue.length else { return [] }
        let raw = sourceValue.substring(with: sourceRange) as NSString
        let rawLines = splitLineRanges(in: raw)
        let renderedLines = splitLineRanges(in: renderedValue)
        guard !rawLines.isEmpty, !renderedLines.isEmpty else { return [] }

        var contentRawLines = rawLines
        // Detect blockquote-prefixed fenced block (0 fence indent after `> `).
        // Deliberately reject indented fences (1..3 spaces before fence) so
        // fence-indentation stripping fails closed.
        if let first = contentRawLines.first {
            let firstContent = stripNewlines(first, in: raw)
            if let stripped = stripBlockquotePrefix(firstContent, in: raw) {
                if let fence = parseUnindentedFence(stripped.range, in: raw) {
                    guard stripped.quoteDepth > 0 else { return [] }
                    contentRawLines.removeFirst()
                    if let last = contentRawLines.last {
                        let lastContent = stripNewlines(last, in: raw)
                        if let lastStripped = stripBlockquotePrefix(lastContent, in: raw),
                           lastStripped.quoteDepth == stripped.quoteDepth,
                           isClosingFence(lastStripped.range, in: raw, character: fence.character, minimumLength: fence.length) {
                            contentRawLines.removeLast()
                        }
                    }
                    return matchCodeLines(
                        renderedValue: renderedValue,
                        renderedLines: renderedLines,
                        raw: raw,
                        rawLines: contentRawLines,
                        sourceBase: sourceRange.location,
                        mode: .blockquoteFenced(depth: stripped.quoteDepth)
                    )
                }
            }
        }

        // Reject any line starting with 1..3 spaces + fence (indented fence).
        if let first = contentRawLines.first {
            let firstContent = stripNewlines(first, in: raw)
            var cursor = firstContent.location
            var spaces = 0
            while cursor < NSMaxRange(firstContent), raw.character(at: cursor) == 0x20, spaces < 4 {
                spaces += 1
                cursor += 1
            }
            if spaces > 0 && spaces < 4,
               cursor < NSMaxRange(firstContent),
               raw.character(at: cursor) == 0x60 || raw.character(at: cursor) == 0x7E {
                return []
            }
        }

        // Indented code block (4 spaces per line, optionally inside blockquote).
        return matchCodeLines(
            renderedValue: renderedValue,
            renderedLines: renderedLines,
            raw: raw,
            rawLines: contentRawLines,
            sourceBase: sourceRange.location,
            mode: .indentedCode
        )
    }

    private enum CodeLineMatchMode {
        case blockquoteFenced(depth: Int)
        case indentedCode
    }

    private static func matchCodeLines(
        renderedValue: NSString,
        renderedLines: [NSRange],
        raw: NSString,
        rawLines: [NSRange],
        sourceBase: Int,
        mode: CodeLineMatchMode
    ) -> [Run] {
        // Trim leading and trailing blank raw lines that correspond to
        // `codeBlock.code.trimmingCharacters(in: .newlines)`.
        var trimmedRawLines = rawLines
        while let first = trimmedRawLines.first,
              let stripped = stripCodePrefix(stripNewlines(first, in: raw), in: raw, mode: mode),
              stripped.length == 0 {
            trimmedRawLines.removeFirst()
        }
        while let last = trimmedRawLines.last,
              let stripped = stripCodePrefix(stripNewlines(last, in: raw), in: raw, mode: mode),
              stripped.length == 0 {
            trimmedRawLines.removeLast()
        }
        guard trimmedRawLines.count == renderedLines.count else { return [] }
        var runs: [Run] = []
        for (renderedLine, rawLine) in zip(renderedLines, trimmedRawLines) {
            let renderedContent = stripNewlines(renderedLine, in: renderedValue)
            let rawContent = stripNewlines(rawLine, in: raw)
            guard let strippedRaw = stripCodePrefix(rawContent, in: raw, mode: mode) else {
                return []
            }
            guard strippedRaw.length == renderedContent.length,
                  raw.substring(with: strippedRaw) == renderedValue.substring(with: renderedContent) else {
                return []
            }
            if renderedContent.length > 0 {
                runs.append(Run(
                    rendered: renderedContent,
                    source: NSRange(
                        location: sourceBase + strippedRaw.location,
                        length: strippedRaw.length
                    )
                ))
            }
            let renderedNewlineStart = NSMaxRange(renderedContent)
            let renderedNewlineLength = NSMaxRange(renderedLine) - renderedNewlineStart
            if renderedNewlineLength > 0 {
                let rawNewlineStart = NSMaxRange(rawContent)
                let rawNewlineLength = NSMaxRange(rawLine) - rawNewlineStart
                guard rawNewlineLength > 0 else { return [] }
                runs.append(Run(
                    rendered: NSRange(location: renderedNewlineStart, length: renderedNewlineLength),
                    source: NSRange(location: sourceBase + rawNewlineStart, length: rawNewlineLength)
                ))
            }
        }
        return runs
    }

    private static func stripCodePrefix(
        _ contentRange: NSRange,
        in raw: NSString,
        mode: CodeLineMatchMode
    ) -> NSRange? {
        switch mode {
        case .blockquoteFenced(let expectedDepth):
            guard let stripped = stripBlockquotePrefix(contentRange, in: raw),
                  stripped.quoteDepth == expectedDepth else { return nil }
            return stripped.range
        case .indentedCode:
            guard let stripped = stripBlockquotePrefix(contentRange, in: raw) else { return nil }
            var cursor = stripped.range.location
            let end = NSMaxRange(stripped.range)
            if cursor == end { return stripped.range }
            var spaces = 0
            while cursor < end, raw.character(at: cursor) == 0x20, spaces < 4 {
                spaces += 1
                cursor += 1
            }
            guard spaces == 4 else { return nil }
            return NSRange(location: cursor, length: end - cursor)
        }
    }

    private static func stripBlockquotePrefix(
        _ range: NSRange,
        in raw: NSString
    ) -> (quoteDepth: Int, range: NSRange)? {
        var cursor = range.location
        let end = NSMaxRange(range)
        var depth = 0
        while cursor < end {
            var probe = cursor
            var leadSpaces = 0
            while probe < end, raw.character(at: probe) == 0x20, leadSpaces < 3 {
                leadSpaces += 1
                probe += 1
            }
            guard probe < end, raw.character(at: probe) == 0x3E else { break }
            depth += 1
            cursor = probe + 1
            if cursor < end, raw.character(at: cursor) == 0x20 {
                cursor += 1
            }
        }
        return (depth, NSRange(location: cursor, length: end - cursor))
    }

    private static func parseUnindentedFence(
        _ range: NSRange,
        in raw: NSString
    ) -> (character: unichar, length: Int)? {
        guard range.length >= 3 else { return nil }
        let first = raw.character(at: range.location)
        guard first == 0x60 || first == 0x7E else { return nil }
        var length = 0
        while range.location + length < NSMaxRange(range),
              raw.character(at: range.location + length) == first {
            length += 1
        }
        return length >= 3 ? (first, length) : nil
    }

    private static func isClosingFence(
        _ range: NSRange,
        in raw: NSString,
        character: unichar,
        minimumLength: Int
    ) -> Bool {
        var cursor = range.location
        let end = NSMaxRange(range)
        var count = 0
        while cursor < end, raw.character(at: cursor) == character {
            count += 1
            cursor += 1
        }
        guard count >= minimumLength else { return false }
        while cursor < end {
            let ch = raw.character(at: cursor)
            if ch != 0x20 && ch != 0x09 { return false }
            cursor += 1
        }
        return true
    }

    private static func splitLineRanges(in value: NSString) -> [NSRange] {
        guard value.length > 0 else { return [] }
        var result: [NSRange] = []
        var start = 0
        while start < value.length {
            var end = start
            while end < value.length,
                  value.character(at: end) != 0x0A,
                  value.character(at: end) != 0x0D {
                end += 1
            }
            if end < value.length {
                if value.character(at: end) == 0x0D,
                   end + 1 < value.length,
                   value.character(at: end + 1) == 0x0A {
                    end += 2
                } else {
                    end += 1
                }
            }
            result.append(NSRange(location: start, length: end - start))
            start = end
        }
        return result
    }

    private static func stripNewlines(_ range: NSRange, in value: NSString) -> NSRange {
        var end = NSMaxRange(range)
        if end > range.location, value.character(at: end - 1) == 0x0A { end -= 1 }
        if end > range.location, value.character(at: end - 1) == 0x0D { end -= 1 }
        return NSRange(location: range.location, length: end - range.location)
    }

    static func fullyCovers(renderedUTF16Length: Int, runs: [Run]) -> Bool {
        guard renderedUTF16Length > 0, !runs.isEmpty else { return false }
        var coveredEnd = 0
        for run in runs {
            guard run.rendered.length > 0,
                  run.rendered.location == coveredEnd else { return false }
            coveredEnd = NSMaxRange(run.rendered)
        }
        return coveredEnd == renderedUTF16Length
    }

    private static func entityRun(
        raw: NSString,
        sourceOffset: Int,
        rendered: NSString,
        renderedOffset: Int,
        sourceBase: Int
    ) -> (run: Run, nextSourceOffset: Int, nextRenderedOffset: Int)? {
        let remaining = NSRange(
            location: sourceOffset,
            length: min(64, raw.length - sourceOffset)
        )
        let semicolon = raw.range(of: ";", options: [], range: remaining)
        guard semicolon.location != NSNotFound else { return nil }
        let entityRange = NSRange(
            location: sourceOffset,
            length: NSMaxRange(semicolon) - sourceOffset
        )
        let encoded = raw.substring(with: entityRange)
        guard let decoded = try? Entities.unescape(encoded),
              decoded != encoded,
              !decoded.isEmpty else { return nil }
        let decodedLength = (decoded as NSString).length
        guard renderedOffset + decodedLength <= rendered.length,
              rendered.substring(with: NSRange(
                  location: renderedOffset,
                  length: decodedLength
              )) == decoded else { return nil }
        return (
            Run(
                rendered: NSRange(location: renderedOffset, length: decodedLength),
                source: NSRange(
                    location: sourceBase + sourceOffset,
                    length: entityRange.length
                )
            ),
            NSMaxRange(entityRange),
            renderedOffset + decodedLength
        )
    }
}

enum MarkdownSourceMap {
    struct PositionAnchor: Equatable {
        let sourceRange: NSRange
        let renderedLocation: Int
    }

    static func positionAnchor(
        forRenderedRange renderedRange: NSRange,
        in rendered: NSAttributedString
    ) -> PositionAnchor? {
        guard renderedRange.location != NSNotFound,
              renderedRange.length > 0,
              NSMaxRange(renderedRange) <= rendered.length else { return nil }
        if let sourceRange = sourceRange(
            forRenderedRange: renderedRange,
            in: rendered
        ) {
            return PositionAnchor(
                sourceRange: sourceRange,
                renderedLocation: renderedRange.location
            )
        }

        let preferredLocation = renderedRange.location
        var best: (
            distance: Int,
            isBehind: Bool,
            renderedRange: NSRange,
            sourceStart: Int,
            sourceEnd: Int,
            mappingUnavailable: Bool
        )?
        rendered.enumerateAttributes(in: rendered.fullRange) { attributes, range, _ in
            guard range.length > 0,
                  let sourceStart = attributes[.oneReaderSourceUTF16Start] as? Int,
                  let sourceEnd = attributes[.oneReaderSourceUTF16End] as? Int,
                  sourceStart >= 0,
                  sourceEnd > sourceStart else { return }
            let renderedLocation: Int
            let distance: Int
            let isBehind: Bool
            if preferredLocation >= range.location,
               preferredLocation < NSMaxRange(range) {
                renderedLocation = preferredLocation
                distance = 0
                isBehind = false
            } else if range.location > preferredLocation {
                renderedLocation = range.location
                distance = range.location - preferredLocation
                isBehind = false
            } else {
                renderedLocation = NSMaxRange(range) - 1
                distance = preferredLocation - renderedLocation
                isBehind = true
            }
            if let current = best {
                if distance > current.distance { return }
                if distance == current.distance {
                    if isBehind && !current.isBehind { return }
                    if isBehind == current.isBehind,
                       range.location >= current.renderedRange.location { return }
                }
            }
            best = (
                distance,
                isBehind,
                range,
                sourceStart,
                sourceEnd,
                attributes[.oneReaderSourceMappingUnavailable] as? Bool == true
            )
        }
        guard let best else { return nil }
        let renderedLocation: Int
        if preferredLocation >= best.renderedRange.location,
           preferredLocation < NSMaxRange(best.renderedRange) {
            renderedLocation = preferredLocation
        } else if best.renderedRange.location > preferredLocation {
            renderedLocation = best.renderedRange.location
        } else {
            renderedLocation = NSMaxRange(best.renderedRange) - 1
        }
        let sourceRange: NSRange
        if !best.mappingUnavailable,
           best.sourceEnd - best.sourceStart == best.renderedRange.length {
            let offset = renderedLocation - best.renderedRange.location
            let sourceLocation = best.sourceStart + offset
            sourceRange = NSRange(
                location: sourceLocation,
                length: max(
                    1,
                    min(renderedRange.length, best.sourceEnd - sourceLocation)
                )
            )
        } else {
            sourceRange = NSRange(
                location: best.sourceStart,
                length: best.sourceEnd - best.sourceStart
            )
        }
        return PositionAnchor(
            sourceRange: sourceRange,
            renderedLocation: renderedLocation
        )
    }

    static func renderedRange(
        forSourceRange sourceRange: NSRange,
        in rendered: NSAttributedString
    ) -> NSRange? {
        guard sourceRange.location != NSNotFound, sourceRange.length >= 0 else { return nil }
        var intersectsUnavailableLeaf = false
        rendered.enumerateAttributes(
            in: rendered.fullRange
        ) { attributes, _, stop in
            guard attributes[.oneReaderSourceMappingUnavailable] as? Bool == true,
                  let sourceStart = attributes[.oneReaderSourceUTF16Start] as? Int,
                  let sourceEnd = attributes[.oneReaderSourceUTF16End] as? Int,
                  sourceStart < NSMaxRange(sourceRange),
                  sourceEnd > sourceRange.location else { return }
            intersectsUnavailableLeaf = true
            stop.pointee = true
        }
        guard !intersectsUnavailableLeaf else { return nil }
        var renderedStart: Int?
        var renderedEnd: Int?
        rendered.enumerateAttribute(
            .oneReaderSourceUTF16Start,
            in: rendered.fullRange
        ) { value, range, _ in
            guard let sourceStart = value as? Int,
                  let sourceEnd = rendered.attribute(
                      .oneReaderSourceUTF16End,
                      at: range.location,
                      effectiveRange: nil
                  ) as? Int,
                  sourceStart < NSMaxRange(sourceRange),
                  sourceEnd > sourceRange.location else { return }
            let lower = max(sourceRange.location, sourceStart)
            let upper = min(NSMaxRange(sourceRange), sourceEnd)
            let candidateStart: Int
            let candidateEnd: Int
            if sourceEnd - sourceStart == range.length {
                candidateStart = range.location + lower - sourceStart
                candidateEnd = range.location + upper - sourceStart
            } else {
                candidateStart = range.location
                candidateEnd = NSMaxRange(range)
            }
            renderedStart = min(renderedStart ?? candidateStart, candidateStart)
            renderedEnd = max(renderedEnd ?? candidateEnd, candidateEnd)
        }
        guard let renderedStart, let renderedEnd, renderedEnd >= renderedStart else { return nil }
        return NSRange(location: renderedStart, length: renderedEnd - renderedStart)
    }

    static func sourceRange(
        forRenderedRange renderedRange: NSRange,
        in rendered: NSAttributedString
    ) -> NSRange? {
        guard renderedRange.location != NSNotFound,
              renderedRange.length > 0,
              NSMaxRange(renderedRange) <= rendered.length else { return nil }
        var intersectsUnavailableLeaf = false
        rendered.enumerateAttribute(
            .oneReaderSourceMappingUnavailable,
            in: renderedRange
        ) { value, _, stop in
            guard value as? Bool == true else { return }
            intersectsUnavailableLeaf = true
            stop.pointee = true
        }
        guard !intersectsUnavailableLeaf else { return nil }
        var sourceStart: Int?
        var sourceEnd: Int?
        rendered.enumerateAttribute(
            .oneReaderSourceUTF16Start,
            in: rendered.fullRange
        ) { value, effectiveRange, _ in
            guard let mappedStart = value as? Int,
                  let mappedEnd = rendered.attribute(
                      .oneReaderSourceUTF16End,
                      at: effectiveRange.location,
                      effectiveRange: nil
                  ) as? Int else { return }
            let intersection = NSIntersectionRange(renderedRange, effectiveRange)
            guard intersection.length > 0 else { return }
            let candidateStart: Int
            let candidateEnd: Int
            if mappedEnd - mappedStart == effectiveRange.length {
                candidateStart = mappedStart + intersection.location - effectiveRange.location
                candidateEnd = candidateStart + intersection.length
            } else {
                candidateStart = mappedStart
                candidateEnd = mappedEnd
            }
            sourceStart = min(sourceStart ?? candidateStart, candidateStart)
            sourceEnd = max(sourceEnd ?? candidateEnd, candidateEnd)
        }
        guard let sourceStart, let sourceEnd, sourceEnd >= sourceStart else { return nil }
        return NSRange(location: sourceStart, length: sourceEnd - sourceStart)
    }
}

extension NSAttributedString.Key {
    static let oneReaderSourceUTF16Start = NSAttributedString.Key(
        "com.onereader.markdown.source-utf16-start"
    )
    static let oneReaderSourceUTF16End = NSAttributedString.Key(
        "com.onereader.markdown.source-utf16-end"
    )
    static let oneReaderSourceMappingUnavailable = NSAttributedString.Key(
        "com.onereader.markdown.source-mapping-unavailable"
    )
}

private extension NSAttributedString {
    var fullRange: NSRange { NSRange(location: 0, length: length) }
}
