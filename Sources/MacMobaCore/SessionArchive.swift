// Exporting and importing sessions, for moving to another Mac.
//
// The whole design turns on one question: what happens to the passwords and
// key passphrases? A plain JSON file full of credentials is the sort of thing
// that ends up in a Downloads folder, a chat message, or a backup — so secrets
// are stripped by default, and an export that keeps them is *always* encrypted
// with a password the user types. There is no "plain text with secrets" option
// because there is no good reason to want one.

import Crypto
import Foundation

public struct SessionArchive: Codable, Equatable, Sendable {
    /// Bumped only for changes an older build could not read.
    public static let currentVersion = 1

    /// Positive identification. Every other field is optional so that older
    /// files keep decoding, which means without this a bare `{}` would decode
    /// into a perfectly valid empty archive and "import" would silently accept
    /// any JSON at all.
    public var macmoba: String
    public var version: Int
    public var exportedAt: Date
    public var sessions: [SessionConfig]
    public var tunnels: [TunnelConfig]
    public var macros: [MacroConfig]
    /// Whether passwords and passphrases survived the export. Recorded so the
    /// import side can say what it is about to bring in.
    public var includesSecrets: Bool

    public static let marker = "session-export"

    public init(macmoba: String = SessionArchive.marker,
                version: Int = SessionArchive.currentVersion,
                exportedAt: Date,
                sessions: [SessionConfig] = [],
                tunnels: [TunnelConfig] = [],
                macros: [MacroConfig] = [],
                includesSecrets: Bool = false) {
        self.macmoba = macmoba
        self.version = version
        self.exportedAt = exportedAt
        self.sessions = sessions
        self.tunnels = tunnels
        self.macros = macros
        self.includesSecrets = includesSecrets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        macmoba = try container.decodeIfPresent(String.self, forKey: .macmoba) ?? ""
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date(timeIntervalSince1970: 0)
        sessions = try container.decodeIfPresent([SessionConfig].self, forKey: .sessions) ?? []
        tunnels = try container.decodeIfPresent([TunnelConfig].self, forKey: .tunnels) ?? []
        macros = try container.decodeIfPresent([MacroConfig].self, forKey: .macros) ?? []
        includesSecrets = try container.decodeIfPresent(Bool.self, forKey: .includesSecrets) ?? false
    }
}

public enum SessionArchiveError: Error, Equatable, LocalizedError {
    case wrongPassword
    case notAnArchive
    case tooNew(Int)

    public var errorDescription: String? {
        switch self {
        case .wrongPassword:
            return "That password does not open this file."
        case .notAnArchive:
            return "This is not a MacMoba session export."
        case .tooNew(let version):
            return "This export was written by a newer version of MacMoba "
                 + "(format \(version)). Update MacMoba to import it."
        }
    }
}

public enum SessionExport {
    /// Credential fields, blanked when exporting without secrets.
    ///
    /// Note this covers the key *passphrase* and inline key material too, not
    /// just `password` — an export that quietly carried a decrypted private key
    /// would be worse than one that carried a password.
    public static func stripSecrets(from session: SessionConfig) -> SessionConfig {
        var copy = session
        copy.password = nil
        copy.passphrase = nil
        copy.keyData = nil
        // An expect sequence is "when you see Password:, type this" — the typed
        // half is a credential in everything but name. The prompts are kept so
        // the sequence can be refilled rather than rebuilt.
        copy.expectSequence = copy.expectSequence?.map {
            ExpectStep(expect: $0.expect, send: "", isRegex: $0.isRegex)
        }
        // keyPath is a path, not a secret, and is what makes the session still
        // usable on a machine where the key already exists.
        return copy
    }

