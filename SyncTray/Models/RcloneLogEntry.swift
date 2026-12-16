import Foundation

struct RcloneLogEntry: Codable {
    let level: String
    let msg: String
    let time: String
    let object: String?
    let objectType: String?
    let stats: RcloneStats?
    let source: String?
    let size: Int?

    enum CodingKeys: String, CodingKey {
        case level, msg, time, object, source, size
        case objectType = "objectType"
        case stats
    }
}

struct RcloneStats: Codable, Sendable {
    let bytes: Int?
    let checks: Int?
    let deletedDirs: Int?
    let deletes: Int?
    let elapsedTime: Double?
    let errors: Int?
    let eta: Int?
    let fatalError: Bool?
    let renames: Int?
    let retryError: Bool?
    let speed: Double?
    let totalBytes: Int?
    let totalChecks: Int?
    let totalTransfers: Int?
    let transferTime: Double?
    let transfers: Int?

    // Per-file transfer progress (active transfers)
    let transferring: [TransferringFile]?
    // Files currently being checked
    let checking: [String]?
    // Last error message
    let lastError: String?
    // Number of files listed during scan phase
    let listed: Int?
}

/// Per-file transfer progress information from rclone stats
struct TransferringFile: Codable, Identifiable, Equatable, Sendable {
    let name: String
    let size: Int64?
    let bytes: Int64?
    let percentage: Int?
    let speed: Double?
    let speedAvg: Double?
    let eta: Int?

    var id: String { name }

    /// The filename component of the path
    var fileName: String {
        (name as NSString).lastPathComponent
    }

    /// The directory component of the path
    var directory: String {
        let dir = (name as NSString).deletingLastPathComponent
        return dir.isEmpty ? "/" : dir
    }

    /// Format the progress line for display
    /// Example: "44% /11.2Gi, 4.2Mi/s, 24m51s"
    var formattedProgress: String {
        var parts: [String] = []

        // Percentage
        if let pct = percentage {
            parts.append("\(pct)%")
        }

        // Size (total)
        if let totalSize = size, totalSize > 0 {
            let sizeStr = ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
            parts.append("/\(sizeStr)")
        }

        // Speed
        if let spd = speed ?? speedAvg, spd > 0 {
            let speedStr = ByteCountFormatter.string(fromByteCount: Int64(spd), countStyle: .file)
            parts.append("\(speedStr)/s")
        }

        // ETA
        if let etaSecs = eta, etaSecs > 0 {
            parts.append(SyncFormatters.formatETAWithSeconds(etaSecs))
        }

        return parts.joined(separator: ", ")
    }

    /// Truncate filename to fit in available space
    func truncatedName(maxLength: Int = 40) -> String {
        guard maxLength > 0 else { return "" }
        guard name.count > maxLength else { return name }

        // Try to show the meaningful part (usually the filename)
        let components = name.components(separatedBy: "/")
        if let fileName = components.last, fileName.count <= maxLength {
            let prefixLength = maxLength - fileName.count - 3  // -3 for "…/"
            if prefixLength > 0 {
                let pathPrefix = String(name.prefix(prefixLength))
                return "\(pathPrefix)…/\(fileName)"
            }
            // Not enough room for path prefix, fall through to middle truncation
        }

        // Just truncate from the middle
        let halfLen = (maxLength - 1) / 2
        let start = name.prefix(halfLen)
        let end = name.suffix(halfLen)
        return "\(start)…\(end)"
    }
}

extension RcloneLogEntry {
    var date: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: time) {
            return date
        }
        // Try without fractional seconds
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: time)
    }

    /// rclone's error and critical levels — the lines `LogParser` surfaces as `.errorMessage`.
    /// Single source for that predicate, shared with `fileChange` below.
    var isErrorLevel: Bool {
        level == "error" || level == "critical"
    }

    var fileChange: FileChange? {
        fileChange(cleanMessage: stripANSICodes(msg), timestamp: date ?? Date())
    }

    func fileChange(cleanMessage: String, timestamp: Date) -> FileChange? {
        // An error line is never a change, even when it names the file and its text contains
        // an action word. rclone logs a failed operation at ERROR with the file as `object` —
        // "Failed to copy: …" (operations/copy.go), "Couldn't delete: …" (operations.go),
        // "Failed to rename: …" (dedupe.go) — and the substring match in `parseOperation` read
        // those as Updated / Deleted / Renamed: the failed file showed up in Recent Changes and
        // the sync-completed count, and the error never reached the "Last sync error" banner
        // or the `Sync error` telemetry. rclone logs successful changes at INFO.
        guard !isErrorLevel else { return nil }

        // First, try with the object field (standard rclone format)
        if let objectPath = object, !objectPath.isEmpty {
            if let operation = parseOperation(from: cleanMessage) {
                return FileChange(
                    timestamp: timestamp,
                    path: objectPath,
                    operation: operation
                )
            }
        }

        // Fall back to parsing bisync-style messages
        return parseBisyncFileChange(from: cleanMessage, timestamp: timestamp)
    }

    private func stripANSICodes(_ text: String) -> String {
        // Remove ANSI escape codes like \u001b[36m, \u001b[0m, etc.
        let pattern = #"\u{001B}\[[0-9;]*[A-Za-z]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    /// Parse bisync-style messages like:
    /// - "- Path1    File was deleted          - KAIJU/file.mp4"
    /// - "- Path2    File is new               - folder/newfile.txt"
    private func parseBisyncFileChange(from message: String, timestamp: Date) -> FileChange? {
        let pattern = #"- Path[12]\s+(.+?)\s+-\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
              let opRange = Range(match.range(at: 1), in: message),
              let pathRange = Range(match.range(at: 2), in: message) else {
            return nil
        }

        let opText = String(message[opRange]).lowercased()
        let filePath = String(message[pathRange])
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))

        let operation: FileChange.Operation
        if opText.contains("deleted") { operation = .deleted }
        else if opText.contains("new") { operation = .copied }
        else if opText.contains("changed") || opText.contains("newer") || opText.contains("older") { operation = .updated }
        else { return nil }

        return FileChange(timestamp: timestamp, path: filePath, operation: operation)
    }

    private func parseOperation(from message: String) -> FileChange.Operation? {
        let lowercased = message.lowercased()

        if lowercased.contains("copied") || lowercased.contains("copy") {
            if lowercased.contains("new") {
                return .copied
            }
            return .updated
        }
        if lowercased.contains("deleted") || lowercased.contains("delete") {
            return .deleted
        }
        if lowercased.contains("renamed") || lowercased.contains("rename") || lowercased.contains("moved") {
            return .renamed
        }
        if lowercased.contains("updated") || lowercased.contains("update") {
            return .updated
        }

        return nil
    }
}
