import SwiftUI
import UIKit
import TwilDiaryCore

enum DiaryTheme: String, CaseIterable, Identifiable {
    case twilight, ocean, jade, rose, amber, premiere, native
    var id: Self { self }
    var name: String { rawValue.capitalized }
    var field: Color {
        switch self {
        case .premiere: Color(webHex: "#121212")
        case .native: Color(uiColor: .secondarySystemBackground)
        default: Color(webHex: "#111115")
        }
    }
    /// Everything else the theme colours (see `ThemePalette`).
    var palette: ThemePalette {
        switch self {
        case .premiere: .premiere
        case .native: .native
        default: .classic
        }
    }
    var detail: String {
        switch self {
        case .twilight: "The original violet"
        case .ocean: "Clear, cool blue"
        case .jade: "A quiet mint glow"
        case .rose: "Soft pink after dark"
        case .amber: "Warm cinema gold"
        case .premiere: "Black, white and red"
        case .native: "Liquid Glass in light or dark"
        }
    }
    var ink: Color {
        switch self { case .twilight: Color(webHex: "#21182e"); case .ocean: Color(webHex: "#102039"); case .jade: Color(webHex: "#102820"); case .rose: Color(webHex: "#321622"); case .amber: Color(webHex: "#2c2010"); case .premiere, .native: Color(webHex: "#ffffff") }
    }
    var accent: Color {
        switch self {
        case .twilight: Color(webHex: "#b795f6")
        case .ocean: Color(webHex: "#82b8ff")
        case .jade: Color(webHex: "#79d8bc")
        case .rose: Color(webHex: "#f4a2c6")
        case .amber: Color(webHex: "#edbe73")
        case .premiere: Color(webHex: "#e50914")
        case .native: Color(uiColor: .systemBlue)
        }
    }
    /// The colour scheme the app asks for: always dark, except Native, which follows the iPhone.
    var colorScheme: ColorScheme? { palette.followsSystemAppearance ? nil : .dark }
    /// The scheme on screen: Native's own choice (Automatic, Light or Dark), every other theme dark.
    func colorScheme(native appearance: NativeAppearance) -> ColorScheme? {
        palette.followsSystemAppearance ? appearance.scheme : colorScheme
    }
}

/// Native's appearance (Settings → Appearance): follow the iPhone, or always light or dark, as in
/// Apple's own apps that offer it.
enum NativeAppearance: String, CaseIterable, Identifiable {
    case automatic, light, dark
    static let key = "nativeAppearance"
    var id: Self { self }
    var title: String { rawValue.capitalized }
    var scheme: ColorScheme? {
        switch self {
        case .automatic: nil
        case .light: .light
        case .dark: .dark
        }
    }
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .automatic: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

extension Color {
    init(webHex: String) {
        let raw = webHex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = UInt64(raw, radix: 16) ?? 0
        let rgb = raw.count == 8 ? value >> 8 : value
        self.init(.sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255, opacity: raw.count == 8 ? Double(value & 255) / 255 : 1)
    }
}

extension View {
    func diaryPanel(padding: CGFloat = 16, radius: CGFloat = 22, accentBorder: Bool = false, bordered: Bool = true) -> some View {
        modifier(DiaryPanelModifier(padding: padding, radius: radius, accentBorder: accentBorder, bordered: bordered))
    }
}

struct DiaryIcon: View {
    let name: String
    var size: CGFloat = 20
    var body: some View {
        Image(name).renderingMode(.template).resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }
}

extension Int {
    /// "1 watch", "3 watches": a count with the word that fits it.
    func counted(_ one: String, _ many: String) -> String { formatted() + " " + (self == 1 ? one : many) }
}

/// The app's small icon button: a faint 44 pt circle sized to its icon, never a padded glass bubble.
struct RoundTool: View {
    let icon: String
    var tint = Color(themed: "#c5c0cf")
    var size: CGFloat = 44
    var body: some View {
        DiaryIcon(name: icon, size: size * 0.43).foregroundStyle(tint).frame(width: size, height: size)
            .background(Color.primary.opacity(0.08), in: Circle()).frame(width: max(44, size), height: max(44, size)).contentShape(Circle())
    }
}

/// Sizes a poster by its width alone (height = width × 1.5). `.aspectRatio(contentMode: .fit)`
/// shrinks the whole poster whenever the height offered is tight, so a two-line title under it
/// made the poster smaller than its neighbours; this never gives way to the text.
struct PosterAspectLayout: Layout {
    var ratio: CGFloat = 1.5
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = proposal.width ?? 0
        let width = offered.isFinite && offered > 0 ? offered : 120
        return CGSize(width: width, height: (width * ratio).rounded())
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size)) }
    }
}
extension View {
    /// A 2:3 poster as wide as its card, whatever the text below it.
    func posterAspect(_ ratio: CGFloat = 1.5) -> some View { PosterAspectLayout(ratio: ratio) { self } }
}

/// A section heading's "see all": the same round chevron everywhere (Home, Explore, profiles,
/// rankings), instead of a mix of "Stats →" text links and buttons. The label is for VoiceOver.
/// The round › that opens a section's full page: the same button everywhere in the app.
/// Native: a thin light ring, no fill (owner's choice, 24 Dec 2026; the bare grey arrow had no style of its own).
struct RoundChevron: View {
    @Environment(\.sectionMorePressed) private var pressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if ThemeStore.current.native {
            Image(systemName: "chevron.right").font(.app(size: 13, weight: .bold)).foregroundStyle(Color.primary.opacity(0.9))
                .offset(x: pressed && !reduceMotion ? 2.5 : 0.5).animation(.snappy(duration: 0.2), value: pressed)
                .frame(width: 30, height: 30).overlay(Circle().strokeBorder(Color.primary.opacity(pressed ? 0.6 : 0.34), lineWidth: 1.4))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        } else { classic }
    }
    private var classic: some View {
        Image(systemName: "chevron.right").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.dateChipText)
            .frame(width: 44, height: 44).background(HomeStyle.round, in: Circle())
            .overlay(Circle().strokeBorder(HomeStyle.dateChipBorder, lineWidth: HomeStyle.hairline))
            .contentShape(Circle())
    }
}
/// The arrow moves on a little under the finger.
struct SectionMoreStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.environment(\.sectionMorePressed, configuration.isPressed) }
}
extension EnvironmentValues {
    @Entry var sectionMorePressed = false
}
struct SectionMoreLink<Value: Hashable>: View {
    let label: String
    let value: Value
    let identifier: String
    var body: some View {
        NavigationLink(value: value) { RoundChevron() }
            .buttonStyle(SectionMoreStyle()).accessibilityLabel(label).accessibilityIdentifier(identifier)
    }
}
struct SectionMoreButton: View {
    let label: String
    let identifier: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { RoundChevron() }
            .buttonStyle(SectionMoreStyle()).accessibilityLabel(label).accessibilityIdentifier(identifier)
    }
}

/// Compact 44 pt capsule buttons: dark violet with lavender text for the main action (as Add to
/// Planned), an outline for the rest.
struct DiaryCapsuleButtonStyle: ButtonStyle {
    var prominent = true
    /// Watch actions (Log a watch, Mark E3 watched): the bright lavender gradient with dark text.
    var bright = false
    /// A smaller capsule for actions inside list rows.
    var compact = false
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration, prominent: prominent, bright: bright, compact: compact) }
    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        let bright: Bool
        let compact: Bool
        @AppStorage("theme") private var theme = DiaryTheme.twilight
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            if ThemeStore.current.native { native } else { classic }
        }
        /// Native: Liquid Glass. The main and watch actions are the accent glass with white text
        /// (`.glassProminent`); the rest clear glass with accent text; destructive ones red.
        private var native: some View {
            let destructive = configuration.role == .destructive
            return configuration.label.font(.app(size: compact ? 14 : 16, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, compact ? 12 : 18).frame(minHeight: compact ? 34 : 44)
                .nativeGlassCapsule(prominent: (prominent || bright) && !destructive, ink: destructive ? Color(uiColor: .systemRed) : nil)
                .opacity(enabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed && !reduceMotion ? Motion.pressScale(0.97) : 1)
                .animation(reduceMotion ? nil : Motion.pressMotion(pressed: configuration.isPressed), value: configuration.isPressed)
        }
        private var classic: some View {
            let destructive = configuration.role == .destructive
            return configuration.label.font(.app(size: compact ? 13 : 15, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, compact ? 12 : 16).frame(minHeight: compact ? 36 : 44)
                .foregroundStyle(bright ? WatchStyle.ink : prominent ? HomeStyle.chipText : destructive ? Color(themed: "#ff8a80") : theme.accent)
                .background(bright ? AnyShapeStyle(WatchStyle.fill) : prominent ? AnyShapeStyle(HomeStyle.chip) : AnyShapeStyle(Color.primary.opacity(0.07)), in: Capsule())
                .overlay { if !prominent { Capsule().strokeBorder(HomeStyle.outline(0.12)) } }
                .opacity(enabled ? 1 : 0.45).contentShape(Capsule())
                .scaleEffect(configuration.isPressed && !reduceMotion ? Motion.pressScale(0.95) : 1)
                .animation(reduceMotion ? nil : Motion.pressMotion(pressed: configuration.isPressed), value: configuration.isPressed)
        }
    }
}
extension ButtonStyle where Self == DiaryCapsuleButtonStyle {
    static var diaryPrimary: DiaryCapsuleButtonStyle { DiaryCapsuleButtonStyle(prominent: true) }
    /// Logging a watch: the bright lavender gradient.
    static var diaryWatch: DiaryCapsuleButtonStyle { DiaryCapsuleButtonStyle(prominent: true, bright: true) }
    static var diarySecondary: DiaryCapsuleButtonStyle { DiaryCapsuleButtonStyle(prominent: false) }
    static var diaryRowPrimary: DiaryCapsuleButtonStyle { DiaryCapsuleButtonStyle(prominent: true, compact: true) }
    static var diaryRowSecondary: DiaryCapsuleButtonStyle { DiaryCapsuleButtonStyle(prominent: false, compact: true) }
}

