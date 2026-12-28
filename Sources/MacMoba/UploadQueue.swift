// Uploads from Finder, from the drop to the first byte.
//
// Each drop waits for its connection, is compared with the server, asks its
// questions, and only then becomes rows in the transfer list. One at a time
// per tab, so two drops never ask at once. The rules are in UploadCheck; this
// is the order things happen in, and every way out of it.

import AppKit
import MacMobaCore
import SwiftUI

/// Where a drop goes, fixed at the moment of the drop: browsing on, or moving
/// to another tab or pane, must not redirect it.
@MainActor
struct UploadTarget {
    let model: SFTPBrowserModel
    /// Nil when the panel had not listed anything yet: the folder the
    /// connection starts in.
    let directory: String?
    fileprivate let session: Int
    fileprivate let service: RemoteFileService?

    init(_ model: SFTPBrowserModel, directory: String?) {
        self.model = model
        self.directory = directory
        session = model.generation
        service = model.connectedService
    }
}

@MainActor
final class UploadQueue: ObservableObject {
    /// What to show while the first drop is being prepared.
    @Published private(set) var status: String?

    /// The tab this belongs to.
    var window: () -> NSWindow? = { nil }
    var notify: (String, _ isError: Bool) -> Void = { _, _ in }
    /// Whether the transfer list of a browser is on screen.
    var isShowing: (SFTPBrowserModel) -> Bool = { _ in false }

    private final class Batch {
        let urls: [URL]
        let target: UploadTarget
        /// Set once; the first reason is the one worth telling.
        var stopped: String?
        var sheet: NSWindow?

        init(_ urls: [URL], _ target: UploadTarget) {
            self.urls = urls
            self.target = target
        }
    }

    private struct Stopped: Error { let reason: String }

    private var batches: [Batch] = []
    /// Paths being written, and the row doing it.
    private var sending: [(path: String, model: SFTPBrowserModel, transfer: SFTPTransfer)] = []

    func add(_ urls: [URL], to target: UploadTarget) {
        guard !urls.isEmpty else { return }
        let batch = Batch(urls, target)
        batches.append(batch)
        Task {
            do {
                try await prepare(batch)
            } catch let error as Stopped {
                notify("\(error.reason) Nothing was uploaded.", true)
            } catch {
                notify("Upload to \(target.model.hostName) stopped: \(error). Nothing was uploaded.", true)
            }
            if batches.first === batch { status = nil }
            batches.removeAll { $0 === batch }
        }
    }

    /// The Cancel button.
    func cancelCurrent() {
        guard let batch = batches.first else { return }
        stop(batch, "Upload cancelled.")
    }

    /// The browser is going away: a closed tab or pane, or a locked vault. No
    /// names in the message, because the lock screen may be what shows it.
    func cancelAll(for model: SFTPBrowserModel) {
        for batch in batches where batch.target.model === model {
            stop(batch, "An upload was cancelled because its tab or pane was closed.")
        }
    }

    private func stop(_ batch: Batch, _ reason: String) {
        guard batch.stopped == nil else { return }
        batch.stopped = reason
        if let sheet = batch.sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
    }

    // MARK: - Steps

    private func check(_ batch: Batch) throws {
        if batch.stopped == nil, batch.target.model.generation != batch.target.session {
            batch.stopped = "An upload was cancelled because its connection was closed."
        }
        if let reason = batch.stopped { throw Stopped(reason: reason) }
    }

