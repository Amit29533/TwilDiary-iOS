import Foundation
import AuthenticationServices
import CryptoKit
import SwiftUI
import TwilDiaryCore

/// Backups in your own Google Drive, as Cinopsys keeps them: one file in the app's hidden Drive
/// folder (`drive.appdata` lets TwilDiary see only its own folder, never your other files).
/// Signing in is Google's page in Apple's sheet with PKCE and TwilDiary's iOS client ID (no
/// secret); the refresh token is kept in the Keychain. Works with no TwilDiary server.
@MainActor enum GoogleDrive {
    static let fileName = "twildiary_backup_v1.json.zlib"
    private static let scope = "https://www.googleapis.com/auth/drive.appdata"
    private static let refreshAccount = "google.drive.refresh"
    static let connectedKey = "googleDrive.connected", lastKey = "googleDrive.last", attemptKey = "googleDrive.attempt", heldKey = "googleDrive.held"
    /// Why the automatic backup leaves the one in Drive as it is.
    enum Hold: String { case notChosen, newer, smaller, failed
        /// Under Google Drive in Sync & backup.
        var line: String {
            switch self {
            case .notChosen: "Not backing up yet. Restore the backup in Drive, or back up now."
            case .newer: "Paused. Drive has a newer backup: restore it, or back up now."
            case .smaller: "Paused. This diary is much smaller than the backup in Drive."
            case .failed: "The last backup didn’t finish. It’s tried again later."
            }
        }
    }
    private static func hold(_ reason: Hold?) { UserDefaults.standard.set(reason?.rawValue, forKey: heldKey) }
    /// An automatic backup never replaces one from before this iPhone was connected, another iPhone's
    /// newer one, or one more than twice its size (after a reinstall, or a read that came back short, the
    /// diary may not be all here). It stopped for good without a word, even once the backup was restored.
    nonisolated static func held(_ size: Int, last: Date?, there: Int?, modified: Date?) -> Hold? {
        guard let last else { return .notChosen }
        // Drive's clock and the iPhone's can differ a little.
        guard let modified, modified <= last.addingTimeInterval(120) else { return .newer }
        guard let there, size * 2 >= there else { return .smaller }
        return nil
    }
    private static var access: (token: String, until: Date)?

    static var clientID: String? {
        guard let value = (Bundle.main.object(forInfoDictionaryKey: "TwilDiaryGoogleClientID") as? String)?.trimmingCharacters(in: .whitespaces),
              value.hasSuffix(".apps.googleusercontent.com") else { return nil }
        return value
    }
    /// Google's iOS clients return to the reversed client ID.
    static var callbackScheme: String? {
        clientID.map { "com.googleusercontent.apps." + $0.replacingOccurrences(of: ".apps.googleusercontent.com", with: "") }
    }
    static var redirect: String? { callbackScheme.map { $0 + ":/oauthredirect" } }
    static var connected: Bool { UserDefaults.standard.bool(forKey: connectedKey) }
    /// After the app is deleted and installed again its settings are gone, but the Keychain keeps
    /// the Google sign-in: Drive counts as connected again, so the phone's extras and backups
    /// come back without connecting it by hand.
    static func reconnectAfterReinstall() {
        guard !connected, clientID != nil,
              let refresh = try? KeychainProviderSecretStore().readSecret(for: refreshAccount), !refresh.isEmpty else { return }
        UserDefaults.standard.set(true, forKey: connectedKey)
    }
    static var last: Date? {
        let stamp = UserDefaults.standard.double(forKey: lastKey)
        return stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }

    // MARK: Sign-in

