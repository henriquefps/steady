import Foundation

/// Writes a file's QuickTime metadata keys (`moov/meta`). FFmpeg can only write custom keys together with a second copy
/// of the date, which readers then see as "date;date", so it writes none and this adds the only table.
enum QuickTimeTags {
    /// The original's tags under their standard key names, without those that describe the old file itself.
    static func carried(from probe: Probe, camera: Camera?) -> [String: String] {
        let apple = "com.apple.quicktime."
        var result: [String: String] = [:]
        for (key, value) in probe.tags {
            let name = key.lowercased()
            if ["major_brand", "minor_version", "compatible_brands", "creation_time", "encoder"].contains(name)
                || name.hasSuffix(Compression.markerKey) || name.hasPrefix("location-") { continue }
            result[name == "location" ? apple + "location.ISO6709" : key.contains(".") ? key : apple + key] = value
        }
        if let camera {
            if !camera.make.isEmpty { result[apple + "make"] = camera.make }
            if !camera.model.isEmpty { result[apple + "model"] = camera.model }
        }
        return result
    }

    /// Adds the keys to a file FFmpeg just wrote, whose `moov` is its last box.
    static func add(_ tags: [String: String], to url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let end = try file.seekToEnd()
        var position: UInt64 = 0
        while position + 16 <= end {
            try file.seek(toOffset: position)
            guard let header = try file.read(upToCount: 16), header.count == 16 else { break }
            var size = header.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            if size == 1 { size = header.suffix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
            if header[4..<8] == Data("moov".utf8), position + size == end {
                let meta = metaBox(tags)
                try file.seekToEnd()
                try file.write(contentsOf: meta)
                try file.seek(toOffset: position)
                try file.write(contentsOf: number(UInt32(size) + UInt32(meta.count)))
                return
            }
            guard size >= 8 else { break }
            position += size
        }
        throw SteadyError.badResult("the file has no index at its end")
    }

    private static func metaBox(_ tags: [String: String]) -> Data {
        let sorted = tags.sorted { $0.key < $1.key }
        let handler = box("hdlr", number(0) + number(0) + Data("mdta".utf8) + Data(count: 13))
        let keys = box("keys", number(0) + number(UInt32(sorted.count))
            + sorted.reduce(into: Data()) { $0 += box("mdta", Data($1.key.utf8)) })
        let values = sorted.enumerated().reduce(into: Data()) { list, item in
            // Type 1 is UTF-8 text.
            let data = box("data", number(1) + number(0) + Data(item.element.value.utf8))
            list += number(UInt32(data.count + 8)) + number(UInt32(item.offset + 1)) + data
        }
        return box("meta", handler + keys + box("ilst", values))
    }

    private static func box(_ type: String, _ content: Data) -> Data {
        number(UInt32(content.count + 8)) + Data(type.utf8) + content
    }

    private static func number(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
}
