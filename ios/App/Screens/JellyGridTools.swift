import SwiftUI
import TwilDiaryCore

// MARK: What a grid is showing

/// The filters that are on, each a chip that takes itself off; nothing while none is.
struct JellyFilterChips: View {
    @Binding var options: JellyBrowseOptions
    private var chips: [(id: String, name: String, clear: (inout JellyBrowseOptions) -> Void)] {
        var chips: [(id: String, name: String, clear: (inout JellyBrowseOptions) -> Void)] = []
        if options.show != .all { chips.append(("show", options.show.title, { $0.show = .all })) }
        for genre in options.genres { chips.append(("genre-" + genre, genre, { $0.genres.removeAll { $0 == genre } })) }
        if let decade = options.decade { chips.append(("decade", "\(decade)s", { $0.decade = nil })) }
        if options.quality != .any { chips.append(("quality", options.quality.title, { $0.quality = .any })) }
        return chips
    }
    var body: some View {
        let chips = chips
        if !chips.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(chips, id: \.id) { chip in
                        Button {
                            var next = options
                            chip.clear(&next)
                            withAnimation(.snappy(duration: 0.25)) { options = next }
                        } label: {
                            HStack(spacing: 7) {
                                Text(chip.name).font(.app(size: 14, weight: .semibold)).lineLimit(1)
                                Image(systemName: "xmark").font(.app(size: 10, weight: .bold))
                            }
                            .foregroundStyle(ThemeStore.accent).padding(.horizontal, 14).frame(height: 36)
                            .background(ThemeStore.accent.opacity(0.2), in: Capsule()).contentShape(Capsule())
                        }
                        .buttonStyle(.springPress).transition(.scale(scale: 0.85).combined(with: .opacity))
                        .accessibilityLabel("Remove filter " + chip.name).accessibilityIdentifier("jellyspace-filter-" + chip.id)
                    }
                }
            }.scrollIndicators(.hidden).scrollClipDisabled()
        }
    }
}

/// "86 of 412 films · A to Z".
enum JellyGridCount {
    static func line(shown: Int, all: Int?, type: String?, options: JellyBrowseOptions) -> String {
        let words = switch type {
        case "movies": ("film", "films")
        case "tvshows": ("show", "shows")
        case "music": ("album", "albums")
        default: ("title", "titles")
        }
        let count = if options.filtering, let all, all > shown {
            shown.formatted() + " of " + all.counted(words.0, words.1)
        } else {
            shown.counted(words.0, words.1)
        }
        let labels = options.sort.orderLabels
        let order = switch options.sort {
        case .random: "Random"
        case .name: options.isAscending ? labels.ascending : labels.descending
        default: options.sort.rawValue + ", " + (options.isAscending ? labels.ascending : labels.descending).lowercased()
        }
        return count + " · " + order
    }
}

// MARK: A to Z

/// The letters down the side of a library sorted by name: tap one, or slide along them, to go there.
struct JellyLetterStrip: View {
    static let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ#".map(String.init)
    /// The width a grid leaves for it.
    static let width: CGFloat = 16
    let choose: (String) -> Void
    @State private var touched: String?
    @State private var height: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Self.letters, id: \.self) { letter in
                Text(letter).font(.system(size: 11, weight: .semibold)).foregroundStyle(ThemeStore.accent)
                    .frame(maxHeight: .infinity)
                    .scaleEffect(touched == letter && !reduceMotion ? 1.35 : 1)
            }
        }
        .frame(width: Self.width).frame(maxHeight: 440)
        // A thumb needs more room than the letters take.
        .padding(.leading, 12).contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            guard let letter = Self.letter(at: value.location.y, height: height), letter != touched else { return }
            touched = letter
            choose(letter)
        }.onEnded { _ in touched = nil })
        .overlay(alignment: .topTrailing) {
            // The letter under your thumb, large, beside it.
            if let touched, let place = Self.letters.firstIndex(of: touched) {
                Text(touched).font(.system(size: 28, weight: .bold)).foregroundStyle(HomeStyle.primary)
                    .frame(width: 54, height: 54).glassEffect(.regular, in: Circle())
                    .offset(x: -48, y: height * (CGFloat(place) + 0.5) / CGFloat(Self.letters.count) - 27)
                    .transition(.scale(scale: 0.7, anchor: .trailing).combined(with: .opacity)).allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: touched)
        .haptic(.selection, trigger: touched) { _, now in now != nil }
        .accessibilityElement().accessibilityLabel("Letters").accessibilityIdentifier("jellyspace-letters")
        .accessibilityHint("Swipe up or down to go to a letter").accessibilityAdjustableAction { direction in
            let place = Self.letters.firstIndex(of: spoken) ?? 0
            let next = min(Self.letters.count - 1, max(0, place + (direction == .increment ? 1 : -1)))
            spoken = Self.letters[next]
            choose(spoken)
        }
        .accessibilityValue(spoken)
    }
    @State private var spoken = "A"

    static func letter(at y: CGFloat, height: CGFloat) -> String? {
        guard height > 0 else { return nil }
        return letters[min(letters.count - 1, max(0, Int(y / height * CGFloat(letters.count))))]
    }
    /// The first title at or after a letter, by the name the server sorts it by; nil when what's loaded
    /// stops short of it ("#": the first of all, where numbers and signs are).
    static func first(at letter: String, in items: [JellyfinClient.Item]) -> Int? {
        if letter == "#" { return items.isEmpty ? nil : 0 }
        let wanted = letter.lowercased()
        return items.firstIndex { sortName($0).prefix(1) >= wanted && sortName($0).first?.isLetter == true }
    }
    static func sortName(_ item: JellyfinClient.Item) -> String {
        (item.SortName ?? item.Name ?? "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
    }
}

