//
//  LogEntry.swift
//  Aidoku
//
//  Created by Skitty on 11/17/25.
//

import Foundation

struct LogEntry {
    let date: Date
    let type: LogType
    let message: String

    private static let dateFormatterLock = NSLock()
    private static let dateFormatter: DateFormatter = {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "MM/dd HH:mm:ss.SSS"
        return dateFormatter
    }()

    func formatted() -> String {
        Self.dateFormatterLock.lock()
        let timestamp = Self.dateFormatter.string(from: date)
        Self.dateFormatterLock.unlock()
        return "[\(timestamp)] \(type != .default ? "[\(type.toString())] " : "")\(message)"
    }
}
