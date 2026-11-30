import Foundation
import XCTest

@testable import MacMobaCore

/// A private copy of TestSupport/ssh-server.js on a port of the test's own.
///
/// The shared server on 2299 has to be started by hand, so the tests that need
/// it are skipped more often than they run; and it cannot be frozen or killed
/// without breaking whoever else is using it. This one belongs to one test.
/// `start` throws `XCTSkip` when node or the server's node_modules are missing.
final class LocalSSHTestServer {
    let port: Int
    /// The server reports this as the SFTP home directory.
    private(set) var home: URL!
    private var process: Process?

    init(port: Int) { self.port = port }

    private func listening() -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        } == 0
    }

    func start() throws {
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
            .appendingPathComponent("macmoba-sshtest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        home = dir
        let source = try String(contentsOf: support.appendingPathComponent("ssh-server.js"),
                                encoding: .utf8)
        let patched = source.replacingOccurrences(of: "srv.listen(2299",
                                                  with: "srv.listen(\(port)")
        guard patched != source else { throw XCTSkip("ssh-server.js no longer listens on 2299") }
        // Outside the served home, so a listing of it shows only the test's files.
        let script = FileManager.default.temporaryDirectory
            .appendingPathComponent("macmoba-sshtest-\(UUID().uuidString).js")
        try patched.write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }

        let server = Process()
        server.executableURL = URL(fileURLWithPath: node)
        server.arguments = [script.path]
        var env = ProcessInfo.processInfo.environment
        env["NODE_PATH"] = modules.path
        env["HOME"] = dir.path
        server.environment = env
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        process = server

        let deadline = Date().addingTimeInterval(5)
        while !listening() {
            guard server.isRunning, Date() < deadline else {
                stop()
                throw XCTSkip("test SSH server did not start")
            }
            usleep(100_000)
        }
    }

    /// Stop answering without closing anything — what a peer that has dropped
    /// off the network looks like from here.
    func freeze() {
        if let process, process.isRunning { kill(process.processIdentifier, SIGSTOP) }
    }

    func stop() {
        if let process, process.isRunning {
            kill(process.processIdentifier, SIGCONT)
            process.terminate()
            process.waitUntilExit()
        }
        process = nil
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    func session() -> SessionConfig {
        SessionConfig(name: "test", host: "127.0.0.1", port: port,
                      username: "test", authType: "password", password: "secret")
    }
}
