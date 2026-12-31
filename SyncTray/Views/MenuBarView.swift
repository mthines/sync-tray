import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var syncManager: SyncManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StatusHeaderView()
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)

            // Profile status section
            if syncManager.profileStore.profiles.count >= 1 {
                Divider()
                    .padding(.horizontal, 8)

                profileStatusSection
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }

            Divider()
                .padding(.horizontal, 8)

            RecentChangesView(store: syncManager.recentChanges, openFileInFinder: syncManager.openFileInFinder)
                .padding(.vertical, 8)

            Divider()
                .padding(.horizontal, 8)

            actionButtons
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
        }
        .frame(width: 390)
    }

    private var profileStatusSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Profiles")
                .font(.caption)
                .foregroundColor(.secondary)

            ForEach(syncManager.profileStore.profiles) { profile in
                HStack(spacing: 8) {
                    // Status indicator - show pause icon when paused
                    if syncManager.isPaused(for: profile.id) {
                        Image(systemName: "pause.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.gray)
                    } else {
                        Circle()
                            .fill(statusColor(for: profile))
                            .frame(width: 6, height: 6)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .foregroundColor(syncManager.isPaused(for: profile.id) ? .secondary : .primary)

                        // Show mount status for mount mode profiles
                        if profile.isMountMode {
                            let mountState = syncManager.mountState(for: profile.id)
                            let mode = syncManager.mountMode(for: profile.id)
                            let pending = mode?.isCacheOnly == true
                                ? syncManager.pendingUploadCount(for: profile.id) : 0
                            Text(mountState.statusText
                                + (mode?.isCacheOnly == true ? " · Cache only" : "")
                                + (pending > 0 ? " · \(pending) to upload" : ""))
                                .font(.system(size: 9))
                                .foregroundColor(.secondary)

                            // Offline-cache warming: surface the otherwise-invisible
                            // background download so a long, link-saturating warm reads as a
                            // temporary fill ("Caching offline — 103 GB / 180 GB"), not a
                            // broken-feeling mount. Only while a run is live.
                            if let warm = syncManager.warmProgress[profile.id],
                               let summary = warm.menuBarSummary {
                                let paused = syncManager.isWarmPaused(for: profile.id)
                                Text(summary + (paused ? " · Paused" : ""))
                                    .font(.system(size: 9))
                                    .foregroundColor(paused ? .orange : .secondary)
                                    .lineLimit(1)
                            }
                        }
                    }

                    // Transport indicator (only for profiles with fallback configured)
                    if profile.hasFallback {
                        let transport = syncManager.activeTransport(for: profile.id)
                        if transport != .unknown {
                            Image(systemName: transport.iconName)
                                .font(.system(size: 9))
                                .foregroundColor(transport.isPrimary ? .green : .orange)
                                .help(transport.label)
                        }
                    }

                    Spacer()

                    // Sync progress indicator (for sync modes)
                    if !profile.isMountMode && syncManager.state(for: profile.id) == .syncing {
                        if let progress = syncManager.profileProgress[profile.id],
                           progress.totalBytes > 0 {
                            Text("\(Int(progress.percentage))%")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        } else {
                            ProgressView()
                                .scaleEffect(0.5)
                                .frame(width: 12, height: 12)
                        }
                    }

                    // Mount status indicator (for mount mode)
                    if profile.isMountMode {
                        let mountState = syncManager.mountState(for: profile.id)
                        if mountState == .mounting {
                            ProgressView()
                                .scaleEffect(0.5)
                                .frame(width: 12, height: 12)
                        }
                    }

                    // Action buttons (order: settings, mute, folder, pause/play)
                    HStack(spacing: 4) {
                        // Settings button - opens profile settings
                        Button(action: { openSettingsForProfile(profile.id) }) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Open settings for this profile")

                        // Mute/unmute notifications button
                        Button(action: { toggleNotifications(for: profile.id) }) {
                            Image(systemName: syncManager.isNotificationsMuted(for: profile.id) ? "bell.slash.fill" : "bell")
                                .font(.system(size: 10))
                                .foregroundColor(syncManager.isNotificationsMuted(for: profile.id) ? .orange : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help(syncManager.isNotificationsMuted(for: profile.id) ? "Unmute profile notifications" : "Mute profile notifications")

                        // Pause/resume offline caching — shown only while a warm is live, so
                        // the user can hand the (often slow, saturated) link back to browsing
                        // without opening Settings.
                        if syncManager.warmProgress[profile.id]?.isActive == true {
                            let manualPaused = syncManager.isWarmManuallyPaused(for: profile.id)
                            Button(action: { syncManager.setWarmPaused(!manualPaused, for: profile.id) }) {
                                Image(systemName: manualPaused ? "play.circle" : "pause.circle")
                                    .font(.system(size: 10))
                                    .foregroundColor(manualPaused ? .orange : .secondary)
                            }
                            .buttonStyle(.plain)
                            .help(manualPaused ? "Resume caching offline files" : "Pause caching to speed up browsing")
                        }

                        // Open in Finder button — opens the local sync folder
                        // (or the mount point, for Stream profiles). Hidden when no
                        // path is configured; openSyncDirectory no-ops safely if the
                        // folder is missing (e.g. external drive unmounted).
                        if !profile.localSyncPath.isEmpty {
                            Button(action: { syncManager.openSyncDirectory(for: profile) }) {
                                Image(systemName: "folder")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Open in Finder")
                        }

                        // Mount/Unmount button for mount mode, Sync now for sync modes
                        if profile.isMountMode {
                            let mountState = syncManager.mountState(for: profile.id)
                            Button(action: {
                                if mountState == .mounted {
                                    syncManager.unmountProfile(profile)
                                } else if mountState == .unmounted || mountState == .failed("") {
                                    syncManager.mountProfile(profile)
                                }
                            }) {
                                Image(systemName: mountState == .mounted ? "eject" : "arrow.down.circle")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(mountState == .mounted ? "Unmount" : "Mount")
                            .disabled(mountState == .mounting)
                        } else {
                            // Sync now button for sync modes
                            Button(action: { syncManager.triggerManualSync(for: profile) }) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Sync this profile now")
                            .disabled(syncManager.isPaused(for: profile.id) || syncManager.state(for: profile.id) == .syncing)

                            // Pause/resume sync button (only for sync modes)
                            Button(action: { syncManager.togglePause(for: profile.id) }) {
                                Image(systemName: syncManager.isPaused(for: profile.id) ? "play.fill" : "pause.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help(syncManager.isPaused(for: profile.id) ? "Resume syncing" : "Pause syncing")
                        }
                    }
                }

                // Live streaming download progress — the same transfer bar + per-file list
                // sync modes show, driven by the mount's RC /core/stats poll. Only appears
                // while a mounted Stream profile is actively downloading; hidden when idle.
                if profile.isMountMode,
                   syncManager.mountState(for: profile.id) == .mounted,
                   let progress = syncManager.profileProgress[profile.id],
                   !progress.transferringFiles.isEmpty {
                    SyncProgressDetailView(progress: progress)
                }
            }
        }
    }

    private func toggleNotifications(for profileId: UUID) {
        if syncManager.isNotificationsMuted(for: profileId) {
            syncManager.unmuteNotifications(for: profileId)
        } else {
            syncManager.muteNotifications(for: profileId)
        }
    }

    private func openSettingsForProfile(_ profileId: UUID) {
        AppDelegate.pendingProfileSelection = profileId
        openSettingsWindow()
        // Post notification to select profile (handles case when window is already open)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NotificationCenter.default.post(
                name: .selectProfile,
                object: nil,
                userInfo: ["profileId": profileId]
            )
        }
    }

    private func statusColor(for profile: SyncProfile) -> Color {
        // For mount mode, use mount state color
        if profile.isMountMode {
            let mountState = syncManager.mountState(for: profile.id)
            return mountState.iconColor
        }

        // For sync modes, use sync state color
        switch syncManager.state(for: profile.id) {
        case .idle:
            return .green
        case .syncing:
            return .blue
        case .paused:
            return .gray
        case .error:
            return .red
        case .driveNotMounted:
            return .orange
        case .notConfigured:
            return .yellow
        }
    }

    private var actionButtons: some View {
        VStack(spacing: 4) {
            // Sync Now button
            Button(action: { syncManager.triggerManualSync() }) {
                HStack {
                    Image(systemName: "arrow.triangle.2.circlepath")
                    Text("Sync Now")
                    Spacer()
                    if syncManager.isManualSyncRunning {
                        ProgressView()
                            .scaleEffect(0.6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05))
            .cornerRadius(6)
            .disabled(syncManager.isManualSyncRunning || syncManager.currentState == .driveNotMounted || syncManager.currentState == .notConfigured || syncManager.isAllPaused)

            // Pause All / Resume All button
            Button(action: { syncManager.togglePauseAll() }) {
                HStack {
                    Image(systemName: syncManager.isAllPaused ? "play.fill" : "pause.fill")
                    Text(syncManager.isAllPaused ? "Resume All" : "Pause All")
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05))
            .cornerRadius(6)
            .disabled(syncManager.currentState == .notConfigured)

            // View Log button
            Button(action: { syncManager.openLogFile() }) {
                HStack {
                    Image(systemName: "doc.text")
                    Text("View Log")
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05))
            .cornerRadius(6)

            Divider()
                .padding(.vertical, 4)

            // Settings button
            Button(action: { openSettingsWindow() }) {
                HStack {
                    Image(systemName: "gearshape")
                    Text("Settings...")
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)

            // Help & Feedback button — opens Discord community
            Button(action: { openDiscordCommunity() }) {
                HStack {
                    Image(systemName: "bubble.left.and.bubble.right")
                    Text("Help & Feedback")
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .help("Ask for help, share feedback, or suggest features on Discord")

            Divider()
                .padding(.vertical, 4)

            // Quit button
            Button(action: { NSApplication.shared.terminate(nil) }) {
                HStack {
                    Image(systemName: "power")
                    Text("Quit SyncTray")
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private func openSettingsWindow() {
        AppDelegate.shared?.openSettingsWindow()
    }

    private func openDiscordCommunity() {
        if let url = URL(string: "https://discord.gg/KBp8kb3EwP") {
            NSWorkspace.shared.open(url)
        }
    }
}

#Preview {
    MenuBarView()
        .environmentObject(SyncManager())
}