    static func signIn(using session: WebAuthenticationSession) async throws -> Bool {
        guard let clientID, let scheme = callbackScheme, let redirect else { throw APIError.message("TwilDiary’s Google app isn’t set up in this build.") }
        let verifier = base64URL(Data((0..<64).map { _ in UInt8.random(in: .min ... .max) }))
        let state = base64URL(Data((0..<24).map { _ in UInt8.random(in: .min ... .max) }))
        var page = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        page.queryItems = [
            URLQueryItem(name: "client_id", value: clientID), URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))),
            URLQueryItem(name: "code_challenge_method", value: "S256"), URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "prompt", value: "consent")
        ]
        let callback: URL
        do { callback = try await session.authenticate(using: page.url!, callbackURLScheme: scheme) }
        catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin { return false }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else { throw APIError.message("This Google sign-in doesn’t match the one TwilDiary started. Try again.") }
        if let error = value("error") { throw APIError.message(error == "access_denied" ? "Google access was declined." : "Google refused the sign-in (\(error)).") }
        guard let code = value("code") else { throw APIError.message("Google didn’t return a sign-in code.") }
        let reply = try await token(["client_id": clientID, "code": code, "code_verifier": verifier, "grant_type": "authorization_code", "redirect_uri": redirect])
        guard let refresh = reply.refresh else { throw APIError.message("Google didn’t allow TwilDiary to stay signed in. Try again.") }
        guard KeychainProviderSecretStore().writeSecret(refresh, for: refreshAccount) else { throw APIError.message("The Google sign-in couldn’t be saved securely.") }
        UserDefaults.standard.removeObject(forKey: lastKey)
        hold(nil)
        access = (reply.access, reply.until)
        UserDefaults.standard.set(true, forKey: connectedKey)
        return true
    }
    /// Signs out (and Google forgets TwilDiary's access); `deleteBackup` removes every Drive copy first.
    /// One that can't be found or deleted (offline, Google refusing) stops it with the connection kept, so
    /// it can be tried again: it used to sign out anyway and say the backup was deleted, leaving it in
    /// Drive with no way back to it from the app. One already gone counts as deleted.
    static func signOut(deleteBackup: Bool) async throws {
        if deleteBackup {
            let files = try await ownFiles()
            var failed = 0
            for id in files {
                do { _ = try await call("DELETE", "https://www.googleapis.com/drive/v3/files/" + id) } catch { failed += 1 }
            }
            if failed == 0, !(try await ownFiles()).isEmpty {
                throw APIError.message("Some files are still in Drive. Drive is still connected so you can try again.")
            }
            if failed > 0 {
                throw APIError.message((failed == files.count ? "The backup couldn’t be deleted" : "Part of the backup couldn’t be deleted")
                                       + " from Google Drive. Drive is still connected, so you can try again.")
            }
        }
        if let refresh = try? KeychainProviderSecretStore().readSecret(for: refreshAccount) {
            var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = ProviderDeviceSignIn.form([("token", refresh)])
            _ = try? await URLSession.shared.data(for: request)
        }
        _ = KeychainProviderSecretStore().writeSecret(nil, for: refreshAccount)
        access = nil
        UserDefaults.standard.set(false, forKey: connectedKey)
        UserDefaults.standard.removeObject(forKey: lastKey)
        hold(nil)
    }
    private static func token(_ fields: [String: String]) async throws -> (access: String, refresh: String?, until: Date) {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = ProviderDeviceSignIn.form(fields.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        let (data, response) = try await URLSession.shared.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (response as? HTTPURLResponse)?.statusCode == 200, let access = object?["access_token"] as? String else {
            if object?["error"] as? String == "invalid_grant" {
                UserDefaults.standard.set(false, forKey: connectedKey)
                _ = KeychainProviderSecretStore().writeSecret(nil, for: refreshAccount)
                throw APIError.message("Google needs you to connect Drive again (Sync & backup).")
            }
            throw APIError.message("Google didn’t answer the sign-in (\((object?["error"] as? String) ?? "no reply")).")
        }
        let seconds = (object?["expires_in"] as? NSNumber)?.doubleValue ?? 3_600
        return (access, object?["refresh_token"] as? String, Date.now.addingTimeInterval(seconds - 120))
    }
    private static func accessToken() async throws -> String {
        if let access, access.until > .now { return access.token }
        guard let clientID, let refresh = try KeychainProviderSecretStore().readSecret(for: refreshAccount) else {
            throw APIError.message("Connect Google Drive first, in Sync & backup.")
        }
        let reply = try await token(["client_id": clientID, "grant_type": "refresh_token", "refresh_token": refresh])
        // Google may send a new refresh token with the renewal: kept, as the old one can stop working.
        if let rotated = reply.refresh, !rotated.isEmpty, rotated != refresh {
            _ = KeychainProviderSecretStore().writeSecret(rotated, for: refreshAccount)
        }
        access = (reply.access, reply.until)
        return reply.access
    }

    // MARK: Drive

    private static func call(_ method: String, _ url: String, body: Data? = nil, type: String? = nil, renewed: Bool = false) async throws -> Data {
        var request = URLRequest(url: URL(string: url)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = method
        request.httpBody = body
        if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
        request.setValue("Bearer " + (try await accessToken()), forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // The access token was ended early (revoked, or the clock off): renewed and asked once more,
        // instead of every request failing until the hour it was given for was up.
        if status == 401, !renewed {
            access = nil
            return try await call(method, url, body: body, type: type, renewed: true)
        }
        guard (200..<300).contains(status) || (method == "DELETE" && status == 404) else {
            throw APIError.message("Google Drive answered HTTP \(status).")
        }
        return data
    }
    struct File: Sendable { let id: String; let modified: Date?; let size: Int? }
    /// TwilDiary's backup in the app folder, if there is one.
    static func latest(_ name: String = fileName) async throws -> File? {
        try await versions(name).first
    }
    static func versions(_ name: String) async throws -> [File] {
        var list = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        list.queryItems = [URLQueryItem(name: "spaces", value: "appDataFolder"), URLQueryItem(name: "q", value: "name = '\(name)' and trashed = false"),
                           URLQueryItem(name: "fields", value: "nextPageToken,files(id,modifiedTime,size)"), URLQueryItem(name: "orderBy", value: "modifiedTime desc")]
        struct Page: Decodable { let files: [Item]; let nextPageToken: String? }
        struct Item: Decodable { let id: String; let modifiedTime: String?; let size: String? }
        let query = list.queryItems ?? []
        var result: [File] = [], token: String?
        repeat {
            list.queryItems = query + (token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let data = try await call("GET", list.url!.absoluteString)
            let page = try JSONDecoder().decode(Page.self, from: data)
            result += page.files.map { File(id: $0.id, modified: $0.modifiedTime.flatMap { DiaryDate.parse($0) }, size: $0.size.flatMap(Int.init)) }
            token = page.nextPageToken
        } while token != nil
        return result
    }

    // Never PATCH the shared extras file. Concurrent publishers create separate versions.
    // Only retire inputs actually incorporated in the successfully uploaded snapshot.
    static func publishExtras(_ data: Data, replacing inputs: [File]) async throws {
        try Task.checkCancellation()
        guard connected, ExtrasStorage.drive else { throw CancellationError() }
        try await upload(data, name: PhoneExtras.driveName, file: nil, createVersion: true)
        for file in inputs {
            try Task.checkCancellation()
            _ = try? await call("DELETE", "https://www.googleapis.com/drive/v3/files/" + file.id)
        }
    }
    /// Saves the diary (the same snapshot as a server backup), replacing the previous Drive copy.
    @discardableResult static func backUp(store: DiaryStore, automatic: Bool = false) async throws -> Int {
        guard !store.workspace.titles.isEmpty else { throw APIError.message("Your diary is empty. Restore a backup or add a title first.") }
        var body = try await ServerBackups.snapshot(store: store, label: "Google Drive backup")
        // The phone's part (favourite people above all) rides along with a server too, so this
        // backup is enough to move to Trakt only without losing them.
        if body["phone"] == nil, let phone = ServerBackups.phoneExtras() { body["phone"] = phone }
        let json = try JSONSerialization.data(withJSONObject: body)
        let packed = try (json as NSData).compressed(using: .zlib) as Data
        let file = try await latest()
        if automatic, let file, let reason = held(packed.count, last: last, there: file.size, modified: file.modified) {
            hold(reason)
            return 0
        }
        // The one it replaces is kept beside it (a failure there never holds up the backup itself).
        if let file { try? await keepCopy(of: file) }
        try await put(packed, name: fileName, file: file)
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: lastKey)
        hold(nil)
        return packed.count
    }
    /// Saves a file in the app folder, replacing the copy there (`file`, when already looked up).
    /// One upload at a time: two at once (an automatic backup and Back up now, say) both found no file
    /// and both made one, leaving two backups of the same name.
    private static var lastUpload: Task<Void, Never>?
    static func put(_ data: Data, name: String, file: File? = nil) async throws {
        let previous = lastUpload
        let mine = Task { () -> Result<Void, Error> in
            _ = await previous?.value
            do { try await upload(data, name: name, file: file); return .success(()) } catch { return .failure(error) }
        }
        lastUpload = Task { _ = await mine.value }
        try await mine.value.get()
    }
    private static func upload(_ data: Data, name: String, file: File?, createVersion: Bool = false) async throws {
        var existing = file
        if existing == nil, !createVersion {
            existing = try await latest(name)
            guard existing == nil else { throw APIError.message("Another copy appeared in Drive. Refresh before saving.") }
        }
        if let existing {
            _ = try await call("PATCH", "https://www.googleapis.com/upload/drive/v3/files/\(existing.id)?uploadType=media", body: data, type: "application/octet-stream")
        } else {
            let boundary = "twildiary-" + UUID().uuidString
            var multipart = Data()
            func add(_ text: String) { multipart.append(Data(text.utf8)) }
            add("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n")
            multipart.append(try JSONSerialization.data(withJSONObject: ["name": name, "parents": ["appDataFolder"]]))
            add("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n")
            multipart.append(data)
            add("\r\n--\(boundary)--\r\n")
            _ = try await call("POST", "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart", body: multipart, type: "multipart/related; boundary=\(boundary)")
        }
    }
    // Each backup replaced the only one there was: one made from a diary gone wrong left nothing to go
    // back to. The ones replaced are kept now, one a day, the latest three.
    private static let copiesKept = 3
    private static let copyStart = "twildiary_backup_v1.", copyEnd = ".json.zlib"
    nonisolated static func copyName(_ day: String) -> String { "twildiary_backup_v1." + day + ".json.zlib" }
    struct Copy: Sendable { let name: String; let file: File }
    /// The older copies, newest first.
    /// Every file TwilDiary keeps in its Drive folder: the backup, its older copies and the phone's extras
    /// (all pages of the list).
    private static func ownFiles() async throws -> [String] {
        var ids: [String] = [], page: String?
        repeat {
            var list = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            list.queryItems = [URLQueryItem(name: "spaces", value: "appDataFolder"), URLQueryItem(name: "pageSize", value: "1000"),
                               URLQueryItem(name: "fields", value: "nextPageToken,files(id,name)")] + (page.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let data = try await call("GET", list.url!.absoluteString)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw APIError.message("Google Drive’s list couldn’t be read.") }
            guard let files = object["files"] as? [[String: Any]] else { throw APIError.message("Google Drive’s list couldn’t be verified.") }
            for file in files {
                guard let id = file["id"] as? String, let name = file["name"] as? String else {
                    throw APIError.message("A Google Drive file couldn’t be identified.")
                }
                if name == fileName || name == PhoneExtras.driveName || (name.hasPrefix(copyStart) && name.hasSuffix(copyEnd)) { ids.append(id) }
            }
            page = object["nextPageToken"] as? String
        } while page != nil
        return ids
    }
    static func copies() async throws -> [Copy] {
        var list = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        list.queryItems = [URLQueryItem(name: "spaces", value: "appDataFolder"), URLQueryItem(name: "pageSize", value: "100"),
                           URLQueryItem(name: "fields", value: "files(id,name,modifiedTime,size)")]
        let data = try await call("GET", list.url!.absoluteString)
        let files = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["files"] as? [[String: Any]] ?? []
        return files.compactMap { file -> Copy? in
            guard let name = file["name"] as? String, let id = file["id"] as? String,
                  name != fileName, name.hasPrefix(copyStart), name.hasSuffix(copyEnd) else { return nil }
            return Copy(name: name, file: File(id: id, modified: (file["modifiedTime"] as? String).flatMap { try? Date($0, strategy: .iso8601) },
                                               size: (file["size"] as? String).flatMap(Int.init)))
        }.sorted { $0.name > $1.name }
    }
    /// Keeps the backup about to be replaced, under its own day (the first replaced that day).
    private static func keepCopy(of file: File) async throws {
        let name = copyName(DiaryDate.day(file.modified ?? .now)), kept = try await copies()
        guard !kept.contains(where: { $0.name == name }) else { return }
        try await put(try await get(file), name: name)
        for old in kept.dropFirst(copiesKept - 1) { _ = try await call("DELETE", "https://www.googleapis.com/drive/v3/files/" + old.file.id) }
    }
    /// A file's contents.
    static func get(_ file: File) async throws -> Data {
        try await call("GET", "https://www.googleapis.com/drive/v3/files/\(file.id)?alt=media")
    }
    /// Puts the Drive backup back, merging (where your diary lives; nothing newer is lost).
    static func restore(store: DiaryStore) async throws -> String {
        guard let file = try await latest() else { throw APIError.message("There’s no TwilDiary backup in your Google Drive yet.") }
        let packed = try await call("GET", "https://www.googleapis.com/drive/v3/files/\(file.id)?alt=media")
        let json = try (packed as NSData).decompressed(using: .zlib) as Data
        struct Snapshot: Decodable { let diary: DiaryExport; let phone: PhoneExtras.Backup? }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: json)
        let note = try await ServerBackups.restore(snapshot.diary, phone: snapshot.phone, store: store)
        // It's in this diary now, so the next automatic backup may replace it.
        UserDefaults.standard.set((file.modified ?? .now).timeIntervalSince1970, forKey: lastKey)
        hold(nil)
        return note
    }
    /// An automatic Drive backup when one is due (the same schedule as server backups).
    static func runIfDue(store: DiaryStore, now: Date = .now) async {
        guard connected, !store.isPreview, !store.needsSignIn, store.hasLoadedWorkspace, !store.workspace.titles.isEmpty,
              ServerBackups.schedule.isDue(last: last, now: now) else { return }
        guard now.timeIntervalSince1970 - UserDefaults.standard.double(forKey: attemptKey) > 6 * 3_600 else { return }
        // No server: only once the phone's extras have come back from Drive this time, so the
        // backup carries them.
        guard !store.phoneOnly || !ExtrasStorage.drive || PhoneDriveSync.synced else { return }
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: attemptKey)
        do { _ = try await backUp(store: store, automatic: true) } catch { hold(.failed) }
    }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Sync & backup → Google Drive: connect, back up now, restore, disconnect.
struct GoogleDriveRow: View {
    @Environment(DiaryStore.self) private var store
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @AppStorage(GoogleDrive.connectedKey) private var connected = false
    @AppStorage(GoogleDrive.heldKey) private var held = ""
    @State private var working: String?
    @State private var notice: String?
    @State private var confirmRestore = false
    @State private var confirmReplace = false
    @State private var confirmDelete = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsLine(title: "Google Drive", subtitle: subtitle) {
                if let working { ProgressView().controlSize(.small).accessibilityLabel(working) }
                else if !connected {
                    Button("Connect") {
                        run("Connecting…") {
                            if try await GoogleDrive.signIn(using: webAuthenticationSession) {
                                if try await GoogleDrive.latest() != nil {
                                    notice = "Restore the Drive backup or choose “Back up now” to replace it."
                                    confirmRestore = true
                                } else {
                                    await PhoneDriveSync.pullIfDue(store: store, force: true)
                                    notice = "Connected. Choose Back up now when your diary is ready."
                                }
                            }
                        }
                    }
                        .buttonStyle(SettingsPillButtonStyle()).accessibilityIdentifier("drive-connect")
                } else {
                    Menu {
                        Button("Back up now", systemImage: "icloud.and.arrow.up") { confirmReplace = true }
                        if store.phoneOnly {
                            Button("Sync tags, notes and files", systemImage: "arrow.triangle.2.circlepath") {
                                run("Syncing…") {
                                    if try await PhoneDriveSync.run() { store.applyDiarySource() }
                                    notice = "Extras synced to Google Drive."
                                }
                            }
                        }
                        Button("Restore from Drive", systemImage: "arrow.counterclockwise") { confirmRestore = true }
                        Divider()
                        Button("Disconnect", systemImage: "xmark.circle") { run("Disconnecting…") { try await GoogleDrive.signOut(deleteBackup: false); notice = "Google Drive disconnected. Your backup stays in Drive." } }
                        // Asked first, as replacing and restoring are: it sat a finger's width under Disconnect.
                        Button("Disconnect and delete backup and synced extras", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    } label: {
                        Image(systemName: "ellipsis").font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Google Drive actions").accessibilityIdentifier("drive-actions")
                }
            }.accessibilityIdentifier("sync-backup-drive")
            if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 8).fixedSize(horizontal: false, vertical: true) }
        }
        .alert("Save this diary to Google Drive?", isPresented: $confirmReplace) {
            Button("Replace backup", role: .destructive) { run("Backing up…") { notice = try await backUpMessage() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Replaces your Drive backup. Restore it first to keep any missing watches.") }
        .alert("Restore from Google Drive?", isPresented: $confirmRestore) {
            Button("Restore") { run("Restoring…") { notice = try await GoogleDrive.restore(store: store) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Merges with your diary and keeps newer changes.") }
        .alert("Delete your Drive backups?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                run("Deleting…") { try await GoogleDrive.signOut(deleteBackup: true); notice = "Drive disconnected. Backup and synced extras removed." }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Removes every TwilDiary backup in Drive and disconnects. Your diary stays here.") }
    }
    private var subtitle: String {
        guard connected else { return store.phoneOnly ? "Backups and extras sync" : "A private copy in your own Drive" }
        if let held = GoogleDrive.Hold(rawValue: held) { return held.line }
        guard let last = GoogleDrive.last else { return "Connected. Backs up on your schedule" }
        return "Last: " + last.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(.diaryClock))
    }
    private func backUpMessage() async throws -> String {
        let size = try await GoogleDrive.backUp(store: store)
        return "Backed up to your Google Drive (" + ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) + ")."
    }
    private func run(_ label: String, _ work: @escaping @MainActor () async throws -> Void) {
        working = label; notice = nil
        Task {
            do { try await work() } catch { notice = FriendlyError.message(error) }
            working = nil
        }
    }
}
