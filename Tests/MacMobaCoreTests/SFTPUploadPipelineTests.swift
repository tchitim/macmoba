import Foundation
import XCTest

@testable import MacMobaCore

/// Uploads send a window of writes before waiting for any answer. What that
/// must not change is the file that arrives.
final class SFTPUploadPipelineTests: XCTestCase {
    private let server = LocalSSHTestServer(port: 2412)

    override func tearDown() {
        server.stop()
        super.tearDown()
    }

    private func roundTrip(byteCount: Int) async throws {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        // Position-dependent, so a chunk written at the wrong offset shows.
        for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 9) }
        let original = Data(bytes)
        let source = server.home.appendingPathComponent("source-\(byteCount).bin")
        let remote = server.home.appendingPathComponent("uploaded-\(byteCount).bin")
        try original.write(to: source)

        let sftp = try await SFTPClient.connect(config: server.session())
        defer { sftp.close() }

        let reported = Reported()
        try await sftp.upload(localURL: source, to: remote.path) { done, _ in
            reported.record(done)
        }

        XCTAssertEqual(try Data(contentsOf: remote), original)
        let progress = reported.values
        XCTAssertEqual(progress, progress.sorted(), "progress went backwards")
        if byteCount > 0 { XCTAssertEqual(progress.last, UInt64(byteCount)) }
    }

    /// Several windows, ending part-way through both a window and a chunk.
    func testLargeFileArrivesIntact() async throws {
        try server.start()
        try await roundTrip(byteCount: 16 * 32 * 1024 * 2 + 5 * 32 * 1024 + 123)
    }

    /// Exactly one window: the read that follows finds nothing, and that must
    /// end the upload rather than send an empty write.
    func testFileOfExactlyOneWindowArrivesIntact() async throws {
        try server.start()
        try await roundTrip(byteCount: 16 * 32 * 1024)
    }

    func testSmallAndEmptyFilesArriveIntact() async throws {
        try server.start()
        try await roundTrip(byteCount: 10)
        try await roundTrip(byteCount: 0)
    }
}

private final class Reported: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [UInt64] = []

    func record(_ value: UInt64) {
        lock.lock()
        recorded.append(value)
        lock.unlock()
    }

    var values: [UInt64] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }
}
