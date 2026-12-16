import Foundation

@MainActor
protocol LogWatcherDelegate: AnyObject {
    func logWatcher(_ watcher: LogWatcher, didReceive record: LogWatcher.Record)
}

@MainActor
final class LogWatcher {
    enum DrainOutcome: Equatable {
        case drained
        case retry
        case invalidated
    }

    struct Record: Sendable {
        let line: String
        let event: ParsedLogEvent?
    }

    fileprivate struct Batch: Sendable {
        let id: UUID
        let records: [Record]
    }

    private let reader: WatcherReader
    private let mailbox = WatcherMailbox()
    private var logPath: String
    var profileName = ""
    var profileID: UUID?
    weak var delegate: LogWatcherDelegate?
    private var generation: UUID?
    private var delivery: (batch: Batch, index: Int)?
    private var drainingAbort = false
    private var abandonedDrain = false
    #if DEBUG
    var holdDeliveryForTest: ((@escaping @MainActor () -> Void) -> Void)?
    var beforeAbortJoinForTest: (() -> Void)?
    var beforeReadyClaimForTest: (() -> Void)?
    #endif

    init(
        logPath: String, observeFileEvents: Bool = true,
        recordRead: @escaping @Sendable (UInt64, Int) throws -> Void = { _, _ in },
        didCancelSource: @escaping @Sendable (Int32) -> Void = { _ in },
        observeFramedRecords: Bool = false,
        didObservePostReadShrink: @escaping @Sendable () -> Void = {}
    ) {
        self.logPath = logPath
        reader = WatcherReader(observeFileEvents: observeFileEvents, recordRead: recordRead,
                               didCancelSource: didCancelSource, observeFramedRecords: observeFramedRecords,
                               didObservePostReadShrink: didObservePostReadShrink)
    }

    func updateLogPath(_ path: String) {
        logPath = path
        startWatching()
    }

    func startWatching() {
        stopWatching()
        let token = UUID()
        generation = token
        let path = logPath
        let mailbox = mailbox
        reader.queue.sync { [reader] in
            reader.start(path: path, generation: token, mailbox: mailbox, onReady: { [weak self] batchID in
                guard let watcher = self else { return }
                DispatchQueue.main.async { [weak watcher] in
                    watcher?.runScheduledDelivery { [weak watcher] in
                        watcher?.takeReady(batchID, generation: token)
                    }
                }
            }, onRecovery: { [weak self] reason, missedBytes in
                guard let watcher = self else { return }
                DispatchQueue.main.async { [weak watcher] in
                    guard let watcher, watcher.generation == token else { return }
                    TelemetryService.shared.recordLogWatcherRecovery(
                        reason: reason, profileName: watcher.profileName, missedBytes: missedBytes ?? 0
                    )
                }
            })
        }
    }

    func stopWatching() {
        generation = nil
        delivery = nil
        drainingAbort = false
        abandonedDrain = false
        mailbox.clear()
        reader.queue.async { [reader] in reader.stop() }
    }

    func setActivelySyncing(_ active: Bool) {
        reader.queue.async { [reader] in reader.setActivelySyncing(active) }
    }

    private func takeReady(_ id: UUID, generation token: UUID) {
        guard generation == token, !drainingAbort else { return }
        if delivery?.batch.id == id {
            deliverTurn(id, generation: token)
            return
        }
        guard delivery == nil else { return }
        #if DEBUG
        beforeReadyClaimForTest?()
        #endif
        switch mailbox.claim(id) {
        case .invalid:
            acknowledge(id, generation: token)
        case .missing, .paused:
            break
        case .claimed(let batch):
            delivery = (batch, 0)
            deliverTurn(id, generation: token)
        }
    }

