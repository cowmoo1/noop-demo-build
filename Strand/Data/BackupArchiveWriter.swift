import Foundation
import zlib
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Writes a `.noopbak` container with the database compressed on several cores at once.
///
/// A year of strap data is a 1.7 GB SQLite file. ZIPFoundation deflates one entry on one thread, which is
/// most of what "Back up now" spends its time on. This writer cuts the file into fixed chunks, deflates
/// them in parallel and joins the results into ONE ordinary deflate stream, the way `pigz` does: every
/// chunk but the last ends on a sync flush, so the pieces are byte-aligned and simply concatenate. The
/// result is a plain ZIP that ZIPFoundation, Android's `ZipInputStream` and Files all read.
///
/// Memory is bounded by `workers` chunks in and out, whatever the size of the database.
enum BackupArchiveWriter {

    enum WriteError: LocalizedError {
        case cannotRead(String)
        case cannotWrite(Int32)
        case compression(Int32)
        case tooLarge
        case aborted

        var errorDescription: String? {
            switch self {
            case .cannotRead(let name): return "couldn't read \(name) while backing up"
            case .cannotWrite(let code) where code == ENOSPC: return "this device ran out of free space"
            case .cannotWrite(let code): return "couldn't write the backup file (\(String(cString: strerror(code))))"
            case .compression(let code): return "compression failed (zlib \(code))"
            case .tooLarge: return "the database is too large for this backup format"
            case .aborted: return "the backup was stopped"
            }
        }
    }

    /// A small in-memory entry stored after the database (settings, manifest).
    struct SmallEntry {
        let name: String
        let data: Data
    }

    static let chunkBytes = 4 << 20
    /// zlib level 5. On a real 1.7 GB store it lands within 1% of level 6's size for about 3/4 of the time.
    static let level: Int32 = 5
    /// The classic (non-ZIP64) container's limit. Callers fall back to ZIPFoundation above it.
    static let maxEntryBytes: Int64 = 0xFFFF_0000

