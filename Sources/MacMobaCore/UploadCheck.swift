// What an upload from Finder would overwrite, worked out before it starts.
//
// Everything here happens before a single byte is sent: read the local tree
// once, compare it with fresh remote listings, ask about each clash, and end
// up with a fixed list of what to write. The upload then follows that list and
// never looks at the folder again, so it cannot send anything that was not
// checked or was not agreed to.
//
// The rule throughout: not knowing is never taken for "nothing there".

import Foundation

/// What is at a remote path, links followed.
public enum RemoteKind: Sendable, Equatable {
    case file, directory, missing
    /// The server would not say.
    case unknown
}

/// A listing, and what it might have left out.
public struct RemoteListing: Sendable {
    public enum Gap: Sendable, Equatable {
        case none
        /// Names starting with a dot may be there without being listed.
        case dotfiles
        /// Part of the listing could not be read, so any name may be missing.
        case anything
    }

    public let gap: Gap
    private let byName: [String: SFTPItem]

    public init(items: [SFTPItem], gap: Gap = .none) {
        self.gap = gap
        byName = Dictionary(items.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func item(named name: String) -> SFTPItem? { byName[name] }

    func mayHide(_ name: String) -> Bool {
        switch gap {
        case .none: return false
        case .dotfiles: return name.hasPrefix(".")
        case .anything: return true
        }
    }
}

/// Something dropped that will not be sent, and why.
public struct UploadSkip: Sendable, Equatable {
    public enum Reason: String, Sendable {
        case folderThere = "a folder with this name is on the server"
        case fileThere = "a file with this name is on the server"
        case brokenLink = "on the server this is a link to something that is missing or cannot be checked"
        case mixedKinds = "this upload has both a file and a folder with this name"
        case notAFile = "not a regular file"
        case gone = "no longer on this Mac"
    }

    public var name: String
    public var reason: Reason
}

/// One dropped item: one row in the transfer list, however much is inside.
public struct UploadRoot: Sendable, Equatable {
    public var name: String
    public var isFolder: Bool
    /// Folders that are not on the server yet, parents first.
    public var newFolders: [String]
    public var files: [TransferJob]

    public var totalSize: UInt64 { files.reduce(0) { $0 + $1.size } }

    /// Create the folders and send the files — these, and nothing else.
    public func send(to service: RemoteFileService,
                     progress: (@Sendable (String, UInt64, UInt64?) -> Void)? = nil) async throws {
        for folder in newFolders {
            try Task.checkCancellation()
            do {
                try await service.mkdir(folder)
            } catch {
                // It was not there when checked. If it is now, its contents
                // were never checked, so this is not a reason to carry on.
                throw UploadError.cannotCreate(folder, "\(error)")
            }
        }
        for file in files {
            try Task.checkCancellation()
            try await service.upload(localURL: URL(fileURLWithPath: file.sourcePath),
                                     to: file.destinationPath) { done, total in
                progress?(file.name, done, total)
            }
        }
    }
}

public enum UploadError: Error, CustomStringConvertible {
    case cannotCreate(String, String)

    public var description: String {
        switch self {
        case .cannotCreate(let path, let why): return "could not create the folder \(path) (\(why))"
        }
    }
}

public struct UploadCheck: Sendable {
    enum Clash: Sendable { case exists, unsure }

    /// In order. The same destination twice means two dropped items want it.
    var files: [(root: String, job: TransferJob)] = []
    /// By destination.
    var clashes: [String: Clash] = [:]
    var roots: [(name: String, isFolder: Bool)] = []
    var newFolders: [(root: String, path: String)] = []
    public private(set) var skipped: [UploadSkip] = []

    private enum Seen { case file, folder(RemoteListing?) }
    private var seen: [String: Seen] = [:]
    private var sources: Set<String> = []

    /// Compare `urls` with what is in `directory` on the server now.
    ///
    /// `checkpoint` is called with a path before each folder is read; throwing
    /// from it is how a check is cancelled. A listing that fails throws too:
    /// it must never count as a folder with nothing in it.
    public static func run(_ urls: [URL], into directory: String, on service: RemoteFileService,
                           checkpoint: @Sendable (String) async throws -> Void = { _ in })
        async throws -> UploadCheck {
        var check = UploadCheck()
        try await checkpoint(directory)
        let listing = try await service.listForUpload(directory)
        for url in urls {
            var isFolder: ObjCBool = false
            let name = url.lastPathComponent
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
                check.skipped.append(UploadSkip(name: name, reason: .gone))
                continue
            }
            // Dropped by hand, so a link here means what it points at.
            let source = url.resolvingSymlinksInPath()
            guard check.sources.insert(source.path + "\0" + name).inserted else { continue }
            if !check.roots.contains(where: { $0.name == name }) {
                check.roots.append((name, isFolder.boolValue))
            }
            try await check.add(source, isFolder: isFolder.boolValue, name: name, root: name,
                                to: FTPProtocol.join(directory, name), listing: listing,
                                service: service, checkpoint: checkpoint)
        }
        return check
    }

    /// `name` is the path below the drop target, so that two files called
    /// a.txt in different folders are never taken for one another.
    private mutating func add(_ url: URL, isFolder: Bool, name: String, root: String,
                              to path: String, listing: RemoteListing?,
                              service: RemoteFileService,
                              checkpoint: @Sendable (String) async throws -> Void) async throws {
        func skip(_ reason: UploadSkip.Reason) { skipped.append(UploadSkip(name: name, reason: reason)) }

        switch seen[path] {
        case .file? where !isFolder:
            // A second source for one destination. Already compared.
            files.append((root, job(url, name, path)))
            return
        case .folder(let known)? where isFolder:
            return try await descend(url, name: name, root: root, path: path, listing: known,
                                     service: service, checkpoint: checkpoint)
        case .some:
            return skip(.mixedKinds)
        case nil:
            break
        }

        if !isFolder {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { return skip(.notAFile) }
        }

        let there: RemoteKind
        if let listing {
            let leaf = name.split(separator: "/").last.map(String.init) ?? name
            if let item = listing.item(named: leaf) {
                if item.isDirectory {
                    there = .directory
                } else if item.isSymlink {
                    // The listing describes the link; what matters is its target.
                    there = try await service.kind(of: path)
                    if there == .missing || there == .unknown { return skip(.brokenLink) }
                } else if item.attributes.permissions == nil {
                    // No type came with it. It exists, whatever it is.
                    there = try await service.kind(of: path) == .directory ? .directory : .file
                } else {
                    there = .file
                }
            } else {
                there = listing.mayHide(leaf) ? try await service.kind(of: path) : .missing
            }
        } else {
            there = .missing
        }

        guard isFolder else {
            switch there {
            case .directory: return skip(.folderThere)
            case .file: clashes[path] = .exists
            case .unknown: clashes[path] = .unsure
            case .missing: break
            }
            seen[path] = .file
            files.append((root, job(url, name, path)))
            return
        }
        switch there {
        case .file:
            skip(.fileThere)
        case .directory:
            try await checkpoint(path)
            let inside = try await service.listForUpload(path)
            seen[path] = .folder(inside)
            try await descend(url, name: name, root: root, path: path, listing: inside,
                              service: service, checkpoint: checkpoint)
        case .missing, .unknown:
            // If an unknown one does exist, creating it fails and says so.
            newFolders.append((root, path))
            seen[path] = .folder(nil)
            try await descend(url, name: name, root: root, path: path, listing: nil,
                              service: service, checkpoint: checkpoint)
        }
    }

    private mutating func descend(_ url: URL, name: String, root: String, path: String,
                                  listing: RemoteListing?, service: RemoteFileService,
                                  checkpoint: @Sendable (String) async throws -> Void) async throws {
        try await checkpoint(path)
        let entries = try FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey,
                                                  .isRegularFileKey, .fileSizeKey], options: [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for entry in entries {
            let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            // Not followed: it could lead anywhere on this Mac.
            if values.isSymbolicLink == true { continue }
            let leaf = entry.lastPathComponent
            try await add(entry, isFolder: values.isDirectory == true, name: name + "/" + leaf,
                          root: root, to: FTPProtocol.join(path, leaf), listing: listing,
                          service: service, checkpoint: checkpoint)
        }
    }

    private func job(_ url: URL, _ name: String, _ path: String) -> TransferJob {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return TransferJob(name: name, sourcePath: url.path, destinationPath: path,
                           isDirectory: false, size: UInt64(size))
    }
}

/// Goes through the clashes of a check, one question at a time, with the same
/// answers as the transfer panel. Nothing is sent until every one is answered,
/// so Cancel means nothing was sent at all.
public final class UploadReview {
    public enum Question: Equatable {
        /// Two dropped items want this destination. Replace means `job`
        /// instead of `current`; neither has been sent.
        case twice(job: TransferJob, current: TransferJob)
        case exists(TransferJob)
        /// The server could not say whether it exists.
        case unsure(TransferJob)
    }