/// A filter as a pill that opens its menu, as on Canvas and Explore.
/// The filter pill's surface: tinted when a filter is on; otherwise a faint fill, or Liquid Glass in Premiere.
private struct FilterPillSurface: ViewModifier {
    let active: Bool
    let accent: Color
    func body(content: Content) -> some View {
        if ThemeStore.current.native {
            // Native: clear glass, or the accent glass when a filter is on.
            content.background(active ? accent : Color(uiColor: .tertiarySystemFill), in: Capsule())
        } else if !active, ThemeStore.current.usesGlass {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content.background(active ? accent.opacity(0.12) : Color.primary.opacity(0.08), in: Capsule())
                .overlay(Capsule().strokeBorder(active ? accent.opacity(0.5) : Color.primary.opacity(0.14)))
        }
    }
}

struct FilterPill: View {
    let label: String
    var icon: String? = nil
    var active = false
    var compact = false
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        HStack(spacing: compact ? 5 : 7) {
            if let icon { DiaryIcon(name: icon, size: 16) }
            Text(label).font(.app(size: 15, weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
            DiaryIcon(name: "chevron-down", size: 13)
        }.foregroundStyle(active ? (ThemeStore.current.native ? .white : theme.accent) : Color(themed: "#f3f0f7"))
            .padding(.horizontal, compact ? 8 : 14).frame(minHeight: 38)
            .modifier(FilterPillSurface(active: active, accent: theme.accent))
            .frame(minHeight: 44).contentShape(Capsule())
    }
}

/// Each service's own current logo, in its own colours (from the service's site), sized like a
/// settings icon. Nothing is redrawn or reduced to a name.
struct BrandLogo: View {
    enum Service { case trakt, tmdb, tvdb, jellyfin, simkl, mdblist, wetrakr, cloudflare, anilist, imdb, myanimelist, metacritic, rottenTomatoes, letterboxd, tvtime }
    let service: Service
    var size: CGFloat = 34
    var body: some View {
        let corner = RoundedRectangle(cornerRadius: size * 0.225)
        Group {
            switch service {
            case .trakt: Image("trakt-mark").resizable().scaledToFit()
            case .jellyfin: Image("jellyfin-mark").resizable().scaledToFit().padding(size * 0.06)
            // TMDB's current green speech-bubble mark.
            case .tmdb: Image("tmdb-logo").resizable().scaledToFit().padding(size * 0.04)
            case .tvdb: Image("brand-tvdb").resizable().scaledToFit().padding(size * 0.05)
            case .simkl: Image("brand-simkl").resizable().scaledToFit().clipShape(corner)
            case .mdblist: Image("brand-mdblist").resizable().scaledToFit().clipShape(corner)
            // WeTrakr's "we" mark on its violet (drawn here; no image asset yet).
            case .wetrakr: Text("we").font(.app(size: size * 0.46, weight: .black, design: .rounded)).tracking(-size * 0.03)
                .foregroundStyle(.white).frame(width: size, height: size).background(Color(themed: "#4b3df5"), in: corner)
            // A square tile (the cloud is twice as wide as tall: sized first, then the tile).
            case .cloudflare: Image("brand-cloudflare").resizable().scaledToFit()
                .padding(size * 0.14).frame(width: size, height: size).background(.white, in: corner)
            case .anilist: Image("brand-anilist").resizable().scaledToFit()
                .padding(size * 0.08).frame(width: size, height: size).background(Color(themed: "#2b2d42"), in: corner)
            case .imdb: Image("brand-imdb").resizable().scaledToFit()
            case .myanimelist: Image("brand-myanimelist").resizable().scaledToFit().clipShape(corner)
            case .metacritic: Image("brand-metacritic").resizable().scaledToFit()
            case .rottenTomatoes: Image("brand-rottentomatoes").resizable().scaledToFit().clipShape(corner)
            case .letterboxd: Image("brand-letterboxd").resizable().scaledToFit().clipShape(corner)
            // TV Time's black "tv" on its yellow (drawn here; no image asset).
            case .tvtime: Text("tv").font(.app(size: size * 0.5, weight: .black, design: .rounded)).tracking(-size * 0.02)
                .foregroundStyle(.black).frame(width: size, height: size).background(Color(themed: "#FFD400"), in: corner)
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
    /// The logo for a rating source key ("imdb", "myanimelist", "tomatoes"…), if there is one.
    static func service(forRatingSource key: String) -> Service? {
        switch key {
        case "tmdb": .tmdb
        case "trakt": .trakt
        case "imdb": .imdb
        case "myanimelist", "mal": .myanimelist
        case "metacritic", "metacriticuser": .metacritic
        case "tomatoes", "popcorn": .rottenTomatoes
        case "letterboxd": .letterboxd
        case "simkl": .simkl
        case "anilist": .anilist
        default: nil
        }
    }
}

struct BrandMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let sx = rect.width / 24, sy = rect.height / 24
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        path.move(to: point(12, 1))
        path.addCurve(to: point(23, 12), control1: point(13.5, 8.5), control2: point(15.5, 10.5))
        path.addCurve(to: point(12, 23), control1: point(15.5, 13.5), control2: point(13.5, 15.5))
        path.addCurve(to: point(1, 12), control1: point(10.5, 15.5), control2: point(8.5, 13.5))
        path.addCurve(to: point(12, 1), control1: point(8.5, 10.5), control2: point(10.5, 8.5))
        path.closeSubpath(); return path
    }
}

/// A tab page's header: the logo, title and actions are the scroll's first row and scroll away
/// with the page (true full screen; search and navigation live in the tab bar and gestures).
struct PageHeader: View {
    let name: String
    var count: String? = nil
    /// Home draws the header over the Continue watching backdrop.
    var overArtwork = false
    /// Library's Select button.
    var onSelect: (() -> Void)? = nil
    var height: CGFloat = 56
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var heldForPick = false
    @State private var angle = 0.0
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        let logoTrailing = isHome && !Studio.on(.homeHeaderLeft)
        HStack(spacing: 10) {
            // The spinning logo lives on Home only; other pages lead with a bigger title.
            // Design Lab can move the star to the leading edge.
            if isHome && !logoTrailing { logo }
            title
            Spacer(minLength: 0)
            if logoTrailing { logo }
            if let onSelect { glassButton("circle-check", label: "Select titles", id: "library-select", action: onSelect) }
        }.frame(minHeight: height).padding(.horizontal, isHome ? 16 : 14)
    }
    private var isHome: Bool { name == "TwilDiary" }
    private var logo: some View {
        Button {
            // The release that ends a long press (the random pick) isn't a tap.
            if heldForPick { heldForPick = false; return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.65)) { angle += 270 }
            // With JellySpace's Face ID lock on, the scan happens here, on Home, and JellySpace opens
            // once it passes (not a grey page first, then the scan).
            Task {
                guard await JellyFaceLock.shared.enter() else { return }
                router.enterSpace()
            }
        } label: {
            // The original Liquid Glass logo (owner's choice): the mark in the theme's accent on glass.
            BrandMark().fill(theme.accent).frame(width: 22, height: 22).rotationEffect(.degrees(angle))
                .frame(width: 44, height: 44)
                // See-through glass, as the other header buttons (owner's choice over a dark face);
                // held to the dark look so it doesn't flip between light and dark over bright artwork.
                .glassEffect(.regular.interactive(), in: Circle())
                .environment(\.colorScheme, ThemeStore.current.native ? colorScheme : .dark)
                // The tap shape sits outside the glass; otherwise the interactive glass takes the tap.
                .frame(width: 44, height: 44).contentShape(Circle())
                // JellySpace opens out of the star, wherever Home has scrolled it to.
                .onGeometryChange(for: CGPoint.self) { let frame = $0.frame(in: .global); return CGPoint(x: frame.midX, y: frame.midY) } action: { router.star = $0 }
        }.buttonStyle(.plain)
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in heldForPick = true; presentPick() })
            .haptic(.impact(weight: .light), trigger: angle).accessibilityLabel("JellySpace").accessibilityHint("Press and hold for a random pick")
            .accessibilityAction(named: "Random pick") { presentPick() }
            .accessibilityIdentifier("random-pick-logo")
    }
    private func presentPick() {
        if router.randomPick == nil { router.presentRandomPick() }
    }
    @ViewBuilder private var title: some View {
        if ThemeStore.current.native {
            // Native: a large title, 34 pt bold in the label colour, as every Apple app's root page.
            Text(name).font(.app(size: name == "TwilDiary" ? 30 : 34, weight: .bold)).foregroundStyle(Color(uiColor: .label))
                .lineLimit(1).minimumScaleFactor(0.7).accessibilityIdentifier(name == "TwilDiary" ? "" : "page-title")
        } else if name == "TwilDiary" {
            // Design: one 24 pt bold word with a left-to-right #f5f0ff → #b79cff gradient.
            Text("TwilDiary").font(.app(size: 24, weight: .bold)).tracking(-0.48)
                .foregroundStyle(LinearGradient(colors: [Color(themed: "#f5f0ff"), Color(themed: "#b79cff")], startPoint: .leading, endPoint: .trailing))
        } else { Text(name).font(.app(size: 32, weight: .bold)).tracking(-1.3).foregroundStyle(Color(themed: "#f3f0f7")).lineLimit(1).minimumScaleFactor(0.7).accessibilityIdentifier("page-title") }
        if let count {
            Text(count).font(.app(size: 13)).foregroundStyle(Color(themed: "#a09aa9")).lineLimit(1)
                .contentTransition(.numericText()).animation(reduceMotion ? nil : Motion.smooth, value: count)
        }
    }
    private func glassButton(_ icon: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DiaryIcon(name: icon, size: 20).foregroundStyle(Color(themed: "#e6e2ec")).frame(width: 44, height: 44)
                .modifier(HeaderButtonFace()).frame(width: 44, height: 44).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(label).accessibilityIdentifier(id)
    }
}

