// One terminal tab = one SwiftTerm view + one SSHConnection.
// The tab object is the SwiftTerm delegate: keystrokes -> ssh, ssh -> feed.

import AppKit
import Foundation
import MacMobaCore
import os
import SwiftTerm
import SwiftUI

final class TerminalTab: NSObject, ObservableObject, Identifiable {
    enum State: Equatable {
        case connecting
        case connected
        case closed(String)
    }

    let id = UUID()
    let config: SessionConfig
    /// SwiftTerm's view, or nil when libghostty is drawing this pane.
    ///
    /// Only the clipboard menu still needs it — it is reached through the
    /// AppKit responder chain and asks the concrete type. Building one anyway
    /// under the other engine was worse than useless: the Overview
    /// photographed that never-drawn view and showed a blank card.
    let termView: TerminalView?
    /// Everything else goes through here, so the engine can be swapped.
    let engine: any TerminalEngineView

    @Published var state: State = .connecting {
        didSet { broadcastFilter.reset() }
    }
    /// What of this pane's output the rest of the broadcast group may have.
    var broadcastFilter = BroadcastFilter()
    /// This pane rang the bell or resumed after silence while nobody was
    /// looking (cmux-style attention). Cleared when the pane gains focus.
    @Published private(set) var needsAttention = false
    /// Whether MultiExec writes to this pane. In by default, except when it is
    /// opened while broadcasting: it is then not in the grid, and typing into
    /// a host nobody is looking at has to be asked for.
    @Published var broadcastMembership: BroadcastMembership
    var receivesBroadcast: Bool { broadcastMembership.isMember }
    @Published var title: String

    /// Set by SessionTab: fired when this pane's terminal view gains focus.
    var onFocused: (() -> Void)?

    /// Whatever is carrying this pane — SSH or Telnet. The pane only ever
    /// writes, resizes and closes, so it does not need to know which.
    private(set) var connection: (any TerminalTransport)?
    /// Port forward backing a tunnelled Telnet session, closed with it.
    private var route: RemoteDesktopRoute?
    /// The X11 remote forward, when this session forwards X11; torn down on exit.
    private var x11Forward: RemoteForward?
    private weak var app: AppState?
    private var userClosed = false
    /// What the remote was last told its size is; see RemoteSizeTracker.
    private var remoteSize = RemoteSizeTracker()
    /// Bumped whenever a newer round of size checks supersedes the pending one.
    private var sizeCheckGeneration = 0
    /// Checks the remote's size while connected; see RemoteSizeTracker.
    private var sizeWatch: Timer?
    /// Ticks of `sizeWatch`, for the slower repeat of the remote size.
    fileprivate var sizeWatchTicks = 0
    /// The last size snapshot written to the log, so only changes are.
    private var loggedSizeSnapshot = ""
    /// Drives an expect/send login sequence, fed from `receive` until complete.
    /// Lives on the connection's receive thread; nil when there is no sequence.
    private let expectBox = ExpectBox()
    /// Watches the stream for bell / resumed-after-silence (cmux-style).
    private let attentionBox = AttentionBox()
    /// Detects and drives a ZMODEM download (a remote `sz`), saving to Downloads.
    private lazy var zmodemBox: ZModemBox = {
        let box = ZModemBox()
        box.onComplete = { [weak self] files in
            DispatchQueue.main.async { self?.saveZModemFiles(files) }
        }
        box.onSendComplete = { [weak self] name in
            DispatchQueue.main.async { self?.postStatus("ZMODEM: sent \(name).") }
        }
        box.onOffer = { [weak self] in
            DispatchQueue.main.async { self?.confirmZModemReceive() }
        }
        return box
    }()

    /// Push a local file to the remote over ZMODEM (launches `rz` there). Only
    /// meaningful for a live terminal session.
    @MainActor
    func sendFileViaZModem(_ url: URL) {
        guard state == .connected else { postStatus("Not connected.", isError: true); return }
        guard let data = try? Data(contentsOf: url) else {
            postStatus("Could not read \(url.lastPathComponent).", isError: true)
            return
        }
        postStatus("ZMODEM: sending \(url.lastPathComponent) …")
        zmodemBox.beginSend(name: url.lastPathComponent, data: [UInt8](data),
                            write: { [weak self] out in self?.connection?.write(Data(out)) })
    }
    /// Lock-protected: written on the main thread, read on the SSH event loop.
    private let loggerBox = LoggerBox()

    /// Where this pane's output is being written, if logging is on.
    var logURL: URL? { loggerBox.current?.url }

    @MainActor
    init(config: SessionConfig, app: AppState) {
        self.config = config
        self.app = app
        self.title = config.name
        self.broadcastMembership = BroadcastMembership(openedWhileBroadcasting: app.broadcastInput)
        if TerminalDefaults.usesGhosttyEngine() {
            self.termView = nil
            self.engine = GhosttyEngine()
        } else {
            let view = ClipboardTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
            self.termView = view
            self.engine = SwiftTermEngine(view: view)
        }
        // SwiftTerm keeps 500 lines unless told otherwise — a few seconds of a
        // build log.
        engine.engineSetScrollback(TerminalDefaults.scrollback())
        if let termView { TerminalRendering.apply(to: termView) }
        super.init()
        // So the clipboard can find this tab from the view again; see
        // SwiftTermEngine.owner.
        engine.engineOwner = self
        wireEngine()
        applyFont(size: app.terminalFontSize)
        engine.engineApplyTheme(app.theme)
    }

