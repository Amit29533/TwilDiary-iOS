import SwiftUI
import UIKit

/// CineMind's icon, chosen in Settings → Design Lab → CineMind (owner's request, 24 December 2026:
/// all of them kept, switchable). `original` is the owner's reference orb.
enum CineMindIcon: String, CaseIterable, Identifiable {
    case original, spark, lens, play
    var id: Self { self }
    var title: String {
        switch self { case .original: "Original"; case .spark: "Spark orb"; case .lens: "Lens"; case .play: "Play spark" }
    }
}

/// CineMind's mark, wherever it shows: the icon chosen in Design Lab, moving. `lively`: while CineMind
/// thinks, it moves faster. Still under Reduce Motion.
struct CineMindOrb: View {
    let size: CGFloat
    var lively = false
    /// One icon in particular (Design Lab's choices); the chosen one otherwise.
    var icon: CineMindIcon? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    /// Off screen in a scroll view (a row scrolled away), the orb stops: its 20 redraws a second
    /// went on there and cost frames while the page scrolled.
    @State private var onScreen = true

    var body: some View {
        let icon = icon ?? StudioLab.shared.cineIcon
        TimelineView(.animation(minimumInterval: lively && icon != .original ? 1 / 30 : 1 / 20, paused: reduceMotion || !onScreen)) { context in
            if icon == .original { OriginalOrb(size: size, date: context.date, lively: lively, still: reduceMotion) }
            else {
                // Read within the hour: a clock since 2001 leaves too few decimals for a smooth turn.
                let time = reduceMotion ? 20 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3_600)
                let liquid = icon == .lens ? nil : (lively ? CineLiquid.quick : CineLiquid.calm).frame(time)
                let light = scheme == .light, busy = lively
                // (@Sendable: while the page animates, iOS may draw on a thread of its own.)
                Canvas { @Sendable draw, box in
                    let pen = CineMindPen(side: box.width, time: time, busy: busy, light: light, liquid: liquid)
                    switch icon {
                    case .spark: pen.spark(&draw)
                    case .lens: pen.lens(&draw)
                    case .play, .original: pen.play(&draw)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .onScrollVisibilityChange(threshold: 0.01) { onScreen = $0 }
        .accessibilityHidden(true)
    }
}

// MARK: Original

/// The liquid inside the owner's reference orb (2026-11-19), cyan, violet and magenta churning, played
/// from the frames of that animation (`cinemind-orb.jpg`: 140 frames of 96 px, 20 a second, its end
/// blended into its start so it loops without a jump), in a circle with a thin rim.
private struct OriginalOrb: View {
    let size: CGFloat
    let date: Date
    let lively: Bool
    let still: Bool
    var body: some View {
        let frames = OrbFrames.shared.frames
        Group {
            if frames.isEmpty {
                Circle().fill(LinearGradient(colors: [Color(red: 0.55, green: 0.80, blue: 1), Color(red: 0.62, green: 0.30, blue: 0.95)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
            } else {
                let time = date.timeIntervalSinceReferenceDate * (lively ? 1.6 : 1)
                let index = still ? 0 : Int(time * 20) % frames.count
                Image(decorative: frames[index], scale: 1).resizable().interpolation(.high)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color(red: 1, green: 0.88, blue: 0.95).opacity(0.55), lineWidth: max(0.5, size * 0.025)))
    }
}

/// The orb's frames, cut from the sheet once and shared by every orb on screen.
@MainActor private final class OrbFrames {
    static let shared = OrbFrames()
    let frames: [CGImage]
    init() {
        guard let path = Bundle.main.path(forResource: "cinemind-orb", ofType: "jpg"),
              let sheet = UIImage(contentsOfFile: path)?.cgImage else { frames = []; return }
        let side = 96, columns = sheet.width / side, rows = sheet.height / side, count = 140
        var cut: [CGImage] = []
        for index in 0..<min(count, columns * rows) {
            let rect = CGRect(x: (index % columns) * side, y: (index / columns) * side, width: side, height: side)
            if let frame = sheet.cropping(to: rect) { cut.append(frame) }
        }
        frames = cut
    }
}

// MARK: Spark orb, Lens and Play spark

/// Draws the new icons in a square of `side` points: shapes, so they're sharp at every size.
private struct CineMindPen {
    let side: CGFloat
    let time: Double
    let busy: Bool
    let light: Bool
    let liquid: CGImage?
    private var r: CGFloat { side / 2 }
    private var box: CGRect { CGRect(x: 0, y: 0, width: side, height: side) }

    /// The liquid orb with a white spark in it.
    func spark(_ draw: inout GraphicsContext) {
        var disc = draw
        disc.clip(to: Path(ellipseIn: box))
        pour(&disc, in: box)
        let beat = busy ? 1 + 0.09 * sin(time * 5) : 1 + 0.025 * sin(time * 1.6)
        let turn = busy ? time * 1.5 : sin(time * 0.5) * 0.10
        var raised = draw
        raised.addFilter(.shadow(color: Color(red: 0.08, green: 0, blue: 0.27).opacity(0.45), radius: side * 0.045))
        raised.fill(Self.star(CGPoint(x: r * 0.95, y: r * 1.03), radius: r * 0.64 * beat, turn: turn), with: .color(.white))
        var small = draw
        small.opacity = busy ? 0.6 + 0.4 * sin(time * 6 + 1) : 0.85 + 0.15 * sin(time * 1.9)
        small.fill(Self.star(CGPoint(x: r * 1.50, y: r * 0.56), radius: r * 0.24, waist: 0.2), with: .color(.white))
        let rim = max(0.5, side * 0.018)
        draw.stroke(Path(ellipseIn: box.insetBy(dx: rim / 2, dy: rim / 2)), with: .color(.white.opacity(0.28)), lineWidth: rim)
    }

    /// A camera iris with a spark in the opening; it opens and closes while CineMind thinks.
    func lens(_ draw: inout GraphicsContext) {
        let ink = Color(red: 0.047, green: 0.047, blue: 0.078)
        let open = r * (busy ? 0.30 + 0.17 * sin(time * 3.6) : 0.34 + 0.03 * sin(time * 1.2))
        var disc = draw
        disc.clip(to: Path(ellipseIn: box))
        disc.fill(Path(box), with: .color(ink))
        disc.translateBy(x: r, y: r)
        disc.rotate(by: .radians(time * (busy ? 1.1 : 0.16)))
        let corners = (0..<6).map { CGPoint(x: cos(Double($0) * .pi / 3) * open, y: sin(Double($0) * .pi / 3) * open) }
        for index in 0..<6 {
            let before = corners[(index + 5) % 6], at = corners[index], after = corners[(index + 1) % 6]
            let one = CGVector(dx: (at.x - before.x) / open, dy: (at.y - before.y) / open)
            let two = CGVector(dx: (after.x - at.x) / open, dy: (after.y - at.y) / open)
            let far = r * 2.4
            let middle = CGPoint(x: at.x + (one.dx + two.dx) * far * 0.6, y: at.y + (one.dy + two.dy) * far * 0.6)
            var blade = Path()
            blade.move(to: at)
            blade.addLine(to: CGPoint(x: at.x + one.dx * far, y: at.y + one.dy * far))
            blade.addLine(to: CGPoint(x: middle.x * 3, y: middle.y * 3))
            blade.addLine(to: CGPoint(x: at.x + two.dx * far, y: at.y + two.dy * far))
            blade.closeSubpath()
            let shades = Gradient(stops: [.init(color: .white, location: 0), .init(color: Self.blades[index], location: 0.16),
                                          .init(color: Self.blades[(index + 1) % 6], location: 1)])
            disc.fill(blade, with: .linearGradient(shades, startPoint: at, endPoint: CGPoint(x: middle.x * 0.6, y: middle.y * 0.6)))
            disc.stroke(blade, with: .color(ink), lineWidth: max(0.6, side * 0.026))
        }
        let small = side < 30
        var centre = draw
        centre.opacity = busy ? 0.75 + 0.25 * sin(time * 6) : 0.95
        centre.fill(Self.star(CGPoint(x: r, y: r), radius: open * (small ? 0.92 : 0.74), waist: small ? 0.24 : 0.16), with: .color(.white))
    }

    /// A play button filled with the liquid, a spark on its corner. No circle.
    func play(_ draw: inout GraphicsContext) {
        let w = r * 0.98, middle = CGPoint(x: r * 0.90, y: r * 1.06)
        let button = Self.rounded([CGPoint(x: middle.x - w * 0.58, y: middle.y - w * 0.80), CGPoint(x: middle.x + w * 0.84, y: middle.y),
                                   CGPoint(x: middle.x - w * 0.58, y: middle.y + w * 0.80)], by: r * 0.36)
        let beat = busy ? 1 + 0.14 * sin(time * 5) : 1 + 0.04 * sin(time * 1.6), corner = CGPoint(x: r * 1.50, y: r * 0.50)
        draw.drawLayer { layer in
            var inside = layer
            inside.clip(to: button)
            pour(&inside, in: CGRect(x: -r * 0.1, y: -r * 0.02, width: side * 1.06, height: side * 1.06))
            // A gap round the spark, so the two read apart.
            layer.blendMode = .destinationOut
            layer.fill(Self.star(corner, radius: r * 0.70 * beat, waist: 0.22), with: .color(.black))
        }
        draw.fill(Self.star(corner, radius: r * 0.50 * beat, turn: busy ? time * 1.2 : 0), with: .color(light ? Color(red: 0.36, green: 0.24, blue: 0.96) : .white))
    }

    private func pour(_ draw: inout GraphicsContext, in rect: CGRect) {
        if let liquid { draw.draw(Image(decorative: liquid, scale: 1).interpolation(.high), in: rect) }
        else { draw.fill(Path(rect), with: .linearGradient(Gradient(colors: [Self.blades[3], Self.blades[2]]), startPoint: rect.origin, endPoint: CGPoint(x: rect.maxX, y: rect.maxY))) }
    }

    private static let blades = [Color(webHex: "#ffb04a"), Color(webHex: "#ff5aa5"), Color(webHex: "#b45cff"), Color(webHex: "#5b6bff"), Color(webHex: "#3aa8ff"), Color(webHex: "#3fe0e6")]

    /// A four-pointed star; `waist`: how far its sides stay from the middle.
    static func star(_ centre: CGPoint, radius: CGFloat, turn: Double = 0, waist: CGFloat = 0.17) -> Path {
        let q = radius * waist
        var path = Path()
        path.move(to: CGPoint(x: 0, y: -radius))
        path.addQuadCurve(to: CGPoint(x: radius, y: 0), control: CGPoint(x: q, y: -q))
        path.addQuadCurve(to: CGPoint(x: 0, y: radius), control: CGPoint(x: q, y: q))
        path.addQuadCurve(to: CGPoint(x: -radius, y: 0), control: CGPoint(x: -q, y: q))
        path.addQuadCurve(to: CGPoint(x: 0, y: -radius), control: CGPoint(x: -q, y: -q))
        path.closeSubpath()
        return path.applying(CGAffineTransform(translationX: centre.x, y: centre.y).rotated(by: turn))
    }
    /// A shape through these corners, each rounded off `by` points before and after it.
    private static func rounded(_ corners: [CGPoint], by length: CGFloat) -> Path {
        func toward(_ from: CGPoint, _ to: CGPoint) -> CGPoint {
            let far = max(0.001, hypot(to.x - from.x, to.y - from.y))
            return CGPoint(x: from.x + (to.x - from.x) * length / far, y: from.y + (to.y - from.y) * length / far)
        }
        var path = Path()
        for (index, corner) in corners.enumerated() {
            let before = corners[(index + corners.count - 1) % corners.count], after = corners[(index + 1) % corners.count]
            if index == 0 { path.move(to: toward(corner, before)) } else { path.addLine(to: toward(corner, before)) }
            path.addQuadCurve(to: toward(corner, after), control: corner)
        }
        path.closeSubpath()
        return path
    }
}

// MARK: The liquid

/// The new icons' liquid: indigo, blue, violet, pink and amber folding into each other under a glass
/// highlight, worked out as it moves (a small picture, off the main thread, 20 a second at most), and
/// shared by every icon on screen.
@MainActor final class CineLiquid {
    static let calm = CineLiquid(speed: 1), quick = CineLiquid(speed: 2.6)
    nonisolated static let side = 44
    private let speed: Double
    private var step = -1
    private var picture: CGImage?
    private var mixing = false
    init(speed: Double) { self.speed = speed }

    func frame(_ time: Double) -> CGImage? {
        let now = Int(time * 20)
        guard now != step, !mixing else { return picture }
        step = now
        let moment = Float(time * speed)
        // The first at once, so an icon never appears empty.
        guard picture != nil else { picture = Self.image(Self.mix(moment)); return picture }
        mixing = true
        Task {
            let pixels = await Task.detached(priority: .userInitiated) { Self.mix(moment) }.value
            picture = Self.image(pixels) ?? picture
            mixing = false
        }
        return picture
    }

    nonisolated private static func image(_ pixels: [UInt8]) -> CGImage? {
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The same mixing as the drawing the owner approved.
    nonisolated static func mix(_ t: Float) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        let angle = t * 0.22, c = cos(angle), s = sin(angle)
        for row in 0..<side {
            for column in 0..<side {
                let x = (Float(column) + 0.5) / Float(side) * 2 - 1, y = 1 - (Float(row) + 0.5) / Float(side) * 2
                let d = (x * x + y * y).squareRoot()
                let bend = 0.72 + 0.28 * d * d, bx = x * bend, by = y * bend
                let qx = c * bx + s * by, qy = c * by - s * bx
                let wx = cloud(qx * 1.25 + t * 0.17, qy * 1.25 + t * 0.17) * 2 - 1
                let wy = cloud(qx * 1.25 + 9 - t * 0.14, qy * 1.25 + 9 - t * 0.14) * 2 - 1
                let v = cloud(qx * 1.05 + wx * 1.35 + t * 0.06, qy * 1.05 + wy * 1.35 + t * 0.06)
                let u = cloud(qx * 0.9 - wx * 1.1 + 4, qy * 0.9 - wy * 1.1 + 4)
                var red: Float = 0.10, green: Float = 0.12, blue: Float = 0.62
                func fold(_ r: Float, _ g: Float, _ b: Float, _ share: Float) {
                    red += (r - red) * share; green += (g - green) * share; blue += (b - blue) * share
                }
                fold(0.20, 0.42, 1, ramp(0.25, 0.5, v))
                fold(0.56, 0.27, 1, ramp(0.42, 0.62, u))
                fold(1, 0.27, 0.60, ramp(0.55, 0.74, v))
                fold(1, 0.62, 0.28, ramp(0.70, 0.86, v + 0.10 * u))
                fold(0.25, 0.86, 0.96, ramp(0.60, 0.78, 1 - u) * 0.75)
                // Darker toward the bottom edge, a bright rim, and light from above.
                let shade = 1 - 0.42 * ramp(0.35, 1, d) * ramp(0.5, -0.8, y), rim = pow(min(d, 1), 7) * 0.45
                let hx = (x + 0.12) * 0.9, hy = (y - 0.62) * 1.9
                let shine = ramp(0.62, 0, (hx * hx + hy * hy).squareRoot()) * 0.30
                let place = (row * side + column) * 4
                pixels[place] = byte(red * shade + 0.55 * rim + shine)
                pixels[place + 1] = byte(green * shade + 0.60 * rim + shine)
                pixels[place + 2] = byte(blue * shade + 0.90 * rim + shine)
            }
        }
        return pixels
    }
    nonisolated private static func byte(_ value: Float) -> UInt8 { UInt8(min(255, max(0, value * 255))) }
    nonisolated private static func ramp(_ from: Float, _ to: Float, _ value: Float) -> Float {
        let part = min(1, max(0, (value - from) / (to - from)))
        return part * part * (3 - 2 * part)
    }
    /// Smooth noise at three sizes, 0…1.
    nonisolated private static func cloud(_ x: Float, _ y: Float) -> Float {
        noise(x, y) * 0.6 + noise(x * 2.03 + 7, y * 2.03 + 7) * 0.28 + noise(x * 4.1 + 3, y * 4.1 + 3) * 0.12
    }
    nonisolated private static func noise(_ x: Float, _ y: Float) -> Float {
        let fx = x.rounded(.down), fy = y.rounded(.down), ix = Int(fx), iy = Int(fy)
        var px = x - fx, py = y - fy
        px = px * px * (3 - 2 * px); py = py * py * (3 - 2 * py)
        let top = dot(ix, iy) + (dot(ix + 1, iy) - dot(ix, iy)) * px
        let bottom = dot(ix, iy + 1) + (dot(ix + 1, iy + 1) - dot(ix, iy + 1)) * px
        return top + (bottom - top) * py
    }
    /// The value at a grid point, 0…1, always the same for the same point.
    nonisolated private static func dot(_ x: Int, _ y: Int) -> Float {
        var mix = UInt32(truncatingIfNeeded: x) &* 0x9E37_79B1 ^ UInt32(truncatingIfNeeded: y) &* 0x85EB_CA77
        mix = (mix ^ (mix >> 15)) &* 0x2C1B_3C6D
        mix = (mix ^ (mix >> 12)) &* 0x297A_2D39
        return Float((mix ^ (mix >> 15)) & 0xFFFF) / 65_535
    }
}
