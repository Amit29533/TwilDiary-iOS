import Darwin
import Foundation
import Observation

// MARK: Finding servers at home

/// A Jellyfin server that answered on the phone's own network.
struct JellyFoundServer: Identifiable, Equatable, Sendable {
    /// The server's own id (JellyRoute.serverKey).
    let id: String
    let name: String
    let address: URL
}

/// Looks for Jellyfin on the Wi-Fi the phone is on. Jellyfin's own way is one question to the whole
/// network at once, which iOS leaves to apps with Apple's multicast permission. So each address is asked by
/// itself: Jellyfin's question (which also finds a server on another port), and its usual port. No key is
/// sent, and only the phone's own private network is asked.
@MainActor @Observable final class JellyFinder {
    private(set) var found: [JellyFoundServer] = []
    private(set) var looking = false
    /// Asked while it was looking (iOS's question about the local network was just answered): once more.
    @ObservationIgnored private var again = false

    func look() async {
        guard !looking else { again = true; return }
        looking = true
        defer { looking = false }
        repeat {
            again = false
            let hosts = Self.hosts(), usual = Self.usual(hosts)
            async let questions: Void = question(hosts)
            async let visits: Void = visit(usual)
            _ = await (questions, visits)
        } while again && found.isEmpty && !Task.isCancelled
    }

    /// Every address at Jellyfin's usual port, forty at a time (iOS lets an app hold about 250 connections).
    private func visit(_ addresses: [URL]) async {
        await withTaskGroup(of: JellyFoundServer?.self) { group in
            var left = addresses.makeIterator()
            for _ in 0..<40 { if let next = left.next() { group.addTask { await Self.identify(next) } } }
            for await server in group {
                if let server { add(server) }
                if Task.isCancelled { group.cancelAll(); return }
                if let next = left.next() { group.addTask { await Self.identify(next) } }
            }
        }
    }
    /// Jellyfin's own question. An answer is only believed once the server at that address says the same.
    private func question(_ hosts: [String]) async {
        for answer in await Self.ask(hosts) {
            guard !Task.isCancelled else { return }
            guard !found.contains(where: { $0.id == answer.id }) else { continue }
            for address in answer.addresses {
                guard let server = await Self.identify(address), server.id == answer.id else { continue }
                add(server)
                break
            }
        }
    }
    private func add(_ server: JellyFoundServer) {
        guard !found.contains(where: { $0.id == server.id }) else { return }
        found.append(server)
    }

    // MARK: Which addresses

    private static func hosts() -> [String] {
        #if DEBUG
        // Tests ask only this computer, and only the ports they name.
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") { return [] }
        #endif
        return ownAddress().map { hosts(around: $0) } ?? []
    }
    private static func usual(_ hosts: [String]) -> [URL] {
        #if DEBUG
        let named = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--ui-jelly-ports=") }
        if let named { return named.dropFirst("--ui-jelly-ports=".count).split(separator: ",").compactMap { URL(string: "http://127.0.0.1:\($0)") } }
        #endif
        return hosts.compactMap { URL(string: "http://\($0):8096") }
    }
    /// The other 253 addresses beside the phone's own, on a home network's private range (nothing on a
    /// public one). A bigger network is asked only this far.
    nonisolated static func hosts(around own: UInt32) -> [String] {
        let first = own >> 24, second = own >> 16 & 255
        guard first == 10 || (first == 172 && (16...31).contains(second)) || (first == 192 && second == 168) else { return [] }
        return (1...254).filter { $0 != own & 255 }.map { "\(first).\(second).\(own >> 8 & 255).\($0)" }
    }
    /// The phone's address on Wi-Fi.
    nonisolated static func ownAddress() -> UInt32? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next?.pointee {
            next = entry.ifa_next
            guard let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET), String(cString: entry.ifa_name) == "en0" else { continue }
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        }
        return nil
    }

    // MARK: Asking

    private struct Public: Decodable { let Id: String?; let ServerName: String?; let ProductName: String? }
    /// Who's at an address, when it's a Jellyfin server (Emby answers at the same place).
    nonisolated static func identify(_ base: URL) async -> JellyFoundServer? {
        let request = URLRequest(url: base.appending(path: "System/Info/Public"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        guard let (data, answer) = try? await URLSession.shared.data(for: request), (answer as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return server(data, at: base)
    }
    nonisolated static func server(_ data: Data, at base: URL) -> JellyFoundServer? {
        guard let info = try? JSONDecoder().decode(Public.self, from: data), let id = info.Id, !id.isEmpty,
              info.ProductName?.localizedCaseInsensitiveContains("jellyfin") == true else { return nil }
        let name = info.ServerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return JellyFoundServer(id: id, name: name.isEmpty ? base.host() ?? "Jellyfin" : name, address: base)
    }

    struct Answer: Equatable, Sendable { let id: String; let addresses: [URL] }
    private struct Reply: Decodable { let Address: String?; let Id: String? }
    /// The address the server gives for itself, then the one it answered from (in Docker the first can be
    /// one that only the server's own machine reaches).
    nonisolated static func answer(_ data: Data, from host: String) -> Answer? {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), let id = reply.Id, !id.isEmpty,
              let given = reply.Address.flatMap({ URL(string: $0.hasSuffix("/") ? String($0.dropLast()) : $0) }),
              let scheme = given.scheme, ["http", "https"].contains(scheme), given.host() != nil else { return nil }
        let seen = URL(string: "http://\(host):\(given.port ?? 8096)")
        return Answer(id: id, addresses: [given, seen].compactMap { $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
    }
    /// The question to each address, and two seconds of answers, away from the main thread.
    nonisolated static func ask(_ hosts: [String], port: UInt16 = 7359, seconds: TimeInterval = 2) async -> [Answer] {
        guard !hosts.isEmpty else { return [] }
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: talk(hosts, port: port, seconds: seconds)) }
        }
    }
    nonisolated private static func talk(_ hosts: [String], port: UInt16, seconds: TimeInterval) -> [Answer] {
        let line = socket(AF_INET, SOCK_DGRAM, 0)
        guard line >= 0 else { return [] }
        defer { close(line) }
        var pause = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(line, SOL_SOCKET, SO_RCVTIMEO, &pause, socklen_t(MemoryLayout<timeval>.size))
        let length = socklen_t(MemoryLayout<sockaddr_in>.size), words = Array("Who is JellyfinServer?".utf8)
        for host in hosts {
            var place = sockaddr_in()
            place.sin_len = UInt8(length); place.sin_family = sa_family_t(AF_INET); place.sin_port = port.bigEndian
            guard inet_pton(AF_INET, host, &place.sin_addr) == 1 else { continue }
            _ = withUnsafePointer(to: &place) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(line, words, words.count, 0, $0, length) }
            }
        }
        var answers: [Answer] = [], buffer = [UInt8](repeating: 0, count: 2048)
        let room = buffer.count, end = Date.now.addingTimeInterval(seconds)
        while Date.now < end {
            var from = sockaddr_in(), size = length
            let count = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(line, &buffer, room, 0, $0, &size) }
            }
            guard count > 0 else {
                if errno == EAGAIN || errno == EINTR { continue }
                break
            }
            let own = UInt32(bigEndian: from.sin_addr.s_addr), host = [24, 16, 8, 0].map { String(own >> $0 & 255) }.joined(separator: ".")
            if let one = Self.answer(Data(buffer[..<count]), from: host), !answers.contains(one) { answers.append(one) }
        }
        return answers
    }
}
