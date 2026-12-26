import SwiftUI
import TwilDiaryCore

/// The titles you put in JellySpace's My List yourself (owner, 25 Dec 2026), newest first. A list of its own, kept
/// on this iPhone for each server: Planned, Favourites and the diary don't change with it, so it takes what
/// you're already watching and your own videos too.
@MainActor @Observable final class JellyMyList {
    static let shared = JellyMyList()
    static let key = "jellyspace.myList"
    /// Ids by server (its place).
    private(set) var lists: [String: [String]]
    /// Every id in any of them, for the posters' menus (an id is one server's own).
    private(set) var all: Set<String>
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let kept = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: [String]].self, from: $0) } ?? [:]
        lists = kept
        all = Set(kept.values.joined())
    }

    /// What goes in the list: a film, show or video itself, an episode's or season's show. (nil: albums, people.)
    static func listed(kind: String, id: String, series: String? = nil) -> String? {
        switch kind {
        case "Movie", "Series", "Video", "MusicVideo": id
        case "Episode", "Season": series
        default: nil
        }
    }
    static func listed(_ item: JellyfinClient.Item) -> String? { listed(kind: item.kind, id: item.Id, series: item.SeriesId) }

    func has(_ id: String) -> Bool { all.contains(id) }
    func ids(on place: String) -> [String] { lists[place] ?? [] }
    /// In or out of the list; whether it's in now.
    @discardableResult func toggle(_ id: String, on place: String) -> Bool {
        var list = lists[place] ?? []
        let adding = !list.contains(id)
        if adding { list.insert(id, at: 0) } else { list.removeAll { $0 == id } }
        lists[place] = list.isEmpty ? nil : list
        all = Set(lists.values.joined())
        if let data = try? JSONEncoder().encode(lists) { defaults.set(data, forKey: Self.key) }
        return adding
    }
    /// A tap: done, felt, and said in the app's own small notice.
    func change(_ id: String, store: DiaryStore) {
        guard let place = JellySpace.client?.place else { return }
        let added = withAnimation(.smooth(duration: 0.25)) { toggle(id, on: place) }
        Haptics.play(.light)
        store.dismissUndo()
        store.undoLabel = added ? "Added to My List" : "Removed from My List"
    }
}

/// My List beside Play on a title's page: + adds it, ✓ says it's in.
struct JellyMyListButton: View {
    let id: String
    let name: String
    @Environment(DiaryStore.self) private var store
    var body: some View {
        let listed = JellyMyList.shared.has(id)
        Button { JellyMyList.shared.change(id, store: store) } label: {
            JellySquareFace(symbol: listed ? "checkmark" : "plus")
        }
        .buttonStyle(.springPress).accessibilityLabel(listed ? "Remove \(name) from My List" : "Add \(name) to My List")
        .accessibilityIdentifier("jellyspace-detail-my-list")
    }
}

/// A square button's face beside Play, as high as it: the trailer, My List.
struct JellySquareFace: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol).font(.app(size: 18, weight: .bold)).foregroundStyle(HomeStyle.primary)
            .contentTransition(.symbolEffect(.replace)).animation(.snappy(duration: 0.25), value: symbol)
            .frame(width: 46, height: 46).background(Color.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
    }
}
