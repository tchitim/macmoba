import XCTest

@testable import MacMobaCore

/// A remote with a PTY size must hear the terminal's size from the PTY alone.
final class SizeReportTests: XCTestCase {
    private func strip(_ s: String) -> String {
        String(decoding: SizeReport.strip(Array(s.utf8)), as: UTF8.self)
    }

    /// The bug: an answer of 44x14 read after the PTY had become 159x48.
    func testASizeReportIsWithheld() {
        XCTAssertEqual(strip("\u{1B}[8;14;44t"), "")
    }

    /// The pixel answer travels with it and says nothing about the grid.
    func testThePixelAnswerAndSurroundingBytesAreKept() {
        XCTAssertEqual(strip("a\u{1B}[8;35;99tb\u{1B}[4;600;800t"),
                       "ab\u{1B}[4;600;800t")
    }

    func testKeystrokesAndOtherSequencesPassUntouched() {
        for s in ["ls\r", "\u{1B}[A", "\u{1B}[8;35t", "\u{1B}[8;;99t", "\u{1B}[18t",
                  "\u{1B}[8;35;99", "\u{1B}[?1;2c", "\u{1B}[8~", "\u{1B}[8;5~",
                  "\u{1B}[48;35;99;600;800t"] {
            XCTAssertEqual(strip(s), s)
        }
    }

    func testSeveralReportsAreAllWithheld() {
        XCTAssertEqual(strip("\u{1B}[8;1;2t\u{1B}[8;3;4tx"), "x")
    }
}

/// tmux questions a terminal whose PTY has no pixel size, and the answer can
/// leave it at the wrong size. The PTY must always have one.
final class PTYPixelSizeTests: XCTestCase {
    func testAMeasuredCellGivesTheGridInPixels() {
        let size = PTYPixelSize.of(cols: 159, rows: 48, cellWidth: 16, cellHeight: 34)
        XCTAssertEqual(size.width, 159 * 16)
        XCTAssertEqual(size.height, 48 * 34)
    }

    /// A tab that connects before it is shown has no cell size yet.
    func testAnUnmeasuredCellStillGivesANonZeroSize() {
        let size = PTYPixelSize.of(cols: 80, rows: 24)
        XCTAssertGreaterThanOrEqual(size.width, 80)
        XCTAssertGreaterThanOrEqual(size.height, 24)
        let negative = PTYPixelSize.of(cols: 80, rows: 24, cellWidth: -1, cellHeight: 0)
        XCTAssertEqual(negative.width, size.width)
        XCTAssertEqual(negative.height, size.height)
    }
}
