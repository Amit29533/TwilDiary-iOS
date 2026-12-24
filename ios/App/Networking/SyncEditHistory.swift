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
            case .patchTitle: "Update title"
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
    struct Receipt: Identifiable, Codable {
        var id = UUID()
        let tracker: String
        let title: String
        let action: String
        var at = Date.now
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
        receipts = (try? JSONDecoder().decode([Receipt].self, from: Data(contentsOf: receiptFile))) ?? []
    }
    private func saveReceipts() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(receipts).write(to: receiptFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            storageError = "Recent successful edits could not be saved on this device."
        }
    }
    func completed(_ tracker: String, _ title: String, _ action: String) {
        receipts.insert(Receipt(tracker: tracker, title: title, action: action), at: 0)
        if receipts.count > 100 { receipts.removeLast() }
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
    func removeReceipt(_ id: UUID) -> Bool {
        guard receipts.contains(where: { $0.id == id }) else { return false }
        receipts.removeAll { $0.id == id }
        saveReceipts()
        return true
    }
    /// Differences from the last comparisons deleted in Sync Centre. One stays away while it's the same
    /// difference: the comparison finds it again at every sync.
    private(set) var dismissed: [String] = UserDefaults.standard.stringArray(forKey: SyncActivity.dismissedKey) ?? []
    private static let dismissedKey = "syncCentre.dismissed"
    func dismiss(_ difference: String) -> Bool {
        guard !dismissed.contains(difference) else { return false }
        dismissed = Array((dismissed + [difference]).suffix(1_000))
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
