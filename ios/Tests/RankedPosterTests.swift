import SwiftUI
import XCTest
@testable import TwilDiary

/// Search's Top 10 numbers (owner, 25 Dec 2026).
@MainActor final class RankedPosterTests: XCTestCase {
    func testEachNumberIsAsHighAsItsFrameAndShowsBesideItsPoster() {
        let width: CGFloat = 128, height = PosterSizes.height(width) * 0.58
        for rank in 1...10 {
            let lead = RankedPoster.lead(rank, width: width), box = RankNumeral(text: String(rank)).path(in: CGRect(x: 1.5, y: 1.5, width: lead + width * 0.7 - 3, height: height - 3)).boundingRect
            XCTAssertEqual(box.minX, 1.5, accuracy: 0.5, "\(rank)"); XCTAssertEqual(box.maxY, height - 1.5, accuracy: 0.5, "\(rank)"); XCTAssertEqual(box.height, height - 3, accuracy: 0.5, "\(rank)")
            XCTAssertGreaterThan(box.width, lead * 0.9, "\(rank) reaches its poster"); XCTAssertLessThan(box.maxX, lead + width * 0.95, "\(rank) stays behind its poster")
        }
        XCTAssertGreaterThan(RankedPoster.lead(10, width: width), RankedPoster.lead(9, width: width)); XCTAssertTrue(RankNumeral(text: "").path(in: CGRect(x: 0, y: 0, width: 10, height: 10)).isEmpty)
    }
    /// The font draws a digit as strokes laid over each other; outlined, their crossings showed as a small star in the 2.
    func testANumbersOutlineHasNoCrossingsInside() {
        for (digit, holes) in [("1", 0), ("2", 0), ("3", 0), ("4", 1), ("5", 0), ("7", 0), ("8", 2), ("10", 1)] {
            var contours = 0
            RankNumeral(text: digit).path(in: CGRect(x: 0, y: 0, width: 200, height: 200)).cgPath.applyWithBlock { if $0.pointee.type == .moveToPoint { contours += 1 } }
            XCTAssertEqual(contours, digit.count + holes, digit)
        }
    }
}
