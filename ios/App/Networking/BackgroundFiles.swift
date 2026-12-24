import Foundation
import os
import UIKit

/// Saves the phone's copies (a service library, the TMDB catalog) away from the main thread: the
/// value is encoded and written in the background, a moment later, and a newer save of the same
/// file replaces one still waiting, so a run of edits writes once. Nothing on screen waits for it.
@MainActor enum BackgroundFiles {
    private static var writers: [URL: OSAllocatedUnfairLock<Int>] = [:]
    /// The newest save of each file, still under way (for `finish`).
    private static var inFlight: [URL: Task<Void, Never>] = [:]
    /// Files that are there but couldn't be read (iOS started the app before the iPhone was unlocked):
    /// nothing is saved over them until they've been read.
    private static var unread: Set<URL> = []
    static func isUnread(_ url: URL) -> Bool { unread.contains(url) }

    /// What a file holds; nil when there's none, or it can't be read. Trash, tags and notes, and the
    /// downloads took that for empty, and their next save replaced what was there with nothing. A damaged
    /// one is set aside first. `unlocked`: the app is open, so one that still can't be read is damaged.
    static func load<Value: Decodable>(_ type: Value.Type, from url: URL, unlocked: Bool = false) -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { unread.remove(url); return nil }
        let data = try? Data(contentsOf: url)
        if data == nil, !unlocked { unread.insert(url); return nil }
        unread.remove(url)
        if let data, let value = try? JSONDecoder().decode(type, from: data) { return value }
        let aside = url.appendingPathExtension("damaged")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: url, to: aside)
        return nil
    }

    /// `delay`: how long a run of edits is gathered before one write (none for a file that is the only
    /// copy of what it holds). `failed` hears of a write that didn't happen.
    static func save<Value: Encodable & Sendable>(_ value: Value, to url: URL, protected: Bool = false, excludeFolderFromBackup: Bool = false,
                                                  delay: Duration = .milliseconds(300), failed: (@MainActor @Sendable (Error) -> Void)? = nil) {
        guard !unread.contains(url) else { failed?(CocoaError(.fileReadNoPermission)); return }
        let writer = writer(for: url)
        let ticket = writer.withLock { revision in
            revision += 1
            return revision
        }
        inFlight[url] = Task.detached(priority: delay == .zero ? .userInitiated : .utility) {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard writer.withLock({ $0 == ticket }) else { return }
            do {
                // Written beside the file first, outside the lock; only the swap into place happens
                // under it (a save from the main thread no longer waits for a disk write here).
                let data = try JSONEncoder().encode(value)
                let staged = try stage(data, for: url, protected: protected)
                do {
                    try writer.withLock { revision in
                        guard revision == ticket else { try? FileManager.default.removeItem(at: staged); return }
                        try commit(staged, to: url, excludeFolderFromBackup: excludeFolderFromBackup)
                    }
                } catch {
                    try? FileManager.default.removeItem(at: staged)
                    throw error
                }
            } catch {
                // The copy on screen stays; the next save writes it again.
                if let failed { await MainActor.run { failed(error) } }
            }
        }
    }
    /// Every save still waiting or under way, finished: one asked for meanwhile too (it was forgotten, and
    /// iOS could suspend the app with the newest edit unwritten).
    static func finish() async {
        while let (url, task) = inFlight.first {
            await task.value
            if inFlight[url] == task { inFlight[url] = nil }
        }
    }
    /// The app went to the background: the saves still waiting are written before iOS suspends it (with
    /// the time iOS gives for that), so an edit made just before isn't lost if the app is then closed.
    static func finishInBackground() {
        guard !inFlight.isEmpty else { return }
        let time = BackgroundTime()
        time.id = UIApplication.shared.beginBackgroundTask(withName: "Saving") {
            MainActor.assumeIsolated { time.end() }
        }
        Task {
            await finish()
            time.end()
        }
    }
    /// Commits a deletion before reporting success and prevents older saves replacing it.
    static func saveImmediately<Value: Encodable>(_ value: Value, to url: URL, protected: Bool = false) throws {
        guard !unread.contains(url) else { throw CocoaError(.fileReadNoPermission) }
        let data = try JSONEncoder().encode(value)
        try writer(for: url).withLock { revision in
            try write(data, to: url, protected: protected)
            if protected {
                var folder = url.deletingLastPathComponent()
                var values = URLResourceValues()
                values.isExcludedFromBackup = false
                try? folder.setResourceValues(values)
            }
            revision += 1
        }
    }
    private static func writer(for url: URL) -> OSAllocatedUnfairLock<Int> {
        if let writer = writers[url] { return writer }
        let writer = OSAllocatedUnfairLock(initialState: 0)
        writers[url] = writer
        return writer
    }
    /// The new contents in a hidden file beside the target, ready to be swapped in.
    private nonisolated static func stage(_ data: Data, for url: URL, protected: Bool) throws -> URL {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = folder.appending(path: "." + url.lastPathComponent + "." + UUID().uuidString + ".tmp")
        try data.write(to: staged, options: protected ? [protection] : [])
        return staged
    }
    /// The staged file takes the target's place in one step.
    private nonisolated static func commit(_ staged: URL, to url: URL, excludeFolderFromBackup: Bool) throws {
        if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: staged) }
        else { try FileManager.default.moveItem(at: staged, to: url) }
        if excludeFolderFromBackup {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = url.deletingLastPathComponent()
            try target.setResourceValues(values)
        }
    }
    private nonisolated static func write(_ data: Data, to url: URL, protected: Bool = false, excludeFolderFromBackup: Bool = false) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: url, options: protected ? [.atomic, protection] : [.atomic])
        if excludeFolderFromBackup {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = folder
            try target.setResourceValues(values)
        }
    }
    /// How `protected` files are kept: encrypted until the phone is first unlocked after it's turned on.
    /// They were hidden whenever it was locked, which is when iOS starts the app to sync: the diary was
    /// empty then, its new-episode alerts were taken off, and what was read couldn't be saved.
    private nonisolated static let protection = Data.WritingOptions.completeFileProtectionUntilFirstUserAuthentication
    /// A file an older build hid from a locked phone, opened up the first time it's read.
    nonisolated static func openWhenLocked(_ url: URL) {
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
    }
    /// Drops a save still waiting (sign-out deletes the file; it mustn't come back).
    static func cancel(_ url: URL) {
        if let writer = writers[url] { writer.withLock { $0 += 1 } }
    }
    @MainActor private final class BackgroundTime {
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
    /// Cancels every waiting save under a folder.
    static func cancel(folder: URL) {
        let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        for url in writers.keys where url.path.hasPrefix(prefix) { cancel(url) }
    }
}
