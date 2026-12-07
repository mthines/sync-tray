import Foundation

struct ParsedLogEvent: Sendable {
    enum EventType: Sendable {
        case syncStarted
        case syncCompleted
        case syncFailed(exitCode: Int, message: String?)
        case syncSkipped(reason: String)
        case driveNotMounted
        case syncAlreadyRunning
        case fileChange(FileChange)
        case stats(RcloneStats)
        case errorMessage(String)
        case transportChanged(ActiveTransport)
        case unknown
    }

    let timestamp: Date
    let type: EventType
    let rawLine: String
}

final class LogParser {
    private let jsonDecoder = JSONDecoder()
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private let fractionalDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let internetDateFormatter = ISO8601DateFormatter()
    private let plainTextPattern = try? NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) - (.+)$"#)

    // Regex to strip ANSI escape codes
    private let ansiPattern = try? NSRegularExpression(pattern: #"\u001B\[[0-9;]*[A-Za-z]"#)

    func parse(line: String) -> ParsedLogEvent? {
        let cleanLine = stripANSI(line)

        // Try JSON parsing first (rclone --use-json-log output)
        if cleanLine.hasPrefix("{") && cleanLine.hasSuffix("}") {
            return parseJSONLine(cleanLine)
        }

        // Fall back to plain text parsing (script markers)
        return parsePlainTextLine(cleanLine)
    }

    private func stripANSI(_ text: String) -> String {
        guard text.utf8.contains(27), let pattern = ansiPattern else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return pattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    private func parseJSONLine(_ line: String) -> ParsedLogEvent? {
        guard let data = line.data(using: .utf8) else {
            return nil
        }

        guard let entry = try? jsonDecoder.decode(RcloneLogEntry.self, from: data) else {
            return nil
        }

        let timestamp = fractionalDateFormatter.date(from: entry.time)
            ?? internetDateFormatter.date(from: entry.time) ?? Date()
        let msg = stripANSI(entry.msg)

        // Check for file operations. Safe ahead of the error branch below: `fileChange` is
        // nil for every error/critical line (`RcloneLogEntry.isErrorLevel`), so a "Failed to
        // copy: …" line naming a file falls through to `.errorMessage`.
        if let fileChange = entry.fileChange(cleanMessage: msg, timestamp: timestamp) {
            return ParsedLogEvent(
                timestamp: timestamp,
                type: .fileChange(fileChange),
                rawLine: line
            )
        }

        // Check for stats
        if let stats = entry.stats {
            return ParsedLogEvent(
                timestamp: timestamp,
                type: .stats(stats),
                rawLine: line
            )
        }

        // Capture error messages from rclone (error or critical level)
        if entry.isErrorLevel {
            // go-nfs's exclusive-create notice is logged at ERROR but is not a failure:
            // the macOS NFS client retries the create without O_EXCL and it succeeds.
            // Surfacing it would raise a "Last sync error" on a healthy Stream profile.
            if SyncLogPatterns.isBenignNFSExclusiveCreateNotice(msg) {
                return ParsedLogEvent(
                    timestamp: timestamp,
                    type: .unknown,
                    rawLine: line
                )
            }

            // Clean up error message using centralized patterns
            var errorMsg = SyncLogPatterns.cleanErrorMessage(msg)

            // Truncate very long messages — except a local access denial (privacy EPERM or
            // permissions EACCES): the path at its end is what the "blocked access" recovery
            // actions exclude, and a deep path easily runs past 200 characters.
            if errorMsg.count > 200, SyncLogPatterns.blockedAccessPath(in: errorMsg) == nil {
                errorMsg = String(errorMsg.prefix(200)) + "..."
            }

            return ParsedLogEvent(
                timestamp: timestamp,
                type: .errorMessage(errorMsg),
                rawLine: line
            )
        }

        // Check for sync failure messages (notice level)
        if SyncLogPatterns.isSyncFailed(msg) {
            // Transient "all files were changed" error should not trigger error UI
            if SyncLogPatterns.isTransientAllFilesChangedError(msg) {
                return ParsedLogEvent(
                    timestamp: timestamp,
                    type: .unknown,
                    rawLine: line
                )
            }
            let exitCode = SyncLogPatterns.extractExitCode(from: msg) ?? 1
            return ParsedLogEvent(
                timestamp: timestamp,
                type: .syncFailed(exitCode: exitCode, message: msg),
                rawLine: line
            )
        }

        return ParsedLogEvent(
            timestamp: timestamp,
            type: .unknown,
            rawLine: line
        )
    }

    private func parsePlainTextLine(_ line: String) -> ParsedLogEvent? {
        // Parse timestamp: "2026-02-14 10:30:00 - Message"
        guard let regex = plainTextPattern,
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else {
            return nil
        }

        guard let timestampRange = Range(match.range(at: 1), in: line),
              let messageRange = Range(match.range(at: 2), in: line) else {
            return nil
        }

        let timestampStr = String(line[timestampRange])
        let message = String(line[messageRange])
        let timestamp = dateFormatter.date(from: timestampStr) ?? Date()

        let eventType = parseEventType(from: message)

        return ParsedLogEvent(
            timestamp: timestamp,
            type: eventType,
            rawLine: line
        )
    }

    private func parseEventType(from message: String) -> ParsedLogEvent.EventType {
        if SyncLogPatterns.isScheduleCheckFailed(message) {
            return .syncFailed(exitCode: 1, message: message)
        }

        if SyncLogPatterns.isSyncStarted(message) {
            return .syncStarted
        }

        if SyncLogPatterns.isSyncCompleted(message) {
            return .syncCompleted
        }

        if SyncLogPatterns.isSyncFailed(message) {
            let exitCode = SyncLogPatterns.extractExitCode(from: message) ?? -1
            return .syncFailed(exitCode: exitCode, message: nil)
        }

        if SyncLogPatterns.isDriveNotMounted(message) {
            return .driveNotMounted
        }

        if SyncLogPatterns.isSyncAlreadyRunning(message) {
            return .syncAlreadyRunning
        }

        // A scheduled run that exited early after failing the pre-flight
        // reachability check. This closes the sync span/state that
        // `syncStarted` ("Starting bisync") opened moments earlier; without it
        // the profile stays stuck in `.syncing` until the next run.
        if SyncLogPatterns.isSyncSkipped(message) {
            return .syncSkipped(reason: "remote_unreachable")
        }

        // Transport fallback detection
        if SyncLogPatterns.isFallbackActivated(message) {
            let remoteName = SyncLogPatterns.extractFallbackRemoteName(from: message) ?? "unknown"
            return .transportChanged(.fallback(remoteName: remoteName))
        }

        if SyncLogPatterns.isPrimaryTransport(message) {
            return .transportChanged(.primary)
        }

        return .unknown
    }
}
