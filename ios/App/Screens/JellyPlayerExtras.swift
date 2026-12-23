import AetherEngine
import AVFoundation
import CoreImage
import SwiftUI
import TwilDiaryCore
import UniformTypeIdentifiers

// MARK: What plays next and before

/// Episodes in a row: a shuffled show's own order, or a season's.
enum JellyQueue {
    static func after(_ id: String, in queue: [JellyfinClient.Item]) -> JellyfinClient.Item? {
        guard let place = queue.firstIndex(where: { $0.Id == id }), place + 1 < queue.count else { return nil }
        return queue[place + 1]
    }
    static func before(_ id: String, in queue: [JellyfinClient.Item]) -> JellyfinClient.Item? {
        guard let place = queue.firstIndex(where: { $0.Id == id }), place > 0 else { return nil }
        return queue[place - 1]
    }
    /// The episode before this one in its season (a file holding E3 and E4 counts from its first).
    static func before(_ item: JellyfinClient.Item, season: [JellyfinClient.Item]) -> JellyfinClient.Item? {
        guard item.kind == "Episode", let number = item.IndexNumber, let seasonID = item.SeasonId else { return nil }
        return season.filter { $0.SeasonId == seasonID && $0.SeriesId == item.SeriesId && ($0.IndexNumber ?? .max) < number }
            .max { ($0.IndexNumber ?? 0) < ($1.IndexNumber ?? 0) }
    }
    /// "E4", or "S2 E4" when it's another season's.
    static func place(_ item: JellyfinClient.Item, from current: JellyfinClient.Item) -> String? {
        guard let number = item.IndexNumber else { return nil }
        guard let season = item.ParentIndexNumber, season != current.ParentIndexNumber else { return "E\(number)" }
        return "S\(season) E\(number)"
    }
}

// MARK: When it ends

/// "Ends 10:22 PM", at the speed it plays; it moves on by itself while the video is paused.
struct JellyEndsLine: View {
    /// Seconds left at the speed it plays.
    let left: Double
    var body: some View {
        TimelineView(.everyMinute) { _ in
            Text("Ends " + Date.now.addingTimeInterval(left).diaryTime())
                .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
                .lineLimit(1).fixedSize()
        }
        .accessibilityIdentifier("jellyspace-ends")
    }
    static func left(duration: Double, time: Double, speed: Float) -> Double? {
        guard duration.isFinite, time.isFinite, duration > 0 else { return nil }
        return max(0, duration - time) / Double(max(0.1, speed))
    }
}

// MARK: Rating as it ends

/// "How was Heat?" in the corner as a film (or a season) ends: ten stars, saved to your diary as your
/// finger lifts. The video isn't covered, and Not now closes it.
struct JellyEndCard: View {
    struct Subject: Equatable {
        let route: CatalogRoute
        let name: String
        let saved: Int
    }
    let subject: Subject
    /// Touched: Up Next waits.
    let touched: () -> Void
    let close: () -> Void
    @Environment(DiaryStore.self) private var store
    @State private var value = 0
    @State private var saving: Task<Void, Never>?
    @State private var saved = false
    @State private var problem: String?
    @State private var perfect = 0

    /// A film, or a season's last episode (the show is what's rated); nil where there's nothing to ask.
    @MainActor static func subject(_ item: JellyfinClient.Item, next: JellyfinClient.Item?, series: [String: String]?, store: DiaryStore) -> Subject? {
        let route: CatalogRoute, name: String
        switch item.kind {
        case "Movie":
            guard let id = JellyDiaryLink.tmdb(item.ProviderIds) else { return nil }
            route = CatalogRoute(kind: .movie, id: id); name = item.Name ?? ""
        case "Episode":
            guard next == nil || next?.SeasonId != item.SeasonId, let id = JellyDiaryLink.tmdb(series) else { return nil }
            route = CatalogRoute(kind: .tv, id: id); name = item.SeriesName ?? ""
        default: return nil
        }
        guard !name.isEmpty else { return nil }
        let score = JellyTitleDiary.title(route, name: name, store: store)?.score
        return Subject(route: route, name: name, saved: score.map { Int($0.rounded()) } ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(saved ? "Rated \(value)/10" : "How was \(subject.name)?")
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1).contentTransition(.numericText())
                    .starBurst(trigger: perfect)
                Spacer(minLength: 0)
                Button(action: close) {
                    Text(saved ? "Done" : "Not now").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("jellyspace-end-rate-close")
            }
            JellyStars(value: $value) { rate($0) }.onChange(of: value) { _, _ in touched() }
            if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(2) }
        }
        .foregroundStyle(.white).padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 10)
        .frame(maxWidth: 330)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .environment(\.colorScheme, .dark)
        .onAppear { value = subject.saved }
        .accessibilityElement(children: .contain).accessibilityIdentifier("jellyspace-end-rate")
    }
    private func rate(_ rating: Int) {
        if rating == 10 { perfect += 1 }
        let before = saving
        saving = Task {
            await before?.value
            problem = await JellyTitleDiary.rate(subject.route, name: subject.name, rating, store: store)
            if problem == nil { withAnimation(.snappy(duration: 0.25)) { saved = true } }
        }
    }
}

