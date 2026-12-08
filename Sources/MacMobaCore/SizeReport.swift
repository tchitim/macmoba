// Keeps the terminal's answer to "how big are you?" in step with the PTY.
//
// A program can learn the terminal's size two ways: the PTY's window size,
// which the remote sets from our window-change requests, and asking the
// terminal itself with CSI 18 t, answered as CSI 8 ; rows ; cols t. tmux 3.6
// asks, and believes the answer over the PTY. Checked against tmux 3.6a on
// an isolated server: with the PTY at 180x53, one reply of 8;35;99 left the
// client at 99x35 until the next SIGWINCH.
//
// The two can disagree whenever the size changes while an answer is on its
// way, and on 2026-12-09 that happened: the PTY was 180x53, the terminal's
// own grid 180x53, and tmux drew in a 99x35 corner for minutes, which is
// the bug that 3.10-3.13 chased as a lost resize. Rewriting the reply to the
// size the PTY was last given makes the two sources agree by construction:
// whatever tmux reads, it reads the same thing.

public enum SizeReport {
    /// `bytes` with every CSI 8 ; rows ; cols t report replaced by one
    /// carrying `cols` and `rows`. Everything else is left as it is; a report
    /// split across two writes is left alone too, since it cannot be
    /// recognised here, and is no worse off than before.
    public static func rewrite(_ bytes: [UInt8], cols: Int, rows: Int) -> [UInt8] {
        // Cheap test first: almost every write is a keystroke.
        guard bytes.count >= 8, bytes.contains(0x1B) else { return bytes }
        let replacement = Array("\u{1B}[8;\(rows);\(cols)t".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var changed = false
        var i = 0
        while i < bytes.count {
            if let end = reportEnd(bytes, at: i) {
                out.append(contentsOf: replacement)
                changed = true
                i = end
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return changed ? out : bytes
    }

    /// The index just past a size report starting at `start`, or nil.
    private static func reportEnd(_ b: [UInt8], at start: Int) -> Int? {
        let prefix: [UInt8] = [0x1B, 0x5B, 0x38, 0x3B]  // ESC [ 8 ;
        guard start + prefix.count <= b.count,
              Array(b[start..<start + prefix.count]) == prefix else { return nil }
        var i = start + prefix.count
        func digits() -> Bool {
            let from = i
            while i < b.count, (0x30...0x39).contains(b[i]) { i += 1 }
            return i > from
        }
        guard digits(), i < b.count, b[i] == 0x3B else { return nil }
        i += 1
        guard digits(), i < b.count, b[i] == 0x74 else { return nil }
        return i + 1
    }
}
