import Foundation

protocol LogWatcherDelegate: AnyObject {
    func logWatcher(_ watcher: LogWatcher, didReceiveNewLines lines: [String])
}

final class LogWatcher {
    enum DrainOutcome: Equatable {
        case drained
        case retry
        case invalidated
    }

    private var logPath: String
    var profileName = ""
    weak var delegate: LogWatcherDelegate?

    private var generation = UUID()
    private var reader: LogFileReader?
    private var observed: LogFileReader.Snapshot?
    private var source: DispatchSourceFileSystemObject?
    private var pollTimer: DispatchSourceTimer?
    private var framer: LogFileReader.Framer?
    private var cursor: UInt64 = 0
    private var pendingEOF: UInt64?
    private var startupSnapshot: LogFileReader.Snapshot?
    private var abortSnapshot: LogFileReader.Snapshot?
    private var isDrainingAbort = false
    private var discardAbortedRecords = false
    private var hasAppLaunchBoundary = false
    private var drainScheduled = false
    private var retryScheduled = false
    private var isActivelySyncing = false

    private let observeFileEvents: Bool
    private let recordRead: (UInt64, Int) throws -> Void
    private let didCancelSource: (Int32) -> Void

    init(
        logPath: String, observeFileEvents: Bool = true,
        recordRead: @escaping (UInt64, Int) throws -> Void = { _, _ in },
        didCancelSource: @escaping (Int32) -> Void = { _ in }
    ) {
        self.logPath = logPath
        self.observeFileEvents = observeFileEvents
        self.recordRead = recordRead
        self.didCancelSource = didCancelSource
    }

    func updateLogPath(_ path: String) {
        logPath = path
        startWatching()
    }

    func startWatching() {
        dispatchPrecondition(condition: .onQueue(.main))
        stopWatching()

        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: logPath) {
            let directory = (logPath as NSString).deletingLastPathComponent
            try? fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
            fileManager.createFile(atPath: logPath, contents: nil)
        }

