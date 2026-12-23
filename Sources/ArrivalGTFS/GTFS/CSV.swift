//
//  CSV.swift
//
//
//  Created by Emma K Alexandra on 1/28/20.
//

import Foundation

public struct CSVLine {
    public let keys: [String]
    public let values: [String]

    public var dict: [String: String] {
        Dictionary(uniqueKeysWithValues: zip(keys, values))
    }

    public subscript(key: String) -> String? {
        guard let index = keys.firstIndex(of: key), values.count > index else {
            return nil
        }
        return values[index]
    }
}

public enum CSVError: Error {
    case unableToCreateReader
    case emptyFile
    case missingColumns([String])
}

/// Parses a whole CSV file, including quoted fields that contain commas, quotes or newlines.
struct CSVTable {
    let header: [String]
    let rows: [CSVLine]

    init(path: URL) throws {
        guard let data = try? Data(contentsOf: path) else {
            throw CSVError.unableToCreateReader
        }
        try self.init(data: data)
    }

    init(data: Data) throws {
        var records = CSVTable.records(in: [UInt8](data))
        guard !records.isEmpty else {
            throw CSVError.emptyFile
        }
        let header = records.removeFirst()
        self.header = header
        self.rows = records.map { CSVLine(keys: header, values: $0) }
    }

    private static func records(in bytes: [UInt8]) -> [[String]] {
        let quote = UInt8(ascii: "\""), comma = UInt8(ascii: ",")
        let newline = UInt8(ascii: "\n"), carriageReturn = UInt8(ascii: "\r")
        let space = UInt8(ascii: " "), tab = UInt8(ascii: "\t")

        return bytes.withUnsafeBufferPointer { bytes in
            var records: [[String]] = []
            var record: [String] = []
            // Skip a UTF-8 byte order mark
            var i = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0

            func endRecord() {
                // Blank lines are not records
                if record.count > 1 || record.first?.isEmpty == false {
                    records.append(record)
                }
                let columns = record.count
                record = []
                record.reserveCapacity(columns)
            }

            while i < bytes.count {
                while i < bytes.count, bytes[i] == space || bytes[i] == tab { i += 1 }

                if i < bytes.count, bytes[i] == quote {
                    i += 1
                    var field: [UInt8] = []
                    while i < bytes.count {
                        if bytes[i] == quote {
                            if i + 1 < bytes.count, bytes[i + 1] == quote {
                                i += 1 // an escaped quote
                            } else {
                                i += 1
                                break
                            }
                        }
                        field.append(bytes[i])
                        i += 1
                    }
                    record.append(String(decoding: field, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines))
                    while i < bytes.count, bytes[i] != comma, bytes[i] != newline { i += 1 }
                } else {
                    let start = i
                    while i < bytes.count, bytes[i] != comma, bytes[i] != newline { i += 1 }
                    var end = i
                    while end > start, bytes[end - 1] == space || bytes[end - 1] == tab
                            || bytes[end - 1] == carriageReturn { end -= 1 }
                    record.append(String(decoding: bytes[start..<end], as: UTF8.self))
                }

                if i >= bytes.count {
                    break
                } else if bytes[i] == newline {
                    endRecord()
                } else if i + 1 == bytes.count {
                    record.append("") // the file ends straight after a comma
                }
                i += 1
            }
            endRecord()
            return records
        }
    }
}
