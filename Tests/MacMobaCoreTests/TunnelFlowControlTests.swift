import NIOCore
import NIOEmbedded
import XCTest

@testable import MacMobaCore

/// A forward must read from one side only as fast as the other side can take
/// it. It once read everything as it came and queued what could not be
/// written, so a large transfer to a slow receiver sat in memory.
final class TunnelFlowControlTests: XCTestCase {
    /// Counts the reads that reach the channel.
    private final class ReadCounter: ChannelOutboundHandler {
        typealias OutboundIn = ByteBuffer
        var reads = 0

        func read(context: ChannelHandlerContext) {
            reads += 1
            context.read()
        }
    }

    private func pair() throws -> (source: EmbeddedChannel, sink: EmbeddedChannel, ReadCounter) {
        let (left, right) = GlueHandler.matchedPair()
        let counter = ReadCounter()
        let source = EmbeddedChannel()
        let sink = EmbeddedChannel()
        try source.pipeline.syncOperations.addHandler(counter)
        try source.pipeline.syncOperations.addHandler(left)
        try sink.pipeline.syncOperations.addHandler(right)
        return (source, sink, counter)
    }

    func testReadsPassWhileTheOtherSideCanTakeThem() throws {
        let (source, _, counter) = try pair()
        source.pipeline.read()
        source.pipeline.read()
        XCTAssertEqual(counter.reads, 2)
    }

    func testReadingStopsWhileTheOtherSideIsFullAndResumesAfter() throws {
        let (source, sink, counter) = try pair()

        sink.isWritable = false
        sink.pipeline.fireChannelWritabilityChanged()
        source.pipeline.read()
        source.pipeline.read()
        XCTAssertEqual(counter.reads, 0, "read from the source with nowhere to put it")

        sink.isWritable = true
        sink.pipeline.fireChannelWritabilityChanged()
        source.embeddedEventLoop.run()
        XCTAssertEqual(counter.reads, 1, "the held-back read must be issued once there is room")

        source.pipeline.read()
        XCTAssertEqual(counter.reads, 2)
    }

    /// The other direction is independent: a full source does not stop the
    /// sink from being read.
    func testOnlyTheBlockedDirectionStops() throws {
        let (source, sink, counter) = try pair()
        sink.isWritable = false
        sink.pipeline.fireChannelWritabilityChanged()
        var buffer = sink.allocator.buffer(capacity: 4)
        buffer.writeString("back")
        try sink.writeInbound(buffer)
        XCTAssertEqual(try source.readOutbound(as: ByteBuffer.self), buffer)
        XCTAssertEqual(counter.reads, 0)
    }
}
