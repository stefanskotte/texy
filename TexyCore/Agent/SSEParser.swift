import Foundation

public struct SSEEvent: Equatable, Sendable {
    public var event: String?
    public var data: String

    public init(event: String?, data: String) {
        self.event = event
        self.data = data
    }
}

/// Line-based Server-Sent Events parser. Feed it one line at a time (without the terminator);
/// a blank line dispatches the event collected so far.
public struct SSEParser: Sendable {
    private var event: String?
    private var dataLines: [String] = []

    public init() {}

    public mutating func feed(line: String) -> SSEEvent? {
        if line.isEmpty { return dispatch() }
        if line.hasPrefix(":") { return nil }

        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = line[...]
            value = ""
        }

        switch field {
        case "event": event = String(value)
        case "data": dataLines.append(String(value))
        default: break // id, retry and unknown fields are not needed
        }
        return nil
    }

    /// Call at end of stream: dispatches an event that was not terminated by a blank line.
    public mutating func finish() -> SSEEvent? { dispatch() }

    private mutating func dispatch() -> SSEEvent? {
        defer { event = nil; dataLines = [] }
        guard !dataLines.isEmpty else { return nil }
        return SSEEvent(event: event, data: dataLines.joined(separator: "\n"))
    }
}

/// Splits a byte stream into lines on `\n`, `\r\n` or `\r`, keeping blank lines
/// (`URLSession.AsyncBytes.lines` drops them, which would break SSE dispatch).
struct SSELineSplitter {
    private var buffer: [UInt8] = []
    private var skipLF = false

    mutating func feed(_ byte: UInt8) -> String? {
        if byte == 0x0A {
            if skipLF { skipLF = false; return nil }
            return emit()
        }
        skipLF = false
        if byte == 0x0D {
            skipLF = true
            return emit()
        }
        buffer.append(byte)
        return nil
    }

    mutating func finish() -> String? {
        buffer.isEmpty ? nil : emit()
    }

    private mutating func emit() -> String {
        defer { buffer.removeAll(keepingCapacity: true) }
        return String(decoding: buffer, as: UTF8.self)
    }
}
