import SwiftUI
import Photos
import TwilDiaryCore

/// A person's Photos page: all their pictures, filtered by kind.
struct PersonPhotosRoute: Hashable {
    let name: String
    let photos: [PersonPhoto]
}

struct PhotoIndex: Identifiable { let value: Int; var id: Int { value } }

/// Every photo, in two staggered columns, with All / Posters / Stills / Off set.
struct PersonPhotosPage: View {
    let route: PersonPhotosRoute
    private enum Filter: String, CaseIterable { case all = "All", posters = "Posters", stills = "Stills", portraits = "Off set" }
    @State private var filter = Filter.all
    @State private var viewing: Int?
    @State private var places = PhotoPlaces()
    private var shown: [PersonPhoto] {
        switch filter {
        case .all: route.photos
        case .posters: route.photos.filter { $0.kind == "poster" }
        case .stills: route.photos.filter { $0.kind == "still" }
        case .portraits: route.photos.filter { $0.kind == "portrait" }
        }
    }
    var body: some View {
        let shown = shown
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 14) {
                let kinds = Filter.allCases.filter { $0 != .all && !photos(for: $0).isEmpty }
                // (Of one kind only: nothing to choose.)
                if kinds.count > 1 {
                    UnderlinedTabs(tabs: ([.all] + kinds).map { NativeSegment(value: $0, title: $0.rawValue, id: "person-photos-" + $0.rawValue, count: photos(for: $0).count) }, selection: $filter)
                }
                HStack(alignment: .top, spacing: 12) {
                    column(shown, even: true)
                    column(shown, even: false)
                }
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 40)
        }.diaryScreenBackground().navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
            .toolbar { ShowPageTitle(title: "Photos", subtitle: route.name) }
            .steadyCover(item: Binding(get: { viewing.map(PhotoIndex.init) }, set: { viewing = $0?.value }), still: true) { start in
                PersonPhotoViewer(name: route.name, photos: shown, start: start.value, places: places)
            }
    }
    private func photos(for filter: Filter) -> [PersonPhoto] {
        switch filter {
        case .all: route.photos
        case .posters: route.photos.filter { $0.kind == "poster" }
        case .stills: route.photos.filter { $0.kind == "still" }
        case .portraits: route.photos.filter { $0.kind == "portrait" }
        }
    }
    static var corner: CGFloat { Studio.corner(14) }
    /// (Without the cover's own slide: the photo comes from its tile.)
    private func open(_ index: Int) {
        var instant = Transaction(); instant.disablesAnimations = true
        withTransaction(instant) { viewing = index }
    }
    private func column(_ photos: [PersonPhoto], even: Bool) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(Array(photos.enumerated()).filter { ($0.offset % 2 == 0) == even }, id: \.element.id) { index, photo in
                Button { open(index) } label: {
                    Color.clear.aspectRatio(max(0.55, min(1.8, photo.aspectRatio)), contentMode: .fit)
                        .overlay { Artwork(path: photo.link(size: "w500"), title: route.name, initialsOnly: false, alignment: .top) }
                        .clipShape(RoundedRectangle(cornerRadius: Self.corner))
                        // Its place, for the viewer to grow it from and put it back in; empty while it's out.
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places.frames[photo.id] = $0 }
                        .opacity(places.out == photo.id ? 0 : 1)
                }.buttonStyle(.springPress).accessibilityLabel(photo.title.map { "Photo from " + $0 } ?? "Photo of " + route.name)
            }
        }.frame(maxWidth: .infinity)
    }
}

