import SwiftUI
import TwilDiaryCore

/// One profile shell for TMDB cast, AniList characters and voice actors. Only
/// the small toolbar observes scroll progress; shelves never re-render per frame.
struct PersonProfilePage<Content: View>: View {
    let name: String
    var nativeName: String? = nil
    var role: String? = nil
    let image: String?
    let kind: Favourite.Kind
    let ref: Int
    var favouriteSubtitle: String? = nil
    let identifier: String
    /// The same person's other identity on this merged page: links to it don't push another page.
    var sameVoice: Int? = nil
    var samePerson: Int? = nil
    /// Where they're from, whole: a short form of it sits under the name.
    var place: ProfileFact? = nil
    /// The title you came from, in a blue line that goes back there.
    var source: PersonSource? = nil
    /// Born, age, favourites, blood type…: one card under the header. A lone one is a line under the name.
    var facts: [ProfileFact] = []
    /// Their own sites, as round buttons under the facts.
    var links: [ProfileWebsiteLink] = []
    /// The gallery behind the photo's Photos button.
    var photos: [PersonPhoto] = []
    /// Cover art of their best-known title behind the header (owner's request); nil keeps the plain accent glow.
    var backdrop: String? = nil
    @ViewBuilder let content: Content
    @State private var header = CompactHeaderState()
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        GeometryReader { geometry in
            let room = geometry.size.width - Gap.gutter * 2
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PersonHero(width: geometry.size.width, topInset: geometry.safeAreaInsets.top, name: shownName, identifier: identifier, role: roleLine, place: place,
                               onlyFact: facts.count == 1 ? facts.first : nil, header: header) { photo($0) } cover: { cover(width: geometry.size.width, topInset: geometry.safeAreaInsets.top, fit: $0) } below: {
                        if let source { sourceLine(source) }
                    }
                    if facts.count > 1 { PersonFactsCard(facts: facts, width: room).padding(.top, 16).frame(maxWidth: .infinity) }
                    if !links.isEmpty { ProfileWebsiteButtons(links: links).padding(.horizontal, Gap.gutter).padding(.top, 14) }
                    content.padding(.horizontal, Gap.gutter).padding(.top, 26)
                }.padding(.bottom, 28)
            }.coordinateSpace(name: "profile-scroll")
                .ignoresSafeArea(.container, edges: .top)
                // iOS 26's scroll-edge material is independent of the toolbar
                // background. It otherwise blurs a hard strip over the portrait.
                .scrollEdgeEffectHidden(true, for: .top)
                .background(ThemeStore.current.canvas).tint(Color(themed: "#e6e2ec"))
                .navigationTitle("").navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
                .toolbarBackground(.hidden, for: .navigationBar)
                .overlay(alignment: .top) { FeatheredHeaderBackdrop(state: header, height: geometry.safeAreaInsets.top).offset(y: -geometry.safeAreaInsets.top) }
                .toolbar {
                    ToolbarItem(placement: .principal) { PersonCompactName(name: shownName, state: header) {
                        if let image { Artwork(path: image, title: shownName, alignment: .top) } else { Text(String(shownName.prefix(1))).font(.app(size: 14, weight: .bold)).frame(width: 28, height: 28).background(HomeStyle.chip) }
                    } }
                    ToolbarItem(placement: .topBarTrailing) {
                        ProfileFavourite(name: name, image: image, kind: kind, ref: ref,
                                         subtitle: favouriteSubtitle, identifier: identifier + "-favourite")
                    }
                }
        }.toolbarBackground(.hidden, for: .navigationBar)
            // Native: an Apple Music artist page, dark in light mode too, its header and toolbar included.
            .nativeArtworkPage()
            .modifier(ProfileNativeLinks(kind: kind, ref: ref, sameVoice: sameVoice, samePerson: samePerson))
    }

    /// AniList knows some only by their name's original writing.
    private var shownName: String { ProfileText.line(name) ?? ProfileText.line(nativeName) ?? "Unknown" }

    private func photo(_ fit: PersonHeroFit) -> some View {
        Artwork(path: image, title: shownName, alignment: .top, prefersOriginal: true)
            .frame(width: fit.photoWidth, height: fit.photoHeight).clipShape(RoundedRectangle(cornerRadius: Studio.corner(22), style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Studio.corner(22))).fullScreenArtwork(image, title: shownName)
            .overlay(alignment: .bottomTrailing) {
                if photos.count >= 2 {
                    NavigationLink(value: PersonPhotosRoute(name: shownName, photos: photos)) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.on.square").font(.app(size: 12, weight: .semibold))
                            if !dynamicType.isAccessibilitySize { Text("Photos").font(.app(size: 13, weight: .semibold)).lineLimit(1).fixedSize() }
                        }.foregroundStyle(.white).padding(.horizontal, 11).frame(height: 32).background(.black.opacity(0.6), in: Capsule())
                            .overlay(Capsule().strokeBorder(HomeStyle.outline(0.15))).padding(8).contentShape(Rectangle())
                    }.buttonStyle(.springPress).accessibilityLabel("Photos").accessibilityIdentifier(identifier + "-photos")
                }
            }
    }
    private func sourceLine(_ source: PersonSource) -> some View {
        Button(action: source.action) {
            Text(source.text).font(.app(size: 15, weight: .semibold)).foregroundStyle(theme.accent).lineLimit(dynamicType.isAccessibilitySize ? nil : 4)
                .multilineTextAlignment(.leading).padding(.top, 7).padding(.bottom, 4).frame(minHeight: 44, alignment: .topLeading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.bottom, -4).accessibilityHint("Goes back to \(source.title)").accessibilityIdentifier(source.identifier)
    }
    /// "Voice actor · 種﨑敦美".
    private var roleLine: String? {
        let native = ProfileText.line(nativeName).flatMap { $0 == shownName ? nil : $0 }
        // (A short Japanese name goes to the next line whole: "美 / 山加恋" was cut in two with larger text.)
        let whole = native.map { name in name.count <= 8 && name.unicodeScalars.allSatisfy { $0.value > 0x2E80 } ? name.map(String.init).joined(separator: "\u{2060}") : name }
        let parts = [ProfileText.line(role), whole].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// What's behind the header: the title's cover, dark by the name; or their own photo (Design Lab); or a glow.
    @ViewBuilder private func cover(width: CGFloat, topInset: CGFloat, fit: PersonHeroFit) -> some View {
        let photoTop = topInset + fit.photoTop
                if ProfileHeaderDebug.showsPattern {
                    // UI tests: stripes under the toolbar prove the header stays sharp there.
                    #if DEBUG
                    ProfileHeaderTestPattern().frame(height: topInset + 320).allowsHitTesting(false).accessibilityHidden(true)
                    #endif
                } else if Studio.on(.personHero), image != nil {
                    // Studio: the person's own photo, blurred and darkened (a title's cover art could
                    // show another actor behind the name).
                    Artwork(path: image, title: shownName, alignment: .top)
                        .frame(width: width, height: photoTop + fit.photoHeight + 60).clipped()
                        .blur(radius: 32, opaque: true).saturation(1.2)
                        .overlay {
                            LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .black.opacity(0.55), location: 0.6),
                                                   .init(color: ThemeStore.current.canvas, location: 1)], startPoint: .top, endPoint: .bottom)
                        }
                        .allowsHitTesting(false).accessibilityHidden(true)
                } else if let backdrop {
                    TitleArtworkBackdrop(path: backdrop, name: shownName)
                        .overlay(alignment: .top) { PersonCoverShade(width: width, photoTop: photoTop, fit: fit) }
                        // Press and hold the cover for a peek and View full screen, as on posters.
                        .overlay(alignment: .top) {
                            Color.clear.frame(width: width, height: TitleCover.artworkHeight(width: width)).contentShape(Rectangle())
                                .fullScreenArtwork(backdrop, title: shownName, aspect: 16.0 / 9.0)
                                .accessibilityElement().accessibilityLabel("Cover art").accessibilityHint("Press and hold to see it whole")
                                .accessibilityAddTraits(.isImage)
                        }
                } else {
                    RadialGradient(colors: [theme.accent.opacity(0.28), .clear], center: .top, startRadius: 0, endRadius: width * 0.9)
                        .frame(height: topInset + 320).allowsHitTesting(false).accessibilityHidden(true)
                }
    }

}