    private let check: UploadCheck
    private var order: [String] = []
    /// By destination, which also settles the root: it is the first part of
    /// the path below the drop target.
    private var chosen: [String: (root: String, job: TransferJob)] = [:]
    /// First which of two sources, then whether to replace the server's copy.
    /// Separate plans, so "Replace All" for one never answers the other.
    private var sources: TransferPlan
    private var replacements: TransferPlan?
    private var approved: Set<String> = []

    public private(set) var cancelled = false

    public init(_ check: UploadCheck) {
        self.check = check
        var again: [TransferJob] = []
        for (root, job) in check.files {
            if chosen[job.destinationPath] == nil {
                chosen[job.destinationPath] = (root, job)
                order.append(job.destinationPath)
            } else {
                again.append(job)
            }
        }
        sources = TransferPlan(jobs: again, existingAtDestination: Set(again.map(\.name)))
    }

    /// The next question, and how many of the same sort may follow it.
    public func next() -> (question: Question, remaining: Int)? {
        while !cancelled, replacements == nil {
            switch sources.nextStep() {
            case .ask(let job):
                return (.twice(job: job, current: chosen[job.destinationPath]!.job),
                        remaining(in: sources, after: job))
            case .transfer(let job):
                chosen[job.destinationPath]!.job = job
            case .finished:
                let jobs = order.map { chosen[$0]!.job }
                replacements = TransferPlan(jobs: jobs, existingAtDestination: Set(
                    jobs.filter { check.clashes[$0.destinationPath] != nil }.map(\.name)))
            }
        }
        while !cancelled, let replacements {
            switch replacements.nextStep() {
            case .ask(let job):
                return (check.clashes[job.destinationPath] == .unsure ? .unsure(job) : .exists(job),
                        remaining(in: replacements, after: job))
            case .transfer(let job):
                approved.insert(job.destinationPath)
            case .finished:
                return nil
            }
        }
        return nil
    }

    public func answer(_ answer: TransferAnswer) {
        if answer == .cancel { cancelled = true }
        (replacements ?? sources).answer(answer)
    }

    private func remaining(in plan: TransferPlan, after job: TransferJob) -> Int {
        guard let index = plan.jobs.firstIndex(of: job) else { return 0 }
        return plan.jobs[(index + 1)...].filter {
            plan !== replacements || check.clashes[$0.destinationPath] != nil
        }.count
    }

    /// What to send. Empty until `next()` has run out, and after a cancel.
    public var result: [UploadRoot] {
        guard !cancelled, replacements?.nextStep() == .finished else { return [] }
        let files = Dictionary(grouping: order.filter(approved.contains).map { chosen[$0]! }, by: \.root)
        let folders = Dictionary(grouping: check.newFolders, by: \.root)
        return check.roots.compactMap { root in
            let item = UploadRoot(
                name: root.name, isFolder: root.isFolder,
                newFolders: folders[root.name, default: []].map(\.path),
                files: files[root.name, default: []].map(\.job))
            return item.newFolders.isEmpty && item.files.isEmpty ? nil : item
        }
    }
}