    /// Redial after the Mac wakes, but only when it makes sense: the pane must
    /// have dropped (a session that survived sleep keeps its shell and scrollback
    /// — do not throw that away), and the user must not have closed it. The
    /// caller waits a moment after wake so a dead socket has surfaced as closed.
    @MainActor
    func reconnectAfterWake() {
        guard WakeReconnectPolicy.shouldReconnect(wasConnectedAtSleep: true,
                                                  closedByUserSinceSleep: userClosed) else { return }
        if case .closed = state { connect() }
    }

    /// Type the session's startup commands into the shell, once it is up. Runs
    /// on every connect — including a reconnect after sleep or a dropped link —
    /// so the session comes back to the same place (its directory, its `tail`,
    /// its tmux) rather than a bare prompt. Sent straight to this connection,
    /// never broadcast. A short delay lets the login banner and prompt land
    /// first, so the commands are not swallowed or interleaved.
    @MainActor
    private func runOnConnectCommands() {
        // Replacement tokens (%host%, %username%…) resolve here, so a template's
        // script is filled in with this session's own values.
        let expanded = TokenExpander.expand(config.onConnectCommands, in: config)
        let keys = OnConnectScript.keystrokes(expanded)
        guard !keys.isEmpty else { return }
        let connectionAtSend = connection
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            // Only if still the same live connection — a fast reconnect must not
            // fire the previous attempt's script into the new shell.
            guard let self, self.connection === connectionAtSend,
                  self.state == .connected else { return }
            self.connection?.write(Data(keys.utf8))
        }
    }

    /// Bring up X11 over a remote forward and point the remote DISPLAY at it.
    /// Native ssh X11 is not possible on this SSH stack (NIOSSH has no x11
    /// channel), so this asks the server to listen on 127.0.0.1:(6000+N) and
    /// tunnels that back to XQuartz, then exports DISPLAY on the shell. Needs
    /// XQuartz running with TCP listening enabled.
    @MainActor
    private func startX11Forwarding() {
        guard X11Local.isXServerRunning else {
            postStatus("X11 forwarding: no local X server (start XQuartz).", isError: true)
            return
        }
        let display = X11Forwarding.defaultRemoteDisplay
        // The remote is handed a stand-in cookie; the tunnel swaps in the real
        // one on this side, so the real one is never typed into the far end.
        let standIn = X11AuthSwap.makeStandIn()
        let swap = X11Local.cookie().flatMap {
            X11AuthSwap(standInHex: standIn, realHex: $0)
        }
        let connectionAtSend = connection
        Task {
            do {
                let route = try await resolvedRoute()
                let cfg = X11Forwarding.remoteForwardConfig(sessionId: config.id, display: display)
                let forward = try await RemoteForward.start(
                    config: cfg, session: route.config, hostKeys: app?.hostKeyVerification,
                    x11Auth: swap)
                await MainActor.run {
                    // A reconnect may have replaced the connection while we set
                    // up; only drive the shell that asked for this.
                    guard self.connection === connectionAtSend, self.state == .connected else {
                        forward.stop()
                        return
                    }
                    self.x11Forward = forward
                    let setup = X11Forwarding.remoteSetup(
                        display: display, cookieHex: swap == nil ? nil : standIn)
                    self.connection?.write(Data((setup + "\n").utf8))
                }
            } catch {
                await MainActor.run { self.postStatus("X11 forwarding failed: \(error)", isError: true) }
            }
        }
    }

    /// What the status bar names as the far end. Mosh shows user@host too: it
    /// is an SSH login, and leaving the user out makes a failed login harder
    /// to diagnose.
    var statusTarget: String {
        if config.sessionKind == .serial {
            return "\(config.host) @ \(config.serialSettings.baud) \(config.serialSettings.formatString)"
        } else if config.sessionKind.authenticatesOverSSH {
            return "\(config.username)@\(config.host):\(config.port)"
        } else {
            return "\(config.host):\(config.port)"
        }
    }

    @MainActor
    func connect() {
        userClosed = false
        state = .connecting
        // A fresh attempt starts with a clean message area; connection progress
        // itself is the status bar's persistent left side, driven by `state`.
        clearStatus()
        // A reconnect reuses this pane's terminal, and a session that dropped
        // while a full-screen program was running left its modes on.
        engine.engineResetInputModes()
        let grid = engine.engineGrid
        let cell = engine.engineCellPixels ?? (0, 0)
        // Whatever the last connection was told, this one has not been.
        remoteSize.connectionReplaced()
        sizeCheckGeneration += 1
        Task {
            do {
                let conn: any TerminalTransport
                switch config.sessionKind {
                case .telnet: conn = try await connectTelnet(cols: grid.cols, rows: grid.rows)
                case .rlogin: conn = try await connectRlogin(cols: grid.cols, rows: grid.rows)
                case .mosh:   conn = try await connectMosh(cols: grid.cols, rows: grid.rows)
                case .serial: conn = try connectSerial()
                default:      conn = try await connectSSH(cols: grid.cols, rows: grid.rows,
                                                           cellWidth: cell.0, cellHeight: cell.1)
                }
                self.connection = conn
                self.state = .connected
                // The view may have been laid out while we were connecting —
                // so ask the engine again rather than resending the size read
                // before the dial. With SwiftTerm the two are almost always
                // equal, because its view has a real size straight away; a
                // libghostty surface has not measured itself until it reaches
                // a window, so the stale value left every session at 80x24.
                //
                // Neither read is the last word. A reconnect after sleep can
                // run while the window is still on its way back to the
                // display it lives on, and the resize that reports its
                // arrival may already have been delivered — to the connection
                // this one replaces. So record what the PTY request said and
                // keep checking for a moment; see scheduleRemoteSizeChecks.
                self.remoteSize.sent(cols: grid.cols, rows: grid.rows)
                self.reconcileRemoteSize()
                self.scheduleRemoteSizeChecks()
                self.startSizeWatch()
                self.runOnConnectCommands()
                // Expect/send runs off the receive thread as output arrives;
                // arm it here so the first prompt is already being watched for.
                self.expectBox.start(self.config.expectSequence)
                if self.config.x11Forwarding == true,
                   self.config.sessionKind.authenticatesOverSSH {
                    self.startX11Forwarding()
                }
            } catch {
                // The failure reason travels in the state itself; the status
                // bar turns red and offers the full text in a popover.
                self.state = .closed("\(error)")
            }
        }
    }

    /// The target and its jump chain with both shared credentials and any
    /// password-manager references (op://, cmd:) resolved — ready for the SSH
    /// layer, which only ever sees literal secrets.
    private func resolvedRoute() async throws -> (config: SessionConfig, jumps: [SessionConfig]) {
        let resolvedConfig = try await SecretResolver.resolve(session: config)
        var chain: [SessionConfig] = []
        if let app { chain = await app.jumpChain(for: config) }
        let resolvedChain = try await SecretResolver.resolve(sessions: chain)
        return (resolvedConfig, resolvedChain)
    }

    private func connectSSH(cols: Int, rows: Int,
                            cellWidth: Int, cellHeight: Int) async throws -> any TerminalTransport {
        let route = try await resolvedRoute()
        // A tmux launch keys on the SAVED session id, not this pane's runtime
        // id, so a reattach survives even an app relaunch — the strongest form
        // of "tmux survives the client". Pane index 0: two splits of one saved
        // session both attach the same tmux session and mirror, which is
        // tmux's own behaviour for `new-session -A`, not a bug to design around
        // here. A distinct per-split name is a later refinement.
        let launch = TmuxLaunch.launchCommand(
            enabled: config.useTmux == true,
            sessionID: config.id, paneIndex: 0,
            explicitName: config.tmuxSession)
        return try await SSHConnection.connect(
            config: route.config,
            cols: cols,
            rows: rows,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            hostKeys: app?.hostKeyVerification,
            jumps: route.jumps,
            launchCommand: launch,
            onData: { [weak self] data in self?.receive(data) },
            onExit: { [weak self] reason in
                DispatchQueue.main.async { self?.handleExit(reason) }
            }
        )
    }

    /// Telnet has no authentication and no encryption of its own, so the only
    /// privacy available is an SSH session underneath it — the same port
    /// forward VNC and RDP use.
    private func connectTelnet(cols: Int, rows: Int) async throws -> any TerminalTransport {
        // open() handles the no-jump case itself, reporting the direct address.
        // Only the SSH gateways need secrets resolved — Telnet has no login.
        let chain = try await resolvedRoute().jumps
        let opened = try await RemoteDesktopRoute.open(
            target: config,
            via: chain.last,
            viaHops: chain.dropLast().map { $0 },
            hostKeys: app?.hostKeyVerification)
        self.route = opened
        var target = config
        target.host = opened.host
        target.port = opened.port
        return try await TelnetConnection.connect(
            config: target,
            cols: cols,
            rows: rows,
            onData: { [weak self] data in self?.receive(data) },
            onExit: { [weak self] reason in
                DispatchQueue.main.async { self?.handleExit(reason) }
            }
        )
    }

    /// Rlogin, tunnelled through the SSH jump chain exactly like Telnet — it is
    /// cleartext, so making the hop private matters. `RemoteDesktopRoute` gives a
    /// local address to dial when there is a gateway.
    private func connectRlogin(cols: Int, rows: Int) async throws -> any TerminalTransport {
        let chain = try await resolvedRoute().jumps
        let opened = try await RemoteDesktopRoute.open(
            target: config,
            via: chain.last,
            viaHops: chain.dropLast().map { $0 },
            hostKeys: app?.hostKeyVerification)
        self.route = opened
        var target = config
        target.host = opened.host
        target.port = opened.port
        return try await RloginConnection.connect(
            config: target,
            localUser: NSUserName(),
            cols: cols,
            rows: rows,
            onData: { [weak self] data in self?.receive(data) },
            onExit: { [weak self] reason in
                DispatchQueue.main.async { self?.handleExit(reason) }
            })
    }

    /// A serial line: open the device in `host` at the session's baud/format.
    /// No network, no login — the terminal just talks to whatever is on the wire.
    private func connectSerial() throws -> any TerminalTransport {
        try SerialConnection.connect(
            device: config.host,
            settings: config.serialSettings,
            onData: { [weak self] data in self?.receive(data) },
            onExit: { [weak self] reason in
                DispatchQueue.main.async { self?.handleExit(reason) }
            })
    }

    /// Mosh in two steps: SSH once to start `mosh-server` and read back the UDP
    /// port and session key, then hand those to the bundled mosh-client, which
    /// speaks SSP over UDP from then on. The SSH connection is not kept — that
    /// is the point of Mosh, the session outlives the TCP one that started it.
    private func connectMosh(cols: Int, rows: Int) async throws -> any TerminalTransport {
        await MainActor.run { postStatus("Starting mosh-server over SSH ...") }
        let route = try await resolvedRoute()
        let output = try await SSHConnection.runCommand(
            MoshBootstrap.serverCommand(),
            config: route.config,
            hostKeys: app?.hostKeyVerification,
            jumps: route.jumps)
        let session = try MoshBootstrap.parse(output)
        await MainActor.run {
            postStatus("Connected to UDP port \(session.port); roaming enabled.")
        }
        return try MoshTransport(
            session: session,
            host: MoshBootstrap.datagramHost(for: config),
            cols: cols,
            rows: rows,
            onData: { [weak self] data in self?.receive(data) },
            onExit: { [weak self] reason in
                DispatchQueue.main.async { self?.handleExit(reason) }
            })
    }

    private func receive(_ data: Data) {
        loggerBox.current?.append(data)
        if let trigger = attentionBox.observe([UInt8](data)) {
            DispatchQueue.main.async { [weak self] in self?.applyAttention(trigger) }
        }
        // A remote `sz` turns the stream into a ZMODEM download; once that is
        // detected the bytes are the protocol's, not terminal output.
        if zmodemBox.handle([UInt8](data), write: { [weak self] out in self?.connection?.write(Data(out)) }) {
            return
        }
        // Feed the expect/send sequence, if one is running, and type its
        // responses back into the same connection.
        if expectBox.isActive {
            let text = String(decoding: data, as: UTF8.self)
            for send in expectBox.feed(text) {
                connection?.write(Data(send.utf8))
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.engine.engineFeed(ArraySlice([UInt8](data)))
        }
    }

    /// The remote announced a ZMODEM download. The announcement is only four
    /// bytes of output — a `cat`ed file or a login banner can carry them — so
    /// nothing is received until the user says so, with Cancel as the default.
    @MainActor
    private func confirmZModemReceive() {
        let answer: (Bool) -> Void = { [weak self] accept in
            guard let self else { return }
            self.zmodemBox.answerOffer(accept: accept) { [weak self] out in
                self?.connection?.write(Data(out))
            }
            if !accept { self.postStatus("ZMODEM: download declined.") }
        }
        guard let window = engine.engineView.window else { answer(false); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Receive files over ZMODEM?"
        alert.informativeText = "\(config.name) is offering to send files (a remote "
            + "“sz”). They will be saved to your Downloads folder.\n\n"
            + "If you did not start a download, choose Cancel."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Receive")
        alert.beginSheetModal(for: window) { response in
            answer(response == .alertSecondButtonReturn)
        }
    }

    /// Write the files a ZMODEM download delivered into ~/Downloads.
    @MainActor
    private func saveZModemFiles(_ files: [ZModemReceiver.ReceivedFile]) {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        var saved: [String] = []
        for file in files {
            guard let dir else { continue }
            // The name is the sender's. It becomes one path component, and it
            // never replaces a file that is already there.
            let url = ZModemBox.freshURL(in: dir, forRemoteName: file.name)
            do {
                try file.data.write(to: url, options: .withoutOverwriting)
                DownloadQuarantine.mark(url)
                saved.append(url.lastPathComponent)
            } catch {}
        }
        if saved.isEmpty {
            postStatus("ZMODEM: transfer finished but nothing could be saved.", isError: true)
        } else {
            postStatus("ZMODEM: saved \(saved.joined(separator: ", ")) to Downloads.")
        }
    }

    @MainActor
    private func handleExit(_ reason: String) {
        guard state == .connected || state == .connecting else { return }
        stopSizeWatch()
        // The reason travels in the state; the status bar shows it persistently.
        state = .closed(reason)
        x11Forward?.stop()
        x11Forward = nil
    }

    func disconnect() {
        userClosed = true
        sizeWatch?.invalidate()
        sizeWatch = nil
        stopLogging()
        connection?.close()
        connection = nil
        route?.close()
        route = nil
        x11Forward?.stop()
        x11Forward = nil
    }

    /// Toggle output logging for this pane. Returns the log file when starting.
    @MainActor
    @discardableResult
    func toggleLogging() -> URL? {
        if loggerBox.current != nil {
            stopLogging()
            postStatus("Session logging stopped.")
            return nil
        }
        guard let logger = SessionLogger(sessionName: config.name) else {
            postStatus("Could not create log file.", isError: true)
            return nil
        }
        // Include what is already on screen, so the log starts with the
        // history you can see rather than only what happens next.
        logger.appendScrollback(dumpScrollback())
        loggerBox.set(logger)
        postStatus("Logging to \(logger.url.path)")
        return logger.url
    }

    /// Plain text of the whole buffer (scrollback + visible screen).
    @MainActor
    func dumpScrollback() -> String {
        engine.engineDumpText()
    }

    private func stopLogging() {
        loggerBox.current?.close()
        loggerBox.set(nil)
    }

    // MARK: - Image paste to remote

    /// A pasted screenshot becomes a file on the remote and its path appears in
    /// the prompt — nothing is "run": the user keeps composing (for an agent,
    /// usually) and presses Return themselves.
    @MainActor
    func pasteImageToRemote(_ png: Data, fileExtension: String = "png") {
        guard state == .connected else {
            postStatus("Not connected — image not uploaded.", isError: true)
            return
        }
        postStatus("Uploading pasted image…")
        let stamp = Int(Date().timeIntervalSince1970)
        Task {
            do {
                let route = try await resolvedRoute()
                let path = try await RemotePasteUpload.upload(
                    data: png, fileName: "paste-\(stamp).\(fileExtension)",
                    config: route.config, jumps: route.jumps,
                    hostKeys: app?.hostKeyVerification)
                await MainActor.run {
                    self.connection?.write(Data(path.utf8))
                    // Says that a FILE was made, and that it will go away.
                    //
                    // The old wording named the path and stopped there, which
                    // reads as "your paste worked" rather than "a file now
                    // exists on that machine". The person this was written for
                    // pasted screenshots for weeks, thought they had never
                    // used the feature, and found the directory by accident:
                    // they were pasting an image expecting an attachment and
                    // getting a path, with no hint anything had been written.
                    let name = (path as NSString).lastPathComponent
                    self.postStatus("Screenshot uploaded as \(name) — "
                                    + "kept on the remote for 7 days")
                }
            } catch {
                await MainActor.run {
                    self.postStatus("Image paste failed: \(error)", isError: true)
                }
            }
        }
    }

    // MARK: - Attention (cmux-style)

    /// A trigger only matters when nobody is looking at this pane: while it is
    /// focused in the key window of an active app, the user IS the attention.
    @MainActor
    private func applyAttention(_ trigger: AttentionDetector.Trigger) {
        let activelyWatched = NSApp.isActive
            && engine.engineHasKeyboardFocus
        guard !activelyWatched else { return }
        needsAttention = true
        // Away from the app entirely → a system notification carries the pane
        // back into view; inside the app the tab badge is enough.
        if !NSApp.isActive {
            let reason: String
            switch trigger {
            case .bell: reason = "rang the bell"
            case .resumedAfterSilence(let s): reason = "resumed output after \(Int(s))s of silence"
            }
            AttentionNotifier.post(title: title, body: "\(statusTarget) \(reason)", paneID: id)
        }
    }

    @MainActor
    func clearAttention() {
        if needsAttention { needsAttention = false }
    }

    // MARK: - Status messages (P0-2)
    //
    // App-generated messages go to the pane's status bar, never into the
    // terminal buffer: the scrollback carries only what the remote actually
    // sent, so ⌘F finds real output and reconnects leave no debris behind.

    /// One transient message for the pane's status bar.
    struct PaneStatus: Equatable {
        enum Level { case info, error }
        let text: String
        let level: Level
    }

    /// The message currently showing, if any. Transient — the persistent left
    /// side of the bar derives from `state` directly.
    @Published private(set) var status: PaneStatus?
    private var statusQueue: [PaneStatus] = []
    private var statusDismiss: DispatchWorkItem?
    private var statusHovered = false

    /// Show `text` briefly in the status bar. Messages queue rather than
    /// overwrite, so two quick events both get read.
    @MainActor
    func postStatus(_ text: String, isError: Bool = false) {
        statusQueue.append(PaneStatus(text: text, level: isError ? .error : .info))
        pumpStatus()
    }

    /// The bar hovers-to-hold: pausing dismissal keeps a message readable.
    @MainActor
    func setStatusHovered(_ hovering: Bool) {
        statusHovered = hovering
        if hovering {
            statusDismiss?.cancel()
        } else if status != nil {
            scheduleStatusDismiss(after: 2)
        }
    }

    @MainActor
    private func pumpStatus() {
        guard status == nil, !statusQueue.isEmpty else { return }
        status = statusQueue.removeFirst()
        if !statusHovered { scheduleStatusDismiss(after: 4) }
    }

    @MainActor
    private func scheduleStatusDismiss(after seconds: TimeInterval) {
        statusDismiss?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.status = nil
            self?.pumpStatus()
        }
        statusDismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    @MainActor
    private func clearStatus() {
        statusDismiss?.cancel()
        statusQueue.removeAll()
        status = nil
    }
}

// MARK: - SwiftTerm delegate

extension TerminalTab {
    /// Hooks this tab up to whichever engine is drawing it.
    ///
    /// These were SwiftTerm delegate methods. The bodies are unchanged; only
    /// the way they are reached is — so a second engine can deliver the same
    /// events without this file naming its types.
    @MainActor
    func wireEngine() {
        engine.engineOnInput = { [weak self] data, source in
            guard let self else { return }
            var bytes = Data(data)
            Task { @MainActor in
                // A remote with a PTY size reads its size from the PTY and
                // from nowhere else; an answer to "how big are you?" can
                // only contradict it. See SizeReport. A serial line has no
                // PTY size, so there the answer is the only source and stays.
                if self.config.sessionKind != .serial {
                    let kept = SizeReport.strip(Array(bytes))
                    if kept.count != bytes.count {
                        sizeLog.notice("size report withheld: \(String(decoding: bytes, as: UTF8.self).debugDescription, privacy: .public)")
                        bytes = Data(kept)
                        if bytes.isEmpty { return }
                    }
                }
                if case .closed = self.state {
                    // Nothing can be typed into a dead session, so the only keys
                    // that mean anything are the two ways out of it.
                    switch DeadTerminalKey.action(for: Array(bytes)) {
                    case .reconnect: self.connect(); return
                    case .close: self.app?.closePaneHoldingDeadTerminal(self); return
                    case .ignore: return
                    }
                }
                if let app = self.app, app.broadcastInput {
                    app.broadcastWrite(bytes, source: source, from: self)
                } else {
                    self.connection?.write(bytes)
                }
            }
        }

        engine.engineOnResize = { [weak self] cols, rows in
            guard let self else { return }
            // While a connection is being replaced `connection` is still the
            // dead one; a size sent there is lost, so it must not be recorded
            // as told. The connect path sends the size once it is up.
            guard self.state == .connected, let connection = self.connection else { return }
            self.sendRemoteSize(connection, cols: cols, rows: rows)
            self.remoteSize.sent(cols: cols, rows: rows)
            // The engine reports each grid change once, from its own thread;
            // nothing promises this is the newest. Check against the grid
            // itself once things have settled.
            self.scheduleRemoteSizeChecks()
        }

        engine.engineOnTitle = { [weak self] title in
            guard let self else { return }
            Task { @MainActor in
                self.title = title.isEmpty ? self.config.name : title
            }
        }

        engine.engineOnOpenLink = { link in
            if let url = URL(string: link) { NSWorkspace.shared.open(url) }
        }

        engine.engineOnClipboardCopy = { content in
            TerminalClipboard.writeFromRemote(content)
        }

        // Terminal bell -> macOS notification, so a long-running command can
        // tell you it finished while MacMoba is in the background. Suppressed
        // while the app is frontmost (you can already see it) and rate-limited,
        // because some shells ring the bell on every tab-completion.
        engine.engineOnBell = { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                guard !NSApp.isActive else { return }
                let now = Date()
                guard now.timeIntervalSince(Self.lastBell) > 5 else { return }
                Self.lastBell = now
                let note = NSUserNotification()
                note.title = "MacMoba — \(self.config.name)"
                note.informativeText = "The session rang the terminal bell."
                NSUserNotificationCenter.default.deliver(note)
                NSApp.requestUserAttention(.informationalRequest)
            }
        }
    }

    /// Write a macro to this pane and to no other. Straight to the connection:
    /// through the engine it would arrive as a paste, whose line breaks bash
    /// and zsh do not run, and MultiExec would send it on to other panes.
    @MainActor
    func sendMacro(_ keystrokes: String) {
        guard state == .connected else { return }
        connection?.write(Data(keystrokes.utf8))
    }

    /// This pane as the broadcast rules see it.
    var broadcastPane: BroadcastPane {
        BroadcastPane(id: id, isConnected: state == .connected,
                      receivesBroadcast: receivesBroadcast)
    }

    @MainActor private static var lastBell = Date.distantPast
}

