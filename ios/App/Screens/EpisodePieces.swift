import SwiftUI
import TwilDiaryCore

// The Episodes pages' own rows, tiles and heading, in your diary and in a preview (owner's design, 24 December
// 2026): on the page itself with thin lines between them, wider pictures, the next episode large in its place.

/// One episode, as those pages show it.
struct EpisodeShown {
    let number: Int
    /// Its own name, or none while it's hidden.
    let name: String
    let artwork: String?
    let hidden: Bool
    let state: EpisodeRowState
    let airedOn: String?
    let runtime: Int?
    let score: Double?
    let summary: String

    var watched: Bool { if case .watched = state { return true } else { return false } }
    /// "3. Who Is Alive?", or "Episode 3" while it's hidden (its number is no spoiler) or has no name.
    var heading: String { hidden || name.isEmpty || name.hasPrefix("Episode ") ? (hidden || name.isEmpty ? "Episode \(number)" : name) : "\(number). \(name)" }
    /// "23 Oct · 48 min": the day you watched it, or the day it aired (or will).
    var facts: String { Self.facts(state: state, airedOn: airedOn, runtime: runtime) }
    /// "★ 8.1", which the line ends with in its own colour (green, orange or red, as the ratings' rings).
    var stars: String? { score.flatMap { $0 > 0 ? "★ " + $0.formatted(.number.precision(.fractionLength(1))) : nil } }
    static func facts(state: EpisodeRowState, airedOn: String?, runtime: Int?, now: Date = .now) -> String {
        var parts: [String] = []
        if case .watched = state { parts.append(state.shortText) }
        else if let airedOn, let date = DiaryDate.parse(airedOn + "T12:00:00Z") {
            parts.append((date > now ? "Airs " : "") + date.formatted(.dateTime.day().month(.abbreviated).year()))
        } else if state == .notAired { parts.append(state.text) }
        if let runtime, runtime > 0 { parts.append(runtime < 60 ? "\(runtime) min" : DiaryDate.duration(runtime)) }
        return parts.joined(separator: " · ")
    }
}

