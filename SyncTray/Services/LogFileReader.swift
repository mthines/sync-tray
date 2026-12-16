import Foundation

/// The descriptor and all reads are owned by one caller on one queue.
final class LogFileReader {
    static let chunkSize = 64 * 1024
    static let recordLimit = 1024 * 1024

    struct Snapshot {
        let size: UInt64
        let device: dev_t
        let inode: ino_t
    }

    struct Preview {
        let lines: [String]
        let cursor: UInt64
        let skipsFragment: Bool
    }

    private let handle: FileHandle
    private let recordRead: (UInt64, Int) throws -> Void
    private let diagnostics: Diagnostics
    var descriptor: Int32 { handle.fileDescriptor }

    init(
        path: String, recordRead: @escaping (UInt64, Int) throws -> Void = { _, _ in },
        onRecordDropped: @escaping () -> Void = {}
    ) throws {
        handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        self.recordRead = recordRead
        diagnostics = Diagnostics(onRecordDropped: onRecordDropped)
        _ = try snapshot()
    }

    func snapshot() throws -> Snapshot {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw CocoaError(.fileReadUnknown)
        }
        return Snapshot(size: UInt64(info.st_size), device: info.st_dev, inode: info.st_ino)
    }

    func stillAtPath(_ path: String, snapshot: Snapshot) -> Bool {
        var info = stat()
        return fstatat(AT_FDCWD, path, &info, 0) == 0 && info.st_dev == snapshot.device && info.st_ino == snapshot.inode
    }

    func read(at offset: UInt64, count: Int) throws -> Data {
        precondition(count > 0 && count <= Self.chunkSize)
        try recordRead(offset, count)
        try handle.seek(toOffset: offset)
        guard let bytes = try handle.read(upToCount: count), bytes.count == count else {
            throw CocoaError(.fileReadUnknown)
        }
        return bytes
    }

    func preview(at snapshot: Snapshot) throws -> Preview {
        let budget = UInt64(Self.recordLimit)
        let lower = snapshot.size > budget ? snapshot.size - budget + 1 : 0
        // Reserve one byte in a bounded scan to establish whether the first row is whole.
        let cleanStart = lower == 0 ? true : try read(at: lower - 1, count: 1).first == 10
        var lines: [String] = []
        let cursor = try reverse(snapshot, lower: lower, cleanStart: cleanStart, includeSuffix: false) { line in
            if !line.isEmpty { lines.append(line) }
            return lines.count < 100
        }
        return Preview(lines: Array(lines.reversed()), cursor: cursor ?? lower,
                       skipsFragment: cursor == nil && !cleanStart)
    }

    func reverse(_ snapshot: Snapshot, consume: (String) -> Bool) throws {
        _ = try reverse(snapshot, lower: 0, cleanStart: true, includeSuffix: true, consume: consume)
    }

    /// Returns the offset immediately after the newest LF, independently of decoding.
    private func reverse(
        _ snapshot: Snapshot, lower: UInt64, cleanStart: Bool, includeSuffix: Bool,
        consume: (String) -> Bool
    ) throws -> UInt64? {
        var offset = snapshot.size
        var newestLF: UInt64?
        var record = Framer(diagnostics: diagnostics)
        var accepting = includeSuffix
        var needsMore = true

        func emit() -> Bool {
            guard let line = record.take(reversed: true, stripCR: includeSuffix) else { return true }
            return consume(line)
        }

        while offset > lower && needsMore {
            let count = Int(min(offset - lower, UInt64(Self.chunkSize)))
            offset -= UInt64(count)
            let chunk = try read(at: offset, count: count)
            var end = chunk.endIndex
            while let delimiter = chunk[..<end].lastIndex(of: 10) {
                if accepting {
                    record.append(chunk[(delimiter + 1)..<end].reversed())
                    if !emit() {
                        needsMore = false
                        break
                    }
                }
                newestLF = newestLF ?? (offset + UInt64(delimiter) + 1)
                accepting = true
                end = delimiter
            }
            if accepting && needsMore {
                record.append(chunk[..<end].reversed())
            }
        }
        if needsMore && cleanStart && accepting { _ = emit() }
        guard try self.snapshot().size >= snapshot.size else { throw CocoaError(.fileReadUnknown) }
        return newestLF
    }

    func makeFramer(skipsFragment: Bool) -> Framer {
        Framer(diagnostics: diagnostics, skipsFragment: skipsFragment)
    }

    fileprivate final class Diagnostics {
        private let onRecordDropped: () -> Void
        private var lastWarning: TimeInterval?

        init(onRecordDropped: @escaping () -> Void) {
            self.onRecordDropped = onRecordDropped
        }

        func recordDrop() {
            // Count every drop; only the local warning is rate-limited here.
            onRecordDropped()
            let now = ProcessInfo.processInfo.systemUptime
            if let lastWarning, now - lastWarning < 60 { return }
            lastWarning = now
            NSLog("SyncTray skipped an oversized or malformed log record")
        }
    }

    struct Framer {
        private let diagnostics: Diagnostics
        private var bytes: [UInt8] = []
        private var discarding: Bool

        fileprivate init(diagnostics: Diagnostics, skipsFragment: Bool = false) {
            self.diagnostics = diagnostics
            discarding = skipsFragment
        }

        mutating func append<C: Collection>(_ segment: C) where C.Element == UInt8 {
            guard !discarding else { return }
            guard segment.count <= LogFileReader.recordLimit - bytes.count else {
                bytes.removeAll()
                discarding = true
                diagnostics.recordDrop()
                return
            }
            bytes.append(contentsOf: segment)
        }

        mutating func consume(_ chunk: Data, emit: (String) -> Void) {
            var start = chunk.startIndex
            while let delimiter = chunk[start...].firstIndex(of: 10) {
                append(chunk[start..<delimiter])
                if let line = take() { emit(line) }
                start = delimiter + 1
            }
            append(chunk[start...])
        }

        mutating func take(reversed: Bool = false, stripCR: Bool = false) -> String? {
            defer {
                bytes.removeAll(keepingCapacity: true)
                discarding = false
            }
            guard !discarding else { return nil }
            if reversed {
                bytes.reverse()
            }
            if stripCR && bytes.last == 13 { bytes.removeLast() }
            let line = String(bytes: bytes, encoding: .utf8)
            if line == nil { diagnostics.recordDrop() }
            return line
        }
    }
}