// MARK: - SwiftUI wrapper

/// Hosts the terminal view and reports focus: SwiftTerm's responder overrides
/// aren't `open`, so focus is detected by observing the window's firstResponder.
final class PaneContainerView: NSView {
    /// Asked to take the keyboard when this container FIRST reaches a window.
    ///
    /// A one-shot `DispatchQueue.main.async` right after construction is a
    /// guess about when SwiftUI will have placed the view, and it loses: the
    /// SSH pane won that race and the local shell did not, leaving a shell
    /// that ran, drew, and ignored the keyboard. Window entry is the event
    /// itself rather than an approximation of it.
    ///
    /// FIRST entry, though, not every one. SwiftUI re-parents this container
    /// whenever the layout changes, and opening the SFTP browser is a layout
    /// change — so firing every time meant the pane snatched the keyboard back
    /// from the file browser the moment it appeared. The listing still drew,
    /// which is why it looked like "SFTP works but you cannot do anything in
    /// it": renaming, filtering and every keyboard action need the focus that
    /// was being taken away.
    var onEnteredWindow: (() -> Void)?
    private var hasTakenInitialFocus = false

    /// Whatever the engine draws into — SwiftTerm's view or libghostty's
    /// hosted surface. Typed as NSView so this container never has to know.
    let termView: NSView
    var onFocusGained: (() -> Void)?
    private var observation: NSKeyValueObservation?

