// Which panes MultiExec brings together, and which it hands back.
//
// Works on ids alone, so the rule that matters can be tested without a
// connection: whatever is gathered, every pane is still somewhere, once.

import Foundation

public struct PaneGathering: Equatable, Sendable {
    /// Panes pulled out of their own tabs, of every kind. A tab moves whole,
    /// so a remote desktop beside a shell comes along and has to go back too.
    public private(set) var gathered: Set<UUID> = []

    public init() {}

    public mutating func gather(_ panes: [UUID]) { gathered.formUnion(panes) }

    /// These panes are where the user wants them now; leave them there.
    public mutating func forget(_ panes: [UUID]) { gathered.subtract(panes) }

    /// The panes to move out of each tab, in order, and forget them all.
    /// A tab made up of gathered panes only keeps its first one: a tab with
    /// nothing in it is not a tab.
    public mutating func scatter(tabs: [[UUID]]) -> [[UUID]] {
        defer { gathered = [] }
        return tabs.map { panes in
            let moving = panes.filter(gathered.contains)
            return moving.count == panes.count ? Array(moving.dropFirst()) : moving
        }
    }

    /// Which windows to rearrange when MultiExec is switched in `window`. On
    /// tidies that one only. Off undoes every window, because broadcasting is
    /// app-wide and may be switched off somewhere else than it was switched on.
    public static func windowsToArrange<Window>(turningOn: Bool, in window: Window,
                                                all: [Window]) -> [Window] {
        turningOn ? [window] : all
    }
}
