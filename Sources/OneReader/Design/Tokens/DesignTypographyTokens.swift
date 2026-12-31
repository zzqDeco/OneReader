import SwiftUI

extension DS {
    /// Interface typography scale and cross-engine prose typography calculators.
    enum Typography {
        enum Chrome {
            static let pageTitle: Font = .title2.weight(.semibold)
            static let sectionTitle: Font = .headline
            static let cardTitle: Font = .subheadline.weight(.medium)
            static let body: Font = .body
            static let callout: Font = .callout
            static let caption: Font = .caption
            static let caption2: Font = .caption2
            static let monoCaption: Font = .caption.monospaced()
            static let monoCaption2: Font = .caption2.monospaced()
            static let monoStat: Font = .caption.monospacedDigit().weight(.semibold)
        }

        enum Prose {
            static func swiftUIFont(family: ReaderFontFamily, size: Double) -> Font {
                let design: Font.Design
                switch family {
                case .serif: design = .serif
                case .sansSerif: design = .default
                case .monospaced: design = .monospaced
                }
                return .system(size: size, design: design)
            }

            static func webLineHeight(lineSpacing: Double) -> Double {
                1.52 + lineSpacing / 32.0
            }
        }
    }
}