    /// What an export without passwords still carries as readable text, for
    /// the export dialog to say out loud. On-connect commands and macros are
    /// the point of sharing a session list, so they are kept — but they are
    /// free text, and people do type tokens into them.
    public static func readableLeftovers(in data: VaultData) -> [String] {
        var notes: [String] = []
        let withCommands = data.sessions.filter {
            !($0.onConnectCommands ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
        if withCommands > 0 {
            notes.append("on-connect commands of \(withCommands) session(s)")
        }
        if !data.macros.isEmpty {
            notes.append("\(data.macros.count) macro(s)")
        }
        return notes
    }

    public static func stripSecrets(from macro: MacroConfig) -> MacroConfig { macro }

    /// Builds an archive from vault contents.
    public static func archive(from data: VaultData, includeSecrets: Bool,
                               now: Date) -> SessionArchive {
        SessionArchive(
            exportedAt: now,
            sessions: includeSecrets ? data.sessions : data.sessions.map(stripSecrets(from:)),
            tunnels: data.tunnels,
            macros: data.macros,
            includesSecrets: includeSecrets
        )
    }

    /// Plain, readable JSON. Only ever used for an archive without secrets —
    /// `encrypted(_:password:)` is the only way to export credentials.
    public static func plainJSON(_ archive: SessionArchive) throws -> Data {
        precondition(!archive.includesSecrets,
                     "an archive with secrets must not be written unencrypted")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(archive)
    }

    /// scrypt + AES-256-GCM, the same envelope the vault itself uses.
    public static func encrypted(_ archive: SessionArchive, password: String) throws -> Data {
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let key = try Vault.deriveKey(password: password, salt: salt)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(archive)
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce())
        let envelope = Envelope(
            macmoba: "session-export",
            v: SessionArchive.currentVersion,
            kdf: "scrypt",
            salt: salt.base64EncodedString(),
            iv: Data(sealed.nonce).base64EncodedString(),
            tag: sealed.tag.base64EncodedString(),
            ct: sealed.ciphertext.base64EncodedString()
        )
        let out = JSONEncoder()
        out.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try out.encode(envelope)
    }

    /// Reads either form. `password` is only consulted for an encrypted file,
    /// and a file being encrypted is discoverable without it — so the UI can
    /// ask for a password only when one is actually needed.
    public static func isEncrypted(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Envelope.self, from: data)) != nil
    }

    public static func read(_ data: Data, password: String?) throws -> SessionArchive {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let envelope = try? decoder.decode(Envelope.self, from: data) {
            guard let password else { throw SessionArchiveError.wrongPassword }
            guard let salt = Data(base64Encoded: envelope.salt),
                  let iv = Data(base64Encoded: envelope.iv),
                  let tag = Data(base64Encoded: envelope.tag),
                  let ciphertext = Data(base64Encoded: envelope.ct)
            else { throw SessionArchiveError.notAnArchive }
            guard envelope.v <= SessionArchive.currentVersion else {
                throw SessionArchiveError.tooNew(envelope.v)
            }
            let key = try Vault.deriveKey(password: password, salt: salt)
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv),
                                            ciphertext: ciphertext, tag: tag)
            guard let plaintext = try? AES.GCM.open(box, using: key) else {
                // A wrong password and a tampered file are indistinguishable
                // here, and both mean "this did not open".
                throw SessionArchiveError.wrongPassword
            }
            return try decoder.decode(SessionArchive.self, from: plaintext)
        }

        guard let archive = try? decoder.decode(SessionArchive.self, from: data),
              archive.macmoba == SessionArchive.marker
        else { throw SessionArchiveError.notAnArchive }
        guard archive.version <= SessionArchive.currentVersion else {
            throw SessionArchiveError.tooNew(archive.version)
        }
        return archive
    }

    private struct Envelope: Codable {
        /// Marks the file as ours before anything is decrypted.
        var macmoba: String
        var v: Int
        var kdf: String
        var salt: String
        var iv: String
        var tag: String
        var ct: String
    }
}

