import Foundation
import XCTest

@testable import MacMobaCore

/// An SFTP connection that dies quietly must be noticed.
///
/// The bug: a file panel left open for a while stopped answering. Its
/// connection had gone without a FIN or RST reaching us, a request sent into
/// it waited forever, and nothing — not the request, not `isConnected` — ever
/// said so. The terminal beside it, on its own connection, carried on.
final class SFTPLivenessTests: XCTestCase {
    private let server = LocalSSHTestServer(port: 2411)

    override func tearDown() {
        server.stop()
        super.tearDown()
    }

    /// The idle pings share the request stream with real requests; they must
    /// not disturb them, and an idle connection must still be alive afterwards.
    func testIdlePingsLeaveTheConnectionUsable() async throws {
        try server.start()
        let sftp = try await SFTPClient.connect(config: server.session(), heartbeatSeconds: 1)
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
        try server.start()
        let sftp = try await SFTPClient.connect(config: server.session(), heartbeatSeconds: 1)
        defer { sftp.close() }
        _ = try await sftp.realpath(".")

        server.freeze()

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

    /// Nobody has to ask: an idle connection that dies says so, which is what
    /// lets a panel reconnect before the user comes back to it.
    func testIdleConnectionReportsItsOwnLoss() async throws {
        try server.start()
        let sftp = try await SFTPClient.connect(config: server.session(), heartbeatSeconds: 1)
        defer { sftp.close() }

        let lost = expectation(description: "disconnect reported")
        lost.assertForOverFulfill = false
        sftp.whenDisconnected { lost.fulfill() }

        server.freeze()
        await fulfillment(of: [lost], timeout: 10)
        XCTAssertFalse(sftp.isConnected)
    }
}
