// X11 forwarding — opening a remote GUI app so its window appears on the Mac.
//
// The honest situation first: real ssh X11 forwarding needs the server to open
// an "x11" channel back to us, and swift-nio-ssh does not model that channel
// type — it rejects any channel that is not session / direct-tcpip /
// forwarded-tcpip at the parser (SSHMessages.swift). So native `x11-req`
// forwarding is impossible on this SSH stack, the same way ssh-agent and
// keyboard-interactive are.
//
// The achievable equivalent, built here, is X11 over a *remote* forward, which
// NIOSSH does support: ask the server to listen on 127.0.0.1:(6000+N), forward
// those connections back to the Mac's X server, and set DISPLAY=localhost:N on
// the remote. A remote GUI app then connects to the server's local X port,
// which tunnels to XQuartz here. This needs XQuartz running with TCP listening
// enabled (`defaults write org.xquartz.X11 nolisten_tcp -bool false`).
//
// Only the pure pieces live here — port math, DISPLAY parsing, .Xauthority
// cookie extraction, the remote setup commands, and the tunnel config — so they
// are unit-testable without an X server. The byte plumbing reuses the tested
// RemoteForward.

import Foundation

public enum X11Forwarding {
    /// X displays map to TCP ports at a fixed offset: display N is port 6000+N.
    public static let baseTCPPort = 6000

    /// A display number chosen high enough to avoid a real local display. ssh
    /// itself starts at 10 for the same reason.
    public static let defaultRemoteDisplay = 10

    public static func port(forDisplay display: Int) -> Int { baseTCPPort + display }

    /// What to set the remote DISPLAY to for `display`.
    public static func displayString(_ display: Int, screen: Int = 0) -> String {
        "localhost:\(display).\(screen)"
    }

    /// The display number out of a DISPLAY value: `:0`, `localhost:10.0`,
    /// `host:11` → 0, 10, 11. Nil if there is no `:n`.
    public static func displayNumber(from display: String) -> Int? {
        guard let colon = display.lastIndex(of: ":") else { return nil }
        let after = display[display.index(after: colon)...]
        let numberPart = after.prefix(while: { $0 != "." })
        return Int(numberPart)
    }

    /// The remote-forward config that makes the server listen on
    /// 127.0.0.1:(6000+display) and tunnel back to the Mac's X server TCP port.
    public static func remoteForwardConfig(sessionId: String, display: Int,
                                           localX11Port: Int = baseTCPPort) -> TunnelConfig {
        TunnelConfig(
            name: "X11 :\(display)",
            type: "remote",
            sessionId: sessionId,
            bindHost: "127.0.0.1",
            bindPort: port(forDisplay: display),
            targetHost: "127.0.0.1",
            targetPort: localX11Port)
    }

    /// Commands to run on the remote once connected: point DISPLAY at the
    /// tunnelled port, and authorise it with `cookieHex` so the remote app is
    /// allowed to connect. `xauth` failures are swallowed — a trusted setup
    /// may not need it.
    ///
    /// `cookieHex` must be a stand-in made by `X11AuthSwap.makeStandIn()`,
    /// never the Mac's own cookie: this text is typed into the remote shell,
    /// where it lands in scrollback, history and the remote's .Xauthority, and
    /// the real cookie is the key to every window on this Mac's X server.
    public static func remoteSetup(display: Int, cookieHex: String?) -> String {
        var lines = ["export DISPLAY=\(displayString(display))"]
        if let cookieHex, !cookieHex.isEmpty {
            // `xauth add <display> <proto> <hexcookie>` — the standard way to
            // hand a cookie to the remote for this display.
            lines.append("(xauth add \(displayString(display)) MIT-MAGIC-COOKIE-1 \(cookieHex) 2>/dev/null || true)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Swaps a stand-in cookie for the real one in the first packet of an X11
/// connection — what `ssh -X` does, and for the same reason: the remote end is
/// given a cookie that is only worth something through this one tunnel, while
/// the Mac's real cookie never leaves the Mac.
///
/// An X client opens with: byte order (1), pad (1), protocol major/minor (2+2),
/// auth name length (2), auth data length (2), pad (2), then the name and the
/// data, each padded to a multiple of four. Feed it bytes as they arrive.
public struct X11AuthSwap: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// The opening packet is not complete yet; nothing to forward.
        case needMore
        /// Forward these bytes; everything after them passes through untouched.
        case forward([UInt8])
        /// Not the stand-in cookie. Drop the connection.
        case refuse
    }

    public static let protocolName = "MIT-MAGIC-COOKIE-1"
    /// No honest opening packet is anywhere near this long.
    static let maxSetupBytes = 4096

    private let standIn: [UInt8]
    private let real: [UInt8]
    private var buffer: [UInt8] = []

    /// Nil if either cookie is not valid, non-empty hex.
    public init?(standInHex: String, realHex: String) {
        guard let standIn = Self.bytes(fromHex: standInHex),
              let real = Self.bytes(fromHex: realHex) else { return nil }
        self.standIn = standIn
        self.real = real
    }

    /// 16 random bytes as hex — the same shape as a real cookie.
    public static func makeStandIn() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in
            String(format: "%02x", UInt8.random(in: 0...255, using: &generator))
        }.joined()
    }

