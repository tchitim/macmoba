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
