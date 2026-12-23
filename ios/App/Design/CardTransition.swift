import SwiftUI
import TwilDiaryCore

/// A tap carries the exact rendered tile, even if this title also appears
/// in another shelf. No touch-coordinate sampling or global source lookup.
struct PosterOpening: Hashable {
    let destination: PosterDestination
    let source: Namespace.ID
}

enum PosterDestination: Hashable {
    case saved(String)
    case season(SavedTitleRoute)
    case catalog(CatalogRoute)
    case jelly(JellyDetailRoute)
}

protocol PosterValue: Hashable {
    var posterDestination: PosterDestination { get }
}
extension String: PosterValue { var posterDestination: PosterDestination { .saved(self) } }
extension SavedTitleRoute: PosterValue { var posterDestination: PosterDestination { .season(self) } }
extension CatalogRoute: PosterValue { var posterDestination: PosterDestination { .catalog(self) } }
extension JellyDetailRoute: PosterValue { var posterDestination: PosterDestination { .jelly(self) } }

/// One presentation per visit. Nested links use its own stack, so a swipe
/// back never mutates the path of the shelf underneath the cover.
@MainActor @Observable final class TitlePresentation: Identifiable {
    let tab: AppTab
    let source: Namespace.ID
    var root: PosterDestination
    var fromRandomPick = false
    var returningToSearch = false
    var path = NavigationPath()

    init(tab: AppTab, opening: PosterOpening) {
        self.tab = tab
        source = opening.source
        root = opening.destination
    }
}

private enum ZoomPart: Hashable { case artwork, unused }

extension EnvironmentValues {
    @Entry fileprivate var posterNamespace: Namespace.ID? = nil
    @Entry fileprivate var selectedPosterArt: Namespace.ID? = nil
}

private struct HasPosterArt: PreferenceKey {
    static let defaultValue: Namespace.ID? = nil
    static func reduce(value: inout Namespace.ID?, nextValue: () -> Namespace.ID?) {
        if value == nil { value = nextValue() }
    }
}

private struct PosterArt: ViewModifier {
    @Environment(\.posterNamespace) private var namespace
    @Environment(\.selectedPosterArt) private var selected
    @Namespace private var token
    func body(content: Content) -> some View {
        if let namespace {
            // Composite cards can contain several images. Only the outermost
            // first artwork becomes the source, never a logo or placeholder inside it.
            content.environment(\.posterNamespace, nil)
                .matchedTransitionSource(id: ZoomPart.artwork, in: selected == token ? namespace : token)
                .preference(key: HasPosterArt.self, value: token)
        } else { content }
    }
}

private struct PosterSource: ViewModifier {
    let source: Namespace.ID
    @State private var artwork: Namespace.ID?
    func body(content: Content) -> some View {
        // Text-only links and edge-to-edge cards use the whole label.
        content.environment(\.posterNamespace, source)
            .environment(\.selectedPosterArt, artwork)
            .onPreferenceChange(HasPosterArt.self) { artwork = $0 }
            .matchedTransitionSource(id: artwork == nil ? ZoomPart.artwork : .unused, in: source)
    }
}

private struct TitleZoom: ViewModifier {
    let source: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        if reduceMotion || animationsDisabled {
            content
        } else {
            content.navigationTransition(.zoom(sourceID: ZoomPart.artwork, in: source))
        }
    }
    private var animationsDisabled: Bool {
        #if DEBUG
        NavigationTiming.cardAnimationsOff
        #else
        false
        #endif
    }
}

extension View {
    func posterArtwork() -> some View { modifier(PosterArt()) }
    func posterSource(_ source: Namespace.ID) -> some View { modifier(PosterSource(source: source)) }
    func titleZoom(from source: Namespace.ID) -> some View { modifier(TitleZoom(source: source)) }
}

/// A separate namespace per rendered link distinguishes the same ID in
/// several rails and lets the system resolve its current position on return.
struct PosterButton<Label: View>: View {
    let action: (Namespace.ID) -> Void
    @ViewBuilder var label: () -> Label
    @Namespace private var source
    var body: some View {
        Button { action(source) } label: { label().posterSource(source) }
    }
}

struct CardLink<Value: PosterValue, Label: View>: View {
    let value: Value
    @ViewBuilder var label: () -> Label
    @Environment(AppRouter.self) private var router
    var body: some View {
        PosterButton { router.openFromPoster(value, source: $0) } label: { label() }
    }
}