/// Its picture; while it's hidden, blurred past telling, with the crossed eye.
struct EpisodePicture: View {
    let episode: EpisodeShown
    var corner: CGFloat = 11
    var eye: CGFloat = 21
    var blur: CGFloat = 14
    var body: some View {
        Color.clear
            .overlay {
                Artwork(path: episode.artwork, title: String(episode.number), plainPlaceholder: true)
                    .blur(radius: episode.hidden ? blur : 0, opaque: true)
                    .overlay { if episode.hidden { Color.black.opacity(0.4) } }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay { if episode.hidden { DiaryIcon(name: "eye-off", size: eye).foregroundStyle(.white.opacity(0.88)).transition(.opacity) } }
            .background(HomeStyle.card, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .animation(.smooth(duration: 0.35), value: episode.hidden)
    }
}
/// The name and the line under it.
private struct EpisodeWords: View {
    let episode: EpisodeShown
    var size: CGFloat = 15.5
    var lines = 2
    private var line: Text {
        guard let stars = episode.stars, let score = episode.score else { return Text(episode.facts) }
        let coloured = Text(stars).fontWeight(.semibold).foregroundStyle(RatingCircles.color(score))
        return episode.facts.isEmpty ? coloured : Text("\(Text(episode.facts + " · "))\(coloured)")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(episode.heading).font(.app(size: size, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(lines).multilineTextAlignment(.leading)
            HStack(spacing: 5) {
                if episode.watched { Image(systemName: "checkmark").font(.app(size: 10, weight: .heavy)).foregroundStyle(Color(themed: "#3fbf6f")).accessibilityHidden(true) }
                line.font(.app(size: 13)).monospacedDigit().foregroundStyle(HomeStyle.secondary).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
    }
}
/// Watched or not: a filled tick, or an empty ring (in the accent for the next one).
struct EpisodeRing: View {
    let watched: Bool
    var next = false
    var onPicture = false
    private var theme: DiaryTheme { TilePrefs.shared.theme }
    var body: some View {
        ZStack {
            if watched { Circle().fill(theme.accent) }
            else {
                if onPicture { Circle().fill(.black.opacity(0.5)) }
                Circle().strokeBorder(next ? theme.accent : onPicture ? .white.opacity(0.75) : HomeStyle.secondary.opacity(0.75), lineWidth: next ? 2 : 1.7)
            }
            if watched { Image(systemName: "checkmark").font(.app(size: 13, weight: .bold)).foregroundStyle(ThemeStore.current.accentInk).transition(.scale.combined(with: .opacity)) }
        }.frame(width: 28, height: 28).frame(width: 44, height: 44).contentShape(Rectangle()).animation(.snappy(duration: 0.22), value: watched)
    }
}

/// One episode on the page: its picture, name and line, the ring, and two lines of its story.
struct EpisodeLine: View {
    let episode: EpisodeShown
    /// A thin line over it (not for the first, nor after the large one).
    var ruled = true
    /// Two lines of what happens in it (not on the title page, which shows only a few episodes).
    var tells = true
    let canToggle: Bool
    let onOpen: () -> Void
    /// Nil in a preview: the title isn't in your diary, so there is nothing to tick.
    let onToggle: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if ruled { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.7) }
            HStack(spacing: 13) {
                EpisodeOpening(episode: episode, onOpen: onOpen) {
                    HStack(spacing: 13) {
                        EpisodePicture(episode: episode).frame(width: 134, height: 76)
                        EpisodeWords(episode: episode).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let onToggle { EpisodeTicking(episode: episode, canToggle: canToggle, onToggle: onToggle).padding(.trailing, -8) }
            }.padding(.top, 12)
            if tells { EpisodeStory(episode: episode, onOpen: onOpen) }
        }.padding(.bottom, 12)
    }
}
/// The next one to watch, large, in its own place in the list.
struct EpisodeNextCard: View {
    let episode: EpisodeShown
    let canToggle: Bool
    let onOpen: () -> Void
    let onToggle: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            EpisodeOpening(episode: episode, onOpen: onOpen) {
                EpisodePicture(episode: episode, corner: 14).aspectRatio(16.0 / 8.3, contentMode: .fit)
                    .overlay(alignment: .topLeading) {
                        Text("Up next").font(.app(size: 12, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 10).frame(height: 24)
                            .background(.black.opacity(0.6), in: Capsule()).padding(10)
                    }
            }
            HStack(spacing: 13) {
                Button(action: onOpen) { EpisodeWords(episode: episode, size: 17).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityHidden(true)
                EpisodeTicking(episode: episode, canToggle: canToggle, onToggle: onToggle).padding(.trailing, -6)
            }.padding(.top, 10)
            EpisodeStory(episode: episode, onOpen: onOpen)
        }.padding(12).background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous)).padding(.vertical, 8)
            .accessibilityElement(children: .contain).accessibilityIdentifier("episodes-next")
    }
}
/// One episode in the two-column grid.
struct EpisodeTile: View {
    let episode: EpisodeShown
    let canToggle: Bool
    let onOpen: () -> Void
    let onToggle: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EpisodeOpening(episode: episode, identifier: "episode-thumbnail-", onOpen: onOpen) { EpisodePicture(episode: episode).aspectRatio(16.0 / 9, contentMode: .fit) }
                .overlay(alignment: .topLeading) {
                    if episode.state == .next {
                        Text("Up next").font(.app(size: 11, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 8).frame(height: 21).background(.black.opacity(0.6), in: Capsule()).padding(7).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottomTrailing) { if let onToggle { EpisodeTicking(episode: episode, canToggle: canToggle, onPicture: true, onToggle: onToggle) } }
            Button(action: onOpen) { EpisodeWords(episode: episode, size: 15, lines: 1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityHidden(true)
        }
    }
}
/// Opens it (the first tap on a hidden one only reveals it).
private struct EpisodeOpening<Face: View>: View {
    let episode: EpisodeShown
    var identifier = "title-episode-"
    let onOpen: () -> Void
    @ViewBuilder let face: Face
    var body: some View {
        Button(action: onOpen) { face.contentShape(Rectangle()) }.buttonStyle(.plain)
            .accessibilityLabel("Episode \(episode.number) details").accessibilityHint(episode.hidden ? "Hidden. Shows its name and picture." : "")
            .accessibilityValue([episode.hidden ? "Hidden" : episode.name, episode.runtime.map { "\($0) minutes" }].compactMap { $0 }.joined(separator: ", "))
            .accessibilityIdentifier(identifier + "\(episode.number)")
    }
}
private struct EpisodeTicking: View {
    let episode: EpisodeShown
    let canToggle: Bool
    var onPicture = false
    let onToggle: () -> Void
    var body: some View {
        Button(action: onToggle) { EpisodeRing(watched: episode.watched, next: episode.state == .next, onPicture: onPicture).opacity(canToggle ? 1 : 0.45) }.buttonStyle(.plain).disabled(!canToggle)
            .accessibilityLabel("Mark episode \(episode.number) \(episode.watched ? "unwatched" : "watched")").accessibilityIdentifier("episode-watch-\(episode.number)")
    }
}
private struct EpisodeStory: View {
    let episode: EpisodeShown
    let onOpen: () -> Void
    var body: some View {
        if !episode.hidden, !episode.summary.isEmpty {
            Button(action: onOpen) {
                Text(episode.summary).font(.app(size: 13.5)).foregroundStyle(HomeStyle.secondary).lineLimit(2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.top, 9)
        }
    }
}

// MARK: On the title page and the episode's own page

/// The next episode in the title page's progress card: its picture, with its name and length on it.
struct EpisodeUpNext: View {
    let episode: EpisodeShown
    let onOpen: () -> Void
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        Button(action: onOpen) {
            EpisodePicture(episode: episode, corner: 0, eye: 26, blur: 16).frame(height: 186)
                .overlay(alignment: .bottom) { LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom).frame(height: 112) }
                .overlay(alignment: .bottom) {
                    HStack(alignment: .lastTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Up next").font(.app(size: 12.5, weight: .bold)).foregroundStyle(theme.accent.mix(with: .white, by: 0.5))
                            Text(episode.heading).font(.app(size: 17, weight: .semibold)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                        if let runtime = episode.runtime, runtime > 0 { Text(runtime < 60 ? "\(runtime) min" : DiaryDate.duration(runtime)).font(.app(size: 13)).foregroundStyle(.white.opacity(0.86)).fixedSize() }
                    }.padding(.horizontal, 14).padding(.bottom, 11)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)).contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }.buttonStyle(.springPress).accessibilityLabel("Up next: episode \(episode.number) details")
            .accessibilityValue(episode.hidden ? "Hidden" : episode.name).accessibilityHint(episode.hidden ? "Hidden. Shows its name and picture." : "").accessibilityIdentifier("title-up-next")
    }
}
/// The one wide button that logs a watch: filled; tinted where the page has a Play button; green once it's done.
struct WatchCapsuleStyle: ButtonStyle {
    enum Look { case filled, tinted, done }
    var look = Look.filled
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, look: look) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let look: Look
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            let green = Color(themed: "#3fbf6f")
            configuration.label.font(.app(size: 16, weight: .bold)).multilineTextAlignment(.center)
                .padding(.vertical, 8).padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(look == .filled ? WatchStyle.ink : look == .done ? green : Studio.actionText)
                .background { Capsule().fill(look == .filled ? AnyShapeStyle(WatchStyle.fill) : AnyShapeStyle((look == .done ? green : Studio.accent).opacity(0.17))) }
                .contentShape(Capsule()).opacity(enabled || look == .done ? 1 : 0.45)
                .scaleEffect(configuration.isPressed && !reduceMotion ? Motion.pressScale(0.97) : 1)
                .animation(reduceMotion ? nil : Motion.pressMotion(pressed: configuration.isPressed), value: configuration.isPressed)
        }
    }
}
/// The episode before or after this one, at the foot of its page: its picture and name.
struct EpisodeBeside: View {
    let episode: EpisodeShown?
    let forward: Bool
    let go: () -> Void
    var body: some View {
        Button(action: go) {
            HStack(spacing: 10) {
                if !forward { picture }
                VStack(alignment: forward ? .trailing : .leading, spacing: 1) {
                    Text(forward ? "Next" : "Previous").font(.app(size: 13)).foregroundStyle(HomeStyle.secondary)
                    Text(episode?.heading ?? "None").font(.app(size: 13.5, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(2).multilineTextAlignment(forward ? .trailing : .leading)
                }.frame(maxWidth: .infinity, alignment: forward ? .trailing : .leading)
                if forward { picture }
            }.frame(minHeight: 54).contentShape(Rectangle())
        }.buttonStyle(.springPress).disabled(episode == nil).opacity(episode == nil ? 0.35 : 1)
            .accessibilityLabel(forward ? "Next episode" : "Previous episode").accessibilityValue(episode?.heading ?? "None")
    }
    @ViewBuilder private var picture: some View {
        if let episode { EpisodePicture(episode: episode, corner: 8, eye: 15, blur: 9).frame(width: 76, height: 44) }
    }
}

/// A title page's episode heading: the season's name, with an arrow when there's another to pick.
struct SeasonHeadingLabel: View {
    let season: Int
    let choices: Int
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        HStack(spacing: 7) {
            Text(EpisodesHeading.name(season)).font(.app(size: 22, weight: .bold)).tracking(-0.4).foregroundStyle(HomeStyle.primary).lineLimit(1)
            if choices > 1 { Image(systemName: "chevron.down").font(.app(size: 13, weight: .bold)).foregroundStyle(theme.accent) }
        }.frame(minHeight: 44).contentShape(Rectangle()).fixedSize()
    }
}
/// List or a sideways row of cards: one quiet button beside that heading (it was a two-part switch).
struct EpisodesLayoutButton: View {
    let cards: Bool
    let identifier: String
    let change: () -> Void
    var body: some View {
        Button {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction, change)
        } label: {
            Image(systemName: cards ? "list.bullet" : "rectangle.split.3x1").font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.soft)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.springPress).padding(.trailing, -10).haptic(.selection, trigger: cards)
            .accessibilityLabel("Show episodes as " + (cards ? "list" : "cards")).accessibilityIdentifier(identifier)
    }
}
/// "Show all 16 episodes ›", under a title page's few.
struct EpisodesAllLine: View {
    let count: Int
    var body: some View {
        HStack(spacing: 8) {
            Text("Show all " + count.counted("episode", "episodes")).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.app(size: 13, weight: .bold)).foregroundStyle(HomeStyle.secondary)
        }.frame(minHeight: 48).contentShape(Rectangle())
            .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.7) }
    }
}

