import SwiftUI

extension DS {
    /// 4 pt spatial grid for layout rhythm across all Apple platforms.
    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let pageBottom: CGFloat = 56
    }

    /// Continuous squircle corner radii (`RoundedCornerStyle.continuous`).
    enum Radius {
        static let control: CGFloat = 6
        static let compact: CGFloat = 8
        static let cover: CGFloat = 10
        static let card: CGFloat = 12
        static let hero: CGFloat = 16

        static func shape(_ radius: CGFloat) -> RoundedRectangle {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
        }
    }

    /// Hairline border and editorial chrome stroke tokens.
    enum Border {
        static let hairline: CGFloat = 0.5
        static let focusRing: CGFloat = 1.8
        static let dropTarget: CGFloat = 3
        static let standardOpacity: Double = 0.38
        static let emphasizedOpacity: Double = 0.55
        static let coverSpineWidth: CGFloat = 5
        static let coverProgressHeight: CGFloat = 3
    }

    /// Viewport, sidebar, measure, and touch-target metrics.
    enum Metrics {
        static let libraryMaxWidth: CGFloat = 1_180
        static let continuationMaxWidth: CGFloat = 820
        static let proseMaxWidth: CGFloat = 960
        static let proseMinWidth: CGFloat = 520
        static let defaultProseWidth: CGFloat = 760
        static let compactInset: CGFloat = 22

        static let sidebarMinWidth: CGFloat = 210
        static let librarySidebarIdealWidth: CGFloat = 250
        static let librarySidebarMaxWidth: CGFloat = 310
        static let readingNavIdealWidth: CGFloat = 240
        static let readingNavMaxWidth: CGFloat = 300
        static let inspectorIdealWidth: CGFloat = 338
        static let inspectorMaxBilingualWidth: CGFloat = 540
        static let compactDrawerThreshold: CGFloat = 760

        static let continuationMinimumCopyWidth: CGFloat = 220

        static func minimumActionHeight(touch: Bool) -> CGFloat {
            touch ? 44 : 28
        }

        static func shelfMinimumWidth(compact: Bool, accessibilitySize: Bool) -> CGFloat {
            if accessibilitySize { return compact ? 260 : 240 }
            return compact ? 148 : 172
        }

        static var actionHeight: CGFloat {
#if os(iOS)
            minimumActionHeight(touch: true)
#else
            minimumActionHeight(touch: false)
#endif
        }
    }
}
