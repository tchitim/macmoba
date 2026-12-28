// Who receives broadcast input.
//
// MultiExec used to be all-or-nothing: every connected pane, everywhere. Once
// panes can be taken out of it, one question has a wrong answer that is easy
// to ship — what happens when you type into a pane you have EXCLUDED. Sending
// nowhere would mean a terminal that silently ignores you, so the pane you are
// typing in always receives its own keystrokes. And it goes no further: a pane
// outside the group neither hears the others nor speaks to them.

import Foundation

public struct BroadcastPane: Equatable, Sendable {
    public var id: UUID
    public var isConnected: Bool
    /// Whether the user has left this pane in the broadcast group.
    public var receivesBroadcast: Bool

    public init(id: UUID, isConnected: Bool, receivesBroadcast: Bool) {
        self.id = id
        self.isConnected = isConnected
        self.receivesBroadcast = receivesBroadcast
    }
}

/// Whether a pane is in the broadcast group, and if not, why. The two reasons
/// are kept apart because they end differently: a pane the user took out stays
/// out, one that was only opened while broadcasting comes back afterwards.
public struct BroadcastMembership: Equatable, Sendable {
    public private(set) var removedByUser = false
    public private(set) var openedWhileBroadcasting: Bool

    public init(openedWhileBroadcasting: Bool = false) {
        self.openedWhileBroadcasting = openedWhileBroadcasting
    }

    public var isMember: Bool { !removedByUser && !openedWhileBroadcasting }

    /// The antenna button. Whatever the user picks replaces both reasons.
    public mutating func toggle() {
        removedByUser = isMember
        openedWhileBroadcasting = false
    }

    public mutating func broadcastEnded() { openedWhileBroadcasting = false }
}

public enum BroadcastPolicy {
    /// Which panes a keystroke typed in `origin` should reach.
    ///
    /// - Every connected pane still in the group, in the order given.
    /// - Only the originating pane when that one is out of the group: typing
    ///   into a terminal must always reach that terminal, and leaving the
    ///   group means leaving it in both directions.
    /// - Never a disconnected pane; there is nothing to write to.
    public static func targets(typedIn origin: UUID?, panes: [BroadcastPane]) -> [UUID] {
        if let typed = panes.first(where: { $0.id == origin }), !typed.receivesBroadcast {
            return typed.isConnected ? [typed.id] : []
        }
        return panes.filter { $0.isConnected && $0.receivesBroadcast }.map(\.id)
    }

    /// True when the group is smaller than everything available, i.e. the
    /// user has taken something out and the UI should say so.
    public static func isPartial(_ panes: [BroadcastPane]) -> Bool {
        let connected = panes.filter(\.isConnected)
        guard !connected.isEmpty else { return false }
        return connected.contains { !$0.receivesBroadcast }
    }

    /// How many connected panes a keystroke would actually reach, for the
    /// confirmation shown before a macro goes out.
    public static func reach(_ panes: [BroadcastPane]) -> Int {
        panes.filter { $0.isConnected && $0.receivesBroadcast }.count
    }
}
