import Foundation
import UserNotifications

final class NotificationService {
    static let shared = NotificationService()

    private struct FileChangeBatch {
        let directoryPath: String?
        var count = 0
        var samples: [FileChange] = []

        init(firstChange: FileChange, syncDirectoryPath: String) {
            directoryPath = syncDirectoryPath.isEmpty ? nil
                : (syncDirectoryPath as NSString).appendingPathComponent(firstChange.directory)
        }

        mutating func append(_ change: FileChange) {
            count += 1
            if samples.count < 3 { samples.append(change) }
        }

        var body: String {
            if count > 3 { return "\(count) files synced" }
            return samples.map { "\($0.operation.rawValue): \($0.fileName)" }.joined(separator: "\n")
        }
    }

    private var pendingBatches: [UUID: FileChangeBatch] = [:]
    /// Per-profile batch timers (keyed by profile ID)
    private var batchTimers: [UUID: Timer] = [:]
    private let batchDelay: TimeInterval = 2.0

    /// Per-profile "drive not mounted" notification state (keyed by profile ID)
    private var hasNotifiedDriveNotMounted: [UUID: Bool] = [:]

    private let categoryIdentifier = "SYNC_NOTIFICATION"
    private let openDirectoryActionIdentifier = "OPEN_DIRECTORY"
    private let muteActionIdentifier = "MUTE_PROFILE"

    /// Per-profile sync directory paths (keyed by profile ID)
    private var syncDirectoryPaths: [UUID: String] = [:]

    private let submit: (UNNotificationRequest) -> Void

    private init() {
        submit = { request in
            UNUserNotificationCenter.current().add(request) { error in
                if let error { print("Failed to send notification: \(error)") }
            }
        }
        setupNotificationCategories()
    }

    #if DEBUG
    init(testSubmit: @escaping (UNNotificationRequest) -> Void) {
        submit = testSubmit
    }

    func pendingChangeState(for id: UUID) -> (count: Int, samples: [String], fireDate: Date?) {
        let batch = pendingBatches[id]
        return (batch?.count ?? 0, batch?.samples.map(\.path) ?? [], batchTimers[id]?.fireDate)
    }
    #endif