    init(termView: NSView) {
        self.termView = termView
        super.init(frame: .zero)
        adoptTerminal()
    }

    /// Make sure this container is the one holding the terminal.
    ///
    /// A pane's TerminalView is a single AppKit view, and rebuilding the split
    /// tree (merging tabs, tiling, closing a pane) creates a fresh container
    /// for the same pane. Whichever container is built last takes the terminal
    /// with it — so if SwiftUI then keeps an EARLIER container on screen, that
    /// pane draws nothing at all: correct border, correct badge, empty middle.
    /// Re-adding is cheap and idempotent, so it runs on every update.
    func adoptTerminal() {
        guard termView.superview !== self else { return }
        termView.removeFromSuperview()
        termView.frame = bounds
        addSubview(termView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // Deterministic child sizing: autoresizing masks mis-track when the
    // terminal view is re-parented on split-tree changes (e.g. closing a
    // pane), so pin the terminal to our size on every frame change.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        termView.frame = CGRect(origin: .zero, size: newSize)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Going on screen is exactly when a container must own its terminal,
        // and when it can hand it the keyboard.
        if window != nil {
            // Adoption runs on every entry — a re-parented container must take
            // its terminal back each time. Focus does not.
            adoptTerminal()
            if !hasTakenInitialFocus {
                hasTakenInitialFocus = true
                onEnteredWindow?()
            }
        }
        guard let window else {
            observation = nil
            return
        }
        observation = window.observe(\.firstResponder) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self,
                      let responder = self.window?.firstResponder as? NSView,
                      responder.isDescendant(of: self) else { return }
                self.onFocusGained?()
            }
        }
    }

    override func layout() {
        super.layout()
        termView.frame = bounds
    }
}