    private func wait(_ batch: Batch, until done: () throws -> Bool) async throws {
        while true {
            try check(batch)
            if try done() { return }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
    }

    private func show(_ batch: Batch, _ text: String) {
        if batches.first === batch, status != text { status = text }
    }

    private func prepare(_ batch: Batch) async throws {
        let model = batch.target.model
        // Dialled from here when nothing has: the panel may never have been
        // open. This attempt is the only one waited for — connecting some time
        // later must not start an upload nobody expects any more.
        var service = try await connect(batch)
        try await wait(batch) { batches.first === batch }
        // Another drop may have kept this one waiting.
        guard model.connectedService === service else { throw lost(model) }

        guard let directory = batch.target.directory ?? model.home else { throw lost(model) }
        let destinations = batch.urls.map { FTPProtocol.join(directory, $0.lastPathComponent) }
        show(batch, "Waiting for another upload to \(model.hostName) to finish…")
        try await wait(batch) { !isSending(into: destinations, on: model) }

        let checked: UploadCheck
        do {
            checked = try await compare(batch, into: directory, on: service)
        } catch {
            try check(batch)
            // An idle connection is often found dead by its first command.
            // Nothing has been asked or sent, so once more on a new one.
            guard !service.isConnected else { throw error }
            model.reconnect(from: service)
            service = try await connect(batch)
            checked = try await compare(batch, into: directory, on: service)
        }
        try check(batch)

        let review = UploadReview(checked)
        while let (question, remaining) = review.next() {
            status = nil
            let answer = try await ask(question, remaining: remaining, batch: batch)
            try check(batch)
            review.answer(answer)
        }
        if review.cancelled { throw Stopped(reason: "Upload cancelled.") }
        // What was checked belongs to this connection.
        guard model.connectedService === service, service.isConnected else { throw lost(model) }

        let roots = review.result
        let transfers = roots.map { root in
            (root, model.startUpload(root, on: service))
        }
        for (root, transfer) in transfers {
            sending.append((FTPProtocol.join(directory, root.name), model, transfer))
        }
        report(checked.skipped)
        guard !transfers.isEmpty else { return }
        Task { await self.finish(transfers, directory: directory, model: model) }
    }

    private func lost(_ model: SFTPBrowserModel) -> Stopped {
        Stopped(reason: "The connection to \(model.hostName) was lost before the upload started.")
    }

    private func connect(_ batch: Batch) async throws -> RemoteFileService {
        let model = batch.target.model
        if let service = batch.target.service, model.connectedService === service { return service }
        model.connectIfNeeded()
        var result: RemoteFileService?
        try await wait(batch) {
            show(batch, "Connecting to \(model.hostName)…")
            if case .failed(let why) = model.state {
                throw Stopped(reason: "Could not connect to \(model.hostName): \(why).")
            }
            result = model.connectedService
            return result != nil
        }
        return result!
    }

    private func compare(_ batch: Batch, into directory: String,
                         on service: RemoteFileService) async throws -> UploadCheck {
        let host = batch.target.model.hostName
        show(batch, "Checking \(directory) on \(host)…")
        // Raced against Cancel: a listing that is taking its time is left to
        // finish by itself. Interrupting one costs FTP its connection.
        let work = Task { () -> UploadCheck in
            var shown = Date()
            return try await UploadCheck.run(batch.urls, into: directory, on: service) { path in
                try await MainActor.run {
                    try self.check(batch)
                    guard Date().timeIntervalSince(shown) > 0.1 else { return }
                    shown = Date()
                    self.show(batch, "Checking \(path) on \(host)…")
                }
            }
        }
        var result: Result<UploadCheck, Error>?
        Task { result = await work.result }
        try await wait(batch) { result != nil }
        return try result!.get()
    }

    private func isSending(into paths: [String], on model: SFTPBrowserModel) -> Bool {
        sending.removeAll { !$0.transfer.isRunning }
        func inside(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + "/") }
        return sending.contains { entry in
            entry.model === model && paths.contains { inside($0, entry.path) || inside(entry.path, $0) }
        }
    }

    // MARK: - Asking

