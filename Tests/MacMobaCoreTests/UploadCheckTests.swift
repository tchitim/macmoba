import XCTest

@testable import MacMobaCore

final class UploadCheckTests: XCTestCase {
    /// A server made of a dictionary. Records every write.
    private final class Server: RemoteFileService, @unchecked Sendable {
        enum Node { case file, folder, link(String), brokenLink, untyped }
        var tree: [String: Node]
        var gap = RemoteListing.Gap.none
        /// Present, but left out of listings.
        var hidden: Set<String> = []
        /// Answers `kind(of:)` cannot give.
        var unanswerable: Set<String> = []
        var failListing: Set<String> = []
        private(set) var listed: [String] = []
        private(set) var made: [String] = []
        private(set) var sent: [String: String] = [:]

        init(_ tree: [String: Node] = [:]) { self.tree = tree }

        /// `path` with any links along it followed.
        private func resolve(_ path: String) -> String {
            var at = ""
            for part in path.split(separator: "/") {
                at += "/" + part
                if case .link(let target)? = tree[at] { at = target }
            }
            return at
        }

        func realpath(_ path: String) async throws -> String { path == "." ? "/home" : path }
        func list(_ path: String) async throws -> [SFTPItem] {
            listed.append(path)
            if failListing.contains(path) { throw SFTPError.status(code: 3, message: "") }
            let real = resolve(path)
            return tree.compactMap { entry, node in
                guard (entry as NSString).deletingLastPathComponent == real, !hidden.contains(entry) else { return nil }
                var a = SFTPAttributes()
                switch node {
                case .file: a.permissions = 0o100644
                case .folder: a.permissions = 0o040755
                case .link, .brokenLink: a.permissions = 0o120777
                case .untyped: a.permissions = nil
                }
                return SFTPItem(name: (entry as NSString).lastPathComponent, longname: "", attributes: a)
            }
        }
        func listForUpload(_ path: String) async throws -> RemoteListing {
            RemoteListing(items: try await list(path), gap: gap)
        }
        func kind(of path: String) async throws -> RemoteKind {
            if unanswerable.contains(path) { return .unknown }
            switch tree[resolve(path)] {
            case .file, .untyped: return .file
            case .folder: return .directory
            default: return .missing
            }
        }
        func mkdir(_ path: String) async throws {
            if tree[path] != nil { throw SFTPError.status(code: 4, message: "") }
            tree[path] = .folder
            made.append(path)
        }
        func upload(localURL: URL, to remotePath: String,
                    progress: (@Sendable (UInt64, UInt64?) -> Void)?) async throws {
            sent[remotePath] = try String(contentsOf: localURL, encoding: .utf8)
        }
        func removeFile(_ path: String) async throws {}
        func removeDirectoryRecursively(_ path: String) async throws {}
        func rename(_ oldPath: String, to newPath: String) async throws {}
        func download(remotePath: String, to localURL: URL,
                      progress: (@Sendable (UInt64, UInt64?) -> Void)?) async throws {}
        func downloadDirectory(remotePath: String, to localURL: URL,
                               progress: (@Sendable (String, UInt64, UInt64?) -> Void)?) async throws {}
        func uploadDirectory(localURL: URL, to remotePath: String,
                             progress: (@Sendable (String, UInt64, UInt64?) -> Void)?) async throws {
            XCTFail("must send the checked list, never a folder")
        }
        func close() async {}
    }

    private var root = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    /// Paths ending in "/" are folders; a file holds its own path.
    private func local(_ paths: String...) throws {
        for path in paths {
            let url = root.appendingPathComponent(path)
            let folder = path.hasSuffix("/") ? url : url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !path.hasSuffix("/") { try path.write(to: url, atomically: true, encoding: .utf8) }
        }
    }

    private func check(_ dropped: [String], on server: Server) async throws -> UploadCheck {
        try await UploadCheck.run(dropped.map(root.appendingPathComponent), into: "/home", on: server)
    }

    /// Answer in order; returns the questions as "exists x", "unsure x", "twice x".
    private func review(_ check: UploadCheck, _ answers: TransferAnswer...) -> (UploadReview, [String]) {
        let review = UploadReview(check)
        var asked: [String] = [], left = answers
        while let (question, _) = review.next() {
            switch question {
            case .exists(let job): asked.append("exists " + job.name)
            case .unsure(let job): asked.append("unsure " + job.name)
            case .twice(let job, _): asked.append("twice " + job.name)
            }
            guard !left.isEmpty else { XCTFail("unexpected question \(asked)"); break }
            review.answer(left.removeFirst())
        }
        XCTAssertTrue(left.isEmpty, "not every answer was used: \(asked)")
        return (review, asked)
    }