private let sizeLog = Logger(subsystem: "com.macmoba.app", category: "remote-size")

extension TerminalTab {
    /// Push the terminal's current cols/rows to the remote PTY. Used after
    /// split-tree changes, where the view may have been re-parented and the
    /// implicit resize chain can be missed.
    @MainActor
    func syncRemoteSize() {
        guard state == .connected, let connection,
              let grid = engine.engineMeasuredGrid else { return }
        sendRemoteSize(connection, cols: grid.cols, rows: grid.rows)
        remoteSize.sent(cols: grid.cols, rows: grid.rows)
    }

    /// Resize the remote PTY, with the cell size so it has a pixel size too.
    @MainActor
    fileprivate func sendRemoteSize(_ connection: any TerminalTransport, cols: Int, rows: Int) {
        let cell = engine.engineCellPixels ?? (0, 0)
        connection.resize(cols: cols, rows: rows, cellWidth: cell.0, cellHeight: cell.1)
    }

    /// Send the terminal's real grid if the remote was last told anything else.
    @MainActor
    fileprivate func reconcileRemoteSize(onlyIfSettled: Bool = false) {
        guard state == .connected, let connection else { return }
        let local = engine.engineMeasuredGrid.map {
            RemoteSizeTracker.Size(cols: $0.cols, rows: $0.rows)
        }
        let before = remoteSize.told.map { "\($0.cols)x\($0.rows)" } ?? "unknown"
        let fix = onlyIfSettled ? remoteSize.reconcileIfSettled(local: local)
                                : remoteSize.reconcile(local: local)
        guard let size = fix else { return }
        sendRemoteSize(connection, cols: size.cols, rows: size.rows)
        // A correction means a size event went missing somewhere. Say so, so
        // the next report shows which path failed.
        let route = onlyIfSettled ? "watch" : "after event"
        sizeLog.notice("corrected remote size \(before, privacy: .public) -> \(size.cols)x\(size.rows) (\(route, privacy: .public))")
    }

