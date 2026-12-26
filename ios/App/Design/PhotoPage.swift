import SwiftUI
import UIKit

/// Where each photo sits in the grid it's opened from, so the viewer grows it out of its tile and puts it back.
@MainActor @Observable final class PhotoPlaces {
    /// By photo id, on the screen.
    @ObservationIgnored var frames: [String: CGRect] = [:]
    /// The photo that's out of the grid, in the viewer: its tile is empty meanwhile.
    var out: String?
    /// A photo's tile, when most of it is on screen between the bars (nil: the photo fades, or goes on down, instead).
    func place(of id: String, on screen: CGRect) -> CGRect? {
        guard let frame = frames[id], frame.width > 20, frame.height > 20 else { return nil }
        let clear = screen.inset(by: UIEdgeInsets(top: 96, left: 0, bottom: 84, right: 0)), seen = frame.intersection(clear)
        return !seen.isNull && seen.width * seen.height > frame.width * frame.height * 0.5 ? frame : nil
    }
}

/// The photos on screen in the viewer, by their number, for its opening and closing.
@MainActor final class PhotoPages {
    private let pages = NSMapTable<NSNumber, PhotoPage>.strongToWeakObjects()
    subscript(_ index: Int) -> PhotoPage? {
        get { pages.object(forKey: index as NSNumber) }
        set { pages.setObject(newValue, forKey: index as NSNumber) }
    }
}

/// One photo's page in the viewer. SwiftUI lays this view out; the photo in it (`scroll`) is what a finger, the opening and
/// the closing move. (The page itself was moved: SwiftUI's next layout put it a screen higher, and the photo vanished and
/// then came down from the top as the viewer closed. Owner's recording, 26 Dec 2026.)
final class PhotoPage: UIView {
    let scroll = PhotoScrollView()
    private let wait = UIActivityIndicatorView(style: .medium), missing = UIImageView(image: UIImage(systemName: "photo"))
    /// The tile it grows out of, until it has.
    private var tile: (frame: CGRect, corner: CGFloat)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        wait.color = .white; missing.tintColor = UIColor.white.withAlphaComponent(0.4); missing.isHidden = true
        missing.preferredSymbolConfiguration = .init(pointSize: 34, weight: .regular)
        for view in [scroll, wait, missing] { addSubview(view) }
        // A picture that's here at once never shows it.
        wait.alpha = 0; wait.startAnimating()
        UIView.animate(withDuration: 0.2, delay: 0.25) { [wait] in wait.alpha = 1 }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // By its middle and size: a frame would move it while it's being moved.
        scroll.bounds.size = bounds.size
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        for view in [scroll, wait, missing] { view.center = middle }
        missing.sizeToFit()
        if let tile, window != nil, bounds.width > 0, scroll.imageView.image != nil { self.tile = nil; arrive(from: tile.frame, corner: tile.corner) }
    }

    func show(_ image: UIImage) { wait.stopAnimating(); missing.isHidden = true; scroll.show(image); setNeedsLayout() }
    /// Neither the photo nor a smaller copy came.
    func fail() { guard scroll.imageView.image == nil else { return }; wait.stopAnimating(); missing.isHidden = false }

    /// Grows out of this tile as soon as it's laid out.
    func grow(from frame: CGRect, corner: CGFloat) { tile = (frame, corner); setNeedsLayout() }
    private func arrive(from frame: CGRect, corner: CGFloat) {
        scroll.layoutIfNeeded()
        let start = PhotoMotion.move(from: fitted, to: convert(frame, from: nil)), picture = scroll.imageView
        scroll.transform = start.transform
        picture.clipsToBounds = true; picture.layer.cornerRadius = corner / start.scale
        UIView.animate(springDuration: 0.38, bounce: 0.08, options: [.allowUserInteraction]) {
            self.scroll.transform = .identity; picture.layer.cornerRadius = 0
        }
    }
    /// Back into this tile, from wherever a finger left it.
    func leave(to frame: CGRect, corner: CGFloat, done: @escaping () -> Void) {
        let end = PhotoMotion.move(from: fitted, to: convert(frame, from: nil)), picture = scroll.imageView
        picture.clipsToBounds = true
        UIView.animate(springDuration: 0.32, bounce: 0, options: [.beginFromCurrentState]) {
            self.scroll.transform = end.transform; picture.layer.cornerRadius = corner / end.scale
        } completion: { _ in done() }
    }
    /// Let go with its tile off screen: on down, from under the finger, and away.
    func fall(done: @escaping () -> Void) {
        let now = scroll.transform
        UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.scroll.transform = CGAffineTransform(a: now.a, b: 0, c: 0, d: now.d, tx: now.tx, ty: self.bounds.height); self.scroll.alpha = 0.4
        } completion: { _ in done() }
    }
    func fade(done: @escaping () -> Void) {
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut]) { self.scroll.alpha = 0; self.wait.alpha = 0; self.missing.alpha = 0 } completion: { _ in done() }
    }
    /// The photo as it sits in the middle of the page.
    private var fitted: CGRect {
        let size = scroll.imageView.bounds.size
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }
}

extension PhotoMotion {
    /// What puts a photo sitting at `photo` over a tile: its middle on the tile's, and as large as fills it.
    static func move(from photo: CGRect, to tile: CGRect) -> (transform: CGAffineTransform, scale: CGFloat) {
        guard photo.width > 0, photo.height > 0 else { return (.identity, 1) }
        let scale = max(0.02, max(tile.width / photo.width, tile.height / photo.height))
        return (CGAffineTransform(translationX: tile.midX - photo.midX, y: tile.midY - photo.midY).scaledBy(x: scale, y: scale), scale)
    }
}

extension PublicArtworkCache {
    /// A picture of this path that's in memory already, in whatever size a page drew it (the largest there is): shown at
    /// once in the viewer while the full one comes.
    nonisolated func inMemory(_ path: String?) -> PublicArtworkBitmap? {
        guard let path else { return nil }
        for size in [1536.0, 1024, 512, 256] {
            for width in [size, 1024, 512, 256] where width <= size {
                for path in Self.sizes(of: path) {
                    if let request = PublicArtworkRequest(path: path, pixels: size, width: width), let bitmap = cached(request) { return bitmap }
                }
            }
        }
        return nil
    }
    /// The same TMDB picture at the sizes the app asks for. (Other hosts' have one address.)
    nonisolated static func sizes(of path: String) -> [String] {
        guard let url = URL(string: path), url.host == "image.tmdb.org" else { return [path] }
        let parts = url.path.split(separator: "/")
        guard parts.count == 4 else { return [path] }
        return ["w780", "w500", "h632", "w342", "w300", "w185"].map { "https://image.tmdb.org/t/p/\($0)/" + parts[3] }
    }
}