    private func send(_ roots: [UploadRoot], to server: Server) async throws {
        for root in roots { try await root.send(to: server) }
    }

    // MARK: Files

    func testNothingThereMeansNoQuestion() async throws {
        try local("a.txt", "b.txt")
        let server = Server(["/home/c.txt": .file])
        let (r, asked) = review(try await check(["a.txt", "b.txt"], on: server))
        XCTAssertEqual(asked, [])
        XCTAssertEqual(r.result.map(\.name), ["a.txt", "b.txt"])
        try await send(r.result, to: server)
        XCTAssertEqual(server.sent, ["/home/a.txt": "a.txt", "/home/b.txt": "b.txt"])
    }

    func testAnswers() async throws {
        try local("a", "b", "c", "d")
        let server = Server(["/home/a": .file, "/home/b": .file, "/home/d": .file])
        let c = try await check(["a", "b", "c", "d"], on: server)
        XCTAssertEqual(review(c, .overwrite, .skip, .overwrite).0.result.map(\.name), ["a", "c", "d"])
        XCTAssertEqual(review(c, .overwriteAll).0.result.map(\.name), ["a", "b", "c", "d"])
        XCTAssertEqual(review(c, .skipAll).0.result.map(\.name), ["c"])
    }

    func testCancelSendsNothingAtAll() async throws {
        try local("a", "b", "c", "new/x")
        let server = Server(["/home/a": .file, "/home/b": .file])
        let (r, _) = review(try await check(["a", "b", "c", "new"], on: server), .overwrite, .cancel)
        XCTAssertTrue(r.cancelled)
        XCTAssertEqual(r.result, [])
    }

    func testNothingIsOfferedBeforeEveryAnswer() async throws {
        try local("a", "b")
        let r = UploadReview(try await check(["a", "b"], on: Server(["/home/b": .file])))
        XCTAssertEqual(r.result, [])
        XCTAssertNotNil(r.next())
        XCTAssertEqual(r.result, [])
    }

    func testAFailedListingIsNotAnEmptyFolder() async throws {
        try local("s/a", "s/sub/b")
        for path in ["/home", "/home/s", "/home/s/sub"] {
            let server = Server(["/home/s": .folder, "/home/s/sub": .folder])
            server.failListing = [path]
            do {
                _ = try await check(["s"], on: server)
                XCTFail("\(path) failed to list, and the check went on")
            } catch {}
        }
    }

    // MARK: Folders

    func testAFolderIsMergedAndOnlyItsClashesAsked() async throws {
        try local("s/a.txt", "s/new.txt", "s/one/a.txt", "s/two/a.txt", "s/three/a.txt", "s/three/empty/")
        let server = Server(["/home/s": .folder, "/home/s/a.txt": .file, "/home/s/one": .folder,
                             "/home/s/two": .folder, "/home/s/two/a.txt": .file])
        let (r, asked) = review(try await check(["s"], on: server), .skip, .overwrite)
        // Same leaf name in every folder: told apart by path.
        XCTAssertEqual(asked, ["exists s/a.txt", "exists s/two/a.txt"])
        XCTAssertEqual(r.result.count, 1, "one folder, one row")
        try await send(r.result, to: server)
        XCTAssertEqual(Set(server.sent.keys), ["/home/s/new.txt", "/home/s/one/a.txt",
                                               "/home/s/two/a.txt", "/home/s/three/a.txt"])
        XCTAssertEqual(server.made, ["/home/s/three", "/home/s/three/empty"], "empty folders too")
        XCTAssertFalse(server.listed.contains("/home/s/three"), "a new folder is not listed")
    }

    func testOnlyWhatWasCheckedIsSent() async throws {
        try local("s/a.txt")
        let server = Server()
        let (r, _) = review(try await check(["s"], on: server))
        try local("s/later.txt")
        try await send(r.result, to: server)
        XCTAssertEqual(Array(server.sent.keys), ["/home/s/a.txt"])
    }

    func testAFolderThatAppearedMeanwhileStopsTheUpload() async throws {
        try local("s/a.txt")
        let server = Server()
        let (r, _) = review(try await check(["s"], on: server))
        server.tree["/home/s"] = .folder
        server.tree["/home/s/a.txt"] = .file
        do { try await send(r.result, to: server); XCTFail("sent into an unchecked folder") } catch {}
        XCTAssertEqual(server.sent, [:])
    }

