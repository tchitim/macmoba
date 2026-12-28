import XCTest

@testable import MacMobaCore

final class MacroDeliveryTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID()

    private func pane(_ id: UUID, connected: Bool = true, inGroup: Bool = true) -> BroadcastPane {
        BroadcastPane(id: id, isConnected: connected, receivesBroadcast: inGroup)
    }

    private func resolve(_ focus: MacroFocus?, broadcasting: Bool = true,
                         _ panes: [BroadcastPane]) -> MacroTarget {
        MacroTarget.resolve(focus: focus, broadcasting: broadcasting, panes: panes)
    }

    // MARK: Who receives it

    func testATerminalFollowsTheBroadcastRules() {
        let panes = [pane(a), pane(b), pane(c, inGroup: false)]
        XCTAssertEqual(resolve(.terminal(a), panes), .terminals([a, b]))
        XCTAssertEqual(resolve(.terminal(a), broadcasting: false, panes), .terminals([a]))
    }

    /// One target, so nobody is asked about "2 sessions" that will not get it.
    func testAPaneOutOfTheGroupGetsItAlone() {
        let target = resolve(.terminal(c), [pane(a), pane(b), pane(c, inGroup: false)])
        XCTAssertEqual(target, .terminals([c]))
        XCTAssertEqual(target.count, 1)
    }

    /// Two shells in one tab: the focused one, not the first; and never the
    /// terminals beside it, broadcasting or not.
    func testALocalShellGetsItAlone() {
        XCTAssertEqual(resolve(.localShell(b, isRunning: true), [pane(a), pane(c)]), .localShell(b))
        XCTAssertEqual(resolve(.localShell(b, isRunning: false), [pane(a)]), .none)
    }

    func testARemoteDesktopOrPageGetsNothingAndNeitherDoesAnyoneElse() {
        XCTAssertEqual(resolve(.other, [pane(a), pane(b)]), .none)
        XCTAssertEqual(resolve(nil, [pane(a)]), .none)
    }

    func testADeadPaneDoesNotPassItOnToTheOthers() {
        XCTAssertEqual(resolve(.terminal(a), [pane(a, connected: false), pane(b)]), .none)
        XCTAssertEqual(resolve(.terminal(a), [pane(b)]), .none, "closed meanwhile")
    }

    /// What is compared after the user has confirmed.
    func testAnyChangeWhileAskingIsNoticed() {
        let asked = resolve(.terminal(a), [pane(a), pane(b)])
        XCTAssertEqual(resolve(.terminal(a), [pane(a), pane(b)]), asked)
        XCTAssertNotEqual(resolve(.terminal(a), [pane(a), pane(b, connected: false)]), asked)
        XCTAssertNotEqual(resolve(.terminal(a), [pane(a)]), asked)
        XCTAssertNotEqual(resolve(.terminal(a), [pane(a), pane(b), pane(c)]), asked)
        XCTAssertNotEqual(resolve(.terminal(a), broadcasting: false, [pane(a), pane(b)]), asked)
    }

    // MARK: What runs

    private func macro(_ command: String, sendReturn: Bool) -> MacroConfig {
        MacroConfig(name: "m", command: command, sendReturn: sendReturn)
    }

    func testOneLineWithoutReturnOnlyWaits() {
        let m = macro("hostname", sendReturn: false)
        XCTAssertEqual(m.linesThatRun, [])
        XCTAssertEqual(m.lineLeftAtPrompt, "hostname")
        XCTAssertFalse(m.runsDespiteReturnOff)
    }

    func testSeveralLinesWithoutReturnRunAllButTheLast() {
        let m = macro("one\r\ntwo\nthree", sendReturn: false)
        XCTAssertEqual(m.linesThatRun, ["one", "two"])
        XCTAssertEqual(m.lineLeftAtPrompt, "three")
        XCTAssertTrue(m.runsDespiteReturnOff)
        XCTAssertEqual(m.runSummary(), """
            Lines 1–2 run immediately:
              1. one
              2. two

            Line 3 waits at the prompt:
              3. three
            """)
    }

    /// A single line that ends in a line break runs too.
    func testATrailingLineBreakRunsEverything() {
        let m = macro("hostname\n", sendReturn: false)
        XCTAssertTrue(m.runsDespiteReturnOff)
        XCTAssertNil(m.lineLeftAtPrompt)
        XCTAssertTrue(m.runSummary().hasSuffix("Nothing waits at the prompt."))
    }

    func testWithReturnEverythingRunsAndIsNotSpecial() {
        let m = macro("one\ntwo", sendReturn: true)
        XCTAssertEqual(m.linesThatRun, ["one", "two"])
        XCTAssertNil(m.lineLeftAtPrompt)
        XCTAssertFalse(m.runsDespiteReturnOff)
    }

    /// Cut short, but never so that the waiting line goes unmentioned.
    func testALongMacroStillNamesTheLastLine() {
        let m = macro((1...20).map { "cmd\($0)" }.joined(separator: "\n"), sendReturn: false)
        let text = m.runSummary(listing: 3)
        XCTAssertTrue(text.hasPrefix("Lines 1–19 run immediately:"))
        XCTAssertTrue(text.contains("… and 16 more"))
        XCTAssertTrue(text.hasSuffix("Line 20 waits at the prompt:\n  20. cmd20"))
    }
}