    private func deliverTurn(_ id: UUID, generation token: UUID) {
        guard generation == token, !drainingAbort, let current = delivery, current.batch.id == id else { return }
        let end = min(current.index + 128, current.batch.records.count)
        for index in current.index..<end {
            switch mailbox.eventClaim(in: id) {
            case .paused:
                return
            case .invalid:
                delivery = nil
                acknowledge(id, generation: token)
                return
            case .valid:
                break
            }
            delivery?.index = index + 1
            delegate?.logWatcher(self, didReceive: current.batch.records[index])
            guard generation == token, !drainingAbort, delivery?.batch.id == id else { return }
        }
        if end == current.batch.records.count {
            delivery = nil
            acknowledge(id, generation: token)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.runScheduledDelivery { [weak self] in self?.deliverTurn(id, generation: token) }
            }
        }
    }

    private func acknowledge(_ id: UUID, generation token: UUID) {
        reader.queue.async { [reader] in reader.acknowledge(id, generation: token) }
    }

    private func runScheduledDelivery(_ action: @escaping @MainActor () -> Void) {
        #if DEBUG
        if let holdDeliveryForTest {
            holdDeliveryForTest(action)
            return
        }
        #endif
        action()
    }

    /// Freeze ordinary delivery, preserve its unconsumed suffix, then drain the
    /// same reader through the abort EOF while the caller still owns the abort.
    @discardableResult
    func readPendingLines() -> DrainOutcome {
        guard let token = generation else { return .invalidated }
        drainingAbort = true
        #if DEBUG
        beforeAbortJoinForTest?()
        #endif
        let (preparation, readyID) = reader.queue.sync {
            let outcome = reader.prepareAbort()
            return (outcome, reader.pendingBatchID)
        }
        guard preparation == .drained else {
            if preparation == .invalidated { endAbort() }
            return preparation
        }

        let current = delivery
        delivery = nil
        if let current, current.batch.id == readyID {
            guard applyAbortBatch(current.batch, startingAt: current.index, generation: token) else {
                return .invalidated
            }
        } else if let readyID, case .claimed(let batch) = mailbox.claim(readyID) {
            guard applyAbortBatch(batch, startingAt: 0, generation: token) else { return .invalidated }
        }

        while generation == token {
            switch reader.queue.sync(execute: { reader.nextAbortBatch() }) {
            case .failure:
                return .retry
            case .finished:
                endAbort()
                return .drained
            case .invalidated:
                endAbort()
                return .invalidated
            case .batch(let batch):
                guard applyAbortBatch(batch, startingAt: 0, generation: token) else { return .invalidated }
            }
        }
        return .invalidated
    }

    private func applyAbortBatch(_ batch: Batch, startingAt index: Int, generation token: UUID) -> Bool {
        for record in batch.records[index...] {
            delegate?.logWatcher(self, didReceive: record)
            guard generation == token else { return false }
        }
        reader.queue.sync { reader.acknowledge(batch.id, generation: token) }
        return true
    }

    private func endAbort() {
        mailbox.clear()
        delivery = nil
        drainingAbort = false
        reader.queue.async { [reader] in reader.endAbortDrain() }
    }

    func deferAbortDrain() {
        guard generation != nil else { return }
        // Stop callbacks now. The reader freezes or retains the EOF on its queue.
        drainingAbort = false
        abandonedDrain = true
        delivery = nil
        reader.queue.sync { reader.deferAbortDrain() }
    }

    func captureAppLaunchBoundary() {
        guard abandonedDrain else { return }
        abandonedDrain = reader.queue.sync { reader.captureAppLaunchBoundary() }
    }

    #if DEBUG
    var readOffset: UInt64 { reader.queue.sync { reader.readOffset } }
    var hasPendingBatchForTest: Bool { reader.queue.sync { reader.pendingBatchID != nil } }

    func requestDrainForTest() {
        reader.queue.async { [reader] in reader.handleSignal() }
    }
    #endif

    deinit {
        reader.queue.async { [reader] in reader.stop() }
    }
}

private final class WatcherMailbox: @unchecked Sendable {
    enum Claim {
        case invalid
        case claimed(LogWatcher.Batch)
        case missing
        case paused
    }

    enum EventClaim { case valid, invalid, paused }

    private let lock = NSLock()
    private var batch: LogWatcher.Batch?
    private var activeBatchID: UUID?
    private var invalidBatchID: UUID?
    private var pausedBatchID: UUID?
    private var waitsForResume = false

