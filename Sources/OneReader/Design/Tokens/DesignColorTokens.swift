#if os(macOS)
import AppKit
typealias PlatformDesignColor = NSColor
#else
import UIKit
typealias PlatformDesignColor = UIColor
#endif
import Foundation
import SwiftUI

/// Single-source RGBA color specification expressed in exact 8-bit sRGB channels.
/// Derives SwiftUI `Color`, native `NSColor`/`UIColor`, and CSS `#RRGGBB`/`rgba(...)`
/// deterministically so SwiftUI chrome, PDFKit, TextKit, and controlled WebKit stay in parity.
struct RGBAColorSpec: Equatable, Hashable, Sendable {
    let r8: UInt8
    let g8: UInt8
    let b8: UInt8
    let alpha: Double

    init(r8: UInt8, g8: UInt8, b8: UInt8, alpha: Double = 1.0) {
        self.r8 = r8
        self.g8 = g8
        self.b8 = b8
        self.alpha = min(max(alpha, 0.0), 1.0)
    }

    func withAlpha(_ newAlpha: Double) -> RGBAColorSpec {
        RGBAColorSpec(r8: r8, g8: g8, b8: b8, alpha: newAlpha)
    }

    var red: Double { Double(r8) / 255.0 }
    var green: Double { Double(g8) / 255.0 }
    var blue: Double { Double(b8) / 255.0 }

    var cssHex: String {
        String(format: "#%02X%02X%02X", r8, g8, b8)
    }

    var cssRGBA: String {
        String(format: "rgba(%d, %d, %d, %.2f)", r8, g8, b8, alpha)
    }

    var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    var platformColor: PlatformDesignColor {
#if os(macOS)
        NSColor(
            srgbRed: CGFloat(red),
            green: CGFloat(green),
            blue: CGFloat(blue),
            alpha: CGFloat(alpha)
        )
#else
        UIColor(
            red: CGFloat(red),
            green: CGFloat(green),
            blue: CGFloat(blue),
            alpha: CGFloat(alpha)
        )
#endif
    }
}

/// Dynamic light/dark pair backed by exact `RGBAColorSpec` endpoints.
struct AdaptiveColorSpec: Equatable, Hashable, Sendable {
    let light: RGBAColorSpec
    let dark: RGBAColorSpec

    func spec(for scheme: ColorScheme) -> RGBAColorSpec {
        scheme == .dark ? dark : light
    }

    var platformColor: PlatformDesignColor {
#if os(macOS)
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? dark.platformColor
                : light.platformColor
        }
#else
        UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark.platformColor : light.platformColor
        }
#endif
    }

    var swiftUIColor: Color {
#if os(macOS)
        Color(nsColor: platformColor)
#else
        Color(uiColor: platformColor)
#endif
    }
}

/// Unified palette for every reading canvas surface (SwiftUI, PDFKit, TextKit, WebKit, Bilingual).
struct ReaderCanvasPalette: Equatable, Hashable, Sendable {
    let background: RGBAColorSpec
    let elevatedCard: RGBAColorSpec
    let primaryInk: RGBAColorSpec
    let secondaryInk: RGBAColorSpec
    let codeBackground: RGBAColorSpec
    let border: RGBAColorSpec
    let blockquoteRule: RGBAColorSpec
    let link: RGBAColorSpec
    let selectionFill: RGBAColorSpec
}

extension DS {
    enum Color {
        /// Application chrome semantic colors (calm editorial research desk).
        enum Chrome {
            static let brandSpec = AdaptiveColorSpec(
                light: RGBAColorSpec(r8: 0x0F, g8: 0x76, b8: 0x6E),
                dark: RGBAColorSpec(r8: 0x4F, g8: 0xC0, b8: 0xAE)
            )
            static let warningSpec = AdaptiveColorSpec(
                light: RGBAColorSpec(r8: 0xA8, g8: 0x6B, b8: 0x2B),
                dark: RGBAColorSpec(r8: 0xE6, g8: 0xAB, b8: 0x57)
            )
            static let windowSpec = AdaptiveColorSpec(
                light: RGBAColorSpec(r8: 0xF4, g8: 0xF2, b8: 0xED),
                dark: RGBAColorSpec(r8: 0x12, g8: 0x13, b8: 0x15)
            )
            static let groupedSpec = AdaptiveColorSpec(
                light: RGBAColorSpec(r8: 0xF8, g8: 0xF7, b8: 0xF2),
                dark: RGBAColorSpec(r8: 0x16, g8: 0x18, b8: 0x1A)
            )
            static let paperSpec = AdaptiveColorSpec(
                light: RGBAColorSpec(r8: 0xFB, g8: 0xFA, b8: 0xF6),
                dark: RGBAColorSpec(r8: 0x16, g8: 0x17, b8: 0x19)
            )
            static let raisedSpec = AdaptiveColorSpec(
                light: RGBAColorSpec(r8: 0xFF, g8: 0xFE, b8: 0xFC),
                dark: RGBAColorSpec(r8: 0x20, g8: 0x22, b8: 0x26)
            )
            static let mutedFillSpec = AdaptiveColorSpec(
                light: RGBAColorSpec(r8: 0xEA, g8: 0xE8, b8: 0xE0),
                dark: RGBAColorSpec(r8: 0x2D, g8: 0x30, b8: 0x35)
            )
            static let sepiaPaperSpec = RGBAColorSpec(r8: 0xF4, g8: 0xED, b8: 0xDC)