struct SearchField: View {
    let placeholder: String
    @Binding var text: String
    let label: String
    var autoFocus = false
    var focusRevision = 0
    var dismissRevision = 0
    /// Search by description (Gemini): the small AI pill turns it on, and the border glows in
    /// Gemini's colours while it's on. nil: no pill.
    var ai: Binding<Bool>? = nil
    /// The keyboard's Search key.
    var onSearch: (() -> Void)? = nil
    /// On Liquid Glass (see-through, for a field floating over a page) instead of the theme's fill.
    var glass = false
    @State private var didAutoFocus = false
    @State private var focusRetry: Task<Void, Never>?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Gemini's blue, violet, rose and gold, round the border and back to blue.
    /// AI looks the same everywhere: CineMind's glow colours on the AI pill and the field's ring.
    static let geminiColors = CineGlow.colours + [CineGlow.colours[0]]
    private var aiOn: Bool { ai?.wrappedValue == true }
    /// A capsule, as iOS's search field.
    private let fieldRadius: CGFloat = 24
    var body: some View {
        HStack(spacing: 10) {
            // iOS's own search bar in every theme (owner's request): the system magnifying glass, 17 pt
            // text, the round clear button, a capsule; each theme keeps its own fill.
            Image(systemName: "magnifyingglass").font(.app(size: 17, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(aiOn ? "Describe a title" : placeholder, text: $text, prompt: Text(aiOn ? "Describe a title" : placeholder).foregroundColor(HomeStyle.secondary)).font(.app(size: 17)).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search).focused($focused).onSubmit { focused = false; onSearch?() }.accessibilityLabel(aiOn ? "Search by description" : label)
            if let ai { aiPill(ai) }
            if !text.isEmpty {
                Button { text = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").font(.app(size: 17)).foregroundStyle(.tertiary).frame(width: 26, height: 32)
                }.buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }.padding(.horizontal, 14).frame(minHeight: 48)
            .background { if !glass { DiaryControlSurface(shape: RoundedRectangle(cornerRadius: fieldRadius, style: .continuous), field: true) } }
            .glassEffect(glass ? .regular.interactive() : .identity, in: RoundedRectangle(cornerRadius: fieldRadius, style: .continuous))
            // The assistant's glow while AI search is on, in every theme (owner's request).
            .overlay { if aiOn { geminiGlow.transition(.opacity) } }
            .animation(.smooth(duration: 0.3), value: aiOn)
            .onDisappear { focusRetry?.cancel(); focused = false }
            .onChange(of: focusRevision) { _, _ in
                focusRetry?.cancel()
                focused = true
                // When a re-tap also pops a detail page, focus may need to wait for the field.
                // A deliberate scroll or dismissal must always win over that delayed request.
                focusRetry = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                    if !focused { focused = true }
                }
            }
            .onChange(of: focused) { _, active in if !active { focusRetry?.cancel() } }
            .onChange(of: dismissRevision) { _, _ in focusRetry?.cancel(); focused = false }
            .task { if autoFocus && !didAutoFocus { didAutoFocus = true; focused = true } }
    }
    /// "AI" in a small pill: grey when off, Gemini's gradient when on.
    private func aiPill(_ ai: Binding<Bool>) -> some View {
        Button { ai.wrappedValue.toggle(); if ai.wrappedValue { focused = true } } label: {
            Text("AI").font(.app(size: 12, weight: .bold)).foregroundStyle(ai.wrappedValue ? .white : Color(themed: "#a09aa9"))
                .padding(.horizontal, 9).frame(height: 24)
                .background {
                    if ai.wrappedValue { Capsule().fill(LinearGradient(colors: Array(Self.geminiColors.prefix(3)), startPoint: .leading, endPoint: .trailing)) }
                    else { Capsule().fill(Color.primary.opacity(0.08)).overlay(Capsule().strokeBorder(HomeStyle.outline(0.14), lineWidth: 0.75)) }
                }
                .frame(minWidth: 36, minHeight: 36).contentShape(Rectangle())
        }.buttonStyle(.plain).haptic(.selection, trigger: ai.wrappedValue)
            .accessibilityLabel("Search by description with AI").accessibilityValue(ai.wrappedValue ? "On" : "Off").accessibilityIdentifier("search-ai")
    }
    /// The border in Gemini's colours, turning slowly, with a soft glow outside it.
    private var geminiGlow: some View {
        // A turn every 4 s, from the clock (an endless animation started with AI search also carried
        // whatever moved then: the field could keep swaying with the ring).
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let gradient = AngularGradient(colors: Self.geminiColors, center: .center, angle: .degrees(reduceMotion ? 0 : CineGlow.turn(context.date, period: 4)))
            ZStack {
                RoundedRectangle(cornerRadius: fieldRadius, style: .continuous).stroke(gradient, lineWidth: 6).blur(radius: 9).opacity(0.75)
                RoundedRectangle(cornerRadius: fieldRadius, style: .continuous).strokeBorder(gradient, lineWidth: 1.8)
            }
        }.allowsHitTesting(false)
    }
}

@MainActor enum DemoArtwork {
    static let cache = NSCache<NSString, UIImage>()
    static func image(_ path: String) -> UIImage? {
        if let saved = cache.object(forKey: path as NSString) { return saved }
        if path.hasPrefix("scene:") {
            let scenes: [String: CGRect] = ["frieren": CGRect(x: 506, y: 446, width: 287, height: 120), "night": CGRect(x: 510, y: 795, width: 285, height: 145), "severance": CGRect(x: 496, y: 1150, width: 299, height: 135), "again": CGRect(x: 510, y: 1480, width: 285, height: 110)]
            guard let crop = scenes[String(path.dropFirst(6))], let file = Bundle.main.path(forResource: "glance-reference-atlas", ofType: "jpg"), let source = UIImage(contentsOfFile: file)?.cgImage?.cropping(to: crop) else { return nil }
            let image = UIImage(cgImage: source); cache.setObject(image, forKey: path as NSString); return image
        }
        let name = path.hasPrefix("asset:") ? String(path.dropFirst(6)) : URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let windows: [String: CGRect] = ["frieren": CGRect(x: 60, y: 335, width: 193, height: 240), "night": CGRect(x: 60, y: 711, width: 193, height: 242), "severance": CGRect(x: 60, y: 1084, width: 193, height: 212), "again": CGRect(x: 60, y: 1426, width: 193, height: 177)]
        let image: UIImage?
        if path.hasPrefix("/demo/"), let crop = windows[name], let file = Bundle.main.path(forResource: "glance-reference-atlas", ofType: "jpg"), let source = UIImage(contentsOfFile: file)?.cgImage?.cropping(to: crop) { image = UIImage(cgImage: source) }
        else if let file = Bundle.main.path(forResource: name, ofType: "jpg") { image = UIImage(contentsOfFile: file) }
        else { image = nil }
        if let image { cache.setObject(image, forKey: path as NSString) }; return image
    }
}