    /// Write every layer's size to the log when any of them has changed.
    /// The stuck-at-99x35 pane passed every check 3.12 made, so the next
    /// report needs the raw numbers rather than another guess.
    @MainActor
    fileprivate func logSizeSnapshotIfChanged() {
        let told = remoteSize.told.map { "\($0.cols)x\($0.rows)" } ?? "unknown"
        let snapshot = "\(engine.engineSizeSnapshot) remote \(told)"
        guard snapshot != loggedSizeSnapshot else { return }
        loggedSizeSnapshot = snapshot
        sizeLog.notice("sizes [\(self.title, privacy: .public)] \(snapshot, privacy: .public)")
    }

    /// Check every two seconds while connected. Costs a comparison of two
    /// integers when nothing is wrong, which is almost always.
    @MainActor
    fileprivate func startSizeWatch() {
        sizeWatch?.invalidate()
        sizeWatch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The grid first: the remote can only be made to match the
                // grid, so a grid stuck at a stale size has to be fixed here.
                // The refit produces an ordinary resize event, which carries
                // the new size to the remote.
                self.logSizeSnapshotIfChanged()
                if let mismatch = self.engine.engineRefitIfStale() {
                    sizeLog.notice("refit terminal to its pane: \(mismatch, privacy: .public)")
                }
                self.reconcileRemoteSize(onlyIfSettled: true)
                self.sizeWatchTicks += 1
                if self.sizeWatchTicks % 5 == 0 { self.repeatRemoteSize() }
            }
        }
    }

    /// Send the remote the size it was already told.
    ///
    /// `RemoteSizeTracker` knows what was sent, not what arrived. On
    /// 2026-12-09 a reconnect after sleep left the PTY at 207x52 while every
    /// record here said 207x115, and nothing could notice. Repeating the size
    /// costs one small packet and changes nothing when it did arrive: a PTY
    /// set to the size it already has raises no signal. When it did not, this
    /// is what puts it right, within ten seconds.
    @MainActor
    fileprivate func repeatRemoteSize() {
        guard state == .connected, let connection, let told = remoteSize.told,
              let local = engine.engineMeasuredGrid,
              local.cols == told.cols, local.rows == told.rows else { return }
        sendRemoteSize(connection, cols: told.cols, rows: told.rows)
    }

    @MainActor
    fileprivate func stopSizeWatch() {
        sizeWatch?.invalidate()
        sizeWatch = nil
    }

    /// Check the remote's size against the grid a few times over the next
    /// seconds. The delays cover an engine that publishes its size a turn
    /// late, a window still animating, and a display that takes a few seconds
    /// to come back after wake. A check that finds nothing to fix sends
    /// nothing, and a newer round replaces a pending one.
    @MainActor
    fileprivate func scheduleRemoteSizeChecks() {
        sizeCheckGeneration += 1
        let generation = sizeCheckGeneration
        for delay in [0.3, 1.5, 5.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.sizeCheckGeneration == generation else { return }
                self.reconcileRemoteSize()
            }
        }
    }

    @MainActor
    func applyFont(size: Double) {
        engine.engineSetFontSize(size)
    }
}

