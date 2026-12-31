import Foundation
import SwiftUI
import XCTest
@testable import OneReader

final class DesignSystemTokensAndBoundaryTests: XCTestCase {
    // MARK: - Three-Target Token Parity (SwiftUI / PlatformColor / CSS)

    func testRGBAColorSpecDerivesConsistentNormalizedAndCSSRepresentations() {
        let sepia = DS.Color.CanvasPalette.sepia.background
        XCTAssertEqual(sepia.r8, 0xF4)
        XCTAssertEqual(sepia.g8, 0xED)
        XCTAssertEqual(sepia.b8, 0xDC)
        XCTAssertEqual(sepia.cssHex, "#F4EDDC")
        XCTAssertEqual(sepia.cssRGBA, "rgba(244, 237, 220, 1.00)")

        let translucent = sepia.withAlpha(0.35)
        XCTAssertEqual(translucent.cssRGBA, "rgba(244, 237, 220, 0.35)")

        let darkBg = DS.Color.CanvasPalette.dark.background
        XCTAssertEqual(darkBg.cssHex, "#161719")

        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
#if os(macOS)
        let converted = translucent.platformColor.usingColorSpace(.sRGB) ?? translucent.platformColor
        converted.getRed(&r, green: &g, blue: &b, alpha: &a)
#else
        translucent.platformColor.getRed(&r, green: &g, blue: &b, alpha: &a)
#endif
        XCTAssertEqual(Double(r), translucent.red, accuracy: 1.0 / 255.0)
        XCTAssertEqual(Double(g), translucent.green, accuracy: 1.0 / 255.0)
        XCTAssertEqual(Double(b), translucent.blue, accuracy: 1.0 / 255.0)
        XCTAssertEqual(Double(a), 0.35, accuracy: 0.005)
    }

    func testCanvasPaletteMatchesWebPresentationCSSAcrossAllThemes() {
        let cases: [(ReaderThemePreference, ColorScheme, String, String)] = [
            (.system, .light, "#FBFAF6", "light"),
            (.system, .dark, "#161719", "dark"),
            (.paper, .light, "#FBFAF0", "light"),
            (.paper, .dark, "#161719", "dark"),
            (.sepia, .light, "#F4EDDC", "light"),
            (.sepia, .dark, "#161719", "dark"),
            (.dark, .light, "#161719", "dark"),
            (.dark, .dark, "#161719", "dark"),
        ]

        for (theme, scheme, expectedBackgroundHex, expectedColorSchemeCSS) in cases {
            let palette = DS.Color.CanvasPalette.resolve(theme: theme, effectiveColorScheme: scheme)
            XCTAssertEqual(palette.background.cssHex, expectedBackgroundHex)

            var prefs = ReaderPreferences()
            prefs.theme = theme
            let html = ControlledWebPresentationSupport.styledHTML(
                "<p>Token parity check</p>",
                preferences: prefs,
                colorScheme: scheme,
                compactMetrics: false
            )
            XCTAssertTrue(html.contains(":root { color-scheme: \(expectedColorSchemeCSS); }"))
            XCTAssertTrue(html.contains("background: \(palette.background.cssHex)"))
            XCTAssertTrue(html.contains("color: \(palette.primaryInk.cssHex)"))
            XCTAssertTrue(html.contains("border-left: 3px solid \(palette.blockquoteRule.cssHex)"))
            XCTAssertTrue(html.contains("color: \(palette.link.cssHex)"))
            XCTAssertTrue(html.contains(palette.selectionFill.cssRGBA))
        }

        XCTAssertNil(DS.Color.CanvasPalette.preferredColorScheme(for: .system))
        XCTAssertEqual(DS.Color.CanvasPalette.preferredColorScheme(for: .paper), .light)
        XCTAssertEqual(DS.Color.CanvasPalette.preferredColorScheme(for: .sepia), .light)
        XCTAssertEqual(DS.Color.CanvasPalette.preferredColorScheme(for: .dark), .dark)

        XCTAssertEqual(
            DS.Color.CanvasPalette.forPreferences(.system, environmentScheme: .light).background.cssHex,
            "#FBFAF6"
        )
        XCTAssertEqual(
            DS.Color.CanvasPalette.forPreferences(.system, environmentScheme: .dark).background.cssHex,
            "#161719"
        )
        XCTAssertEqual(
            DS.Color.CanvasPalette.forPreferences(.paper, environmentScheme: .dark).background.cssHex,
            "#FBFAF0"
        )
        XCTAssertEqual(
            DS.Color.CanvasPalette.forPreferences(.sepia, environmentScheme: .dark).background.cssHex,
            "#F4EDDC"
        )
        XCTAssertEqual(
            DS.Color.CanvasPalette.forPreferences(.dark, environmentScheme: .light).background.cssHex,
            "#161719"
        )

        for theme in ReaderThemePreference.allCases {
            _ = DS.Color.CanvasPalette.surfaceBackground(for: theme)
        }
    }