    private func setupNotificationCategories() {
        let openDirectoryAction = UNNotificationAction(
            identifier: openDirectoryActionIdentifier,
            title: "Open Directory",
            options: [.foreground]
        )

        let muteAction = UNNotificationAction(
            identifier: muteActionIdentifier,
            title: "Mute Profile",
            options: []  // No .foreground - runs in background
        )

        let category = UNNotificationCategory(
            identifier: categoryIdentifier,
            actions: [openDirectoryAction, muteAction],
            intentIdentifiers: [],
            options: []
        )

        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    /// Clear pending file changes for a profile (called when sync starts)
    func clearPendingChanges(for profileId: UUID) {
        pendingBatches[profileId] = nil
        batchTimers[profileId]?.invalidate()
        batchTimers[profileId] = nil
    }

    func notifyFileChange(_ change: FileChange, profileId: UUID, syncDirectoryPath: String) {
        // Store sync directory path for this profile
        syncDirectoryPaths[profileId] = syncDirectoryPath

        if pendingBatches[profileId] == nil {
            pendingBatches[profileId] = FileChangeBatch(firstChange: change, syncDirectoryPath: syncDirectoryPath)
        }
        pendingBatches[profileId]?.append(change)

        // Move the existing deadline for this profile with each accepted change.
        if let timer = batchTimers[profileId] {
            timer.fireDate = Date().addingTimeInterval(batchDelay)
        } else {
            batchTimers[profileId] = Timer.scheduledTimer(withTimeInterval: batchDelay, repeats: false) {
                [weak self] _ in
                self?.sendBatchedFileNotification(for: profileId)
            }
        }
    }

    func notifySyncCompleted(changesCount: Int, profileId: UUID, profileName: String, syncDirectoryPath: String) {
        syncDirectoryPaths[profileId] = syncDirectoryPath
        if pendingBatches[profileId] != nil {
            sendBatchedFileNotification(for: profileId, profileName: profileName)
        } else if changesCount == 0 {
            return
        }
        syncDirectoryPaths[profileId] = nil
    }

    func removeState(forProfilesOutside remaining: Set<UUID>) {
        for id in pendingBatches.keys where !remaining.contains(id) {
            clearPendingChanges(for: id)
        }
        for id in syncDirectoryPaths.keys where !remaining.contains(id) {
            syncDirectoryPaths[id] = nil
        }
        for id in hasNotifiedDriveNotMounted.keys where !remaining.contains(id) {
            hasNotifiedDriveNotMounted[id] = nil
        }
    }

    private func sendBatchedFileNotification(for profileId: UUID, profileName: String? = nil) {
        guard let batch = pendingBatches[profileId] else { return }
        clearPendingChanges(for: profileId)
        sendNotification(
            title: profileName.map { "SyncTray: \($0)" } ?? "SyncTray",
            body: batch.body,
            sound: .default,
            directoryPath: batch.directoryPath,
            profileId: profileId,
            useCachedDirectory: false
        )
    }

    func notifySyncError(_ message: String, profileId: UUID? = nil, profileName: String? = nil) {
        let title = profileName != nil ? "SyncTray: \(profileName!)" : "SyncTray Error"
        sendNotification(
            title: title,
            body: message,
            sound: .defaultCritical,
            isCritical: true,
            profileId: profileId
        )
    }

    func notifyDriveNotMounted(profileId: UUID, profileName: String) {
        guard hasNotifiedDriveNotMounted[profileId] != true else { return }
        hasNotifiedDriveNotMounted[profileId] = true

        sendNotification(
            title: "SyncTray: \(profileName)",
            body: "External drive not mounted. Sync paused.",
            sound: nil,
            profileId: profileId
        )
    }

    /// Notify the user that an automatic --resync recovery has been triggered.
    func notifyAutoFix(profileId: UUID, profileName: String) {
        sendNotification(
            title: "SyncTray: \(profileName)",
            body: "Auto-resyncing \(profileName) to recover from out-of-sync state",
            sound: nil,
            profileId: profileId
        )
    }

    /// Notify the user that auto-fix has been suppressed after repeated failures.
    /// Only called once, at the transition from active → suppressed.
    func notifyAutoFixSuppressed(profileId: UUID, profileName: String) {
        sendNotification(
            title: "Auto-fix paused for \(profileName)",
            body: "Repeated recovery failures. Run \"Fix Sync Issues\" manually.",
            sound: nil,
            profileId: profileId
        )
    }

    /// Notify the user that auto-fix stopped because its resyncs did not stick (#123): each
    /// resync succeeded, and the next sync was out of sync again. Sent even when the
    /// profile's notifications are muted — muting silences change notices, not a recovery
    /// that never holds — and only once, when auto-fix stops.
    func notifyAutoFixGaveUpRecurring(profileId: UUID, profileName: String) {
        sendNotification(
            title: "Auto-fix stopped for \(profileName)",
            body: "Each resync worked, but the next sync was out of sync again. Open SyncTray to see which file.",
            sound: .default,
            profileId: profileId
        )
    }

    /// Notify the user their Cache Only mount is back on the network but can't auto-resume
    /// yet because something has a file open on it. Called at most once per busy episode —
    /// the caller (`SyncManager`) tracks that, this just sends the notification.
    func notifyBackOnNetwork(profileName: String) {
        sendNotification(
            title: "SyncTray: \(profileName)",
            body: "Back on your network. Close open files to resume syncing automatically.",
            sound: nil,
            profileId: nil
        )
    }

    /// Notify the user that leaving Cache Only left files that couldn't upload — they stay
    /// in the overlay (never lost) and the mount stays in a Cache Only flavour so they're
    /// still visible, but syncing hasn't fully resumed.
    func notifyOverlayUploadIssue(profileName: String, remaining: Int) {
        let filesWord = remaining == 1 ? "file" : "files"
        sendNotification(
            title: "SyncTray: \(profileName)",
            body: "\(remaining) \(filesWord) couldn't upload — still in Cache Only; will retry.",
            sound: nil,
            profileId: nil
        )
    }

    /// Reset the "drive not mounted" notification state for a specific profile or all profiles
    func resetDriveNotMountedState(for profileId: UUID? = nil) {
        if let profileId = profileId {
            hasNotifiedDriveNotMounted[profileId] = nil
        } else {
            hasNotifiedDriveNotMounted.removeAll()
        }
    }

    private func sendNotification(
        title: String,
        body: String,
        sound: UNNotificationSound?,
        isCritical: Bool = false,
        directoryPath: String? = nil,
        profileId: UUID? = nil,
        useCachedDirectory: Bool = true
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = categoryIdentifier

        if let sound = sound {
            content.sound = sound
        }

        if isCritical {
            content.interruptionLevel = .critical
        }

        // Add directory path for "Open Directory" action
        if let path = directoryPath {
            content.userInfo["directoryPath"] = path
        } else if useCachedDirectory, let profileId = profileId, let syncDir = syncDirectoryPaths[profileId], !syncDir.isEmpty {
            content.userInfo["directoryPath"] = syncDir
        }

        // Add profile ID to open specific profile in Settings
        if let profileId = profileId {
            content.userInfo["profileId"] = profileId.uuidString
        }

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        submit(request)
    }
}
