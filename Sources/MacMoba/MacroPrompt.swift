// Confirmation before a macro is sent.
//
// Asked when MultiExec will fan it out to several sessions, and whenever some
// of its lines run although "Press Return after sending" is off. Either way
// there is no shell prompt in between to notice the mistake, so this shows
// what runs and where before it happens.

import AppKit
import MacMobaCore

@MainActor
enum MacroPrompt {
    /// Sessions listed in full before collapsing to a count; a 40-host fleet
    /// should not produce a 40-line alert.
    private static let listedTargets = 8

    static func confirm(
        macro: MacroConfig,
        targets: [String],
        window: NSWindow?,
        onSuppress: @escaping () -> Void,
        completion: @escaping (Bool) -> Void
    ) {
        let runs = !macro.linesThatRun.isEmpty
        let several = targets.count > 1
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = several
            ? (runs ? "Run “\(macro.name)” on \(targets.count) sessions?"
                    : "Type “\(macro.name)” into \(targets.count) sessions?")
            : "Run “\(macro.name)”?"
        alert.informativeText = [
            several ? "MultiExec is on, so this goes to these sessions:" : "This goes to:",
            targetList(targets),
            macro.runsDespiteReturnOff
                ? "“Press Return after sending” is off, but every line break is a Return.\n\n"
                    + macro.runSummary()
                : PasteGuard.inspect(macro.command).preview,
        ].joined(separator: "\n\n")
        alert.addButton(withTitle: !several ? "Run"
                        : runs ? "Run on \(targets.count) Sessions" : "Send to \(targets.count) Sessions")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = runs
        // Not offered when it would not be honoured.
        if !macro.runsDespiteReturnOff {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Don’t ask again"
        }

        let handle: (NSApplication.ModalResponse) -> Void = { response in
            if alert.showsSuppressionButton, alert.suppressionButton?.state == .on { onSuppress() }
            completion(response == .alertFirstButtonReturn)
        }
        // Sheet rather than runModal(): a global modal takes the keyboard away
        // from the terminal, which is the bug that removed the logging alert.
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    private static func targetList(_ targets: [String]) -> String {
        var lines = targets.prefix(listedTargets).map { "  • \($0)" }
        if targets.count > listedTargets {
            lines.append("  • … and \(targets.count - listedTargets) more")
        }
        return lines.joined(separator: "\n")
    }
}
