// The pixel size a PTY is given alongside its rows and columns.
//
// It must never be zero. tmux 3.6 treats a PTY with no pixel size as a
// terminal it has to question, and the answer to that question can arrive
// after a newer resize and leave tmux at the wrong size; see SizeReport.
// Terminal.app, iTerm and ssh from either all send one, which is why tmux
// behaves under them.

public enum PTYPixelSize {
    /// Used until the terminal has measured its own cells. The exact value
    /// matters only to a program scaling images, and any plausible one beats
    /// zero.
    public static let nominalCell = (width: 8, height: 16)

    /// The pixel size of a `cols` x `rows` grid of cells. A cell size of zero
    /// or less means "not measured" and takes the nominal one.
    public static func of(cols: Int, rows: Int,
                          cellWidth: Int = 0, cellHeight: Int = 0) -> (width: Int, height: Int) {
        let width = cellWidth > 0 ? cellWidth : nominalCell.width
        let height = cellHeight > 0 ? cellHeight : nominalCell.height
        return (max(cols, 0) * width, max(rows, 0) * height)
    }
}