            static let brand = brandSpec.swiftUIColor
            static let brandMuted = brand.opacity(0.12)
            static let brandWash = brand.opacity(0.06)

            static let warning = warningSpec.swiftUIColor
            static let warningMuted = warning.opacity(0.12)

            static let completed = SwiftUI.Color.green
            static let destructive = SwiftUI.Color.red

            static let window = windowSpec.swiftUIColor
            static let grouped = groupedSpec.swiftUIColor
            static let paper = paperSpec.swiftUIColor
            static let raised = raisedSpec.swiftUIColor
            static let mutedFill = mutedFillSpec.swiftUIColor
            static let sepiaPaper = sepiaPaperSpec.swiftUIColor
        }

        /// Reading canvas palettes shared across native and WebKit surfaces.
        enum CanvasPalette {
            private static let selectionWarm = RGBAColorSpec(r8: 177, g8: 125, b8: 56, alpha: 0.30)

            static let systemLight = ReaderCanvasPalette(
                background: RGBAColorSpec(r8: 0xFB, g8: 0xFA, b8: 0xF6),
                elevatedCard: RGBAColorSpec(r8: 0xFF, g8: 0xFE, b8: 0xFC),
                primaryInk: RGBAColorSpec(r8: 0x22, g8: 0x21, b8: 0x1E),
                secondaryInk: RGBAColorSpec(r8: 0x66, g8: 0x62, b8: 0x5B),
                codeBackground: RGBAColorSpec(r8: 0xF1, g8: 0xEE, b8: 0xE6),
                border: RGBAColorSpec(r8: 0xD8, g8: 0xD2, b8: 0xC7),
                blockquoteRule: Chrome.brandSpec.light,
                link: Chrome.brandSpec.light,
                selectionFill: selectionWarm
            )

            static let paper = ReaderCanvasPalette(
                background: RGBAColorSpec(r8: 0xFB, g8: 0xFA, b8: 0xF0),
                elevatedCard: RGBAColorSpec(r8: 0xFF, g8: 0xFF, b8: 0xFF),
                primaryInk: RGBAColorSpec(r8: 0x22, g8: 0x21, b8: 0x1E),
                secondaryInk: RGBAColorSpec(r8: 0x66, g8: 0x62, b8: 0x5B),
                codeBackground: RGBAColorSpec(r8: 0xF1, g8: 0xEE, b8: 0xE6),
                border: RGBAColorSpec(r8: 0xD8, g8: 0xD2, b8: 0xC7),
                blockquoteRule: Chrome.brandSpec.light,
                link: Chrome.brandSpec.light,
                selectionFill: selectionWarm
            )

            static let sepia = ReaderCanvasPalette(
                background: RGBAColorSpec(r8: 0xF4, g8: 0xED, b8: 0xDC),
                elevatedCard: RGBAColorSpec(r8: 0xFB, g8: 0xF7, b8: 0xEC),
                primaryInk: RGBAColorSpec(r8: 0x2F, g8: 0x27, b8: 0x1E),
                secondaryInk: RGBAColorSpec(r8: 0x6B, g8: 0x5E, b8: 0x4E),
                codeBackground: RGBAColorSpec(r8: 0xEA, g8: 0xE0, b8: 0xC8),
                border: RGBAColorSpec(r8: 0xD5, g8: 0xC7, b8: 0xA9),
                blockquoteRule: Chrome.brandSpec.light,
                link: Chrome.brandSpec.light,
                selectionFill: selectionWarm
            )