    public mutating func feed(_ bytes: [UInt8]) -> Outcome {
        buffer += bytes
        guard buffer.count >= 12 else { return .needMore }
        let bigEndian: Bool
        switch buffer[0] {
        case 0x42: bigEndian = true     // 'B'
        case 0x6c: bigEndian = false    // 'l'
        default: return .refuse
        }
        func length(at offset: Int) -> Int {
            let a = Int(buffer[offset]), b = Int(buffer[offset + 1])
            return bigEndian ? (a << 8) | b : (b << 8) | a
        }
        func padded(_ n: Int) -> Int { (n + 3) & ~3 }
        let nameLength = length(at: 6), dataLength = length(at: 8)
        let dataStart = 12 + padded(nameLength)
        let total = dataStart + padded(dataLength)
        guard total <= Self.maxSetupBytes else { return .refuse }
        guard buffer.count >= total else { return .needMore }

        let name = Array(buffer[12..<(12 + nameLength)])
        let data = Array(buffer[dataStart..<(dataStart + dataLength)])
        guard name == Array(Self.protocolName.utf8), data == standIn else { return .refuse }

        var out = Array(buffer[0..<dataStart])
        let realLength = UInt16(real.count)
        let lengthBytes = bigEndian
            ? [UInt8(realLength >> 8), UInt8(realLength & 0xff)]
            : [UInt8(realLength & 0xff), UInt8(realLength >> 8)]
        out[8] = lengthBytes[0]
        out[9] = lengthBytes[1]
        out += real
        out += [UInt8](repeating: 0, count: padded(real.count) - real.count)
        out += buffer[total...]
        buffer = []
        return .forward(out)
    }

    static func bytes(fromHex hex: String) -> [UInt8]? {
        let digits = Array(hex.utf8)
        guard !digits.isEmpty, digits.count % 2 == 0, digits.count <= 512 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(digits.count / 2)
        for i in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[i..<(i + 2)], as: UTF8.self),
                                   radix: 16) else { return nil }
            out.append(byte)
        }
        return out
    }
}

/// One entry in an `~/.Xauthority` file.
public struct XAuthEntry: Equatable, Sendable {
    public var family: UInt16
    public var address: String
    public var displayNumber: String
    public var name: String
    public var cookieHex: String
}

/// Reads the binary `~/.Xauthority` format so we can hand the Mac's real
/// MIT-MAGIC-COOKIE-1 to the remote. Every field is a big-endian uint16 length
/// followed by that many bytes, except `family` which is a bare uint16.
public enum XAuthority {
    public static func parse(_ data: Data) -> [XAuthEntry] {
        var entries: [XAuthEntry] = []
        var r = Reader(data)
        while let family = r.uint16() {
            guard let address = r.lengthPrefixed(),
                  let number = r.lengthPrefixed(),
                  let name = r.lengthPrefixed(),
                  let cookie = r.lengthPrefixed() else { break }
            entries.append(XAuthEntry(
                family: family,
                address: String(decoding: address, as: UTF8.self),
                displayNumber: String(decoding: number, as: UTF8.self),
                name: String(decoding: name, as: UTF8.self),
                cookieHex: cookie.map { String(format: "%02x", $0) }.joined()))
        }
        return entries
    }

    /// The MIT-MAGIC-COOKIE-1 for a given display, or the first one if none is
    /// pinned to that display (a common case where the entry uses display "0"
    /// or an empty number for the whole server).
    public static func cookie(forDisplay display: Int, in entries: [XAuthEntry]) -> String? {
        let magic = entries.filter { $0.name == "MIT-MAGIC-COOKIE-1" }
        if let exact = magic.first(where: { $0.displayNumber == String(display) }) {
            return exact.cookieHex
        }
        return magic.first?.cookieHex
    }

    private struct Reader {
        private let data: Data
        private var offset: Int
        init(_ data: Data) { self.data = Data(data); offset = 0 }

        mutating func uint16() -> UInt16? {
            guard offset + 2 <= data.count else { return nil }
            defer { offset += 2 }
            return (UInt16(data[data.startIndex + offset]) << 8)
                | UInt16(data[data.startIndex + offset + 1])
        }

        mutating func lengthPrefixed() -> Data? {
            guard let len = uint16() else { return nil }
            guard offset + Int(len) <= data.count else { return nil }
            defer { offset += Int(len) }
            return data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + Int(len)))
        }
    }
}
