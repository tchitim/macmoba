// Where a macro goes, and what the user is told before it does.
//
// A macro can run commands on many hosts from one shortcut, so the rule for
// who receives it lives here, where it can be tested: the pane with the focus
// decides, nothing else in the tab does.

import Foundation

/// The pane a macro was fired at.
public enum MacroFocus: Equatable, Sendable {
    /// SSH, Telnet, serial: anything MultiExec can write to.
    case terminal(UUID)
    /// This Mac's own shell, which takes no part in broadcasting.
    case localShell(UUID, isRunning: Bool)
    /// A remote desktop or a web page: nothing to type into.
    case other
}

public enum MacroTarget: Equatable, Sendable {
    case localShell(UUID)
    case terminals([UUID])
    /// Nothing to send to. Never another pane instead.
    case none

    public var count: Int {
        switch self {
        case .localShell: return 1
        case .terminals(let ids): return ids.count
        case .none: return 0
        }
    }

    /// `panes` is every terminal in every window, as broadcasting sees them.
    public static func resolve(focus: MacroFocus?, broadcasting: Bool,
                               panes: [BroadcastPane]) -> MacroTarget {
        switch focus {
        case nil, .other:
            return .none
        case .localShell(let id, let isRunning):
            return isRunning ? .localShell(id) : .none
        case .terminal(let id):
            // The pane being looked at has to be alive, even while others
            // could still receive it.
            guard panes.contains(where: { $0.id == id && $0.isConnected }) else { return .none }
            return .terminals(broadcasting
                              ? BroadcastPolicy.targets(typedIn: id, panes: panes) : [id])
        }
    }
}

extension MacroConfig {
    /// The lines that run the moment the macro is sent.
    public var linesThatRun: [String] { Array(splitKeystrokes.dropLast()) }

    /// What is left at the prompt, or nil when every line runs.
    public var lineLeftAtPrompt: String? {
        splitKeystrokes.last.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "Press Return after sending" is off, yet some of it runs anyway: each
    /// line break is a Return. Always asked about, whatever the settings say.
    public var runsDespiteReturnOff: Bool { !sendReturn && !linesThatRun.isEmpty }

    private var splitKeystrokes: [String] { keystrokes.components(separatedBy: "\r") }

    /// Which lines run and which one waits, for the confirmation. Numbered, so
    /// a long macro can be cut short and still say which lines are which.
    public func runSummary(listing limit: Int = 8) -> String {
        func numbered(_ index: Int, _ line: String) -> String {
            let shown = PasteGuard.inspect(line).preview
            return "  \(index + 1). " + (shown.isEmpty ? "(empty line)" : shown)
        }
        let running = linesThatRun
        var parts = [running.count == 1 ? "Line 1 runs immediately:"
                                        : "Lines 1–\(running.count) run immediately:"]
        parts += running.prefix(limit).enumerated().map { numbered($0.offset, $0.element) }
        if running.count > limit { parts.append("  … and \(running.count - limit) more") }
        parts.append("")
        if let last = lineLeftAtPrompt {
            parts.append("Line \(running.count + 1) waits at the prompt:")
            parts.append(numbered(running.count, last))
        } else {
            parts.append("Nothing waits at the prompt.")
        }
        return parts.joined(separator: "\n")
    }
}
