import XCTest

@testable import MacMobaCore

final class InspectorDraftTests: XCTestCase {
    private struct WriteFailed: Error {}

    private func session(_ id: String, notes: String? = nil, tags: [String]? = nil) -> SessionConfig {
        var s = SessionConfig(id: id, name: id, host: "h", port: 22, username: "u",
                              authType: "password")
        s.notes = notes
        s.tags = tags
        return s
    }

    /// Save into `sessions` the way the app does, returning how many were written.
    @discardableResult
    private func save(_ drafts: inout InspectorDrafts, _ sessions: inout [SessionConfig]) -> Int {
        var written: [SessionConfig] = []
        drafts.save(into: sessions) { written = $0 }
        for s in written { sessions[sessions.firstIndex { $0.id == s.id }!] = s }
        drafts.sync(with: sessions)
        return written.count
    }

    func testSwitchingSavesToTheSessionItWasTypedFor() {
        var all = [session("a"), session("b", notes: "b's own")]
        var drafts = InspectorDrafts()
        drafts.select(all[0])
        drafts.edit(notes: "for a", for: "a")
        save(&drafts, &all)
        drafts.select(all[1])
        XCTAssertEqual(all[0].notes, "for a")
        XCTAssertEqual(all[1].notes, "b's own")
        XCTAssertEqual(drafts.current?.notes, "b's own")
    }

    func testALateEditForThePreviousSessionIsIgnored() {
        var drafts = InspectorDrafts()
        drafts.select(session("b", notes: "b"))
        drafts.edit(notes: "from a", for: "a")
        drafts.edit(tags: "from a", for: "a")
        XCTAssertEqual(drafts.current?.notes, "b")
        XCTAssertFalse(drafts.hasUnsaved)
    }

    func testLoadingIsNotAChange() {
        // Untidy stored values included: tidying them is not an edit.
        for s in [session("a"), session("a", notes: " x \n", tags: ["p", "P", " q "])] {
            var drafts = InspectorDrafts()
            drafts.select(s)
            XCTAssertFalse(drafts.hasUnsaved)
            drafts.save(into: [s]) { _ in XCTFail("nothing was typed") }
        }
    }

    func testOnlyTheChangedFieldIsWritten() {
        var all = [session("a", notes: "old", tags: ["old"])]
        var drafts = InspectorDrafts()
        drafts.select(all[0])
        drafts.edit(notes: "new", for: "a")
        // The editor changed the tags, and this draft has not heard about it.
        all[0].tags = ["prod"]
        var written: [SessionConfig] = []
        drafts.save(into: all) { written = $0 }
        XCTAssertEqual(written.map(\.notes), ["new"])
        XCTAssertEqual(written.map(\.tags), [["prod"]])
    }

    func testAnEditElsewhereShowsUpButDoesNotReplaceUnsavedText() {
        var all = [session("a", notes: "old", tags: ["old"])]
        var drafts = InspectorDrafts()
        drafts.select(all[0])
        drafts.edit(notes: "typing", for: "a")
        all[0].tags = ["prod"]
        all[0].notes = "from the editor"
        drafts.sync(with: all)
        XCTAssertEqual(drafts.current?.tags, "prod")
        XCTAssertEqual(drafts.current?.notes, "typing")
        save(&drafts, &all)
        XCTAssertEqual(all[0].notes, "typing")
        XCTAssertEqual(all[0].tags, ["prod"])
    }

    func testItsOwnSaveLeavesTheTextAsTyped() {
        var all = [session("a")]
        var drafts = InspectorDrafts()
        drafts.select(all[0])
        drafts.edit(tags: "prod, ", for: "a")
        drafts.edit(notes: "line\n", for: "a")
        XCTAssertEqual(save(&drafts, &all), 1)
        XCTAssertEqual(all[0].tags, ["prod"])
        XCTAssertEqual(all[0].notes, "line")
        XCTAssertEqual(drafts.current?.tags, "prod, ")
        XCTAssertEqual(drafts.current?.notes, "line\n")
        XCTAssertFalse(drafts.hasUnsaved)
        // Still true when something unrelated changes afterwards…
        all[0].host = "elsewhere"
        drafts.sync(with: all)
        XCTAssertEqual(drafts.current?.tags, "prod, ")
        // …and a real edit elsewhere still arrives.
        all[0].tags = ["prod", "web"]
        drafts.sync(with: all)
        XCTAssertEqual(drafts.current?.tags, "prod, web")
    }

    func testAFailedWriteLeavesTheDraftUnsaved() {
        var all = [session("a"), session("b")]
        var drafts = InspectorDrafts()
        drafts.select(all[0])
        drafts.edit(notes: "keep me", for: "a")
        XCTAssertThrowsError(try drafts.save(into: all) { _ in throw WriteFailed() })
        XCTAssertTrue(drafts.hasUnsaved)

        // Kept across a switch, a lock (no sessions) and an unlock.
        drafts.select(all[1])
        XCTAssertTrue(drafts.hasUnsaved)
        drafts.forgetSaved()
        drafts.sync(with: [])
        drafts.select(all[0])
        XCTAssertEqual(drafts.current?.notes, "keep me")
        XCTAssertEqual(save(&drafts, &all), 1)
        XCTAssertEqual(all[0].notes, "keep me")
        XCTAssertNil(all[1].notes)
        XCTAssertFalse(drafts.hasUnsaved)
    }

    func testADeletedSessionIsNotWrittenBack() {
        var drafts = InspectorDrafts()
        drafts.select(session("a"))
        drafts.edit(notes: "typed", for: "a")
        drafts.save(into: [session("b")]) { _ in XCTFail("a is gone, b is not its") }
    }

    func testClearingAFieldIsAChange() {
        var all = [session("a", notes: "x", tags: ["t"])]
        var drafts = InspectorDrafts()
        drafts.select(all[0])
        drafts.edit(notes: "", for: "a")
        drafts.edit(tags: "", for: "a")
        save(&drafts, &all)
        XCTAssertNil(all[0].notes)
        XCTAssertNil(all[0].tags)
    }

    func testLockingForgetsSavedTextOnly() {
        var drafts = InspectorDrafts()
        drafts.select(session("a", notes: "saved"))
        drafts.forgetSaved()
        XCTAssertNil(drafts.current)
        drafts.select(session("a", notes: "saved"))
        drafts.edit(notes: "not saved", for: "a")
        drafts.forgetSaved()
        XCTAssertEqual(drafts.current?.notes, "not saved")
    }
}