public enum SessionImport {
    public struct Result: Equatable {
        public var added: Int
        /// Existing sessions refreshed from the archive (only in `.update` mode).
        public var updated: Int
        public var skipped: Int
        public var data: VaultData
        /// What this merge would bring in that acts on its own once used — a
        /// repointed host, commands typed on connect, a command run on this
        /// Mac — one line each, for the confirmation to show. Counts alone
        /// hide exactly the entries worth reading.
        public var cautions: [String]

        public init(added: Int = 0, updated: Int = 0, skipped: Int = 0, data: VaultData,
                    cautions: [String] = []) {
            self.added = added
            self.updated = updated
            self.skipped = skipped
            self.data = data
            self.cautions = cautions
        }
    }

    /// How a merge treats an archive entry that already exists locally.
    public enum Mode: Equatable, Sendable {
        /// Never touch what is already configured — a one-time, safe import.
        case additive
        /// Also refresh matched sessions from the archive, for pulling a
        /// teammate's edits. Local secrets are preserved when the archive was
        /// exported without them, so an update never blanks a saved password.
        case update
    }

    /// Merges an archive into existing vault contents.
    ///
    /// In `.additive` mode (the default) existing entries are never overwritten,
    /// so a mistaken import cannot destroy what is already configured. Identity
    /// is by id first — re-importing the same file twice changes nothing — and
    /// then by what the session actually points at, so a session copied between
    /// machines is not duplicated just because it was given a fresh id.
    ///
    /// In `.update` mode a session that matches an existing one *by id* is
    /// refreshed from the archive (this is the ongoing team-sync case), while
    /// new ones are still added and target-only matches are still skipped.
    public static func merge(_ archive: SessionArchive, into existing: VaultData,
                             mode: Mode = .additive) -> Result {
        var data = existing
        var added = 0
        var updated = 0
        var skipped = 0
        var cautions: [String] = []

        let existingByID = Dictionary(existing.sessions.map { ($0.id, $0) },
                                      uniquingKeysWith: { a, _ in a })
        let indexByID = Dictionary(data.sessions.enumerated().map { ($0.element.id, $0.offset) },
                                   uniquingKeysWith: { a, _ in a })
        var seenTargets = Set(existing.sessions.map(target(of:)))
        for session in archive.sessions {
            if let local = existingByID[session.id] {
                // Same session, already here. Refresh it in update mode.
                if mode == .update, let i = indexByID[session.id] {
                    let merged = reconcile(incoming: session, local: local,
                                           archiveHasSecrets: archive.includesSecrets)
                    if loginTarget(of: merged) != loginTarget(of: local) {
                        cautions.append("“\(local.name)” would now connect to "
                            + "\(describeTarget(merged)) instead of \(describeTarget(local)); "
                            + "its saved login is not carried over.")
                    }
                    cautions.append(contentsOf: self.cautions(for: merged, comparedTo: local))
                    data.sessions[i] = merged
                    updated += 1
                } else {
                    skipped += 1
                }
                continue
            }
            if seenTargets.contains(target(of: session)) {
                // A copy of something we have under a different id — leave it.
                skipped += 1
                continue
            }
            seenTargets.insert(target(of: session))
            let incoming = admitted(session, archiveHasSecrets: archive.includesSecrets)
            cautions.append(contentsOf: self.cautions(for: incoming, comparedTo: nil))
            data.sessions.append(incoming)
            added += 1
        }

        let macroIDs = Set(existing.macros.map(\.id))
        var macroNames = Set(existing.macros.map(\.name))
        for macro in archive.macros where !macroIDs.contains(macro.id)
            && !macroNames.contains(macro.name) {
            macroNames.insert(macro.name)
            data.macros.append(macro)
            added += 1
        }

        let tunnelIDs = Set(existing.tunnels.map(\.id))
        for var tunnel in archive.tunnels where !tunnelIDs.contains(tunnel.id) {
            // A listener on this Mac is for this Mac. The editor only ever
            // writes loopback; a file asking for 0.0.0.0 would open the tunnel
            // (or a SOCKS proxy into the far network) to everyone nearby.
            if tunnel.type != "remote", !loopbackHosts.contains(tunnel.bindHost.lowercased()) {
                tunnel.bindHost = "127.0.0.1"
            }
            data.tunnels.append(tunnel)
            added += 1
        }

        return Result(added: added, updated: updated, skipped: skipped, data: data,
                      cautions: cautions)
    }

    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    /// A session from a file, made safe to add as a NEW entry.
    ///
    /// An archive that says it has no secrets gets none: a plain file is not
    /// allowed to smuggle a `password` in, least of all a `cmd:…` one, which is
    /// a shell command run on this Mac at connect. And a new entry does not get
    /// to name one of THIS vault's shared logins — "use the group's login" on a
    /// host the file chose would hand that login to whoever wrote the file.
    private static func admitted(_ session: SessionConfig,
                                 archiveHasSecrets: Bool) -> SessionConfig {
        var s = archiveHasSecrets ? session : SessionExport.stripSecrets(from: session)
        s.credentialRef = nil
        return s
    }

