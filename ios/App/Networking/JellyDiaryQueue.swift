import Foundation
import Observation

/// A video finished in JellySpace whose diary watch isn't in yet: the item, the time it was
/// finished and a one-way account binding, with a name to show in Sync Centre.
struct JellyFinish: Codable, Equatable, Identifiable, Sendable {
    /// Waiting goes again on its own; the others wait for you.
    enum State: String, Codable, Sendable { case waiting, failed, conflict }
    let item: String
    var owner: String
    let at: Date
    var label: String?
    /// The diary it's for ("Trakt"), to say which account to reconnect.
    var diary: String?
    var length: Double?
    var state: State?
    var reason: String?
    var tries: Int?

    var id: String { "jelly-\(item)-\(owner.prefix(12))-\(Int(at.timeIntervalSince1970))" }
    var needsYou: Bool { state == .failed || state == .conflict }
    /// One viewing reported twice (a retry, or the phone and the TV) is one watch.
    func sameViewing(as other: JellyFinish) -> Bool {
        item == other.item && owner == other.owner
            && abs(at.timeIntervalSince(other.at)) < max(600, max(length ?? 0, other.length ?? 0) * 0.8)
    }
}

/// The diary watches JellySpace still owes, kept across launches until they're in, or you remove them.
@MainActor @Observable final class JellyDiaryQueue {
    static let shared = JellyDiaryQueue()
    private(set) var entries: [JellyFinish] = []
    private(set) var storageError: String?
    /// The entry Sync Centre is retrying.
    var sending: String?
    /// Watches being put in the diary now.
    var active = 0
    @ObservationIgnored private let file: URL
    /// The file is there but couldn't be read (the iPhone is locked): nothing is written over it.
    @ObservationIgnored private var unread = false

    init(file: URL = URL.applicationSupportDirectory.appending(path: "JellyDiaryFinishes.json")) {
        self.file = file
        load()
    }
    func load() {
        guard FileManager.default.fileExists(atPath: file.path) else { unread = false; return }
        guard let data = try? Data(contentsOf: file) else { unread = true; return }
        unread = false
        do {
            let saved = try JSONDecoder().decode([JellyFinish].self, from: data)
            // Those added while it couldn't be read stay.
            entries = saved + entries.filter { entry in !saved.contains { $0.sameViewing(as: entry) } }
            storageError = nil
        } catch {
            // Damaged: set aside, so watches from now on are still kept.
            try? FileManager.default.removeItem(at: file.appendingPathExtension("damaged"))
            try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("damaged"))
            storageError = "Some JellySpace watches couldn’t be read. Check your watch history."
        }
    }
    /// Whether the change is safely on the iPhone.
    @discardableResult private func change(_ edit: (inout [JellyFinish]) -> Void) -> Bool {
        if unread { load() }
        var next = entries
        edit(&next)
        guard next != entries else { return !unread }
        entries = next
        guard !unread else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            storageError = nil
            return true
        } catch {
            storageError = "JellySpace watches couldn’t be saved on this iPhone."
            return false
        }
    }
    /// Adds it, or updates the same viewing already here (its first time stands).
    @discardableResult func keep(_ entry: JellyFinish, state: JellyFinish.State, reason: String, counted: Bool) -> Bool {
        change { entries in
            let index = entries.firstIndex { $0.sameViewing(as: entry) }
            var next = index.map { entries[$0] } ?? entry
            next.label = entry.label ?? next.label
            next.length = entry.length ?? next.length
            next.diary = entry.diary ?? next.diary
            next.state = state; next.reason = reason
            if counted { next.tries = (next.tries ?? 0) + 1 }
            if let index { entries[index] = next } else { entries.append(next) }
        }
    }
    @discardableResult func remove(_ entry: JellyFinish) -> Bool { change { $0.removeAll { $0.sameViewing(as: entry) } } }
    /// Those being put in the diary this moment (by itself, or by Retry).
    @ObservationIgnored private var going: [JellyFinish] = []
    func begin(_ entry: JellyFinish) { going.append(entry) }
    func end(_ entry: JellyFinish) { if let index = going.firstIndex(where: { $0.sameViewing(as: entry) }) { going.remove(at: index) } }
    /// Deleted in Sync Centre. Not one on its way: it was added to the diary all the same, or came back.
    func delete(_ entry: JellyFinish) -> SyncDeletion {
        guard entries.contains(where: { $0.id == entry.id }) else { return .gone }
        guard !going.contains(where: { $0.sameViewing(as: entry) }) else { return .sending }
        let before = entries
        guard change({ $0.removeAll { $0.id == entry.id } }) else { entries = before; return .unsaved }
        return .deleted
    }
    /// Un-marked by hand: nothing is owed for it any more.
    func remove(item: String, owners: [String]) { change { $0.removeAll { $0.item == item && owners.contains($0.owner) } } }
    func clear() {
        entries = []; storageError = nil; unread = false; sending = nil
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: file.appendingPathExtension("damaged"))
    }
}