    func stage(_ result: LogWatcher.Batch) {
        lock.withLock {
            precondition(batch == nil)
            invalidBatchID = nil
            pausedBatchID = nil
            waitsForResume = false
            activeBatchID = result.id
            batch = result
        }
    }

    func claim(_ id: UUID) -> Claim {
        lock.withLock {
            if invalidBatchID == id { return .invalid }
            if pausedBatchID == id {
                waitsForResume = true
                return .paused
            }
            guard let staged = batch, staged.id == id else { return .missing }
            defer { batch = nil }
            return .claimed(staged)
        }
    }

    func invalidate(_ id: UUID) -> Bool {
        lock.withLock {
            guard activeBatchID == id else { return false }
            if batch?.id == id { batch = nil }
            invalidBatchID = id
            pausedBatchID = nil
            defer { waitsForResume = false }
            return waitsForResume
        }
    }

    func pause(_ id: UUID) {
        lock.withLock {
            if activeBatchID == id, invalidBatchID != id { pausedBatchID = id }
        }
    }

    func resume(_ id: UUID) -> Bool {
        lock.withLock {
            guard pausedBatchID == id else { return false }
            pausedBatchID = nil
            defer { waitsForResume = false }
            return waitsForResume
        }
    }

    func eventClaim(in id: UUID) -> EventClaim {
        lock.withLock {
            guard activeBatchID == id, invalidBatchID != id else { return .invalid }
            guard pausedBatchID == id else { return .valid }
            waitsForResume = true
            return .paused
        }
    }

    func clear() {
        lock.withLock {
            batch = nil
            activeBatchID = nil
            invalidBatchID = nil
            pausedBatchID = nil
            waitsForResume = false
        }
    }
}

// File state is confined to the utility queue. The mailbox owns its own lock.
private final class WatcherReader: @unchecked Sendable {
    enum AbortBatch {
        case batch(LogWatcher.Batch)
        case finished
        case invalidated
        case failure
    }

    private struct PendingRead {
        let id: UUID
        let end: UInt64
        let framer: LogFileReader.Framer
        let snapshot: LogFileReader.Snapshot
        let epoch: UUID
    }

    let queue = DispatchQueue(label: "SyncTray.LogWatcher", qos: .utility)
    private let parser = LogParser()
    private var logPath = ""
    private var generation: UUID?
    private var mailbox: WatcherMailbox?
    private var onReady: (@Sendable (UUID) -> Void)?
    private var onRecovery: (@Sendable (String, UInt64?) -> Void)?
    private var pendingRead: PendingRead?
    var pendingBatchID: UUID? { pendingRead?.id }
    private var recoveredStartup = false
    private var reader: LogFileReader?
    private var observed: LogFileReader.Snapshot?
    private var epoch = UUID()
    private var source: DispatchSourceFileSystemObject?
    private var pollTimer: DispatchSourceTimer?
    private var framer: LogFileReader.Framer?
    private var cursor: UInt64 = 0
    private var pendingEOF: UInt64?
    private var startupSnapshot: LogFileReader.Snapshot?
    private var abortSnapshot: LogFileReader.Snapshot?
    private var abortEpoch: UUID?
    private var isDrainingAbort = false
    private var discardAbortedRecords = false
    private var hasAppLaunchBoundary = false
    private var drainScheduled = false
    private var retryScheduled = false
    private var isActivelySyncing = false

    private let observeFileEvents: Bool
    private let observeFramedRecords: Bool
    private let didObservePostReadShrink: @Sendable () -> Void
    private let recordRead: @Sendable (UInt64, Int) throws -> Void
    private let didCancelSource: @Sendable (Int32) -> Void

    init(observeFileEvents: Bool, recordRead: @escaping @Sendable (UInt64, Int) throws -> Void,
         didCancelSource: @escaping @Sendable (Int32) -> Void, observeFramedRecords: Bool,
         didObservePostReadShrink: @escaping @Sendable () -> Void) {
        self.observeFileEvents = observeFileEvents
        self.recordRead = recordRead
        self.didCancelSource = didCancelSource
        self.observeFramedRecords = observeFramedRecords
        self.didObservePostReadShrink = didObservePostReadShrink
    }