// MARK: The second subtitles

/// A second language's line at the top of the picture, in your subtitles' look, a little smaller.
struct JellySecondSubtitle: View {
    let cues: [SubtitleCue]
    let clock: JellySubtitleClock
    let delay: Double
    let look: JellySubtitleLook
    let insets: EdgeInsets
    /// Under the title and buttons while they show.
    let lowered: CGFloat

    static func line(_ cues: [SubtitleCue], at time: Double) -> String {
        var lines: [String] = []
        for cue in cues where cue.startTime <= time && time < cue.endTime {
            guard let text = cue.text.map(JellyPlainLines.plain), !text.isEmpty, !lines.contains(text) else { continue }
            lines.append(text)
        }
        return lines.prefix(3).joined(separator: "\n")
    }
    var body: some View {
        let text = Self.line(cues, at: clock.time - delay)
        GeometryReader { proxy in
            if !text.isEmpty {
                JellyPlainSubtitle(text: text, look: look, points: max(11, JellySubtitleLook.points(screenHeight: proxy.size.height, size: look.size) * 0.85))
                    .padding(.leading, max(40, insets.leading + 16)).padding(.trailing, max(40, insets.trailing + 16))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, max(proxy.size.height * 0.05, insets.top + 10) + lowered)
            }
        }
        .accessibilityIdentifier("jellyspace-second-subtitle")
    }
}

// MARK: A subtitle file of your own

/// A subtitle file picked in Files: copied where the players can read it, as UTF-8.
enum JellyOwnSubtitle {
    static let extensions = ["srt", "ass", "ssa", "vtt", "sup"]
    static var types: [UTType] { extensions.compactMap { UTType(filenameExtension: $0) } + [.plainText] }
    enum Problem: LocalizedError {
        case kind, unreadable
        var errorDescription: String? {
            switch self {
            case .kind: "That isn’t a subtitle file (srt, ass, ssa, vtt or sup)."
            case .unreadable: "That file couldn’t be read."
            }
        }
    }
    static var folder: URL { URL.temporaryDirectory.appending(path: "JellySubtitles", directoryHint: .isDirectory) }

    /// Old Windows and Asian encodings are common in subtitle files; the players expect UTF-8.
    static func utf8(_ data: Data) -> Data? {
        if String(data: data, encoding: .utf8) != nil { return data }
        var text: NSString?
        let found = NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false], convertedString: &text, usedLossyConversion: nil)
        guard found != 0, let text else { return nil }
        return Data((text as String).utf8)
    }
    /// "Heat.1995.en.srt" → "en": a language named before the extension.
    static func language(_ name: String) -> String? {
        let parts = name.split(separator: ".").dropLast()
        for part in parts.suffix(2).reversed() {
            let code = part.lowercased()
            if (2...3).contains(code.count), code.allSatisfy(\.isLetter), Locale.current.localizedString(forLanguageCode: code) != nil,
               code != "sdh", code != "forced" { return code }
        }
        return nil
    }
    @concurrent static func copy(_ picked: URL) async throws -> ExternalSubtitleTrack {
        let kind = picked.pathExtension.lowercased()
        guard extensions.contains(kind) || kind == "txt" else { throw Problem.kind }
        let opened = picked.startAccessingSecurityScopedResource()
        defer { if opened { picked.stopAccessingSecurityScopedResource() } }
        // (A subtitle is never this big: a film renamed isn't read into memory.)
        let size = (try? picked.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size < 60_000_000, var data = try? Data(contentsOf: picked), !data.isEmpty else { throw Problem.unreadable }
        if kind != "sup" {
            guard let text = utf8(data) else { throw Problem.unreadable }
            data = text
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: UUID().uuidString + "." + (kind == "txt" ? "srt" : kind))
        try data.write(to: target, options: .atomic)
        let name = picked.deletingPathExtension().lastPathComponent
        return ExternalSubtitleTrack(url: target, name: name, language: language(picked.lastPathComponent), isForced: false, isDefault: false,
                                     formatHint: kind == "txt" ? "srt" : kind)
    }
    static func clear() { try? FileManager.default.removeItem(at: folder) }
}