#if os(macOS)
/// Owns the detail panel's preview, descriptor and catch-up on one utility queue.
final class DetailLogMonitor {
    enum Completion: Equatable {
        case drained
        case readFailed
    }

    private let queue = DispatchQueue(label: "SyncTray.detailLog", qos: .utility)
    private let path: String
    private let isRunning: () -> Bool
    private let deliver: ([String], Completion?) -> Void
    private let didPreview: (() -> Void)?
    private let recordRead: (UInt64, Int) throws -> Void
    private let observeFileEvents: Bool
    private var reader: LogFileReader?
    private var identity: LogFileReader.Snapshot?
    private var source: DispatchSourceFileSystemObject?
    private var timer: DispatchSourceTimer?
    private var framer: LogFileReader.Framer?
    private var cursor: UInt64 = 0
    private var continuationScheduled = false
    private var terminalEOF: UInt64?
    private var completion: Completion?
    private var deliveryPending = false
    private var dirty = false
    private var stopped = false
    private var rows: [String] = []
    private var payload = 0

    init(
        path: String, isRunning: @escaping () -> Bool, observeFileEvents: Bool = true,
        didPreview: (() -> Void)? = nil, recordRead: @escaping (UInt64, Int) throws -> Void = { _, _ in },
        deliver: @escaping ([String], Completion?) -> Void
    ) {
        self.path = path
        self.isRunning = isRunning
        self.deliver = deliver
        self.observeFileEvents = observeFileEvents
        self.didPreview = didPreview
        self.recordRead = recordRead
    }

