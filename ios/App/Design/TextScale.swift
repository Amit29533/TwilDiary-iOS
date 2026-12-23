import SwiftUI
import Synchronization

/// Text that follows iPhone's Text Size (Settings → Display & Brightness → Text Size). The app's
/// fonts were fixed sizes (about 1,300 of them), so a bigger setting changed almost nothing. Each
/// is now scaled from the size it was written for, which is what the default setting shows (so the
/// app looks exactly as designed there); the largest settings are held back a little, as rows and
/// buttons keep their size. The player and the subtitles keep their own sizes.
enum TextScale {
    private static let factor = Mutex<CGFloat>(1)
    /// The scale now (1 at the default Text Size).
    static var current: CGFloat { factor.withLock { $0 } }
    /// Settings → Text size: follow iPhone's Text Size (the default), or a size of your own
    /// (owner's request: a slider).
    static let followsKey = "textScale.followsSystem"
    static let customKey = "textScale.custom"
    /// Your own size: 80% to 140% of the size each font was written for.
    static let customRange: ClosedRange<Double> = 0.8...1.4
    static func set(_ size: DynamicTypeSize) {
        let value = Self.value(for: size, defaults: .standard)
        factor.withLock { $0 = value }
    }
    /// The scale for iPhone's Text Size, or your own size when you've set one.
    static func value(for size: DynamicTypeSize, defaults: UserDefaults) -> CGFloat {
        guard defaults.object(forKey: followsKey) as? Bool == false else { return scale(size) }
        let custom = defaults.object(forKey: customKey) as? Double ?? 1
        return CGFloat(min(customRange.upperBound, max(customRange.lowerBound, custom)))
    }
    /// The text size iPhone's own text styles (headline, caption…) take while the app has a size of
    /// your own: the nearest one. They stayed at iPhone's, so a page's headings and buttons kept
    /// their size while the text round them changed.
    static func nearest(to scale: CGFloat) -> DynamicTypeSize {
        let sizes: [DynamicTypeSize] = [.xSmall, .small, .medium, .large, .xLarge, .xxLarge, .xxxLarge]
        return sizes.min { abs(Self.scale($0) - scale) < abs(Self.scale($1) - scale) } ?? .large
    }
    static func scale(_ size: DynamicTypeSize) -> CGFloat {
        switch size {
        case .xSmall: 0.85
        case .small: 0.9
        case .medium: 0.95
        case .large: 1
        case .xLarge: 1.08
        case .xxLarge: 1.15
        case .xxxLarge: 1.22
        default: size.isAccessibilitySize ? 1.28 : 1
        }
    }
}

extension Font {
    /// The system font at this size for the default Text Size, scaled with yours (see TextScale).
    static func app(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> Font {
        .system(size: size * TextScale.current, weight: weight, design: design)
    }
}