// MARK: Ambient glow

/// The picture's own colours, soft and dim, in the black bars around it. Read from the player four
/// times a second at the size of a stamp.
@MainActor final class JellyGlow {
    let view = JellyGlowView()
    private var output: AVPlayerItemVideoOutput?
    private weak var item: AVPlayerItem?
    private var loop: Task<Void, Never>?

    func run(on item: AVPlayerItem?, video: CGSize) {
        guard let item, video.width > 0, video.height > 0 else { stop(); return }
        view.video = video
        guard self.item !== item || output == nil else { return }
        stop()
        view.video = video
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 48, kCVPixelBufferHeightKey as String: 28,
        ])
        item.add(output)
        self.output = output; self.item = item
        loop = Task { [weak self] in
            let context = CIContext(options: [.cacheIntermediates: false])
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, view.hasBars else { continue }
                let now = output.itemTime(forHostTime: CACurrentMediaTime())
                guard output.hasNewPixelBuffer(forItemTime: now), let buffer = output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil) else { continue }
                view.show(Self.soft(CIImage(cvPixelBuffer: buffer), context: context))
            }
        }
    }
    /// Blurred out to its edges, a little richer and much darker, so it never draws the eye.
    static func soft(_ image: CIImage, context: CIContext) -> CGImage? {
        let done = image.clampedToExtent().applyingGaussianBlur(sigma: 4)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.25, kCIInputBrightnessKey: -0.02])
            .cropped(to: image.extent)
        return context.createCGImage(done, from: image.extent)
    }
    func stop() {
        loop?.cancel(); loop = nil
        if let output { item?.remove(output) }
        output = nil; item = nil
        view.show(nil)
    }
}

/// The glow, everywhere but over the picture itself.
final class JellyGlowView: UIView {
    var video = CGSize.zero { didSet { if video != oldValue { setNeedsLayout() } } }
    private let colours = CALayer(), hole = CAShapeLayer()
    private(set) var hasBars = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        colours.contentsGravity = .resize
        colours.magnificationFilter = .linear
        colours.opacity = 0.5
        hole.fillRule = .evenOdd
        layer.addSublayer(colours)
        layer.mask = hole
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        let picture = JellyEnhanceView.rect(video: video, in: bounds.size, filling: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The picture stretched over the whole screen: each bar takes the colours beside it.
        colours.frame = bounds
        hole.frame = bounds
        let path = UIBezierPath(rect: bounds)
        path.append(UIBezierPath(rect: picture))
        hole.path = path.cgPath
        CATransaction.commit()
        hasBars = picture.width < bounds.width - 4 || picture.height < bounds.height - 4
    }
    func show(_ image: CGImage?) {
        CATransaction.begin()
        // Eased between readings, so it drifts rather than blinks.
        CATransaction.setAnimationDuration(UIAccessibility.isReduceMotionEnabled ? 0 : 0.45)
        let fade = CABasicAnimation(keyPath: "contents")
        fade.fromValue = colours.presentation()?.contents ?? colours.contents
        fade.toValue = image
        fade.duration = 0.45
        colours.contents = image
        if image != nil, colours.contents != nil { colours.add(fade, forKey: "contents") } else { colours.removeAnimation(forKey: "contents") }
        CATransaction.commit()
    }
}

struct JellyGlowSurface: UIViewRepresentable {
    let glow: JellyGlow
    func makeUIView(context: Context) -> JellyGlowView { glow.view }
    func updateUIView(_ view: JellyGlowView, context: Context) {}
}
