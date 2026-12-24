import SwiftUI
import UIKit
import TwilDiaryCore

extension View {
    /// CineMind as a sheet, from a title's ••• menu (a saved title or a preview), pulled up to full screen.
    func cineMind(isPresented: Binding<Bool>, title: MediaTitle?) -> some View {
        sheet(isPresented: isPresented) {
            if let title {
                CineMindView(title: title).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)

            }
        }
    }
}

/// An answer's Markdown, laid out as paragraphs and bullet lists (Gemini's "* " and "- " lines,
/// and "1." lists), with bold and italics inside each line. It's written in as you'd read it.
struct AnswerText: View {
    let text: String
    let accent: Color
    var body: some View {
        let blocks = Self.blocks(text), starts = Self.starts(blocks)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case .paragraph(let line): words(line, starts[index])
                case .heading(let line): words(line, starts[index], heading: true).padding(.top, 4)
                case .bullet(let marker, let line):
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Group {
                            if let marker { Text(marker).font(.app(size: 15, weight: .semibold)).foregroundStyle(accent).monospacedDigit().frame(minWidth: 14, alignment: .trailing) }
                            else { Circle().fill(accent.opacity(0.9)).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }.frame(width: 14) }
                        }.cineReveal(after: starts[index].from)
                        words(line, starts[index])
                    }
                }
            }
        }
    }
    private func words(_ line: String, _ time: (from: Double, step: Double), heading: Bool = false) -> some View {
        CineWords(text: Text(CineMindView.markdown(line)).font(.app(size: heading ? 17 : 16, weight: heading ? .semibold : .regular)),
                  letters: line.count, from: time.from, step: time.step)
            .lineSpacing(4).foregroundStyle(Color(uiColor: .label).opacity(heading ? 1 : 0.9)).tint(Color(uiColor: .systemBlue))
            .fixedSize(horizontal: false, vertical: true)
    }
    /// When each part begins and how long a letter takes: a long answer goes faster, so none takes
    /// more than two seconds to be there.
    static func starts(_ blocks: [Block]) -> [(from: Double, step: Double)] {
        let letters = blocks.map(\.letters), total = max(1, letters.reduce(0, +))
        let step = min(0.012, 2 / Double(total))
        var before = 0
        return letters.map { count in defer { before += count }; return (Double(before) * step, step) }
    }
    enum Block {
        case paragraph(String), heading(String), bullet(String?, String)
        var letters: Int { switch self { case .paragraph(let line), .heading(let line), .bullet(_, let line): line.count } }
    }
    static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = [], paragraph: [String] = []
        func flush() { if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] } }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") { flush(); blocks.append(.heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces))); continue }
            if line.hasPrefix("* ") || line.hasPrefix("- ") || line.hasPrefix("• ") { flush(); blocks.append(.bullet(nil, String(line.dropFirst(2)))); continue }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty, line[line.index(after: dot)...].hasPrefix(" ") {
                flush(); blocks.append(.bullet(String(line[...dot]), String(line[line.index(dot, offsetBy: 2)...]))); continue
            }
            paragraph.append(line)
        }
        flush()
        return blocks
    }
}

/// A line of the answer whose letters come from soft focus to sharp, one after another, once. After
/// that it's plain text you can select.
private struct CineWords: View {
    let text: Text
    let letters: Int
    let from: Double
    let step: Double
    @State private var elapsed = 0.0
    @State private var written = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if written || reduceMotion { text.textSelection(.enabled) }
            else { text.textRenderer(CineInk(elapsed: elapsed, step: step)) }
        }
        .onAppear {
            guard !written, !reduceMotion else { return }
            let length = Double(letters) * step + CineInk.focus
            withAnimation(.linear(duration: length).delay(from)) { elapsed = length } completion: { written = true }
        }
    }
}

private struct CineInk: TextRenderer {
    /// How long a letter takes to come into focus.
    static let focus = 0.45
    var elapsed: Double
    let step: Double
    var animatableData: Double {
        get { elapsed }
        set { elapsed = newValue }
    }
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var index = 0
        for line in layout {
            for run in line {
                for letter in run {
                    let part = min(1, max(0, (elapsed - Double(index) * step) / Self.focus))
                    index += 1
                    if part >= 1 { context.draw(letter); continue }
                    guard part > 0 else { continue }
                    var soft = context
                    soft.opacity = part
                    soft.addFilter(.blur(radius: 5 * (1 - part)))
                    soft.draw(letter)
                }
            }
        }
    }
}

/// Copy, with a moment's tick once copied.
private struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            UIPasteboard.general.string = text
            withAnimation(.snappy(duration: 0.15)) { copied = true }
            Task { try? await Task.sleep(for: .seconds(1.4)); withAnimation(.snappy(duration: 0.15)) { copied = false } }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.app(size: 13, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32).background(Color.primary.opacity(0.06), in: Circle())
        }.buttonStyle(.plain).foregroundStyle(copied ? Color(uiColor: .systemGreen) : Color(uiColor: .secondaryLabel)).accessibilityLabel(copied ? "Copied" : "Copy answer")
            .haptic(.success, trigger: copied) { _, now in now }
    }
}

