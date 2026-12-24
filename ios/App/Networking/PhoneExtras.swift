import Foundation
import Observation
import TwilDiaryCore

/// With no TwilDiary server (Trakt-only, On this phone, or a phone-only MDBList/WeTrakr
/// diary): what the service can't keep, kept on this iPhone instead of the server's record of
/// each title. Tags, Queue, a note's full text (Trakt keeps 500 characters), the statuses the
/// service has no place for (Completed, Paused, a dropped movie), a favourite where the service has
/// no favourites, and the folders Jellyfin holds. They're in the Drive and Files backups too, and
/// with Google Drive connected they sync through a small file in its app folder (with favourite
/// people and the phone's Trash): each change is saved there, and what another iPhone (or a
/// reinstall) saved comes back when the app opens, the newer change winning. Every save reads
/// Drive's copy first, so a freshly installed, empty app never overwrites it.
@MainActor @Observable final class PhoneExtras {
    static let shared = PhoneExtras()

    struct History: Codable, Equatable, Sendable {
        let episodes: [Episode]
        let events: [WatchEvent]
        let locations: [FileLocation]
    }

    struct Entry: Codable, Equatable, Sendable {
        var tags: [String]?
        var queued: Bool?
        var notes: String?
        var status: String?
        var favorite: Bool?
        /// When it last changed (a cleared entry stays, empty, so the clearing syncs too).
        var at: Date?
        /// Keeps a permanently deleted title out of the Library even if a tracker still has it.
        var purged: Bool?
        var archivedHistory: History?
        var isEmpty: Bool { (tags ?? []).isEmpty && queued != true && (notes ?? "").isEmpty && status == nil && favorite == nil }
    }
    /// What a backup carries for the phone: these, favourite people, the phone's Trash and the app's
    /// settings.
    struct Backup: Codable, Sendable {
        var entries: [String: Entry]
        var locations: [FileLocation]
        var favourites: [Favourite]?
        var trash: [MediaTitle]?
        var settings: Data?
    }
    private struct Saved: Codable {
        var entries: [String: Entry]
        var locations: [FileLocation]
        /// When each whole list last changed here (for Drive sync).
        var changed: [String: Date]?
    }
    /// The file on Google Drive: these plus favourite people and the phone's Trash.
    struct DriveCopy: Codable, Sendable {
        var entries: [String: Entry]
        var locations: [FileLocation]
        var favourites: [Favourite]
        var trash: [MediaTitle]
        var changed: [String: Date]
        var parents: [String]?
        var priorLists: PriorLists?
    }
    struct PriorLists: Codable, Sendable {
        var locations: [FileLocation]
        var favourites: [Favourite]
        var trash: [MediaTitle]
    }
    static let driveName = "twildiary_phone_v1.json"
    enum Part: String { case locations, favourites, trash }

    /// By title key ("tv:1399", "movie:603").
    private(set) var entries: [String: Entry]
    private(set) var locations: [FileLocation]
    private var changed: [String: Date]
    nonisolated private static let file = URL.applicationSupportDirectory.appending(path: "Local/extras.json")