// MARK: Choosing several

/// Titles chosen in a grid, to mark or favourite together.
struct JellySelectionBar: View {
    let chosen: Set<String>
    let items: [JellyfinClient.Item]
    /// Done: the grid reads itself again.
    let finished: () -> Void
    let close: () -> Void
    @Environment(DiaryStore.self) private var store
    @State private var working = false
    @State private var failure: String?

    private var titles: [JellyfinClient.Item] { items.filter { chosen.contains($0.Id) } }
    var body: some View {
        VStack(spacing: 6) {
            if let failure { Text(failure).font(.footnote).foregroundStyle(.secondary).transition(.opacity) }
            HStack(spacing: 4) {
                Text(chosen.isEmpty ? "Choose titles" : chosen.count.counted("title", "titles")).font(.app(size: 15, weight: .semibold))
                    .foregroundStyle(HomeStyle.primary).contentTransition(.numericText()).lineLimit(1).padding(.leading, 18)
                Spacer(minLength: 8)
                if working { ProgressView().controlSize(.small).padding(.trailing, 8) }
                button("Mark as watched", "checkmark.circle") { mark(true) }
                button("Mark as unwatched", "eye.slash") { mark(false) }
                button("Add to favourites", "heart") { favourite() }
                Button(action: close) { Image(systemName: "xmark").font(.app(size: 15, weight: .bold)).foregroundStyle(HomeStyle.primary).frame(width: 44, height: 50).contentShape(Rectangle()) }
                    .buttonStyle(.springPress).accessibilityLabel("Stop choosing").accessibilityIdentifier("jellyspace-select-done").padding(.trailing, 6)
            }
            .frame(height: 52).glassEffect(.regular.interactive(), in: Capsule())
        }
        .padding(.horizontal, 14).padding(.bottom, 6)
        .animation(.smooth(duration: 0.2), value: chosen.count)
    }
    private func button(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.app(size: 18, weight: .medium)).foregroundStyle(HomeStyle.primary).frame(width: 44, height: 50).contentShape(Rectangle()) }
            .buttonStyle(.springPress).disabled(chosen.isEmpty || working).opacity(chosen.isEmpty ? 0.35 : 1)
            .accessibilityLabel(label).accessibilityIdentifier("jellyspace-select-" + symbol)
    }
    private func mark(_ watched: Bool) {
        // As marking one does: a film goes to the diary too, once Jellyfin has it.
        let toDiary = UserDefaults.standard.object(forKey: JellyPrefs.diaryKey) as? Bool ?? true
        run { client, user, item in
            guard (item.UserData?.Played == true) != watched else { return }
            try await client.setPlayed(item.Id, user: user, watched)
            if toDiary, item.kind == "Movie" { JellyDiary.follow(watched, item, client: client, store: store) }
        }
    }
    private func favourite() { run { client, user, item in try await client.setFavourite(item.Id, user: user, true) } }

    private func run(_ change: @escaping @MainActor (JellyfinClient, String, JellyfinClient.Item) async throws -> Void) {
        let titles = titles
        guard !titles.isEmpty, !working, let client = JellySpace.client else { return }
        working = true; failure = nil
        Task {
            defer { working = false }
            guard let user = await JellyfinUser.id(client) else { failure = "Couldn't reach Jellyfin."; return }
            var missed = 0
            for item in titles { do { try await change(client, user, item) } catch { missed += 1 } }
            JellyIndexStore.changed()
            finished()
            if missed > 0 { failure = "Couldn't change " + missed.counted("title", "titles") + "." } else { close() }
        }
    }
}