            static let dark = ReaderCanvasPalette(
                background: RGBAColorSpec(r8: 0x16, g8: 0x17, b8: 0x19),
                elevatedCard: RGBAColorSpec(r8: 0x22, g8: 0x23, b8: 0x27),
                primaryInk: RGBAColorSpec(r8: 0xE8, g8: 0xE6, b8: 0xE1),
                secondaryInk: RGBAColorSpec(r8: 0xAA, g8: 0xA7, b8: 0xA0),
                codeBackground: RGBAColorSpec(r8: 0x20, g8: 0x22, b8: 0x24),
                border: RGBAColorSpec(r8: 0x3A, g8: 0x3B, b8: 0x3C),
                blockquoteRule: Chrome.brandSpec.dark,
                link: Chrome.brandSpec.dark,
                selectionFill: selectionWarm
            )

            static func preferredColorScheme(for theme: ReaderThemePreference) -> ColorScheme? {
                switch theme {
                case .system: nil
                case .paper, .sepia: .light
                case .dark: .dark
                }
            }

            /// Resolves the exact palette given a theme preference and the active effective color scheme.
            /// An explicit `.dark` effective color scheme always takes precedence so dark-mode rendering
            /// and WebKit previews remain legible.
            static func resolve(
                theme: ReaderThemePreference,
                effectiveColorScheme: ColorScheme
            ) -> ReaderCanvasPalette {
                if effectiveColorScheme == .dark || theme == .dark {
                    return dark
                }
                switch theme {
                case .system: return systemLight
                case .paper: return paper
                case .sepia: return sepia
                case .dark: return dark
                }
            }

            static func forPreferences(
                _ theme: ReaderThemePreference,
                environmentScheme: ColorScheme
            ) -> ReaderCanvasPalette {
                let effective = preferredColorScheme(for: theme) ?? environmentScheme
                return resolve(theme: theme, effectiveColorScheme: effective)
            }

            /// Dynamic SwiftUI surface background that preserves native light/dark resolution
            /// for `.system` without subscribing reading views to environment color scheme changes.
            static func surfaceBackground(for theme: ReaderThemePreference) -> SwiftUI.Color {
                switch theme {
                case .system: Chrome.paper
                case .paper: paper.background.swiftUIColor
                case .sepia: sepia.background.swiftUIColor
                case .dark: dark.background.swiftUIColor
                }
            }
        }

        /// Five semantic inline highlight colors shared by SwiftUI pickers, TextKit, PDFKit, and WebKit.
        enum Highlight {
            static let nativeTextAlpha: Double = 0.28
            static let pdfAnnotationAlpha: Double = 0.35
            static let webBackgroundAlpha: Double = 0.35

            static func spec(for color: HighlightColor) -> RGBAColorSpec {
                switch color {
                case .amber: RGBAColorSpec(r8: 235, g8: 184, b8: 56)
                case .sage: RGBAColorSpec(r8: 107, g8: 184, b8: 133)
                case .sky: RGBAColorSpec(r8: 92, g8: 168, b8: 235)
                case .rose: RGBAColorSpec(r8: 230, g8: 117, b8: 133)
                case .violet: RGBAColorSpec(r8: 168, g8: 128, b8: 224)
                }
            }

            static func swatch(for color: HighlightColor) -> SwiftUI.Color {
                spec(for: color).swiftUIColor
            }

            static func nativeTextColor(for color: HighlightColor) -> PlatformDesignColor {
                spec(for: color).withAlpha(nativeTextAlpha).platformColor
            }

            static func pdfAnnotationColor(for color: HighlightColor) -> PlatformDesignColor {
                spec(for: color).withAlpha(pdfAnnotationAlpha).platformColor
            }

            static func webCSSBackground(for color: HighlightColor) -> String {
                spec(for: color).withAlpha(webBackgroundAlpha).cssRGBA
            }
        }

        /// Deterministic editorial cover spine palette hashed from stable Space IDs.
        enum BookSpine {
            static let specs: [RGBAColorSpec] = [
                RGBAColorSpec(r8: 51, g8: 77, b8: 87),
                RGBAColorSpec(r8: 51, g8: 92, b8: 74),
                RGBAColorSpec(r8: 97, g8: 71, b8: 92),
                RGBAColorSpec(r8: 128, g8: 97, b8: 51),
                RGBAColorSpec(r8: 125, g8: 71, b8: 59),
            ]

            static func color(for value: String) -> SwiftUI.Color {
                let hash = value.utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
                    ($0 ^ UInt64($1)) &* 1_099_511_628_211
                }
                return specs[Int(hash % UInt64(specs.count))].swiftUIColor
            }
        }
    }
}