        let token = generation
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            guard let self, self.generation == token else { return }
            self.scheduleDrain(fromPoll: true)
        }
        pollTimer = timer
        schedulePoll()
        timer.resume()

        // Initial context still arrives synchronously, before SyncManager registers
        // this watcher. The asynchronous catch-up delivers only later complete rows.
        do {
            startupSnapshot = try openReader()
            deliver(try readStartupContext())
            scheduleDrain()
        } catch {
            recover(reason: "read_error")
        }
    }

    func stopWatching() {
        dispatchPrecondition(condition: .onQueue(.main))
        generation = UUID()
        pollTimer?.cancel()
        pollTimer = nil
        closeReader()
        observed = nil
        startupSnapshot = nil
        abortSnapshot = nil
        isDrainingAbort = false
        discardAbortedRecords = false
        hasAppLaunchBoundary = false
        cursor = 0
        framer = nil
        drainScheduled = false
        retryScheduled = false
    }

    func setActivelySyncing(_ active: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard isActivelySyncing != active else { return }
        isActivelySyncing = active
        schedulePoll()
    }

    private func schedulePoll() {
        let interval = isActivelySyncing ? 2.5 : 5.0
        pollTimer?.schedule(deadline: .now() + interval, repeating: interval)
    }

    private func closeReader() {
        source?.cancel()
        source = nil
        reader = nil
        pendingEOF = nil
    }

    private func openReader(readReplacementBoundary: Bool = false) throws -> LogFileReader.Snapshot {
        let reader = try LogFileReader(path: logPath, recordRead: recordRead)
        let snapshot = try reader.snapshot()
        if let previous = observed, previous.device == snapshot.device && previous.inode == snapshot.inode {
            if snapshot.size < previous.size { resetFraming(reader) }
        } else {
            if discardAbortedRecords {
                abortSnapshot = nil
                hasAppLaunchBoundary = false
            }
            let skipsFragment = try readReplacementBoundary && snapshot.size > 0
                && reader.read(at: snapshot.size - 1, count: 1).first != 10
            startupSnapshot = nil
            cursor = snapshot.size
            framer = reader.makeFramer(skipsFragment: skipsFragment)
        }
        observed = snapshot
        self.reader = reader

        if observeFileEvents {
            let token = generation
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: reader.descriptor, eventMask: [.write, .extend, .rename, .delete, .revoke], queue: .main
            )
            source.setEventHandler { [weak self, weak reader] in
                guard let self, let reader, self.generation == token, self.reader === reader else { return }
                self.scheduleDrain()
            }
            let descriptor = reader.descriptor
            let cancelled = didCancelSource
            // The source retains only its own descriptor owner through cancellation.
            source.setCancelHandler { [reader] in
                withExtendedLifetime(reader) { cancelled(descriptor) }
            }
            self.source = source
            source.resume()
        }
        return snapshot
    }

    private func readStartupContext() throws -> [String] {
        guard let snapshot = startupSnapshot, let reader else { return [] }
        let length = Int(min(snapshot.size, UInt64(LogFileReader.chunkSize)))
        guard length > 0 else {
            startupSnapshot = nil
            return []
        }
        let lower = snapshot.size - UInt64(length)
        let bytes = try reader.read(at: lower, count: length)
        var framing = reader.makeFramer(skipsFragment: lower > 0 && bytes.first != 10)
        let lines = frame(bytes, using: &framing)
        framer = framing
        startupSnapshot = nil
        return Array(lines.suffix(50))
    }

    private func resetFraming(_ reader: LogFileReader) {
        startupSnapshot = nil
        if discardAbortedRecords {
            abortSnapshot = nil
            hasAppLaunchBoundary = false
        }
        cursor = 0
        framer = reader.makeFramer(skipsFragment: false)
        pendingEOF = nil
    }

    /// Resolves the current file and observes size before any read.
    private func observe() throws -> LogFileReader.Snapshot {
        guard let reader, let previous = observed else {
            return try openReader(readReplacementBoundary: true)
        }
        guard reader.stillAtPath(logPath, snapshot: previous) else {
            closeReader()
            let replacement = try openReader(readReplacementBoundary: true)
            TelemetryService.shared.recordLogWatcherRecovery(reason: "file_replaced", profileName: profileName)
            return replacement
        }
        let snapshot = try reader.snapshot()
        if snapshot.size < previous.size { resetFraming(reader) }
        observed = snapshot
        return snapshot
    }

    private func recover(reason: String) {
        closeReader()
        guard !retryScheduled else { return }
        retryScheduled = true
        TelemetryService.shared.recordLogWatcherRecovery(reason: reason, profileName: profileName)
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.generation == token else { return }
            self.retryScheduled = false
            self.scheduleDrain()
        }
    }

    private func scheduleDrain(fromPoll: Bool = false) {
        guard !drainScheduled, !retryScheduled, !isDrainingAbort else { return }
        drainScheduled = true
        let token = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token else { return }
            self.drainScheduled = false
            // A synchronous abort drain may have entered recovery since scheduling this turn.
            guard !self.retryScheduled, !self.isDrainingAbort else { return }
            self.readTurn(token: token, fromPoll: fromPoll)
        }
    }

    private func readTurn(token: UUID, fromPoll: Bool) {
        do {
            let snapshot = try observe()
            if discardAbortedRecords {
                try discardAbortBoundary(in: snapshot)
                if cursor < snapshot.size { scheduleDrain() }
                return
            }
            if startupSnapshot != nil {
                // The manager is registered now. Recover only framing, never deliver
                // historical complete records as live events.
                _ = try readStartupContext()
                scheduleDrain()
                return
            }
            if fromPoll && pendingEOF == nil && cursor < snapshot.size {
                TelemetryService.shared.recordLogWatcherRecovery(
                    reason: "missed_bytes", profileName: profileName, missedBytes: snapshot.size - cursor
                )
            }
            let end = pendingEOF ?? snapshot.size
            pendingEOF = end
            try readBatch(to: end)
            guard generation == token else { return }
            if cursor >= end { pendingEOF = nil }
            if cursor < snapshot.size { scheduleDrain() }
        } catch {
            recover(reason: fromPoll ? "polling_error" : "read_error")
        }
    }

    /// Drain a fixed EOF synchronously while SyncManager owns the abort.
    /// An I/O failure keeps ordinary delivery blocked until the boundary is resolved.
    @discardableResult
    func readPendingLines() -> DrainOutcome {
        dispatchPrecondition(condition: .onQueue(.main))
        guard pollTimer != nil else { return .invalidated }
        isDrainingAbort = true
        let token = generation
        do {
            let snapshot = try observe()
            if discardAbortedRecords { try discardAbortBoundary(in: snapshot) }
            let boundary = abortSnapshot ?? snapshot
            abortSnapshot = boundary
            if snapshot.device != boundary.device || snapshot.inode != boundary.inode || snapshot.size < boundary.size {
                // The old snapshot can no longer be drained. Seek past the current
                // contents so they cannot later be delivered under a new run.
                if let reader { try skipContents(through: snapshot.size, reader: reader) }
                SyncTraySettings.debugLog("Abort log drain invalidated for \(profileName)")
                endAbortDrain()
                return .invalidated
            }
            _ = try readStartupContext()
            while generation == token && cursor < boundary.size {
                try readBatch(to: boundary.size)
            }
            guard generation == token else { return .invalidated }
            endAbortDrain()
            return .drained
        } catch {
            closeReader()
            TelemetryService.shared.recordLogWatcherRecovery(reason: "read_error", profileName: profileName)
            return .retry
        }
    }

    /// Resume ordinary polling after abort recovery times out or is cancelled.
    /// The first readable snapshot must resolve the old boundary before delivery.
    func deferAbortDrain() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard pollTimer != nil else { return }
        if !isDrainingAbort && !discardAbortedRecords {
            abortSnapshot = try? observe()
        }
        isDrainingAbort = false
        discardAbortedRecords = true
        recover(reason: "read_error")
    }

    /// Establish the boundary immediately before an app-driven writer starts.
    /// An empty file gives a writer recreating the log an inode the watcher can recognize.
    func captureAppLaunchBoundary() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard discardAbortedRecords else { return }
        var info = stat()
        if fstatat(AT_FDCWD, logPath, &info, 0) != 0 && errno == ENOENT {
            let directory = (logPath as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let fd = open(logPath, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
            if fd >= 0 { close(fd) }
        }
        guard fstatat(AT_FDCWD, logPath, &info, 0) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            return
        }
        let snapshot = LogFileReader.Snapshot(size: UInt64(info.st_size), device: info.st_dev, inode: info.st_ino)
        closeReader()
        // Observe from the new boundary even when the previous inode has been replaced.
        // Ordinary recovery applies the boundary before it emits any rows.
        // A later launch can finish before recovery. Keep the first launch's
        // cutoff unless an observed replacement or shrink invalidates it.
        let preservesEarlierLaunch = hasAppLaunchBoundary && observed.map {
            $0.device == snapshot.device && $0.inode == snapshot.inode && $0.size <= snapshot.size
        } == true
        observed = snapshot
        if !preservesEarlierLaunch {
            abortSnapshot = snapshot
            hasAppLaunchBoundary = true
        }
    }

    private func discardAbortBoundary(in snapshot: LogFileReader.Snapshot) throws {
        guard let reader else { throw CocoaError(.fileReadUnknown) }
        if let boundary = abortSnapshot,
           boundary.device == snapshot.device, boundary.inode == snapshot.inode,
           boundary.size <= snapshot.size {
            // On the same file, preserve records appended after the captured EOF.
            try skipContents(through: boundary.size, reader: reader)
        } else {
            // A missing or invalid cutoff leaves this snapshot's history ambiguous.
            try skipContents(through: snapshot.size, reader: reader)
        }
        abortSnapshot = nil
        discardAbortedRecords = false
        hasAppLaunchBoundary = false
    }

    private func skipContents(through offset: UInt64, reader: LogFileReader) throws {
        let skipsFragment = try offset > 0 && reader.read(at: offset - 1, count: 1).first != 10
        cursor = offset
        startupSnapshot = nil
        framer = reader.makeFramer(skipsFragment: skipsFragment)
    }

    private func endAbortDrain() {
        abortSnapshot = nil
        pendingEOF = nil
        isDrainingAbort = false
        scheduleDrain()
    }

    private func readBatch(to end: UInt64) throws {
        guard cursor < end, let reader, var framing = framer else { return }
        let count = Int(min(end - cursor, UInt64(LogFileReader.chunkSize)))
        let bytes = try reader.read(at: cursor, count: count)
        cursor += UInt64(count)
        framer = nil
        let lines = frame(bytes, using: &framing)
        framer = framing
        deliver(lines)
    }

    private func frame(_ data: Data, using framing: inout LogFileReader.Framer) -> [String] {
        var lines: [String] = []
        framing.consume(data) { line in
            let withoutCR = line.last == "\r" ? String(line.dropLast()) : line
            let trimmed = withoutCR.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { lines.append(trimmed) }
        }
        return lines
    }

    private func deliver(_ lines: [String]) {
        if !lines.isEmpty { delegate?.logWatcher(self, didReceiveNewLines: lines) }
    }

    #if DEBUG
    var readOffset: UInt64 { cursor }
    #endif

    deinit {
        pollTimer?.cancel()
        source?.cancel()
    }
}
