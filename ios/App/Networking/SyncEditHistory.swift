import Foundation
import Observation
import TwilDiaryCore

/// A retry goes back through the original sender with its original identity and receipts.
enum SyncPayload: Codable, Equatable {
    case mirror(SyncOutboxEntry)
    case trakt(TraktDirectStore.PendingWrite)
    case tracker(MainTracker, TrackerPreviewStore.PendingWrite)

    var id: String? {
        switch self {
        case .mirror(let edit): edit.id
        case .trakt(let write): write.id
        case .tracker(_, let write): write.id
        }
    }
    var action: String {
        switch self {
        case .mirror(let edit):
            switch edit.mutation {
            case .markWatch: "Log watch"
            case .restoreWatch: "Restore watch"
            case .revokeWatch: "Remove watch"
            case .trashTitle: "Move to trash"
            case .restoreTitle: "Restore title"
            // What it changed, as the other trackers' own edits say it.
            case .patchTitle(_, _, let status, let score, let clearScore, let favorite, let queued, let notes, _):
                score != nil ? "Update rating" : clearScore ? "Remove rating" : status != nil || queued != nil ? "Update list"
                    : favorite != nil ? "Update favourite" : notes != nil ? "Update note" : "Update title"
            }
        case .trakt(let write): Self.action(write.path)
        case .tracker(_, let write): Self.action(write.path)
        }
    }
    static func action(_ path: String) -> String {
        let item = path.contains("history") ? "watch" : path.contains("rating") ? "rating"
            : path.contains("notes") ? "note" : path.contains("watchlist") ? "watchlist"
            : path.contains("favorite") ? "favourite" : "list"
        return (path.contains("remove") ? "Remove " : "Update ") + item
    }

    @MainActor func title(_ store: DiaryStore) -> String {
        switch self {
        case .mirror(let edit): store.title(edit.mutation.titleId)?.name ?? edit.mutation.titleId
        case .trakt(let write): TrackerPreviewStore.describe(write.body, store: store)
        case .tracker(_, let write): TrackerPreviewStore.describe(write.body, store: store)
        }
    }
}

/// What came of deleting an entry in Sync Centre. `changed`: it isn't the edit you were asked about any
/// more. `unsaved`: the iPhone couldn't save its list without it, so it's still there.
enum SyncDeletion: Equatable {
    case deleted, sending, changed, gone, unsaved
    func notice(_ title: String) -> String? {
        switch self {
        case .deleted, .gone: nil
        case .sending: "\(title) is being sent right now. Try again in a moment."
        case .changed: "\(title) changed in the meantime. Check it and try again."
        case .unsaved: "Couldn’t save this on your iPhone, so nothing was deleted. Check its free space."
        }
    }
}

/// What an edit changed, whichever tracker's name for it was kept ("Update watchlist", "List" and "Update title"
/// were one change to one show).
enum SyncChange: Int, CaseIterable, Hashable {
    case watch, unwatch, rating, unrated, favourite, unfavourite, note, list, trash, restore, other
    init(_ action: String) {
        let action = action.lowercased(), off = action.contains("remove") || action.hasPrefix("un")
        self = action.contains("list") ? .list : action.contains("watch") ? (off ? .unwatch : .watch)
            : action.contains("rating") || action == "rate" || action == "unrate" ? (off ? .unrated : .rating)
            : action.contains("favourite") ? (off ? .unfavourite : .favourite) : action.contains("note") ? .note
            : action.contains("trash") ? .trash : action.contains("restore") ? .restore : .other
    }
    private func words(_ count: Int) -> String {
        switch self {
        case .watch: count > 1 ? "\(count) watches" : "Watched"
        case .unwatch: count > 1 ? "\(count) watches removed" : "Watch removed"
        case .rating: "Rated"
        case .unrated: "Rating removed"
        case .favourite: "Favourite"
        case .unfavourite: "Favourite removed"
        case .note: "Note changed"
        case .list: "List changed"
        case .trash: "Moved to trash"
        case .restore: "Restored"
        case .other: "Updated"
        }
    }
    /// "2 watches", "Watched, rated": each change once, however many trackers it went to.
    static func words(_ sent: [(tracker: String, action: String)]) -> String {
        var times: [SyncChange: [String: Int]] = [:]
        for (tracker, action) in sent { times[SyncChange(action), default: [:]][tracker, default: 0] += 1 }
        // A watch moves the title in the list too, and one tracker's "Update title" is another's rating.
        if times.count > 1 { times[.other] = nil }
        if times[.watch] != nil { times[.list] = nil }
        let all = times.sorted { $0.key.rawValue < $1.key.rawValue }.map { $0.key.words($0.value.values.max() ?? 1) }
        return ([all.first ?? "Updated"] + all.dropFirst().prefix(1).map { $0.prefix(1).lowercased() + $0.dropFirst() }).joined(separator: ", ")
    }
}