    func testLocalLinksInsideAFolderAreLeftOut() async throws {
        try local("s/a.txt", "secret.txt")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("s/link"),
                                                   withDestinationURL: root.appendingPathComponent("secret.txt"))
        let (r, _) = review(try await check(["s"], on: Server()))
        XCTAssertEqual(r.result.flatMap(\.files).map(\.name), ["s/a.txt"])
    }

    func testFileAgainstFolderIsSkippedAndReported() async throws {
        try local("x", "y/a", "ok")
        let server = Server(["/home/x": .folder, "/home/y": .file])
        let c = try await check(["x", "y", "ok"], on: server)
        XCTAssertEqual(c.skipped, [UploadSkip(name: "x", reason: .folderThere),
                                   UploadSkip(name: "y", reason: .fileThere)])
        XCTAssertEqual(review(c).0.result.map(\.name), ["ok"])
    }

    // MARK: Links on the server

    func testALinkCountsAsWhatItPointsAt() async throws {
        try local("current/a.txt", "current/b.txt", "f.txt")
        let server = Server(["/home/current": .link("/srv/v2"), "/srv/v2": .folder, "/srv/v2/a.txt": .file,
                             "/home/f.txt": .link("/srv/real.txt"), "/srv/real.txt": .file])
        let (r, asked) = review(try await check(["current", "f.txt"], on: server), .overwriteAll)
        XCTAssertEqual(asked, ["exists current/a.txt"])
        XCTAssertEqual(r.result.map(\.name), ["current", "f.txt"])
        XCTAssertEqual(r.result[0].newFolders, [], "merged into the folder behind the link")
    }

    func testALinkToNothingOrUnknownIsSkipped() async throws {
        try local("gone", "dir/a", "odd")
        let server = Server(["/home/gone": .brokenLink, "/home/dir": .brokenLink, "/home/odd": .link("/srv/odd")])
        server.unanswerable = ["/home/odd"]
        let c = try await check(["gone", "dir", "odd"], on: server)
        XCTAssertEqual(c.skipped.map(\.name), ["gone", "dir", "odd"])
        XCTAssertEqual(Set(c.skipped.map(\.reason)), [.brokenLink])
        XCTAssertEqual(review(c).0.result, [])
    }

    func testAnEntryWithoutATypeStillExists() async throws {
        try local("a")
        let c = try await check(["a"], on: Server(["/home/a": .untyped]))
        XCTAssertEqual(review(c, .skip).1, ["exists a"])
    }

    // MARK: Listings with gaps

    func testUnlistedDotfilesAreLookedUp() async throws {
        try local(".env", ".new", ".odd", ".d/x", "plain")
        let server = Server(["/home/.env": .file, "/home/.d": .folder, "/home/.d/x": .file, "/home/plain": .file])
        server.gap = .dotfiles
        server.hidden = ["/home/.env", "/home/.d", "/home/plain"]
        server.unanswerable = ["/home/.odd"]
        let (_, asked) = review(try await check([".env", ".new", ".odd", ".d", "plain"], on: server),
                                .overwrite, .overwrite, .overwrite)
        XCTAssertEqual(asked, ["exists .env", "unsure .odd", "exists .d/x"])
        server.gap = .anything
        let c = try await check(["plain"], on: server)
        XCTAssertEqual(review(c, .skip).1, ["exists plain"])
    }

    func testFTPListingGaps() {
        let entry = "-rw-r--r--   1 o g  1 Jan  2  2023 a.txt", dot = "drwxr-xr-x   2 o g  1 Jan  2  2023 ."
        func gap(_ lines: String...) -> RemoteListing.Gap {
            FTPProtocol.listingGap(lines.joined(separator: "\r\n"), isMLSD: false)
        }
        XCTAssertEqual(gap("total 4", dot, dot + ".", entry), .dotfiles, "-a can be ignored, so never certain")
        XCTAssertEqual(gap(entry), .dotfiles)
        XCTAssertEqual(gap(dot), .dotfiles)
        XCTAssertEqual(gap(), .anything)
        XCTAssertEqual(gap("01-02-23  03:04AM       <DIR>          docs"), .anything, "a dialect we cannot read")
        XCTAssertEqual(FTPProtocol.listingGap("type=cdir; .\r\ntype=pdir; ..\r\ntype=file;size=1; .env", isMLSD: true), .none)
        XCTAssertEqual(FTPProtocol.listingGap("garbage", isMLSD: true), .anything)
        XCTAssertEqual(FTPProtocol.parseMLSD("type=OS.unix=symlink; current")?.isSymlink, true)
    }

    func testWhatSIZEProves() {
        func kind(_ code: Int, _ text: String, _ supported: Bool = true) -> RemoteKind {
            FTPProtocol.kind(fromSIZE: .init(code: code, text: text), isSupported: supported)
        }
        XCTAssertEqual(kind(213, "10"), .file)
        XCTAssertEqual(kind(550, "Could not get file size."), .missing)
        XCTAssertEqual(kind(550, "Could not get file size.", false), .unknown)
        XCTAssertEqual(kind(550, "x: Permission denied"), .unknown)
        XCTAssertEqual(kind(550, "SIZE not allowed in ASCII mode"), .unknown)
        XCTAssertEqual(kind(500, "Unknown command"), .unknown)
        XCTAssertEqual(kind(450, "busy"), .unknown)
    }

    // MARK: One destination, two sources

    func testTwoSourcesForOneDestinationAreAsked() async throws {
        try local("x/a.txt", "y/a.txt", "z/a.txt")
        let server = Server()
        let c = try await check(["x/a.txt", "y/a.txt", "z/a.txt", "x/a.txt"], on: server)
        func chosen(_ answers: [TransferAnswer]) async throws -> String? {
            let r = UploadReview(c)
            for a in answers {
                guard case .twice? = r.next()?.question else { XCTFail("no question"); break }
                r.answer(a)
            }
            XCTAssertNil(r.next())
            let s = Server()
            try await send(r.result, to: s)
            XCTAssertLessThanOrEqual(r.result.count, 1, "never both at once")
            return s.sent["/home/a.txt"]
        }
        var got = try await chosen([.skip, .skip]); XCTAssertEqual(got, "x/a.txt")
        got = try await chosen([.overwrite, .skip]); XCTAssertEqual(got, "y/a.txt")
        got = try await chosen([.overwriteAll]); XCTAssertEqual(got, "z/a.txt")
        got = try await chosen([.skipAll]); XCTAssertEqual(got, "x/a.txt")
        got = try await chosen([.cancel]); XCTAssertNil(got)
    }

    func testReplaceAllBetweenSourcesDoesNotAnswerForTheServer() async throws {
        try local("x/s/a", "y/s/a", "y/s/b", "x/s/e/", "y/s/e/")
        let server = Server(["/home/s": .folder, "/home/s/a": .file, "/home/s/b": .file])
        let (r, asked) = review(try await check(["x/s", "y/s"], on: server), .overwriteAll, .overwrite, .skip)
        XCTAssertEqual(asked, ["twice s/a", "exists s/a", "exists s/b"])
        XCTAssertEqual(r.result.count, 1)
        XCTAssertEqual(r.result[0].newFolders, ["/home/s/e"], "created once")
        try await send(r.result, to: server)
        XCTAssertEqual(server.sent, ["/home/s/a": "y/s/a"])
    }

    func testAFileAndAFolderForOneDestination() async throws {
        try local("x/s", "y/s/a")
        let c = try await check(["x/s", "y/s"], on: Server())
        XCTAssertEqual(c.skipped, [UploadSkip(name: "s", reason: .mixedKinds)])
        XCTAssertEqual(review(c).0.result.flatMap(\.files).map(\.destinationPath), ["/home/s"])
    }

    // MARK: Cancelling, counting

    func testTheCheckpointStopsTheCheck() async throws {
        try local("s/a/b/c")
        struct Stop: Error {}
        let server = Server(["/home/s": .folder, "/home/s/a": .folder])
        do {
            _ = try await UploadCheck.run([root.appendingPathComponent("s")], into: "/home", on: server) {
                if $0 == "/home/s/a" { throw Stop() }
            }
            XCTFail("went on")
        } catch is Stop {}
        XCTAssertFalse(server.listed.contains("/home/s/a"))
    }

    func testRemainingCountsOnlyRealClashes() async throws {
        try local("a", "b", "c")
        let r = UploadReview(try await check(["a", "b", "c"], on: Server(["/home/a": .file, "/home/c": .file])))
        XCTAssertEqual(r.next()?.remaining, 1)
        r.answer(.skip)
        XCTAssertEqual(r.next()?.remaining, 0)
    }
}
