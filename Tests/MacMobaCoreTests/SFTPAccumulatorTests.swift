import NIOCore
import NIOEmbedded
import NIOSSH
import XCTest

@testable import MacMobaCore

/// The SFTP handler must not keep what it has already parsed. It once did:
/// memory grew with every byte received, and after 4 GB on one connection the
/// buffer's write position overflowed and the app crashed.
final class SFTPAccumulatorTests: XCTestCase {
    private func makeChannel() throws -> (EmbeddedChannel, SFTPPacketHandler) {
        let channel = EmbeddedChannel()
        let handler = SFTPPacketHandler(
            versionPromise: channel.eventLoop.makePromise(of: Void.self),
            heartbeatInterval: .hours(1))
        try channel.pipeline.addHandler(handler).wait()
        return (channel, handler)
    }

    /// A STATUS reply nobody asked for: parsed, then ignored.
    private func statusFrame(_ allocator: ByteBufferAllocator, padding: Int = 0) -> ByteBuffer {
        var frame = allocator.buffer(capacity: 32 + padding)
        frame.writeInteger(UInt32(1 + 4 + 4 + 4 + padding))
        frame.writeInteger(UInt8(101))
        frame.writeInteger(UInt32(0xFFFF_FFFF))
        frame.writeInteger(UInt32(0))
        frame.writeInteger(UInt32(padding))
        frame.writeBytes([UInt8](repeating: 0x20, count: padding))
        return frame
    }

    private func writeString(_ string: String, to buffer: inout ByteBuffer) {
        buffer.writeInteger(UInt32(string.utf8.count))
        buffer.writeString(string)
    }

    private func deliver(_ buffer: ByteBuffer, to channel: EmbeddedChannel) throws {
        try channel.writeInbound(SSHChannelData(type: .channel, data: .byteBuffer(buffer)))
    }

    func testParsedPacketsAreReleased() throws {
        let (channel, handler) = try makeChannel()
        for _ in 0..<2_000 {
            try deliver(statusFrame(channel.allocator, padding: 30_000), to: channel)
        }
        XCTAssertEqual(handler.bufferedExtent, 0,
                       "60 MB went through; none of it should still be held")
        _ = try? channel.finish()
    }

    func testAPacketSplitAcrossReadsStillParses() throws {
        let (channel, handler) = try makeChannel()
        var listed: [SFTPItem]?
        var body = channel.allocator.buffer(capacity: 8)
        writeString(".", to: &body)
        handler.sendRequest(type: 16, body: body).whenSuccess { response in
            if case .name(let items) = response { listed = items }
        }

        var reply = channel.allocator.buffer(capacity: 64)
        var payload = channel.allocator.buffer(capacity: 64)
        payload.writeInteger(UInt8(104))
        payload.writeInteger(UInt32(1))  // first request id
        payload.writeInteger(UInt32(1))
        writeString("/home/tester", to: &payload)
        writeString("/home/tester", to: &payload)
        payload.writeInteger(UInt32(0))
        reply.writeInteger(UInt32(payload.readableBytes))
        reply.writeBuffer(&payload)

        // A whole packet, then the first half of the reply, in one read: the
        // parsed one is dropped and the half must survive that.
        var first = statusFrame(channel.allocator, padding: 500)
        var head = reply.readSlice(length: 10)!
        first.writeBuffer(&head)
        try deliver(first, to: channel)
        XCTAssertNil(listed)
        XCTAssertEqual(handler.bufferedExtent, 10, "only the unfinished packet is kept")

        try deliver(reply, to: channel)
        XCTAssertEqual(listed?.first?.name, "/home/tester")
        XCTAssertEqual(handler.bufferedExtent, 0)
        _ = try? channel.finish()
    }
}
