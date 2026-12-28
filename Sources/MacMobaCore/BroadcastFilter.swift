// Keeps a terminal's own output out of a broadcast.
//
// A terminal writes to its remote on its own account too: it answers queries
// (DA, cursor position, colours, XTVERSION) and reports the mouse and focus.
// Those concern the program that asked. Broadcast, they land in the other
// panes as if typed: `35;41;24M` at a zsh prompt, or worse, in an editor.
//
// SwiftTerm says which is which. libghostty has a single output callback, so
// there the bytes have to be read. Whatever is not recognised as a report is
// the user's: a stray report is noise, a lost keystroke is a wrong command.
//
// This decides only what the OTHER panes get. The pane itself is written to
// at once, always, by the caller.

import Foundation

public enum TerminalInputSource: Sendable {
    /// Typed or pasted.
    case user
    /// Produced by the terminal itself.
    case terminal
    /// The engine cannot say.
    case unknown
}

/// One per pane: the bytes of two panes must never complete each other.
public struct BroadcastFilter: Sendable {
    /// How long to wait for the rest of a sequence. Esc on its own is the
    /// first byte of every report, so this is also how late the other panes
    /// hear it; short enough not to notice in vim.
    public static let patience: TimeInterval = 0.05

    /// Bytes not yet decided on, starting at the ESC in question.
    private var pending: [UInt8] = []
    /// How many of them arrived together with that ESC.
    private var pendingHead = 0
    private var inPaste = false
    /// The last bytes of the paste so far, for an end marker cut in two.
    private var pasteTail: [UInt8] = []
    private var waits = 0

    public init() {}

    /// Identifies the current wait, nil when there is none. Call `giveUp()`
    /// once `patience` has passed and it is still the same.
    public var waiting: Int? { pending.isEmpty ? nil : waits }

    /// Forget everything: another connection, or broadcasting switched.
    public mutating func reset() {
        pending = []
        pendingHead = 0
        inPaste = false
        pasteTail = []
    }

    /// What to pass on now. Order is kept: anything that arrives during a wait
    /// queues behind it.
    public mutating func feed(_ bytes: [UInt8], from source: TerminalInputSource) -> [UInt8] {
        switch source {
        case .terminal: return []
        // Cannot be the rest of a report, so the wait is over.
        case .user: return giveUp() + bytes
        case .unknown: return read(bytes)
        }
    }

    /// The rest did not come. A report that had clearly begun is dropped;
    /// anything short of that was a key, such as Esc or Alt+[. What arrived
    /// after it is looked at afresh: it may be the user, typing meanwhile.
    public mutating func giveUp() -> [UInt8] {
        guard !pending.isEmpty else { return [] }
        let head = Array(pending[..<pendingHead]), rest = Array(pending[pendingHead...])
        pending = []
        pendingHead = 0
        var out: [UInt8] = []
        if case .unfinished(isReport: true) = Self.token(head, 0) {} else { out = head }
        if !rest.isEmpty { out += read(rest) + giveUp() }
        return out
    }

    // MARK: Reading

    private enum Token {
        /// Up to this index, and whose it is.
        case user(Int)
        case report(Int)
        case pasteStart(Int)
        case unfinished(isReport: Bool)
    }

    private static let esc: UInt8 = 0x1B
    private static let pasteEnd = Array("\u{1B}[201~".utf8)

    private mutating func read(_ bytes: [UInt8]) -> [UInt8] {
        let buffer = pending + bytes
        let oldHead = pendingHead
        pending = []
        var out: [UInt8] = []
        var i = 0
        while i < buffer.count {
            if inPaste {
                i = readPaste(buffer, from: i, into: &out)
                continue
            }
            guard buffer[i] == Self.esc else {
                out.append(buffer[i])
                i += 1
                continue
            }
            switch Self.token(buffer, i) {
            case .user(let end):
                out += buffer[i..<end]
                i = end
            case .report(let end):
                i = end
            case .pasteStart(let end):
                out += buffer[i..<end]
                i = end
                inPaste = true
                pasteTail = []
            case .unfinished:
                pending = Array(buffer[i...])
                pendingHead = i < oldHead ? oldHead - i : pending.count
                // The same ESC keeps its deadline; a new one gets its own.
                if i > 0 || oldHead == 0 { waits += 1 }
                return out
            }
        }
        pendingHead = 0
        return out
    }

    /// Everything up to the end marker is the user's, whatever it looks like.
    private mutating func readPaste(_ b: [UInt8], from start: Int, into out: inout [UInt8]) -> Int {
        for i in start..<b.count {
            out.append(b[i])
            pasteTail = Array((pasteTail + [b[i]]).suffix(Self.pasteEnd.count))
            if pasteTail == Self.pasteEnd {
                inPaste = false
                return i + 1
            }
        }
        return b.count
    }