    /// Take the incoming session, but never blank a saved secret with an empty
    /// one from a secret-stripped export — the local password/passphrase stays.
    ///
    /// That holds only while the session still points where it did. A file
    /// that moves a session to another host (or user, or protocol) does not
    /// get this vault's saved login sent there: the login is dropped and has
    /// to be entered again for the new target.
    private static func reconcile(incoming: SessionConfig, local: SessionConfig,
                                  archiveHasSecrets: Bool) -> SessionConfig {
        var merged = admitted(incoming, archiveHasSecrets: archiveHasSecrets)
        guard loginTarget(of: merged) == loginTarget(of: local) else { return merged }
        // Same target: which shared login it uses stays this vault's choice.
        merged.credentialRef = local.credentialRef
        guard !archiveHasSecrets else { return merged }
        merged.password = local.password
        merged.passphrase = local.passphrase
        merged.keyData = local.keyData
        return merged
    }

    /// Who a saved login is FOR: protocol, user and host. A port edit keeps the
    /// login (same machine, and a routine change); any of these three changing
    /// means the secret would go somewhere it was not saved for.
    private static func loginTarget(of session: SessionConfig) -> String {
        "\(session.sessionKind.rawValue)|\(session.username)@\(session.host.lowercased())"
    }

    private static func describeTarget(_ s: SessionConfig) -> String {
        "\(s.sessionKind.rawValue) \(s.username.isEmpty ? "" : s.username + "@")\(s.host):\(s.port)"
    }

    /// The parts of `session` that do something by themselves, and that are
    /// new or different from what `local` already had.
    private static func cautions(for session: SessionConfig,
                                 comparedTo local: SessionConfig?) -> [String] {
        var out: [String] = []
        let name = "“\(session.name)”"
        for (label, value, old) in [("password", session.password, local?.password),
                                    ("passphrase", session.passphrase, local?.passphrase)] {
            if let value, value != old, case .command(let cmd) = SecretReference.parse(value) {
                out.append("\(name) gets its \(label) by running this on your Mac: \(cmd)")
            }
        }
        if let script = session.onConnectCommands, script != local?.onConnectCommands,
           !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append("\(name) types commands into the server when it connects.")
        }
        if let steps = session.expectSequence, steps != (local?.expectSequence ?? []),
           !steps.isEmpty {
            out.append("\(name) answers prompts automatically (expect/send).")
        }
        if let folders = session.sharedFolders, folders != (local?.sharedFolders ?? []),
           !folders.isEmpty {
            out.append("\(name) shares these folders with the remote computer: "
                + folders.joined(separator: ", "))
        }
        if session.x11Forwarding == true, local?.x11Forwarding != true {
            out.append("\(name) forwards X11, giving the server access to this Mac's display.")
        }
        return out
    }

    private static func target(of session: SessionConfig) -> String {
        "\(session.sessionKind.rawValue)|\(session.username)@\(session.host):\(session.port)"
    }
}
