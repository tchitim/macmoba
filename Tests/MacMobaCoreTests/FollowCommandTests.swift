import XCTest
@testable import MacMobaCore

final class FollowCommandTests: XCTestCase {

    func testPlainPath() {
        XCTAssertEqual(FollowCommand.command(path: "/var/log/syslog"),
                       "tail -n 100 -f -- '/var/log/syslog'")
    }

    func testLineCountIsHonoured() {
        XCTAssertEqual(FollowCommand.command(path: "/a", lines: 20),
                       "tail -n 20 -f -- '/a'")
    }

    /// A space in a path must not split into two arguments.
    func testPathWithSpaces() {
        XCTAssertEqual(FollowCommand.command(path: "/var/log/my app.log"),
                       "tail -n 100 -f -- '/var/log/my app.log'")
    }

    /// The one character single quotes cannot hold, spliced the standard way.
    /// Without this a path like a file called `it's.log` breaks out of the
    /// quotes and the rest of the path becomes shell code.
    func testPathWithASingleQuote() {
        XCTAssertEqual(FollowCommand.command(path: "/logs/it's.log"),
                       #"tail -n 100 -f -- '/logs/it'\''s.log'"#)
    }

    /// Metacharacters stay literal inside single quotes — a real concern,
    /// since a listing can name a file anything.
    func testPathWithMetacharacters() {
        let cmd = FollowCommand.command(path: "/tmp/$(rm -rf ~).log") ?? ""
        XCTAssertEqual(cmd, "tail -n 100 -f -- '/tmp/$(rm -rf ~).log'")
        // The dangerous substring survives only as literal text between quotes.
        XCTAssertTrue(cmd.contains("'/tmp/$(rm -rf ~).log'"))
    }

    /// `--` guards a path that begins with a dash from being read as options.
    func testLeadingDashPath() {
        let cmd = FollowCommand.command(path: "-rf") ?? ""
        XCTAssertTrue(cmd.contains("-f -- '-rf'"), cmd)
    }

    /// The command is typed into a shell, where Ctrl-C and a newline act
    /// whatever the quoting says. Such a name is refused.
    func testControlCharactersAreRefused() {
        XCTAssertNil(FollowCommand.command(path: "/tmp/a\u{03}id\r"))
        XCTAssertNil(FollowCommand.command(path: "/tmp/a\nid"))
        XCTAssertNil(FollowCommand.command(path: "/tmp/a\u{1B}[201~"))
    }

    /// On-connect commands are token-expanded before being typed. A file named
    /// with a token must come out as its literal name, not as session values
    /// pasted into the quoted string — the tab is named after the file, so
    /// `%name%` would otherwise re-insert the raw, unquoted name.
    func testTokensInAPathAreNotExpanded() throws {
        let path = "/tmp/x';id;'%name%"
        let cmd = try XCTUnwrap(FollowCommand.command(path: path))
        var session = SessionConfig(name: "Follow: x';id;'%name%", host: "h'$(id)", username: "u")
        session.group = "g';id;'"
        XCTAssertEqual(TokenExpander.expand(cmd, in: session), cmd)
        XCTAssertEqual(TokenExpander.expand(
            try XCTUnwrap(FollowCommand.command(path: "/a/%host%%username%%group%.log")),
            in: session), "tail -n 100 -f -- '/a/%''host%''%''username%''%''group%''.log'")
    }
}