/// Full screen, one photo at a time: the picture fills the screen. A tap hides or shows the
/// controls (✕, "3 / 12" and ••• with Save, Share and Download); swiping to the next photo leaves
/// them as they are. Pinch or double-tap to zoom; drag to look around while zoomed. From a grid, a
/// photo grows out of its tile, and goes back into it as you close (`PhotoPage`).
struct PersonPhotoViewer: View {
    let name: String
    let photos: [PersonPhoto]
    @State private var index: Int
    @State private var saved = PersonPhotoLikes.load()
    @State private var message: String?
    @State private var downloading = false
    @State private var controls = true
    @State private var zoomed = false
    /// How far a photo is pulled down to close it (0…1): the page fades and the controls step aside.
    @State private var pulled: CGFloat = 0
    /// Closing: the black and the buttons fade while the photo leaves, then the cover goes (see close()).
    @State private var closing = false
    /// They fade in the same way (the cover itself doesn't slide).
    @State private var arrived = false
    @State private var pages = PhotoPages()
    /// The grid it was opened from.
    private let places: PhotoPlaces?
    private let start: Int
    /// The tile the first photo grows out of (nil: it fades in).
    @State private var tile: CGRect?
    @Environment(\.closeCover) private var closeCover
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(name: String, photos: [PersonPhoto], start: Int, places: PhotoPlaces? = nil) {
        self.name = name; self.photos = photos; self.places = places; self.start = start; _index = State(initialValue: start)
        let photo = photos.indices.contains(start) ? photos[start] : nil
        // (Only with its picture at hand: an empty page has nothing to grow.)
        _tile = State(initialValue: UIAccessibility.isReduceMotionEnabled ? nil : photo.flatMap { photo in
            ZoomablePhoto.atHand(photo.link(size: "w780") ?? photo.path) == nil ? nil : places?.place(of: photo.id, on: Self.screen)
        })
    }
    private static var screen: CGRect {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds }.first ?? .zero
    }
    private var current: PersonPhoto? { photos.indices.contains(index) ? photos[index] : nil }
    /// TMDB's full-size picture of the current photo.
    private var original: URL? { current?.originalURL }
    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(arrived && !closing ? PhotoMotion.opacity(pulled) : 0).ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { offset, photo in
                    ZoomablePhoto(path: photo.link(size: "w780") ?? photo.path, name: name, active: offset == index, zoomed: $zoomed,
                                  onTap: { withAnimation(PhotoMotion.controls) { controls.toggle() } },
                                  onPull: { pulled = $0 }, onClose: { close(pulledDown: true) },
                                  tile: offset == start ? tile : nil, made: { pages[offset] = $0 })
                        // Each page fills the whole screen (not just the safe area), so a zoomed
                        // photo reaches the edges instead of being clipped to an inner box.
                        .frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea()
                        .tag(offset)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never)).scrollDisabled(zoomed || closing).ignoresSafeArea()
                .opacity(tile != nil || arrived ? 1 : 0)
            if controls && pulled == 0 { topBar.opacity(arrived && !closing ? 1 : 0).transition(.opacity) }
            if controls, let message {
                VStack {
                    Spacer()
                    Text(message).font(.app(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 36).background(Color(themed: "#1c1a1e").opacity(0.9), in: Capsule()).padding(.bottom, 30)
                }.transition(.opacity).allowsHitTesting(false)
            }
        }
        .onAppear {
            if tile != nil { places?.out = current?.id }
            withAnimation(.easeOut(duration: 0.24)) { arrived = true }
        }
        .onDisappear { places?.out = nil }
        .preferredColorScheme(.dark).statusBarHidden().persistentSystemOverlays(controls ? .automatic : .hidden)
            // The grid's empty tile is always the photo you're on.
            .onChange(of: index) { _, _ in message = nil; zoomed = false; places?.out = current?.id }
    }
    /// The photo goes back into its tile, or (its tile off screen) on down from under the finger, or fades; the black and
    /// the buttons fade meanwhile. Then the cover goes at once, without a slide of its own.
    private func close(pulledDown: Bool = false) {
        guard !closing else { return }
        withAnimation(.easeOut(duration: 0.24)) { closing = true }
        guard let page = pages[index] else { gone(); return }
        if !reduceMotion, !zoomed, let photo = current, let place = places?.place(of: photo.id, on: Self.screen) {
            page.leave(to: place, corner: PersonPhotosPage.corner) { gone() }
        } else if pulledDown, !reduceMotion { page.fall { gone() } } else { page.fade { gone() } }
    }
    private func gone() {
        // Its tile first, under it; then the cover, a frame or two later (the other way round the tile blinked empty).
        places?.out = nil
        Task {
            try? await Task.sleep(for: .milliseconds(40))
            // (`dismiss` slides the cover down whatever it's told: a second photo fell off the bottom of the screen.)
            closeCover()
        }
    }
    private var topBar: some View {
        HStack {
            Button { close() } label: { circle("xmark") }.buttonStyle(.plain).accessibilityLabel("Close").accessibilityIdentifier("photo-close")
            Spacer(minLength: 8)
            // One picture (a poster, a cover, character art): no "1 / 1".
            if photos.count > 1 {
                Text("\(index + 1) / \(photos.count)").font(.app(size: 17, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 18).frame(height: 40).background(Color(themed: "#2b2727").opacity(0.88), in: Capsule())
                    .accessibilityLabel("Photo \(index + 1) of \(photos.count)")
            }
            Spacer(minLength: 8)
            menu
        }.padding(.horizontal, 16).padding(.top, 8)
            .background(alignment: .top) {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 140).ignoresSafeArea().allowsHitTesting(false)
            }
    }
    /// Save, Share, Download and the rest, all under •••.
    private var menu: some View {
        let liked = current.map { saved.contains($0.path) } ?? false
        return Menu {
            if let title = current?.title { Text("From " + title) }
            Button(liked ? "Saved" : "Save", systemImage: liked ? "heart.fill" : "heart") {
                guard let current else { return }
                if liked { saved.remove(current.path); message = "Removed from saved." } else { saved.insert(current.path); message = "Saved." }
                PersonPhotoLikes.store(saved)
            }.accessibilityIdentifier("photo-save")
            if let original {
                ShareLink(item: original) { Label("Share", systemImage: "square.and.arrow.up") }
                Button(downloading ? "Downloading…" : "Download", systemImage: "arrow.down.to.line") { Task { await download() } }
                    .disabled(downloading).accessibilityIdentifier("photo-download")
                Link(destination: original) { Label("Open full size", systemImage: "arrow.up.right.square") }
                Button("Copy link", systemImage: "link") { UIPasteboard.general.url = original; message = "Link copied." }
            }
        } label: { circle("ellipsis") }.accessibilityLabel("More photo options").accessibilityIdentifier("photo-menu")
    }
    private func circle(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.app(size: 17, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 44, height: 44).background(Color(themed: "#1c1a1e").opacity(0.85), in: Circle())
            .overlay(Circle().strokeBorder(HomeStyle.outline(0.14), lineWidth: 0.67)).contentShape(Circle())
    }
    /// Photos runs the change on its own queue: written in this (main-actor) view, the block was
    /// main-actor isolated and Swift 6 stopped the app when Photos ran it there (the crash on
    /// Download). Here it isn't tied to any actor.
    nonisolated private static func addToPhotos(_ data: Data) async throws {
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }
    /// Saves the full-size picture to Photos (asking once for permission to add).
    private func download() async {
        guard let original else { return }
        downloading = true; defer { downloading = false }
        do {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { message = "Allow TwilDiary to add photos in Settings to download."; return }
            let (data, _) = try await URLSession.shared.data(from: original)
            try await Self.addToPhotos(data)
            message = "Saved to Photos."
        } catch { message = FriendlyError.message(error) }
    }
}