    private init() {
        let saved = BackgroundFiles.load(Saved.self, from: Self.file)
        entries = saved?.entries ?? [:]; locations = saved?.locations ?? []; changed = saved?.changed ?? [:]
        guard !BackgroundFiles.isUnread(Self.file) else { return }
        noteCopies(saved != nil)
    }
    private func noteCopies(_ saved: Bool) {
        // Decided once: a phone already in step with a copy counts as merged with it, a fresh install not.
        let defaults = UserDefaults.standard
        for (copy, inUse) in [(Copy.drive, GoogleDrive.connected), (Copy.server, ExtrasStorage.server)] where defaults.object(forKey: copy.key) == nil {
            defaults.set(saved && inUse, forKey: copy.key)
        }
    }
    /// Read again when it couldn't be as the app started (the iPhone hadn't been unlocked yet). What came
    /// in meanwhile stays where it's newer. True when it was read now.
    @discardableResult func reloadIfUnread() -> Bool {
        guard BackgroundFiles.isUnread(Self.file) else { return false }
        let saved = BackgroundFiles.load(Saved.self, from: Self.file, unlocked: true)
        noteCopies(saved != nil)
        guard let saved else { return false }
        entries = saved.entries.merging(entries) { ($1.at ?? .distantPast) > ($0.at ?? .distantPast) ? $1 : $0 }
        if changed[Part.locations.rawValue] ?? .distantPast <= saved.changed?[Part.locations.rawValue] ?? .distantPast { locations = saved.locations }
        changed = (saved.changed ?? [:]).merging(changed) { max($0, $1) }
        return true
    }
    /// Where a copy of these is kept, and whether this install has merged with it yet (see merge).
    enum Copy: String {
        case drive, server
        fileprivate var key: String { "extras.merged." + rawValue }
    }
    func hasMerged(_ copy: Copy) -> Bool { UserDefaults.standard.bool(forKey: copy.key) }
    func setMerged(_ copy: Copy) { UserDefaults.standard.set(true, forKey: copy.key) }
    private func save(push: Bool = true) {
        BackgroundFiles.save(Saved(entries: entries, locations: locations, changed: changed), to: Self.file)
        if push { scheduleSync() }
    }
    private func scheduleSync() { PhoneDriveSync.soon(); PhoneServerSync.shared.soon() }
    /// Favourite people or the phone's Trash changed (sent to Drive in a moment).
    func touch(_ part: Part) { changed[part.rawValue] = .now; save() }

    nonisolated static func key(_ title: MediaTitle) -> String {
        title.tmdbId.map { (title.isSeries ? "tv:" : "movie:") + String($0) } ?? title.id
    }

    func isPurged(_ title: MediaTitle) -> Bool { entries[Self.key(title)]?.purged == true }

    func archive(_ title: MediaTitle, scope: Workspace) throws {
        let snapshot = try scope.validatingIdentities()
        guard snapshot.titles.first?.id == title.id else { throw APIError.message("Reload this title before moving it to Trash.") }
        var next = entries
        let key = Self.key(title)
        var entry = next[key] ?? Entry()
        entry.archivedHistory = History(episodes: snapshot.episodes, events: snapshot.activeEvents, locations: snapshot.locations)
        entry.at = .now
        next[key] = entry
        try persist(next, changed: changed)
    }

    func finishRestore(_ title: MediaTitle) throws {
        let key = Self.key(title)
        guard var entry = entries[key], let history = entry.archivedHistory else { return }
        var next = entries
        entry.archivedHistory = nil
        entry.at = .now
        next[key] = entry
        var ids = Set(locations.map(\.id))
        let restored = locations + history.locations.filter { ids.insert($0.id).inserted }
        var parts = changed
        if restored != locations { parts[Part.locations.rawValue] = .now }
        try persist(next, changed: parts, folders: restored)
    }

    /// Replace any local diary fields with a marker before removing the restorable Trash row.
    func recordPurge(_ titles: [MediaTitle]) throws {
        let now = Date.now
        var updated = entries
        for title in titles { updated[Self.key(title)] = Entry(at: now, purged: true) }
        var updatedParts = changed
        updatedParts[Part.trash.rawValue] = now
        let removed = Set(titles.flatMap { [$0.id, Self.key($0)] })
        let folders = locations.filter { !removed.contains($0.titleId) }
        if folders != locations { updatedParts[Part.locations.rawValue] = now }
        try persist(updated, changed: updatedParts, folders: folders)
    }

    /// An explicit Add is allowed to bring a permanently deleted title back.
    func clearPurgeForAdd(_ title: MediaTitle) throws {
        let key = Self.key(title)
        guard entries[key]?.purged == true else { return }
        var updated = entries
        updated[key] = Entry(at: .now, purged: false)
        try persist(updated, changed: changed)
    }

    private func persist(_ updated: [String: Entry], changed parts: [String: Date], folders: [FileLocation]? = nil) throws {
        let locations = folders ?? self.locations
        try BackgroundFiles.saveImmediately(Saved(entries: updated, locations: locations, changed: parts), to: Self.file)
        self.locations = locations
        entries = updated
        changed = parts
        scheduleSync()
    }

