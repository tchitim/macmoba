import XCTest

@testable import MacMobaCore

/// UploadCheck against real servers: links, dotfiles and listings are where
/// they differ, and a made-up server only behaves the way we imagine.
///
///     UPLOAD_SERVERS="ssh:2224 ftp:2121" swift test --filter UploadInterop
///
/// on 127.0.0.1, user tester, password secret. Each needs, in the login folder:
///
///     mkdir -p up/real up/dir; echo old | tee up/a.txt up/.env up/real/a.txt up/dir/.env
///     ln -s real up/current; ln -s a.txt up/link.txt; ln -s nowhere up/broken
final class UploadInteropTests: XCTestCase {
    func testAgainstEachServer() async throws {
        let servers = (ProcessInfo.processInfo.environment["UPLOAD_SERVERS"] ?? "")
            .split(separator: " ").map { $0.split(separator: ":").map(String.init) }
        try XCTSkipIf(servers.isEmpty, "UPLOAD_SERVERS is not set")

        let local = FileManager.default.temporaryDirectory.appendingPathComponent("up-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: local) }
        for path in ["a.txt", ".env", ".brandnew", "new.txt", "link.txt", "broken", "real",
                     "current/a.txt", "current/b.txt", "dir/.env", "dir/.other", "fresh/deep/x", "a.dir/x"] {
            let url = local.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "new \(path)".write(to: url, atomically: true, encoding: .utf8)
        }
        try FileManager.default.createDirectory(at: local.appendingPathComponent("fresh/empty"),
                                                withIntermediateDirectories: true)
        let dropped = ["a.txt", ".env", ".brandnew", "new.txt", "link.txt", "broken", "real", "current", "dir", "fresh"]

        for server in servers {
            let config = SessionConfig(name: "up", host: "127.0.0.1", port: Int(server[1])!, username: "tester",
                                       authType: "password", password: "secret",
                                       kind: server[0] == "ftp" ? "ftp" : nil)
            let client: RemoteFileService = server[0] == "ftp"
                ? try await FTPClient.connect(config: config) : try await SFTPClient.connect(config: config)
            let home = FTPProtocol.join(try await client.realpath("."), "up")
            let check = try await UploadCheck.run(dropped.map(local.appendingPathComponent), into: home, on: client)
            XCTAssertEqual(check.skipped, [UploadSkip(name: "broken", reason: .brokenLink),
                                           UploadSkip(name: "real", reason: .folderThere)], "\(server)")
            let review = UploadReview(check)
            var asked: Set<String> = [], unsure: Set<String> = []
            while let (question, _) = review.next() {
                switch question {
                case .exists(let job): asked.insert(job.name)
                case .unsure(let job): unsure.insert(job.name)
                case .twice: XCTFail("nothing was dropped twice")
                }
                review.answer(.overwrite)
            }
            print("UPLOAD \(server): exists \(asked.sorted()) unsure \(unsure.sorted())")
            // A server that cannot be sure may say so, but never stay silent.
            let there: Set = ["a.txt", ".env", "link.txt", "current/a.txt", "dir/.env"]
            XCTAssertTrue(asked.union(unsure).isSuperset(of: there), "\(server) \(asked) \(unsure)")
            XCTAssertTrue(asked.isSubset(of: there), "\(server) \(asked)")
            XCTAssertTrue(unsure.allSatisfy { $0.contains("/.") || $0.hasPrefix(".") }, "\(server) \(unsure)")

            for root in review.result { try await root.send(to: client) }
            for path in ["current/b.txt", "real/b.txt", "fresh/deep/x", ".brandnew", "dir/.env"] {
                let copy = local.appendingPathComponent("back")
                try await client.download(remotePath: home + "/" + path, to: copy, progress: nil)
                let expected = path == "real/b.txt" ? "current/b.txt" : path
                XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "new \(expected)", "\(server)")
            }
            let empty = try await client.list(home + "/fresh/empty")
            XCTAssertEqual(empty.count, 0)
            await client.close()
        }
    }
}
