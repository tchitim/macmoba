import Foundation
import XCTest

@testable import MacMobaCore

/// An SFTP connection that dies quietly must be noticed.
///
/// The bug: a file panel left open for a while stopped answering. Its
/// connection had gone without a FIN or RST reaching us, a request sent into
/// it waited forever, and nothing — not the request, not `isConnected` — ever
/// said so. The terminal beside it, on its own connection, carried on.
///
/// These start their own copy of TestSupport/ssh-server.js on a private port so
/// the server can be frozen (SIGSTOP) without disturbing anyone else's. Skipped
/// when node or the server's node_modules are not there.
final class SFTPLivenessTests: XCTestCase {
    private static let port = 2411
    private var server: Process?
    private var scratch: URL?

    private func listening() -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(Self.port).bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        } == 0
    }

    private func startServer() throws {
        let support = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("TestSupport")
        let modules = support.appendingPathComponent("node_modules")
        let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let node, FileManager.default.fileExists(atPath: modules.path) else {
            throw XCTSkip("node or TestSupport/node_modules not available")
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macmoba-liveness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        scratch = dir
        let source = try String(contentsOf: support.appendingPathComponent("ssh-server.js"),
                                encoding: .utf8)
        let patched = source.replacingOccurrences(of: "srv.listen(2299",
                                                  with: "srv.listen(\(Self.port)")
        guard patched != source else { throw XCTSkip("ssh-server.js no longer listens on 2299") }
        let script = dir.appendingPathComponent("server.js")
        try patched.write(to: script, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [script.path]
        var env = ProcessInfo.processInfo.environment
        env["NODE_PATH"] = modules.path
        env["HOME"] = dir.path
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        server = process

        let deadline = Date().addingTimeInterval(5)
        while !listening() {
            guard process.isRunning, Date() < deadline else {
                throw XCTSkip("test SSH server did not start")
            }
            usleep(100_000)
        }
    }

    override func tearDown() {
        if let server, server.isRunning {
            kill(server.processIdentifier, SIGCONT)
            server.terminate()
            server.waitUntilExit()
        }
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
        super.tearDown()
    }

    private func session() -> SessionConfig {
        SessionConfig(name: "test", host: "127.0.0.1", port: Self.port,
                      username: "test", authType: "password", password: "secret")
    }

    /// The idle pings share the request stream with real requests; they must
    /// not disturb them, and an idle connection must still be alive afterwards.
    func testIdlePingsLeaveTheConnectionUsable() async throws {
        try startServer()
        let sftp = try await SFTPClient.connect(config: session(), heartbeatSeconds: 1)
        defer { sftp.close() }

        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertTrue(sftp.isConnected)
        let home = try await sftp.realpath(".")
        _ = try await sftp.list(home)
        XCTAssertTrue(sftp.isConnected)
    }

    /// A server that stops answering — frozen here, unplugged in real life —
    /// fails the outstanding request and reads as disconnected, rather than
    /// hanging for as long as the panel stays open.
    func testSilentServerFailsRequestsAndReadsAsDisconnected() async throws {
        try startServer()
        let sftp = try await SFTPClient.connect(config: session(), heartbeatSeconds: 1)
        defer { sftp.close() }
        _ = try await sftp.realpath(".")

        kill(try XCTUnwrap(server).processIdentifier, SIGSTOP)

        let started = Date()
        do {
            _ = try await sftp.realpath(".")
            XCTFail("a request to a frozen server returned")
        } catch SFTPError.timedOut {
            // expected
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        XCTAssertFalse(sftp.isConnected)

        // And once it is known dead, later requests fail at once.
        do {
            _ = try await sftp.realpath(".")
            XCTFail("a request on a dead connection returned")
        } catch {}
    }
}
