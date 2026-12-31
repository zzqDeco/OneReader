import SwiftUI

/// Root namespace for OneReader's four-layer visual design system.
///
/// Layering invariant:
/// - `Design/Tokens/` and `Design/Components/` may depend only on `SwiftUI`,
///   narrow AppKit/UIKit color bridges, and pure `Domain/` value enums.
/// - Files under `Sources/OneReader/Design/` remain isolated from application
///   state, storage, agent orchestration, format adapters, and rendering engines.
enum DS {}

/// Backward-compatible theme facade delegating every token to `DS`.
enum ReaderTheme {
    static var accent: Color { DS.Color.Chrome.brand }
    static var highlight: Color { DS.Color.Chrome.warning }
    static var accentMuted: Color { DS.Color.Chrome.brandMuted }
    static var teal: Color { DS.Color.Chrome.brand }
    static var orange: Color { DS.Color.Chrome.warning }

    static var window: Color { DS.Color.Chrome.window }
    static var grouped: Color { DS.Color.Chrome.grouped }
    static var paper: Color { DS.Color.Chrome.paper }
    static var raised: Color { DS.Color.Chrome.raised }
    static var mutedFill: Color { DS.Color.Chrome.mutedFill }
    static var sepiaPaper: Color { DS.Color.Chrome.sepiaPaper }

    static var proseMaxWidth: CGFloat { DS.Metrics.proseMaxWidth }
    static var compactInset: CGFloat { DS.Metrics.compactInset }
    static var panelRadius: CGFloat { DS.Radius.card }
    static var coverRadius: CGFloat { DS.Radius.cover }

    static func coverColor(for value: String) -> Color {
        DS.Color.BookSpine.color(for: value)
    }
}

typealias EditorialPalette = ReaderTheme

/// Backward-compatible chrome layout metrics delegating directly to `DS.Metrics`.
enum ReaderChromeMetrics {
    static func minimumActionHeight(touch: Bool) -> CGFloat {
        DS.Metrics.minimumActionHeight(touch: touch)
    }

    static var continuationMinimumCopyWidth: CGFloat {
        DS.Metrics.continuationMinimumCopyWidth
    }

    static func shelfMinimumWidth(compact: Bool, accessibilitySize: Bool) -> CGFloat {
        DS.Metrics.shelfMinimumWidth(compact: compact, accessibilitySize: accessibilitySize)
    }

    static var actionHeight: CGFloat {
        DS.Metrics.actionHeight
    }
}