struct TerminalHostView: NSViewRepresentable {
    let tab: TerminalTab

    func makeNSView(context: Context) -> PaneContainerView {
        let container = PaneContainerView(termView: tab.engine.engineView)
        container.onFocusGained = { [weak tab] in tab?.onFocused?() }
        container.onEnteredWindow = { [weak tab] in tab?.engine.engineTakeFocus() }
        return container
    }

    func updateNSView(_ nsView: PaneContainerView, context: Context) {
        // Self-healing: see PaneContainerView.adoptTerminal.
        nsView.adoptTerminal()
    }
}

/// Wraps the attention detector for the receive thread: bytes go in there,
/// triggers come back; the lock guards the detector's parser state.
final class AttentionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var detector = AttentionDetector()

    func observe(_ bytes: [UInt8]) -> AttentionDetector.Trigger? {
        lock.lock(); defer { lock.unlock() }
        return detector.observe(bytes, at: Date().timeIntervalSinceReferenceDate)
    }
}

/// Thread-safe home for a running `ExpectMachine`. `receive` runs on the
/// connection's read thread; this guards the machine so arming it (main thread)
/// and feeding it (read thread) don't race, and answers `isActive` cheaply so
/// the common no-sequence case adds nothing to the hot path.
final class ExpectBox: @unchecked Sendable {
    private let lock = NSLock()
    private var machine: ExpectMachine?