    /// The sequence that starts with the ESC at `start`.
    private static func token(_ b: [UInt8], _ start: Int) -> Token {
        guard start + 1 < b.count else { return .unfinished(isReport: false) }
        switch b[start + 1] {
        case UInt8(ascii: "["): return csi(b, start)
        case UInt8(ascii: "]"): return string(b, start, allowsBell: true, isReport: isOSCReport)
        case UInt8(ascii: "P"): return string(b, start, allowsBell: false, isReport: isDCSReport)
        case UInt8(ascii: "_"): return string(b, start, allowsBell: false) {
            $0.first.map { $0 == UInt8(ascii: "G") }   // kitty graphics
        }
        // Esc, then something that is a sequence of its own.
        case esc: return .user(start + 1)
        default: return .user(start + 2)
        }
    }

    private static func csi(_ b: [UInt8], _ start: Int) -> Token {
        let first = start + 2
        guard first < b.count else { return .unfinished(isReport: false) }
        if b[first] == UInt8(ascii: "M") { return oldMouse(b, first + 1) }
        var i = first
        while i < b.count, (0x20...0x3F).contains(b[i]) { i += 1 }
        let body = b[first..<i]
        // CSI ? 1…, CSI > 1…, CSI < 1…: no key is encoded like this.
        let isPrivate = body.count > 1 && "<>?".utf8.contains(body.first!)
            && (0x30...0x39).contains(body[first + 1])
        guard i < b.count else { return .unfinished(isReport: isPrivate) }
        // Not a sequence after all.
        guard (0x40...0x7E).contains(b[i]) else { return .user(i) }
        let end = i + 1
        switch b[i] {
        case UInt8(ascii: "~") where body.elementsEqual("200".utf8): return .pasteStart(end)
        case UInt8(ascii: "M") where isPrivate, UInt8(ascii: "m") where isPrivate: return .report(end)
        case _ where isPrivate && body.first != UInt8(ascii: "<"): return .report(end)
        // Device attributes, status, cursor position, sizes, parameters. No key
        // clashes: both engines send a modified F3 as CSI 13;…~, not CSI 1;…R.
        case let final where "cnRtx".utf8.contains(final)
            && (0x30...0x39).contains(body.first ?? 0): return .report(end)
        case UInt8(ascii: "y") where body.last == UInt8(ascii: "$"): return .report(end)
        // Focus.
        case UInt8(ascii: "I") where body.isEmpty, UInt8(ascii: "O") where body.isEmpty:
            return .report(end)
        // The urxvt mouse format.
        case UInt8(ascii: "M") where !body.isEmpty: return .report(end)
        default: return .user(end)
        }
    }

    /// CSI M and then three characters: button, column, row. Bytes in the X10
    /// format, UTF-8 in its extension (mode 1005). Exactly three bytes are taken
    /// as X10: waiting for more could swallow a key, and an extended report is
    /// only misread if it is also cut short right there.
    private static func oldMouse(_ b: [UInt8], _ start: Int) -> Token {
        let left = b.count - start
        guard left >= 3 else { return .unfinished(isReport: true) }
        if left == 3 { return .report(b.count) }
        var i = start
        for _ in 0..<3 {
            guard i < b.count else { return .report(start + 3) }
            let isPair = (0xC2...0xDF).contains(b[i]) && i + 1 < b.count
                && (0x80...0xBF).contains(b[i + 1])
            i += isPair ? 2 : 1
        }
        return .report(i)
    }

    /// OSC, DCS and APC run to a terminator. Alt+] and the like start the same
    /// way, so it counts only once the contents look like an answer.
    private static func string(_ b: [UInt8], _ start: Int, allowsBell: Bool,
                               isReport: (ArraySlice<UInt8>) -> Bool?) -> Token {
        let first = start + 2
        var i = first
        while i < b.count, b[i] != esc, !(allowsBell && b[i] == 0x07) { i += 1 }
        guard let known = isReport(b[first..<i]) else {
            // Too little to tell, unless something else already follows.
            return i < b.count && !(b[i] == esc && i + 1 == b.count)
                ? .user(first) : .unfinished(isReport: false)
        }
        guard known else { return .user(first) }
        guard i < b.count else { return .unfinished(isReport: true) }
        if b[i] == 0x07 { return .report(i + 1) }
        guard i + 1 < b.count else { return .unfinished(isReport: true) }
        // Any other sequence cuts the string off and stands on its own.
        return .report(b[i + 1] == UInt8(ascii: "\\") ? i + 2 : i)
    }

    /// OSC 11;… answers and OSC l / L titles. Nil while it could be either.
    private static func isOSCReport(_ body: ArraySlice<UInt8>) -> Bool? {
        guard let first = body.first else { return nil }
        if first == UInt8(ascii: "l") || first == UInt8(ascii: "L") { return true }
        let rest = body.drop { (0x30...0x39).contains($0) }
        if rest.count == body.count { return false }
        return rest.first.map { $0 == UInt8(ascii: ";") }
    }

    /// `>|` XTVERSION, `!|` and `!~` DA3 and checksums, `$r` and `+r` settings.
    private static func isDCSReport(_ body: ArraySlice<UInt8>) -> Bool? {
        let rest = body.drop { (0x30...0x39).contains($0) || $0 == UInt8(ascii: ";") }.prefix(2)
        let markers = [">|", "!|", "!~", "$r", "+r"].map { Array($0.utf8) }
        if rest.count == 2 { return markers.contains(Array(rest)) }
        return rest.isEmpty || markers.contains { $0[0] == rest.first } ? nil : false
    }
}
