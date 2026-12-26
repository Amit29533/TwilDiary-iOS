import XCTest
@testable import TwilDiary

/// The photo viewer's opening and closing (owner's recording, 26 Dec 2026: let go, the photo vanished and then came down
/// from the top of the screen; and one photo was a black page for two seconds).
@MainActor final class PhotoPageTests: XCTestCase {
    private func page() -> PhotoPage {
        let page = PhotoPage(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        page.show(UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300)).image { UIColor.gray.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 300)) })
        page.layoutIfNeeded(); page.scroll.layoutIfNeeded()
        return page
    }
    func testALayoutWhileAPhotoIsPulledLeavesItUnderTheFinger() {
        let page = page()
        XCTAssertEqual(page.scroll.imageView.bounds.size, CGSize(width: 400, height: 600))
        page.scroll.transform = CGAffineTransform(translationX: 20, y: 260).scaledBy(x: 0.9, y: 0.9)
        let held = page.scroll.frame
        // What SwiftUI does as the viewer begins to close.
        page.frame = CGRect(x: 0, y: 0, width: 400, height: 800); page.setNeedsLayout(); page.layoutIfNeeded()
        XCTAssertEqual(page.scroll.frame.minY, held.minY, accuracy: 0.5); XCTAssertEqual(page.scroll.frame.midX, held.midX, accuracy: 0.5)
        XCTAssertGreaterThan(page.scroll.frame.midY, 400, "Never above where it was let go")
    }
    func testAPhotoIsPutOverItsTile() {
        let photo = CGRect(x: 0, y: 100, width: 400, height: 600), tile = CGRect(x: 210, y: 300, width: 180, height: 270)
        let move = PhotoMotion.move(from: photo, to: tile)
        XCTAssertEqual(move.scale, 0.45, accuracy: 0.001)
        // The page's middle (200, 400) is what it turns about.
        let middle = CGPoint(x: 200 + move.transform.tx, y: 400 + move.transform.ty)
        XCTAssertEqual(middle.x, tile.midX, accuracy: 0.01); XCTAssertEqual(middle.y, tile.midY, accuracy: 0.01)
        XCTAssertEqual(PhotoMotion.move(from: .zero, to: tile).transform, .identity, "No picture yet: nothing to move")
    }
    func testOnlyATileOnScreenTakesItsPhotoBack() {
        let places = PhotoPlaces(), screen = CGRect(x: 0, y: 0, width: 400, height: 800)
        places.frames = ["seen": CGRect(x: 10, y: 200, width: 180, height: 260), "above": CGRect(x: 10, y: -300, width: 180, height: 260),
                         "under the tabs": CGRect(x: 10, y: 690, width: 180, height: 260), "mostly": CGRect(x: 10, y: 560, width: 180, height: 260)]
        XCTAssertNotNil(places.place(of: "seen", on: screen)); XCTAssertNotNil(places.place(of: "mostly", on: screen))
        for id in ["above", "under the tabs", "never drawn"] { XCTAssertNil(places.place(of: id, on: screen), id) }
    }
    func testTheGridsCopyIsLookedForAtEverySize() {
        let sizes = PublicArtworkCache.sizes(of: "https://image.tmdb.org/t/p/w780/abc.jpg")
        XCTAssertTrue(sizes.contains("https://image.tmdb.org/t/p/w500/abc.jpg")); XCTAssertEqual(Set(sizes).count, sizes.count)
        XCTAssertEqual(PublicArtworkCache.sizes(of: "https://s4.anilist.co/file/anilistcdn/a.png"), ["https://s4.anilist.co/file/anilistcdn/a.png"])
        XCTAssertNil(PublicArtworkCache.shared.inMemory("https://image.tmdb.org/t/p/w780/never-drawn-\(UUID().uuidString).jpg"))
    }
}