struct FailedSyncEdit: Codable, Identifiable, Equatable {
    let id: UUID
    let provider: SyncProviderKind
    let destination: String?
    let payload: SyncPayload
    let title: String
    let reason: String
    let at: Date
    var summary: String { at.diaryTime(date: .abbreviated) + " · " + title + ": " + reason }
}

/// Older installations kept only a display string. Keep those readable, but never
/// reconstruct requests from them. New failures are stored with file protection.
@MainActor @Observable final class SyncActivity {
    static let shared = SyncActivity()
    /// One change to one title, with every tracker it reached (owner, 25 Dec 2026: "a Single show creates 4-5
    /// entries"). Each tracker sends on its own, a minute or two apart.
    struct Receipt: Identifiable, Codable, Equatable {
        struct Sent: Codable, Equatable { let tracker: String; let action: String; let at: Date }
        var id = UUID()
        let title: String
        /// Newest first.
        var sent: [Sent]
        var at: Date { sent.first?.at ?? .distantPast }
        /// Each tracker once, with its newest time.
        var trackers: [Sent] {
            var seen = Set<String>()
            return sent.filter { seen.insert($0.tracker).inserted }
        }
        var words: String { SyncChange.words(sent.map { ($0.tracker, $0.action) }) }

        init(title: String, sent: [Sent]) { self.title = title; self.sent = sent }
        private enum CodingKeys: String, CodingKey { case id, title, sent, tracker, action, at }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(UUID.self, forKey: .id)
            title = try values.decode(String.self, forKey: .title)
            // Up to 25 Dec 2026 each tracker's was an entry of its own.
            sent = try values.decodeIfPresent([Sent].self, forKey: .sent)
                ?? [Sent(tracker: values.decode(String.self, forKey: .tracker), action: values.decode(String.self, forKey: .action), at: values.decode(Date.self, forKey: .at))]
        }
        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(id, forKey: .id); try values.encode(title, forKey: .title); try values.encode(sent, forKey: .sent)
        }
    }
    /// How far apart a title's sends can be and still be one change.
    static let together: TimeInterval = 15 * 60
    /// `list` with this send in it: in the title's own entry when that's from about now, else a new one on top.
    static func adding(_ sent: Receipt.Sent, title: String, to list: [Receipt]) -> [Receipt] {
        var list = list
        if let at = list.firstIndex(where: { $0.title == title && abs($0.at.timeIntervalSince(sent.at)) <= together }) {
            var receipt = list.remove(at: at)
            receipt.sent.insert(sent, at: receipt.sent.firstIndex { $0.at <= sent.at } ?? receipt.sent.count)
            list.insert(receipt, at: list.firstIndex { $0.at <= receipt.at } ?? list.count)
        } else {
            list.insert(Receipt(title: title, sent: [sent]), at: list.firstIndex { $0.at <= sent.at } ?? list.count)
        }
        return Array(list.prefix(100))
    }
    /// Entries kept one per tracker by an earlier version, put together. (The others stay as they are.)
    static func joined(_ saved: [Receipt]) -> [Receipt] {
        var list: [Receipt] = []
        for receipt in saved.reversed() {
            if list.contains(where: { $0.title == receipt.title && abs($0.at.timeIntervalSince(receipt.at)) <= together }) {
                for one in receipt.sent.reversed() { list = adding(one, title: receipt.title, to: list) }
            } else { list.insert(receipt, at: list.firstIndex { $0.at <= receipt.at } ?? list.count) }
        }
        return list
    }
    private(set) var receipts: [Receipt] = []
    private(set) var failed: [FailedSyncEdit]
    private let file: URL
    private var receiptFile: URL { file.appendingPathExtension("receipts") }
    private(set) var storageError: String?
    private var unreadable = false

    func archived(_ provider: SyncProviderKind, id: String?, destination: String?) -> Bool {
        guard let id else { return false }
        return failed.contains { $0.provider == provider && $0.destination == destination && $0.payload.id == id }
    }

    init(file: URL = URL.applicationSupportDirectory.appending(path: "SyncFailedEdits.json")) {
        self.file = file
        failed = []
        if FileManager.default.fileExists(atPath: file.path) {
            do { failed = try JSONDecoder().decode([FailedSyncEdit].self, from: Data(contentsOf: file)) }
            catch {
                unreadable = true
                storageError = "Saved failures could not be read. The recovery file has been preserved."
            }
        }
        receipts = Self.joined((try? JSONDecoder().decode([Receipt].self, from: Data(contentsOf: receiptFile))) ?? [])
    }
    private static let receiptProblem = "Recent successful edits could not be saved on this device."
    private func saveReceipts() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(receipts).write(to: receiptFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // Saved this time: the warning about the last time goes.
            if storageError == Self.receiptProblem { storageError = nil }
        } catch {
            if storageError == nil { storageError = Self.receiptProblem }
        }
    }
    func completed(_ tracker: String, _ title: String, _ action: String, at: Date = .now) {
        completed(tracker, [(title, action)], at: at)
    }
    /// Several taken in one request (a hundred at a time from Simkl), saved once.
    func completed(_ tracker: String, _ edits: [(title: String, action: String)], at: Date = .now) {
        guard !edits.isEmpty else { return }
        var list = receipts
        for edit in edits { list = Self.adding(.init(tracker: tracker, action: edit.action, at: at), title: edit.title, to: list) }
        receipts = list
        saveReceipts()
    }
    @discardableResult func refused(_ provider: SyncProviderKind, _ payload: SyncPayload, reason: String, store: DiaryStore, destination: String?) -> Bool {
        record(FailedSyncEdit(id: UUID(), provider: provider, destination: destination, payload: payload,
                              title: payload.title(store), reason: reason, at: .now))
    }
    @discardableResult func record(_ item: FailedSyncEdit) -> Bool {
        var next = failed
        next.removeAll { $0.provider == item.provider && $0.destination == item.destination && $0.payload.id != nil && $0.payload.id == item.payload.id }
        next.insert(item, at: 0)
        return save(next)
    }
    @discardableResult func remove(_ id: UUID) -> SyncDeletion {
        guard failed.contains(where: { $0.id == id }) else { return .gone }
        return save(failed.filter { $0.id != id }) ? .deleted : .unsaved
    }
    /// A successful edit's line, deleted in Sync Centre.
    func removeReceipt(_ id: UUID) -> Bool { removeReceipts([id]) }
    @discardableResult func removeReceipts(_ ids: Set<UUID>) -> Bool {
        guard receipts.contains(where: { ids.contains($0.id) }) else { return false }
        receipts.removeAll { ids.contains($0.id) }
        saveReceipts()
        return true
    }
    /// Differences from the last comparisons deleted in Sync Centre. One stays away while it's the same
    /// difference: the comparison finds it again at every sync.
    private(set) var dismissed: [String] = UserDefaults.standard.stringArray(forKey: SyncActivity.dismissedKey) ?? []
    private static let dismissedKey = "syncCentre.dismissed"
    func dismiss(_ difference: String) -> Bool { dismiss([difference]) }
    /// Clear all takes them together, however many there are.
    @discardableResult func dismiss(_ differences: [String]) -> Bool {
        let known = Set(dismissed), new = differences.filter { !known.contains($0) }
        guard !new.isEmpty else { return false }
        dismissed = Array(dismissed.suffix(max(0, 1_000 - new.count))) + new
        UserDefaults.standard.set(dismissed, forKey: Self.dismissedKey)
        return true
    }
    func clear(_ provider: SyncProviderKind? = nil) {
        if provider == nil { receipts = []; saveReceipts() }
        _ = save(failed.filter { provider != nil && $0.provider != provider })
    }
    private func save(_ next: [FailedSyncEdit]) -> Bool {
        guard !unreadable else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            failed = next
            storageError = nil
            return true
        } catch {
            storageError = "Changes to failed edits could not be saved on this device."
            return false
        }
    }
}
