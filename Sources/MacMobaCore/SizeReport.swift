// Keeps a remote program from learning the terminal's size twice.
//
// A program on a PTY reads its size from the PTY, which the remote sets from
// our window-change requests. It can also ask the terminal itself with
// CSI 18 t, answered as CSI 8 ; rows ; cols t. The two travel separately: a
// window-change resizes the PTY at once, while the answer waits in the PTY's
// input until the program reads it. So an answer can be read after a newer
// resize, and a program that believes the answer is left at the older size.
//
// tmux 3.6 does exactly that (tty.c tty_resize, tty-keys.c tty_keys_winsz).
// Each time its PTY is resized and the PTY reports no pixel size, it asks the
// terminal, and takes the answer over the PTY until the next resize. MacMoba
// sent zero pixel sizes, so every resize made tmux ask, and an answer that
// lost the race left tmux drawing at a stale size: 99x35 in a 180x53 pane on
// 2026-12-09, 44x14 in a 159x48 one on 2026-12-10. Reproduced against tmux
// 3.6a with resize bursts: about one burst in thirty ended with tmux at a
// size its PTY did not have.
//
// 3.15 rewrote the answer to the size last sent and 3.17 followed a resize
// with a second answer. Neither could work: an answer correct when written
// is still stale when read after a newer resize, and tmux ignores an answer
// it is no longer waiting for.
//
// The fix has two halves. The PTY now carries a pixel size (see
// PTYPixelSize), so tmux has no reason to ask. And the answer is withheld
// from any remote that has a PTY size, so nothing can contradict the PTY:
// whatever asks, there is one source and it is the one we keep correct.

public enum SizeReport {
    /// `bytes` without any CSI 8 ; rows ; cols t report. Everything else is
    /// left as it is, including the pixel-size answer (CSI 4 ; h ; w t),
    /// which says nothing about the grid.
    public static func strip(_ bytes: [UInt8]) -> [UInt8] {
        // Cheap test first: almost every write is a keystroke.
        guard bytes.count >= 8, bytes.contains(0x1B) else { return bytes }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var changed = false
        var i = 0
        while i < bytes.count {
            if let end = reportEnd(bytes, at: i) {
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