    func testHighlightTokensShareSingleSourceAcrossSwiftUIPlatformPDFAndWeb() {
        for color in HighlightColor.allCases {
            let spec = DS.Color.Highlight.spec(for: color)
            XCTAssertEqual(
                InlineHighlightSupport.webCSSBackground(for: color),
                spec.withAlpha(DS.Color.Highlight.webBackgroundAlpha).cssRGBA
            )
            XCTAssertTrue(
                InlineHighlightSupport.webCSSBackground(for: color).hasPrefix(
                    "rgba(\(spec.r8), \(spec.g8), \(spec.b8), "
                )
            )

            var nativeAlpha: CGFloat = 0
            var pdfAlpha: CGFloat = 0
#if os(macOS)
            (InlineHighlightSupport.nativeColor(for: color).usingColorSpace(.sRGB)
                ?? InlineHighlightSupport.nativeColor(for: color))
                .getRed(nil, green: nil, blue: nil, alpha: &nativeAlpha)
            (InlineHighlightSupport.pdfColor(for: color).usingColorSpace(.sRGB)
                ?? InlineHighlightSupport.pdfColor(for: color))
                .getRed(nil, green: nil, blue: nil, alpha: &pdfAlpha)
#else
            InlineHighlightSupport.nativeColor(for: color)
                .getRed(nil, green: nil, blue: nil, alpha: &nativeAlpha)
            InlineHighlightSupport.pdfColor(for: color)
                .getRed(nil, green: nil, blue: nil, alpha: &pdfAlpha)
#endif
            XCTAssertEqual(Double(nativeAlpha), DS.Color.Highlight.nativeTextAlpha, accuracy: 0.005)
            XCTAssertEqual(Double(pdfAlpha), DS.Color.Highlight.pdfAnnotationAlpha, accuracy: 0.005)
        }
    }

    func testLayoutTokensFollow4ptGridAndBackwardCompatibleFacadesMatchDS() {
        XCTAssertEqual(DS.Space.xxs, 4)
        XCTAssertEqual(DS.Space.xs, 8)
        XCTAssertEqual(DS.Space.sm, 12)
        XCTAssertEqual(DS.Space.md, 16)
        XCTAssertEqual(DS.Space.lg, 20)
        XCTAssertEqual(DS.Space.xl, 24)
        XCTAssertEqual(DS.Space.xxl, 32)

        XCTAssertEqual(ReaderTheme.proseMaxWidth, DS.Metrics.proseMaxWidth)
        XCTAssertEqual(ReaderTheme.compactInset, DS.Metrics.compactInset)
        XCTAssertEqual(ReaderTheme.panelRadius, DS.Radius.card)
        XCTAssertEqual(ReaderTheme.coverRadius, DS.Radius.cover)
        XCTAssertEqual(
            ReaderChromeMetrics.minimumActionHeight(touch: true),
            DS.Metrics.minimumActionHeight(touch: true)
        )
        XCTAssertEqual(
            ReaderChromeMetrics.minimumActionHeight(touch: false),
            DS.Metrics.minimumActionHeight(touch: false)
        )
    }

    // MARK: - Static Architecture Boundary Enforcement

