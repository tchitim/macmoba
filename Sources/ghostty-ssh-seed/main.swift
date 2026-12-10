// Seeds a throwaway vault with one SSH session, so the experimental
// libghostty SSH pane can be exercised without touching the real vault or
// this Mac's ~/.ssh. Test-only; see scripts/check-ghostty-ssh.sh.
//
// Port 2224 on purpose: 2222 is OpenSSHInteropTests' and a container parked
// there turns that suite from skipped into failing, which STATUS.md records
// as having happened before. 2223 belongs to the mosh environment.
import Foundation
import MacMobaCore

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let vault = Vault(fileURL: dir.appendingPathComponent("vault.json"))
_ = try vault.create(masterPassword: "testpassword123")
var data = try vault.getData()
data.sessions = [
    SessionConfig(name: "ghostty-ssh-test", host: "127.0.0.1", port: 2224,
                  username: "tester", password: "secret")
]
// An optional second argument is a command to run on connect. It adds two
// sessions that run it, for reproducing what tmux does when a tab connects
// in the background and is shown later.
if CommandLine.arguments.count > 2 {
    for name in ["tmux-a", "tmux-b"] {
        var session = SessionConfig(name: name, host: "127.0.0.1", port: 2224,
                                    username: "tester", password: "secret")
        session.onConnectCommands = CommandLine.arguments[2] + " " + name
        data.sessions.append(session)
    }
}
try vault.save(data)
print("seeded \(dir.path) with \(data.sessions.count) session(s)")
