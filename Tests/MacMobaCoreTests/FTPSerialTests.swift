import Foundation
import XCTest

@testable import MacMobaCore

/// FTP is one conversation: a command, then its reply, with nothing to say
/// which reply belongs to which command except the order. Operations started
/// together must therefore take turns. They once did not — an actor admits
/// another call at every await — and each read whichever reply came next.
final class FTPSerialTests: XCTestCase {
    func testOperationsStartedTogetherEachGetTheirOwnAnswer() async throws {
        let stream = SlowFTPServer()
        let config = SessionConfig(name: "ftp", host: "ftp.test", port: 21,
                                   username: "user", authType: "password", password: "secret")
        let client = try await FTPClient.connect(over: stream, config: config)

        let sizes = try await withThrowingTaskGroup(of: (Int, UInt64?).self) { group in
            for n in 1...40 {
                group.addTask { (n, try await client.size("/file-\(n)")) }
            }
            var result: [Int: UInt64?] = [:]
            for try await (n, size) in group { result[n] = size }
            return result
        }

        for n in 1...40 {
            XCTAssertEqual(sizes[n] ?? nil, UInt64(n * 1000), "file-\(n) got another file's size")
        }
        XCTAssertEqual(stream.overlaps, 0, "a command was sent before the last one was answered")
    }
}

/// Answers SIZE with a number taken from the name, after a pause, so that
/// callers which do not wait for each other are certain to overlap.
private final class SlowFTPServer: FTPStream, @unchecked Sendable {
    private let lock = NSLock()
    private var outgoing: [Data] = [Data("220 ready\r\n".utf8)]
    private var unanswered = 0
    private var overlapCount = 0

    var overlaps: Int {
        lock.lock()
        defer { lock.unlock() }
        return overlapCount
    }

    func start() async throws {}

    func send(_ data: Data) async throws {
        let command = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let reply: String
        if command.hasPrefix("USER") { reply = "331 password please" }
        else if command.hasPrefix("PASS") { reply = "230 logged in" }
        else if command.hasPrefix("FEAT") { reply = "500 unknown" }
        else if command.hasPrefix("TYPE") { reply = "200 binary" }
        else if command.hasPrefix("SIZE /file-") {
            reply = "213 \((Int(command.dropFirst("SIZE /file-".count)) ?? 0) * 1000)"
        } else { reply = "502 not implemented" }
        lock.lock()
        if unanswered > 0 { overlapCount += 1 }
        unanswered += 1
        outgoing.append(Data((reply + "\r\n").utf8))
        lock.unlock()
    }

    func receive() async throws -> Data? {
        try await Task.sleep(nanoseconds: 2_000_000)
        lock.lock()
        defer { lock.unlock() }
        guard !outgoing.isEmpty else { return Data() }
        unanswered = max(0, unanswered - 1)
        return outgoing.removeFirst()
    }

    func cancel() {}
}
