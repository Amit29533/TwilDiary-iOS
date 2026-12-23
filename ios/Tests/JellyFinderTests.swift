import Darwin
import XCTest
@testable import TwilDiary

/// Finding a Jellyfin server on the phone's own network, against made-up answers and one on this computer.
@MainActor final class JellyFinderTests: XCTestCase {
    private func number(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 { a << 24 | b << 16 | c << 8 | d }

    func testOnlyAHomeNetworkIsAsked() {
        let hosts = JellyFinder.hosts(around: number(192, 168, 1, 57))
        XCTAssertEqual(hosts.count, 253)
        XCTAssertEqual(hosts.first, "192.168.1.1"); XCTAssertEqual(hosts.last, "192.168.1.254")
        XCTAssertFalse(hosts.contains("192.168.1.57"), "Not the phone itself")
        XCTAssertEqual(JellyFinder.hosts(around: number(10, 0, 40, 2)).first, "10.0.40.1")
        XCTAssertEqual(JellyFinder.hosts(around: number(172, 20, 3, 9)).count, 253)
        for own in [number(172, 32, 0, 5), number(8, 8, 8, 8), number(100, 64, 1, 2), number(169, 254, 3, 4), number(192, 167, 1, 2)] {
            XCTAssertTrue(JellyFinder.hosts(around: own).isEmpty, "A public or odd network isn’t asked")
        }
    }
    func testOnlyJellyfinCounts() throws {
        let base = try XCTUnwrap(URL(string: "http://192.168.1.20:8096"))
        func server(_ text: String) -> JellyFoundServer? { JellyFinder.server(Data(text.utf8), at: base) }
        XCTAssertEqual(server(#"{"Id":"a1","ServerName":"Living Room","ProductName":"Jellyfin Server"}"#), JellyFoundServer(id: "a1", name: "Living Room", address: base))
        XCTAssertEqual(server(#"{"Id":"a1","ServerName":" ","ProductName":"Jellyfin Server"}"#)?.name, "192.168.1.20")
        XCTAssertNil(server(#"{"Id":"e1","ServerName":"Emby"}"#), "Emby answers at the same place")
        XCTAssertNil(server(#"{"ServerName":"Nobody","ProductName":"Jellyfin Server"}"#))
        XCTAssertNil(server("<html>A router</html>"))
    }
    func testAnAnswersAddresses() throws {
        func addresses(_ text: String) -> [String]? { JellyFinder.answer(Data(text.utf8), from: "192.168.1.20")?.addresses.map(\.absoluteString) }
        XCTAssertEqual(addresses(#"{"Address":"http://192.168.1.20:8096/","Id":"a1","Name":"Home"}"#), ["http://192.168.1.20:8096"])
        XCTAssertEqual(addresses(#"{"Address":"http://172.17.0.2:8200","Id":"a1","Name":"In Docker"}"#), ["http://172.17.0.2:8200", "http://192.168.1.20:8200"])
        XCTAssertNil(addresses(#"{"Address":"ftp://192.168.1.20","Id":"a1"}"#)); XCTAssertNil(addresses(#"{"Address":"http://192.168.1.20:8096"}"#)); XCTAssertNil(addresses("hello"))
    }
    /// Jellyfin's question sent to one listening on this computer, which hears it and answers.
    func testTheQuestionIsHeardAndAnswered() async throws {
        let line = socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(line, 0)
        defer { close(line) }
        var place = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size), wait = timeval(tv_sec: 5, tv_usec: 0)
        place.sin_len = UInt8(size); place.sin_family = sa_family_t(AF_INET); place.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        setsockopt(line, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        let length = size
        let bound = withUnsafeMutablePointer(to: &place) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                Darwin.bind(line, address, length) == 0 && getsockname(line, address, &size) == 0
            }
        }
        XCTAssertTrue(bound)
        let port = UInt16(bigEndian: place.sin_port)
        let heard = Task.detached { () -> String in
            var from = sockaddr_in(), room = length, bytes = [UInt8](repeating: 0, count: 200)
            let reply = Array(#"{"Address":"http://127.0.0.1:8096","Id":"a1","Name":"Home","EndpointAddress":null}"#.utf8)
            let count = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    let count = recvfrom(line, &bytes, 200, 0, address, &room)
                    if count > 0 { sendto(line, reply, reply.count, 0, address, room) }
                    return count
                }
            }
            return String(decoding: bytes[..<max(0, count)], as: UTF8.self)
        }
        let answers = await JellyFinder.ask(["127.0.0.1"], port: port, seconds: 1)
        let question = await heard.value
        XCTAssertEqual(question.lowercased(), "who is jellyfinserver?")
        XCTAssertEqual(answers.map(\.id), ["a1"])
        XCTAssertEqual(answers.first?.addresses.map(\.absoluteString), ["http://127.0.0.1:8096"])
    }
    func testNobodyThere() async throws {
        let quiet = await JellyFinder.ask([])
        XCTAssertTrue(quiet.isEmpty)
        let nobody = await JellyFinder.identify(try XCTUnwrap(URL(string: "http://127.0.0.1:9")))
        XCTAssertNil(nobody)
    }
}