    private func ask(_ question: UploadReview.Question, remaining: Int,
                     batch: Batch) async throws -> TransferAnswer {
        // One sheet at a time on a window; something else may have one up.
        try await wait(batch) { window()?.attachedSheet == nil }
        guard let window = window() else {
            throw Stopped(reason: "Upload cancelled: there is no window to ask in.")
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        let job: TransferJob
        var text: String
        var others = remaining == 1 ? "1 more file" : "\(remaining) more files"
        switch question {
        case .exists(let file):
            job = file
            alert.messageText = "Replace file?"
            text = "“\(file.name)” already exists on the server."
            others += remaining == 1 ? " also exists" : " also exist"
        case .unsure(let file):
            job = file
            alert.messageText = "Replace file?"
            text = "“\(file.name)” may already exist: the server did not list it and could not "
                + "say either way, so it is treated as existing."
            others += remaining == 1 ? " also exists" : " also exist"
        case .twice(let file, let current):
            job = file
            alert.messageText = "Two files for one place"
            text = "This upload has “\(file.name)” twice.\n\nReplace uses:\n\(file.sourcePath)\n\n"
                + "Skip keeps:\n\(current.sourcePath)"
            others += remaining == 1 ? " is there twice" : " are there twice"
        }
        text += "\n\nHost: \(batch.target.model.hostName)\nPath: \(job.destinationPath)"
        if remaining > 0 {
            text += "\n\n\(others) — “Replace All” or “Skip All” answers for all of them."
        }
        alert.informativeText = text + "\n\nNothing is uploaded until every question is answered."
        let answers: [(String, TransferAnswer)] = [
            ("Replace", .overwrite), ("Replace All", .overwriteAll),
            ("Skip", .skip), ("Skip All", .skipAll), ("Cancel", .cancel)]
        for (title, _) in answers { alert.addButton(withTitle: title) }
        // This can appear while someone is typing in the terminal behind it.
        // Return must not be able to replace a file.
        alert.buttons[0].keyEquivalent = ""

        batch.sheet = alert.window
        defer { batch.sheet = nil }
        let response = await alert.beginSheetModal(for: window)
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return answers.indices.contains(index) ? answers[index].1 : .cancel
    }

    // MARK: - Reporting

    private func report(_ skipped: [UploadSkip]) {
        guard !skipped.isEmpty else { return }
        var lines = skipped.prefix(4).map { "“\($0.name)” (\($0.reason.rawValue))" }
        if skipped.count > 4 { lines.append("and \(skipped.count - 4) more") }
        notify("Not uploaded: " + lines.joined(separator: ", "), true)
    }

    /// Say how it went when the transfer list is not there to say it.
    private func finish(_ transfers: [(root: UploadRoot, transfer: SFTPTransfer)],
                        directory: String, model: SFTPBrowserModel) async {
        for (_, transfer) in transfers { await transfer.task?.value }
        guard !isShowing(model) else { return }
        for (root, transfer) in transfers {
            if case .failed(let why) = transfer.status {
                notify("Upload of “\(root.name)” to \(model.hostName) failed: \(why)", true)
            }
        }
        let done = transfers.filter { $0.transfer.status == .done }.map(\.root.name)
        guard !done.isEmpty else { return }
        notify("Uploaded \(done.count == 1 ? "“\(done[0])”" : "\(done.count) items") "
               + "to \(model.hostName), \(directory)", false)
    }
}

/// Over the bottom of the tab, not below it: taking a row from the terminal
/// would resize every program in it.
struct UploadStatusBar: View {
    @ObservedObject var queue: UploadQueue
    @State private var shown = false

    var body: some View {
        // A Group with nothing in it is not there, and never runs its task.
        ZStack {
            if let status = queue.status, shown {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(status).font(.callout).lineLimit(1).truncationMode(.middle)
                    Button("Cancel") { queue.cancelCurrent() }
                        .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .shadow(radius: 4)
                .padding(12)
            }
        }
        // Most checks are over before anyone could read this.
        .task(id: queue.status == nil) {
            shown = false
            guard queue.status != nil else { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            shown = !Task.isCancelled
        }
    }
}
