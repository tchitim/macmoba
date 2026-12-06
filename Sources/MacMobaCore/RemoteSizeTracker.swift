// What size the far side believes the terminal to be.
//
// The remote learns the terminal's size from events: the PTY request at
// connect, then a window-change each time the grid changes. Events are edges,
// and an edge that goes missing is never repeated — the terminal engine
// reports a grid change exactly once, so a size that is lost, or that arrives
// behind a newer one, stays wrong until the user happens to resize the window.
//
// That is what a reconnect after sleep did (seen 2026-12-02 and 2026-12-04):
// the window was briefly on the laptop's own display while the external one
// woke, the session came back believing 155x52, and tmux drew into the corner
// of a 207x115 pane for as long as nobody touched the window.
//
// So the size is treated as state to converge on, not a stream of events to
// forward. This records what the remote was last told; the pane compares it
// with the terminal's real grid shortly after every connect and resize, and
// sends the difference.
//
// Checking only after events was not enough (3.10, seen 2026-12-05): the pane
// reconnected before its terminal had been measured, so those checks found
// nothing to compare and gave up; the resize events that should have followed
// never came, and the remote sat at a stale size for hours. So the pane also
// checks on a timer for as long as it is connected, through
// `reconcileIfSettled`, which acts only on a mismatch that has held still
// across two checks. A resize in flight belongs to the engine, whose
// notification is timed to reach the remote after the terminal has reflowed;
// sending the size ahead of it would let a full-screen program redraw
// against a grid that is not there yet.

public struct RemoteSizeTracker: Equatable, Sendable {
    public struct Size: Equatable, Sendable {
        public let cols: Int
        public let rows: Int
        public init(cols: Int, rows: Int) {
            self.cols = cols
            self.rows = rows
        }
    }

    /// The last size sent on the current connection; nil when nothing has
    /// been, or the connection is new.
    public private(set) var told: Size?
    /// A mismatch seen by the last settled check, waiting to be confirmed.
    private var pending: Size?

    public init() {}

    /// A new connection knows nothing the previous one was told.
    public mutating func connectionReplaced() {
        told = nil
        pending = nil
    }

    /// A size went out, by whatever route.
    public mutating func sent(cols: Int, rows: Int) {
        told = Size(cols: cols, rows: rows)
        pending = nil
    }

    /// The size to send so the remote matches `local`, or nil when it already
    /// does. `local` is nil while the terminal has not measured itself — there
    /// is then nothing true to say, and a guess would replace a right size
    /// with a wrong one.
    public mutating func reconcile(local: Size?) -> Size? {
        guard let local, local.cols > 0, local.rows > 0, local != told else { return nil }
        told = local
        pending = nil
        return local
    }

    /// Like `reconcile`, but only for a mismatch that has not moved since the
    /// previous call: the first sighting is remembered, the second acts.
    public mutating func reconcileIfSettled(local: Size?) -> Size? {
        guard let local, local.cols > 0, local.rows > 0, local != told else {
            pending = nil
            return nil
        }
        guard pending == local else {
            pending = local
            return nil
        }
        return reconcile(local: local)
    }
}