struct Artwork: View {
    let path: String?
    var title: String = ""
    var initialsOnly = true
    var personPlaceholder = false
    /// Where a cropped image anchors: `.top` keeps portraits' faces in frame.
    var alignment: Alignment = .center
    var contentMode: ContentMode = .fill
    /// Full-width profiles can use the original public TMDB portrait before downsampling.
    var prefersOriginal = false
    /// Episode stills: plain grey while loading (no coloured gradient flashing in before the
    /// picture), and `title` (the episode number) in grey when there is no still.
    var plainPlaceholder = false
    /// Render the badge with its bitmap, or with a final named fallback after retries.
    var posterScore: Double? = nil
    var scoreCorner: Alignment = .topLeading
    @Environment(\.displayScale) private var displayScale
    private var theme: DiaryTheme { TilePrefs.shared.theme }
    @State private var loadedArtwork: PublicArtworkBitmap?
    @State private var loadedRequest: PublicArtworkRequest?
    var body: some View {
        GeometryReader { proxy in
          let request = PublicArtworkRequest(path: path, pixels: Double(max(proxy.size.width, proxy.size.height) * displayScale),
                                             width: Double(proxy.size.width * displayScale), prefersOriginal: prefersOriginal)
          // A size change keeps the previous bitmap of the same image until the new size is decoded.
          let bitmap: PublicArtworkBitmap? = request.flatMap { request in
              (loadedRequest == request ? loadedArtwork : nil) ?? PublicArtworkCache.shared.cached(request) ?? (loadedRequest?.url == request.url ? loadedArtwork : nil)
          }
          ZStack {
            // A fitted image leaves the spare space clear for whatever is behind it. The gradient is
            // drawn only while there's no image over it: under a loaded poster it was two more
            // layers per tile composited on every frame of a scroll (eight per Canvas list card).
            if contentMode == .fit { Color.clear }
            else if bitmap == nil, plainPlaceholder { Color(uiColor: .secondarySystemFill) }
            else if bitmap == nil, initialsOnly || personPlaceholder {
                LinearGradient(colors: [tint, theme.initialsBase], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay(.black.opacity(0.52))
            }
            else if bitmap == nil {
                LinearGradient(colors: [Color(themed: "#243638"), Color(themed: "#17151e"), Color(themed: "#17151e")], startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [theme.placeholderGlow, .clear], center: UnitPoint(x: 0.8, y: 0.05), startRadius: 0, endRadius: max(proxy.size.width, proxy.size.height) * 0.7)
            }
            if let path, path.hasPrefix("asset:") || path.hasPrefix("/demo/") || path.hasPrefix("scene:"), let image = DemoArtwork.image(path) { Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode).frame(width: proxy.size.width, height: proxy.size.height, alignment: alignment).clipped() }
            else if let image = Self.fixtureImage(path) { Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode).frame(width: proxy.size.width, height: proxy.size.height, alignment: alignment).clipped() }
            else if let request {
                // While loading, only the gradient shows: the named placeholder appears
                // only after a load failed, so new cells no longer flash title text
                // before their poster.
                if let bitmap {
                    // High-quality resampling: small sources (AniList's 230 px portraits) stay smooth when enlarged.
                    Image(decorative: bitmap.image, scale: displayScale).resizable().interpolation(.high).aspectRatio(contentMode: contentMode)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: alignment).clipped()
                } else if loadedRequest == request { placeholder(size: proxy.size) }
            } else { placeholder(size: proxy.size) }
          }.frame(width: proxy.size.width, height: proxy.size.height).clipped()
            .accessibilityHidden(true)
            .overlay(alignment: posterScore == nil ? scoreCorner : Studio.badgeCorner(scoreCorner)) {
                if let posterScore, posterScore > 0,
                   bitmap != nil || request == nil || loadedRequest == request || Self.fixtureImage(path) != nil {
                    PosterScoreBadge(score: posterScore)
                }
            }
            .task(id: request) {
                guard Self.fixtureImage(path) == nil else { return }
                guard let request else { loadedArtwork = nil; loadedRequest = nil; return }
                if let saved = PublicArtworkCache.shared.cached(request) { loadedRequest = request; loadedArtwork = saved; return }
                var bitmap = await PublicArtworkCache.shared.image(request)
                // A load that failed (often the first one right after launch, while the network
                // wakes up) is asked again a few times before the placeholder stays: Home's hero
                // was left without its artwork after a cold start.
                for wait in [2.0, 6.0, 15.0] where bitmap == nil {
                    guard !Task.isCancelled else { return }
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    bitmap = await PublicArtworkCache.shared.image(request, retrying: true)
                }
                guard !Task.isCancelled else { return }
                // Downloaded just now: a short cross-fade from the placeholder, not a snap.
                withAnimation(.easeOut(duration: 0.22)) { loadedRequest = request; loadedArtwork = bitmap }
            }
        }.contentShape(Rectangle()).posterArtwork()
    }
    private var tint: Color {
        let values = ["#543173", "#514779", "#294959", "#345682", "#477062", "#73435f"]
        return Color(themed: values[title.unicodeScalars.reduce(0) { $0 + Int($1.value) } % values.count])
    }
    static func fixtureImage(_ path: String?) -> UIImage? {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--ui-testing"), let path, path.contains("image.tmdb.org/t/p/") else { return nil }
        return DemoArtwork.image(path.contains("backdrop") ? "/demo/frieren-hero-v2.jpg" : "asset:frieren")
        #else
        return nil
        #endif
    }
    @ViewBuilder private func placeholder(size: CGSize) -> some View {
        if plainPlaceholder {
            Text(title).font(.app(size: min(24, max(14, min(size.width, size.height) * 0.3)), weight: .semibold)).foregroundStyle(HomeStyle.secondary)
        } else if personPlaceholder {
            Image(systemName: "person.fill")
                .font(.system(size: max(14, min(size.width, size.height) * 0.36)))
                .foregroundStyle(.white.opacity(0.85)).accessibilityHidden(true)
        } else if initialsOnly { initials }
        else {
            // Just the clapperboard: every card already shows the title beside or below its artwork.
            DiaryIcon(name: "clapperboard", size: min(34, max(16, min(size.width, size.height) * 0.3)))
                .foregroundStyle(Color(themed: "#d2c4e4"))
        }
    }
    private var initials: some View { Text(title.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()).font(.app(size: 24, weight: .bold)).foregroundStyle(.white.opacity(0.92)) }
}

struct RatingBadge: View {
    let score: Double
    var community = true
    var source: String? = nil
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: community ? "star.fill" : "person.fill").font(.app(size: community ? 10 : 12))
                .foregroundStyle(Color(themed: community ? "#ffe030" : "#f4d06a"))
            // Your ratings are whole numbers ("8"); community scores keep their decimal ("7.3").
            Text(score, format: .number.precision(community ? .fractionLength(1) : .fractionLength(0...1))).frame(minHeight: community ? 17.25 : 18)
        }.font(.app(size: community ? 11.5 : 12, weight: community ? .medium : .semibold))
            .lineLimit(1).fixedSize(horizontal: true, vertical: true)
            .foregroundStyle(Color(themed: community ? "#f5f5f5" : "#f3f0f7"))
            // No text shadow: the badge already sits on a dark capsule, and a blurred
            // shadow costs an offscreen render pass for every poster in a scrolling grid.
            .padding(.horizontal, community ? 6 : 4).padding(.vertical, 3)
            .background(Color(themed: community ? "#00000099" : "#07090cdd"), in: RoundedRectangle(cornerRadius: community ? 99 : 7))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(source ?? (community ? "Community" : "Your")) rating \(score, format: .number.precision(community ? .fractionLength(1) : .fractionLength(0...1))) out of 10"))
    }
}

struct PosterCard: View {
    let title: MediaTitle
    var personalRating = false
    var archived = false
    @Environment(DiaryStore.self) private var store
    private var ratingSource: PublicRatingSource { TilePrefs.shared.ratingSource }
    private var theme: DiaryTheme { TilePrefs.shared.theme }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Artwork(path: title.poster, title: title.name, initialsOnly: !personalRating).posterAspect()
                .overlay(alignment: personalRating ? .bottomLeading : .topLeading) { if let score = displayedScore { RatingBadge(score: score, community: !personalRating).padding(6) } }
                .overlay(alignment: .bottom) { if !personalRating && title.status != "completed" && progress > 0 { GeometryReader { proxy in Rectangle().fill(theme.accent.opacity(0.267)).overlay(alignment: .leading) { Rectangle().fill(theme.accent).frame(width: proxy.size.width * progress) } }.frame(height: 4) } }
                .overlay(alignment: .bottomTrailing) { statusBadge }
                .overlay(alignment: personalRating ? .topLeading : .bottomLeading) { availabilityBadges.padding(8) }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(title.name).font(.app(size: 15, weight: .semibold)).lineSpacing(2.3).foregroundStyle(Color(themed: "#f3f0f7")).shelfNameLines()
        }.contentShape(Rectangle()).accessibilityElement(children: .ignore).accessibilityLabel(title.name).accessibilityValue(accessibleDetails)
    }
    private var displayedScore: Double? { personalRating ? title.score : store.publicScore(title, source: ratingSource) }
    private var present: Bool { !archived && store.hasPresentLocation(title.id) }
    private var accessibleDetails: String {
        [title.categoryName, archived ? "In Trash" : title.status.capitalized, displayedScore.map { "Rating " + $0.formatted(.number.precision(.fractionLength(1))) }, title.status != "completed" && progress > 0 ? "\(Int((progress * 100).rounded())) percent watched" : nil, title.queued == true ? "In Queue" : nil, !personalRating && present ? "On your PC" : nil].compactMap { $0 }.joined(separator: ", ")
    }
    @ViewBuilder private var statusBadge: some View {
        if personalRating {
            DiaryIcon(name: title.statusIconName, size: 18).foregroundStyle(Color(themed: title.status == "planned" ? "#b9dcff" : "#d3d4dc"))
                .frame(width: 26, height: 26).background(Color(themed: "#080a10e8"), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.42))).padding(6)
        } else if title.status == "completed" && !archived {
            // On a dark disc, not a blurred shadow: a shadow costs a render pass of its own for every
            // completed poster in a grid as it scrolls.
            Image(systemName: "checkmark").font(.app(size: 15, weight: .heavy))
                .foregroundStyle(theme.accent)
                .frame(width: 26, height: 26).background(Color.black.opacity(0.5), in: Circle()).padding(8)
        }
    }
    private var availabilityBadges: some View {
        VStack(alignment: .leading, spacing: 5) {
            if title.queued == true {
                DiaryIcon(name: "download", size: 14).foregroundStyle(theme.accent).frame(width: 27, height: 27)
                    .background(Color(themed: "#080c10d9"), in: RoundedRectangle(cornerRadius: 7))
            }
            if present && !personalRating {
                DiaryIcon(name: "monitor", size: 14).foregroundStyle(Color(themed: "#9edbc4"))
                    .frame(width: 27, height: 27).background(Color(themed: "#080c10b8"), in: RoundedRectangle(cornerRadius: 7))
            }
        }
    }
    private var progress: Double {
        store.libraryProgress(title)
    }
}

/// The switch under a page's title (Library's categories, Canvas's Movies, Shows and Lists): the choices
/// share one track and the chosen one sits on a raised thumb that slides across (as iOS 26's own).
struct PageSwitch<Value: Hashable>: View {
    struct Item: Identifiable {
        let value: Value
        let label: String
        let id: String
        var count: Int? = nil
        var dimmed = false
    }
    let items: [Item]
    let selection: Value
    let choose: (Value) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pill
    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                let selected = item.value == selection
                Button { choose(item.value) } label: {
                    HStack(spacing: 5) {
                        Text(item.label)
                        if let count = item.count {
                            Text(count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                                .contentTransition(.numericText())
                        }
                    }.font(.app(size: 13, weight: selected ? .semibold : .medium)).foregroundStyle(item.dimmed && !selected ? Color(uiColor: .tertiaryLabel) : Color(uiColor: .label))
                        .lineLimit(1).fixedSize().padding(.horizontal, 4)
                        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                        .background {
                            if selected {
                                Capsule().fill(ThemePalette.adaptive(dark: 0.4, light: 1))
                                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                                    .matchedGeometryEffect(id: "category-pill", in: pill)
                            }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier(item.id).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(3).frame(maxWidth: .infinity).background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.22), value: selection)
            .haptic(.selection, trigger: selection)
    }
}

