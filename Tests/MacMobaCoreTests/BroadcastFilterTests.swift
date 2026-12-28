import XCTest

@testable import MacMobaCore

final class BroadcastFilterTests: XCTestCase {
    private func b(_ s: String) -> [UInt8] { Array(s.utf8) }
    private func s(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }

    /// What the other panes have received once the wait is over.
    private func passed(_ chunks: [String], from source: TerminalInputSource = .unknown) -> String {
        var filter = BroadcastFilter(), out: [UInt8] = []
        for chunk in chunks { out += filter.feed(b(chunk), from: source) }
        out += filter.giveUp()
        XCTAssertNil(filter.waiting)
        return s(out)
    }

    private let reports = [
        "\u{1B}[?62;22;52c", "\u{1B}[>1;10;0c", "\u{1B}[0n", "\u{1B}[12;1R", "\u{1B}[?997;1n",
        "\u{1B}[4;600;800t", "\u{1B}[48;24;80;600;800t", "\u{1B}[?2026;2$y", "\u{1B}[4;2$y", "\u{1B}[?1u",
        "\u{1B}P>|ghostty 1.3.1\u{1B}\\", "\u{1B}P1$r0m\u{1B}\\", "\u{1B}P1+r5463\u{1B}\\", "\u{1B}P!|00000000\u{1B}\\",
        "\u{1B}]11;rgb:0000/0000/0000\u{1B}\\", "\u{1B}]10;rgb:dddd/dddd/dddd\u{07}", "\u{1B}]4;1;rgb:ff/00/00\u{1B}\\",
        "\u{1B}]52;c;aGk=\u{1B}\\", "\u{1B}]lmy title\u{1B}\\", "\u{1B}_Gi=1;OK\u{1B}\\",
        "\u{1B}[I", "\u{1B}[O",
        "\u{1B}[<35;41;24M", "\u{1B}[<0;1;1m", "\u{1B}[32;10;20M", "\u{1B}[M !!",
    ]

    private let keys = [
        "a", "中文字", "\r", "\t", "\u{7F}", "\u{03}",
        "\u{1B}[A", "\u{1B}OA", "\u{1B}[1;5C", "\u{1B}[H", "\u{1B}[3~", "\u{1B}[Z",
        "\u{1B}OP", "\u{1B}OQ", "\u{1B}OR", "\u{1B}OS", "\u{1B}[15~", "\u{1B}[24~", "\u{1B}[1;2P", "\u{1B}[1;2Q",
        "\u{1B}[13;2~", "\u{1B}[13;3~", "\u{1B}[13;5~",
        "\u{1B}b", "\u{1B}\u{7F}", "\u{1B}\u{1B}[A", "\u{1B}é",
        "\u{1B}[27u", "\u{1B}[97;5u", "\u{1B}[97:65;2u", "\u{1B}[127;1:3u", "\u{1B}[1;2:3A", "\u{1B}[27;5;13~",
        "\u{1B}[200~x\u{1B}[201~",
    ]

    func testReportsAreKeptBack() {
        for report in reports {
            XCTAssertEqual(passed([report]), "", report.debugDescription)
            XCTAssertEqual(passed(["a" + report + "b"]), "ab", report.debugDescription)
        }
        XCTAssertEqual(passed([reports.joined()]), "")
        // Mode 1005. Not in the list above because cut in two it cannot be told
        // from X10 followed by a key, and then the key is what matters.
        XCTAssertEqual(passed(["\u{1B}[M \u{100}\u{101}", "a"]), "a")
    }

    func testKeysArePassedOn() {
        for key in keys { XCTAssertEqual(passed([key]), key, key.debugDescription) }
        XCTAssertEqual(passed([keys.joined()]), keys.joined())
    }

    func testCutInTwoAnywhereMakesNoDifference() {
        for (list, expected) in [(reports, ""), (keys, nil as String?)] {
            for item in list {
                let bytes = b(item)
                for cut in 1..<max(2, bytes.count) where cut < bytes.count {
                    var filter = BroadcastFilter()
                    var out = filter.feed(Array(bytes[..<cut]), from: .unknown)
                    out += filter.feed(Array(bytes[cut...]), from: .unknown)
                    out += filter.giveUp()
                    XCTAssertEqual(out, b(expected ?? item), "\(item.debugDescription) cut at \(cut)")
                }
            }
        }
    }

    // MARK: Esc and Alt

    func testEscAloneIsPassedOnAfterTheWait() {
        var filter = BroadcastFilter()
        XCTAssertEqual(filter.feed([0x1B], from: .unknown), [])
        XCTAssertNotNil(filter.waiting)
        XCTAssertEqual(filter.giveUp(), [0x1B])
        XCTAssertNil(filter.waiting)
        XCTAssertLessThanOrEqual(BroadcastFilter.patience, 0.1)
    }

