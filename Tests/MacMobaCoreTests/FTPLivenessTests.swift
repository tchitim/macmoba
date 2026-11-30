import Foundation
import XCTest

@testable import MacMobaCore

/// An FTP control connection the server has dropped must read as disconnected.
///
/// FTP servers time out an idle control connection after a few minutes. The
/// client had no way to say so — `isConnected` was simply true — so a file
/// panel showed the failure of the next command instead of reconnecting.
final class FTPLivenessTests: XCTestCase {
    private func session() -> SessionConfig {
        SessionConfig(name: "ftp", host: "ftp.test", port: 21,
                      username: "user", authType: "password", password: "secret")
    }

    func testConnectedAfterLogin() async throws {
        let stream = ScriptedFTPServer()
        let client = try await FTPClient.connect(over: stream, config: session())
        XCTAssertTrue(client.isConnected)
        let path = try await client.realpath(".")
        XCTAssertEqual(path, "/home/user")
        XCTAssertTrue(client.isConnected)
    }

    /// The idle timeout arrives as a 421 that sits unread until the next
    /// command. It is the end of the connection, not that command's answer.
    func testIdleTimeoutReplyReadsAsDisconnected() async throws {
        let stream = ScriptedFTPServer()
        let client = try await FTPClient.connect(over: stream, config: session())

        stream.timeOut()
        do {
            _ = try await client.realpath(".")
            XCTFail("a command after the idle timeout returned")
        } catch FTPError.connectionFailed {
            // expected
        }
        XCTAssertFalse(client.isConnected)
    }

    func testClosedConnectionReadsAsDisconnected() async throws {
        let stream = ScriptedFTPServer()
        let client = try await FTPClient.connect(over: stream, config: session())

        stream.hangUp()
        do {
            _ = try await client.realpath(".")
            XCTFail("a command on a closed connection returned")
        } catch FTPError.connectionFailed {
            // expected
        }
        XCTAssertFalse(client.isConnected)
    }

    /// A refusal is an answer. Only a lost connection is worth reconnecting
    /// for, so "no such directory" must leave this one alone.
    func testServerRefusalLeavesItConnected() async throws {
        let stream = ScriptedFTPServer()
        let client = try await FTPClient.connect(over: stream, config: session())

        do {
            _ = try await client.realpath("/nowhere")
            XCTFail("CWD to a missing directory succeeded")
        } catch {}
        XCTAssertTrue(client.isConnected)
    }
}

/// Just enough of an FTP server to log in to and ask where we are.
private final class ScriptedFTPServer: FTPStream, @unchecked Sendable {
    private let lock = NSLock()
    private var outgoing: [Data] = [Data("220 ready\r\n".utf8)]
    private var timedOut = false
    private var hungUp = false

    func timeOut() {
        lock.lock()
        timedOut = true
        outgoing.append(Data("421 Timeout.\r\n".utf8))
        lock.unlock()
    }

    func hangUp() {
        lock.lock()
        hungUp = true
        lock.unlock()
    }

    func start() async throws {}

    func send(_ data: Data) async throws {
        let command = String(decoding: data, as: UTF8.self)
        lock.lock()
        defer { lock.unlock() }
        guard !timedOut, !hungUp else { return }
        let reply: String
        if command.hasPrefix("USER") { reply = "331 password please" }
        else if command.hasPrefix("PASS") { reply = "230 logged in" }
        else if command.hasPrefix("FEAT") { reply = "500 unknown" }
        else if command.hasPrefix("TYPE") { reply = "200 binary" }
        else if command.hasPrefix("PWD") { reply = "257 \"/home/user\" is current" }
        else if command.hasPrefix("CWD") { reply = "550 no such directory" }
        else { reply = "502 not implemented" }
        outgoing.append(Data((reply + "\r\n").utf8))
    }

    func receive() async throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return outgoing.isEmpty ? nil : outgoing.removeFirst()
    }

    func cancel() {}
}