/// All · Movies · Shows · Anime as pills: the selected one is filled with the theme accent.
/// Shared by Glance and Library so both read and behave the same.
struct CategoryPicker: View {
    @Binding var selection: LibraryCategory
    /// Glance's design shows each category's count ("All 55", "Movies 8") on dark pills.
    var counts: [LibraryCategory: Int]? = nil
    /// Trash: every category on its own dark pill (the reference design).
    var pills = false
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The accent pill glides from one category to the next instead of jumping.
    @Namespace private var pill
    var body: some View {
        if ThemeStore.current.native { native } else { classic }
    }
    private var native: some View {
        PageSwitch(items: LibraryCategory.allCases.map { category in
            // A category with nothing in it reads dimmer before you tap it (it still opens).
            PageSwitch.Item(value: category, label: category.rawValue, id: "category-" + category.rawValue.lowercased(), count: counts?[category], dimmed: counts?[category] == 0)
        }, selection: selection, choose: choose)
            .padding(.horizontal, 16).padding(.vertical, 4)
    }
    private var classic: some View {
        let shown = selection
        return HStack(spacing: 6) {
            ForEach(LibraryCategory.allCases) { category in
                let selected = shown == category
                Button { choose(category) } label: {
                    HStack(spacing: 6) {
                        Text(category.rawValue)
                        if let count = counts?[category] {
                            Text(count.formatted()).foregroundStyle(selected ? theme.ink.opacity(0.75) : HomeStyle.secondary).monospacedDigit()
                        }
                    }.font(.app(size: 15, weight: .semibold))
                        // A category with nothing in it reads dimmer (it still opens).
                        .foregroundStyle(selected ? theme.ink : counts == nil && !pills ? Color(themed: "#c5c0cf") : counts?[category] == 0 ? HomeStyle.muted : HomeStyle.primary)
                        .padding(.horizontal, counts == nil ? 16 : 14).frame(minHeight: 40)
                        .background {
                            if selected { Capsule().fill(theme.accent).matchedGeometryEffect(id: "category-pill", in: pill) }
                            else if counts != nil || pills { Capsule().fill(HomeStyle.round).overlay(Capsule().strokeBorder(HomeStyle.dateChipBorder, lineWidth: HomeStyle.hairline)) }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("category-" + category.rawValue.lowercased()).accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 14).padding(.vertical, 4)
            // A side swipe changes the selection directly; the pill follows it the same way.
            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: selection)
            .haptic(.selection, trigger: shown)
    }
    private func choose(_ category: LibraryCategory) {
        // The pill animates locally. A previous animation must never commit
        // over a more recent tap or a horizontal swipe.
        if selection != category { selection = category }
    }
}

/// The − / + circles. Live Liquid Glass samples and blurs what's behind it every frame; on the large
/// cards (Glance's top card, Home) that's worth it, but dozens of list and grid cards each carrying two
/// made Glance stutter while scrolling. Those get the same look as plain fills.
/// A legibility shadow only where text sits on artwork; an invisible one still renders offscreen.
struct TextShadow: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.shadow(color: .black.opacity(0.6), radius: 4, y: 1) } else { content }
    }
}

/// Watch actions keep the bright lavender gradient with dark text (Start, + E2, Log watch, the
/// round +); other main buttons are dark violet with lavender text.
enum WatchStyle {
    // The theme's play button: lilac in the original themes, white with black text in Premiere.
    static var fill: LinearGradient { LinearGradient(colors: [ThemeStore.current.watchTop, ThemeStore.current.watchBottom], startPoint: .top, endPoint: .bottom) }
    static var ink: Color { ThemeStore.current.watchInk }
}

/// A page header's round button: glass, or a flat grey circle in Native.
private struct HeaderButtonFace: ViewModifier {
    func body(content: Content) -> some View {
        if ThemeStore.current.native { content.background(Color(uiColor: .tertiarySystemFill), in: Circle()) }
        else { content.glassEffect(.regular.interactive(), in: Circle()) }
    }
}

private struct CardCircle: ViewModifier {
    let glass: Bool
    let tint: Color?
    func body(content: Content) -> some View {
        if glass {
            content.glassEffect(tint.map { Glass.regular.tint($0).interactive() } ?? .regular.interactive(), in: Circle())
        } else {
            content.background(Circle().fill(tint ?? Color.primary.opacity(0.14)))
                .overlay(Circle().strokeBorder(.white.opacity(tint == nil ? 0.18 : 0.25), lineWidth: 0.75))
        }
    }
}


