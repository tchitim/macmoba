import XCTest

@testable import MacMobaCore

/// The remote must end up at the terminal's real size however the size events
/// were delivered.
final class RemoteSizeTrackerTests: XCTestCase {
    private typealias Size = RemoteSizeTracker.Size

    func testNothingToSendWhenTheRemoteAlreadyMatches() {
        var tracker = RemoteSizeTracker()
        tracker.sent(cols: 207, rows: 115)
        XCTAssertNil(tracker.reconcile(local: Size(cols: 207, rows: 115)))
    }

    /// The bug: the session reconnected with the size of a display the window
    /// had already left, and the event carrying the real size went to the
    /// connection that was being replaced.
    func testAStaleSizeFromConnectIsCorrected() {
        var tracker = RemoteSizeTracker()
        tracker.connectionReplaced()
        tracker.sent(cols: 155, rows: 52)
        XCTAssertEqual(tracker.reconcile(local: Size(cols: 207, rows: 115)),
                       Size(cols: 207, rows: 115))
        // And once corrected it is not sent again.
        XCTAssertNil(tracker.reconcile(local: Size(cols: 207, rows: 115)))
    }

    /// Two resize events delivered in the wrong order leave the older size as
    /// the last one sent.
    func testEventsDeliveredOutOfOrderAreCorrected() {
        var tracker = RemoteSizeTracker()
        tracker.sent(cols: 207, rows: 115)
        tracker.sent(cols: 155, rows: 52)
        XCTAssertEqual(tracker.reconcile(local: Size(cols: 207, rows: 115)),
                       Size(cols: 207, rows: 115))
    }

    /// A new connection was told nothing, even if the size has not changed
    /// since the old one was.
    func testANewConnectionIsToldAgain() {
        var tracker = RemoteSizeTracker()
        tracker.sent(cols: 207, rows: 115)
        tracker.connectionReplaced()
        XCTAssertEqual(tracker.reconcile(local: Size(cols: 207, rows: 115)),
                       Size(cols: 207, rows: 115))
    }

    /// An engine that has not measured itself reports no size; the remote
    /// keeps what it has rather than being handed a placeholder.
    func testAnUnmeasuredTerminalSendsNothing() {
        var tracker = RemoteSizeTracker()
        tracker.sent(cols: 207, rows: 115)
        XCTAssertNil(tracker.reconcile(local: nil))
        XCTAssertNil(tracker.reconcile(local: Size(cols: 0, rows: 0)))
        XCTAssertEqual(tracker.told, Size(cols: 207, rows: 115))
    }
}
