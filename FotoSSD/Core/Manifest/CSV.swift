import Foundation

/// CSV as used on the SSD (spec §5.3): UTF-8 with BOM, `,` separator, RFC 4180 quoting, `\r\n` line ends.
enum CSV {
    static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// One record, ending in `\r\n`. Fields with `,`, `"`, CR or LF are quoted; `"` is doubled.
    static func encodeRecord(_ fields: [String]) -> String {
        fields.map(quoteIfNeeded).joined(separator: ",") + "\r\n"
    }

    static func quoteIfNeeded(_ field: String) -> String {
        // Bytes, not Characters: "\r\n" is a single Character in Swift.
        let needsQuotes = field.utf8.contains { $0 == UInt8(ascii: ",") || $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: "\r") || $0 == UInt8(ascii: "\n") }
        guard needsQuotes else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    struct ParseResult: Equatable {
        let records: [[String]]
        let hasByteOrderMark: Bool
        /// Bytes up to the end of the last complete record (the `\r\n` included).
        let completeByteCount: Int
        /// True if bytes after the last complete record were ignored (the disk was disconnected
        /// while writing). The caller truncates the file to `completeByteCount` before appending.
        var hasIncompleteTail: Bool { completeByteCount < totalByteCount }
        let totalByteCount: Int
    }

    /// Tolerant parser: only records terminated by `\r\n` (outside quotes) are returned.
    static func parse(_ data: Data) -> ParseResult {
        let bytes = [UInt8](data)
        let hasBOM = bytes.starts(with: byteOrderMark)
        let start = hasBOM ? byteOrderMark.count : 0

        let quote = UInt8(ascii: "\"")
        let comma = UInt8(ascii: ",")
        let cr = UInt8(ascii: "\r")
        let lf = UInt8(ascii: "\n")

        var records: [[String]] = []
        var record: [String] = []
        var field: [UInt8] = []
        var inQuotes = false
        var atFieldStart = true
        var completeEnd = start
        var index = start

        func endField() {
            record.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
            atFieldStart = true
        }

        while index < bytes.count {
            let byte = bytes[index]
            if inQuotes {
                if byte == quote {
                    if index + 1 < bytes.count, bytes[index + 1] == quote {
                        field.append(quote)
                        index += 2
                    } else {
                        inQuotes = false
                        index += 1
                    }
                } else {
                    field.append(byte)
                    index += 1
                }
                continue
            }
            if byte == quote, atFieldStart {
                inQuotes = true
                atFieldStart = false
                index += 1
            } else if byte == comma {
                endField()
                index += 1
            } else if byte == cr, index + 1 < bytes.count, bytes[index + 1] == lf {
                endField()
                records.append(record)
                record.removeAll(keepingCapacity: true)
                index += 2
                completeEnd = index
            } else {
                field.append(byte)
                atFieldStart = false
                index += 1
            }
        }

        return ParseResult(
            records: records,
            hasByteOrderMark: hasBOM,
            completeByteCount: completeEnd,
            totalByteCount: bytes.count
        )
    }
}
