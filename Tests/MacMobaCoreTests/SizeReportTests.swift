import XCTest

@testable import MacMobaCore

/// The terminal's size report must agree with the PTY it describes.
final class SizeReportTests: XCTestCase {
    private func rewrite(_ s: String, _ cols: Int, _ rows: Int) -> String {
        String(decoding: SizeReport.rewrite(Array(s.utf8), cols: cols, rows: rows), as: UTF8.self)
    }

    /// The bug: a stale answer told tmux 99x35 while the PTY was 180x53.
    func testAStaleReportCarriesThePTYSize() {
        XCTAssertEqual(rewrite("\u{1B}[8;35;99t", 180, 53), "\u{1B}[8;53;180t")
    }

    func testSurroundingBytesAreKept() {
        XCTAssertEqual(rewrite("a\u{1B}[8;35;99tb\u{1B}[4;600;800t", 180, 53),
                       "a\u{1B}[8;53;180tb\u{1B}[4;600;800t")
    }

    func testKeystrokesAndOtherSequencesPassUntouched() {
        for s in ["ls\r", "\u{1B}[A", "\u{1B}[8;35t", "\u{1B}[8;;99t", "\u{1B}[18t",
                  "\u{1B}[8;35;99", "\u{1B}[?1;2c"] {
            XCTAssertEqual(rewrite(s, 180, 53), s)
        }
    }

    func testSeveralReportsAreAllRewritten() {
        XCTAssertEqual(rewrite("\u{1B}[8;1;2t\u{1B}[8;3;4t", 10, 20),
                       "\u{1B}[8;20;10t\u{1B}[8;20;10t")
    }
}

/// A reply that a resize overtakes must be followed by a report of the new size.
final class SizeReportFollowUpTests: XCTestCase {
    /// The bug: a 44x14 reply, then 159x45 a moment later.
    func testAResizeRightAfterAReplyIsFollowedUp() {
        var followUp = SizeReportFollowUp()
        followUp.replied(at: 100)
        XCTAssertTrue(followUp.needsReport(resizeAt: 100.2))
    }

    /// No reply, no follow-up: a shell must not have a report typed into it.
    func testNoReplyMeansNoReport() {
        XCTAssertFalse(SizeReportFollowUp().needsReport(resizeAt: 5))
    }

    func testALaterResizeIsLeftAlone() {
        var followUp = SizeReportFollowUp()
        followUp.replied(at: 100)
        XCTAssertFalse(followUp.needsReport(resizeAt: 100 + SizeReportFollowUp.window + 1))
    }

    func testANewConnectionForgetsTheReply() {
        var followUp = SizeReportFollowUp()
        followUp.replied(at: 100)
        followUp.connectionReplaced()
        XCTAssertFalse(followUp.needsReport(resizeAt: 100.2))
    }

    func testReportAndDetection() {
        XCTAssertEqual(String(decoding: SizeReport.report(cols: 159, rows: 45), as: UTF8.self),
                       "\u{1B}[8;45;159t")
        XCTAssertTrue(SizeReport.contains(Array("x\u{1B}[8;14;44t".utf8)))
        XCTAssertFalse(SizeReport.contains(Array("\u{1B}[18t".utf8)))
    }
}