    func testDesignSystemLayerHasZeroUpwardBusinessCouplingAndZeroLooseRootFiles() throws {
        let root = try repositoryRoot()
        let designRoot = root.appendingPathComponent("Sources/OneReader/Design", isDirectory: true)
        let uiRoot = root.appendingPathComponent("Sources/OneReader/UI", isDirectory: true)

        let looseDesign = try directSwiftFiles(in: designRoot)
        XCTAssertEqual(
            looseDesign,
            [],
            "Keep Design files organized under Design/Tokens/ or Design/Components/: \(looseDesign)"
        )

        let looseUI = try directSwiftFiles(in: uiRoot)
        XCTAssertEqual(
            looseUI,
            [],
            "Keep UI files organized under feature subdirectories (Workspace/Library/Reader/Inspector/Notes/Settings/Surfaces): \(looseUI)"
        )

        let forbiddenInDesign = [
            "AppModel",
            "@EnvironmentObject",
            "ManagedLibrary",
            "LibraryDatabase",
            "ReadingAgentSession",
            "SyncCoordinator",
            "AdapterRegistry",
            "import GRDB",
            "import WebKit",
            "import PDFKit",
        ]

        var violations: [String] = []
        for fileURL in try recursiveSwiftFiles(in: designRoot) {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let relative = fileURL.path.replacingOccurrences(of: root.path + "/", with: "")
            for symbol in forbiddenInDesign where content.contains(symbol) {
                violations.append("\(relative) references forbidden upward symbol '\(symbol)'")
            }
        }
        XCTAssertEqual(violations, [], "Design layer boundary violations:\n\(violations.joined(separator: "\n"))")
    }

    func testFeatureViewsContainZeroHardcodedRGBHexColorsOrRawRoundedRectangles() throws {
        let root = try repositoryRoot()
        let uiRoot = root.appendingPathComponent("Sources/OneReader/UI", isDirectory: true)

        let forbiddenRegexPatterns: [(name: String, pattern: String)] = [
            ("hardcoded SwiftUI Color RGB/White", #"Color\(\s*(red|white|\.sRGB)\s*:"#),
            ("hardcoded NSColor RGB/White", #"NSColor\(\s*(calibratedRed|srgbRed|red|calibratedWhite)\s*:"#),
            ("hardcoded UIColor RGB/White", #"UIColor\(\s*(red|white)\s*:"#),
            ("raw RoundedRectangle(cornerRadius:)", #"RoundedRectangle\(\s*cornerRadius:"#),
            ("hardcoded 6-digit hex color literal", #"#[0-9A-Fa-f]{6}\b"#),
        ]

        let compiled = try forbiddenRegexPatterns.map { entry in
            (entry.name, try NSRegularExpression(pattern: entry.pattern))
        }

        var violations: [String] = []
        for fileURL in try recursiveSwiftFiles(in: uiRoot) {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let relative = fileURL.path.replacingOccurrences(of: root.path + "/", with: "")
            let lines = content.components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() {
                let nsLine = line as NSString
                let fullRange = NSRange(location: 0, length: nsLine.length)
                for (name, regex) in compiled {
                    if regex.firstMatch(in: line, range: fullRange) != nil {
                        violations.append("\(relative):\(index + 1) matched \(name): \(line.trimmingCharacters(in: .whitespaces))")
                    }
                }
            }
        }

        XCTAssertEqual(
            violations,
            [],
            "UI views must consume DS.* tokens/components instead of hardcoded values:\n\(violations.joined(separator: "\n"))"
        )
    }

    // MARK: - Helpers

    private func repositoryRoot() throws -> URL {
        var cursor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fileManager = FileManager.default
        for _ in 0..<8 {
            if fileManager.fileExists(atPath: cursor.appendingPathComponent("Package.swift").path) {
                return cursor
            }
            cursor.deleteLastPathComponent()
        }
        throw XCTSkip("Unable to locate repository root from #filePath")
    }

    private func directSwiftFiles(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension == "swift" }
        .map(\.lastPathComponent)
        .sorted()
    }

    private func recursiveSwiftFiles(in directory: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            results.append(fileURL)
        }
        return results.sorted { $0.path < $1.path }
    }
}