/// The assistant thinking (CineMind, AI search): its mark breathing and three dots in its colours
/// that rise in turn, with an optional line beside them.
struct CineThinking: View {
    var label: String? = nil
    var body: some View {
        HStack(spacing: 10) {
            ThinkingRow()
            if let label { Text(label).font(.app(size: 14, weight: .medium)).foregroundStyle(Color(uiColor: .secondaryLabel)) }
        }.accessibilityElement(children: .ignore).accessibilityLabel(label ?? "Thinking")
    }
}

/// CineMind thinking: its mark and three dots that rise in turn.
private struct ThinkingRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 10) {
            CineMindMark(size: 24, breathing: true)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { index in
                        let phase = reduceMotion ? 0 : sin((time * 5) - Double(index) * 0.8)
                        Circle().fill(CineGlow.colours[index * 2 % CineGlow.colours.count]).frame(width: 7, height: 7)
                            .offset(y: -3 * max(0, phase)).opacity(0.45 + 0.55 * max(0, phase))
                    }
                }
            }.padding(.horizontal, 14).frame(height: 34).background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        }.accessibilityElement(children: .ignore).accessibilityLabel("Thinking")
    }
}

/// What CineMind is doing, beside its mark: "Thinking about Severance…", then its name over the answer.
/// The answer grows from the same spot, so nothing jumps.
private struct CineStatusLine: View {
    let text: String
    let working: Bool
    var body: some View {
        HStack(spacing: 9) {
            CineMindMark(size: 24, breathing: working)
            Text(text).font(.app(size: 14, weight: .semibold)).foregroundStyle(Color(uiColor: .secondaryLabel)).lineLimit(1)
                .modifier(CineShimmer(on: working))
        }.frame(minHeight: 28).accessibilityElement(children: .ignore).accessibilityLabel(text).accessibilityIdentifier("cinemind-status")
    }
}

/// A light passing along the words while it works.
private struct CineShimmer: ViewModifier {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.overlay {
            if on, !reduceMotion {
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    let at = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.7) / 1.7 * 2 - 0.5
                    LinearGradient(colors: [.clear, Color(uiColor: .label), .clear], startPoint: UnitPoint(x: at - 0.25, y: 0.5), endPoint: UnitPoint(x: at + 0.25, y: 0.5))
                }.mask { content }.allowsHitTesting(false)
            }
        }
    }
}

/// CineMind's mark: the icon chosen in Settings, faster while it thinks.
struct CineMindMark: View {
    let size: CGFloat
    var breathing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View { CineMindOrb(size: size, lively: breathing && !reduceMotion) }
}

extension View {
    /// Arrives as the assistant's words do: rising a little, from soft focus to sharp, each part a
    /// beat after the one before (`order`). Simply appears under Reduce Motion.
    func cineReveal(order: Int) -> some View { modifier(CineReveal(delay: min(Double(order), 12) * 0.07)) }
    func cineReveal(after delay: Double) -> some View { modifier(CineReveal(delay: delay)) }
}

private struct CineReveal: ViewModifier {
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    func body(content: Content) -> some View {
        content.blur(radius: shown || reduceMotion ? 0 : 8).opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 8)
            .onAppear {
                guard !shown, !reduceMotion else { return }
                withAnimation(.smooth(duration: 0.55).delay(delay)) { shown = true }
            }
    }
}

/// While CineMind thinks, the assistant's colours glow around the whole sheet and breathe, as a
/// phone's assistant lights the screen's edge while it listens.
private struct CineEdgeGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Color.clear
            .cineGlow(RoundedRectangle(cornerRadius: 36, style: .continuous), active: true, lineWidth: 2.4)
            // Only the breathing animates (it also carried the sheet's resizing: the glow trailed behind
            // a detent change).
            .transaction { $0.animation = nil }
            .phaseAnimator(reduceMotion ? [1.0] : [0.5, 1.0]) { view, strength in view.opacity(strength) } animation: { _ in .smooth(duration: 1.2) }
            .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// CineMind is the same in every theme (owner's request): iOS's own colours (label text, iMessage-blue
/// questions, system red and green) and the assistant's glow, never a theme's palette.
/// CineMind's look, after the voice assistants of today's phones (owner's request: "some Siri AI
/// theme"): one ring of warm-to-cool colours that glows around what the assistant owns (its
/// questions, the field while you type or it thinks) and slowly turns. The same in every theme.
enum CineGlow {
    static let colours = [Color(webHex: "#ff9f43"), Color(webHex: "#ff4fa3"), Color(webHex: "#a35cff"), Color(webHex: "#4f8bff"), Color(webHex: "#3fd9f2")]
    static var linear: LinearGradient { LinearGradient(colors: colours, startPoint: .leading, endPoint: .trailing) }
    /// The ring's angle now, a whole turn every `period` seconds (read from the clock by a timeline: an
    /// endless animation started as a ring appeared also carried whatever moved at that moment, so a
    /// chip or the field could keep swaying with it).
    static func turn(_ date: Date, period: Double) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period * 360
    }
}

