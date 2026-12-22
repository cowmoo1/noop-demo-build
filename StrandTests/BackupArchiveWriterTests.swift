import XCTest
import ZIPFoundation
@testable import Strand

/// The multi-core `.noopbak` writer has to produce a container the ordinary reader accepts, whatever the
/// size of the file and however the chunks fall.
final class BackupArchiveWriterTests: XCTestCase {

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("archive-writer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    /// Half repetitive, half noise, so both deflate paths are used.
    private func sample(_ count: Int) -> Data {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var bytes = [UInt8](repeating: 7, count: count)
        for i in stride(from: 0, to: count, by: 2) {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            bytes[i] = UInt8(truncatingIfNeeded: state)
        }
        return Data(bytes)
    }

    private func roundTrip(_ data: Data, chunk: Int, workers: Int) throws {
        let source = tmp.appendingPathComponent("in-\(UUID().uuidString)")
        let dest = tmp.appendingPathComponent("out-\(UUID().uuidString).noopbak")
        try data.write(to: source)
        var seen: [Double] = []
        try BackupArchiveWriter.write(fileURL: source, entryName: "noop-backup.sqlite",
                                      extras: [.init(name: "settings.json", data: Data("{}".utf8))],
                                      to: dest, workers: workers, chunkBytes: chunk,
                                      progress: { seen.append($0) })
        let archive = try Archive(url: dest, accessMode: .read)
        XCTAssertEqual(archive.map(\.path), ["noop-backup.sqlite", "settings.json"], "database first")
        for (entry, expected) in zip(archive, [data, Data("{}".utf8)]) {
            var out = Data()
            // `extract` verifies the stored CRC as it goes and throws when it does not match.
            _ = try archive.extract(entry) { out.append($0) }
            XCTAssertEqual(out, expected)
        }
        XCTAssertEqual(seen.last, 1)
        XCTAssertEqual(seen, seen.sorted())
    }

    func testRoundTripsThroughTheOrdinaryReader() throws {
        try roundTrip(sample(1_000_003), chunk: 65_536, workers: 4)   // many chunks, short last one
        try roundTrip(sample(262_144), chunk: 65_536, workers: 3)     // exact multiple of the chunk size
        try roundTrip(sample(100), chunk: 65_536, workers: 4)         // smaller than one chunk
        try roundTrip(Data(), chunk: 65_536, workers: 4)
    }

    func testAbortLeavesNoFileBehind() throws {
        let source = tmp.appendingPathComponent("in")
        let dest = tmp.appendingPathComponent("out.noopbak")
        try sample(500_000).write(to: source)
        var batches = 0
        XCTAssertThrowsError(try BackupArchiveWriter.write(
            fileURL: source, entryName: "x", extras: [], to: dest, workers: 1, chunkBytes: 65_536,
            progress: { _ in batches += 1 }, shouldAbort: { batches == 2 }))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
    }

    func testProgressNeverMovesBackwards() {
        var state = BackupProgress.State(stage: .preparing, fraction: 0)
        for (stage, within) in [(BackupProgress.Stage.copying, 0.5), (.copying, 1), (.compressing, 0.4),
                                (.copying, 0.2), (.compressing, .nan), (.saving, 1)] {
            let next = BackupProgress.advance(state, to: stage, within: within)
            XCTAssertGreaterThanOrEqual(next.fraction, state.fraction)
            state = next
        }
        XCTAssertEqual(state.fraction, 1, accuracy: 1e-9)
    }

    /// The stall this replaced: a store busy with a sync never answered, and the backup never started.
    func testAStoreThatNeverAnswersDoesNotHoldTheBackup() async {
        let started = Date()
        let ok = await DataBackup.tidyWAL({
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            return true
        }, limit: 0.2)
        XCTAssertFalse(ok)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }
}