struct ProgressCard: View {
    private var theme: DiaryTheme { TilePrefs.shared.theme }
    let title: MediaTitle
    var compact = false
    var grid = false
    /// Glance's large card for the most recently updated title: full artwork, text on a scrim.
    var hero = false
    /// The large card's label: what put it first (the order Glance is in).
    var heroLabel = "LAST WATCHED"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(DiaryStore.self) private var store
    @State private var loadedCard: WatchCard?
    @AppStorage("hideSpoilers") private var hideSpoilers = true
    /// The card shown. A show's card read before its episodes are (an empty "E0 of 0", which
    /// happens for a moment each time Home appears or refreshes) never replaces real progress:
    /// the last real one stays until real numbers come back, so the buttons don't jump.
    private var card: WatchCard? {
        var candidates = [loadedCard, store.cachedCard(title)].compactMap { $0 }
        // A diary kept on the phone works its card out at once: a page the carousel turns to
        // shows its progress straight away instead of "Checking progress…" first.
        if candidates.isEmpty, store.diarySource != "server" { candidates = [store.localCard(title)] }
        guard title.isSeries else { return candidates.first }
        return candidates.first { $0.progress.total > 0 } ?? Self.lastReal[title.id] ?? candidates.first
    }
    /// Each show's last card with real progress, kept across the card being rebuilt.
    @MainActor private static var lastReal: [String: WatchCard] = [:]
    @State private var watchFeedback = 0
    /// New watches only (not removals): the mark button throws a star burst.
    @State private var sparks = 0
    @State private var suppressNavigationUntil = Date.distantPast
    /// Notes open as their own sheet over the card, not the whole title page.
    @State private var showNotes = false
    @State private var waitedForProgress = false
    /// Progress worth showing: a card, and for a show its episode count.
    @Namespace private var progressSource
    private var progressKnown: Bool { card.map { !title.isSeries || $0.progress.total > 0 } ?? false }
    @Environment(AppRouter.self) private var router
    var body: some View {
        ZStack(alignment: .leading) {
            Group { if compact { compactContent } else if hero { heroContent } else { glanceContent } }
                .background {
                    GeometryReader { proxy in
                        Button { openTitle() } label: {
                            Group {
                                // Home's hero draws its backdrop behind the whole page header instead.
                                if compact { Color.clear }
                                else if hero {
                                    Artwork(path: cardBackdrop, title: title.name).overlay(scrim)
                                        // A darker fade under the text, so the label and title read on busy art.
                                        .overlay { LinearGradient(stops: [.init(color: .black.opacity(0), location: 0.25), .init(color: .black.opacity(0.78), location: 1)], startPoint: .top, endPoint: .bottom) }
                                }
                                else if ThemeStore.current.native || studioGroupedRow { Color.clear }
                                else { Rectangle().fill(HomeStyle.card) }
                            }.frame(width: proxy.size.width, height: proxy.size.height).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("Open " + title.name).accessibilityIdentifier("progress-cover-" + title.id)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                // Studio's compact rows share one card drawn by the list, so each row draws none.
                .background { if ThemeStore.current.native && !compact && !hero && !studioGroupedRow { Color.clear.nativeCard(radius: cornerRadius) } }
                .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.white.opacity(compact || studioGroupedRow || (ThemeStore.current.native && !hero) ? 0 : 0.17)))
        }.clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .posterSource(progressSource)
            .task(id: store.cardRevision(title.id)) { await loadCard() }
            .haptic(.success, trigger: watchFeedback)
            .sheet(isPresented: $showNotes) { TitleNotesSheet(titleID: title.id) }
    }
    /// Home's Continue watching text over the page backdrop (owner's design): title, "S2 · E3 of 8",
    /// the bar with "38% complete" and the time left, then the same − / + controls as Glance.
    /// A season with an available first episode gets a labeled watch action.
    private var notStarted: Bool { title.isSeries && (card.map { $0.progress.watched == 0 && $0.next != nil } ?? false) }
    private var watchHeading: String {
        guard let card else { return "Up next" }
        if card.progress.watched > 0 { return "Continue watching" }
        if title.isSeries && !store.watchedEpisodeIDs(title.id).isEmpty { return "Next season" }
        return "Start watching"
    }
    private var compactContent: some View {
        // Design spacing: label, 8, title, 6, "S2 · E4 of 12", then the bar row; the watch controls sit on
        // the middle of the bar and its labels together.
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            // A plain white label (the spaced lilac capitals were lost on bright art).
            Text(watchHeading).font(.app(size: 13, weight: .semibold)).tracking(0.4).foregroundStyle(.white.opacity(0.9))
                .frame(height: 16).padding(.bottom, 7)
                .shadow(color: .black.opacity(0.5), radius: 6, y: 1).accessibilityAddTraits(.isHeader)
            Button { openTitle() } label: {
                Text(title.name).font(.app(size: 26, weight: .bold)).tracking(-0.52).foregroundStyle(Color(themed: "#f5f5f7"))
                    .lineLimit(1).multilineTextAlignment(.leading).shadow(color: .black.opacity(0.55), radius: 8, y: 2)
            }.buttonStyle(.plain).accessibilityIdentifier("progress-title-" + title.id)
            // Its row fades in once progress is known, instead of one row flashing into the other:
            // an empty card ("E0 of 0", episodes not read yet) counts as not known (at most 2 s).
            Group { if notStarted { startRow } else { progressRow } }
                .opacity(progressKnown || waitedForProgress ? 1 : 0)
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: progressKnown || waitedForProgress)
                .task { try? await Task.sleep(for: .seconds(2)); waitedForProgress = true }
        // Studio's episode track adds a line under "Season 2 · 12 episodes".
        }.padding(.horizontal, 8).frame(height: Studio.on(.heroTrack) ? 232 : 196)
    }
    private var progressRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(homeLine).font(.app(size: 14)).foregroundStyle(Color(themed: "#d8d4e6")).lineLimit(1).frame(height: 20).padding(.top, 6)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    if let card, title.isSeries, Studio.on(.heroTrack), StudioEpisodeTrack.fits(card.progress.total) {
                        // Studio: a capsule per episode; the next one outlined.
                        StudioEpisodeTrack(watched: card.progress.watched, total: card.progress.total, showsNext: card.next != nil).frame(width: 186)
                    } else {
                        GeometryReader { proxy in RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.28)).overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 3).fill(.tint).frame(width: proxy.size.width * fraction) } }.frame(width: 186, height: 5)
                    }
                    // Preserve the stepper and give long durations their own compact variant.
                    let action = card == nil ? "Checking progress…" : title.isSeries && card?.next != nil
                        ? "Mark E\(card?.next?.number ?? 0) watched" : "\(Int((fraction * 100).rounded()))% complete"
                    let left = cardText?.timeLeft
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            Text(action).fontWeight(.semibold)
                            if let left { Text("· " + left).monospacedDigit() }
                        }.fixedSize()
                        if let left {
                            Text(action.replacingOccurrences(of: " watched", with: "") + " · " + left).fixedSize()
                            Text(left).minimumScaleFactor(0.9)
                        } else { Text(action).minimumScaleFactor(0.9) }
                    }.font(.app(size: 13)).foregroundStyle(Color(themed: "#d8d4e6")).lineLimit(1)
                        .frame(width: 186, alignment: .leading)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel([action, left].compactMap { $0 }.joined(separator: ", "))
                }
                Spacer(minLength: 0)
                controls
            }.padding(.top, 10)
        }
    }
    /// Nothing watched yet: "Season 2 · 12 episodes · about 4h 48m", then a 48 pt gradient
    /// watch log button and a separate queue toggle. Neither button starts playback.
    private var startRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(startLine).font(.app(size: 13)).foregroundStyle(Color(themed: "#b4b3c2")).lineLimit(1).frame(height: 18).padding(.top, 6)
            if let card, Studio.on(.heroTrack), StudioEpisodeTrack.fits(card.progress.total) {
                // Studio: "Not started · 0 of 12" over a capsule per episode, the first one outlined.
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Not started"); Spacer(minLength: 8)
                        Text("\(card.progress.watched) of \(card.progress.total)").monospacedDigit().contentTransition(.numericText())
                    }.font(.app(size: 12)).foregroundStyle(.white.opacity(0.62))
                    StudioEpisodeTrack(watched: card.progress.watched, total: card.progress.total, showsNext: card.next != nil)
                }.padding(.top, 12)
            }
            HStack(spacing: 10) {
                Button { Task { await markWatch() } } label: {
                    HStack(spacing: 8) {
                        actionIcon(.mark, symbol: markable ? "plus" : "checkmark", size: 15)
                        Text(startLabel).font(.app(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                    }.foregroundStyle(WatchStyle.ink).frame(maxWidth: .infinity).frame(height: 48)
                        .background(WatchStyle.fill, in: Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.springPress).disabled(!markable).starBurst(trigger: sparks).accessibilityLabel(startLabel + ", " + title.name)
                Button { guard !cardBusy, !store.needsMutationRefresh else { return }; Task { await store.patchCard(title.id, values: ["queued": title.queued != true]) } } label: {
                    Image(systemName: title.queued == true ? "bookmark.fill" : "bookmark").font(.app(size: 18, weight: .semibold)).foregroundStyle(Color(themed: "#f5f5f7"))
                        .frame(width: 48, height: 48)
                        .background(Color(red: 120 / 255, green: 122 / 255, blue: 132 / 255).opacity(0.32), in: Circle())
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(HomeStyle.outline(0.12), lineWidth: 1))
                }.buttonStyle(.plain)
                    .accessibilityLabel(title.queued == true ? "Remove from Queue" : "Add to Queue")
            }.padding(.top, 14)
        }
    }
    private var startLabel: String {
        guard let card, let next = card.next else { return "Mark watched" }
        let season = card.season.map { $0.number == 0 ? "Specials" : "S\($0.number)" }
        return "Mark " + [season, "E\(next.number)"].compactMap { $0 }.joined(separator: " · ") + " watched"
    }
    /// "Season 2 · 12 episodes · about 4h 48m".
    private var startLine: String {
        guard let card else { return title.categoryName }
        let season = card.season.map { $0.number == 0 ? "Specials" : "Season \($0.number)" }
        let count = card.progress.total.counted("episode", "episodes")
        let time = remaining.flatMap { $0 > 0 ? "about " + DiaryDate.duration($0) : nil }
        return [season, count, time].compactMap { $0 }.joined(separator: " · ")
    }
    /// "Next · S2 E3" for shows, "Movie · 1h 54m" for movies.
    private var homeLine: String {
        guard title.isSeries else { return (["Movie"] + [title.runtimeMinutes.map(DiaryDate.duration)].compactMap { $0 }).joined(separator: " · ") }
        guard let card else { return title.categoryName }
        let season = card.season.map { $0.number == 0 ? "Specials" : "S\($0.number)" }
        if let next = card.next {
            return "Next · " + [season, "E\(next.number)"].compactMap { $0 }.joined(separator: " ")
        }
        return season ?? title.categoryName
    }
    /// Glance's card: the poster, then the same four lines on every card: the title; what's next
    /// and how much is left; the episode; the count, the bar and the round button. Poster and card
    /// are one size whatever the title's length (owner's request, 2026-11-19).
    @ViewBuilder private var glanceContent: some View {
        if grid { gridContent } else if studioGroupedRow { studioRow } else {
            HStack(alignment: .top, spacing: 14) {
                Button { openTitle() } label: {
                    Artwork(path: title.poster, title: title.name, initialsOnly: false)
                        .frame(width: Self.posterWidth, height: Self.posterHeight).clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)))
                }.buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 0) {
                    titleButton(size: 16).padding(.trailing, 30)
                    nextLine(primary: HomeStyle.ink, secondary: HomeStyle.ink.opacity(0.78)).padding(.top, 3)
                    detailLine.padding(.top, 1)
                    Spacer(minLength: 4)
                    glanceRow(track: Color.primary.opacity(0.14))
                }.frame(maxWidth: .infinity, alignment: .topLeading).frame(height: Self.posterHeight)
                    .overlay(alignment: .topTrailing) { cardMenu.offset(x: 10, y: -10) }
            }.padding(12)
        }
    }
    /// Studio's compact Glance row (one shared card, drawn by the list).
    private var studioGroupedRow: Bool { Studio.on(.glanceRows) && !grid && !hero && !compact }
    /// Home's Continue watching card keeps its own poster sizes: not one of the Posters sliders'
    /// kinds (owner's call, 25 Nov 2026: it had been changed with them without asking).
    private static let posterWidth: CGFloat = 76, posterHeight: CGFloat = 114
    /// Studio: a 52 pt poster, the title, "S1 E2 · Episode 2 · 25m", then the bar with what's left
    /// beside it ("1/35" and the bar said the same thing twice); the menu on top and the tinted +
    /// below, on the right.
    private var studioRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { openTitle() } label: {
                Artwork(path: title.poster, title: title.name, initialsOnly: false)
                    .frame(width: 52, height: 78).clipShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 0) {
                titleButton(size: 15)
                studioDetailLine.padding(.top, 2)
                Spacer(minLength: 6)
                HStack(spacing: 8) {
                    GeometryReader { proxy in
                        Capsule().fill(Color.primary.opacity(0.12))
                            .overlay(alignment: .leading) {
                                Capsule().fill(markable ? Studio.accent : Color(uiColor: .systemGray))
                                    .frame(width: max(fraction > 0 ? 4 : 0, proxy.size.width * fraction))
                            }
                    }.frame(height: 4)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: fraction)
                    Text(studioLeftText).font(.app(size: 13, weight: .medium)).foregroundStyle(HomeStyle.ink.opacity(0.78)).monospacedDigit().lineLimit(1).fixedSize()
                        .contentTransition(.numericText()).animation(reduceMotion ? nil : .snappy(duration: 0.25), value: card?.progress.watched)
                }.accessibilityElement(children: .ignore).accessibilityLabel(progressSpoken)
                    .accessibilityIdentifier("watch-progress-" + title.id)
            }.frame(maxWidth: .infinity, alignment: .topLeading).frame(height: 78)
            VStack(spacing: 0) {
                cardMenu.frame(width: 32, height: 28)
                Spacer(minLength: 0)
                roundButton
            }.frame(height: 78)
        }.padding(.horizontal, 12).padding(.vertical, 10)
    }
    /// "S1 E2 · Episode 2 · 25m": what's next, then the episode.
    private var studioDetailLine: some View {
        let detail = detailText.trimmingCharacters(in: .whitespaces)
        return Text("\(Text(nextParts.lead).fontWeight(.semibold).foregroundStyle(HomeStyle.ink))\(Text(detail.isEmpty ? "" : " · " + detail).foregroundStyle(HomeStyle.secondary))")
            .font(.app(size: 13)).lineLimit(1)
    }
    /// "34 left (12h 39m)", or "12/12" when there's nothing left.
    private var studioLeftText: String { nextParts.rest ?? countText }
    /// Grid: the poster on top, then the title, what's next, and the count, bar and button.
    private var gridContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { openTitle() } label: {
                Artwork(path: title.poster, title: title.name, initialsOnly: false).frame(height: 154).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain)
            // One line each, ending in … when long, so every card in a row is the same height.
            titleButton(size: 16, lines: 1).padding(.trailing, 30).padding(.top, 8)
                .overlay(alignment: .topTrailing) { cardMenu.offset(x: 10, y: -4) }
            nextLine(primary: HomeStyle.ink, secondary: HomeStyle.ink.opacity(0.78)).padding(.top, 3)
            glanceRow(track: Color.primary.opacity(0.14)).padding(.top, 8)
        }.padding(10)
    }
    /// The backdrop fills the card and fades to black on the right; the lines sit over it, light.
    private var heroContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Sentence case, white, no spaced capitals (they were hard to read on busy art).
            Text(Studio.sentenceCase(heroLabel))
                .font(.app(size: 13, weight: .semibold)).tracking(0.4).foregroundStyle(Color.white.opacity(0.9))
                .shadow(color: .black.opacity(0.5), radius: 4).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            titleButton(size: 24, onArtwork: true).padding(.trailing, 8)
            nextLine(primary: .white, secondary: Color.white.opacity(0.8)).modifier(TextShadow(on: true)).padding(.top, 4)
            if let card, title.isSeries, Studio.on(.lastWatchedTrack), StudioEpisodeTrack.fits(card.progress.total) {
                // Studio: a capsule per episode in place of "1/8" and the bar (the line above says what's left).
                HStack(spacing: 12) {
                    StudioEpisodeTrack(watched: card.progress.watched, total: card.progress.total, showsNext: card.next != nil, tint: .white)
                    roundButton
                }.frame(height: 36).padding(.top, 10)
            } else {
                glanceRow(track: Color.white.opacity(0.25), onArtwork: true).padding(.top, 10)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).frame(height: 178)
            .overlay(alignment: .topTrailing) { cardMenu.background(.black.opacity(0.35), in: Circle()).padding(8) }
            // On the artwork: light text in light mode too (Native).
            .environment(\.colorScheme, .dark)
    }
    /// Undo and mark watched for shows; one Log watch button for movies. The circles are
    /// 36 pt, as in the owner's design, inside 44 pt tap targets.
    @ViewBuilder private var controls: some View {
        if compact && title.isSeries { homeStepper } else { cardControls }
    }
    /// Home's stepper, to the design: a 35 pt solid #3a3a40 −, "4 / 12" in 16 pt semibold, and a
    /// 36 pt accent checkmark, 10 pt apart. Tap areas reach 44 pt without moving the circles.
    private var homeStepper: some View {
        HStack(spacing: 10) {
            Button { Task { await removeWatch() } } label: {
                actionIcon(.remove, symbol: "minus", size: 15).fontWeight(.bold).foregroundStyle(Color(themed: "#f5f5f7"))
                    .frame(width: 35, height: 35).background(Color(themed: "#3a3a40"), in: Circle())
                    .contentShape(Rectangle().inset(by: -5))
            }.buttonStyle(.plain).disabled(card != nil && card?.previous == nil).accessibilityLabel("Remove latest watch for \(title.name)")
            Text(card.map { "\($0.progress.watched) / \($0.progress.total)" } ?? "–").font(.app(size: 16, weight: .semibold)).foregroundStyle(Color(themed: "#f5f5f7"))
                .monospacedDigit().lineLimit(1).fixedSize().contentTransition(.numericText()).animation(reduceMotion ? nil : .snappy(duration: 0.2), value: card?.progress.watched)
                .accessibilityIdentifier("watch-count-" + title.id)
            Button { Task { await markWatch() } } label: {
                actionIcon(.mark, symbol: markable ? "plus" : "checkmark", size: 17).fontWeight(.bold).foregroundStyle(WatchStyle.ink)
                    .frame(width: 36, height: 36).background(WatchStyle.fill, in: Circle())
                    .contentShape(Rectangle().inset(by: -4))
            }.buttonStyle(.plain).disabled(!markable).starBurst(trigger: sparks).accessibilityLabel(card?.next.map { "Mark episode \($0.number) watched for \(title.name)" } ?? "Mark next watch for \(title.name)")
        }.frame(height: 44)
    }
    private var cardControls: some View {
                // One container lets the card's glass controls render and morph together.
                GlassEffectContainer(spacing: 6) { HStack(spacing: 6) {
                if title.isSeries {
                    Button { Task { await removeWatch() } } label: { actionIcon(.remove, symbol: "minus", size: 16).frame(width: 36, height: 36).modifier(CardCircle(glass: hero || compact, tint: nil)).frame(width: 44, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).disabled(card != nil && card?.previous == nil).accessibilityLabel("Remove latest watch for \(title.name)")
                    // The last watched episode ("E5"); the subtitle carries "of 8".
                    Text(cardText?.counter ?? "–").font(.app(size: 15, weight: .semibold)).monospacedDigit().contentTransition(.numericText()).animation(reduceMotion ? nil : .snappy(duration: 0.2), value: card?.progress.watched).frame(minWidth: 24).accessibilityIdentifier("watch-count-" + title.id)
                    Button { Task { await markWatch() } } label: { actionIcon(.mark, symbol: markable ? "plus" : "checkmark", size: 17).foregroundStyle(WatchStyle.ink).frame(width: 36, height: 36).background(WatchStyle.fill, in: Circle()).frame(width: 44, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).disabled(!markable).starBurst(trigger: sparks).accessibilityLabel((card?.next.map { "Mark episode \($0.number) watched" } ?? "Mark watched") + ", " + title.name)
                } else {
                    Button { Task { await markWatch() } } label: {
                        HStack(spacing: 8) { actionIcon(.mark, symbol: markable ? "plus" : "checkmark", size: 17); Text(fraction > 0 ? "Watched" : "Log watch") }
                            .font(.app(size: 13, weight: .semibold)).frame(height: 34).padding(.horizontal, 14)
                            .foregroundStyle(WatchStyle.ink).background(WatchStyle.fill, in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.springPress).disabled(!markable).starBurst(trigger: sparks).accessibilityLabel((fraction > 0 ? "Watched " : "Log watch for ") + title.name)
                }
                } }.frame(height: 44)
    }
    private var cardMenu: some View {
        Menu {
            Button(title.favorite ? "Remove favourite" : "Favourite", systemImage: title.favorite ? "heart.slash" : "heart") { Task { await store.patchCard(title.id, values: ["favorite": !title.favorite]) } }
            Button(title.queued == true ? "Remove from Queue" : "Add to Queue", systemImage: title.queued == true ? "bookmark.fill" : "bookmark") { Task { await store.patchCard(title.id, values: ["queued": title.queued != true]) } }
            if title.isSeries, let season = card?.season?.number {
                // Name the season: this completes only the card's season, never the whole show.
                Button(season == 0 ? "Complete Specials" : "Complete Season \(season)", systemImage: "checkmark.circle") { Task { await store.completeCardSeason(title.id, season: season) } }
            }
            if card?.previous != nil {
                Button("Undo last watch", systemImage: "arrow.uturn.backward") { Task { await removeWatch() } }
            }
            Button("Dropped", systemImage: "stop.circle") { Task { await store.patchCard(title.id, values: ["status": "dropped"]) } }
            Button("Notes", systemImage: "note.text") { showNotes = true }
        } label: { DiaryIcon(name: "ellipsis", size: 19).frame(width: 44, height: 44) }
            .disabled(cardBusy || store.needsMutationRefresh).foregroundStyle(Color(themed: "#c5c0cf")).accessibilityLabel("More options for " + title.name).accessibilityIdentifier("progress-menu-" + title.id)
    }
    // MARK: Glance lines (owner's request, 2026-11-19): "S1 E2 · 11 left (12h 39m)", "Episode 2 · 58m",
    // then "1/12", the bar and the round button.

    private func titleButton(size: CGFloat, lines: Int = 2, onArtwork: Bool = false) -> some View {
        Button { openTitle() } label: {
            Text(title.name).font(.app(size: size, weight: onArtwork ? .bold : .semibold)).tracking(onArtwork ? -0.5 : -0.3)
                .foregroundStyle(onArtwork ? Color.white : HomeStyle.ink)
                .lineLimit(lines).truncationMode(.tail).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(TextShadow(on: onArtwork))
        }.buttonStyle(.plain).accessibilityIdentifier("progress-title-" + title.id)
    }
    /// What's next in bold, then what's left: "S1 E2 · 11 left (12h 39m)", "Season 1 done", "Movie · 1h 54m".
    private func nextLine(primary: Color, secondary: Color) -> some View {
        let parts = nextParts
        let lead = title.isSeries && card?.next != nil ? "Next · " + parts.lead : parts.lead
        return Text("\(Text(lead).fontWeight(.semibold).foregroundStyle(primary))\(Text(parts.rest.map { " · " + $0 } ?? "").foregroundStyle(secondary))")
            .font(.app(size: 13)).monospacedDigit().lineLimit(1)
    }
    private var nextParts: (lead: String, rest: String?) {
        guard title.isSeries else {
            let watched = (card?.progress.watched ?? 0) > 0
            return (watched ? "Watched" : "Movie", watched ? nil : title.runtimeMinutes.flatMap { $0 > 0 ? DiaryDate.duration($0) : nil })
        }
        guard let card else { return (title.categoryName, nil) }
        let season = card.season.map { $0.number == 0 ? "Specials" : "S\($0.number)" }
        if let next = card.next {
            let left = max(0, card.progress.total - card.progress.watched)
            let time = remaining.flatMap { $0 > 0 ? DiaryDate.duration($0) : nil }
            let rest = left > 0 ? "\(left) left" + (time.map { " (\($0))" } ?? "") : time.map { $0 + " left" }
            return ([season, "E\(next.number)"].compactMap { $0 }.joined(separator: " "), rest)
        }
        if card.progress.total > 0, card.progress.watched >= card.progress.total {
            return (card.season.map { $0.number == 0 ? "Specials done" : "Season \($0.number) done" } ?? "All watched", nil)
        }
        return (season ?? title.categoryName, nil)
    }
    /// The next episode: its name when spoilers aren't hidden, else "Episode 2 · 58m". A movie: its year and genre.
    private var detailLine: some View {
        Text(detailText).font(.app(size: 13)).foregroundStyle(HomeStyle.ink.opacity(0.78)).lineLimit(1)
    }
    private var detailText: String {
        guard title.isSeries else {
            let line = [title.year.map(String.init), title.genres.first].compactMap { $0 }.joined(separator: " · ")
            return line.isEmpty ? " " : line
        }
        guard let card else { return " " }
        guard let next = card.next else {
            return card.progress.total > 0 && card.progress.watched >= card.progress.total ? "All aired episodes watched" : " "
        }
        let episode = store.episodesForSeason(title.id, season: card.season?.number ?? 1).first { $0.id == next.id }
        let name = episode?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !hideSpoilers, !name.isEmpty, name != "Episode \(next.number)" { return name }
        let runtime = (episode?.runtimeMinutes ?? title.runtimeMinutes).flatMap { $0 > 0 ? DiaryDate.duration($0) : nil }
        return (["Episode \(next.number)"] + [runtime].compactMap { $0 }).joined(separator: " · ")
    }
    /// High-contrast watch count, progress bar and watch button.
    private func glanceRow(track: Color, onArtwork: Bool = false) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(countText).font(.app(size: 14, weight: .bold)).monospacedDigit().foregroundStyle(onArtwork ? Color.white : HomeStyle.ink)
                    .lineLimit(1).fixedSize().modifier(TextShadow(on: onArtwork))
                GeometryReader { proxy in
                    Capsule().fill(track)
                        .overlay(alignment: .leading) { Capsule().fill(.tint).frame(width: max(fraction > 0 ? 6 : 0, proxy.size.width * fraction)) }
                }.frame(height: 5)
            }.accessibilityElement(children: .ignore).accessibilityLabel(progressSpoken)
                .accessibilityIdentifier("watch-progress-" + title.id)
            roundButton
        }.frame(height: 36)
    }
    private var countText: String {
        guard let card else { return "–" }
        if !title.isSeries { return card.progress.watched > 0 ? "1/1" : "0/1" }
        let total = card.progress.total >= GlanceCardText.cappedTotal ? "\(GlanceCardText.cappedTotal)+" : String(card.progress.total)
        return "\(card.progress.watched)/\(total)"
    }
    private var progressSpoken: String {
        guard let card, title.isSeries else { return fraction > 0 ? "Watched" : "Not watched" }
        let season = card.season.map { $0.number == 0 ? "Specials" : "Season \($0.number)" }
        return [season, "\(card.progress.watched) of \(card.progress.total) watched"].compactMap { $0 }.joined(separator: ", ")
    }
    /// A check logs a watch. Playback and queue actions use separate symbols.
    private var roundButton: some View {
        let label: String = {
            guard title.isSeries else { return fraction > 0 ? "Watched" : "Log watch" }
            guard let next = card?.next else { return "Nothing left to mark" }
            return "Mark episode \(next.number) watched"
        }()
        // The rows' buttons are tinted, so the Last watched card's is the one filled button on screen.
        let tinted = !hero && !compact
        let accent = Studio.accent
        return Button { Task { await markWatch() } } label: {
            HStack(spacing: 4) {
                actionIcon(.mark, symbol: markable ? "plus" : "checkmark", size: 15).fontWeight(.bold)
                if title.isSeries, let next = card?.next {
                    Text("E\(next.number)").font(.app(size: 13, weight: .semibold))
                }
            }
                .foregroundStyle(tinted ? AnyShapeStyle(Studio.actionText) : AnyShapeStyle(WatchStyle.ink))
                .fixedSize().padding(.horizontal, title.isSeries && card?.next != nil ? 9 : 0)
                .frame(minWidth: hero && card?.next != nil ? 76 : 36, minHeight: 36)
                .background { if tinted { Capsule().fill(accent.opacity(0.18)) } else { Capsule().fill(WatchStyle.fill) } }
                .contentShape(Rectangle().inset(by: -4))
        }.buttonStyle(.springPress).disabled(!markable).opacity(markable ? 1 : 0.45).starBurst(trigger: sparks)
            .accessibilityLabel(label + ", " + title.name)
            .accessibilityIdentifier("progress-next-" + title.id)
    }

    private var cardText: GlanceCardText? {
        guard let card else { return nil }
        if !title.isSeries { return .movie(watched: card.progress.watched > 0, runtimeMinutes: title.runtimeMinutes) }
        return .series(season: card.season?.number, watched: card.progress.watched, total: card.progress.total,
                       next: card.next?.number, remainingMinutes: remaining)
    }
    private var cornerRadius: CGFloat { hero ? 20 : compact ? 12 : Studio.corner(14) }
    private var scrim: LinearGradient {
        hero
            ? LinearGradient(stops: [.init(color: .black.opacity(0), location: 0), .init(color: .black.opacity(0.2), location: 0.3),
                                     .init(color: .black.opacity(0.82), location: 0.55), .init(color: .black.opacity(0.94), location: 1)],
                             startPoint: .leading, endPoint: .trailing)
            : LinearGradient(colors: [.black.opacity(compact ? 0.05 : 0.35), .black.opacity(0.88)], startPoint: .top, endPoint: .bottom)
    }
    private var cardBusy: Bool { store.cardActions[title.id] != nil }
    @ViewBuilder private func actionIcon(_ action: DiaryStore.CardAction, symbol: String, size: CGFloat) -> some View {
        if store.cardActions[title.id] == action { ProgressView().controlSize(.small).tint(action == .remove ? theme.accent : theme.ink).frame(width: size, height: size).accessibilityLabel("Saving") }
        else if reduceMotion { Image(systemName: symbol).font(.app(size: size)) }
        else { Image(systemName: symbol).font(.app(size: size)).symbolEffect(.bounce, value: watchFeedback) }
    }
    private var canMark: Bool {
        guard !cardBusy, !store.needsMutationRefresh, card != nil else { return false }
        return markable
    }
    /// Whether there's anything to mark at all. Only this dims the button: a save or refresh in
    /// progress (or progress still loading) doesn't, so the hero's buttons don't flash on opening
    /// the app or pulling to refresh; a tap then simply waits.
    private var markable: Bool {
        guard let card else { return true }
        return title.isSeries ? card.next != nil : card.progress.watched == 0
    }
    private var fraction: Double { guard let card, card.progress.total > 0 else { return 0 }; return min(1, Double(card.progress.watched) / Double(card.progress.total)) }
    private var cardBackdrop: String? { ["again", "night", "severance"].contains(title.id) ? "scene:" + title.id : title.backdrop ?? title.poster }
    private var remaining: Int? {
        guard let card else { return nil }
        if !title.isSeries { return title.runtimeMinutes.map { card.progress.watched == 0 ? $0 : 0 } }
        // The time left needs the season's runtimes, which can arrive a moment after the card:
        // the last known time (for the same progress) stays meanwhile, so "about 4h 48m" doesn't
        // drop out and come back when Home opens.
        let season = card.season?.number ?? 1, key = title.id + "#" + String(season)
        let value = store.seasonProgress(title, season: season).remainingMinutes
        if let value, value > 0 { Self.lastRemaining[key] = (card.progress.watched, value); return value }
        if let kept = Self.lastRemaining[key], kept.watched == card.progress.watched { return kept.minutes }
        return value
    }
    @MainActor private static var lastRemaining: [String: (watched: Int, minutes: Int)] = [:]
    private func loadCard() async {
        guard !store.needsSignIn, !Task.isCancelled else { return }
        do {
            let result = try await store.card(title); guard !Task.isCancelled else { return }
            if !title.isSeries || result.progress.total > 0 { Self.lastReal[title.id] = result }
            loadedCard = result
        }
        catch is CancellationError { }
        catch { if !Task.isCancelled { store.error = FriendlyError.message(error) } }
    }
    private func openTitle() {
        guard Date.now >= suppressNavigationUntil else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        router.openFromPoster(title.id, source: progressSource)
    }
    private func markWatch() async {
        guard canMark else { return }
        let previous = card?.progress.watched
        await store.markNext(title, expectedEpisode: card?.next?.id); await loadCard()
        if let previous, let current = card?.progress.watched, current > previous { watchFeedback += 1; sparks += 1 }
    }
    private func removeWatch() async {
        guard !cardBusy, !store.needsMutationRefresh, card?.previous != nil else { return }
        let previous = card?.progress.watched
        await store.removeLatest(title, expected: card?.previous); await loadCard()
        if let previous, let current = card?.progress.watched, current < previous { watchFeedback += 1 }
    }
}

extension DiaryTheme {
    var switchTint: Color { self == .native ? Color(uiColor: .systemGreen) : accent }
}