/// One photo in the system's zooming scroll view (as Photos does it, so it stays smooth): pinch up
/// to 5×, double-tap to 2.5× on that spot and again to fit, pan while zoomed. A single tap is passed
/// up (show or hide the controls). Not zoomed, dragging down moves the photo with the finger and
/// closes the viewer when let go far enough or flicked. Leaving the page zooms back out.
private struct ZoomablePhoto: UIViewRepresentable {
    let path: String?
    let name: String
    let active: Bool
    @Binding var zoomed: Bool
    let onTap: () -> Void
    /// How far the photo is pulled down (0…1), while closing by a drag.
    let onPull: (CGFloat) -> Void
    let onClose: () -> Void
    /// The tile it grows out of.
    let tile: CGRect?
    let made: (PhotoPage) -> Void

    /// This photo in memory: the full one, or a page's smaller copy.
    static func atHand(_ path: String?) -> UIImage? {
        #if DEBUG
        // Use the same offline artwork as the gallery grid in interaction tests, and the previews' own.
        if let image = Artwork.fixtureImage(path) ?? path.flatMap({ $0.hasPrefix("asset:") || $0.hasPrefix("/demo/") ? DemoArtwork.image($0) : nil }) { return image }
        #endif
        return (full(path).flatMap { PublicArtworkCache.shared.cached($0) } ?? PublicArtworkCache.shared.inMemory(path)).map { UIImage(cgImage: $0.image) }
    }
    static func full(_ path: String?) -> PublicArtworkRequest? { PublicArtworkRequest(path: path, pixels: 1536, prefersOriginal: true) }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PhotoPage {
        let page = PhotoPage(), view = page.scroll
        view.delegate = context.coordinator
        view.minimumZoomScale = 1; view.maximumZoomScale = 5
        view.showsVerticalScrollIndicator = false; view.showsHorizontalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        view.decelerationRate = .fast
        view.isAccessibilityElement = true; view.accessibilityLabel = "Photo of " + name; view.accessibilityTraits = .image
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        single.require(toFail: double)
        let pull = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pull(_:)))
        pull.delegate = context.coordinator
        [double, single, pull].forEach(view.addGestureRecognizer)
        context.coordinator.load(path, into: page)
        if let tile { page.grow(from: tile, corner: PersonPhotosPage.corner) }
        made(page)
        return page
    }
    func updateUIView(_ page: PhotoPage, context: Context) {
        context.coordinator.parent = self
        if !active, page.scroll.zoomScale != 1 { page.scroll.setZoomScale(1, animated: false) }
    }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: ZoomablePhoto
        init(_ parent: ZoomablePhoto) { self.parent = parent }

        /// The copy a page already drew, at once; then the full one. (It waited for the full one alone, on a black screen:
        /// two seconds on a slow connection, with the same picture in the grid under it.)
        func load(_ path: String?, into page: PhotoPage) {
            if let image = ZoomablePhoto.atHand(path) { page.show(image) }
            guard let request = ZoomablePhoto.full(path) else { if page.scroll.imageView.image == nil { page.fail() }; return }
            guard PublicArtworkCache.shared.cached(request) == nil else { return }
            if page.scroll.imageView.image == nil, let small = PublicArtworkRequest(path: path, pixels: 1024, width: 512) {
                Task { [weak page] in
                    if let bitmap = await PublicArtworkCache.shared.image(small), let page, page.scroll.imageView.image == nil { page.show(UIImage(cgImage: bitmap.image)) }
                }
            }
            Task { [weak page] in
                if let bitmap = await PublicArtworkCache.shared.image(request) { page?.show(UIImage(cgImage: bitmap.image)) } else { page?.fail() }
            }
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? PhotoScrollView)?.imageView }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { (scrollView as? PhotoScrollView)?.center() }
        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            parent.zoomed = scale > 1.01
        }
        @objc func singleTap() { parent.onTap() }
        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? PhotoScrollView else { return }
            if view.zoomScale > 1.01 { view.setZoomScale(1, animated: true); parent.zoomed = false; return }
            let point = gesture.location(in: view.imageView)
            let size = CGSize(width: view.bounds.width / 2.5, height: view.bounds.height / 2.5)
            view.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            parent.zoomed = true
        }
        /// Drag down to close: only when not zoomed, and only a mostly downward drag (sideways swipes page).
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer, let view = pan.view as? UIScrollView else { return true }
            return PhotoMotion.canBegin(zoom: view.zoomScale, minimum: view.minimumZoomScale,
                                        velocity: pan.velocity(in: view))
        }
        @objc func pull(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? PhotoScrollView else { return }
            PhotoMotion.pull(gesture, in: view, target: view, flies: false, progress: parent.onPull, close: parent.onClose)
        }
    }
}

/// The scroll view behind one photo: the picture sized to fit, kept in the middle as it zooms.
final class PhotoScrollView: UIScrollView {
    let imageView = UIImageView()
    private var fittedTo: CGSize = .zero
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    func show(_ image: UIImage) {
        imageView.image = image
        fittedTo = .zero
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = imageView.image, image.size.width > 0, bounds.width > 0 else { return }
        if zoomScale == 1, fittedTo != bounds.size {
            let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            imageView.frame = CGRect(origin: .zero, size: size)
            contentSize = size
            fittedTo = bounds.size
        }
        center()
    }
    /// Keeps the picture centred while it's smaller than the screen.
    func center() {
        let horizontal = max(0, (bounds.width - contentSize.width) / 2), vertical = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }
}

/// The photos you hearted in the viewer (by TMDB path), kept on this iPhone.
enum PersonPhotoLikes {
    private static let key = "person.savedPhotos"
    static func load() -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
    static func store(_ paths: Set<String>) { UserDefaults.standard.set(Array(paths).sorted(), forKey: key) }
}
