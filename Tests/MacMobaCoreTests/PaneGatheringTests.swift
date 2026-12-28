import XCTest

@testable import MacMobaCore

final class PaneGatheringTests: XCTestCase {
    /// Move the panes `scatter` names out into tabs of their own.
    private func scattered(_ gathering: inout PaneGathering, _ tabs: [[UUID]]) -> [[UUID]] {
        let moves = gathering.scatter(tabs: tabs)
        let left = zip(tabs, moves).map { tab, moving in tab.filter { !moving.contains($0) } }
        return left + moves.joined().map { [$0] }
    }

    func testAMixedTabSurvivesGatheringAndScattering() throws {
        let home = UUID(), ssh = UUID(), vnc = UUID(), rdp = UUID(), web = UUID(), shell = UUID()
        let source = [ssh, vnc, rdp, web, shell]
        var gathering = PaneGathering()
        gathering.gather(source)

        let grid = try XCTUnwrap(GridLayout.order(of: [home] + source, terminals: [home, ssh]))
        XCTAssertEqual(grid, [home, ssh, vnc, rdp, web, shell])

        let after = scattered(&gathering, [grid])
        XCTAssertEqual(after.first, [home])
        XCTAssertEqual(after.flatMap { $0 }.count, 6, "each pane once")
        XCTAssertEqual(Set(after.flatMap { $0 }), Set(grid), "and none missing")
        XCTAssertTrue(after.allSatisfy { !$0.isEmpty })
    }

    func testPanesSplitByHandStayWhereTheyAre() {
        let a = UUID(), b = UUID(), c = UUID()
        var gathering = PaneGathering()
        gathering.gather([c])
        XCTAssertEqual(gathering.scatter(tabs: [[a, b, c], [UUID(), UUID()]]), [[c], []])
        XCTAssertTrue(gathering.gathered.isEmpty)
    }

    /// The pane they were gathered beside was closed meanwhile.
    func testATabOfGatheredPanesKeepsOne() {
        let a = UUID(), b = UUID()
        var gathering = PaneGathering()
        gathering.gather([a, b])
        XCTAssertEqual(gathering.scatter(tabs: [[a, b]]), [[b]])
    }

    func testForgettingOneTabLeavesTheOthersGathered() {
        let a = UUID(), b = UUID(), other = UUID()
        var gathering = PaneGathering()
        gathering.gather([a, b])
        gathering.forget([other])
        XCTAssertEqual(gathering.gathered, [a, b])
        gathering.forget([a])
        XCTAssertEqual(gathering.gathered, [b])
    }

    func testOnArrangesOneWindowAndOffArrangesAll() {
        XCTAssertEqual(PaneGathering.windowsToArrange(turningOn: true, in: "A", all: ["A", "B"]), ["A"])
        XCTAssertEqual(PaneGathering.windowsToArrange(turningOn: false, in: "B", all: ["A", "B"]), ["A", "B"])
    }

    func testAGridNeedsTwoTerminals() {
        let ssh = UUID(), vnc = UUID()
        XCTAssertNil(GridLayout.order(of: [ssh, vnc], terminals: [ssh]))
        XCTAssertNil(GridLayout.order(of: [ssh, ssh], terminals: [ssh]), "one pane listed twice is one")
        XCTAssertNil(GridLayout.order(of: [], terminals: []))
    }
}