    var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return machine != nil
    }

    func start(_ steps: [ExpectStep]?) {
        guard let steps, !steps.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        machine = ExpectMachine(steps: steps)
    }

    /// Feed output; returns what to send. Drops the machine once complete so
    /// later output takes the cheap `isActive == false` path.
    func feed(_ text: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard let m = machine else { return [] }
        let sends = m.feed(text)
        if m.isComplete { machine = nil }
        return sends
    }
}

/// Watches the terminal stream for a ZMODEM transfer (a remote `sz`) and, once
/// one starts, drives the receiver to completion. Lives on the receive thread;
/// the lock guards the transition into and out of receive mode.
final class ZModemBox: @unchecked Sendable {
    private let lock = NSLock()
    private var receiver: ZModemReceiver?
    private var sender: ZModemSender?
    private var tail: [UInt8] = []
    /// Set while a receiver on the remote is announcing itself — someone ran
    /// `rz` by hand. Typing `rz` at it would feed the word into the transfer.
    private var remoteReceiverWaiting = false
    var onComplete: (([ZModemReceiver.ReceivedFile]) -> Void)?
    var onSendComplete: ((String) -> Void)?
    /// A download was announced and is waiting for `answerOffer`.
    var onOffer: (() -> Void)?
    /// The announcement, kept until the user answers; nil when none is pending.
    private var offer: [UInt8]?
    /// After a refusal the sender may announce again before it sees the cancel;
    /// those repeats are dropped rather than asked about a second time.
    private var declinedUntil = Date.distantPast

    /// The user's answer to `onOffer`. Accepting starts the receiver on the
    /// kept announcement; refusing tells the sender to abort (ZMODEM's cancel:
    /// a run of CAN, then backspaces to wipe them from a shell's input line).
    func answerOffer(accept: Bool, write: ([UInt8]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard let pending = offer else { return }
        offer = nil
        tail = []
        guard accept else {
            declinedUntil = Date().addingTimeInterval(15)
            write([UInt8](repeating: 0x18, count: 8) + [UInt8](repeating: 0x08, count: 8))
            return
        }
        guard sender == nil, receiver == nil else { return }
        let r = ZModemReceiver()
        receiver = r
        let response = r.feed(pending)
        if !response.isEmpty { write(response) }
    }

    /// Where a received file goes: `name` reduced to a single safe path
    /// component, numbered if that name is already taken.
    static func freshURL(in directory: URL, forRemoteName name: String) -> URL {
        var safe = String(name.unicodeScalars.map { scalar -> Character in
            (scalar == "/" || scalar == ":" || scalar.value < 0x20 || scalar.value == 0x7F)
                ? "_" : Character(scalar)
        })
        // No hidden files, and never "." or "..".
        while safe.hasPrefix(".") { safe.removeFirst() }
        if safe.isEmpty { safe = "zmodem-download" }
        let base = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        var candidate = directory.appendingPathComponent(safe)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let numbered = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = directory.appendingPathComponent(numbered)
            n += 1
        }
        return candidate
    }

    /// Begin sending a file: launch the remote receiver with `rz`, then start the
    /// ZMODEM sender. Inbound bytes are routed to it until it signs off.
    func beginSend(name: String, data: [UInt8], write: ([UInt8]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard sender == nil, receiver == nil else { return }
        let s = ZModemSender(name: name, data: data)
        sender = s
        // Normally the remote has no receiver yet and one is started here, the
        // way MobaXterm does it. But if the user ran `rz` themselves — the
        // obvious thing to try — it is already waiting, and typing the command
        // at it would arrive as transfer data and wedge both ends.
        if !remoteReceiverWaiting { write(Array("rz\r".utf8)) }
        remoteReceiverWaiting = false
        let initial = s.start()
        if !initial.isEmpty { write(initial) }
    }

    /// Handle inbound bytes. Returns true when they belong to a ZMODEM transfer
    /// and should not be shown as terminal output; `write` sends protocol
    /// responses back to the remote.
    func handle(_ bytes: [UInt8], write: ([UInt8]) -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let s = sender {
            let response = s.feed(bytes)
            if !response.isEmpty { write(response) }
            if s.isComplete {
                let name = s.name
                sender = nil; tail = []
                onSendComplete?(name)
            }
            return true
        }
        if let r = receiver {
            let response = r.feed(bytes)
            if !response.isEmpty { write(response) }
            if r.isComplete {
                let files = r.files
                receiver = nil; tail = []
                onComplete?(files)
            }
            return true
        }
        // Not yet transferring: look for the announce sequence, joining a little
        // of the previous chunk in case it straddles a read boundary.
        let combined = tail + bytes
        if let idx = ZModem.receiveTriggerIndex(in: combined) {
            // Nothing is received, and nothing is answered, on the remote's
            // say-so alone: the announcement is kept and the user is asked.
            // The sender waits (and re-announces) in the meantime.
            tail = []
            if Date() < declinedUntil { return true }
            let alreadyAsking = offer != nil
            offer = Array(combined[idx...])
            if !alreadyAsking { onOffer?() }
            return true
        }
        // An idle stream carrying ZRINIT means someone started `rz` by hand.
        // Remembered, not consumed: it is still terminal output until a
        // transfer actually begins.
        if ZModem.receiverIsWaiting(in: combined) { remoteReceiverWaiting = true }
        tail = Array(combined.suffix(8))
        return false
    }
}