    func start(path: String, generation: UUID, mailbox: WatcherMailbox,
               onReady: @escaping @Sendable (UUID) -> Void, onRecovery: @escaping @Sendable (String, UInt64?) -> Void) {
        logPath = path
        self.generation = generation
        self.mailbox = mailbox
        self.onReady = onReady
        self.onRecovery = onRecovery
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: logPath) {
            let directory = (logPath as NSString).deletingLastPathComponent
            try? fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
            _ = fileManager.createFile(atPath: logPath, contents: nil)
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in
            guard let self, self.generation == generation else { return }
            self.handleSignal(fromPoll: true)
        }
        pollTimer = timer
        schedulePoll()
        timer.resume()

        // Open the descriptor and capture EOF before an app writer can append.
        // The queue reads and frames the bounded historical window later.
        do {
            startupSnapshot = try openReader()
            scheduleDrain()
        } catch {
            recover(reason: "read_error")
        }
    }

    func stop() {
        generation = nil
        pollTimer?.cancel()
        pollTimer = nil
        closeReader()
        mailbox?.clear()
        mailbox = nil
        onReady = nil
        onRecovery = nil
        pendingRead = nil
        observed = nil
        startupSnapshot = nil
        recoveredStartup = false
        abortSnapshot = nil
        abortEpoch = nil
        isDrainingAbort = false
        discardAbortedRecords = false
        hasAppLaunchBoundary = false
        cursor = 0
        framer = nil
        drainScheduled = false
        retryScheduled = false
    }

    func setActivelySyncing(_ active: Bool) {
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
        let reader = try LogFileReader(path: logPath, recordRead: recordRead, onRecordDropped: { [weak self] in
            self?.onRecovery?("record_dropped", nil)
        })
        let snapshot = try reader.snapshot()
        if let previous = observed, previous.device == snapshot.device && previous.inode == snapshot.inode {
            if snapshot.size < previous.size { resetFraming(reader) }
        } else {
            let skipsFragment = try readReplacementBoundary && snapshot.size > 0
                && reader.read(at: snapshot.size - 1, count: 1).first != 10
            // A failed boundary read leaves the old epoch and staged batch
            // recoverable. Install the replacement only after the read succeeds.
            epoch = UUID()
            if discardAbortedRecords {
                abortSnapshot = nil
                hasAppLaunchBoundary = false
            }
            startupSnapshot = nil
            cursor = snapshot.size
            framer = reader.makeFramer(skipsFragment: skipsFragment)
        }
        observed = snapshot
        self.reader = reader

        if observeFileEvents {
            let token = generation
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: reader.descriptor, eventMask: [.write, .extend, .rename, .delete, .revoke], queue: queue
            )
            source.setEventHandler { [weak self, weak reader] in
                guard let self, let reader, self.generation == token, self.reader === reader else { return }
                self.handleSignal()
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

    func handleSignal(fromPoll: Bool = false) {
        guard let pendingRead else {
            scheduleDrain(fromPoll: fromPoll)
            return
        }
        guard !isDrainingAbort, !retryScheduled, pendingRead.epoch == epoch else { return }
        // A replacement or observable shrink retires the staged result. Wait
        // for main to drop/acknowledge that result before staging its successor.
        do {
            _ = try observe()
            let id = pendingRead.id
            let wake = pendingRead.epoch != epoch ? mailbox?.invalidate(id) : mailbox?.resume(id)
            if wake == true { onReady?(id) }
        } catch {
            mailbox?.pause(pendingRead.id)
            recover(reason: fromPoll ? "polling_error" : "read_error")
        }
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
        epoch = UUID()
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
            if let pendingRead { mailbox?.pause(pendingRead.id) }
            closeReader()
            let replacement = try openReader(readReplacementBoundary: true)
            onRecovery?("file_replaced", nil)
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
        onRecovery?(reason, nil)
        let token = generation
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.generation == token else { return }
            self.retryScheduled = false
            self.handleSignal()
        }
    }

    private func scheduleDrain(fromPoll: Bool = false) {
        guard generation != nil, !drainScheduled, !retryScheduled, !isDrainingAbort, pendingRead == nil else { return }
        drainScheduled = true
        let token = generation
        queue.async { [weak self] in
            guard let self, self.generation == token else { return }
            self.drainScheduled = false
            // A synchronous abort drain may have entered recovery since scheduling this turn.
            guard !self.retryScheduled, !self.isDrainingAbort, self.pendingRead == nil else { return }
            self.readTurn(fromPoll: fromPoll)
        }
    }

    private func readTurn(fromPoll: Bool) {
        do {
            let snapshot = try observe()
            if discardAbortedRecords {
                try discardAbortBoundary(in: snapshot)
                scheduleDrain()
                return
            }
            if startupSnapshot != nil {
                let history = try readStartupContext()
                if !recoveredStartup, !history.isEmpty, let framer {
                    let records = history.compactMap { line -> LogWatcher.Record? in
                        let event = parser.parse(line: line)
                        guard event != nil || observeFramedRecords else { return nil }
                        return LogWatcher.Record(line: observeFramedRecords ? line : "", event: event)
                    }
                    stage(records: records, end: cursor, framing: framer, snapshot: snapshot)
                } else {
                    scheduleDrain()
                }
                return
            }
            if fromPoll && pendingEOF == nil && cursor < snapshot.size {
                onRecovery?("missed_bytes", snapshot.size - cursor)
            }
            let end = pendingEOF ?? snapshot.size
            guard cursor < end else {
                pendingEOF = nil
                return
            }
            pendingEOF = end
            if let batch = try readBatch(to: end, snapshot: snapshot) {
                mailbox?.stage(batch)
                onReady?(batch.id)
            } else {
                scheduleDrain()
            }
        } catch {
            if startupSnapshot != nil { recoveredStartup = true }
            recover(reason: fromPoll ? "polling_error" : "read_error")
        }
    }

    func acknowledge(_ id: UUID, generation token: UUID) {
        guard generation == token, let pendingRead, pendingRead.id == id else { return }
        if pendingRead.epoch == epoch {
            cursor = pendingRead.end
            framer = pendingRead.framer
        }
        self.pendingRead = nil
        if let pendingEOF, cursor >= pendingEOF { self.pendingEOF = nil }
        // Observe again even without a new source edge, including after a
        // filtered batch or when data arrived while main applied this batch.
        scheduleDrain()
    }

    func prepareAbort() -> LogWatcher.DrainOutcome {
        guard generation != nil else { return .invalidated }
        isDrainingAbort = true
        do {
            let snapshot = try observe()
            if discardAbortedRecords { try discardAbortBoundary(in: snapshot) }
            let boundary = abortSnapshot ?? snapshot
            abortSnapshot = boundary
            abortEpoch = abortEpoch ?? epoch
            let pendingMatches = pendingRead.map {
                sameFile($0.snapshot, boundary) && $0.epoch == epoch && $0.end <= boundary.size
            } ?? true
            guard sameFile(snapshot, boundary), abortEpoch == epoch, snapshot.size >= boundary.size, pendingMatches else {
                pendingRead = nil
                mailbox?.clear()
                if let reader { try skipContents(through: snapshot.size, reader: reader) }
                return .invalidated
            }
            _ = try readStartupContext()
            if let pendingRead { _ = mailbox?.resume(pendingRead.id) }
            return .drained
        } catch {
            closeReader()
            onRecovery?("read_error", nil)
            return .retry
        }
    }

    func nextAbortBatch() -> AbortBatch {
        guard let boundary = abortSnapshot, cursor < boundary.size else { return .finished }
        do {
            let snapshot = try observe()
            guard sameFile(snapshot, boundary), abortEpoch == epoch, snapshot.size >= boundary.size else {
                if let reader { try skipContents(through: snapshot.size, reader: reader) }
                return .invalidated
            }
            guard let batch = try readBatch(to: boundary.size, snapshot: snapshot) else {
                return .failure
            }
            return .batch(batch)
        } catch {
            closeReader()
            onRecovery?("read_error", nil)
            return .failure
        }
    }

    func deferAbortDrain() {
        guard generation != nil else { return }
        if !isDrainingAbort && !discardAbortedRecords {
            abortSnapshot = try? observe()
        }
        pendingRead = nil
        mailbox?.clear()
        isDrainingAbort = false
        // The retained snapshot is now a skip boundary for ordinary recovery.
        abortEpoch = nil
        discardAbortedRecords = true
        recover(reason: "abort_deferred")
    }

    func captureAppLaunchBoundary() -> Bool {
        guard discardAbortedRecords else { return false }
        var info = stat()
        if fstatat(AT_FDCWD, logPath, &info, 0) != 0 && errno == ENOENT {
            let directory = (logPath as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let fd = open(logPath, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
            if fd >= 0 { close(fd) }
        }
        guard fstatat(AT_FDCWD, logPath, &info, 0) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            return true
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
        return true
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

    func endAbortDrain() {
        abortSnapshot = nil
        abortEpoch = nil
        pendingEOF = nil
        isDrainingAbort = false
        scheduleDrain()
    }

    private func sameFile(_ lhs: LogFileReader.Snapshot, _ rhs: LogFileReader.Snapshot) -> Bool {
        lhs.device == rhs.device && lhs.inode == rhs.inode
    }

    private func readBatch(to end: UInt64, snapshot: LogFileReader.Snapshot) throws -> LogWatcher.Batch? {
        guard cursor < end, let reader, var framing = framer else { return nil }
        let count = Int(min(end - cursor, UInt64(LogFileReader.chunkSize)))
        let bytes = try reader.read(at: cursor, count: count)
        var records: [LogWatcher.Record] = []
        framing.consume(bytes) { line in
            guard let line = clean(line) else { return }
            let event = parser.parse(line: line)
            guard event != nil || observeFramedRecords else { return }
            records.append(LogWatcher.Record(line: observeFramedRecords ? line : "", event: event))
        }
        let afterRead = try reader.snapshot()
        if afterRead.size < snapshot.size {
            // Keep the first observed shrink even if the next observation sees regrowth.
            didObservePostReadShrink()
            resetFraming(reader)
            observed = afterRead
            return nil
        }
        if !reader.stillAtPath(logPath, snapshot: snapshot) {
            _ = try observe()
            return nil
        }
        let id = UUID()
        pendingRead = PendingRead(id: id, end: cursor + UInt64(count), framer: framing, snapshot: snapshot, epoch: epoch)
        return LogWatcher.Batch(id: id, records: records)
    }

    private func stage(records: [LogWatcher.Record], end: UInt64, framing: LogFileReader.Framer,
                       snapshot: LogFileReader.Snapshot) {
        let id = UUID()
        pendingRead = PendingRead(id: id, end: end, framer: framing, snapshot: snapshot, epoch: epoch)
        mailbox?.stage(LogWatcher.Batch(id: id, records: records))
        onReady?(id)
    }

    private func frame(_ data: Data, using framing: inout LogFileReader.Framer) -> [String] {
        var lines: [String] = []
        framing.consume(data) { line in
            if let line = clean(line) { lines.append(line) }
        }
        return lines
    }

    private func clean(_ line: String) -> String? {
        let withoutCR = line.last == "\r" ? String(line.dropLast()) : line
        let trimmed = withoutCR.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    #if DEBUG
    var readOffset: UInt64 { cursor }
    #endif
}


#if DEBUG
/// Shared fixture state accessed by main-actor assertions and utility-queue read hooks.
final class WatcherTestState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withValue<Result>(_ update: (inout Value) throws -> Result) rethrows -> Result {
        try lock.withLock { try update(&value) }
    }

    var snapshot: Value { lock.withLock { value } }
}
#endif