    /// Saves an edit's extras: "tags", "queued", "notes", "status" (nil: the service keeps it now)
    /// and "favorite". Only the keys given change.
    func update(_ title: MediaTitle, _ values: [String: Any]) throws {
        let key = Self.key(title)
        var entry = entries[key] ?? Entry()
        guard entry.purged != true else { return }
        if let tags = values["tags"] as? [String] { entry.tags = tags.isEmpty ? nil : tags }
        if let queued = values["queued"] as? Bool { entry.queued = queued ? true : nil }
        if values.keys.contains("notes") {
            let text = (values["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            entry.notes = text.isEmpty ? nil : text
        }
        if values.keys.contains("status") { entry.status = values["status"] as? String }
        if let favourite = values["favorite"] as? Bool { entry.favorite = favourite }
        entry.at = .now
        var next = entries
        next[key] = entry
        try persist(next, changed: changed)
    }
    /// The folders a Jellyfin "Sync now" found replace the previous ones.
    func setJellyfin(_ found: [FileLocation]) {
        locations = locations.filter { $0.deviceId != "jellyfin" } + found
        changed[Part.locations.rawValue] = .now
        save()
    }
    func forget() {
        entries = [:]; locations = []; changed = [:]; BackgroundFiles.cancel(Self.file); try? FileManager.default.removeItem(at: Self.file)
        for copy in [Copy.drive, .server] { UserDefaults.standard.set(false, forKey: copy.key) }
    }

    var backup: Backup {
        Backup(entries: entries, locations: locations, favourites: FavouritesStore.shared.items, trash: PhoneTrash.shared.titles,
               settings: SettingsBackup.data())
    }
    /// A backup's phone extras come back, merging (what's on the phone now wins). An older backup
    /// (or your server's) carries them on its titles instead: tags, Queue, long notes and statuses.
    func restore(_ backup: Backup?, archive: DiaryExport) throws {
        var merged = entries
        for (key, entry) in backup?.entries ?? [:] where merged[key] == nil { merged[key] = entry }
        var keyForID: [String: String] = [:]
        for title in archive.titles where title.deletedAt == nil {
            let key = Self.key(title)
            keyForID[title.id] = key
            guard merged[key] == nil else { continue }
            var entry = Entry()
            if let tags = title.tags, !tags.isEmpty { entry.tags = tags }
            if title.queued == true { entry.queued = true }
            if title.notes.count > 500 { entry.notes = title.notes }
            if ["completed", "paused", "on_hold"].contains(title.status) || (!title.isSeries && title.status == "dropped") { entry.status = title.status }
            if !entry.isEmpty { entry.at = .now; merged[key] = entry }
        }
        // Each location once by its id: a backup carries the phone's copy and the archive's, with the same
        // id, and both were added (a diary with two of one location breaks its own integrity rule). The
        // phone's copy wins: it's already filed under the phone's key for its title. A duplicate an
        // earlier restore left is dropped too.
        let fromArchive = archive.locations.compactMap { location in keyForID[location.titleId].map { location.moved(to: $0) } }
        var seen = Set<String>()
        let unique = (locations + (backup?.locations ?? []) + fromArchive).filter { seen.insert($0.id).inserted }
        var parts = changed
        if unique != locations { parts[Part.locations.rawValue] = .now }
        try persist(merged, changed: parts, folders: unique)
        if let favourites = backup?.favourites { FavouritesStore.shared.merge(favourites) }
        if let trash = backup?.trash { PhoneTrash.shared.merge(trash) }
        SettingsBackup.restore(backup?.settings)
    }

    /// The extras as the record TraktDiary.build lays the service's diary over (in place of the
    /// server's): one title per key the service has, with its tags, Queue, note, status and
    /// favourite, and the Jellyfin folders. Also a title the service has nothing for whose status
    /// you set here (Watching, Completed or Dropped for an unwatched movie: MDBList holds none of
    /// them, so the title left the watchlist and vanished, "Title unavailable", 2026-11-16), when
    /// the phone knows its details and it isn't in the phone's Trash (trashing empties the service).
    nonisolated static func workspace(_ entries: [String: Entry], locations: [FileLocation], library: TraktLibrary, catalog: [String: MediaTitle],
                                      trashed: Set<String> = []) -> Workspace {
        guard !entries.isEmpty || !locations.isEmpty else { return Workspace() }
        var refs: [String: TraktTitleRef] = [:]
        for ref in library.plays.map(\.title) + library.ratings.map(\.title) + library.watchlist.map(\.title)
            + library.favorites.map(\.title) + library.dropped.map(\.title) {
            if let key = ref.diaryKey, refs[key] == nil { refs[key] = ref }
        }
        var titles: [MediaTitle] = []
        for (key, entry) in entries.sorted(by: { $0.key < $1.key }) {
            guard !entry.isEmpty, entry.purged != true, !trashed.contains(key) else { continue }
            var title: MediaTitle
            if let ref = refs[key], let tmdb = ref.tmdbId {
                title = catalog[key] ?? MediaTitle.imported(id: key, name: ref.name, series: ref.kind != .movie, year: ref.year, tmdbId: tmdb,
                                                            status: "planned", score: nil, createdAt: "")
            } else if entry.status != nil, let known = catalog[key], known.tmdbId != nil {
                title = known
            } else { continue }
            title.tags = entry.tags ?? []
            title.queued = entry.queued ?? false
            title.notes = entry.notes ?? ""
            title.status = entry.status ?? "planned"
            title.favorite = entry.favorite ?? false
            titles.append(title)
        }
        return Workspace(titles: titles, locations: locations)
    }
}

// MARK: Google Drive sync

extension PhoneExtras {
    var driveCopy: DriveCopy {
        DriveCopy(entries: entries, locations: locations, favourites: FavouritesStore.shared.items, trash: PhoneTrash.shared.titles, changed: changed)
    }
    /// On a rejected conditional write, keep additions from both writers and respect
    /// deletions relative to the version they originally read.
    nonisolated static func reconcile<Row: Identifiable & Equatable>(_ prior: [Row], local: [Row], remote: [Row]) -> [Row] {
        let original = Set(prior.map(\.id))
        let incoming = Set(remote.map(\.id))
        var kept = local.filter { !original.contains($0.id) || incoming.contains($0.id) }
        var known = Set(kept.map(\.id))
        kept += remote.filter { !original.contains($0.id) && known.insert($0.id).inserted }
        return kept
    }

    /// Coalesce sibling uploads before applying the result to this phone. Applying them
    /// one at a time can let the phone's timestamp hide one of the two branches.
    static func combinedVersions(_ copies: [DriveCopy], now: Date) -> DriveCopy? {
        guard var joined = copies.first else { return nil }
        for remote in copies.dropFirst() {
            for (key, entry) in remote.entries where joined.entries[key] == nil || (entry.at ?? .distantPast) > (joined.entries[key]?.at ?? .distantPast) {
                joined.entries[key] = entry
            }
            let prior = remote.priorLists
            joined.locations = reconcile(prior?.locations ?? [], local: joined.locations, remote: remote.locations)
            joined.favourites = reconcile(prior?.favourites ?? [], local: joined.favourites, remote: remote.favourites)
            joined.trash = reconcile(prior?.trash ?? [], local: joined.trash, remote: remote.trash)
            for name in ["favourites", "trash", "locations"] {
                let newest = max(joined.changed[name] ?? .distantPast, remote.changed[name] ?? .distantPast)
                joined.changed[name] = max(now, newest.addingTimeInterval(0.001))
            }
        }
        return joined
    }

    func mergeListEdits(since base: DriveCopy, remote: DriveCopy) {
        func advance(_ part: Part) {
            changed[part.rawValue] = max(Date.now, (remote.changed[part.rawValue] ?? .distantPast).addingTimeInterval(0.001))
        }
        let mine = driveCopy
        if mine.favourites != base.favourites, remote.favourites != base.favourites {
            FavouritesStore.shared.replace(Self.reconcile(base.favourites, local: mine.favourites, remote: remote.favourites))
            advance(.favourites)
        }
        if mine.trash != base.trash, remote.trash != base.trash {
            PhoneTrash.shared.replace(Self.reconcile(base.trash, local: mine.trash, remote: remote.trash))
            advance(.trash)
        }
        if mine.locations != base.locations, remote.locations != base.locations {
            locations = Self.reconcile(base.locations, local: mine.locations, remote: remote.locations)
            advance(.locations)
        }
        save(push: false)
    }

    /// Merges Drive's copy into the phone's: each title's extras by the newer change, and each
    /// whole list (Jellyfin folders, favourite people, Trash) by when it last changed. Returns
    /// whether the phone's copy changed, and whether Drive's is missing the phone's newer changes.
    /// `first`: this install hasn't merged with that copy before. Favourite people and Trash then join
    /// one by one: by the newer list, a single favourite added before the copy had come back after a
    /// reinstall replaced everything kept there.
    func merge(_ remote: DriveCopy, first: Bool = false) -> (local: Bool, remote: Bool) {
        var localChanged = false, remoteBehind = false
        var merged = entries
        for key in Set(entries.keys).union(remote.entries.keys) {
            let mine = entries[key], theirs = remote.entries[key]
            guard mine != theirs else { continue }
            let mineAt = mine?.at ?? .distantPast, theirsAt = theirs?.at ?? .distantPast
            if let theirs, theirsAt >= mineAt { merged[key] = theirs; localChanged = true } else { remoteBehind = true }
        }
        // Trash uses the merged per-title deletion markers when it accepts a remote copy.
        if localChanged { entries = merged }
        func newer(_ part: Part) -> Bool? {
            let mine = changed[part.rawValue] ?? .distantPast, theirs = remote.changed[part.rawValue] ?? .distantPast
            return theirs > mine ? true : mine > theirs ? false : nil
        }
        switch newer(.locations) { case true?: locations = remote.locations; localChanged = true; case false?: remoteBehind = true; case nil: break }
        if first {
            let people = Self.joined(FavouritesStore.shared.items, remote.favourites, key: \.id).sorted { $0.savedAt > $1.savedAt }
            if people.count > FavouritesStore.shared.items.count { FavouritesStore.shared.replace(people); localChanged = true }
            let trash = Self.joined(PhoneTrash.shared.titles, remote.trash, key: Self.key)
            if trash.count > PhoneTrash.shared.titles.count { PhoneTrash.shared.replace(trash); localChanged = true }
            // What the copy lacks goes to it, as the newest, so other phones take the joined list too.
            for (part, missing) in [(Part.favourites, people.count > remote.favourites.count), (.trash, trash.count > remote.trash.count)] where missing {
                changed[part.rawValue] = .now
                remoteBehind = true
            }
        } else {
            switch newer(.favourites) { case true?: FavouritesStore.shared.replace(remote.favourites); localChanged = true; case false?: remoteBehind = true; case nil: break }
            switch newer(.trash) { case true?: PhoneTrash.shared.replace(remote.trash); localChanged = true; case false?: remoteBehind = true; case nil: break }
        }
        for (part, date) in remote.changed where date > (changed[part] ?? .distantPast) { changed[part] = date }
        if localChanged || first { save(push: false) }
        return (localChanged, remoteBehind)
    }
    /// The phone's own, then what only the copy has.
    nonisolated static func joined<Item>(_ mine: [Item], _ theirs: [Item], key: (Item) -> String) -> [Item] {
        var seen = Set(mine.map(key))
        return mine + theirs.filter { seen.insert(key($0)).inserted }
    }
}

/// Keeps the phone's extras in step with the copy on Google Drive.
@MainActor enum PhoneDriveSync {
    private static var pending: Task<Void, Never>?
    private static var lastPull: Date?
    private static var running = false
    /// Drive's copy was read and merged since the app opened.
    private(set) static var synced = false
    /// Saves to Drive a few seconds after the last change (a run of edits goes once).
    static func soon() {
        guard GoogleDrive.connected, ExtrasStorage.drive else { return }
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            _ = try? await run()
        }
    }
    /// Reads Drive's copy, merges it into the phone's, and saves the result back when Drive's was
    /// missing something. Reading first means a new, empty install never overwrites Drive's copy.
    /// Returns whether the phone's copy changed. Quietly does nothing without Drive.
    @discardableResult static func run() async throws -> Bool {
        guard GoogleDrive.connected, ExtrasStorage.drive else { throw APIError.message("Enable Drive extras sync first.") }
        guard !running else { throw APIError.message("A Drive sync is already running.") }
        running = true; defer { running = false }
        let extras = PhoneExtras.shared
        var changedHere = false
        synced = false
        for attempt in 0..<3 {
            try Task.checkCancellation()
            let files = try await GoogleDrive.versions(PhoneExtras.driveName)
            var copies: [(file: GoogleDrive.File, copy: PhoneExtras.DriveCopy)] = []
            do {
                for file in files {
                    let data = try await GoogleDrive.get(file)
                    copies.append((file, try JSONDecoder().decode(PhoneExtras.DriveCopy.self, from: data)))
                }
            } catch {
                // A concurrent publisher may have retired a file between list and download.
                if attempt < 2, !Task.isCancelled { continue }
                throw error
            }
            let superseded = Set(copies.flatMap { $0.copy.parents ?? [] })
            let current = copies.filter { !superseded.contains($0.file.id) }
            guard files.isEmpty || !current.isEmpty else { throw APIError.message("Drive versions could not be reconciled.") }
            var publish = current.count != 1
            if current.isEmpty, extras.driveCopy.entries.isEmpty, extras.driveCopy.locations.isEmpty,
               FavouritesStore.shared.items.isEmpty, PhoneTrash.shared.titles.isEmpty {
                synced = true
                return changedHere
            }
            if let remote = PhoneExtras.combinedVersions(current.map({ $0.copy }), now: .now) {
                let result = extras.merge(remote, first: !extras.hasMerged(.drive))
                changedHere = changedHere || result.local
                publish = publish || result.remote
            }
            if publish {
                var snapshot = extras.driveCopy
                snapshot.parents = files.map(\.id)
                if current.count == 1, let base = current.first?.copy {
                    snapshot.priorLists = PhoneExtras.PriorLists(locations: base.locations, favourites: base.favourites, trash: base.trash)
                }
                try await GoogleDrive.publishExtras(try JSONEncoder().encode(snapshot), replacing: files)
                if try await GoogleDrive.versions(PhoneExtras.driveName).count > 1 { continue }
            }
            lastPull = .now
            extras.setMerged(.drive)
            synced = true
            return changedHere
        }
        throw APIError.message("Drive changed during sync. Your copies are kept. Try again shortly.")
    }
    /// When the app opens (at most once a minute) and right after Drive connects: Drive's newer
    /// changes come in, the phone's go out, and the diary shows them.
    static func pullIfDue(store: DiaryStore, force: Bool = false) async {
        guard store.phoneOnly else { return }
        GoogleDrive.reconnectAfterReinstall()
        guard GoogleDrive.connected, force || Date.now.timeIntervalSince(lastPull ?? .distantPast) > 60 else { return }
        if (try? await run()) == true { store.applyDiarySource() }
    }
}

extension FavouritesStore {
    /// A backup's favourites join the phone's (the phone's own stay as they are).
    func merge(_ restored: [Favourite]) {
        let have = Set(items.map(\.id))
        replace((items + restored.filter { !have.contains($0.id) }).sorted { $0.savedAt > $1.savedAt })
        PhoneExtras.shared.touch(.favourites)
    }
}

extension PhoneTrash {
    /// A backup's Trash joins the phone's.
    func merge(_ restored: [MediaTitle]) {
        let have = Set(titles.map(\.id))
        replace(titles + restored.filter { !have.contains($0.id) })
        PhoneExtras.shared.touch(.trash)
    }
}
