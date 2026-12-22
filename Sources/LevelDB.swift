import Foundation

/// A tiny read-only LevelDB reader: just enough to look up the entries under one key prefix in Claude
/// Desktop's Local Storage. It opens files for reading only and takes no lock, so Claude can keep running.
/// Tables are sorted, so only blocks that can hold the prefix are read; everything else is left alone.
/// Every read is bounds-checked: a file Claude is halfway through writing gives fewer results, not a crash.
enum LevelDB {
    /// Newest value for each key starting with `prefix`. Deleted keys are left out.
    static func values(in directory: URL, prefix: [UInt8]) -> [[UInt8]: [UInt8]] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var newest: [[UInt8]: (seq: UInt64, value: [UInt8]?)] = [:]
        func note(_ key: [UInt8], _ seq: UInt64, _ value: [UInt8]?) {
            if let old = newest[key], old.seq >= seq { return }
            newest[key] = (seq, value)
        }
        for name in names {
            let url = directory.appendingPathComponent(name)
            if name.hasSuffix(".ldb") || name.hasSuffix(".sst") {
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
                readTable(data, prefix: prefix, note)
            } else if name.hasSuffix(".log") {
                guard let data = try? Data(contentsOf: url) else { continue }
                readLog([UInt8](data), prefix: prefix, note)
            }
        }
        return newest.compactMapValues(\.value)
    }

    // MARK: Tables (.ldb)

    private static func readTable(_ data: Data, prefix: [UInt8], _ note: ([UInt8], UInt64, [UInt8]?) -> Void) {
        let magic: [UInt8] = [0x57, 0xfb, 0x80, 0x8b, 0x24, 0x75, 0x47, 0xdb]
        guard data.count >= 48 else { return }
        let footer = [UInt8](data.suffix(48))
        guard Array(footer.suffix(8)) == magic else { return }
        var r = Reader(footer)
        guard r.varint() != nil, r.varint() != nil,          // metaindex handle
              let offset = r.varint(), let size = r.varint(),
              let index = block(data, offset, size) else { return }

        for (separator, handle) in entries(index) where separator.count >= 8 {
            // An index key is >= every key in its block, and < every key in the next one.
            let upper = Array(separator.dropLast(8))
            if upper.lexicographicallyPrecedes(prefix) { continue }
            var h = Reader(handle)
            guard let o = h.varint(), let s = h.varint(), let b = block(data, o, s) else { continue }
            var past = false
            for (key, value) in entries(b) where key.count >= 8 {
                let user = Array(key.dropLast(8))
                if user.starts(with: prefix) {
                    let tag = littleEndian(key.suffix(8))
                    note(user, tag >> 8, tag & 0xff == 1 ? value : nil)
                } else if prefix.lexicographicallyPrecedes(user) {
                    past = true
                    break
                }
            }
            if past { return }
        }
    }

    private static func block(_ data: Data, _ offset: Int, _ size: Int) -> [UInt8]? {
        guard offset >= 0, size >= 4, size <= data.count, offset <= data.count - size - 1 else { return nil }
        let start = data.startIndex + offset
        let raw = [UInt8](data[start..<(start + size)])
        switch data[start + size] {
        case 0: return raw
        case 1: return snappy(raw)
        default: return nil
        }
    }

    /// Key/value pairs of a block; keys are stored as "shared with the previous key" + the rest.
    private static func entries(_ block: [UInt8]) -> [(key: [UInt8], value: [UInt8])] {
        guard block.count >= 4 else { return [] }
        let restarts = Int(littleEndian(block.suffix(4)))
        guard restarts <= (block.count - 4) / 4 else { return [] }
        var r = Reader(block, end: block.count - 4 - restarts * 4)
        var key: [UInt8] = []
        var out: [(key: [UInt8], value: [UInt8])] = []
        while !r.atEnd {
            guard let shared = r.varint(), let fresh = r.varint(), let length = r.varint(), shared <= key.count,
                  let suffix = r.bytes(fresh), let value = r.bytes(length) else { break }
            key = Array(key.prefix(shared)) + suffix
            out.append((key, value))
        }
        return out
    }

    // MARK: Write-ahead log (.log)

    private static func readLog(_ log: [UInt8], prefix: [UInt8], _ note: ([UInt8], UInt64, [UInt8]?) -> Void) {
        let blockSize = 32768
        var i = 0
        var record: [UInt8] = []
        while i + 7 <= log.count {
            let left = blockSize - i % blockSize
            if left < 7 { i += left; continue }
            let length = Int(log[i + 4]) | Int(log[i + 5]) << 8
            let type = log[i + 6]            // 1 full, 2 first, 3 middle, 4 last
            guard (1...4).contains(type), i + 7 + length <= log.count else { return }
            if type <= 2 { record.removeAll(keepingCapacity: true) }
            record += log[(i + 7)..<(i + 7 + length)]
            i += 7 + length
            if type == 1 || type == 4 { readBatch(record, prefix: prefix, note) }
        }
    }

    private static func readBatch(_ batch: [UInt8], prefix: [UInt8], _ note: ([UInt8], UInt64, [UInt8]?) -> Void) {
        guard batch.count >= 12 else { return }
        let sequence = littleEndian(batch[0..<8])
        let count = littleEndian(batch[8..<12])
        var r = Reader(batch, at: 12)
        for n in 0..<count {
            guard let type = r.byte(), let k = r.varint(), let key = r.bytes(k) else { return }
            var value: [UInt8]?
            if type == 1 {
                guard let v = r.varint(), let bytes = r.bytes(v) else { return }
                value = bytes
            }
            if key.starts(with: prefix) { note(key, sequence &+ n, value) }
        }
    }

    // MARK: Decoding

    private static func littleEndian<C: Collection>(_ bytes: C) -> UInt64 where C.Element == UInt8 {
        var v: UInt64 = 0, shift: UInt64 = 0
        for b in bytes { v |= UInt64(b) << shift; shift += 8 }
        return v
    }

    static func snappy(_ input: [UInt8]) -> [UInt8]? {
        var r = Reader(input)
        guard let size = r.varint(), size <= 64 << 20 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(size)
        while !r.atEnd {
            guard let tag = r.byte() else { return nil }
            if tag & 3 == 0 {                                 // literal
                var length = Int(tag >> 2)
                if length >= 60 {
                    guard let extra = r.bytes(length - 59) else { return nil }
                    length = Int(littleEndian(extra))
                }
                guard let literal = r.bytes(length + 1) else { return nil }
                out += literal
                continue
            }
            let length: Int, offset: Int
            switch tag & 3 {
            case 1:
                guard let b = r.byte() else { return nil }
                length = 4 + Int((tag >> 2) & 7); offset = Int(tag >> 5) << 8 | Int(b)
            case 2:
                guard let b = r.bytes(2) else { return nil }
                length = 1 + Int(tag >> 2); offset = Int(littleEndian(b))
            default:
                guard let b = r.bytes(4) else { return nil }
                length = 1 + Int(tag >> 2); offset = Int(littleEndian(b))
            }
            guard offset > 0, offset <= out.count, out.count + length <= size else { return nil }
            for _ in 0..<length { out.append(out[out.count - offset]) }   // may overlap itself
        }
        return out.count == size ? out : nil
    }

    private struct Reader {
        let data: [UInt8]
        let end: Int
        var i: Int
        init(_ data: [UInt8], at: Int = 0, end: Int? = nil) { self.data = data; i = at; self.end = end ?? data.count }
        var atEnd: Bool { i >= end }

        mutating func byte() -> UInt8? {
            guard i < end else { return nil }
            defer { i += 1 }
            return data[i]
        }
        mutating func varint() -> Int? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while let b = byte() {
                v |= UInt64(b & 0x7f) << shift
                if b < 0x80 { return Int(exactly: v) }
                shift += 7
                if shift > 56 { return nil }
            }
            return nil
        }
        mutating func bytes(_ n: Int) -> [UInt8]? {
            guard n >= 0, n <= end - i else { return nil }
            defer { i += n }
            return Array(data[i..<(i + n)])
        }
    }
}