    func testTypingRightAfterEscLosesNothingAndKeepsItsOrder() {
        XCTAssertEqual(passed(["\u{1B}", ":", "w", "q", "\r"]), "\u{1B}:wq\r")
        // Keys that happen to continue Esc into the start of a report.
        for typed in ["]]", "]hello", "]1", "]l", "[[", "[1", "[?", "P2", "Pasted", "_x", "[<x", "]11;"] {
            let chunks = ["\u{1B}"] + typed.map(String.init)
            XCTAssertEqual(passed(chunks), "\u{1B}" + typed, typed)
        }
        XCTAssertEqual(passed(["\u{1B}", "\u{1B}", "\u{1B}", "j"]), "\u{1B}\u{1B}\u{1B}j")
    }

    func testAltKeysThatStartLikeAReport() {
        for key in ["\u{1B}[", "\u{1B}]", "\u{1B}P", "\u{1B}_"] {
            XCTAssertEqual(passed([key]), key)
            XCTAssertEqual(passed([String(key.first!), String(key.last!)]), key)
        }
        XCTAssertEqual(passed(["\u{1B}[1;"]), "\u{1B}[1;", "undecided counts as the user's")
    }

    func testShiftF3IsNotACursorReport() {
        XCTAssertEqual(passed(["\u{1B}[13;2~"]), "\u{1B}[13;2~")
        XCTAssertEqual(passed(["\u{1B}[1;2R"]), "")
    }

    // MARK: Waiting

    func testAReportThatNeverEndsIsDroppedAndTypingGoesOn() {
        for start in ["\u{1B}]11;rgb:00", "\u{1B}[?62;2", "\u{1B}[<35;4", "\u{1B}P>|gho", "\u{1B}_Gi", "\u{1B}[M !"] {
            var filter = BroadcastFilter()
            XCTAssertEqual(filter.feed(b(start), from: .unknown), [])
            XCTAssertEqual(filter.giveUp(), [], start.debugDescription)
            XCTAssertEqual(filter.feed(b("ls\r"), from: .unknown), b("ls\r"))
        }
        XCTAssertEqual(passed(["\u{1B}]11;rgb:00", "l", "s", "\u{1B}"]), "ls\u{1B}", "typed while waiting")
    }

    func testTheDeadlineBelongsToTheFirstByte() {
        var filter = BroadcastFilter()
        _ = filter.feed(b("\u{1B}"), from: .unknown)
        let wait = filter.waiting
        _ = filter.feed(b("]1"), from: .unknown)
        XCTAssertEqual(filter.waiting, wait, "more bytes do not put it off")
        _ = filter.feed(b("1;x\u{07}\u{1B}"), from: .unknown)
        XCTAssertNotNil(filter.waiting)
        XCTAssertNotEqual(filter.waiting, wait, "another Esc waits for itself")
    }

    // MARK: Paste

    func testABracketedPasteIsNotRead() {
        let text = "one\r\u{1B}[?62c\u{1B}]11;x\u{07}\u{1B}[<35;1;1M\u{1B}中"
        // As libghostty sends it: marker, contents, marker.
        XCTAssertEqual(passed(["\u{1B}[200~", text, "\u{1B}[201~"]), "\u{1B}[200~" + text + "\u{1B}[201~")
        XCTAssertEqual(passed(["\u{1B}[200~" + text + "\u{1B}[20", "1~", "\u{1B}[I"]),
                       "\u{1B}[200~" + text + "\u{1B}[201~", "and reports are kept back again after it")
    }

    // MARK: Source, panes, reset

    func testAKnownSourceIsNotRead() {
        let mixed = reports.joined() + "x"
        XCTAssertEqual(passed([mixed], from: .terminal), "")
        XCTAssertEqual(passed([mixed], from: .user), mixed)
        var filter = BroadcastFilter()
        _ = filter.feed([0x1B], from: .unknown)
        XCTAssertEqual(filter.feed(b("[A"), from: .user), b("\u{1B}[A"), "queued behind the Esc")
    }

    func testTwoPanesDoNotCompleteEachOther() {
        var one = BroadcastFilter(), two = BroadcastFilter()
        XCTAssertEqual(one.feed(b("\u{1B}]11;rgb:0"), from: .unknown), [])
        XCTAssertEqual(two.feed(b("\u{1B}"), from: .unknown), [])
        XCTAssertEqual(one.feed(b("0/0/0\u{07}a"), from: .unknown), b("a"))
        XCTAssertEqual(two.feed(b("[A"), from: .unknown), b("\u{1B}[A"))
    }

    func testResetForgetsAWaitAndAPaste() {
        var filter = BroadcastFilter()
        _ = filter.feed(b("\u{1B}[200~half"), from: .unknown)
        filter.reset()
        XCTAssertEqual(filter.feed(b("\u{1B}[I"), from: .unknown), [], "not in the paste any more")
        _ = filter.feed(b("\u{1B}]11;"), from: .unknown)
        let wait = filter.waiting
        filter.reset()
        XCTAssertNil(filter.waiting)
        XCTAssertEqual(filter.feed(b("x"), from: .unknown), b("x"))
        _ = filter.feed([0x1B], from: .unknown)
        XCTAssertNotEqual(filter.waiting, wait, "an old deadline does not end a new wait")
    }
}