    /// Leave cores for the UI and the integrity check that runs alongside.
    static var defaultWorkers: Int {
        max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 1))
    }

    /// Write `fileURL` under `entryName`, then `extras` in order, to a new ZIP at `dest`.
    ///
    /// - Parameters:
    ///   - progress: fraction 0...1 of the database compressed. Called on the calling thread.
    ///   - shouldAbort: polled between batches, so a failed integrity check stops the work early.
    static func write(fileURL: URL, entryName: String, extras: [SmallEntry], to dest: URL,
                      workers: Int = defaultWorkers, chunkBytes: Int = chunkBytes,
                      modified: Date = Date(),
                      progress: (Double) -> Void = { _ in },
                      shouldAbort: () -> Bool = { false }) throws {
        let input = open(fileURL.path, O_RDONLY)
        guard input >= 0 else { throw WriteError.cannotRead(fileURL.lastPathComponent) }
        defer { close(input) }
        let size = Int64(lseek(input, 0, SEEK_END))
        guard size >= 0 else { throw WriteError.cannotRead(fileURL.lastPathComponent) }
        guard size <= maxEntryBytes else { throw WriteError.tooLarge }

        let out = open(dest.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard out >= 0 else { throw WriteError.cannotWrite(errno) }
        var finished = false
        defer {
            close(out)
            if !finished { unlink(dest.path) }
        }

        let stamp = dosTimestamp(modified)
        var directory: [Entry] = []

        // The database. Sizes and CRC are only known at the end, so the header is written with zeroes and
        // patched in place; a reader never needs a trailing data descriptor.
        var db = Entry(name: entryName, stamp: stamp)
        try writeAll(out, db.localHeader())
        let chunkCount = max(1, Int((size + Int64(chunkBytes) - 1) / Int64(chunkBytes)))
        var crc = crc32(0, nil, 0)
        var compressed: Int64 = 0
        var next = 0
        while next < chunkCount {
            if shouldAbort() { throw WriteError.aborted }
            let batch = min(max(1, workers), chunkCount - next)
            var results = [Result<Chunk, WriteError>?](repeating: nil, count: batch)
            let first = next
            results.withUnsafeMutableBufferPointer { slots in
                let box = Slots(base: slots.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: batch) { i in
                    let index = first + i
                    let offset = Int64(index) * Int64(chunkBytes)
                    let length = Int(min(Int64(chunkBytes), size - offset))
                    box.base[i] = deflateChunk(input, offset: offset, length: length,
                                               last: index == chunkCount - 1)
                }
            }
            for slot in results {
                switch slot {
                case .success(let chunk)?:
                    try writeAll(out, chunk.bytes)
                    compressed += Int64(chunk.bytes.count)
                    crc = crc32_combine(crc, chunk.crc, numericCast(chunk.sourceBytes))
                case .failure(let error)?: throw error
                case nil: throw WriteError.compression(Z_ERRNO)
                }
            }
            next += batch
            progress(Double(next) / Double(chunkCount))
        }
        guard compressed <= maxEntryBytes else { throw WriteError.tooLarge }
        db.crc = UInt32(truncatingIfNeeded: crc)
        db.compressedSize = UInt32(compressed)
        db.size = UInt32(size)
        let patch = db.localHeader()
        guard patch.withUnsafeBytes({ pwrite(out, $0.baseAddress, $0.count, 0) }) == patch.count else {
            throw WriteError.cannotWrite(errno)
        }
        directory.append(db)
        var position = Int64(patch.count) + compressed

        for extra in extras {
            let bytes = [UInt8](extra.data)
            let body = try deflateWhole(bytes)
            var entry = Entry(name: extra.name, stamp: stamp)
            entry.offset = UInt32(position)
            entry.crc = UInt32(truncatingIfNeeded: bytes.withUnsafeBufferPointer {
                crc32(crc32(0, nil, 0), $0.baseAddress, uInt($0.count))
            })
            entry.size = UInt32(bytes.count)
            entry.compressedSize = UInt32(body.count)
            let header = entry.localHeader()
            try writeAll(out, header)
            try writeAll(out, body)
            position += Int64(header.count + body.count)
            directory.append(entry)
        }

        guard position <= maxEntryBytes else { throw WriteError.tooLarge }
        var tail: [UInt8] = []
        for entry in directory { tail += entry.centralRecord() }
        let directorySize = tail.count
        tail.append32(0x0605_4b50)
        tail.append16(0); tail.append16(0)
        tail.append16(UInt16(directory.count)); tail.append16(UInt16(directory.count))
        tail.append32(UInt32(directorySize)); tail.append32(UInt32(position))
        tail.append16(0)
        try writeAll(out, tail)
        // Surface a delayed "disk full" here, while the caller can still say so.
        guard fsync(out) == 0 else { throw WriteError.cannotWrite(errno) }
        finished = true
    }

    // MARK: - Deflate

    private struct Chunk {
        let bytes: [UInt8]
        let crc: uLong
        let sourceBytes: Int
    }

    /// Each iteration of `concurrentPerform` writes only its own slot.
    private struct Slots: @unchecked Sendable {
        let base: UnsafeMutablePointer<Result<Chunk, WriteError>?>
    }

    private static func deflateChunk(_ fd: Int32, offset: Int64, length: Int,
                                     last: Bool) -> Result<Chunk, WriteError> {
        var source = [UInt8](repeating: 0, count: length)
        var filled = 0
        while filled < length {
            let got = source.withUnsafeMutableBytes {
                pread(fd, $0.baseAddress! + filled, length - filled, off_t(offset) + off_t(filled))
            }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { return .failure(.cannotRead("the database")) }
            filled += got
        }
        do {
            let bytes = try deflateBuffer(source, flush: last ? Z_FINISH : Z_SYNC_FLUSH)
            let crc = source.withUnsafeBufferPointer { crc32(crc32(0, nil, 0), $0.baseAddress, uInt($0.count)) }
            return .success(Chunk(bytes: bytes, crc: crc, sourceBytes: length))
        } catch let error as WriteError {
            return .failure(error)
        } catch {
            return .failure(.compression(Z_ERRNO))
        }
    }

    private static func deflateWhole(_ source: [UInt8]) throws -> [UInt8] {
        try deflateBuffer(source, flush: Z_FINISH)
    }

    /// Raw deflate (no zlib header) of one buffer, ended with `flush`.
    private static func deflateBuffer(_ source: [UInt8], flush: Int32) throws -> [UInt8] {
        var stream = z_stream()
        var status = deflateInit2_(&stream, level, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                                   ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw WriteError.compression(status) }
        defer { deflateEnd(&stream) }
        // The bound covers Z_FINISH; a sync flush adds an empty stored block on top.
        let capacity = Int(deflateBound(&stream, uLong(source.count))) + 64
        var failure: Int32?
        let output = [UInt8](unsafeUninitializedCapacity: capacity) { buffer, count in
            source.withUnsafeBufferPointer { src in
                stream.next_in = UnsafeMutablePointer(mutating: src.baseAddress)
                stream.avail_in = uInt(src.count)
                stream.next_out = buffer.baseAddress
                stream.avail_out = uInt(capacity)
                status = deflate(&stream, flush)
            }
            count = capacity - Int(stream.avail_out)
            let complete = flush == Z_FINISH ? status == Z_STREAM_END : status == Z_OK
            if !complete || stream.avail_in != 0 || stream.avail_out == 0 { failure = status }
        }
        if let failure { throw WriteError.compression(failure) }
        return output
    }

    // MARK: - Container

    private struct Entry {
        let name: String
        let stamp: (time: UInt16, date: UInt16)
        var crc: UInt32 = 0
        var compressedSize: UInt32 = 0
        var size: UInt32 = 0
        var offset: UInt32 = 0

        init(name: String, stamp: (time: UInt16, date: UInt16)) {
            self.name = name
            self.stamp = stamp
        }

        /// The fields the local header and the central record share, from "version needed" on.
        private func shared() -> [UInt8] {
            var b: [UInt8] = []
            b.append16(20)
            b.append16(0x0800)          // UTF-8 names
            b.append16(8)               // deflate
            b.append16(stamp.time); b.append16(stamp.date)
            b.append32(crc); b.append32(compressedSize); b.append32(size)
            b.append16(UInt16(name.utf8.count))
            b.append16(0)               // no extra field
            return b
        }

        func localHeader() -> [UInt8] {
            var b: [UInt8] = []
            b.append32(0x0403_4b50)
            return b + shared() + Array(name.utf8)
        }

        func centralRecord() -> [UInt8] {
            var b: [UInt8] = []
            b.append32(0x0201_4b50)
            b.append16(0x0314)          // made by: Unix, spec 2.0
            b += shared()
            b.append16(0)               // comment
            b.append16(0)               // disk
            b.append16(0)               // internal attributes
            b.append32(0o100644 << 16)  // regular file, rw-r--r--
            b.append32(offset)
            return b + Array(name.utf8)
        }
    }

    private static func dosTimestamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max((c.year ?? 1980) - 1980, 0), 127)
        let time = (c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2
        let day = year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1)
        return (UInt16(time), UInt16(day))
    }

    private static func writeAll(_ fd: Int32, _ bytes: [UInt8]) throws {
        var done = 0
        while done < bytes.count {
            #if canImport(Darwin)
            let wrote = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + done, bytes.count - done) }
            #else
            let wrote = bytes.withUnsafeBytes { Glibc.write(fd, $0.baseAddress! + done, bytes.count - done) }
            #endif
            if wrote < 0, errno == EINTR { continue }
            guard wrote > 0 else { throw WriteError.cannotWrite(errno) }
            done += wrote
        }
    }
}

private extension Array where Element == UInt8 {
    mutating func append16(_ v: UInt16) {
        append(UInt8(v & 0xFF)); append(UInt8(v >> 8))
    }
    mutating func append32(_ v: UInt32) {
        append16(UInt16(v & 0xFFFF)); append16(UInt16(v >> 16))
    }
}
