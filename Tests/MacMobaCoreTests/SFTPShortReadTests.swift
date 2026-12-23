import Foundation
import XCTest

@testable import MacMobaCore

/// A server may return less than a read asked for. OpenSSH does not, short of
/// the end of the file; NAS and appliance servers with a smaller limit do.
/// The download once skipped the part a short answer left out and still
/// reported the file complete: right length, wrong contents.
final class SFTPShortReadTests: XCTestCase {
    private func content(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        // Position-dependent and never zero, so a hole or a shifted chunk shows.
        for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded: (i &* 31 &+ i >> 9) | 1) }
        return Data(bytes)
    }

    /// Download `original` from a server that gives at most `limit(offset)`
    /// bytes per read. Returns what arrived and how many reads it took.
    private func download(_ original: Data, knownSize: Bool,
                          limit: @escaping (UInt64) -> Int) async throws -> (Data, Int) {
        var received = Data(count: original.count)
        var requests = 0
        let end = try await SFTPClient.pipelinedRead(
            total: knownSize ? UInt64(original.count) : nil,
            request: { offset, length in
                requests += 1
                let response: SFTPResponse
                if offset >= UInt64(original.count) {
                    response = .status(code: 1, message: "EOF")
                } else {
                    let count = min(length, limit(offset), original.count - Int(offset))
                    response = .fileData(original.subdata(in: Int(offset)..<Int(offset) + count))
                }
                return { response }
            },
            write: { offset, data in
                received.replaceSubrange(Int(offset)..<Int(offset) + data.count, with: data)
            },
            progress: { _ in })
        XCTAssertEqual(end, UInt64(original.count))
        return (received, requests)
    }

    func testAServerWithASmallerLimitStillDeliversTheWholeFile() async throws {
        let original = content(5 * 1024 * 1024 + 777)
        for knownSize in [true, false] {
            let (received, requests) = try await download(original, knownSize: knownSize) { _ in 16 * 1024 }
            XCTAssertEqual(received, original, "knownSize \(knownSize)")
            // 321 reads would do it. Without adapting to the limit, all but
            // one answer in each window of 16 is thrown away.
            XCTAssertLessThan(requests, 400, "reads are being wasted")
        }
    }

    /// Short now and then, by differing amounts: nothing to adapt to.
    func testIrregularShortReadsLeaveNoHoles() async throws {
        let original = content(2 * 1024 * 1024 + 5)
        for knownSize in [true, false] {
            let (received, _) = try await download(original, knownSize: knownSize) { offset in
                1 + Int((offset &* 2_654_435_761) % 40_000)
            }
            XCTAssertEqual(received, original, "knownSize \(knownSize)")
        }
    }

    func testFullReadsAreUnchanged() async throws {
        for count in [0, 10, 32 * 1024, 16 * 32 * 1024, 16 * 32 * 1024 * 2 + 123] {
            let original = content(count)
            for knownSize in [true, false] {
                let (received, _) = try await download(original, knownSize: knownSize) { _ in .max }
                XCTAssertEqual(received, original, "\(count) bytes, knownSize \(knownSize)")
            }
        }
    }
}