/// Layout B (owner's choice, 25 Dec 2026): the cover on top, the photo on the left and a big name beside it (turned
/// round the next day, for the diary and JellySpace alike). The
/// words end level with the photo when they're few, and run on past it when they aren't: nothing is squeezed.
struct PersonHero<Photo: View, Cover: View, Below: View>: View {
    let width: CGFloat
    let topInset: CGFloat
    let name: String
    let identifier: String
    var role: String? = nil
    var place: ProfileFact? = nil
    /// The only fact there is: a line here, not a card for one.
    var onlyFact: ProfileFact? = nil
    let header: CompactHeaderState
    @ViewBuilder let photo: (PersonHeroFit) -> Photo
    @ViewBuilder let cover: (PersonHeroFit) -> Cover
    /// Under the words: the way back to a title, or to the full profile.
    @ViewBuilder let below: Below
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        let large = dynamicType.isAccessibilitySize
        let fit = PersonHeroFit(width: width, name: name, largeText: large)
        return Group {
            if large {
                VStack(alignment: .leading, spacing: 14) {
                    photo(fit)
                    words(fit, topInset: topInset)
                }
            } else {
                HStack(alignment: .top, spacing: PersonHeroFit.gap) {
                    photo(fit)
                    words(fit, topInset: topInset)
                        .frame(maxWidth: .infinity, minHeight: fit.photoHeight - fit.nameTop, alignment: .bottomLeading).padding(.top, fit.nameTop)
                }
            }
        }.padding(.horizontal, Gap.gutter).padding(.top, topInset + fit.photoTop)
            .background(alignment: .top) { cover(fit) }
    }
    /// The name, what they do, where they're from and the title you came from.
    private func words(_ fit: PersonHeroFit, topInset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // A line each, closer than the font sets them.
            VStack(alignment: .leading, spacing: fit.name.spacing) {
                ForEach(Array(fit.name.lines.enumerated()), id: \.offset) { _, line in Text(line).lineLimit(1).minimumScaleFactor(0.8) }
            }.font(.app(size: fit.name.size, weight: .bold)).tracking(-fit.name.size * 0.018).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.55), radius: 10, y: 2)
                .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityAddTraits([.isStaticText, .isHeader])
                .accessibilityIdentifier(identifier + "-name")
                .onGeometryChange(for: CGFloat.self) { proxy in
                    CompactHeaderTransition.progress(nameBottom: proxy.frame(in: .named("profile-scroll")).maxY - topInset)
                } action: { header.update($0) }
            if let role {
                Text(role).font(.app(size: 16)).foregroundStyle(.white.opacity(0.8)).padding(.top, 4)
                    .accessibilityLabel(role.replacingOccurrences(of: "\u{2060}", with: "")).accessibilityIdentifier(identifier + "-role")
            }
            if let place, let short = PersonPlace.short(place.value) {
                Text(short).font(.app(size: 14)).foregroundStyle(.white.opacity(0.6)).lineLimit(dynamicType.isAccessibilitySize ? nil : 3).padding(.top, 3)
                    .accessibilityLabel(place.spoken).accessibilityIdentifier(place.id)
            }
            if let only = onlyFact {
                HStack(spacing: 5) {
                    if only.label == "Favourites" { Image(systemName: "heart.fill").font(.app(size: 11)) }
                    Text(only.line)
                }.font(.app(size: 14)).foregroundStyle(.white.opacity(0.6)).padding(.top, 3)
                    .accessibilityElement(children: .ignore).accessibilityLabel(only.spoken).accessibilityAddTraits(.isStaticText).accessibilityIdentifier(only.id)
            }
            below
        }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
}