    func start() {
        queue.async {
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 1, repeating: 1)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.catchUp(checkCompletion: true)
            }
            self.timer = timer
            timer.resume()
            self.catchUp(checkCompletion: true)
        }
    }

    func stop() {
        queue.async { self.stopOnQueue() }
    }

    private func stopOnQueue() {
        stopped = true
        timer?.cancel()
        timer = nil
        resetReader()
    }

    private func resetReader() {
        source?.cancel()
        source = nil
        reader = nil
        identity = nil
        framer = nil
        terminalEOF = nil
    }

    private func openReader() throws {
        let reader = try LogFileReader(path: path, recordRead: recordRead)
        let snapshot = try reader.snapshot()
        let preview = try reader.preview(at: snapshot)
        self.reader = reader
        identity = snapshot
        cursor = preview.cursor
        framer = reader.makeFramer(skipsFragment: preview.skipsFragment)
        rows = preview.lines
        payload = rows.reduce(0) { $0 + $1.utf8.count }
        dirty = true

        didPreview?()
        guard observeFileEvents else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: reader.descriptor, eventMask: [.write, .extend, .rename, .delete, .revoke], queue: queue
        )
        source.setEventHandler { [weak self, weak reader] in
            guard let self, let reader, self.reader === reader else { return }
            self.catchUp()
        }
        // Hold this source's own reader until dispatch has finished with its descriptor.
        source.setCancelHandler { [reader] in withExtendedLifetime(reader) {} }
        self.source = source
        source.resume()
    }

    private func catchUp(checkCompletion: Bool = false) {
        guard !stopped, completion == nil else { return }
        let completing = terminalEOF != nil || (checkCompletion && !isRunning())
        do {
            if let reader, let previous = identity {
                let observed = try reader.snapshot()
                if !reader.stillAtPath(path, snapshot: previous) || observed.size < previous.size {
                    // Once captured, the terminal EOF belongs to this file and snapshot.
                    guard terminalEOF == nil else { throw CocoaError(.fileReadUnknown) }
                    resetReader()
                } else {
                    identity = observed
                }
            }
            if reader == nil { try openReader() }
            if let reader, var framing = framer, let previous = identity {
                let observed = try reader.snapshot()
                guard reader.stillAtPath(path, snapshot: previous), observed.size >= previous.size else {
                    throw CocoaError(.fileReadUnknown)
                }
                identity = observed
                let end = terminalEOF ?? observed.size
                if completing { terminalEOF = end }
                // Publish the preview before draining, and keep the newest bounded rows
                // while a previous delivery is waiting for the main actor.
                publish()
                if cursor < end {
                    let count = Int(min(end - cursor, UInt64(LogFileReader.chunkSize)))
                    let bytes = try reader.read(at: cursor, count: count)
                    cursor += UInt64(count)
                    framer = nil
                    framing.consume(bytes) { append($0) }
                    framer = framing
                    if cursor < end {
                        scheduleContinuation()
                        publish()
                        return
                    }
                }
                if completing {
                    guard try reader.snapshot().size >= end, reader.stillAtPath(path, snapshot: observed) else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    if let tail = framing.take() { append(tail) }
                    completion = .drained
                }
            }
        } catch {
            resetReader()
            if completing { completion = .readFailed }
        }
        publish()
    }

    private func scheduleContinuation() {
        guard !continuationScheduled else { return }
        continuationScheduled = true
        queue.async { [weak self] in
            guard let self else { return }
            self.continuationScheduled = false
            self.catchUp()
        }
    }

    private func append(_ line: String) {
        guard !line.isEmpty else { return }
        rows.append(line)
        payload += line.utf8.count
        while rows.count > 100 || payload > 16 * 1024 * 1024 {
            payload -= rows.removeFirst().utf8.count
        }
        dirty = true
    }

    private func publish() {
        guard !deliveryPending, dirty || completion != nil else { return }
        deliveryPending = true
        dirty = false
        let rows = self.rows
        let completion = self.completion
        DispatchQueue.main.async {
            self.deliver(rows, completion)
            self.queue.async {
                self.deliveryPending = false
                if completion != nil {
                    self.stopOnQueue()
                } else if !self.stopped {
                    self.publish()
                }
            }
        }
    }
}
#endif
