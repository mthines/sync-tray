import AppKit
import Foundation
import OpenTelemetryApi

#if DEBUG

/// Host self-test suite for the file-backed configuration system.
///
/// SyncTray deliberately has no XCTest target (see CLAUDE.md — Option A:
/// script/host-check based tests). This runs as `SyncTray --self-test`,
/// printing one `AC-n <slug>: PASS`/`FAIL <reason>` line per acceptance
/// criterion and exiting non-zero if any assertion failed. `checks.yaml`
/// greps these EXACT strings — do not change them without updating both.
///
/// Everything here runs against temp directories and isolated `UserDefaults`
/// suites under `$TMPDIR/synctray-selftest/` — never the real
/// `~/.config/synctray` or `UserDefaults.standard` — so running the self-test
/// can never corrupt a real install.
///
/// `@MainActor`: `ProfileStore` is MainActor-isolated, and this suite
/// constructs isolated `ProfileStore` instances directly. `SyncTrayApp.init()`
/// (the sole caller) is itself MainActor-isolated (SwiftUI's `App` protocol),
/// so calling `run()` synchronously from there is a same-actor call.
@MainActor
enum ConfigSelfTest {
    /// Root directory for this run's isolated fixtures.
    /// Fixed at `$TMPDIR/synctray-selftest` (not a per-run UUID subdirectory)
    /// because `checks.yaml`'s AC-9 check greps this EXACT path after the
    /// process exits.
    static var selfTestRoot: String {
        let tmpDir = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        return tmpDir.hasSuffix("/") ? "\(tmpDir)synctray-selftest" : "\(tmpDir)/synctray-selftest"
    }

    /// Run every self-test. Returns 0 if all passed, 1 otherwise.
    static func run() -> Int32 {
        // Start clean so a previous run's leftovers can't mask a real failure.
        try? FileManager.default.removeItem(atPath: selfTestRoot)
        try? FileManager.default.createDirectory(atPath: selfTestRoot, withIntermediateDirectories: true)

        let originalInstallID = UserDefaults.standard.string(forKey: "installationId")
        var allPassed = true
        let checks: [() -> Bool] = [
            testProfileFileFullFields,
            testDerivedJSONFrozen,
            testReconcileDelta,
            testPartialDecode,
            testSelfWriteSuppression,
            testMigrationV3,
            testFileAuthoritativeReads,
            testSettingsSafeKeys,
            testSchemaInstalledAndReferenced,
            testIsolatedLaunchAtLogin,
            testDeleteDurable,
            testWarmExcludePatternsRoundTrip,
            testBandwidthLimit,
            testSyncScheduleConfiguration,
            testSyncScheduleScript,
            testSyncScheduleWiring,
            testMountResilient,
            testWarmSkipsCachedFiles,
            testMountMonitorAutoWarm,
            testListingWarmOnMount,
            testListingWarmDescentPrimitives,
            testSpotlightMarkerWrite,
            testMountStallProbe,
            testMountDropClassifier,
            testMountPollDecision,
            testLegacyOfflineLinkCleanup,
            testWarmReconcileTrigger,
            testMigrationIntegrity,
            testExternalCreateEnabled,
            testExternalCreateDisabledNoInstall,
            testExternalCreateGarbageIgnored,
            testExternalCreateCanonicalNoLoop,
            testExternalCreateTelemetryAction,
            testCLIArgParsing,
            testCLIDispatchGate,
            testCLIWriteCommands,
            testCLILifecycleCommands,
            testCLIProfileSetAndShow,
            testDoctorPureChecks,
            testCLIResolveAndList,
            testCLIStatusStates,
            testCLIOfflineStatus,
            testReachabilityProbeIsPathScoped,
            testMountReadHealth,
            testCacheOnlyAppWrittenList,
            testShimInstallIdempotentNonClobber,
            testCacheKeyPrimary,
            testCacheMigrationTreeKinds,
            testCacheMigrationKeyDerivation,
            testCacheMigrationOverlap,
            testCacheMigrationVolumeRouting,
            testCacheMigrationSpacePreflight,
            testCacheMigrationVerifyOrder,
            testCacheMigrationPersistOnSuccess,
            testCacheMigrationCancelResume,
            testCacheMigrationInstallOnEveryPath,
            testCacheMigrationWarmCancelledFirst,
            testCacheMigrationDestinationParentCreated,
            testCacheMigrationRollbackOptionalGuard,
            testCacheMigrationNestedSubtreesUseFilePath,
            testCacheMigrationOrchestrationHardening,
            testCacheMigrationUIFixes,
            testCacheMigrationTelemetrySpanStatus,
            testCacheMigrationCLI,
            testBisyncSessionName,
            testReinstallKeepsBisyncListings,
            testBisyncListingFilesOnDisk,
            testResyncNeverBare,
            testReinstallTeardownRouting,
            testSyncScriptSessionNameParity,
            testMountModeParse,
            testWarmMenuBarSummary,
            testWarmAutoPauseReaders,
            testWarmPauseReaderTelemetry,
            testMountModeTransitionText,
            testMountNoFallbackOverride,
            testCacheSuffixConsolidation,
            testCacheSuffixPairSafety,
            testCacheSuffixEmptyDestination,
            testMountCommandQuoting,
            testScriptNoShellEval,
            testAdditionalFlagsSplitting,
            testRCAPIAuthenticated,
            testShimQuotesExecutablePath,
            testEncryptedConfigDetectionAndEnvironment,
            testPasswordCommandQuoting,
            testScriptExportsPasswordCommand,
            testEncryptedConfigRealRclone,
            testRclonePasswordCLI,
            testEncryptedConfigErrorHandling,
            testMountModeFileNotInSharedTmp,
            testLogAndProfileDirsOwnerOnly,
            testCacheOnlyOverlayOwnerOnly,
            testRemoteNamedFolderRevealedNotOpened,
            testRemoteFolderListingKeepsSpaces,
            testCLIRemoteFolders,
            testCLITelemetryConsent,
            testAppSettingsCLIAndFile,
            testDoctorLockLiveness,
            testRemoteProbePathScopedAndSummarized,
            testCLITelemetryFlushWaitsForSend,
            testCacheOnlyUnionConfig,
            testCacheOnlyUnionBehaviour,
            testMountModeSelection,
            testMountProbeRetry,
            testAutoResumeDecision,
            testResumeWhileUnreachableHandOff,
            testOverlayUploadPlan,
            testOverlaySyncBack,
            testOverlayUploadNow,
            testOverlayListingFailure,
            testUploadNowManifestRemoteState,
            testOverlayListingParse,
            testOverlayPendingManifestParity,
            testCacheMoveBlockedPending,
            testCLIProfileSetRemovedKeys,
            testSyncExcludeRules,
            testSyncExcludeFilterMerge,
            testSyncExcludeFilterWrite,
            testSyncFilterReconcileTrigger,
            testSyncExcludePatternsRoundTripAndCLI,
            testExclusiveRunRegistryInFlight,
            testSyncRunLockLiveness,
            testSyncRunLockUnlockDecision,
            testSyncRunLockReleaseAndReplace,
            testSyncRunLockSessionNameAndParse,
            testPriorLockFileRejectedRun,
            testNFSExclusiveCreateNoticeNotAnError,
            testPhotosLibraryDefaultExclude,
            testMigrationV5PhotosLibraryExclude,
            testMacOSBlockedAccessPatterns,
            testMacOSBlockedAccessWiringPinned,
            testBlockedErrorNotDisplaced,
            testScriptLocalAccessProbe,
            testSyncFolderItselfBanner,
            testPrivacyProtectedConfigKey,
            testPhotoBoothLibraryDefaultExclude,
            testMigrationV8PhotoBoothLibraryExclude,
            testFilterSaveFollowUpMatrix,
            testStagedDontSyncSourcePins,
            testStopThenSyncWiringPinned,
            testVolumeSystemFolderDefaultExclude,
            testMigrationV6VolumeSystemFolders,
            testMigrationV7VolumeSystemFolderResync,
            testVolumeSystemFoldersRealRclone,
            testPermissionDeniedBlockedAccess,
            testTelemetryLockState,
            testTelemetryErrorCategories,
            testMountErrorCategories,
            testMountFailureLogAndWiring,
            testBoundedLogReads,
            testDetailLogMonitor,
            testExternalCompletionFencing,
            testDuplicateProfileStartup,
            testDetailLogSnapshotInvalidation,
            testBoundedChangeRetention,
            testMenuWindowAttachment,
            testWatcherAbortTakeover,
            testWatcherReadEpoch,
            testWatcherPartialInvalidation,
            testWatcherShrinkRegrowth,
            testWatcherRotationGap,
            testBoundedLogWatcher,
            testLogWatcherStartupHistory,
            testLogWatcherRecovery,
            testLogWatcherAbortDrain,
            testLogWatcherAbortAbandon,
            testLogWatcherCheckpoints,
            testSyncPathKind,
            testRemoteBackendType,
            testSyncProgressAttributes,
            testSyncFailureCountedOnce,
            testStoppedRunTelemetry,
            testSyncFailureHandledOnce,
            testAutoFixRecurringResync,
            testAdditionalFlagsSplitParity,
            testMutedRepeatedFailureNotified,
            testTelemetryOptInRecordsSnapshot,
            testRunLivenessMountMode,
            testExclusiveRunRegistryStaleGrace,
            testSyncRunLockAcquire,
            testProfileSetRefusesBeforePersist,
            testReviewBranchGuardsPinned,
            testResumeClearsStaleSessionLock,
            testSyncIncludeRules,
            testSyncIncludeFilterMerge,
            testSyncIncludeFoldersRealRclone,
            testSyncIncludeFilterReconcileTrigger,
            testSyncIncludeFoldersRoundTripAndCLI,
            testResyncPendingMarker,
            testAbortProcessTargets,
            testAbortEscalation,
            testAbortRunEndSuppression,
            testAbortWiringPinned,
            testPauseRunEndSuppression,
            testRcloneErrorLinesNotFileChanges,
            testMacMetadataNotFileChanges,
            testDiagnosticReportCode,
            testDiagnosticRedaction,
            testDiagnosticReportBuilder,
            testDiagnosticOTLPEncoding,
            testCLIReportParsing,
            testCLIReportExecute,
            testReportSheetCancelStopsSend,
            testMenuBarIconAppearance,
            testMenuBarIconRendering,
        ]

        for check in checks {
            if !check() { allPassed = false }
        }

        // Exercise the real entry points as well as the telemetry calls made by fixtures.
        let telemetry = TelemetryService.shared
        telemetry.configure()
        telemetry.flushForExit()
        let identity = TelemetryService.diagnosticResourceAttributes(includeInstallIdentity: true)
        let optInExercise = CommandLine.arguments.contains("-telemetryEnabled")
        let configuredExercise = UserDefaults.standard.bool(forKey: "telemetryEnabled")
            && !TelemetryService.diagnosticExportHeaders.isEmpty
        let isolated = (!optInExercise || configuredExercise)
            && !SyncTraySettings.telemetryEnabled && !telemetry.hasConfiguredProviders
            && !TelemetryService.isDiagnosticExportConfigured
            && identity["service.instance.id"] == nil && identity["enduser.id"] == nil
            && UserDefaults.standard.string(forKey: "installationId") == originalInstallID
        let evidence = optInExercise && configuredExercise ? "(raw opt-in and export headers present)" : ""
        if !report("AC-LM7", "self-test-telemetry-isolation", isolated, evidence) { allPassed = false }
        return allPassed ? 0 : 1
    }

    // MARK: - Helpers

    private static func report(_ id: String, _ slug: String, _ passed: Bool, _ detail: String = "") -> Bool {
        if passed {
            print("\(id) \(slug): PASS")
        } else {
            print("\(id) \(slug): FAIL \(detail)")
        }
        return passed
    }

    /// Runs `/usr/bin/chflags <flag> <path>` and waits for it to exit. Used to isolate a single
    /// fixture FILE's writability (`uchg` blocks a rename-over-target write without needing the
    /// containing directory to be read-only, which would also block sibling writes) — see
    /// AC-PL6's filter-write-fails case.
    private static func runChflags(_ flag: String, _ path: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/chflags")
        proc.arguments = [flag, path]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            // Best-effort — the caller's own assertions will fail loudly if this didn't work.
        }
    }

    private static func sampleProfile(
        id: UUID = UUID(),
        name: String = "SelfTest Profile",
        isEnabled: Bool = true,
        isMuted: Bool = true,
        mountAtStartup: Bool = false
    ) -> SyncProfile {
        SyncProfile(
            id: id,
            name: name,
            rcloneRemote: "selftest-fixture-remote:",
            remotePath: "SelfTest",
            localSyncPath: "/tmp/synctray-selftest-local",
            syncIntervalMinutes: 15,
            isEnabled: isEnabled,
            isMuted: isMuted,
            mountAtStartup: mountAtStartup
        )
    }

    // MARK: - AC-1 — profile file carries full fields

    private static func testProfileFileFullFields() -> Bool {
        let dir = "\(selfTestRoot)/ac1-profiles"
        let store = ProfileStore(
            profilesDirectory: dir,
            defaults: UserDefaults(suiteName: "com.synctray.selftest.ac1.\(UUID().uuidString)")!
        )
        let profile = sampleProfile()
        store.add(profile)

        let path = "\(dir)/\(profile.shortId).profile.json"
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return report("AC-1", "profile-file-full-fields", false, "(file not written or not valid JSON at \(path))")
        }

        let hasKeys = json["isEnabled"] != nil && json["isMuted"] != nil && json["mountAtStartup"] != nil
        guard hasKeys else {
            return report("AC-1", "profile-file-full-fields", false, "(missing isEnabled/isMuted/mountAtStartup)")
        }

        // Round-trip: decode back and compare to the original struct (also
        // covers the "encode -> file -> decode" half of AC-4's round-trip test).
        guard let decoded = try? JSONDecoder().decode(SyncProfile.self, from: data), decoded == profile else {
            return report("AC-1", "profile-file-full-fields", false, "(round-trip decode mismatch)")
        }

        return report("AC-1", "profile-file-full-fields", true)
    }

    // MARK: - AC-2 — derived {shortId}.json stays frozen

    private static func testDerivedJSONFrozen() -> Bool {
        let profile = sampleProfile()
        let json = SyncSetupService.shared.generateProfileConfig(for: profile)

        // `warmExcludePatterns` is consumed app-side by the warmer (VFSCacheService),
        // never by the sync script — it must NOT leak into the derived config.
        let forbidden = ["\"isEnabled\"", "\"isMuted\"", "\"mountAtStartup\"", "\"warmExcludePatterns\""]
        for key in forbidden where json.contains(key) {
            return report("AC-2", "derived-json-frozen", false, "(unexpectedly contains \(key))")
        }

        let requiredFrozenKeys = ["\"profileId\"", "\"remote\"", "\"localPath\"", "\"syncIntervalMinutes\"", "\"mountBackend\""]
        for key in requiredFrozenKeys where !json.contains(key) {
            return report("AC-2", "derived-json-frozen", false, "(missing frozen key \(key))")
        }

        return report("AC-2", "derived-json-frozen", true)
    }

    // MARK: - AC-3 — reconcile delta selection

    private static func testReconcileDelta() -> Bool {
        let base = sampleProfile(isEnabled: true)

        var toDisabled = base
        toDisabled.isEnabled = false
        guard SyncManager.reconcileAction(from: base, to: toDisabled) == .uninstall else {
            return report("AC-3", "reconcile-delta", false, "(isEnabled true->false expected .uninstall)")
        }

        var fromDisabled = base
        fromDisabled.isEnabled = false
        guard SyncManager.reconcileAction(from: fromDisabled, to: base) == .install else {
            return report("AC-3", "reconcile-delta", false, "(isEnabled false->true expected .install)")
        }

        var intervalChanged = base
        intervalChanged.syncIntervalMinutes = base.syncIntervalMinutes + 5
        guard SyncManager.reconcileAction(from: base, to: intervalChanged) == .reinstall else {
            return report("AC-3", "reconcile-delta", false, "(syncIntervalMinutes change expected .reinstall)")
        }

        var mountAtStartupChanged = base
        mountAtStartupChanged.mountAtStartup.toggle()
        guard SyncManager.reconcileAction(from: base, to: mountAtStartupChanged) == .reinstall else {
            return report("AC-3", "reconcile-delta", false, "(mountAtStartup change expected .reinstall)")
        }

        var connectionsChanged = base
        connectionsChanged.downloadConnections = base.downloadConnections == 1 ? 2 : 1
        guard SyncManager.reconcileAction(from: base, to: connectionsChanged) == .reinstall else {
            return report("AC-3", "reconcile-delta", false, "(downloadConnections change expected .reinstall)")
        }

        var nameChanged = base
        nameChanged.name = "\(base.name) (renamed)"
        guard SyncManager.reconcileAction(from: base, to: nameChanged) == .none else {
            return report("AC-3", "reconcile-delta", false, "(name-only change expected .none)")
        }

        return report("AC-3", "reconcile-delta", true)
    }

    // MARK: - AC-4 — forgiving decoder on partial JSON

    private static func testPartialDecode() -> Bool {
        // Only the five truly-required keys — the minimal profile an agent can
        // author against profile.schema.json. drivePathToMonitor /
        // syncIntervalMinutes / additionalRcloneFlags / isEnabled are now
        // optional-with-default and deliberately OMITTED here.
        let requiredOnly: [String: Any] = [
            "id": UUID().uuidString,
            "name": "Partial",
            "rcloneRemote": "remote:",
            "remotePath": "Path",
            "localSyncPath": "/tmp/synctray-selftest-partial",
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: requiredOnly) else {
            return report("AC-4", "partial-decode", false, "(failed to build fixture JSON)")
        }

        guard let decoded = try? JSONDecoder().decode(SyncProfile.self, from: data) else {
            return report("AC-4", "partial-decode", false, "(decode threw on minimal JSON)")
        }

        let defaultsApplied = decoded.isMuted == false
            && decoded.syncMode == .bisync
            && decoded.mountBackend == .nfs
            && decoded.mountAtStartup == true
            && decoded.vfsCacheMaxAge == "168h"
            // Newly-optional keys fall back to their memberwise-init defaults.
            && decoded.drivePathToMonitor == ""
            && decoded.syncIntervalMinutes == 5
            && decoded.additionalRcloneFlags == ""
            && decoded.isEnabled == false

        guard defaultsApplied else {
            return report("AC-4", "partial-decode", false, "(defaults not applied correctly)")
        }

        return report("AC-4", "partial-decode", true)
    }

    // MARK: - AC-5 — self-write suppression

    private static func testSelfWriteSuppression() -> Bool {
        let dir = "\(selfTestRoot)/ac5-selfwrite"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let selfWrittenPath = "\(dir)/self-written.profile.json"
        let selfWrittenContent = Data("{\"marker\":\"self-write\"}".utf8)
        guard (try? selfWrittenContent.write(to: URL(fileURLWithPath: selfWrittenPath))) != nil else {
            return report("AC-5", "self-write-suppression", false, "(failed to write fixture)")
        }
        ConfigSelfWriteRegistry.shared.noteSelfWrite(contentHash: ConfigSelfWriteRegistry.hash(selfWrittenContent))

        guard ConfigFileWatcher.shouldReconcile(forFileAt: selfWrittenPath) == false else {
            return report("AC-5", "self-write-suppression", false, "(a noted self-write was NOT suppressed)")
        }

        // A genuinely external write (different, un-noted content) must still reconcile.
        let externalPath = "\(dir)/external.profile.json"
        let externalContent = Data("{\"marker\":\"external-write\"}".utf8)
        guard (try? externalContent.write(to: URL(fileURLWithPath: externalPath))) != nil else {
            return report("AC-5", "self-write-suppression", false, "(failed to write external fixture)")
        }
        guard ConfigFileWatcher.shouldReconcile(forFileAt: externalPath) == true else {
            return report("AC-5", "self-write-suppression", false, "(an external write was incorrectly suppressed)")
        }

        return report("AC-5", "self-write-suppression", true)
    }

    // MARK: - AC-6 — migration v3 (blob -> per-profile files, blob retained)

    private static func testMigrationV3() -> Bool {
        let dir = "\(selfTestRoot)/ac6-migration"
        try? FileManager.default.removeItem(atPath: dir)

        let ids = [UUID(), UUID()]
        let dicts: [[String: Any]] = ids.map { id in
            [
                "id": id.uuidString,
                "name": "Migrated \(id.uuidString.prefix(4))",
                "rcloneRemote": "remote:",
                "remotePath": "Path",
                "localSyncPath": "/tmp/synctray-selftest-migrated",
                "drivePathToMonitor": "",
                "syncIntervalMinutes": 15,
                "additionalRcloneFlags": "",
                "isEnabled": true,
            ]
        }

        let testDefaults = UserDefaults(suiteName: "com.synctray.selftest.ac6.\(UUID().uuidString)")!
        do {
            try MigrationRunner.writeProfileDicts(dicts, to: testDefaults)
        } catch {
            return report("AC-6", "migration-v3", false, "(failed to seed test blob: \(error))")
        }

        let migration = MigrationV3BlobToPerProfileFiles(profilesDirectoryOverride: dir)
        do {
            try migration.migrateUserDefaults(testDefaults)
        } catch {
            return report("AC-6", "migration-v3", false, "(migration threw: \(error))")
        }

        let writtenFiles = (try? FileManager.default.contentsOfDirectory(atPath: dir))?
            .filter { $0.hasSuffix(".profile.json") } ?? []
        guard writtenFiles.count == ids.count else {
            return report("AC-6", "migration-v3", false, "(expected \(ids.count) profile files, found \(writtenFiles.count))")
        }

        guard MigrationRunner.readProfileDicts(from: testDefaults) != nil else {
            return report("AC-6", "migration-v3", false, "(blob was not retained after migration)")
        }

        return report("AC-6", "migration-v3", true)
    }

    // MARK: - AC-7 — file-authoritative reads, blob write-only mirror

    private static func testFileAuthoritativeReads() -> Bool {
        let dir = "\(selfTestRoot)/ac7-authoritative"
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let fileProfile = sampleProfile(name: "From File")
        guard let data = try? JSONEncoder().encode(fileProfile) else {
            return report("AC-7", "file-authoritative-reads", false, "(failed to encode fixture)")
        }
        try? data.write(to: URL(fileURLWithPath: "\(dir)/\(fileProfile.shortId).profile.json"))

        // Seed the blob with DIFFERENT data than the file, so a pass here can
        // only mean the file (not the blob) was read.
        let testDefaults = UserDefaults(suiteName: "com.synctray.selftest.ac7.\(UUID().uuidString)")!
        let blobOnlyProfile = sampleProfile(name: "From Blob (should be ignored)")
        if let blobData = try? JSONEncoder().encode([blobOnlyProfile]) {
            testDefaults.set(blobData, forKey: ProfileStore.profilesKey)
        }

        let store = ProfileStore(profilesDirectory: dir, defaults: testDefaults)
        guard store.profiles.count == 1, store.profiles.first?.id == fileProfile.id else {
            return report("AC-7", "file-authoritative-reads", false, "(load() did not read from the per-profile file)")
        }

        // save() must still dual-write the blob (write-only mirror).
        var mutated = fileProfile
        mutated.name = "Mutated"
        store.update(mutated)
        guard testDefaults.data(forKey: ProfileStore.profilesKey) != nil else {
            return report("AC-7", "file-authoritative-reads", false, "(save() did not dual-write the blob)")
        }

        return report("AC-7", "file-authoritative-reads", true)
    }

    // MARK: - AC-8 / AC-9 — settings.json safe keys, no secrets

    private static func testSettingsSafeKeys() -> Bool {
        guard let path = AppSettingsFileStore.writeSettingsFile(isLoginItemEnabled: true, directory: selfTestRoot) else {
            return report("AC-8", "settings-safe-keys", false, "(writeSettingsFile failed)")
        }

        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return report("AC-8", "settings-safe-keys", false, "(settings.json unreadable)")
        }

        let expectedKeys = AppSettingsFileStore.SafeKey.allCases.map(\.rawValue) + ["$schema"]
        for key in expectedKeys where json[key] == nil {
            return report("AC-8", "settings-safe-keys", false, "(missing key \(key))")
        }

        let readBack = AppSettingsFileStore.readSafeSettings(at: path)
        guard readBack[.launchAtLogin] == true else {
            return report("AC-8", "settings-safe-keys", false, "(readSafeSettings did not round-trip launchAtLogin)")
        }

        return report("AC-8", "settings-safe-keys", true)
    }

    // MARK: - AC-10 — schema installed and referenced

    private static func testSchemaInstalledAndReferenced() -> Bool {
        let installed = ConfigSchemaInstaller.writeSchemas(base: selfTestRoot)
        guard installed.count == ConfigSchemaInstaller.schemaResourceFilenames.count else {
            return report("AC-10", "schema-installed-and-referenced", false, "(expected \(ConfigSchemaInstaller.schemaResourceFilenames.count) schema files, installed \(installed.count))")
        }

        for filename in ConfigSchemaInstaller.schemaResourceFilenames {
            let path = "\(ConfigSchemaInstaller.schemaDirectory(base: selfTestRoot))/\(filename)"
            guard FileManager.default.fileExists(atPath: path) else {
                return report("AC-10", "schema-installed-and-referenced", false, "(missing installed schema at \(path))")
            }
        }

        // settings.json (written in testSettingsSafeKeys, same selfTestRoot) must reference its schema.
        let settingsPath = "\(selfTestRoot)/settings.json"
        guard let settingsData = FileManager.default.contents(atPath: settingsPath),
              let settingsJSON = try? JSONSerialization.jsonObject(with: settingsData) as? [String: Any],
              (settingsJSON["$schema"] as? String)?.isEmpty == false else {
            return report("AC-10", "schema-installed-and-referenced", false, "(settings.json missing $schema)")
        }

        // A profile file (from AC-1's directory) must also reference its schema.
        let profile = sampleProfile()
        let profileDir = "\(selfTestRoot)/ac10-profiles"
        let store = ProfileStore(
            profilesDirectory: profileDir,
            defaults: UserDefaults(suiteName: "com.synctray.selftest.ac10.\(UUID().uuidString)")!
        )
        store.add(profile)
        let profilePath = "\(profileDir)/\(profile.shortId).profile.json"
        guard let profileData = FileManager.default.contents(atPath: profilePath),
              let profileJSON = try? JSONSerialization.jsonObject(with: profileData) as? [String: Any],
              (profileJSON["$schema"] as? String)?.isEmpty == false else {
            return report("AC-10", "schema-installed-and-referenced", false, "(profile file missing $schema)")
        }

        return report("AC-10", "schema-installed-and-referenced", true)
    }

    // MARK: - AC-12 — isolated launch-at-login

    private static func testIsolatedLaunchAtLogin() -> Bool {
        enum InjectedFailure: Error { case simulatedSMAppServiceFailure }

        var appliedSafeKeys: [AppSettingsFileStore.SafeKey: Bool] = [:]
        var profileStateTouched = false  // SettingsReconciler must NEVER set this.

        SettingsReconciler.apply(
            safeSettings: [
                .debugLoggingEnabled: true,
                .autoFixSyncIssues: false,
                .launchAtLogin: true,
            ],
            applySafeKey: { key, value in
                appliedSafeKeys[key] = value
                // A real profile-touching bug would show up here if someone
                // ever wired profile access into this closure.
            },
            currentLoginItemEnabled: { false },
            applyLoginItem: { _ in
                throw InjectedFailure.simulatedSMAppServiceFailure
            }
        )

        guard profileStateTouched == false else {
            return report("AC-12", "isolated-launch-at-login", false, "(profile state was touched despite the isolation boundary)")
        }

        guard appliedSafeKeys[.debugLoggingEnabled] == true, appliedSafeKeys[.autoFixSyncIssues] == false else {
            return report("AC-12", "isolated-launch-at-login", false, "(other safe keys were not applied despite the login-item failure)")
        }

        // launchAtLogin itself must NOT have been recorded via applySafeKey —
        // it is handled exclusively by the isolated applyLoginItem path.
        guard appliedSafeKeys[.launchAtLogin] == nil else {
            return report("AC-12", "isolated-launch-at-login", false, "(launchAtLogin was applied outside the isolated path)")
        }

        return report("AC-12", "isolated-launch-at-login", true)
    }

    // MARK: - AC-19 — delete is durable under file-authoritative load

    /// Regression guard: `delete(id:)` must remove the profile's
    /// `.profile.json`, otherwise the file-authoritative `load()` resurrects a
    /// deleted profile on the next launch (and reinstalls its launchd agent if
    /// enabled). Asserts (a) the file exists after add, (b) it's gone after
    /// delete, and (c) a fresh store over the same directory loads zero profiles.
    private static func testDeleteDurable() -> Bool {
        let dir = "\(selfTestRoot)/ac19-delete"
        let suite = "com.synctray.selftest.ac19.\(UUID().uuidString)"

        let store = ProfileStore(
            profilesDirectory: dir,
            defaults: UserDefaults(suiteName: suite)!
        )
        let profile = sampleProfile(name: "To Be Deleted")
        store.add(profile)

        let path = "\(dir)/\(profile.shortId).profile.json"
        guard FileManager.default.fileExists(atPath: path) else {
            return report("AC-19", "delete-durable", false, "(profile file not written on add at \(path))")
        }

        store.delete(id: profile.id)

        guard !FileManager.default.fileExists(atPath: path) else {
            return report("AC-19", "delete-durable", false, "(profile file still present after delete)")
        }

        // A fresh store over the same directory must load nothing — proving the
        // delete is durable under file-authority, not just an in-memory removal.
        let reloaded = ProfileStore(
            profilesDirectory: dir,
            defaults: UserDefaults(suiteName: suite)!
        )
        guard reloaded.profiles.isEmpty else {
            return report("AC-19", "delete-durable", false, "(deleted profile resurrected on reload: \(reloaded.profiles.count) profile(s))")
        }

        return report("AC-19", "delete-durable", true)
    }

    // MARK: - AC-20 — warmExcludePatterns survives the file round-trip

    /// `warmExcludePatterns` is the one new persisted field on `SyncProfile`.
    /// Because `ProfileStore.writeProfileFiles` encodes the whole model, it flows
    /// into `.profile.json` automatically — this asserts it actually survives
    /// encode → decode (alongside `pinnedDirectories`, the sibling app-side field).
    private static func testWarmExcludePatternsRoundTrip() -> Bool {
        var profile = sampleProfile()
        profile.pinnedDirectories = ["Docs", "Photos/2024"]
        profile.warmExcludePatterns = ["*.bak", "**/BACKUP/**"]

        guard let data = try? JSONEncoder().encode(profile) else {
            return report("AC-20", "warm-exclude-roundtrip", false, "(encode failed)")
        }
        guard let decoded = try? JSONDecoder().decode(SyncProfile.self, from: data) else {
            return report("AC-20", "warm-exclude-roundtrip", false, "(decode failed)")
        }
        guard decoded.warmExcludePatterns == profile.warmExcludePatterns else {
            return report("AC-20", "warm-exclude-roundtrip", false, "(warmExcludePatterns not preserved: \(decoded.warmExcludePatterns))")
        }
        guard decoded.pinnedDirectories == profile.pinnedDirectories else {
            return report("AC-20", "warm-exclude-roundtrip", false, "(pinnedDirectories not preserved: \(decoded.pinnedDirectories))")
        }
        // A file missing the key must still decode (forgiving decoder → []).
        let noKey: [String: Any] = [
            "id": UUID().uuidString, "name": "NoWarmKey", "rcloneRemote": "r:",
            "remotePath": "P", "localSyncPath": "/tmp/x", "drivePathToMonitor": "",
            "syncIntervalMinutes": 10, "additionalRcloneFlags": "", "isEnabled": false,
        ]
        guard let noKeyData = try? JSONSerialization.data(withJSONObject: noKey),
              let noKeyDecoded = try? JSONDecoder().decode(SyncProfile.self, from: noKeyData),
              noKeyDecoded.warmExcludePatterns == [] else {
            return report("AC-20", "warm-exclude-roundtrip", false, "(missing key did not default to [])")
        }
        return report("AC-20", "warm-exclude-roundtrip", true)
    }

    // MARK: - AC-SC — longer intervals and durable schedule-only syncing

    private static func testSyncScheduleConfiguration() -> Bool {
        let name = "AC-SC1", slug = "sync-schedule-configuration"
        var profile = sampleProfile()
        guard profile.syncOnLocalChanges,
              let data = try? JSONEncoder().encode(profile),
              var old = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return report(name, slug, false, "(default or encode failed)")
        }
        old.removeValue(forKey: "syncOnLocalChanges")
        guard let legacyData = try? JSONSerialization.data(withJSONObject: old),
              let legacy = try? JSONDecoder().decode(SyncProfile.self, from: legacyData),
              legacy.syncOnLocalChanges else {
            return report(name, slug, false, "(legacy behavior changed)")
        }
        let original = profile
        profile.syncOnLocalChanges = false
        profile.syncIntervalMinutes = 10_080
        guard let encoded = try? JSONEncoder().encode(profile),
              let decoded = try? JSONDecoder().decode(SyncProfile.self, from: encoded), decoded == profile,
              SyncManager.reconcileAction(from: original, to: profile) == .reinstall,
              SyncTrayCLI.applyProfileAssignment(&profile, key: "syncOnLocalChanges", value: "false") == nil,
              SyncTrayCLI.applyProfileAssignment(&profile, key: "syncIntervalMinutes", value: "20160") == nil,
              SyncTrayCLI.applyProfileAssignment(&profile, key: "syncIntervalMinutes", value: "0") != nil,
              SyncTrayCLI.applyProfileAssignment(&profile, key: "syncIntervalMinutes", value: "525601") != nil,
              SyncTrayCLI.applyProfileAssignment(&profile, key: "syncOnLocalChanges", value: "invalid") != nil else {
            return report(name, slug, false, "(round-trip/reconcile/CLI validation failed)")
        }
        guard let json = SyncSetupService.shared.generateProfileConfig(for: profile).data(using: .utf8),
              let config = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              config["syncOnLocalChanges"] as? Bool == false,
              config["scheduleStatePath"] as? String == profile.scheduleStatePath else {
            return report(name, slug, false, "(derived schedule fields missing)")
        }
        func plist(_ p: SyncProfile) -> [String: Any]? {
            guard let data = SyncSetupService.shared.generateLaunchdPlist(for: p).data(using: .utf8) else { return nil }
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        }
        guard plist(profile)?["StartInterval"] as? Int == 900 else {
            return report(name, slug, false, "(schedule-only agent does not poll due time)")
        }
        profile.syncOnLocalChanges = true
        guard plist(profile)?["StartInterval"] as? Int == 1_209_600,
              SyncScheduleInterval.label(for: 20_160) == "2 weeks",
              SyncScheduleInterval.label(for: 1_440) == "1 day",
              SyncScheduleInterval.label(for: 61) == "61 minutes",
              SyncScheduleInterval.minutes(quantity: "3", unit: .weeks) == 30_240,
              SyncScheduleInterval.minutes(quantity: "1.5", unit: .hours) == nil,
              SyncScheduleInterval.minutes(quantity: String(Int.max), unit: .weeks) == nil,
              SyncScheduleInterval.minutes(quantity: "0", unit: .days) == nil else {
            return report(name, slug, false, "(interval conversion/formatting failed)")
        }
        profile.syncMode = .mount
        guard plist(profile)?["StartInterval"] == nil else {
            return report(name, slug, false, "(streaming acquired a sync schedule)")
        }
        return report(name, slug, true)
    }

    /// Execute the real generated shell with a local recording rclone stub and a
    /// fixed clock. Every path is isolated; no agent, user directory or cloud is touched.
    private static func testSyncScheduleScript() -> Bool {
        let name = "AC-SC2", slug = "sync-schedule-script"
        let dir = "\(selfTestRoot)/schedule-script"
        let fm = FileManager.default
        let now = 2_000_000_000
        let interval = 10_080 * 60
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            var profile = sampleProfile()
            profile.syncMode = .sync
            profile.syncOnLocalChanges = false
            profile.syncIntervalMinutes = 10_080
            profile.localSyncPath = "\(dir)/Local files"
            let configPath = "\(dir)/config.json", statePath = "\(dir)/schedule.json"
            let callsPath = "\(dir)/calls", lockPath = "\(dir)/run.lock", stub = "\(dir)/rclone"
            let scriptPath = "\(dir)/script.sh"
            let stubSource = """
                #!/bin/bash
                printf '%s\\n' "$*" >> "$SCHEDULE_CALLS"
                if [[ "$1" == "config" ]]; then
                    echo '{"selftest-fixture-remote":{"type":"local"}}'
                elif [[ "$1" == "sync" || "$1" == "bisync" ]]; then
                    exit "${SCHEDULE_EXIT:-0}"
                fi
                """
            try stubSource.write(toFile: stub, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub)
            let script = SyncSetupService.shared.generateSyncScript()
                .replacingOccurrences(of: "RCLONE_CANDIDATES=(", with: "RCLONE_CANDIDATES=(\n    \"\(stub)\"")
                .replacingOccurrences(of: "now = int(time.time())", with: "now = \(now)")
            try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
            var config = (try JSONSerialization.jsonObject(with:
                Data(SyncSetupService.shared.generateProfileConfig(for: profile).utf8))) as! [String: Any]
            config["scheduleStatePath"] = statePath
            config["logPath"] = "\(dir)/sync.log"
            config["lockFile"] = lockPath
            config["filterPath"] = "\(dir)/exclude.txt"
            try "".write(toFile: "\(dir)/exclude.txt", atomically: true, encoding: .utf8)
            func saveConfig() throws {
                try JSONSerialization.data(withJSONObject: config).write(to: URL(fileURLWithPath: configPath))
            }
            func saveState(_ last: Int, identity: [String]? = nil) throws {
                try JSONSerialization.data(withJSONObject: ["identity": identity ?? profile.scheduleIdentity,
                                                            "lastAttempt": last])
                    .write(to: URL(fileURLWithPath: statePath))
            }
            func stateTime() -> Int? {
                guard let data = fm.contents(atPath: statePath),
                      let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
                return state["lastAttempt"] as? Int
            }
            func calls() -> String { (try? String(contentsOfFile: callsPath, encoding: .utf8)) ?? "" }
            func clearCalls() { try? fm.removeItem(atPath: callsPath) }
            func launch(manual: Bool = false, fail: Bool = false, dry: Bool = false) throws -> (Process, Pipe) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/bash")
                proc.arguments = [scriptPath, configPath] + (manual ? ["--manual"] : [])
                var env = ProcessInfo.processInfo.environment
                env["SCHEDULE_CALLS"] = callsPath
                env["SCHEDULE_EXIT"] = fail ? "9" : "0"
                env["SYNCTRAY_DRY_RUN"] = dry ? "1" : "0"
                proc.environment = env
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                try proc.run()
                return (proc, pipe)
            }
            func finish(_ running: (Process, Pipe)) -> Int32 {
                _ = running.1.fileHandleForReading.readDataToEndOfFile()
                running.0.waitUntilExit()
                return running.0.terminationStatus
            }
            func run(manual: Bool = false, fail: Bool = false, dry: Bool = false) throws -> Int32 {
                finish(try launch(manual: manual, fail: fail, dry: dry))
            }
            try saveConfig()
            guard try run() == 0, calls().contains("sync "), stateTime() == now else {
                return report(name, slug, false, "(no-history initial sync did not run)")
            }
            clearCalls()
            try saveState(now - interval + 1)
            // An idle check must not even inspect/refuse the live run lock.
            try String(getpid()).write(toFile: lockPath, atomically: true, encoding: .utf8)
            let beforeIdle = (try? String(contentsOfFile: "\(dir)/sync.log", encoding: .utf8)) ?? ""
            guard try run() == 0, calls().isEmpty, stateTime() == now - interval + 1,
                  (try String(contentsOfFile: "\(dir)/sync.log", encoding: .utf8)) == beforeIdle,
                  fm.fileExists(atPath: lockPath) else {
                return report(name, slug, false, "(ran before one full interval or moved the due time)")
            }
            try fm.removeItem(atPath: lockPath)
            try saveState(now - interval)
            guard try run() == 0, calls().contains("sync "), stateTime() == now else {
                return report(name, slug, false, "(did not run exactly when due)")
            }
            clearCalls()
            guard try run() == 0, calls().isEmpty else {
                return report(name, slug, false, "(restart repeated an already-consumed interval)")
            }
            guard try run(manual: true) == 0, calls().contains("sync "), stateTime() == now else {
                return report(name, slug, false, "(manual override did not run/reset cadence)")
            }
            clearCalls()
            try saveState(now - interval * 3)
            _ = try run(fail: true)
            guard calls().contains("sync "), stateTime() == now else {
                return report(name, slug, false, "(failed attempt did not consume interval)")
            }
            clearCalls()
            guard try run() == 0, calls().isEmpty else {
                return report(name, slug, false, "(failed attempt retried before due)")
            }
            // Reproduce the wizard/deferred-agent overlap: one idle check and
            // one manual run, including the maintainer's 25ms stagger. Idle checks
            // never take the run lock, so none of the 20 manual runs may be lost.
            for trial in 0..<20 {
                try saveState(now)
                clearCalls()
                let idle = try launch()
                if trial % 2 == 1 { Thread.sleep(forTimeInterval: 0.025) }
                let manual = try launch(manual: true)
                let idleExit = finish(idle), manualExit = finish(manual)
                guard idleExit == 0, manualExit == 0,
                      calls().split(separator: "\n").filter({ $0.hasPrefix("sync ") }).count == 1 else {
                    return report(name, slug, false, "(idle check lost manual sync in trial \(trial))")
                }
            }
            // Two genuinely overdue checks still produce exactly one real sync.
            for trial in 0..<10 {
                try saveState(now - interval)
                clearCalls()
                let first = try launch(), second = try launch()
                let firstExit = finish(first), secondExit = finish(second)
                guard firstExit == 0, secondExit == 0,
                      calls().split(separator: "\n").filter({ $0.hasPrefix("sync ") }).count == 1 else {
                    return report(name, slug, false, "(concurrent overdue checks synced twice in trial \(trial))")
                }
            }
            clearCalls()
            try saveState(now + interval)
            guard try run() == 0, calls().isEmpty, stateTime() == now,
                  try run() == 0, stateTime() == now else {
                return report(name, slug, false, "(future timestamp was not clamped durably)")
            }
            // Once a full interval passes, the corrected timestamp is actually due.
            try script.replacingOccurrences(of: "now = \(now)", with: "now = \(now + interval)")
                .write(toFile: scriptPath, atomically: true, encoding: .utf8)
            guard try run() == 0, calls().contains("sync "), stateTime() == now + interval else {
                return report(name, slug, false, "(clock correction postponed more than one interval)")
            }
            try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
            clearCalls()
            try saveState(now - interval * 3, identity: ["different folders"])
            guard try run() == 0, calls().contains("sync "), stateTime() == now else {
                return report(name, slug, false, "(changed folder identity did not sync initially)")
            }
            clearCalls()
            try "broken".write(toFile: statePath, atomically: true, encoding: .utf8)
            guard try run() != 0, calls().isEmpty,
                  (try String(contentsOfFile: "\(dir)/sync.log", encoding: .utf8)).contains("schedule history is invalid") else {
                return report(name, slug, false, "(corrupt history failed without a useful profile error)")
            }
            guard try run(manual: true) == 0, stateTime() == now else {
                return report(name, slug, false, "(Sync Now did not repair invalid history)")
            }
            clearCalls()
            try saveState(now - interval)
            guard try run(dry: true) == 0, stateTime() == now - interval else {
                return report(name, slug, false, "(dry run advanced the real cadence)")
            }
            clearCalls()
            try String(getpid()).write(toFile: lockPath, atomically: true, encoding: .utf8)
            guard try run() == 0, calls().isEmpty, stateTime() == now - interval,
                  fm.fileExists(atPath: lockPath) else {
                return report(name, slug, false, "(contending run advanced state/deleted live lock)")
            }
            try fm.removeItem(atPath: lockPath)
            config["drivePath"] = "\(dir)/missing-drive"
            try saveConfig()
            guard try run() == 0, calls().isEmpty, stateTime() == now - interval else {
                return report(name, slug, false, "(disconnected drive consumed a due attempt)")
            }
            config["drivePath"] = ""
            config["scheduleStatePath"] = "\(configPath)/not-a-directory"
            try saveConfig()
            guard try run() != 0, calls().isEmpty,
                  (try String(contentsOfFile: "\(dir)/sync.log", encoding: .utf8)).contains("Schedule check failed:") else {
                return report(name, slug, false, "(unwritable state ran anyway or failed silently)")
            }
            config["scheduleStatePath"] = statePath
            config["syncOnLocalChanges"] = true
            try saveConfig()
            try saveState(now)
            guard try run() == 0, calls().contains("sync ") else {
                return report(name, slug, false, "(default automatic behavior changed)")
            }
            clearCalls()
            config.removeValue(forKey: "syncOnLocalChanges")
            config.removeValue(forKey: "scheduleStatePath")
            try saveConfig()
            guard try run() == 0, calls().contains("sync ") else {
                return report(name, slug, false, "(old derived config stopped working)")
            }
            config["syncOnLocalChanges"] = false
            config["scheduleStatePath"] = statePath
            try saveConfig()
            profile.syncOnLocalChanges = false
            var previous = profile
            previous.syncOnLocalChanges = true
            try saveState(now)
            try SyncSetupService.requestInitialScheduledSync(from: previous, to: profile, statePath: statePath)
            clearCalls()
            guard try run() == 0, calls().contains("sync "), stateTime() == now else {
                return report(name, slug, false, "(switching with recent history did not sync initially)")
            }
            clearCalls()
            guard try run() == 0, calls().isEmpty else {
                return report(name, slug, false, "(initial sync request was consumed more than once)")
            }
            var directionEdit = profile
            directionEdit.syncDirection = .remoteToLocal
            guard SyncSetupService.needsInitialScheduledSync(from: profile, to: directionEdit) else {
                return report(name, slug, false, "(direction change did not request an initial sync)")
            }
            var intervalEdit = profile
            intervalEdit.syncIntervalMinutes *= 2
            guard !SyncSetupService.needsInitialScheduledSync(from: profile, to: intervalEdit) else {
                return report(name, slug, false, "(ordinary interval edit requests an extra sync)")
            }
            try SyncSetupService.recordSyncAttempt(for: profile,
                at: Date(timeIntervalSince1970: TimeInterval(now)), statePath: statePath)
            guard stateTime() == now,
                  (try fm.attributesOfItem(atPath: statePath)[.posixPermissions] as? Int) == 0o600 else {
                return report(name, slug, false, "(direct initial-sync cadence/permissions failed)")
            }
            SyncSetupService.removeScheduleState(for: profile, statePath: statePath)
            guard !fm.fileExists(atPath: statePath), !fm.fileExists(atPath: statePath + ".request"),
                  !fm.fileExists(atPath: statePath + ".lock") else {
                return report(name, slug, false, "(deletion left schedule history behind)")
            }
        } catch {
            return report(name, slug, false, "(\(error))")
        }
        return report(name, slug, true)
    }

    /// Pins the boundaries that the shell fixture cannot exercise: app/CLI callers,
    /// file-watcher policy, recovery provenance, and deletion. A parser assertion also
    /// proves the real script's scheduling error becomes the app's failed-run event.
    private static func testSyncScheduleWiring() -> Bool {
        let name = "AC-SC3", slug = "sync-schedule-wiring"
        guard let manager = readSourceFile("Services/SyncManager.swift"),
              let manual = extractFunctionBody(startingAt: "private func runSyncScript(", in: manager),
              let recovery = extractFunctionBody(startingAt: "func triggerAutoFix(", in: manager),
              let watch = extractFunctionBody(startingAt: "private func startWatchingDirectory(", in: manager),
              let callback = extractFunctionBody(startingAt: "private func handleDirectoryChange(", in: manager),
              let allWatchers = extractFunctionBody(startingAt: "private func startWatchingAllProfiles(", in: manager),
              let exclusive = extractFunctionBody(startingAt: "func beginExclusiveRun(", in: manager),
              let cli = readSourceFile("CLI/SyncTrayCLI.swift"),
              let production = extractFunctionBody(startingAt: "static func production()", in: cli),
              let store = readSourceFile("Services/ProfileStore.swift"),
              let deletion = extractFunctionBody(startingAt: "func delete(id:", in: store),
              let wizard = readSourceFile("Views/Wizard/SetupWizardView.swift"),
              let saveWizard = extractFunctionBody(startingAt: "private func saveProfile()", in: wizard),
              let editor = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let setup = readSourceFile("Services/SyncSetupService.swift"),
              let reinstall = extractFunctionBody(startingAt: "func uninstallForReinstall(", in: setup) else {
            return report(name, slug, false, "(source wiring unavailable)")
        }
        guard manual.contains("if trigger == \"manual\" { process.arguments?.append(\"--manual\") }"),
              manual.contains("defer {"), manual.contains("restoreDeferredAgent && !profile.syncOnLocalChanges"),
              manual.contains("launchSyncWriter(for: profile.id) { try process.run() }"),
              manual.contains("launchSyncWriter(for: profile.id, { setupService.loadAgent(for: profile) })"),
              production.contains("args: [SyncProfile.sharedScriptPath, configPath, \"--manual\"]"),
              recovery.contains("guard Self.scheduleRecoveryAllowed("),
              recovery.contains("failureAt: latestScheduleFailureAt[profile.id]"),
              recovery.contains("autoFixSuppressed.contains(profileId)"),
              manager.contains("if SyncLogPatterns.isScheduleCheckFailed(event.rawLine)"),
              exclusive.contains("if source != .autoFix"),
              watch.contains("guard profile.syncOnLocalChanges"),
              callback.contains("profile.isEnabled, profile.syncOnLocalChanges"),
              allWatchers.contains("where !watchedProfileIds.contains(id)"),
              allWatchers.contains("profile.syncOnLocalChanges"),
              reinstall.contains("requestInitialScheduledSync(from: old, to: new)"),
              saveWizard.contains("requestInitialScheduledSync(from: existingProfile, to: updatedProfile)"),
              !saveWizard.contains("triggerManualSync"),
              editor.contains("syncOnLocalChanges: updatedProfile.syncOnLocalChanges"),
              deletion.contains("SyncSetupService.removeScheduleState(for: removed)"),
              production.contains("SyncSetupService.removeScheduleState(for: profile)") else {
            return report(name, slug, false, "(manual/recovery/watcher/initial-sync/delete wiring changed)")
        }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        guard SyncManager.scheduleRecoveryAllowed(syncOnLocalChanges: false, failureAt: now,
                    monitoringStartedAt: now.addingTimeInterval(-60), now: now),
              !SyncManager.scheduleRecoveryAllowed(syncOnLocalChanges: false, failureAt: now.addingTimeInterval(-3600),
                    monitoringStartedAt: now.addingTimeInterval(-60), now: now),
              !SyncManager.scheduleRecoveryAllowed(syncOnLocalChanges: false, failureAt: nil,
                    monitoringStartedAt: now, now: now),
              !SyncManager.scheduleRecoveryAllowed(syncOnLocalChanges: false, failureAt: now,
                    monitoringStartedAt: now.addingTimeInterval(-60), now: now.addingTimeInterval(301)),
              SyncManager.scheduleRecoveryAllowed(syncOnLocalChanges: true, failureAt: nil,
                    monitoringStartedAt: now, now: now) else {
            return report(name, slug, false, "(live recovery or historical replay policy failed)")
        }
        let message = "Schedule check failed: Permission denied writing schedule history"
        guard SyncLogPatterns.isSyncFailed(message),
              let event = LogParser().parse(line: "2033-05-18 03:33:20 - \(message)"),
              case .syncFailed(let exitCode, let detail) = event.type,
              exitCode == 1, detail == message else {
            return report(name, slug, false, "(schedule failure is not a visible failed-run event)")
        }
        var profile = sampleProfile()
        profile.syncIntervalMinutes = 1
        guard profile.scheduleCheckIntervalSeconds == 60 else {
            return report(name, slug, false, "(minimum poll interval failed)")
        }
        profile.syncIntervalMinutes = 20
        guard profile.scheduleCheckIntervalSeconds == 300 else {
            return report(name, slug, false, "(adaptive poll interval failed)")
        }
        profile.syncIntervalMinutes = 10_080
        guard profile.scheduleCheckIntervalSeconds == 900 else {
            return report(name, slug, false, "(maximum poll interval failed)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-BW1 — bandwidth limit: validation, round-trip, reconcile, script emission

    /// `bandwidthLimit` maps to rclone `--bwlimit` on every command. It must validate to a
    /// shell-safe single-rate token (so it can't break the generated script), survive the
    /// file round-trip, trigger a reinstall on change, and actually appear in the rendered
    /// mount command when set (and be absent when empty).
    private static func testBandwidthLimit() -> Bool {
        let name = "AC-BW1", slug = "bandwidth-limit"

        // Validation: accepted vs rejected forms.
        let valid = ["", "off", "10M", "512k", "1.5M", "1M:512k", "0", "100"]
        for v in valid where !SyncProfile.isValidBandwidthLimit(v) {
            return report(name, slug, false, "(rejected a valid rate: '\(v)')")
        }
        let invalid = ["10 M", "abc", "10M ; rm -rf /", "10M:", ":512k", "10::5", "$(whoami)", "10M 20M"]
        for v in invalid where SyncProfile.isValidBandwidthLimit(v) {
            return report(name, slug, false, "(accepted an invalid rate: '\(v)')")
        }
        // normalize trims and rejects bad values to "".
        guard SyncProfile.normalizedBandwidthLimit("  10M  ") == "10M",
              SyncProfile.normalizedBandwidthLimit("bad value") == "",
              SyncProfile.normalizedBandwidthLimit("") == "" else {
            return report(name, slug, false, "(normalizedBandwidthLimit wrong)")
        }

        // Round-trip through JSON.
        var profile = sampleProfile()
        profile.bandwidthLimit = "1M:512k"
        guard let data = try? JSONEncoder().encode(profile),
              let decoded = try? JSONDecoder().decode(SyncProfile.self, from: data),
              decoded.bandwidthLimit == "1M:512k" else {
            return report(name, slug, false, "(bandwidthLimit not preserved through round-trip)")
        }
        // A hand-edited bad value in a file decodes to "" (never reaches the script).
        let bad: [String: Any] = [
            "id": UUID().uuidString, "name": "BadBW", "rcloneRemote": "r:",
            "remotePath": "P", "localSyncPath": "/tmp/x", "bandwidthLimit": "10M; rm -rf /",
        ]
        guard let badData = try? JSONSerialization.data(withJSONObject: bad),
              let badDecoded = try? JSONDecoder().decode(SyncProfile.self, from: badData),
              badDecoded.bandwidthLimit == "" else {
            return report(name, slug, false, "(malformed bandwidthLimit did not decode to empty)")
        }

        // Reconcile: a change reinstalls (regenerates the script).
        let base = sampleProfile()
        var bwChanged = base
        bwChanged.bandwidthLimit = "10M"
        guard SyncManager.reconcileAction(from: base, to: bwChanged) == .reinstall else {
            return report(name, slug, false, "(bandwidthLimit change expected .reinstall)")
        }

        // Script: the rendered mount command carries --bwlimit when set...
        let fm = FileManager.default
        let root = "\(selfTestRoot)/bw1-\(UUID().uuidString)"
        try? fm.createDirectory(atPath: "\(root)/mnt", withIntermediateDirectories: true)
        var capped = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache")
        capped.bandwidthLimit = "5M"
        let cappedResult = dryRunMountScript(profile: capped, rcloneConfig: "")
        guard let cappedCmd = cappedResult.cmd, cappedCmd.contains("--bwlimit 5M") else {
            return report(name, slug, false, "(mount command missing --bwlimit: \(cappedResult.cmd ?? "nil"))")
        }
        // ...and is absent when empty.
        let uncapped = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache")
        let uncappedResult = dryRunMountScript(profile: uncapped, rcloneConfig: "")
        guard let uncappedCmd = uncappedResult.cmd, !uncappedCmd.contains("--bwlimit") else {
            return report(name, slug, false, "(mount command has --bwlimit with no limit set: \(uncappedResult.cmd ?? "nil"))")
        }

        // CLI profile set: valid accepted, invalid rejected with no mutation.
        var p = sampleProfile()
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "bandwidthLimit", value: "2M") == nil,
              p.bandwidthLimit == "2M" else {
            return report(name, slug, false, "(CLI set of a valid bandwidthLimit failed)")
        }
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "bandwidthLimit", value: "no good") != nil,
              p.bandwidthLimit == "2M" else {
            return report(name, slug, false, "(CLI set of an invalid bandwidthLimit was not rejected)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-FR1 — mount resilience: default, round-trip, reconcile, script emission

    /// `mountResilient` (default true) hardens a Stream mount against a stalled backend
    /// freezing Finder. It must default to true (including for a config that predates the
    /// field), survive the round-trip, reinstall on change, and render the right flags:
    /// `--timeout`/`--contimeout` on every backend — and NEVER the NFS `-o soft` options.
    /// A soft mount converted a transient backend stall into a sticky EPERM ("permission
    /// denied" + red badges) that Finder would not re-try until remount; resilience now
    /// relies on rclone's own `--timeout` (its local NFS server answers the RPC with a
    /// bounded error) over the macOS default `hard` mount, which self-heals. When off,
    /// none of these appear.
    private static func testMountResilient() -> Bool {
        let name = "AC-FR1", slug = "mount-resilient"

        // Default true from the memberwise init.
        guard sampleProfile().mountResilient else {
            return report(name, slug, false, "(mountResilient did not default to true)")
        }
        // A config that predates the field decodes to true, not false.
        let legacy: [String: Any] = [
            "id": UUID().uuidString, "name": "Legacy", "rcloneRemote": "r:",
            "remotePath": "P", "localSyncPath": "/tmp/x",
        ]
        guard let legacyData = try? JSONSerialization.data(withJSONObject: legacy),
              let legacyDecoded = try? JSONDecoder().decode(SyncProfile.self, from: legacyData),
              legacyDecoded.mountResilient else {
            return report(name, slug, false, "(missing mountResilient did not decode to true)")
        }
        // Round-trip an explicit false.
        var profile = sampleProfile()
        profile.mountResilient = false
        guard let data = try? JSONEncoder().encode(profile),
              let decoded = try? JSONDecoder().decode(SyncProfile.self, from: data),
              decoded.mountResilient == false else {
            return report(name, slug, false, "(mountResilient not preserved through round-trip)")
        }

        // Reconcile: a change reinstalls (regenerates the script + remounts).
        let base = sampleProfile()
        var toggled = base
        toggled.mountResilient = !base.mountResilient
        guard SyncManager.reconcileAction(from: base, to: toggled) == .reinstall else {
            return report(name, slug, false, "(mountResilient change expected .reinstall)")
        }

        let fm = FileManager.default
        let root = "\(selfTestRoot)/fr1-\(UUID().uuidString)"
        try? fm.createDirectory(atPath: "\(root)/mnt", withIntermediateDirectories: true)

        // NFS backend, resilient on → --timeout/--contimeout and a HARD mount (no -o soft).
        // The soft mount's client-side give-up cached an EPERM on a transient stall; the
        // rclone timeout bounds the freeze without it, so resilience must NOT emit -o soft.
        var nfsOn = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache")
        nfsOn.mountBackend = .nfs
        nfsOn.mountResilient = true
        let nfsOnCmd = dryRunMountScript(profile: nfsOn, rcloneConfig: "").cmd ?? ""
        guard nfsOnCmd.contains("--timeout 30s"), nfsOnCmd.contains("--contimeout 10s"),
              !nfsOnCmd.contains("-o soft") else {
            return report(name, slug, false, "(nfs resilient mount wrong flags: \(nfsOnCmd))")
        }

        // macFUSE backend, resilient on → rclone timeouts, and likewise no NFS -o soft.
        var fuseOn = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache")
        fuseOn.mountBackend = .macfuse
        fuseOn.mountResilient = true
        let fuseOnCmd = dryRunMountScript(profile: fuseOn, rcloneConfig: "").cmd ?? ""
        guard fuseOnCmd.contains("--timeout 30s"), fuseOnCmd.contains("--contimeout 10s"),
              !fuseOnCmd.contains("-o soft") else {
            return report(name, slug, false, "(macfuse resilient mount wrong flags: \(fuseOnCmd))")
        }

        // Resilient off → none of the resilience flags.
        var off = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache")
        off.mountResilient = false
        let offCmd = dryRunMountScript(profile: off, rcloneConfig: "").cmd ?? ""
        guard !offCmd.contains("--timeout 30s"), !offCmd.contains("--contimeout"),
              !offCmd.contains("-o soft") else {
            return report(name, slug, false, "(resilient-off mount still carries flags: \(offCmd))")
        }

        // CLI profile set: bool parsed, bad value rejected with no mutation.
        var p = sampleProfile()
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "mountResilient", value: "false") == nil,
              p.mountResilient == false else {
            return report(name, slug, false, "(CLI set of mountResilient=false failed)")
        }
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "mountResilient", value: "maybe") != nil,
              p.mountResilient == false else {
            return report(name, slug, false, "(CLI set of an invalid mountResilient was not rejected)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-23 — warm skips files already fully in the VFS cache

    /// The offline warmer must only download files NOT already cached. The decision lives in
    /// the pure `VFSCacheService.isCacheComplete` (byte-range coverage of the `vfsMeta`
    /// sidecar), so this drives that core directly with crafted metadata — no mount, no
    /// disk. A regression here is what caused a re-warm to re-fetch the entire pinned set
    /// (~95 GB / 12k files over SMB) instead of just the missing delta.
    private static func testWarmSkipsCachedFiles() -> Bool {
        typealias Meta = VFSCacheService.VFSCacheMeta
        typealias Range = VFSCacheService.VFSCacheMeta.Range
        func complete(_ meta: Meta, _ size: Int64) -> Bool {
            VFSCacheService.isCacheComplete(meta: meta, expectedSize: size)
        }

        // 1. Fully downloaded, clean, single range covering the whole file → cached.
        guard complete(Meta(Size: 42311, Rs: [Range(Pos: 0, Size: 42311)], Dirty: false), 42311) else {
            return report("AC-23", "warm-skips-cached", false, "(complete single range not recognised)")
        }
        // 2. Size mismatch (remote grew / shrank) → not cached.
        guard !complete(Meta(Size: 100, Rs: [Range(Pos: 0, Size: 100)], Dirty: false), 200) else {
            return report("AC-23", "warm-skips-cached", false, "(size mismatch treated as cached)")
        }
        // 3. Dirty (unflushed local write) → not cached.
        guard !complete(Meta(Size: 100, Rs: [Range(Pos: 0, Size: 100)], Dirty: true), 100) else {
            return report("AC-23", "warm-skips-cached", false, "(dirty file treated as cached)")
        }
        // 4. A gap between ranges → partial → not cached.
        guard !complete(Meta(Size: 100, Rs: [Range(Pos: 0, Size: 40), Range(Pos: 50, Size: 50)], Dirty: false), 100) else {
            return report("AC-23", "warm-skips-cached", false, "(gap in ranges treated as cached)")
        }
        // 5. Multiple contiguous (and out-of-order) ranges covering the whole file → cached.
        guard complete(Meta(Size: 100, Rs: [Range(Pos: 60, Size: 40), Range(Pos: 0, Size: 60)], Dirty: false), 100) else {
            return report("AC-23", "warm-skips-cached", false, "(contiguous multi-range not recognised)")
        }
        // 6. Overlapping ranges that still cover the file → cached.
        guard complete(Meta(Size: 100, Rs: [Range(Pos: 0, Size: 70), Range(Pos: 50, Size: 50)], Dirty: false), 100) else {
            return report("AC-23", "warm-skips-cached", false, "(overlapping full coverage not recognised)")
        }
        // 7. Ranges present but short of the end → not cached.
        guard !complete(Meta(Size: 100, Rs: [Range(Pos: 0, Size: 90)], Dirty: false), 100) else {
            return report("AC-23", "warm-skips-cached", false, "(short coverage treated as cached)")
        }
        // 8. Missing ranges on a non-empty file → not cached.
        guard !complete(Meta(Size: 100, Rs: nil, Dirty: false), 100) else {
            return report("AC-23", "warm-skips-cached", false, "(nil ranges treated as cached)")
        }
        // 9. Empty file: no ranges needed → cached.
        guard complete(Meta(Size: 0, Rs: nil, Dirty: false), 0) else {
            return report("AC-23", "warm-skips-cached", false, "(empty file not recognised as cached)")
        }
        // 10. End-to-end through the JSON entry point with rclone's real sidecar shape.
        let realSidecar = """
        {"ModTime":"2026-09-13T12:08:27.6+02:00","ATime":"2026-09-14T09:49:16.1+02:00",\
        "Size":42311,"Rs":[{"Pos":0,"Size":42311}],"Fingerprint":"42311,2024-01-10 07:32:32 +0000 UTC","Dirty":false}
        """.data(using: .utf8)!
        guard VFSCacheService.isCacheComplete(metaJSON: realSidecar, expectedSize: 42311) else {
            return report("AC-23", "warm-skips-cached", false, "(real rclone sidecar JSON not recognised)")
        }
        // Garbage / non-JSON must fail closed (→ warm the file), never crash.
        guard !VFSCacheService.isCacheComplete(metaJSON: Data("not json".utf8), expectedSize: 42311) else {
            return report("AC-23", "warm-skips-cached", false, "(garbage sidecar treated as cached)")
        }
        // 11. A valid-JSON but pathological sidecar whose ranges overflow Int64 must fail
        // closed, not overflow-trap: a leading [0,size) range then a Pos==covered range
        // whose Pos+Size wraps past Int64.max. Reaching this line at all proves no trap.
        let overflowMeta = Meta(Size: 100, Rs: [Range(Pos: 0, Size: 100), Range(Pos: 100, Size: Int64.max)], Dirty: false)
        guard !complete(overflowMeta, 100) else {
            return report("AC-23", "warm-skips-cached", false, "(overflowing range treated as cached)")
        }
        // 12. Negative range fields (impossible for a real sidecar) also fail closed.
        guard !complete(Meta(Size: 100, Rs: [Range(Pos: -1, Size: 101)], Dirty: false), 100) else {
            return report("AC-23", "warm-skips-cached", false, "(negative range treated as cached)")
        }
        return report("AC-23", "warm-skips-cached", true)
    }

    // MARK: - AC-24 — mount monitor auto-warms a detected mount once per session

    // MARK: - AC-MP1 — mount-establishment poll decision + staged loading text

    /// The mount poll must stay in `.mounting` while a large VFS cache walk is
    /// still establishing (up to 5 min), fail fast only when the launchd agent is
    /// genuinely stopped, and never mis-read a mount that comes up on the same tick
    /// the cap elapses. Also asserts the loading text escalates through distinct
    /// buckets. Drives the pure `SyncManager.mountPollDecision` /
    /// `mountProgressMessage` without a real mount.
    private static func testMountPollDecision() -> Bool {
        let maxS = 300, dead = 3
        func decide(_ elapsed: Int, _ mounted: Bool, _ alive: Bool, _ consec: Int) -> SyncManager.MountPollDecision {
            SyncManager.mountPollDecision(
                elapsedSeconds: elapsed, maxSeconds: maxS, isMounted: mounted,
                agentAlive: alive, consecutiveDead: consec, deadThreshold: dead)
        }
        // isMounted wins over everything — even at the cap or with a long-dead agent.
        if decide(0, true, false, 99) != .established {
            return report("AC-MP1", "mount-poll-decision", false, "(mounted not established)")
        }
        if decide(maxS, true, false, 99) != .established {
            return report("AC-MP1", "mount-poll-decision", false, "(mounted-at-cap not established)")
        }
        // Not mounted, agent alive, before cap → keep the loading state.
        if decide(40, false, true, 0) != .keepWaiting {
            return report("AC-MP1", "mount-poll-decision", false, "(establishing not keepWaiting)")
        }
        // Agent momentarily not-alive but under the threshold → still waiting (respawn gap).
        if decide(40, false, false, dead - 1) != .keepWaiting {
            return report("AC-MP1", "mount-poll-decision", false, "(one dead sample failed too early)")
        }
        // Agent dead for >= threshold consecutive samples → fail fast.
        if decide(40, false, false, dead) != .failedDead {
            return report("AC-MP1", "mount-poll-decision", false, "(dead agent not failedDead)")
        }
        // Not mounted, agent alive, cap reached → timeout.
        if decide(maxS, false, true, 0) != .failedTimeout {
            return report("AC-MP1", "mount-poll-decision", false, "(cap not failedTimeout)")
        }
        // Staged loading text: distinct, escalating, non-empty buckets.
        let msgs = [0, 20, 60, 200].map { SyncManager.mountProgressMessage(elapsedSeconds: $0) }
        if Set(msgs).count != msgs.count {
            return report("AC-MP1", "mount-poll-decision", false, "(progress buckets not distinct: \(msgs))")
        }
        if msgs.contains(where: { $0.isEmpty }) {
            return report("AC-MP1", "mount-poll-decision", false, "(empty progress message)")
        }
        return report("AC-MP1", "mount-poll-decision", true)
    }

    /// Legacy "(Offline)" symlink cleanup: a stray symlink left by the
    /// retired offline-browse-point feature, pointing into a `/vfs/` cache data tree,
    /// is removed; a real directory of that name and a symlink pointing elsewhere are
    /// both left alone. Covers the pure predicate and the real filesystem apply.
    private static func testLegacyOfflineLinkCleanup() -> Bool {
        let fm = FileManager.default
        let root = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("synctray-oa-\(UUID().uuidString)")
        defer { try? fm.removeItem(atPath: root) }
        let mountPoint = (root as NSString).appendingPathComponent("KaijuNew")
        try? fm.createDirectory(atPath: mountPoint, withIntermediateDirectories: true)

        let profile = SyncProfile(
            name: "T", rcloneRemote: "synology:", remotePath: "Kaiju/KAIJU",
            localSyncPath: mountPoint, syncMode: .mount, vfsCachePath: root
        )
        let expectedLinkPath = (root as NSString).appendingPathComponent("KaijuNew (Offline)")
        guard LegacyOfflineLink.linkPath(for: profile) == expectedLinkPath else {
            return report("AC-OA3", "legacy-offline-link-cleanup", false,
                          "(bad linkPath: \(LegacyOfflineLink.linkPath(for: profile) ?? "nil"))")
        }

        // Pure predicate: only a symlink into a /vfs/ tree qualifies.
        guard LegacyOfflineLink.shouldRemoveLegacyOfflineLink(
            isSymlink: true, destination: "\(root)/vfs/synology/Kaiju/KAIJU") else {
            return report("AC-OA3", "legacy-offline-link-cleanup", false, "(vfs symlink should qualify for removal)")
        }
        guard !LegacyOfflineLink.shouldRemoveLegacyOfflineLink(isSymlink: false, destination: "\(root)/vfs/x") else {
            return report("AC-OA3", "legacy-offline-link-cleanup", false, "(non-symlink should never qualify)")
        }
        guard !LegacyOfflineLink.shouldRemoveLegacyOfflineLink(isSymlink: true, destination: "/somewhere/else") else {
            return report("AC-OA3", "legacy-offline-link-cleanup", false, "(symlink outside /vfs/ should not qualify)")
        }

        // Real filesystem apply: a symlink into /vfs/ is removed...
        let link = LegacyOfflineLink.linkPath(for: profile)!
        let target = (root as NSString).appendingPathComponent("vfs/synology/Kaiju/KAIJU")
        try? fm.createDirectory(atPath: target, withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: link, withDestinationPath: target)
        guard LegacyOfflineLink.removeIfPresent(for: profile), !fm.fileExists(atPath: link) else {
            return report("AC-OA3", "legacy-offline-link-cleanup", false, "(vfs symlink was not removed)")
        }

        // ...a real directory of that name is kept...
        try? fm.createDirectory(atPath: link, withIntermediateDirectories: true)
        guard !LegacyOfflineLink.removeIfPresent(for: profile), fm.fileExists(atPath: link) else {
            return report("AC-OA3", "legacy-offline-link-cleanup", false, "(a real directory was removed)")
        }
        try? fm.removeItem(atPath: link)

        // ...and a symlink pointing elsewhere is kept.
        let elsewhere = (root as NSString).appendingPathComponent("elsewhere")
        try? fm.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: link, withDestinationPath: elsewhere)
        guard !LegacyOfflineLink.removeIfPresent(for: profile), fm.fileExists(atPath: link) else {
            return report("AC-OA3", "legacy-offline-link-cleanup", false, "(a symlink pointing elsewhere was removed)")
        }

        return report("AC-OA3", "legacy-offline-link-cleanup", true)
    }

    /// A launchd/externally-mounted Stream profile (e.g. auto-mounted at login) never runs
    /// the app's mount-path warm, so new remote files never reach the offline cache. The 5s
    /// mount monitor closes that gap by warming a detected mount — but exactly ONCE per mount
    /// session, or it would thrash (`startWarm` supersedes). This drives the pure decision
    /// (`SyncManager.shouldAutoWarmOnMount`) through a mount → steady-state → unmount → remount
    /// lifecycle without a real mount.
    private static func testMountMonitorAutoWarm() -> Bool {
        let id = UUID()
        var warmed: Set<UUID> = []
        func decide(mounted: Bool, pins: Bool) -> Bool {
            SyncManager.shouldAutoWarmOnMount(isMounted: mounted, hasPinnedDirs: pins, profileId: id, alreadyWarmed: &warmed)
        }

        // First tick seen mounted with pins → warm once.
        guard decide(mounted: true, pins: true) else {
            return report("AC-24", "mount-monitor-auto-warm", false, "(first mounted tick did not warm)")
        }
        // Subsequent ticks while still mounted → no repeat warm (would thrash).
        guard !decide(mounted: true, pins: true), !decide(mounted: true, pins: true) else {
            return report("AC-24", "mount-monitor-auto-warm", false, "(re-warmed while still mounted)")
        }
        // Seen unmounted → re-arm.
        guard !decide(mounted: false, pins: true) else {
            return report("AC-24", "mount-monitor-auto-warm", false, "(unmounted tick returned true)")
        }
        // Remount → warms again (picks up files added while unmounted).
        guard decide(mounted: true, pins: true) else {
            return report("AC-24", "mount-monitor-auto-warm", false, "(remount did not re-warm after re-arm)")
        }
        // A profile with no pinned directories never warms and is never tracked.
        let unpinned = UUID()
        var w2: Set<UUID> = []
        let noPins = SyncManager.shouldAutoWarmOnMount(isMounted: true, hasPinnedDirs: false, profileId: unpinned, alreadyWarmed: &w2)
        guard !noPins, w2.isEmpty else {
            return report("AC-24", "mount-monitor-auto-warm", false, "(unpinned profile warmed or was tracked)")
        }
        // A stuck-.failed profile that never emitted a mounted tick still re-arms cleanly on
        // an unmounted tick (no crash, idempotent remove).
        _ = SyncManager.shouldAutoWarmOnMount(isMounted: false, hasPinnedDirs: true, profileId: UUID(), alreadyWarmed: &warmed)
        return report("AC-24", "mount-monitor-auto-warm", true)
    }

    // MARK: - AC-LW1 — whole-tree listing warm fires once per streaming mount session

    /// A cold directory-listing cache makes first-browse of every folder a live SMB round
    /// trip (the endless Finder "Loading…"). The mount monitor warms ALL listings once when
    /// it first sees a streaming mount — unlike the pinned-dir DATA warm (AC-24), this is
    /// metadata-only and gated on `streaming` (a Cache Only union mount reads local upstreams,
    /// so there is nothing to warm from the remote). This drives the pure decision
    /// (`SyncManager.shouldWarmListingsOnMount`) through a streaming mount → steady-state →
    /// cache-only flip → unmount → remount lifecycle without a real mount.
    private static func testListingWarmOnMount() -> Bool {
        let id = UUID()
        var warmed: Set<UUID> = []
        func decide(mounted: Bool, streaming: Bool) -> Bool {
            SyncManager.shouldWarmListingsOnMount(isMounted: mounted, isStreaming: streaming, profileId: id, alreadyWarmed: &warmed)
        }

        // First tick seen mounted + streaming → warm once.
        guard decide(mounted: true, streaming: true) else {
            return report("AC-LW1", "listing-warm-on-mount", false, "(first streaming tick did not warm)")
        }
        // Subsequent streaming ticks → no repeat (a fresh whole-tree refresh each tick would thrash).
        guard !decide(mounted: true, streaming: true), !decide(mounted: true, streaming: true) else {
            return report("AC-LW1", "listing-warm-on-mount", false, "(re-warmed while still streaming)")
        }
        // Mounted but NOT streaming (Cache Only union) → never warms, and stays armed so a later
        // flip back to streaming warms once.
        var w2: Set<UUID> = []
        let cacheOnlyId = UUID()
        guard !SyncManager.shouldWarmListingsOnMount(isMounted: true, isStreaming: false, profileId: cacheOnlyId, alreadyWarmed: &w2), w2.isEmpty else {
            return report("AC-LW1", "listing-warm-on-mount", false, "(cache-only mount warmed or was tracked)")
        }
        guard SyncManager.shouldWarmListingsOnMount(isMounted: true, isStreaming: true, profileId: cacheOnlyId, alreadyWarmed: &w2) else {
            return report("AC-LW1", "listing-warm-on-mount", false, "(flip to streaming did not warm)")
        }
        // Seen unmounted → re-arm.
        guard !decide(mounted: false, streaming: true) else {
            return report("AC-LW1", "listing-warm-on-mount", false, "(unmounted tick returned true)")
        }
        // Remount streaming → warms again.
        guard decide(mounted: true, streaming: true) else {
            return report("AC-LW1", "listing-warm-on-mount", false, "(remount did not re-warm after re-arm)")
        }
        return report("AC-LW1", "listing-warm-on-mount", true)
    }

    // MARK: - AC-LW2 — listing-warm descent primitives (result parsing + path join)

    /// The whole-tree listing warm is a per-subtree DESCENT because rclone's recursive
    /// `/vfs/refresh` is unreliable on large SMB trees (it returns HTTP 200 with a non-`OK`
    /// per-dir value like `directory not found`). Two pure primitives decide the descent's
    /// control flow: `listingResultAllOK` (is a refresh result a real success?) and
    /// `listingChildPath` (join parent + child into a mount-relative path, with "" as root).
    /// These have no network dependency, so they're the testable core of the fix.
    private static func testListingWarmDescentPrimitives() -> Bool {
        // Only an all-`OK`, non-empty result is a success. A `directory not found` (the big-SMB-
        // subtree signature that must trigger a descend) and an empty map are both failures.
        guard VFSCacheService.listingResultAllOK(["": "OK"]),
              VFSCacheService.listingResultAllOK(["Reaper/Live": "OK", "Reaper/Live/Sub": "OK"]) else {
            return report("AC-LW2", "listing-warm-descent", false, "(all-OK result not accepted)")
        }
        guard !VFSCacheService.listingResultAllOK(["Reaper": "directory not found"]),
              !VFSCacheService.listingResultAllOK(["A": "OK", "B": "directory not found"]),
              !VFSCacheService.listingResultAllOK([:]) else {
            return report("AC-LW2", "listing-warm-descent", false, "(non-OK or empty result accepted)")
        }
        // Root is "": a top-level child is its own name; deeper children nest with "/", no
        // leading slash. This is the path fed back to `/vfs/refresh` dir + `operations/list` remote.
        guard VFSCacheService.listingChildPath(parent: "", child: "Reaper") == "Reaper",
              VFSCacheService.listingChildPath(parent: "Reaper", child: "Live") == "Reaper/Live",
              VFSCacheService.listingChildPath(parent: "Reaper/Material", child: "Songs") == "Reaper/Material/Songs" else {
            return report("AC-LW2", "listing-warm-descent", false, "(child path join wrong)")
        }
        // Back-off guard: abort only AT/above the threshold, never below, and never when disabled
        // (threshold 0). This is what stops a flaky-backend warm from flooding a dying NAS.
        guard !VFSCacheService.listingDescentShouldAbort(consecutiveFailures: 3, threshold: 4),
              VFSCacheService.listingDescentShouldAbort(consecutiveFailures: 4, threshold: 4),
              VFSCacheService.listingDescentShouldAbort(consecutiveFailures: 9, threshold: 4),
              !VFSCacheService.listingDescentShouldAbort(consecutiveFailures: 100, threshold: 0) else {
            return report("AC-LW2", "listing-warm-descent", false, "(abort threshold wrong)")
        }
        return report("AC-LW2", "listing-warm-descent", true)
    }

    // MARK: - AC-MI1 — mount stall probe state machine

    /// `MountStallProbe` (mount-interruption telemetry): one outstanding probe at a time,
    /// probes spaced by `probeInterval`, a stall reported exactly once when a probe has been
    /// outstanding for `stallThreshold`, closed with its duration when the probe returns,
    /// and closed (then silenced) when the volume goes away mid-stall.
    private static func testMountStallProbe() -> Bool {
        let id = "AC-MI1", slug = "mount-stall-probe"
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var probe = MountStallProbe()

        guard probe.shouldStartProbe(now: t0) else {
            return report(id, slug, false, "(a fresh probe state did not want to start a probe)")
        }
        probe.probeStarted(at: t0)
        guard !probe.shouldStartProbe(now: t0.addingTimeInterval(60)) else {
            return report(id, slug, false, "(a second probe was allowed while one is outstanding)")
        }
        guard probe.evaluate(now: t0.addingTimeInterval(MountStallProbe.stallThreshold - 1)) == .none else {
            return report(id, slug, false, "(a stall was reported before the threshold)")
        }
        guard probe.evaluate(now: t0.addingTimeInterval(MountStallProbe.stallThreshold)) == .stallStarted(since: t0) else {
            return report(id, slug, false, "(no stall reported at the threshold)")
        }
        guard probe.evaluate(now: t0.addingTimeInterval(40)) == .none else {
            return report(id, slug, false, "(the same stall was reported twice)")
        }
        let back = t0.addingTimeInterval(42)
        guard probe.probeFinished(at: back) == .stallEnded(duration: 42) else {
            return report(id, slug, false, "(the probe returning did not close the stall with its duration)")
        }
        guard !probe.shouldStartProbe(now: back.addingTimeInterval(MountStallProbe.probeInterval - 1)),
              probe.shouldStartProbe(now: back.addingTimeInterval(MountStallProbe.probeInterval)) else {
            return report(id, slug, false, "(probes were not spaced by probeInterval)")
        }

        // A quick probe never reports anything.
        let t1 = back.addingTimeInterval(MountStallProbe.probeInterval)
        probe.probeStarted(at: t1)
        guard probe.probeFinished(at: t1.addingTimeInterval(0.2)) == .none else {
            return report(id, slug, false, "(a probe that returned in time reported a stall end)")
        }

        // Volume goes away mid-stall: closed once, and the late return stays silent.
        let t2 = t1.addingTimeInterval(MountStallProbe.probeInterval + 1)
        probe.probeStarted(at: t2)
        _ = probe.evaluate(now: t2.addingTimeInterval(MountStallProbe.stallThreshold))
        guard probe.volumeWentAway(at: t2.addingTimeInterval(20)) == .stallEnded(duration: 20) else {
            return report(id, slug, false, "(the volume going away did not close the open stall)")
        }
        guard probe.evaluate(now: t2.addingTimeInterval(60)) == .none,
              probe.probeFinished(at: t2.addingTimeInterval(61)) == .none else {
            return report(id, slug, false, "(a stall closed by the volume going away was reported again)")
        }

        // Volume goes away with a probe outstanding but no stall yet: that probe stays silent.
        let t3 = t2.addingTimeInterval(200)
        probe.probeStarted(at: t3)
        guard probe.volumeWentAway(at: t3.addingTimeInterval(1)) == .none,
              probe.evaluate(now: t3.addingTimeInterval(MountStallProbe.stallThreshold + 5)) == .none else {
            return report(id, slug, false, "(a probe outstanding when the volume went away later reported a stall)")
        }
        return report(id, slug, true)
    }

    // MARK: - AC-MI2 — mount drop classification

    /// `MountDropClassifier`: a disappearance is a drop only when the agent is still loaded,
    /// the profile is an enabled, unpaused Stream profile, and no deliberate-unmount marker
    /// explains it (written up to `deliberateWindow` before the disappearance). Also checks
    /// that the marker lives in the per-user temp dir, never the shared /tmp.
    private static func testMountDropClassifier() -> Bool {
        let id = "AC-MI2", slug = "mount-drop-classifier"
        let seen = Date(timeIntervalSince1970: 2_000_000)
        func drop(_ loaded: Bool, _ enabled: Bool, _ paused: Bool, _ marker: Date?) -> Bool {
            MountDropClassifier.isUnexpectedDrop(
                agentLoaded: loaded, isEnabledMountProfile: enabled, isPaused: paused,
                lastDeliberateUnmount: marker, disappearedAt: seen)
        }
        guard drop(true, true, false, nil) else {
            return report(id, slug, false, "(a volume gone under a loaded agent with no marker was not a drop)")
        }
        guard !drop(false, true, false, nil) else {
            return report(id, slug, false, "(an unloaded agent was counted as a drop)")
        }
        guard !drop(true, false, false, nil), !drop(true, true, true, nil) else {
            return report(id, slug, false, "(a disabled or paused profile was counted as a drop)")
        }
        guard !drop(true, true, false, seen.addingTimeInterval(-3)),
              !drop(true, true, false, seen.addingTimeInterval(-MountDropClassifier.deliberateWindow)) else {
            return report(id, slug, false, "(a fresh deliberate-unmount marker did not rule out a drop, e.g. a reinstall)")
        }
        guard drop(true, true, false, seen.addingTimeInterval(-MountDropClassifier.deliberateWindow - 1)) else {
            return report(id, slug, false, "(a stale deliberate-unmount marker still ruled out a drop)")
        }
        guard drop(true, true, false, seen.addingTimeInterval(30)) else {
            return report(id, slug, false, "(a marker written well after the disappearance ruled out the drop)")
        }
        let marker = sampleProfile().deliberateUnmountMarkerPath
        guard marker.hasPrefix(SyncProfile.privateTempDirectory), !marker.hasPrefix("/tmp/") else {
            return report(id, slug, false, "(the deliberate-unmount marker is not in the per-user temp dir: \(marker))")
        }
        return report(id, slug, true)
    }

    // MARK: - AC-SM1 — Spotlight-exclusion marker write on mount

    /// The `.metadata_never_index` marker stops macOS bulk-indexing a freshly-mounted network
    /// volume (the read storm that starves Finder even once listings are warm). This drives the
    /// pure path derivation and the idempotent write engine against a temp "mount root" — no
    /// real mount — asserting: correct marker path, a fresh write reports `written` and creates
    /// an EMPTY file, a second write reports `exists` and doesn't rewrite, and an empty root is
    /// `skipped`. Mirrors AC-OA3's real-FS-in-a-temp-dir style.
    private static func testSpotlightMarkerWrite() -> Bool {
        let fm = FileManager.default
        let root = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("synctray-sm-\(UUID().uuidString)")
        try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: root) }

        // Path derivation is pure and at the mount root.
        let expected = (root as NSString).appendingPathComponent(".metadata_never_index")
        guard VFSCacheService.spotlightMarkerPath(forMountRoot: root) == expected else {
            return report("AC-SM1", "spotlight-marker-write", false,
                          "(bad marker path: \(VFSCacheService.spotlightMarkerPath(forMountRoot: root)))")
        }

        // Empty mount root → skipped, nothing created.
        guard VFSCacheService.writeSpotlightExclusionMarker(atMountRoot: "") == "skipped" else {
            return report("AC-SM1", "spotlight-marker-write", false, "(empty root not skipped)")
        }

        // First write → written, and the marker is an EMPTY file (mds keys on presence).
        guard VFSCacheService.writeSpotlightExclusionMarker(atMountRoot: root) == "written",
              fm.fileExists(atPath: expected),
              (try? Data(contentsOf: URL(fileURLWithPath: expected)))?.isEmpty == true else {
            return report("AC-SM1", "spotlight-marker-write", false, "(first write did not create an empty marker)")
        }

        // Second write → exists (idempotent), file untouched.
        guard VFSCacheService.writeSpotlightExclusionMarker(atMountRoot: root) == "exists" else {
            return report("AC-SM1", "spotlight-marker-write", false, "(second write not idempotent)")
        }

        // A `~`-prefixed root expands (no literal `~` directory created under cwd).
        let tilded = VFSCacheService.spotlightMarkerPath(forMountRoot: "~/SomeMount")
        guard !tilded.hasPrefix("~"), tilded.hasSuffix("/SomeMount/.metadata_never_index") else {
            return report("AC-SM1", "spotlight-marker-write", false, "(tilde not expanded: \(tilded))")
        }

        return report("AC-SM1", "spotlight-marker-write", true)
    }

    // MARK: - AC-21 — external warm-field edit triggers the app-side warm path

    /// An external `.profile.json` edit that changes `warmExcludePatterns` or
    /// `pinnedDirectories` on a MOUNTED mount-mode profile must trigger the
    /// app-side warm reconcile (re-push + re-warm) — and NOTHING else must.
    /// Exercises the pure decision/dispatch (`applyWarmReconcileIfNeeded`) with a
    /// spy in place of the real warm, so no mount is needed. The production caller
    /// (`applyExternalProfileEdit`) uses this exact function, so a green here means
    /// the real path fires on the same conditions.
    private static func testWarmReconcileTrigger() -> Bool {
        func mountModeProfile() -> SyncProfile {
            var p = sampleProfile()
            p.syncMode = .mount
            return p
        }
        let base = mountModeProfile()

        // Helper: run the gated dispatch and report whether the spy fired.
        func fired(from current: SyncProfile, to updated: SyncProfile, isMounted: Bool) -> [UUID] {
            var calls: [UUID] = []
            SyncManager.applyWarmReconcileIfNeeded(from: current, to: updated, isMounted: isMounted) { calls.append($0) }
            return calls
        }

        var excludeChanged = base
        excludeChanged.warmExcludePatterns = ["*.tmp"]
        guard fired(from: base, to: excludeChanged, isMounted: true) == [base.id] else {
            return report("AC-21", "warm-reconcile-trigger", false, "(warmExcludePatterns change did not fire warm)")
        }

        var pinsChanged = base
        pinsChanged.pinnedDirectories = ["NewDir"]
        guard fired(from: base, to: pinsChanged, isMounted: true) == [base.id] else {
            return report("AC-21", "warm-reconcile-trigger", false, "(pinnedDirectories change did not fire warm)")
        }

        // Not mounted → no warm (nothing to read through).
        guard fired(from: base, to: excludeChanged, isMounted: false).isEmpty else {
            return report("AC-21", "warm-reconcile-trigger", false, "(unmounted profile wrongly fired warm)")
        }

        // Non-warm field change (name) → no warm.
        var nameChanged = base
        nameChanged.name = "Renamed"
        guard fired(from: base, to: nameChanged, isMounted: true).isEmpty else {
            return report("AC-21", "warm-reconcile-trigger", false, "(name-only change wrongly fired warm)")
        }

        // Warm field changed but NOT mount-mode → no warm.
        var bisync = sampleProfile()
        bisync.syncMode = .bisync
        var bisyncExclude = bisync
        bisyncExclude.warmExcludePatterns = ["*.tmp"]
        guard fired(from: bisync, to: bisyncExclude, isMounted: true).isEmpty else {
            return report("AC-21", "warm-reconcile-trigger", false, "(non-mount profile wrongly fired warm)")
        }

        return report("AC-21", "warm-reconcile-trigger", true)
    }

    // MARK: - AC-22 — migration integrity (files written == profiles in blob)

    /// A silent partial migration (a source profile that never got a
    /// `.profile.json`) must be observable. `writeProfileFiles` returns a
    /// `WriteResult` whose `isComplete` is false when a source profile is dropped
    /// (missing/invalid `id`). Asserts a full blob is complete and a blob with an
    /// invalid entry is flagged incomplete with the right counts.
    private static func testMigrationIntegrity() -> Bool {
        let dir = "\(selfTestRoot)/ac22-integrity"
        try? FileManager.default.removeItem(atPath: dir)

        func dict(id: String) -> [String: Any] {
            ["id": id, "name": "P-\(id.prefix(4))", "rcloneRemote": "r:", "remotePath": "P",
             "localSyncPath": "/tmp/x", "drivePathToMonitor": "", "syncIntervalMinutes": 15,
             "additionalRcloneFlags": "", "isEnabled": true]
        }

        // Happy path: every profile accounted for.
        let full = [dict(id: UUID().uuidString), dict(id: UUID().uuidString)]
        guard let complete = try? MigrationV3BlobToPerProfileFiles.writeProfileFiles(from: full, to: dir) else {
            return report("AC-22", "migration-integrity", false, "(writeProfileFiles threw on full blob)")
        }
        guard complete.isComplete, complete.written == full.count, complete.accountedFor == full.count else {
            return report("AC-22", "migration-integrity", false, "(full blob not complete: \(complete))")
        }

        // Partial: one dict has no `id` → dropped → integrity mismatch observable.
        let partialDir = "\(selfTestRoot)/ac22-partial"
        try? FileManager.default.removeItem(atPath: partialDir)
        let partial: [[String: Any]] = [dict(id: UUID().uuidString), ["name": "no-id"]]
        guard let incomplete = try? MigrationV3BlobToPerProfileFiles.writeProfileFiles(from: partial, to: partialDir) else {
            return report("AC-22", "migration-integrity", false, "(writeProfileFiles threw on partial blob)")
        }
        guard !incomplete.isComplete, incomplete.expected == 2, incomplete.accountedFor == 1 else {
            return report("AC-22", "migration-integrity", false, "(partial blob not flagged incomplete: \(incomplete))")
        }

        return report("AC-22", "migration-integrity", true)
    }

    // MARK: - AC-C1 — external create: enabled + valid → persist+install, .createdAndInstalled

    private static func testExternalCreateEnabled() -> Bool {
        let profile = sampleProfile(isEnabled: true)
        var persistCalls = 0
        var installCalls = 0

        let outcome = SyncManager.applyExternalCreateIfNeeded(
            decoded: profile,
            isKnownId: false,
            persist: { _ in persistCalls += 1 },
            install: { _ in installCalls += 1 }
        )

        guard outcome == .createdAndInstalled else {
            return report("AC-C1", "external-create-enabled", false, "(expected .createdAndInstalled, got \(outcome))")
        }
        guard persistCalls == 1, installCalls == 1 else {
            return report("AC-C1", "external-create-enabled", false, "(persist=\(persistCalls) install=\(installCalls), expected 1/1)")
        }

        return report("AC-C1", "external-create-enabled", true)
    }

    // MARK: - AC-C2 — external create: disabled OR !isValid → .createdOnly, install never

    private static func testExternalCreateDisabledNoInstall() -> Bool {
        func run(_ profile: SyncProfile) -> (ExternalCreateOutcome, Int, Int) {
            var persistCalls = 0
            var installCalls = 0
            let outcome = SyncManager.applyExternalCreateIfNeeded(
                decoded: profile, isKnownId: false,
                persist: { _ in persistCalls += 1 },
                install: { _ in installCalls += 1 }
            )
            return (outcome, persistCalls, installCalls)
        }

        let disabled = sampleProfile(isEnabled: false)
        let (disabledOutcome, disabledPersist, disabledInstall) = run(disabled)
        guard disabledOutcome == .createdOnly, disabledPersist == 1, disabledInstall == 0 else {
            return report(
                "AC-C2", "external-create-disabled-noinstall", false,
                "(disabled: outcome=\(disabledOutcome) persist=\(disabledPersist) install=\(disabledInstall))")
        }

        var invalid = sampleProfile(isEnabled: true)
        invalid.name = ""  // fails isValid
        let (invalidOutcome, invalidPersist, invalidInstall) = run(invalid)
        guard invalidOutcome == .createdOnly, invalidPersist == 1, invalidInstall == 0 else {
            return report(
                "AC-C2", "external-create-disabled-noinstall", false,
                "(invalid: outcome=\(invalidOutcome) persist=\(invalidPersist) install=\(invalidInstall))")
        }

        return report("AC-C2", "external-create-disabled-noinstall", true)
    }

    // MARK: - AC-C3 — external create: undecodable/malformed-UUID → .ignored, no spy fires

    private static func testExternalCreateGarbageIgnored() -> Bool {
        var persistCalls = 0
        var installCalls = 0
        let outcome = SyncManager.applyExternalCreateIfNeeded(
            decoded: nil, isKnownId: false,
            persist: { _ in persistCalls += 1 },
            install: { _ in installCalls += 1 }
        )
        guard outcome == .ignored, persistCalls == 0, installCalls == 0 else {
            return report(
                "AC-C3", "external-create-garbage-ignored", false,
                "(decoded=nil: outcome=\(outcome) persist=\(persistCalls) install=\(installCalls))")
        }

        // Also cover the upstream decode itself: a garbage/malformed-UUID payload
        // must fail to decode (this is what `applyExternalProfileEdit`'s
        // `JSONDecoder` call sees before it ever reaches the create dispatch).
        let garbageJSON: [String: Any] = ["id": "not-a-uuid", "name": "Garbage"]
        guard let data = try? JSONSerialization.data(withJSONObject: garbageJSON) else {
            return report("AC-C3", "external-create-garbage-ignored", false, "(failed to build garbage fixture)")
        }
        let decoded = try? JSONDecoder().decode(SyncProfile.self, from: data)
        guard decoded == nil else {
            return report("AC-C3", "external-create-garbage-ignored", false, "(malformed-UUID payload unexpectedly decoded)")
        }

        return report("AC-C3", "external-create-garbage-ignored", true)
    }

    // MARK: - AC-C4 — external create: differently-named file canonicalizes, no reconcile loop

    private static func testExternalCreateCanonicalNoLoop() -> Bool {
        let dir = "\(selfTestRoot)/ac-c4-create"
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        // Disabled: exercises persist/canonicalize only, no real launchd install.
        let profile = sampleProfile(isEnabled: false)
        let sourcePath = "\(dir)/weird-name.profile.json"
        guard let data = try? JSONEncoder().encode(profile) else {
            return report("AC-C4", "external-create-canonical-no-loop", false, "(failed to encode fixture)")
        }
        guard (try? data.write(to: URL(fileURLWithPath: sourcePath))) != nil else {
            return report("AC-C4", "external-create-canonical-no-loop", false, "(failed to write fixture source file)")
        }

        let outcome = SyncManager.applyExternalCreateIfNeeded(
            decoded: profile,
            isKnownId: false,
            persist: { p in
                let store = ProfileStore(
                    profilesDirectory: dir,
                    defaults: UserDefaults(suiteName: "com.synctray.selftest.acc4.\(UUID().uuidString)")!
                )
                store.add(p)
                let canonicalFilename = "\(p.shortId).profile.json"
                let sourceFilename = (sourcePath as NSString).lastPathComponent
                if sourceFilename != canonicalFilename {
                    try? FileManager.default.removeItem(atPath: sourcePath)
                }
            },
            install: { _ in }
        )
        guard outcome == .createdOnly else {
            return report("AC-C4", "external-create-canonical-no-loop", false, "(expected .createdOnly, got \(outcome))")
        }

        let canonicalPath = "\(dir)/\(profile.shortId).profile.json"
        guard FileManager.default.fileExists(atPath: canonicalPath) else {
            return report("AC-C4", "external-create-canonical-no-loop", false, "(canonical file not written at \(canonicalPath))")
        }
        guard !FileManager.default.fileExists(atPath: sourcePath) else {
            return report("AC-C4", "external-create-canonical-no-loop", false, "(source file still present at \(sourcePath))")
        }

        guard let canonicalData = FileManager.default.contents(atPath: canonicalPath) else {
            return report("AC-C4", "external-create-canonical-no-loop", false, "(canonical file unreadable)")
        }
        let hash = ConfigSelfWriteRegistry.hash(canonicalData)
        guard ConfigSelfWriteRegistry.shared.consumeIfSelfWrite(contentHash: hash) else {
            return report(
                "AC-C4", "external-create-canonical-no-loop", false,
                "(canonical write's hash not consumable from the self-write registry — reconcile loop would fire)")
        }

        return report("AC-C4", "external-create-canonical-no-loop", true)
    }

    // MARK: - AC-C5 — external create emits telemetry with action = "create"

    private static func testExternalCreateTelemetryAction() -> Bool {
        // Signature/behavior check: both the pre-existing default ("edit") and the
        // new "create" action compile and run without crashing. Telemetry itself is
        // disabled in this environment (SyncTraySettings.telemetryEnabled == false),
        // so these calls are no-ops — this only proves the signature accepts both shapes.
        TelemetryService.shared.recordExternalConfigEdit(kind: "profile")
        TelemetryService.shared.recordExternalConfigEdit(kind: "profile", action: "create")

        // Call-site assertion: the create path in SyncManager.swift must actually
        // PASS action: "create" (not merely have the capability to). Verified by
        // reading this run's own source, next to this file in Services/.
        let selfTestFile = URL(fileURLWithPath: #filePath)
        let syncManagerPath = selfTestFile.deletingLastPathComponent().appendingPathComponent("SyncManager.swift").path
        guard let source = try? String(contentsOfFile: syncManagerPath, encoding: .utf8) else {
            return report(
                "AC-C5", "external-create-telemetry-action", false,
                "(could not read SyncManager.swift source to verify call site)")
        }
        guard source.contains("recordExternalConfigEdit(kind: \"profile\", action: \"create\")") else {
            return report(
                "AC-C5", "external-create-telemetry-action", false,
                "(create path does not call recordExternalConfigEdit with action: \"create\")")
        }

        return report("AC-C5", "external-create-telemetry-action", true)
    }

    // MARK: - CLI self-test helpers

    /// Build a `CLIEnvironment` with inert defaults, overridable per test —
    /// mirrors `sampleProfile`'s role for the Enabler-1 tests above.
    private static func fakeCLIEnvironment(
        runRclone: @escaping (_ args: [String], _ timeout: TimeInterval) -> (Int32, String, String) = { _, _ in (0, "", "") },
        readProfiles: @escaping () -> [SyncProfile] = { [] },
        fileExists: @escaping (String) -> Bool = { _ in false },
        runLaunchctl: @escaping (_ args: [String]) -> (Int32, String) = { _ in (0, "") },
        schemaFilesPresent: @escaping () -> Bool = { true },
        writeProfile: @escaping (SyncProfile) -> Bool = { _ in true },
        installProfile: @escaping (SyncProfile) -> String? = { _ in nil },
        uninstallProfile: @escaping (SyncProfile) -> String? = { _ in nil },
        uninstallForReinstall: ((SyncProfile, SyncProfile) -> String?)? = nil,
        deleteProfileFile: @escaping (SyncProfile) -> Void = { _ in },
        runSyncScript: @escaping (_ configPath: String) -> Int32 = { _ in 0 },
        mountProfile: @escaping (SyncProfile) -> String? = { _ in nil },
        unmountProfile: @escaping (SyncProfile) -> String? = { _ in nil },
        readStdin: @escaping () -> String? = { nil },
        readFile: @escaping (String) -> String? = { _ in nil },
        processIsAlive: @escaping (Int32) -> Bool = { _ in false },
        probeMount: @escaping (SyncProfile) -> MountProbe = { _ in
            MountProbe(mounted: false, processRunning: false, pendingUploads: 0)
        },
        warmEstimate: @escaping (String, SyncProfile) -> VFSCacheService.WarmEstimate = { _, _ in
            VFSCacheService.WarmEstimate(files: 0, bytes: 0, cachedFiles: 0, cachedBytes: 0)
        },
        remoteSkipsCertCheck: @escaping (String) -> Bool = { _ in false },
        rclonePassword: RclonePasswordAccess = .inert,
        telemetryConsent: @escaping () -> TelemetryConsentState = { TelemetryConsentState(enabled: false, answered: true) },
        setTelemetryEnabled: @escaping (Bool) -> Void = { _ in },
        isInteractiveTerminal: @escaping () -> Bool = { false },
        readLine: @escaping () -> String? = { nil },
        sleep: @escaping (TimeInterval) -> Void = { _ in },
        stdout: @escaping (String) -> Void = { _ in },
        stderr: @escaping (String) -> Void = { _ in },
        migrateCache: @escaping (SyncProfile, String, Bool) -> CacheMigrationCLIResult = { _, _, _ in
            .completed(files: 0, bytes: 0, sameVolume: true)
        }
    ) -> CLIEnvironment {
        CLIEnvironment(
            runRclone: runRclone,
            readProfiles: readProfiles,
            fileExists: fileExists,
            runLaunchctl: runLaunchctl,
            schemaFilesPresent: schemaFilesPresent,
            writeProfile: writeProfile,
            installProfile: installProfile,
            uninstallProfile: uninstallProfile,
            // Unless a test spies on it directly, the reinstall teardown reports through
            // the `uninstallProfile` spy, so the existing "reinstall = uninstall + install"
            // assertions keep observing it.
            uninstallForReinstall: uninstallForReinstall ?? { current, _ in uninstallProfile(current) },
            deleteProfileFile: deleteProfileFile,
            runSyncScript: runSyncScript,
            mountProfile: mountProfile,
            unmountProfile: unmountProfile,
            migrateCache: migrateCache,
            readStdin: readStdin,
            readFile: readFile,
            processIsAlive: processIsAlive,
            probeMount: probeMount,
            warmEstimate: warmEstimate,
            remoteSkipsCertCheck: remoteSkipsCertCheck,
            rclonePassword: rclonePassword,
            telemetryConsent: telemetryConsent,
            setTelemetryEnabled: setTelemetryEnabled,
            isInteractiveTerminal: isInteractiveTerminal,
            readLine: readLine,
            sleep: sleep,
            stdout: stdout,
            stderr: stderr,
            now: { Date() }
        )
    }

    // MARK: - AC-CLI10 — status: runtime state matrix + text/JSON rendering

    /// `status` must let an agent tell "still mounting" (rclone up, volume not
    /// attached yet) from mounted, stale, and unmounted without reading logs,
    /// and `--json` must carry the same facts as the text line.
    /// AC-RH1: mount read-health probe — bounded filesystem buckets, health classification
    /// (a remote fetch outranks any speed), and the probe schedule gate.
    private static func testMountReadHealth() -> Bool {
        let buckets = ["apfs", "APFS", "exfat", "msdos", "smbfs", "zfs", ""].map(VFSCacheService.cacheFilesystemBucket)
        guard buckets == ["apfs", "apfs", "exfat", "fat", "network", "other", "unknown"] else {
            return report("AC-RH1", "mount-read-health", false, "(fs buckets=\(buckets))")
        }
        func r(_ mb: Double, remote: Int = 0) -> MountReadProbeResult {
            MountReadProbeResult(bytes: Int(mb * 1_000_000), seconds: 1, firstByteSeconds: 0.01, remoteBytes: remote)
        }
        let health = [r(108), r(6.6), r(0.2), r(108, remote: 1)].map(VFSCacheService.readHealth)
        guard health == ["healthy", "slow", "degraded", "remote_fetch"] else {
            return report("AC-RH1", "mount-read-health", false, "(health=\(health))")
        }
        let now = Date()
        let long = now.addingTimeInterval(-SyncManager.mountReadProbeInterval - 1)
        let recent = now.addingTimeInterval(-60)
        func gate(_ mounted: Bool, _ mode: MountMode?, warm: Bool = false, busy: Bool = false, last: Date?) -> Bool {
            SyncManager.shouldProbeMountRead(isMounted: mounted, mode: mode, warmActive: warm,
                                             inFlight: busy, lastProbe: last, now: now)
        }
        let gates = [
            gate(true, .streaming, last: nil),        // first probe
            gate(true, nil, last: long),              // mode file unknown → treated as streaming, due
            gate(true, .streaming, last: recent),     // not due yet
            gate(false, .streaming, last: nil),       // not mounted
            gate(true, .cacheOnlyOffline, last: nil), // Cache Only serves a different tree
            gate(true, .streaming, warm: true, last: nil),
            gate(true, .streaming, busy: true, last: nil),
        ]
        return report("AC-RH1", "mount-read-health", gates == [true, true, false, false, false, false, false],
                      "(gates=\(gates))")
    }

    /// AC-P1: the reachability probe stats the profile's own path (never lists the remote
    /// root, which hangs on a Synology SMB share list) and treats not-found as reachable.
    private static func testReachabilityProbeIsPathScoped() -> Bool {
        let args = SyncManager.reachabilityProbeArguments(remote: "synology:", path: "Kaiju/KAIJU")
        guard args == ["lsjson", "--stat", "synology:Kaiju/KAIJU", "--contimeout", "3s", "--timeout", "8s"] else {
            return report("AC-P1", "reachability-probe-path-scoped", false, "(args=\(String(describing: args)))")
        }
        guard SyncManager.reachabilityProbeArguments(remote: ":", path: "x") == nil else {
            return report("AC-P1", "reachability-probe-path-scoped", false, "(empty remote accepted)")
        }
        let verdicts = [Int32(0), 1, 3, 4, 5].map { SyncManager.reachabilityProbeSucceeded(exitCode: $0) }
        return report("AC-P1", "reachability-probe-path-scoped", verdicts == [true, false, true, true, false],
                      "(exit 0/1/3/4/5 → \(verdicts))")
    }

    private static func testCLIStatusStates() -> Bool {
        func probe(_ mounted: Bool, _ running: Bool) -> MountProbe {
            MountProbe(mounted: mounted, processRunning: running, pendingUploads: 0)
        }
        let matrix: [(Bool, Bool, Bool, MountProbe?, ProfileRuntimeState)] = [
            (false, true, false, probe(true, true), .disabled),
            (true, true, false, probe(true, true), .mounted),
            (true, true, false, probe(false, true), .mounting),
            (true, true, false, probe(true, false), .stale),
            (true, true, false, probe(false, false), .unmounted),
            (true, false, true, nil, .syncing),
            (true, false, false, nil, .idle),
        ]
        for (enabled, isMount, lock, p, expected) in matrix {
            let got = SyncTrayCLI.runtimeState(isEnabled: enabled, isMountMode: isMount, lockPresent: lock, probe: p)
            if got != expected {
                return report("AC-CLI10", "cli-status-states", false,
                              "(enabled=\(enabled) mount=\(isMount) lock=\(lock) probe=\(String(describing: p)) → \(got), want \(expected))")
            }
        }

        guard SyncTrayCLI.parse(["status", "KaijuNew", "--json"]) == .success(.status(target: "KaijuNew", json: true, wait: nil)),
              SyncTrayCLI.parse(["status"]) == .success(.status(target: nil, json: false, wait: nil)) else {
            return report("AC-CLI10", "cli-status-states", false, "(status --json did not parse)")
        }

        var stream = sampleProfile(id: UUID(), name: "Streamer", isEnabled: true)
        stream.syncMode = .mount
        var out = ""
        let env = fakeCLIEnvironment(
            readProfiles: { [stream] },
            runLaunchctl: { _ in (0, "state = running") },
            readFile: { path in path == stream.mountModePath ? "cache-only-offline\n" : nil },
            probeMount: { _ in MountProbe(mounted: false, processRunning: true, pendingUploads: 3) },
            stdout: { out += $0 }
        )
        _ = SyncTrayCLI.run(.status(target: nil, json: false, wait: nil), env: env)
        guard out.contains("state=mounting"), out.contains("mode=cache-only-offline"),
              out.contains("pending_uploads=3") else {
            return report("AC-CLI10", "cli-status-states", false, "(text line missing state/mode/pending: \(out))")
        }

        out = ""
        _ = SyncTrayCLI.run(.status(target: nil, json: true, wait: nil), env: env)
        guard let data = out.data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let row = rows.first,
              row["state"] as? String == "mounting",
              row["mountMode"] as? String == "cache-only-offline",
              row["pendingUploads"] as? Int == 3,
              row["syncMode"] as? String == "mount" else {
            return report("AC-CLI10", "cli-status-states", false, "(json output wrong: \(out))")
        }

        // Cache Only requested (streamCacheOnly) but the live mount resolved to streaming =
        // the silent script fallback. status must surface it; and it must NOT fire when the
        // mode is a genuine cache-only state, nor when Cache Only was never requested.
        var cacheOnly = sampleProfile(id: UUID(), name: "CacheOnly", isEnabled: true)
        cacheOnly.syncMode = .mount
        cacheOnly.streamCacheOnly = true
        out = ""
        let fellBack = fakeCLIEnvironment(
            readProfiles: { [cacheOnly] },
            runLaunchctl: { _ in (0, "state = running") },
            readFile: { path in path == cacheOnly.mountModePath ? "streaming\n" : nil },
            probeMount: { _ in MountProbe(mounted: true, processRunning: true, pendingUploads: 0) },
            stdout: { out += $0 }
        )
        _ = SyncTrayCLI.run(.status(target: nil, json: false, wait: nil), env: fellBack)
        guard out.contains("cache_only_fallback=true") else {
            return report("AC-CLI10", "cli-status-states", false, "(cache-only fallback not surfaced: \(out))")
        }
        out = ""
        let honoured = fakeCLIEnvironment(
            readProfiles: { [cacheOnly] },
            runLaunchctl: { _ in (0, "state = running") },
            readFile: { path in path == cacheOnly.mountModePath ? "cache-only-manual\n" : nil },
            probeMount: { _ in MountProbe(mounted: true, processRunning: true, pendingUploads: 0) },
            stdout: { out += $0 }
        )
        _ = SyncTrayCLI.run(.status(target: nil, json: false, wait: nil), env: honoured)
        guard !out.contains("cache_only_fallback") else {
            return report("AC-CLI10", "cli-status-states", false, "(cache-only fallback false-positive on honoured mode: \(out))")
        }

        // The mode file survives in /tmp after rclone exits — it must not be reported then.
        out = ""
        let stopped = fakeCLIEnvironment(
            readProfiles: { [stream] },
            readFile: { _ in "streaming" },
            probeMount: { _ in MountProbe(mounted: false, processRunning: false, pendingUploads: 0) },
            stdout: { out += $0 }
        )
        _ = SyncTrayCLI.run(.status(target: nil, json: false, wait: nil), env: stopped)
        guard out.contains("state=unmounted"), out.contains("mode=none") else {
            return report("AC-CLI10", "cli-status-states", false, "(stopped mount reported a stale mode: \(out))")
        }
        // --wait: flag values are never taken as the target, and bad states are refused.
        guard SyncTrayCLI.parse(["status", "--wait", "mounted,stale", "KaijuNew", "--timeout", "30"])
                == .success(.status(target: "KaijuNew", json: false,
                                    wait: StatusWait(states: [.mounted, .stale], timeout: 30))),
              case .failure = SyncTrayCLI.parse(["status", "KaijuNew", "--wait", "bogus"]),
              case .failure = SyncTrayCLI.parse(["status", "--wait", "mounted"]),
              // A trailing value flag with no value is an error, not a silently dropped flag.
              case .failure = SyncTrayCLI.parse(["status", "KaijuNew", "--wait"]),
              case .failure = SyncTrayCLI.parse(["status", "KaijuNew", "--wait", "mounted", "--timeout"]),
              case .failure = SyncTrayCLI.parse(["mount", "KaijuNew", "--timeout"]),
              case .success(.mount("KaijuNew", 45)) = SyncTrayCLI.parse(["mount", "--timeout=45", "KaijuNew"]) else {
            return report("AC-CLI10", "cli-status-states", false, "(--wait/--timeout did not parse)")
        }

        // --wait reaches mounted after a few "mounting" polls → exit 0.
        var polls = 0
        let waitEnv = fakeCLIEnvironment(
            readProfiles: { [stream] },
            probeMount: { _ in
                polls += 1
                return MountProbe(mounted: polls >= 4, processRunning: true, pendingUploads: 0)
            }
        )
        guard SyncTrayCLI.run(.status(target: "Streamer", json: false,
                                      wait: StatusWait(states: [.mounted], timeout: 60)), env: waitEnv) == 0,
              polls == 4 else {
            return report("AC-CLI10", "cli-status-states", false, "(--wait did not return on reaching mounted, polls=\(polls))")
        }
        // --wait that never gets there → exit 1 after the timeout, not a hang.
        var timeoutErr = ""
        let stuckEnv = fakeCLIEnvironment(
            readProfiles: { [stream] },
            probeMount: { _ in MountProbe(mounted: false, processRunning: true, pendingUploads: 0) },
            stderr: { timeoutErr += $0 }
        )
        guard SyncTrayCLI.run(.status(target: "Streamer", json: false,
                                      wait: StatusWait(states: [.mounted], timeout: 10)), env: stuckEnv) == 1,
              timeoutErr.contains("state=mounting") else {
            return report("AC-CLI10", "cli-status-states", false, "(--wait timeout wrong: \(timeoutErr))")
        }

        // mount: a slow cache scan (rclone running, not attached) outlasting the
        // timeout says "still mounting"; rclone never starting fails early with the log.
        var slowErr = ""
        let slowEnv = fakeCLIEnvironment(
            readProfiles: { [stream] },
            probeMount: { _ in MountProbe(mounted: false, processRunning: true, pendingUploads: 0) },
            stderr: { slowErr += $0 }
        )
        guard SyncTrayCLI.run(.mount("Streamer", timeout: 120), env: slowEnv) == 1,
              slowErr.contains("still mounting") else {
            return report("AC-CLI10", "cli-status-states", false, "(slow mount not reported as still mounting: \(slowErr))")
        }
        var deadErr = ""
        var deadPolls = 0
        let deadEnv = fakeCLIEnvironment(
            readProfiles: { [stream] },
            readFile: { $0 == stream.logPath ? "Error: cache dir not writable\n" : nil },
            probeMount: { _ in deadPolls += 1; return MountProbe(mounted: false, processRunning: false, pendingUploads: 0) },
            stderr: { deadErr += $0 }
        )
        guard SyncTrayCLI.run(.mount("Streamer", timeout: 600), env: deadEnv) == 1,
              deadErr.contains("not running"), deadErr.contains("cache dir not writable"),
              deadPolls < 100 else {
            return report("AC-CLI10", "cli-status-states", false, "(dead mount not failed early with log: polls=\(deadPolls) \(deadErr))")
        }
        return report("AC-CLI10", "cli-status-states", true)
    }

    // MARK: - AC-CLI11 — offline status: readiness reporting + Stream-only guard

    /// `offline status` must let an agent tell, before flipping Cache Only, whether a
    /// Stream profile's pinned set (or whole mount) is fully offline — missing/cached
    /// counts summed from the pure warm estimate, `ready=<bool>`, mount-down → unknown,
    /// and a non-mount target refused.
    private static func testCLIOfflineStatus() -> Bool {
        let name = "AC-CLI11", slug = "cli-offline-status"

        // Parse: `offline status`, with/without a target and `--json`; a bad subcommand fails.
        guard SyncTrayCLI.parse(["offline", "status"]) == .success(.offlineStatus(target: nil, json: false)),
              SyncTrayCLI.parse(["offline", "status", "Kaiju", "--json"]) == .success(.offlineStatus(target: "Kaiju", json: true)),
              case .failure = SyncTrayCLI.parse(["offline", "bogus"]) else {
            return report(name, slug, false, "(offline status did not parse)")
        }
        // Telemetry verb stays bounded.
        guard SyncTrayCLI.telemetryVerb(for: ["offline", "status", "Kaiju"]) == "offline-status",
              SyncTrayCLI.telemetryVerb(for: ["offline", "bogus"]) == "(other)" else {
            return report(name, slug, false, "(offline verb mapping wrong)")
        }

        var mount = sampleProfile(id: UUID(), name: "Streamer", isEnabled: true)
        mount.syncMode = .mount
        mount.pinnedDirectories = ["Kaiju", "Reaper"]

        // Mounted, some files still to download → ready=false, sums across pinned dirs.
        var out = ""
        let partial = fakeCLIEnvironment(
            readProfiles: { [mount] },
            probeMount: { _ in MountProbe(mounted: true, processRunning: true, pendingUploads: 0) },
            warmEstimate: { _, _ in VFSCacheService.WarmEstimate(files: 3, bytes: 300, cachedFiles: 7, cachedBytes: 700) },
            stdout: { out += $0 }
        )
        _ = SyncTrayCLI.run(.offlineStatus(target: nil, json: false), env: partial)
        // Two pinned dirs → the per-dir estimate is summed: 6 missing files, 14 cached.
        guard out.contains("mounted=true"), out.contains("missing_files=6"),
              out.contains("cached_files=14"), out.contains("ready=false") else {
            return report(name, slug, false, "(partial readiness wrong: \(out))")
        }

        // Mounted, nothing missing → ready=true.
        out = ""
        let full = fakeCLIEnvironment(
            readProfiles: { [mount] },
            probeMount: { _ in MountProbe(mounted: true, processRunning: true, pendingUploads: 0) },
            warmEstimate: { _, _ in VFSCacheService.WarmEstimate(files: 0, bytes: 0, cachedFiles: 5, cachedBytes: 500) },
            stdout: { out += $0 }
        )
        _ = SyncTrayCLI.run(.offlineStatus(target: nil, json: false), env: full)
        guard out.contains("ready=true"), out.contains("missing_files=0") else {
            return report(name, slug, false, "(full readiness not ready=true: \(out))")
        }

        // Mount down → readiness unknowable; warm estimate is never consulted.
        out = ""
        var estimateCalled = false
        let down = fakeCLIEnvironment(
            readProfiles: { [mount] },
            probeMount: { _ in MountProbe(mounted: false, processRunning: false, pendingUploads: 0) },
            warmEstimate: { _, _ in estimateCalled = true; return VFSCacheService.WarmEstimate(files: 9, bytes: 9, cachedFiles: 0, cachedBytes: 0) },
            stdout: { out += $0 }
        )
        _ = SyncTrayCLI.run(.offlineStatus(target: nil, json: false), env: down)
        guard out.contains("mounted=false"), out.contains("ready=unknown"), !estimateCalled else {
            return report(name, slug, false, "(down mount not reported unknown, or estimate consulted: \(out))")
        }

        // JSON parity: same facts as the text line.
        out = ""
        _ = SyncTrayCLI.run(.offlineStatus(target: nil, json: true), env: partial)
        guard let data = out.data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let row = rows.first,
              row["mounted"] as? Bool == true,
              row["missingFiles"] as? Int == 6,
              row["ready"] as? Bool == false else {
            return report(name, slug, false, "(json output wrong: \(out))")
        }

        // A non-mount target is refused (Stream-only command), exit 1.
        var syncProfile = sampleProfile(id: UUID(), name: "Bisyncer", isEnabled: true)
        syncProfile.syncMode = .bisync
        var syncErr = ""
        let refused = fakeCLIEnvironment(readProfiles: { [syncProfile] }, stderr: { syncErr += $0 })
        guard SyncTrayCLI.run(.offlineStatus(target: "Bisyncer", json: false), env: refused) == 1,
              syncErr.contains("Stream") else {
            return report(name, slug, false, "(non-mount target not refused: \(syncErr))")
        }

        // An unknown target is refused too.
        var missErr = ""
        let missing = fakeCLIEnvironment(readProfiles: { [mount] }, stderr: { missErr += $0 })
        guard SyncTrayCLI.run(.offlineStatus(target: "nope", json: false), env: missing) == 1,
              missErr.contains("no profile matches") else {
            return report(name, slug, false, "(unknown target not refused: \(missErr))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-CLI5 — dispatch gate: bare tokens are subcommands, flags/no-args fall to the GUI

    /// Guards the real `dispatch` gate, not just the pure `execute` core: an
    /// unknown bare subcommand must return usage+non-zero, NEVER `nil` (which
    /// would launch the GUI and hang a terminal — the bug this test locks down).
    private static func testCLIDispatchGate() -> Bool {
        if SyncTrayCLI.dispatch(arguments: ["SyncTray"]) != nil {
            return report("AC-CLI5", "cli-dispatch-gate", false, "(no-args did not fall through to GUI)")
        }
        if SyncTrayCLI.dispatch(arguments: ["SyncTray", "--self-test"]) != nil {
            return report("AC-CLI5", "cli-dispatch-gate", false, "(--self-test did not fall through to GUI/self-test path)")
        }
        if SyncTrayCLI.dispatch(arguments: ["SyncTray", "-psn_0_12345"]) != nil {
            return report("AC-CLI5", "cli-dispatch-gate", false, "(macOS -psn_ GUI arg did not fall through)")
        }
        guard let bogus = SyncTrayCLI.dispatch(arguments: ["SyncTray", "bogus"]), bogus != 0 else {
            return report("AC-CLI5", "cli-dispatch-gate", false, "(unknown subcommand fell through to GUI instead of usage+non-zero)")
        }
        guard SyncTrayCLI.dispatch(arguments: ["SyncTray", "help"]) == 0 else {
            return report("AC-CLI5", "cli-dispatch-gate", false, "(help did not exit 0)")
        }
        guard SyncTrayCLI.dispatch(arguments: ["SyncTray", "--help"]) == 0 else {
            return report("AC-CLI5", "cli-dispatch-gate", false, "(--help did not exit 0)")
        }
        return report("AC-CLI5", "cli-dispatch-gate", true, "")
    }

    // MARK: - AC-CLI6 — write commands: create / enable / disable / delete / sync route to the right side effect

    /// Drives the mutating subcommands through `execute` with spied closures —
    /// asserting each triggers the SINGLE correct side effect: create persists +
    /// installs an enabled profile, an id collision refuses without writing,
    /// enable/disable route via the shared `reconcileAction` to install vs.
    /// uninstall, delete uninstalls + removes the file, and `sync` refuses a
    /// mount profile but runs the script for a sync profile. Also locks the
    /// bounded telemetry-verb mapping (never a raw arg).
    private static func testCLIWriteCommands() -> Bool {
        let id = UUID()
        let enabled = sampleProfile(id: id, name: "CLIWrite", isEnabled: true)
        guard let json = try? JSONEncoder().encode(enabled),
              let jsonStr = String(data: json, encoding: .utf8) else {
            return report("AC-CLI6", "cli-write-commands", false, "(could not encode sample profile)")
        }

        // create (stdin) → writes + installs an enabled+valid profile.
        var wrote = false, installed = false
        let createEnv = fakeCLIEnvironment(
            readProfiles: { [] },
            writeProfile: { _ in wrote = true; return true },
            installProfile: { _ in installed = true; return nil },
            readStdin: { jsonStr }
        )
        guard SyncTrayCLI.execute(["profile", "create", "-"], env: createEnv) == 0, wrote, installed else {
            return report("AC-CLI6", "cli-write-commands", false, "(create did not write+install, exit/wrote/installed=\(wrote)/\(installed))")
        }

        // create with a colliding id → refuses, no write.
        var wroteOnCollision = false
        let collideEnv = fakeCLIEnvironment(
            readProfiles: { [enabled] },
            writeProfile: { _ in wroteOnCollision = true; return true },
            readStdin: { jsonStr }
        )
        guard SyncTrayCLI.execute(["profile", "create", "-"], env: collideEnv) != 0, !wroteOnCollision else {
            return report("AC-CLI6", "cli-write-commands", false, "(create did not refuse a colliding id)")
        }

        // enable a disabled profile → reconcile .install → installProfile fires.
        let disabled = sampleProfile(id: UUID(), name: "ToEnable", isEnabled: false)
        var enableInstalled = false
        let enableEnv = fakeCLIEnvironment(
            readProfiles: { [disabled] },
            installProfile: { _ in enableInstalled = true; return nil },
            uninstallProfile: { _ in "should-not-be-called" }
        )
        guard SyncTrayCLI.execute(["profile", "enable", disabled.shortId], env: enableEnv) == 0, enableInstalled else {
            return report("AC-CLI6", "cli-write-commands", false, "(enable did not install)")
        }

        // disable an enabled profile → reconcile .uninstall → uninstallProfile fires.
        var disableUninstalled = false
        let disableEnv = fakeCLIEnvironment(
            readProfiles: { [enabled] },
            installProfile: { _ in "should-not-be-called" },
            uninstallProfile: { _ in disableUninstalled = true; return nil }
        )
        guard SyncTrayCLI.execute(["profile", "disable", enabled.shortId], env: disableEnv) == 0, disableUninstalled else {
            return report("AC-CLI6", "cli-write-commands", false, "(disable did not uninstall)")
        }

        // delete → uninstall + deleteProfileFile both fire.
        var delUninstalled = false, delRemoved = false
        let deleteEnv = fakeCLIEnvironment(
            readProfiles: { [enabled] },
            uninstallProfile: { _ in delUninstalled = true; return nil },
            deleteProfileFile: { _ in delRemoved = true }
        )
        guard SyncTrayCLI.execute(["profile", "delete", enabled.shortId], env: deleteEnv) == 0, delUninstalled, delRemoved else {
            return report("AC-CLI6", "cli-write-commands", false, "(delete did not uninstall+remove)")
        }

        // sync refuses a mount profile.
        var mount = sampleProfile(id: UUID(), name: "Streamer", isEnabled: true)
        mount.syncMode = .mount
        let mountSyncEnv = fakeCLIEnvironment(readProfiles: { [mount] })
        guard SyncTrayCLI.execute(["sync", mount.shortId], env: mountSyncEnv) != 0 else {
            return report("AC-CLI6", "cli-write-commands", false, "(sync did not refuse a mount profile)")
        }

        // sync runs the script for a sync profile (script + config present).
        var ranScript = false
        let syncEnv = fakeCLIEnvironment(
            readProfiles: { [enabled] },
            fileExists: { _ in true },
            runSyncScript: { _ in ranScript = true; return 0 }
        )
        guard SyncTrayCLI.execute(["sync", enabled.shortId], env: syncEnv) == 0, ranScript else {
            return report("AC-CLI6", "cli-write-commands", false, "(sync did not run the script)")
        }

        // Bounded telemetry verb — never a raw arg or profile name.
        let verbCases: [([String], String)] = [
            (["doctor"], "doctor"),
            (["profile", "create", "-"], "profile-create"),
            (["profile", "enable", "SECRET-NAME"], "profile-enable"),
            (["sync", "SECRET-NAME"], "sync"),
            (["totally-bogus"], "(other)"),
            (["profile", "frobnicate"], "(other)"),
        ]
        for (argv, expected) in verbCases where SyncTrayCLI.telemetryVerb(for: argv) != expected {
            return report("AC-CLI6", "cli-write-commands", false, "(telemetryVerb\(argv) != \(expected))")
        }

        return report("AC-CLI6", "cli-write-commands", true)
    }

    // MARK: - AC-CLI7 — lifecycle: mount/unmount/reinstall/install parse + side-effect routing

    /// Drives the agent-first lifecycle commands through parse + `execute` with
    /// spied closures: mount/unmount route to the mount/unmount closures and
    /// refuse a non-mount profile; reinstall does uninstall→install for an enabled
    /// profile and refuses a disabled one; install runs installProfile for an
    /// enabled profile and refuses a disabled one. Also locks their bounded
    /// telemetry verbs.
    private static func testCLILifecycleCommands() -> Bool {
        // Parse.
        guard case .success(.mount("s", 600)) = SyncTrayCLI.parse(["mount", "s"]),
              case .success(.unmount("s")) = SyncTrayCLI.parse(["unmount", "s"]),
              case .success(.reinstall("s")) = SyncTrayCLI.parse(["reinstall", "s"]),
              case .success(.install("s")) = SyncTrayCLI.parse(["install", "s"]) else {
            return report("AC-CLI7", "cli-lifecycle-commands", false, "(lifecycle commands did not parse)")
        }
        guard case .failure = SyncTrayCLI.parse(["mount"]) else {
            return report("AC-CLI7", "cli-lifecycle-commands", false, "(mount without a target did not fail to parse)")
        }

        var stream = sampleProfile(id: UUID(), name: "Streamer", isEnabled: true)
        stream.syncMode = .mount

        // mount → mountProfile closure fires for a mount profile.
        var mounted = false
        let mountEnv = fakeCLIEnvironment(readProfiles: { [stream] }, mountProfile: { _ in mounted = true; return nil },
                                           probeMount: { _ in MountProbe(mounted: mounted, processRunning: mounted, pendingUploads: 0) })
        guard SyncTrayCLI.execute(["mount", stream.shortId], env: mountEnv) == 0, mounted else {
            return report("AC-CLI7", "cli-lifecycle-commands", false, "(mount did not fire mountProfile)")
        }

        // mount → surfaces the closure's error as a non-zero exit.
        let mountFailEnv = fakeCLIEnvironment(readProfiles: { [stream] }, mountProfile: { _ in "launchctl could not start" })
        guard SyncTrayCLI.execute(["mount", stream.shortId], env: mountFailEnv) != 0 else {
            return report("AC-CLI7", "cli-lifecycle-commands", false, "(mount did not propagate a mount failure)")
        }

        // unmount → unmountProfile closure fires.
        var unmounted = false
        let unmountEnv = fakeCLIEnvironment(readProfiles: { [stream] }, unmountProfile: { _ in unmounted = true; return nil })
        guard SyncTrayCLI.execute(["unmount", stream.shortId], env: unmountEnv) == 0, unmounted else {
            return report("AC-CLI7", "cli-lifecycle-commands", false, "(unmount did not fire unmountProfile)")
        }

        // mount/unmount refuse a non-mount profile (no closure fires).
        let bisync = sampleProfile(id: UUID(), name: "Bisync", isEnabled: true)
        var mountFiredOnBisync = false
        let mountBisyncEnv = fakeCLIEnvironment(readProfiles: { [bisync] }, mountProfile: { _ in mountFiredOnBisync = true; return nil })
        guard SyncTrayCLI.execute(["mount", bisync.shortId], env: mountBisyncEnv) != 0, !mountFiredOnBisync else {
            return report("AC-CLI7", "cli-lifecycle-commands", false, "(mount did not refuse a non-mount profile)")
        }

        // reinstall (enabled) → uninstall THEN install both fire.
        var reUninstalled = false, reInstalled = false
        let reinstallEnv = fakeCLIEnvironment(
            readProfiles: { [bisync] },
            installProfile: { _ in reInstalled = true; return nil },
            uninstallProfile: { _ in reUninstalled = true; return nil }
        )
        guard SyncTrayCLI.execute(["reinstall", bisync.shortId], env: reinstallEnv) == 0, reUninstalled, reInstalled else {
            return report("AC-CLI7", "cli-lifecycle-commands", false, "(reinstall did not uninstall+install)")
        }

        // install (enabled) → installProfile fires, uninstall does NOT.
        var installFired = false
        let installEnv = fakeCLIEnvironment(
            readProfiles: { [bisync] },
            installProfile: { _ in installFired = true; return nil },
            uninstallProfile: { _ in "should-not-be-called" }
        )
        guard SyncTrayCLI.execute(["install", bisync.shortId], env: installEnv) == 0, installFired else {
            return report("AC-CLI7", "cli-lifecycle-commands", false, "(install did not run installProfile)")
        }

        // install/reinstall refuse a disabled profile (no install fires).
        let disabled = sampleProfile(id: UUID(), name: "Disabled", isEnabled: false)
        var disabledInstallFired = false
        let disabledEnv = fakeCLIEnvironment(
            readProfiles: { [disabled] },
            installProfile: { _ in disabledInstallFired = true; return nil }
        )
        guard SyncTrayCLI.execute(["install", disabled.shortId], env: disabledEnv) != 0,
              SyncTrayCLI.execute(["reinstall", disabled.shortId], env: disabledEnv) != 0,
              !disabledInstallFired else {
            return report("AC-CLI7", "cli-lifecycle-commands", false, "(install/reinstall did not refuse a disabled profile)")
        }

        // Bounded telemetry verbs.
        let verbCases: [([String], String)] = [
            (["mount", "SECRET"], "mount"),
            (["unmount", "SECRET"], "unmount"),
            (["reinstall", "SECRET"], "reinstall"),
            (["install", "SECRET"], "install"),
        ]
        for (argv, expected) in verbCases where SyncTrayCLI.telemetryVerb(for: argv) != expected {
            return report("AC-CLI7", "cli-lifecycle-commands", false, "(telemetryVerb\(argv) != \(expected))")
        }

        return report("AC-CLI7", "cli-lifecycle-commands", true)
    }

    // MARK: - AC-CLI8 — profile set: assignment matrix, reconcile routing, profile show round-trip

    /// Exercises the keystone `profile set` end to end: the pure
    /// `applyProfileAssignment` matrix (valid fields, invalid values, unknown key,
    /// the three excluded keys), then `execute` for the write + reconcile routing
    /// (a reinstall-triggering field on an enabled profile drives uninstall→install;
    /// an invalid value writes NOTHING), and finally `profile show` producing JSON
    /// that decodes back to the same profile.
    private static func testCLIProfileSetAndShow() -> Bool {
        // Parse: positional key/value pairs; odd count fails.
        guard case .success(.profileSet(target: "work", assignments: let a)) = SyncTrayCLI.parse(
            ["profile", "set", "work", "isMuted", "true", "downloadConnections", "4"]
        ), a == [ProfileAssignment(key: "isMuted", value: "true"), ProfileAssignment(key: "downloadConnections", value: "4")] else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(profile set did not parse into pairs)")
        }
        guard case .failure = SyncTrayCLI.parse(["profile", "set", "work", "isMuted"]) else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(odd pair count did not fail to parse)")
        }

        // applyProfileAssignment matrix.
        var p = sampleProfile(id: UUID(), name: "Base", isEnabled: true)
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "syncMode", value: "mount") == nil, p.syncMode == .mount else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(valid syncMode assignment failed)")
        }
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "mountBackend", value: "macfuse") == nil, p.mountBackend == .macfuse else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(valid mountBackend assignment failed)")
        }
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "downloadConnections", value: "8") == nil, p.downloadConnections == 8 else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(valid downloadConnections assignment failed)")
        }
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "isMuted", value: "yes") == nil, p.isMuted == true else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(valid bool assignment failed)")
        }
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "pinnedDirectories", value: "A, B ,C") == nil,
              p.pinnedDirectories == ["A", "B", "C"] else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(comma list assignment failed: \(p.pinnedDirectories))")
        }
        // Invalid values.
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "downloadConnections", value: "99") != nil else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(out-of-range downloadConnections was accepted)")
        }
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "syncMode", value: "bogus") != nil else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(invalid enum value was accepted)")
        }
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "name", value: "") != nil else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(empty required string was accepted)")
        }
        // Unknown + excluded keys.
        for badKey in ["totallyBogus", "id", "isEnabled", "fallbackRequiresCacheRebuild"] {
            guard SyncTrayCLI.applyProfileAssignment(&p, key: badKey, value: "x") != nil else {
                return report("AC-CLI8", "cli-profile-set-and-show", false, "(key \"\(badKey)\" was not rejected)")
            }
        }

        // execute: a reinstall-triggering field on an enabled profile → write + uninstall→install.
        let enabled = sampleProfile(id: UUID(), name: "Enabled", isEnabled: true)
        var written: SyncProfile?, reUninstalled = false, reInstalled = false
        let setEnv = fakeCLIEnvironment(
            readProfiles: { [enabled] },
            writeProfile: { written = $0; return true },
            installProfile: { _ in reInstalled = true; return nil },
            uninstallProfile: { _ in reUninstalled = true; return nil }
        )
        guard SyncTrayCLI.execute(["profile", "set", enabled.shortId, "syncIntervalMinutes", "42"], env: setEnv) == 0,
              written?.syncIntervalMinutes == 42, reUninstalled, reInstalled else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(profile set did not write + reinstall)")
        }

        // execute: an invalid value writes NOTHING and exits non-zero.
        var wroteOnInvalid = false
        let invalidEnv = fakeCLIEnvironment(readProfiles: { [enabled] }, writeProfile: { _ in wroteOnInvalid = true; return true })
        guard SyncTrayCLI.execute(["profile", "set", enabled.shortId, "syncMode", "bogus"], env: invalidEnv) != 0, !wroteOnInvalid else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(invalid profile set value still wrote the file)")
        }

        // profile show → JSON that decodes back to the same profile.
        var shown = ""
        let showEnv = fakeCLIEnvironment(readProfiles: { [enabled] }, stdout: { shown += $0 })
        guard SyncTrayCLI.execute(["profile", "show", enabled.shortId], env: showEnv) == 0,
              let data = shown.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(SyncProfile.self, from: data),
              decoded == enabled else {
            return report("AC-CLI8", "cli-profile-set-and-show", false, "(profile show JSON did not round-trip)")
        }

        return report("AC-CLI8", "cli-profile-set-and-show", true)
    }

    // MARK: - AC-CLI1 — arg parsing: unknown/absent → usage error; known commands route correctly

    private static func testCLIArgParsing() -> Bool {
        guard case .failure = SyncTrayCLI.parse([]) else {
            return report("AC-CLI1", "cli-arg-parsing", false, "(parse([]) did not fail)")
        }
        guard case .failure = SyncTrayCLI.parse(["bogus"]) else {
            return report("AC-CLI1", "cli-arg-parsing", false, "(parse([\"bogus\"]) did not fail)")
        }

        var stderrOutput = ""
        let execEnv = fakeCLIEnvironment(stderr: { stderrOutput += $0 })
        let exitCode = SyncTrayCLI.execute(["bogus"], env: execEnv)
        guard exitCode != 0 else {
            return report("AC-CLI1", "cli-arg-parsing", false, "(execute([\"bogus\"]) returned exit 0)")
        }
        guard !stderrOutput.isEmpty else {
            return report("AC-CLI1", "cli-arg-parsing", false, "(no usage message printed to stderr on parse failure)")
        }

        guard case .success(.doctor) = SyncTrayCLI.parse(["doctor"]) else {
            return report("AC-CLI1", "cli-arg-parsing", false, "(\"doctor\" did not parse to .doctor)")
        }
        guard case .success(.testRemote("work")) = SyncTrayCLI.parse(["test-remote", "work"]) else {
            return report("AC-CLI1", "cli-arg-parsing", false, "(\"test-remote work\" did not parse correctly)")
        }
        guard case .success(.logs(target: "work", follow: true)) = SyncTrayCLI.parse(["logs", "work", "--follow"]) else {
            return report("AC-CLI1", "cli-arg-parsing", false, "(\"logs work --follow\" did not parse correctly)")
        }
        guard case .success(.listRemotes) = SyncTrayCLI.parse(["listremotes"]) else {
            return report("AC-CLI1", "cli-arg-parsing", false, "(\"listremotes\" did not parse to .listRemotes)")
        }
        guard case .success(.profiles) = SyncTrayCLI.parse(["profiles"]) else {
            return report("AC-CLI1", "cli-arg-parsing", false, "(\"profiles\" did not parse to .profiles)")
        }

        var capturedArgs: [String] = []
        let listEnv = fakeCLIEnvironment(runRclone: { args, _ in
            capturedArgs = args
            return (0, "remote1:\nremote2:\n", "")
        })
        _ = SyncTrayCLI.run(.listRemotes, env: listEnv)
        guard capturedArgs == ["listremotes"] else {
            return report("AC-CLI1", "cli-arg-parsing", false, "(listremotes did not invoke rclone listremotes, got \(capturedArgs))")
        }

        return report("AC-CLI1", "cli-arg-parsing", true)
    }

    // MARK: - AC-CLI2 — doctor: correct DoctorCheck statuses + exit code derivation

    private static func testDoctorPureChecks() -> Bool {
        // rclone present + schema present + no profiles → no .fail check.
        let healthyEnv = fakeCLIEnvironment(
            runRclone: { args, _ in args.first == "version" ? (0, "rclone v1.66.0", "") : (0, "", "") },
            readProfiles: { [] },
            schemaFilesPresent: { true }
        )
        let healthyChecks = SyncTrayCLI.doctorChecks(env: healthyEnv)
        guard !healthyChecks.contains(where: { $0.status == .fail }) else {
            return report("AC-CLI2", "doctor-pure-checks", false, "(healthy env produced a .fail check: \(healthyChecks))")
        }
        guard healthyChecks.contains(where: { $0.name == "rclone" && $0.status == .ok }) else {
            return report("AC-CLI2", "doctor-pure-checks", false, "(rclone check not .ok in healthy env)")
        }

        // rclone absent → .fail, exit non-zero.
        let noRcloneEnv = fakeCLIEnvironment(runRclone: { _, _ in (127, "", "not found") })
        let noRcloneChecks = SyncTrayCLI.doctorChecks(env: noRcloneEnv)
        guard noRcloneChecks.contains(where: { $0.name == "rclone" && $0.status == .fail }) else {
            return report("AC-CLI2", "doctor-pure-checks", false, "(rclone-absent env did not produce a .fail rclone check)")
        }
        guard SyncTrayCLI.run(.doctor, env: noRcloneEnv) != 0 else {
            return report("AC-CLI2", "doctor-pure-checks", false, "(rclone-absent doctor run did not exit non-zero)")
        }

        // schema missing → .warn only, exit still 0.
        let noSchemaEnv = fakeCLIEnvironment(
            runRclone: { args, _ in args.first == "version" ? (0, "rclone v1.66.0", "") : (0, "", "") },
            schemaFilesPresent: { false }
        )
        let noSchemaChecks = SyncTrayCLI.doctorChecks(env: noSchemaEnv)
        guard noSchemaChecks.contains(where: { $0.name == "config schemas" && $0.status == .warn }) else {
            return report("AC-CLI2", "doctor-pure-checks", false, "(schema-missing env did not produce a .warn schema check)")
        }
        guard SyncTrayCLI.run(.doctor, env: noSchemaEnv) == 0 else {
            return report("AC-CLI2", "doctor-pure-checks", false, "(schema-missing (warn-only) doctor run should still exit 0)")
        }

        // Per-profile: derived config missing → .fail, exit non-zero.
        let profile = sampleProfile(isEnabled: false)
        let missingConfigEnv = fakeCLIEnvironment(
            runRclone: { args, _ in args.first == "version" ? (0, "rclone v1.66.0", "") : (0, "", "") },
            readProfiles: { [profile] },
            fileExists: { _ in false },
            schemaFilesPresent: { true }
        )
        let missingConfigChecks = SyncTrayCLI.doctorChecks(env: missingConfigEnv)
        guard missingConfigChecks.contains(where: { $0.status == .fail && $0.detail.contains("derived config missing") }) else {
            return report("AC-CLI2", "doctor-pure-checks", false, "(missing derived config did not produce a .fail check)")
        }
        guard SyncTrayCLI.run(.doctor, env: missingConfigEnv) != 0 else {
            return report("AC-CLI2", "doctor-pure-checks", false, "(missing-derived-config doctor run did not exit non-zero)")
        }

        // Derived config present → no .fail for that profile.
        let presentConfigEnv = fakeCLIEnvironment(
            runRclone: { args, _ in args.first == "version" ? (0, "rclone v1.66.0", "") : (0, "", "") },
            readProfiles: { [profile] },
            fileExists: { path in path == profile.configPath },
            schemaFilesPresent: { true }
        )
        let presentConfigChecks = SyncTrayCLI.doctorChecks(env: presentConfigEnv)
        guard !presentConfigChecks.contains(where: { $0.status == .fail }) else {
            return report(
                "AC-CLI2", "doctor-pure-checks", false,
                "(present-config env unexpectedly produced a .fail check: \(presentConfigChecks))")
        }

        // Stale lock present → .warn only, exit still 0.
        let staleLockEnv = fakeCLIEnvironment(
            runRclone: { args, _ in args.first == "version" ? (0, "rclone v1.66.0", "") : (0, "", "") },
            readProfiles: { [profile] },
            fileExists: { path in path == profile.configPath || path == profile.lockFilePath },
            schemaFilesPresent: { true }
        )
        let staleLockChecks = SyncTrayCLI.doctorChecks(env: staleLockEnv)
        guard staleLockChecks.contains(where: { $0.status == .warn && $0.detail.contains("stale lock") }) else {
            return report("AC-CLI2", "doctor-pure-checks", false, "(stale lock did not produce a .warn check)")
        }
        guard SyncTrayCLI.run(.doctor, env: staleLockEnv) == 0 else {
            return report("AC-CLI2", "doctor-pure-checks", false, "(stale-lock-only (warn) doctor run should still exit 0)")
        }

        return report("AC-CLI2", "doctor-pure-checks", true)
    }

    // MARK: - AC-CLI3 — resolution precedence + unmatched error + profiles output

    private static func testCLIResolveAndList() -> Bool {
        let workProfile = sampleProfile(id: UUID(), name: "Work", isEnabled: true)
        let personalProfile = sampleProfile(id: UUID(), name: "Personal", isEnabled: false)
        let all = [workProfile, personalProfile]

        guard SyncTrayCLI.resolveProfile(workProfile.shortId, in: all)?.id == workProfile.id else {
            return report("AC-CLI3", "cli-resolve-and-list", false, "(shortId resolution failed)")
        }
        guard SyncTrayCLI.resolveProfile("WORK", in: all)?.id == workProfile.id else {
            return report("AC-CLI3", "cli-resolve-and-list", false, "(case-insensitive name resolution failed)")
        }
        guard SyncTrayCLI.resolveProfile("nope", in: all) == nil else {
            return report("AC-CLI3", "cli-resolve-and-list", false, "(unmatched target unexpectedly resolved)")
        }

        var stderrOutput = ""
        let unmatchedEnv = fakeCLIEnvironment(readProfiles: { all }, stderr: { stderrOutput += $0 })
        let exitCode = SyncTrayCLI.run(.testRemote("nope"), env: unmatchedEnv)
        guard exitCode != 0, stderrOutput.contains("no profile matches"), stderrOutput.contains("nope") else {
            return report(
                "AC-CLI3", "cli-resolve-and-list", false,
                "(unmatched test-remote target did not exit non-zero with a greppable error)")
        }

        var stdoutOutput = ""
        let profilesEnv = fakeCLIEnvironment(readProfiles: { all }, stdout: { stdoutOutput += $0 })
        _ = SyncTrayCLI.run(.profiles, env: profilesEnv)
        for expected in [workProfile.name, workProfile.shortId, workProfile.syncMode.rawValue, "enabled=true", workProfile.rcloneRemote] {
            guard stdoutOutput.contains(expected) else {
                return report("AC-CLI3", "cli-resolve-and-list", false, "(profiles output missing \"\(expected)\")")
            }
        }

        return report("AC-CLI3", "cli-resolve-and-list", true)
    }

    // MARK: - AC-CLI4 — shim install: writes exec shim, idempotent, never clobbers a foreign file

    private static func testShimInstallIdempotentNonClobber() -> Bool {
        let binDir = "\(selfTestRoot)/ac-cli4-bin"
        try? FileManager.default.removeItem(atPath: binDir)
        let shimPath = "\(binDir)/synctray"

        guard CLIShimInstaller.install(executablePath: "/tmp/fake-synctray-binary", shimPath: shimPath) else {
            return report("AC-CLI4", "shim-install-idempotent-nonclobber", false, "(install failed on an absent shim path)")
        }
        guard let contents = try? String(contentsOfFile: shimPath, encoding: .utf8),
              contents.contains("exec '/tmp/fake-synctray-binary' \"$@\"") else {
            return report("AC-CLI4", "shim-install-idempotent-nonclobber", false, "(shim content missing exec line)")
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: shimPath),
              let perms = attrs[.posixPermissions] as? NSNumber, perms.uint16Value & 0o111 != 0 else {
            return report("AC-CLI4", "shim-install-idempotent-nonclobber", false, "(shim not executable)")
        }

        guard CLIShimInstaller.install(executablePath: "/tmp/fake-synctray-binary-v2", shimPath: shimPath) else {
            return report("AC-CLI4", "shim-install-idempotent-nonclobber", false, "(re-install over our own shim failed)")
        }
        guard let refreshed = try? String(contentsOfFile: shimPath, encoding: .utf8),
              refreshed.contains("/tmp/fake-synctray-binary-v2") else {
            return report("AC-CLI4", "shim-install-idempotent-nonclobber", false, "(re-install did not refresh the exec path)")
        }

        let foreignPath = "\(binDir)/foreign-synctray"
        let foreignContent = "#!/bin/sh\necho not ours\n"
        try? foreignContent.write(toFile: foreignPath, atomically: true, encoding: .utf8)
        guard CLIShimInstaller.install(executablePath: "/tmp/should-not-appear", shimPath: foreignPath) == false else {
            return report("AC-CLI4", "shim-install-idempotent-nonclobber", false, "(install returned true over a foreign file)")
        }
        guard let foreignAfter = try? String(contentsOfFile: foreignPath, encoding: .utf8), foreignAfter == foreignContent else {
            return report("AC-CLI4", "shim-install-idempotent-nonclobber", false, "(foreign file was modified)")
        }

        return report("AC-CLI4", "shim-install-idempotent-nonclobber", true)
    }

    // MARK: - Cache-directory migration fixtures

    /// Thrown by `FakeCacheFS.copyFile`/`copyFileDataOnly` when the
    /// destination's parent directory hasn't been created yet — this is
    /// deliberately a HARD requirement, not an auto-created convenience,
    /// because `FileManager.copyItem`/`data.write(to:)` on the real
    /// filesystem behave exactly this way (neither creates intermediate
    /// directories). An earlier version of this fake auto-inserted the
    /// parent into `directories` as a copy side effect, which masked a real
    /// production bug — `moveFile` copying into a destination root that was
    /// never created (finding 1) — because the fake "succeeded" regardless
    /// of whether production had done the creation. See AC-CM11.
    private enum FakeCacheFSError: Error { case missingParentDirectory }

    /// Inert fake filesystem for driving `CacheMigrationEngine` without any
    /// real I/O: a `[String: Int64]` path→size map that only records calls.
    /// NEVER re-implements copy/verify/delete ordering — that is the engine's
    /// job, and a fake that re-encodes it could only confirm itself
    /// (`global::aw-lessons::mock-that-reimplements-the-thing-under-test`,
    /// seen 7×, structural).
    private final class FakeCacheFS {
        var files: [String: Int64] = [:]        // path -> size (doubles as "exists")
        var directories: Set<String> = []
        var removedPaths: [String] = []
        var copiedPaths: [(String, String)] = []
        var movedPaths: [(String, String)] = []
        var volumeOf: [String: String] = [:]     // path prefix -> volume id ("default-volume" if unset)
        var availableCapacityBytes: Int64 = Int64.max
        var writeMismatchAt: Set<String> = []    // dest paths whose copy lands at the WRONG size
        /// Copy TARGET paths whose copy silently produces no file at all —
        /// the "the copy no-op'd" half of the both-sizes-missing footgun
        /// AC-CM12 drives through `rollback` (finding 4). Distinct from
        /// `writeMismatchAt`, which writes a file at the WRONG size.
        var copyProducesNothingAt: Set<String> = []
        /// Path -> how many more `fileSize` calls succeed before it starts
        /// returning `nil` — simulates a file that EXISTS but cannot be
        /// stat'd, which no combination of `files`/`directories` can express
        /// (both derive from the same map). AC-CM12 needs it to make
        /// `rollback`'s destination stat fail while the forward move's own
        /// stats still succeed. A test that sets a budget should assert it
        /// reached 0, so a refactor changing the call count fails loudly
        /// instead of silently skipping the scenario.
        var statBudget: [String: Int] = [:]
        /// Every root `removeEmptyDirectories` was called with, in call
        /// order — records the argument so a test can assert BOTH the
        /// scope (per-`vfs`/`vfsMeta` subtree, never the bare cache root)
        /// and the ordering (only after a confirmed-complete move) of the
        /// prune step (finding 10). The original fake discarded the
        /// argument entirely (`{ _ in }`), so no assertion could ever have
        /// caught either regression.
        var removeEmptyDirectoriesCalls: [String] = []

        func system() -> CacheMigrationFileSystem {
            CacheMigrationFileSystem(
                directoryExists: { [weak self] path in self?.directories.contains(path) ?? false },
                fileExists: { [weak self] path in self?.files[path] != nil },
                enumerateFiles: { [weak self] root in
                    guard let self else { return [] }
                    let prefix = root + "/"
                    // Sorted: `files` is a Dictionary, so an unsorted map
                    // would hand the engine a nondeterministic file ORDER and
                    // any test that depends on which file fails first would
                    // flake.
                    return self.files
                        .filter { $0.key.hasPrefix(prefix) }
                        .sorted { $0.key < $1.key }
                        .map { (relativePath: String($0.key.dropFirst(prefix.count)), size: $0.value) }
                },
                fileSize: { [weak self] path in
                    guard let self else { return nil }
                    if let remaining = self.statBudget[path] {
                        guard remaining > 0 else { return nil }
                        self.statBudget[path] = remaining - 1
                    }
                    return self.files[path]
                },
                createDirectory: { [weak self] path in
                    self?.directories.insert(path)
                },
                copyFile: { [weak self] from, to in
                    guard let self else { return }
                    let parent = (to as NSString).deletingLastPathComponent
                    guard self.directories.contains(parent) else {
                        throw FakeCacheFSError.missingParentDirectory
                    }
                    self.copiedPaths.append((from, to))
                    // A copy that throws nothing but writes nothing — the
                    // scenario `rollback`'s `guard let` has to fail closed on.
                    guard !self.copyProducesNothingAt.contains(to) else { return }
                    let sourceSize = self.files[from] ?? 0
                    self.files[to] = self.writeMismatchAt.contains(to) ? sourceSize + 1 : sourceSize
                },
                copyFileDataOnly: { [weak self] from, to in
                    guard let self else { return }
                    let parent = (to as NSString).deletingLastPathComponent
                    guard self.directories.contains(parent) else {
                        throw FakeCacheFSError.missingParentDirectory
                    }
                    self.copiedPaths.append((from, to))
                    self.files[to] = self.files[from] ?? 0
                },
                moveItem: { [weak self] from, to in
                    guard let self else { return }
                    self.movedPaths.append((from, to))
                    let prefix = from + "/"
                    let toMove = self.files.filter { $0.key == from || $0.key.hasPrefix(prefix) }
                    for (path, size) in toMove {
                        let suffix = String(path.dropFirst(from.count))
                        self.files[to + suffix] = size
                        self.files.removeValue(forKey: path)
                    }
                    self.directories.remove(from)
                    self.directories.insert(to)
                },
                removeItem: { [weak self] path in
                    self?.removedPaths.append(path)
                    self?.files.removeValue(forKey: path)
                },
                removeEmptyDirectories: { [weak self] path in
                    self?.removeEmptyDirectoriesCalls.append(path)
                },
                volumeIdentifier: { [weak self] path in
                    guard let self else { return nil }
                    for (prefix, id) in self.volumeOf where path.hasPrefix(prefix) {
                        return id
                    }
                    return "default-volume"
                },
                availableCapacity: { [weak self] _ in self?.availableCapacityBytes }
            )
        }
    }

    /// Builds an inert `CacheMigrationFileSystem` plus its call-recording
    /// handle — mirrors `fakeCLIEnvironment`'s "spy closures, dumb state" style.
    private static func fakeCacheMigrationFileSystem() -> (fs: CacheMigrationFileSystem, recorder: FakeCacheFS) {
        let recorder = FakeCacheFS()
        return (recorder.system(), recorder)
    }

    /// Reads a source file elsewhere in the SyncTray target, addressed
    /// relative to the `SyncTray/` directory root (e.g.
    /// `"Views/Settings/ProfileDetailView.swift"`). Generalizes the
    /// `#filePath` sibling-source-read technique AC-C5 established (which
    /// only reached same-directory siblings) so the review-fix assertions
    /// below can verify call sites this host has no compiler to check any
    /// other way — SwiftUI view state and MainActor orchestration aren't
    /// reachable through the `CacheMigrationFileSystem` injection seam the
    /// rest of this suite drives.
    private static func readSourceFile(_ relativePathFromSyncTrayRoot: String) -> String? {
        let selfTestFile = URL(fileURLWithPath: #filePath)
        // ConfigSelfTest.swift lives at SyncTray/Services/ConfigSelfTest.swift.
        let syncTrayRoot = selfTestFile.deletingLastPathComponent().deletingLastPathComponent()
        let target = syncTrayRoot.appendingPathComponent(relativePathFromSyncTrayRoot).path
        return try? String(contentsOfFile: target, encoding: .utf8)
    }

    /// Extracts a function/method body by scanning forward from the first
    /// line containing `marker` to the next line that is EXACTLY a
    /// 4-space-indented closing brace (`    }`) — the same range
    /// `checks.yaml` extracts via `awk '/marker/,/^    \}$/'`, reimplemented
    /// here in Swift so a self-test assertion can search the SAME bounded
    /// text a `checks.yaml` grep would. Only valid for a method at ONE
    /// level of nesting (a type's direct member) — every call site below is.
    private static func extractFunctionBody(startingAt marker: String, in source: String) -> String? {
        let lines = source.components(separatedBy: "\n")
        guard let startIdx = lines.firstIndex(where: { $0.contains(marker) }) else { return nil }
        var result: [String] = []
        for line in lines[startIdx...] {
            result.append(line)
            if line == "    }", result.count > 1 { break }
        }
        return result.joined(separator: "\n")
    }

    // MARK: - AC-CK1 — the cache key is the primary remote name again

    /// The retired "Share the cache across remotes" feature is gone: the VFS cache is
    /// keyed by the primary remote name exactly as 0.80.0 did, and a `.profile.json`
    /// still carrying its old keys decodes fine (they're simply ignored) and no longer
    /// round-trips them on the next write.
    private static func testCacheKeyPrimary() -> Bool {
        var profile = SyncProfile(
            name: "Stream", rcloneRemote: "synology:", remotePath: "Kaiju/KAIJU",
            localSyncPath: "/Volumes/SeagateHD/KaijuNew", syncMode: .mount
        )
        guard VFSCacheService.cacheRelativePath(for: profile) == "synology/Kaiju/KAIJU" else {
            return report("AC-CK1", "cache-key-primary", false,
                          "(key \(VFSCacheService.cacheRelativePath(for: profile)) != synology/Kaiju/KAIJU)")
        }

        // A profile file carrying the retired keys must still decode (unknown keys are
        // simply skipped by Codable), and the re-encoded JSON must drop them.
        let legacyJSON: [String: Any] = [
            "id": profile.id.uuidString, "name": profile.name,
            "rcloneRemote": profile.rcloneRemote, "remotePath": profile.remotePath,
            "localSyncPath": profile.localSyncPath, "syncMode": "mount",
            "stableCacheIdentity": true, "cacheIdentity": "synology", "offlineAccessEnabled": true,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: legacyJSON),
              let decoded = try? JSONDecoder().decode(SyncProfile.self, from: data) else {
            return report("AC-CK1", "cache-key-primary", false, "(profile carrying legacy keys failed to decode)")
        }
        profile = decoded
        guard let reEncoded = try? JSONEncoder().encode(profile),
              let reEncodedString = String(data: reEncoded, encoding: .utf8) else {
            return report("AC-CK1", "cache-key-primary", false, "(re-encode failed)")
        }
        for key in ["stableCacheIdentity", "cacheIdentity", "offlineAccessEnabled"] where reEncodedString.contains(key) {
            return report("AC-CK1", "cache-key-primary", false, "(re-encoded JSON still contains \(key))")
        }

        // The retired migration slot is a documented no-op — it must not throw and must
        // not touch UserDefaults.
        let suiteName = "synctray-selftest-ck1-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        do {
            try MigrationV4Retired().migrateUserDefaults(defaults)
        } catch {
            return report("AC-CK1", "cache-key-primary", false, "(MigrationV4Retired threw: \(error))")
        }

        return report("AC-CK1", "cache-key-primary", true)
    }

    /// A mount-mode profile with deterministic remote/key fields, for the
    /// cache-migration tests below. The cache key is always the primary remote name
    /// (colon stripped) + remotePath — see `VFSCacheService.cacheRelativePath`.
    private static func mountProfile(
        id: UUID = UUID(),
        name: String = "Stream",
        remotePath: String,
        vfsCachePath: String
    ) -> SyncProfile {
        var profile = sampleProfile(id: id, name: name)
        profile.syncMode = .mount
        profile.rcloneRemote = "synology:"
        profile.remotePath = remotePath
        profile.vfsCachePath = vfsCachePath
        return profile
    }

    // MARK: - Mount-branch script dry-run harness
    //
    // `SyncSetupService.generateSyncScript()` renders the ONE shared shell script every
    // mount-mode profile runs under launchd. This process cannot read a real NFS/FUSE mount
    // (TCC denies it — see CLAUDE.md's Testing section), so these self-tests never mount
    // anything: they render the script to a temp file, run it for real up through
    // consolidation + mode selection + (for Cache Only) config/exclude generation, then hit
    // the `SYNCTRAY_DRY_RUN=1` seam, which prints the resolved mode/command and exits before
    // ever calling `eval` on the rclone command. Everything the script touches — cache dirs,
    // mount point, config file, `RCLONE_CONFIG` — is an isolated temp fixture.

    private static func mountFixtureProfile(
        localPath: String,
        cachePath: String,
        rcloneRemote: String = "synology:",
        remotePath: String = "Kaiju/KAIJU",
        fallbackRemote: String = "",
        streamCacheOnly: Bool = false
    ) -> SyncProfile {
        var profile = sampleProfile(name: "MountFixture")
        profile.syncMode = .mount
        profile.rcloneRemote = rcloneRemote
        profile.remotePath = remotePath
        profile.localSyncPath = localPath
        profile.vfsCachePath = cachePath
        profile.fallbackRemote = fallbackRemote
        profile.streamCacheOnly = streamCacheOnly
        return profile
    }

    private struct DryRunResult {
        let mode: String?
        let cmd: String?
        let envOverrides: Int?
        let output: String
        let exitCode: Int32
        let scriptPath: String
        /// Contents of the real `~/.local/log/synctray-sync-{shortId}.log` the dry run wrote
        /// to, captured BEFORE `dryRunMountScript`'s own cleanup deletes it — the log carries
        /// runtime decisions (e.g. "using fallback: X") that never surface in `cmd` for a
        /// mode (like Cache Only) whose rendered command doesn't reference the remote name.
        let log: String
        /// True when the script exported an RC password (`SYNCTRAY_DRY_RUN_RC_AUTH=set`).
        var rcAuth = false
        /// Mode bits of the RC credential file, captured before cleanup deletes it.
        var rcAuthFileMode: Int?
        /// The app's RC `Authorization` header for this port, captured before cleanup.
        var rcAuthHeader: String?
        /// The command's argv, one element per `SYNCTRAY_DRY_RUN_ARG=` line — exactly what
        /// rclone receives from the script's `"${RCLONE_CMD[@]}"` expansion.
        var args: [String] = []
    }

    /// Render the shared script + this profile's derived config into a fresh temp dir, then
    /// run it (`bash script.sh config.json`) with `SYNCTRAY_DRY_RUN=1` and an isolated
    /// `RCLONE_CONFIG`. Blocks up to `timeout` seconds; force-terminates and returns whatever
    /// was captured if the script somehow overruns (it never should — the first reachability
    /// probe is wall-clock-capped at 17s and each of its two retries at 7s plus
    /// `probeRetryDelay`). `whileRunning` fires once the script has started, for fixtures
    /// that change the world mid-run.
    /// - Parameters:
    ///   - dryRun: when `true` (default), sets `SYNCTRAY_DRY_RUN=1` so the script renders the
    ///     resolved mode/command and exits BEFORE ever calling rclone — the default, since
    ///     this process can't read a real mount. `false` lets the script run for real; only
    ///     meaningful for a sync/bisync profile against a reachable local-filesystem-backed
    ///     remote (e.g. an `alias` remote), never for mount mode.
    ///   - configOverrides: key/value pairs merged into the generated profile config JSON
    ///     before it's written — e.g. pointing `filterPath` at a temp fixture file instead of
    ///     the profile's real (production) filter path.
    private static func dryRunMountScript(
        profile: SyncProfile,
        rcloneConfig: String,
        timeout: TimeInterval = 30,
        probeRetryDelay: String = "0",
        dryRun: Bool = true,
        configOverrides: [String: Any]? = nil,
        whileRunning: ((_ rcloneConfPath: String) -> Void)? = nil
    ) -> DryRunResult {
        // `profile.logPath` is `~/.local/log/synctray-sync-{shortId}.log` — NOT
        // sandboxed under any temp dir (real per-profile paths are all under the
        // user's real home, by production design), so the dry-run script's real
        // writes to it must be cleaned up here, the single place every dry-run
        // test funnels through, rather than duplicated per call site.
        defer { try? FileManager.default.removeItem(atPath: profile.logPath) }
        // A streaming dry run generates the RC credential under the real
        // ~/.local/state (production path). Remove it afterwards — but only if this run
        // created it, so a real profile that happens to share the port keeps its secret.
        let rcAuthPath = SyncProfile.rcAuthPath(port: profile.rcPort)
        let rcAuthPreexisted = FileManager.default.fileExists(atPath: rcAuthPath)
        defer { if !rcAuthPreexisted { try? FileManager.default.removeItem(atPath: rcAuthPath) } }
        let dir = "\(selfTestRoot)/mountscript-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // In production, `SyncSetupService.install(profile:)` always creates
        // `~/.local/log` before the generated script ever runs. This harness skips
        // `install()` and invokes the script directly, so on a machine that has never
        // installed a SyncTray profile (a clean CI runner, notably) that directory
        // doesn't exist yet and the script's very first `>> "$LOG_FILE"` write fails
        // with "No such file or directory" — masked on a dev machine where some
        // earlier real install already created it. Recreate that one invariant here.
        try? FileManager.default.createDirectory(
            atPath: (profile.logPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true)

        let scriptPath = "\(dir)/script.sh"
        try? SyncSetupService.shared.generateSyncScript().write(
            toFile: scriptPath, atomically: true, encoding: .utf8)
        let configPath = "\(dir)/config.json"
        if let baseData = SyncSetupService.shared.generateProfileConfig(for: profile).data(using: .utf8),
           var configDict = (try? JSONSerialization.jsonObject(with: baseData)) as? [String: Any] {
            configDict["scheduleStatePath"] = "\(dir)/schedule.json"
            for (key, value) in configOverrides ?? [:] { configDict[key] = value }
            if let mergedData = try? JSONSerialization.data(withJSONObject: configDict, options: [.prettyPrinted, .sortedKeys]) {
                try? mergedData.write(to: URL(fileURLWithPath: configPath))
            }
        } else {
            try? SyncSetupService.shared.generateProfileConfig(for: profile).write(
                toFile: configPath, atomically: true, encoding: .utf8)
        }
        let rcloneConfPath = "\(dir)/rclone.conf"
        try? rcloneConfig.write(toFile: rcloneConfPath, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [scriptPath, configPath]
        var env = ProcessInfo.processInfo.environment
        if dryRun { env["SYNCTRAY_DRY_RUN"] = "1" }
        env["RCLONE_CONFIG"] = rcloneConfPath
        // The mount branch retries an unreachable primary twice before settling on Cache
        // Only (offline); most fixtures are unreachable ON PURPOSE, so don't pay the
        // production ~5s gap per retry on every one of them.
        env["SYNCTRAY_PROBE_RETRY_DELAY"] = probeRetryDelay
        proc.environment = env
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do { try proc.run() } catch {
            return DryRunResult(
                mode: nil, cmd: nil, envOverrides: nil, output: "failed to launch: \(error)",
                exitCode: -1, scriptPath: scriptPath, log: "")
        }
        whileRunning?(rcloneConfPath)
        let deadline = Date().addingTimeInterval(timeout)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if proc.isRunning { proc.terminate() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""

        var mode: String?, cmd: String?, envOverrides: Int?, args: [String] = [], rcAuth = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("SYNCTRAY_DRY_RUN_MODE=") {
                mode = String(line.dropFirst("SYNCTRAY_DRY_RUN_MODE=".count))
            } else if line.hasPrefix("SYNCTRAY_DRY_RUN_CMD=") {
                cmd = String(line.dropFirst("SYNCTRAY_DRY_RUN_CMD=".count))
            } else if line == "SYNCTRAY_DRY_RUN_RC_AUTH=set" {
                rcAuth = true
            } else if line.hasPrefix("SYNCTRAY_DRY_RUN_ARG=") {
                args.append(String(line.dropFirst("SYNCTRAY_DRY_RUN_ARG=".count)))
            } else if line.hasPrefix("SYNCTRAY_DRY_RUN_ENV_OVERRIDES=") {
                envOverrides = Int(line.dropFirst("SYNCTRAY_DRY_RUN_ENV_OVERRIDES=".count))
            }
        }
        let logContent = (try? String(contentsOfFile: profile.logPath, encoding: .utf8)) ?? ""
        return DryRunResult(
            mode: mode, cmd: cmd, envOverrides: envOverrides, output: output,
            exitCode: proc.terminationStatus, scriptPath: scriptPath, log: logContent, rcAuth: rcAuth,
            rcAuthFileMode: (try? FileManager.default.attributesOfItem(atPath: rcAuthPath))?[.posixPermissions] as? Int,
            rcAuthHeader: VFSCacheService.rcAuthorizationHeader(port: profile.rcPort),
            args: args)
    }

    /// A minimal rclone config defining `name` as an `alias` remote rooted at `path` — the
    /// reachability probe (`lsjson --stat name:<remotePath>`) resolves deterministically and
    /// near-instantly under `path`,
    /// regardless of the test process's cwd (unlike a bare `local` remote with no `root`,
    /// which resolves relative to cwd — see the investigation this harness's design notes
    /// came from). Used for every "primary reachable" dry-run fixture.
    private static func aliasRcloneConfig(name: String, path: String) -> String {
        "[\(name)]\ntype = alias\nremote = \(path)\n"
    }

    // MARK: - AC-MM1 — mount mode token parsing + display names

    private static func testMountModeParse() -> Bool {
        guard MountMode.parse("streaming") == .streaming,
              MountMode.parse("cache-only-manual") == .cacheOnlyManual,
              MountMode.parse("cache-only-pending") == .cacheOnlyPending,
              MountMode.parse("cache-only-offline") == .cacheOnlyOffline,
              MountMode.parse("  streaming\n") == .streaming,
              MountMode.parse("bogus-token") == nil,
              MountMode.parse("") == nil
        else {
            return report("AC-MM1", "mount-mode-parse", false, "(token parse/reject mismatch)")
        }
        guard MountMode.streaming.displayName == "Streaming",
              MountMode.cacheOnlyManual.displayName == "Cache only (manual)",
              MountMode.cacheOnlyPending.displayName == "Cache only (uploads pending, automatic)",
              MountMode.cacheOnlyOffline.displayName == "Cache only (offline, automatic)"
        else {
            return report("AC-MM1", "mount-mode-parse", false, "(display name mismatch)")
        }
        guard !MountMode.streaming.isCacheOnly, MountMode.cacheOnlyManual.isCacheOnly,
              MountMode.cacheOnlyPending.isCacheOnly, MountMode.cacheOnlyOffline.isCacheOnly,
              !MountMode.cacheOnlyManual.isAutomatic, MountMode.cacheOnlyPending.isAutomatic,
              MountMode.cacheOnlyOffline.isAutomatic
        else {
            return report("AC-MM1", "mount-mode-parse", false, "(isCacheOnly/isAutomatic mismatch)")
        }
        return report("AC-MM1", "mount-mode-parse", true)
    }

    // MARK: - AC-WV1 — warm-progress compact summary (menu bar / status card)

    private static func testWarmMenuBarSummary() -> Bool {
        // Preparing → fixed copy.
        var p = WarmProgress()
        guard p.menuBarSummary == "Preparing offline cache…" else {
            return report("AC-WV1", "warm-menu-summary", false, "(preparing copy)")
        }
        // Downloading with a known total → "Caching offline — <done> / <total>".
        p.phase = .downloading
        p.bytesDone = 103 * 1_000_000_000
        p.bytesTotal = 180 * 1_000_000_000
        guard let known = p.menuBarSummary,
              known.hasPrefix("Caching offline — "), known.contains(" / ") else {
            return report("AC-WV1", "warm-menu-summary", false, "(downloading known-total shape)")
        }
        // Downloading with an unknown total → amount done, no " / ".
        p.bytesTotal = 0
        guard let unknown = p.menuBarSummary,
              unknown.hasPrefix("Caching offline — "), !unknown.contains(" / ") else {
            return report("AC-WV1", "warm-menu-summary", false, "(downloading unknown-total shape)")
        }
        // Backing off (bad link) → a distinct "paused (slow link)" summary, not a byte figure.
        p.bytesTotal = 180 * 1_000_000_000
        p.backingOff = true
        guard p.menuBarSummary == "Caching offline — paused (slow link)" else {
            return report("AC-WV1", "warm-menu-summary", false, "(backing-off copy)")
        }
        p.backingOff = false
        // Completed / failed → nil, so a caller renders it only while a run is live.
        p.phase = .completed
        guard p.menuBarSummary == nil else {
            return report("AC-WV1", "warm-menu-summary", false, "(completed should be nil)")
        }
        p.phase = .failed("x")
        guard p.menuBarSummary == nil else {
            return report("AC-WV1", "warm-menu-summary", false, "(failed should be nil)")
        }
        return report("AC-WV1", "warm-menu-summary", true)
    }

    // MARK: - AC-WV2 — warm auto-pause reader detection

    private static func testWarmAutoPauseReaders() -> Bool {
        // `lsof -F pc` emits a p<pid> line then a c<command> line per open file.
        let reaper = "p1\ncReaper\np2\ncReaper\n"
        let daemonsOnly = "p1\ncFinder\np2\ncmds_stores\np3\ncmdworker_shared\np4\ncQuickLookUIService\n"
        let warmerOnly = "p1\ncSyncTray\n"
        let mixed = "p1\ncSyncTray\np2\ncReaper\np3\ncFinder\n"

        // A real app reading the mount → interactive reader present → pause.
        guard SyncManager.warmInteractiveReaders(lsofOutput: reaper) == ["Reaper"],
              SyncManager.shouldAutoPauseWarm(lsofOutput: reaper) else {
            return report("AC-WV2", "warm-auto-pause", false, "(real app should pause)")
        }
        // Only background daemons / Finder → no pause (Finder holds a mounted volume forever).
        guard SyncManager.warmInteractiveReaders(lsofOutput: daemonsOnly).isEmpty,
              !SyncManager.shouldAutoPauseWarm(lsofOutput: daemonsOnly) else {
            return report("AC-WV2", "warm-auto-pause", false, "(daemons/Finder must not pause)")
        }
        // The warmer itself (SyncTray) is excluded, or the warm would pause itself instantly.
        guard SyncManager.warmInteractiveReaders(lsofOutput: warmerOnly).isEmpty,
              !SyncManager.shouldAutoPauseWarm(lsofOutput: warmerOnly) else {
            return report("AC-WV2", "warm-auto-pause", false, "(warmer must be excluded)")
        }
        // Mixed: only the real app survives the SyncTray/Finder filtering.
        guard SyncManager.warmInteractiveReaders(lsofOutput: mixed) == ["Reaper"],
              SyncManager.shouldAutoPauseWarm(lsofOutput: mixed) else {
            return report("AC-WV2", "warm-auto-pause", false, "(mixed should keep only the app)")
        }
        // A failed/nil lsof run does NOT pause — a missed pause just keeps warming (safe).
        guard !SyncManager.shouldAutoPauseWarm(lsofOutput: nil) else {
            return report("AC-WV2", "warm-auto-pause", false, "(nil lsof must not pause)")
        }
        return report("AC-WV2", "warm-auto-pause", true)
    }

    // MARK: - AC-WV3 — an auto-pause reports which process took the link, bounded

    /// The auto-pause hands its readers to telemetry (`SyncManager.warmPauseReaders`), and the
    /// log attribute stays bounded and privacy-safe (`TelemetryService.warmPauseReaderSummary`):
    /// allowlisted macOS components by name, shells as `shell`, every other app as `app`,
    /// distinct, sorted, capped.
    private static func testWarmPauseReaderTelemetry() -> Bool {
        let id = "AC-WV3", slug = "warm-pause-reader-telemetry"
        let lsof = "p1\ncFinder\np2\ncSyncTray\np3\ncQuickLookSatellite\np4\ncREAPER\np5\nczsh\np6\ncREAPER\n"
        guard SyncManager.warmPauseReaders(lsofOutput: lsof) == ["QuickLookSatellite", "REAPER", "zsh"] else {
            return report(id, slug, false, "(warmPauseReaders did not keep exactly the interactive readers)")
        }
        guard SyncManager.warmPauseReaders(lsofOutput: nil).isEmpty,
              SyncManager.warmPauseReaders(lsofOutput: "p1\ncSyncTray\n").isEmpty else {
            return report(id, slug, false, "(a failed lsof or the warmer alone produced readers)")
        }
        guard SyncManager.shouldAutoPauseWarm(lsofOutput: lsof),
              !SyncManager.shouldAutoPauseWarm(lsofOutput: nil) else {
            return report(id, slug, false, "(shouldAutoPauseWarm no longer agrees with warmPauseReaders)")
        }
        guard TelemetryService.warmPauseReaderLabel("QuickLookSatellite") == "QuickLookSatellite",
              TelemetryService.warmPauseReaderLabel("SyncTrayFinderSync") == "SyncTrayFinderSync",
              TelemetryService.warmPauseReaderLabel("com.apple.quicklook.ThumbnailsA")
                  == "com.apple.quicklook.ThumbnailsAgent",
              TelemetryService.warmPauseReaderLabel("-zsh") == "shell",
              TelemetryService.warmPauseReaderLabel("REAPER") == "app",
              TelemetryService.warmPauseReaderLabel("Johns Private Tool") == "app" else {
            return report(id, slug, false, "(a reader was not mapped to its bounded label)")
        }
        let summaryInput = ["zsh", "REAPER", "QuickLookSatellite", "REAPER"]
        guard TelemetryService.warmPauseReaderSummary(summaryInput) == "QuickLookSatellite,app,shell" else {
            return report(id, slug, false,
                          "(summary not distinct+sorted: \(TelemetryService.warmPauseReaderSummary(summaryInput)))")
        }
        let many = ["QuickLookSatellite", "iconservicesagent", "revisiond", "bird", "cloudd", "backupd", "zsh", "X"]
        guard TelemetryService.warmPauseReaderSummary(many).split(separator: ",").count
                == TelemetryService.warmPauseReaderSummaryLimit else {
            return report(id, slug, false, "(summary was not capped at warmPauseReaderSummaryLimit)")
        }
        return report(id, slug, true)
    }

    // MARK: - AC-MT1 — Cache Only ↔ Streaming switch shows a direction-aware transition

    private static func testMountModeTransitionText() -> Bool {
        guard SyncManager.MountModeTransition.enteringCacheOnly.statusText == "Switching to Cache Only…",
              SyncManager.MountModeTransition.resuming.statusText == "Resuming syncing…"
        else {
            return report("AC-MT1", "mount-mode-transition", false, "(transition status text mismatch)")
        }
        return report("AC-MT1", "mount-mode-transition", true)
    }

    // MARK: - AC-CK2 — mount mode never streams through the fallback

    private static func testMountNoFallbackOverride() -> Bool {
        let dir = "\(selfTestRoot)/ck2-\(UUID().uuidString)"
        let local = "\(dir)/mnt", cache = "\(dir)/cache"
        try? FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)

        let profile = mountFixtureProfile(
            localPath: local, cachePath: cache,
            rcloneRemote: "unreachableprimary:", remotePath: "Kaiju",
            // `fallbackRemote` conventionally has NO trailing colon (see the
            // `SyncProfile.fallbackRemote` doc comment, e.g. "synology-sftp") — unlike
            // `rcloneRemote`. Getting this wrong makes `dump_remote_as_env`'s `.get(remote,
            // {})` JSON lookup silently miss the config section (its key has no colon
            // either), so any mutation of the mount-fallback guard below would go
            // undetected — the earlier version of this fixture had exactly that bug.
            fallbackRemote: "fixturefallback")
        // `cacheOnlyConfigPath` is deliberately NOT under `vfsCachePath` (it lives beside the
        // other real per-profile config files under `~/.config/synctray/profiles/` — see
        // CLAUDE.md's "Cache-Only" section) — a non-streaming mode's dry run writes a REAL
        // file there. Clean it up so no self-test artifact survives outside the temp sandbox.
        defer { try? FileManager.default.removeItem(atPath: profile.cacheOnlyConfigPath) }
        // The PRIMARY is left undefined so it fails to resolve near-instantly (no real
        // network wait) — genuinely unreachable. The FALLBACK is a REAL, resolvable alias
        // remote: if the script's mount branch ever entered the "same remote name preserved"
        // env-var-override path (the regression this fixture guards), `dump_remote_as_env` would copy this
        // section's real key/value pairs into `RCLONE_CONFIG_UNREACHABLEPRIMARY_*` and
        // `envOverrides` would be > 0 — an EMPTY fallback section (as a prior version of this
        // test used) can never distinguish "the branch ran and copied nothing" from "the
        // branch never ran", which would make this assertion vacuous.
        let fallbackTarget = "\(dir)/fallback-target"
        try? FileManager.default.createDirectory(atPath: fallbackTarget, withIntermediateDirectories: true)
        let result = dryRunMountScript(
            profile: profile, rcloneConfig: aliasRcloneConfig(name: "fixturefallback", path: fallbackTarget))

        guard result.mode == MountMode.cacheOnlyOffline.rawValue else {
            return report("AC-CK2", "mount-no-fallback-override", false,
                          "(mode=\(result.mode ?? "nil") output=\(result.output) log=\(result.log))")
        }
        guard result.envOverrides == 0 else {
            return report("AC-CK2", "mount-no-fallback-override", false,
                          "(expected 0 RCLONE_CONFIG_ overrides, got \(result.envOverrides ?? -1))")
        }
        guard let cmd = result.cmd, !cmd.contains("fixturefallback") else {
            return report("AC-CK2", "mount-no-fallback-override", false,
                          "(rendered command names the fallback remote: \(result.cmd ?? "nil"))")
        }
        // The decisive check: Cache Only's rendered command mounts the union remote
        // (`synctray_cacheonly:`), which never echoes `$REMOTE` by name — so a
        // reintroduced fallback branch would pass every check above while still having
        // run. The one place that branch is unconditionally observable is the log line
        // it writes BEFORE mode selection ever runs.
        guard !result.log.contains("using fallback:") else {
            return report("AC-CK2", "mount-no-fallback-override", false,
                          "(log shows the fallback branch ran for a mount profile: \(result.log))")
        }
        return report("AC-CK2", "mount-no-fallback-override", true)
    }

    // MARK: - AC-CK3 — suffixed vfs/vfsMeta cache-key consolidation

    private static func writeFile(_ path: String, _ contents: String) {
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? contents.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private static func testCacheSuffixConsolidation() -> Bool {
        let root = "\(selfTestRoot)/ck3-\(UUID().uuidString)"
        let local = "\(root)/mnt", cache = "\(root)/cache"
        try? FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: true)

        // Suffixed source tree, matching the real "detected overridden config" shape.
        writeFile("\(cache)/vfs/synology{jzZaN}/Kaiju/KAIJU/file.bin", "hello")
        writeFile("\(cache)/vfsMeta/synology{jzZaN}/Kaiju/KAIJU/file.bin", "{\"Size\":5}")

        let profile = mountFixtureProfile(localPath: local, cachePath: cache, remotePath: "Kaiju/KAIJU")
        // See AC-CK2's identical comment: this dry run is unreachable → non-streaming mode →
        // a REAL file under ~/.config/synctray/profiles/ gets written; clean it up.
        defer { try? FileManager.default.removeItem(atPath: profile.cacheOnlyConfigPath) }
        // No remote defined — reachability probe fails fast; consolidation runs regardless.
        let result = dryRunMountScript(profile: profile, rcloneConfig: "")
        guard result.exitCode == 0 else {
            return report("AC-CK3", "cache-suffix-consolidation", false, "(dry-run exited \(result.exitCode): \(result.output) log=\(result.log))")
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: "\(cache)/vfs/synology/Kaiju/KAIJU/file.bin"),
              (try? String(contentsOfFile: "\(cache)/vfs/synology/Kaiju/KAIJU/file.bin")) == "hello",
              fm.fileExists(atPath: "\(cache)/vfsMeta/synology/Kaiju/KAIJU/file.bin")
        else {
            return report("AC-CK3", "cache-suffix-consolidation", false,
                          "(suffixed tree was not consolidated into the unsuffixed location: \(result.output))")
        }
        guard !fm.fileExists(atPath: "\(cache)/vfs/synology{jzZaN}") else {
            return report("AC-CK3", "cache-suffix-consolidation", false, "(emptied suffixed ancestor was not pruned)")
        }

        // Rerun on an already-consolidated tree: no candidate left, must be a harmless no-op.
        let rerun = dryRunMountScript(profile: profile, rcloneConfig: "")
        guard rerun.exitCode == 0,
              (try? String(contentsOfFile: "\(cache)/vfs/synology/Kaiju/KAIJU/file.bin")) == "hello"
        else {
            return report("AC-CK3", "cache-suffix-consolidation", false, "(rerun on a consolidated tree was not a no-op)")
        }

        // Occupied destination: a second profile whose destination already has real data —
        // the stray suffixed tree must be LEFT ALONE, not merged or overwritten.
        let cache2 = "\(root)/cache2"
        writeFile("\(cache2)/vfs/synology{jzZaN}/Elsewhere/PATH/stray.bin", "stray")
        writeFile("\(cache2)/vfs/synology/Elsewhere/PATH/existing.bin", "existing")
        let profile2 = mountFixtureProfile(localPath: "\(root)/mnt2", cachePath: cache2, remotePath: "Elsewhere/PATH")
        defer { try? FileManager.default.removeItem(atPath: profile2.cacheOnlyConfigPath) }
        try? FileManager.default.createDirectory(atPath: "\(root)/mnt2", withIntermediateDirectories: true)
        _ = dryRunMountScript(profile: profile2, rcloneConfig: "")
        guard fm.fileExists(atPath: "\(cache2)/vfs/synology{jzZaN}/Elsewhere/PATH/stray.bin"),
              fm.fileExists(atPath: "\(cache2)/vfs/synology/Elsewhere/PATH/existing.bin")
        else {
            return report("AC-CK3", "cache-suffix-consolidation", false,
                          "(an occupied destination did not leave both trees in place)")
        }

        return report("AC-CK3", "cache-suffix-consolidation", true)
    }

    /// Run the mount script's consolidation step against a fresh fixture cache that
    /// `setup` seeds (paths relative to the cache root), returning the cache root.
    private static func runConsolidationScenario(
        _ label: String, cache existingCache: String? = nil, setup: (String) -> Void
    ) -> (cache: String, result: DryRunResult) {
        let root = "\(selfTestRoot)/\(label)-\(UUID().uuidString)"
        let local = "\(root)/mnt", cache = existingCache ?? "\(root)/cache"
        try? FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
        setup(cache)
        let profile = mountFixtureProfile(localPath: local, cachePath: cache, remotePath: "Kaiju/KAIJU")
        defer { try? FileManager.default.removeItem(atPath: profile.cacheOnlyConfigPath) }
        return (cache, dryRunMountScript(profile: profile, rcloneConfig: ""))
    }

    // MARK: - AC-CK5 — suffix consolidation decides once for the vfs/vfsMeta pair

    private static func testCacheSuffixPairSafety() -> Bool {
        let fm = FileManager.default
        let suffixed = "synology{jzZaN}/Kaiju/KAIJU"

        // (c) vfs-only suffixed tree: its sidecars are gone, so rclone would discard the
        // data anyway — moving it would only plant metadata-less data at the live key.
        let vfsOnly = runConsolidationScenario("ck5-vfsonly") { cache in
            writeFile("\(cache)/vfs/\(suffixed)/file.bin", "hello")
        }
        guard fm.fileExists(atPath: "\(vfsOnly.cache)/vfs/\(suffixed)/file.bin"),
              !fm.fileExists(atPath: "\(vfsOnly.cache)/vfs/synology/Kaiju/KAIJU")
        else {
            return report("AC-CK5", "cache-suffix-pair-safety", false,
                          "(a vfs tree without its vfsMeta was moved: \(vfsOnly.result.log))")
        }

        // (d) vfsMeta-only suffixed tree: sidecars describing bytes that are not there.
        let metaOnly = runConsolidationScenario("ck5-metaonly") { cache in
            writeFile("\(cache)/vfsMeta/\(suffixed)/file.bin", "{\"Size\":5}")
        }
        guard fm.fileExists(atPath: "\(metaOnly.cache)/vfsMeta/\(suffixed)/file.bin"),
              !fm.fileExists(atPath: "\(metaOnly.cache)/vfsMeta/synology/Kaiju/KAIJU")
        else {
            return report("AC-CK5", "cache-suffix-pair-safety", false,
                          "(a vfsMeta tree without its vfs data was moved: \(metaOnly.result.log))")
        }

        // Only the vfsMeta destination is occupied: the PAIR stays put — moving vfs alone
        // would pair the stray data with someone else's byte-range metadata.
        let halfOccupied = runConsolidationScenario("ck5-half") { cache in
            writeFile("\(cache)/vfs/\(suffixed)/file.bin", "hello")
            writeFile("\(cache)/vfsMeta/\(suffixed)/file.bin", "{\"Size\":5}")
            writeFile("\(cache)/vfsMeta/synology/Kaiju/KAIJU/other.bin", "{\"Size\":9}")
        }
        guard fm.fileExists(atPath: "\(halfOccupied.cache)/vfs/\(suffixed)/file.bin"),
              fm.fileExists(atPath: "\(halfOccupied.cache)/vfsMeta/\(suffixed)/file.bin"),
              !fm.fileExists(atPath: "\(halfOccupied.cache)/vfs/synology/Kaiju/KAIJU")
        else {
            return report("AC-CK5", "cache-suffix-pair-safety", false,
                          "(one half of the pair moved into a partly-occupied destination: \(halfOccupied.result.log))")
        }

        // vfs rename fails after vfsMeta already moved → vfsMeta is rolled back. The
        // primary's vfs root is made read-only so creating vfs/synology/Kaiju fails.
        var lockedDir = ""
        let rollback = runConsolidationScenario("ck5-rollback") { cache in
            writeFile("\(cache)/vfs/\(suffixed)/file.bin", "hello")
            writeFile("\(cache)/vfsMeta/\(suffixed)/file.bin", "{\"Size\":5}")
            lockedDir = "\(cache)/vfs/synology"
            try? fm.createDirectory(atPath: lockedDir, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir)
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir)
        guard fm.fileExists(atPath: "\(rollback.cache)/vfs/\(suffixed)/file.bin"),
              fm.fileExists(atPath: "\(rollback.cache)/vfsMeta/\(suffixed)/file.bin"),
              !fm.fileExists(atPath: "\(rollback.cache)/vfsMeta/synology/Kaiju/KAIJU"),
              rollback.result.log.contains("rolled vfsMeta back")
        else {
            return report("AC-CK5", "cache-suffix-pair-safety", false,
                          "(a failed vfs rename did not roll the vfsMeta rename back: \(rollback.result.log))")
        }
        return report("AC-CK5", "cache-suffix-pair-safety", true)
    }

    // MARK: - AC-CK6 — an EMPTY destination is absent, a destination with a file is not

    private static func testCacheSuffixEmptyDestination() -> Bool {
        let fm = FileManager.default
        let suffixed = "synology{jzZaN}/Kaiju/KAIJU"
        let seedPair: (String) -> Void = { cache in
            writeFile("\(cache)/vfs/\(suffixed)/dir/file.bin", "hello")
            writeFile("\(cache)/vfsMeta/\(suffixed)/dir/file.bin", "{\"Size\":5}")
        }

        // (a) Both destinations exist as empty directory chains — what a mount of the
        // unsuffixed key leaves behind before caching a byte. They must not block adoption.
        let empty = runConsolidationScenario("ck6-empty") { cache in
            seedPair(cache)
            try? fm.createDirectory(atPath: "\(cache)/vfs/synology/Kaiju/KAIJU/a/b", withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: "\(cache)/vfsMeta/synology/Kaiju/KAIJU/c", withIntermediateDirectories: true)
        }
        guard (try? String(contentsOfFile: "\(empty.cache)/vfs/synology/Kaiju/KAIJU/dir/file.bin")) == "hello",
              (try? String(contentsOfFile: "\(empty.cache)/vfsMeta/synology/Kaiju/KAIJU/dir/file.bin")) == "{\"Size\":5}",
              !fm.fileExists(atPath: "\(empty.cache)/vfs/synology{jzZaN}"),
              !fm.fileExists(atPath: "\(empty.cache)/vfsMeta/synology{jzZaN}")
        else {
            return report("AC-CK6", "cache-suffix-empty-destination", false,
                          "(an empty destination blocked adoption: \(empty.result.log))")
        }

        // (e) Idempotent: a second run over the consolidated cache changes nothing.
        let rerun = runConsolidationScenario("ck6-rerun", cache: empty.cache) { _ in }
        guard rerun.result.exitCode == 0,
              (try? String(contentsOfFile: "\(empty.cache)/vfs/synology/Kaiju/KAIJU/dir/file.bin")) == "hello",
              (try? String(contentsOfFile: "\(empty.cache)/vfsMeta/synology/Kaiju/KAIJU/dir/file.bin")) == "{\"Size\":5}",
              !rerun.result.log.contains("Cache key: moved")
        else {
            return report("AC-CK6", "cache-suffix-empty-destination", false,
                          "(second run over a consolidated cache was not a no-op: \(rerun.result.log))")
        }

        // (b) A destination holding any file, however deep, is populated: nothing moves and
        // the existing file is untouched (never merged, never pruned).
        let occupied = runConsolidationScenario("ck6-occupied") { cache in
            seedPair(cache)
            writeFile("\(cache)/vfs/synology/Kaiju/KAIJU/deep/er/existing.bin", "existing")
            try? fm.createDirectory(atPath: "\(cache)/vfsMeta/synology/Kaiju/KAIJU", withIntermediateDirectories: true)
        }
        guard fm.fileExists(atPath: "\(occupied.cache)/vfs/\(suffixed)/dir/file.bin"),
              fm.fileExists(atPath: "\(occupied.cache)/vfsMeta/\(suffixed)/dir/file.bin"),
              (try? String(contentsOfFile: "\(occupied.cache)/vfs/synology/Kaiju/KAIJU/deep/er/existing.bin")) == "existing",
              !fm.fileExists(atPath: "\(occupied.cache)/vfs/synology/Kaiju/KAIJU/dir")
        else {
            return report("AC-CK6", "cache-suffix-empty-destination", false,
                          "(a destination holding a file did not leave both trees in place: \(occupied.result.log))")
        }
        return report("AC-CK6", "cache-suffix-empty-destination", true)
    }

    // MARK: - AC-CK4 — mount command keeps a spaced path as ONE argument

    private static func argFollowing(_ flag: String, in argv: [String]) -> String? {
        guard let i = argv.firstIndex(of: flag), i + 1 < argv.count else { return nil }
        return argv[i + 1]
    }

    private static func testMountCommandQuoting() -> Bool {
        let root = "\(selfTestRoot)/ck4 spaced \(UUID().uuidString)"
        let local = "\(root)/My Mount", cache = "\(root)/Cache Dir"
        let fm = FileManager.default
        try? fm.createDirectory(atPath: local, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: cache, withIntermediateDirectories: true)
        let target = "\(root)/remote-target"
        try? fm.createDirectory(atPath: target, withIntermediateDirectories: true)

        // Streaming: primary reachable (alias remote) → the streaming command.
        let streaming = mountFixtureProfile(localPath: local, cachePath: cache)
        defer { try? fm.removeItem(atPath: streaming.cacheOnlyConfigPath) }
        let s = dryRunMountScript(
            profile: streaming, rcloneConfig: aliasRcloneConfig(name: "synology", path: target))
        guard s.mode == MountMode.streaming.rawValue, s.cmd != nil else {
            return report("AC-CK4", "mount-command-quoting", false,
                          "(streaming fixture did not dry-run streaming: \(s.output) log=\(s.log))")
        }
        let sArgv = s.args
        guard sArgv.contains(local),
              argFollowing("--cache-dir", in: sArgv) == cache,
              argFollowing("--volname", in: sArgv) == "My Mount"
        else {
            return report("AC-CK4", "mount-command-quoting", false,
                          "(streaming command splits a spaced path: \(sArgv))")
        }

        // Cache Only: every path the union mount passes must survive eval as one word too.
        let cacheOnly = mountFixtureProfile(localPath: local, cachePath: cache, streamCacheOnly: true)
        defer { try? fm.removeItem(atPath: cacheOnly.cacheOnlyConfigPath) }
        let c = dryRunMountScript(profile: cacheOnly, rcloneConfig: "")
        guard c.mode == MountMode.cacheOnlyManual.rawValue, c.cmd != nil else {
            return report("AC-CK4", "mount-command-quoting", false,
                          "(cache-only fixture did not dry-run cache-only: \(c.output) log=\(c.log))")
        }
        let cArgv = c.args
        guard cArgv.contains(local),
              argFollowing("--cache-dir", in: cArgv) == cacheOnly.cacheOnlyCachePath,
              argFollowing("--exclude-from", in: cArgv) == cacheOnly.cacheOnlyExcludePath,
              argFollowing("--config", in: cArgv) == cacheOnly.cacheOnlyConfigPath,
              argFollowing("--volname", in: cArgv) == "My Mount"
        else {
            return report("AC-CK4", "mount-command-quoting", false,
                          "(cache-only command splits a spaced path: \(cArgv))")
        }
        return report("AC-CK4", "mount-command-quoting", true)
    }

    // MARK: - AC-SEC1 — the generated script never re-parses a value as shell code

    /// A path containing shell metacharacters must reach rclone as ONE literal argument and
    /// never execute. The script used to build a string and `eval` it, so a folder named
    /// `$(touch x)` ran `touch x`. Asserts on the argv the script actually hands rclone, plus
    /// a static check that no `eval` of the rclone command survives in the script.
    private static func testScriptNoShellEval() -> Bool {
        let name = "AC-SEC1", slug = "script-no-shell-eval"
        let fm = FileManager.default
        let root = "\(selfTestRoot)/sec1-\(UUID().uuidString)"
        let marker = "\(root)/injected"
        let local = "\(root)/a \"quoted\" $(touch \(marker)) `touch \(marker)` ;x"
        let cache = "\(root)/cache"
        let target = "\(root)/remote-target"
        for dir in [local, cache, target] {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        let profile = mountFixtureProfile(localPath: local, cachePath: cache)
        defer { try? fm.removeItem(atPath: profile.cacheOnlyConfigPath) }
        let result = dryRunMountScript(
            profile: profile, rcloneConfig: aliasRcloneConfig(name: "synology", path: target))
        guard result.mode == MountMode.streaming.rawValue else {
            return report(name, slug, false, "(fixture did not dry-run streaming: \(result.output) log=\(result.log))")
        }
        guard result.args.contains(local) else {
            return report(name, slug, false, "(metacharacter path was not passed as one argument: \(result.args))")
        }
        guard !fm.fileExists(atPath: marker) else {
            return report(name, slug, false, "(a path value was executed as shell code)")
        }
        let script = SyncSetupService.shared.generateSyncScript()
        guard !script.contains("eval \"$RCLONE_CMD\""), script.contains("\"${RCLONE_CMD[@]}\"") else {
            return report(name, slug, false, "(script still evals the rclone command string)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SEC1b — additionalRcloneFlags: split, never evaluated, never silently dropped

    /// Drives the script's real extra-flags block through the shared dry-run seam (which
    /// sits after it): a `$(...)` token reaches rclone as literal text and never runs, `~`
    /// and `$VAR` still expand (as string substitution only), and
    /// an unparseable value (unbalanced quote) fails the run instead of running rclone
    /// without the user's flags.
    private static func testAdditionalFlagsSplitting() -> Bool {
        let name = "AC-SEC1b", slug = "additional-flags-splitting"
        let fm = FileManager.default
        let root = "\(selfTestRoot)/sec1b-\(UUID().uuidString)"
        let marker = "\(root)/injected"
        let local = "\(root)/mnt", cache = "\(root)/cache", target = "\(root)/remote-target"
        for dir in [local, cache, target] {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        let rcloneConfig = aliasRcloneConfig(name: "synology", path: target)

        var literal = mountFixtureProfile(localPath: local, cachePath: cache)
        literal.additionalRcloneFlags = "--exclude \"$(touch \(marker))\""
        defer { try? fm.removeItem(atPath: literal.cacheOnlyConfigPath) }
        let lit = dryRunMountScript(profile: literal, rcloneConfig: rcloneConfig)
        guard lit.exitCode == 0, Array(lit.args.suffix(2)) == ["--exclude", "$(touch \(marker))"] else {
            return report(name, slug, false, "(metacharacter flag value not passed literally: \(lit.args) out=\(lit.output) log=\(lit.log))")
        }
        guard !fm.fileExists(atPath: marker) else {
            return report(name, slug, false, "(an additionalRcloneFlags value was executed as shell code)")
        }

        // `~` and `$VAR` keep expanding as before the eval was removed — as plain string
        // substitution, including the value half of a `--flag=~/path` token.
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        var tilde = mountFixtureProfile(localPath: local, cachePath: cache)
        tilde.additionalRcloneFlags = "--exclude-from ~/x.txt --log-file=~/y.log --filter-from $HOME/z.txt"
        let exp = dryRunMountScript(profile: tilde, rcloneConfig: rcloneConfig)
        let expected = ["--exclude-from", "\(home)/x.txt", "--log-file=\(home)/y.log",
                        "--filter-from", "\(home)/z.txt"]
        guard exp.exitCode == 0, Array(exp.args.suffix(expected.count)) == expected else {
            return report(name, slug, false, "(~ / $VAR not expanded in extra flags: \(exp.args) log=\(exp.log))")
        }

        var malformed = mountFixtureProfile(localPath: local, cachePath: cache)
        malformed.additionalRcloneFlags = "--exclude \"unterminated"
        let bad = dryRunMountScript(profile: malformed, rcloneConfig: rcloneConfig)
        guard bad.exitCode != 0, bad.args.isEmpty,
              bad.log.contains("Invalid additionalRcloneFlags") else {
            return report(name, slug, false, "(unparseable flags did not fail the run: exit=\(bad.exitCode) args=\(bad.args) log=\(bad.log))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SEC2 — the streaming mount's RC API requires authentication

    /// The RC API listens on a localhost TCP port any local process (or a web page via a
    /// cross-origin form POST) can reach, so it must never run `--rc-no-auth`. Asserts the
    /// streaming command enables RC without `--rc-no-auth`, the script exported the RC
    /// password (env, never argv), the credential file is 0600, and the app's request
    /// helper sends the matching Basic header. Both sides use 127.0.0.1, never
    /// `localhost` (which also resolves to ::1, bindable by another local user), and an
    /// RC-reported cache path outside the cache's `vfs` tree (e.g. the Cache-only overlay)
    /// is not trusted.
    private static func testRCAPIAuthenticated() -> Bool {
        let name = "AC-SEC2", slug = "rc-api-authenticated"
        let fm = FileManager.default
        let root = "\(selfTestRoot)/sec2-\(UUID().uuidString)"
        let local = "\(root)/mnt", cache = "\(root)/cache", target = "\(root)/remote-target"
        for dir in [local, cache, target] {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        let profile = mountFixtureProfile(localPath: local, cachePath: cache)
        defer { try? fm.removeItem(atPath: profile.cacheOnlyConfigPath) }
        guard VFSCacheService.rcRequest("core/version", port: profile.rcPort).url?.host == "127.0.0.1" else {
            return report(name, slug, false, "(app RC request does not dial 127.0.0.1)")
        }
        let inside = "\(cache)/vfs/synology", outside = "\(root)/outside", sibling = "\(cache)-evil"
        let overlay = "\(cache)/synctray-overlay/abc"
        for dir in [inside, outside, sibling, overlay] {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        try? fm.createSymbolicLink(atPath: "\(cache)/vfs/escape", withDestinationPath: outside)
        guard VFSCacheService.isPath(inside, inside: cache),
              VFSCacheService.isPath(inside, inside: "\(cache)/vfs"),
              !VFSCacheService.isPath(overlay, inside: "\(cache)/vfs"),
              !VFSCacheService.isPath(outside, inside: cache),
              !VFSCacheService.isPath(sibling, inside: cache),
              !VFSCacheService.isPath("\(cache)/vfs/../../outside", inside: cache),
              !VFSCacheService.isPath("\(cache)/vfs/escape", inside: cache),
              !VFSCacheService.isPath(cache, inside: cache) else {
            return report(name, slug, false, "(RC cache-path containment check accepts a path outside the cache root)")
        }
        let authPath = SyncProfile.rcAuthPath(port: profile.rcPort)
        guard !fm.fileExists(atPath: authPath) else {
            return report(name, slug, true, "(skipped: a real profile owns port \(profile.rcPort))")
        }
        let result = dryRunMountScript(
            profile: profile, rcloneConfig: aliasRcloneConfig(name: "synology", path: target))
        guard result.mode == MountMode.streaming.rawValue else {
            return report(name, slug, false, "(fixture did not dry-run streaming: \(result.output) log=\(result.log))")
        }
        guard result.args.contains("--rc"),
              result.args.contains("--rc-addr=127.0.0.1:\(profile.rcPort)"),
              !result.args.contains("--rc-no-auth") else {
            return report(name, slug, false, "(RC flags wrong: \(result.args))")
        }
        guard result.rcAuth, !result.args.contains(where: { $0.hasPrefix("--rc-pass") }) else {
            return report(name, slug, false, "(RC password not exported via env, or leaked into argv)")
        }
        guard result.rcAuthFileMode == 0o600 else {
            return report(name, slug, false, "(RC credential file mode \(String(result.rcAuthFileMode ?? -1, radix: 8)), want 600)")
        }
        guard let header = result.rcAuthHeader, header.hasPrefix("Basic "),
              let decoded = Data(base64Encoded: String(header.dropFirst("Basic ".count)))
                .flatMap({ String(data: $0, encoding: .utf8) }),
              decoded.hasPrefix("\(SyncProfile.rcUser):"), decoded.count > SyncProfile.rcUser.count + 32 else {
            return report(name, slug, false, "(app RC Authorization header missing or malformed: \(result.rcAuthHeader ?? "nil"))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SEC3 — the CLI shim never re-parses the app's path as shell code

    /// `CLIShimInstaller` splices the app's executable path into a sh script, and a
    /// bundle's own name is not covered by its code signature — so a `.app` renamed to
    /// contain `$(…)`, a backtick, `"`, `'` or `$VAR` must stay literal text. Asserts the
    /// exact single-quoted exec lines, then runs the shim against a stub at that hostile
    /// path: the stub receives the args verbatim and nothing in the path executes.
    private static func testShimQuotesExecutablePath() -> Bool {
        let name = "AC-SEC3", slug = "shim-quotes-executable-path"
        let fm = FileManager.default
        let root = "\(selfTestRoot)/sec3-\(UUID().uuidString)"
        let marker = "\(root)/PWNED"
        // Relative `touch PWNED` — the shim runs with `root` as its working directory.
        let appDir = "\(root)/a'b$(touch PWNED)\"c`touch PWNED`d $HOME"
        let executable = "\(appDir)/SyncTray"
        let shimPath = "\(root)/bin/synctray"
        guard (try? fm.createDirectory(atPath: appDir, withIntermediateDirectories: true)) != nil,
              (try? "#!/bin/sh\nprintf '%s\\n' \"$@\"\n".write(toFile: executable, atomically: true, encoding: .utf8)) != nil,
              (try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable)) != nil else {
            return report(name, slug, false, "(could not create the stub executable)")
        }
        guard CLIShimInstaller.install(executablePath: executable, shimPath: shimPath),
              let contents = try? String(contentsOfFile: shimPath, encoding: .utf8) else {
            return report(name, slug, false, "(install failed)")
        }
        let quoted = "'\(root)/a'\\''b$(touch PWNED)\"c`touch PWNED`d $HOME/SyncTray'"
        let lines = contents.components(separatedBy: "\n")
        guard lines.contains("  exec \(quoted) help"), lines.contains("exec \(quoted) \"$@\"") else {
            return report(name, slug, false, "(shim exec lines not single-quoted: \(contents))")
        }

        func runShim(_ args: [String]) -> (status: Int32, stdout: String) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [shimPath] + args
            proc.currentDirectoryURL = URL(fileURLWithPath: root)
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            guard (try? proc.run()) != nil else { return (-1, "") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        }
        let forwarded = runShim(["status", "a b"])
        guard forwarded.status == 0, forwarded.stdout == "status\na b\n" else {
            return report(name, slug, false, "(stub did not receive args verbatim: exit=\(forwarded.status) out=\(forwarded.stdout))")
        }
        let bare = runShim([])
        guard bare.status == 0, bare.stdout == "help\n" else {
            return report(name, slug, false, "(bare shim did not forward help: exit=\(bare.status) out=\(bare.stdout))")
        }
        guard !fm.fileExists(atPath: marker) else {
            return report(name, slug, false, "(the executable path was executed as shell code)")
        }
        return report(name, slug, true)
    }


    // MARK: - AC-EC1…EC5 — encrypted rclone.conf

    /// AC-EC1: an encrypted config is recognised (rclone writes a comment line BEFORE the
    /// marker), and the password environment never overrides one the user already supplies.
    private static func testEncryptedConfigDetectionAndEnvironment() -> Bool {
        let name = "AC-EC1", slug = "encrypted-config-detection-and-env"
        let encrypted = "# Encrypted rclone configuration File\n\nRCLONE_ENCRYPT_V0:\nabc\n"
        guard RcloneConfigPassword.isEncrypted(configContents: encrypted),
              RcloneConfigPassword.isEncrypted(configContents: "RCLONE_ENCRYPT_V0:\nabc"),
              !RcloneConfigPassword.isEncrypted(configContents: "[drive]\ntype = drive\n"),
              !RcloneConfigPassword.isEncrypted(configContents: "") else {
            return report(name, slug, false, "(isEncrypted misclassified a fixture)")
        }
        let exe = "/Applications/SyncTray.app/Contents/MacOS/SyncTray"
        let added = RcloneConfigPassword.environment(base: ["PATH": "/bin"], executablePath: exe)
        guard added["RCLONE_PASSWORD_COMMAND"] == "\"\(exe)\" rclone-password get" else {
            return report(name, slug, false, "(command not added: \(added))")
        }
        let withPass = RcloneConfigPassword.environment(base: ["RCLONE_CONFIG_PASS": "x"], executablePath: exe)
        let withCommand = RcloneConfigPassword.environment(base: ["RCLONE_PASSWORD_COMMAND": "pass show rclone"], executablePath: exe)
        guard withPass["RCLONE_PASSWORD_COMMAND"] == nil,
              withCommand["RCLONE_PASSWORD_COMMAND"] == "pass show rclone" else {
            return report(name, slug, false, "(a user-supplied password was overridden)")
        }
        guard RcloneConfigPassword.environment(base: [:], executablePath: nil)["RCLONE_PASSWORD_COMMAND"] == nil else {
            return report(name, slug, false, "(command added without an executable path)")
        }
        return report(name, slug, true)
    }

    /// AC-EC2: rclone itself runs the password command (no shell), so drive the REAL rclone:
    /// a stub at a hostile path (spaces, `'`, `"`, `$(…)`) must receive `rclone-password get`
    /// verbatim, hand back the password that decrypts a fixture config, and execute nothing.
    private static func testPasswordCommandQuoting() -> Bool {
        let name = "AC-EC2", slug = "password-command-runs-in-real-rclone"
        guard let rclone = RcloneLocator.resolve() else {
            return report(name, slug, true, "(skipped: rclone not installed)")
        }
        let fm = FileManager.default
        let root = "\(selfTestRoot)/ec2-\(UUID().uuidString)"
        let appDir = "\(root)/a b'c\"d$(touch PWNED)`touch PWNED`"
        let executable = "\(appDir)/SyncTray"
        let argsLog = "\(root)/args.log"
        let script = "#!/bin/sh\nprintf '%s ' \"$@\" > '\(argsLog)'\necho ec2-password\n"
        guard (try? fm.createDirectory(atPath: appDir, withIntermediateDirectories: true)) != nil,
              (try? script.write(toFile: executable, atomically: true, encoding: .utf8)) != nil,
              (try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable)) != nil else {
            return report(name, slug, false, "(could not create the stub)")
        }
        let conf = "\(root)/rclone.conf"
        func run(_ args: [String], env extra: [String: String], stdin: String? = nil) -> (Int32, String) {
            let proc = RcloneProcess.make(rclonePath: rclone, arguments: args, extraEnv: extra)
            let out = Pipe()
            proc.standardOutput = out
            proc.standardError = out
            let input = Pipe()
            proc.standardInput = input
            proc.currentDirectoryURL = URL(fileURLWithPath: root)
            guard (try? proc.run()) != nil else { return (-1, "") }
            if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
            try? input.fileHandleForWriting.close()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(decoding: data, as: UTF8.self))
        }
        let setup = ["RCLONE_CONFIG": conf, "RCLONE_PASSWORD_COMMAND": "echo ec2-password"]
        guard run(["config", "create", "loc", "alias", "remote=/tmp"], env: setup).0 == 0,
              run(["config", "encryption", "set"], env: setup, stdin: "ec2-password\nec2-password\n").0 == 0 else {
            return report(name, slug, false, "(could not build an encrypted fixture)")
        }
        // The production command string, with RCLONE_PASSWORD_COMMAND built exactly as the app does.
        let env = RcloneConfigPassword.environment(base: ["RCLONE_CONFIG": conf], executablePath: executable)
        let dump = run(["config", "dump"], env: ["RCLONE_CONFIG": conf,
            "RCLONE_PASSWORD_COMMAND": env["RCLONE_PASSWORD_COMMAND"] ?? ""])
        guard dump.0 == 0, dump.1.contains("\"loc\"") else {
            return report(name, slug, false, "(rclone could not run the password command: \(dump.1))")
        }
        guard (try? String(contentsOfFile: argsLog, encoding: .utf8)) == "rclone-password get " else {
            return report(name, slug, false, "(stub got unexpected args)")
        }
        guard !fm.fileExists(atPath: "\(root)/PWNED") else {
            return report(name, slug, false, "(the path was executed as shell code)")
        }
        return report(name, slug, true)
    }

    /// AC-EC3: the generated script exports the password command (so launchd runs can open
    /// an encrypted config), yields to a user-supplied password, and no longer greps the
    /// rclone.conf file for `no_check_certificate` (it reads `config dump`).
    private static func testScriptExportsPasswordCommand() -> Bool {
        let name = "AC-EC3", slug = "script-exports-password-command"
        let script = SyncSetupService.shared.generateSyncScript()
        guard !script.contains("done < \"$rclone_conf\""), script.contains("config dump 2>/dev/null | python3") else {
            return report(name, slug, false, "(check_no_cert still reads rclone.conf as text)")
        }
        let profile = mountFixtureProfile(
            localPath: "\(selfTestRoot)/ec3-mnt", cachePath: "\(selfTestRoot)/ec3-cache")
        unsetenv("RCLONE_CONFIG_PASS")
        unsetenv("RCLONE_PASSWORD_COMMAND")
        let plain = dryRunMountScript(profile: profile, rcloneConfig: "")
        guard plain.output.contains("SYNCTRAY_DRY_RUN_PASSWORD_COMMAND=set") else {
            return report(name, slug, false, "(no password command exported: \(plain.output))")
        }
        setenv("RCLONE_CONFIG_PASS", "user-supplied", 1)
        let supplied = dryRunMountScript(profile: profile, rcloneConfig: "")
        unsetenv("RCLONE_CONFIG_PASS")
        guard !supplied.output.contains("SYNCTRAY_DRY_RUN_PASSWORD_COMMAND=set") else {
            return report(name, slug, false, "(overrode the user's RCLONE_CONFIG_PASS)")
        }
        return report(name, slug, true)
    }

    /// AC-EC4: with REAL rclone — an encrypted config opens through the password command,
    /// `config dump` yields the remote's type, and the shared builder rebuilds a
    /// `RemoteConfiguration` from it. A locked config without a password fails.
    private static func testEncryptedConfigRealRclone() -> Bool {
        let name = "AC-EC4", slug = "encrypted-config-real-rclone"
        guard let rclone = RcloneLocator.resolve() else {
            return report(name, slug, true, "(skipped: rclone not installed)")
        }
        let dir = "\(selfTestRoot)/ec4-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let conf = "\(dir)/rclone.conf"
        func run(_ args: [String], env extra: [String: String], stdin: String? = nil) -> (Int32, String) {
            let proc = RcloneProcess.make(rclonePath: rclone, arguments: args, extraEnv: extra)
            let out = Pipe()
            proc.standardOutput = out
            proc.standardError = Pipe()
            let input = Pipe()
            proc.standardInput = input
            guard (try? proc.run()) != nil else { return (-1, "") }
            if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
            try? input.fileHandleForWriting.close()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(decoding: data, as: UTF8.self))
        }
        // `echo` is the fixture password command; the real Keychain is never touched.
        let base = ["RCLONE_CONFIG": conf, "RCLONE_PASSWORD_COMMAND": "echo ec4-password"]
        guard run(["config", "create", "loc", "alias", "remote=/tmp"], env: base).0 == 0,
              run(["config", "encryption", "set"], env: base, stdin: "ec4-password\nec4-password\n").0 == 0,
              let text = try? String(contentsOfFile: conf, encoding: .utf8),
              RcloneConfigPassword.isEncrypted(configContents: text) else {
            return report(name, slug, false, "(could not build an encrypted fixture config)")
        }
        let dump = run(["config", "dump"], env: base)
        guard dump.0 == 0,
              let object = (try? JSONSerialization.jsonObject(with: Data(dump.1.utf8))) as? [String: [String: Any]],
              var values = (object["loc"]?.mapValues { "\($0)" }),
              let type = values.removeValue(forKey: "type"), type == "alias" else {
            return report(name, slug, false, "(config dump did not decrypt: \(dump.1))")
        }
        let remote = RcloneConfigService.remoteConfiguration(name: "loc", rcloneType: type, values: values)
        guard remote.name == "loc", remote.values["remote"] == "/tmp" else {
            return report(name, slug, false, "(RemoteConfiguration not rebuilt from the dump)")
        }
        let wrong = run(["config", "dump"], env: ["RCLONE_CONFIG": conf, "RCLONE_PASSWORD_COMMAND": "echo wrong"])
        guard wrong.0 != 0 else {
            return report(name, slug, false, "(a wrong password still decrypted the config)")
        }
        return report(name, slug, true)
    }

    /// AC-EC5: `rclone-password` parses with no argument that could carry a secret, `get`
    /// prints only the password (exit 1 with a hint when none), `set` refuses a password that
    /// doesn't decrypt, and `doctor` fails an encrypted config that can't be opened.
    private static func testRclonePasswordCLI() -> Bool {
        let name = "AC-EC5", slug = "cli-rclone-password"
        for argv in [["rclone-password"], ["rclone-password", "set", "hunter2"], ["rclone-password", "bogus"]] {
            if case .success = SyncTrayCLI.parse(argv) {
                return report(name, slug, false, "(parse accepted \(argv))")
            }
        }
        guard case .success(.rclonePassword(.get)) = SyncTrayCLI.parse(["rclone-password", "get"]),
              case .success(.rclonePassword(.set)) = SyncTrayCLI.parse(["rclone-password", "set"]) else {
            return report(name, slug, false, "(valid forms did not parse)")
        }
        final class Box { var out = "", err = "", stored: String?; var cleared = false }
        func access(_ box: Box, encrypted: Bool, secret: String?, accepts: String) -> RclonePasswordAccess {
            RclonePasswordAccess(
                isStored: { box.stored != nil }, read: { box.stored },
                store: { box.stored = $0; return true }, clear: { box.cleared = true; box.stored = nil; return true },
                readSecret: { _ in secret }, configIsEncrypted: { encrypted }, verify: { $0 == accepts })
        }
        let box = Box()
        func run(_ action: RclonePasswordAction, _ access: RclonePasswordAccess) -> Int32 {
            box.out = ""; box.err = ""
            let env = fakeCLIEnvironment(rclonePassword: access, stdout: { box.out += $0 }, stderr: { box.err += $0 })
            return SyncTrayCLI.run(.rclonePassword(action), env: env)
        }
        guard run(.get, access(box, encrypted: true, secret: nil, accepts: "pw")) == 1, box.out.isEmpty,
              box.err.contains("rclone-password set") else {
            return report(name, slug, false, "(get with nothing stored: out=\(box.out) err=\(box.err))")
        }
        guard run(.set, access(box, encrypted: true, secret: "wrong", accepts: "pw")) == 1, box.stored == nil else {
            return report(name, slug, false, "(a wrong password was stored)")
        }
        guard run(.set, access(box, encrypted: false, secret: "pw", accepts: "pw")) == 1, box.stored == nil else {
            return report(name, slug, false, "(stored a password for an unencrypted config)")
        }
        guard run(.set, access(box, encrypted: true, secret: "pw", accepts: "pw")) == 0, box.stored == "pw" else {
            return report(name, slug, false, "(the right password was not stored)")
        }
        guard run(.get, access(box, encrypted: true, secret: nil, accepts: "pw")) == 0, box.out == "pw\n" else {
            return report(name, slug, false, "(get did not print only the password: \(box.out))")
        }
        // doctor: plain ok; encrypted + nothing stored fail; stored + opens ok; stored + can't open fail.
        func doctor(encrypted: Bool, stored: Bool, dumpExit: Int32) -> DoctorCheck? {
            let env = fakeCLIEnvironment(
                runRclone: { args, _ in args.first == "config" ? (dumpExit, "", "") : (0, "rclone v1", "") },
                rclonePassword: RclonePasswordAccess(
                    isStored: { stored }, read: { nil }, store: { _ in true }, clear: { true },
                    readSecret: { _ in nil }, configIsEncrypted: { encrypted }, verify: { _ in true }))
            return SyncTrayCLI.doctorChecks(env: env).first { $0.name == "rclone config" }
        }
        guard doctor(encrypted: false, stored: false, dumpExit: 1)?.status == .ok,
              doctor(encrypted: true, stored: false, dumpExit: 1)?.status == .fail,
              doctor(encrypted: true, stored: true, dumpExit: 0)?.status == .ok,
              doctor(encrypted: true, stored: true, dumpExit: 1)?.status == .fail else {
            return report(name, slug, false, "(doctor matrix wrong)")
        }
        return report(name, slug, true)
    }


    /// AC-EC6: rclone's "can't open the encrypted config" failures are recognised (the banner
    /// then offers the password setting), get their own telemetry bucket ahead of
    /// `critical`, and a leaked `RCLONE_CONFIG_PASS` is redacted from diagnostic reports.
    private static func testEncryptedConfigErrorHandling() -> Bool {
        let name = "AC-EC6", slug = "encrypted-config-errors"
        let hits = [
            "Failed to load config file \"/Users/me/.config/rclone/rclone.conf\": unable to decrypt configuration: most likely wrong password",
            "CRITICAL: Couldn't decrypt configuration, most likely wrong password.",
            "Failed to configure: password command failed: exit status 1",
        ]
        for message in hits {
            guard SyncLogPatterns.isRcloneConfigPasswordError(message),
                  TelemetryService.categorizeError(message) == "config_decrypt_failed" else {
                return report(name, slug, false, "(not recognised: \(message))")
            }
        }
        for message in ["Failed to copy: permission denied", "directory not empty", "CRITICAL: bisync out of sync"] {
            guard !SyncLogPatterns.isRcloneConfigPasswordError(message) else {
                return report(name, slug, false, "(false positive: \(message))")
            }
        }
        // Remote names may contain spaces (rclone allows them); lines that aren't `name:` are
        // not remotes. Error text is kept out by reading stdout only after an exit-0 check.
        guard RcloneConfigService.parseRemoteNames("gdrive:\nsyn-sftp:\nmy nas:\n") == ["gdrive", "syn-sftp", "my nas"],
              RcloneConfigService.parseRemoteNames("not a remote\n:\n").isEmpty else {
            return report(name, slug, false, "(parseRemoteNames wrong)")
        }
        let raw = hits.joined(separator: "\n")
        guard SyncLogPatterns.friendlyRcloneError(raw) == SyncLogPatterns.rcloneConfigPasswordHint,
              SyncLogPatterns.friendlyRcloneError("directory not found") == "directory not found" else {
            return report(name, slug, false, "(friendlyRcloneError wrong)")
        }
        let redacted = DiagnosticRedactor.redact("RCLONE_CONFIG_PASS=hunter2 rclone lsd x:")
        guard !redacted.contains("hunter2") else {
            return report(name, slug, false, "(RCLONE_CONFIG_PASS leaked: \(redacted))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-RF1 — remote folder names with spaces survive the folder chooser

    /// The profile editor's folder dropdown used to split `rclone lsd` output on whitespace
    /// and keep the last token, so "My Folder" was offered as "Folder" — a different folder
    /// when one by that name also exists. Asserts the shared `lsf --dirs-only` parser keeps
    /// every name verbatim, and that the chooser and the wizard both list with it.
    private static func testRemoteFolderListingKeepsSpaces() -> Bool {
        let name = "AC-RF1", slug = "remote-folder-listing-keeps-spaces"
        let output = "Folder/\nMy Folder/\nMy  songs/\n trailing space /\r\n\n"
        let parsed = RcloneConfigService.parseDirectoryListing(output)
        let expected = [" trailing space ", "Folder", "My  songs", "My Folder"]
        guard parsed == expected else {
            return report(name, slug, false, "(parsed \(parsed), expected \(expected))")
        }
        guard let detailSource = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let configSource = readSourceFile("Services/RcloneConfigService.swift"),
              let chooser = extractFunctionBody(startingAt: "private func loadRemoteFolders()", in: detailSource),
              let wizard = extractFunctionBody(startingAt: "func listFolders(remote: String)", in: configSource) else {
            return report(name, slug, false, "(could not read the folder-listing call sites)")
        }
        for (site, body) in [("loadRemoteFolders", chooser), ("listFolders", wizard)] {
            guard body.contains("folderListingArguments("), body.contains("parseDirectoryListing("),
                  !body.contains("\"lsd\"") else {
                return report(name, slug, false, "(\(site) does not list with lsf + parseDirectoryListing)")
            }
        }
        guard let browser = extractFunctionBody(startingAt: "private func loadFolders()", in: detailSource) else {
            return report(name, slug, false, "(could not read RemoteFolderBrowserSheet.loadFolders)")
        }
        for (site, body) in [("loadRemoteFolders", chooser), ("listFolders", wizard), ("RemoteFolderBrowserSheet.loadFolders", browser)] {
            guard body.contains("drainPipes(") else {
                return report(name, slug, false, "(\(site) does not drain rclone's pipes concurrently)")
            }
        }
        if let failure = drainPipesFailure() {
            return report(name, slug, false, "(\(failure))")
        }
        return report(name, slug, true)
    }

    /// Runs a child that writes 300 KB to stderr and then 300 KB to stdout — far past
    /// the ~64 KB pipe buffer — and checks `drainPipes` returns both intact. A drain
    /// that reads one pipe to EOF first never returns; the 10 s wait turns that hang
    /// into a failure. Returns nil on success.
    private static func drainPipesFailure() -> String? {
        let size = 300_000
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "head -c \(size) /dev/zero | tr '\\0' e >&2; head -c \(size) /dev/zero | tr '\\0' o"]
        let outPipe = Pipe(), errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do { try proc.run() } catch { return "could not start /bin/sh: \(error)" }

        var drained: (out: Data, err: Data)?
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            drained = RcloneConfigService.drainPipes(stdout: outPipe, stderr: errPipe)
            done.signal()
        }
        guard done.wait(timeout: .now() + 10) == .success, let result = drained else {
            proc.terminate()
            return "drainPipes hung on a child writing >64 KB to both pipes"
        }
        proc.waitUntilExit()
        guard result.out == Data(repeating: UInt8(ascii: "o"), count: size),
              result.err == Data(repeating: UInt8(ascii: "e"), count: size) else {
            return "drainPipes lost data (stdout \(result.out.count) B, stderr \(result.err.count) B)"
        }
        return nil
    }

    // MARK: - AC-CLI12 — `remote folders` prints what the folder chooser shows

    /// `synctray remote folders` must list with the chooser's own rclone arguments
    /// (cert flag included) and parser, keep spaces in names, work with no profile,
    /// and surface rclone's error.
    private static func testCLIRemoteFolders() -> Bool {
        let name = "AC-CLI12", slug = "cli-remote-folders"
        guard case .success(.remoteFolders("nas:Music", true)) = SyncTrayCLI.parse(["remote", "folders", "nas:Music", "--json"]),
              case .failure = SyncTrayCLI.parse(["remote", "folders"]),
              case .failure = SyncTrayCLI.parse(["remote", "list", "nas"]),
              SyncTrayCLI.telemetryVerb(for: ["remote", "folders", "nas"]) == "remote-folders" else {
            return report(name, slug, false, "(parse or telemetry verb wrong)")
        }

        var seenArgs: [[String]] = []
        var out = ""
        let env = fakeCLIEnvironment(
            runRclone: { args, _ in seenArgs.append(args); return (0, "Folder/\nMy Folder/\n", "") },
            remoteSkipsCertCheck: { $0 == "nas" },
            stdout: { out += $0 }
        )
        guard SyncTrayCLI.run(.remoteFolders(target: "nas", json: false), env: env) == 0,
              seenArgs.last == ["lsf", "nas:", "--dirs-only", "--no-check-certificate"],
              out == "Folder\nMy Folder\n" else {
            return report(name, slug, false, "(text run: args \(seenArgs), out \(out.debugDescription))")
        }
        out = ""
        guard SyncTrayCLI.run(.remoteFolders(target: "other:A/B", json: true), env: env) == 0,
              seenArgs.last == ["lsf", "other:A/B", "--dirs-only"],
              let data = out.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data)) as? [String] == ["Folder", "My Folder"] else {
            return report(name, slug, false, "(json run: args \(seenArgs.last ?? []), out \(out.debugDescription))")
        }

        var err = ""
        let failing = fakeCLIEnvironment(runRclone: { _, _ in (1, "", "didn't find section in config file\n") },
                                         stderr: { err += $0 })
        guard SyncTrayCLI.run(.remoteFolders(target: "nope", json: false), env: failing) == 1,
              err.contains("didn't find section") else {
            return report(name, slug, false, "(rclone failure not surfaced: \(err.debugDescription))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-CLI14 — the CLI waits for its telemetry to be sent before exiting

    /// opentelemetry-swift 1.17.1 OTLP/HTTP exporters return from `export` before the
    /// request completes, so a CLI that exits right after `forceFlush()` sends nothing.
    /// `waitUntilIdle` must keep polling while requests are in flight and give up at the
    /// deadline; every exporter must send on the session `flushForExit` watches, and
    /// `flushForExit` must actually wait on it.
    private static func testCLITelemetryFlushWaitsForSend() -> Bool {
        let name = "AC-CLI14", slug = "cli-telemetry-flush-waits"

        // Drains: 2 in flight, then 1, then 0 → true after two sleeps.
        var pending = [2, 1, 0]
        var sleeps = 0
        let drained = TelemetryService.waitUntilIdle(
            deadline: .now() + 60,
            inFlight: { pending.isEmpty ? 0 : pending.removeFirst() },
            sleep: { _ in sleeps += 1 })
        guard drained, sleeps == 2 else {
            return report(name, slug, false, "(did not wait for in-flight requests: drained=\(drained) sleeps=\(sleeps))")
        }

        // Never drains: stops at the deadline instead of hanging the CLI.
        let start = DispatchTime.now()
        var ticks: UInt64 = 0
        let gaveUp = !TelemetryService.waitUntilIdle(
            deadline: start + .seconds(1),
            inFlight: { 1 },
            now: { ticks += 1; return start + .milliseconds(Int(ticks) * 300) },
            sleep: { _ in })
        guard gaveUp, ticks <= 5 else {
            return report(name, slug, false, "(did not stop at the deadline: ticks=\(ticks))")
        }

        guard let source = readSourceFile("Services/TelemetryService.swift") else {
            return report(name, slug, false, "(could not read TelemetryService.swift)")
        }
        let exporterSessions = source.components(separatedBy: "useSession: Self.exportSession").count - 1
        let flush = extractFunctionBody(startingAt: "func flushForExit(", in: source) ?? ""
        let quit = extractFunctionBody(startingAt: "func shutdown(", in: source) ?? ""
        guard exporterSessions == 3, flush.contains("waitUntilIdle("), quit.contains("waitUntilIdle(") else {
            return report(name, slug, false, "(exporters on the watched session: \(exporterSessions)/3; flushForExit waits: \(flush.contains("waitUntilIdle(")); shutdown waits: \(quit.contains("waitUntilIdle(")))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-ST1 — every app-wide setting is file- and CLI-controllable

    /// Every app-wide setting must be readable and writable through `settings.json`
    /// and `synctray settings`: the schema lists exactly the store's keys; string
    /// values are validated and normalized; an invalid file value is ignored, never
    /// applied; `settings set` validates every pair before writing any; and launch
    /// applies the file before rewriting it, so an edit made while the app was
    /// closed isn't discarded.
    private static func testAppSettingsCLIAndFile() -> Bool {
        let name = "AC-ST1", slug = "app-settings-cli-and-file"

        guard let schemaText = readSourceFile("Resources/Schemas/settings.schema.json"),
              let schema = (try? JSONSerialization.jsonObject(with: Data(schemaText.utf8))) as? [String: Any],
              let properties = schema["properties"] as? [String: Any],
              Set(properties.keys).subtracting(["$schema"]) == Set(AppSettingsFileStore.allKeyNames) else {
            return report(name, slug, false, "(settings.schema.json properties differ from AppSettingsFileStore keys)")
        }

        typealias Key = AppSettingsFileStore.StringKey
        let cases: [(Key, String, String?)] = [
            (.menuBarIconStyle, "Monochrome", "monochrome"),
            (.menuBarIconStyle, " custom ", "custom"),
            (.menuBarIconStyle, "neon", nil),
            (.menuBarIconStyle, "", nil),
            (.menuBarIconSyncingColor, "ff8800", "#FF8800"),
            (.menuBarIconSyncingColor, "#00aaFF", "#00AAFF"),
            (.menuBarIconIdleColor, "", ""),
            (.menuBarIconIdleColor, "#12345", nil),
            (.menuBarIconIdleColor, "blue", nil),
        ]
        for (key, raw, expected) in cases where key.normalize(raw) != expected {
            return report(name, slug, false, "(\(key.rawValue) normalize(\(raw.debugDescription)) = \(key.normalize(raw).debugDescription), want \(expected.debugDescription))")
        }

        let suiteName = "synctray.selftest.appsettings"
        guard let suite = UserDefaults(suiteName: suiteName) else {
            return report(name, slug, false, "(couldn't create a UserDefaults suite)")
        }
        suite.removePersistentDomain(forName: suiteName)
        suite.set("bogus", forKey: Key.menuBarIconStyle.rawValue)
        suite.set("#abcdef", forKey: Key.menuBarIconIdleColor.rawValue)
        let current = AppSettingsFileStore.currentStringSettings(defaults: suite)
        suite.removePersistentDomain(forName: suiteName)
        guard current == [.menuBarIconStyle: "color", .menuBarIconSyncingColor: "", .menuBarIconIdleColor: "#ABCDEF"] else {
            return report(name, slug, false, "(currentStringSettings didn't fall back / normalize: \(current))")
        }

        let dir = "\(selfTestRoot)/app-settings"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = "\(dir)/settings.json"
        let seed = #"{"debugLoggingEnabled":true,"launchAtLogin":true,"menuBarIconStyle":"neon","menuBarIconIdleColor":"00ff00","menuBarIconSyncingColor":7}"#
        FileManager.default.createFile(atPath: path, contents: Data(seed.utf8))
        guard AppSettingsFileStore.readStringSettings(at: path) == [.menuBarIconIdleColor: "#00FF00"] else {
            return report(name, slug, false, "(readStringSettings applied an invalid value: \(AppSettingsFileStore.readStringSettings(at: path)))")
        }
        guard AppSettingsFileStore.updateSettingsFile(
                values: ["menuBarIconStyle": "custom", "autoFixSyncIssues": false], isLoginItemEnabled: false, directory: dir),
              let written = FileManager.default.contents(atPath: path),
              let json = (try? JSONSerialization.jsonObject(with: written)) as? [String: Any],
              json["menuBarIconStyle"] as? String == "custom", json["autoFixSyncIssues"] as? Bool == false,
              json["launchAtLogin"] as? Bool == true, json["debugLoggingEnabled"] as? Bool == true,
              json["menuBarIconIdleColor"] as? String == "00ff00" else {
            return report(name, slug, false, "(updateSettingsFile(values:) didn't keep the other keys)")
        }

        guard case .success(.settings(.show(json: false))) = SyncTrayCLI.parse(["settings"]),
              case .success(.settings(.show(json: true))) = SyncTrayCLI.parse(["settings", "--json"]),
              case .success(.settings(.show(json: true))) = SyncTrayCLI.parse(["settings", "show", "--json"]),
              case .success(.settings(.get(key: "menuBarIconStyle"))) = SyncTrayCLI.parse(["settings", "get", "menuBarIconStyle"]),
              case .success(.settings(.set(let pairs))) = SyncTrayCLI.parse(["settings", "set", "menuBarIconIdleColor", "", "debugLoggingEnabled", "on"]),
              pairs == [ProfileAssignment(key: "menuBarIconIdleColor", value: ""), ProfileAssignment(key: "debugLoggingEnabled", value: "on")],
              case .failure = SyncTrayCLI.parse(["settings", "set", "menuBarIconStyle"]),
              case .failure = SyncTrayCLI.parse(["settings", "get"]),
              case .failure = SyncTrayCLI.parse(["settings", "frob"]),
              SyncTrayCLI.telemetryVerb(for: ["settings"]) == "settings-show",
              SyncTrayCLI.telemetryVerb(for: ["settings", "set", "x", "y"]) == "settings-set",
              SyncTrayCLI.telemetryVerb(for: ["settings", "frob"]) == "(other)" else {
            return report(name, slug, false, "(settings parse or telemetry verb wrong)")
        }

        var writes: [[String: AppSettingValue]] = []
        var out = "", err = ""
        var env = fakeCLIEnvironment(stdout: { out += $0 }, stderr: { err += $0 })
        env.readAppSettings = {
            ["debugLoggingEnabled": .bool(false), "menuBarIconStyle": .string("color"), "menuBarIconIdleColor": .string("")]
        }
        env.writeAppSettings = { writes.append($0); return nil }

        let bad = SyncTrayCLI.execute(["settings", "set", "debugLoggingEnabled", "true", "menuBarIconStyle", "neon"], env: env)
        guard bad == 65, writes.isEmpty, err.contains("color|monochrome|custom") else {
            return report(name, slug, false, "(a bad value didn't refuse before writing: exit \(bad), writes \(writes), err \(err.debugDescription))")
        }
        err = ""
        guard SyncTrayCLI.execute(["settings", "set", "nope", "1"], env: env) == 65, writes.isEmpty, err.contains("unknown setting") else {
            return report(name, slug, false, "(an unknown key wasn't refused)")
        }
        out = ""
        let ok = SyncTrayCLI.execute(["settings", "set", "menuBarIconSyncingColor", "ff8800", "debugLoggingEnabled", "yes"], env: env)
        guard ok == 0, writes == [["menuBarIconSyncingColor": .string("#FF8800"), "debugLoggingEnabled": .bool(true)]],
              out == "debugLoggingEnabled=true\nmenuBarIconSyncingColor=#FF8800\n" else {
            return report(name, slug, false, "(settings set wrote \(writes) / printed \(out.debugDescription))")
        }
        out = ""
        guard SyncTrayCLI.execute(["settings"], env: env) == 0,
              out == "debugLoggingEnabled=false\nmenuBarIconStyle=color\nmenuBarIconIdleColor=\n" else {
            return report(name, slug, false, "(settings show printed \(out.debugDescription))")
        }
        out = ""
        guard SyncTrayCLI.execute(["settings", "--json"], env: env) == 0,
              let shown = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any],
              shown["debugLoggingEnabled"] as? Bool == false, shown["menuBarIconStyle"] as? String == "color" else {
            return report(name, slug, false, "(settings --json printed \(out.debugDescription))")
        }
        out = ""
        guard SyncTrayCLI.execute(["settings", "get", "menuBarIconStyle"], env: env) == 0, out == "color\n",
              SyncTrayCLI.execute(["settings", "get", "nope"], env: env) == 65 else {
            return report(name, slug, false, "(settings get wrong: \(out.debugDescription))")
        }

        // Launch applies only keys changed outside the app since its last write.
        let snapshot: [String: Any] = [
            "debugLoggingEnabled": false, "autoFixSyncIssues": true, "telemetryEnabled": false, "launchAtLogin": false,
            "menuBarIconStyle": "color", "menuBarIconSyncingColor": "", "menuBarIconIdleColor": "",
        ]
        // (a) The banner turned usage data on without rewriting the file: the stale `false` must not apply.
        let bannerCase = AppSettingsFileStore.keysChangedSinceLastWrite(file: snapshot, snapshot: snapshot)
        // (b) The CLI's merge write changed one key and carried the rest as the file had them.
        var cliFile = snapshot
        cliFile["debugLoggingEnabled"] = true
        let cliCase = AppSettingsFileStore.keysChangedSinceLastWrite(file: cliFile, snapshot: snapshot)
        // (c) A hand edit while the app was closed; a re-cased color is not a change.
        var handSnapshot = snapshot
        handSnapshot["menuBarIconIdleColor"] = "#ABCDEF"
        var handFile = handSnapshot
        handFile["menuBarIconStyle"] = "Monochrome"
        handFile["menuBarIconIdleColor"] = "#abcdef"
        let handCase = AppSettingsFileStore.keysChangedSinceLastWrite(file: handFile, snapshot: handSnapshot)
        // (e) An invalid value never applies; a key missing from the snapshot counts as changed.
        var invalidFile = snapshot
        invalidFile["menuBarIconStyle"] = "neon"
        invalidFile["telemetryEnabled"] = "yes"
        var partialSnapshot = snapshot
        partialSnapshot["menuBarIconIdleColor"] = nil
        var newKeyFile = snapshot
        newKeyFile["menuBarIconIdleColor"] = "#00FF00"
        guard bannerCase.isEmpty,
              cliCase == ["debugLoggingEnabled"],
              handCase == ["menuBarIconStyle"],
              AppSettingsFileStore.keysChangedSinceLastWrite(file: cliFile, snapshot: nil).isEmpty,  // (d)
              AppSettingsFileStore.keysChangedSinceLastWrite(file: invalidFile, snapshot: snapshot).isEmpty,
              AppSettingsFileStore.keysChangedSinceLastWrite(file: newKeyFile, snapshot: partialSnapshot) == ["menuBarIconIdleColor"] else {
            return report(name, slug, false, "(launch change set wrong: banner \(bannerCase), cli \(cliCase), hand \(handCase))")
        }

        // The app's whole-file write stores a snapshot equal to the values it wrote.
        let snapshotSuite = "synctray.selftest.appsettings.snapshot"
        guard let snapshotDefaults = UserDefaults(suiteName: snapshotSuite) else {
            return report(name, slug, false, "(couldn't create a UserDefaults suite)")
        }
        snapshotDefaults.removePersistentDomain(forName: snapshotSuite)
        let snapshotDir = "\(dir)/snapshot"
        let writtenPath = AppSettingsFileStore.writeSettingsFile(isLoginItemEnabled: true, directory: snapshotDir, defaults: snapshotDefaults)
        var writtenValues = writtenPath.flatMap { AppSettingsFileStore.readSettingsFileJSON(at: $0) } ?? [:]
        writtenValues["$schema"] = nil
        let stored = AppSettingsFileStore.lastWrittenSnapshot(defaults: snapshotDefaults)
        snapshotDefaults.removePersistentDomain(forName: snapshotSuite)
        guard writtenPath != nil, let stored, Set(stored.keys) == Set(AppSettingsFileStore.allKeyNames),
              NSDictionary(dictionary: stored).isEqual(to: writtenValues),
              AppSettingsFileStore.keysChangedSinceLastWrite(file: writtenValues, snapshot: stored).isEmpty else {
            return report(name, slug, false, "(writeSettingsFile's snapshot \(String(describing: stored)) != written \(writtenValues))")
        }

        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              let decideAt = managerSource.range(of: "AppSettingsFileStore.keysChangedSinceLastWrite("),
              let applyAt = managerSource.range(
                of: "applySettingsFile(includeLoginItem: false, onlyKeys: changedOutsideApp)",
                range: decideAt.upperBound..<managerSource.endIndex),
              let rewriteAt = managerSource.range(of: "refreshSettingsFile()", range: applyAt.upperBound..<managerSource.endIndex),
              !managerSource[decideAt.upperBound..<rewriteAt.lowerBound].contains("func ") else {
            return report(name, slug, false, "(launch doesn't apply the outside-the-app changes in settings.json before rewriting it)")
        }
        // The live watcher path uses the same filter, then rewrites the file and snapshot.
        guard let liveBody = extractFunctionBody(startingAt: "func applyExternalSettingsEdit()", in: managerSource),
              let liveGuardAt = liveBody.range(of: "guard let file = AppSettingsFileStore.readSettingsFileJSON() else { return }"),
              let liveDecideAt = liveBody.range(
                of: "let changed = AppSettingsFileStore.keysChangedSinceLastWrite(",
                range: liveGuardAt.upperBound..<liveBody.endIndex),
              let liveApplyAt = liveBody.range(
                of: "applySettingsFile(includeLoginItem: true, onlyKeys: changed)",
                range: liveDecideAt.upperBound..<liveBody.endIndex),
              liveBody.range(of: "refreshSettingsFile()", range: liveApplyAt.upperBound..<liveBody.endIndex) != nil else {
            return report(name, slug, false, "(applyExternalSettingsEdit doesn't skip an unreadable file, then apply only the outside-the-app changes and rewrite settings.json)")
        }

        return report(name, slug, true)
    }

    // MARK: - AC-CLI13 — the CLI asks for the app's telemetry consent once, shares it

    /// The CLI's first-run question must only appear for a person at a terminal who
    /// hasn't answered in the app or the CLI, default to No, and record the answer
    /// through the shared setter; `telemetry on|off|status` must use the same state;
    /// a CLI write to settings.json must not touch the other keys (a running app
    /// would apply a flipped `launchAtLogin`); and CLI telemetry must carry
    /// `synctray.process.kind`.
    private static func testCLITelemetryConsent() -> Bool {
        let name = "AC-CLI13", slug = "cli-telemetry-consent"
        let unanswered = TelemetryConsentState(enabled: false, answered: false)

        func prompt(_ argv: [String], state: TelemetryConsentState, interactive: Bool, answer: String?) -> (asked: Bool, set: Bool?, err: String) {
            var asked = false, set: Bool? = nil, err = ""
            let env = fakeCLIEnvironment(
                telemetryConsent: { state },
                setTelemetryEnabled: { set = $0 },
                isInteractiveTerminal: { interactive },
                readLine: { asked = true; return answer },
                stderr: { err += $0 }
            )
            SyncTrayCLI.promptForTelemetryIfNeeded(argv, env: env)
            return (asked, set, err)
        }

        let yes = prompt(["status"], state: unanswered, interactive: true, answer: " Y ")
        guard yes.asked, yes.set == true, yes.err.contains(SyncTraySettings.telemetryConsentSummary), yes.err.contains("[y/N]") else {
            return report(name, slug, false, "(yes answer not recorded or copy differs: \(yes))")
        }
        for answer in ["", "n", "maybe", nil] as [String?] {
            let no = prompt(["status"], state: unanswered, interactive: true, answer: answer)
            guard no.asked, no.set == false else {
                return report(name, slug, false, "(answer \(answer.debugDescription) did not default to No: \(no))")
            }
        }
        let silent: [([String], TelemetryConsentState, Bool)] = [
            (["status"], unanswered, false),                                   // piped / agent / CI
            (["status"], TelemetryConsentState(enabled: false, answered: true), true),  // said no in the app
            (["status"], TelemetryConsentState(enabled: true, answered: true), true),   // already on
            (["help"], unanswered, true),
            (["telemetry", "on"], unanswered, true),
            (["stauts"], unanswered, true),                                     // typo: usage error only
        ]
        for (argv, state, interactive) in silent {
            let r = prompt(argv, state: state, interactive: interactive, answer: "y")
            guard !r.asked, r.set == nil, r.err.isEmpty else {
                return report(name, slug, false, "(prompted when it must not: \(argv) \(state) interactive=\(interactive))")
            }
        }

        guard case .success(.telemetry(.status(json: false))) = SyncTrayCLI.parse(["telemetry"]),
              case .success(.telemetry(.status(json: true))) = SyncTrayCLI.parse(["telemetry", "status", "--json"]),
              case .success(.telemetry(.set(enabled: true))) = SyncTrayCLI.parse(["telemetry", "on"]),
              case .success(.telemetry(.set(enabled: false))) = SyncTrayCLI.parse(["telemetry", "off"]),
              case .failure = SyncTrayCLI.parse(["telemetry", "maybe"]),
              SyncTrayCLI.telemetryVerb(for: ["telemetry"]) == "telemetry-status",
              SyncTrayCLI.telemetryVerb(for: ["telemetry", "off"]) == "telemetry-off" else {
            return report(name, slug, false, "(telemetry parse or verb wrong)")
        }
        var set: Bool? = nil, out = ""
        let env = fakeCLIEnvironment(
            telemetryConsent: { TelemetryConsentState(enabled: true, answered: true) },
            setTelemetryEnabled: { set = $0 },
            stdout: { out += $0 }
        )
        guard SyncTrayCLI.run(.telemetry(.set(enabled: false)), env: env) == 0, set == false else {
            return report(name, slug, false, "(telemetry off did not use the shared setter)")
        }
        out = ""
        guard SyncTrayCLI.run(.telemetry(.status(json: true)), env: env) == 0,
              let data = out.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Bool],
              json == ["asked": true, "enabled": true] else {
            return report(name, slug, false, "(status --json wrong: \(out.debugDescription))")
        }

        let dir = "\(selfTestRoot)/cli-telemetry-settings"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let seed = #"{"autoFixSyncIssues":false,"debugLoggingEnabled":true,"launchAtLogin":true,"telemetryEnabled":false}"#
        FileManager.default.createFile(atPath: "\(dir)/settings.json", contents: Data(seed.utf8))
        guard AppSettingsFileStore.updateSettingsFile(.telemetryEnabled, to: true, isLoginItemEnabled: false, directory: dir),
              let written = FileManager.default.contents(atPath: "\(dir)/settings.json"),
              let settings = (try? JSONSerialization.jsonObject(with: written)) as? [String: Bool],
              settings == ["autoFixSyncIssues": false, "debugLoggingEnabled": true, "launchAtLogin": true, "telemetryEnabled": true] else {
            return report(name, slug, false, "(settings.json update changed other keys)")
        }

        guard let cliSource = readSourceFile("CLI/SyncTrayCLI.swift"),
              let measured = extractFunctionBody(startingAt: "private static func runMeasured(", in: cliSource),
              let promptAt = measured.range(of: "promptForTelemetryIfNeeded("),
              let executeAt = measured.range(of: "execute(argv"),
              promptAt.lowerBound < executeAt.lowerBound,
              let dispatch = extractFunctionBody(startingAt: "static func dispatch(arguments:", in: cliSource),
              dispatch.contains("TelemetryService.processKind = \"cli\""),
              let telemetrySource = readSourceFile("Services/TelemetryService.swift"),
              telemetrySource.contains("\"synctray.process.kind\": .string(Self.processKind)"),
              let banner = readSourceFile("Views/Settings/TelemetryOptInBanner.swift"),
              banner.contains("SyncTraySettings.telemetryConsentSummary") else {
            return report(name, slug, false, "(prompt not before execute, process kind unset, or banner copy not shared)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-CLI15 — doctor judges a lock file by its holder's liveness

    /// `doctor`'s lock check (plan D4) must report a live holder as `ok` "sync running (PID n)"
    /// (or "mount running" for a Stream profile), a dead holder as `warn` "stale lock file (PID
    /// n not running)" while still exiting 0, `.pending` as `ok` "sync starting", an unparseable
    /// present lock as `warn` "stale lock file (no PID recorded)", and no lock file at all as
    /// `ok` "no stale lock" — never the old existence-only "stale lock file present".
    private static func testDoctorLockLiveness() -> Bool {
        let name = "AC-CLI15", slug = "doctor-lock-liveness"
        let alwaysAlive: (Int32) -> Bool = { _ in true }
        let neverAlive: (Int32) -> Bool = { _ in false }

        let live = SyncTrayCLI.lockCheck(label: "p", exists: true, contents: "4242", isMount: false, isAlive: alwaysAlive)
        guard live.status == .ok, live.detail == "sync running (PID 4242)" else {
            return report(name, slug, false, "(live PID did not report ok sync running: \(live))")
        }
        let liveMount = SyncTrayCLI.lockCheck(label: "p", exists: true, contents: "4242", isMount: true, isAlive: alwaysAlive)
        guard liveMount.status == .ok, liveMount.detail == "mount running (PID 4242)" else {
            return report(name, slug, false, "(live PID on a mount profile did not say mount running: \(liveMount))")
        }
        let dead = SyncTrayCLI.lockCheck(label: "p", exists: true, contents: "4242", isMount: false, isAlive: neverAlive)
        guard dead.status == .warn, dead.detail == "stale lock file (PID 4242 not running)" else {
            return report(name, slug, false, "(dead PID did not report warn stale: \(dead))")
        }
        let pending = SyncTrayCLI.lockCheck(label: "p", exists: true, contents: "pending", isMount: false, isAlive: neverAlive)
        guard pending.status == .ok, pending.detail == "sync starting" else {
            return report(name, slug, false, "(.pending did not report ok sync starting: \(pending))")
        }
        let unreadable = SyncTrayCLI.lockCheck(label: "p", exists: true, contents: "garbage", isMount: false, isAlive: neverAlive)
        guard unreadable.status == .warn, unreadable.detail == "stale lock file (no PID recorded)" else {
            return report(name, slug, false, "(unreadable holder did not report warn no PID: \(unreadable))")
        }
        let emptyContents = SyncTrayCLI.lockCheck(label: "p", exists: true, contents: nil, isMount: false, isAlive: neverAlive)
        guard emptyContents.status == .warn, emptyContents.detail == "stale lock file (no PID recorded)" else {
            return report(name, slug, false, "(present-but-unreadable lock did not report warn no PID: \(emptyContents))")
        }
        let absent = SyncTrayCLI.lockCheck(label: "p", exists: false, contents: nil, isMount: false, isAlive: alwaysAlive)
        guard absent.status == .ok, absent.detail == "no stale lock" else {
            return report(name, slug, false, "(absent lock did not report ok no stale lock: \(absent))")
        }
        // lockCheck must delegate liveness to SyncRunLock.isLive, so doctor and the app's
        // single-run guard can never disagree about whether a lock is live.
        guard let lockSource = readSourceFile("CLI/SyncTrayCLI.swift"),
              lockSource.contains("SyncRunLock.isLive(holder, isAlive: isAlive)") else {
            return report(name, slug, false, "(lockCheck no longer judges liveness via SyncRunLock.isLive)")
        }

        // Full doctor run: a dead-holder lock is a .warn, never a .fail, and exits 0.
        let profile = sampleProfile(isEnabled: false)
        let doctorEnv = fakeCLIEnvironment(
            runRclone: { args, _ in args.first == "version" ? (0, "rclone v1.66.0", "") : (0, "", "") },
            readProfiles: { [profile] },
            fileExists: { path in path == profile.configPath || path == profile.lockFilePath },
            schemaFilesPresent: { true },
            readFile: { path in path == profile.lockFilePath ? "99999999" : nil },
            processIsAlive: { _ in false }
        )
        let doctorChecks = SyncTrayCLI.doctorChecks(env: doctorEnv)
        guard doctorChecks.contains(where: { $0.status == .warn && $0.detail.contains("not running") }) else {
            return report(name, slug, false, "(a dead-PID lock did not surface as a warn in the full doctor report)")
        }
        guard SyncTrayCLI.run(.doctor, env: doctorEnv) == 0 else {
            return report(name, slug, false, "(a stale-but-dead lock should not fail the doctor run)")
        }

        guard let cliSource = readSourceFile("CLI/SyncTrayCLI.swift"),
              !cliSource.contains("\"stale lock file present\"") else {
            return report(name, slug, false, "(the old existence-only lock message is still present)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-CLI16 — doctor/test-remote probe with lsjson --stat, never lsd

    /// `remoteProbe` runs `lsjson --stat <remote>:<path>` (never `lsd`), treats exits 0/3/4 as
    /// reachable, reports the CLI's own watchdog-timeout sentinel as "timed out after 15s", and
    /// `rcloneFailureSummary` prefers an ERROR/CRITICAL stderr line over a NOTICE line (rclone's
    /// shared-client_id notice was previously echoed as "the error").
    private static func testRemoteProbePathScopedAndSummarized() -> Bool {
        let name = "AC-CLI16", slug = "remote-probe-path-scoped"
        var profile = sampleProfile()
        profile.rcloneRemote = "myremote:"
        profile.remotePath = "Some Path"

        var capturedArgs: [String] = []
        let okEnv = fakeCLIEnvironment(runRclone: { args, _ in capturedArgs = args; return (0, "{}", "") })
        let okProbe = SyncTrayCLI.remoteProbe(for: profile, env: okEnv)
        guard okProbe.reachable, !okProbe.pathMissing, okProbe.detail == "remote reachable",
              capturedArgs.contains("lsjson"), capturedArgs.contains("--stat"),
              capturedArgs.contains("myremote:Some Path"), !capturedArgs.contains("lsd") else {
            return report(name, slug, false, "(exit 0 did not probe with lsjson --stat: \(capturedArgs))")
        }

        for exit: Int32 in [3, 4] {
            let env = fakeCLIEnvironment(runRclone: { _, _ in (exit, "", "") })
            let probe = SyncTrayCLI.remoteProbe(for: profile, env: env)
            guard probe.reachable else {
                return report(name, slug, false, "(exit \(exit) was not treated as reachable)")
            }
            // A missing path stays visible: doctor renders `pathMissing` as a warning, not "ok".
            guard probe.pathMissing, probe.detail == "remote reachable, but path not found: Some Path" else {
                return report(name, slug, false, "(exit \(exit) did not flag the missing path: \(probe))")
            }
        }

        let timeoutEnv = fakeCLIEnvironment(runRclone: { _, _ in (CLIEnvironment.rcloneTimedOutExitCode, "", "") })
        let timeoutProbe = SyncTrayCLI.remoteProbe(for: profile, env: timeoutEnv)
        guard !timeoutProbe.reachable, timeoutProbe.detail == "remote unreachable: timed out after 15s" else {
            return report(name, slug, false, "(a watchdog timeout was not reported by name: \(timeoutProbe))")
        }

        let noticeAndError = """
            2026/10/19 09:00:00 NOTICE: Google drive root '': Auto set your own client_id
            2026/10/19 09:00:01 ERROR : : error listing: directory not found
            """
        let errorEnv = fakeCLIEnvironment(runRclone: { _, _ in (1, "", noticeAndError) })
        let errorProbe = SyncTrayCLI.remoteProbe(for: profile, env: errorEnv)
        guard !errorProbe.reachable, errorProbe.detail == "remote unreachable: ERROR : : error listing: directory not found" else {
            return report(name, slug, false, "(the NOTICE line was echoed instead of the ERROR line: \(errorProbe))")
        }

        let noticeOnly = "2026/10/19 09:00:00 NOTICE: Google drive root '': Auto set your own client_id"
        guard SyncTrayCLI.rcloneFailureSummary(stderr: noticeOnly) == nil else {
            return report(name, slug, false, "(a NOTICE-only stderr should summarize to nil)")
        }
        let noticeOnlyEnv = fakeCLIEnvironment(runRclone: { _, _ in (1, "", noticeOnly) })
        guard SyncTrayCLI.remoteProbe(for: profile, env: noticeOnlyEnv).detail == "remote unreachable: rclone exited 1" else {
            return report(name, slug, false, "(a NOTICE-only failure did not fall back to 'rclone exited N')")
        }

        var certArgs: [String] = []
        let certEnv = fakeCLIEnvironment(
            runRclone: { args, _ in certArgs = args; return (0, "", "") },
            remoteSkipsCertCheck: { $0 == "myremote" }
        )
        _ = SyncTrayCLI.remoteProbe(for: profile, env: certEnv)
        guard certArgs.contains("--no-check-certificate") else {
            return report(name, slug, false, "(remoteSkipsCertCheck was not honoured: \(certArgs))")
        }

        var emptyRemote = profile
        emptyRemote.rcloneRemote = ""
        let noRemoteProbe = SyncTrayCLI.remoteProbe(for: emptyRemote, env: fakeCLIEnvironment())
        guard !noRemoteProbe.reachable, noRemoteProbe.detail.contains("no remote configured") else {
            return report(name, slug, false, "(an empty remote did not report 'no remote configured': \(noRemoteProbe))")
        }

        // doctor and test-remote both route through the one probe — same args, never `lsd`.
        guard let cliSource = readSourceFile("CLI/SyncTrayCLI.swift"), !cliSource.contains("\"lsd\"") else {
            return report(name, slug, false, "(SyncTrayCLI.swift still references the old lsd probe)")
        }
        // End to end: a missing path is a doctor warning, never ok and never a failure.
        let missingPathProfile = sampleProfile(isEnabled: false)
        let missingPathEnv = fakeCLIEnvironment(
            runRclone: { args, _ in args.first == "version" ? (0, "rclone v1.66.0", "") : (3, "", "") },
            readProfiles: { [missingPathProfile] },
            fileExists: { $0 == missingPathProfile.configPath },
            schemaFilesPresent: { true }
        )
        let missingPathChecks = SyncTrayCLI.doctorChecks(env: missingPathEnv)
        guard missingPathChecks.contains(where: { $0.status == .warn && $0.detail.hasPrefix("remote reachable, but path not found") }),
              !missingPathChecks.contains(where: { $0.status == .fail }) else {
            return report(name, slug, false, "(doctor did not report a missing path as a warning: \(missingPathChecks))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SEC4 — the mount-mode file never lives in the shared /tmp

    /// The sync script writes the mode token with a plain `echo > "$MOUNT_MODE_PATH"`, which
    /// follows a symlink. In the world-writable `/tmp`, another local user could plant one at
    /// the predictable `synctray-mount-{shortId}.mode` name and have this user overwrite any
    /// file they can write. Asserts the path is in this user's own 0700 temp dir, never
    /// `/tmp`, and that an upgraded install's derived config naming the old `/tmp` path is
    /// flagged for the launch-time rewrite (and a current or pre-Cache-Only one is not).
    private static func testMountModeFileNotInSharedTmp() -> Bool {
        let name = "AC-SEC4", slug = "mount-mode-file-not-in-shared-tmp"
        let profile = sampleProfile()
        let path = profile.mountModePath
        guard !path.hasPrefix("/tmp/"), !path.hasPrefix("/private/tmp/") else {
            return report(name, slug, false, "(mode file is in shared /tmp: \(path))")
        }
        let tempDir = SyncProfile.privateTempDirectory
        let dirPrefix = tempDir.hasSuffix("/") ? tempDir : "\(tempDir)/"
        guard path == "\(dirPrefix)synctray-mount-\(profile.shortId).mode" else {
            return report(name, slug, false, "(mode file not in the per-user temp dir \(tempDir): \(path))")
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: tempDir),
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let perms = attrs[.posixPermissions] as? Int, perms & 0o077 == 0 else {
            return report(name, slug, false, "(per-user temp dir \(tempDir) is not owned by this user with mode 0700)")
        }
        func config(_ value: String?) -> Data? {
            var dict: [String: Any] = ["profileId": profile.id.uuidString]
            if let value { dict["mountModePath"] = value }
            return try? JSONSerialization.data(withJSONObject: dict)
        }
        let legacy = "/tmp/synctray-mount-\(profile.shortId).mode"
        guard SyncSetupService.derivedConfigHasStaleMountModePath(config(legacy), expected: path),
              !SyncSetupService.derivedConfigHasStaleMountModePath(config(path), expected: path),
              !SyncSetupService.derivedConfigHasStaleMountModePath(config(nil), expected: path),
              !SyncSetupService.derivedConfigHasStaleMountModePath(nil, expected: path) else {
            return report(name, slug, false, "(stale-derived-config detection wrong)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SEC5 — the sync-log and profile directories are owner-only

    /// The sync logs name every synced file and the profile JSON names remotes, local paths
    /// and extra rclone flags. Earlier versions created both directories with the default
    /// mode (0755), so on a Mac whose home folder other accounts can traverse, they could
    /// read them (CWE-276). Asserts the launch-time tighten drops group/other bits from a
    /// loose directory owned by this user, leaves an already-0700 directory, a symlink (and
    /// its target), a regular file and a missing path alone, and that the profile writer
    /// creates a new directory 0700. Also pins the once-per-launch call.
    private static func testLogAndProfileDirsOwnerOnly() -> Bool {
        let name = "AC-SEC5", slug = "log-and-profile-dirs-owner-only"
        let fm = FileManager.default
        let root = "\(selfTestRoot)/sec5-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }

        func makeDir(_ path: String, mode: Int) -> Bool {
            (try? fm.createDirectory(atPath: path, withIntermediateDirectories: true)) != nil
                && (try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: path)) != nil
        }
        func mode(_ path: String) -> Int? {
            ((try? fm.attributesOfItem(atPath: path))?[.posixPermissions] as? Int).map { $0 & 0o777 }
        }

        let loose = "\(root)/loose", tight = "\(root)/tight", target = "\(root)/target"
        let link = "\(root)/link", file = "\(root)/file", missing = "\(root)/missing"
        guard makeDir(loose, mode: 0o755), makeDir(tight, mode: 0o700), makeDir(target, mode: 0o755),
              (try? fm.createSymbolicLink(atPath: link, withDestinationPath: target)) != nil,
              fm.createFile(atPath: file, contents: nil, attributes: [.posixPermissions: 0o644]) else {
            return report(name, slug, false, "(could not create fixtures under \(root))")
        }

        guard SyncSetupService.tightenDirectoryIfLoose(atPath: loose), mode(loose) == 0o700 else {
            return report(name, slug, false, "(a 0755 directory was not tightened to 0700: \(String(describing: mode(loose))))")
        }
        guard !SyncSetupService.tightenDirectoryIfLoose(atPath: tight), mode(tight) == 0o700 else {
            return report(name, slug, false, "(an already-0700 directory was changed)")
        }
        guard !SyncSetupService.tightenDirectoryIfLoose(atPath: link), mode(target) == 0o755 else {
            return report(name, slug, false, "(a symlinked directory was followed and changed)")
        }
        guard !SyncSetupService.tightenDirectoryIfLoose(atPath: file), mode(file) == 0o644 else {
            return report(name, slug, false, "(a regular file was changed)")
        }
        guard !SyncSetupService.tightenDirectoryIfLoose(atPath: missing), !fm.fileExists(atPath: missing) else {
            return report(name, slug, false, "(a missing path was created or reported as tightened)")
        }

        let profilesDir = "\(root)/profiles"
        guard ProfileStore.writeProfileFile(sampleProfile(), in: profilesDir) != nil,
              mode(profilesDir) == 0o700 else {
            return report(name, slug, false, "(the profile writer created its directory with mode \(String(describing: mode(profilesDir))), not 0700)")
        }

        guard let appSource = readSourceFile("SyncTrayApp.swift"),
              appSource.contains("SyncSetupService.tightenPrivateDirectoriesIfLoose()") else {
            return report(name, slug, false, "(SyncTrayApp no longer tightens the directories at launch)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SEC6 — the Cache Only overlay root is owner-only

    /// The Cache Only overlay holds the contents of every file saved while in Cache Only,
    /// next to its upload manifest, partial-file list and writes cache, all under
    /// `{vfsCachePath}/synctray-overlay`. Earlier versions created that root with the
    /// default mode (0755) and rclone writes saved files 0644, so on a Mac whose home
    /// folder other accounts can traverse, they could read them (CWE-276). Asserts both
    /// Swift writers create the root 0700, that the generated script's Cache Only mount
    /// start leaves the root and the overlay 0700 both when it creates them and when an
    /// earlier version left them 0755, and pins the launch-time tighten.
    private static func testCacheOnlyOverlayOwnerOnly() -> Bool {
        let name = "AC-SEC6", slug = "cache-only-overlay-owner-only"
        let fm = FileManager.default
        let root = "\(selfTestRoot)/sec6-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        func mode(_ path: String) -> Int? {
            ((try? fm.attributesOfItem(atPath: path))?[.posixPermissions] as? Int).map { $0 & 0o777 }
        }

        let manifestProfile = mountFixtureProfile(localPath: "\(root)/m-mnt", cachePath: "\(root)/m-cache")
        guard OverlaySyncService.saveManifest([:], path: manifestProfile.overlayManifestPath),
              mode(manifestProfile.overlayRootPath) == 0o700 else {
            return report(name, slug, false, "(saveManifest created the overlay root with mode \(String(describing: mode(manifestProfile.overlayRootPath))), not 0700)")
        }
        let listProfile = mountFixtureProfile(localPath: "\(root)/l-mnt", cachePath: "\(root)/l-cache")
        guard (try? VFSCacheService.shared.writeCacheOnlyExcludeList(for: listProfile)) != nil,
              mode(listProfile.overlayRootPath) == 0o700 else {
            return report(name, slug, false, "(the exclude-list writer created the overlay root with mode \(String(describing: mode(listProfile.overlayRootPath))), not 0700)")
        }

        let local = "\(root)/mnt", cache = "\(root)/cache"
        try? fm.createDirectory(atPath: local, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: cache, withIntermediateDirectories: true)
        let profile = mountFixtureProfile(localPath: local, cachePath: cache, streamCacheOnly: true)
        // Cache Only writes a real file under ~/.config/synctray/profiles/ (see AC-CO1).
        defer { try? fm.removeItem(atPath: profile.cacheOnlyConfigPath) }
        for pass in ["created by the script", "left 0755 by an earlier version"] {
            let result = dryRunMountScript(profile: profile, rcloneConfig: "")
            guard result.mode == MountMode.cacheOnlyManual.rawValue else {
                return report(name, slug, false, "(\(pass): mode=\(result.mode ?? "nil") log=\(result.log))")
            }
            let modes = [profile.overlayRootPath, profile.overlayPath, profile.cacheOnlyCachePath].map(mode)
            guard modes == [0o700, 0o700, 0o700] else {
                return report(name, slug, false, "(\(pass): overlay root/overlay/writes cache modes \(modes), not 0700)")
            }
            for dir in [profile.overlayRootPath, profile.overlayPath] {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir)
            }
        }

        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              managerSource.contains("SyncSetupService.tightenDirectoryIfLoose(atPath: profile.overlayRootPath)") else {
            return report(name, slug, false, "(SyncManager no longer tightens the overlay root at launch)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SEC7 — a remote-named folder is revealed in Finder, never opened

    /// Clicking a Recent Changes row whose file is gone, and a file-change notification's
    /// "Open Directory" action, show a folder whose name came from the remote. `NSWorkspace.open`
    /// on a folder that is an `.app` bundle launches it, and rclone sets no quarantine flag, so
    /// a shared or compromised remote could get its app run by that click (CWE-829). This host
    /// can't drive LaunchServices, so it pins both call sites to `activateFileViewerSelecting`.
    private static func testRemoteNamedFolderRevealedNotOpened() -> Bool {
        let name = "AC-SEC7", slug = "remote-named-folder-revealed-not-opened"
        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              let finder = extractFunctionBody(startingAt: "func openFileInFinder(", in: managerSource),
              let appSource = readSourceFile("SyncTrayApp.swift"),
              let handler = extractFunctionBody(startingAt: "didReceive response: UNNotificationResponse", in: appSource) else {
            return report(name, slug, false, "(could not read openFileInFinder or the notification response handler)")
        }
        guard !finder.contains("NSWorkspace.shared.open("),
              finder.contains("activateFileViewerSelecting([URL(fileURLWithPath: parentDir)])") else {
            return report(name, slug, false, "(openFileInFinder opens the parent folder instead of revealing it)")
        }
        guard !handler.contains("NSWorkspace.shared.open("),
              handler.contains("activateFileViewerSelecting([url])") else {
            return report(name, slug, false, "(the Open Directory action opens the folder instead of revealing it)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-CO1 — Cache Only union config + command composition

    private static func testCacheOnlyUnionConfig() -> Bool {
        let root = "\(selfTestRoot)/co1-\(UUID().uuidString)"
        let local = "\(root)/mnt", cache = "\(root)/cache"
        try? FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)

        let profile = mountFixtureProfile(localPath: local, cachePath: cache, streamCacheOnly: true)
        // See AC-CK2's comment: Cache Only writes a REAL file under
        // ~/.config/synctray/profiles/ (by design — see CLAUDE.md). Clean it up so this
        // self-test leaves nothing behind outside the temp sandbox.
        defer { try? FileManager.default.removeItem(atPath: profile.cacheOnlyConfigPath) }
        let result = dryRunMountScript(profile: profile, rcloneConfig: "")

        guard result.mode == MountMode.cacheOnlyManual.rawValue else {
            return report("AC-CO1", "cache-only-union-config", false, "(mode=\(result.mode ?? "nil") output=\(result.output) log=\(result.log))")
        }
        guard let cmd = result.cmd else {
            return report("AC-CO1", "cache-only-union-config", false, "(no rendered command: \(result.output))")
        }
        guard cmd.contains("--config"), cmd.contains("--vfs-cache-mode writes"),
              cmd.contains("--volname"), !cmd.contains("--rc")
        else {
            return report("AC-CO1", "cache-only-union-config", false, "(command missing expected flags: \(cmd))")
        }
        guard argFollowing("--cache-dir", in: result.args) != cache else {
            return report("AC-CO1", "cache-only-union-config", false, "(cache-only mount reused the streaming --cache-dir)")
        }
        // Cache Only must use the same long dir-cache-time as streaming (1000h): its union
        // upstreams are local and static, so a short window only re-lists the tree and
        // surfaces as Finder "loading" — the opposite of "open files as if local".
        guard cmd.contains("--dir-cache-time 1000h"), !cmd.contains("--dir-cache-time 1m") else {
            return report("AC-CO1", "cache-only-union-config", false, "(cache-only should use --dir-cache-time 1000h, not a short window: \(cmd))")
        }

        let confPath = profile.cacheOnlyConfigPath
        guard let confText = try? String(contentsOfFile: confPath, encoding: .utf8) else {
            return report("AC-CO1", "cache-only-union-config", false, "(union config was not written)")
        }
        guard confText.contains("type = union"),
              confText.contains("action_policy = ff"), confText.contains("create_policy = ff"),
              confText.contains("search_policy = ff")
        else {
            return report("AC-CO1", "cache-only-union-config", false, "(union config missing expected keys: \(confText)")
        }
        guard let overlayRange = confText.range(of: profile.overlayPath),
              let dataRange = confText.range(of: "\(cache)/vfs/synology/Kaiju/KAIJU:ro"),
              overlayRange.lowerBound < dataRange.lowerBound
        else {
            return report("AC-CO1", "cache-only-union-config", false,
                          "(overlay upstream is not listed before the read-only cache upstream: \(confText))")
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: confPath)
        guard let perms = attrs?[.posixPermissions] as? NSNumber, perms.uint16Value & 0o777 == 0o600 else {
            return report("AC-CO1", "cache-only-union-config", false, "(union config is not 0600)")
        }

        // `bash -n` on the rendered SCRIPT file itself (syntax check only, never executes).
        let syntaxCheck = Process()
        syntaxCheck.executableURL = URL(fileURLWithPath: "/bin/bash")
        syntaxCheck.arguments = ["-n", result.scriptPath]
        let syntaxPipe = Pipe()
        syntaxCheck.standardError = syntaxPipe
        try? syntaxCheck.run()
        syntaxCheck.waitUntilExit()
        guard syntaxCheck.terminationStatus == 0 else {
            let errText = String(data: syntaxPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return report("AC-CO1", "cache-only-union-config", false, "(bash -n failed: \(errText))")
        }

        return report("AC-CO1", "cache-only-union-config", true)
    }

    // MARK: - AC-CO2 — real rclone against the generated union config + exclude list

    private static func testCacheOnlyUnionBehaviour() -> Bool {
        let root = "\(selfTestRoot)/co2-\(UUID().uuidString)"
        let local = "\(root)/mnt", cache = "\(root)/cache"
        let dataDir = "\(cache)/vfs/synology/Kaiju/KAIJU"
        let metaDir = "\(cache)/vfsMeta/synology/Kaiju/KAIJU"
        try? FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: true)

        // complete.txt: full byte-range coverage, Dirty:false — must SHOW.
        writeFile("\(dataDir)/complete.txt", "hello")
        writeFile("\(metaDir)/complete.txt", "{\"Size\":5,\"Rs\":[{\"Pos\":0,\"Size\":5}],\"Dirty\":false}")
        // dirty.txt: full coverage but Dirty:true — Dirty is deliberately ignored — must SHOW.
        writeFile("\(dataDir)/dirty.txt", "world")
        writeFile("\(metaDir)/dirty.txt", "{\"Size\":5,\"Rs\":[{\"Pos\":0,\"Size\":5}],\"Dirty\":true}")
        // partial.txt: sidecar covers only 4 of 10 bytes — must HIDE.
        writeFile("\(dataDir)/partial.txt", "0123456789")
        writeFile("\(metaDir)/partial.txt", "{\"Size\":10,\"Rs\":[{\"Pos\":0,\"Size\":4}],\"Dirty\":false}")
        // nometa.txt: no sidecar at all — must HIDE.
        writeFile("\(dataDir)/nometa.txt", "no sidecar here")

        let profile = mountFixtureProfile(localPath: local, cachePath: cache, streamCacheOnly: true)
        // See AC-CK2's comment: cleans up the REAL ~/.config/synctray/profiles/ file this
        // dry run writes (by design). Deferred to the end of this function since the direct
        // rclone calls below still need to read it.
        defer { try? FileManager.default.removeItem(atPath: profile.cacheOnlyConfigPath) }
        let result = dryRunMountScript(profile: profile, rcloneConfig: "")
        guard result.mode == MountMode.cacheOnlyManual.rawValue else {
            return report("AC-CO2", "cache-only-union-behaviour", false, "(fixture did not dry-run cache-only: \(result.output) log=\(result.log))")
        }

        guard let rclone = RcloneLocator.resolve() else {
            return report("AC-CO2", "cache-only-union-behaviour", false, "(rclone not found)")
        }
        func runRclone(_ args: [String]) -> (Int32, String, String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: rclone)
            p.arguments = args
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            do { try p.run() } catch { return (-1, "", "\(error)") }
            p.waitUntilExit()
            let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (p.terminationStatus, o, e)
        }

        let confArgs = ["--config", profile.cacheOnlyConfigPath]
        let excludeArgs = ["--exclude-from", profile.cacheOnlyExcludePath]

        // Complete + complete-dirty show; partial + missing-sidecar hide.
        let (lsExit, lsOut, lsErr) = runRclone(confArgs + excludeArgs + ["lsf", "synctray_cacheonly:"])
        guard lsExit == 0 else {
            return report("AC-CO2", "cache-only-union-behaviour", false, "(lsf failed: \(lsErr))")
        }
        let listed = Set(lsOut.split(separator: "\n").map(String.init))
        guard listed.contains("complete.txt"), listed.contains("dirty.txt"),
              !listed.contains("partial.txt"), !listed.contains("nometa.txt")
        else {
            return report("AC-CO2", "cache-only-union-behaviour", false, "(unexpected listing: \(listed))")
        }

        // Writes land in the overlay, never the read-only cache tree. `copyto` from a real
        // local source file, not `rcat` — `rcat` reads stdin, which this non-interactive
        // process has none of (`nothing to read from standard input`).
        let sourceFile = "\(root)/new-source.txt"
        writeFile(sourceFile, "new content")
        let (_, _, copyErr) = runRclone(confArgs + ["copyto", sourceFile, "synctray_cacheonly:new.txt"])
        guard FileManager.default.fileExists(atPath: "\(profile.overlayPath)/new.txt"),
              !FileManager.default.fileExists(atPath: "\(dataDir)/new.txt")
        else {
            return report("AC-CO2", "cache-only-union-behaviour", false, "(write did not land in the overlay: \(copyErr))")
        }

        // Deleting a base (read-only) file must fail.
        let (delExit, _, _) = runRclone(confArgs + ["deletefile", "synctray_cacheonly:complete.txt"])
        guard delExit != 0, FileManager.default.fileExists(atPath: "\(dataDir)/complete.txt") else {
            return report("AC-CO2", "cache-only-union-behaviour", false, "(deleting a read-only base file did not fail)")
        }

        return report("AC-CO2", "cache-only-union-behaviour", true)
    }

    // MARK: - AC-CO3 — app-written partial-file list + the script's fallback to it

    /// The app builds the same list the script does (escaping included), a failed walk
    /// never leaves a list behind, and when the script can't read the cache itself it uses
    /// the app's list — or mounts streaming when there is none, never Cache Only unfiltered.
    private static func testCacheOnlyAppWrittenList() -> Bool {
        let name = "AC-CO3", slug = "cache-only-app-written-list"
        // Pure helpers.
        guard VFSCacheService.cacheOnlyExcludeLine("a/[x]*{y}?.wav") == "/a/\\[x\\]\\*\\{y\\}\\?.wav",
              VFSCacheService.cacheOnlyExcludeLine("a\\b") == "/a\\\\b",
              VFSCacheService.cacheOnlyExcludeLines("plain.txt") == ["/plain.txt"],
              VFSCacheService.cacheOnlyExcludeLines("Caf\u{E9}.wav").count == 2
        else { return report(name, slug, false, "(line escaping / NFC-NFD forms)") }
        func meta(_ size: Int, _ ranges: [(Int, Int)], dirty: Bool = false) -> Data {
            let rs = ranges.map { "{\"Pos\":\($0.0),\"Size\":\($0.1)}" }.joined(separator: ",")
            return Data("{\"Size\":\(size),\"Rs\":[\(rs)],\"Dirty\":\(dirty)}".utf8)
        }
        let partial = [
            VFSCacheService.isPartialForCacheOnly(metaJSON: meta(5, [(0, 5)]), dataSize: 5),
            VFSCacheService.isPartialForCacheOnly(metaJSON: meta(5, [(0, 5)], dirty: true), dataSize: 5),
            VFSCacheService.isPartialForCacheOnly(metaJSON: meta(10, [(0, 4)]), dataSize: 10),
            VFSCacheService.isPartialForCacheOnly(metaJSON: meta(10, [(0, 4), (6, 4)]), dataSize: 10),
            VFSCacheService.isPartialForCacheOnly(metaJSON: meta(5, [(0, 5)]), dataSize: 7),
            VFSCacheService.isPartialForCacheOnly(metaJSON: nil, dataSize: 5),
            VFSCacheService.isPartialForCacheOnly(metaJSON: Data("junk".utf8), dataSize: 5),
        ]
        guard partial == [false, false, true, true, true, true, true] else {
            return report(name, slug, false, "(isPartialForCacheOnly=\(partial))")
        }

        let root = "\(selfTestRoot)/co3-\(UUID().uuidString)"
        let local = "\(root)/mnt", cache = "\(root)/cache"
        let dataDir = "\(cache)/vfs/synology/Kaiju/KAIJU"
        let metaDir = "\(cache)/vfsMeta/synology/Kaiju/KAIJU"
        try? FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: true)
        writeFile("\(dataDir)/complete.txt", "hello")
        writeFile("\(metaDir)/complete.txt", "{\"Size\":5,\"Rs\":[{\"Pos\":0,\"Size\":5}],\"Dirty\":false}")
        writeFile("\(dataDir)/sub/[take 1].wav", "0123456789")
        writeFile("\(metaDir)/sub/[take 1].wav", "{\"Size\":10,\"Rs\":[{\"Pos\":0,\"Size\":4}],\"Dirty\":false}")
        writeFile("\(dataDir)/nometa.txt", "no sidecar")
        let profile = mountFixtureProfile(localPath: local, cachePath: cache, streamCacheOnly: true)
        defer { try? FileManager.default.removeItem(atPath: profile.cacheOnlyConfigPath) }
        func readList() -> Set<String>? {
            (try? String(contentsOfFile: profile.cacheOnlyExcludePath, encoding: .utf8))
                .map { Set($0.split(separator: "\n").map(String.init)) }
        }

        // Parity: the app's list equals the one the script generates for the same cache.
        let written: Int
        do { written = try VFSCacheService.shared.writeCacheOnlyExcludeList(for: profile) } catch {
            return report(name, slug, false, "(app list write threw: \(error))")
        }
        guard written == 2, let appList = readList() else {
            return report(name, slug, false, "(app list count=\(written) list=\(String(describing: readList())))")
        }
        let expected: Set<String> = ["/sub/\\[take 1\\].wav", "/nometa.txt"]
        guard appList == expected else { return report(name, slug, false, "(app list=\(appList))") }
        let direct = dryRunMountScript(profile: profile, rcloneConfig: "")
        guard direct.mode == MountMode.cacheOnlyManual.rawValue, readList() == expected else {
            return report(name, slug, false, "(script list=\(String(describing: readList())) log=\(direct.log))")
        }

        // Make the cache unreadable below the root, as launchd's python3 sees an
        // external drive it has no privacy grant for.
        let locked = "\(dataDir)/sub"
        chmod(locked, 0o000)
        defer { chmod(locked, 0o755) }
        // The app's own walk fails too → throws and removes the list rather than keep one
        // it can't vouch for.
        guard (try? VFSCacheService.shared.writeCacheOnlyExcludeList(for: profile)) == nil,
              !FileManager.default.fileExists(atPath: profile.cacheOnlyExcludePath) else {
            return report(name, slug, false, "(failed app walk left a list behind)")
        }
        // No list + script can't read → streaming, not an unfiltered union mount.
        let noList = dryRunMountScript(profile: profile, rcloneConfig: "")
        guard noList.mode == MountMode.streaming.rawValue,
              noList.log.contains("Cache Only unavailable") else {
            return report(name, slug, false, "(no-list mode=\(noList.mode ?? "nil") log=\(noList.log))")
        }
        // An app-written list present → the script uses it as-is.
        writeFile(profile.cacheOnlyExcludePath, expected.sorted().joined(separator: "\n") + "\n")
        let fallback = dryRunMountScript(profile: profile, rcloneConfig: "")
        guard fallback.mode == MountMode.cacheOnlyManual.rawValue,
              fallback.log.contains("using the app-written partial-file list"),
              readList() == expected else {
            return report(name, slug, false, "(fallback mode=\(fallback.mode ?? "nil") log=\(fallback.log))")
        }

        // Refresh gate: always when missing; otherwise only mounted-streaming and due.
        let now = Date()
        let old = now.addingTimeInterval(-SyncManager.cacheOnlyListRefreshInterval - 1)
        func gate(_ exists: Bool, _ mounted: Bool, _ mode: MountMode?, busy: Bool = false, last: Date?) -> Bool {
            SyncManager.shouldRefreshCacheOnlyList(listExists: exists, isMounted: mounted, mode: mode,
                                                   inFlight: busy, lastWrite: last, now: now)
        }
        let gates = [
            gate(false, false, nil, last: now),               // missing → write even unmounted
            gate(true, true, .streaming, last: nil),          // first refresh this session
            gate(true, true, nil, last: old),                 // unknown mode = streaming, due
            gate(true, true, .streaming, last: now),          // not due
            gate(true, false, .streaming, last: old),         // unmounted: cache is static
            gate(true, true, .cacheOnlyManual, last: old),    // Cache Only: cache is static
            gate(false, true, .streaming, busy: true, last: nil),
        ]
        return report(name, slug, gates == [true, true, true, false, false, false, false], "(gates=\(gates))")
    }

    // MARK: - AC-AO1 — mount mode selection across the six fixture situations

    private static func testMountModeSelection() -> Bool {
        func scenario(
            _ label: String,
            reachable: Bool,
            overlayFile: String? = nil,
            dirtySidecar: Bool = false,
            streamCacheOnly: Bool = false
        ) -> String? {
            let root = "\(selfTestRoot)/ao1-\(UUID().uuidString)"
            let local = "\(root)/mnt", cache = "\(root)/cache"
            try? FileManager.default.createDirectory(atPath: local, withIntermediateDirectories: true)
            let profile = mountFixtureProfile(
                localPath: local, cachePath: cache, rcloneRemote: "synology:", streamCacheOnly: streamCacheOnly)
            // See AC-CK2's comment: any non-streaming outcome below writes a REAL file under
            // ~/.config/synctray/profiles/ (by design). Clean it up per scenario.
            defer { try? FileManager.default.removeItem(atPath: profile.cacheOnlyConfigPath) }
            if let overlayFile {
                writeFile("\(profile.overlayPath)/\(overlayFile)", "content")
            }
            if dirtySidecar {
                writeFile("\(profile.cacheOnlyCachePath)/vfsMeta/dirty.txt", "{\"Dirty\":true}")
            }
            let conf = reachable ? aliasRcloneConfig(name: "synology", path: "\(root)/reachable-target") : ""
            if reachable { try? FileManager.default.createDirectory(atPath: "\(root)/reachable-target", withIntermediateDirectories: true) }
            let result = dryRunMountScript(profile: profile, rcloneConfig: conf)
            return result.mode
        }

        let cases: [(String, String?, String?)] = [
            ("primary unreachable", MountMode.cacheOnlyOffline.rawValue,
             { scenario("offline", reachable: false) }()),
            ("reachable, empty overlay", MountMode.streaming.rawValue,
             { scenario("empty", reachable: true) }()),
            ("reachable, real overlay file", MountMode.cacheOnlyPending.rawValue,
             { scenario("pending", reachable: true, overlayFile: "note.txt") }()),
            ("reachable, only .DS_Store in overlay", MountMode.streaming.rawValue,
             { scenario("dsstore", reachable: true, overlayFile: ".DS_Store") }()),
            ("reachable, Dirty sidecar in writes cache", MountMode.cacheOnlyPending.rawValue,
             { scenario("dirty", reachable: true, dirtySidecar: true) }()),
            ("streamCacheOnly true", MountMode.cacheOnlyManual.rawValue,
             { scenario("manual", reachable: true, streamCacheOnly: true) }()),
        ]

        for (label, expected, actual) in cases {
            guard actual == expected else {
                return report("AC-AO1", "mount-mode-selection", false, "(\(label): expected \(expected), got \(actual ?? "nil"))")
            }
        }
        return report("AC-AO1", "mount-mode-selection", true)
    }

    // MARK: - AC-AO4 — mode selection retries a failed reachability probe

    private static func testMountProbeRetry() -> Bool {
        let fm = FileManager.default
        func fixture(_ label: String) -> (SyncProfile, String) {
            let root = "\(selfTestRoot)/ao4-\(label)-\(UUID().uuidString)"
            try? fm.createDirectory(atPath: "\(root)/mnt", withIntermediateDirectories: true)
            let profile = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache")
            return (profile, root)
        }

        // Still unreachable after every retry → Cache Only (offline), with each retry logged.
        let (down, _) = fixture("down")
        defer { try? fm.removeItem(atPath: down.cacheOnlyConfigPath) }
        let downResult = dryRunMountScript(profile: down, rcloneConfig: "")
        let retries = downResult.log.components(separatedBy: "retrying reachability probe").count - 1
        guard downResult.mode == MountMode.cacheOnlyOffline.rawValue, retries == 2 else {
            return report("AC-AO4", "mount-probe-retry", false,
                          "(unreachable primary: mode=\(downResult.mode ?? "nil") retries=\(retries) log=\(downResult.log))")
        }

        // The network comes up during the retry window (the login race): the first probe
        // fails because the alias points at a remote that isn't defined yet (a missing
        // target DIRECTORY would not do — the probe stats the profile's path and counts
        // not-found as reachable), and that remote is defined only once the script has
        // LOGGED its first retry — never on a wall-clock timer, which
        // raced slow script startup on CI (the target existed before the first probe, so it
        // streamed on attempt 1 with no retry at all). The retry gap only has to outlast
        // this poller's latency (50 ms ticks), so the second probe is guaranteed to find it.
        let (late, lateRoot) = fixture("late")
        defer { try? fm.removeItem(atPath: late.cacheOnlyConfigPath) }
        try? fm.removeItem(atPath: late.logPath)
        let target = "\(lateRoot)/late-target"
        try? fm.createDirectory(atPath: target, withIntermediateDirectories: true)
        let logPath = late.logPath
        let lateResult = dryRunMountScript(
            profile: late, rcloneConfig: aliasRcloneConfig(name: "synology", path: "network:"),
            probeRetryDelay: "2",
            whileRunning: { rcloneConfPath in
                DispatchQueue.global().async {
                    let deadline = Date().addingTimeInterval(30)
                    while Date() < deadline {
                        if let log = try? String(contentsOfFile: logPath, encoding: .utf8),
                           log.contains("retrying reachability probe") {
                            let upstream = aliasRcloneConfig(name: "synology", path: "network:")
                                + aliasRcloneConfig(name: "network", path: target)
                            try? upstream.write(toFile: rcloneConfPath, atomically: true, encoding: .utf8)
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                }
            })
        let lateRetries = lateResult.log.components(separatedBy: "retrying reachability probe").count - 1
        guard lateResult.mode == MountMode.streaming.rawValue,
              lateRetries == 1,
              lateResult.log.contains("reachable on attempt 2/3")
        else {
            return report("AC-AO4", "mount-probe-retry", false,
                          "(a primary that came up during the retry window did not stream on the retry: mode=\(lateResult.mode ?? "nil") retries=\(lateRetries) log=\(lateResult.log))")
        }
        return report("AC-AO4", "mount-probe-retry", true)
    }

    // MARK: - AC-AO2 — auto-resume decision + lsof busy-process parsing

    private static func testAutoResumeDecision() -> Bool {
        // Manual Cache Only is never a candidate, regardless of stability/busy state.
        guard SyncManager.autoResumeDecision(
            mode: .cacheOnlyManual, manualCacheOnly: true, primaryStable: true, blockingProcesses: []
        ) == .wait else {
            return report("AC-AO2", "auto-resume-decision", false, "(manual mode resumed automatically)")
        }
        // Streaming is never a candidate (nothing to resume FROM).
        guard SyncManager.autoResumeDecision(
            mode: .streaming, manualCacheOnly: false, primaryStable: true, blockingProcesses: []
        ) == .wait else {
            return report("AC-AO2", "auto-resume-decision", false, "(streaming mode was treated as resumable)")
        }
        // Automatic mode, primary not yet stable → wait.
        guard SyncManager.autoResumeDecision(
            mode: .cacheOnlyOffline, manualCacheOnly: false, primaryStable: false, blockingProcesses: []
        ) == .wait else {
            return report("AC-AO2", "auto-resume-decision", false, "(unstable primary resumed anyway)")
        }
        // Automatic, stable, nothing open → resume.
        guard SyncManager.autoResumeDecision(
            mode: .cacheOnlyOffline, manualCacheOnly: false, primaryStable: true, blockingProcesses: []
        ) == .resume else {
            return report("AC-AO2", "auto-resume-decision", false, "(stable + idle did not resume)")
        }
        guard SyncManager.autoResumeDecision(
            mode: .cacheOnlyPending, manualCacheOnly: false, primaryStable: true, blockingProcesses: []
        ) == .resume else {
            return report("AC-AO2", "auto-resume-decision", false, "(pending mode, stable + idle did not resume)")
        }
        // Automatic, stable, something open → notify (not resume, not silent wait).
        guard SyncManager.autoResumeDecision(
            mode: .cacheOnlyOffline, manualCacheOnly: false, primaryStable: true, blockingProcesses: ["Reaper"]
        ) == .notify else {
            return report("AC-AO2", "auto-resume-decision", false, "(busy mount resumed instead of notifying)")
        }

        // lsof -F pc parsing: 'p<pid>' lines are ignored, 'c<command>' lines are the answer,
        // and macOS's own indexing/preview daemons never count as "busy".
        let lsof = "p111\ncFinder\np222\ncmds\np333\ncReaper\np444\ncmdworker_shared\n"
        let blocking = SyncManager.blockingProcesses(lsofOutput: lsof)
        guard blocking == ["Reaper"] else {
            return report("AC-AO2", "auto-resume-decision", false, "(lsof parse: expected [Reaper], got \(blocking))")
        }
        guard SyncManager.blockingProcesses(lsofOutput: "") == [] else {
            return report("AC-AO2", "auto-resume-decision", false, "(empty lsof output produced blocking processes)")
        }

        // A FAILED busy check (lsof error/timeout → nil) must fail closed: we could not
        // confirm the mount is idle, so the user is asked instead of being remounted under.
        let failedBlockers = SyncManager.autoResumeBlockers(lsofOutput: nil)
        guard !failedBlockers.isEmpty,
              SyncManager.autoResumeDecision(
                  mode: .cacheOnlyOffline, manualCacheOnly: false, primaryStable: true,
                  blockingProcesses: failedBlockers) == .notify
        else {
            return report("AC-AO2", "auto-resume-decision", false, "(a failed lsof busy check resumed instead of notifying)")
        }
        // …while a check that ran and found nothing open still resumes.
        guard SyncManager.autoResumeDecision(
            mode: .cacheOnlyOffline, manualCacheOnly: false, primaryStable: true,
            blockingProcesses: SyncManager.autoResumeBlockers(lsofOutput: "")) == .resume
        else {
            return report("AC-AO2", "auto-resume-decision", false, "(an idle lsof result did not resume)")
        }

        // The raw lsof run → busy-check result mapping. `nil` exit = launch failure/timeout.
        func blockers(_ exit: Int32?, _ out: String, _ err: String) -> [String] {
            SyncManager.autoResumeBlockers(lsofOutput: SyncManager.lsofBusyCheckResult(
                terminationStatus: exit, stdout: out, stderr: err))
        }
        let failed = [SyncManager.busyCheckFailedBlocker]
        let mappingCases: [(String, [String], [String])] = [
            ("exit 1, empty stderr (nothing open)", [], blockers(1, "", "")),
            ("exit 1, whitespace-only stderr", [], blockers(1, "", " \n")),
            ("exit 1, stderr 'status error' (unreadable/stale mount)", failed,
             blockers(1, "", "lsof: status error on /Volumes/X: Stale NFS file handle\n")),
            ("exit 0, output", ["Reaper"], blockers(0, "p1\ncReaper\n", "")),
            ("exit 2", failed, blockers(2, "", "")),
            ("launch failure / timeout", failed, blockers(nil, "", "")),
        ]
        for (label, expected, actual) in mappingCases where actual != expected {
            return report("AC-AO2", "auto-resume-decision", false,
                          "(lsof mapping, \(label): expected \(expected), got \(actual))")
        }

        return report("AC-AO2", "auto-resume-decision", true)
    }

    // MARK: - AC-AO3 — Resume Syncing while unreachable hands off to automatic resume

    private static func testResumeWhileUnreachableHandOff() -> Bool {
        // A running MANUAL Cache Only mount must become an automatic candidate, or the
        // recovery monitor (which only considers automatic modes) never resumes it.
        guard let next = SyncManager.mountModeAfterResumeWhileUnreachable(current: .cacheOnlyManual),
              next.isCacheOnly, next.isAutomatic,
              SyncManager.autoResumeDecision(
                  mode: next, manualCacheOnly: false, primaryStable: true, blockingProcesses: []) == .resume
        else {
            return report("AC-AO3", "resume-while-unreachable-handoff", false,
                          "(manual Cache Only was not handed to automatic resume)")
        }
        // Nothing to relabel: not mounted, streaming, or already automatic.
        guard SyncManager.mountModeAfterResumeWhileUnreachable(current: nil) == nil,
              SyncManager.mountModeAfterResumeWhileUnreachable(current: .streaming) == nil,
              SyncManager.mountModeAfterResumeWhileUnreachable(current: .cacheOnlyPending) == nil,
              SyncManager.mountModeAfterResumeWhileUnreachable(current: .cacheOnlyOffline) == nil
        else {
            return report("AC-AO3", "resume-while-unreachable-handoff", false,
                          "(a non-manual mode was relabelled)")
        }
        return report("AC-AO3", "resume-while-unreachable-handoff", true)
    }

    // MARK: - AC-OU1 — overlay upload planner (pure decision matrix)

    private static func testOverlayUploadPlan() -> Bool {
        let now = Date()
        let file = OverlaySyncService.OverlayFile(
            relativePath: "notes.txt", absolutePath: "/tmp/notes.txt", size: 100, modificationDate: now)

        // No manifest entry, no remote entry at all → plain upload (brand new file).
        guard OverlaySyncService.plan(file: file, manifestEntry: nil, expected: nil, remote: nil, now: now)
            == .upload(dest: "notes.txt")
        else {
            return report("AC-OU1", "overlay-upload-plan", false, "(new file did not plan as a plain upload)")
        }

        // Remote has SOMETHING there, but we have no fingerprint to compare against → conflict
        // (safe direction: never silently overwrite an unknown remote version).
        let remoteState = OverlaySyncService.RemoteState(size: 999, modTime: now)
        guard case .uploadConflict(dest: "notes.txt") = OverlaySyncService.plan(
            file: file, manifestEntry: nil, expected: nil, remote: remoteState, now: now)
        else {
            return report("AC-OU1", "overlay-upload-plan", false, "(unparseable expected + present remote did not conflict)")
        }

        // Remote matches the expected fingerprint (size + modtime within 1s) → plain upload.
        let expected = OverlaySyncService.RemoteState(size: 999, modTime: now)
        let matchingRemote = OverlaySyncService.RemoteState(size: 999, modTime: now.addingTimeInterval(0.5))
        guard OverlaySyncService.plan(file: file, manifestEntry: nil, expected: expected, remote: matchingRemote, now: now)
            == .upload(dest: "notes.txt")
        else {
            return report("AC-OU1", "overlay-upload-plan", false, "(matching fingerprint within 1s did not plan as upload)")
        }

        // Remote diverges from expected → conflict.
        let divergedRemote = OverlaySyncService.RemoteState(size: 999, modTime: now.addingTimeInterval(60))
        guard case .uploadConflict(dest: "notes.txt") = OverlaySyncService.plan(
            file: file, manifestEntry: nil, expected: expected, remote: divergedRemote, now: now)
        else {
            return report("AC-OU1", "overlay-upload-plan", false, "(diverged remote fingerprint did not conflict)")
        }

        // Manifest entry matches the file exactly (size + modtime within 1s) → already uploaded.
        let matchingManifest = OverlaySyncService.ManifestEntry(
            localSize: 100, localModTime: now.addingTimeInterval(0.4), remoteSize: 100, remoteModTime: now,
            uploadedAs: "notes.txt", uploadedAt: now)
        guard OverlaySyncService.plan(file: file, manifestEntry: matchingManifest, expected: nil, remote: nil, now: now)
            == .alreadyUploaded
        else {
            return report("AC-OU1", "overlay-upload-plan", false, "(matching manifest entry was not alreadyUploaded)")
        }
        // A manifest entry that no longer matches (file changed since) must NOT short-circuit.
        let staleManifest = OverlaySyncService.ManifestEntry(
            localSize: 50, localModTime: now.addingTimeInterval(-500), remoteSize: 50, remoteModTime: now,
            uploadedAs: "notes.txt", uploadedAt: now)
        guard OverlaySyncService.plan(file: file, manifestEntry: staleManifest, expected: nil, remote: nil, now: now)
            != .alreadyUploaded
        else {
            return report("AC-OU1", "overlay-upload-plan", false, "(stale manifest entry was still alreadyUploaded)")
        }

        // Conflict naming: stem.sync-conflict-YYYYMMDD-HHMMSS.ext, with -2/-3 disambiguation.
        let date = Date(timeIntervalSince1970: 1_700_000_000)  // 2023-11-14 22:13:20 UTC
        let name1 = OverlaySyncService.conflictName(for: "docs/report.txt", date: date) { _ in false }
        guard name1.hasPrefix("docs/report.sync-conflict-"), name1.hasSuffix(".txt") else {
            return report("AC-OU1", "overlay-upload-plan", false, "(conflict name shape wrong: \(name1))")
        }
        var seen = Set<String>()
        let name2 = OverlaySyncService.conflictName(for: "docs/report.txt", date: date) { seen.contains($0) || $0 == name1 }
        seen.insert(name1)
        guard name2 != name1, name2.contains("-2") else {
            return report("AC-OU1", "overlay-upload-plan", false, "(conflict name did not disambiguate: \(name1) vs \(name2))")
        }

        // Ignore list: Finder/rclone noise never counts as overlay content.
        guard OverlaySyncService.isIgnored(name: ".DS_Store"), OverlaySyncService.isIgnored(name: "._resource"),
              OverlaySyncService.isIgnored(name: "half.partial"), !OverlaySyncService.isIgnored(name: "real.txt")
        else {
            return report("AC-OU1", "overlay-upload-plan", false, "(ignore list matching is wrong)")
        }
        let scanDir = "\(selfTestRoot)/ou1-scan-\(UUID().uuidString)"
        writeFile("\(scanDir)/.DS_Store", "junk")
        writeFile("\(scanDir)/real.txt", "content")
        let scanned = OverlaySyncService.scan(overlayPath: scanDir)
        guard scanned.map({ $0.relativePath }) == ["real.txt"] else {
            return report("AC-OU1", "overlay-upload-plan", false, "(scan did not skip ignored names: \(scanned))")
        }

        return report("AC-OU1", "overlay-upload-plan", true)
    }

    /// Minimal in-process `OverlayRemoteClient` for engine-level tests that need
    /// deterministic control over listing/upload outcomes (a real network failure isn't
    /// reproducible hermetically) — `run()`'s decision/bookkeeping logic is under test here,
    /// not rclone's wire behaviour (that's AC-OU2/AC-CO2's job against real rclone).
    private final class FakeOverlayRemoteClient: OverlaySyncService.OverlayRemoteClient {
        var filesByDir: [String: [OverlaySyncService.RemoteEntry]] = [:]
        var failUploadsFor: Set<String> = []
        var failListingFor: Set<String> = []
        var uploadCount = 0
        func listFiles(remoteDir: String) -> Result<[OverlaySyncService.RemoteEntry], OverlaySyncService.OverlayUploadError> {
            if failListingFor.contains(remoteDir) { return .failure(.rcloneFailed(exitCode: 1)) }
            return .success(filesByDir[remoteDir] ?? [])
        }
        func upload(localPath: String, remoteDestination: String, expectedSize: Int64)
            -> Result<OverlaySyncService.RemoteState?, OverlaySyncService.OverlayUploadError> {
            uploadCount += 1
            if failUploadsFor.contains(localPath) { return .failure(.rcloneFailed(exitCode: 1)) }
            return .success(nil)
        }
    }

    // MARK: - AC-OU2 — overlay sync-back (drain)

    private static func testOverlaySyncBack() -> Bool {
        let root = "\(selfTestRoot)/ou2-\(UUID().uuidString)"
        let profile = mountFixtureProfile(
            localPath: "\(root)/mnt", cachePath: "\(root)/cache", remotePath: "")
        let overlay = profile.overlayPath
        let dataDir = "\(root)/cache/vfs/synology"
        let metaDir = "\(root)/cache/vfsMeta/synology"

        writeFile("\(overlay)/new.txt", "brand new")
        writeFile("\(overlay)/dirtybase.txt", "edited while cache-only")
        writeFile("\(dataDir)/dirtybase.txt", "original streamed copy")
        writeFile("\(metaDir)/dirtybase.txt", "{\"Size\":23,\"Dirty\":true,\"Fingerprint\":\"23,2024-01-01 00:00:00 +0000 UTC\"}")

        let client = FakeOverlayRemoteClient()
        client.filesByDir[""] = [
            OverlaySyncService.RemoteEntry(name: "dirtybase.txt", size: 23, modTime: Date(timeIntervalSince1970: 1_704_067_200)),
        ]
        let service = OverlaySyncService()
        let result1 = await_ { await service.run(
            profile: profile, remoteBase: "testremote:", mode: .drain, transport: "primary", client: client) }

        guard result1.uploaded >= 1 else {
            return report("AC-OU2", "overlay-sync-back", false, "(new.txt was not uploaded: \(result1))")
        }
        guard !FileManager.default.fileExists(atPath: "\(overlay)/new.txt"),
              !FileManager.default.fileExists(atPath: "\(overlay)/dirtybase.txt")
        else {
            return report("AC-OU2", "overlay-sync-back", false, "(uploaded overlay files were not deleted after verify)")
        }
        // dirtybase.txt's remote fingerprint MATCHED the recorded expected state (not a
        // conflict) — but the base cache entry is Dirty (an unsynced streaming recording),
        // so it must survive the drain untouched.
        guard FileManager.default.fileExists(atPath: "\(dataDir)/dirtybase.txt"),
              FileManager.default.fileExists(atPath: "\(metaDir)/dirtybase.txt")
        else {
            return report("AC-OU2", "overlay-sync-back", false, "(a Dirty base cache entry was deleted by the drain)")
        }

        // Conflict path: remote has a DIFFERENT, unexpected version → conflict copy, original
        // remote entry untouched (simulated by the fake: only the conflict-named upload is
        // ever attempted, never the plain name).
        writeFile("\(overlay)/edited.txt", "my local edit")
        client.filesByDir[""] = [
            OverlaySyncService.RemoteEntry(name: "edited.txt", size: 999, modTime: Date()),
        ]
        let result2 = await_ { await service.run(
            profile: profile, remoteBase: "testremote:", mode: .drain, transport: "primary", client: client) }
        guard result2.conflicts == 1 else {
            return report("AC-OU2", "overlay-sync-back", false, "(unexpected remote version did not upload as a conflict: \(result2))")
        }

        // Failed upload: retained in the overlay, remainingPending reflects it, and a RERUN
        // (once the failure clears) picks it up and finishes the job — resumable, not lost.
        writeFile("\(overlay)/willfail.txt", "not yet uploaded")
        // Keyed on the RESOLVED (realpath'd) form: `scan()` reports `absolutePath` resolved
        // (see its doc comment — `/var`/`/tmp` are real symlinks Foundation's own path APIs
        // leave unresolved), so the unresolved `overlay` string here would never match what
        // `run()` actually passes to `upload(localPath:...)`.
        client.failUploadsFor.insert("\(OverlaySyncService.canonicalPath(overlay))/willfail.txt")
        client.filesByDir[""] = []
        let result3 = await_ { await service.run(
            profile: profile, remoteBase: "testremote:", mode: .drain, transport: "primary", client: client) }
        guard result3.failed == 1, FileManager.default.fileExists(atPath: "\(overlay)/willfail.txt"),
              result3.remainingPending >= 1
        else {
            return report("AC-OU2", "overlay-sync-back", false, "(failed upload was not retained: \(result3))")
        }
        client.failUploadsFor.removeAll()
        let result4 = await_ { await service.run(
            profile: profile, remoteBase: "testremote:", mode: .drain, transport: "primary", client: client) }
        guard result4.uploaded == 1, !FileManager.default.fileExists(atPath: "\(overlay)/willfail.txt") else {
            return report("AC-OU2", "overlay-sync-back", false, "(rerun after the failure cleared did not finish the upload)")
        }

        return report("AC-OU2", "overlay-sync-back", true)
    }

    // MARK: - AC-OU5 — a failed remote listing never falls through to a plain upload

    private static func testOverlayListingFailure() -> Bool {
        let fm = FileManager.default
        let root = "\(selfTestRoot)/ou5-\(UUID().uuidString)"
        let profile = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache", remotePath: "")
        let overlay = profile.overlayPath
        writeFile("\(overlay)/Project/take.wav", "recorded while offline")

        // Listing of the file's remote directory fails → not uploaded, not deleted, failed.
        let client = FakeOverlayRemoteClient()
        client.failListingFor.insert("Project")
        let service = OverlaySyncService()
        let failed = await_ { await service.run(
            profile: profile, remoteBase: "testremote:", mode: .drain, transport: "primary", client: client) }
        guard client.uploadCount == 0, failed.failed == 1, failed.uploaded == 0,
              fm.fileExists(atPath: "\(overlay)/Project/take.wav"), failed.remainingPending >= 1
        else {
            return report("AC-OU5", "overlay-listing-failure", false,
                          "(a failed listing still uploaded or dropped the file: \(failed), calls=\(client.uploadCount))")
        }

        // Real rclone: a remote directory that doesn't exist yet (folder created offline)
        // lists as empty, NOT as a failure — the file uploads and the drain deletes it.
        guard RcloneLocator.resolve() != nil else {
            return report("AC-OU5", "overlay-listing-failure", false, "(rclone not found)")
        }
        let remoteRoot = "\(root)/remote"
        try? fm.createDirectory(atPath: remoteRoot, withIntermediateDirectories: true)
        let real = OverlaySyncService.ProductionOverlayRemoteClient(remoteName: ":local", remotePath: remoteRoot)
        guard case .success(let entries) = real.listFiles(remoteDir: "Project"), entries.isEmpty else {
            return report("AC-OU5", "overlay-listing-failure", false, "(a missing remote directory did not list as empty)")
        }
        let uploaded = await_ { await service.run(
            profile: profile, remoteBase: ":local:\(remoteRoot)", mode: .drain, transport: "primary", client: real) }
        guard uploaded.uploaded == 1, uploaded.failed == 0,
              (try? String(contentsOfFile: "\(remoteRoot)/Project/take.wav")) == "recorded while offline",
              !fm.fileExists(atPath: "\(overlay)/Project/take.wav")
        else {
            return report("AC-OU5", "overlay-listing-failure", false,
                          "(a new offline folder did not upload: \(uploaded))")
        }
        return report("AC-OU5", "overlay-listing-failure", true)
    }

    // MARK: - AC-OU6 — Upload Now records the remote's real post-upload state

    private static func testUploadNowManifestRemoteState() -> Bool {
        let fm = FileManager.default
        let root = "\(selfTestRoot)/ou6-\(UUID().uuidString)"
        let profile = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache", remotePath: "")
        let overlay = profile.overlayPath
        let remoteRoot = "\(root)/remote"
        try? fm.createDirectory(atPath: remoteRoot, withIntermediateDirectories: true)
        guard RcloneLocator.resolve() != nil else {
            return report("AC-OU6", "upload-now-manifest-remote-state", false, "(rclone not found)")
        }
        let client = OverlaySyncService.ProductionOverlayRemoteClient(remoteName: ":local", remotePath: remoteRoot)
        let service = OverlaySyncService()
        let remoteBase = ":local:\(remoteRoot)"

        // Upload Now (keep) a file last written an hour ago; copyto preserves that modtime.
        let old = Date().addingTimeInterval(-3600)
        writeFile("\(overlay)/mix.txt", "first take")
        try? fm.setAttributes([.modificationDate: old], ofItemAtPath: "\(overlay)/mix.txt")
        let first = await_ { await service.run(
            profile: profile, remoteBase: remoteBase, mode: .keep, transport: "primary", client: client) }
        guard first.uploaded == 1 else {
            return report("AC-OU6", "upload-now-manifest-remote-state", false, "(initial Upload Now failed: \(first))")
        }

        // Edit it locally; the REMOTE is untouched since our own upload. The next run must
        // see "remote unchanged since we uploaded" → a normal upload, not a conflict copy.
        writeFile("\(overlay)/mix.txt", "second take, longer")
        try? fm.setAttributes([.modificationDate: old.addingTimeInterval(60)], ofItemAtPath: "\(overlay)/mix.txt")
        let second = await_ { await service.run(
            profile: profile, remoteBase: remoteBase, mode: .keep, transport: "primary", client: client) }
        let conflictCopies = ((try? fm.contentsOfDirectory(atPath: remoteRoot)) ?? []).filter { $0.contains("sync-conflict") }
        guard second.uploaded == 1, second.conflicts == 0, conflictCopies.isEmpty,
              (try? String(contentsOfFile: "\(remoteRoot)/mix.txt")) == "second take, longer"
        else {
            return report("AC-OU6", "upload-now-manifest-remote-state", false,
                          "(an edit after Upload Now was planned as a conflict: \(second), copies=\(conflictCopies))")
        }
        return report("AC-OU6", "upload-now-manifest-remote-state", true)
    }

    // MARK: - AC-OU7 — a remote listing never hides a file the planner must not overwrite

    private static func testOverlayListingParse() -> Bool {
        typealias Client = OverlaySyncService.ProductionOverlayRemoteClient
        let whole = Date(timeIntervalSince1970: 1_790_456_054)  // 2026-09-26T20:54:14Z
        // rclone prints up to nine fractional digits and drops trailing zeros.
        let cases: [(String, Date)] = [
            ("2026-09-26T20:54:14Z", whole),
            ("2026-09-26T22:54:14+02:00", whole),
            ("2026-09-26T22:54:14.123456789+02:00", whole.addingTimeInterval(0.123)),
            ("2026-09-26T20:54:14.5Z", whole.addingTimeInterval(0.5)),
        ]
        for (raw, expected) in cases {
            guard let got = Client.parseModTime(raw), abs(got.timeIntervalSince(expected)) < 0.002 else {
                return report("AC-OU7", "overlay-listing-parse", false,
                              "(ModTime \(raw) parsed as \(String(describing: Client.parseModTime(raw))))")
            }
        }

        // An entry whose ModTime can't be read stays in the listing, and plans as a conflict
        // copy rather than a plain upload over the remote file.
        let listing = #"[{"Path":"a.txt","Name":"a.txt","Size":5,"ModTime":"not a time","IsDir":false}]"#
        guard let entries = Client.parseListing(listing), entries.count == 1,
              let entry = entries.first, entry.name == "a.txt", entry.modTime == .distantPast else {
            return report("AC-OU7", "overlay-listing-parse", false, "(an entry with an unreadable ModTime was dropped)")
        }
        let file = OverlaySyncService.OverlayFile(
            relativePath: "a.txt", absolutePath: "/tmp/a.txt", size: 7, modificationDate: whole)
        let expected = OverlaySyncService.RemoteState(size: 5, modTime: whole)
        let remote = OverlaySyncService.RemoteState(size: entry.size, modTime: entry.modTime)
        guard case .uploadConflict = OverlaySyncService.plan(
            file: file, manifestEntry: nil, expected: expected, remote: remote, now: whole) else {
            return report("AC-OU7", "overlay-listing-parse", false, "(an unreadable remote ModTime did not plan as a conflict)")
        }

        // Output that isn't a JSON array says nothing about the remote: a failure, not "empty".
        guard Client.parseListing("rclone: something went wrong") == nil,
              Client.parseListing("[]")?.isEmpty == true else {
            return report("AC-OU7", "overlay-listing-parse", false, "(unparseable lsjson output read as an empty directory)")
        }
        return report("AC-OU7", "overlay-listing-parse", true)
    }

    // MARK: - AC-OU3 — Upload Now (keep mode)

    private static func testOverlayUploadNow() -> Bool {
        let root = "\(selfTestRoot)/ou3-\(UUID().uuidString)"
        let profile = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache", remotePath: "")
        let overlay = profile.overlayPath

        let old = Date().addingTimeInterval(-3600)
        writeFile("\(overlay)/keep.txt", "upload me but keep me")
        try? FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: "\(overlay)/keep.txt")

        // Still being written (modified <30s ago) — must be deferred, not uploaded yet.
        writeFile("\(overlay)/toorecent.txt", "still saving")

        let client = FakeOverlayRemoteClient()
        let service = OverlaySyncService()
        let result1 = await_ { await service.run(
            profile: profile, remoteBase: "testremote:", mode: .keep, transport: "primary", client: client) }
        guard result1.uploaded == 1, client.uploadCount == 1 else {
            return report("AC-OU3", "overlay-upload-now", false, "(keep-mode did not upload exactly the eligible file: \(result1))")
        }
        guard FileManager.default.fileExists(atPath: "\(overlay)/keep.txt") else {
            return report("AC-OU3", "overlay-upload-now", false, "(keep mode deleted the overlay file)")
        }
        // Its job (proving the recency filter defers it, confirmed by `client.uploadCount ==
        // 1` above) is done — remove it so it doesn't also get swept up by a LATER `.drain`
        // call, which unlike `.keep` applies no recency filter and would otherwise upload it
        // too, throwing off every uploaded/alreadyUploaded count asserted below.
        try? FileManager.default.removeItem(atPath: "\(overlay)/toorecent.txt")

        // Unchanged since the upload → already-uploaded, no re-upload, file stays.
        let result2 = await_ { await service.run(
            profile: profile, remoteBase: "testremote:", mode: .keep, transport: "primary", client: client) }
        guard result2.alreadyUploaded >= 1, client.uploadCount == 1 else {
            return report("AC-OU3", "overlay-upload-now", false, "(unchanged file was re-uploaded: \(result2), calls=\(client.uploadCount))")
        }

        // Changed since the manifest was recorded → re-uploaded. Reset the modtime to
        // stale-again (a fresh write is <30s old, which the `.keep` recency filter would
        // otherwise defer to the NEXT run, silently passing this assertion for the wrong
        // reason).
        writeFile("\(overlay)/keep.txt", "changed content, different size!!")
        try? FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: "\(overlay)/keep.txt")
        let result3 = await_ { await service.run(
            profile: profile, remoteBase: "testremote:", mode: .keep, transport: "primary", client: client) }
        guard result3.uploaded >= 1, client.uploadCount == 2 else {
            return report("AC-OU3", "overlay-upload-now", false, "(changed file was not re-uploaded: \(result3))")
        }

        // A later DRAIN of the same unchanged (already-uploaded) file deletes it WITHOUT
        // re-uploading — Upload Now's manifest is honoured by the eventual Resume Syncing.
        // The clean base cache entry it shadowed holds the pre-edit version, so the drain
        // removes it too, or the next Cache-only session would show the old file.
        let dataDir = "\(root)/cache/vfs/synology"
        let metaDir = "\(root)/cache/vfsMeta/synology"
        writeFile("\(dataDir)/keep.txt", "stale base from before the edit")
        writeFile("\(metaDir)/keep.txt", "{\"Size\":31,\"Dirty\":false,\"Fingerprint\":\"31,2024-01-01 00:00:00 +0000 UTC\"}")
        let beforeDrainCalls = client.uploadCount
        let drainResult = await_ { await service.run(
            profile: profile, remoteBase: "testremote:", mode: .drain, transport: "primary", client: client) }
        guard !FileManager.default.fileExists(atPath: "\(overlay)/keep.txt"), client.uploadCount == beforeDrainCalls else {
            return report("AC-OU3", "overlay-upload-now", false, "(later drain re-uploaded an Upload-Now-kept file: \(drainResult))")
        }
        guard drainResult.alreadyUploaded >= 1,
              !FileManager.default.fileExists(atPath: "\(dataDir)/keep.txt"),
              !FileManager.default.fileExists(atPath: "\(metaDir)/keep.txt") else {
            return report("AC-OU3", "overlay-upload-now", false, "(draining an already-uploaded file kept its stale base cache entry: \(drainResult))")
        }

        // One Upload Now per profile at a time: a second click is ignored while a run is in
        // flight, never a cancel-and-restart (the engine doesn't check cancellation, so both
        // runs would upload and the later one would write spurious conflict copies).
        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              let uploadNow = extractFunctionBody(startingAt: "func uploadNow(profileId: UUID)", in: managerSource),
              uploadNow.contains("overlayUploadTasks[profileId] == nil"),
              // …nor while Resume Syncing / auto-resume is draining the same overlay.
              uploadNow.contains("!resumingFromCacheOnly.contains(profileId)"),
              uploadNow.contains("defer { self.overlayUploadTasks[profileId] = nil }"),
              !uploadNow.contains(".cancel()") else {
            return report("AC-OU3", "overlay-upload-now", false, "(Upload Now can start a second run while one is in flight)")
        }
        // Resume Syncing's drain waits out an in-flight Upload Now instead of racing it.
        guard let drain = extractFunctionBody(startingAt: "private func drainAndResume(", in: managerSource),
              drain.contains("if let upload = overlayUploadTasks[profile.id] { await upload.value }") else {
            return report("AC-OU3", "overlay-upload-now", false, "(Resume Syncing can drain during an in-flight Upload Now)")
        }

        return report("AC-OU3", "overlay-upload-now", true)
    }

    // MARK: - AC-OU8 — Upload-Now-and-kept files aren't counted pending (Swift + script parity)

    /// The bug: a presence-only pending check (any overlay file ⇒ pending) counted an
    /// Upload-Now file kept in the overlay as pending forever, so a remount came up
    /// `cache-only-pending` with nothing to upload; and Swift's `pendingCount` had the same
    /// flaw, so a cache move wouldn't count a file edited AFTER Upload Now as pending. Both
    /// the app (`pendingCount`/`plan`/`isUploaded`) and the generated script's python check
    /// now apply the shared size+mtime(±1s) rule against the manifest.
    private static func testOverlayPendingManifestParity() -> Bool {
        let name = "AC-OU8", slug = "overlay-pending-manifest-parity"
        let fm = FileManager.default

        func fileState(_ path: String) -> (Int64, Date) {
            let attrs = (try? fm.attributesOfItem(atPath: path)) ?? [:]
            return ((attrs[.size] as? NSNumber)?.int64Value ?? 0,
                    (attrs[.modificationDate] as? Date) ?? Date())
        }
        func entry(_ size: Int64, _ mod: Date, as name: String) -> OverlaySyncService.ManifestEntry {
            .init(localSize: size, localModTime: mod, remoteSize: size, remoteModTime: mod,
                  uploadedAs: name, uploadedAt: mod)
        }

        // --- Swift side: pendingCount + plan agree via the shared isUploaded rule. ---
        let sroot = "\(selfTestRoot)/ou7-\(UUID().uuidString)/overlay"
        try? fm.createDirectory(atPath: sroot, withIntermediateDirectories: true)
        writeFile("\(sroot)/kept.wav", "aaaa")       // uploaded, unchanged since
        writeFile("\(sroot)/edited.wav", "bbbb")     // uploaded, then edited (size drifts)
        writeFile("\(sroot)/new.wav", "cccc")        // never uploaded
        let (keptSize, keptMod) = fileState("\(sroot)/kept.wav")
        let (_, editedMod) = fileState("\(sroot)/edited.wav")
        let manifest: [String: OverlaySyncService.ManifestEntry] = [
            "kept.wav": entry(keptSize, keptMod, as: "kept.wav"),
            // Recorded with a size that no longer matches the file → must read as pending.
            "edited.wav": entry(99_999, editedMod, as: "edited.wav"),
        ]
        let pending = OverlaySyncService.pendingCount(overlayPath: sroot, manifest: manifest)
        guard pending == 2 else {
            return report(name, slug, false, "(pendingCount expected 2 [edited+new], got \(pending))")
        }
        guard let keptFile = OverlaySyncService.scan(overlayPath: sroot).first(where: { $0.relativePath == "kept.wav" }) else {
            return report(name, slug, false, "(kept.wav not scanned)")
        }
        guard OverlaySyncService.isUploaded(file: keptFile, manifestEntry: manifest["kept.wav"]),
              OverlaySyncService.plan(file: keptFile, manifestEntry: manifest["kept.wav"], expected: nil, remote: nil) == .alreadyUploaded else {
            return report(name, slug, false, "(kept file not treated as already-uploaded by isUploaded/plan)")
        }

        // --- Script side: a reachable primary + ONLY an uploaded-and-kept file + its
        // matching manifest must mount STREAMING, not cache-only-pending. ---
        let root = "\(selfTestRoot)/ou7s-\(UUID().uuidString)"
        try? fm.createDirectory(atPath: "\(root)/mnt", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: "\(root)/reachable-target", withIntermediateDirectories: true)
        let profile = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache")
        defer { try? fm.removeItem(atPath: profile.cacheOnlyConfigPath) }
        let conf = aliasRcloneConfig(name: "synology", path: "\(root)/reachable-target")

        writeFile("\(profile.overlayPath)/kept.wav", "aaaa")
        let (ks, km) = fileState("\(profile.overlayPath)/kept.wav")
        OverlaySyncService.saveManifest(["kept.wav": entry(ks, km, as: "kept.wav")], path: profile.overlayManifestPath)
        let keptResult = dryRunMountScript(profile: profile, rcloneConfig: conf)
        guard keptResult.mode == MountMode.streaming.rawValue else {
            return report(name, slug, false, "(uploaded-and-kept overlay file still forced pending: mode=\(keptResult.mode ?? "nil") log=\(keptResult.log))")
        }

        // Now EDIT that file so it no longer matches the manifest → the script must see it
        // as pending again (cache-only-pending), proving the check isn't presence-blind.
        writeFile("\(profile.overlayPath)/kept.wav", "aaaa-EDITED-LONGER")
        let editedResult = dryRunMountScript(profile: profile, rcloneConfig: conf)
        guard editedResult.mode == MountMode.cacheOnlyPending.rawValue else {
            return report(name, slug, false, "(edited-after-upload overlay file not counted pending: mode=\(editedResult.mode ?? "nil") log=\(editedResult.log))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-OU4 — cache move / vfsCachePath refused while overlay files are pending

    private static func testCacheMoveBlockedPending() -> Bool {
        let root = "\(selfTestRoot)/ou4-\(UUID().uuidString)"
        var profile = mountFixtureProfile(localPath: "\(root)/mnt", cachePath: "\(root)/cache")
        profile.isEnabled = true
        writeFile("\(profile.overlayPath)/pending.txt", "not yet uploaded")

        var migrateCalled = false
        var stderrText = ""
        let moveEnv = fakeCLIEnvironment(
            readProfiles: { [profile] },
            stderr: { stderrText += $0 },
            migrateCache: { _, _, _ in migrateCalled = true; return .completed(files: 0, bytes: 0, sameVolume: true) })
        let moveExit = SyncTrayCLI.execute(["cache", "move", profile.shortId, "--to", "\(root)/newcache"], env: moveEnv)
        guard moveExit != 0, !migrateCalled, stderrText.lowercased().contains("waiting to upload") else {
            return report("AC-OU4", "cache-move-blocked-pending", false,
                          "(cache move was not refused while overlay files are pending: exit=\(moveExit) stderr=\(stderrText))")
        }

        var wroteProfile = false
        var setStderr = ""
        let setEnv = fakeCLIEnvironment(
            readProfiles: { [profile] },
            writeProfile: { _ in wroteProfile = true; return true },
            stderr: { setStderr += $0 })
        let setExit = SyncTrayCLI.execute(
            ["profile", "set", profile.shortId, "vfsCachePath", "\(root)/othercache"], env: setEnv)
        guard setExit != 0, !wroteProfile, setStderr.lowercased().contains("waiting to upload") else {
            return report("AC-OU4", "cache-move-blocked-pending", false,
                          "(profile set vfsCachePath was not refused while overlay files are pending: exit=\(setExit))")
        }

        // The app refuses too: Save with a changed Cache Directory, and Offline Files'
        // "Move Cache…", both while files are pending.
        guard SyncManager.cacheDirectoryChangeBlockedReason(pendingUploads: 0) == nil,
              SyncManager.cacheDirectoryChangeBlockedReason(pendingUploads: 1)?.hasPrefix("1 file is waiting") == true,
              SyncManager.cacheDirectoryChangeBlockedReason(pendingUploads: 3)?.hasPrefix("3 files are waiting") == true,
              let detailSource = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let save = extractFunctionBody(startingAt: "private func saveProfile(", in: detailSource),
              save.contains("SyncManager.cacheDirectoryChangeBlockedReason("),
              let offlineSource = readSourceFile("Views/Settings/OfflineFilesSection.swift"),
              offlineSource.contains(".disabled(syncManager.pendingUploadCount(for: profile.id) > 0)") else {
            return report("AC-OU4", "cache-move-blocked-pending", false,
                          "(the app can change the cache directory while overlay files are pending)")
        }

        // Negative check: once the overlay is empty, both commands proceed normally.
        try? FileManager.default.removeItem(atPath: "\(profile.overlayPath)/pending.txt")
        var migrateCalledAfter = false
        let moveEnv2 = fakeCLIEnvironment(
            readProfiles: { [profile] },
            migrateCache: { _, _, _ in migrateCalledAfter = true; return .completed(files: 0, bytes: 0, sameVolume: true) })
        _ = SyncTrayCLI.execute(["cache", "move", profile.shortId, "--to", "\(root)/newcache2"], env: moveEnv2)
        guard migrateCalledAfter else {
            return report("AC-OU4", "cache-move-blocked-pending", false, "(cache move stayed blocked with an empty overlay)")
        }

        // A co-migrated sibling is repointed too, and its overlay stays under its own
        // vfsCachePath: its pending files block the move exactly like the mover's.
        var sibling = mountFixtureProfile(
            localPath: "\(root)/mnt-reaper", cachePath: "\(root)/cache", remotePath: "Kaiju/KAIJU/Reaper")
        sibling.name = "Reaper"
        writeFile("\(sibling.overlayPath)/take.wav", "recorded in Cache Only")
        let counts: [UUID: Int] = [sibling.id: 2]
        guard SyncManager.cacheMoveBlockedReason(moving: profile, coMigrate: [], pendingUploads: { counts[$0.id] ?? 0 }) == nil,
              let siblingReason = SyncManager.cacheMoveBlockedReason(
                  moving: profile, coMigrate: [sibling], pendingUploads: { counts[$0.id] ?? 0 }),
              siblingReason.contains("\"Reaper\" (2 files)"),
              SyncManager.cacheMoveBlockedReason(
                  moving: profile, coMigrate: [sibling], pendingUploads: { _ in 1 })?.contains("1 file is") == true,
              SyncManager.pendingUploadCount(of: sibling) == 1 else {
            return report("AC-OU4", "cache-move-blocked-pending", false, "(a co-migrated sibling's pending uploads did not block the move)")
        }

        // CLI: `--include-overlapping` would repoint the sibling → refused before migrating.
        var overlapMigrated = false
        var overlapStderr = ""
        let overlapEnv = fakeCLIEnvironment(
            readProfiles: { [profile, sibling] },
            stderr: { overlapStderr += $0 },
            migrateCache: { _, _, _ in overlapMigrated = true; return .completed(files: 0, bytes: 0, sameVolume: true) })
        let overlapExit = SyncTrayCLI.execute(
            ["cache", "move", profile.shortId, "--to", "\(root)/newcache3", "--include-overlapping"], env: overlapEnv)
        guard overlapExit != 0, !overlapMigrated, overlapStderr.contains("Reaper") else {
            return report("AC-OU4", "cache-move-blocked-pending", false,
                          "(cache move --include-overlapping moved a sibling with pending uploads: exit=\(overlapExit) stderr=\(overlapStderr))")
        }
        try? FileManager.default.removeItem(atPath: "\(sibling.overlayPath)/take.wav")
        var overlapMigratedAfter = false
        let overlapEnv2 = fakeCLIEnvironment(
            readProfiles: { [profile, sibling] },
            migrateCache: { _, _, _ in overlapMigratedAfter = true; return .completed(files: 0, bytes: 0, sameVolume: true) })
        _ = SyncTrayCLI.execute(
            ["cache", "move", profile.shortId, "--to", "\(root)/newcache4", "--include-overlapping"], env: overlapEnv2)
        guard overlapMigratedAfter else {
            return report("AC-OU4", "cache-move-blocked-pending", false, "(cache move --include-overlapping stayed blocked once the sibling's overlay was empty)")
        }

        // App: every move runs through migrateCacheDirectory, which checks every profile it
        // repoints before detaching anything; the sheet can't tick a blocked same-root
        // sibling and disables the move while an overlapping one is blocked.
        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              let migrate = extractFunctionBody(startingAt: "private func migrateCacheDirectory(", in: managerSource),
              let guardAt = migrate.range(of: "Self.cacheMoveBlockedReason("),
              let detachAt = migrate.range(of: "detachForCacheMigration("),
              guardAt.lowerBound < detachAt.lowerBound,
              migrate.contains("coMigrate: coMigrate.compactMap { profileStore.profile(for: $0) }"),
              let sheetSource = readSourceFile("Views/Settings/CacheMoveSheet.swift"),
              let toggle = extractFunctionBody(startingAt: "private func sameRootToggle(", in: sheetSource),
              toggle.contains(".disabled(pending > 0)"),
              sheetSource.contains(".disabled(moveBlockedReason != nil)"),
              sheetSource.contains("case .preflightRejected(.pendingUploads(let reason)):") else {
            return report("AC-OU4", "cache-move-blocked-pending", false, "(the app's cache move does not check co-migrated siblings for pending uploads)")
        }

        return report("AC-OU4", "cache-move-blocked-pending", true)
    }

    // MARK: - AC-CLI9 — profile set rejects the retired keys; streamCacheOnly still works

    private static func testCLIProfileSetRemovedKeys() -> Bool {
        var p = sampleProfile(name: "RemovedKeys")
        for badKey in ["cacheIdentity", "stableCacheIdentity", "offlineAccessEnabled"] {
            guard SyncTrayCLI.applyProfileAssignment(&p, key: badKey, value: "x") != nil else {
                return report("AC-CLI9", "cli-profile-set-removed-keys", false, "(retired key \"\(badKey)\" was accepted)")
            }
        }
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "streamCacheOnly", value: "true") == nil,
              p.streamCacheOnly == true
        else {
            return report("AC-CLI9", "cli-profile-set-removed-keys", false, "(streamCacheOnly was rejected)")
        }

        var wrote = false
        let env = fakeCLIEnvironment(readProfiles: { [p] }, writeProfile: { _ in wrote = true; return true })
        let exit = SyncTrayCLI.execute(["profile", "set", p.shortId, "cacheIdentity", "synology"], env: env)
        guard exit == 65, !wrote else {
            return report("AC-CLI9", "cli-profile-set-removed-keys", false, "(execute did not exit 65 / wrote a file for a retired key)")
        }

        guard Self.usageMentionsNoRemovedKeys() else {
            return report("AC-CLI9", "cli-profile-set-removed-keys", false, "(help text still mentions a retired key)")
        }
        return report("AC-CLI9", "cli-profile-set-removed-keys", true)
    }

    private static func usageMentionsNoRemovedKeys() -> Bool {
        for key in ["cacheIdentity", "stableCacheIdentity", "offlineAccessEnabled"] where SyncTrayCLI.usage.contains(key) {
            return false
        }
        return true
    }

    // MARK: - AC-DS1 — "Don't Sync" patterns translate to equivalent rclone rules

    /// Each SyncTray glob must become the rclone rule(s) that exclude exactly the files
    /// SyncTray's own matcher (`VFSCacheService.ExcludeMatcher`) matches. The expected rules
    /// here were verified against ports of both matchers (rclone `fs/filter/glob.go` and
    /// `VFSCacheService.globToRegex`) over 27 patterns x 61 paths with zero differences.
    private static func testSyncExcludeRules() -> Bool {
        let cases: [(String, [String])] = [
            ("*.bak", ["*.bak"]),                                   // name, any depth
            ("*.rpp-bak", ["*.rpp-bak"]),
            ("**/BACKUP/**", ["BACKUP/**"]),                        // folder at any depth, incl. top level
            ("**/*.bak", ["*.bak"]),
            ("BACKUP/**", ["/BACKUP/**"]),                          // a "/" anchors to the sync root
            ("Reaper/Config/**", ["/Reaper/Config/**"]),
            ("a/**/b", ["/a/{,**/}b"]),                             // interior **/ = zero or more folders
            ("foo**", ["foo*", "/foo**"]),                          // name rule + root-anchored path rule
            ("***.tmp", ["*.tmp", "/**.tmp"]),                      // 3+ stars collapse (rclone rejects them)
            ("file[1].txt", ["file\\[1\\].txt"]),                   // [ ] { } \ are literal to SyncTray
            ("{x}.txt", ["\\{x\\}.txt"]),
            ("back\\slash", ["back\\\\slash"]),
            ("  *.tmp  ", ["*.tmp"]),                               // trimmed
            ("/BACKUP/", ["/BACKUP/**"]),                           // leading "/" = root, trailing "/" = folder
            ("BACKUP/", ["/BACKUP/**"]),
            ("**/BACKUP/", ["BACKUP/**"]),
            ("/notes.txt", ["/notes.txt"]),
            ("", []),
            ("   ", []),
            ("/", []),
            ("a\nb", []),                                           // a line break would corrupt the file
        ]
        for (pattern, expected) in cases {
            let got = SyncExcludeFilter.rcloneRules(for: pattern)
            guard got == expected else {
                return report("AC-DS1", "sync-exclude-rules", false, "(\(pattern.debugDescription) -> \(got), expected \(expected))")
            }
        }
        // De-duplicated across patterns, in order.
        let combined = SyncExcludeFilter.rules(for: ["*.bak", "**/*.bak", "**/BACKUP/**", "*.bak"])
        guard combined == ["*.bak", "BACKUP/**"] else {
            return report("AC-DS1", "sync-exclude-rules", false, "(rules(for:) not de-duplicated: \(combined))")
        }
        return report("AC-DS1", "sync-exclude-rules", true)
    }

    // MARK: - AC-DS2 — managed block merges into the filter file without touching user rules

    private static func testSyncExcludeFilterMerge() -> Bool {
        let begin = SyncExcludeFilter.beginMarker
        let end = SyncExcludeFilter.endMarker
        let userRules = "# macOS metadata\n- ._*\n- .DS_Store\n\n# mine\n- *.partial"
        let patterns = ["*.rpp-bak", "**/BACKUP/**"]

        let merged = SyncExcludeFilter.merged(existing: userRules, patterns: patterns)
        let expected = "\(begin)\n- *.rpp-bak\n- BACKUP/**\n\(end)\n\n\(userRules)"
        guard merged == expected else {
            return report("AC-DS2", "sync-exclude-merge", false, "(unexpected merge:\n\(merged))")
        }
        guard SyncExcludeFilter.merged(existing: merged, patterns: patterns) == merged else {
            return report("AC-DS2", "sync-exclude-merge", false, "(merge is not idempotent)")
        }
        guard SyncExcludeFilter.merged(existing: merged, patterns: []) == userRules else {
            return report("AC-DS2", "sync-exclude-merge", false, "(clearing the patterns did not restore the user's file)")
        }
        // A rule the user adds below the block survives a pattern change.
        let edited = merged + "\n- my-own-rule"
        let changed = SyncExcludeFilter.merged(existing: edited, patterns: ["*.tmp"])
        guard changed.hasPrefix("\(begin)\n- *.tmp\n\(end)\n\n"),
              changed.hasSuffix("- my-own-rule"),
              !changed.contains("rpp-bak") else {
            return report("AC-DS2", "sync-exclude-merge", false, "(pattern change lost a user rule or kept a stale one:\n\(changed))")
        }
        // A block whose end marker was deleted by hand ends at the first blank line.
        let unterminated = "\(begin)\n- *.old\n\n\(userRules)"
        guard SyncExcludeFilter.merged(existing: unterminated, patterns: []) == userRules else {
            return report("AC-DS2", "sync-exclude-merge", false, "(unterminated block not removed cleanly)")
        }
        // Empty file: block only; clearing returns to empty.
        let fromEmpty = SyncExcludeFilter.merged(existing: "", patterns: patterns)
        guard fromEmpty.hasSuffix("\(end)\n"),
              SyncExcludeFilter.merged(existing: fromEmpty, patterns: []) == "" else {
            return report("AC-DS2", "sync-exclude-merge", false, "(empty-file merge wrong: \(fromEmpty.debugDescription))")
        }
        return report("AC-DS2", "sync-exclude-merge", true)
    }

    // MARK: - AC-DS3 — the real writer creates, updates, and leaves the file alone when unchanged

    private static func testSyncExcludeFilterWrite() -> Bool {
        let dir = "\(selfTestRoot)/ds3"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = "\(dir)/exclude.txt"
        var profile = sampleProfile()
        profile.syncMode = .bisync
        profile.syncExcludePatterns = ["*.rpp-bak"]

        do {
            try SyncSetupService.shared.writeExcludeFilter(for: profile, at: path)
        } catch {
            return report("AC-DS3", "sync-exclude-write", false, "(first write threw: \(error))")
        }
        guard let first = try? String(contentsOfFile: path, encoding: .utf8),
              first.hasPrefix(SyncExcludeFilter.beginMarker),
              first.contains("- *.rpp-bak"),
              first.contains("- .DS_Store") else {  // defaults written on first create
            return report("AC-DS3", "sync-exclude-write", false, "(first write missing block or defaults)")
        }

        // The user's own edit survives a pattern change.
        try? (first + "\n- my-own-rule").write(toFile: path, atomically: true, encoding: .utf8)
        profile.syncExcludePatterns = ["**/BACKUP/**"]
        try? SyncSetupService.shared.writeExcludeFilter(for: profile, at: path)
        guard let second = try? String(contentsOfFile: path, encoding: .utf8),
              second.contains("- BACKUP/**"),
              !second.contains("rpp-bak"),
              second.hasSuffix("- my-own-rule") else {
            return report("AC-DS3", "sync-exclude-write", false, "(update lost the user's rule or kept a stale one)")
        }

        // Mount profiles never get a filter file.
        let mountPath = "\(dir)/mount-exclude.txt"
        var mount = profile
        mount.syncMode = .mount
        try? SyncSetupService.shared.writeExcludeFilter(for: mount, at: mountPath)
        guard !FileManager.default.fileExists(atPath: mountPath) else {
            return report("AC-DS3", "sync-exclude-write", false, "(mount profile got a filter file)")
        }

        // An existing filter that isn't UTF-8 (a hand edit saved as Latin-1) is reported, never
        // replaced: the write throws `excludeFilterUnreadable` and leaves the bytes as they were.
        let unreadablePath = "\(dir)/unreadable.txt"
        let unreadableBytes = Data([0x2D, 0x20, 0x63, 0x61, 0x66, 0xE9, 0x0A])  // "- café\n", ISO Latin-1
        try? unreadableBytes.write(to: URL(fileURLWithPath: unreadablePath))
        do {
            try SyncSetupService.shared.writeExcludeFilter(for: profile, at: unreadablePath)
            return report("AC-DS3", "sync-exclude-write", false, "(a non-UTF-8 filter file did not throw)")
        } catch SyncSetupService.SetupError.excludeFilterUnreadable {
            // expected
        } catch {
            return report("AC-DS3", "sync-exclude-write", false, "(a non-UTF-8 filter file threw \(error))")
        }
        guard FileManager.default.contents(atPath: unreadablePath) == unreadableBytes else {
            return report("AC-DS3", "sync-exclude-write", false, "(a non-UTF-8 filter file was modified)")
        }
        return report("AC-DS3", "sync-exclude-write", true)
    }

    // MARK: - AC-DS4 — a pattern edit rewrites the filter and NEVER reinstalls

    /// The sync script re-reads the filter file on every run, so a "Don't Sync" edit must
    /// stay out of `reconcileAction`'s reinstall set (a reinstall unloads the agent and stops
    /// any sync in progress) and go through the orthogonal filter reconcile instead.
    private static func testSyncFilterReconcileTrigger() -> Bool {
        func fired(from current: SyncProfile, to updated: SyncProfile) -> [UUID] {
            var calls: [UUID] = []
            SyncManager.applySyncFilterReconcileIfNeeded(from: current, to: updated) { calls.append($0.id) }
            return calls
        }
        var bisync = sampleProfile(isEnabled: true)
        bisync.syncMode = .bisync
        var changed = bisync
        changed.syncExcludePatterns = ["*.bak"]

        guard SyncManager.reconcileAction(from: bisync, to: changed) == .none else {
            return report("AC-DS4", "sync-filter-reconcile", false, "(pattern edit would reinstall the agent)")
        }
        guard fired(from: bisync, to: changed) == [bisync.id] else {
            return report("AC-DS4", "sync-filter-reconcile", false, "(pattern edit on an enabled bisync profile did not rewrite the filter)")
        }
        var oneWay = bisync
        oneWay.syncMode = .sync
        var oneWayChanged = oneWay
        oneWayChanged.syncExcludePatterns = ["*.bak"]
        guard fired(from: oneWay, to: oneWayChanged) == [oneWay.id] else {
            return report("AC-DS4", "sync-filter-reconcile", false, "(pattern edit on a one-way profile did not rewrite the filter)")
        }
        var mount = bisync
        mount.syncMode = .mount
        var mountChanged = mount
        mountChanged.syncExcludePatterns = ["*.bak"]
        guard fired(from: mount, to: mountChanged).isEmpty else {
            return report("AC-DS4", "sync-filter-reconcile", false, "(mount profile wrongly rewrote a filter)")
        }
        var disabled = sampleProfile(isEnabled: false)
        disabled.syncMode = .bisync
        var disabledChanged = disabled
        disabledChanged.syncExcludePatterns = ["*.bak"]
        guard fired(from: disabled, to: disabledChanged).isEmpty else {
            return report("AC-DS4", "sync-filter-reconcile", false, "(disabled profile wrongly rewrote a filter)")
        }
        var renamed = bisync
        renamed.name = "Renamed"
        guard fired(from: bisync, to: renamed).isEmpty else {
            return report("AC-DS4", "sync-filter-reconcile", false, "(name-only change wrongly rewrote the filter)")
        }
        return report("AC-DS4", "sync-filter-reconcile", true)
    }

    // MARK: - AC-DS5 — syncExcludePatterns persists, stays out of the derived config, and is CLI-settable

    private static func testSyncExcludePatternsRoundTripAndCLI() -> Bool {
        var profile = sampleProfile()
        profile.syncExcludePatterns = ["*.bak", "**/BACKUP/**"]
        guard let data = try? JSONEncoder().encode(profile),
              let decoded = try? JSONDecoder().decode(SyncProfile.self, from: data),
              decoded.syncExcludePatterns == profile.syncExcludePatterns else {
            return report("AC-DS5", "sync-exclude-roundtrip-cli", false, "(syncExcludePatterns not preserved by encode/decode)")
        }
        let noKey: [String: Any] = [
            "id": UUID().uuidString, "name": "NoSyncExcludeKey", "rcloneRemote": "r:",
            "remotePath": "P", "localSyncPath": "/tmp/x",
        ]
        guard let noKeyData = try? JSONSerialization.data(withJSONObject: noKey),
              let noKeyDecoded = try? JSONDecoder().decode(SyncProfile.self, from: noKeyData),
              noKeyDecoded.syncExcludePatterns == [] else {
            return report("AC-DS5", "sync-exclude-roundtrip-cli", false, "(missing key did not default to [])")
        }
        // The rules live in the filter file, not the script's derived config.
        guard !SyncSetupService.shared.generateProfileConfig(for: profile).contains("syncExcludePatterns") else {
            return report("AC-DS5", "sync-exclude-roundtrip-cli", false, "(syncExcludePatterns leaked into the derived config)")
        }
        var p = sampleProfile()
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "syncExcludePatterns", value: "*.bak, **/BACKUP/** ,") == nil,
              p.syncExcludePatterns == ["*.bak", "**/BACKUP/**"] else {
            return report("AC-DS5", "sync-exclude-roundtrip-cli", false, "(CLI assignment failed: \(p.syncExcludePatterns))")
        }
        return report("AC-DS5", "sync-exclude-roundtrip-cli", true)
    }

    // MARK: - AC-SI1 — "Sync Only These Folders" folders translate to rclone include rules

    /// Each include folder becomes `+ /<escaped>/**`, followed by one trailing `- **` that
    /// excludes everything else; an empty list yields no rules at all (today's "sync
    /// everything" behaviour, byte-identical).
    private static func testSyncIncludeRules() -> Bool {
        let name = "AC-SI1", slug = "sync-include-rules"
        guard SyncExcludeFilter.includeRules(for: []) == [] else {
            return report(name, slug, false, "(empty list produced rules: \(SyncExcludeFilter.includeRules(for: [])))")
        }
        guard SyncExcludeFilter.includeRules(for: ["Keep"]) == ["+ /Keep/**", "- **"] else {
            return report(name, slug, false, "(single folder: \(SyncExcludeFilter.includeRules(for: ["Keep"])))")
        }
        let multi = SyncExcludeFilter.includeRules(for: ["Keep", "Deep/Nested"])
        guard multi == ["+ /Keep/**", "+ /Deep/Nested/**", "- **"] else {
            return report(name, slug, false, "(multiple folders order/content wrong: \(multi))")
        }
        // `* ? [ ] { } \` are literal to a folder entry but syntax to rclone — escaped.
        let escaped = SyncExcludeFilter.includeRules(for: ["Music/Live[2024]"])
        guard escaped == [#"+ /Music/Live\[2024\]/**"#, "- **"] else {
            return report(name, slug, false, "(escaping wrong: \(escaped))")
        }
        let literalInput = #"a*b?c[d]e{f}g\h"#
        let literalExpected = #"a\*b\?c\[d\]e\{f\}g\\h"#
        guard SyncExcludeFilter.rcloneLiteral(literalInput) == literalExpected else {
            return report(name, slug, false, "(rcloneLiteral escape set wrong: \(SyncExcludeFilter.rcloneLiteral(literalInput)))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SI2 — the include tail block merges after the head block and user content

    private static func testSyncIncludeFilterMerge() -> Bool {
        let name = "AC-SI2", slug = "sync-include-merge"
        let includeBegin = SyncExcludeFilter.includeBeginMarker
        let includeEnd = SyncExcludeFilter.includeEndMarker
        let excludeBegin = SyncExcludeFilter.beginMarker
        let excludeEnd = SyncExcludeFilter.endMarker
        let userRules = "# macOS metadata\n- ._*\n- .DS_Store"
        let patterns = ["*.rpp-bak"]
        let folders = ["Keep", "Deep/Nested"]

        // Folders only — no patterns, no user content.
        let foldersOnly = SyncExcludeFilter.merged(existing: "", patterns: [], includeFolders: folders)
        let expectedFoldersOnly = "\(includeBegin)\n+ /Keep/**\n+ /Deep/Nested/**\n- **\n\(includeEnd)\n"
        guard foldersOnly == expectedFoldersOnly else {
            return report(name, slug, false, "(folders-only merge wrong:\n\(foldersOnly))")
        }

        // Head block, user content, tail block — in that order.
        let full = SyncExcludeFilter.merged(existing: userRules, patterns: patterns, includeFolders: folders)
        let expectedFull = "\(excludeBegin)\n- *.rpp-bak\n\(excludeEnd)\n\n\(userRules)\n\n\(includeBegin)\n+ /Keep/**\n+ /Deep/Nested/**\n- **\n\(includeEnd)\n"
        guard full == expectedFull else {
            return report(name, slug, false, "(head+user+tail order wrong:\n\(full))")
        }

        // Idempotent.
        guard SyncExcludeFilter.merged(existing: full, patterns: patterns, includeFolders: folders) == full else {
            return report(name, slug, false, "(merge with folders is not idempotent)")
        }

        // Changing the include list leaves the head block and user content untouched.
        let changedFolders = SyncExcludeFilter.merged(existing: full, patterns: patterns, includeFolders: ["OnlyThis"])
        guard changedFolders.contains("- *.rpp-bak"), changedFolders.contains(userRules),
              changedFolders.contains("+ /OnlyThis/**"), !changedFolders.contains("Deep/Nested") else {
            return report(name, slug, false, "(changing folders lost the head block or user content:\n\(changedFolders))")
        }

        // Changing the patterns leaves the include tail block and user content untouched.
        let changedPatterns = SyncExcludeFilter.merged(existing: full, patterns: ["*.tmp"], includeFolders: folders)
        guard changedPatterns.contains("- *.tmp"), !changedPatterns.contains("rpp-bak"),
              changedPatterns.contains(userRules), changedPatterns.contains("+ /Keep/**") else {
            return report(name, slug, false, "(changing patterns lost the include tail block:\n\(changedPatterns))")
        }

        // Clearing the folders removes the tail block but keeps the head block + user content —
        // i.e. an empty include list is byte-identical to the pre-folder merge (AC-3).
        let clearedFolders = SyncExcludeFilter.merged(existing: full, patterns: patterns, includeFolders: [])
        let expectedCleared = "\(excludeBegin)\n- *.rpp-bak\n\(excludeEnd)\n\n\(userRules)"
        guard clearedFolders == expectedCleared else {
            return report(name, slug, false, "(clearing folders didn't restore the pre-folder merge:\n\(clearedFolders))")
        }

        // A hand-deleted tail end marker: the block ends at the first blank line / EOF, so the
        // head block and user content above it survive.
        let singleFolderFull = SyncExcludeFilter.merged(existing: userRules, patterns: patterns, includeFolders: ["Keep"])
        let brokenTail = singleFolderFull.replacingOccurrences(of: "\n\(includeEnd)\n", with: "\n")
        guard SyncExcludeFilter.merged(existing: brokenTail, patterns: patterns, includeFolders: []) == expectedCleared else {
            return report(name, slug, false, "(unterminated tail block not removed cleanly)")
        }

        // An empty include list must be byte-identical to the input even when the input (e.g. a
        // hand-edited file with no managed blocks at all) ends in a trailing newline — the no-folders
        // path must never apply trailing-blank-line trimming, which is only safe/needed when a tail
        // block is about to be re-appended (AC-3).
        let trailingNewlineInput = "- a\n- b\n"
        guard SyncExcludeFilter.merged(existing: trailingNewlineInput, patterns: [], includeFolders: []) == trailingNewlineInput else {
            return report(name, slug, false, "(empty-folder merge stripped a trailing newline, breaking byte identity)")
        }

        // The FIRST time folders are added to a file that ends in a trailing newline and has no
        // prior include block, the result must still be idempotent — a naive implementation can
        // double up a blank line in front of the new tail block on pass 1 (no include block yet,
        // so the AC-3 trim above doesn't fire) and then trim it away on pass 2 (now there IS a
        // prior include block), producing two different outputs for the same input.
        let firstAddWithTrailingNewline = SyncExcludeFilter.merged(existing: trailingNewlineInput, patterns: [], includeFolders: ["Keep"])
        guard SyncExcludeFilter.merged(existing: firstAddWithTrailingNewline, patterns: [], includeFolders: ["Keep"]) == firstAddWithTrailingNewline else {
            return report(name, slug, false, "(first-time add with a trailing newline is not idempotent:\n\(firstAddWithTrailingNewline))")
        }
        // Clearing back to no folders restores the user's own lines (not necessarily their
        // exact original trailing-newline byte, which is ambiguous to recover once it has been
        // wrapped by a tail block and stripped again — that exact-byte guarantee is AC-3's, and
        // only holds for an include list that was EMPTY all along, asserted above).
        guard SyncExcludeFilter.merged(existing: firstAddWithTrailingNewline, patterns: [], includeFolders: []) == "- a\n- b" else {
            return report(name, slug, false, "(clearing after a first-time add with a trailing newline lost user content:\n\(firstAddWithTrailingNewline))")
        }

        return report(name, slug, true)
    }

    // MARK: - AC-SI3 — the real writer + real rclone only traverse the included folders

    /// Drives the REAL `writeExcludeFilter` writer, then runs the REAL `rclone lsf` binary
    /// with the resulting filter over a small on-disk tree — proving (not assuming) that
    /// rclone auto-includes the parent directories a nested selection needs to traverse down
    /// to it (Risk in plan.md: "rclone does not auto-include parent dirs as assumed").
    private static func testSyncIncludeFoldersRealRclone() -> Bool {
        let name = "AC-SI3", slug = "sync-include-real-rclone"
        guard let rclone = RcloneLocator.resolve() else {
            return report(name, slug, false, "(rclone not found on PATH)")
        }
        let fm = FileManager.default
        let dir = "\(selfTestRoot)/si3-\(UUID().uuidString)"
        let layout = ["Keep/a.txt", "Deep/Nested/b.txt", "Deep/other.txt", "Drop/c.txt",
                      "Keep/.DS_Store", "Keep/x.partial"]
        for rel in layout {
            let full = "\(dir)/\(rel)"
            try? fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? "x".write(toFile: full, atomically: true, encoding: .utf8)
        }

        let filterPath = "\(dir)-exclude.txt"
        var profile = sampleProfile(name: "SI3")
        profile.syncMode = .bisync
        profile.syncIncludeFolders = ["Keep", "Deep/Nested"]
        do {
            // A bisync include change also writes the resync marker — keep it in the sandbox,
            // or it defaults to the real ~/.config/synctray/profiles/{shortId}.resync-pending.
            try SyncSetupService.shared.writeExcludeFilter(
                for: profile, at: filterPath, resyncMarkerAt: "\(dir).resync-pending")
        } catch {
            return report(name, slug, false, "(writeExcludeFilter threw: \(error))")
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: rclone)
        proc.arguments = ["lsf", "-R", "--files-only", "--filter-from", filterPath, dir]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return report(name, slug, false, "(could not run rclone lsf: \(error))")
        }
        proc.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard proc.terminationStatus == 0 else {
            return report(name, slug, false, "(rclone lsf exited \(proc.terminationStatus): \(output))")
        }
        let listed = Set(output.split(separator: "\n").map(String.init))
        guard listed.contains("Keep/a.txt"), listed.contains("Deep/Nested/b.txt") else {
            return report(name, slug, false, "(included files missing: \(listed))")
        }
        guard !listed.contains("Drop/c.txt"), !listed.contains("Deep/other.txt"),
              !listed.contains("Keep/.DS_Store"), !listed.contains("Keep/x.partial") else {
            return report(name, slug, false, "(excluded files leaked through: \(listed))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SI4 — an include-folder edit rewrites the filter and NEVER reinstalls

    /// Mirrors `testSyncFilterReconcileTrigger` (AC-DS4) for `syncIncludeFolders`: the sync
    /// script re-reads the filter file on every run, so the edit stays out of
    /// `reconcileAction`'s reinstall set and goes through the orthogonal filter reconcile.
    private static func testSyncIncludeFilterReconcileTrigger() -> Bool {
        let name = "AC-SI4", slug = "sync-include-filter-reconcile"
        func fired(from current: SyncProfile, to updated: SyncProfile) -> [UUID] {
            var calls: [UUID] = []
            SyncManager.applySyncFilterReconcileIfNeeded(from: current, to: updated) { calls.append($0.id) }
            return calls
        }
        var bisync = sampleProfile(isEnabled: true)
        bisync.syncMode = .bisync
        var changed = bisync
        changed.syncIncludeFolders = ["Keep"]

        guard SyncManager.reconcileAction(from: bisync, to: changed) == .none else {
            return report(name, slug, false, "(include-folder edit would reinstall the agent)")
        }
        guard SyncManager.syncFilterReconcileNeeded(from: bisync, to: changed) else {
            return report(name, slug, false, "(syncFilterReconcileNeeded false for an enabled bisync include-folder change)")
        }
        guard fired(from: bisync, to: changed) == [bisync.id] else {
            return report(name, slug, false, "(include-folder edit on an enabled bisync profile did not rewrite the filter)")
        }

        var oneWay = bisync
        oneWay.syncMode = .sync
        var oneWayChanged = oneWay
        oneWayChanged.syncIncludeFolders = ["Keep"]
        guard fired(from: oneWay, to: oneWayChanged) == [oneWay.id] else {
            return report(name, slug, false, "(include-folder edit on a one-way profile did not rewrite the filter)")
        }

        var mount = bisync
        mount.syncMode = .mount
        var mountChanged = mount
        mountChanged.syncIncludeFolders = ["Keep"]
        guard !SyncManager.syncFilterReconcileNeeded(from: mount, to: mountChanged),
              fired(from: mount, to: mountChanged).isEmpty else {
            return report(name, slug, false, "(mount profile wrongly rewrote a filter for an include-folder change)")
        }

        var disabled = sampleProfile(isEnabled: false)
        disabled.syncMode = .bisync
        var disabledChanged = disabled
        disabledChanged.syncIncludeFolders = ["Keep"]
        guard !SyncManager.syncFilterReconcileNeeded(from: disabled, to: disabledChanged),
              fired(from: disabled, to: disabledChanged).isEmpty else {
            return report(name, slug, false, "(disabled profile wrongly rewrote a filter for an include-folder change)")
        }

        var renamed = bisync
        renamed.name = "Renamed"
        guard fired(from: bisync, to: renamed).isEmpty else {
            return report(name, slug, false, "(name-only change wrongly rewrote the filter)")
        }

        return report(name, slug, true)
    }

    // MARK: - AC-SI5 — syncIncludeFolders normalizes, round-trips, stays out of the derived
    // config, and is CLI-settable (invalid entries rejected, nothing written)

    private static func testSyncIncludeFoldersRoundTripAndCLI() -> Bool {
        let name = "AC-SI5", slug = "sync-include-roundtrip-cli"

        let normalized = SyncProfile.normalizedSyncIncludeFolders([" /A/B/ ", "A/B", "..", "x/../y", "", "/"])
        guard normalized == ["A/B"] else {
            return report(name, slug, false, "(normalizer mismatch: \(normalized))")
        }

        var profile = sampleProfile()
        profile.syncIncludeFolders = ["Keep", "Deep/Nested"]
        guard let data = try? JSONEncoder().encode(profile),
              let decoded = try? JSONDecoder().decode(SyncProfile.self, from: data),
              decoded.syncIncludeFolders == profile.syncIncludeFolders else {
            return report(name, slug, false, "(syncIncludeFolders not preserved by encode/decode)")
        }

        let noKey: [String: Any] = [
            "id": UUID().uuidString, "name": "NoSyncIncludeKey", "rcloneRemote": "r:",
            "remotePath": "P", "localSyncPath": "/tmp/x",
        ]
        guard let noKeyData = try? JSONSerialization.data(withJSONObject: noKey),
              let noKeyDecoded = try? JSONDecoder().decode(SyncProfile.self, from: noKeyData),
              noKeyDecoded.syncIncludeFolders == [] else {
            return report(name, slug, false, "(missing key did not default to [])")
        }

        // A hand-edited file can never inject a `.`/`..` escape or a blank entry.
        let dirtyKey: [String: Any] = [
            "id": UUID().uuidString, "name": "DirtyKey", "rcloneRemote": "r:",
            "remotePath": "P", "localSyncPath": "/tmp/x",
            "syncIncludeFolders": [" /A/B/ ", "A/B", "..", "x/../y", "", "/"],
        ]
        guard let dirtyData = try? JSONSerialization.data(withJSONObject: dirtyKey),
              let dirtyDecoded = try? JSONDecoder().decode(SyncProfile.self, from: dirtyData),
              dirtyDecoded.syncIncludeFolders == ["A/B"] else {
            return report(name, slug, false, "(decoder did not normalize a hand-edited syncIncludeFolders list)")
        }

        // The folders live in the filter file, not the script's derived config.
        guard !SyncSetupService.shared.generateProfileConfig(for: profile).contains("syncIncludeFolders") else {
            return report(name, slug, false, "(syncIncludeFolders leaked into the derived config)")
        }

        var p = sampleProfile()
        guard SyncTrayCLI.applyProfileAssignment(&p, key: "syncIncludeFolders", value: "Keep, Deep/Nested ,") == nil,
              p.syncIncludeFolders == ["Keep", "Deep/Nested"] else {
            return report(name, slug, false, "(CLI assignment failed: \(p.syncIncludeFolders))")
        }
        guard let err = SyncTrayCLI.applyProfileAssignment(&p, key: "syncIncludeFolders", value: "Keep,.."),
              err.contains("..") else {
            return report(name, slug, false, "(CLI did not reject an invalid syncIncludeFolders entry)")
        }
        guard p.syncIncludeFolders == ["Keep", "Deep/Nested"] else {
            return report(name, slug, false, "(a rejected CLI assignment mutated the profile)")
        }

        // `profile set` at the execute() level: an invalid entry exits 65 and writes nothing.
        var wrote = false
        let env = fakeCLIEnvironment(readProfiles: { [p] }, writeProfile: { _ in wrote = true; return true })
        let exit = SyncTrayCLI.execute(["profile", "set", p.shortId, "syncIncludeFolders", "Keep,.."], env: env)
        guard exit == 65, !wrote else {
            return report(name, slug, false, "(execute did not exit 65 / wrote a file for an invalid syncIncludeFolders entry)")
        }

        return report(name, slug, true)
    }

    // MARK: - AC-SI6 — a bisync include-folder change schedules a token-marker resync

    /// Part 1 drives the real writer: a real include-rule change on an enabled bisync profile
    /// gets a fresh token marker; a no-op rewrite leaves it untouched; a one-way profile never
    /// gets one; the script-derived marker path (`${FILTER_FILE%-exclude.txt}.resync-pending`)
    /// equals `SyncProfile.resyncPendingPath` for the profile's real filter path.
    ///
    /// Part 2 drives the REAL generated script (not the `SYNCTRAY_DRY_RUN` seam, which exits
    /// before the marker-removal block runs) through one full bisync round-trip against a
    /// local-backed `alias` remote: with the marker present, the run bootstraps with
    /// `--resync --resync-mode newer`, logs "sync folders changed", and clears the marker on
    /// success because the token it read is still the one on disk; a second, marker-free run
    /// never logs that reason.
    private static func testResyncPendingMarker() -> Bool {
        let name = "AC-SI6", slug = "resync-pending-marker"
        let fm = FileManager.default

        // --- Part 1: writer behavior ---
        let dir = "\(selfTestRoot)/si6-writer-\(UUID().uuidString)"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let filterPath = "\(dir)/exclude.txt"
        let markerPath = "\(dir)/x.resync-pending"

        var bisync = sampleProfile(name: "SI6Writer")
        bisync.syncMode = .bisync

        try? SyncSetupService.shared.writeExcludeFilter(for: bisync, at: filterPath, resyncMarkerAt: markerPath)
        guard !fm.fileExists(atPath: markerPath) else {
            return report(name, slug, false, "(marker written on first filter write with no include folders)")
        }

        bisync.syncIncludeFolders = ["Keep"]
        try? SyncSetupService.shared.writeExcludeFilter(for: bisync, at: filterPath, resyncMarkerAt: markerPath)
        guard let token1 = try? String(contentsOfFile: markerPath, encoding: .utf8), !token1.isEmpty else {
            return report(name, slug, false, "(no marker written when include rules changed on an enabled bisync profile)")
        }

        // A no-op rewrite (same folders) doesn't touch the marker.
        try? SyncSetupService.shared.writeExcludeFilter(for: bisync, at: filterPath, resyncMarkerAt: markerPath)
        guard (try? String(contentsOfFile: markerPath, encoding: .utf8)) == token1 else {
            return report(name, slug, false, "(marker token changed on a no-op rewrite)")
        }

        // A real change refreshes the token.
        bisync.syncIncludeFolders = ["Keep", "Deep/Nested"]
        try? SyncSetupService.shared.writeExcludeFilter(for: bisync, at: filterPath, resyncMarkerAt: markerPath)
        guard let token2 = try? String(contentsOfFile: markerPath, encoding: .utf8), token2 != token1 else {
            return report(name, slug, false, "(marker token did not refresh on a real include-rule change)")
        }

        // The token guard is keyed on the INCLUDE rules specifically — a filter-changing edit
        // that leaves the include folders alone (e.g. a "Don't Sync" pattern change on the
        // same profile) must rewrite the file WITHOUT touching the marker.
        bisync.syncExcludePatterns = ["*.bak"]
        try? SyncSetupService.shared.writeExcludeFilter(for: bisync, at: filterPath, resyncMarkerAt: markerPath)
        guard let filterAfterPatternChange = try? String(contentsOfFile: filterPath, encoding: .utf8),
              filterAfterPatternChange.contains("*.bak") else {
            return report(name, slug, false, "(exclude-pattern change did not rewrite the filter)")
        }
        guard (try? String(contentsOfFile: markerPath, encoding: .utf8)) == token2 else {
            return report(name, slug, false, "(an exclude-pattern-only change wrongly refreshed the resync marker)")
        }

        // One-way profiles never get a marker.
        let oneWayFilter = "\(dir)/oneway-exclude.txt"
        let oneWayMarker = "\(dir)/oneway.resync-pending"
        var oneWay = bisync
        oneWay.syncMode = .sync
        oneWay.syncIncludeFolders = []
        try? SyncSetupService.shared.writeExcludeFilter(for: oneWay, at: oneWayFilter, resyncMarkerAt: oneWayMarker)
        oneWay.syncIncludeFolders = ["Keep"]
        try? SyncSetupService.shared.writeExcludeFilter(for: oneWay, at: oneWayFilter, resyncMarkerAt: oneWayMarker)
        guard !fm.fileExists(atPath: oneWayMarker) else {
            return report(name, slug, false, "(one-way profile wrongly got a resync-pending marker)")
        }

        // A marker-write failure rolls the filter back and throws, so the next write retries
        // BOTH. Left updated, the retry would hit the `updated == existing` guard and never
        // write the marker — the scheduled resync silently lost. (The unwritable marker path
        // sits in a directory that doesn't exist; atomic writes never create parents.)
        let filterBeforeFailure = try? String(contentsOfFile: filterPath, encoding: .utf8)
        bisync.syncIncludeFolders = ["Keep", "Deep/Nested", "Other"]
        let unwritableMarker = "\(dir)/no-such-dir/x.resync-pending"
        var markerWriteThrew = false
        do {
            try SyncSetupService.shared.writeExcludeFilter(for: bisync, at: filterPath, resyncMarkerAt: unwritableMarker)
        } catch {
            markerWriteThrew = true
        }
        guard markerWriteThrew else {
            return report(name, slug, false, "(a failed marker write did not throw)")
        }
        guard (try? String(contentsOfFile: filterPath, encoding: .utf8)) == filterBeforeFailure else {
            return report(name, slug, false, "(filter not rolled back after the marker write failed)")
        }
        try? SyncSetupService.shared.writeExcludeFilter(for: bisync, at: filterPath, resyncMarkerAt: markerPath)
        guard let token3 = try? String(contentsOfFile: markerPath, encoding: .utf8), token3 != token2,
              (try? String(contentsOfFile: filterPath, encoding: .utf8))?.contains("+ /Other/**") == true else {
            return report(name, slug, false, "(retry after a failed marker write did not write both the filter and a fresh marker)")
        }

        // ORDER: the filter is written BEFORE the marker. A filter write that fails (its
        // directory doesn't exist) must leave no marker behind — marker-first would have
        // written one already, letting a sync consume it under the old rules.
        let orderMarker = "\(dir)/order.resync-pending"
        var orderProfile = bisync
        orderProfile.syncIncludeFolders = ["Keep"]
        var filterWriteThrew = false
        do {
            try SyncSetupService.shared.writeExcludeFilter(
                for: orderProfile, at: "\(dir)/no-such-dir/exclude.txt", resyncMarkerAt: orderMarker)
        } catch {
            filterWriteThrew = true
        }
        guard filterWriteThrew, !fm.fileExists(atPath: orderMarker) else {
            return report(name, slug, false, "(marker written before the filter — a failed filter write left a resync marker behind)")
        }

        // The marker path the script derives from FILTER_FILE must equal the profile's real
        // `resyncPendingPath` — both are built from the same `{configDirectory}/{shortId}`.
        let prodFilter = bisync.filterFilePath
        guard prodFilter.hasSuffix("-exclude.txt") else {
            return report(name, slug, false, "(filterFilePath does not end in -exclude.txt: \(prodFilter))")
        }
        let scriptDerivedMarkerPath = String(prodFilter.dropLast("-exclude.txt".count)) + ".resync-pending"
        guard scriptDerivedMarkerPath == bisync.resyncPendingPath else {
            return report(name, slug, false, "(script-derived marker path \(scriptDerivedMarkerPath) != resyncPendingPath \(bisync.resyncPendingPath))")
        }

        // The script's marker-removal block must guard on the token it read at start still
        // matching what's on disk — an edit landing mid-run writes a fresh token, which must
        // re-arm the NEXT run instead of being erased by THIS run's own success. (The window
        // to prove this live is sub-second and not reliably reproducible in a dry run, so this
        // is a structural check on the generated script text — a deleted/weakened guard here
        // fails immediately.)
        let scriptSource = SyncSetupService.shared.generateSyncScript()
        guard scriptSource.contains(#"if [[ "$CURRENT_RESYNC_TOKEN" == "$RESYNC_TOKEN" ]]; then"#) else {
            return report(name, slug, false, "(script's marker removal no longer guards on an unchanged token)")
        }

        // The REQUIRED_SESSIONS computation must flag a fallback as its OWN distinct bisync
        // session not only when FALLBACK_REQUIRES_CACHE_REBUILD is true (a wire-type change),
        // but also whenever FALLBACK_PATH is set — the fallback block above (same script) swaps
        // the entire REMOTE reference in EITHER case, so REQUIRED_SESSIONS must mirror exactly
        // the same condition or a same-wire-type fallback with its own path silently falls back
        // to single-session (pre-fix) behavior. Extract the real snippet and run it for real
        // rather than asserting on source text, so a change to the condition's wording can't
        // pass this check while still being wrong.
        guard let snippetStart = scriptSource.range(of: "PRIMARY_SESSION_NAME=$(python3 -c \"") else {
            return report(name, slug, false, "(REQUIRED_SESSIONS snippet not found in the sync script)")
        }
        guard let snippetEnd = scriptSource.range(of: "# Selective-folders resync marker",
                                                   range: snippetStart.upperBound..<scriptSource.endIndex) else {
            let tail = String(scriptSource[snippetStart.lowerBound...].prefix(600))
            return report(name, slug, false, "(REQUIRED_SESSIONS end marker not found; text after start:\n\(tail))")
        }
        let requiredSessionsSnippet = String(scriptSource[snippetStart.lowerBound..<snippetEnd.lowerBound])
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/bin/bash")
        probe.arguments = ["-c", requiredSessionsSnippet + "\necho \"${#REQUIRED_SESSIONS[@]}|${REQUIRED_SESSIONS[*]}\""]
        probe.environment = [
            "PRIMARY_REMOTE_REF": "nas:Music",
            "LOCAL_PATH": "/Users/me/Music",
            "FALLBACK_REMOTE": "nas-qc",
            "FALLBACK_PATH": "volume1/Music",
            "FALLBACK_REQUIRES_CACHE_REBUILD": "false",
        ]
        let probeOut = Pipe()
        probe.standardOutput = probeOut
        probe.standardError = FileHandle.nullDevice
        do {
            try probe.run()
        } catch {
            return report(name, slug, false, "(could not run REQUIRED_SESSIONS probe: \(error))")
        }
        let probeData = probeOut.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        var probeResult = String(decoding: probeData, as: UTF8.self)
        if probeResult.hasSuffix("\n") { probeResult.removeLast() }
        let probeParts = probeResult.split(separator: "|", maxSplits: 1).map(String.init)
        guard probe.terminationStatus == 0, probeParts.first == "2" else {
            return report(name, slug, false, "(a same-wire-type fallback with its own FALLBACK_PATH did not get its own REQUIRED_SESSIONS entry: \(probeResult))")
        }

        // --- Part 2: the real generated script, run for real, against a local-backed alias remote ---
        let root = "\(selfTestRoot)/si6-script-\(UUID().uuidString)"
        let localPath = "\(root)/local"
        let remoteTarget = "\(root)/remote"
        let cfgDir = "\(root)/cfg"
        for d in [localPath, remoteTarget, cfgDir] {
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
        }
        try? fm.createDirectory(atPath: "\(localPath)/Keep", withIntermediateDirectories: true)
        try? "hello".write(toFile: "\(localPath)/Keep/hello.txt", atomically: true, encoding: .utf8)

        var scriptProfile = sampleProfile(name: "SI6Script")
        scriptProfile.syncMode = .bisync
        scriptProfile.rcloneRemote = "si6remote:"
        scriptProfile.remotePath = ""
        scriptProfile.localSyncPath = localPath
        scriptProfile.syncIncludeFolders = ["Keep"]

        let scriptFilterPath = "\(cfgDir)/si6-exclude.txt"
        let scriptMarkerPath = "\(cfgDir)/si6.resync-pending"
        try? SyncSetupService.shared.writeExcludeFilter(for: scriptProfile, at: scriptFilterPath, resyncMarkerAt: scriptMarkerPath)
        guard fm.fileExists(atPath: scriptMarkerPath) else {
            return report(name, slug, false, "(no marker written for the script fixture)")
        }

        // Pre-seed bisync "has prior listings" at rclone's own FIXED work dir (never
        // configurable) so only the marker — not the first-run bootstrap — explains the
        // resync this run takes. Cleaned up unconditionally afterward.
        let session = SyncSetupService.bisyncSessionName(for: scriptProfile)
        let workDir = SyncSetupService.bisyncWorkDir
        try? fm.createDirectory(atPath: workDir, withIntermediateDirectories: true)
        let listing1 = "\(workDir)/\(session).path1.lst"
        let listing2 = "\(workDir)/\(session).path2.lst"
        try? "".write(toFile: listing1, atomically: true, encoding: .utf8)
        try? "".write(toFile: listing2, atomically: true, encoding: .utf8)
        defer {
            // The two REAL bisync runs below also write their own session files into this
            // FIXED, non-configurable, non-selfTestRoot-scoped directory (.lst-old backups,
            // renamed .lst-new, a .lck, etc.) — remove every file this session could have
            // left behind, not just the two listings this fixture pre-seeded, so repeated
            // self-test runs don't pile up stray session files under the user's real
            // rclone bisync cache.
            if let entries = try? fm.contentsOfDirectory(atPath: workDir) {
                for entry in entries where entry.hasPrefix("\(session).") {
                    try? fm.removeItem(atPath: "\(workDir)/\(entry)")
                }
            }
            SyncSetupService.shared.removeBisyncLock(for: scriptProfile)
        }

        let rcloneConfig = aliasRcloneConfig(name: "si6remote", path: remoteTarget)
        let result = dryRunMountScript(
            profile: scriptProfile,
            rcloneConfig: rcloneConfig,
            timeout: 30,
            dryRun: false,
            configOverrides: ["filterPath": scriptFilterPath]
        )
        guard result.exitCode == 0 else {
            return report(name, slug, false, "(real bisync run with marker present exited \(result.exitCode): \(result.log))")
        }
        guard result.log.contains("sync folders changed") else {
            return report(name, slug, false, "(script did not log the marker-driven resync reason: \(result.log))")
        }
        guard !fm.fileExists(atPath: scriptMarkerPath) else {
            return report(name, slug, false, "(marker not cleared after a successful run with an unchanged token)")
        }
        guard fm.fileExists(atPath: "\(remoteTarget)/Keep/hello.txt") else {
            return report(name, slug, false, "(resync did not actually copy the included folder to the remote)")
        }

        // A second run with no marker present never logs the marker-driven reason.
        let result2 = dryRunMountScript(
            profile: scriptProfile,
            rcloneConfig: rcloneConfig,
            timeout: 30,
            dryRun: false,
            configOverrides: ["filterPath": scriptFilterPath]
        )
        guard result2.exitCode == 0, !result2.log.contains("sync folders changed") else {
            return report(name, slug, false, "(a run with no marker present logged the marker-driven reason: exit=\(result2.exitCode) log=\(result2.log))")
        }

        return report(name, slug, true)
    }

    /// `OverlaySyncService.run` is `async`; these self-tests are synchronous, so bridge with
    /// a semaphore rather than threading `async`/`await` through the whole self-test suite.
    /// Call as `await_ { await someAsyncCall(...) }` — a plain `@escaping` closure, not
    /// `@autoclosure`, since Swift rejects an `async` autoclosure inside a non-`async`
    /// function.
    ///
    /// **Cannot be a bare blocking `semaphore.wait()` on the calling thread.** This runs
    /// from `ConfigSelfTest.run()`, called synchronously from `SyncTrayApp.init()` —
    /// BEFORE `NSApplicationMain`/the app's run loop ever starts. Empirically (verified with
    /// a minimal standalone repro), Swift Concurrency's global executor does not resume a
    /// `Task` at all at this point in process startup if the thread that created it is
    /// blocked in a raw `dispatch_semaphore_wait` — even a `Task.detached` whose body never
    /// awaits anything real hangs forever. Moving the actual wait to a background thread and
    /// pumping `RunLoop.current` on the calling thread instead (a resource the executor
    /// apparently DOES need serviced this early) unblocks it reliably.
    private static func await_<T>(_ operation: @escaping () async -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        var result: T!
        Task.detached {
            result = await operation()
            semaphore.signal()
        }
        var done = false
        DispatchQueue.global().async {
            semaphore.wait()
            done = true
        }
        while !done {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        return result
    }

    // MARK: - AC-CM1 — tree kinds: vfs + vfsMeta, one CacheSubtree pair per migrating profile

    private static func testCacheMigrationTreeKinds() -> Bool {
        guard Set(CacheTreeKind.allCases.map { $0.rawValue }) == Set(["vfs", "vfsMeta"]) else {
            return report("AC-CM1", "cache-migration-tree-kinds", false, "(CacheTreeKind.allCases != [vfs, vfsMeta])")
        }
        let profile = mountProfile(remotePath: "Kaiju", vfsCachePath: "/tmp/cm1-src")
        guard case .success(let plan) = CacheMigrationPlanner.plan(
            moving: profile, allProfiles: [profile], to: "/tmp/cm1-dest", coMigrate: []
        ) else {
            return report("AC-CM1", "cache-migration-tree-kinds", false, "(plan failed)")
        }
        let kinds = Set(plan.subtrees.map { $0.kind })
        guard kinds == Set(CacheTreeKind.allCases) else {
            return report("AC-CM1", "cache-migration-tree-kinds", false, "(plan subtrees missing a kind: \(kinds))")
        }
        return report("AC-CM1", "cache-migration-tree-kinds", true)
    }

    // MARK: - AC-CM2 — single key home: cacheDirectory(for:) and the planner agree

    private static func testCacheMigrationKeyDerivation() -> Bool {
        var profile = mountProfile(remotePath: "Kaiju/KAIJU", vfsCachePath: "~/.cache/rclone")
        profile.rcloneRemote = "synology:"

        let key = VFSCacheService.cacheRelativePath(for: profile)
        guard key == "synology/Kaiju/KAIJU" else {
            return report("AC-CM2", "cache-migration-key-derivation", false, "(cacheRelativePath produced \(key))")
        }

        let normalized = CacheMigrationPlanner.normalizeRoot("~/.cache/rclone/")
        let expanded = ("~/.cache/rclone" as NSString).expandingTildeInPath
        guard normalized == expanded else {
            return report("AC-CM2", "cache-migration-key-derivation", false, "(normalizeRoot did not expand ~: \(normalized) vs \(expanded))")
        }

        guard case .success(let plan) = CacheMigrationPlanner.plan(
            moving: profile, allProfiles: [profile], to: "/tmp/cm2-dest", coMigrate: []
        ) else {
            return report("AC-CM2", "cache-migration-key-derivation", false, "(plan failed)")
        }
        guard plan.subtrees.allSatisfy({ $0.relativePath == key }) else {
            return report("AC-CM2", "cache-migration-key-derivation", false, "(planner used a different key than cacheRelativePath)")
        }
        return report("AC-CM2", "cache-migration-key-derivation", true)
    }

    // MARK: - AC-CM3 — overlap classification: nested sibling excluded/co-migrated/disjoint

    private static func testCacheMigrationOverlap() -> Bool {
        // The cache key is always the remote-named layout now, so two profiles can only
        // address the same on-disk bytes when one remote path nests inside the other's.
        let sharedRoot = "/tmp/cm3-src"
        let parent = mountProfile(name: "Parent", remotePath: "Kaiju/KAIJU", vfsCachePath: sharedRoot)
        let child = mountProfile(name: "Child", remotePath: "Kaiju/KAIJU/Reaper", vfsCachePath: sharedRoot)
        let disjoint = mountProfile(name: "Disjoint", remotePath: "OtherShare", vfsCachePath: sharedRoot)
        let all = [parent, child, disjoint]

        switch CacheMigrationPlanner.plan(moving: parent, allProfiles: all, to: "/tmp/cm3-dest", coMigrate: []) {
        case .failure(.unresolvedOverlap(let ids)):
            guard ids == [child.id] else {
                return report("AC-CM3", "cache-migration-overlap", false, "(unresolvedOverlap named \(ids), expected [child])")
            }
        default:
            return report("AC-CM3", "cache-migration-overlap", false, "(nested, non-co-migrated sibling did not reject with unresolvedOverlap)")
        }

        guard case .success(let plan) = CacheMigrationPlanner.plan(
            moving: parent, allProfiles: all, to: "/tmp/cm3-dest", coMigrate: [child.id]
        ) else {
            return report("AC-CM3", "cache-migration-overlap", false, "(co-migrated plan rejected)")
        }
        guard plan.profileIdsToRewrite.contains(child.id) else {
            return report("AC-CM3", "cache-migration-overlap", false, "(co-migrated child missing from profileIdsToRewrite)")
        }
        guard plan.subtrees.contains(where: { $0.relativePath == VFSCacheService.cacheRelativePath(for: child) }) else {
            return report("AC-CM3", "cache-migration-overlap", false, "(co-migrated child's subtree missing from plan)")
        }
        guard plan.sameRootProfiles == [disjoint.id] else {
            return report("AC-CM3", "cache-migration-overlap", false, "(sameRootProfiles \(plan.sameRootProfiles) != [disjoint])")
        }

        // A disjoint pair (different primary remotes) is same-root at most, never overlapping.
        var otherRemote = disjoint
        otherRemote.rcloneRemote = "synology-sftp:"
        otherRemote.remotePath = "Kaiju/KAIJU/Nested"
        let (overlapping, sameRoot) = CacheMigrationPlanner.classifySiblings(
            of: parent, sourceRoot: sharedRoot, allProfiles: [parent, otherRemote])
        guard overlapping.isEmpty, sameRoot.map({ $0.id }) == [otherRemote.id] else {
            return report("AC-CM3", "cache-migration-overlap", false,
                          "(profiles on different primary remotes should be same-root, not overlapping)")
        }

        return report("AC-CM3", "cache-migration-overlap", true)
    }

    // MARK: - AC-CM4 — volume routing: same-volume moveItem, cross-volume per-file copy

    private static func testCacheMigrationVolumeRouting() -> Bool {
        let profile = mountProfile(remotePath: "Kaiju", vfsCachePath: "/tmp/cm4-src")
        guard case .success(let plan) = CacheMigrationPlanner.plan(
            moving: profile, allProfiles: [profile], to: "/tmp/cm4-dest", coMigrate: []
        ) else {
            return report("AC-CM4", "cache-migration-volume-routing", false, "(plan failed)")
        }
        let key = VFSCacheService.cacheRelativePath(for: profile)
        let sourceContent = "/tmp/cm4-src/vfs/\(key)"
        let sourceMeta = "/tmp/cm4-src/vfsMeta/\(key)"

        let (sameSystem, sameFake) = fakeCacheMigrationFileSystem()
        sameFake.directories.insert(sourceContent)
        sameFake.directories.insert(sourceMeta)
        sameFake.files["\(sourceContent)/file.bin"] = 10
        sameFake.files["\(sourceMeta)/file.bin"] = 1
        let engine1 = CacheMigrationEngine(fs: sameSystem)
        guard case .success(let pf1) = engine1.preflight(plan), pf1.sameVolume else {
            return report("AC-CM4", "cache-migration-volume-routing", false, "(same-volume fake did not preflight as sameVolume)")
        }
        let outcome1 = engine1.run(plan, pf1)
        guard outcome1.result == .completed, sameFake.movedPaths.count == 2, sameFake.copiedPaths.isEmpty else {
            return report("AC-CM4", "cache-migration-volume-routing", false, "(same-volume run did not use moveItem exclusively: moved=\(sameFake.movedPaths.count) copied=\(sameFake.copiedPaths.count))")
        }

        let (crossSystem, crossFake) = fakeCacheMigrationFileSystem()
        crossFake.directories.insert(sourceContent)
        crossFake.directories.insert(sourceMeta)
        crossFake.files["\(sourceContent)/file.bin"] = 10
        crossFake.files["\(sourceMeta)/file.bin"] = 1
        crossFake.volumeOf["/tmp/cm4-dest"] = "other-volume"
        let engine2 = CacheMigrationEngine(fs: crossSystem)
        guard case .success(let pf2) = engine2.preflight(plan), !pf2.sameVolume else {
            return report("AC-CM4", "cache-migration-volume-routing", false, "(cross-volume fake preflighted as sameVolume)")
        }
        let outcome2 = engine2.run(plan, pf2)
        guard outcome2.result == .completed, crossFake.movedPaths.isEmpty, crossFake.copiedPaths.count == 2 else {
            return report("AC-CM4", "cache-migration-volume-routing", false, "(cross-volume run used moveItem: moved=\(crossFake.movedPaths.count) copied=\(crossFake.copiedPaths.count))")
        }

        return report("AC-CM4", "cache-migration-volume-routing", true)
    }

    // MARK: - AC-CM5 — free-space preflight, both directions

    private static func testCacheMigrationSpacePreflight() -> Bool {
        let profile = mountProfile(remotePath: "Kaiju", vfsCachePath: "/tmp/cm5-src")
        guard case .success(let plan) = CacheMigrationPlanner.plan(
            moving: profile, allProfiles: [profile], to: "/tmp/cm5-dest", coMigrate: []
        ) else {
            return report("AC-CM5", "cache-migration-space-preflight", false, "(plan failed)")
        }
        let key = VFSCacheService.cacheRelativePath(for: profile)
        let sourceContent = "/tmp/cm5-src/vfs/\(key)"
        let sourceMeta = "/tmp/cm5-src/vfsMeta/\(key)"

        let (system, fake) = fakeCacheMigrationFileSystem()
        fake.directories.insert(sourceContent)
        fake.directories.insert(sourceMeta)
        fake.files["\(sourceContent)/big.bin"] = 1_000_000_000
        fake.volumeOf["/tmp/cm5-dest"] = "other-volume"
        let engine = CacheMigrationEngine(fs: system)

        fake.availableCapacityBytes = 500_000_000
        switch engine.preflight(plan) {
        case .failure(.insufficientSpace(let required, let available)):
            guard required > available, available == 500_000_000 else {
                return report("AC-CM5", "cache-migration-space-preflight", false, "(unexpected required/available: \(required)/\(available))")
            }
        default:
            return report("AC-CM5", "cache-migration-space-preflight", false, "(low-capacity fake did not reject insufficientSpace)")
        }
        guard !fake.files.keys.contains(where: { $0.hasPrefix("/tmp/cm5-dest") }) else {
            return report("AC-CM5", "cache-migration-space-preflight", false, "(a destination file was created despite the rejection)")
        }
        // Finding 9 — the destination ROOT directory itself must not be
        // created before a rejection is determined either. Materializing it
        // first would make a not-yet-mounted `/Volumes/...` destination
        // read back as a plain directory on the BOOT disk on the very next
        // `volumeIdentifier`/`availableCapacity` probe — silently skipping
        // this exact space check on a retry.
        guard !fake.directories.contains("/tmp/cm5-dest") else {
            return report("AC-CM5", "cache-migration-space-preflight", false, "(the destination root itself was created despite the insufficientSpace rejection)")
        }

        fake.availableCapacityBytes = 0
        guard case .failure(.insufficientSpace) = engine.preflight(plan) else {
            return report("AC-CM5", "cache-migration-space-preflight", false, "(zero-capacity fake did not reject insufficientSpace)")
        }

        fake.availableCapacityBytes = Int64.max
        guard case .success = engine.preflight(plan) else {
            return report("AC-CM5", "cache-migration-space-preflight", false, "(ample-capacity fake still rejected)")
        }

        return report("AC-CM5", "cache-migration-space-preflight", true)
    }

    // MARK: - AC-CM6 — verify-before-delete order, both a mismatch and a clean copy

    private static func testCacheMigrationVerifyOrder() -> Bool {
        let profile = mountProfile(remotePath: "Kaiju", vfsCachePath: "/tmp/cm6-src")
        guard case .success(let plan) = CacheMigrationPlanner.plan(
            moving: profile, allProfiles: [profile], to: "/tmp/cm6-dest", coMigrate: []
        ) else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(plan failed)")
        }
        let key = VFSCacheService.cacheRelativePath(for: profile)
        let sourceContent = "/tmp/cm6-src/vfs/\(key)"
        let sourceMeta = "/tmp/cm6-src/vfsMeta/\(key)"
        let badPath = "\(sourceContent)/bad.bin"
        let destBad = "/tmp/cm6-dest/vfs/\(key)/bad.bin"

        let (mismatchSystem, mismatchFake) = fakeCacheMigrationFileSystem()
        mismatchFake.directories.insert(sourceContent)
        mismatchFake.directories.insert(sourceMeta)
        mismatchFake.files[badPath] = 42
        mismatchFake.volumeOf["/tmp/cm6-dest"] = "other-volume"
        mismatchFake.writeMismatchAt.insert(destBad)
        let engine1 = CacheMigrationEngine(fs: mismatchSystem)
        guard case .success(let pf1) = engine1.preflight(plan) else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(preflight failed for mismatch fixture)")
        }
        let outcome1 = engine1.run(plan, pf1)
        guard case .failed(.verifyMismatch, _) = outcome1.result else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(size mismatch did not produce .verifyMismatch: \(outcome1.result))")
        }
        guard mismatchFake.files[badPath] == 42 else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(source file was removed despite a verify mismatch)")
        }
        guard mismatchFake.files[destBad] == nil else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(destination partial was not removed after a verify mismatch)")
        }
        // Finding 10 — pruning empty source directories must never run on a
        // FAILED move: the parent directories a rollback needs to restore
        // into must still be there.
        guard mismatchFake.removeEmptyDirectoriesCalls.isEmpty else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(prune ran despite a verify-mismatch failure: \(mismatchFake.removeEmptyDirectoriesCalls))")
        }

        let goodPath = "\(sourceContent)/good.bin"
        let (goodSystem, goodFake) = fakeCacheMigrationFileSystem()
        goodFake.directories.insert(sourceContent)
        goodFake.directories.insert(sourceMeta)
        goodFake.files[goodPath] = 7
        goodFake.volumeOf["/tmp/cm6-dest"] = "other-volume"
        let engine2 = CacheMigrationEngine(fs: goodSystem)
        guard case .success(let pf2) = engine2.preflight(plan) else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(preflight failed for good fixture)")
        }
        let outcome2 = engine2.run(plan, pf2)
        guard outcome2.result == .completed else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(clean copy did not complete: \(outcome2.result))")
        }
        guard goodFake.removedPaths.contains(goodPath) else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(source file was never removed)")
        }
        // Finding 10, positive half — on a CONFIRMED-complete move, prune
        // must run exactly once per `vfs`/`vfsMeta` subtree at the source
        // ROOT, and never against the bare, unscoped cache root — a
        // profile's `vfsCachePath` commonly shares its parent directory
        // with rclone's own bisync cache, so an unscoped prune could delete
        // an unrelated profile's state.
        let expectedPruneRoots = Set(CacheTreeKind.allCases.map { "/tmp/cm6-src/\($0.rawValue)" })
        guard Set(goodFake.removeEmptyDirectoriesCalls) == expectedPruneRoots else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(prune did not run once per vfs/vfsMeta subtree: \(goodFake.removeEmptyDirectoriesCalls))")
        }
        guard !goodFake.removeEmptyDirectoriesCalls.contains("/tmp/cm6-src") else {
            return report("AC-CM6", "cache-migration-verify-order", false, "(prune ran against the bare, unscoped cache root)")
        }

        return report("AC-CM6", "cache-migration-verify-order", true)
    }

    // MARK: - AC-CM7 — persist on a completed move OR an empty source, never otherwise

    private static func testCacheMigrationPersistOnSuccess() -> Bool {
        // The gate persists on exactly TWO outcomes: a completed move, and
        // `.nothingToMove` — an empty/absent source cache is nothing to lose,
        // so re-pointing the profile at the new root is the whole job and
        // refusing to persist would leave the user's Save silently ignored.
        //
        // This test previously asserted `!shouldPersist(.nothingToMove)`,
        // written against the single-case version of the gate and never
        // updated when `.nothingToMove` was added to it. It therefore failed
        // deterministically, which nothing caught because `--self-test` was
        // not wired into CI — it is now (the `test` job's "Self-test" step).
        let persisting: [(String, CacheMigrationOutcome)] = [
            ("completed", CacheMigrationOutcome(result: .completed, filesMoved: 3, bytesMoved: 300, sameVolume: true)),
            ("nothingToMove", CacheMigrationOutcome(result: .preflightRejected(.nothingToMove), filesMoved: 0, bytesMoved: 0, sameVolume: false)),
        ]
        for (label, outcome) in persisting where !CacheMigrationPersistDecision.shouldPersist(outcome) {
            return report("AC-CM7", "cache-migration-persist-on-success", false, "(\(label) did not persist)")
        }

        // Everything else must leave `vfsCachePath` alone, so a `.profile.json`
        // can never name a cache directory the bytes did not actually reach.
        let notPersisting: [(String, CacheMigrationOutcome)] = [
            ("cancelled", CacheMigrationOutcome(result: .cancelled, filesMoved: 1, bytesMoved: 10, sameVolume: true)),
            ("failed/verifyMismatch", CacheMigrationOutcome(result: .failed(.verifyMismatch, rolledBack: true), filesMoved: 0, bytesMoved: 0, sameVolume: true)),
            ("failed/ioError", CacheMigrationOutcome(result: .failed(.ioError, rolledBack: false), filesMoved: 2, bytesMoved: 20, sameVolume: false)),
            ("rejected/destinationUnwritable", CacheMigrationOutcome(result: .preflightRejected(.destinationUnwritable), filesMoved: 0, bytesMoved: 0, sameVolume: false)),
            ("rejected/insufficientSpace", CacheMigrationOutcome(result: .preflightRejected(.insufficientSpace(requiredBytes: 10, availableBytes: 1)), filesMoved: 0, bytesMoved: 0, sameVolume: false)),
            ("rejected/cancelled", CacheMigrationOutcome(result: .preflightRejected(.cancelled), filesMoved: 0, bytesMoved: 0, sameVolume: false)),
        ]
        for (label, outcome) in notPersisting where CacheMigrationPersistDecision.shouldPersist(outcome) {
            return report("AC-CM7", "cache-migration-persist-on-success", false, "(\(label) persisted)")
        }
        return report("AC-CM7", "cache-migration-persist-on-success", true)
    }

    // MARK: - AC-CM8 — cancel at a file boundary; resume skips a matching destination

    private static func testCacheMigrationCancelResume() -> Bool {
        let profile = mountProfile(remotePath: "Kaiju", vfsCachePath: "/tmp/cm8-src")
        guard case .success(let plan) = CacheMigrationPlanner.plan(
            moving: profile, allProfiles: [profile], to: "/tmp/cm8-dest", coMigrate: []
        ) else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(plan failed)")
        }
        let key = VFSCacheService.cacheRelativePath(for: profile)
        let sourceContent = "/tmp/cm8-src/vfs/\(key)"
        let sourceMeta = "/tmp/cm8-src/vfsMeta/\(key)"

        let (cancelSystem, cancelFake) = fakeCacheMigrationFileSystem()
        cancelFake.directories.insert(sourceContent)
        cancelFake.directories.insert(sourceMeta)
        cancelFake.files["\(sourceContent)/a.bin"] = 5
        cancelFake.volumeOf["/tmp/cm8-dest"] = "other-volume"
        // Cancellation is polled in TWO places and both are asserted here.
        // First: `preflight` itself, whose full-tree enumeration can take a
        // while and must not run to completion after Cancel. An engine that
        // is already cancelled therefore never returns a preflight at all —
        // which is why this fixture cannot use a permanently-true flag to
        // reach the file loop below, as it previously tried to.
        let alwaysCancelled = CacheMigrationEngine(fs: cancelSystem, isCancelled: { true })
        guard case .failure(.cancelled) = alwaysCancelled.preflight(plan) else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(preflight does not poll cancellation)")
        }

        // Second: the file loop. Let preflight succeed, then cancel, so the
        // run is stopped at a file boundary with the source left intact.
        var cancelAfterPreflight = false
        let engine1 = CacheMigrationEngine(fs: cancelSystem, isCancelled: { cancelAfterPreflight })
        guard case .success(let pf1) = engine1.preflight(plan) else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(preflight failed for cancel fixture)")
        }
        cancelAfterPreflight = true
        let outcome1 = engine1.run(plan, pf1)
        guard outcome1.result == .cancelled, outcome1.filesMoved == 0 else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(isCancelled=true did not stop the run: \(outcome1.result))")
        }
        guard cancelFake.files["\(sourceContent)/a.bin"] == 5 else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(source removed despite cancellation)")
        }

        let (resumeSystem, resumeFake) = fakeCacheMigrationFileSystem()
        resumeFake.directories.insert(sourceContent)
        resumeFake.directories.insert(sourceMeta)
        resumeFake.files["\(sourceContent)/a.bin"] = 5
        resumeFake.files["/tmp/cm8-dest/vfs/\(key)/a.bin"] = 5  // already moved by a prior, interrupted run
        resumeFake.volumeOf["/tmp/cm8-dest"] = "other-volume"
        let engine2 = CacheMigrationEngine(fs: resumeSystem)
        guard case .success(let pf2) = engine2.preflight(plan) else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(preflight failed for resume fixture)")
        }
        let outcome2 = engine2.run(plan, pf2)
        guard outcome2.result == .completed, resumeFake.copiedPaths.isEmpty else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(resume re-copied an already-matching destination file: \(resumeFake.copiedPaths))")
        }
        guard resumeFake.files["\(sourceContent)/a.bin"] == nil else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(resumed source file was not cleaned up)")
        }

        // Finding 5 — a RESUMED file is just as moved as one this run copied:
        // its source copy is gone, so the destination holds the only copy and
        // a later rollback must restore it. Tracking `movedDestPaths` only in
        // the copy arm left every resumed file stranded at the destination
        // while `rollback` still returned true, so a "reverted" source tree
        // came back silently incomplete. Resume one file, then fail the next,
        // and require the resumed one back at the source.
        let (rollbackSystem, rollbackFake) = fakeCacheMigrationFileSystem()
        let resumedSource = "\(sourceContent)/a.bin"
        let resumedDest = "/tmp/cm8-dest/vfs/\(key)/a.bin"
        let failingSource = "\(sourceMeta)/b.bin"
        let failingDest = "/tmp/cm8-dest/vfsMeta/\(key)/b.bin"
        rollbackFake.directories.insert(sourceContent)
        rollbackFake.directories.insert(sourceMeta)
        rollbackFake.files[resumedSource] = 5
        rollbackFake.files[resumedDest] = 5      // already relocated by the interrupted run
        rollbackFake.files[failingSource] = 9
        rollbackFake.volumeOf["/tmp/cm8-dest"] = "other-volume"
        rollbackFake.writeMismatchAt.insert(failingDest)
        let engine3 = CacheMigrationEngine(fs: rollbackSystem)
        guard case .success(let pf3) = engine3.preflight(plan) else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(preflight failed for resume-rollback fixture)")
        }
        let outcome3 = engine3.run(plan, pf3)
        guard case .failed(.verifyMismatch, let resumeRolledBack) = outcome3.result else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(resume-rollback fixture did not fail on the second file: \(outcome3.result))")
        }
        guard rollbackFake.files[resumedSource] == 5 else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(rollback stranded the RESUMED file at the destination — its source was not restored)")
        }
        guard rollbackFake.files[resumedDest] == nil, resumeRolledBack else {
            return report("AC-CM8", "cache-migration-cancel-resume", false, "(resumed file's destination copy survived a completed rollback, or rollback reported failure: rolledBack=\(resumeRolledBack))")
        }

        return report("AC-CM8", "cache-migration-cancel-resume", true)
    }

    // MARK: - AC-CM9 — install runs on every exit path via the launchd bracket

    private static func testCacheMigrationInstallOnEveryPath() -> Bool {
        var events: [String] = []
        let profileId = UUID()
        CacheMigrationBracket.run(
            affectedProfileIds: [profileId],
            installedProfileIds: [profileId],
            cancelWarm: { _ in },
            uninstall: { events.append("uninstall:\($0)") },
            install: { events.append("install:\($0)") },
            body: { events.append("move") }
        )
        guard events == ["uninstall:\(profileId)", "move", "install:\(profileId)"] else {
            return report("AC-CM9", "cache-migration-install-on-every-path", false, "(unexpected order: \(events))")
        }

        var events2: [String] = []
        let outcome = CacheMigrationBracket.run(
            affectedProfileIds: [],
            installedProfileIds: [profileId],
            cancelWarm: { _ in },
            uninstall: { events2.append("uninstall:\($0)") },
            install: { events2.append("install:\($0)") },
            body: { () -> String in
                events2.append("move-failed")
                return "failed"
            }
        )
        guard outcome == "failed", events2 == ["uninstall:\(profileId)", "move-failed", "install:\(profileId)"] else {
            return report("AC-CM9", "cache-migration-install-on-every-path", false, "(install did not run after a failed body: \(events2))")
        }

        // Finding 15 — `CacheMigrationBracket` is a spy-tested STAND-IN,
        // deliberately never called by `migrateCacheDirectory` itself (see
        // that function's doc comment) because `checks.yaml`'s AC-9 already
        // asserts the literal call sequence in ITS body. That leaves a real
        // ordering regression in the actual orchestration free to pass
        // every assertion above, since none of them read `SyncManager.swift`
        // at all — a fake-that-can't-fail
        // (`global::aw-lessons::mock-that-reimplements-the-thing-under-test`).
        // Assert the SAME ordering against the real source too.
        guard let source = readSourceFile("Services/SyncManager.swift"),
              let body = extractFunctionBody(startingAt: "private func migrateCacheDirectory(", in: source),
              let rollbackBody = extractFunctionBody(startingAt: "func rollbackCacheMigration(", in: source),
              let detachBody = extractFunctionBody(startingAt: "private func detachForCacheMigration(", in: source),
              let reinstallBody = extractFunctionBody(startingAt: "private func reinstallAfterCacheMigration(", in: source) else {
            return report("AC-CM9", "cache-migration-install-on-every-path", false, "(could not read the real migration bracket source)")
        }
        // The two halves of the bracket live in shared helpers now, so the
        // forward move and the rollback cannot implement it differently.
        // Assert the helpers really do the work, then that both call sites
        // detach before they re-install.
        guard detachBody.contains("setupService.uninstall"),
              reinstallBody.contains("setupService.install"),
              reinstallBody.contains("updateAppGroupMountPaths()") else {
            return report("AC-CM9", "cache-migration-install-on-every-path", false, "(the shared detach/reinstall helpers no longer uninstall/install)")
        }
        guard let uninstallRange = body.range(of: "detachForCacheMigration("),
              let installRange = body.range(of: "reinstallAfterCacheMigration(") else {
            return report("AC-CM9", "cache-migration-install-on-every-path", false, "(migrateCacheDirectory no longer brackets the move)")
        }
        guard uninstallRange.lowerBound < installRange.lowerBound, body.contains("defer {") else {
            return report("AC-CM9", "cache-migration-install-on-every-path", false, "(migrateCacheDirectory does not detach before re-installing via a defer)")
        }

        // The ROLLBACK needs the same bracket. It had none: by the time the
        // user is offered "Resume or roll back?", the forward move's `defer`
        // has already re-installed the agent, so the mount is live again on
        // `sourceRoot` — exactly the tree the reverse move writes into.
        // Relocating files into a live `rclone nfsmount`'s `--cache-dir` is
        // the corruption path the pre-move warm cancellation exists to avoid.
        guard let rollbackDetach = rollbackBody.range(of: "detachForCacheMigration("),
              let rollbackInstall = rollbackBody.range(of: "reinstallAfterCacheMigration("),
              rollbackDetach.lowerBound < rollbackInstall.lowerBound else {
            return report("AC-CM9", "cache-migration-install-on-every-path", false, "(rollbackCacheMigration does not detach before re-installing — it would move files into a live mount)")
        }

        return report("AC-CM9", "cache-migration-install-on-every-path", true)
    }

    // MARK: - AC-CM10 — warm is cancelled for every affected profile before uninstall

    private static func testCacheMigrationWarmCancelledFirst() -> Bool {
        var events: [String] = []
        let profileId = UUID()
        let sibling = UUID()
        CacheMigrationBracket.run(
            affectedProfileIds: [profileId, sibling],
            installedProfileIds: [profileId],
            cancelWarm: { events.append("warm:\($0)") },
            uninstall: { events.append("uninstall:\($0)") },
            install: { events.append("install:\($0)") },
            body: { events.append("move") }
        )
        guard events.first == "warm:\(profileId)", events.count > 1, events[1] == "warm:\(sibling)" else {
            return report("AC-CM10", "cache-migration-warm-cancelled-first", false, "(warm cancel did not fire first for every affected profile: \(events))")
        }
        guard let warmIdx = events.firstIndex(of: "warm:\(sibling)"),
              let uninstallIdx = events.firstIndex(where: { $0.hasPrefix("uninstall:") }),
              warmIdx < uninstallIdx else {
            return report("AC-CM10", "cache-migration-warm-cancelled-first", false, "(cancelWarm did not precede uninstall: \(events))")
        }

        // Finding 15 — same real-source cross-check as AC-CM9 above,
        // against the actual `migrateCacheDirectory`, not the spy-tested
        // `CacheMigrationBracket` stand-in.
        guard let source = readSourceFile("Services/SyncManager.swift"),
              let body = extractFunctionBody(startingAt: "private func migrateCacheDirectory(", in: source),
              let rollbackBody = extractFunctionBody(startingAt: "func rollbackCacheMigration(", in: source) else {
            return report("AC-CM10", "cache-migration-warm-cancelled-first", false, "(could not read the real migration source)")
        }
        guard let warmRange = body.range(of: "cancelWarm(for: id)"),
              let uninstallRange = body.range(of: "detachForCacheMigration(") else {
            return report("AC-CM10", "cache-migration-warm-cancelled-first", false, "(real source missing a cancelWarm/detach call)")
        }
        guard warmRange.lowerBound < uninstallRange.lowerBound else {
            return report("AC-CM10", "cache-migration-warm-cancelled-first", false, "(real source does not cancel warm before detaching)")
        }

        // Same requirement for the reverse move — a warm reading through the
        // re-established mount races a rollback exactly as it races a
        // forward move.
        guard let rollbackWarm = rollbackBody.range(of: "cancelWarm(for: id)"),
              let rollbackDetach = rollbackBody.range(of: "detachForCacheMigration("),
              rollbackWarm.lowerBound < rollbackDetach.lowerBound else {
            return report("AC-CM10", "cache-migration-warm-cancelled-first", false, "(rollbackCacheMigration does not cancel warm before detaching)")
        }

        return report("AC-CM10", "cache-migration-warm-cancelled-first", true)
    }

    // MARK: - AC-CM11 — destination parent directory is created before copying into it (finding 1)

    private static func testCacheMigrationDestinationParentCreated() -> Bool {
        let profile = mountProfile(remotePath: "Kaiju", vfsCachePath: "/tmp/cm11-src")
        guard case .success(let plan) = CacheMigrationPlanner.plan(
            moving: profile, allProfiles: [profile], to: "/tmp/cm11-dest", coMigrate: []
        ) else {
            return report("AC-CM11", "cache-migration-dest-parent-created", false, "(plan failed)")
        }
        let key = VFSCacheService.cacheRelativePath(for: profile)
        let sourceContent = "/tmp/cm11-src/vfs/\(key)"
        let sourceMeta = "/tmp/cm11-src/vfsMeta/\(key)"
        let destContent = "/tmp/cm11-dest/vfs/\(key)"

        let (system, fake) = fakeCacheMigrationFileSystem()
        fake.directories.insert(sourceContent)
        fake.directories.insert(sourceMeta)
        fake.files["\(sourceContent)/only.bin"] = 3
        fake.volumeOf["/tmp/cm11-dest"] = "other-volume"
        // Deliberately NOT pre-inserting ANY destination directory — exactly
        // what a fresh cache root looks like the first time a profile moves
        // there. `FakeCacheFS.copyFile`/`copyFileDataOnly` now THROW unless
        // the destination's parent is already in `directories` (see the
        // FakeCacheFS doc comment above), so this regresses to FAIL if
        // `CacheMigrationEngine.moveFile` ever stops creating that parent
        // first — traced by hand against the pre-fix code: without the
        // `fs.createDirectory(destParent)` call, this exact fixture threw
        // `missingParentDirectory` on its first (and only) file, producing
        // `.failed(.ioError, ...)` instead of `.completed` below.
        let engine = CacheMigrationEngine(fs: system)
        guard case .success(let pf) = engine.preflight(plan) else {
            return report("AC-CM11", "cache-migration-dest-parent-created", false, "(preflight failed)")
        }
        let outcome = engine.run(plan, pf)
        guard outcome.result == .completed else {
            return report("AC-CM11", "cache-migration-dest-parent-created", false, "(move did not complete against a fresh destination root: \(outcome.result))")
        }
        guard fake.directories.contains(destContent) else {
            return report("AC-CM11", "cache-migration-dest-parent-created", false, "(destination parent was never created)")
        }
        guard fake.files["\(destContent)/only.bin"] == 3 else {
            return report("AC-CM11", "cache-migration-dest-parent-created", false, "(file did not land at the destination)")
        }
        return report("AC-CM11", "cache-migration-dest-parent-created", true)
    }

    // MARK: - AC-CM12 — rollback verifies BOTH sizes are present, not a naked Optional==Optional (finding 4)

    private static func testCacheMigrationRollbackOptionalGuard() -> Bool {
        // Behavioural half: drive a real rollback into the both-sizes-missing
        // state and assert it FAILS CLOSED. Under the old naked
        // `fs.fileSize(sourcePath) == fs.fileSize(destPath)`, two `nil`s
        // compare EQUAL, so a rollback copy that silently produced nothing
        // would "verify" as a match and then delete the last remaining copy
        // at `destPath` — irrecoverable data loss on an already-failed
        // migration (finding 4).
        //
        // (This replaces a `let a: Int64? = nil; let b: Int64? = nil;
        // guard a == b` assertion, which restated a Swift language rule and
        // could not fail for any state of this codebase.)
        let profile = mountProfile(remotePath: "Kaiju", vfsCachePath: "/tmp/cm12-src")
        guard case .success(let plan) = CacheMigrationPlanner.plan(
            moving: profile, allProfiles: [profile], to: "/tmp/cm12-dest", coMigrate: []
        ) else {
            return report("AC-CM12", "cache-migration-rollback-optional-guard", false, "(plan failed)")
        }
        let key = VFSCacheService.cacheRelativePath(for: profile)
        let sourceContent = "/tmp/cm12-src/vfs/\(key)"
        let sourceMeta = "/tmp/cm12-src/vfsMeta/\(key)"
        // One file per subtree, so the engine's order (`vfs` then `vfsMeta`)
        // fixes which file moves and which one fails — independent of the
        // fake's within-subtree enumeration.
        let goodSource = "\(sourceContent)/good.bin"
        let goodDest = "/tmp/cm12-dest/vfs/\(key)/good.bin"
        let badSource = "\(sourceMeta)/bad.bin"
        let badDest = "/tmp/cm12-dest/vfsMeta/\(key)/bad.bin"

        let (system, fake) = fakeCacheMigrationFileSystem()
        fake.directories.insert(sourceContent)
        fake.directories.insert(sourceMeta)
        fake.files[goodSource] = 10
        fake.files[badSource] = 20
        fake.volumeOf["/tmp/cm12-dest"] = "other-volume"   // cross-volume → per-file path
        fake.writeMismatchAt.insert(badDest)               // second file fails → rollback runs
        fake.copyProducesNothingAt.insert(goodSource)      // rollback's copy-back writes nothing
        // `goodDest` is stat'd three times on the way out — `preflight`'s
        // resume accounting, `moveFiles`' resume-skip probe, then
        // `moveFile`'s verify — and would be stat'd a fourth time by
        // rollback. Budget exactly those three so the ROLLBACK stat returns
        // nil, i.e. a destination that EXISTS but cannot be stat'd. Both
        // sizes are then missing, which is the only state that separates the
        // `guard let` from the naked `==`.
        fake.statBudget[goodDest] = 3

        let engine = CacheMigrationEngine(fs: system)
        guard case .success(let preflight) = engine.preflight(plan) else {
            return report("AC-CM12", "cache-migration-rollback-optional-guard", false, "(preflight failed)")
        }
        let outcome = engine.run(plan, preflight)
        guard case .failed(.verifyMismatch, let rolledBack) = outcome.result else {
            return report("AC-CM12", "cache-migration-rollback-optional-guard", false, "(expected a verify-mismatch failure, got: \(outcome.result))")
        }
        guard fake.statBudget[goodDest] == 0 else {
            return report("AC-CM12", "cache-migration-rollback-optional-guard", false, "(stat budget not consumed as expected — the forward move no longer stats the destination twice, so this fixture never reached the both-sizes-missing state)")
        }
        guard rolledBack == false else {
            return report("AC-CM12", "cache-migration-rollback-optional-guard", false, "(rollback reported success despite being unable to verify the restored file)")
        }
        guard fake.files[goodDest] == 10 else {
            return report("AC-CM12", "cache-migration-rollback-optional-guard", false, "(rollback deleted the last remaining copy at the destination: \(String(describing: fake.files[goodDest])))")
        }

        // Source half: `rollback` must reject via `guard let` (fails closed
        // on EITHER side missing) rather than ever comparing the two
        // Optionals to each other directly.
        guard let source = readSourceFile("Services/CacheMigrationService.swift") else {
            return report("AC-CM12", "cache-migration-rollback-optional-guard", false, "(could not read CacheMigrationService.swift source)")
        }
        guard let rollbackBody = extractFunctionBody(startingAt: "private func rollback(destPaths: [String], plan: CacheMigrationPlan) -> Bool", in: source) else {
            return report("AC-CM12", "cache-migration-rollback-optional-guard", false, "(could not locate rollback's body)")
        }
        guard rollbackBody.contains("let sourceSize = fs.fileSize(sourcePath)"),
              rollbackBody.contains("let destSize = fs.fileSize(destPath)"),
              rollbackBody.contains("sourceSize == destSize") else {
            return report("AC-CM12", "cache-migration-rollback-optional-guard", false, "(rollback no longer guards both sizes with guard-let)")
        }
        guard !rollbackBody.contains("fs.fileSize(sourcePath) == fs.fileSize(destPath)") else {
            return report("AC-CM12", "cache-migration-rollback-optional-guard", false, "(rollback still contains the naked Optional==Optional comparison)")
        }
        return report("AC-CM12", "cache-migration-rollback-optional-guard", true)
    }

    // MARK: - AC-CM13 — nested co-migrated subtrees never use the whole-directory fast path (finding 5)

    private static func testCacheMigrationNestedSubtreesUseFilePath() -> Bool {
        // Nested cache subtrees, the condition this fast-path guard exists for, occur
        // whenever two profiles share a remote name (the remote-named layout, always in
        // effect now — see `mountProfile`).
        let parent = mountProfile(name: "Parent", remotePath: "Kaiju/KAIJU", vfsCachePath: "/tmp/cm13-src")
        let child = mountProfile(name: "Child", remotePath: "Kaiju/KAIJU/Reaper", vfsCachePath: "/tmp/cm13-src")
        let all = [parent, child]
        guard case .success(let plan) = CacheMigrationPlanner.plan(
            moving: parent, allProfiles: all, to: "/tmp/cm13-dest", coMigrate: [child.id]
        ) else {
            return report("AC-CM13", "cache-migration-nested-subtree-file-path", false, "(co-migrated nested plan failed)")
        }
        let parentKey = VFSCacheService.cacheRelativePath(for: parent)
        let childKey = VFSCacheService.cacheRelativePath(for: child)
        guard childKey.hasPrefix(parentKey + "/") else {
            return report("AC-CM13", "cache-migration-nested-subtree-file-path", false, "(fixture keys aren't actually nested: \(parentKey) / \(childKey))")
        }
        let parentContent = "/tmp/cm13-src/vfs/\(parentKey)"
        let parentMeta = "/tmp/cm13-src/vfsMeta/\(parentKey)"
        let childContent = "/tmp/cm13-src/vfs/\(childKey)"
        let childMeta = "/tmp/cm13-src/vfsMeta/\(childKey)"

        let (system, fake) = fakeCacheMigrationFileSystem()
        fake.directories.insert(parentContent)
        fake.directories.insert(parentMeta)
        fake.directories.insert(childContent)
        fake.directories.insert(childMeta)
        fake.files["\(parentContent)/p.bin"] = 4
        fake.files["\(parentMeta)/p.bin"] = 1
        fake.files["\(childContent)/c.bin"] = 2
        fake.files["\(childMeta)/c.bin"] = 1
        // No `volumeOf` override — source and destination both resolve to
        // the SAME default volume, exactly the condition that ALSO made the
        // pre-fix `usesFastPath = sameVolume && excludedRelativePaths.isEmpty`
        // true for this fixture (a co-migrated overlap never populates
        // `excludedRelativePaths` — see CacheMigrationPlan's doc comment).
        // Under that old condition this fixture would call whole-directory
        // `moveItem` on the PARENT subtree root (silently carrying the
        // nested Reaper directory away with it), then attempt `moveItem` on
        // the CHILD subtree root — onto a destination that already exists,
        // which `FileManager.moveItem` refuses (finding 5).
        let engine = CacheMigrationEngine(fs: system)
        guard case .success(let pf) = engine.preflight(plan), pf.sameVolume else {
            return report("AC-CM13", "cache-migration-nested-subtree-file-path", false, "(fixture did not preflight as same-volume)")
        }
        let outcome = engine.run(plan, pf)
        guard outcome.result == .completed else {
            return report("AC-CM13", "cache-migration-nested-subtree-file-path", false, "(nested co-migrated same-volume move did not complete: \(outcome.result))")
        }
        guard fake.movedPaths.isEmpty else {
            return report("AC-CM13", "cache-migration-nested-subtree-file-path", false, "(used whole-subtree moveItem despite nested subtrees: \(fake.movedPaths))")
        }
        guard !fake.copiedPaths.isEmpty else {
            return report("AC-CM13", "cache-migration-nested-subtree-file-path", false, "(no per-file copy occurred — the nesting guard did not force the file-by-file path)")
        }
        return report("AC-CM13", "cache-migration-nested-subtree-file-path", true)
    }

    // MARK: - AC-CM14 — orchestration hardening: Task cancellation bridging, rollback's source-root
    // sibling classification, and an abort on a mount that failed to detach (findings 2, 6, 7)

    private static func testCacheMigrationOrchestrationHardening() -> Bool {
        guard let source = readSourceFile("Services/SyncManager.swift") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(could not read SyncManager.swift source)")
        }

        // Finding 2 — reading `Task.isCancelled` from inside a plain
        // `DispatchQueue.global().async` closure (no enclosing `Task`)
        // always returns `false`, so cancelling the migration Task never
        // actually stopped the background move. Both orchestration entry
        // points must bridge cancellation via `withTaskCancellationHandler`
        // into an explicit, thread-safe flag the engine's `isCancelled`
        // closure reads instead.
        guard let migrateBody = extractFunctionBody(startingAt: "private func migrateCacheDirectory(", in: source) else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(could not locate migrateCacheDirectory)")
        }
        guard migrateBody.contains("withTaskCancellationHandler"),
              migrateBody.contains("CacheMigrationCancellationFlag()"),
              migrateBody.contains("cancellationFlag.markCancelled()") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(migrateCacheDirectory does not bridge Task cancellation to the engine)")
        }

        guard let rollbackBody = extractFunctionBody(startingAt: "func rollbackCacheMigration(", in: source) else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(could not locate rollbackCacheMigration)")
        }
        guard rollbackBody.contains("withTaskCancellationHandler"), rollbackBody.contains("CacheMigrationCancellationFlag()") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(rollbackCacheMigration does not bridge Task cancellation)")
        }

        // Finding 6 — a rollback must classify overlapping/same-root
        // siblings against the migration's ORIGINAL source root, by
        // re-deriving the forward plan and reversing it — not by planning
        // directly from a profile whose `vfsCachePath` might already read
        // as the (failed) destination, which would classify siblings
        // against the wrong root and could silently drop one from the
        // rollback.
        guard rollbackBody.contains("CacheMigrationPlanner.plan("), rollbackBody.contains(".reversed()") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(rollbackCacheMigration no longer builds a forward plan and reverses it)")
        }

        // Finding 7 — `SyncSetupService.uninstall` does NOT throw when a
        // mount-mode profile's graceful+forced `diskutil unmount` both
        // fail (it only logs `mount.result: failure` telemetry and
        // proceeds). A bare `try?` around `uninstall` alone can therefore
        // never observe that failure mode — the guard must ALSO re-check
        // the mount state after a normal-returning `uninstall` and abort
        // the move rather than relocate files out from under a
        // still-attached, still-writable volume.
        //
        // Behavioral half (finding 9): a pure substring check on
        // `migrateBody` cannot tell an INVERTED or unreachable guard from a
        // correct one — `detachFailed = true`, `.failed(.mountDetachFailed`,
        // and a bounded-recheck call could all still be PRESENT somewhere
        // in the body even if the boolean logic gating them were backwards.
        // Drive the actual, extracted decision function directly instead.
        guard SyncManager.cacheMigrationDetachSucceeded(threw: false, stillMountedAfterRecheck: false) == true else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(a clean detach with no throw and no lingering mount was classified as FAILED)")
        }
        guard SyncManager.cacheMigrationDetachSucceeded(threw: true, stillMountedAfterRecheck: false) == false else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(uninstall throwing was classified as a SUCCESSFUL detach)")
        }
        guard SyncManager.cacheMigrationDetachSucceeded(threw: false, stillMountedAfterRecheck: true) == false else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(a volume still mounted after the bounded recheck was classified as a SUCCESSFUL detach)")
        }
        guard SyncManager.cacheMigrationDetachSucceeded(threw: true, stillMountedAfterRecheck: true) == false else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(throw AND still-mounted together were classified as a SUCCESSFUL detach)")
        }

        // Source half: `migrateCacheDirectory` must actually ROUTE its
        // abort decision through the function above (rather than
        // re-deriving its own inline boolean that could drift from it), and
        // must use the BOUNDED recheck rather than a single `isMounted`
        // sample (finding 4).
        //
        // The detach itself now lives in the shared `detachForCacheMigration`
        // helper (so the rollback gets the identical treatment), so that is
        // where the routing is asserted; the call sites are checked for
        // acting on its verdict.
        guard let detachBody = extractFunctionBody(startingAt: "private func detachForCacheMigration(", in: source) else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(could not locate detachForCacheMigration)")
        }
        guard detachBody.contains("Self.cacheMigrationDetachSucceeded(threw:"),
              detachBody.contains("setupService.isMountedAfterBoundedRecheck(profile: profile)"),
              detachBody.contains("return (installed, true)") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(detachForCacheMigration no longer routes its verdict through cacheMigrationDetachSucceeded / isMountedAfterBoundedRecheck)")
        }
        guard migrateBody.contains("guard !detachFailed else {"),
              migrateBody.contains(".failed(.mountDetachFailed") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(migrateCacheDirectory no longer aborts on a failed detach)")
        }
        guard rollbackBody.contains("guard !detach.failed else {"),
              rollbackBody.contains(".failed(.mountDetachFailed") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(rollbackCacheMigration no longer aborts on a failed detach — it would reverse the move under a live mount)")
        }

        // Finding 4, telemetry half — a detach-failure abort must still
        // emit a begin/end telemetry pair instead of returning silently.
        guard let telemetryStart = migrateBody.range(of: "beginCacheMigration("),
              let detachGuard = migrateBody.range(of: "guard !detachFailed else {"),
              telemetryStart.lowerBound < detachGuard.lowerBound else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(beginCacheMigration no longer runs BEFORE the detach-failure abort guard)")
        }
        let detachAbortWindowEnd = migrateBody.index(detachGuard.upperBound, offsetBy: 600, limitedBy: migrateBody.endIndex) ?? migrateBody.endIndex
        let detachAbortWindow = migrateBody[detachGuard.upperBound..<detachAbortWindowEnd]
        guard detachAbortWindow.contains("endCacheMigration(") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(the detach-failure abort path never calls endCacheMigration — it would emit no telemetry at all)")
        }

        // The ROLLBACK needs the identical treatment, and had none: it ran
        // with no span at all, so its own detach-failure abort was
        // indistinguishable from a rollback that never started. Same shape
        // as the forward assertions above — open the span before the abort
        // guard, close it inside the abort, and close it on the normal path.
        guard let rollbackTelemetryStart = rollbackBody.range(of: "beginCacheMigration("),
              let rollbackDetachGuard = rollbackBody.range(of: "guard !detach.failed else {"),
              rollbackTelemetryStart.lowerBound < rollbackDetachGuard.lowerBound else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(rollbackCacheMigration does not open its telemetry span before the detach-failure abort guard)")
        }
        let rollbackAbortEnd = rollbackBody.index(rollbackDetachGuard.upperBound, offsetBy: 1400, limitedBy: rollbackBody.endIndex) ?? rollbackBody.endIndex
        let rollbackAbortWindow = rollbackBody[rollbackDetachGuard.upperBound..<rollbackAbortEnd]
        guard rollbackAbortWindow.contains("endCacheMigration(") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(the rollback's detach-failure abort never calls endCacheMigration)")
        }
        // Two calls total — the abort AND the normal completion path. One
        // would mean a rollback that ran to completion emitted an unclosed
        // span.
        guard rollbackBody.components(separatedBy: "endCacheMigration(").count - 1 >= 2 else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(rollbackCacheMigration closes its span on only one path — a completed rollback would leave it open)")
        }
        // Derived from the shared label function, never hand-copied: the
        // literal would agree today only by accident of the failure enum's
        // default rawValue. Both aborts get the guard — they are a symmetric
        // pair, and pinning only the one that was caught leaves its twin free
        // to reintroduce the literal with the suite green.
        guard !rollbackBody.contains("outcome: \"mountDetachFailed\"") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(the rollback abort hand-copies its telemetry label instead of deriving it from cacheMigrationOutcomeLabel)")
        }
        guard !migrateBody.contains("outcome: \"mountDetachFailed\"") else {
            return report("AC-CM14", "cache-migration-orchestration-hardening", false, "(migrateCacheDirectory's abort hand-copies its telemetry label instead of deriving it from cacheMigrationOutcomeLabel)")
        }

        return report("AC-CM14", "cache-migration-orchestration-hardening", true)
    }

    // MARK: - AC-CM15 — UI layer: overlap-safe "Start fresh", and no dropped edits on a bare
    // sheet dismissal (findings 3, 11 UI half, 12)

    private static func testCacheMigrationUIFixes() -> Bool {
        guard let profileDetailSource = readSourceFile("Views/Settings/ProfileDetailView.swift") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(could not read ProfileDetailView.swift source)")
        }

        // Finding 3 — "Start fresh" must never delete an overlapping
        // sibling's shared subtree (nested either direction shares the same
        // bytes on disk).
        guard let deleteBody = extractFunctionBody(startingAt: "private func deleteOldCacheSubtree(", in: profileDetailSource) else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(could not locate deleteOldCacheSubtree)")
        }
        guard deleteBody.contains("excluding overlappingIds: [UUID]"), deleteBody.contains("overlappingKeys.contains") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(deleteOldCacheSubtree no longer excludes an overlapping sibling's subtree)")
        }
        guard profileDetailSource.contains("deleteOldCacheSubtree(of: latest, excluding: prompt.overlappingProfileIds)") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(finalizeCachePathChange no longer passes the overlap exclusion list)")
        }

        // Finding 12 — a bare sheet dismissal (Cancel / close box) must
        // still apply the OTHER field changes `saveProfile()`
        // deferred-persisted before opening the cache-move prompt.
        guard profileDetailSource.contains("cacheMoveOtherFieldsNeedReinstall") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(no flag tracks deferred-but-unapplied field changes across the cache-move sheet)")
        }
        guard let sheetRange = profileDetailSource.range(of: ".sheet(isPresented: $showingCacheMoveSheet") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(could not locate the cache-move sheet modifier)")
        }
        let windowEnd = profileDetailSource.index(sheetRange.upperBound, offsetBy: 2000, limitedBy: profileDetailSource.endIndex) ?? profileDetailSource.endIndex
        let dismissWindow = profileDetailSource[sheetRange.upperBound..<windowEnd]
        guard dismissWindow.contains("cacheMoveOtherFieldsNeedReinstall") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(onDismiss no longer reinstalls the deferred field changes on a bare dismissal)")
        }
        // And it must reinstall the ALREADY-PERSISTED profile, never one
        // rebuilt from the live form: the form's Cache Directory field still
        // holds the un-gated edit this sheet exists to gate, so a bare
        // `reinstallSync()` here would install AND persist exactly the change
        // Cancel is supposed to refuse. The earlier version of this guard
        // looked for the literal `reinstallSync()` and passed on a mention of
        // it inside a comment — pin the call that actually has to be there.
        guard dismissWindow.contains("reinstallSync(using: persisted)") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(onDismiss no longer reinstalls from the persisted profile — a bare dismissal would apply the un-gated cache-path edit)")
        }

        guard let cacheMoveSheetSource = readSourceFile("Views/Settings/CacheMoveSheet.swift") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(could not read CacheMoveSheet.swift source)")
        }
        guard cacheMoveSheetSource.contains("onMoveStarted") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(CacheMoveSheet has no onMoveStarted hook to suppress the redundant onDismiss reinstall)")
        }

        // Finding 11, UI half — "nothing was cached" must be treated as a
        // resolved success, not routed through the generic rejection path
        // (which a user would have to retry against an unchangeable
        // destination in pendingSave mode).
        // It must share the `.completed` arm outright, not merely have an
        // arm of its own: an empty source is a success that still has to
        // continue into any accepted same-root co-migration. A separate
        // `.nothingToMove` arm skipped those siblings entirely, showing a
        // green "the new location is saved" while every ticked sibling
        // stayed behind, unmoved and still pointing at the old root.
        //
        // Scoped to `handle(outcome:)`'s own body, NOT the whole file: the
        // same `case .completed, .preflightRejected(.nothingToMove):` text
        // appears three times in CacheMoveSheet (here, the same-root
        // success test, and Roll Back's outcome switch), so a whole-file
        // `contains` would stay green after this exact regression was
        // reintroduced — an assertion that cannot fail. Same lesson as the
        // `reinstallSync(using: persisted)` guard twenty lines up.
        guard let handleBody = extractFunctionBody(startingAt: "private func handle(outcome: CacheMigrationOutcome) {", in: cacheMoveSheetSource) else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(could not locate CacheMoveSheet.handle(outcome:))")
        }
        guard handleBody.contains("case .completed, .preflightRejected(.nothingToMove):") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(handle(outcome:) no longer routes .nothingToMove through the same success arm as .completed)")
        }
        guard handleBody.contains("moveSameRootProfiles(extraTargets") else {
            return report("AC-CM15", "cache-migration-ui-fixes", false, "(that success arm no longer continues into the accepted same-root co-migrations)")
        }

        return report("AC-CM15", "cache-migration-ui-fixes", true)
    }

    // MARK: - AC-CM16 — telemetry span status reflects the real outcome (findings 9, 13)

    private static func testCacheMigrationTelemetrySpanStatus() -> Bool {
        // Behavioral half (finding 9): drive the ACTUAL pure decision
        // `endCacheMigration` delegates to, rather than pinning that line's
        // literal Swift expression text — a substring check would keep
        // passing even if the guard were inverted or the "cancelled"
        // exemption were dropped, as long as SOME `.error(description:
        // "cache_migration` text remained anywhere in the function.
        let nonErrorOutcomes = ["completed", "cancelled"]
        for outcome in nonErrorOutcomes {
            guard TelemetryService.CacheMigrationSpanStatus.isError(outcome: outcome) == false else {
                return report("AC-CM16", "cache-migration-telemetry-span-status", false, "(\"\(outcome)\" was classified as an error)")
            }
        }
        let errorOutcomes = ["verifyMismatch", "countMismatch", "ioError_rolled_back", "mountDetachFailed", "preflight_rejected"]
        for outcome in errorOutcomes {
            guard TelemetryService.CacheMigrationSpanStatus.isError(outcome: outcome) == true else {
                return report("AC-CM16", "cache-migration-telemetry-span-status", false, "(\"\(outcome)\" was NOT classified as an error — a failed move would show green)")
            }
        }

        // Source half: `endCacheMigration` must actually ROUTE THROUGH the
        // decision above rather than re-deriving its own inline comparison
        // (which would let the two silently diverge).
        guard let source = readSourceFile("Services/TelemetryService.swift") else {
            return report("AC-CM16", "cache-migration-telemetry-span-status", false, "(could not read TelemetryService.swift source)")
        }
        guard let body = extractFunctionBody(startingAt: "func endCacheMigration(", in: source) else {
            return report("AC-CM16", "cache-migration-telemetry-span-status", false, "(could not locate endCacheMigration)")
        }
        guard body.contains("CacheMigrationSpanStatus.isError(outcome: outcome)"),
              body.contains(".error(description: \"cache_migration") else {
            return report("AC-CM16", "cache-migration-telemetry-span-status", false, "(endCacheMigration no longer routes span status through CacheMigrationSpanStatus.isError)")
        }
        return report("AC-CM16", "cache-migration-telemetry-span-status", true)
    }

    // MARK: - AC-CM-CLI — `cache move` parsing, EX_USAGE, mount-only refusal, spy routing

    private static func testCacheMigrationCLI() -> Bool {
        guard case .success(.cacheMove(let target, let destination, let includeOverlapping)) = SyncTrayCLI.parse(
            ["cache", "move", "myprofile", "--to", "/Volumes/Big/cache"]
        ), target == "myprofile", destination == "/Volumes/Big/cache", includeOverlapping == false else {
            return report("AC-CM-CLI", "cache-migration-cli", false, "(cache move did not parse to .cacheMove)")
        }

        guard case .failure = SyncTrayCLI.parse(["cache", "move", "myprofile"]) else {
            return report("AC-CM-CLI", "cache-migration-cli", false, "(missing --to did not fail to parse)")
        }
        var stderrOutput = ""
        let usageEnv = fakeCLIEnvironment(stderr: { stderrOutput += $0 })
        guard SyncTrayCLI.execute(["cache", "move", "myprofile"], env: usageEnv) == 64 else {
            return report("AC-CM-CLI", "cache-migration-cli", false, "(missing --to did not exit EX_USAGE)")
        }

        let stream = mountProfile(remotePath: "Kaiju", vfsCachePath: "/tmp/cm-cli-src")
        var migrateCalls: [(String, Bool)] = []
        let migrateEnv = fakeCLIEnvironment(
            readProfiles: { [stream] },
            migrateCache: { _, destination, includeOverlapping in
                migrateCalls.append((destination, includeOverlapping))
                return .completed(files: 3, bytes: 300, sameVolume: true)
            }
        )
        guard SyncTrayCLI.execute(["cache", "move", stream.shortId, "--to", "/tmp/dest"], env: migrateEnv) == 0,
              migrateCalls.count == 1, migrateCalls[0] == ("/tmp/dest", false) else {
            return report("AC-CM-CLI", "cache-migration-cli", false, "(migrateCache spy did not fire with the right destination: \(migrateCalls))")
        }

        var nonMount = sampleProfile(name: "Bisync")
        nonMount.syncMode = .bisync
        let nonMountEnv = fakeCLIEnvironment(readProfiles: { [nonMount] })
        guard SyncTrayCLI.execute(["cache", "move", nonMount.shortId, "--to", "/tmp/dest"], env: nonMountEnv) != 0 else {
            return report("AC-CM-CLI", "cache-migration-cli", false, "(non-mount profile was not refused)")
        }

        guard SyncTrayCLI.telemetryVerb(for: ["cache", "move", "x", "--to", "/y"]) == "cache-move" else {
            return report("AC-CM-CLI", "cache-migration-cli", false, "(telemetryVerb did not map to cache-move)")
        }

        return report("AC-CM-CLI", "cache-migration-cli", true)
    }

    // MARK: - AC-RI1 — listing names follow rclone's session naming

    /// `hasExistingListings` and `cleanupBisyncCache` must name files exactly the way rclone's
    /// `bilib.SessionName` does, or a reinstall can neither find nor keep the listings. The old
    /// SyncTray naming only replaced `:` and `/`, so any path with a space never matched.
    private static func testBisyncSessionName() -> Bool {
        let cases: [(String, String, String)] = [
            ("synology:Kaiju/KAIJU", "/Users/me/KAIJU", "synology_Kaiju_KAIJU..Users_me_KAIJU"),
            ("nas:My Files/Work", "/Volumes/Seagate HD/Work", "nas_My_Files_Work..Volumes_Seagate_HD_Work"),
            ("synology-sftp:/volume1/Kaiju", "/Users/me/K", "synology-sftp__volume1_Kaiju..Users_me_K"),
            ("remote:path/", "/x/y/", "remote_path..x_y"),
            ("r:what?*", "/tab\there", "r_what__..tab_here"),
            // Go's `\s` is ASCII-only: a no-break space and a vertical tab stay as they are.
            ("r:no\u{00A0}break", "/x\u{0B}y", "r_no\u{00A0}break..x\u{0B}y"),
            // Backslashes are replaced and trimmed; CRLF is two runes to rclone, not one.
            ("r:back\\slash/", "/a\r\nb\\", "r_back_slash..a__b"),
        ]
        for (remote, local, expected) in cases {
            let got = SyncSetupService.bisyncSessionName(remote: remote, localPath: local)
            guard got == expected else {
                return report("AC-RI1", "bisync-session-name", false, "(\(remote) + \(local) -> \(got), expected \(expected))")
            }
        }
        // A profile's name comes from the same remote string the sync script passes rclone
        // (`fullRemotePath`), so a stored "remote:" and "remote" name the same session.
        var withColon = sampleProfile()
        withColon.rcloneRemote = "synology:"
        withColon.remotePath = "Kaiju/KAIJU"
        withColon.localSyncPath = "/Users/me/KAIJU"
        var withoutColon = withColon
        withoutColon.rcloneRemote = "synology"
        guard SyncSetupService.bisyncSessionName(for: withColon) == "synology_Kaiju_KAIJU..Users_me_KAIJU",
              SyncSetupService.bisyncSessionName(for: withoutColon) == SyncSetupService.bisyncSessionName(for: withColon) else {
            return report("AC-RI1", "bisync-session-name", false, "(profile session name wrong: \(SyncSetupService.bisyncSessionName(for: withColon)))")
        }
        return report("AC-RI1", "bisync-session-name", true)
    }

    // MARK: - AC-RI2 — a reinstall keeps the listings exactly while they still apply

    private static func testReinstallKeepsBisyncListings() -> Bool {
        var base = sampleProfile()
        base.syncMode = .bisync
        base.rcloneRemote = "synology"
        base.remotePath = "Kaiju/KAIJU"
        base.localSyncPath = "/Users/me/KAIJU"

        func keeps(_ change: (inout SyncProfile) -> Void, from old: SyncProfile? = nil) -> Bool {
            var new = old ?? base
            change(&new)
            return SyncSetupService.reinstallKeepsBisyncListings(from: old ?? base, to: new)
        }
        // Settings that don't change what is synced keep them.
        guard keeps({ $0.syncIntervalMinutes = 42 }),
              keeps({ $0.additionalRcloneFlags = "--checksum" }),
              keeps({ $0.fallbackRemote = "synology-sftp" }),
              keeps({ $0.rcloneRemote = "synology:" }),          // same session, different spelling
              keeps({ _ in }) else {                              // the Reinstall button
            return report("AC-RI2", "reinstall-keeps-listings", false, "(a same-pair bisync reinstall would drop the listings)")
        }
        // A different pair, or leaving two-way mode, drops them.
        guard !keeps({ $0.remotePath = "Kaiju/Other" }),
              !keeps({ $0.localSyncPath = "/Users/me/KAIJU-2" }),
              !keeps({ $0.rcloneRemote = "other-nas" }),
              !keeps({ $0.syncMode = .sync }),
              !keeps({ $0.syncMode = .mount }) else {
            return report("AC-RI2", "reinstall-keeps-listings", false, "(listings kept for a pair or mode they no longer describe)")
        }
        var oneWay = base
        oneWay.syncMode = .sync
        guard !keeps({ $0.syncMode = .bisync }, from: oneWay) else {
            return report("AC-RI2", "reinstall-keeps-listings", false, "(listings kept when switching into two-way mode)")
        }
        // Folders that only share a session name (a space and `_` canonicalize alike) are
        // different folders: the old listings would turn the new folder's missing files into
        // deletions on the other side.
        var spaced = base
        spaced.remotePath = "Kaiju/My Files"
        spaced.localSyncPath = "/Users/me/My Work"
        guard !keeps({ $0.localSyncPath = "/Users/me/My_Work" }, from: spaced),
              !keeps({ $0.remotePath = "Kaiju/My_Files" }, from: spaced),
              keeps({ $0.syncIntervalMinutes = 42 }, from: spaced) else {
            return report("AC-RI2", "reinstall-keeps-listings", false, "(listings kept for a different folder with the same session name)")
        }
        return report("AC-RI2", "reinstall-keeps-listings", true)
    }

    // MARK: - AC-RI3 — listing files on disk: found by rclone's name, removed precisely

    private static func testBisyncListingFilesOnDisk() -> Bool {
        let dir = "\(selfTestRoot)/ri3-bisync"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var profile = sampleProfile()
        profile.syncMode = .bisync
        profile.rcloneRemote = "nas"
        profile.remotePath = "My Files"
        profile.localSyncPath = "/Volumes/Seagate HD/Work"
        let session = SyncSetupService.bisyncSessionName(for: profile)
        let own = ["\(session).path1.lst", "\(session).path2.lst", "\(session).path1.lst-old",
                   "\(session).path2.lst-new", "\(session).lck"]
        // Different profiles whose folder name extends this one: rclone keeps the `.`, so a
        // `…/Work.old` sibling's files start with "<session>." too.
        let siblings = ["\(session)_old.path1.lst", "\(session).old.path1.lst", "\(session).old.lck"]
        for name in own + siblings {
            FileManager.default.createFile(atPath: "\(dir)/\(name)", contents: Data("x".utf8))
        }

        guard SyncSetupService.shared.hasExistingListings(for: profile, in: dir) else {
            return report("AC-RI3", "bisync-listing-files", false, "(listings for a path with spaces were not found)")
        }
        // A kept-listings reinstall removes only the lock.
        SyncSetupService.shared.removeBisyncLock(for: profile, in: dir)
        let afterLock = Set((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
        guard afterLock == Set(own.filter { !$0.hasSuffix(".lck") } + siblings),
              SyncSetupService.shared.hasExistingListings(for: profile, in: dir) else {
            return report("AC-RI3", "bisync-listing-files", false, "(removing the lock touched other files: \(afterLock.sorted()))")
        }
        SyncSetupService.shared.cleanupBisyncCache(for: profile, in: dir)
        let remaining = Set((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
        guard remaining == Set(siblings) else {
            return report("AC-RI3", "bisync-listing-files", false, "(cleanup left \(remaining.sorted()), expected only \(siblings))")
        }
        guard !SyncSetupService.shared.hasExistingListings(for: profile, in: dir) else {
            return report("AC-RI3", "bisync-listing-files", false, "(listings still reported after cleanup)")
        }
        return report("AC-RI3", "bisync-listing-files", true)
    }

    // MARK: - AC-RI4 — no SyncTray resync is a bare --resync

    /// A bare `--resync` is `--resync-mode path1`: the remote overwrites every local file that
    /// differs. Every resync SyncTray starts must use the shared newer-wins arguments.
    private static func testResyncNeverBare() -> Bool {
        let args = SyncSetupService.resyncArguments(remote: "nas:Work", localPath: "/Users/me/Work")
        guard args == ["bisync", "nas:Work", "/Users/me/Work", "--resync", "--resync-mode", "newer",
                       "--verbose", "--use-json-log", "--stats", "2s"] else {
            return report("AC-RI4", "resync-never-bare", false, "(unexpected resync arguments: \(args))")
        }
        guard let detailSource = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let runResync = extractFunctionBody(startingAt: "private func runResync(", in: detailSource),
              let managerSource = readSourceFile("Services/SyncManager.swift"),
              let performResync = extractFunctionBody(startingAt: "private func performResync(", in: managerSource) else {
            return report("AC-RI4", "resync-never-bare", false, "(could not read the resync call sites)")
        }
        for (name, body) in [("ProfileDetailView.runResync", runResync), ("SyncManager.performResync", performResync)] {
            guard body.contains("SyncSetupService.resyncArguments("), !body.contains("\"--resync\"") else {
                return report("AC-RI4", "resync-never-bare", false, "(\(name) builds its own --resync arguments)")
            }
        }
        // The sync script's first-run bootstrap is a resync SyncTray starts too.
        let script = SyncSetupService.shared.generateSyncScript()
        guard script.contains("BOOTSTRAP_ARGS=(--resync --resync-mode newer)"),
              !script.contains("BOOTSTRAP_ARGS=(--resync)"),
              !script.contains("RCLONE_CMD+=(--resync") else {
            return report("AC-RI4", "resync-never-bare", false, "(the sync script's bootstrap is not newer-wins)")
        }
        return report("AC-RI4", "resync-never-bare", true)
    }

    // MARK: - AC-RI5 — every reinstall path uses the listing-keeping teardown

    private static func testReinstallTeardownRouting() -> Bool {
        // CLI `reinstall`: teardown from the profile to itself, never the full uninstall.
        let enabled = sampleProfile(id: UUID(), name: "Enabled", isEnabled: true)
        var teardowns: [(UUID, UUID)] = []
        let reinstallEnv = fakeCLIEnvironment(
            readProfiles: { [enabled] },
            uninstallProfile: { _ in "should-not-be-called" },
            uninstallForReinstall: { current, updated in teardowns.append((current.id, updated.id)); return nil }
        )
        guard SyncTrayCLI.execute(["reinstall", enabled.shortId], env: reinstallEnv) == 0,
              teardowns.count == 1 else {
            return report("AC-RI5", "reinstall-teardown-routing", false, "(CLI reinstall did not use the reinstall teardown)")
        }

        // CLI `profile set` on a reinstall-triggering field: teardown from OLD to NEW.
        var seen: (SyncProfile, SyncProfile)?
        let setEnv = fakeCLIEnvironment(
            readProfiles: { [enabled] },
            uninstallProfile: { _ in "should-not-be-called" },
            uninstallForReinstall: { current, updated in seen = (current, updated); return nil }
        )
        guard SyncTrayCLI.execute(["profile", "set", enabled.shortId, "syncIntervalMinutes", "42"], env: setEnv) == 0,
              let pair = seen, pair.0.syncIntervalMinutes == enabled.syncIntervalMinutes, pair.1.syncIntervalMinutes == 42 else {
            return report("AC-RI5", "reinstall-teardown-routing", false, "(CLI profile set did not tear down old → new)")
        }

        // Disabling still does the full uninstall (listings and filter removed, as before).
        var fullUninstalls = 0
        let disableEnv = fakeCLIEnvironment(
            readProfiles: { [enabled] },
            uninstallProfile: { _ in fullUninstalls += 1; return nil },
            uninstallForReinstall: { _, _ in "should-not-be-called" }
        )
        guard SyncTrayCLI.execute(["profile", "disable", enabled.shortId], env: disableEnv) == 0, fullUninstalls == 1 else {
            return report("AC-RI5", "reinstall-teardown-routing", false, "(disable no longer runs the full uninstall)")
        }

        // The app's two reinstall paths: the settings-save / Reinstall button path and the
        // external-edit path.
        guard let detailSource = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let reinstall = extractFunctionBody(startingAt: "private func reinstallSync(", in: detailSource),
              let save = extractFunctionBody(startingAt: "private func saveProfile(", in: detailSource),
              let managerSource = readSourceFile("Services/SyncManager.swift"),
              let external = extractFunctionBody(startingAt: "func applyExternalProfileEdit(", in: managerSource) else {
            return report("AC-RI5", "reinstall-teardown-routing", false, "(could not read the app's reinstall paths)")
        }
        guard reinstall.contains("setupService.uninstallForReinstall("),
              !reinstall.contains("setupService.uninstall(profile:"),
              save.contains("reinstallSync(previous: currentProfile)") else {
            return report("AC-RI5", "reinstall-teardown-routing", false, "(settings-save reinstall no longer keeps the listings)")
        }
        guard external.contains("uninstallForReinstall(from: currentProfile, to: updatedProfile)") else {
            return report("AC-RI5", "reinstall-teardown-routing", false, "(external-edit reinstall no longer keeps the listings)")
        }
        // Mount Anyway (the non-empty-folder recovery action) reinstalls too.
        guard let mountAnyway = extractFunctionBody(startingAt: "private func enableNonEmptyMountAndReinstall(", in: detailSource),
              mountAnyway.contains("setupService.uninstallForReinstall(from: installedProfile, to: updatedProfile)"),
              !mountAnyway.contains("setupService.uninstall(profile:") else {
            return report("AC-RI5", "reinstall-teardown-routing", false, "(Mount Anyway reinstall no longer uses the reinstall teardown)")
        }
        return report("AC-RI5", "reinstall-teardown-routing", true)
    }

    // MARK: - AC-RI6 — the sync script names a session exactly like the app

    /// The sync script computes the session name itself (its REMOTE can be the fallback), so its
    /// python `canon` must match `canonicalBisyncPath` character for character — otherwise the
    /// script misses the listings a reinstall kept and bootstraps `--resync` on every run.
    /// Extracts the snippet from the generated script and runs it the way the script does
    /// (`python3 -c <snippet> "$REMOTE" "$LOCAL_PATH"`).
    private static func testSyncScriptSessionNameParity() -> Bool {
        let script = SyncSetupService.shared.generateSyncScript()
        let startMarker = "SESSION_NAME=$(python3 -c \""
        let endMarker = "\" \"$REMOTE\" \"$LOCAL_PATH\")"
        guard let start = script.range(of: startMarker),
              let end = script.range(of: endMarker, range: start.upperBound..<script.endIndex) else {
            return report("AC-RI6", "script-session-name-parity", false, "(session-name snippet not found in the sync script)")
        }
        let snippet = String(script[start.upperBound..<end.lowerBound])
        let cases: [(String, String)] = [
            ("nas:My Files/Work", "/Volumes/Seagate HD/Work"),
            ("r:no\u{00A0}break", "/Users/me/thin\u{2009}space"),  // Unicode spaces: Go's \s keeps them
            ("r:v\u{0B}tab", "/Users/me/tab\there"),               // vertical tab kept, tab replaced
            ("r:back\\slash/", "/Users/me/a\\b\\"),              // backslash replaced and trimmed
            ("r:what?*", "/Users/me/KAIJU.old"),
        ]
        for (remote, local) in cases {
            let expected = SyncSetupService.bisyncSessionName(remote: remote, localPath: local)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["python3", "-c", snippet, remote, local]
            let stdout = Pipe()
            proc.standardOutput = stdout
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
            } catch {
                return report("AC-RI6", "script-session-name-parity", false, "(could not run python3: \(error))")
            }
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            var got = String(decoding: data, as: UTF8.self)
            if got.hasSuffix("\n") { got.removeLast() }
            guard proc.terminationStatus == 0, got == expected else {
                return report("AC-RI6", "script-session-name-parity", false,
                              "(script named \(remote.debugDescription) + \(local.debugDescription) \(got.debugDescription), app \(expected.debugDescription), exit \(proc.terminationStatus))")
            }
        }
        return report("AC-RI6", "script-session-name-parity", true)
    }

    // MARK: - AC-SR1 — single-run guard: begin/end are owner-checked and per-profile

    private static func testExclusiveRunRegistryInFlight() -> Bool {
        var registry = ExclusiveRunRegistry()
        let profileA = UUID()
        let profileB = UUID()
        let now = Date()
        let alwaysDead: (Int32) -> Bool = { _ in false }

        guard case .granted(let tokenA1) = registry.begin(
            profileId: profileA, source: .resync, runLock: .none, sessionLock: .none,
            isAlive: alwaysDead, now: now, placeholder: "111"
        ) else {
            return report("AC-SR1", "exclusive-run-registry-in-flight", false, "(first begin for profileA was not granted)")
        }

        // A second begin for the SAME profile while the first is still active is blocked.
        guard case .blocked(.inFlight) = registry.begin(
            profileId: profileA, source: .resync, runLock: .none, sessionLock: .none,
            isAlive: alwaysDead, now: now, placeholder: "222"
        ) else {
            return report("AC-SR1", "exclusive-run-registry-in-flight", false,
                           "(second begin for the same in-flight profile was not blocked(.inFlight))")
        }

        // A DIFFERENT profile is unaffected.
        guard case .granted = registry.begin(
            profileId: profileB, source: .resync, runLock: .none, sessionLock: .none,
            isAlive: alwaysDead, now: now, placeholder: "333"
        ) else {
            return report("AC-SR1", "exclusive-run-registry-in-flight", false,
                           "(a different profile was blocked by profileA's in-flight run)")
        }

        // A foreign/superseded token cannot end the active run — it stays active.
        let foreignToken = ExclusiveRunToken(profileId: profileA, id: UUID(), source: .resync, placeholder: "999", startedAt: now)
        guard registry.end(foreignToken) == false else {
            return report("AC-SR1", "exclusive-run-registry-in-flight", false, "(a foreign token was able to end another run's slot)")
        }
        guard registry.isActive(profileA) else {
            return report("AC-SR1", "exclusive-run-registry-in-flight", false, "(the real run was ended by a foreign token)")
        }

        // After the real owner ends, a new begin is granted.
        guard registry.end(tokenA1) else {
            return report("AC-SR1", "exclusive-run-registry-in-flight", false, "(the real owner's end was rejected)")
        }
        guard case .granted = registry.begin(
            profileId: profileA, source: .resync, runLock: .none, sessionLock: .none,
            isAlive: alwaysDead, now: now, placeholder: "444"
        ) else {
            return report("AC-SR1", "exclusive-run-registry-in-flight", false, "(a new begin after end was not granted)")
        }

        return report("AC-SR1", "exclusive-run-registry-in-flight", true)
    }

    // MARK: - AC-SR2 — begin refuses on a live run lock, pending, or a live session lock

    private static func testSyncRunLockLiveness() -> Bool {
        let now = Date()
        let isAlive: (Int32) -> Bool = { $0 == 111 }  // only PID 111 is "alive"

        var registry = ExclusiveRunRegistry()
        guard case .blocked(.runLockLive) = registry.begin(
            profileId: UUID(), source: .resync, runLock: .pid(111), sessionLock: .none,
            isAlive: isAlive, now: now, placeholder: "p"
        ) else {
            return report("AC-SR2", "sync-run-lock-liveness", false, "(a live run lock did not block)")
        }

        registry = ExclusiveRunRegistry()
        guard case .blocked(.runLockLive) = registry.begin(
            profileId: UUID(), source: .resync, runLock: .pending, sessionLock: .none,
            isAlive: isAlive, now: now, placeholder: "p"
        ) else {
            return report("AC-SR2", "sync-run-lock-liveness", false, "(a pending run lock did not block)")
        }

        // A DEAD run lock but a LIVE session lock blocks on the session lock.
        registry = ExclusiveRunRegistry()
        guard case .blocked(.sessionLockLive) = registry.begin(
            profileId: UUID(), source: .resync, runLock: .pid(222), sessionLock: .pid(111),
            isAlive: isAlive, now: now, placeholder: "p"
        ) else {
            return report("AC-SR2", "sync-run-lock-liveness", false,
                           "(a live session lock did not block when the run lock was dead)")
        }

        // Absent, dead, or unreadable — granted.
        let grantedCases: [(SyncRunLock.Holder, SyncRunLock.Holder)] = [
            (.none, .none),
            (.pid(222), .pid(333)),
            (.unreadable, .unreadable),
        ]
        for (runLock, sessionLock) in grantedCases {
            registry = ExclusiveRunRegistry()
            guard case .granted = registry.begin(
                profileId: UUID(), source: .resync, runLock: runLock, sessionLock: sessionLock,
                isAlive: isAlive, now: now, placeholder: "p"
            ) else {
                return report("AC-SR2", "sync-run-lock-liveness", false,
                               "(a dead/absent/unreadable holder pair was not granted)")
            }
        }

        return report("AC-SR2", "sync-run-lock-liveness", true)
    }

    // MARK: - AC-SR3 — stale-only unlock refuses on a live holder, never sweeps

    private static func testSyncRunLockUnlockDecision() -> Bool {
        let dir = "\(selfTestRoot)/ac-sr3-unlock"
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        let runLockPath = "\(dir)/run.lock"
        let sessionLockPath = "\(dir)/session.lck"
        let siblingLockPath = "\(dir)/session.old.lck"   // this profile's own sibling — must survive
        let otherProfileLockPath = "\(dir)/other.lck"    // a different profile's lock — must survive

        let isAlive: (Int32) -> Bool = { $0 == 999 }  // only PID 999 is alive

        // Case 1: a LIVE run lock refuses and leaves every file untouched.
        try? "999".write(toFile: runLockPath, atomically: true, encoding: .utf8)
        try? "888".write(toFile: sessionLockPath, atomically: true, encoding: .utf8)
        try? "should-survive".write(toFile: siblingLockPath, atomically: true, encoding: .utf8)
        try? "should-survive".write(toFile: otherProfileLockPath, atomically: true, encoding: .utf8)

        let decision1 = SyncRunLock.removeStaleLocks(runLockPath: runLockPath, sessionLockPath: sessionLockPath, isAlive: isAlive)
        guard decision1 == .refuseRunLockLive,
              FileManager.default.fileExists(atPath: runLockPath),
              FileManager.default.fileExists(atPath: sessionLockPath) else {
            return report("AC-SR3", "sync-run-lock-unlock-decision", false,
                           "(a live run lock did not refuse and leave files on disk)")
        }

        // Case 2: a DEAD run lock but a LIVE session lock also refuses, untouched.
        try? "777".write(toFile: runLockPath, atomically: true, encoding: .utf8)
        try? "999".write(toFile: sessionLockPath, atomically: true, encoding: .utf8)
        let decision2 = SyncRunLock.removeStaleLocks(runLockPath: runLockPath, sessionLockPath: sessionLockPath, isAlive: isAlive)
        guard decision2 == .refuseSessionLockLive,
              FileManager.default.fileExists(atPath: runLockPath),
              FileManager.default.fileExists(atPath: sessionLockPath) else {
            return report("AC-SR3", "sync-run-lock-unlock-decision", false,
                           "(a live session lock did not refuse and leave files on disk)")
        }

        // Case 3: both dead — remove only the /tmp lock and THIS session .lck.
        try? "777".write(toFile: runLockPath, atomically: true, encoding: .utf8)
        try? "888".write(toFile: sessionLockPath, atomically: true, encoding: .utf8)
        let decision3 = SyncRunLock.removeStaleLocks(runLockPath: runLockPath, sessionLockPath: sessionLockPath, isAlive: isAlive)
        guard decision3 == .allow,
              !FileManager.default.fileExists(atPath: runLockPath),
              !FileManager.default.fileExists(atPath: sessionLockPath),
              FileManager.default.fileExists(atPath: siblingLockPath),
              FileManager.default.fileExists(atPath: otherProfileLockPath) else {
            return report("AC-SR3", "sync-run-lock-unlock-decision", false,
                           "(stale-only removal touched a sibling or a different profile's lock, or left its own locks behind)")
        }

        return report("AC-SR3", "sync-run-lock-unlock-decision", true)
    }

    // MARK: - AC-SR4 — release/replace are owner-checked

    private static func testSyncRunLockReleaseAndReplace() -> Bool {
        let dir = "\(selfTestRoot)/ac-sr4-release"
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = "\(dir)/run.lock"

        // releaseIfOwned: owned content is removed.
        try? "12345".write(toFile: path, atomically: true, encoding: .utf8)
        guard SyncRunLock.releaseIfOwned(path: path, ownTokens: ["12345", "67890"]),
              !FileManager.default.fileExists(atPath: path) else {
            return report("AC-SR4", "sync-run-lock-release-replace", false, "(releaseIfOwned did not remove an owned lock)")
        }

        // releaseIfOwned: a FOREIGN holder is kept.
        try? "99999".write(toFile: path, atomically: true, encoding: .utf8)
        guard !SyncRunLock.releaseIfOwned(path: path, ownTokens: ["12345", "67890"]),
              FileManager.default.fileExists(atPath: path) else {
            return report("AC-SR4", "sync-run-lock-release-replace", false, "(releaseIfOwned removed a foreign holder's lock)")
        }
        try? FileManager.default.removeItem(atPath: path)

        // replaceIfOwned: swaps only when the lock still holds `expected`.
        try? "placeholder-token".write(toFile: path, atomically: true, encoding: .utf8)
        guard SyncRunLock.replaceIfOwned(path: path, expected: "placeholder-token", with: "54321") else {
            return report("AC-SR4", "sync-run-lock-release-replace", false, "(replaceIfOwned refused a matching placeholder)")
        }
        let afterSwap = (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard afterSwap == "54321" else {
            return report("AC-SR4", "sync-run-lock-release-replace", false, "(replaceIfOwned did not write the new token)")
        }

        // replaceIfOwned: refuses when the lock no longer holds `expected`.
        guard !SyncRunLock.replaceIfOwned(path: path, expected: "placeholder-token", with: "99999") else {
            return report("AC-SR4", "sync-run-lock-release-replace", false,
                           "(replaceIfOwned swapped a lock that no longer held the expected placeholder)")
        }
        let unchanged = (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard unchanged == "54321" else {
            return report("AC-SR4", "sync-run-lock-release-replace", false, "(replaceIfOwned mutated content despite refusing)")
        }

        return report("AC-SR4", "sync-run-lock-release-replace", true)
    }

    // MARK: - AC-SR5 — the real session lock filename, and both PID encodings

    private static func testSyncRunLockSessionNameAndParse() -> Bool {
        var profile = sampleProfile()
        profile.rcloneRemote = "synology-sftp"
        profile.remotePath = "Kaiju/KAIJU/Reaper"
        profile.localSyncPath = "/Volumes/SeagateHD/KaijuSync"

        let expectedName = "synology-sftp_Kaiju_KAIJU_Reaper..Volumes_SeagateHD_KaijuSync.lck"
        let gotName = SyncRunLock.sessionLockFileName(for: profile)
        guard gotName == expectedName else {
            return report("AC-SR5", "sync-run-lock-session-name-parse", false,
                           "(session lock filename was \(gotName), expected \(expectedName))")
        }

        let observedJSON = #"{"Session":"synology-sftp_Kaiju_KAIJU_Reaper..Volumes_SeagateHD_KaijuSync","PID":"62932","TimeRenewed":"2026-10-04T20:11:48Z","TimeExpires":"2226-08-17T20:11:48Z"}"#
        guard SyncRunLock.parseHolder(observedJSON) == .pid(62932) else {
            return report("AC-SR5", "sync-run-lock-session-name-parse", false, "(observed rclone JSON did not parse to .pid(62932))")
        }
        guard SyncRunLock.parseHolder("12345") == .pid(12345) else {
            return report("AC-SR5", "sync-run-lock-session-name-parse", false, "(a bare PID did not parse to .pid(12345))")
        }
        guard SyncRunLock.parseHolder("pending") == .pending else {
            return report("AC-SR5", "sync-run-lock-session-name-parse", false, "(\"pending\" did not parse to .pending)")
        }

        return report("AC-SR5", "sync-run-lock-session-name-parse", true)
    }

    // MARK: - AC-SR6 — a rejected concurrent run is distinguished from a genuine failure

    private static func testPriorLockFileRejectedRun() -> Bool {
        let observed = "Failed to bisync: \u{1b}[31mprior lock file found: \u{1b}[93m/Users/me/.cache/rclone/bisync/x.lck\u{1b}[0m"
        guard SyncLogPatterns.isPriorLockFileError(observed) else {
            return report("AC-SR6", "prior-lock-file-rejected-run", false,
                           "(isPriorLockFileError did not match the observed ANSI-wrapped message)")
        }
        guard SyncRunLock.isRejectedConcurrentRun(message: observed, sessionHolderLive: true) else {
            return report("AC-SR6", "prior-lock-file-rejected-run", false,
                           "(isRejectedConcurrentRun was false for a matching message with a live holder)")
        }
        guard !SyncRunLock.isRejectedConcurrentRun(message: observed, sessionHolderLive: false) else {
            return report("AC-SR6", "prior-lock-file-rejected-run", false,
                           "(isRejectedConcurrentRun was true for a matching message with a dead holder)")
        }
        let unrelated = "cannot find prior listings"
        guard !SyncRunLock.isRejectedConcurrentRun(message: unrelated, sessionHolderLive: true) else {
            return report("AC-SR6", "prior-lock-file-rejected-run", false,
                           "(isRejectedConcurrentRun was true for an unrelated message)")
        }
        return report("AC-SR6", "prior-lock-file-rejected-run", true)
    }

    // MARK: - AC-NFS1 — go-nfs's exclusive-create notice is not a profile error

    /// `rclone nfsmount` (go-nfs) logs "failing create to indicate lack of support for
    /// 'exclusive' mode." at ERROR for every O_EXCL create on a Stream mount, and macOS
    /// retries the create without O_EXCL, which succeeds. The line must not become an
    /// `.errorMessage` (which records a "Sync error" and raises a "Last sync error" banner
    /// that a mount never clears), while a genuine rclone error line still must.
    private static func testNFSExclusiveCreateNoticeNotAnError() -> Bool {
        let notice = "failing create to indicate lack of support for 'exclusive' mode."
        guard SyncLogPatterns.isBenignNFSExclusiveCreateNotice(notice),
              SyncLogPatterns.isBenignNFSExclusiveCreateNotice("nfs: " + notice.uppercased()) else {
            return report("AC-NFS1", "nfs-exclusive-create-not-an-error", false,
                          "(isBenignNFSExclusiveCreateNotice did not match go-nfs's notice)")
        }
        guard !SyncLogPatterns.isBenignNFSExclusiveCreateNotice("Failed to copy: permission denied") else {
            return report("AC-NFS1", "nfs-exclusive-create-not-an-error", false,
                          "(isBenignNFSExclusiveCreateNotice matched an unrelated error)")
        }

        let parser = LogParser()
        let noticeLine = #"{"level":"error","msg":"failing create to indicate lack of support for 'exclusive' mode.","source":"nfs/nfs_oncreate.go:42","time":"2026-10-17T14:02:46.706+02:00"}"#
        guard let noticeEvent = parser.parse(line: noticeLine) else {
            return report("AC-NFS1", "nfs-exclusive-create-not-an-error", false,
                          "(the go-nfs JSON log line did not parse)")
        }
        if case .errorMessage = noticeEvent.type {
            return report("AC-NFS1", "nfs-exclusive-create-not-an-error", false,
                          "(the go-nfs exclusive-create notice was surfaced as an errorMessage)")
        }

        let realErrorLine = #"{"level":"error","msg":"Failed to copy: permission denied","time":"2026-10-17T14:02:46.706+02:00"}"#
        guard let realEvent = parser.parse(line: realErrorLine),
              case .errorMessage = realEvent.type else {
            return report("AC-NFS1", "nfs-exclusive-create-not-an-error", false,
                          "(a genuine rclone error line was no longer surfaced as an errorMessage)")
        }
        return report("AC-NFS1", "nfs-exclusive-create-not-an-error", true)
    }

    // MARK: - AC-PL1 — Apple Photos libraries are excluded by default

    /// A new filter file carries `- *.photoslibrary/**`, and `addingPhotosLibraryDefault`
    /// inserts it below the managed "Don't Sync" block and above the user's own rules
    /// (including a `+` include, which would otherwise win first-match), stays stable under a
    /// later `merged`, and never touches a file that already mentions `.photoslibrary`.
    private static func testPhotosLibraryDefaultExclude() -> Bool {
        let name = "AC-PL1", slug = "photos-library-default-exclude"
        let rule = SyncExcludeFilter.photosLibraryRule

        // 1. Defaults written on first create include the rule.
        let dir = "\(selfTestRoot)/pl1"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = "\(dir)/exclude.txt"
        var profile = sampleProfile()
        profile.syncMode = .sync
        do {
            try SyncSetupService.shared.writeExcludeFilter(for: profile, at: path)
        } catch {
            return report(name, slug, false, "(first write threw: \(error))")
        }
        guard let fresh = try? String(contentsOfFile: path, encoding: .utf8),
              fresh.contains("\n\(rule)\n"), fresh.contains("- .DS_Store") else {
            return report(name, slug, false, "(a new filter file is missing \(rule))")
        }

        // 2. Inserted below the managed block, above the user's own rules.
        let patterns = ["*.bak"]
        let existing = SyncExcludeFilter.merged(existing: "- my-own-rule\n+ keep/**\n", patterns: patterns)
        guard let migrated = SyncExcludeFilter.addingPhotosLibraryDefault(to: existing),
              migrated.hasPrefix(SyncExcludeFilter.beginMarker),
              let endRange = migrated.range(of: SyncExcludeFilter.endMarker),
              let ruleRange = migrated.range(of: rule),
              let includeRange = migrated.range(of: "+ keep/**"),
              endRange.upperBound <= ruleRange.lowerBound,
              ruleRange.upperBound <= includeRange.lowerBound,
              migrated.contains("- my-own-rule"),
              migrated.contains("- *.bak") else {
            return report(name, slug, false, "(rule not placed between the managed block and the user's rules)")
        }
        guard SyncExcludeFilter.merged(existing: migrated, patterns: patterns) == migrated else {
            return report(name, slug, false, "(a later merge with the same patterns rewrote the migrated file)")
        }

        // 3. No managed block: the rule goes first, the user's content follows untouched.
        guard let plain = SyncExcludeFilter.addingPhotosLibraryDefault(to: "- my-own-rule\n"),
              plain == SyncExcludeFilter.photosLibrarySection + "\n\n- my-own-rule\n" else {
            return report(name, slug, false, "(unexpected output for a file without a managed block)")
        }
        guard SyncExcludeFilter.addingPhotosLibraryDefault(to: "") == SyncExcludeFilter.photosLibrarySection + "\n" else {
            return report(name, slug, false, "(unexpected output for an empty file)")
        }

        // 4. Already present, or the user's own rule for it: left alone.
        guard SyncExcludeFilter.addingPhotosLibraryDefault(to: fresh) == nil,
              SyncExcludeFilter.addingPhotosLibraryDefault(to: "+ Photos Library.photoslibrary/**\n") == nil,
              SyncExcludeFilter.addingPhotosLibraryDefault(to: "- Old.PhotosLibrary/**\n") == nil else {
            return report(name, slug, false, "(a file that already mentions .photoslibrary was changed)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-PL2 — migration v5 adds the rule to existing profiles, once

    /// Every Two-Way and One-Way profile's existing filter gains the rule; a Two-Way profile
    /// whose folder holds a library also gets the resync-pending marker; Stream profiles,
    /// missing filters and filters that already mention `.photoslibrary` are untouched; a
    /// second pass changes nothing. Also exercises the real bounded folder walk.
    private static func testMigrationV5PhotosLibraryExclude() -> Bool {
        let name = "AC-PL2", slug = "migration-v5-photos-library"
        let fm = FileManager.default
        let dir = "\(selfTestRoot)/pl2"
        try? fm.removeItem(atPath: dir)
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)

        struct Fixture {
            let id = UUID()
            let syncMode: String?
            let localPath: String
            let filter: String?
            var shortId: String { String(id.uuidString.prefix(8)).lowercased() }
        }
        let withLibrary = "/tmp/synctray-selftest-pl2-with-library"
        let fixtures: [String: Fixture] = [
            "bisyncWithLibrary": Fixture(syncMode: "bisync", localPath: withLibrary, filter: "- .DS_Store\n"),
            "oneWayWithLibrary": Fixture(syncMode: "sync", localPath: withLibrary, filter: "- .DS_Store\n"),
            "bisyncNoLibrary": Fixture(syncMode: "bisync", localPath: "/tmp/synctray-selftest-pl2-plain", filter: "- .DS_Store\n"),
            "legacyNoMode": Fixture(syncMode: nil, localPath: withLibrary, filter: "- .DS_Store\n"),
            "mount": Fixture(syncMode: "mount", localPath: withLibrary, filter: "- .DS_Store\n"),
            "userRule": Fixture(syncMode: "bisync", localPath: withLibrary, filter: "+ *.photoslibrary/**\n"),
            "noFilter": Fixture(syncMode: "bisync", localPath: withLibrary, filter: nil),
        ]
        for fixture in fixtures.values {
            var dict: [String: Any] = ["id": fixture.id.uuidString, "name": "PL2", "localSyncPath": fixture.localPath]
            if let mode = fixture.syncMode { dict["syncMode"] = mode }
            guard let data = try? JSONSerialization.data(withJSONObject: dict),
                  (try? data.write(to: URL(fileURLWithPath: "\(dir)/\(fixture.shortId).profile.json"))) != nil else {
                return report(name, slug, false, "(failed to seed a profile file)")
            }
            if let filter = fixture.filter {
                try? filter.write(toFile: "\(dir)/\(fixture.shortId)-exclude.txt", atomically: true, encoding: .utf8)
            }
        }
        func filter(_ key: String) -> String? {
            try? String(contentsOfFile: "\(dir)/\(fixtures[key]!.shortId)-exclude.txt", encoding: .utf8)
        }
        func hasMarker(_ key: String) -> Bool {
            fm.fileExists(atPath: "\(dir)/\(fixtures[key]!.shortId).resync-pending")
        }

        let outcome = MigrationV5PhotosLibraryExclude.addPhotosLibraryExclude(in: dir) { $0 == withLibrary }
        let expectedUpdated = ["bisyncWithLibrary", "oneWayWithLibrary", "bisyncNoLibrary", "legacyNoMode"]
            .map { fixtures[$0]!.shortId }.sorted()
        guard outcome.updated.sorted() == expectedUpdated,
              outcome.resyncScheduled.sorted() == ["bisyncWithLibrary", "legacyNoMode"].map({ fixtures[$0]!.shortId }).sorted(),
              outcome.failed.isEmpty else {
            return report(name, slug, false, "(unexpected outcome: \(outcome))")
        }
        for key in ["bisyncWithLibrary", "oneWayWithLibrary", "bisyncNoLibrary", "legacyNoMode"] {
            guard let text = filter(key), text.contains(SyncExcludeFilter.photosLibraryRule), text.hasSuffix("- .DS_Store\n") else {
                return report(name, slug, false, "(\(key) filter did not gain the rule above its own content)")
            }
        }
        guard hasMarker("bisyncWithLibrary"), hasMarker("legacyNoMode"),
              !hasMarker("oneWayWithLibrary"), !hasMarker("bisyncNoLibrary") else {
            return report(name, slug, false, "(resync marker written for the wrong profiles)")
        }
        guard filter("mount") == "- .DS_Store\n", filter("userRule") == "+ *.photoslibrary/**\n",
              !hasMarker("mount"), !hasMarker("userRule"),
              filter("noFilter") == nil else {
            return report(name, slug, false, "(a Stream profile, a user rule, or a missing filter was touched)")
        }

        // Idempotent: a second pass changes nothing, including the scheduled token.
        let markerPath = "\(dir)/\(fixtures["bisyncWithLibrary"]!.shortId).resync-pending"
        let token = try? String(contentsOfFile: markerPath, encoding: .utf8)
        let filtersBefore = fixtures.keys.sorted().map { filter($0) }
        let second = MigrationV5PhotosLibraryExclude.addPhotosLibraryExclude(in: dir) { $0 == withLibrary }
        guard second == MigrationV5PhotosLibraryExclude.Outcome(),
              fixtures.keys.sorted().map({ filter($0) }) == filtersBefore,
              (try? String(contentsOfFile: markerPath, encoding: .utf8)) == token else {
            return report(name, slug, false, "(a second pass changed something)")
        }

        // The real bounded walk: found within the depth limit, not past it, not in hidden folders.
        let tree = "\(selfTestRoot)/pl2-tree"
        try? fm.removeItem(atPath: tree)
        try? fm.createDirectory(atPath: "\(tree)/shallow/a/b/Photos Library.photoslibrary", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: "\(tree)/deep/a/b/c/d/Photos Library.photoslibrary", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: "\(tree)/hidden/.cache/Photos Library.photoslibrary", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: "\(tree)/none/a/b", withIntermediateDirectories: true)
        guard MigrationV5PhotosLibraryExclude.containsPhotosLibrary(under: "\(tree)/shallow"),
              !MigrationV5PhotosLibraryExclude.containsPhotosLibrary(under: "\(tree)/deep"),
              !MigrationV5PhotosLibraryExclude.containsPhotosLibrary(under: "\(tree)/hidden"),
              !MigrationV5PhotosLibraryExclude.containsPhotosLibrary(under: "\(tree)/none"),
              !MigrationV5PhotosLibraryExclude.containsPhotosLibrary(under: "\(tree)/missing") else {
            return report(name, slug, false, "(containsPhotosLibrary walk gave a wrong answer)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-PL3 — macOS privacy denials are recognized, kept whole and categorized

    /// The real rclone line for a Photos library macOS won't let it read: its local path is
    /// extracted (spaces included), recognized as a LOCAL denial only inside the sync folder,
    /// kept whole by `LogParser` even past 200 characters, turned into the right "Don't Sync"
    /// pattern, and categorized `permission_denied` — while rclone's closing "not deleting
    /// files as there were IO errors" notice is `io_errors_blocked_deletes`.
    private static func testMacOSBlockedAccessPatterns() -> Bool {
        let name = "AC-PL3", slug = "macos-blocked-access-patterns"
        let root = "/Users/someone/Pictures"
        let library = "\(root)/Photos Library.photoslibrary"
        let message = "failed to open directory \"Photos Library.photoslibrary\": open \(library): operation not permitted"

        guard SyncLogPatterns.isOperationNotPermitted(message),
              SyncLogPatterns.operationNotPermittedPath(in: message) == library,
              SyncLogPatterns.macOSBlockedPath(in: message, localSyncPath: root) == library,
              SyncLogPatterns.macOSBlockedPath(in: message, localSyncPath: root + "/") == library,
              SyncLogPatterns.macOSBlockedPath(in: message, localSyncPath: "/Users/someone/Documents") == nil,
              SyncLogPatterns.macOSBlockedAccessSummary(for: message, localSyncPath: root)
                == "macOS blocked access to “Photos Library.photoslibrary”.",
              SyncLogPatterns.isDirectoryOpenFailure(message) else {
            return report(name, slug, false, "(the Photos-library denial was not recognized as a local macOS block)")
        }
        let remoteEPERM = "Failed to copy: sftp: open /home/me/share/x.txt: operation not permitted"
        guard SyncLogPatterns.operationNotPermittedPath(in: remoteEPERM) == "/home/me/share/x.txt",
              SyncLogPatterns.macOSBlockedPath(in: remoteEPERM, localSyncPath: root) == nil,
              SyncLogPatterns.operationNotPermittedPath(in: "Failed to copy: permission denied") == nil,
              SyncLogPatterns.macOSBlockedAccessSummary(for: "Failed to copy: permission denied", localSyncPath: root) == nil else {
            return report(name, slug, false, "(a remote or unrelated error was treated as a macOS block)")
        }

        // LogParser keeps a deep denial whole, but still truncates other long errors.
        let parser = LogParser()
        func jsonLine(_ msg: String, object: String? = nil) -> String? {
            var dict: [String: Any] = ["level": "error", "msg": msg, "source": "local/local.go:676",
                                       "time": "2026-10-13T07:12:38.48317+02:00"]
            if let object { dict["object"] = object; dict["objectType"] = "string" }
            return (try? JSONSerialization.data(withJSONObject: dict)).flatMap { String(data: $0, encoding: .utf8) }
        }
        // Shaped like rclone's real line, `object` included (an object routes a line through
        // file-change parsing first; this one must still come out as an error).
        let deepLibrary = root + "/" + String(repeating: "A Very Long Folder Name/", count: 10) + "Photos Library.photoslibrary"
        let deepMessage = "failed to open directory \"Photos Library.photoslibrary\": open \(deepLibrary): operation not permitted"
        guard let deepLine = jsonLine(deepMessage, object: "Photos Library.photoslibrary"),
              let deepEvent = parser.parse(line: deepLine),
              case .errorMessage(let kept) = deepEvent.type,
              SyncLogPatterns.macOSBlockedPath(in: kept, localSyncPath: root) == deepLibrary else {
            return report(name, slug, false, "(LogParser cut the path off a long privacy denial)")
        }
        guard let longLine = jsonLine("Failed to copy: " + String(repeating: "x", count: 400)),
              let longEvent = parser.parse(line: longLine),
              case .errorMessage(let truncated) = longEvent.type, truncated.count <= 203 else {
            return report(name, slug, false, "(LogParser stopped truncating other long errors)")
        }

        // The "Don't Sync" pattern for the blocked path, and the rclone rule it compiles to.
        guard SyncExcludeFilter.excludePattern(forBlockedPath: library, localSyncPath: root, isDirectory: true)
                == "/Photos Library.photoslibrary/",
              SyncExcludeFilter.rcloneRules(for: "/Photos Library.photoslibrary/") == ["/Photos Library.photoslibrary/**"],
              SyncExcludeFilter.excludePattern(forBlockedPath: "\(root)/a/b.heic", localSyncPath: root + "/", isDirectory: false)
                == "/a/b.heic",
              SyncExcludeFilter.excludePattern(forBlockedPath: root, localSyncPath: root, isDirectory: true) == nil,
              SyncExcludeFilter.excludePattern(forBlockedPath: "/Users/someone/Picturesque/x", localSyncPath: root, isDirectory: true) == nil else {
            return report(name, slug, false, "(wrong Don't Sync pattern for a blocked path)")
        }

        // Telemetry buckets.
        let closingNotice = "Failed to sync with 2 errors: last error was: not deleting files as there were IO errors"
        let checks: [(String?, String)] = [
            (message, "permission_denied"),
            (closingNotice, "io_errors_blocked_deletes"),
            ("not deleting directories as there were IO errors", "io_errors_blocked_deletes"),
            ("Failed to copy: permission denied", "permission_denied"),
            ("Bisync critical error: out of sync - must run --resync", "out_of_sync"),
            ("something unexpected happened", "other"),
            (nil, "unknown"),
        ]
        for (input, expected) in checks {
            let got = TelemetryService.categorizeError(input)
            guard got == expected else {
                return report(name, slug, false, "(categorizeError(\(input.debugDescription)) = \(got), expected \(expected))")
            }
        }

        // Issue #143 (report ST-277DCW): the sync folder ITSELF is refused (a scheduled run
        // can't read ~/Documents). rclone's real line is recognized as a local macOS block,
        // can't be excluded (it is the whole folder), is not an out-of-sync error (so auto-fix
        // never fires on it) and is bucketed permission_denied with in_sync_folder.
        let documents = "/Users/jdiaz/Documents"
        let documentsLine = "failed to open directory \"\": open \(documents): operation not permitted"
        let documentsAttributes = TelemetryService.accessDenialAttributes(for: documentsLine, localSyncPath: documents)
        guard SyncLogPatterns.macOSBlockedPath(in: documentsLine, localSyncPath: documents) == documents,
              SyncLogPatterns.macOSBlockedAccessSummary(for: documentsLine, localSyncPath: documents)
                == "macOS blocked access to “Documents”.",
              SyncExcludeFilter.excludePattern(forBlockedPath: documents, localSyncPath: documents, isDirectory: true) == nil,
              SyncExcludeFilter.isSyncFolderItself(documents, localSyncPath: documents),
              !SyncLogPatterns.isOutOfSyncError(documentsLine),
              TelemetryService.categorizeError(documentsLine) == "permission_denied",
              documentsAttributes["error.blocked_path.in_sync_folder"] == .bool(true),
              documentsAttributes["error.access_denial"] == .string("operation_not_permitted") else {
            return report(name, slug, false, "(a denial on the sync folder itself was not handled as a macOS block)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-PL4 — the failure path categorizes the root error; the banner acts on it

    /// Source pins: `.syncFailed` reports the run's first error (not rclone's closing notice)
    /// to telemetry; the error banner checks for a macOS block before the generic actions; the
    /// Exclude action only STAGES the pattern into the form's "Don't Sync" state (it calls
    /// neither `updateSyncExcludePatterns` — retired — nor `triggerManualSync`, and never
    /// writes the filter file directly: that happens on Save, via `filterSaveFollowUp` — plan
    /// D9/D10); and migration v8 is registered after v7.
    private static func testMacOSBlockedAccessWiringPinned() -> Bool {
        let name = "AC-PL4", slug = "macos-blocked-access-wiring"
        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              let viewSource = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let migrationSource = readSourceFile("Services/MigrationRunner.swift") else {
            return report(name, slug, false, "(could not read source files)")
        }
        guard managerSource.contains("errorMessage: profileErrors[profileId] ?? message"),
              !managerSource.contains("errorMessage: message ?? profileErrors[profileId]") else {
            return report(name, slug, false, "(recordSyncFailed is no longer given the run's first error)")
        }
        guard let blocked = viewSource.range(of: "if let blockedPath = SyncLogPatterns.macOSBlockedPath(in: lastError, localSyncPath: profile.localSyncPath) {"),
              let generic = viewSource.range(of: "} else if let errorAction = detectErrorAction(from: lastError) {"),
              blocked.upperBound <= generic.lowerBound else {
            return report(name, slug, false, "(the error banner no longer offers the macOS-block actions first)")
        }
        guard let excludeFn = extractFunctionBody(startingAt: "private func stageBlockedPathExclusion()", in: viewSource),
              !excludeFn.contains("syncManager.updateSyncExcludePatterns("),
              !excludeFn.contains("triggerManualSync"),
              !excludeFn.contains("writeExcludeFilter") else {
            return report(name, slug, false, "(Exclude from Sync bypasses the Don't Sync list)")
        }
        guard migrationSource.contains("MigrationV7VolumeSystemFolderResyncFromListings(),\n        MigrationV8PhotoBoothLibraryExclude(),") else {
            return report(name, slug, false, "(migration v8 is not registered after v7)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-BA1 — a stored macOS block is not displaced by bisync's "resync" notice

    /// Issue #143: after rclone's "operation not permitted", bisync logs "Error is retryable
    /// without --resync due to --resilient mode." That message matches `isCriticalError` (it
    /// says "resync"), so it used to replace the stored denial and the banner offered Fix Sync
    /// Issues. `shouldReplaceStoredError` keeps the denial, still replaces an ordinary error, and
    /// the `.errorMessage` handler must go through it.
    private static func testBlockedErrorNotDisplaced() -> Bool {
        let name = "AC-BA1", slug = "blocked-error-not-displaced"
        let root = "/Users/jdiaz/Documents"
        let denial = "failed to open directory \"\": open \(root): operation not permitted"
        let retryable = "Error is retryable without --resync due to --resilient mode."
        let outOfSync = "Bisync critical error: out of sync - must run --resync"
        let fileLevel = "Failed to copy: file not found"
        guard SyncLogPatterns.isCriticalError(retryable), !SyncLogPatterns.isCriticalError(fileLevel) else {
            return report(name, slug, false, "(premise changed: the retryable notice is no longer critical)")
        }
        guard SyncLogPatterns.shouldReplaceStoredError(existing: nil, with: denial, localSyncPath: root),
              !SyncLogPatterns.shouldReplaceStoredError(existing: denial, with: retryable, localSyncPath: root),
              !SyncLogPatterns.shouldReplaceStoredError(existing: denial, with: outOfSync, localSyncPath: root),
              !SyncLogPatterns.shouldReplaceStoredError(existing: denial, with: fileLevel, localSyncPath: root) else {
            return report(name, slug, false, "(a stored macOS block was displaced)")
        }
        let permissions = "failed to open directory \"x\": open \(root)/Locked: permission denied"
        let remoteDenial = "Failed to copy: sftp: open /home/me/x.txt: operation not permitted"
        guard !SyncLogPatterns.shouldReplaceStoredError(existing: permissions, with: retryable, localSyncPath: root),
              SyncLogPatterns.shouldReplaceStoredError(existing: fileLevel, with: retryable, localSyncPath: root),
              !SyncLogPatterns.shouldReplaceStoredError(existing: retryable, with: fileLevel, localSyncPath: root),
              SyncLogPatterns.shouldReplaceStoredError(existing: remoteDenial, with: retryable, localSyncPath: root) else {
            return report(name, slug, false, "(replacement rules for ordinary errors changed)")
        }
        // A denial in the sync folder replaces an older, different (non-denial) error.
        guard SyncLogPatterns.shouldReplaceStoredError(existing: remoteDenial, with: denial, localSyncPath: root),
              SyncLogPatterns.shouldReplaceStoredError(existing: fileLevel, with: denial, localSyncPath: root) else {
            return report(name, slug, false, "(a sync-folder denial must replace an older non-denial error)")
        }
        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              managerSource.contains("SyncLogPatterns.shouldReplaceStoredError("),
              !managerSource.contains("profileErrors[profileId] == nil || (isCriticalError && !existingIsCritical)") else {
            return report(name, slug, false, "(the .errorMessage handler no longer uses shouldReplaceStoredError)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-BA2 — the sync script reads a protected folder before rclone starts

    /// The generated script reads a privacy-protected local folder up front (`/bin/ls`, a real
    /// directory read) and, when it is refused, logs the error line rclone would log and exits
    /// non-zero without starting rclone — for both sync modes, never for a mount, and never when
    /// the app didn't mark the folder protected. An unreadable temp folder stands in for the
    /// TCC-denied one (EACCES instead of EPERM: the same branch, "permission denied").
    private static func testScriptLocalAccessProbe() -> Bool {
        let name = "AC-BA2", slug = "script-access-probe"
        let fm = FileManager.default
        let base = "\(selfTestRoot)/ba2-\(UUID().uuidString)"
        let remoteDir = "\(base)/remote", localDir = "\(base)/local", cacheDir = "\(base)/cache"
        for dir in [remoteDir, localDir, cacheDir] {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        let filter = "\(base)/filter.txt"
        try? "- .DS_Store\n".write(toFile: filter, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: localDir)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: localDir)
            try? fm.removeItem(atPath: base)
        }
        let rcloneConf = aliasRcloneConfig(name: "selftest-fixture-remote", path: remoteDir)
        func syncProfile(_ mode: SyncMode) -> SyncProfile {
            var profile = sampleProfile(name: "BA2 \(mode.rawValue)")
            profile.syncMode = mode
            profile.remotePath = ""
            profile.localSyncPath = localDir
            return profile
        }
        let marker = "\"source\": \"synctray-sync.sh\""

        // 1. Protected + unreadable: both sync modes fail up front, with the line the app parses.
        for (mode, failedLine) in [(SyncMode.sync, "Sync failed with exit code 1"), (SyncMode.bisync, "Bisync failed with exit code 1")] {
            let result = dryRunMountScript(
                profile: syncProfile(mode), rcloneConfig: rcloneConf, dryRun: false,
                configOverrides: ["localPathPrivacyProtected": true, "filterPath": filter])
            guard result.exitCode == 1,
                  result.log.contains(marker),
                  result.log.contains(failedLine),
                  !result.log.contains("Starting bisync"),
                  let jsonLine = result.log.split(separator: "\n").first(where: { $0.contains(marker) }),
                  let event = LogParser().parse(line: String(jsonLine)),
                  case .errorMessage(let message) = event.type,
                  SyncLogPatterns.macOSBlockedPath(in: message, localSyncPath: localDir) == localDir else {
                return report(name, slug, false, "(\(mode.rawValue): exit \(result.exitCode), log: \(result.log.prefix(400)))")
            }
        }

        // 2. Not marked protected (or marked false): the script never probes.
        let notProtected = dryRunMountScript(
            profile: syncProfile(.sync), rcloneConfig: rcloneConf, dryRun: false,
            configOverrides: ["localPathPrivacyProtected": false, "filterPath": filter])
        let keyAbsent = dryRunMountScript(
            profile: syncProfile(.sync), rcloneConfig: rcloneConf, dryRun: false,
            configOverrides: ["filterPath": filter, "localPathPrivacyProtected": NSNull()])
        guard !notProtected.log.contains(marker), !keyAbsent.log.contains(marker) else {
            return report(name, slug, false, "(the script probed a folder the app did not mark protected)")
        }

        // 3. A mount never probes: its local path is the mount point.
        var mount = mountFixtureProfile(localPath: localDir, cachePath: cacheDir)
        mount.rcloneRemote = "synology:"
        let mountRun = dryRunMountScript(
            profile: mount, rcloneConfig: aliasRcloneConfig(name: "synology", path: remoteDir),
            configOverrides: ["localPathPrivacyProtected": true])
        guard !mountRun.log.contains(marker), mountRun.mode != nil else {
            return report(name, slug, false, "(a mount profile was probed, or never reached its mount mode)")
        }

        // 4. The probe is a real directory read, not a permission-bit test.
        let script = SyncSetupService.shared.generateSyncScript()
        guard script.contains("/bin/ls -- \"$PROBE_PATH\""),
              script.contains("parse_json \"localPathPrivacyProtected\""),
              !script.contains("[[ -r \"$LOCAL_PATH\" ]]"),
              !script.contains("[[ -r \"$PROBE_PATH\" ]]") else {
            return report(name, slug, false, "(the probe is not a real directory read)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-BA3 — the banner explains a denial on the sync folder itself

    /// When the refused path IS the sync folder, Exclude doesn't exist, and a scheduled sync is
    /// refused by macOS even though the app (and an app-launched sync) can read the folder — so
    /// the banner must say Full Disk Access is needed for the process that runs scheduled syncs.
    private static func testSyncFolderItselfBanner() -> Bool {
        let name = "AC-BA3", slug = "sync-folder-itself-banner"
        let root = "/Users/jdiaz/Documents"
        guard SyncExcludeFilter.isSyncFolderItself(root, localSyncPath: root),
              SyncExcludeFilter.isSyncFolderItself(root + "/", localSyncPath: root),
              SyncExcludeFilter.isSyncFolderItself("~/Documents", localSyncPath: root) == (NSHomeDirectory() == "/Users/jdiaz"),
              !SyncExcludeFilter.isSyncFolderItself(root + "/Sub", localSyncPath: root),
              !SyncExcludeFilter.isSyncFolderItself("/Users/jdiaz/Other", localSyncPath: root) else {
            return report(name, slug, false, "(isSyncFolderItself matched the wrong paths)")
        }
        guard let view = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let explanation = extractFunctionBody(startingAt: "private func blockedAccessExplanation(", in: view),
              explanation.contains("case .macOSPrivacy where isSyncFolder:"),
              explanation.contains("Full Disk Access"),
              explanation.contains("/bin/bash"),
              explanation.contains("program that runs scheduled syncs"),
              view.contains("isSyncFolder: SyncExcludeFilter.isSyncFolderItself(blockedPath, localSyncPath: profile.localSyncPath)") else {
            return report(name, slug, false, "(the banner does not explain Full Disk Access for the script runner)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-BA4 — the derived config marks privacy-protected folders for the script

    private static func testPrivacyProtectedConfigKey() -> Bool {
        let name = "AC-BA4", slug = "config-privacy-flag"
        func flag(_ path: String, mount: Bool = false) -> Bool? {
            var profile = sampleProfile()
            profile.syncMode = mount ? .mount : .bisync
            profile.localSyncPath = path
            let json = SyncSetupService.shared.generateProfileConfig(for: profile)
            guard let data = json.data(using: .utf8),
                  let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return dict["localPathPrivacyProtected"] as? Bool
        }
        let home = NSHomeDirectory()
        guard flag(home + "/Documents") == true,
              flag("~/Documents/Work") == true,
              flag(home + "/Desktop") == true,
              flag("/Volumes/Drive/Folder") == true,
              flag(home + "/Pictures") == false,
              flag("/tmp/synctray-selftest-local") == false,
              flag(home + "/Documents", mount: true) == false else {
            return report(name, slug, false, "(the privacy-protected key is wrong for a sampled folder)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-PL5 — the Apple Photo Booth library is excluded by default

    /// A new filter file carries `- Photo Booth Library/**`, and `addingDefault(.photoBoothLibrary:)`
    /// inserts it below the managed "Don't Sync" block and above the user's own rules (including
    /// a `+` include, which would otherwise win first-match), stays stable under a later
    /// `merged`, and never touches a file that already mentions "photo booth library" (any case).
    /// Mirrors AC-PL1's shape exactly, since both now share `SyncExcludeFilter.addingDefault`.
    private static func testPhotoBoothLibraryDefaultExclude() -> Bool {
        let name = "AC-PL5", slug = "photo-booth-library-default-exclude"
        let def = SyncExcludeFilter.DefaultExclude.photoBoothLibrary
        let rule = def.rule
        guard rule == "- Photo Booth Library/**" else {
            return report(name, slug, false, "(unexpected rule text: \(rule))")
        }

        // 1. Defaults written on first create include the rule.
        let dir = "\(selfTestRoot)/pl5"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = "\(dir)/exclude.txt"
        var profile = sampleProfile()
        profile.syncMode = .sync
        do {
            try SyncSetupService.shared.writeExcludeFilter(for: profile, at: path)
        } catch {
            return report(name, slug, false, "(first write threw: \(error))")
        }
        guard let fresh = try? String(contentsOfFile: path, encoding: .utf8),
              fresh.contains("\n\(rule)\n"), fresh.contains("- *.photoslibrary/**"), fresh.contains("- .DS_Store") else {
            return report(name, slug, false, "(a new filter file is missing \(rule))")
        }

        // 2. Inserted below the managed block, above the user's own rules.
        let patterns = ["*.bak"]
        let existing = SyncExcludeFilter.merged(existing: "- my-own-rule\n+ keep/**\n", patterns: patterns)
        guard let migrated = SyncExcludeFilter.addingDefault(def, to: existing),
              migrated.hasPrefix(SyncExcludeFilter.beginMarker),
              let endRange = migrated.range(of: SyncExcludeFilter.endMarker),
              let ruleRange = migrated.range(of: rule),
              let includeRange = migrated.range(of: "+ keep/**"),
              endRange.upperBound <= ruleRange.lowerBound,
              ruleRange.upperBound <= includeRange.lowerBound,
              migrated.contains("- my-own-rule"),
              migrated.contains("- *.bak") else {
            return report(name, slug, false, "(rule not placed between the managed block and the user's rules)")
        }
        guard SyncExcludeFilter.merged(existing: migrated, patterns: patterns) == migrated else {
            return report(name, slug, false, "(a later merge with the same patterns rewrote the migrated file)")
        }

        // 3. No managed block: the rule goes first, the user's content follows untouched.
        guard let plain = SyncExcludeFilter.addingDefault(def, to: "- my-own-rule\n"),
              plain == def.section + "\n\n- my-own-rule\n" else {
            return report(name, slug, false, "(unexpected output for a file without a managed block)")
        }
        guard SyncExcludeFilter.addingDefault(def, to: "") == def.section + "\n" else {
            return report(name, slug, false, "(unexpected output for an empty file)")
        }

        // 4. Already present (any case), or the user's own rule for it: left alone.
        guard SyncExcludeFilter.addingDefault(def, to: fresh) == nil,
              SyncExcludeFilter.addingDefault(def, to: "+ Photo Booth Library/**\n") == nil,
              SyncExcludeFilter.addingDefault(def, to: "- photo booth library/**\n") == nil else {
            return report(name, slug, false, "(a file that already mentions Photo Booth Library was changed)")
        }

        // 5. The name check must run before the isPackage skip — Photo Booth Library IS a
        //    package, and the walk must still find it (not be skipped as package contents).
        guard def.matchesEntry(URL(fileURLWithPath: "/tmp/x/Photo Booth Library")) else {
            return report(name, slug, false, "(matchesEntry did not recognize the package by name)")
        }
        // Telemetry: a Photo Booth denial gets its own bounded kind, never the path.
        let boothDenial = "ERROR : Pictures/Photo Booth Library: error reading source directory: "
            + "open /Users/me/Pictures/Photo Booth Library: operation not permitted"
        guard TelemetryService.blockedPathKind("/Users/me/Pictures/Photo Booth Library") == "photo_booth_library",
              TelemetryService.blockedPathKind("/Users/me/Pictures/photo booth library/Pictures") == "photo_booth_library",
              TelemetryService.blockedPathKind("/Users/me/Pictures/Photo Booth Library Backup") == "other",
              TelemetryService.accessDenialAttributes(for: boothDenial, localSyncPath: "/Users/me/Pictures")["error.blocked_path.kind"]
                == .string("photo_booth_library") else {
            return report(name, slug, false, "(a Photo Booth denial isn't bucketed as photo_booth_library)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-PL6 — migration v8 adds the Photo Booth rule to existing profiles, once

    /// Every Two-Way and One-Way profile's existing filter gains the rule; a Two-Way profile
    /// whose folder holds a `Photo Booth Library` also gets the resync-pending marker; Stream
    /// profiles, missing filters and filters that already mention "photo booth library" are
    /// untouched; a second pass changes nothing. Also pins the filter-before-marker write order
    /// (plan D3): a marker-write failure rolls the filter back, and a filter-write failure never
    /// schedules a marker.
    private static func testMigrationV8PhotoBoothLibraryExclude() -> Bool {
        let name = "AC-PL6", slug = "migration-v8-photo-booth-library"
        let fm = FileManager.default
        let dir = "\(selfTestRoot)/pl6"
        try? fm.removeItem(atPath: dir)
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)

        struct Fixture {
            let id = UUID()
            let syncMode: String?
            let localPath: String
            let filter: String?
            var shortId: String { String(id.uuidString.prefix(8)).lowercased() }
        }
        let withLibrary = "/tmp/synctray-selftest-pl6-with-library"
        let fixtures: [String: Fixture] = [
            "bisyncWithLibrary": Fixture(syncMode: "bisync", localPath: withLibrary, filter: "- .DS_Store\n"),
            "oneWayWithLibrary": Fixture(syncMode: "sync", localPath: withLibrary, filter: "- .DS_Store\n"),
            "bisyncNoLibrary": Fixture(syncMode: "bisync", localPath: "/tmp/synctray-selftest-pl6-plain", filter: "- .DS_Store\n"),
            "legacyNoMode": Fixture(syncMode: nil, localPath: withLibrary, filter: "- .DS_Store\n"),
            "mount": Fixture(syncMode: "mount", localPath: withLibrary, filter: "- .DS_Store\n"),
            "userRule": Fixture(syncMode: "bisync", localPath: withLibrary, filter: "+ Photo Booth Library/**\n"),
            "noFilter": Fixture(syncMode: "bisync", localPath: withLibrary, filter: nil),
        ]
        for fixture in fixtures.values {
            var dict: [String: Any] = ["id": fixture.id.uuidString, "name": "PL6", "localSyncPath": fixture.localPath]
            if let mode = fixture.syncMode { dict["syncMode"] = mode }
            guard let data = try? JSONSerialization.data(withJSONObject: dict),
                  (try? data.write(to: URL(fileURLWithPath: "\(dir)/\(fixture.shortId).profile.json"))) != nil else {
                return report(name, slug, false, "(failed to seed a profile file)")
            }
            if let filter = fixture.filter {
                try? filter.write(toFile: "\(dir)/\(fixture.shortId)-exclude.txt", atomically: true, encoding: .utf8)
            }
        }
        func filter(_ key: String) -> String? {
            try? String(contentsOfFile: "\(dir)/\(fixtures[key]!.shortId)-exclude.txt", encoding: .utf8)
        }
        func hasMarker(_ key: String) -> Bool {
            fm.fileExists(atPath: "\(dir)/\(fixtures[key]!.shortId).resync-pending")
        }

        let outcome = MigrationV8PhotoBoothLibraryExclude.addPhotoBoothLibraryExclude(in: dir) { $0 == withLibrary }
        let expectedUpdated = ["bisyncWithLibrary", "oneWayWithLibrary", "bisyncNoLibrary", "legacyNoMode"]
            .map { fixtures[$0]!.shortId }.sorted()
        guard outcome.updated.sorted() == expectedUpdated,
              outcome.resyncScheduled.sorted() == ["bisyncWithLibrary", "legacyNoMode"].map({ fixtures[$0]!.shortId }).sorted(),
              outcome.failed.isEmpty else {
            return report(name, slug, false, "(unexpected outcome: \(outcome))")
        }
        for key in ["bisyncWithLibrary", "oneWayWithLibrary", "bisyncNoLibrary", "legacyNoMode"] {
            guard let text = filter(key), text.contains(SyncExcludeFilter.DefaultExclude.photoBoothLibrary.rule), text.hasSuffix("- .DS_Store\n") else {
                return report(name, slug, false, "(\(key) filter did not gain the rule above its own content)")
            }
        }
        guard hasMarker("bisyncWithLibrary"), hasMarker("legacyNoMode"),
              !hasMarker("oneWayWithLibrary"), !hasMarker("bisyncNoLibrary") else {
            return report(name, slug, false, "(resync marker written for the wrong profiles)")
        }
        guard filter("mount") == "- .DS_Store\n", filter("userRule") == "+ Photo Booth Library/**\n",
              !hasMarker("mount"), !hasMarker("userRule"),
              filter("noFilter") == nil else {
            return report(name, slug, false, "(a Stream profile, a user rule, or a missing filter was touched)")
        }

        // Idempotent: a second pass changes nothing, including the scheduled token.
        let markerPath = "\(dir)/\(fixtures["bisyncWithLibrary"]!.shortId).resync-pending"
        let token = try? String(contentsOfFile: markerPath, encoding: .utf8)
        let filtersBefore = fixtures.keys.sorted().map { filter($0) }
        let second = MigrationV8PhotoBoothLibraryExclude.addPhotoBoothLibraryExclude(in: dir) { $0 == withLibrary }
        guard second == MigrationV8PhotoBoothLibraryExclude.Outcome(),
              fixtures.keys.sorted().map({ filter($0) }) == filtersBefore,
              (try? String(contentsOfFile: markerPath, encoding: .utf8)) == token else {
            return report(name, slug, false, "(a second pass changed something)")
        }

        // The real bounded walk: found within the depth limit, not past it, not in hidden
        // folders — and it is a PACKAGE, so the name check must win before the package skip.
        let tree = "\(selfTestRoot)/pl6-tree"
        try? fm.removeItem(atPath: tree)
        try? fm.createDirectory(atPath: "\(tree)/shallow/a/b/Photo Booth Library", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: "\(tree)/deep/a/b/c/d/Photo Booth Library", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: "\(tree)/hidden/.cache/Photo Booth Library", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: "\(tree)/none/a/b", withIntermediateDirectories: true)
        guard MigrationV8PhotoBoothLibraryExclude.containsPhotoBoothLibrary(under: "\(tree)/shallow"),
              !MigrationV8PhotoBoothLibraryExclude.containsPhotoBoothLibrary(under: "\(tree)/deep"),
              !MigrationV8PhotoBoothLibraryExclude.containsPhotoBoothLibrary(under: "\(tree)/hidden"),
              !MigrationV8PhotoBoothLibraryExclude.containsPhotoBoothLibrary(under: "\(tree)/none"),
              !MigrationV8PhotoBoothLibraryExclude.containsPhotoBoothLibrary(under: "\(tree)/missing") else {
            return report(name, slug, false, "(containsPhotoBoothLibrary walk gave a wrong answer)")
        }

        // Write-order pin (plan D3), filter-write-fails side: a 0555 DIRECTORY was tried first
        // and rejected (pre-push review) — it blocks the marker write too (both are new sibling
        // files via the same atomic-write pattern), so "no marker" would pass even under a
        // marker-first order; it only proved a filter failure stops at `failed`, not the order.
        // Instead, only the FILTER FILE itself is made immutable (`chflags uchg`, macOS's
        // user-immutable flag — blocks the rename-over-target `String.write(atomically: true)`
        // needs, even though the directory stays writable). The marker path is a distinct new
        // file in the same (writable) directory, so only the filter write is forced to fail —
        // isolating "filter write fails" from "marker write fails" (the rollback case below).
        // The filter write must fail BEFORE any marker is attempted, so `failed` is recorded and
        // NO marker file exists at all; if the order were ever flipped to marker-first, the
        // marker would be written (nothing blocks it here) and this assertion would catch it.
        let filterFailDir = "\(selfTestRoot)/pl6-filter-fail"
        try? fm.removeItem(atPath: filterFailDir)
        try? fm.createDirectory(atPath: filterFailDir, withIntermediateDirectories: true)
        let ffFixture = Fixture(syncMode: "bisync", localPath: withLibrary, filter: "- .DS_Store\n")
        let ffDict: [String: Any] = ["id": ffFixture.id.uuidString, "name": "PL6F", "localSyncPath": ffFixture.localPath, "syncMode": "bisync"]
        guard let ffData = try? JSONSerialization.data(withJSONObject: ffDict),
              (try? ffData.write(to: URL(fileURLWithPath: "\(filterFailDir)/\(ffFixture.shortId).profile.json"))) != nil else {
            return report(name, slug, false, "(failed to seed the filter-write-failure fixture)")
        }
        let ffFilterPath = "\(filterFailDir)/\(ffFixture.shortId)-exclude.txt"
        try? "- .DS_Store\n".write(toFile: ffFilterPath, atomically: true, encoding: .utf8)
        runChflags("uchg", ffFilterPath)
        let ffOutcome = MigrationV8PhotoBoothLibraryExclude.addPhotoBoothLibraryExclude(in: filterFailDir) { $0 == withLibrary }
        runChflags("nouchg", ffFilterPath)
        guard ffOutcome.failed == [ffFixture.shortId], ffOutcome.updated.isEmpty, ffOutcome.resyncScheduled.isEmpty,
              !fm.fileExists(atPath: "\(filterFailDir)/\(ffFixture.shortId).resync-pending") else {
            return report(name, slug, false, "(a filter write failure did not record failed with no marker attempted: \(ffOutcome))")
        }

        let rollbackDir = "\(selfTestRoot)/pl6-rollback"
        try? fm.removeItem(atPath: rollbackDir)
        try? fm.createDirectory(atPath: rollbackDir, withIntermediateDirectories: true)
        let rbFixture = Fixture(syncMode: "bisync", localPath: withLibrary, filter: "- .DS_Store\n")
        let rbDict: [String: Any] = ["id": rbFixture.id.uuidString, "name": "PL6R", "localSyncPath": rbFixture.localPath, "syncMode": "bisync"]
        guard let rbData = try? JSONSerialization.data(withJSONObject: rbDict),
              (try? rbData.write(to: URL(fileURLWithPath: "\(rollbackDir)/\(rbFixture.shortId).profile.json"))) != nil else {
            return report(name, slug, false, "(failed to seed the rollback fixture)")
        }
        let rbFilterPath = "\(rollbackDir)/\(rbFixture.shortId)-exclude.txt"
        try? "- .DS_Store\n".write(toFile: rbFilterPath, atomically: true, encoding: .utf8)
        // Make the marker path itself a non-writable directory, so the marker "write" (which
        // targets a file at that path) throws — the filter write must have already succeeded by
        // then, and must be rolled back to its pre-migration contents afterward.
        let rbMarkerPath = "\(rollbackDir)/\(rbFixture.shortId).resync-pending"
        try? fm.createDirectory(atPath: rbMarkerPath, withIntermediateDirectories: true)
        let rbOutcome = MigrationV8PhotoBoothLibraryExclude.addPhotoBoothLibraryExclude(in: rollbackDir) { $0 == withLibrary }
        guard rbOutcome.failed == [rbFixture.shortId], rbOutcome.updated.isEmpty, rbOutcome.resyncScheduled.isEmpty,
              (try? String(contentsOfFile: rbFilterPath, encoding: .utf8)) == "- .DS_Store\n" else {
            return report(name, slug, false, "(a marker-write failure did not roll the filter back to its original contents)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-DS6 — filterSaveFollowUp returns the right follow-up for every combination

    /// Pure decision matrix (plan D7): a reinstall always wins (`.none`, the agent's own
    /// `RunAtLoad` starts the sync); otherwise a filter-only change starts Sync Now
    /// immediately when nothing is running, or asks to confirm stopping the run first when
    /// something is; no filter change (or nothing installed yet) does nothing further.
    private static func testFilterSaveFollowUpMatrix() -> Bool {
        let name = "AC-DS6", slug = "filter-save-follow-up-matrix"
        let cases: [(filterChanged: Bool, needsReinstall: Bool, runLive: Bool, installed: Bool, expected: FilterSaveFollowUp)] = [
            (true, false, false, true, .syncNow),
            (true, false, true, true, .confirmStopThenSync),
            (true, true, false, true, .none),
            (true, true, true, true, .none),
            (false, false, false, true, .none),
            (false, false, true, true, .none),
            (true, false, false, false, .none),
            (true, false, true, false, .none),
        ]
        for c in cases {
            let got = SyncManager.filterSaveFollowUp(
                filterChanged: c.filterChanged, needsReinstall: c.needsReinstall,
                runLive: c.runLive, installed: c.installed
            )
            guard SyncManager.filterSaveFollowUp(
                filterChanged: c.filterChanged, needsReinstall: c.needsReinstall,
                runLive: c.runLive, installed: c.installed, syncOnLocalChanges: false) == .none else {
                return report(name, slug, false, "(schedule-only filter edit started an extra sync)")
            }
            guard got == c.expected else {
                return report(name, slug, false,
                    "(filterChanged=\(c.filterChanged) needsReinstall=\(c.needsReinstall) runLive=\(c.runLive) "
                        + "installed=\(c.installed) -> \(got), expected \(c.expected))")
            }
        }
        return report(name, slug, true)
    }

    // MARK: - AC-DS7 — staging source pins: the banner and the list editor change only form state

    /// Source-text pins for plan D6/D9's staging contract: `stageBlockedPathExclusion` and
    /// `DontSyncSection`'s pattern editor must change only the form's `@State`/`@Binding`
    /// `syncExcludePatterns` — never call the retired `updateSyncExcludePatterns`, never write
    /// the filter file, never trigger a sync — and `hasChanges` must notice a staged pattern
    /// edit so Save stays unavailable until something actually changed.
    private static func testStagedDontSyncSourcePins() -> Bool {
        let name = "AC-DS7", slug = "staged-dont-sync-source-pins"
        guard let viewSource = readSourceFile("Views/Settings/ProfileDetailView.swift") else {
            return report(name, slug, false, "(could not read ProfileDetailView.swift)")
        }
        guard !viewSource.contains("updateSyncExcludePatterns(") else {
            return report(name, slug, false, "(a call to the retired updateSyncExcludePatterns still exists)")
        }
        guard let stageFn = extractFunctionBody(startingAt: "private func stageBlockedPathExclusion()", in: viewSource) else {
            return report(name, slug, false, "(stageBlockedPathExclusion() not found)")
        }
        guard stageFn.contains("syncExcludePatterns.append("),
              !stageFn.contains("triggerManualSync"),
              !stageFn.contains("writeExcludeFilter"),
              !stageFn.contains("clearError") else {
            return report(name, slug, false, "(stageBlockedPathExclusion does more than stage a pattern)")
        }
        // DontSyncSection is a top-level type (its own closing brace sits at column 0), so it is
        // bounded by hand here rather than via `extractFunctionBody`, which only bounds a
        // direct member (one level of nesting) and would stop at the first NESTED member's own
        // 4-space-indented closing brace — far short of the whole struct.
        let lines = viewSource.components(separatedBy: "\n")
        guard let sectionStart = lines.firstIndex(where: { $0 == "struct DontSyncSection: View {" }),
              let sectionEndOffset = lines[sectionStart...].firstIndex(where: { $0 == "}" }) else {
            return report(name, slug, false, "(DontSyncSection not found)")
        }
        let sectionBody = lines[sectionStart...sectionEndOffset].joined(separator: "\n")
        guard sectionBody.contains("@Binding var patterns: [String]") else {
            return report(name, slug, false, "(DontSyncSection no longer binds patterns to the form's staged state)")
        }
        guard !sectionBody.contains("syncManager.updateSyncExcludePatterns") else {
            return report(name, slug, false, "(DontSyncSection still writes through SyncManager on every edit)")
        }
        guard let hasChangesBody = extractFunctionBody(startingAt: "private var hasChanges: Bool {", in: viewSource),
              hasChangesBody.contains("syncExcludePatterns != profile.syncExcludePatterns") else {
            return report(name, slug, false, "(hasChanges does not account for a staged Don't Sync edit)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-DS8 — stop-then-sync Save wiring is pinned by source-text assertions

    /// Pins plan D7's Save flow: `applyFilterSaveAndFollowUp` writes the filter and clears the
    /// error BEFORE the follow-up switch (so "saved == applied on disk" even if an abort gives
    /// up), `.confirmStopThenSync` goes through `stopRunThenSync` (never a raw `abortSync` call
    /// from the view), `stopRunThenSync` itself reuses `abortSync`/`abortTasks` with no new
    /// pause, agent-load/unload, or lock touch (CLAUDE.md Rule 9), and `resumeAfterStopRunThenSync`
    /// actually honors its own doc comment's claim of re-reading the profile (deleted/disabled
    /// mid-abort never restarts a sync — pr-reviewer PR #118 finding).
    private static func testStopThenSyncWiringPinned() -> Bool {
        let name = "AC-DS8", slug = "stop-then-sync-wiring-pinned"
        guard let viewSource = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let managerSource = readSourceFile("Services/SyncManager.swift") else {
            return report(name, slug, false, "(could not read source files)")
        }
        guard let applyFn = extractFunctionBody(
            startingAt: "private func applyFilterSaveAndFollowUp(current: SyncProfile, updated: SyncProfile, followUp: FilterSaveFollowUp) {",
            in: viewSource
        ) else {
            return report(name, slug, false, "(applyFilterSaveAndFollowUp not found)")
        }
        guard let writeRange = applyFn.range(of: "syncManager.applySyncFilterReconcile("),
              let followUpRange = applyFn.range(of: "switch followUp {"),
              writeRange.upperBound <= followUpRange.lowerBound else {
            return report(name, slug, false, "(the filter is not written before the follow-up switch)")
        }
        guard applyFn.contains("syncManager.stopRunThenSync(for: updated)"),
              !applyFn.contains("syncManager.abortSync(") else {
            return report(name, slug, false, "(confirmStopThenSync does not go through stopRunThenSync)")
        }
        guard let stopFn = extractFunctionBody(startingAt: "func stopRunThenSync(for profile: SyncProfile) {", in: managerSource) else {
            return report(name, slug, false, "(stopRunThenSync not found)")
        }
        guard stopFn.contains("abortSync(for: profile)"), stopFn.contains("abortTasks[profile.id]"),
              !stopFn.contains("pause("), !stopFn.contains("loadAgent"), !stopFn.contains("unloadAgent"),
              !stopFn.contains("removeStaleLocks"), !stopFn.contains("removeItem") else {
            return report(name, slug, false, "(stopRunThenSync does more than reuse abortSync/abortTasks)")
        }
        guard let resumeFn = extractFunctionBody(
            startingAt: "private func resumeAfterStopRunThenSync(for profile: SyncProfile) {", in: managerSource
        ) else {
            return report(name, slug, false, "(resumeAfterStopRunThenSync not found)")
        }
        // The restart must come from a guard that requires BOTH a live lookup (not the stale
        // `?? profile` fallback) and `isEnabled` — a profile deleted or disabled mid-abort must
        // never reach `triggerManualSync`.
        guard resumeFn.contains("guard let latest = profileStore.profile(for: profile.id)"),
              resumeFn.contains("latest.isEnabled"),
              !resumeFn.contains("?? profile") else {
            return report(name, slug, false, "(resumeAfterStopRunThenSync does not guard on a live, enabled profile)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-VS1 — macOS volume system folders are excluded by default, as directory rules

    /// A new filter file carries one `- <name>/**` directory rule per volume system folder and
    /// no longer the file-only `- .fseventsd`; `addingVolumeSystemFolderDefaults` inserts the
    /// section below the managed "Don't Sync" block and above the user's own rules, is stable
    /// under a later `merged`, and changes nothing once every rule is present.
    private static func testVolumeSystemFolderDefaultExclude() -> Bool {
        let name = "AC-VS1", slug = "volume-system-folder-default-exclude"
        let rules = SyncExcludeFilter.volumeSystemFolderRules
        guard rules.count == SyncExcludeFilter.volumeSystemFolderNames.count,
              rules.allSatisfy({ $0.hasPrefix("- .") && $0.hasSuffix("/**") }) else {
            return report(name, slug, false, "(a volume-system-folder rule is not a directory rule: \(rules))")
        }

        // 1. Defaults written on first create carry every rule, and not the old file-only rule.
        let dir = "\(selfTestRoot)/vs1"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = "\(dir)/exclude.txt"
        try? FileManager.default.removeItem(atPath: path)
        var profile = sampleProfile()
        profile.syncMode = .sync
        do {
            try SyncSetupService.shared.writeExcludeFilter(for: profile, at: path)
        } catch {
            return report(name, slug, false, "(first write threw: \(error))")
        }
        guard let fresh = try? String(contentsOfFile: path, encoding: .utf8) else {
            return report(name, slug, false, "(could not read the new filter file)")
        }
        let freshLines = Set(fresh.components(separatedBy: "\n"))
        guard rules.allSatisfy({ freshLines.contains($0) }), !freshLines.contains("- .fseventsd"),
              freshLines.contains(SyncExcludeFilter.photosLibraryRule) else {
            return report(name, slug, false, "(a new filter file lacks the directory rules or still has `- .fseventsd`)")
        }

        // 2. Inserted below the managed block, above the user's own rules; stable under merge.
        let patterns = ["*.bak"]
        let existing = SyncExcludeFilter.merged(existing: "- .fseventsd\n+ keep/**\n", patterns: patterns)
        guard let migrated = SyncExcludeFilter.addingVolumeSystemFolderDefaults(to: existing),
              migrated.hasPrefix(SyncExcludeFilter.beginMarker),
              let endRange = migrated.range(of: SyncExcludeFilter.endMarker),
              let ruleRange = migrated.range(of: rules[0]),
              let includeRange = migrated.range(of: "+ keep/**"),
              endRange.upperBound <= ruleRange.lowerBound,
              ruleRange.upperBound <= includeRange.lowerBound,
              migrated.contains("- *.bak") else {
            return report(name, slug, false, "(section not placed between the managed block and the user's rules)")
        }
        guard SyncExcludeFilter.merged(existing: migrated, patterns: patterns) == migrated else {
            return report(name, slug, false, "(a later merge with the same patterns rewrote the migrated file)")
        }

        // 3. Already complete: left alone. Partly present (a user's own rule): completed.
        guard SyncExcludeFilter.addingVolumeSystemFolderDefaults(to: fresh) == nil,
              SyncExcludeFilter.addingVolumeSystemFolderDefaults(to: migrated) == nil,
              SyncExcludeFilter.addingVolumeSystemFolderDefaults(to: "- .Trashes/**\n") != nil,
              SyncExcludeFilter.addingVolumeSystemFolderDefaults(to: "")
                == SyncExcludeFilter.volumeSystemFoldersSection + "\n" else {
            return report(name, slug, false, "(wrong idempotence or empty-file output)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-VS2 — migration v6 adds the rules to existing profiles, once

    /// Every Two-Way and One-Way profile's filter gains the section; only a Two-Way profile whose
    /// bisync listings hold a system folder gets the resync marker; Stream profiles, missing
    /// filters and complete filters are untouched; a second pass changes nothing.
    private static func testMigrationV6VolumeSystemFolders() -> Bool {
        let name = "AC-VS2", slug = "migration-v6-volume-system-folders"
        let fm = FileManager.default
        let dir = "\(selfTestRoot)/vs2"
        try? fm.removeItem(atPath: dir)
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)

        struct Fixture {
            let id = UUID()
            let syncMode: String?
            let localPath: String
            let filter: String?
            var shortId: String { String(id.uuidString.prefix(8)).lowercased() }
        }
        let listedRoot = "/tmp/synctray-selftest-vs2-listed-root"
        let complete = SyncExcludeFilter.volumeSystemFoldersSection + "\n- .DS_Store\n"
        let fixtures: [String: Fixture] = [
            "bisyncListed": Fixture(syncMode: "bisync", localPath: listedRoot, filter: "- .DS_Store\n"),
            "oneWayListed": Fixture(syncMode: "sync", localPath: listedRoot, filter: "- .DS_Store\n"),
            "bisyncPlain": Fixture(syncMode: "bisync", localPath: "/tmp/synctray-selftest-vs2-plain", filter: "- .DS_Store\n"),
            "legacyNoMode": Fixture(syncMode: nil, localPath: listedRoot, filter: "- .DS_Store\n"),
            "mount": Fixture(syncMode: "mount", localPath: listedRoot, filter: "- .DS_Store\n"),
            "complete": Fixture(syncMode: "bisync", localPath: listedRoot, filter: complete),
            "noFilter": Fixture(syncMode: "bisync", localPath: listedRoot, filter: nil),
        ]
        for fixture in fixtures.values {
            var dict: [String: Any] = ["id": fixture.id.uuidString, "name": "VS2", "localSyncPath": fixture.localPath]
            if let mode = fixture.syncMode { dict["syncMode"] = mode }
            guard let data = try? JSONSerialization.data(withJSONObject: dict),
                  (try? data.write(to: URL(fileURLWithPath: "\(dir)/\(fixture.shortId).profile.json"))) != nil else {
                return report(name, slug, false, "(failed to seed a profile file)")
            }
            if let filter = fixture.filter {
                try? filter.write(toFile: "\(dir)/\(fixture.shortId)-exclude.txt", atomically: true, encoding: .utf8)
            }
        }
        func filter(_ key: String) -> String? {
            try? String(contentsOfFile: "\(dir)/\(fixtures[key]!.shortId)-exclude.txt", encoding: .utf8)
        }
        func hasMarker(_ key: String) -> Bool {
            fm.fileExists(atPath: "\(dir)/\(fixtures[key]!.shortId).resync-pending")
        }

        let outcome = MigrationV6VolumeSystemFoldersExclude.addVolumeSystemFoldersExclude(in: dir) { profile, _ in (profile["localSyncPath"] as? String) == listedRoot }
        let updatedKeys = ["bisyncListed", "oneWayListed", "bisyncPlain", "legacyNoMode"]
        guard outcome.updated.sorted() == updatedKeys.map({ fixtures[$0]!.shortId }).sorted(),
              outcome.resyncScheduled.sorted() == ["bisyncListed", "legacyNoMode"].map({ fixtures[$0]!.shortId }).sorted(),
              outcome.failed.isEmpty else {
            return report(name, slug, false, "(unexpected outcome: \(outcome))")
        }
        for key in updatedKeys {
            guard let text = filter(key), text.contains(SyncExcludeFilter.volumeSystemFoldersSection),
                  text.hasSuffix("- .DS_Store\n") else {
                return report(name, slug, false, "(\(key) filter did not gain the section above its own content)")
            }
        }
        guard hasMarker("bisyncListed"), hasMarker("legacyNoMode"),
              !hasMarker("oneWayListed"), !hasMarker("bisyncPlain"),
              filter("mount") == "- .DS_Store\n", !hasMarker("mount"),
              filter("complete") == complete, !hasMarker("complete"),
              filter("noFilter") == nil else {
            return report(name, slug, false, "(a marker or filter changed for the wrong profile)")
        }

        let filtersBefore = fixtures.keys.sorted().map { filter($0) }
        let second = MigrationV6VolumeSystemFoldersExclude.addVolumeSystemFoldersExclude(in: dir) { profile, _ in (profile["localSyncPath"] as? String) == listedRoot }
        guard second == MigrationV6VolumeSystemFoldersExclude.Outcome(),
              fixtures.keys.sorted().map({ filter($0) }) == filtersBefore else {
            return report(name, slug, false, "(a second pass changed something)")
        }

        // The real check reads the listings of exactly the sessions the sync script runs: the
        // primary, and a fallback's own session only when it swaps the whole remote. A listed
        // system folder counts at any depth, in either listing, under the stored or the
        // `~`-expanded folder. A leftover session, a transport-override fallback's (it shares the
        // primary's), another folder with the same canonical name, a `.lst-new` and a missing
        // cache don't.
        let work = "\(selfTestRoot)/vs2-bisync"
        try? fm.removeItem(atPath: work)
        try? fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        let header = "# bisync listing v1 from 2026-10-19T05:47:08.596618000+0000\n"
        func listing(_ remote: String, _ local: String, _ side: String, _ paths: [String], suffix: String = "") {
            let body = paths.map { "-       36 - - 2026-10-18T01:12:35.000000000+0000 \"\($0)\"" }.joined(separator: "\n")
            let file = "\(work)/\(SyncSetupService.bisyncSessionName(remote: remote, localPath: local)).\(side).lst\(suffix)"
            try? (header + body + "\n").write(toFile: file, atomically: true, encoding: .utf8)
        }
        // Every case but the fallback ones has no fallback, so the derived config doesn't matter.
        func lists(_ profile: [String: Any], derived: [String: Any]? = nil) -> Bool {
            VolumeSystemFolderListings.containSystemFolder(profile: profile, derivedConfig: derived, workDir: work)
        }
        let tildeLocal = "~/SelfTestVS2 Drive"
        listing("nas:Kaiju", "/Volumes/Kaiju", "path1", ["Config/a.zip", ".fseventsd/fseventsd-uuid"])
        listing("nas:Kaiju", "/Volumes/Kaiju", "path2", ["Config/a.zip"])
        listing("nas:Nested", "/Volumes/Nested", "path2", ["Projects/disk/.Trashes/501/x"])
        listing("nas:Tilde", (tildeLocal as NSString).expandingTildeInPath, "path1", [".Spotlight-V100/Store-V2/x"])
        listing("nas:Plain", "/Volumes/Plain", "path1", ["Config/a.zip", "notes/.fseventsd-like.txt"])
        listing("nas:Partial", "/Volumes/Partial", "path1", [".TemporaryItems/x"], suffix: "-new")
        // Plain's session is clean, but a session from a fallback it no longer has is not.
        listing("old-sftp:Plain", "/Volumes/Plain", "path1", [".fseventsd/x"])
        // `My Work` and `My_Work` canonicalize alike; only the remote half tells them apart.
        listing("nas:Other", "/Volumes/My_Work", "path1", [".fseventsd/x"])
        listing("sftp:Swap", "/Volumes/Swap", "path1", [".Trashes/x"])
        guard lists(["rcloneRemote": "nas", "remotePath": "Kaiju", "localSyncPath": "/Volumes/Kaiju"]),
              lists(["rcloneRemote": "nas:", "remotePath": "Kaiju", "localSyncPath": "/Volumes/Kaiju/"]),
              lists(["rcloneRemote": "nas", "remotePath": "Nested", "localSyncPath": "/Volumes/Nested"]),
              lists(["rcloneRemote": "nas", "remotePath": "Tilde", "localSyncPath": tildeLocal]),
              !lists(["rcloneRemote": "nas", "remotePath": "Plain", "localSyncPath": "/Volumes/Plain"]),
              !lists(["rcloneRemote": "nas", "remotePath": "Partial", "localSyncPath": "/Volumes/Partial"]),
              !lists(["rcloneRemote": "nas", "remotePath": "Work", "localSyncPath": "/Volumes/My Work"]),
              !lists(["rcloneRemote": "nas", "remotePath": "Missing", "localSyncPath": "/Volumes/Missing"]),
              !lists(["rcloneRemote": "nas", "localSyncPath": ""]),
              !VolumeSystemFolderListings.containSystemFolder(
                  profile: ["rcloneRemote": "nas", "remotePath": "Kaiju", "localSyncPath": "/Volumes/Kaiju"],
                  derivedConfig: nil, workDir: "\(work)/absent") else {
            return report(name, slug, false, "(VolumeSystemFolderListings gave a wrong answer)")
        }
        // The fallback's own session counts only when it swaps the whole remote reference, as the
        // script decides it: from the derived config's `fallbackRequiresCacheRebuild` (the stored
        // one is never computed, so it is ignored) or a fallback path; with no derived config,
        // any fallback counts.
        let swap: [String: Any] = ["rcloneRemote": "nas", "remotePath": "Swap", "localSyncPath": "/Volumes/Swap",
                                   "fallbackRemote": "sftp", "fallbackRequiresCacheRebuild": true]
        let derived: [String: Any] = ["remote": "nas:Swap", "remotePath": "Swap", "localPath": "/Volumes/Swap",
                                      "fallbackRemote": "sftp", "fallbackRemotePath": "", "fallbackRequiresCacheRebuild": false]
        var derivedRebuild = derived; derivedRebuild["fallbackRequiresCacheRebuild"] = true
        var derivedPath = derived; derivedPath["fallbackRemotePath"] = "Swap"
        guard !lists(swap, derived: derived), lists(swap, derived: derivedRebuild), lists(swap, derived: derivedPath),
              lists(swap, derived: nil),
              VolumeSystemFolderListings.sessionNames(profile: swap, derivedConfig: derived)
                == [SyncSetupService.bisyncSessionName(remote: "nas:Swap", localPath: "/Volumes/Swap")] else {
            return report(name, slug, false, "(the fallback session was counted under the wrong condition)")
        }
        // The derived config is read from beside the profile file.
        try? (try? JSONSerialization.data(withJSONObject: derivedRebuild))?.write(to: URL(fileURLWithPath: "\(work)/abcd1234.json"))
        guard (VolumeSystemFolderListings.derivedConfig(shortId: "abcd1234", in: work)?["fallbackRequiresCacheRebuild"] as? Bool) == true,
              VolumeSystemFolderListings.derivedConfig(shortId: "missing0", in: work) == nil else {
            return report(name, slug, false, "(derivedConfig did not read the derived config)")
        }
        guard VolumeSystemFolderListings.listedPath(in: header.dropLast()) == nil,
              VolumeSystemFolderListings.listedPath(in: "") == nil,
              VolumeSystemFolderListings.listedPath(in: "- 1 - - 2026 \"a b/c\"") == "a b/c" else {
            return report(name, slug, false, "(listedPath parsed a line wrong)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-VS5 — migration v7 schedules the resync the first v6 missed, from the listings

    /// After the first v6 (which looked at the drive, so missed an unplugged one): a Two-Way
    /// profile whose filter has every volume rule, no marker, and listings that hold a system
    /// folder gets a marker. A pending marker is kept as it is; a One-Way, Stream, unlisted or
    /// not-yet-migrated profile gets none; a second pass changes nothing.
    private static func testMigrationV7VolumeSystemFolderResync() -> Bool {
        let name = "AC-VS5", slug = "migration-v7-volume-system-folder-resync"
        let fm = FileManager.default
        let dir = "\(selfTestRoot)/vs5"
        try? fm.removeItem(atPath: dir)
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)

        struct Fixture {
            let id = UUID()
            let syncMode: String?
            let localPath: String
            let filter: String?
            var marker: String? = nil
            var shortId: String { String(id.uuidString.prefix(8)).lowercased() }
        }
        let listed = "/Volumes/SelfTestVS5Listed"
        let migrated = SyncExcludeFilter.volumeSystemFoldersSection + "\n- .DS_Store\n"
        let fixtures: [String: Fixture] = [
            "unpluggedAtV6": Fixture(syncMode: "bisync", localPath: listed, filter: migrated),
            "legacyNoMode": Fixture(syncMode: nil, localPath: listed, filter: migrated),
            "pending": Fixture(syncMode: "bisync", localPath: listed, filter: migrated, marker: "include-edit-token"),
            "notListed": Fixture(syncMode: "bisync", localPath: "/Volumes/SelfTestVS5Plain", filter: migrated),
            "oneWay": Fixture(syncMode: "sync", localPath: listed, filter: migrated),
            "mount": Fixture(syncMode: "mount", localPath: listed, filter: migrated),
            "notMigrated": Fixture(syncMode: "bisync", localPath: listed, filter: "- .DS_Store\n"),
            "noFilter": Fixture(syncMode: "bisync", localPath: listed, filter: nil),
        ]
        func markerPath(_ key: String) -> String { "\(dir)/\(fixtures[key]!.shortId).resync-pending" }
        for fixture in fixtures.values {
            var dict: [String: Any] = ["id": fixture.id.uuidString, "name": "VS5", "localSyncPath": fixture.localPath]
            if let mode = fixture.syncMode { dict["syncMode"] = mode }
            guard let data = try? JSONSerialization.data(withJSONObject: dict),
                  (try? data.write(to: URL(fileURLWithPath: "\(dir)/\(fixture.shortId).profile.json"))) != nil else {
                return report(name, slug, false, "(failed to seed a profile file)")
            }
            if let filter = fixture.filter {
                try? filter.write(toFile: "\(dir)/\(fixture.shortId)-exclude.txt", atomically: true, encoding: .utf8)
            }
            if let marker = fixture.marker {
                try? marker.write(toFile: "\(dir)/\(fixture.shortId).resync-pending", atomically: true, encoding: .utf8)
            }
        }
        let filtersBefore = fixtures.keys.sorted().map { try? String(contentsOfFile: "\(dir)/\(fixtures[$0]!.shortId)-exclude.txt", encoding: .utf8) }

        let outcome = MigrationV7VolumeSystemFolderResyncFromListings.scheduleResyncs(in: dir) { profile, _ in (profile["localSyncPath"] as? String) == listed }
        guard outcome.resyncScheduled.sorted() == ["unpluggedAtV6", "legacyNoMode"].map({ fixtures[$0]!.shortId }).sorted(),
              outcome.failed.isEmpty else {
            return report(name, slug, false, "(unexpected outcome: \(outcome))")
        }
        guard fm.fileExists(atPath: markerPath("unpluggedAtV6")), fm.fileExists(atPath: markerPath("legacyNoMode")),
              (try? String(contentsOfFile: markerPath("pending"), encoding: .utf8)) == "include-edit-token",
              ["notListed", "oneWay", "mount", "notMigrated", "noFilter"].allSatisfy({ !fm.fileExists(atPath: markerPath($0)) }) else {
            return report(name, slug, false, "(a marker was written, kept or replaced for the wrong profile)")
        }
        guard fixtures.keys.sorted().map({ try? String(contentsOfFile: "\(dir)/\(fixtures[$0]!.shortId)-exclude.txt", encoding: .utf8) }) == filtersBefore else {
            return report(name, slug, false, "(v7 edited a filter)")
        }
        let tokenBefore = try? String(contentsOfFile: markerPath("unpluggedAtV6"), encoding: .utf8)
        let second = MigrationV7VolumeSystemFolderResyncFromListings.scheduleResyncs(in: dir) { profile, _ in (profile["localSyncPath"] as? String) == listed }
        guard second == MigrationV7VolumeSystemFolderResyncFromListings.Outcome(),
              (try? String(contentsOfFile: markerPath("unpluggedAtV6"), encoding: .utf8)) == tokenBefore else {
            return report(name, slug, false, "(a second pass changed something)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-VS3 — real rclone: the defaults keep it out of unreadable system folders

    /// A sync folder shaped like an external volume root, with UNREADABLE `.fseventsd`,
    /// `.Spotlight-V100` and `.Trashes`, and no "Sync Only These Folders" entries. With the
    /// default filter the REAL `rclone lsf` lists the user's files and exits 0; with the old
    /// default's file-only `- .fseventsd` it exits non-zero on "permission denied" — the
    /// control that proves the folders really were unreadable (skipped as root).
    private static func testVolumeSystemFoldersRealRclone() -> Bool {
        let name = "AC-VS3", slug = "volume-system-folders-real-rclone"
        guard let rclone = RcloneLocator.resolve() else {
            return report(name, slug, false, "(rclone not found on PATH)")
        }
        let fm = FileManager.default
        let dir = "\(selfTestRoot)/vs3-\(UUID().uuidString)"
        let systemFolders = [".fseventsd", ".Spotlight-V100", ".Trashes"]
        for rel in ["Docs/a.txt"] + systemFolders.map({ "\($0)/inside" }) {
            let full = "\(dir)/\(rel)"
            try? fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? "x".write(toFile: full, atomically: true, encoding: .utf8)
        }
        for folder in systemFolders {
            try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: "\(dir)/\(folder)")
        }
        defer {
            for folder in systemFolders {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(dir)/\(folder)")
            }
        }

        func lsf(filterPath: String) -> (status: Int32, listed: Set<String>)? {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: rclone)
            proc.arguments = ["lsf", "-R", "--files-only", "--filter-from", filterPath, dir]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            guard (try? proc.run()) != nil else { return nil }
            proc.waitUntilExit()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return (proc.terminationStatus, Set(output.split(separator: "\n").map(String.init)))
        }

        let filterPath = "\(dir)-exclude.txt"
        var profile = sampleProfile(name: "VS3")
        profile.syncMode = .sync
        do {
            try SyncSetupService.shared.writeExcludeFilter(for: profile, at: filterPath)
        } catch {
            return report(name, slug, false, "(writeExcludeFilter threw: \(error))")
        }
        guard let fixed = lsf(filterPath: filterPath) else {
            return report(name, slug, false, "(could not run rclone lsf)")
        }
        guard fixed.status == 0, fixed.listed == ["Docs/a.txt"] else {
            return report(name, slug, false, "(default filter: rclone lsf exited \(fixed.status), listed \(fixed.listed))")
        }

        if getuid() != 0 {
            let oldFilterPath = "\(dir)-old-exclude.txt"
            try? "- ._*\n- .DS_Store\n- .fseventsd\n".write(toFile: oldFilterPath, atomically: true, encoding: .utf8)
            guard let old = lsf(filterPath: oldFilterPath), old.status != 0 else {
                return report(name, slug, false, "(control: the old `- .fseventsd` default did not fail — folders not unreadable?)")
            }
        }
        return report(name, slug, true)
    }

    // MARK: - AC-VS4 — "permission denied" on a local path gets the blocked-access handling

    /// rclone's real EACCES line for a root-owned system folder is recognized as a LOCAL
    /// permissions denial inside the sync folder (kept whole by `LogParser`, summarized without
    /// promising privacy settings, excludable), stays `error.type=permission_denied`, and gets
    /// bounded `error.access_denial` / `error.blocked_path.*` attributes, never the path. The
    /// banner offers Open Privacy Settings only for an EPERM denial, and migration v6 is
    /// registered after v5.
    private static func testPermissionDeniedBlockedAccess() -> Bool {
        let name = "AC-VS4", slug = "permission-denied-blocked-access"
        let root = "/Volumes/Some Drive"
        let folder = "\(root)/.Spotlight-V100"
        let message = "failed to open directory \".Spotlight-V100\": open \(folder): permission denied"

        guard let blocked = SyncLogPatterns.blockedAccess(in: message),
              blocked.path == folder, blocked.kind == .filePermissions,
              SyncLogPatterns.isPermissionDenied(message),
              SyncLogPatterns.operationNotPermittedPath(in: message) == nil,
              SyncLogPatterns.macOSBlockedPath(in: message, localSyncPath: root) == folder,
              SyncLogPatterns.macOSBlockedPath(in: message, localSyncPath: "/Volumes/Other") == nil,
              SyncLogPatterns.macOSBlockedAccessSummary(for: message, localSyncPath: root)
                == "SyncTray doesn't have permission to access “.Spotlight-V100”.",
              SyncExcludeFilter.excludePattern(forBlockedPath: folder, localSyncPath: root, isDirectory: true)
                == "/.Spotlight-V100/" else {
            return report(name, slug, false, "(the EACCES line was not recognized as a local permissions denial)")
        }
        let eperm = "failed to open directory \"P.photoslibrary\": open \(root)/P.photoslibrary: operation not permitted"
        guard SyncLogPatterns.blockedAccess(in: eperm)?.kind == .macOSPrivacy,
              SyncLogPatterns.macOSBlockedAccessSummary(for: eperm, localSyncPath: root)
                == "macOS blocked access to “P.photoslibrary”." else {
            return report(name, slug, false, "(the EPERM case changed)")
        }

        // LogParser keeps a deep EACCES path whole.
        let deepFolder = root + "/" + String(repeating: "A Very Long Folder Name/", count: 10) + "Locked"
        let deepMessage = "failed to open directory \"Locked\": open \(deepFolder): permission denied"
        let dict: [String: Any] = ["level": "error", "msg": deepMessage, "source": "local/local.go:689",
                                   "time": "2026-10-19T07:12:38.48317+02:00"]
        guard let lineData = try? JSONSerialization.data(withJSONObject: dict),
              let event = LogParser().parse(line: String(decoding: lineData, as: UTF8.self)),
              case .errorMessage(let kept) = event.type,
              SyncLogPatterns.macOSBlockedPath(in: kept, localSyncPath: root) == deepFolder else {
            return report(name, slug, false, "(LogParser cut the path off a long permissions denial)")
        }

        // Telemetry: the bucket is unchanged; the attributes are bounded and carry no path.
        guard TelemetryService.categorizeError(message) == "permission_denied",
              TelemetryService.categorizeError(eperm) == "permission_denied" else {
            return report(name, slug, false, "(error.type changed for a permission error)")
        }
        let attrs = TelemetryService.accessDenialAttributes(for: message, localSyncPath: root)
        guard attrs["error.access_denial"] == .string("permission_denied"),
              attrs["error.blocked_path.kind"] == .string("volume_system_folder"),
              attrs["error.blocked_path.in_sync_folder"] == .bool(true),
              TelemetryService.accessDenialAttributes(for: eperm, localSyncPath: root)["error.access_denial"]
                == .string("operation_not_permitted"),
              TelemetryService.accessDenialAttributes(for: eperm, localSyncPath: root)["error.blocked_path.kind"]
                == .string("photos_library"),
              TelemetryService.accessDenialAttributes(for: message, localSyncPath: "/Users/me/Elsewhere")["error.blocked_path.in_sync_folder"]
                == .bool(false),
              TelemetryService.accessDenialAttributes(for: "Failed to copy: permission denied", localSyncPath: root)
                == ["error.access_denial": .string("permission_denied")],
              TelemetryService.accessDenialAttributes(for: "something unexpected happened", localSyncPath: root).isEmpty,
              TelemetryService.accessDenialAttributes(for: nil, localSyncPath: root).isEmpty else {
            return report(name, slug, false, "(wrong access-denial attributes)")
        }
        let allValues = (attrs.values.map { "\($0)" }).joined(separator: " ")
        guard !allValues.contains("/Volumes"), !allValues.contains("Some Drive") else {
            return report(name, slug, false, "(an access-denial attribute carried the path)")
        }

        // Source pins.
        guard let viewSource = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let migrationSource = readSourceFile("Services/MigrationRunner.swift"),
              let managerSource = readSourceFile("Services/SyncManager.swift") else {
            return report(name, slug, false, "(could not read source files)")
        }
        guard let actions = extractFunctionBody(startingAt: "private func macOSBlockedAccessActions(", in: viewSource),
              let gate = actions.range(of: "if kind == .macOSPrivacy {"),
              let privacy = actions.range(of: "handleErrorAction(.openPrivacySettings)"),
              gate.upperBound <= privacy.lowerBound else {
            return report(name, slug, false, "(Open Privacy Settings is offered for a permissions denial)")
        }
        guard migrationSource.contains("MigrationV5PhotosLibraryExclude(),\n        MigrationV6VolumeSystemFoldersExclude(),") else {
            return report(name, slug, false, "(migration v6 is not registered after v5)")
        }
        guard managerSource.contains("errorMessage: profileErrors[profileId] ?? message,\n                localSyncPath: profile?.localSyncPath"),
              managerSource.contains("errorMessage: message,\n                localSyncPath: profile?.localSyncPath") else {
            return report(name, slug, false, "(telemetry is not given the profile's local folder)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-TS1 — telemetry lock state tells a verified run from a reused PID

    /// `SyncRunLock.lockState` maps every holder to its bounded `sync.lock_state` label, and
    /// only a live PID that `SyncAbort.isProfileProcess` recognises as this profile's run is
    /// `live_verified` — a PID reused by another profile's script is `live_unverified`, the
    /// stuck-lock signature `kill(pid, 0)` alone can't see. `isProfileProcess` accepts the
    /// script by its config path and an rclone by its local folder (raw or `~`-expanded,
    /// whatever its parent), and nothing without a command line.
    private static func testTelemetryLockState() -> Bool {
        let name = "AC-TS1", slug = "telemetry-lock-state"
        let appPID: Int32 = 500
        let alivePIDs: Set<Int32> = [500, 700, 701, 900, 950]
        let isAlive: (Int32) -> Bool = { alivePIDs.contains($0) }
        let configPath = "/Users/me/.config/synctray/profiles/c6169dcc.json"
        let otherConfigPath = "/Users/me/.config/synctray/profiles/0badf00d.json"
        let localSyncPath = "/Users/me/Sync"
        let bash700 = SyncAbort.ProcessEntry(pid: 700, ppid: 1, name: "/bin/bash")
        let rclone701 = SyncAbort.ProcessEntry(pid: 701, ppid: 700, name: "/opt/homebrew/bin/rclone")
        let bash900 = SyncAbort.ProcessEntry(pid: 900, ppid: 1, name: "/bin/bash")
        let table: [Int32: SyncAbort.ProcessEntry] = [700: bash700, 701: rclone701, 900: bash900]
        let arguments: [Int32: String] = [
            700: "/bin/bash /Users/me/.local/bin/synctray-sync.sh \(configPath)",
            701: "/opt/homebrew/bin/rclone bisync remote:Sync \(localSyncPath) --verbose --use-json-log",
            // The lock's PID was reused by ANOTHER profile's sync script.
            900: "/bin/bash /Users/me/.local/bin/synctray-sync.sh \(otherConfigPath)",
        ]
        let identify: (Int32) -> Bool = { pid in
            guard let entry = table[pid] else { return false }
            return SyncAbort.isProfileProcess(
                entry, arguments: arguments[pid], configPath: configPath, localSyncPath: localSyncPath)
        }
        func state(_ holder: SyncRunLock.Holder) -> String {
            SyncRunLock.lockState(holder: holder, appPID: appPID, isAlive: isAlive, identify: identify)
        }
        let cases: [(SyncRunLock.Holder, String)] = [
            (SyncRunLock.Holder.none, "none"),
            (SyncRunLock.parseHolder(nil), "none"),
            (SyncRunLock.parseHolder("  \n"), "none"),
            (SyncRunLock.Holder.pending, "pending"),
            (SyncRunLock.parseHolder("pending"), "pending"),
            (SyncRunLock.Holder.unreadable, "unreadable"),
            (SyncRunLock.parseHolder("not a pid"), "unreadable"),
            (SyncRunLock.Holder.pid(0), "unreadable"),
            (SyncRunLock.Holder.pid(4242), "stale"),
            (SyncRunLock.Holder.pid(500), "live_app"),
            (SyncRunLock.Holder.pid(700), "live_verified"),
            (SyncRunLock.parseHolder(#"{"Session":"x","PID":"701"}"#), "live_verified"),
            (SyncRunLock.Holder.pid(900), "live_unverified"),
            // Alive, but not in the process table (or ps failed): never verified.
            (SyncRunLock.Holder.pid(950), "live_unverified"),
        ]
        for (holder, expected) in cases {
            let got = state(holder)
            guard got == expected else {
                return report(name, slug, false, "(lockState(\(holder)) = \(got), expected \(expected))")
            }
        }
        // `identify` decides only between the two live labels: never for the app's own
        // placeholder, never for a dead PID.
        let alwaysYes: (Int32) -> Bool = { _ in true }
        guard SyncRunLock.lockState(holder: .pid(500), appPID: appPID, isAlive: isAlive, identify: alwaysYes) == "live_app",
              SyncRunLock.lockState(holder: .pid(4242), appPID: appPID, isAlive: isAlive, identify: alwaysYes) == "stale" else {
            return report(name, slug, false, "(identify overrode live_app or stale)")
        }

        // isProfileProcess positives.
        let scriptEntry = SyncAbort.ProcessEntry(pid: 710, ppid: 1, name: "/Users/me/.local/bin/synctray-sync.sh")
        let tildeLocal = "~/SelfTestTS1Sync"
        let expandedLocal = (tildeLocal as NSString).expandingTildeInPath
        guard SyncAbort.isProfileProcess(bash700, arguments: arguments[700], configPath: configPath, localSyncPath: localSyncPath),
              SyncAbort.isProfileProcess(scriptEntry, arguments: "synctray-sync.sh \(configPath)",
                                         configPath: configPath, localSyncPath: localSyncPath),
              SyncAbort.isProfileProcess(rclone701, arguments: arguments[701], configPath: configPath, localSyncPath: localSyncPath),
              SyncAbort.isProfileProcess(rclone701, arguments: "rclone sync \(expandedLocal) remote:x",
                                         configPath: configPath, localSyncPath: tildeLocal),
              SyncAbort.isProfileProcess(rclone701, arguments: "rclone sync \(tildeLocal) remote:x",
                                         configPath: configPath, localSyncPath: tildeLocal),
              SyncAbort.isProfileProcess(rclone701, arguments: arguments[701], configPath: configPath,
                                         localSyncPath: localSyncPath + "/") else {
            return report(name, slug, false, "(isProfileProcess rejected one of this profile's run processes)")
        }
        // Unlike isRunRoot, a script run's rclone (parent = bash, not the app) still qualifies.
        guard !SyncAbort.isRunRoot(rclone701, arguments: arguments[701], appPID: appPID,
                                   configPath: configPath, localSyncPath: localSyncPath) else {
            return report(name, slug, false, "(fixture assumption broken: isRunRoot accepted a non-app-child rclone)")
        }

        // isProfileProcess negatives.
        let zsh = SyncAbort.ProcessEntry(pid: 720, ppid: 1, name: "/bin/zsh")
        guard !SyncAbort.isProfileProcess(bash900, arguments: arguments[900], configPath: configPath, localSyncPath: localSyncPath),
              !SyncAbort.isProfileProcess(zsh, arguments: "zsh -c synctray-sync.sh \(configPath)",
                                          configPath: configPath, localSyncPath: localSyncPath),
              !SyncAbort.isProfileProcess(rclone701, arguments: "rclone bisync remote:Other /Users/me/Other --verbose",
                                          configPath: configPath, localSyncPath: localSyncPath),
              !SyncAbort.isProfileProcess(rclone701, arguments: "rclone bisync remote:Sync2 /Users/me/Sync2 --verbose",
                                          configPath: configPath, localSyncPath: localSyncPath),
              !SyncAbort.isProfileProcess(rclone701, arguments: nil, configPath: configPath, localSyncPath: localSyncPath),
              !SyncAbort.isProfileProcess(bash700, arguments: nil, configPath: configPath, localSyncPath: localSyncPath),
              !SyncAbort.isProfileProcess(rclone701, arguments: arguments[701], configPath: configPath, localSyncPath: "") else {
            return report(name, slug, false, "(isProfileProcess accepted a process that is not this profile's run)")
        }

        // The folder must be a whole argument: another profile's rclone syncing a folder INSIDE
        // this one, or — for a profile syncing the home folder — any SyncTray rclone, whose
        // `--filter-from ~/.config/synctray/profiles/…` starts with the home path, is not ours.
        let homeProfileFolder = "/Users/me"
        let otherProfileRclone = "rclone bisync /Users/me/Pictures gdrive:Pictures --filter-from /Users/me/.config/synctray/profiles/abcd1234-exclude.txt"
        guard !SyncAbort.isProfileProcess(rclone701, arguments: "rclone bisync remote:Photos /Users/me/Sync/Photos --verbose",
                                          configPath: configPath, localSyncPath: localSyncPath),
              !SyncAbort.isProfileProcess(rclone701, arguments: otherProfileRclone,
                                          configPath: configPath, localSyncPath: homeProfileFolder) else {
            return report(name, slug, false, "(isProfileProcess accepted an rclone for a folder inside or under this profile's)")
        }
        guard SyncAbort.isProfileProcess(rclone701, arguments: "rclone bisync gdrive:Home /Users/me --verbose --filter-from /Users/me/.config/synctray/profiles/c6169dcc-exclude.txt",
                                         configPath: configPath, localSyncPath: homeProfileFolder),
              SyncAbort.isProfileProcess(rclone701, arguments: "rclone sync /Users/me/ gdrive:Home",
                                         configPath: configPath, localSyncPath: homeProfileFolder) else {
            return report(name, slug, false, "(isProfileProcess rejected an rclone whose argument is exactly this profile's home folder)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-TS2 — error categories: the new buckets, the old ones unchanged, and error.operation

    private static func testTelemetryErrorCategories() -> Bool {
        let name = "AC-TS2", slug = "telemetry-error-categories"
        let photosDenial = "failed to open directory \"Photos Library.photoslibrary\": open /Users/someone/Pictures/Photos Library.photoslibrary: operation not permitted"
        let checks: [(String?, String)] = [
            // New buckets, from real rclone / Google Drive / Go runtime wording.
            ("Failed to copy: googleapi: Error 403: User Rate Limit Exceeded. Rate of requests for user exceed configured project quota., userRateLimitExceeded", "rate_limited"),
            ("googleapi: Error 403: Quota exceeded for quota metric 'Queries' and limit 'Queries per minute per user', rateLimitExceeded", "rate_limited"),
            ("HTTP error 429 (429 Too Many Requests) returned body: \"slow down\"", "rate_limited"),
            ("Failed to copy: googleapi: Error 403: The user's Drive storage quota has been exceeded., storageQuotaExceeded", "quota_exceeded"),
            ("Failed to copy: 507 Insufficient Storage", "quota_exceeded"),
            ("Failed to copy: write /Users/me/Sync/big.mov: no space left on device", "disk_full"),
            ("Failed to create file system for \"gdrive:\": couldn't fetch token: invalid_grant: maybe token expired? - try refreshing with \"rclone config reconnect gdrive:\"", "auth_failed"),
            ("oauth2: cannot fetch token: 400 Bad Request", "auth_failed"),
            ("Failed to copy: HTTP 401 Unauthorized", "auth_failed"),
            ("Failed to create file system for \"gdrive:\": didn't find section in config file", "remote_not_configured"),
            ("Get \"https://nas.local:5006/\": tls: failed to verify certificate: x509: certificate signed by unknown authority", "tls_certificate"),
            ("Failed to copy: open /Users/me/Sync/aaaaaaaa: file name too long", "name_too_long"),
            ("Failed to copy: invalidRequest: The provided name contains invalid characters", "invalid_name"),
            ("Failed to copy: corrupted on transfer: md5 hash differ \"0cc1\" vs \"9f2e\"", "checksum_mismatch"),
            ("Failed to copy: corrupted on transfer: sizes differ 1024 vs 2048", "checksum_mismatch"),
            ("Failed to copy: can't copy - source file is being updated (size changed from 1024 to 2048)", "file_changed_during_transfer"),
            ("Failed to copy: open /Users/me/Sync/library.sqlite: resource busy", "file_busy"),
            ("Duplicate object found in source - ignoring", "duplicate_object"),
            ("Duplicate directory found in destination - ignoring", "duplicate_object"),
            ("Failed to rmdir: remove /Users/me/Sync/old: directory not empty", "directory_not_empty"),
            // bisync's --max-delete safety abort, as `--use-json-log` puts it in `msg` (rclone logs
            // "Safety abort" as the object), its rename-aware variant and the run's closing notice.
            ("too many deletes (>50%, 12 of 20) on Path1 \"sftp:Obsidian/.obsidian\". Run with --force if desired.", "too_many_deletes"),
            ("too many deletes (>50%, 12 of 20 after excluding 2 tracked renames) on Path2 \"/Users/me/Sync\". Run with --force if desired.", "too_many_deletes"),
            ("Failed to bisync: too many deletes", "too_many_deletes"),
            // Ahead of the critical and transient checks: a quoted path with their words, or a
            // "Safety abort:" prefix, doesn't move it to out_of_sync / critical / transient.
            ("too many deletes (>50%, 3 of 4) on Path1 \"nas:critical/resync-notes\". Run with --force if desired.", "too_many_deletes"),
            ("Safety abort: too many deletes (>50%, 3 of 4) on Path2 \"/Users/me/Sync\". Run with --force if desired.", "too_many_deletes"),
            // More network / timeout phrasings.
            ("Failed to copy: Post \"https://www.googleapis.com/upload\": dial tcp: lookup www.googleapis.com: no such host", "network"),
            ("Failed to copy: read tcp 10.0.0.2:52311->142.250.0.1:443: read: connection reset by peer", "network"),
            ("Failed to copy: write tcp 10.0.0.2:52311->10.0.0.5:445: write: broken pipe", "network"),
            ("Failed to copy: Get \"https://www.googleapis.com/drive/v3/files\": context deadline exceeded (Client.Timeout exceeded while awaiting headers)", "timeout"),
            // Moved by this PR: a bare "no such host" was file_not_found (via "no such").
            ("no such host", "network"),
            // A token refresh that timed out is a timeout, not an auth failure ("oauth2:" /
            // "failed to refresh token" must not win over the timeout wording).
            ("oauth2: cannot fetch token: Post \"https://oauth2.googleapis.com/token\": dial tcp 1.2.3.4:443: i/o timeout", "timeout"),
            ("oauth2: cannot fetch token: Post \"https://oauth2.googleapis.com/token\": net/http: TLS handshake timeout", "timeout"),
            ("failed to refresh token: Post \"https://api.proton.me/auth/refresh\": dial tcp 1.2.3.4:443: connect: operation timed out", "timeout"),
            // Go's JSON decoder on an HTML reply (e.g. a captive portal or proxy) is not a bad
            // file name.
            ("failed to get StartPageToken: invalid character '<' looking for beginning of value", "other"),
            // A file merely named x509 is not a TLS error.
            ("open /Users/me/Sync/certs/x509.pem: no such file or directory", "file_not_found"),
            // A path segment named tls or x509 is not a TLS error either ("/" precedes it, not a space)…
            ("open /Users/me/Sync/certs/tls: permission denied", "permission_denied"),
            ("open /Users/me/Sync/certs/x509: no such file or directory", "file_not_found"),
            ("open /Users/me/Sync/x/oauth2: permission denied", "permission_denied"),
            ("open /Users/me/Sync/Duplicate Files/a.jpg: permission denied", "permission_denied"),
            ("open /Users/me/Sync/Bad Certificate.pdf: permission denied", "permission_denied"),
            // Nor is a file whose name merely contains an HTTP status phrase.
            ("open /Users/me/Sync/Unauthorized.pdf: permission denied", "permission_denied"),
            ("open /Users/me/Sync/rate limit notes.txt: no such file or directory", "file_not_found"),
            // …while Go's prefixes still match mid-message and at the very start of the message.
            ("tls: first record does not look like a TLS handshake", "tls_certificate"),
            ("x509: certificate is valid for nas.local, not nas.example.com", "tls_certificate"),
            ("remote error: tls: bad certificate", "tls_certificate"),
            // Unchanged buckets.
            (photosDenial, "permission_denied"),
            ("Failed to sync with 2 errors: last error was: not deleting files as there were IO errors", "io_errors_blocked_deletes"),
            ("file not found", "file_not_found"),
            ("Failed to copy: permission denied", "permission_denied"),
            // A file name that merely mentions a certificate is not a TLS error.
            ("open /Users/me/Sync/Birth Certificate.pdf: permission denied", "permission_denied"),
            ("dial tcp 10.0.0.5:445: i/o timeout", "timeout"),
            ("network error", "network"),
            ("Bisync critical error: out of sync - must run --resync", "out_of_sync"),
            // rclone mount's mount-point error stays critical; only Go's ENOTEMPTY is split out.
            ("Fatal error: Directory is not empty: /Users/me/Mount If you want to mount it anyway use: --allow-non-empty option", "critical"),
            ("something unexpected happened", "other"),
            (nil, "unknown"),
        ]
        for (input, expected) in checks {
            let got = TelemetryService.categorizeError(input)
            guard got == expected else {
                return report(name, slug, false, "(categorizeError(\(input.debugDescription)) = \(got), expected \(expected))")
            }
        }
        // Every specific bucket is reachable by the table above.
        let covered = Set(checks.map { $0.1 })
        for bucket in TelemetryService.specificErrorBuckets.map({ $0.bucket }) where !covered.contains(bucket) {
            return report(name, slug, false, "(no case covers the \(bucket) bucket)")
        }

        let operations: [(String?, String)] = [
            ("Failed to copy: corrupted on transfer: sizes differ 1024 vs 2048", "copy"),
            ("Failed to copy: mkdir /Users/me/Sync/new: operation not permitted", "copy"),
            ("Couldn't delete: remove /Users/me/Sync/old.txt: permission denied", "delete"),
            ("Failed to move: object not found", "move"),
            ("Failed to rename: duplicate file", "move"),
            ("error listing: directory not found", "list"),
            ("failed to list directory: context deadline exceeded", "list"),
            ("mkdir /Users/me/Sync/new: operation not permitted", "mkdir"),
            ("failed to make directory: permission denied", "mkdir"),
            ("can't copy - source file is being updated", "copy"),
            ("Couldn't move: rename /Users/me/Sync/a.txt /Users/me/Sync/b.txt: permission denied", "move"),
            ("error reading source directory: open /Users/me/Sync/Delete Me: permission denied", "list"),
            ("error reading source root directory: directory not found", "list"),
            ("error reading destination directory: googleapi: Error 403: rateLimitExceeded", "list"),
            ("Failed to rmdir: remove /Users/me/Sync/old: directory not empty", "delete"),
            ("failed to rmdirs: directory not found", "delete"),
            ("Failed to Rmdir: directory not empty", "delete"),
            ("open /Users/me/Sync/rmdir.sh: permission denied", "other"),
            ("Failed to rmdir: remove /Users/me/Sync/mkdir-old: directory not empty", "delete"),
            ("open /Users/me/Sync/mkdir.sh: permission denied", "other"),
            ("RenameDir mkdir: permission denied", "mkdir"),
            ("mkdir metadata: failed make directory: permission denied", "mkdir"),
            // bisync's safety abort runs no operation: neither its "deletes" nor an operation
            // word in the path it quotes makes it a failed delete (or copy).
            ("too many deletes (>50%, 12 of 20) on Path1 \"sftp:Obsidian/.obsidian\". Run with --force if desired.", "other"),
            ("Failed to bisync: too many deletes", "other"),
            ("too many deletes (>50%, 3 of 4) on Path1 \"nas:To Delete/copy\". Run with --force if desired.", "other"),
            ("something unexpected happened", "other"),
            (nil, "other"),
        ]
        for (input, expected) in operations {
            let got = TelemetryService.categorizeErrorOperation(input)
            guard got == expected else {
                return report(name, slug, false, "(categorizeErrorOperation(\(input.debugDescription)) = \(got), expected \(expected))")
            }
        }

        // The shared predicate behind the bucket and the banner's Force Sync offer: only the
        // safety abort, in any case — not a failed delete, nor rclone's IO-error delete notice.
        let tooManyDeletes: [(String, Bool)] = [
            ("too many deletes (>50%, 12 of 20) on Path1 \"sftp:Obsidian/.obsidian\". Run with --force if desired.", true),
            ("Failed to bisync: too many deletes", true),
            ("Failed to bisync: Too Many Deletes", true),
            ("Couldn't delete: remove /Users/me/Sync/old.txt: permission denied", false),
            ("Failed to sync with 2 errors: last error was: not deleting files as there were IO errors", false),
            ("Bisync critical error: out of sync - must run --resync", false),
        ]
        for (input, expected) in tooManyDeletes where SyncLogPatterns.isTooManyDeletesError(input) != expected {
            return report(name, slug, false, "(isTooManyDeletesError(\(input.debugDescription)) != \(expected))")
        }

        // The banner checks the safety abort first too, so a quoted path holding "not empty",
        // "--resync" or "out of sync" still offers Force Sync — the action that matches the
        // `too_many_deletes` telemetry reports. `detectErrorAction` is a private view method,
        // so this pins its order in the source: the function's first `if` is the abort check,
        // which catches a branch added above it whether it matches a substring or a
        // `SyncLogPatterns` predicate.
        guard let viewSource = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let detectFn = extractFunctionBody(startingAt: "private func detectErrorAction(from error: String)", in: viewSource) else {
            return report(name, slug, false, "(could not read detectErrorAction)")
        }
        let firstIf = detectFn.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("if ") }
        guard firstIf == "if SyncLogPatterns.isTooManyDeletesError(error) {",
              detectFn.components(separatedBy: "isTooManyDeletesError(").count == 2 else {
            return report(name, slug, false, "(detectErrorAction no longer checks the too-many-deletes abort first)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-TS9 — a failed mount gets an error.type: mount-only buckets first, then the sync buckets

    private static func testMountErrorCategories() -> Bool {
        let name = "AC-TS9", slug = "mount-error-categories"
        let notEmpty = "Fatal error: Directory is not empty: /Users/me/Mount If you want to mount it anyway use: --allow-non-empty option"
        let homebrew = "Fatal error: failed to mount FUSE fs: mount not supported on MacOS when rclone is installed via Homebrew. "
            + "Please install the rclone binaries available at https://rclone.org/downloads/ instead if you want to use the rclone mount command"
        let noMacFUSE = "Fatal error: failed to mount FUSE fs: fuse: macFUSE not installed"
        // The message a failed mount is classified from comes back through `lastErrorInLog`, which
        // rewrites these three for display; both forms must land in the same bucket.
        for raw in [notEmpty, homebrew, noMacFUSE] where SyncLogPatterns.cleanErrorMessage(raw) == raw {
            return report(name, slug, false, "(cleanErrorMessage no longer rewrites \(raw.debugDescription); revisit mountErrorBuckets)")
        }
        let checks: [(String?, String)] = [
            // Mount-only buckets, in rclone's and the script's own wording…
            (notEmpty, "mount_point_not_empty"),
            (homebrew, "mount_backend_unavailable"),
            (noMacFUSE, "mount_backend_unavailable"),
            ("Fatal error: failed to mount NFS: exec: \"mount\": executable file not found in $PATH", "mount_backend_unavailable"),
            ("2026-11-12 03:38:00 - Error: VFS cache directory not writable: /Volumes/Cache/rclone - refusing to mount uncached", "cache_dir_unwritable"),
            ("Failed to start remote control: start server failed: listen tcp 127.0.0.1:5572: bind: address already in use", "rc_port_in_use"),
            // …and as cleanErrorMessage rewrites them.
            (SyncLogPatterns.cleanErrorMessage(notEmpty), "mount_point_not_empty"),
            (SyncLogPatterns.cleanErrorMessage(homebrew), "mount_backend_unavailable"),
            (SyncLogPatterns.cleanErrorMessage(noMacFUSE), "mount_backend_unavailable"),
            // rclone's generic mount wording is `critical` to categorizeError; a named cause inside
            // it wins, and the rest is mount_failed.
            ("Fatal error: failed to mount NFS: dial tcp 10.0.0.5:445: i/o timeout", "timeout"),
            ("Fatal error: failed to mount FUSE fs: couldn't fetch token: invalid_grant", "auth_failed"),
            ("Fatal error: failed to mount NFS: unexpected response from the server", "mount_failed"),
            // Everything else is bucketed exactly like a sync error.
            ("Failed to create file system for \"truenas:\": didn't find section in config file", "remote_not_configured"),
            ("Failed to create file system for \"nas:\": dial tcp: lookup nas.local: no such host", "network"),
            ("Failed to create file system for \"nas:\": tls: failed to verify certificate: x509: certificate has expired", "tls_certificate"),
            // A failed detach (SetupError.unmountFailed) reads "Failed to unmount", not "failed to mount".
            ("Failed to unmount: something unexpected happened", "other"),
            ("something unexpected happened", "other"),
            (nil, "unknown"),
        ]
        for (input, expected) in checks {
            let got = TelemetryService.categorizeMountFailure(input)
            guard got == expected else {
                return report(name, slug, false, "(categorizeMountFailure(\(input.debugDescription)) = \(got), expected \(expected))")
            }
        }
        let covered = Set(checks.map { $0.1 })
        for bucket in TelemetryService.mountErrorBuckets.map({ $0.bucket }) where !covered.contains(bucket) {
            return report(name, slug, false, "(no case covers the \(bucket) mount bucket)")
        }
        // Outside rclone's mount wording, a mount and a sync with the same error share a bucket.
        let syncParity: [String?] = [
            "Failed to copy: googleapi: Error 403: User Rate Limit Exceeded., userRateLimitExceeded",
            "Failed to copy: 507 Insufficient Storage",
            "oauth2: cannot fetch token: 400 Bad Request",
            "dial tcp 10.0.0.5:445: i/o timeout",
            "Failed to copy: permission denied",
            "context canceled",
            "file not found",
        ]
        for input in syncParity where TelemetryService.categorizeMountFailure(input) != TelemetryService.categorizeError(input) {
            return report(name, slug, false, "(categorizeMountFailure(\(input.debugDescription)) differs from categorizeError)")
        }

        // The attributes: bounded, exactly these keys, never the message.
        let message = "Failed to create file system for \"truenas:\": didn't find section in config file"
        let attrs = TelemetryService.mountFailureAttributes(failureStage: .agentExited, errorMessage: message)
        guard attrs == ["error.type": .string("remote_not_configured"), "mount.failure_stage": .string("agent_exited")],
              TelemetryService.mountFailureAttributes(failureStage: nil, errorMessage: nil) == ["error.type": .string("unknown")],
              TelemetryService.mountFailureAttributes(failureStage: .detach, errorMessage: nil)
                == ["error.type": .string("unknown"), "mount.failure_stage": .string("detach")] else {
            return report(name, slug, false, "(wrong mount failure attributes)")
        }
        let preflight = "2026-11-12 03:38:00 - Error: VFS cache directory not writable: /Volumes/Cache/rclone - refusing to mount uncached"
        let allValues = (TelemetryService.mountFailureAttributes(failureStage: .agentExited, errorMessage: preflight).values
            .map { "\($0)" } + attrs.values.map { "\($0)" }).joined(separator: " ")
        guard !allValues.contains("truenas"), !allValues.contains("/Volumes") else {
            return report(name, slug, false, "(a mount failure attribute carried the message)")
        }
        // Dashboards and check rules filter on these exact values.
        guard TelemetryService.MountFailureStage.allCases.map(\.rawValue)
                == ["agent_start", "agent_exited", "attach_timeout", "detach"] else {
            return report(name, slug, false, "(mount.failure_stage values changed)")
        }
        return report(name, slug, true)
    }

    private static func testBoundedLogReads() -> Bool {
        let name = "AC-LM1", slug = "bounded-log-file-reads"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("profile.log")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            var readBytes = 0
            var largestRead = 0
            let record: (UInt64, Int) -> Void = { _, count in
                readBytes += count
                largestRead = max(largestRead, count)
            }

            let start = "2026-12-02 12:00:00 - Starting bisync"
            let failure = "2026-12-02 12:00:01 - Bisync failed with exit code 1"
            let success = "2026-12-02 12:00:02 - Bisync completed successfully"
            let error = #"{"level":"error","msg":"Fixture error"}"#
            let interrupted = #"{"level":"notice","msg":"interrupted"}"#
            let critical = #"{"level":"error","msg":"must run --resync"}"#
            let other = #"{"level":"error","msg":"Different error"}"#
            let mount = "2026-12-02 12:00:03 - Starting mount"
            let preflight = "Error: VFS cache directory not writable: /Volumes/Cache - refusing to mount uncached"
            let ordinaryFixtures: [([String], Bool)] = [
                ([start, error, failure, success], false),
                ([], false),
                ([start, error], false),
                ([start, error, failure], false),
                ([error, failure], false),
                ([start, interrupted, failure], false),
                ([start, critical, error, error, failure], false),
                ([start, critical, other, error, failure], false),
                ([mount, critical, failure, mount], true),
                ([mount, preflight], true),
            ]
            for (lines, isMount) in ordinaryFixtures {
                let content = lines.joined(separator: "\r\n")
                try Data(content.utf8).write(to: file)
                let expected = SyncManager.lastErrorInLog(content, mountRun: isMount)
                guard SyncManager.readLastError(fromLogAt: file.path, mountRun: isMount, recordRead: record) == expected else {
                    return report(name, slug, false, "(file and string readers disagree: \(lines))")
                }
            }
            guard SyncManager.readLastError(fromLogAt: directory.path) == nil,
                  SyncManager.readLastError(fromLogAt: directory.appendingPathComponent("missing").path) == nil else {
                return report(name, slug, false, "(unreadable and missing paths)")
            }

            let padding = String(repeating: String(repeating: "x", count: 4095) + "\n", count: 4352)
            try Data((padding + start + "\n" + error + "\n" + padding + failure).utf8).write(to: file)
            readBytes = 0
            guard SyncManager.readLastError(fromLogAt: file.path, recordRead: record) == "Fixture error",
                  readBytes > 16 * 1024 * 1024, readBytes < 18 * 1024 * 1024 else {
                return report(name, slug, false, "(lookup must cross 16 MiB and stop at the start marker)")
            }
            try Data(padding.utf8).write(to: file)
            readBytes = 0
            guard SyncManager.readLastError(fromLogAt: file.path, recordRead: record) == nil,
                  readBytes == padding.utf8.count, largestRead <= LogFileReader.chunkSize else {
                return report(name, slug, false, "(no-marker lookup or read bound)")
            }

            let numbered = (1...120).map { "row \($0)" }
            try Data((numbered.joined(separator: "\n") + "\nunfinished").utf8).write(to: file)
            var reader = try LogFileReader(path: file.path, recordRead: record)
            var snapshot = try reader.snapshot()
            var preview = try reader.preview(at: snapshot)
            guard preview.lines == Array(numbered.suffix(100)), preview.cursor == snapshot.size - 10 else {
                return report(name, slug, false, "(preview row order and unfinished suffix)")
            }

            let row = String(repeating: "x", count: 32767) + "\n"
            let boundedRows = String(repeating: row, count: 31) + String(repeating: "y", count: 32766) + "\n"
            let prefix = String(repeating: "old\n", count: 120)
            for (boundary, expectedCount) in [("\n", 32), ("x", 31)] {
                try Data((prefix + boundary + boundedRows).utf8).write(to: file, options: .atomic)
                reader = try LogFileReader(path: file.path, recordRead: record)
                snapshot = try reader.snapshot()
                readBytes = 0
                preview = try reader.preview(at: snapshot)
                guard preview.lines.count == expectedCount, preview.cursor == snapshot.size,
                      readBytes == LogFileReader.recordLimit else {
                    return report(name, slug, false, "(bounded preview with boundary byte \(boundary.debugDescription))")
                }
            }

            let partial = #"{"level":"info","object":"café.txt","msg":"Copied (new)"}"#
            let deletion = #"{"level":"info","object":"雪.txt","msg":"Deleted"}"#
            for split in 0...partial.utf8.count {
                let first = Data(partial.utf8.prefix(split))
                try first.write(to: file, options: .atomic)
                reader = try LogFileReader(path: file.path)
                preview = try reader.preview(at: reader.snapshot())
                guard preview.lines.isEmpty, preview.cursor == 0, !preview.skipsFragment else {
                    return report(name, slug, false, "(short no-LF preview)")
                }
                let writer = try FileHandle(forWritingTo: file)
                try writer.seekToEnd()
                try writer.write(contentsOf: Data(partial.utf8.dropFirst(split)) + Data(("\r\n" + deletion).utf8))
                try writer.close()
                var framer = reader.makeFramer(skipsFragment: preview.skipsFragment)
                var emitted: [String] = []
                if split > 0 { framer.consume(try reader.read(at: preview.cursor, count: split)) { emitted.append($0) } }
                let appended = Int(try reader.snapshot().size) - split
                framer.consume(try reader.read(at: UInt64(split), count: appended)) { emitted.append($0) }
                guard emitted == [partial + "\r"], framer.take() == deletion, framer.take() == "" else {
                    return report(name, slug, false, "(UTF-8 split, CRLF, or terminal suffix at byte \(split))")
                }
            }

            let cap = LogFileReader.recordLimit
            var boundaryBytes = Data(repeating: 120, count: cap)
            boundaryBytes.append(10)
            boundaryBytes.append(Data(repeating: 120, count: cap + 1))
            boundaryBytes.append(contentsOf: [10, 255, 10, 10])
            boundaryBytes.append(Data((partial + "\n" + deletion + "\n").utf8))
            try boundaryBytes.write(to: file, options: .atomic)
            var droppedRecords = 0
            reader = try LogFileReader(path: file.path, onRecordDropped: { droppedRecords += 1 })
            var framer = reader.makeFramer(skipsFragment: false)
            var emitted: [String] = []
            for offset in stride(from: 0, to: boundaryBytes.count, by: LogFileReader.chunkSize) {
                framer.consume(try reader.read(at: UInt64(offset), count: min(LogFileReader.chunkSize, boundaryBytes.count - offset))) {
                    if !$0.isEmpty { emitted.append($0) }
                }
            }
            guard emitted.map({ $0.utf8.count }) == [cap, partial.utf8.count, deletion.utf8.count],
                  Array(emitted.dropFirst()) == [partial, deletion] else {
                return report(name, slug, false, "(exact-cap, malformed, and oversized recovery)")
            }
            guard droppedRecords == 2 else {
                return report(name, slug, false, "(each oversized and malformed record must report a drop)")
            }
            return report(name, slug, true)
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testDetailLogMonitor() -> Bool {
        let name = "AC-LM2", slug = "detail-log-monitor"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("profile.log")
        let lock = directory.appendingPathComponent("running")
        let moved = directory.appendingPathComponent("old.log")
        var monitors: [DetailLogMonitor] = []
        defer {
            for monitor in monitors { monitor.stop() }
            try? FileManager.default.removeItem(at: directory)
        }

        func waitFor(_ condition: () -> Bool, seconds: TimeInterval = 6) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition() && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            return condition()
        }

        func append(_ data: Data) throws {
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try writer.write(contentsOf: data)
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: lock)
            try Data("preview\npartial".utf8).write(to: file)
            let payload = "-completed\n" + String(repeating: String(repeating: "x", count: 4095) + "\n", count: 40)
                + "catch-up checkpoint\n"
            var rows: [String] = []
            var completions = 0
            var wroteDuringPreview = false
            let monitor = DetailLogMonitor(path: file.path, isRunning: {
                FileManager.default.fileExists(atPath: lock.path)
            }, didPreview: {
                guard !wroteDuringPreview else { return }
                wroteDuringPreview = true
                let writer = try? FileHandle(forWritingTo: file)
                if let writer {
                    _ = try? writer.seekToEnd()
                    try? writer.write(contentsOf: Data(payload.utf8))
                    try? writer.close()
                }
            }, deliver: { lines, completion in
                rows = lines
                if completion == .drained { completions += 1 }
            })
            monitors.append(monitor)
            monitor.start()
            guard waitFor({ rows.last == "catch-up checkpoint" }), rows.count == 43,
                  rows.first == "preview", rows.dropFirst().first == "partial-completed" else {
                return report(name, slug, false, "(snapshot to registration gap and multiple catch-up chunks)")
            }
            // Observe a shrink on the same inode, then replace it while the source is live.
            let truncating = try FileHandle(forWritingTo: file)
            try truncating.truncate(atOffset: 0)
            try truncating.write(contentsOf: Data("reset\n".utf8))
            try truncating.close()
            guard waitFor({ rows == ["reset"] }) else { return report(name, slug, false, "(observed truncate)") }
            try FileManager.default.moveItem(at: file, to: moved)
            try Data("replacement\n".utf8).write(to: file)
            guard waitFor({ rows == ["replacement"] }) else { return report(name, slug, false, "(path replacement)") }
            try append(Data("after old cancel\nterminal without LF".utf8))
            guard waitFor({ rows.last == "after old cancel" }) else {
                return report(name, slug, false, "(append after old descriptor cancellation)")
            }
            try FileManager.default.removeItem(at: lock)
            guard waitFor({ completions == 1 }), rows == ["replacement", "after old cancel", "terminal without LF"] else {
                return report(name, slug, false, "(drain and one terminal suffix)")
            }

            var polled: [String] = []
            let polling = DetailLogMonitor(path: file.path, isRunning: { true }, observeFileEvents: false) {
                lines, _ in polled = lines
            }
            monitors.append(polling)
            polling.start()
            guard waitFor({ polled.count == 2 }) else { return report(name, slug, false, "(poll-only preview)") }
            try append(Data(" completed\n".utf8))
            guard waitFor({ polled.last == "terminal without LF completed" }) else {
                return report(name, slug, false, "(poll-only append)")
            }

            var stoppedDeliveries = 0
            let unavailable = directory.appendingPathComponent("unavailable.log")
            let retry = DetailLogMonitor(path: unavailable.path, isRunning: { true }) { _, _ in
                stoppedDeliveries += 1
            }
            monitors.append(retry)
            retry.start()
            _ = waitFor({ false }, seconds: 0.1)
            retry.stop()
            try Data("should stay stopped\n".utf8).write(to: unavailable)
            guard !waitFor({ stoppedDeliveries > 0 }, seconds: 1.2) else {
                return report(name, slug, false, "(stop during unavailable-file retry)")
            }
            return report(name, slug, true)
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testExternalCompletionFencing() -> Bool {
        let name = "AC-LM3", slug = "external-completion-fencing"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("external.log")
        let suite = "synctray.selftest." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return report(name, slug, false) }
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let content = """
            {"level":"error","msg":"S1 completion fixture"}
            2026-12-02 12:00:01 - Bisync failed with exit code 1
            """
            try Data(content.utf8).write(to: file)
            let store = ProfileStore(profilesDirectory: directory.path, defaults: defaults)
            let failure = SyncManager.testExternalCompletionRace(store: store, fixturePath: file.path)
            return report(name, slug, failure == nil, failure ?? "")
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testDuplicateProfileStartup() -> Bool {
        let name = "AC-LM4", slug = "duplicate-profile-startup"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "synctray.selftest." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return report(name, slug, false) }
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var profile = SyncProfile(name: "First profile", syncOnLocalChanges: false, isEnabled: true)
            try JSONEncoder().encode(profile).write(to: directory.appendingPathComponent("a.profile.json"))
            profile.name = "Copied profile"
            try JSONEncoder().encode(profile).write(to: directory.appendingPathComponent("z.profile.json"))
            let store = ProfileStore(profilesDirectory: directory.path, defaults: defaults)
            let log = directory.appendingPathComponent("profile.log")
            return report(name, slug, SyncManager.testDuplicateProfileStartup(store: store, logPath: log.path))
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testDetailLogSnapshotInvalidation() -> Bool {
        let name = "AC-LM5", slug = "detail-log-snapshot-invalidation"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let chunk = LogFileReader.chunkSize
        let backlog = Data(String(repeating: String(repeating: "x", count: 4095) + "\n", count: 40).utf8)
        let prefix = Data("before\n".utf8)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            for scenario in ["backlog shrink", "terminal replacement", "terminal short read", "terminal missing path"] {
                let file = directory.appendingPathComponent("profile.log")
                try prefix.write(to: file, options: .atomic)
                var hookFailure: Error?
                var didAppend = false
                var didMutate = false
                var rows: [String] = []
                var outcome: DetailLogMonitor.Completion?
                let monitor = DetailLogMonitor(path: file.path, isRunning: {
                    scenario == "backlog shrink"
                }, observeFileEvents: false, didPreview: {
                    guard !didAppend else { return }
                    didAppend = true
                    do {
                        let writer = try FileHandle(forWritingTo: file)
                        defer { try? writer.close() }
                        try writer.seekToEnd()
                        try writer.write(contentsOf: backlog)
                    } catch { hookFailure = error }
                }, recordRead: { offset, _ in
                    guard !didMutate, offset == UInt64(prefix.count) else { return }
                    didMutate = true
                    do {
                        switch scenario {
                        case "terminal replacement":
                            try Data("replacement\n".utf8).write(to: file, options: .atomic)
                        case "terminal missing path":
                            try FileManager.default.removeItem(at: file)
                        default:
                            let writer = try FileHandle(forWritingTo: file)
                            defer { try? writer.close() }
                            if scenario == "backlog shrink" {
                                // The first live read still succeeds. Its next cursor is below
                                // this size, which is itself below the previously observed EOF.
                                let newSize = prefix.count + chunk + 16
                                try writer.truncate(atOffset: UInt64(newSize))
                                try writer.seek(toOffset: 0)
                                try writer.write(contentsOf: Data("after!\n".utf8))
                            } else {
                                try writer.truncate(atOffset: UInt64(prefix.count + 1))
                            }
                        }
                    } catch { hookFailure = error }
                }, deliver: { lines, completion in
                    rows = lines
                    outcome = completion
                })
                monitor.start()
                defer { monitor.stop() }
                let deadline = Date().addingTimeInterval(6)
                while rows.first != "after!" && outcome == nil && Date() < deadline {
                    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
                }
                if scenario == "backlog shrink" {
                    guard rows.first == "after!", !rows.contains("before"), outcome == nil else {
                        return report(name, slug, false, "(shrink with backlog did not reset preview and framing)")
                    }
                } else if outcome != .readFailed {
                    return report(name, slug, false, "(\(scenario) must report an incomplete terminal read)")
                }
                // Terminal delivery follows all hook invocations on the monitor queue.
                if scenario != "backlog shrink", let hookFailure { throw hookFailure }
            }
            return report(name, slug, true)
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testBoundedChangeRetention() -> Bool {
        let name = "AC-LM6", slug = "bounded-change-retention"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "synctray.selftest." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return report(name, slug, false) }
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProfileStore(profilesDirectory: directory.path, defaults: defaults)
        let failure = SyncManager.testBoundedChangeRetention(store: store)
        return report(name, slug, failure == nil, failure ?? "")
    }

    private static func testMenuWindowAttachment() -> Bool {
        let name = "AC-LM13", slug = "menu-window-attachment"
        let recent = RecentChangesStore(
            now: { DispatchTime(uptimeNanoseconds: 1_000_000_000) },
            schedule: { _, _ in DispatchWorkItem {} }
        )
        let first = FileChange(timestamp: Date(), path: "first", operation: .copied)
        recent.accept(first)
        var attachment = MenuWindowAttachment()
        let old = attachment.begin()
        attachment.invalidate()
        attachment.ifCurrent(old) { recent.setPresented(true) }
        guard recent.snapshot.isEmpty else {
            return report(name, slug, false, "(deferred read reopened a dismantled menu)")
        }

        // Both generations can refer to the same hosting window.
        let remounted = attachment.begin()
        attachment.ifCurrent(old) { recent.setPresented(true) }
        guard recent.snapshot.isEmpty else {
            return report(name, slug, false, "(stale open interfered with rapid remount)")
        }
        attachment.ifCurrent(remounted) { recent.setPresented(true) }
        guard recent.snapshot == [first] else {
            return report(name, slug, false, "(current attachment did not open the menu)")
        }
        attachment.ifCurrent(old) { recent.setPresented(false) }
        let second = FileChange(timestamp: Date(), path: "second", operation: .copied)
        recent.accept(second)
        recent.setPresented(true)
        guard recent.snapshot == [first] else {
            return report(name, slug, false, "(stale close reset the current presentation)")
        }
        return report(name, slug, true)
    }

    private final class WatcherProbe: LogWatcherDelegate {
        private(set) var records: [LogWatcher.Record] = []
        var onRecord: ((LogWatcher.Record) -> Void)?
        var lines: [String] { records.map(\.line) }

        func logWatcher(_ watcher: LogWatcher, didReceive record: LogWatcher.Record) {
            records.append(record)
            onRecord?(record)
        }
    }

    private static func testWatcherAbortTakeover() -> Bool {
        let name = "AC-LM14", slug = "watcher-abort-takeover"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = "2026-12-02 12:00:00 - "
        let expected = (0..<1000).map { marker + "row-\($0)" + String(repeating: "x", count: 48) }
        let original = Data((expected.joined(separator: "\n") + "\n").utf8)
        let late = Data((marker + "after boundary\n").utf8)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for phase in ["in-flight", "ready", "partial"] {
                let file = directory.appendingPathComponent(phase + ".log")
                try Data().write(to: file)
                let readStarted = DispatchSemaphore(value: 0)
                let allowRead = DispatchSemaphore(value: 0)
                let reads = WatcherTestState(0)
                let watcher = LogWatcher(logPath: file.path, observeFileEvents: false, recordRead: { _, _ in
                    let first = reads.withValue { count in
                        count += 1
                        return count == 1
                    }
                    if first, phase == "in-flight" {
                        readStarted.signal()
                        guard allowRead.wait(timeout: .now() + 5) == .success else {
                            throw CocoaError(.fileReadUnknown)
                        }
                    }
                }, observeFramedRecords: true)
                let probe = WatcherProbe()
                var heldDeliveries: [@MainActor () -> Void] = []
                watcher.delegate = probe
                watcher.holdDeliveryForTest = { heldDeliveries.append($0) }
                watcher.startWatching()
                _ = watcher.readOffset
                defer { watcher.stopWatching() }
                let writer = try FileHandle(forWritingTo: file)
                defer { try? writer.close() }
                try writer.write(contentsOf: original)
                watcher.requestDrainForTest()
                if phase == "in-flight" {
                    guard readStarted.wait(timeout: .now() + 5) == .success else {
                        return report(name, slug, false, "(read never entered its utility-queue gate)")
                    }
                    watcher.beforeAbortJoinForTest = { allowRead.signal() }
                } else {
                    guard waitForLogFixture({ heldDeliveries.count == 1 }), reads.snapshot == 1,
                          probe.lines.isEmpty else {
                        return report(name, slug, false, "(ready wake applied events or staged multiple batches)")
                    }
                    if phase == "ready" {
                        let otherFile = directory.appendingPathComponent("independent.log")
                        try Data().write(to: otherFile)
                        let other = LogWatcher(logPath: otherFile.path, observeFileEvents: false, observeFramedRecords: true)
                        let otherProbe = WatcherProbe()
                        other.delegate = otherProbe
                        other.startWatching()
                        defer { other.stopWatching() }
                        try Data("independent profile\n".utf8).write(to: otherFile)
                        other.requestDrainForTest()
                        guard waitForLogFixture({ otherProbe.lines == ["independent profile"] }),
                              heldDeliveries.count == 1, reads.snapshot == 1, probe.records.isEmpty else {
                            return report(name, slug, false, "(a held batch blocked a second watcher)")
                        }
                    }
                    if phase == "partial" {
                        heldDeliveries.removeFirst()()
                        guard probe.records.count == 128, waitForLogFixture({ heldDeliveries.count == 1 }),
                              reads.snapshot == 1 else {
                            return report(name, slug, false, "(ordinary turn did not yield after 128 events)")
                        }
                    }
                }

                var appended = false
                var appendError: Error?
                probe.onRecord = { _ in
                    guard !appended else { return }
                    appended = true
                    do { try writer.write(contentsOf: late) } catch { appendError = error }
                }
                guard watcher.readPendingLines() == .drained, appended, appendError == nil,
                      watcher.readOffset == UInt64(original.count), probe.lines == expected else {
                    return report(name, slug, false, "(\(phase) abort lost, repeated, or crossed its fixed EOF)")
                }
                probe.onRecord = nil
                guard waitForLogFixture({
                    while !heldDeliveries.isEmpty { heldDeliveries.removeFirst()() }
                    return probe.records.count == expected.count + 1
                }), probe.lines == expected + [marker + "after boundary"] else {
                    return report(name, slug, false, "(\(phase) stale wake repeated a batch or lost the appended event)")
                }
                print("\(name) \(phase) applied \(expected.count) events through fixed EOF \(original.count) and then one ordinary event")
            }
            return report(name, slug, true)
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testWatcherReadEpoch() -> Bool {
        let name = "AC-LM15", slug = "watcher-read-epoch"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("epoch.log")
        defer { try? FileManager.default.removeItem(at: directory) }
        let started = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let firstRead = WatcherTestState(true)
        let watcher = LogWatcher(logPath: file.path, observeFileEvents: false, recordRead: { _, _ in
            guard firstRead.withValue({ first in
                defer { first = false }
                return first
            }) else { return }
            started.signal()
            guard proceed.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileReadUnknown) }
        }, observeFramedRecords: true)
        let probe = WatcherProbe()
        var held: [@MainActor () -> Void] = []
        let history = Data("replacement history\n".utf8)
        func append(_ text: String) throws {
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try writer.write(contentsOf: Data(text.utf8))
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: file)
            watcher.delegate = probe
            watcher.holdDeliveryForTest = { held.append($0) }
            watcher.startWatching()
            _ = watcher.readOffset
            defer { watcher.stopWatching() }
            try append("old in-flight record\n")
            watcher.requestDrainForTest()
            guard started.wait(timeout: .now() + 5) == .success else {
                return report(name, slug, false, "(ordinary reader did not enter its read gate)")
            }
            do {
                defer { proceed.signal() }
                try FileManager.default.moveItem(at: file, to: directory.appendingPathComponent("old.log"))
                try history.write(to: file)
            }
            guard waitForLogFixture({ watcher.readOffset == UInt64(history.count) }), held.isEmpty else {
                return report(name, slug, false, "(obsolete read staged results after path replacement)")
            }
            try append("old generation ready\n")
            watcher.requestDrainForTest()
            guard waitForLogFixture({ held.count == 1 }) else {
                return report(name, slug, false, "(replacement reader did not stage a live record)")
            }
            let retiredRead = held.removeFirst()
            let retired = directory.appendingPathComponent("retired.log")
            var replacementError: Error?
            watcher.beforeReadyClaimForTest = {
                do {
                    try FileManager.default.moveItem(at: file, to: retired)
                    try Data().write(to: file)
                    watcher.requestDrainForTest()
                    _ = watcher.readOffset
                } catch { replacementError = error }
            }
            retiredRead()
            watcher.beforeReadyClaimForTest = nil
            guard replacementError == nil, probe.lines.isEmpty else {
                return report(name, slug, false, "(a staged wake applied a result from the retired reader)")
            }
            try append("ready before restart\n")
            watcher.requestDrainForTest()
            guard waitForLogFixture({ held.count == 1 }) else {
                return report(name, slug, false, "(retiring a ready batch blocked its replacement)")
            }
            let oldWake = held.removeFirst()
            watcher.stopWatching()
            try Data().write(to: file, options: .atomic)
            watcher.startWatching()
            _ = watcher.readOffset
            try append("new generation\n")
            watcher.requestDrainForTest()
            guard waitForLogFixture({ held.count == 1 }) else {
                return report(name, slug, false, "(restart did not stage a live record)")
            }
            oldWake()
            guard probe.lines.isEmpty else {
                return report(name, slug, false, "(stale wake applied a record after restart)")
            }
            held.removeFirst()()
            return report(name, slug, probe.lines == ["new generation"])
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testWatcherPartialInvalidation() -> Bool {
        let name = "AC-LM16", slug = "watcher-partial-invalidation"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("partial.log")
        defer { try? FileManager.default.removeItem(at: directory) }
        let watcher = LogWatcher(logPath: file.path, observeFileEvents: false, observeFramedRecords: true)
        defer { watcher.stopWatching() }
        let probe = WatcherProbe()
        let copy = #"{"level":"info","msg":"Copied (new)","object":"old.txt","time":"2026-12-02T12:00:00Z"}"#
        let freshCopy = copy.replacingOccurrences(of: "old.txt", with: "fresh.txt")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: file)
            watcher.delegate = probe
            watcher.startWatching()
            _ = watcher.readOffset
            var replacementError: Error?
            probe.onRecord = { record in
                guard record.line == copy, probe.records.count == 1 else { return }
                do {
                    try FileManager.default.moveItem(at: file, to: directory.appendingPathComponent("retired.log"))
                    try Data().write(to: file)
                    watcher.requestDrainForTest()
                    _ = watcher.readOffset
                    let writer = try FileHandle(forWritingTo: file)
                    defer { try? writer.close() }
                    try writer.write(contentsOf: Data((freshCopy + "\n2026-12-02 12:02:00 - Bisync completed successfully\n").utf8))
                    watcher.requestDrainForTest()
                } catch { replacementError = error }
            }
            let obsolete = copy + "\n" + copy + "\n2026-12-02 12:01:00 - Bisync failed with exit code 1\n"
            try Data(obsolete.utf8).write(to: file)
            watcher.requestDrainForTest()
            guard waitForLogFixture({ probe.records.count >= 3 }), replacementError == nil,
                  probe.lines == [copy, freshCopy, "2026-12-02 12:02:00 - Bisync completed successfully"],
                  case .fileChange(let old)? = probe.records[0].event?.type, old.path == "old.txt",
                  case .fileChange(let fresh)? = probe.records[1].event?.type, fresh.path == "fresh.txt",
                  case .syncCompleted? = probe.records[2].event?.type else {
                return report(name, slug, false, "(obsolete file/count or terminal event survived in-turn replacement)")
            }
            return report(name, slug, true)
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testWatcherShrinkRegrowth() -> Bool {
        let name = "AC-LM17", slug = "watcher-observed-shrink-regrowth"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("regrow.log")
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefix = Data("old partial".utf8)
        let chunk = LogFileReader.chunkSize
        let newBytes = Data(("fresh at byte zero\n" + String(repeating: "x", count: chunk * 3)).utf8)
        let didTruncate = WatcherTestState(false)
        let regrowth = WatcherTestState(false)
        let watcher = LogWatcher(logPath: file.path, observeFileEvents: false, recordRead: { offset, count in
            guard offset == UInt64(prefix.count), count == chunk else { return }
            guard didTruncate.withValue({ value in
                defer { value = true }
                return !value
            }) else { return }
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.truncate(atOffset: offset + UInt64(count))
        }, observeFramedRecords: true, didObservePostReadShrink: {
            do {
                try newBytes.write(to: file)
                regrowth.withValue { $0 = true }
            } catch {
                NSLog("Could not regrow fixture: %@", String(describing: error))
            }
        })
        defer { watcher.stopWatching() }
        let probe = WatcherProbe()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: file)
            watcher.delegate = probe
            watcher.startWatching()
            try prefix.write(to: file)
            watcher.requestDrainForTest()
            guard waitForLogFixture({ watcher.readOffset == UInt64(prefix.count) }) else {
                return report(name, slug, false, "(partial framing fixture did not commit)")
            }
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try writer.write(contentsOf: Data(("-obsolete\n" + String(repeating: "o", count: chunk * 2)).utf8))
            watcher.requestDrainForTest()
            guard waitForLogFixture({ watcher.readOffset == UInt64(newBytes.count) }),
                  didTruncate.snapshot, regrowth.snapshot, probe.lines == ["fresh at byte zero"] else {
                return report(name, slug, false, "(an observed shrink lost the start of the regrown file or kept its old fragment)")
            }
            return report(name, slug, true)
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testWatcherRotationGap() -> Bool {
        let name = "AC-LM18", slug = "watcher-rotation-gap"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let change = #"{"level":"info","msg":"Copied (new)","object":"pending.txt","time":"2026-12-02T12:00:00Z"}"#
        let terminal = "2026-12-02 12:01:00 - Bisync failed with exit code 1"
        let fresh = change.replacingOccurrences(of: "pending.txt", with: "fresh.txt")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for mode in ["same inode", "replacement", "boundary retry", "abort"] {
                let file = directory.appendingPathComponent(mode + ".log")
                let moved = file.appendingPathExtension("rotated")
                try Data().write(to: file)
                let boundaryAttempts = WatcherTestState(0)
                let watcher = LogWatcher(logPath: file.path, observeFileEvents: false, recordRead: { _, count in
                    guard mode == "boundary retry", count == 1 else { return }
                    let attempts = boundaryAttempts.withValue {
                        $0 += 1
                        return $0
                    }
                    if attempts == 1 { throw CocoaError(.fileReadUnknown) }
                }, observeFramedRecords: true)
                defer { watcher.stopWatching() }
                let probe = WatcherProbe()
                var wakes: [@MainActor () -> Void] = []
                watcher.delegate = probe
                watcher.holdDeliveryForTest = { wakes.append($0) }
                watcher.startWatching()
                _ = watcher.readOffset
                try Data((change + "\n" + terminal + "\n").utf8).write(to: file)
                watcher.requestDrainForTest()
                guard waitForLogFixture({ wakes.count == 1 }) else {
                    return report(name, slug, false, "(\(mode) did not stage its batch)")
                }
                var renameError: Error?
                func enterGap() {
                    do {
                        try FileManager.default.moveItem(at: file, to: moved)
                        watcher.requestDrainForTest()
                        _ = watcher.readOffset
                    } catch { renameError = error }
                }
                if mode == "same inode" {
                    probe.onRecord = { _ in
                        probe.onRecord = nil
                        enterGap()
                    }
                } else {
                    enterGap()
                }
                wakes.removeFirst()()
                let duringGap = mode == "same inode" ? [change] : []
                guard renameError == nil, probe.lines == duringGap, watcher.readOffset == 0 else {
                    return report(name, slug, false, "(\(mode) published during the missing-path interval)")
                }
                if mode == "abort" {
                    guard watcher.readPendingLines() == .retry, probe.lines.isEmpty else {
                        return report(name, slug, false, "(abort delivered while the log path was absent)")
                    }
                }
                let replaced = mode == "replacement" || mode == "boundary retry"
                if replaced {
                    let history = mode == "boundary retry" ? Data((terminal + "\n").utf8) : Data()
                    try history.write(to: file)
                } else {
                    try FileManager.default.moveItem(at: moved, to: file)
                }
                if mode == "abort" {
                    guard watcher.readPendingLines() == .drained, probe.lines == [change, terminal] else {
                        return report(name, slug, false, "(abort did not take the recovered batch exactly once)")
                    }
                } else {
                    guard waitForLogFixture({
                        while !wakes.isEmpty { wakes.removeFirst()() }
                        return !watcher.hasPendingBatchForTest
                    }), probe.lines == (mode == "same inode" ? [change, terminal] : []) else {
                        return report(name, slug, false, "(\(mode) recovery lost or replayed staged events)")
                    }
                    if mode == "boundary retry", boundaryAttempts.snapshot != 2 {
                        return report(name, slug, false, "(replacement boundary was not retried exactly once)")
                    }
                }
                let writer = try FileHandle(forWritingTo: file)
                defer { try? writer.close() }
                try writer.seekToEnd()
                try writer.write(contentsOf: Data((fresh + "\n").utf8))
                watcher.requestDrainForTest()
                let expected = replaced ? [fresh] : [change, terminal, fresh]
                guard waitForLogFixture({
                    while !wakes.isEmpty { wakes.removeFirst()() }
                    return probe.lines == expected
                }) else {
                    return report(name, slug, false, "(\(mode) failed to catch up after rotation)")
                }
            }
            return report(name, slug, true)
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testBoundedLogWatcher() -> Bool {
        let name = "AC-LM8", slug = "bounded-live-log-watcher"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("watch.log")
        let probe = WatcherProbe()
        let requests = WatcherTestState([(offset: UInt64, length: Int)]())
        let cancellations = WatcherTestState([Int32]())
        let chunk = LogFileReader.chunkSize
        let watcher = LogWatcher(logPath: file.path, recordRead: { offset, length in requests.withValue { $0.append((offset, length)) } },
                                 didCancelSource: { descriptor in cancellations.withValue { $0.append(descriptor) } }, observeFramedRecords: true)
        defer {
            watcher.stopWatching()
            try? FileManager.default.removeItem(at: directory)
        }

        func append(_ bytes: Data) throws {
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try writer.write(contentsOf: bytes)
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let history = String(repeating: "x", count: chunk) + "\n"
                + (1...65).map { "old-\($0)\n" }.joined() + "left"
            try Data(history.utf8).write(to: file)
            watcher.delegate = probe
            watcher.startWatching()
            guard waitForLogFixture({ probe.lines == (16...65).map({ "old-\($0)" }) }),
                  requests.snapshot.count == 1, requests.snapshot[0].length == chunk,
                  watcher.readOffset == UInt64(history.utf8.count) else {
                return report(name, slug, false, "(fixed startup window, complete rows, or cursor)")
            }

            let copy = #"{"level":"info","msg":"Copied (new)","object":"café.txt","time":"2026-12-02T12:00:00.000Z"}"#
            let deletion = #"{"level":"info","msg":"Deleted","object":"雪.txt","time":"2026-12-02T12:00:00.000Z"}"#
            let copyBytes = Data(copy.utf8)
            let accent = copyBytes.firstIndex(of: 0xC3)!
            var payload = Data("-right\r\n".utf8)
            payload.append(Data(repeating: 32, count: chunk - payload.count - accent - 1))
            payload.append(copyBytes)
            payload.append(contentsOf: [13, 10, 255, 10, 10])
            let exact = String(repeating: "z", count: LogFileReader.recordLimit)
            payload.append(Data((exact + "\n" + exact + "x\n" + deletion + "\nlast").utf8))
            let eof = UInt64(history.utf8.count + payload.count)
            var readsAtYield: Int?
            probe.onRecord = { record in
                if record.line == "left-right" {
                    readsAtYield = requests.snapshot.count
                }
            }
            try append(payload)
            guard waitForLogFixture({ watcher.readOffset == eof && probe.lines.last == deletion }),
                  readsAtYield == 2, requests.snapshot.allSatisfy({ $0.length <= chunk }),
                  Array(probe.lines.dropFirst(50)) == ["left-right", copy, exact, deletion] else {
                return report(name, slug, false, "(ordinary yield, UTF-8 split, framing, order, or backlog EOF)")
            }

            guard let copyEvent = probe.records[51].event, let deleteEvent = probe.records[53].event,
                  case .fileChange(let copied) = copyEvent.type, case .fileChange(let deleted) = deleteEvent.type,
                  copied.timestamp == copyEvent.timestamp, deleted.timestamp == deleteEvent.timestamp,
                  copied.path == "café.txt", copied.operation == .copied,
                  deleted.path == "雪.txt", deleted.operation == .deleted else {
                return report(name, slug, false, "(non-ASCII change records did not parse)")
            }

            let truncating = try FileHandle(forWritingTo: file)
            try truncating.truncate(atOffset: 0)
            try truncating.write(contentsOf: Data("truncated\n".utf8))
            try truncating.close()
            guard waitForLogFixture({ probe.lines.last == "truncated" }) else {
                return report(name, slug, false, "(same-inode truncate or stale partial record)")
            }
            // Replace before yielding to the queue, so the old source's cancellation
            // handler cannot run until the new source has been installed.
            let moved = directory.appendingPathComponent("old.log")
            try FileManager.default.moveItem(at: file, to: moved)
            try Data("skip this history\nunclosed".utf8).write(to: file)
            watcher.readPendingLines()
            guard waitForLogFixture({ cancellations.snapshot.count == 1 }) else {
                return report(name, slug, false, "(old source cancellation did not run)")
            }
            try append(Data(" suffix\nreplacement event\n".utf8))
            guard waitForLogFixture({ probe.lines.last == "replacement event" }),
                  Array(probe.lines.suffix(2)) == ["truncated", "replacement event"] else {
                return report(name, slug, false, "(replacement replayed history or lost its descriptor)")
            }
            return report(name, slug, true)
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testLogWatcherStartupHistory() -> Bool {
        let name = "AC-LM19", slug = "default-watcher-startup-history"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("watch.log")
        let probe = WatcherProbe()
        let watcher = LogWatcher(logPath: file.path)
        defer {
            watcher.stopWatching()
            try? FileManager.default.removeItem(at: directory)
        }

        func copyLine(_ path: String) -> String {
            #"{"level":"info","msg":"Copied (new)","object":""# + path
                + #"","time":"2026-12-02T12:00:00.000Z"}"#
        }

        func paths() -> [String] {
            probe.records.compactMap { record in
                guard let event = record.event, case .fileChange(let change) = event.type else { return nil }
                return change.path
            }
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let history = String(repeating: "x", count: LogFileReader.chunkSize) + "\n"
                + (1...65).map { copyLine("old-\($0).txt") + "\n" }.joined()
            let partial = Data(copyLine("café.txt").utf8)
            let split = partial.firstIndex(of: 0xC3)! + 1
            try (Data(history.utf8) + partial.prefix(split)).write(to: file)
            watcher.delegate = probe
            watcher.startWatching()
            let expected = (16...65).map { "old-\($0).txt" }
            guard waitForLogFixture({ paths() == expected }), probe.records.count == 50,
                  probe.records.allSatisfy({ record in
                      guard let event = record.event, case .fileChange(let change) = event.type else { return false }
                      return change.operation == .copied && change.timestamp == event.timestamp
                  }) else {
                return report(name, slug, false, "(default watcher lost parsed bounded startup history)")
            }

            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try writer.write(contentsOf: partial.dropFirst(split) + Data(("\n" + copyLine("after-launch.txt") + "\n").utf8))
            watcher.readPendingLines()
            guard waitForLogFixture({ paths() == expected + ["café.txt", "after-launch.txt"] }),
                  probe.records.count == 52 else {
                return report(name, slug, false, "(startup partial UTF-8, append ordering, or duplicate replay)")
            }
            watcher.readPendingLines()
            guard probe.records.count == 52 else {
                return report(name, slug, false, "(history replayed on a later drain)")
            }
            return report(name, slug, true)
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testLogWatcherRecovery() -> Bool {
        let name = "AC-LM9", slug = "live-log-watcher-recovery"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("watch.log")
        let probe = WatcherProbe()
        let requested = WatcherTestState(0)
        let watcher = LogWatcher(logPath: file.path, observeFileEvents: false, recordRead: { _, _ in
            try requested.withValue {
                $0 += 1
                if $0 == 1 { throw CocoaError(.fileReadUnknown) }
            }
        }, observeFramedRecords: true)
        defer {
            watcher.stopWatching()
            try? FileManager.default.removeItem(at: directory)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: file)
            watcher.delegate = probe
            watcher.startWatching()
            let line = Data("recovered\n".utf8)
            let writer = try FileHandle(forWritingTo: file)
            try writer.write(contentsOf: line)
            try writer.close()
            // Exercise retry independently of the five-second idle poll; polling is checked below.
            watcher.requestDrainForTest()
            guard waitForLogFixture({ probe.lines == ["recovered"] }),
                  requested.snapshot == 2, watcher.readOffset == UInt64(line.count) else {
                return report(name, slug, false, "(retry failed to resume from unsuccessful read)")
            }

            let startup = directory.appendingPathComponent("startup.log")
            let history = String(repeating: "x", count: LogFileReader.chunkSize) + "\ncontext only\n"
            let json = #"{"level":"info","msg":"Copied (new)","object":"café.txt","time":"2026-12-02T12:00:00.000Z"}"#
            let bytes = Data(json.utf8)
            let split = bytes.firstIndex(of: 0xC3)! + 1
            let original = Data(history.utf8) + bytes.prefix(split)
            try original.write(to: startup)
            let startupProbe = WatcherProbe()
            let startupReads = WatcherTestState([(UInt64, Int)]())
            let startupWatcher = LogWatcher(logPath: startup.path, observeFileEvents: false, recordRead: { offset, count in
                try startupReads.withValue {
                    $0.append((offset, count))
                    if $0.count == 1 { throw CocoaError(.fileReadUnknown) }
                }
            }, observeFramedRecords: true)
            startupWatcher.delegate = startupProbe
            startupWatcher.startWatching()
            defer { startupWatcher.stopWatching() }
            let suffix = bytes.dropFirst(split) + Data([10])
            let startupWriter = try FileHandle(forWritingTo: startup)
            try startupWriter.seekToEnd()
            try startupWriter.write(contentsOf: suffix)
            try startupWriter.close()
            let windowOffset = UInt64(original.count - LogFileReader.chunkSize)
            guard waitForLogFixture({ startupWatcher.readOffset == UInt64(original.count + suffix.count) }),
                  startupProbe.lines == [json], startupReads.snapshot.count == 3,
                  startupReads.snapshot[0].0 == windowOffset, startupReads.snapshot[1].0 == windowOffset,
                  startupReads.snapshot[0].1 == LogFileReader.chunkSize, startupReads.snapshot[1].1 == LogFileReader.chunkSize,
                  startupReads.snapshot[2].0 == UInt64(original.count) else {
                return report(name, slug, false, "(startup retry changed its snapshot, replayed history, or lost split JSON)")
            }

            // With no filesystem events, a real active poll must find the append.
            watcher.setActivelySyncing(true)
            let next = try FileHandle(forWritingTo: file)
            try next.seekToEnd()
            try next.write(contentsOf: Data("polled\n".utf8))
            try next.close()
            guard waitForLogFixture({ probe.lines.last == "polled" }) else {
                return report(name, slug, false, "(active polling fallback)")
            }

            // Make the path unavailable and enter retry synchronously. Stop that generation
            // and create a replacement pathname before its retry could run.
            try FileManager.default.removeItem(at: file)
            watcher.readPendingLines()
            watcher.stopWatching()
            let baseline = requested.snapshot
            try Data("stale retry must ignore me\n".utf8).write(to: file)
            let quietUntil = Date().addingTimeInterval(1.25)
            while Date() < quietUntil {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            guard requested.snapshot == baseline, probe.lines == ["recovered", "polled"] else {
                return report(name, slug, false, "(stopped generation resumed from retry)")
            }
            return report(name, slug, true)
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func waitForLogFixture(_ predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(6)
        while !predicate() && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return predicate()
    }

    private static func testLogWatcherCheckpoints() -> Bool {
        let name = "AC-LM11", slug = "live-log-watcher-checkpoints"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "synctray.selftest." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return report(name, slug, false) }
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let store = ProfileStore(profilesDirectory: directory.path, defaults: defaults)
            let result = try SyncManager.testWatcherCheckpoints(store: store, directory: directory)
            return report(name, slug, result == nil, result ?? "")
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testLogWatcherAbortAbandon() -> Bool {
        let name = "AC-LM12", slug = "live-log-watcher-abort-abandon"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "synctray.selftest." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return report(name, slug, false) }
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let store = ProfileStore(profilesDirectory: directory.path, defaults: defaults)
            let result = try SyncManager.testWatcherAbortAbandon(store: store, directory: directory)
            return report(name, slug, result == nil, result ?? "")
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    private static func testLogWatcherAbortDrain() -> Bool {
        let name = "AC-LM10", slug = "live-log-watcher-abort-drain"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "synctray.selftest." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return report(name, slug, false) }
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let store = ProfileStore(profilesDirectory: directory.path, defaults: defaults)
            let result = try SyncManager.testWatcherAbortDrain(store: store, directory: directory)
            return report(name, slug, result == nil, result ?? "")
        } catch {
            return report(name, slug, false, "(\(error))")
        }
    }

    // MARK: - AC-TS10 — a failed mount is classified from its own attempt's log, with its stage

    private static func testMountFailureLogAndWiring() -> Bool {
        let name = "AC-TS10", slug = "mount-failure-log-and-wiring"
        // Two attempts in one Stream profile log, the way KeepAlive leaves them: the older one
        // failed on a non-empty mount point (a critical error, the kind lastErrorInLog prefers),
        // the latest on a remote rclone.conf no longer has.
        let olderAttempt = [
            "2026-11-12 03:38:00 - Starting mount",
            "2026-11-12 03:38:00 - Mount backend: nfs (nfsmount)",
            "2026/11/12 03:38:01 CRITICAL: Fatal error: Directory is not empty: /Users/me/Mount If you want to mount it anyway use: --allow-non-empty option",
            "2026-11-12 03:38:01 - Sync failed with exit code 1",
            "",
        ]
        let latestAttempt = [
            "2026-11-12 03:39:00 - Starting mount",
            "2026-11-12 03:39:00 - Mount backend: nfs (nfsmount)",
            "2026-11-12 03:39:00 - Mount mode: streaming",
            #"{"time":"2026-11-12T03:39:01+01:00","level":"critical","msg":"Failed to create file system for \"truenas:\": didn't find section in config file","source":"cmd/cmd.go:301"}"#,
            "2026-11-12 03:39:01 - Sync failed with exit code 1",
            "",
        ]
        func logText(_ attempts: [String]...) -> String { attempts.flatMap { $0 }.joined(separator: "\n") }
        func mountError(_ content: String) -> String? { SyncManager.lastErrorInLog(content, mountRun: true) }

        let latest = mountError(logText(olderAttempt, latestAttempt))
        guard latest == "Failed to create file system for \"truenas:\": didn't find section in config file",
              TelemetryService.categorizeMountFailure(latest) == "remote_not_configured" else {
            return report(name, slug, false, "(the latest attempt read \(latest.debugDescription), not its own error)")
        }
        // The sync scan has no mount boundary and would report the older attempt's error — the
        // reason a mount reads its log with mountRun.
        let crossed = SyncManager.lastErrorInLog(logText(olderAttempt, latestAttempt))
        guard TelemetryService.categorizeMountFailure(crossed) == "mount_point_not_empty" else {
            return report(name, slug, false, "(the sync scan no longer crosses mount attempts: \(crossed.debugDescription); revisit this test)")
        }
        // A JSON record is decoded, so rclone's quotes around the remote name no longer cut the
        // message at "for \" (above); a line that isn't a whole JSON object still falls back to
        // scanning for the field.
        guard SyncLogPatterns.extractErrorMessage(from: #"tee: {"level":"error","msg":"plain message","source":"x"}"#)
                == "plain message" else {
            return report(name, slug, false, "(extractErrorMessage lost its fallback for a line that isn't a JSON object)")
        }
        // Decoding turns rclone's escaped colour codes into real ESC sequences; none survive.
        guard SyncLogPatterns.stripANSICodes("\u{1B}[31mFailed to copy\u{1B}[0m: permission denied")
                == "Failed to copy: permission denied" else {
            return report(name, slug, false, "(a real ESC colour sequence survived stripANSICodes)")
        }
        // A non-empty mount point read through the pipeline (cleaned for display) keeps its bucket.
        guard TelemetryService.categorizeMountFailure(mountError(logText(olderAttempt))) == "mount_point_not_empty" else {
            return report(name, slug, false, "(a non-empty mount point read back from the log lost its bucket)")
        }
        // The VFS cache preflight refuses before rclone runs and writes no exit line.
        let refused = mountError(logText(olderAttempt, [
            "2026-11-12 03:40:00 - Starting mount",
            "2026-11-12 03:40:00 - Error: VFS cache directory not writable: /Volumes/Cache/rclone - refusing to mount uncached",
        ]))
        guard TelemetryService.categorizeMountFailure(refused) == "cache_dir_unwritable" else {
            return report(name, slug, false, "(a preflight refusal read \(refused.debugDescription))")
        }
        // An attempt the app gave up on while rclone still ran (attach timeout) has no exit line;
        // its errors still count, and an attempt that logged none borrows nothing from the last one.
        let stillRunning = mountError(logText(olderAttempt, [
            "2026-11-12 03:41:00 - Starting mount",
            #"{"time":"2026-11-12T03:41:30+01:00","level":"error","msg":"Failed to create file system for nas: dial tcp 10.0.0.5:445: i/o timeout","source":"cmd/cmd.go:301"}"#,
        ]))
        guard TelemetryService.categorizeMountFailure(stillRunning) == "timeout" else {
            return report(name, slug, false, "(an attempt with no exit line read \(stillRunning.debugDescription))")
        }
        let silent = mountError(logText(olderAttempt, [
            "2026-11-12 03:42:00 - Starting mount",
            "2026-11-12 03:42:00 - Mount backend: nfs (nfsmount)",
            // rclone's NFS server logs this at NOTICE on every start; it is not a failure.
            #"{"time":"2026-11-12T03:42:01+01:00","level":"notice","msg":"NFS Server running at 127.0.0.1:52311","source":"nfs/server.go:63"}"#,
        ]))
        guard silent == nil else {
            return report(name, slug, false, "(an attempt that logged no error borrowed \(silent.debugDescription))")
        }
        // go-nfs's exclusive-create notice is not a mount failure.
        let benign = mountError(logText(olderAttempt, [
            "2026-11-12 03:43:00 - Starting mount",
            #"{"time":"2026-11-12T03:43:01+01:00","level":"error","msg":"failing create to indicate lack of support for 'exclusive' mode.","source":"nfs.go:1"}"#,
            "2026-11-12 03:43:02 - Sync failed with exit code 1",
        ]))
        guard benign == nil else {
            return report(name, slug, false, "(the benign exclusive-create notice was read as the failure)")
        }

        // The poll decision maps to the same split as mountProfile's user-facing reason.
        guard SyncManager.mountFailureStage(for: .failedDead) == .agentExited,
              SyncManager.mountFailureStage(for: .failedTimeout) == .attachTimeout,
              SyncManager.mountFailureStage(for: .keepWaiting) == .attachTimeout,
              SyncManager.mountFailureStage(for: .established) == nil else {
            return report(name, slug, false, "(wrong mount.failure_stage for a poll decision)")
        }

        // Wiring, read from this run's own source.
        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              let telemetrySource = readSourceFile("Services/TelemetryService.swift") else {
            return report(name, slug, false, "(could not read source files)")
        }
        guard let mount = extractFunctionBody(startingAt: "    func mountProfile(_ profile: SyncProfile)", in: managerSource),
              let detached = mount.range(of: "await Task.detached(priority: .utility) {"),
              let read = mount.range(of: "SyncManager.readLastError(fromLogAt: logPath, mountRun: true)"),
              detached.upperBound <= read.lowerBound,
              let passed = mount.range(of: "errorMessage: failureMessage"),
              read.upperBound <= passed.lowerBound,
              mount.contains("failureStage: Self.mountFailureStage(for: decision)"),
              mount.contains("failureStage: .agentStart") else {
            return report(name, slug, false, "(mountProfile does not pass the stage and its attempt's log error, read off the main actor)")
        }
        guard let unmount = extractFunctionBody(startingAt: "    func unmountProfile(_ profile: SyncProfile)", in: managerSource),
              unmount.contains("failureStage: .detach"),
              unmount.contains("errorMessage: error.localizedDescription") else {
            return report(name, slug, false, "(unmountProfile does not pass the detach stage)")
        }
        guard let record = extractFunctionBody(startingAt: "    func recordMountOperation(", in: telemetrySource),
              record.contains("Self.mountFailureAttributes(failureStage: failureStage, errorMessage: errorMessage)"),
              record.contains("span.status = .error(description: errorType)"),
              !record.contains(".string(errorMessage"),
              !record.contains("description: errorMessage") else {
            return report(name, slug, false, "(recordMountOperation does not send only the bucket)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-TS3 — config.local_path_kind buckets a folder, never sends it

    private static func testSyncPathKind() -> Bool {
        let name = "AC-TS3", slug = "sync-path-kind"
        let home = "/Users/Me"
        let cases: [(String, String)] = [
            ("/Users/Me/Pictures", "pictures"),
            ("/users/me/PICTURES/", "pictures"),
            ("~/Pictures/Holiday/2024", "pictures"),
            ("//Users//Me//Pictures//", "pictures"),
            ("/Users/Me/Documents/../Pictures", "pictures"),
            ("~/Desktop", "desktop"),
            ("~/Documents/Work/Reports", "documents"),
            ("~/Downloads", "downloads"),
            ("~/Music/Logic", "music"),
            ("~/Movies", "movies"),
            ("~/Public/Drop Box", "public"),
            ("~/Library/Mobile Documents/com~apple~CloudDocs/Notes", "icloud_drive"),
            ("~/Library/CloudStorage/GoogleDrive-me@example.com/My Drive", "cloud_storage"),
            ("~/Library/Mail", "library"),
            ("/Users/Me/Library", "library"),
            ("~", "home_root"),
            ("/Users/Me", "home_root"),
            ("/users/me/", "home_root"),
            ("~/Code/project", "home_other"),
            ("~/PicturesArchive", "home_other"),
            ("/Volumes/SeagateHD/Kaiju", "external_volume"),
            ("/volumes/usb", "external_volume"),
            ("/Volumes", "other"),
            ("/Users/MeToo/Pictures", "other"),
            ("/tmp/sync", "other"),
            ("relative/folder", "other"),
            ("", "unknown"),
            ("   ", "unknown"),
        ]
        for (path, expected) in cases {
            let got = SyncPathKind.classify(localPath: path, homeDirectory: home)
            guard got == expected else {
                return report(name, slug, false, "(classify(\(path.debugDescription)) = \(got), expected \(expected))")
            }
        }
        // A trailing slash on the home directory itself changes nothing.
        guard SyncPathKind.classify(localPath: "/Users/Me/Pictures", homeDirectory: "/Users/Me/") == "pictures" else {
            return report(name, slug, false, "(a trailing slash on the home directory broke classification)")
        }
        let protectedKinds: [String] = ["desktop", "documents", "downloads", "icloud_drive", "library", "external_volume"]
        let unprotectedKinds: [String] = ["pictures", "music", "movies", "public", "cloud_storage", "home_root", "home_other", "other", "unknown"]
        for kind in protectedKinds where !SyncPathKind.isPrivacyProtected(kind) {
            return report(name, slug, false, "(\(kind) should be privacy-protected)")
        }
        for kind in unprotectedKinds where SyncPathKind.isPrivacyProtected(kind) {
            return report(name, slug, false, "(\(kind) should not be privacy-protected)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-TS4 — config.remote_type comes from rclone.conf, bucketed by an allowlist

    private static func testRemoteBackendType() -> Bool {
        let name = "AC-TS4", slug = "remote-backend-type"
        guard RemoteBackendType.bucket("drive") == "drive",
              RemoteBackendType.bucket("protondrive") == "protondrive",
              RemoteBackendType.bucket("SMB") == "smb",
              RemoteBackendType.bucket(" s3 ") == "s3",
              RemoteBackendType.bucket("my-private-backend") == "other",
              RemoteBackendType.bucket("") == "unknown",
              RemoteBackendType.bucket(nil) == "unknown" else {
            return report(name, slug, false, "(bucket mapped a known, unknown or missing type wrongly)")
        }
        for knownType in RemoteBackendType.knownTypes where RemoteBackendType.bucket(knownType) != knownType {
            return report(name, slug, false, "(known type \(knownType) was not reported as itself)")
        }

        let config = """
            # rclone.conf
            [gdrive]
            type = drive
            scope = drive
            token = {"access_token":"x","expiry":"2026-10-19T10:00:00Z"}

            [proton]
            client_id = abc
            type=protondrive

            [notype]
            user = me

            [future]
            type = some-future-backend

            [commented]
            # type = drive
            ; type = s3

            [nas-smb]
            host = nas.local
            type = smb
            """
        let reads: [(String, String?)] = [
            ("gdrive", "drive"),
            ("proton", "protondrive"),
            ("notype", nil),
            ("future", "some-future-backend"),
            ("commented", nil),
            ("nas-smb", "smb"),
            ("missing", nil),
            ("", nil),
        ]
        for (remote, expected) in reads {
            let got = RcloneConfigService.remoteType(named: remote, inConfig: config)
            guard got == expected else {
                return report(name, slug, false, "(remoteType(named: \(remote)) = \(String(describing: got)), expected \(String(describing: expected)))")
            }
        }

        var profile = sampleProfile()
        func types(_ rcloneConfig: String?) -> [String] {
            let pair = RemoteBackendType.types(for: profile, rcloneConfig: rcloneConfig)
            return [pair.primary, pair.fallback]
        }
        profile.rcloneRemote = "gdrive:"
        profile.fallbackRemote = ""
        let noFallback = types(config)
        profile.fallbackRemote = "nas-smb"
        let withFallback = types(config)
        profile.fallbackRemote = "nas-smb:"
        let withColonFallback = types(config)
        let unreadable = types(nil)
        profile.rcloneRemote = "future:"
        profile.fallbackRemote = "missing"
        let unknownTypes = types(config)
        guard noFallback == ["drive", "none"],
              withFallback == ["drive", "smb"],
              withColonFallback == ["drive", "smb"],
              unreadable == ["unknown", "unknown"],
              unknownTypes == ["other", "unknown"] else {
            return report(name, slug, false,
                          "(types(for:) gave \(noFallback) / \(withFallback) / \(withColonFallback) / \(unreadable) / \(unknownTypes))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-TS5 — the Sync progress attributes carry counts, never file names

    private static func testSyncProgressAttributes() -> Bool {
        let name = "AC-TS5", slug = "sync-progress-attributes"
        let profileId = UUID()
        let secretFile = "Projects/Top Secret/zz-ts5-distinctive-file-name.mov"
        let progress = SyncProgress(
            bytesTransferred: 123_456_789,
            totalBytes: 987_654_321,
            eta: 3_600,
            speed: 2_500_000.5,
            transfersDone: 41,
            totalTransfers: 977,
            checksDone: 1_234,
            totalChecks: 5_678,
            elapsedTime: 42.5,
            errors: 3,
            transferringFiles: [
                TransferringFile(name: secretFile, size: 1_000, bytes: 500, percentage: 50,
                                 speed: 10, speedAvg: nil, eta: 50),
            ],
            listedCount: 9_999
        )
        let attrs = TelemetryService.syncProgressAttributes(
            profileId: profileId, profileName: "Work", syncMode: .bisync,
            progress: progress, runAgeSeconds: 7_200)
        let values = attrs.mapValues { "\($0)" }
        let expected: [String: String] = [
            "synctray.profile.id": profileId.uuidString,
            "synctray.profile.name": "Work",
            "sync.mode": "bisync",
            "sync.progress.has_stats": "true",
            "sync.run_age_s": "7200.0",
            "sync.progress.bytes_transferred": "123456789",
            "sync.progress.bytes_total": "987654321",
            "sync.progress.transfers_done": "41",
            "sync.progress.transfers_total": "977",
            "sync.progress.checks_done": "1234",
            "sync.progress.checks_total": "5678",
            "sync.progress.errors": "3",
            "sync.progress.speed_bps": "2500000.5",
            "sync.progress.eta_s": "3600",
            "sync.progress.elapsed_s": "42.5",
            "sync.progress.listed": "9999",
        ]
        guard values == expected else {
            return report(name, slug, false, "(attributes were \(values.sorted(by: { $0.key < $1.key })))")
        }
        // No value is, or contains, a file being transferred — whole path or base name.
        let baseName = (secretFile as NSString).lastPathComponent
        guard !values.values.contains(where: { $0 == secretFile || $0.contains(baseName) || $0.contains("Top Secret") }) else {
            return report(name, slug, false, "(an attribute carried a transferring file's name)")
        }

        // Before rclone's first stats line: has_stats false, no counts, no run age when unknown.
        let bare = TelemetryService.syncProgressAttributes(
            profileId: profileId, profileName: "Work", syncMode: .sync,
            progress: nil, runAgeSeconds: nil).mapValues { "\($0)" }
        guard bare == [
            "synctray.profile.id": profileId.uuidString,
            "synctray.profile.name": "Work",
            "sync.mode": "sync",
            "sync.progress.has_stats": "false",
        ] else {
            return report(name, slug, false, "(attributes without stats were \(bare.sorted(by: { $0.key < $1.key })))")
        }

        // Optional fields rclone hasn't reported yet are left out, not zero-filled.
        let partial = SyncProgress(bytesTransferred: 1, totalBytes: 2, eta: nil, speed: nil,
                                   transfersDone: 0, totalTransfers: 0)
        let partialKeys = Set(TelemetryService.syncProgressAttributes(
            profileId: profileId, profileName: "Work", syncMode: .bisync,
            progress: partial, runAgeSeconds: nil).keys)
        guard partialKeys.isDisjoint(with: ["sync.progress.speed_bps", "sync.progress.eta_s",
                                            "sync.progress.elapsed_s", "sync.progress.listed", "sync.run_age_s"]),
              partialKeys.contains("sync.progress.bytes_total") else {
            return report(name, slug, false, "(nil optional progress fields were emitted: \(partialKeys.sorted()))")
        }

        // Every profile state has a bounded label; a paused profile is "paused" whatever its state.
        let labels: [(SyncState, Bool, String)] = [
            (.idle, false, "idle"),
            (.syncing, false, "syncing"),
            (.paused, false, "paused"),
            (.error("Exit code 1: /Users/me/Sync/x"), false, "error"),
            (.driveNotMounted, false, "drive_not_mounted"),
            (.notConfigured, false, "not_configured"),
            (.error("boom"), true, "paused"),
        ]
        for (syncState, paused, label) in labels {
            let got = TelemetryService.profileStateLabel(syncState, isPaused: paused)
            guard got == label else {
                return report(name, slug, false, "(profileStateLabel(\(syncState), \(paused)) = \(got), expected \(label))")
            }
        }
        return report(name, slug, true)
    }

    // MARK: - AC-TS6 — a failed sync run counts once, though it reports its failure twice

    private static func testSyncFailureCountedOnce() -> Bool {
        let name = "AC-TS6", slug = "sync-failure-counted-once"
        let window = TelemetryService.duplicateSyncFailureWindow
        let failedAt = Date(timeIntervalSince1970: 1_800_000_000)

        // The decision: a repeat inside the window is the same run's; anything else counts.
        let cases: [(lastFailureAt: Date?, now: Date, duplicate: Bool, label: String)] = [
            (nil, failedAt, false, "no failure recorded yet"),
            (failedAt, failedAt, true, "both end lines read in the same poll"),
            (failedAt, failedAt.addingTimeInterval(5), true, "the second end line read one idle poll later"),
            (failedAt, failedAt.addingTimeInterval(window - 0.001), true, "just inside the window"),
            (failedAt, failedAt.addingTimeInterval(window), false, "at the end of the window"),
            (failedAt, failedAt.addingTimeInterval(30 * 60), false, "the next scheduled run"),
            (failedAt, failedAt.addingTimeInterval(-1), false, "a clock that stepped backwards"),
        ]
        for c in cases {
            let got = TelemetryService.isDuplicateSyncFailure(lastFailureAt: c.lastFailureAt, now: c.now)
            guard got == c.duplicate else {
                return report(name, slug, false, "(\(c.label): isDuplicateSyncFailure = \(got), expected \(c.duplicate))")
            }
        }
        // LogWatcher polls every 5 s when a profile isn't syncing, so a run's second end line
        // can be read one poll after the first; a shorter window would count it again.
        guard window > 5 else {
            return report(name, slug, false, "(duplicateSyncFailureWindow is \(window) s, not longer than LogWatcher's 5 s idle poll)")
        }

        // Wiring, read from this run's own source next to this file (the AC-C5 technique):
        // recordSyncFailed decides before it records any metric and remembers the failure it
        // counted; a run start and a success both forget it.
        let telemetryPath = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("TelemetryService.swift").path
        guard let source = try? String(contentsOfFile: telemetryPath, encoding: .utf8) else {
            return report(name, slug, false, "(could not read TelemetryService.swift to verify the wiring)")
        }
        // A method's body: from its signature to the closing brace at member indentation.
        func body(of signature: String) -> Substring? {
            guard let start = source.range(of: signature) else { return nil }
            let rest = source[start.upperBound...]
            guard let end = rest.range(of: "\n    }\n") else { return nil }
            return rest[..<end.lowerBound]
        }
        func offset(of needle: String, in text: Substring) -> String.Index? {
            text.range(of: needle)?.lowerBound
        }

        guard let failed = body(of: "func recordSyncFailed("),
              let check = offset(of: "Self.isDuplicateSyncFailure(", in: failed) else {
            return report(name, slug, false, "(recordSyncFailed does not call isDuplicateSyncFailure)")
        }
        // The metrics are recorded by finishSyncFailure — at once, or once the run's exit code
        // arrives (AC-TS8) — so recordSyncFailed decides before it reaches either path.
        for step in ["finishSyncFailure(", "pendingSyncFailures[profileId] ="] {
            guard let reached = offset(of: step, in: failed), check < reached else {
                return report(name, slug, false, "(recordSyncFailed reaches \(step) before deciding the failure is not a repeat)")
            }
        }
        guard let finish = body(of: "func finishSyncFailure(") else {
            return report(name, slug, false, "(could not find finishSyncFailure)")
        }
        for metric in ["syncCompletedCounter?.add", "syncErrorCounter?.add", "syncDurationHistogram?.record"] {
            guard finish.contains(metric), !failed.contains(metric) else {
                return report(name, slug, false, "(\(metric) is no longer recorded only by finishSyncFailure)")
            }
        }
        guard failed.contains("lastSyncFailureAt[profileId] = now") else {
            return report(name, slug, false, "(recordSyncFailed does not remember the failure it counted)")
        }

        guard let started = body(of: "func recordSyncStarted("),
              let reset = offset(of: "lastSyncFailureAt[profileId] = nil", in: started),
              let tracerGuard = offset(of: "guard let tracer", in: started),
              reset < tracerGuard else {
            return report(name, slug, false, "(recordSyncStarted does not forget the last failure before its tracer guard)")
        }
        guard let completed = body(of: "func recordSyncCompleted("),
              completed.contains("lastSyncFailureAt[profileId] = nil") else {
            return report(name, slug, false, "(recordSyncCompleted does not forget the last failure)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-TS8 — a stopped run is `interrupted`, and a failure carries the script's real exit code

    /// A run a stop signal ended (Ctrl-C on `synctray sync`: 141, rclone dying of SIGPIPE once
    /// the group signal killed its `tee`; rclone itself terminated or killed: 143 / 137) was
    /// counted as an ordinary failure, mostly `error.type=other`, and every failed bisync's span said
    /// `sync.exit_code=1`: telemetry recorded rclone's own "Failed to bisync" notice, which
    /// states no exit code (`LogParser` stands in 1), and dropped the script's "Bisync failed
    /// with exit code N" as the run's repeated end line. Now a failure that states no exit
    /// code is held until that line supplies one (or `duplicateSyncFailureWindow` passes), and
    /// a stop signal's exit code, or rclone's cancellation wording, is `interrupted`.
    private static func testStoppedRunTelemetry() -> Bool {
        let name = "AC-TS8", slug = "stopped-run-interrupted-exit-code"

        // Stop signals are a stop; rclone's own codes and crash signals are not.
        for code in [129, 130, 137, 141, 143] where !SyncLogPatterns.isStopSignalExitCode(code) {
            return report(name, slug, false, "(exit code \(code) is not read as a stop signal)")
        }
        for code in [-1, 0, 1, 2, 3, 7, 9, 10, 128, 134, 139, 144, 255] where SyncLogPatterns.isStopSignalExitCode(code) {
            return report(name, slug, false, "(exit code \(code) is read as a stop signal)")
        }

        // A failure's bucket: a stop signal's exit code first, then the run's first error.
        let denied = "Failed to copy: open /Users/me/Sync/a.txt: permission denied"
        let failures: [(message: String?, exitCode: Int?, expected: String, label: String)] = [
            (denied, 141, "interrupted", "rclone died of SIGPIPE: the group signal killed its tee (Ctrl-C)"),
            (denied, 143, "interrupted", "rclone itself got SIGTERM"),
            (denied, 130, "interrupted", "rclone itself got SIGINT"),
            (nil, 137, "interrupted", "rclone SIGKILLed with no error logged"),
            (denied, 1, "permission_denied", "an ordinary failure"),
            (denied, nil, "permission_denied", "no exit code stated"),
            ("Bisync critical error: out of sync - must run --resync", 139, "out_of_sync", "a crash signal is not a stop"),
            (nil, nil, "unknown", "nothing known"),
        ]
        for f in failures {
            let got = TelemetryService.categorizeSyncFailure(message: f.message, exitCode: f.exitCode)
            guard got == f.expected else {
                return report(name, slug, false, "(\(f.label): categorizeSyncFailure = \(got), expected \(f.expected))")
            }
        }

        // rclone's cancellation wording that reaches categorizeError (cmd/bisync/operations.go),
        // ahead of the critical check, whose "resync" would otherwise claim bisync's interrupted
        // notice. rclone's "Signal received:" (INFO) and bisync's "Graceful shutdown failed."
        // reach it on no path, so they are not matched.
        let messages: [(String, String)] = [
            ("Failed to copy: Post \"https://www.googleapis.com/upload\": context canceled", "interrupted"),
            ("Bisync interrupted. Must run --resync to recover.", "interrupted"),
            // A deadline is a timeout, not a stop.
            ("Failed to copy: context deadline exceeded", "timeout"),
            ("Bisync critical error: out of sync - must run --resync", "out_of_sync"),
        ]
        for (message, expected) in messages {
            let got = TelemetryService.categorizeError(message)
            guard got == expected else {
                return report(name, slug, false, "(categorizeError(\(message.debugDescription)) = \(got), expected \(expected))")
            }
        }

        // The path that keeps "bisync interrupted" live: bisync logs it at NOTICE, which
        // LogParser never surfaces as an error, but readLastErrorFromLog (a run the app picked
        // up from its lock) admits NOTICE lines and stores it as the profile's error, which
        // `Profile status` categorizes. Read it back the way that scan does.
        let interruptedNotice = #"{"time":"2026-10-25T17:43:58.120+01:00","level":"notice","msg":"Bisync interrupted. Must run --resync to recover.","source":"bisync/operations.go:167"}"#
        guard let noticeMsg = SyncLogPatterns.extractErrorMessage(from: interruptedNotice),
              TelemetryService.categorizeError(
                  SyncLogPatterns.cleanErrorMessage(SyncLogPatterns.stripANSICodes(noticeMsg))) == "interrupted" else {
            return report(name, slug, false, "(bisync's interrupted notice, read back as a stored error, is not interrupted)")
        }

        // Which end line states an exit code: the script's own, never rclone's notice.
        let parser = LogParser()
        guard let scriptEvent = parser.parse(line: "2026-10-25 17:44:01 - Bisync failed with exit code 143"),
              case .syncFailed(let parsedCode, _) = scriptEvent.type, parsedCode == 143,
              SyncLogPatterns.extractExitCode(from: scriptEvent.rawLine) == 143 else {
            return report(name, slug, false, "(the script's end line no longer states its exit code)")
        }
        let notice: [String: Any] = ["level": "notice", "msg": "Failed to bisync: bisync aborted",
                                     "source": "bisync/cmd.go:303", "time": "2026-10-25T17:44:00.9+01:00"]
        guard let noticeData = try? JSONSerialization.data(withJSONObject: notice),
              let noticeLine = String(data: noticeData, encoding: .utf8),
              let noticeEvent = parser.parse(line: noticeLine),
              case .syncFailed = noticeEvent.type,
              SyncLogPatterns.extractExitCode(from: noticeEvent.rawLine) == nil else {
            return report(name, slug, false, "(rclone's notice is read as stating an exit code)")
        }

        // Wiring, read from this build's own source.
        guard let telemetry = readSourceFile("Services/TelemetryService.swift"),
              let manager = readSourceFile("Services/SyncManager.swift") else {
            return report(name, slug, false, "(could not read source files)")
        }
        guard let failed = extractFunctionBody(startingAt: "func recordSyncFailed(", in: telemetry),
              let known = failed.range(of: "if let exitCode {"),
              let finishNow = failed.range(of: "finishSyncFailure(profileId: profileId, failure, exitCode: exitCode)",
                                           range: known.upperBound..<failed.endIndex),
              let held = failed.range(of: "pendingSyncFailures[profileId] = (failure, timeout)",
                                      range: finishNow.upperBound..<failed.endIndex),
              failed[held.upperBound...].contains(
                "DispatchQueue.main.asyncAfter(deadline: .now() + Self.duplicateSyncFailureWindow, execute: timeout)") else {
            return report(name, slug, false, "(recordSyncFailed no longer holds a failure that states no exit code for the window)")
        }
        guard let finish = extractFunctionBody(startingAt: "func finishSyncFailure(", in: telemetry),
              finish.contains("Self.categorizeSyncFailure(message: errorMessage, exitCode: exitCode)"),
              finish.contains("if let exitCode {\n                span.setAttribute(key: \"sync.exit_code\""),
              finish.contains("if let exitCode {\n                logAttributes[\"sync.exit_code\"]") else {
            return report(name, slug, false, "(finishSyncFailure no longer buckets by exit code, or writes sync.exit_code when none is known)")
        }
        // Every path that ends the span or starts the next run records a held failure first.
        let flushedBefore: [(String, String)] = [
            ("func recordSyncStarted(", "activeSyncSpans.removeValue"),
            ("func recordSyncCompleted(", "activeSyncSpans.removeValue"),
            ("func recordSyncSkipped(", "activeSyncSpans.removeValue"),
            ("func shutdown()", "for (_, span) in activeSyncSpans"),
        ]
        for (marker, spanEnd) in flushedBefore {
            guard let fn = extractFunctionBody(startingAt: marker, in: telemetry),
                  let flush = fn.range(of: "flushPendingSyncFailure("),
                  let ends = fn.range(of: spanEnd),
                  flush.upperBound <= ends.lowerBound else {
                return report(name, slug, false, "(\(marker) can end the span before recording a held failure)")
            }
        }
        guard let forget = extractFunctionBody(startingAt: "func forgetLastSyncFailure(", in: telemetry),
              forget.contains("flushPendingSyncFailure(profileId: profileId, exitCode: nil)") else {
            return report(name, slug, false, "(a recovery run's start no longer records the last run's held failure)")
        }
        // The app gives telemetry only an exit code the line states, and completes the held
        // failure from the run's repeated end line before it remembers a new one.
        guard let failedCase = manager.range(of: "case .syncFailed(let exitCode, let message):"),
              let caseEnd = manager.range(of: "case .transportChanged(", range: failedCase.upperBound..<manager.endIndex) else {
            return report(name, slug, false, "(could not find the syncFailed case)")
        }
        let caseBody = manager[failedCase.upperBound..<caseEnd.lowerBound]
        guard caseBody.contains("let statedExitCode = SyncLogPatterns.extractExitCode(from: event.rawLine)"),
              caseBody.contains("exitCode: statedExitCode,"),
              let repeatBlock = caseBody.range(of: "if handling != .handle {"),
              let completes = caseBody.range(
                of: "TelemetryService.shared.recordSyncFailureExitCode(profileId: profileId, exitCode: statedExitCode)",
                range: repeatBlock.upperBound..<caseBody.endIndex),
              let remember = caseBody.range(of: "lastHandledSyncFailureAt[profileId] = failureHandledAt"),
              repeatBlock.upperBound <= completes.lowerBound,
              completes.upperBound <= remember.lowerBound else {
            return report(name, slug, false, "(syncFailed no longer gives telemetry the stated exit code, or the repeated end line's)")
        }
        // A stopped run's line still completes a failure recorded before the stop.
        guard let stated = caseBody.range(of: "let statedExitCode = SyncLogPatterns.extractExitCode(from: event.rawLine)"),
              let stopped = caseBody.range(of: "if wasRunAborted(for: profileId) {"),
              let handsOn = caseBody.range(
                of: "TelemetryService.shared.recordSyncFailureExitCode(profileId: profileId, exitCode: statedExitCode)",
                range: stopped.upperBound..<caseBody.endIndex),
              let skipped = caseBody.range(of: "TelemetryService.shared.recordSyncSkipped(",
                                           range: stopped.upperBound..<caseBody.endIndex),
              stated.upperBound <= stopped.lowerBound,
              handsOn.upperBound <= skipped.lowerBound else {
            return report(name, slug, false, "(a stopped run's end line no longer completes the failure held before the stop)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SF1 — a failed run is handled once in the app, though it reports its failure twice

    /// The app-side half of AC-TS6 (#122): the run's second end line must not set the error
    /// again, send a second "Sync failed" notification, or record the failure again — but it
    /// must still retry an auto-fix the exiting run's own lock refused.
    private static func testSyncFailureHandledOnce() -> Bool {
        let name = "AC-SF1", slug = "sync-failure-handled-once"
        let window = TelemetryService.duplicateSyncFailureWindow
        let failedAt = Date(timeIntervalSince1970: 1_800_000_000)

        let cases: [(lastHandledAt: Date?, autoFix: AutoFixOutcome?, now: Date,
                     expected: SyncManager.SyncFailureHandling, label: String)] = [
            (nil, nil, failedAt, .handle, "no failure handled yet"),
            (failedAt, nil, failedAt, .ignore, "both end lines read together, no auto-fix tried"),
            (failedAt, .triggered, failedAt.addingTimeInterval(1), .ignore, "auto-fix already started"),
            (failedAt, .gaveUpBackoff, failedAt.addingTimeInterval(1), .ignore, "auto-fix gave up"),
            (failedAt, .notApplicable, failedAt.addingTimeInterval(1), .ignore, "auto-fix off or not bisync"),
            (failedAt, .blockedAlreadyRunning, failedAt.addingTimeInterval(1), .retryAutoFixOnly,
             "auto-fix refused while the failing run still held its lock"),
            (failedAt, .blockedAlreadyRunning, failedAt.addingTimeInterval(window), .handle, "at the end of the window"),
            (failedAt, .triggered, failedAt.addingTimeInterval(30 * 60), .handle, "the next scheduled run"),
            (failedAt, nil, failedAt.addingTimeInterval(-1), .handle, "a clock that stepped backwards"),
        ]
        for c in cases {
            let got = SyncManager.syncFailureHandling(lastHandledAt: c.lastHandledAt, autoFixOutcome: c.autoFix, now: c.now)
            guard got == c.expected else {
                return report(name, slug, false, "(\(c.label): syncFailureHandling = \(got), expected \(c.expected))")
            }
        }

        // Wiring in processLogEvent, read from this build's own source.
        guard let source = readSourceFile("Services/SyncManager.swift"),
              let handler = source.range(of: "private func processLogEvent(") else {
            return report(name, slug, false, "(could not read SyncManager.processLogEvent)")
        }
        func caseBody(from start: String, to end: String) -> Substring? {
            guard let s = source.range(of: start, range: handler.upperBound..<source.endIndex),
                  let e = source.range(of: end, range: s.upperBound..<source.endIndex) else { return nil }
            return source[s.upperBound..<e.lowerBound]
        }
        guard let started = caseBody(from: "case .syncStarted:", to: "case .syncCompleted:"),
              let completed = caseBody(from: "case .syncCompleted:", to: "case .syncFailed("),
              let failed = caseBody(from: "case .syncFailed(let exitCode, let message):", to: "case .transportChanged(") else {
            return report(name, slug, false, "(could not find the syncStarted / syncCompleted / syncFailed cases)")
        }
        guard started.contains("lastHandledSyncFailureAt[profileId] = nil"),
              completed.contains("lastHandledSyncFailureAt[profileId] = nil") else {
            return report(name, slug, false, "(a run start or a success no longer forgets the failure last handled)")
        }
        guard let decision = failed.range(of: "Self.syncFailureHandling("),
              let skip = failed.range(of: "if handling != .handle {", range: decision.upperBound..<failed.endIndex),
              let remember = failed.range(of: "lastHandledSyncFailureAt[profileId] = failureHandledAt",
                                          range: skip.upperBound..<failed.endIndex),
              failed[skip.upperBound..<remember.lowerBound].contains("break") else {
            return report(name, slug, false, "(syncFailed does not skip a repeated failure before remembering this one)")
        }
        for effect in ["TelemetryService.shared.recordSyncFailed(", "notificationService.notifySyncError("] {
            guard let at = failed.range(of: effect), remember.upperBound <= at.lowerBound else {
                return report(name, slug, false, "(syncFailed reaches \(effect) before deciding the failure is not a repeat)")
            }
        }
        // A new failure sets the error after the check; the repeat may only correct the exit
        // code of an error already shown (rclone's notice has none), never raise one.
        let repeatBlock = failed[skip.upperBound..<remember.lowerBound]
        guard failed.range(of: "profileStates[profileId] = .error(", range: remember.upperBound..<failed.endIndex) != nil,
              !repeatBlock.contains("profileStates[profileId] = .error(")
                || repeatBlock.contains("if exitCode > 0, case .error = profileStates[profileId] {") else {
            return report(name, slug, false,
                "(syncFailed sets the error before deciding the failure is not a repeat, or the repeat raises an error that was not shown)")
        }
        // Every auto-fix attempt from this handler records what it did, or the repeat cannot
        // tell a refused attempt from one that started.
        let calls = failed.components(separatedBy: "triggerAutoFix(").count - 1
        let stored = failed.components(separatedBy: "lastSyncFailureAutoFix[profileId] = triggerAutoFix(").count - 1
        guard calls >= 2, calls == stored else {
            return report(name, slug, false,
                "(\(calls) auto-fix call(s) in syncFailed, \(stored) storing the outcome; expected the retry and the first attempt to both store it)")
        }
        guard let trigger = extractFunctionBody(startingAt: "func triggerAutoFix(for profile: SyncProfile)", in: source),
              let blockedLog = trigger.range(of: "result: \"blocked_already_running\""),
              let blockedReturn = trigger.range(of: "return .blockedAlreadyRunning"),
              blockedLog.upperBound <= blockedReturn.lowerBound else {
            return report(name, slug, false, "(triggerAutoFix no longer reports a refused attempt as .blockedAlreadyRunning)")
        }
        // An app-launched recovery run logs no start line, so starting one forgets the last
        // failure — except auto-fix, which starts while that failure's end lines still arrive.
        guard let begin = extractFunctionBody(startingAt: "func beginExclusiveRun(for profile: SyncProfile", in: source),
              let notAutoFix = begin.range(of: "if source != .autoFix {"),
              let forget = begin.range(of: "lastHandledSyncFailureAt[profile.id] = nil",
                                       range: notAutoFix.upperBound..<begin.endIndex),
              let granted = begin.range(of: "abortSuppressUntil[profile.id] = nil"),
              granted.upperBound <= notAutoFix.lowerBound,
              !begin[notAutoFix.upperBound..<forget.lowerBound].contains("}"),
              begin[notAutoFix.upperBound...].prefix(400).contains("TelemetryService.shared.forgetLastSyncFailure(profileId: profile.id)") else {
            return report(name, slug, false, "(beginExclusiveRun no longer forgets the last failure — in the app and in telemetry — for a recovery run, or does it for auto-fix too)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-AF1 — auto-fix stops when its resyncs succeed but never stick

    /// #123: an auto-fix `--resync` succeeded every time while the next scheduled bisync failed
    /// the same check-sync, for days; the 5-minute backoff never tripped and every resync
    /// success reset it. A recurrence is an out-of-sync failure after a resync success with no
    /// normal success in between; after `AutoFixRecurrence.limit` auto-fix stops, the profile
    /// keeps an error naming the file, and only a normal success re-arms it.
    private static func testAutoFixRecurringResync() -> Bool {
        let name = "AC-AF1", slug = "auto-fix-recurring-resync"
        guard AutoFixRecurrence.limit == 2 else {
            return report(name, slug, false, "(recurrence limit is \(AutoFixRecurrence.limit), expected 2)")
        }
        // The loop from the issue: resync ok → fail → resync ok → fail → give up.
        var count = 0
        var trace: [String] = []
        for resyncSucceeded in [false, true, true] {
            let step = AutoFixRecurrence.next(previous: count, resyncSucceededSinceLastFailure: resyncSucceeded)
            count = step.count
            trace.append("\(step.count)\(step.giveUp ? "!" : "")")
        }
        guard trace == ["0", "1", "2!"] else {
            return report(name, slug, false, "(recurrence trace \(trace), expected [0, 1, 2!])")
        }
        // Failures with no resync success in between (auto-fix refused, or the resync itself
        // failed) are not recurrences, and do not reset the count.
        let noResync = AutoFixRecurrence.next(previous: 1, resyncSucceededSinceLastFailure: false)
        guard noResync.count == 1, !noResync.giveUp else {
            return report(name, slug, false, "(a failure without a resync success changed the count: \(noResync))")
        }

        // The error names the file rclone reported, taken from the JSON line's `object`.
        let rawLine = #"{"level":"error","msg":"Path1 file not found in Path2","object":"Docs/a b.pages","objectType":"string","source":"bisync/checksync.go:1","time":"2026-10-22T17:33:00.000000+02:00"}"#
        let mismatch = AutoFixRecurrence.mismatchDescription(message: "Path1 file not found in Path2", rawLine: rawLine)
        guard mismatch == "Path1 file not found in Path2: Docs/a b.pages",
              AutoFixRecurrence.mismatchDescription(message: "Path2 file not found in Path1", rawLine: "not json")
                == "Path2 file not found in Path1" else {
            return report(name, slug, false, "(check-sync mismatch description wrong: \(mismatch))")
        }
        let withFile = AutoFixRecurrence.errorMessage(recurrences: 2, mismatch: mismatch)
        let withoutFile = AutoFixRecurrence.errorMessage(recurrences: 2, mismatch: nil)
        // "out of sync" in the text keeps the error banner's Fix Sync Issues button
        // (detectErrorAction) and the heartbeat's `out_of_sync` category; it cannot re-arm
        // auto-fix, which stays suppressed until a normal success.
        guard withFile.contains("Docs/a b.pages"), withFile.contains("Fix Sync Issues"),
              !withoutFile.contains("nil"), withoutFile.contains("sync log"),
              withFile.contains("out of sync"), withoutFile.contains("out of sync"),
              TelemetryService.categorizeError(withFile) == "out_of_sync" else {
            return report(name, slug, false, "(give-up error text wrong: \(withFile) / \(withoutFile))")
        }
        guard SyncLogPatterns.isCheckSyncMismatch("Path1 file not found in Path2"),
              SyncLogPatterns.isCheckSyncMismatch("Path2 file not found in Path1"),
              !SyncLogPatterns.isCheckSyncMismatch("directory not found") else {
            return report(name, slug, false, "(isCheckSyncMismatch misses bisync's check-sync lines)")
        }
        // The auto-fix start line still opens a run, and is told apart from a normal start.
        let autoFixStart = "2026-10-22 17:35:00 - \(SyncLogPatterns.autoFixResyncStartLine)"
        guard SyncLogPatterns.isSyncStarted(autoFixStart),
              SyncLogPatterns.isAutoFixResyncStart(autoFixStart),
              !SyncLogPatterns.isAutoFixResyncStart("2026-10-22 17:35:00 - Starting bisync") else {
            return report(name, slug, false, "(the auto-fix resync start line is not recognised)")
        }

        // Wiring, read from this build's source.
        guard let source = readSourceFile("Services/SyncManager.swift"),
              let detailSource = readSourceFile("Views/Settings/ProfileDetailView.swift"),
              let handler = source.range(of: "private func processLogEvent(") else {
            return report(name, slug, false, "(could not read the sources)")
        }
        func caseBody(from start: String, to end: String) -> Substring? {
            guard let s = source.range(of: start, range: handler.upperBound..<source.endIndex),
                  let e = source.range(of: end, range: s.upperBound..<source.endIndex) else { return nil }
            return source[s.upperBound..<e.lowerBound]
        }
        guard let started = caseBody(from: "case .syncStarted:", to: "case .syncCompleted:"),
              let completed = caseBody(from: "case .syncCompleted:", to: "case .syncFailed("),
              let failed = caseBody(from: "case .syncFailed(let exitCode, let message):", to: "case .transportChanged("),
              let errorCase = caseBody(from: "case .errorMessage(let message):", to: "case .driveNotMounted:") else {
            return report(name, slug, false, "(could not find the processLogEvent cases)")
        }
        guard started.contains("SyncLogPatterns.isAutoFixResyncStart(event.rawLine)"),
              errorCase.contains("SyncLogPatterns.isCheckSyncMismatch(message)") else {
            return report(name, slug, false, "(a run's start no longer records whether it is the auto-fix resync, or check-sync files are not kept)")
        }
        // Only a normal success re-arms auto-fix: suppression and recurrence resets sit in the
        // else branch of the auto-fix-resync check, and the resync's own success records itself
        // (and, like every success, clears the backoff's attempts).
        guard let resyncCheck = completed.range(of: "if autoFixResyncRunning.remove(profileId) != nil {"),
              let elseBranch = completed.range(of: "} else {", range: resyncCheck.upperBound..<completed.endIndex),
              completed[resyncCheck.upperBound..<elseBranch.lowerBound].contains("autoFixResyncSucceeded.insert(profileId)") else {
            return report(name, slug, false, "(syncCompleted no longer tells the auto-fix resync's success apart)")
        }
        for reset in ["autoFixSuppressed.remove(profileId)", "autoFixRecurrences[profileId] = nil",
                      "autoFixGaveUpRecurring.remove(profileId)"] {
            guard let at = completed.range(of: reset), elseBranch.upperBound <= at.lowerBound else {
                return report(name, slug, false, "(\(reset) is not limited to a normal success)")
            }
        }
        // The backoff's attempt list clears on every success, the resync's included, or a
        // short sync interval trips the backoff before the recurrence limit.
        guard let attemptsReset = completed.range(of: "autoFixAttempts[profileId] = nil"),
              attemptsReset.upperBound <= resyncCheck.lowerBound else {
            return report(name, slug, false, "(the backoff's attempt list is no longer cleared on every success)")
        }
        guard let trigger = extractFunctionBody(startingAt: "func triggerAutoFix(for profile: SyncProfile)", in: source),
              let suppressedGuard = trigger.range(of: "guard !autoFixSuppressed.contains(profileId) else {"),
              let recurrenceCheck = trigger.range(of: "AutoFixRecurrence.next("),
              let backoff = trigger.range(of: "attempts.append(now)"),
              suppressedGuard.upperBound <= recurrenceCheck.lowerBound, recurrenceCheck.upperBound <= backoff.lowerBound,
              let gaveUp = trigger.range(of: "result: \"gave_up_recurring\""),
              let gaveUpReturn = trigger.range(of: "return .gaveUpRecurring"),
              gaveUp.upperBound <= gaveUpReturn.lowerBound,
              trigger.contains("result: resyncDidNotStick ? \"recurred\" : \"triggered\""),
              trigger.contains("notificationService.notifyAutoFixGaveUpRecurring(") else {
            return report(name, slug, false, "(triggerAutoFix no longer checks for a recurring resync before its backoff)")
        }
        // A failure's auto-fix refused by a live lock gets a delayed retry, from every call site.
        let afterCalls = failed.components(separatedBy: "= triggerAutoFix(for: currentProfile)").dropFirst()
        let calls = afterCalls.count
        let retries = afterCalls.filter {
            $0.drop(while: { $0.isWhitespace }).hasPrefix("scheduleAutoFixLockRetryIfRefused(for: profileId)")
        }.count
        guard calls >= 2, calls == retries else {
            return report(name, slug, false, "(\(calls) auto-fix call(s) in syncFailed, \(retries) followed by the delayed lock retry)")
        }
        // Both resync paths split the extra flags like the script does (AC-AF2 checks parity).
        guard let resync = extractFunctionBody(startingAt: "private func performResync(", in: source),
              resync.contains("SyncSetupService.splitAdditionalFlags(additionalFlags)"),
              !resync.contains("components(separatedBy: .whitespaces)"),
              detailSource.contains("SyncSetupService.splitAdditionalFlags(capturedAdditionalFlags)"),
              !detailSource.contains("capturedAdditionalFlags.components(separatedBy: .whitespaces)") else {
            return report(name, slug, false, "(a resync path still splits additionalRcloneFlags on whitespace)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-AF2 — the app splits additionalRcloneFlags exactly as the sync script does

    /// The auto-fix and editor resyncs used to split the extra flags on whitespace while the
    /// script uses shlex + `~` / `$VAR` expansion, so the resync ran different filters than the
    /// scheduled bisync it was repairing (#123). Runs the script's real splitter through the
    /// dry-run seam and compares its argv with `SyncSetupService.splitAdditionalFlags`.
    private static func testAdditionalFlagsSplitParity() -> Bool {
        let name = "AC-AF2", slug = "additional-flags-split-parity"
        let fm = FileManager.default
        let root = "\(selfTestRoot)/af2-\(UUID().uuidString)"
        let local = "\(root)/mnt", cache = "\(root)/cache", target = "\(root)/remote-target"
        for dir in [local, cache, target] {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        let rcloneConfig = aliasRcloneConfig(name: "synology", path: target)
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()

        // Direct expectations first, so the two splitters cannot agree on a wrong answer.
        let expectations: [(flags: String, args: [String])] = [
            ("--exclude \"some dir/**\" --filter-from ~/x.txt", ["--exclude", "some dir/**", "--filter-from", "\(home)/x.txt"]),
            ("--log-file=~/y.log --exclude 'a b' --exclude a\\ b", ["--log-file=\(home)/y.log", "--exclude", "a b", "--exclude", "a b"]),
            ("--exclude \"c\\\"d\" --exclude \"e\\f\"", ["--exclude", "c\"d", "--exclude", "e\\f"]),
            ("--exclude \"$HOME/q\" --exclude '${HOME}/r' --exclude $SYNCTRAY_AF2_UNSET_VAR",
             ["--exclude", "\(home)/q", "--exclude", "\(home)/r", "--exclude", "$SYNCTRAY_AF2_UNSET_VAR"]),
            ("--bwlimit 10M  \t --transfers=8 --exclude x\"y\"'z'", ["--bwlimit", "10M", "--transfers=8", "--exclude", "xyz"]),
        ]
        for e in expectations {
            guard let got = SyncSetupService.splitAdditionalFlags(e.flags), got == e.args else {
                return report(name, slug, false, "(splitAdditionalFlags(\(e.flags)) = \(String(describing: SyncSetupService.splitAdditionalFlags(e.flags))), expected \(e.args))")
            }
        }
        for malformed in ["--exclude \"unterminated", "--exclude 'open", "--exclude trailing\\"] {
            guard SyncSetupService.splitAdditionalFlags(malformed) == nil else {
                return report(name, slug, false, "(\(malformed) split instead of being refused, as the script refuses it)")
            }
        }

        // Parity with the script's own splitter: same tokens, nothing added or dropped.
        var baseline = mountFixtureProfile(localPath: local, cachePath: cache)
        baseline.additionalRcloneFlags = ""
        defer { try? fm.removeItem(atPath: baseline.cacheOnlyConfigPath) }
        let base = dryRunMountScript(profile: baseline, rcloneConfig: rcloneConfig)
        guard base.exitCode == 0, !base.args.isEmpty else {
            return report(name, slug, false, "(baseline dry run failed: exit=\(base.exitCode) out=\(base.output) log=\(base.log))")
        }
        for e in expectations + [("--exclude ~root/x --exclude=~/z", [])] {
            guard let ours = SyncSetupService.splitAdditionalFlags(e.flags) else {
                return report(name, slug, false, "(splitAdditionalFlags refused \(e.flags))")
            }
            var profile = mountFixtureProfile(localPath: local, cachePath: cache)
            profile.additionalRcloneFlags = e.flags
            let run = dryRunMountScript(profile: profile, rcloneConfig: rcloneConfig)
            guard run.exitCode == 0, run.args.count == base.args.count + ours.count,
                  Array(run.args.suffix(ours.count)) == ours else {
                return report(name, slug, false,
                    "(script and app split \(e.flags) differently: script \(Array(run.args.dropFirst(base.args.count))), app \(ours); log=\(run.log))")
            }
        }
        return report(name, slug, true)
    }

    // MARK: - AC-NT1 — a muted profile that keeps failing is still told, once per streak

    /// #112: a muted profile failed every run for 10+ hours and its user was never told.
    /// Muting silences change notices, not a broken profile: at
    /// `mutedFailureNotifyThreshold` failed runs in a row, one notification goes out anyway.
    private static func testMutedRepeatedFailureNotified() -> Bool {
        let name = "AC-NT1", slug = "muted-repeated-failure-notified"
        let threshold = SyncManager.mutedFailureNotifyThreshold
        guard threshold == 3 else {
            return report(name, slug, false, "(threshold is \(threshold), expected 3)")
        }
        let cases: [(muted: Bool, runs: Int, notifies: Bool)] = [
            (false, 1, true), (false, 5, true),
            (true, 1, false), (true, 2, false), (true, 3, true), (true, 4, false), (true, 30, false),
        ]
        for c in cases {
            let got = SyncManager.notifiesSyncFailure(muted: c.muted, consecutiveFailedRuns: c.runs)
            guard got == c.notifies else {
                return report(name, slug, false, "(muted=\(c.muted), \(c.runs) failed runs: notifies=\(got), expected \(c.notifies))")
            }
        }
        let notice = SyncManager.mutedRepeatedFailureNotice("Sync failed: boom", consecutiveFailedRuns: 3)
        guard notice.hasPrefix("Notifications are muted"), notice.hasSuffix(". Sync failed: boom"), notice.contains("3 syncs") else {
            return report(name, slug, false, "(muted notice text wrong: \(notice))")
        }

        guard let source = readSourceFile("Services/SyncManager.swift"),
              let handler = source.range(of: "private func processLogEvent(") else {
            return report(name, slug, false, "(could not read SyncManager.processLogEvent)")
        }
        func caseBody(from start: String, to end: String) -> Substring? {
            guard let s = source.range(of: start, range: handler.upperBound..<source.endIndex),
                  let e = source.range(of: end, range: s.upperBound..<source.endIndex) else { return nil }
            return source[s.upperBound..<e.lowerBound]
        }
        guard let completed = caseBody(from: "case .syncCompleted:", to: "case .syncFailed("),
              let failed = caseBody(from: "case .syncFailed(let exitCode, let message):", to: "case .transportChanged(") else {
            return report(name, slug, false, "(could not find the syncCompleted / syncFailed cases)")
        }
        guard completed.contains("consecutiveFailedRuns[profileId] = nil") else {
            return report(name, slug, false, "(a success no longer resets the failed-run count)")
        }
        // Counted after the repeated-end-line check (one failed run, one count), and the
        // notification is gated by notifiesSyncFailure, not by mute alone.
        guard let remembered = failed.range(of: "lastHandledSyncFailureAt[profileId] = failureHandledAt"),
              let counted = failed.range(of: "consecutiveFailedRuns[profileId] = failedRuns"),
              remembered.upperBound <= counted.lowerBound,
              let gate = failed.range(of: "if Self.notifiesSyncFailure(muted: muted, consecutiveFailedRuns: failedRuns) {"),
              let notify = failed.range(of: "notificationService.notifySyncError("),
              counted.upperBound <= gate.lowerBound, gate.upperBound <= notify.lowerBound,
              failed.contains("muted ? Self.mutedRepeatedFailureNotice(notificationText, consecutiveFailedRuns: failedRuns) : notificationText"),
              !failed.contains("if !isNotificationsMuted(for: profileId) {") else {
            return report(name, slug, false, "(syncFailed no longer counts failed runs once, mute alone still gates its notification, or a muted profile's notification lacks the reason)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-TS7 — switching telemetry on mid-session records the configuration snapshot

    /// #112: the configuration snapshot was recorded only at launch, so an install that opted
    /// in from Settings (or the banner, the wizard, `synctray telemetry on`) sent no profile
    /// configuration until its next launch. Any off → on change of the setting while the app
    /// runs now records it, from one observer on `UserDefaults` changes.
    private static func testTelemetryOptInRecordsSnapshot() -> Bool {
        let name = "AC-TS7", slug = "opt-in-records-configuration"
        let cases: [(was: Bool, now: Bool, expected: Bool)] = [
            (false, true, true), (true, true, false), (true, false, false), (false, false, false),
        ]
        for c in cases {
            guard SyncManager.telemetryJustEnabled(wasEnabled: c.was, isEnabled: c.now) == c.expected else {
                return report(name, slug, false, "(telemetryJustEnabled(\(c.was) → \(c.now)) != \(c.expected))")
            }
        }
        guard let source = readSourceFile("Services/SyncManager.swift") else {
            return report(name, slug, false, "(could not read SyncManager.swift)")
        }
        guard let snapshot = extractFunctionBody(startingAt: "func recordConfigurationSnapshot()", in: source),
              snapshot.contains("TelemetryService.shared.recordProfileCount("),
              snapshot.contains("TelemetryService.shared.recordAllProfileConfigurations(") else {
            return report(name, slug, false, "(recordConfigurationSnapshot no longer records the profile count and configurations)")
        }
        guard let observer = extractFunctionBody(startingAt: "private func setupTelemetryOptInObserver()", in: source),
              observer.contains("UserDefaults.didChangeNotification"),
              observer.contains("self.telemetryWasEnabled = isEnabled"),
              let decide = observer.range(of: "Self.telemetryJustEnabled("),
              let record = observer.range(of: "self.recordConfigurationSnapshot()"),
              decide.upperBound <= record.lowerBound else {
            return report(name, slug, false, "(no observer records the snapshot when telemetry is switched on, or it no longer updates its baseline)")
        }
        // Wired at launch, after the launch snapshot, with the current value as the baseline
        // so launch itself is not counted as an opt-in.
        guard source.contains("        recordConfigurationSnapshot()\n        telemetryWasEnabled = SyncTraySettings.telemetryEnabled\n        setupTelemetryOptInObserver()\n") else {
            return report(name, slug, false, "(SyncManager no longer records the snapshot at launch and then starts the opt-in observer)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-SR7 — mount-mode liveness ignores lock files, registry only

    private static func testRunLivenessMountMode() -> Bool {
        let alwaysAlive: (Int32) -> Bool = { _ in true }

        // Mount mode with a live /tmp lock but NO registry token — not running
        // (otherwise Pause/Uninstall/Reinstall would stay disabled forever).
        guard SyncManager.runLiveness(
            isMount: true, registryActive: false, runLock: .pid(123), sessionLock: .none, isAlive: alwaysAlive
        ) == false else {
            return report("AC-SR7", "run-liveness-mount-mode", false,
                           "(mount mode counted a live lock file as running with no registry token)")
        }

        // Mount mode WITH a registry token — running, regardless of lock state.
        guard SyncManager.runLiveness(
            isMount: true, registryActive: true, runLock: .none, sessionLock: .none, isAlive: alwaysAlive
        ) == true else {
            return report("AC-SR7", "run-liveness-mount-mode", false,
                           "(mount mode with an active registry token was not reported as running)")
        }

        // Non-mount: a live lock file DOES count, even with no registry token.
        guard SyncManager.runLiveness(
            isMount: false, registryActive: false, runLock: .pid(123), sessionLock: .none, isAlive: alwaysAlive
        ) == true else {
            return report("AC-SR7", "run-liveness-mount-mode", false, "(non-mount mode ignored a live run lock)")
        }

        return report("AC-SR7", "run-liveness-mount-mode", true)
    }

    // MARK: - AC-SR8 — a missed endExclusiveRun self-heals after the stale grace

    private static func testExclusiveRunRegistryStaleGrace() -> Bool {
        var registry = ExclusiveRunRegistry()
        let profileId = UUID()
        let start = Date()
        let alwaysDead: (Int32) -> Bool = { _ in false }

        guard case .granted = registry.begin(
            profileId: profileId, source: .resync, runLock: .none, sessionLock: .none,
            isAlive: alwaysDead, now: start, placeholder: "p1"
        ) else {
            return report("AC-SR8", "exclusive-run-registry-stale-grace", false, "(initial begin was not granted)")
        }

        // Within the grace period — still blocked, even with a dead run lock.
        let withinGrace = start.addingTimeInterval(ExclusiveRunRegistry.staleGrace - 1)
        guard case .blocked(.inFlight) = registry.begin(
            profileId: profileId, source: .resync, runLock: .none, sessionLock: .none,
            isAlive: alwaysDead, now: withinGrace, placeholder: "p2"
        ) else {
            return report("AC-SR8", "exclusive-run-registry-stale-grace", false, "(an entry within the grace period was dropped)")
        }

        // Past the grace period but the run lock IS live — still blocked (not abandoned).
        let pastGraceLiveLock = start.addingTimeInterval(ExclusiveRunRegistry.staleGrace + 1)
        let aliveOne: (Int32) -> Bool = { $0 == 1 }
        guard case .blocked = registry.begin(
            profileId: profileId, source: .resync, runLock: .pid(1), sessionLock: .none,
            isAlive: aliveOne, now: pastGraceLiveLock, placeholder: "p3"
        ) else {
            return report("AC-SR8", "exclusive-run-registry-stale-grace", false, "(an entry past grace with a live run lock was dropped)")
        }

        // Past the grace period AND the run lock is dead — dropped, granted.
        guard case .granted = registry.begin(
            profileId: profileId, source: .resync, runLock: .none, sessionLock: .none,
            isAlive: alwaysDead, now: pastGraceLiveLock, placeholder: "p4"
        ) else {
            return report("AC-SR8", "exclusive-run-registry-stale-grace", false,
                           "(an abandoned entry past grace with a dead run lock was not dropped and granted)")
        }

        return report("AC-SR8", "exclusive-run-registry-stale-grace", true)
    }

    // MARK: - AC-SR16 — atomic acquire: heldLive / reclaim / create

    private static func testSyncRunLockAcquire() -> Bool {
        let dir = "\(selfTestRoot)/ac-sr16-acquire"
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = "\(dir)/run.lock"
        let isAlive: (Int32) -> Bool = { $0 == 999 }

        // Live-PID lock: heldLive, content unchanged.
        try? "999".write(toFile: path, atomically: true, encoding: .utf8)
        guard SyncRunLock.acquire(path: path, token: "newtoken", isAlive: isAlive) == .heldLive else {
            return report("AC-SR16", "sync-run-lock-acquire", false, "(acquire against a live-PID lock did not return .heldLive)")
        }
        let stillLive = (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard stillLive == "999" else {
            return report("AC-SR16", "sync-run-lock-acquire", false, "(acquire mutated a live-PID lock's content)")
        }

        // Dead-PID lock: reclaimed.
        try? "111".write(toFile: path, atomically: true, encoding: .utf8)
        guard SyncRunLock.acquire(path: path, token: "newtoken", isAlive: isAlive) == .acquired else {
            return report("AC-SR16", "sync-run-lock-acquire", false, "(acquire against a dead-PID lock did not reclaim)")
        }
        let reclaimed = (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard reclaimed == "newtoken" else {
            return report("AC-SR16", "sync-run-lock-acquire", false, "(reclaimed lock did not hold the new token)")
        }
        try? FileManager.default.removeItem(atPath: path)

        // Absent: created exclusively.
        guard SyncRunLock.acquire(path: path, token: "freshtoken", isAlive: isAlive) == .acquired else {
            return report("AC-SR16", "sync-run-lock-acquire", false, "(acquire against an absent lock did not create it)")
        }
        let fresh = (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fresh == "freshtoken" else {
            return report("AC-SR16", "sync-run-lock-acquire", false, "(freshly created lock did not hold the token)")
        }

        return report("AC-SR16", "sync-run-lock-acquire", true)
    }

    // MARK: - AC-SR17 — `profile set` never persists a reinstall it refused

    /// Review finding: `runProfileSet` wrote the `.profile.json` BEFORE calling
    /// `uninstallForReinstall`, so a refusal (a sync currently running) left the edit
    /// persisted but unapplied — rerunning the command then printed "no changes" with no
    /// way to retry except `synctray reinstall`. Pins the fix: the reinstall teardown
    /// call now runs before `writeProfile`, so a refusal touches no disk state.
    private static func testProfileSetRefusesBeforePersist() -> Bool {
        let enabled = sampleProfile(id: UUID(), name: "Enabled", isEnabled: true)
        var writeCalls = 0
        let env = fakeCLIEnvironment(
            readProfiles: { [enabled] },
            writeProfile: { _ in writeCalls += 1; return true },
            uninstallForReinstall: { _, _ in "A sync is currently running for Enabled; try again once it finishes." }
        )
        let exitCode = SyncTrayCLI.execute(["profile", "set", enabled.shortId, "syncIntervalMinutes", "42"], env: env)
        guard exitCode != 0 else {
            return report("AC-SR17", "profile-set-refuses-before-persist", false,
                "(profile set did not exit non-zero when the reinstall teardown refused)")
        }
        guard writeCalls == 0 else {
            return report("AC-SR17", "profile-set-refuses-before-persist", false,
                "(profile set wrote the profile file despite the reinstall teardown refusing)")
        }
        return report("AC-SR17", "profile-set-refuses-before-persist", true)
    }

    // MARK: - AC-SR18 — review-branch guards are pinned by source-text assertions

    /// Review finding: the `getpid()` guard (so Pause can't SIGTERM the app itself), the
    /// `uninstallForReinstall` refusal while a run is live, and the external-edit
    /// deferred-reinstall retry (AC-SR17's sibling fix, above) all close real
    /// regressions `review-branch` found during this change's own review — but none was
    /// pinned by a test, so a revert of any one stays green. Pins all three by reading
    /// the live source, the same style `testReinstallTeardownRouting` (AC-RI5) uses.
    private static func testReviewBranchGuardsPinned() -> Bool {
        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              let setupSource = readSourceFile("Services/SyncSetupService.swift") else {
            return report("AC-SR18", "review-branch-guards-pinned", false, "(could not read source files)")
        }

        guard let detectPID = extractFunctionBody(startingAt: "private func detectRunningSyncPID(", in: managerSource),
              detectPID.contains("pid != getpid()") else {
            return report("AC-SR18", "review-branch-guards-pinned", false,
                "(detectRunningSyncPID no longer excludes the app's own PID)")
        }

        guard let uninstallForReinstall = extractFunctionBody(startingAt: "func uninstallForReinstall(", in: setupSource),
              uninstallForReinstall.contains("try again once it finishes") else {
            return report("AC-SR18", "review-branch-guards-pinned", false,
                "(uninstallForReinstall no longer refuses while the profile's run is live)")
        }

        guard let externalEdit = extractFunctionBody(startingAt: "func applyExternalProfileEdit(", in: managerSource),
              externalEdit.contains("pendingExternalReinstalls[currentProfile.id]") else {
            return report("AC-SR18", "review-branch-guards-pinned", false,
                "(applyExternalProfileEdit no longer tracks a deferred reinstall for later retry)")
        }

        guard managerSource.contains("retryPendingExternalReinstallIfNeeded(for: profileId)") else {
            return report("AC-SR18", "review-branch-guards-pinned", false,
                "(a deferred reinstall is no longer retried when the profile's run ends)")
        }

        // Review finding (round 2): the retry must re-check shortly when the "run ended"
        // log line beat the lock's actual release.
        guard let retryFn = extractFunctionBody(
            startingAt: "private func retryPendingExternalReinstallIfNeeded(", in: managerSource),
              retryFn.contains("scheduleRetryPendingExternalReinstallCheck(for: profileId)") else {
            return report("AC-SR18", "review-branch-guards-pinned", false,
                "(deferred-reinstall retry no longer re-checks shortly when the run is still live)")
        }

        // Review finding (round 3): the retry must refuse a profile that was deleted (no
        // longer in the store) or disabled while the reinstall was deferred — reinstalling
        // either brings back a launchd agent with no UI to stop it.
        guard retryFn.contains("guard let latest = profileStore.profile(for: profileId), latest.isEnabled else") else {
            return report("AC-SR18", "review-branch-guards-pinned", false,
                "(deferred-reinstall retry no longer refuses a deleted or disabled profile)")
        }

        return report("AC-SR18", "review-branch-guards-pinned", true)
    }

    // MARK: - AC-SR19 — resume clears a paused bisync's stale session lock first

    /// Pause SIGTERMs a running bisync and removes only the `/tmp` run lock; rclone can
    /// exit without releasing its session `.lck`, which it never expires. Resume reloads
    /// the `RunAtLoad` agent, so without a stale-only cleanup first the run it starts
    /// fails "prior lock file found" until Unlock & Retry. Drives the real
    /// `SyncManager.clearStaleLocksBeforeResume` against temp files with the real
    /// `SyncRunLock.processIsAlive` (this process is the live holder; a PID above
    /// macOS's PID range is the dead one), then pins that `resumeProfile` calls it
    /// before `loadAgent`.
    private static func testResumeClearsStaleSessionLock() -> Bool {
        let id = "AC-SR19", slug = "resume-clears-stale-session-lock"
        let dir = "\(selfTestRoot)/ac-sr19-resume"
        try? FileManager.default.removeItem(atPath: dir)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let fm = FileManager.default
        let runLockPath = "\(dir)/run.lock"
        let sessionLockPath = "\(dir)/session.lck"
        let siblingLockPath = "\(dir)/other-session.lck"  // another profile's lock — must survive
        let deadPID: Int32 = 99_999_999
        let livePID = getpid()
        let rcloneLock: (Int32) -> String = {
            "{\"Session\":\"s\",\"PID\":\"\($0)\",\"TimeRenewed\":\"t\",\"TimeExpires\":\"t\"}"
        }
        guard !SyncRunLock.processIsAlive(deadPID), SyncRunLock.processIsAlive(livePID) else {
            return report(id, slug, false, "(fixture PIDs are not dead/live as assumed)")
        }
        func resume(_ mode: SyncMode, abort: Bool = false, registry: Bool = false) -> SyncRunLock.UnlockDecision? {
            SyncManager.clearStaleLocksBeforeResume(
                syncMode: mode, abortInFlight: abort, registryActive: registry,
                runLockPath: runLockPath, sessionLockPath: sessionLockPath,
                isAlive: SyncRunLock.processIsAlive)
        }
        func reset(session: Int32) {
            try? fm.removeItem(atPath: runLockPath)   // pause already removed the run lock
            try? rcloneLock(session).write(toFile: sessionLockPath, atomically: true, encoding: .utf8)
            try? rcloneLock(deadPID).write(toFile: siblingLockPath, atomically: true, encoding: .utf8)
        }

        // The pause-left state: no run lock, session .lck held by a dead rclone → removed.
        reset(session: deadPID)
        guard resume(.bisync) == .allow, !fm.fileExists(atPath: sessionLockPath),
              fm.fileExists(atPath: siblingLockPath) else {
            return report(id, slug, false,
                "(resume left a dead holder's session lock behind, or touched another profile's lock)")
        }

        // A live holder (rclone still shutting down) is never removed.
        reset(session: livePID)
        guard resume(.bisync) == .refuseSessionLockLive, fm.fileExists(atPath: sessionLockPath) else {
            return report(id, slug, false, "(resume removed a session lock whose holder is live)")
        }

        // Stream (R7) and One-Way profiles, an abort in flight, or an active run token:
        // nothing is touched, even a stale lock.
        for (name, mode) in [("mount", SyncMode.mount), ("one-way", SyncMode.sync)] {
            reset(session: deadPID)
            guard resume(mode) == nil, fm.fileExists(atPath: sessionLockPath) else {
                return report(id, slug, false, "(resume touched locks for a \(name) profile)")
            }
        }
        reset(session: deadPID)
        guard resume(.bisync, abort: true) == nil, fm.fileExists(atPath: sessionLockPath),
              resume(.bisync, registry: true) == nil, fm.fileExists(atPath: sessionLockPath) else {
            return report(id, slug, false, "(resume touched locks while an abort or a run token was active)")
        }

        // Wiring: resumeProfile clears the stale locks BEFORE it loads the RunAtLoad agent.
        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              let resumeFn = extractFunctionBody(startingAt: "func resumeProfile(_ profileId: UUID)", in: managerSource),
              let clear = resumeFn.range(of: "Self.clearStaleLocksBeforeResume("),
              let load = resumeFn.range(of: "setupService.loadAgent(for: profile)"),
              clear.lowerBound < load.lowerBound else {
            return report(id, slug, false,
                "(resumeProfile no longer clears stale locks before loading the agent)")
        }

        return report(id, slug, true)
    }

    // MARK: - AC-AB1 — abort finds every process of the run, and only the run's

    /// The process tree an abort acts on (CLAUDE.md "Aborting a running sync"). Both run
    /// shapes: the sync script (run lock = bash, rclone + tee its children) and an
    /// app-launched rclone (run lock = rclone itself). The graceful phase must reach rclone
    /// and never `tee` — killing `tee` would SIGPIPE rclone during its graceful shutdown —
    /// and no abort may ever target SyncTray itself or launchd.
    private static func testAbortProcessTargets() -> Bool {
        let psOutput = """
              1     0 /sbin/launchd
            500     1 /Applications/SyncTray.app/Contents/MacOS/SyncTray
            700     1 /bin/bash
            701   700 /opt/homebrew/bin/rclone
            702   700 /usr/bin/tee
            703   701 /Applications/Some App.app/Contents/MacOS/helper with spaces
            800   500 rclone
            900     1 /opt/homebrew/bin/rclone
            garbage line
              x     y z
            """
        let parsed = SyncAbort.parseProcessTable(psOutput)
        guard parsed.count == 8 else {
            return report("AC-AB1", "abort-process-targets", false, "(parsed \(parsed.count) rows, expected 8)")
        }
        guard parsed.contains(SyncAbort.ProcessEntry(
            pid: 703, ppid: 701, name: "/Applications/Some App.app/Contents/MacOS/helper with spaces")) else {
            return report("AC-AB1", "abort-process-targets", false, "(a path with spaces was not kept whole)")
        }

        // The profile's derived config and local folder, as the run's command lines carry them.
        let configPath = "/Users/me/.config/synctray/profiles/c6169dcc.json"
        let localSyncPath = "/Users/me/Sync"
        let scriptArgs = "/bin/bash /Users/me/.local/bin/synctray-sync.sh \(configPath)"
        let bisyncArgs = "/opt/homebrew/bin/rclone bisync remote:Sync \(localSyncPath) --verbose"
        func targets(_ roots: [Int32], _ arguments: [Int32: String] = [:], table: [SyncAbort.ProcessEntry]? = nil) -> SyncAbort.Targets {
            SyncAbort.targets(roots: roots, appPID: 500, table: table ?? parsed, arguments: arguments,
                              configPath: configPath, localSyncPath: localSyncPath)
        }

        // The command lines the shell must fetch: each root and every rclone under one.
        guard SyncAbort.pidsNeedingArguments(roots: [700, 800], table: parsed) == [700, 701, 800] else {
            return report("AC-AB1", "abort-process-targets", false,
                "(pidsNeedingArguments was \(SyncAbort.pidsNeedingArguments(roots: [700, 800], table: parsed)))")
        }

        // Script run: bash 700 holds the run lock, rclone 701 the session lock.
        let script = targets([700, 701], [700: scriptArgs, 701: bisyncArgs])
        guard Set(script.all) == [700, 701, 702, 703] else {
            return report("AC-AB1", "abort-process-targets", false, "(script run targets were \(script.all))")
        }
        guard script.all.last == 700 else {
            return report("AC-AB1", "abort-process-targets", false, "(the shell was not ordered after its children)")
        }
        guard script.rclone == [701] else {
            return report("AC-AB1", "abort-process-targets", false, "(graceful targets were \(script.rclone), expected [701] — never tee)")
        }
        guard SyncAbort.signalTargets(for: .graceful, in: script) == [701],
              Set(SyncAbort.signalTargets(for: .terminating, in: script)) == [700, 701, 702, 703] else {
            return report("AC-AB1", "abort-process-targets", false, "(phase signal targets were wrong)")
        }
        // An unrelated rclone (900, another profile) is never part of this run.
        guard !script.all.contains(900) else {
            return report("AC-AB1", "abort-process-targets", false, "(an unrelated rclone was targeted)")
        }

        // The script's pre-flight reachability probe is part of the run, but not a graceful
        // target: SIGINTing it would only make the script fall back to its other remote.
        let probing = targets([700], [700: scriptArgs, 701: "/opt/homebrew/bin/rclone lsjson --stat remote:Sync --contimeout 3s"])
        guard probing.all.contains(701), probing.rclone.isEmpty,
              SyncAbort.initialPhase(for: probing) == .terminating else {
            return report("AC-AB1", "abort-process-targets", false, "(a pre-flight probe was treated as the sync)")
        }

        // App-launched run: the run lock holds rclone 800, a direct child of SyncTray itself,
        // syncing this profile's folder.
        let appRun = targets([800], [800: "rclone bisync remote:Sync \(localSyncPath) --resync"])
        guard appRun.all == [800], appRun.rclone == [800] else {
            return report("AC-AB1", "abort-process-targets", false, "(app-launched run targets were \(appRun.all))")
        }
        // ...but not one of the app's rclone children syncing another folder, nor one whose
        // command line is unknown.
        guard targets([800], [800: "rclone bisync other:Docs /Users/me/Docs"]).all.isEmpty,
              targets([800]).all.isEmpty else {
            return report("AC-AB1", "abort-process-targets", false, "(an app-launched rclone of another profile was targeted)")
        }

        // The launch-gap placeholder (the app's own PID) and launchd are never targets.
        let placeholder = targets([500, 1, 0])
        guard placeholder.all.isEmpty else {
            return report("AC-AB1", "abort-process-targets", false, "(the app or launchd was targeted: \(placeholder.all))")
        }

        // A root that already exited (not in the table) is skipped.
        guard targets([4242]).all.isEmpty else {
            return report("AC-AB1", "abort-process-targets", false, "(an exited root was targeted)")
        }

        // Stale locks whose PID was reused are never signalled, nor are their children: a
        // process that is neither bash nor rclone; a bash running something other than this
        // profile's script, or whose command line is unknown; an rclone that is not the app's
        // own child (another profile's run, a mount daemon).
        guard targets([703]).all.isEmpty,
              targets([700], [700: "/bin/bash /Users/me/bin/backup.sh"]).all.isEmpty,
              targets([700]).all.isEmpty,
              targets([900], [900: "/opt/homebrew/bin/rclone sync a: b"]).all.isEmpty else {
            return report("AC-AB1", "abort-process-targets", false, "(a process not identified as this profile's run was targeted)")
        }
        // ...while the script is still recognised when `ps` reports it by its file name.
        let byScriptName = SyncAbort.ProcessEntry(pid: 700, ppid: 1, name: "/Users/me/.local/bin/synctray-sync.sh")
        guard SyncAbort.isRunRoot(byScriptName, arguments: scriptArgs, appPID: 500,
                                  configPath: configPath, localSyncPath: localSyncPath),
              !SyncAbort.isRunRoot(SyncAbort.ProcessEntry(pid: 700, ppid: 1, name: "-bash"), arguments: scriptArgs,
                                   appPID: 500, configPath: configPath, localSyncPath: localSyncPath) else {
            return report("AC-AB1", "abort-process-targets", false, "(run-root name matching was wrong)")
        }

        // No process table to check identities against: nothing is signalled.
        guard targets([700, 701], [700: scriptArgs], table: []).all.isEmpty else {
            return report("AC-AB1", "abort-process-targets", false, "(roots were signalled without a process table)")
        }

        return report("AC-AB1", "abort-process-targets", true)
    }

    // MARK: - AC-AB2 — graceful first, escalate on time or Force Stop, never de-escalate

    private static func testAbortEscalation() -> Bool {
        let withRclone = SyncAbort.Targets(all: [700, 701], rclone: [701])
        let preflight = SyncAbort.Targets(all: [700], rclone: [])
        guard SyncAbort.initialPhase(for: withRclone) == .graceful,
              SyncAbort.initialPhase(for: preflight) == .terminating else {
            return report("AC-AB2", "abort-escalation", false, "(initial phase did not depend on an rclone being present)")
        }
        guard SyncAbort.nextPhase(current: .graceful, elapsedInPhase: SyncAbort.gracefulTimeout - 1, forceRequested: false) == .graceful else {
            return report("AC-AB2", "abort-escalation", false, "(graceful escalated before its timeout)")
        }
        guard SyncAbort.nextPhase(current: .graceful, elapsedInPhase: SyncAbort.gracefulTimeout, forceRequested: false) == .terminating else {
            return report("AC-AB2", "abort-escalation", false, "(graceful did not escalate at its timeout)")
        }
        guard SyncAbort.nextPhase(current: .graceful, elapsedInPhase: 0, forceRequested: true) == .terminating else {
            return report("AC-AB2", "abort-escalation", false, "(Force Stop did not escalate at once)")
        }
        guard SyncAbort.nextPhase(current: .terminating, elapsedInPhase: SyncAbort.terminateTimeout - 1, forceRequested: true) == .terminating,
              SyncAbort.nextPhase(current: .terminating, elapsedInPhase: SyncAbort.terminateTimeout, forceRequested: false) == .killing,
              SyncAbort.nextPhase(current: .killing, elapsedInPhase: 0, forceRequested: false) == .killing else {
            return report("AC-AB2", "abort-escalation", false, "(terminate/kill escalation was wrong)")
        }
        guard SyncAbort.signal(for: .graceful) == SIGINT,
              SyncAbort.signal(for: .terminating) == SIGTERM,
              SyncAbort.signal(for: .killing) == SIGKILL else {
            return report("AC-AB2", "abort-escalation", false, "(phase signals were not SIGINT/SIGTERM/SIGKILL)")
        }
        // rclone bisync's own graceful shutdown takes up to ~90 s; escalating sooner would
        // cut it off while it saves its listings.
        guard SyncAbort.gracefulTimeout >= 90 else {
            return report("AC-AB2", "abort-escalation", false, "(graceful timeout shorter than bisync's own graceful window)")
        }

        // Orphans (seen in the run, shell since gone) are escalated too, but never SIGINTed.
        guard SyncAbort.signalTargets(for: .graceful, in: withRclone, orphans: [42]) == [701],
              SyncAbort.signalTargets(for: .terminating, in: withRclone, orphans: [42, 700]) == [700, 701, 42] else {
            return report("AC-AB2", "abort-escalation", false, "(orphans were signalled in the wrong phase)")
        }

        // Done only once no lock holder is live; leftover non-rclone orphans (a watchdog
        // `sleep`) are released, but a leftover rclone is waited for.
        guard SyncAbort.completion(runLive: true, liveTracked: [:]) == .waiting,
              SyncAbort.completion(runLive: false, liveTracked: [:]) == .finished(releasing: []),
              SyncAbort.completion(runLive: false, liveTracked: [9: "/bin/sleep", 3: "/usr/bin/tee"]) == .finished(releasing: [3, 9]),
              SyncAbort.completion(runLive: false, liveTracked: [9: "/bin/sleep", 7: "/opt/homebrew/bin/rclone"]) == .waiting else {
            return report("AC-AB2", "abort-escalation", false, "(abort completion decision was wrong)")
        }
        return report("AC-AB2", "abort-escalation", true)
    }

    // MARK: - AC-AB3 — an aborted run's ending is not a failure

    private static func testAbortRunEndSuppression() -> Bool {
        let now = Date()
        guard SyncAbort.suppressesRunEnd(abortInFlight: true, suppressUntil: nil, now: now) else {
            return report("AC-AB3", "abort-run-end-suppression", false, "(not suppressed while the abort is in flight)")
        }
        guard SyncAbort.suppressesRunEnd(abortInFlight: false, suppressUntil: now.addingTimeInterval(5), now: now) else {
            return report("AC-AB3", "abort-run-end-suppression", false, "(not suppressed inside the trailing window)")
        }
        guard !SyncAbort.suppressesRunEnd(abortInFlight: false, suppressUntil: now.addingTimeInterval(-1), now: now),
              !SyncAbort.suppressesRunEnd(abortInFlight: false, suppressUntil: nil, now: now) else {
            return report("AC-AB3", "abort-run-end-suppression", false, "(a real failure outside any abort was suppressed)")
        }
        return report("AC-AB3", "abort-run-end-suppression", true)
    }

    // MARK: - AC-AB4 — abort wiring is pinned by source-text assertions

    /// The orchestration lives in MainActor `SyncManager` and SwiftUI state this suite has no
    /// seam into, so pin the properties that matter by reading the live source (the AC-SR18
    /// style): Abort never pauses the profile or unloads its agent (the user restarts right
    /// after), lock cleanup is stale-only, the abort finishes only once the run has ended
    /// and reads the run's last log lines first, no new run starts while an abort is in
    /// flight, an aborted run's failure returns before auto-fix can start a `--resync`, and
    /// the card swaps Pause for Abort while a run is live.
    private static func testAbortWiringPinned() -> Bool {
        guard let managerSource = readSourceFile("Services/SyncManager.swift"),
              let viewSource = readSourceFile("Views/Settings/ProfileDetailView.swift") else {
            return report("AC-AB4", "abort-wiring-pinned", false, "(could not read source files)")
        }
        guard let abortFn = extractFunctionBody(startingAt: "func abortSync(for profile: SyncProfile)", in: managerSource),
              !abortFn.contains("pausedProfiles.insert"),
              !abortFn.contains("unloadAgent"),
              !abortFn.contains("removeItem") else {
            return report("AC-AB4", "abort-wiring-pinned", false,
                "(abortSync pauses the profile, unloads its agent, or deletes a lock directly)")
        }
        guard let finishFn = extractFunctionBody(startingAt: "private func finishAbort(", in: managerSource),
              finishFn.contains("SyncRunLock.removeStaleLocks("),
              !finishFn.contains("removeItem") else {
            return report("AC-AB4", "abort-wiring-pinned", false, "(finishAbort no longer cleans locks stale-only)")
        }
        guard let runFn = extractFunctionBody(startingAt: "private func runAbort(", in: managerSource),
              runFn.contains("if case .finished(let leftovers) = SyncAbort.completion(\n                runLive: isRunLive(for: profile), liveTracked: tracked) {") else {
            return report("AC-AB4", "abort-wiring-pinned", false,
                "(runAbort can finish without the run having ended)")
        }
        guard let beginFn = extractFunctionBody(startingAt: "func beginExclusiveRun(for profile: SyncProfile", in: managerSource),
              beginFn.contains("guard !isAborting(for: profile.id) else { return nil }"),
              let scriptFn = extractFunctionBody(startingAt: "private func runSyncScript(", in: managerSource),
              scriptFn.contains("if isAborting(for: profile.id) {") else {
            return report("AC-AB4", "abort-wiring-pinned", false,
                "(a new run can start while an abort is still stopping the last one)")
        }
        guard let finishRead = extractFunctionBody(startingAt: "private func finishAbort(", in: managerSource),
              let flush = finishRead.range(of: "logWatchers[profileId]?.readPendingLines()"),
              let clear = finishRead.range(of: "abortingProfiles.remove(profileId)"),
              flush.lowerBound < clear.lowerBound else {
            return report("AC-AB4", "abort-wiring-pinned", false,
                "(finishAbort no longer reads the run's last log lines before the abort stops counting as in flight)")
        }
        guard let failedRange = managerSource.range(of: "case .syncFailed(let exitCode, let message):"),
              let autoFixRange = managerSource.range(of: "triggerAutoFix(for: currentProfile)", range: failedRange.upperBound..<managerSource.endIndex),
              managerSource[failedRange.upperBound..<autoFixRange.lowerBound].contains("if wasRunAborted(for: profileId) {") else {
            return report("AC-AB4", "abort-wiring-pinned", false,
                "(an aborted run's syncFailed is no longer handled before auto-fix)")
        }
        guard viewSource.contains("Label(\"Abort\", systemImage: \"stop.fill\")"),
              viewSource.contains("Label(\"Force Stop\", systemImage: \"xmark.octagon\")"),
              viewSource.contains("if isSyncRunningForProfile {\n                        if syncManager.isAborting(for: profile.id) {") else {
            return report("AC-AB4", "abort-wiring-pinned", false, "(the profile card no longer swaps Pause for Abort while a run is live)")
        }
        return report("AC-AB4", "abort-wiring-pinned", true)
    }

    // MARK: - AC-AB5 — a run Pause stops is not a failure either

    /// Pause SIGTERMs a live run (`terminateRunningSync`) and closes its span as
    /// `skipped/paused`, but the run's own end lines — rclone's notice, the script's "Bisync
    /// failed with exit code 143" — still reached `.syncFailed` as a failure: an error banner,
    /// a "Sync failed" notification, an auto-fix `--resync`, a `synctray.sync.completed`
    /// failure. Pause now gives them the abort's run-end treatment (`wasRunAborted`), for as
    /// long as rclone can spend shutting down on SIGTERM.
    private static func testPauseRunEndSuppression() -> Bool {
        let name = "AC-AB5", slug = "pause-run-end-suppression"
        let window = SyncAbort.pauseRunEndSuppression
        let pausedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let until = pausedAt.addingTimeInterval(window)
        // bisync on SIGTERM: up to 30 s for in-flight transfers, then up to 60 s to wrap up,
        // then the script's exit line, read one log-watcher poll later.
        guard SyncAbort.suppressesRunEnd(abortInFlight: false, suppressUntil: until,
                                         now: pausedAt.addingTimeInterval(SyncAbort.gracefulTimeout + 5)) else {
            return report(name, slug, false, "(the end line of a run that used its whole graceful shutdown is not suppressed)")
        }
        guard !SyncAbort.suppressesRunEnd(abortInFlight: false, suppressUntil: until, now: until) else {
            return report(name, slug, false, "(the pause window never ends)")
        }

        guard let manager = readSourceFile("Services/SyncManager.swift") else {
            return report(name, slug, false, "(could not read SyncManager.swift)")
        }
        guard let pause = extractFunctionBody(startingAt: "func pauseProfile(_ profileId: UUID)", in: manager),
              let live = pause.range(of: "let runWasLive = profileStates[profileId] == .syncing || isRunLive(for: profile)"),
              let unload = pause.range(of: "setupService.unloadAgent(for: profile)"),
              let terminate = pause.range(of: "let signalledRun = terminateRunningSync(for: profile)"),
              let opens = pause.range(of: "abortSuppressUntil[profileId] = Date().addingTimeInterval(SyncAbort.pauseRunEndSuppression)"),
              live.upperBound <= unload.lowerBound,
              terminate.upperBound <= opens.lowerBound,
              pause.contains("if runWasLive || signalledRun {") else {
            return report(name, slug, false, "(pauseProfile no longer gives the run it stopped the abort's run-end treatment)")
        }
        // Resume loads the `RunAtLoad` agent, which starts a run at once: the window must not
        // hide that run's failure.
        guard let resume = extractFunctionBody(startingAt: "func resumeProfile(_ profileId: UUID)", in: manager),
              let clears = resume.range(of: "abortSuppressUntil[profileId] = nil"),
              let load = resume.range(of: "setupService.loadAgent(for: profile)"),
              clears.upperBound <= load.lowerBound,
              resume.contains("if !isAborting(for: profileId) {") else {
            return report(name, slug, false, "(resumeProfile no longer ends the pause window before it restarts the profile)")
        }
        guard let terminateFn = extractFunctionBody(startingAt: "private func terminateRunningSync(", in: manager),
              terminateFn.contains("signalled = true"),
              terminateFn.contains("return signalled") else {
            return report(name, slug, false, "(terminateRunningSync no longer reports whether it signalled a run)")
        }
        // The window works through wasRunAborted, which syncFailed checks before it records or
        // notifies anything (AC-AB4 pins it ahead of auto-fix).
        guard let failedCase = manager.range(of: "case .syncFailed(let exitCode, let message):"),
              let suppressed = manager.range(of: "if wasRunAborted(for: profileId) {",
                                             range: failedCase.upperBound..<manager.endIndex),
              let recorded = manager.range(of: "TelemetryService.shared.recordSyncFailed(",
                                           range: failedCase.upperBound..<manager.endIndex),
              suppressed.upperBound <= recorded.lowerBound else {
            return report(name, slug, false, "(syncFailed records a failure before checking whether the run was stopped)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-FC1 — rclone error lines that name a file are errors, not file changes

    /// rclone logs a failed operation at ERROR with the file as `object` ("Failed to copy: …",
    /// "Couldn't delete: …", "Failed to rename: …"). Those must parse as `.errorMessage` — never
    /// as a Copied/Updated/Deleted/Renamed change — while rclone's genuine INFO change lines,
    /// and bisync's object-less change lines, still parse as file changes.
    private static func testRcloneErrorLinesNotFileChanges() -> Bool {
        let name = "AC-FC1", slug = "error-lines-not-file-changes"
        let parser = LogParser()
        let decoder = JSONDecoder()
        func line(level: String, msg: String, object: String? = nil, source: String) -> String? {
            var dict: [String: Any] = ["level": level, "msg": msg, "source": source,
                                       "time": "2026-10-13T07:13:40.943947+02:00"]
            if let object { dict["object"] = object; dict["objectType"] = "*local.Object" }
            return (try? JSONSerialization.data(withJSONObject: dict)).flatMap { String(data: $0, encoding: .utf8) }
        }

        // Failed operations, shaped like rclone's own log calls.
        let errorLines: [(level: String, msg: String, object: String, source: String)] = [
            ("error", "Failed to copy: failed to open source object: open /Users/someone/Pictures/a.txt: operation not permitted",
             "a.txt", "operations/copy.go:354"),
            ("error", "Couldn't delete: permission denied", "old/notes.txt", "operations/operations.go:579"),
            ("error", "Failed to rename: file already exists", "dup.txt", "operations/dedupe.go:68"),
            // "new" in the text used to make this a Copied change.
            ("critical", "Failed to copy: new upload rejected: quota exceeded", "big.mov", "operations/copy.go:354"),
        ]
        for entry in errorLines {
            guard let raw = line(level: entry.level, msg: entry.msg, object: entry.object, source: entry.source),
                  let decoded = try? decoder.decode(RcloneLogEntry.self, from: Data(raw.utf8)) else {
                return report(name, slug, false, "(could not build or decode \(entry.msg.debugDescription))")
            }
            guard decoded.fileChange == nil else {
                return report(name, slug, false, "(\(entry.msg.debugDescription) was read as a file change)")
            }
            guard let event = parser.parse(line: raw),
                  case .errorMessage(let message) = event.type,
                  message.contains(String(entry.msg.prefix(14))) else {
                return report(name, slug, false, "(\(entry.msg.debugDescription) did not surface as an errorMessage)")
            }
        }

        // Genuine changes still parse as changes (the first is a real rclone line).
        let changeLines: [(raw: String?, path: String, operation: FileChange.Operation)] = [
            (line(level: "info", msg: "Copied (new)", object: "Camera Roll/2026/10/IMG_5257.HEIC", source: "operations/copy.go:380"),
             "Camera Roll/2026/10/IMG_5257.HEIC", .copied),
            (line(level: "info", msg: "Copied (replaced existing)", object: "notes.txt", source: "operations/copy.go:380"),
             "notes.txt", .updated),
            (line(level: "info", msg: "Deleted", object: "old/notes.txt", source: "operations/operations.go:582"),
             "old/notes.txt", .deleted),
            (line(level: "info", msg: "- Path1    File was deleted          - KAIJU/file.mp4", source: "bisync/queue.go:1"),
             "KAIJU/file.mp4", .deleted),
        ]
        for expected in changeLines {
            guard let raw = expected.raw, let event = parser.parse(line: raw),
                  case .fileChange(let change) = event.type,
                  change.path == expected.path, change.operation == expected.operation else {
                return report(name, slug, false, "(a genuine change for \(expected.path) no longer parses as \(expected.operation))")
            }
        }
        return report(name, slug, true)
    }

    // MARK: - AC-FC2 — macOS metadata files stay out of Recent Changes

    /// Finder's `._*` sidecars, `.DS_Store` and the volume bookkeeping folders are never a
    /// change worth showing (issue #134); files that only look similar still are.
    private static func testMacMetadataNotFileChanges() -> Bool {
        let name = "AC-FC2", slug = "mac-metadata-not-file-changes"
        let metadata = [
            "._example.zip", ".DS_Store", "Projects/.DS_Store", "Projects/._song.wav", ".localized",
            ".fseventsd/0000000001", ".Spotlight-V100/Store-V2/index", ".Trashes/501/old.txt",
            ".TemporaryItems/folders.501/tmp", ".DocumentRevisions-V100/PerUID/501/x",
        ]
        for path in metadata where !FileChange.isMacMetadata(path: path) {
            return report(name, slug, false, "(\(path) was not treated as macOS metadata)")
        }
        let real = ["example.zip", "Projects/song.wav", "my._notes.txt", ".gitignore", "DS_Store", "Trashes/a.txt"]
        for path in real where FileChange.isMacMetadata(path: path) {
            return report(name, slug, false, "(\(path) was hidden as macOS metadata)")
        }
        let syncManagerPath = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("SyncManager.swift").path
        guard let source = try? String(contentsOfFile: syncManagerPath, encoding: .utf8) else {
            return report(name, slug, false, "(could not read SyncManager.swift)")
        }
        guard let caseRange = source.range(of: "case .fileChange(var change):"),
              let guardRange = source.range(of: "guard !change.isMacMetadata else { break }",
                                            range: caseRange.upperBound..<source.endIndex),
              let recentRange = source.range(of: "recentChanges.accept(change)", range: caseRange.upperBound..<source.endIndex),
              guardRange.lowerBound < recentRange.lowerBound else {
            return report(name, slug, false, "(SyncManager no longer skips metadata before Recent Changes)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-DR1 — diagnostic report code

    /// `ST-` + 6 characters from the look-alike-free alphabet, deterministic for a seeded
    /// generator, and `isValid` accepts exactly that shape.
    private static func testDiagnosticReportCode() -> Bool {
        let name = "AC-DR1", slug = "diagnostic-report-code"
        let allowed = Set("23456789ABCDEFGHJKMNPQRSTUVWXYZ")
        guard Set(DiagnosticReportCode.alphabet) == allowed,
              !"0O1IL".contains(where: { allowed.contains($0) }) else {
            return report(name, slug, false, "(alphabet differs: \(String(DiagnosticReportCode.alphabet)))")
        }
        var rng = DiagnosticSelfTestRNG(state: 42)
        var codes: [String] = []
        for _ in 0..<200 {
            codes.append(DiagnosticReportCode.generate(using: &rng))
        }
        for code in codes {
            guard code.hasPrefix("ST-"), code.count == 9,
                  code.dropFirst(3).allSatisfy({ allowed.contains($0) }),
                  DiagnosticReportCode.isValid(code) else {
                return report(name, slug, false, "(bad code \(code.debugDescription))")
            }
        }
        guard Set(codes).count > 190 else {
            return report(name, slug, false, "(only \(Set(codes).count) distinct codes in 200 draws)")
        }
        var first = DiagnosticSelfTestRNG(state: 7)
        var second = DiagnosticSelfTestRNG(state: 7)
        var firstCodes: [String] = []
        var secondCodes: [String] = []
        for _ in 0..<5 {
            firstCodes.append(DiagnosticReportCode.generate(using: &first))
            secondCodes.append(DiagnosticReportCode.generate(using: &second))
        }
        guard firstCodes == secondCodes else {
            return report(name, slug, false, "(seeded generation is not deterministic: \(firstCodes) vs \(secondCodes))")
        }
        let valid = ["ST-ABCDEF", "ST-234567", "ST-Z9Y8X7", DiagnosticReportCode.generate()]
        for code in valid where !DiagnosticReportCode.isValid(code) {
            return report(name, slug, false, "(\(code.debugDescription) rejected)")
        }
        let invalid = ["", "ST-", "ST-ABC12", "ST-ABCDEFG", "st-ABCDEF", "ST-abcdef", "ST-ABCDE0",
                       "ST-ABCDEO", "ST-ABCDE1", "ST-ABCDEI", "ST-ABCDEL", "SX-ABCDEF", "ST_ABCDEF",
                       " ST-ABCDEF", "ST-ABCDEF "]
        for code in invalid where DiagnosticReportCode.isValid(code) {
            return report(name, slug, false, "(\(code.debugDescription) accepted)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-DR2 — diagnostic report redaction

    /// Every secret form is replaced with `[REDACTED]` while the key or flag name stays
    /// visible; ordinary file names and rclone JSON lines pass through unchanged; redacting
    /// twice changes nothing.
    private static func testDiagnosticRedaction() -> Bool {
        let name = "AC-DR2", slug = "diagnostic-redaction"
        guard DiagnosticRedactor.definedRuleCount == DiagnosticRedactor.compiledRuleCount,
              DiagnosticRedactor.compiledRuleCount > 0 else {
            return report(name, slug, false,
                "(\(DiagnosticRedactor.definedRuleCount) rules defined, \(DiagnosticRedactor.compiledRuleCount) compiled)")
        }
        let redacted: [(input: String, expected: String)] = [
            ("Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig", "Authorization: [REDACTED]"),
            (#"curl -H "Authorization: Bearer abcdefghijklmnop1234""#, #"curl -H "Authorization: [REDACTED]""#),
            ("retrying with Bearer abcdefghijklmnopqrstuvwxyz012345", "retrying with Bearer [REDACTED]"),
            (#"{"access_token":"ya29.a0AfH6SM","token_type":"Bearer","refresh_token":"1//0gabc","expiry":"2026-10-13T07:13:40Z"}"#,
             #"{"access_token":"[REDACTED]","token_type":"Bearer","refresh_token":"[REDACTED]","expiry":"2026-10-13T07:13:40Z"}"#),
            (#"{"password": "hunter2", "user": "alice"}"#, #"{"password": "[REDACTED]", "user": "alice"}"#),
            (#"{"client_secret":"abc\"def","x":1}"#, #"{"client_secret":"[REDACTED]","x":1}"#),
            ("password=hunter2", "password=[REDACTED]"),
            ("pass: hunter2", "pass: [REDACTED]"),
            ("passwd: hunter2", "passwd: [REDACTED]"),
            ("token=abc123", "token=[REDACTED]"),
            ("access_token=zzz", "access_token=[REDACTED]"),
            ("refresh_token=zzz", "refresh_token=[REDACTED]"),
            ("client_secret: zzz", "client_secret: [REDACTED]"),
            ("secret = \"two words\"", "secret = [REDACTED]"),
            ("api_key = abc123", "api_key = [REDACTED]"),
            ("APIKEY=abc123", "APIKEY=[REDACTED]"),
            ("auth_token: zzz", "auth_token: [REDACTED]"),
            ("session_token=abc; path=/", "session_token=[REDACTED]; path=/"),
            ("cookie=abc", "cookie=[REDACTED]"),
            ("Cookie: a=b; c=d", "Cookie: [REDACTED]"),
            ("https://host/cb?token=abc123&state=x", "https://host/cb?token=[REDACTED]&state=x"),
            ("rclone sync /a remote:b --sftp-pass obscured123 --verbose", "rclone sync /a remote:b --sftp-pass [REDACTED] --verbose"),
            ("rclone sync /a remote:b --sftp-pass=obscured123", "rclone sync /a remote:b --sftp-pass=[REDACTED]"),
            ("--webdav-password secretvalue", "--webdav-password [REDACTED]"),
            (#"--dropbox-token {"access_token":"x"}"#, "--dropbox-token [REDACTED]"),
            ("--drive-client-secret abc", "--drive-client-secret [REDACTED]"),
            ("--s3-secret-access-key AKIAXYZ", "--s3-secret-access-key [REDACTED]"),
            ("--crypt-password2 abc", "--crypt-password2 [REDACTED]"),
            (#""additionalRcloneFlags" : "--sftp-pass abc123 --fast-list","#,
             #""additionalRcloneFlags" : "--sftp-pass [REDACTED] --fast-list","#),
            ("webdav url https://alice:hunter2@dav.example.com/remote.php", "webdav url https://[REDACTED]@dav.example.com/remote.php"),
            ("sftp://bob:pw@nas.local:22/volume1", "sftp://[REDACTED]@nas.local:22/volume1"),
            ("RCLONE_CONFIG_MYNAS_PASS=obscured123", "RCLONE_CONFIG_MYNAS_PASS=[REDACTED]"),
            (#"export RCLONE_CONFIG_GDRIVE_TOKEN={"access_token":"x"}"#, "export RCLONE_CONFIG_GDRIVE_TOKEN=[REDACTED]"),
            ("RCLONE_CONFIG_S3_SECRET=abc", "RCLONE_CONFIG_S3_SECRET=[REDACTED]"),
            ("RCLONE_RC_PASS=abc123", "RCLONE_RC_PASS=[REDACTED]"),
            ("DASH0_AUTH_TOKEN=auth_abc123", "DASH0_AUTH_TOKEN=[REDACTED]"),
            ("OTEL_EXPORTER_OTLP_HEADERS=Authorization=Bearer abc123", "OTEL_EXPORTER_OTLP_HEADERS=[REDACTED]"),
            ("OTEL_EXPORTER_OTLP_HEADERS=Dash0-Dataset=x,Authorization=Bearer abc123", "OTEL_EXPORTER_OTLP_HEADERS=[REDACTED]"),
            ("secret_access_key = AKIAabc/xyz", "secret_access_key = [REDACTED]"),
            // rclone connection string: the value runs to the next , ; & or space, so the
            // trailing `:bucket` goes with it; the access key ID is not a secret.
            (":s3,provider=AWS,access_key_id=AKIA1,secret_access_key=abc123:bucket",
             ":s3,provider=AWS,access_key_id=AKIA1,secret_access_key=[REDACTED]"),
            (#"{"private_key": "-----BEGIN PRIVATE KEY-----\nMIIabc\n-----END PRIVATE KEY-----\n"}"#,
             #"{"private_key": "[REDACTED]"}"#),
            ("X-Api-Key: abc123", "X-Api-Key: [REDACTED]"),
            ("--azureblob-sas-url https://acct.blob.core.windows.net/c?sv=2022&sig=abc%2B123", "--azureblob-sas-url [REDACTED]"),
            ("https://bucket.s3.amazonaws.com/o?X-Amz-Algorithm=AWS4&X-Amz-Signature=deadbeef",
             "https://bucket.s3.amazonaws.com/o?X-Amz-Algorithm=AWS4&X-Amz-Signature=[REDACTED]"),
        ]
        for entry in redacted {
            let got = DiagnosticRedactor.redact(entry.input)
            guard got == entry.expected else {
                return report(name, slug, false, "(\(entry.input.debugDescription) → \(got.debugDescription), want \(entry.expected.debugDescription))")
            }
            guard DiagnosticRedactor.redact(got) == got else {
                return report(name, slug, false, "(redaction not idempotent for \(got.debugDescription))")
            }
        }
        let unchanged = [
            "/Users/alice/Documents/Keynote.key",
            "Copied (new): passport.pdf",
            "/Users/alice/token-ring notes.txt",
            "/Users/alice/secret stuff/plan.txt",
            #"rclone sync "/Users/alice/secret stuff/" remote:backup --fast-list"#,
            "/Users/alice/a-b-token notes.txt",
            #"{"level":"info","msg":"Copied (new)","object":"secret stuff/token-ring notes.txt","objectType":"*local.Object","source":"operations/copy.go:380","time":"2026-10-13T07:13:40.943947+02:00"}"#,
            #"{"level":"error","msg":"Failed to copy: open /Users/alice/Keynote.key: operation not permitted","object":"Keynote.key","source":"operations/copy.go:354","time":"2026-10-13T07:13:40.943947+02:00"}"#,
            #"{"level":"info","msg":"There was nothing to transfer","source":"sync/sync.go:954","time":"2026-10-13T07:13:41.1+02:00"}"#,
            "2026-10-13 07:13:40 - Sync started (mode=bisync)",
            "Basic notes.txt",
            "smb://nas/share/a@b.txt",
            #""remotePath" : "Kaiju/KAIJU","#,
            "Compass: north.txt",
            "bypass=1.txt",
            "Design sig=draft.txt",
            "",
        ]
        for line in unchanged {
            let got = DiagnosticRedactor.redact(line)
            guard got == line else {
                return report(name, slug, false, "(ordinary line changed: \(line.debugDescription) → \(got.debugDescription))")
            }
        }
        return report(name, slug, true)
    }

    // MARK: - AC-DR3 — diagnostic report builder

    /// With a fake environment: the expected sections per profile, `lineLimit` honoured,
    /// 8 KB line cap, redaction on every section, the 5 MB-style total cap dropping the
    /// oldest log lines first, and no credential file ever requested from the reader.
    private static func testDiagnosticReportBuilder() -> Bool {
        let name = "AC-DR3", slug = "diagnostic-report-builder"
        let bisync = sampleProfile(id: UUID(), name: "DR Bisync", isEnabled: true)
        var stream = sampleProfile(id: UUID(), name: "DR Stream", isEnabled: true)
        stream.syncMode = .mount
        let profiles = [bisync, stream]

        let longLine = String(repeating: "x", count: 10_000)
        var logLines = (1...800).map { "log line \($0)" }
        logLines.append(longLine)
        logLines.append("Authorization: Bearer abcdefghijklmnopqrstuvwxyz")

        var requested: [String] = []
        let profileJSON = "{\n  \"additionalRcloneFlags\" : \"--sftp-pass hunter2\",\n  \"name\" : \"DR Bisync\"\n}\n"
        // 101/102: this profile's script and its rclone child (named by parent, not args).
        // 104: another profile's script; 105: the user's own unrelated rclone job; 106: a
        // nested remote path and a sibling folder that only share a prefix. None may enter a
        // report about these profiles. 107 names the profile's remote path exactly, so it does.
        let psOutput = """
              101     1 01:02:03 /bin/bash /Users/x/.local/bin/synctray-sync.sh \(bisync.configPath)
              102   101    00:10 /opt/homebrew/bin/rclone bisync /a b: --sftp-pass hunter2
              103     1    00:05 /usr/bin/vim notes.txt
              104     1    00:07 /bin/bash /Users/x/.local/bin/synctray-sync.sh /Users/x/.config/synctray/profiles/other.json
              105     1    00:09 /opt/homebrew/bin/rclone copy /Users/x/Private secret:vault
              106     1    00:11 /opt/homebrew/bin/rclone sync \(bisync.fullRemotePath)/Nested \(bisync.localSyncPath)2
              107     1    00:12 /opt/homebrew/bin/rclone nfsmount \(bisync.fullRemotePath) /Users/x/Mount

            """
        let env = DiagnosticReportEnvironment(
            readFile: { path in
                requested.append(path)
                if path == bisync.profileFilePath { return profileJSON }
                if path == bisync.filterFilePath { return "- .DS_Store\n- *.tmp\n" }
                if path == bisync.lockFilePath { return "4242\n" }
                return nil
            },
            tailLines: { path, count in
                requested.append(path)
                return path == bisync.logPath ? Array(logLines.suffix(count)) : nil
            },
            runProcess: { launchPath, _ in
                if launchPath == "/bin/ps" { return (0, psOutput) }
                return (0, "PID\tStatus\tLabel\n123\t0\t\(bisync.launchdLabel)\n124\t0\tcom.synctray.sync.otherjob\n-\t0\tcom.apple.other\n")
            },
            isProcessAlive: { $0 == 4242 },
            statusJSON: { _ in "[\n  {\n    \"state\" : \"idle\"\n  }\n]\n" },
            doctorLines: { _ in ["[ok] rclone: rclone v1.66.0"] },
            now: { Date(timeIntervalSince1970: 1_791_868_420) },
            appVersion: { "0.118.0+1.gabc1234" },
            rcloneVersion: { "rclone v1.66.0" },
            macOSVersion: { "Version 14.5" },
            telemetryEnabled: { false },
            makeCode: { "ST-ABCDEF" }
        )

        let built = DiagnosticReportBuilder.build(profiles: profiles, environment: env, lineLimit: 50)

        let expectedSources: [DiagnosticReport.Source] = [
            .system, .status, .doctor, .processes, .launchd,
            .config, .filter, .locks, .log,
            .config, .filter, .locks, .log,
        ]
        guard built.sections.map({ $0.source }) == expectedSources else {
            return report(name, slug, false, "(sections \(built.sections.map { $0.source.rawValue }))")
        }
        guard built.sections[5...8].allSatisfy({ $0.profileId == bisync.id && $0.profileName == bisync.name }),
              built.sections[9...12].allSatisfy({ $0.profileId == stream.id && $0.profileName == stream.name }),
              built.sections[0...4].allSatisfy({ $0.profileId == nil }) else {
            return report(name, slug, false, "(per-profile sections not tagged with their profile)")
        }
        guard built.code == "ST-ABCDEF", built.profileCount == 2,
              built.appVersion == "0.118.0+1.gabc1234", built.rcloneVersion == "rclone v1.66.0" else {
            return report(name, slug, false, "(header fields wrong: \(built.code) \(built.profileCount))")
        }

        let bisyncLog = built.sections[8].lines
        guard bisyncLog.count == 50,
              bisyncLog.last == "Authorization: [REDACTED]",
              bisyncLog.first == "log line 753" else {
            return report(name, slug, false, "(lineLimit not honoured: \(bisyncLog.count) lines, first \(bisyncLog.first ?? "-"))")
        }
        let marker = DiagnosticReportBuilder.truncationMarker
        guard let cut = bisyncLog.first(where: { $0.hasSuffix(marker) }),
              cut.utf8.count <= DiagnosticReportBuilder.maxLineBytes + marker.utf8.count,
              cut.utf8.count > DiagnosticReportBuilder.maxLineBytes,
              built.truncated,
              built.notes.contains(where: { $0.contains("8 KB") }) else {
            return report(name, slug, false, "(10 KB line not cut to 8 KB + marker)")
        }

        let rendered = built.render()
        guard !rendered.contains("hunter2"),
              built.sections[5].lines.contains(where: { $0.contains("--sftp-pass [REDACTED]") }),
              built.sections[3].lines.count == 3,
              built.sections[3].lines.allSatisfy({ !$0.contains("vim") && !$0.contains("other.json") && !$0.contains("vault") && !$0.contains("Nested") }),
              built.sections[3].lines.contains(where: { $0.hasPrefix("pid=107 ") }),
              DiagnosticReportBuilder.containsArgument("rclone sync /Users/x/My Work remote:a", "/Users/x/My Work"),
              !DiagnosticReportBuilder.containsArgument("rclone sync /Users/x/My Work2 remote:a", "/Users/x/My Work"),
              built.sections[3].lines.contains(where: { $0.contains("--sftp-pass [REDACTED]") && $0.hasPrefix("pid=102 ppid=101 elapsed=00:10 ") }),
              built.sections[4].lines.contains(where: { $0.contains(bisync.launchdLabel) }),
              !built.sections[4].lines.contains(where: { $0.contains("com.apple.other") || $0.contains("otherjob") }) else {
            return report(name, slug, false, "(redaction or process/launchd filtering wrong)")
        }
        guard built.sections[7].lines.count == 2,
              built.sections[7].lines[0].contains("held by pid 4242 (alive)"),
              built.sections[7].lines[1].hasPrefix("Bisync session lock"),
              built.sections[7].lines[1].hasSuffix(": absent"),
              built.sections[11].lines.count == 1,
              built.sections[11].lines[0].hasSuffix(": absent"),
              built.sections[12].lines == ["(no sync log at \(stream.logPath))"] else {
            return report(name, slug, false, "(lock or missing-log lines wrong: \(built.sections[7].lines) \(built.sections[11].lines))")
        }
        guard rendered.contains("Report code: ST-ABCDEF"),
              rendered.contains("== Sync log — DR Bisync (\(bisync.shortId)) =="),
              rendered.contains("SyncTray: 0.118.0+1.gabc1234"),
              rendered.contains("Usage data sharing: off") else {
            return report(name, slug, false, "(render() header or headings missing)")
        }

        // Never-read: every request is a planned read, none is a credential file, and the
        // predicate recognises each never-read file.
        let planned = Set(DiagnosticReportBuilder.plannedReads(for: profiles))
        guard !requested.isEmpty,
              Set(requested).isSubset(of: planned),
              !requested.contains(where: { DiagnosticReportBuilder.isNeverRead($0) }),
              !planned.contains(where: { DiagnosticReportBuilder.isNeverRead($0) }) else {
            return report(name, slug, false, "(reader asked for an unplanned or never-read file: \(requested))")
        }
        let neverRead = [
            "\(NSHomeDirectory())/.config/rclone/rclone.conf",
            "/tmp/some/other/rclone.conf",
            "\(NSHomeDirectory())/.config/synctray/.env",
            SyncProfile.rcAuthPath(port: stream.rcPort),
            stream.cacheOnlyConfigPath,
        ]
        let readable = [bisync.logPath, bisync.profileFilePath, bisync.filterFilePath, bisync.lockFilePath,
                        SyncRunLock.sessionLockPath(for: bisync)]
        guard neverRead.allSatisfy({ DiagnosticReportBuilder.isNeverRead($0) }),
              readable.allSatisfy({ !DiagnosticReportBuilder.isNeverRead($0) }) else {
            return report(name, slug, false, "(isNeverRead misclassifies a path)")
        }

        // Total cap: the oldest log lines go first, the newest survive, and it is noted.
        let capped = DiagnosticReportBuilder.build(profiles: profiles, environment: env, lineLimit: 802, maxReportBytes: 12_000)
        let cappedLog = capped.sections[8].lines
        let cappedBytes = capped.sections.reduce(0) { sum, section in
            sum + section.lines.reduce(0) { $0 + $1.utf8.count + 1 }
        }
        guard cappedLog.first?.hasPrefix("…[") == true,
              cappedLog.last == "Authorization: [REDACTED]",
              cappedBytes <= 12_000 + 200,
              capped.truncated,
              capped.notes.contains(where: { $0.contains("left out") }) else {
            return report(name, slug, false, "(total cap not applied oldest-first: \(cappedBytes) bytes, first \(cappedLog.first ?? "-"))")
        }
        // A profile with no log keeps its "(no sync log at …)" line — the cap never turns it
        // into a misleading "…[1 older log line(s) left out]".
        guard capped.sections[12].lines == ["(no sync log at \(stream.logPath))"] else {
            return report(name, slug, false, "(cap dropped the missing-log placeholder: \(capped.sections[12].lines))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-DR4 — diagnostic report OTLP encoding

    /// Summary record first; every record carries `diagnostics.report_id` and is stamped
    /// createdAt + its ordinal (strictly increasing, report order); an rclone JSON line maps to
    /// severity and `rclone.*` attributes, its own time kept as `rclone.time`; a plain line is
    /// INFO; batches split at 200 records and at ~1 MB; the resource carries
    /// `synctray.process.kind=diagnostics` and, with usage data off, no install identity.
    private static func testDiagnosticOTLPEncoding() -> Bool {
        let name = "AC-DR4", slug = "diagnostic-otlp-encoding"
        let profileId = UUID()
        let plainLine = "2026-10-13 07:13:40 - Sync started"
        let errorLine = #"{"level":"error","msg":"Failed to copy: quota exceeded","object":"big.mov","source":"operations/copy.go:354","time":"2026-10-13T07:13:40.943947+02:00"}"#
        let warnLine = #"{"level":"warning","msg":"Retrying","time":"2026-10-13T07:13:41Z"}"#
        let fixture = DiagnosticReport(
            code: "ST-ABCDEF",
            createdAt: Date(timeIntervalSince1970: 1_791_868_000),
            sections: [
                DiagnosticReport.Section(source: .system, lines: ["SyncTray version: x"]),
                DiagnosticReport.Section(source: .log, profileId: profileId, profileName: "Work",
                                         lines: [plainLine, errorLine, warnLine]),
            ],
            truncated: true
        )
        let records = DiagnosticOTLPEncoder.records(for: fixture)
        guard records.count == 5 else {
            return report(name, slug, false, "(expected 5 records, got \(records.count))")
        }
        let summary = records[0]
        guard summary.body == "Diagnostic report",
              summary.attributes["diagnostics.profile_count"] == .int(1),
              summary.attributes["diagnostics.line_count"] == .int(4),
              summary.attributes["diagnostics.truncated"] == .bool(true),
              summary.timeUnixNano == 1_791_868_000_000_000_000 else {
            return report(name, slug, false, "(summary record wrong: \(summary))")
        }
        guard records.allSatisfy({ $0.attributes["diagnostics.report_id"] == .string("ST-ABCDEF") }) else {
            return report(name, slug, false, "(a record lacks diagnostics.report_id)")
        }
        let times = records.map { $0.timeUnixNano }
        guard times == (0..<UInt64(records.count)).map({ 1_791_868_000_000_000_000 + $0 }) else {
            return report(name, slug, false, "(records not stamped createdAt + ordinal in report order: \(times))")
        }
        let system = records[1], plain = records[2], error = records[3], warn = records[4]
        guard system.attributes["synctray.profile.id"] == nil,
              system.attributes["diagnostics.source"] == .string("system"),
              plain.severityNumber == 9, plain.severityText == "INFO",
              plain.timeUnixNano == 1_791_868_000_000_000_002,
              plain.attributes["rclone.level"] == nil,
              plain.attributes["rclone.time"] == nil,
              plain.attributes["diagnostics.line"] == .int(1),
              plain.attributes["synctray.profile.id"] == .string(profileId.uuidString),
              plain.attributes["synctray.profile.name"] == .string("Work") else {
            return report(name, slug, false, "(plain line record wrong: \(plain))")
        }
        guard error.severityNumber == 17, error.severityText == "ERROR",
              error.timeUnixNano == 1_791_868_000_000_000_003,
              error.attributes["rclone.time"] == .string("2026-10-13T07:13:40.943947+02:00"),
              error.body == errorLine,
              error.attributes["rclone.level"] == .string("error"),
              error.attributes["rclone.msg"] == .string("Failed to copy: quota exceeded"),
              error.attributes["rclone.object"] == .string("big.mov"),
              error.attributes["diagnostics.source"] == .string("log"),
              error.attributes["diagnostics.line"] == .int(2) else {
            return report(name, slug, false, "(rclone error line record wrong: \(error))")
        }
        guard warn.severityNumber == 13, warn.severityText == "WARN",
              warn.timeUnixNano == 1_791_868_000_000_000_004,
              warn.attributes["rclone.time"] == .string("2026-10-13T07:13:41Z"),
              warn.attributes["rclone.object"] == nil else {
            return report(name, slug, false, "(rclone warning line record wrong: \(warn))")
        }
        let levels = ["critical", "notice", "info", "debug", "weird"].map { DiagnosticOTLPEncoder.severity(forRcloneLevel: $0).number }
        guard levels == [17, 9, 9, 5, 9] else {
            return report(name, slug, false, "(level mapping \(levels))")
        }

        // Batching + JSON shape.
        let big = DiagnosticReport(
            code: "ST-ABCDEF",
            createdAt: Date(timeIntervalSince1970: 1_791_868_000),
            sections: [DiagnosticReport.Section(source: .log, profileId: profileId, profileName: "Work",
                                                lines: (1...450).map { "line \($0)" })]
        )
        let batches = DiagnosticOTLPEncoder.batches(DiagnosticOTLPEncoder.records(for: big))
        guard batches.map({ $0.count }) == [200, 200, 51] else {
            return report(name, slug, false, "(batch sizes \(batches.map { $0.count }))")
        }
        // Byte cap: well under 200 records, but ~100 KB each, so requests split near 1 MB;
        // a single record bigger than the cap still goes, alone.
        let heavy = DiagnosticReport(
            code: "ST-ABCDEF",
            createdAt: Date(timeIntervalSince1970: 1_791_868_000),
            sections: [DiagnosticReport.Section(source: .log, profileId: profileId, profileName: "Work",
                                                lines: Array(repeating: String(repeating: "x", count: 100_000), count: 30)
                                                    + [String(repeating: "y", count: 1_200_000)])]
        )
        let heavyRecords = DiagnosticOTLPEncoder.records(for: heavy)
        let heavyBatches = DiagnosticOTLPEncoder.batches(heavyRecords)
        let withinCap = heavyBatches.allSatisfy { batch -> Bool in
            let bytes = batch.reduce(0) { $0 + DiagnosticOTLPEncoder.estimatedSize($1) }
            return batch.count == 1 || bytes <= DiagnosticOTLPEncoder.maxBatchBytes
        }
        guard heavyBatches.count > 1, withinCap,
              heavyBatches.allSatisfy({ $0.count <= DiagnosticOTLPEncoder.maxRecordsPerBatch }),
              Array(heavyBatches.joined()) == heavyRecords,
              heavyBatches.last?.count == 1,
              heavyBatches.last?.first?.body.utf8.count == 1_200_000 else {
            return report(name, slug, false, "(byte cap not applied: batch sizes \(heavyBatches.map { $0.count }))")
        }

        let identityBase = ["service.name": "synctray", "synctray.process.kind": "app",
                            "enduser.id": "hash", "service.instance.id": "install"]
        let resource = DiagnosticReportUploader.resourceAttributes(base: identityBase, telemetryEnabled: false)
        let resourceWithUsage = DiagnosticReportUploader.resourceAttributes(base: identityBase, telemetryEnabled: true)
        guard resource["synctray.process.kind"] == "diagnostics", resource["service.name"] == "synctray",
              resource["enduser.id"] == nil, resource["service.instance.id"] == nil,
              resourceWithUsage["synctray.process.kind"] == "diagnostics",
              resourceWithUsage["enduser.id"] == "hash", resourceWithUsage["service.instance.id"] == "install" else {
            return report(name, slug, false, "(resource process kind or install identity wrong: off=\(resource) on=\(resourceWithUsage))")
        }
        let bodies = DiagnosticOTLPEncoder.encodeBatches(for: big, resource: resource)
        guard bodies.count == 3,
              let firstBody = bodies.first,
              let root = (try? JSONSerialization.jsonObject(with: firstBody)) as? [String: Any],
              let resourceLogs = root["resourceLogs"] as? [[String: Any]],
              let resourceObject = resourceLogs.first?["resource"] as? [String: Any],
              let resourceAttributes = resourceObject["attributes"] as? [[String: Any]],
              let scopeLogs = resourceLogs.first?["scopeLogs"] as? [[String: Any]],
              let logRecords = scopeLogs.first?["logRecords"] as? [[String: Any]],
              logRecords.count == 200,
              let summaryRecord = logRecords.first,
              let summaryBody = summaryRecord["body"] as? [String: Any],
              summaryBody["stringValue"] as? String == "Diagnostic report",
              summaryRecord["timeUnixNano"] as? String == "1791868000000000000",
              summaryRecord["severityNumber"] as? Int == 9 else {
            return report(name, slug, false, "(first OTLP JSON body has the wrong shape)")
        }
        let kind = resourceAttributes.first(where: { ($0["key"] as? String) == "synctray.process.kind" })
        let kindValue = kind?["value"] as? [String: Any]
        let summaryAttributes = summaryRecord["attributes"] as? [[String: Any]] ?? []
        let lineCountAttribute = summaryAttributes.first(where: { ($0["key"] as? String) == "diagnostics.line_count" })
        let lineCount = lineCountAttribute?["value"] as? [String: Any]
        guard kindValue?["stringValue"] as? String == "diagnostics",
              lineCount?["intValue"] as? String == "450" else {
            return report(name, slug, false, "(resource kind or intValue encoding wrong)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-DR5 — `synctray report` parsing

    private static func testCLIReportParsing() -> Bool {
        let name = "AC-DR5", slug = "cli-report-parse"
        let defaultLines = DiagnosticReportBuilder.defaultLineLimit
        guard SyncTrayCLI.parse(["report"])
                == .success(.report(target: nil, lines: defaultLines, output: nil, send: false, yes: false, json: false)),
              SyncTrayCLI.parse(["report", "Work", "--lines", "50", "--output", "x"])
                == .success(.report(target: "Work", lines: 50, output: "x", send: false, yes: false, json: false)),
              SyncTrayCLI.parse(["report", "--send", "--yes", "--json"])
                == .success(.report(target: nil, lines: defaultLines, output: nil, send: true, yes: true, json: true)),
              SyncTrayCLI.parse(["report", "abcd1234", "--lines=20", "--send"])
                == .success(.report(target: "abcd1234", lines: 20, output: nil, send: true, yes: false, json: false)) else {
            return report(name, slug, false, "(a valid report invocation did not parse as expected)")
        }
        let bad: [[String]] = [
            ["report", "--lines", "abc"], ["report", "--lines", "0"], ["report", "--lines", "-5"],
            ["report", "--lines"], ["report", "--output"], ["report", "--sned"], ["report", "a", "b"],
            ["report", "--json"],
        ]
        for argv in bad {
            guard case .failure = SyncTrayCLI.parse(argv) else {
                return report(name, slug, false, "(\(argv) parsed but must be a usage error)")
            }
        }
        var err = ""
        let env = fakeCLIEnvironment(stderr: { err += $0 })
        guard SyncTrayCLI.execute(["report", "--lines", "abc"], env: env) == 64, err.contains("--lines") else {
            return report(name, slug, false, "(bad --lines did not exit 64 with a message: \(err.debugDescription))")
        }
        guard SyncTrayCLI.telemetryVerb(for: ["report"]) == "report",
              SyncTrayCLI.telemetryVerb(for: ["report", "Work", "--send", "--yes"]) == "report-send",
              SyncTrayCLI.usage.contains("report [name|id]") else {
            return report(name, slug, false, "(telemetry verbs or help text missing report)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-DR7 — Cancel while collecting never sends; a retry never re-sends

    /// The sheet's build task is cancelled by Cancel and on close, and the build checks for
    /// cancellation before running its action — so Send then Cancel uploads nothing. A failed
    /// send drops the cached report, so a retry sends a new report rather than duplicates.
    private static func testReportSheetCancelStopsSend() -> Bool {
        let name = "AC-DR7", slug = "report-sheet-cancel-stops-send"
        guard let source = readSourceFile("Views/Settings/DiagnosticReportSheet.swift") else {
            return report(name, slug, false, "(could not read DiagnosticReportSheet.swift)")
        }
        let build = extractFunctionBody(startingAt: "private func withReport(", in: source) ?? ""
        let guarded: Bool = {
            guard let task = build.range(of: "buildTask = Task"),
                  let check = build.range(of: "guard !Task.isCancelled else { return }"),
                  let action = build.range(of: "action(built.report)") else { return false }
            return task.lowerBound < check.lowerBound && check.lowerBound < action.lowerBound
        }()
        let cancels = source.components(separatedBy: "buildTask?.cancel()").count - 1
        // A failed send drops the cached report, so a retry never re-sends landed batches.
        let send = extractFunctionBody(startingAt: "private func send(", in: source) ?? ""
        let dropsOnFailure = send.range(of: "catch")
            .map { send[$0.upperBound...].contains("report = nil") } ?? false
        guard guarded, cancels >= 2, dropsOnFailure else {
            return report(name, slug, false, "(build checks cancellation before its action: \(guarded); cancel sites: \(cancels)/2; failed send drops the report: \(dropsOnFailure))")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-DR6 — `synctray report` consent and send routing

    /// Without `--send` the report is printed and never sent; a non-interactive `--send`
    /// without `--yes` refuses (exit 64) before building or sending; `--send --yes` sends
    /// exactly once and prints the code.
    private static func testCLIReportExecute() -> Bool {
        let name = "AC-DR6", slug = "cli-report-execute"
        let profile = sampleProfile(id: UUID(), name: "DR Work", isEnabled: true)
        let fixture = DiagnosticReport(
            code: "ST-ABCDEF",
            createdAt: Date(timeIntervalSince1970: 1_791_868_000),
            sections: [DiagnosticReport.Section(source: .log, profileId: profile.id, profileName: profile.name, lines: ["hello"])]
        )
        var out = "", err = ""
        var built = 0, sent = 0, builtLimit = 0
        var builtProfiles: [SyncProfile] = []
        var written: [String: String] = [:]
        var interactive = false
        var answer: String? = nil
        var sendResult: String? = nil
        var env = fakeCLIEnvironment(
            readProfiles: { [profile] },
            isInteractiveTerminal: { interactive },
            readLine: { answer },
            stdout: { out += $0 },
            stderr: { err += $0 }
        )
        env.buildDiagnosticReport = { profiles, limit in
            built += 1
            builtProfiles = profiles
            builtLimit = limit
            return fixture
        }
        env.sendDiagnosticReport = { _ in
            sent += 1
            return sendResult
        }
        env.writeTextFile = { path, contents in
            written[path] = contents
            return true
        }
        func reset() { out = ""; err = ""; built = 0; sent = 0 }

        // No --send: print, never send.
        guard SyncTrayCLI.execute(["report"], env: env) == 0,
              out == fixture.render(), err.contains("Nothing was sent."),
              built == 1, sent == 0, builtLimit == DiagnosticReportBuilder.defaultLineLimit,
              builtProfiles == [profile] else {
            return report(name, slug, false, "(plain report printed wrong or sent: out=\(out.prefix(80).debugDescription) sent=\(sent))")
        }
        reset()
        guard SyncTrayCLI.execute(["report", "DR Work", "--lines", "20", "--output", "/tmp/dr6.txt"], env: env) == 0,
              out == "/tmp/dr6.txt\n", written["/tmp/dr6.txt"] == fixture.render(),
              builtLimit == 20, sent == 0, err.contains("Nothing was sent.") else {
            return report(name, slug, false, "(--output did not write and print the path, or sent)")
        }
        reset()
        guard SyncTrayCLI.execute(["report", "nope"], env: env) == 1, built == 0, sent == 0 else {
            return report(name, slug, false, "(unknown target built or sent)")
        }

        // Non-interactive --send without --yes: refuse before building or sending.
        reset()
        interactive = false
        guard SyncTrayCLI.execute(["report", "--send"], env: env) == 64,
              built == 0, sent == 0,
              err.contains(DiagnosticReportCopy.disclosure), err.contains("--yes"), out.isEmpty else {
            return report(name, slug, false, "(non-interactive --send without --yes did not refuse: \(err.debugDescription))")
        }
        // Interactive: No by default (EOF, empty, "n").
        for declined in [nil, "", "n", "nope"] as [String?] {
            reset()
            interactive = true
            answer = declined
            guard SyncTrayCLI.execute(["report", "--send"], env: env) == 1, sent == 0,
                  err.contains("Send this report? [y/N]"), err.contains("Nothing was sent.") else {
                return report(name, slug, false, "(answer \(declined.debugDescription) sent the report)")
            }
        }
        reset()
        interactive = true
        answer = nil
        guard SyncTrayCLI.execute(["report", "DR Work", "--send"], env: env) == 1, sent == 0,
              err.contains("Preview it first with: synctray report 'DR Work'"),
              SyncTrayCLI.shellQuoted("Bob's Work") == #"'Bob'\''s Work'"# else {
            return report(name, slug, false, "(preview hint not shell-quoted: \(err.debugDescription))")
        }
        reset()
        interactive = true
        answer = "y"
        guard SyncTrayCLI.execute(["report", "--send"], env: env) == 0, sent == 1,
              out == "Report code: ST-ABCDEF\n" else {
            return report(name, slug, false, "(interactive yes did not send once)")
        }

        // --send --yes: send exactly once, print the code.
        reset()
        interactive = false
        guard SyncTrayCLI.execute(["report", "--send", "--yes"], env: env) == 0,
              sent == 1, built == 1,
              out == "Report code: ST-ABCDEF\n",
              err.contains(DiagnosticReportCopy.disclosure),
              err.contains(DiagnosticReportCopy.shareCode) else {
            return report(name, slug, false, "(--send --yes did not send once and print the code: sent=\(sent) out=\(out.debugDescription))")
        }
        reset()
        guard SyncTrayCLI.execute(["report", "--send", "--yes", "--json"], env: env) == 0,
              sent == 1, out == "{\"code\":\"ST-ABCDEF\"}\n" else {
            return report(name, slug, false, "(--json output wrong: \(out.debugDescription))")
        }
        reset()
        sendResult = "Diagnostic upload isn't configured in this build."
        guard SyncTrayCLI.execute(["report", "--send", "--yes"], env: env) == 1,
              sent == 1, out.isEmpty, err.contains("isn't configured") else {
            return report(name, slug, false, "(a failed send did not exit 1 with the error)")
        }

        // The saved copy (`--output`, Save to Desktop) is owner-only, including when it
        // replaces an existing world-readable file.
        let privatePath = "\(selfTestRoot)/dr6-report.txt"
        FileManager.default.createFile(atPath: privatePath, contents: Data("old".utf8),
                                       attributes: [.posixPermissions: 0o644])
        do {
            try DiagnosticReportFile.writePrivately("report body", toPath: privatePath)
        } catch {
            return report(name, slug, false, "(writePrivately threw: \(error))")
        }
        let attributes = (try? FileManager.default.attributesOfItem(atPath: privatePath)) ?? [:]
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        guard permissions == 0o600,
              (try? String(contentsOfFile: privatePath, encoding: .utf8)) == "report body" else {
            return report(name, slug, false, "(saved report not 0600 or content wrong: \(String(describing: permissions)))")
        }

        // A directory at the output path is refused and left intact — never removed
        // (`--output ~/Documents` must not delete the folder).
        let directoryPath = "\(selfTestRoot)/dr6-output-dir"
        let keptFile = "\(directoryPath)/keep.txt"
        try? FileManager.default.createDirectory(atPath: directoryPath, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: keptFile, contents: Data("keep".utf8))
        let refused = (try? DiagnosticReportFile.writePrivately("report body", toPath: directoryPath)) == nil
        guard refused, FileManager.default.fileExists(atPath: keptFile) else {
            return report(name, slug, false, "(writePrivately replaced a directory at the output path)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-MB1 — menu bar icon appearance resolves to the right colors

    /// App Settings → Menu Bar Icon, an accessibility setting: the default blue ring has
    /// little contrast on a blue-tinted menu bar. The default must stay exactly the look
    /// it replaced, Monochrome must be a template image without status colors, and Custom
    /// must use the picked colors, falling back to the defaults for an unset or malformed
    /// one. The stored raw values are a contract (users' UserDefaults hold them).
    private static func testMenuBarIconAppearance() -> Bool {
        let name = "AC-MB1", slug = "menu-bar-icon-appearance"

        // Default (and an unset preference): the look before the setting existed.
        let standard = MenuBarIconAppearance.standard
        guard MenuBarIconAppearance.defaultStyle == .color,
              menuBarColorsMatch(standard.syncingColor, .systemBlue),
              menuBarColorsMatch(standard.idleColor, .gray),
              menuBarColorsMatch(standard.trackColor, NSColor.gray.withAlphaComponent(0.4)),
              !standard.isTemplate,
              standard.usesStatusColors else {
            return report(name, slug, false, "(the default style changed the original look)")
        }

        // A stored custom color only applies to the Custom style.
        let colorStyle = MenuBarIconAppearance.resolve(style: .color, syncingHex: "#FFFFFF", idleHex: "#FFFFFF")
        guard menuBarColorsMatch(colorStyle.syncingColor, .systemBlue),
              menuBarColorsMatch(colorStyle.idleColor, .gray) else {
            return report(name, slug, false, "(Color style used a stored custom color)")
        }

        // Monochrome: a template image, no status colors, the track fainter than the ring.
        let mono = MenuBarIconAppearance.resolve(style: .monochrome, syncingHex: "#FF0000", idleHex: "#00FF00")
        guard mono.isTemplate,
              !mono.usesStatusColors,
              mono.syncingColor.alphaComponent == 1,
              mono.idleColor.alphaComponent == 1,
              mono.trackColor.alphaComponent < mono.syncingColor.alphaComponent else {
            return report(name, slug, false, "(Monochrome isn't an opaque template ring with a fainter track)")
        }

        // Custom: the picked colors, and a track derived from the syncing color.
        let custom = MenuBarIconAppearance.resolve(style: .custom, syncingHex: "#ffd60a", idleHex: "#FFFFFF")
        guard !custom.isTemplate,
              custom.usesStatusColors,
              menuBarRGBA(custom.syncingColor) == [255, 214, 10, 255],
              menuBarRGBA(custom.idleColor) == [255, 255, 255, 255],
              menuBarRGBA(custom.trackColor) == [255, 214, 10, 102] else {
            return report(name, slug, false, "(Custom didn't use the picked colors: \(String(describing: menuBarRGBA(custom.syncingColor))))")
        }

        // Custom with an unset or malformed color falls back to the defaults.
        let fallback = MenuBarIconAppearance.resolve(style: .custom, syncingHex: "", idleHex: "not-a-color")
        guard menuBarColorsMatch(fallback.syncingColor, .systemBlue),
              menuBarColorsMatch(fallback.idleColor, .gray) else {
            return report(name, slug, false, "(Custom didn't fall back to the default colors)")
        }

        // Hex parsing: what's accepted and what isn't.
        for accepted in ["#0A84FF", "0a84ff", "  #0A84FF\n"] {
            guard menuBarRGBA(MenuBarIconAppearance.color(fromHex: accepted)) == [10, 132, 255, 255] else {
                return report(name, slug, false, "(rejected \(accepted.debugDescription))")
            }
        }
        for rejected in ["", "#", "#FFF", "#GGGGGG", "#0A84FF00", "+0A84F", "#-A84FF", "##0A84F"] {
            guard MenuBarIconAppearance.color(fromHex: rejected) == nil else {
                return report(name, slug, false, "(accepted \(rejected.debugDescription))")
            }
        }

        // Formatting: sRGB, uppercase, opacity dropped, and a stable round trip.
        guard MenuBarIconAppearance.hexString(from: NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 0.3)) == "#FF8000" else {
            return report(name, slug, false, "(hexString didn't format #FF8000)")
        }
        for hex in ["#000000", "#FFFFFF", "#0A84FF", "#FFD60A"] {
            guard let parsed = MenuBarIconAppearance.color(fromHex: hex),
                  MenuBarIconAppearance.hexString(from: parsed) == hex else {
                return report(name, slug, false, "(\(hex) didn't round-trip)")
            }
        }

        // Stored values.
        guard MenuBarIconStyle.allCases.map(\.rawValue) == ["color", "monochrome", "custom"],
              MenuBarIconStyle(rawValue: "neon") == nil,
              MenuBarIconAppearance.styleKey == "menuBarIconStyle",
              MenuBarIconAppearance.syncingColorKey == "menuBarIconSyncingColor",
              MenuBarIconAppearance.idleColorKey == "menuBarIconIdleColor" else {
            return report(name, slug, false, "(stored style values or keys changed)")
        }
        return report(name, slug, true)
    }

    // MARK: - AC-MB2 — the menu bar icon is drawn the way the appearance says

    /// The drawn ring: the template flag (which decides whether the menu bar keeps the
    /// drawn colors or draws the ring in its own text color), the color actually drawn
    /// (so a hard-coded color can't return), the VoiceOver label, and the wiring from
    /// the stored preference to the menu bar label and the settings screen.
    private static func testMenuBarIconRendering() -> Bool {
        let name = "AC-MB2", slug = "menu-bar-icon-rendering"

        for style in MenuBarIconStyle.allCases {
            let appearance = MenuBarIconAppearance.resolve(style: style, syncingHex: "#FFD60A", idleHex: "")
            let image = CircularProgressIcon.makeImage(
                percentage: 40, color: appearance.syncingColor,
                trackColor: appearance.trackColor, isTemplate: appearance.isTemplate
            )
            guard image.isTemplate == (style == .monochrome) else {
                return report(name, slug, false, "(\(style.rawValue): image isTemplate=\(image.isTemplate))")
            }
        }

        // Pixels: (7, 1) sits on the arc just past its start at the top; (1, 7) on the
        // left, which a 40% arc doesn't reach, so only the track is drawn there.
        let custom = MenuBarIconAppearance.resolve(style: .custom, syncingHex: "#FFD60A", idleHex: "")
        guard let customPixels = menuBarIconPixels(custom, percentage: 40),
              let arc = customPixels.arc, let track = customPixels.track,
              arc.redComponent > 0.75, arc.blueComponent < 0.35, arc.alphaComponent > 0.8,
              track.alphaComponent > 0.15, track.alphaComponent < 0.65 else {
            return report(name, slug, false, "(Custom ring wasn't drawn in the picked color)")
        }
        guard let standardPixels = menuBarIconPixels(.standard, percentage: 40),
              let standardArc = standardPixels.arc,
              standardArc.blueComponent > 0.7, standardArc.redComponent < 0.3 else {
            return report(name, slug, false, "(default ring isn't blue)")
        }

        // VoiceOver.
        let labels: [(SyncState, Double?, String)] = [
            (.syncing, 41.6, "SyncTray, syncing 42 percent"),
            (.syncing, 140, "SyncTray, syncing 100 percent"),
            (.syncing, nil, "SyncTray, syncing"),
            (.syncing, Double.nan, "SyncTray, syncing"),
            (.idle, nil, "SyncTray, up to date"),
            (.paused, nil, "SyncTray, paused"),
            (.error("rclone exited 1"), nil, "SyncTray, sync error"),
            (.driveNotMounted, nil, "SyncTray, drive not connected"),
            (.notConfigured, nil, "SyncTray, setup required"),
        ]
        for (state, progress, expected) in labels {
            let label = MenuBarIcon.voiceOverLabel(for: state, progress: progress)
            guard label == expected else {
                return report(name, slug, false, "(VoiceOver label \(label.debugDescription), expected \(expected.debugDescription))")
            }
        }

        // Wiring: the menu bar label and the settings screen read the same keys, and the
        // label no longer hard-codes the ring's colors.
        guard let app = readSourceFile("SyncTrayApp.swift"),
              let settings = readSourceFile("Views/AppSettingsView.swift") else {
            return report(name, slug, false, "(couldn't read SyncTrayApp.swift / AppSettingsView.swift)")
        }
        let keys = ["@AppStorage(MenuBarIconAppearance.styleKey)",
                    "@AppStorage(MenuBarIconAppearance.syncingColorKey)",
                    "@AppStorage(MenuBarIconAppearance.idleColorKey)"]
        guard keys.allSatisfy({ app.contains($0) && settings.contains($0) }),
              app.contains("appearance: MenuBarIconAppearance.resolve("),
              !app.contains("color: .systemBlue)"),
              !app.contains("color: .gray)"),
              app.contains("image.isTemplate = isTemplate") else {
            return report(name, slug, false, "(menu bar icon isn't wired to the stored appearance)")
        }
        return report(name, slug, true)
    }

    /// sRGB components as 0–255 integers, or nil.
    private static func menuBarRGBA(_ color: NSColor?) -> [Int]? {
        guard let srgb = color?.usingColorSpace(.sRGB) else { return nil }
        return [srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent]
            .map { Int(($0 * 255).rounded()) }
    }

    /// Equal colors, or the same within one step per channel in sRGB.
    private static func menuBarColorsMatch(_ a: NSColor, _ b: NSColor) -> Bool {
        if a == b { return true }
        guard let x = menuBarRGBA(a), let y = menuBarRGBA(b) else { return false }
        return zip(x, y).allSatisfy { abs($0 - $1) <= 1 }
    }

    /// Draws the 14-pt ring into a 14×14 bitmap and returns two pixels: one on the arc
    /// near its start at the top, and one on the left of the track.
    private static func menuBarIconPixels(
        _ appearance: MenuBarIconAppearance, percentage: Double
    ) -> (arc: NSColor?, track: NSColor?)? {
        let image = CircularProgressIcon.makeImage(
            percentage: percentage, color: appearance.syncingColor,
            trackColor: appearance.trackColor, isTemplate: appearance.isTemplate
        )
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 14, pixelsHigh: 14,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: 14, height: 14))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        // colorAt's y counts from the top row.
        return (rep.colorAt(x: 7, y: 1)?.usingColorSpace(.sRGB),
                rep.colorAt(x: 1, y: 7)?.usingColorSpace(.sRGB))
    }
}

/// SplitMix64 — a tiny seedable generator so AC-DR1 can check that report codes are
/// deterministic for a given seed.
private struct DiagnosticSelfTestRNG: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

#endif