/// "Season 2 ⌄": the page's heading, which chooses the season, with how far you are and a thin line of it.
struct EpisodesHeading: View {
    @Binding var season: Int
    let seasons: [(number: Int, note: String?)]
    let detail: String
    /// 0 to 1; nil in a preview.
    var progress: Double? = nil
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Menu {
                    ForEach(seasons, id: \.number) { item in
                        Button { season = item.number } label: {
                            Text(Self.name(item.number))
                            if let note = item.note { Text(note) }
                            if item.number == season { Image(systemName: "checkmark") }
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Text(Self.name(season)).font(.app(size: 24, weight: .bold)).tracking(-0.5).foregroundStyle(HomeStyle.ink).lineLimit(1)
                        if seasons.count > 1 { Image(systemName: "chevron.down").font(.app(size: 14, weight: .bold)).foregroundStyle(theme.accent) }
                    }.frame(minHeight: 44).contentShape(Rectangle()).fixedSize()
                }.disabled(seasons.count < 2).accessibilityLabel("Choose season").accessibilityValue(Self.name(season)).accessibilityIdentifier("episodes-page-season")
                Spacer(minLength: 0)
                Text(detail).font(.app(size: 14)).monospacedDigit().foregroundStyle(HomeStyle.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            if let progress {
                Capsule().fill(Color.primary.opacity(0.13)).frame(height: 5)
                    .overlay(alignment: .leading) { GeometryReader { proxy in Capsule().fill(theme.accent).frame(width: progress > 0 ? max(5, proxy.size.width * min(1, progress)) : 0) } }
                    .animation(.smooth(duration: 0.4), value: progress).accessibilityHidden(true)
            }
        }
    }
    static func name(_ season: Int) -> String { season == 0 ? "Specials" : "Season \(season)" }
}

/// "Episodes 1 to 11 · All watched": folded until tapped.
struct EpisodesFold: View {
    let first: Int
    let last: Int
    let detail: String
    let open: Bool
    let tap: () -> Void
    var body: some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                // A stack, not a tick: the ring looked like a button that marks them all, but the row only opens the list.
                EpisodeStackIcon()
                VStack(alignment: .leading, spacing: 3) {
                    Text("Episodes \(first) to \(last)").font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                    Text(detail).font(.app(size: 13)).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                DiaryIcon(name: "chevron-down", size: 15).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 180 : 0))
            }.padding(.vertical, 12).contentShape(Rectangle())
                .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.7) }
        }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
    }
}
