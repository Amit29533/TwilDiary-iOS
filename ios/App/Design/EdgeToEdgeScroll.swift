import SwiftUI
import UIKit

/// The same material and feather used by Cast/Character/Voice Actor pages.
/// Only this leaf reads scroll progress, keeping large shelves out of scroll updates.
struct FeatheredHeaderBackdrop: View {
    let state: CompactHeaderState
    let height: CGFloat
    /// Pages whose title or switcher lives in the bar keep it frosted from the start.
    var always = false
    @Environment(\.colorScheme) private var scheme
    // `height` is the page's top inset: the status bar, plus the navigation bar on pushed pages.
    // Covering all of it (and feathering a little below) keeps scrolled text from showing through
    // under the compact title and the toolbar buttons.
    var body: some View {
        // Black here in Light made the bar mid-grey, its black title hard to read.
        Rectangle().fill(.regularMaterial).overlay(scheme == .dark ? Color.black.opacity(0.48) : Color.white.opacity(0.48))
            .mask(LinearGradient(stops: [.init(color: .white, location: 0),
                .init(color: .white, location: height / (height + 14)), .init(color: .clear, location: 1)],
                startPoint: .top, endPoint: .bottom))
            .opacity(always ? 1 : Double(state.progress)).frame(height: height + 14)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// In light mode the clock and battery are white while a dark cover is under them (they were black on it), and
/// black again once it has scrolled away. Only this leaf reads the scroll.
struct ClockOnCover: View {
    let state: CompactHeaderState
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ClockMark(white: scheme == .light && state.progress < 0.5).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Preserve the initial content position, then let scrolled content reach under
/// the status/navigation area. Keyboard insets and horizontal shelves remain native.
struct EdgeToEdgeScroll<Content: View>: View {
    /// Keep the top bar frosted even at the top (for pages with a title or switcher in the bar).
    var frosted = false
    /// Dense filters and lists must not show through the title or system clock.
    var opaqueHeader = false
    /// A decorative image may start behind the system bars at the top of the scroll view.
    var artworkUnderBar = false
    /// Set once the page has scrolled past its first `scrolledPast.distance` points (Canvas puts
    /// the chosen tab's name in the top bar once its big tab words are under it).
    var scrolledPast: (distance: CGFloat, value: Binding<Bool>)? = nil
    /// The page starts with a dark picture under the clock (Home's cover).
    var darkTop = false
    @ViewBuilder let content: Content
    @State private var header = CompactHeaderState()
    var body: some View {
        let pastDistance = scrolledPast?.distance ?? .infinity
        GeometryReader { geometry in
            // How far the page has scrolled is measured from its own top margin, not the scroll
            // view's reported inset: the pull-to-refresh spinner adds to that inset the moment the
            // refresh starts (the haptic), which read as "scrolled" for a frame and flashed the dark
            // header band over the top of the page.
            let top = artworkUnderBar ? 0 : geometry.safeAreaInsets.top
            ScrollView { content }
                .contentMargins(.top, top, for: .scrollContent)
                .contentMargins(.bottom, geometry.safeAreaInsets.bottom, for: .scrollContent)
                .ignoresSafeArea(.container, edges: .vertical)
                .scrollEdgeEffectHidden(true, for: .top)
                .onScrollGeometryChange(for: CGFloat.self, of: { value in
                    (min(1, max(0, (value.contentOffset.y + top) / 48)) * 32).rounded() / 32
                }) { _, progress in header.update(progress) }
                .onScrollGeometryChange(for: Bool.self, of: { value in
                    value.contentOffset.y + top > pastDistance
                }) { _, past in if let scrolledPast, scrolledPast.value.wrappedValue != past { scrolledPast.value.wrappedValue = past } }
                .background { if darkTop { ClockOnCover(state: header) } }
                .overlay { FloatingTabShade() }
                .overlay(alignment: .top) {
                    if geometry.safeAreaInsets.top > 0 {
                        if opaqueHeader {
                            ThemeStore.current.canvas
                                .frame(height: geometry.safeAreaInsets.top)
                                .offset(y: -geometry.safeAreaInsets.top)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        } else {
                            FeatheredHeaderBackdrop(state: header, height: geometry.safeAreaInsets.top, always: frosted)
                                .offset(y: -geometry.safeAreaInsets.top)
                        }
                    }
                }
        }.toolbarBackground(.hidden, for: .navigationBar)
    }
}

/// Dim scrolled content beneath the floating tabs without intercepting taps.
/// A keyboard or a page without tabs has a different bottom inset.
/// It gets lighter with the bar as that gets slimmer (`SlimTabShade`).
struct FloatingTabShade: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { geometry in
            let inset = geometry.safeAreaInsets.bottom
            if scheme == .dark, ThemeStore.current.native, inset > 48, inset < 160 {
                SlimTabShade().frame(height: inset + 45)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .offset(y: inset)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension View {
    func filterFooter(_ color: Color) -> some View {
        background(color.ignoresSafeArea(edges: .bottom))
            .overlay(alignment: .top) {
                LinearGradient(colors: [color.opacity(0), color], startPoint: .top, endPoint: .bottom)
                    .frame(height: 18).offset(y: -18).allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}