extension View {
    /// A ring of the glow's colours on `shape`'s edge: thin when calm, brighter with a soft halo when
    /// `active` (typing, thinking), turning slowly while it shows (still under Reduce Motion).
    /// `resting` false: no ring at all until it's active.
    func cineGlow<S: InsettableShape>(_ shape: S, active: Bool, lineWidth: CGFloat = 1.2, resting: Bool = true) -> some View {
        modifier(CineGlowRing(shape: shape, active: active, lineWidth: lineWidth, resting: resting))
    }
}

private struct CineGlowRing<S: InsettableShape>: ViewModifier {
    let shape: S
    let active: Bool
    let lineWidth: CGFloat
    let resting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .background {
                // The halo: the ring blurred outward, only while active (and only turning then).
                ring(width: lineWidth * 5, turning: active).blur(radius: 9).opacity(active ? 0.55 : 0)
            }
            .overlay { ring(width: active ? lineWidth * 1.6 : lineWidth, turning: active || resting).opacity(active ? 1 : resting ? 0.65 : 0) }
            // A calm ring is thin and turns slowly: 15 frames a second is enough (a conversation's chips
            // each carry one, dozens at once).
            .animation(.smooth(duration: 0.35), value: active)
    }
    private func ring(width: CGFloat, turning: Bool) -> some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height) * 1.6
            // A turn every 6 s, from the clock (CineGlow.turn), at most 30 times a second.
            TimelineView(.animation(minimumInterval: active ? 1 / 30 : 1 / 15, paused: reduceMotion || !turning)) { context in
                AngularGradient(colors: CineGlow.colours + [CineGlow.colours[0]], center: .center, angle: .zero)
                    .frame(width: side, height: side)
                    .rotationEffect(.degrees(reduceMotion ? 0 : CineGlow.turn(context.date, period: 6)))
            }
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .mask(shape.strokeBorder(lineWidth: width))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct CineMindView: View {
    @PosterSizing private var posterSize
    let title: MediaTitle
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [Message] = []
    @State private var draft = ""
    @State private var thinking = false
    @State private var spoilerSafe = true
    @State private var addingKey = false
    @State private var showSharing = false
    @State private var pendingQuestion: String?
    @State private var shareProgress = false
    @State private var allowFallback = false
    @State private var approvedServices: Set<SemanticSearch.Service> = []
    private var providers: [SemanticSearch.Service] {
        #if DEBUG
        if Self.uiTestReply { return [.gemini, .groq] }
        #endif
        let available = Set(SemanticSearch.routes().map(\.service))
        return SemanticSearch.Service.allCases.filter { available.contains($0) }
    }
    /// Before the first answer: what's sent, to whom, and what you'd like to add.
    private var shareCard: some View {
        let others = providers.dropFirst().map(\.name).joined(separator: " or ")
        return VStack(alignment: .leading, spacing: 0) {
            Text("Before the first answer").font(.app(size: 16, weight: .semibold)).foregroundStyle(Color(uiColor: .label)).accessibilityAddTraits(.isHeader)
            Text("Your question, this chat and title details go to " + (providers.first?.name ?? "your AI provider") + ".")
                .font(.app(size: 14)).foregroundStyle(Color(uiColor: .secondaryLabel)).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            Toggle("Include my status, rating and progress", isOn: $shareProgress).frame(minHeight: 46).padding(.top, 8).accessibilityIdentifier("cinemind-share-progress")
            if providers.count > 1 {
                Divider()
                Toggle("If it’s busy, use " + others, isOn: $allowFallback).frame(minHeight: 46).accessibilityIdentifier("cinemind-share-fallback")
            }
            HStack(spacing: 10) {
                Button { decline() } label: {
                    Text("Cancel").frame(maxWidth: .infinity, minHeight: 46).background(Color(uiColor: .tertiarySystemFill), in: Capsule()).contentShape(Capsule())
                }.foregroundStyle(Color(uiColor: .label)).accessibilityIdentifier("cinemind-share-cancel")
                Button { approve() } label: {
                    Text("Send").frame(maxWidth: .infinity, minHeight: 46).background(Self.accent, in: Capsule()).contentShape(Capsule())
                }.foregroundStyle(.white).disabled(providers.isEmpty).opacity(providers.isEmpty ? 0.45 : 1).accessibilityIdentifier("cinemind-share-send")
            }.font(.app(size: 16, weight: .semibold)).buttonStyle(.springPress).padding(.top, 10)
        }
        .font(.app(size: 15)).padding(16)
        .background(Self.raised, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 14).padding(.bottom, 4)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
    private func approve() {
        approvedServices = Set(allowFallback ? providers : Array(providers.prefix(1)))
        let question = pendingQuestion
        pendingQuestion = nil
        withAnimation(.smooth(duration: 0.3)) { showSharing = false }
        if let question { ask(question) }
    }
    /// Not sent: the question goes back in the field.
    private func decline() {
        if let pendingQuestion { draft = pendingQuestion; self.pendingQuestion = nil }
        withAnimation(.smooth(duration: 0.3)) { showSharing = false }
    }
    @State private var hasKey = SemanticSearch.key != nil || CineMindView.uiTestKey
    #if DEBUG
    /// UI tests: show the suggestions as if a key were set (nothing is sent).
    static var uiTestKey: Bool { ProcessInfo.processInfo.arguments.contains("--ui-cinemind-key") || uiTestReply }
    /// UI tests: a ready answer instead of asking a service.
    static var uiTestReply: Bool { ProcessInfo.processInfo.arguments.contains("--ui-cinemind-reply") }
    #else
    static let uiTestKey = false
    #endif
    @State private var work: Task<Void, Never>?
    /// The sheet pulled up to full height.
    @State private var tall = false
    @FocusState private var typing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var glassSpace

    struct Message: Identifiable, Equatable {
        let id = UUID()
        let fromYou: Bool
        let text: String
        var titles: [SemanticSearch.Match] = []
        var followups: [String] = []
        var failed = false
        /// Stopped by you before an answer came.
        var stopped = false
        /// Titles named in the answer that are still being looked up.
        var expected = 0
        static func == (left: Message, right: Message) -> Bool { left.id == right.id && left.text == right.text && left.titles.map(\.id) == right.titles.map(\.id) && left.expected == right.expected }
    }

    private var fresh: Bool { messages.isEmpty && !thinking }
    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if !hasKey { keyCard }
                        // The keyboard and the sharing step need the room at half height.
                        else if fresh, !typing, tall || !showSharing && !typeSize.isAccessibilitySize { welcome }
                        ForEach(messages) { message in bubble(message).id(message.id) }
                        if thinking, messages.last?.fromYou != false {
                            CineStatusLine(text: "Thinking about " + title.name + "…", working: true).id("thinking").transition(.identity)
                        }
                    }
                    // Full width even with nothing in it: the picture behind took the empty column's width.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 16)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollIndicators(.hidden)
                .onChange(of: messages.count) { _, _ in
                    // An answer opens with its question still above it.
                    let last = messages.last, question = messages.last { $0.fromYou }
                    withAnimation(.smooth) { proxy.scrollTo(last?.fromYou == false ? question?.id ?? last?.id : last?.id, anchor: .top) }
                }
                .onChange(of: thinking) { _, now in if now { withAnimation(.smooth) { proxy.scrollTo("thinking", anchor: .bottom) } } }
            }
            .background(alignment: .top) { art }
            // One header in both sheet heights, and the input at the bottom, as the system's own
            // glass bars: the answers scroll softly under them instead of showing through.
            .safeAreaBar(edge: .top, spacing: 0) { header }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if showSharing { shareCard }
                    else if fresh, hasKey { suggestions }
                    inputBar
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .overlay { if thinking { CineEdgeGlow().transition(.opacity) } }
            .animation(.smooth(duration: 0.45), value: thinking)
            .haptic(.impact(weight: .light), trigger: messages.count)
            .toolbar(.hidden, for: .navigationBar)
            .onGeometryChange(for: Bool.self) { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom > 600 } action: { tall = $0 }
            .sheet(isPresented: $addingKey, onDismiss: { hasKey = SemanticSearch.key != nil }) { GeminiKeySheet() }
        }
    }

    // MARK: Pieces

    static var page: Color { Color(themed: "#0d0c13") }
    private static var accent: Color { Color(uiColor: .systemBlue) }

    /// The title's own picture behind the top of the chat: clear on the welcome, soft once you're talking.
    @ViewBuilder private var art: some View {
        if let path = title.backdrop ?? title.poster {
            let paper = Color(uiColor: .systemBackground)
            Artwork(path: path)
                .frame(maxWidth: .infinity).frame(height: tall ? 330 : 210).clipped()
                .overlay { LinearGradient(stops: [.init(color: paper.opacity(0.88), location: 0), .init(color: paper.opacity(0.6), location: 0.22),
                                                  .init(color: paper.opacity(0.08), location: 0.48)], startPoint: .top, endPoint: .bottom) }
                .blur(radius: fresh ? 0 : 16)
                .mask { LinearGradient(stops: [.init(color: .black, location: 0.38), .init(color: .clear, location: 0.97)], startPoint: .top, endPoint: .bottom) }
                .opacity(!fresh ? 0.4 : tall ? 1 : 0.6)
                .animation(.smooth(duration: 0.4), value: fresh).animation(.smooth(duration: 0.4), value: tall)
                .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        }
    }
    private var welcome: some View {
        VStack(spacing: tall ? 14 : 10) {
            CineMindMark(size: 72)
                .background {
                    Circle().fill(RadialGradient(colors: [Color(webHex: "#825cff").opacity(0.34), Color(webHex: "#ff4fa3").opacity(0.12), .clear], center: .center, startRadius: 0, endRadius: 70))
                        .frame(width: 140, height: 140)
                }
            Text("Ask me about " + title.name).font(.app(size: 22, weight: .bold)).foregroundStyle(Color(uiColor: .label))
                .lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.top, tall ? 176 : 14)
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
        .accessibilityElement(children: .combine).accessibilityIdentifier("cinemind-welcome")
    }
    /// Spoiler-safe can be turned off once there's something you've seen, or for a film.
    private var canReveal: Bool { progress != nil || !title.isSeries }
    private var header: some View {
        HStack(spacing: 11) {
            CineMindMark(size: 36, breathing: thinking)
            VStack(alignment: .leading, spacing: 1) {
                Text("CineMind").font(.app(size: 17, weight: .bold)).foregroundStyle(Color(uiColor: .label))
                Text(title.name + (canReveal ? "" : " · spoiler-safe")).font(.app(size: 13)).foregroundStyle(Color(uiColor: .secondaryLabel)).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 6)
            if canReveal {
                let upTo = progress?.short
                Button { withAnimation(.snappy(duration: 0.2)) { spoilerSafe.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: spoilerSafe ? "eye.slash.fill" : "eye").contentTransition(.symbolEffect(.replace))
                        Text(spoilerSafe ? upTo ?? "Spoiler-safe" : "Spoilers").lineLimit(1).fixedSize()
                    }
                    .font(.app(size: 13, weight: .semibold)).foregroundStyle(spoilerSafe ? .white : Color(uiColor: .label))
                    .padding(.horizontal, 12).frame(height: 40)
                    .background(spoilerSafe ? Self.accent.opacity(0.85) : .clear, in: Capsule())
                    .glassEffect(.regular.interactive(), in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel("Spoiler-safe").accessibilityValue(spoilerSafe ? "On" + (upTo.map { ", up to " + $0 } ?? "") : "Off")
                    .accessibilityIdentifier("cinemind-spoiler-safe")
            }
            Button { startOver() } label: {
                Image(systemName: "square.and.pencil").font(.app(size: 15, weight: .semibold)).foregroundStyle(Color(uiColor: .label))
                    .frame(width: 40, height: 40).background(Self.raised, in: Circle()).glassEffect(.regular.interactive(), in: Circle())
            }.buttonStyle(.plain).disabled(messages.isEmpty).opacity(messages.isEmpty ? 0.45 : 1)
                .accessibilityLabel("New chat").accessibilityIdentifier("cinemind-new")
        }
        .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 10)
    }
    /// Questions to start with, stacked above the input as glass pills (like Siri's).
    private var suggestions: some View {
        let items: [(icon: String, text: String)] = [
            ("sparkles.tv", "Recommend similar titles"),
            ("person.2.fill", "Who is the main cast?"),
            ("text.alignleft", title.isSeries ? "What is this show about?" : "What is this movie about?"),
        ]
        // Smaller pills (owner's request), on plain glass: the glow is kept for typing and thinking.
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(items, id: \.text) { item in
                Button { ask(item.text) } label: {
                    HStack(spacing: 7) {
                        Image(systemName: item.icon).font(.app(size: 12.5, weight: .semibold)).foregroundStyle(Self.hint).frame(width: 17)
                        Text(item.text).font(.app(size: 14.5, weight: .medium)).foregroundStyle(Color(uiColor: .label)).lineLimit(1)
                    }.padding(.leading, 12).padding(.trailing, 14).frame(height: 38)
                        // (At half height the sheet is glass too, and glass on glass has no edge.)
                        .background(Self.raised, in: Capsule())
                        .glassEffect(.regular.interactive(), in: Capsule())
                }.buttonStyle(.springPress).accessibilityIdentifier("cinemind-suggestion")
                    .cineReveal(order: items.firstIndex { $0.text == item.text } ?? 0)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 4)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
    private static let raised = Color(uiColor: .tertiarySystemFill)
    private static let hint = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.62, green: 0.71, blue: 1, alpha: 1) : UIColor(red: 0.28, green: 0.36, blue: 0.86, alpha: 1) })
    private var keyCard: some View {
        Button { addingKey = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "key.fill").font(.app(size: 18, weight: .semibold)).foregroundStyle(Self.accent)
                    .frame(width: 44, height: 44).background(Self.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add your Gemini key").font(.app(size: 16, weight: .semibold)).foregroundStyle(Color(uiColor: .label))
                    Text("Free from Google AI Studio").font(.app(size: 13)).foregroundStyle(Color(uiColor: .secondaryLabel))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.app(size: 13, weight: .semibold)).foregroundStyle(Color(uiColor: .secondaryLabel))
            }.padding(14).background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color(uiColor: .separator), lineWidth: HomeStyle.hairline))
        }.buttonStyle(.springPress).padding(.top, 8).accessibilityIdentifier("cinemind-add-key")
    }
    @ViewBuilder private func bubble(_ message: Message) -> some View {
        if message.fromYou {
            HStack {
                Spacer(minLength: 56)
                Text(message.text).font(.app(size: 16, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 15).padding(.vertical, 10)
                    .background(Self.accent, in: UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous))
            }
        } else if message.failed {
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                if !message.stopped { Image(systemName: "exclamationmark.triangle.fill").font(.app(size: 14)).foregroundStyle(Color(uiColor: .systemRed)).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.text).font(.app(size: 15)).foregroundStyle(Color(uiColor: message.stopped ? .secondaryLabel : .label)).fixedSize(horizontal: false, vertical: true)
                    if message.id == messages.last?.id, let question = messages.last(where: { $0.fromYou })?.text {
                        Button { askAgain(question) } label: { Text("Try again").font(.app(size: 15, weight: .semibold)).frame(minHeight: 40).contentShape(Rectangle()) }
                            .buttonStyle(.plain).foregroundStyle(Self.accent).accessibilityIdentifier("cinemind-try-again")
                    }
                }
                Spacer(minLength: 0)
            }
        } else {
            let last = message.id == messages.last?.id, finding = message.expected > 0
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    CineStatusLine(text: finding ? "Finding the titles…" : "CineMind", working: finding)
                    AnswerText(text: message.text, accent: Self.accent)
                }
                // Their places are held while they're found, so nothing jumps as they come.
                if finding { DiaryLoadingPlaceholder(label: "Finding the titles", layout: .standardShelf) }
                else if !message.titles.isEmpty { posters(message.titles) }
                if !finding {
                    answerActions(message)
                    if last, !thinking, !message.followups.isEmpty { askNext(message.followups) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func answerActions(_ message: Message) -> some View {
        HStack(spacing: 8) {
            CopyButton(text: message.text)
            if message.id == messages.last?.id, let question = messages.last(where: { $0.fromYou })?.text {
                Button { askAgain(question) } label: {
                    Image(systemName: "arrow.clockwise").font(.app(size: 13, weight: .semibold)).frame(width: 32, height: 32)
                        .background(Color.primary.opacity(0.06), in: Circle())
                }.buttonStyle(.plain).foregroundStyle(Color(uiColor: .secondaryLabel)).disabled(thinking).accessibilityLabel("Ask again")
            }
        }
    }
    /// The titles it names, as posters in a row.
    private func posters(_ matches: [SemanticSearch.Match]) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(matches) { match in
                    let score = PosterScores.score(for: match.item, store: store)
                    let tags = match.why.split(separator: "|").prefix(2).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    Button { dismiss(); router.openCatalog(match.item.route) } label: {
                        StandardPoster(artwork: match.item.artwork, name: match.item.name, subtitle: tags.joined(separator: " · "), score: score)
                            .frame(width: posterSize.shelf).contentShape(Rectangle())
                            .wantsPosterScore(match.item, known: score, store: store)
                    }.buttonStyle(.springPress).accessibilityLabel(match.item.name)
                }
            }.padding(.horizontal, 18)
        }.scrollIndicators(.hidden).padding(.horizontal, -18).scrollClipDisabled()
    }
    /// What to ask next, each in full under the answer.
    private func askNext(_ questions: [String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Ask next").font(.app(size: 13, weight: .semibold)).foregroundStyle(Color(uiColor: .secondaryLabel)).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
            ForEach(Array(questions.prefix(4).enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider() }
                Button { ask(item) } label: {
                    HStack(spacing: 11) {
                        Image(systemName: "arrow.turn.down.right").font(.app(size: 14, weight: .semibold)).foregroundStyle(Self.accent).frame(width: 18)
                        Text(item).font(.app(size: 15, weight: .medium)).foregroundStyle(Color(uiColor: .label)).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }.padding(.vertical, 6).frame(minHeight: 46).contentShape(Rectangle())
                }.buttonStyle(.springPress).accessibilityIdentifier("cinemind-next")
            }
        }
    }
    private var inputBar: some View {
        // One glass container, so the close button melts out of the field and back (Liquid Glass morphing).
        GlassEffectContainer(spacing: 10) {
        HStack(alignment: .bottom, spacing: 8) {
            if typing {
                Button { typing = false } label: {
                    Image(systemName: "xmark").font(.app(size: 15, weight: .semibold)).foregroundStyle(Color(uiColor: .label))
                        .frame(width: 48, height: 48).glassEffect(.regular.interactive(), in: Circle())
                        .glassEffectID("close", in: glassSpace)
                }.buttonStyle(.plain).accessibilityLabel("Hide keyboard").accessibilityIdentifier("cinemind-hide-keyboard")
                    .transition(.scale.combined(with: .opacity))
            }
            inputField
        }
        }
        .animation(.snappy(duration: 0.3), value: typing)
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 10)
    }
    private var inputField: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(messages.isEmpty ? "Ask about \(title.name)" : "Ask a follow-up", text: $draft, axis: .vertical)
                .font(.app(size: 16)).lineLimit(1...5).focused($typing).submitLabel(.send).onSubmit { send() }
                .padding(.leading, 16).padding(.vertical, 12)
                .accessibilityIdentifier("cinemind-field")
            // One button: Send, and Stop while it thinks.
            Button { if thinking { stop() } else { send() } } label: {
                Image(systemName: thinking ? "stop.fill" : "arrow.up").font(.app(size: thinking ? 13 : 15, weight: .bold)).contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(thinking ? Color(uiColor: .systemBackground) : canSend ? .white : Color(uiColor: .secondaryLabel))
                    .frame(width: 36, height: 36)
                    .background(thinking ? Color(uiColor: .label) : canSend ? Self.accent : Color.primary.opacity(0.08), in: Circle())
                    .animation(.snappy(duration: 0.15), value: canSend).animation(.snappy(duration: 0.2), value: thinking)
            }.buttonStyle(.plain).disabled(!canSend && !thinking).padding(.trailing, 6).padding(.bottom, 6)
                .accessibilityLabel(thinking ? "Stop" : "Send").accessibilityIdentifier(thinking ? "cinemind-stop" : "cinemind-send")
        }
        .background(Self.raised, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .glassEffectID("field", in: glassSpace)
        .cineGlow(RoundedRectangle(cornerRadius: 24, style: .continuous), active: typing || thinking, resting: false)
    }
    private var canSend: Bool { hasKey && !thinking && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: Asking

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, hasKey, !thinking else { return }
        draft = ""
        ask(text)
    }
    private func startOver() {
        work?.cancel()
        withAnimation(.smooth) { messages = []; thinking = false; showSharing = false; pendingQuestion = nil }
    }
    /// An answer already here stays; a question without one can be asked again.
    private func stop() {
        work?.cancel()
        withAnimation(.smooth) {
            thinking = false
            guard let index = messages.indices.last else { return }
            if messages[index].fromYou { messages.append(Message(fromYou: false, text: "Stopped.", failed: true, stopped: true)) }
            else { messages[index].expected = 0 }
        }
    }
    /// An answer shows while its titles are still being found: asked again then, it was only removed.
    private func askAgain(_ question: String) {
        guard hasKey, !thinking else { return }
        messages.removeLast()
        ask(question, again: true)
    }
    private func ask(_ question: String, again: Bool = false) {
        guard hasKey, !thinking else { return }
        if approvedServices.isEmpty {
            pendingQuestion = question
            typing = false
            withAnimation(.smooth(duration: 0.3)) { showSharing = true }
            return
        }
        if !again { messages.append(Message(fromYou: true, text: question)) }
        thinking = true
        let history = messages
        let system = instruction
        work = Task {
            // A cancelled question (New chat) doesn't stop the next one's dots.
            defer { if !Task.isCancelled { thinking = false } }
            do {
                #if DEBUG
                if Self.uiTestReply { try await answerForTest(question); return }
                #endif
                guard let key = SemanticSearch.key else { return }
                let data = try await SemanticSearch.generate(Self.body(system: system, history: history), key: key, allowedServices: approvedServices)
                let reply = try Self.decode(try SemanticSearch.answerText(data))
                guard !Task.isCancelled else { return }
                let token = reply.titles.isEmpty ? nil : TMDBDirect.token(store)
                var message = Message(fromYou: false, text: reply.answer, followups: reply.followups, expected: token == nil ? 0 : min(6, reply.titles.count))
                messages.append(message)
                // The titles it names, found on TMDB (only real ones are shown).
                if let token {
                    var matches: [SemanticSearch.Match] = []
                    for suggestion in reply.titles.prefix(6) {
                        if let item = await SemanticSearch.find(suggestion, token: token) { matches.append(.init(item: item, why: suggestion.why)) }
                    }
                    guard !Task.isCancelled, let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
                    message.titles = matches; message.expected = 0
                    withAnimation(.smooth(duration: 0.35)) { messages[index] = message }
                }
            } catch {
                guard !Task.isCancelled else { return }
                messages.append(Message(fromYou: false, text: FriendlyError.message(error), failed: true))
            }
        }
    }

    #if DEBUG
    /// The screen tests' answer: a moment's thought, the words, then two posters. "What is…" gets none.
    private func answerForTest(_ question: String) async throws {
        try await Task.sleep(for: .seconds(ProcessInfo.processInfo.arguments.contains("--ui-cinemind-slow") ? 12 : 1.6))
        if question.hasPrefix("What is") { throw URLError(.notConnectedToInternet) }
        var message = Message(fromYou: false, text: "If the mystery is what holds you, start with **A Quiet Orbit**: another sealed world.\n\n- **The Clockmaker** if you want the puzzle deeper\n- **Midnight Stories** for the same unease",
                              followups: ["Which is closest in mood?", "Something shorter than a season?", "Any films like it?"], expected: 2)
        messages.append(message)
        try await Task.sleep(for: .seconds(1.6))
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        message.titles = PreviewCatalog.page().items.prefix(3).map { SemanticSearch.Match(item: $0, why: "Sci-fi|Mystery") }
        message.expected = 0
        withAnimation(.smooth(duration: 0.35)) { messages[index] = message }
    }
    #endif

    /// Where you are in it: the last episode you watched, of how many.
    struct Progress { let short: String; let long: String; let rule: String }
    private var progress: Progress? {
        guard title.isSeries else { return nil }
        let episodes = store.titleEpisodes(title.id).filter { $0.season > 0 }
        let watched = store.watchedEpisodeIDs(title.id)
        guard let last = episodes.filter({ watched.contains($0.id) }).max(by: { ($0.season, $0.number) < ($1.season, $1.number) }) else { return nil }
        let total = episodes.count
        let seasons = Set(episodes.map(\.season)).count
        let short = seasons > 1 ? "S\(last.season) E\(last.number)" : "Ep \(last.number)"
        let long = seasons > 1 ? "Season \(last.season), Episode \(last.number)" : "Episode \(last.number)" + (total > 0 ? " of \(total)" : "")
        return Progress(short: short, long: long, rule: "season \(last.season), episode \(last.number)")
    }
    private var instruction: String {
        var facts = ["Title: \(title.name)", "Kind: \(title.isSeries ? "TV series" : "movie") (\(title.categoryName))"]
        if let year = title.year { facts.append("Year: \(year)") }
        if !title.genres.isEmpty { facts.append("Genres: " + title.genres.joined(separator: ", ")) }
        if !title.overview.isEmpty { facts.append("Synopsis: " + title.overview) }
        if shareProgress { facts.append("The user's status: \(title.status)" + (title.score.map { ", rated \(Int($0))/10" } ?? "")) }
        if shareProgress, let progress { facts.append("The user has watched up to \(progress.rule).") }
        var rules = """
        You are CineMind, a friendly film and TV expert inside the TwilDiary app. Answer questions about the title below \
        (plot, characters, cast, where to start, similar titles, whether it's worth it). Be concise: a few short paragraphs \
        or a short list, in Markdown (bold for names). When you recommend titles, list them in "titles" (real titles only, \
        their original English name and first year; type "movie" or "tv"; tags: two or three short genre words). Offer two \
        or three short follow-up questions the user might tap next in "followups".
        """
        if spoilerSafe {
            rules += (shareProgress ? progress : nil).map { " SPOILER-SAFE: the user has only seen up to \($0.rule). Never reveal anything that happens after that (deaths, twists, endings, later seasons). If a question needs a spoiler, say so and offer a spoiler-free answer." }
                ?? " SPOILER-SAFE: never reveal twists, deaths or the ending; say so if a question needs a spoiler."
        }
        return rules + "\n\n" + facts.joined(separator: "\n")
    }

    // MARK: Gemini

    struct Reply: Decodable { let answer: String; let titles: [SemanticSearch.Suggestion]; let followups: [String] }
    static func body(system: String, history: [Message]) -> [String: Any] {
        let turns = history.filter { !$0.failed }.map { message -> [String: Any] in
            ["role": message.fromYou ? "user" : "model", "parts": [["text": message.text]]]
        }
        let schema: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "answer": ["type": "STRING"],
                "titles": ["type": "ARRAY", "items": [
                    "type": "OBJECT",
                    "properties": ["title": ["type": "STRING"], "year": ["type": "INTEGER"], "type": ["type": "STRING", "enum": ["movie", "tv"]],
                                   "why": ["type": "STRING", "description": "two or three short genre tags separated by |"]],
                    "required": ["title", "type", "why"],
                ] as [String: Any]],
                "followups": ["type": "ARRAY", "items": ["type": "STRING"]],
            ] as [String: Any],
            "required": ["answer", "titles", "followups"],
        ]
        return [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": turns,
            "generationConfig": ["responseMimeType": "application/json", "responseSchema": schema, "temperature": 0.6] as [String: Any],
        ]
    }
    nonisolated static func decode(_ text: String) throws -> Reply {
        guard let data = text.data(using: .utf8) else { throw APIError.message("CineMind sent nothing back.") }
        return try JSONDecoder().decode(Reply.self, from: data)
    }
    /// Gemini's Markdown (bold, italics, lists) as text; plain text when it isn't valid.
    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