/// The dark over a person's cover: none by the buttons, all of it by the name (which never sits on bright artwork), and on
/// as far as the cover's own wash runs. (It ended on a line once, with the lighter wash below it: owner's screenshots.)
struct PersonCoverShade: View {
    let width: CGFloat
    let photoTop: CGFloat
    let fit: PersonHeroFit
    var body: some View {
        let ground = ThemeStore.current.native ? Color.black : Color(themed: "#0a0a0e")
        let dark = photoTop + fit.nameTop, span = max(dark, TitleCover.artworkHeight(width: width) + 229) + 8
        LinearGradient(stops: [
            .init(color: ground.opacity(0), location: 0),
            .init(color: ground.opacity(0.04), location: photoTop / span),
            .init(color: ground.opacity(0.52), location: (photoTop + fit.nameTop * 0.55) / span),
            .init(color: ground.opacity(0.94), location: dark / span),
            .init(color: ground, location: (dark + 14) / span),
            .init(color: ground, location: 1)
        ], startPoint: .top, endPoint: .bottom).frame(height: span).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The name with a small round photo, as title pages show their poster, once the big name scrolls away.
struct PersonCompactName<Picture: View>: View {
    let name: String
    let state: CompactHeaderState
    @ViewBuilder let picture: Picture
    var body: some View {
        HStack(spacing: 8) {
            picture.frame(width: 28, height: 28).clipShape(Circle())
            Text(name).font(.app(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.tail)
        }.frame(height: 28)
            .foregroundStyle(.white).opacity(Double(state.progress))
            .accessibilityElement(children: .ignore).accessibilityLabel(name)
            .accessibilityIdentifier("profile-compact-name").accessibilityHidden(state.progress < 0.5)
    }
}

private struct ProfileFavourite: View {
    let name: String
    let image: String?
    let kind: Favourite.Kind
    let ref: Int
    let subtitle: String?
    let identifier: String
    @Environment(DiaryStore.self) private var store
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @State private var feedback = 0
    private var saved: Bool { FavouritesStore.shared.contains(kind, ref) }
    var body: some View {
        Button {
            FavouritesStore.shared.toggle(kind, ref: ref, name: name, image: image, subtitle: subtitle, store: store)
            feedback += 1
        } label: {
            // The bar's own Liquid Glass (same as the back button beside it): no face of its own, which
            // showed as a black disc inside the glass.
            Image(systemName: saved ? "heart.fill" : "heart").contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, value: saved).font(.app(size: 17, weight: .semibold)).foregroundStyle(theme.accent)
        }.accessibilityLabel(saved ? "Remove from favourites" : "Add to favourites")
            .accessibilityValue(saved ? "Saved" : "Not saved").accessibilityIdentifier(identifier)
            .haptic(.selection, trigger: feedback)
    }
}

/// A few lines of text with "More" at the end of the last one; the whole of it opens in a sheet, so nothing below jumps.
struct ProfileBiography: View {
    let text: AttributedString
    @Binding var expanded: Bool
    var identifier = "profile-biography"
    var collapsedLines = 3
    var size: CGFloat = 16
    /// Grey, for the line of other names.
    var quiet = false
    var title = "About"
    /// What the sheet shows, when that's more than these lines say (every name, one under the other).
    var whole: AttributedString? = nil
    @State private var fullHeight: CGFloat = 0
    @State private var previewHeight: CGFloat = 0
    private var overflows: Bool { fullHeight > previewHeight + 1 }
    var body: some View {
        if !text.characters.isEmpty {
            prose.lineLimit(collapsedLines).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(identifier)
                .mask { if overflows { fade } else { Rectangle() } }
                .overlay(alignment: .bottomTrailing) {
                    if overflows {
                        Button { expanded = true } label: {
                            Text("More").font(.app(size: size, weight: .semibold)).foregroundStyle(ThemeStore.accent).lineLimit(1).fixedSize()
                                .padding(.vertical, 14).padding(.leading, 14).contentShape(Rectangle())
                        }.buttonStyle(.plain).padding(.vertical, -14)
                            .accessibilityLabel("Read the whole " + (identifier == "profile-aliases" ? "list of names" : "biography"))
                    }
                }
                .background(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        prose.lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        prose.lineLimit(collapsedLines).fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                    }.hidden().allowsHitTesting(false).accessibilityHidden(true)
                }
                .onChange(of: String(text.characters)) { _, _ in expanded = false }
                .sheet(isPresented: $expanded) {
                    NavigationStack {
                        ScrollView {
                            Text(whole ?? text).font(.body).lineSpacing(5).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20)
                        }.background(Color(themed: "#111116"))
                            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { expanded = false } } }
                    }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                }
        }
    }
    /// The last line fades out before "More".
    private var fade: some View {
        let scaled = size * TextScale.current
        return VStack(spacing: 0) {
            Rectangle()
            HStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 34)
                Color.clear.frame(width: PersonNameFit.width("More", size: scaled, weight: .semibold) + 6)
            }.frame(height: UIFont.systemFont(ofSize: scaled).lineHeight + 1)
        }
    }
    private var prose: some View {
        Text(text).font(.app(size: size)).lineSpacing(4)
            .foregroundStyle(quiet ? HomeStyle.secondary : ThemeStore.current.native ? Color(uiColor: .label).opacity(0.86) : Color(themed: "#cfccda"))
            .tint(Color(themed: "#d1cdd8")).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A website button's face: the original dark tile, or a Liquid Glass circle in Native.
private struct WebsiteButtonSurface: ViewModifier {
    func body(content: Content) -> some View {
        if ThemeStore.current.native {
            content.background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        } else {
            content.background(Color(themed: "#1b1b20"), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(HomeStyle.outline(0.12)))
        }
    }
}

/// Round buttons in the middle of the page; past one row they wrap.
struct ProfileWebsiteButtons: View {
    let links: [ProfileWebsiteLink]
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 20
    var body: some View {
        if !links.isEmpty {
            InlineFlowLayout(spacing: 12, rowSpacing: 10, centred: true) {
                ForEach(links) { link in
                    Link(destination: link.url) {
                        Group {
                            if let asset = link.asset { Image(asset).renderingMode(.template).resizable().scaledToFit() }
                            else { Image(systemName: link.symbol).resizable().scaledToFit() }
                        }.frame(width: min(iconSize, 32), height: min(iconSize, 32)).padding(7).foregroundStyle(.white)
                            .frame(minWidth: 44, minHeight: 44).modifier(WebsiteButtonSurface())
                    }.buttonStyle(.plain).accessibilityLabel(link.label)
                        .accessibilityHint(ProfileDeepLink.parse(link.url) == nil ? "Opens website" : "Opens inside TwilDiary").accessibilityIdentifier("profile-site-" + link.id)
                }
            }.frame(maxWidth: .infinity).accessibilityElement(children: .contain).accessibilityIdentifier("profile-links-section")
        }
    }
}


/// UI tests can swap the header artwork for stripes (`--ui-profile-header-pattern`); never in Release.
enum ProfileHeaderDebug {
    static var showsPattern: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-profile-header-pattern")
        #else
        false
        #endif
    }
}
