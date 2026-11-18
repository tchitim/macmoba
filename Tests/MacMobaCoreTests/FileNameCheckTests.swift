import XCTest

@testable import MacMobaCore

/// The rename box is the one place a user's typing becomes part of a path on
/// another machine, so what it refuses matters more than what it accepts.
final class FileNameCheckTests: XCTestCase {
    func testOrdinaryNamesAreFine() {
        XCTAssertNil(FileNameCheck.rejection(for: "report.txt"))
        XCTAssertNil(FileNameCheck.rejection(for: "My Report (final).txt"))
        XCTAssertNil(FileNameCheck.rejection(for: ".bashrc"))
        XCTAssertNil(FileNameCheck.rejection(for: "資料夾"))
    }

    func testEmptyOrWhitespaceIsRefused() {
        XCTAssertNotNil(FileNameCheck.rejection(for: ""))
        XCTAssertNotNil(FileNameCheck.rejection(for: "   "))
    }

    /// A slash makes it a path, not a name: accepting it would move the file
    /// somewhere the user never asked for.
    func testASlashIsRefused() {
        let rejection = FileNameCheck.rejection(for: "sub/file.txt")
        XCTAssertNotNil(rejection)
        XCTAssertTrue(rejection!.contains("/"), rejection!)
    }

    /// "../../etc/passwd" is the reason this check exists.
    func testDotAndDotDotAreRefused() {
        XCTAssertNotNil(FileNameCheck.rejection(for: "."))
        XCTAssertNotNil(FileNameCheck.rejection(for: ".."))
        XCTAssertNotNil(FileNameCheck.rejection(for: "../secrets"),
                        "a traversal contains a slash and must be refused")
    }

    /// A NUL ends a C string, so anything after it would vanish on the way to
    /// the server — the name sent would not be the name typed.
    func testControlCharactersAreRefused() {
        XCTAssertNotNil(FileNameCheck.rejection(for: "file\u{0}.txt"))
        XCTAssertNotNil(FileNameCheck.rejection(for: "file\u{7}.txt"))
        XCTAssertNotNil(FileNameCheck.rejection(for: "line\nbreak.txt"))
    }

    func testTooLongIsRefused() {
        XCTAssertNil(FileNameCheck.rejection(for: String(repeating: "a", count: 255)))
        XCTAssertNotNil(FileNameCheck.rejection(for: String(repeating: "a", count: 256)))
    }

    /// Clashing with something already there would replace it, silently on
    /// some servers.
    func testAnExistingNameIsRefused() {
        let rejection = FileNameCheck.rejection(for: "taken.txt",
                                                existing: ["taken.txt", "other.txt"])
        XCTAssertNotNil(rejection)
        XCTAssertTrue(rejection!.contains("already exists"), rejection!)
    }

    /// Opening the box and pressing Rename without changing anything is not an
    /// error, even though the name obviously "already exists".
    func testRenamingToTheSameNameIsAllowed() {
        XCTAssertNil(FileNameCheck.rejection(for: "same.txt",
                                             existing: ["same.txt"],
                                             currentName: "same.txt"))
    }

    /// Surrounding spaces are almost always a paste accident, and a trailing
    /// space in a file name is invisible and maddening.
    func testSurroundingSpaceIsTrimmedNotRejected() {
        XCTAssertNil(FileNameCheck.rejection(for: "  spaced.txt  "))
        XCTAssertEqual(FileNameCheck.cleaned("  spaced.txt  "), "spaced.txt")
    }

    func testTrimmingIsAppliedBeforeTheClashCheck() {
        XCTAssertNotNil(FileNameCheck.rejection(for: " taken.txt ", existing: ["taken.txt"]))
    }

    // MARK: - names a server lists

    func testListedNamesThatCarryAPathAreUnsafe() {
        for bad in ["", ".", "..", "../x", "../../.zshenv", "/etc/passwd", "a/b", "a\u{0}b"] {
            XCTAssertFalse(FileNameCheck.isSafeListedName(bad), bad)
        }
        for good in ["a", ".zshenv", "..hidden", "my file.txt", "a\\b", "…"] {
            XCTAssertTrue(FileNameCheck.isSafeListedName(good), good)
        }
    }

    /// An FTP listing is the server's text; an entry naming a path is dropped.
    func testFTPListingDropsEntriesThatCarryAPath() {
        let mlsd = "type=file;size=1; ../../.zshenv\r\ntype=file;size=1; ok.txt\r\n"
            + "type=dir; /etc\r\n"
        XCTAssertEqual(FTPProtocol.parseListing(mlsd, isMLSD: true).map(\.name), ["ok.txt"])
        let list = "-rw-r--r-- 1 u g 1 Jan  1 00:00 ../.zshenv\r\n"
            + "-rw-r--r-- 1 u g 1 Jan  1 00:00 ok.txt\r\n"
        XCTAssertEqual(FTPProtocol.parseListing(list, isMLSD: false).map(\.name), ["ok.txt"])
    }
}

final class DownloadQuarantineTests: XCTestCase {
    func testMarkedFilesCarryTheQuarantineAttribute() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("quarantine-\(UUID().uuidString).command")
        FileManager.default.createFile(atPath: url.path, contents: Data("echo hi\n".utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertFalse(DownloadQuarantine.isMarked(url))
        DownloadQuarantine.mark(url)
        XCTAssertTrue(DownloadQuarantine.isMarked(url))
    }
}
