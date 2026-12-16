# SyncTray Development Guidelines

## Project Overview

SyncTray is a macOS menu bar application that provides Google Drive-style background folder sync using rclone's bisync feature. It enables seamless two-way synchronization between local folders and any of rclone's 70+ supported cloud providers (Dropbox, OneDrive, Google Drive, S3, SFTP, etc.).

### Key Features
- **Multi-profile support**: Configure multiple sync pairs (local folder ↔ cloud remote)
- **Three sync modes**: Two-way sync (bisync), one-way sync (upload/download), and stream (mount)
- **Background sync via launchd**: Scheduled syncs run automatically at configurable intervals
- **Real-time file monitoring**: FSEvents-based directory watching triggers syncs on local changes
- **External drive support**: Auto-detects when external drives are mounted/unmounted
- **Live progress tracking**: Parses rclone JSON logs for real-time transfer progress
- **macOS notifications**: Batch notifications for file changes with "Open Directory" action. Muting a profile silences its notifications with two exceptions: auto-fix's one "Auto-fix stopped" notice when its resyncs don't stick (see Auto-fix below), and one notification per failing streak: when `SyncManager.mutedFailureNotifyThreshold` (3) runs in a row have failed (`consecutiveFailedRuns`, reset by any success), the "Sync failed" notification goes out anyway and says why (`notifiesSyncFailure`, AC-NT1)
- **Fallback remote**: Automatic failover to an alternative remote when the primary is unreachable
- **Auto-fix sync issues**: Automatically runs `--resync` recovery when bisync detects an out-of-sync state (app-wide setting, default ON). Skipped when the profile's external drive is unmounted — a `--resync` against a missing/empty local path can't safely fix anything, so the profile is left in `.driveNotMounted` and resumes normally once the drive reconnects. Gated by the single-run guard (Critical Rule 8) — it never fires while another run already holds the profile's lock; when that lock belongs to the failing run itself (its script still exiting), it retries once after 5 s. Stops after `AutoFixRecurrence.limit` (2) **recurrences** — an out-of-sync failure when the last run to succeed was the auto-fix resync itself — and leaves the profile in error with the check-sync file rclone named (`Auto-fix stopped: …`), plus one notification sent even when the profile is muted. The auto-fix resync's own success clears only the backoff's attempt list (the backoff catches a resync that itself fails back-to-back); suppression and the recurrence count reset only on a normal success. The resync (like the editor's) splits `additionalRcloneFlags` exactly as the script does (`SyncSetupService.splitAdditionalFlags`, checked against the script by AC-AF2), so it runs the same filters as the scheduled bisync. Covered by AC-AF1.

### Sync Modes

| Mode | rclone Command | Description |
|------|----------------|-------------|
| Two-Way Sync | `rclone bisync` | Bidirectional sync - changes on either side sync to the other |
| One-Way Upload | `rclone sync local remote` | Local is authoritative, uploads to remote |
| One-Way Download | `rclone sync remote local` | Remote is authoritative, downloads to local |
| Stream (Mount) | `rclone nfsmount` (default) or `rclone mount` | Virtual filesystem - files stream on-demand without local copy |

#### Mount Mode Backends
Stream (Mount) mode supports two backends, chosen per-profile via `mountBackend`
(`MountBackend` enum). Both share the same VFS cache layer, so caching, retention,
pinned-directory warming, and the RC API behave identically across them.

| Backend | rclone command | Requirements | When to use |
|---------|----------------|--------------|-------------|
| **NFS** (`nfs`, default for new profiles) | `rclone nfsmount` | None beyond rclone itself | **Kext-free.** rclone runs a local NFS server and mounts it via the built-in macOS NFS client. No macFUSE, no kernel/system extension, no admin approval — works on locked-down / MDM-managed Macs where kexts are blocked. |
| **macFUSE** (`macfuse`, legacy) | `rclone mount` | macFUSE + official rclone binary | Classic FUSE mount. Broader filesystem compatibility, but needs a kernel extension. Profiles created before the NFS backend existed default here so their behaviour is unchanged on upgrade. |

**Backend defaults & migration:** the default backend is `nfs` everywhere — for
newly created profiles and for profiles persisted before this field existed. A
legacy profile with no `mountBackend` key decodes as `nfs` (the Swift model default)
and the sync script applies the **same `nfs` fallback** when the key is absent from a
profile's JSON, so the app and the generated script never disagree. This means a
profile that previously mounted via macFUSE switches to the kext-free NFS backend on
its next mount (the VFS cache is shared, so no re-download); users who specifically
want FUSE can select **macFUSE** in the profile editor, which re-installs the launchd
agent with `rclone mount`. Legacy profiles also pick up the new `--vfs-cache-max-age`
default (168h) on the next script run — previously the flag was unset and rclone used
its built-in 1h default; total cache size stays bounded by `--vfs-cache-max-size`.

**Auto-mount on startup (`mountAtStartup`, default true):** a per-profile toggle for
whether a Stream profile mounts on its own. It gates the launchd plist's `RunAtLoad`
and `KeepAlive` (both `<true/>` only when enabled) — macOS reloads every LaunchAgent
plist at each login, so those keys, not merely whether the app `launchctl load`ed the
agent, decide login/reboot auto-mount. When enabled: mounts at login and the app also
re-mounts it on launch (`mountProfilesAtStartup`, a safety net if the agent was
unloaded). When disabled: the plist won't auto-start, so the profile mounts only when
the user clicks **Mount** — which does `launchctl load` **plus** `launchctl kickstart`
(`SyncSetupService.startAgent`), because with `RunAtLoad=false` loading alone won't
start the job. `mountAtStartup` is an app/launchd-level setting and is deliberately
**not** written to the script's `{shortId}.json` (the script never reads it); it does
force a plist regeneration on save (part of `needsReinstall`).

**The generated per-profile config (`{shortId}.json`) is the script's single source
of truth.** `SyncSetupService.generateProfileConfig` writes this file (read by the
sync script via `parse_json`); it is *separate* from the full `SyncProfile` that
`ProfileStore` persists to `UserDefaults`. Any mount setting the script consumes
(`mountBackend`, `vfsCacheMaxAge`, `vfsCacheMode`, `downloadConnections`, …) **must be emitted by
`generateProfileConfig`** — a field present in the model, UI, and `Codable` but
missing from this writer silently never reaches the script, which then falls back to
its default. (This was the cause of the "NFS selected but macFUSE still runs" bug:
`mountBackend`/`vfsCacheMaxAge` were added everywhere except `generateProfileConfig`.)

**Cache retention (`vfsCacheMaxAge`):** the "Keep Cached For" setting maps to
rclone's `--vfs-cache-max-age` (default `168h` = 7 days). A used file stays in the
VFS cache until this long has passed *since it was last accessed* (the timer resets
on each open); `--vfs-cache-max-size` still bounds total cache size with LRU
eviction. There is no rclone-native per-file "pin" — `pinnedDirectories` are kept
warm app-side via the RC API + reads (see Offline Files).

**Offline use — read the warm cache and record with no internet, sync on return.**
A Stream mount is a *long-lived, always-up* process (its launchd agent is
`RunAtLoad`+`KeepAlive`), so the intended offline workflow is served entirely by the
live mount, not by unmounting: with a full warm cache and no network, rclone serves
fully-cached file **data** straight from disk, new files **recorded** into the mount
land in the VFS cache as dirty and rclone retries the **write-back** until the remote
returns. Two things make this reliable:
- `--vfs-cache-mode full` (SyncTray's default) — required for both cache-served reads
  and dirty-write queueing.
- `--dir-cache-time 1000h` (~41 days, in `SyncSetupService`'s mount command) — folder
  **listings** must survive the offline period too, or Finder browsing breaks when the
  cache expires and rclone tries to re-list from the unreachable remote. The window is
  deliberately long, not infinite; freshness is preserved by SyncTray's explicit
  recursive `/vfs/refresh` on startup/mount and offline-warm (SMB has no
  `--poll-interval` change notification), so remote-side additions still surface. Do
  NOT symlink-swap the mount point to expose the cache offline: a file written into the
  raw cache tree has no `vfsMeta` sidecar, so rclone never uploads it (the recording is
  lost), and mounting NFS onto a symlink fails with `mount_nfs` exit 66.

**In practice `rclone nfsmount` over SMB does not always ride out a network drop** —
the backend connection can die, the NFS server stall, and macOS drop the volume
("Server connections interrupted"), so the always-up live mount is not a fully
dependable offline surface on its own. A prior release addressed this with a
read-only `"<mount-name> (Offline)"` symlink sitting beside the mount point; that
sibling browse point is retired (`LegacyOfflineLink` only removes what it left
behind on an upgrading install — see "Cache-Only overlay mode" below, which
replaced it with a mount that keeps the SAME mount point usable, read-write, with
no network at all).

**Download connections (`downloadConnections`, default 2, range 1–16):** a per-profile
"Download Connections" control (Advanced Options, mount mode only) that sets how many
files download in parallel. It drives BOTH the mount's `--transfers` and the app-side
offline-warm concurrency (`VFSCacheService`) from a single value — the two are kept in
lockstep. Higher saturates a fast wired link; **1–2 is faster on a contended
wireless/mesh backhaul or a spinning-disk cache**, where extra parallel transfers fight
each other for airtime/seeks and *collapse* aggregate throughput (measured on one Wi-Fi
mesh: 1 stream ≈ 4.7 MB/s, 8 streams ≈ 0.46 MB/s). The default is **2** — a safe value
for the common NAS-over-Wi-Fi case; a profile omitting the key (any profile from before
this field existed) decodes to 2, and users on a fast wired link raise it. Changing it
is in `reconcileAction`'s reinstall set, so it remounts the stream to apply the new
`--transfers`; a hand-edited value is clamped to 1–16 by the decoder.

**Bandwidth limit (`bandwidthLimit`, default empty = unlimited):** a per-profile
"Bandwidth Limit" control (Advanced Options, **all** sync modes) that maps to rclone's
`--bwlimit`, applied to EVERY command the profile runs — the streaming/warm mount, a
one-way sync, and a bisync. rclone's own format: a single rate (`10M` = 10 MByte/s),
`up:down` (`1M:512k`), a bare number in KiByte/s, or `off`. This is the knob for
"SyncTray is saturating my network / freezing Finder": a live mount that maxes the
uplink can stall the local NFS server and make macOS drop the volume ("Server
connections interrupted"), and a cap keeps headroom. It's validated app/CLI-side
(`SyncProfile.isValidBandwidthLimit`) to a **shell-safe single-rate token — no spaces,
no metacharacters** — so it can never break the generated script's rclone command
(`SyncProfile.normalizedBandwidthLimit` trims + rejects to empty at every boundary:
memberwise init, the `Codable` decoder, the CLI's `profile set`, and the profile
editor). Emitted into the derived `{shortId}.json` as `bandwidthLimit`; the script
appends `--bwlimit "$BANDWIDTH_LIMIT"` to the mount command (before the dry-run seam)
and to sync/bisync at the shared flag-append point (guarded to non-mount so the mount
command never gets a duplicate flag). Changing it is in `reconcileAction`'s reinstall
set. Because the app-side warm reads through the capped mount, capping the mount caps
the warm too — no separate knob. Covered by `ConfigSelfTest` AC-BW1.

**Mount resilience (`mountResilient`, Stream mode only, default true):** a per-profile
"Resilient Mount" toggle (Advanced Options, mount mode) that stops a stalled backend
from freezing Finder — and the whole machine — when the NAS drops, **without** turning a
transient stall into a stuck "permission denied". When on, the generated mount command
adds, at the shared mount point (both streaming and Cache Only, before the dry-run seam):
- `--timeout 30s --contimeout 10s` — rclone's IO-idle / connect timeouts, down from its
  5m / 1m defaults. rclone's NFS server (go-nfs) is **local and always answers**;
  `--timeout` bounds the backend read sitting behind each NFS RPC, so a wedged backend
  makes rclone **return a bounded NFS error** for that RPC in ~30s instead of holding it
  open for minutes. That returned error is what unblocks the reading process. Valid on
  both the `nfsmount` and `mount` (macFUSE) subcommands.

The mount stays the macOS **default `hard` mount — SyncTray no longer passes `-o soft`.**
A prior release added `-o soft,timeo=100,retrans=3` (nfsmount only) to bound the freeze
client-side, but on a flaky backend (observed live on an SMB/Synology mount over a
congested mesh) `soft` made the NFS *client* give up on a transient stall and cache an
**EPERM**, which Finder surfaced as "you don't have permission to see its contents" + red
no-access badges on folders the backend could list fine seconds later — and the denial
**stuck until the next remount**. A `hard` mount instead propagates rclone's own bounded
error and **self-heals**: once the backend answers again the next access succeeds, with no
cached denial. The freeze `soft` was meant to prevent is already covered by the rclone
`--timeout` above (rclone answers the RPC), so the client-side give-up only cost
correctness without buying freeze-protection it still owned.

Default ON because the freeze is the common pain and the hard mount no longer has the
soft downside; the toggle still lets a user drop back to rclone's stock 5m/1m timeouts
(resilient off). Data safety is unaffected: writes go through rclone's VFS cache (local
disk) and its own retrying write-back, not synchronously over the NFS wire. Emitted into
the derived `{shortId}.json` as `mountResilient`; changing it is in `reconcileAction`'s
reinstall set (the stream remounts). Covered by `ConfigSelfTest` AC-FR1 (default/round-trip,
reconcile, and dry-run flag emission — resilient-on emits the rclone timeouts and **no**
`-o soft` on either backend). Pairs with the bandwidth cap above: the cap keeps the mount
from *causing* the stall, this keeps a stall from *freezing* the machine.

**Mount interruption telemetry — stalls and drops the mount table can't show.** A hard
NFS mount whose server stops answering stays in the mount table, so the 5 s mount monitor
(`reconcileMountStatesOffMain`, which reads `/sbin/mount`) still reports it mounted while
Finder hangs and macOS shows "Server connections interrupted". Two kinds of interruption
are recorded, both from the same monitor tick (`SyncManager.trackMountInterruption`):
- **Stall.** For each mounted Stream profile the monitor sends one `statfs(2)` to the mount
  root (an FSSTAT round trip to rclone's NFS server) on `mountProbeQueue`, at most one
  outstanding per profile and spaced `MountStallProbe.probeInterval` (30 s) apart. A probe
  still outstanding after `stallThreshold` (15 s) is a stall. The pure `MountStallProbe`
  holds the state; the probe thread only reports when its call returned. The duration
  runs from that probe's start, so it is a lower bound.
- **Drop.** The volume left the mount table and nobody asked for it.
  `MountDropClassifier` decides `confirmDelay` (10 s) after the disappearance: deliberate
  if the launchd agent is unloaded, or if `SyncProfile.deliberateUnmountMarkerPath` was
  touched within `deliberateWindow` (120 s) before it. Every detach path in
  `SyncSetupService` touches that marker first (`unmount`, `uninstall` and therefore every
  reinstall and Cache Only switch, `unloadAgent` for pause, `cleanupStaleMounts`), and the
  CLI goes through the same code, so a reinstall that reloads the agent within seconds
  still reads as deliberate. What's left is rclone exiting under a loaded agent, or macOS
  detaching the volume (the "Disconnect" button in that dialog).

Each interruption emits a WARN "Mount interrupted" log and the `synctray.mount.interruptions`
counter at detection (`mount.interruption_kind` = `stall`/`drop`, plus `mount.backend`,
`mount.mode`), so one that never recovers is still visible, and a "Mount interruption ended"
log + `synctray.mount.interruption.duration` histogram at the end
(`mount.interruption_outcome` = `recovered`, `dropped` for a stall that ended in an unexpected
drop, or `unmounted` for one closed by a deliberate unmount, pause, reinstall, disable or
delete; a stall whose volume disappears waits for the drop classification to pick between
the two). Trade-off: the
probe adds one FSSTAT every 30 s per mounted profile, and during a stall it is itself an
outstanding RPC (a blocked thread, released when rclone answers or the volume goes away).
Covered by `ConfigSelfTest` AC-MI1 (probe state machine) and AC-MI2 (drop classification and
the marker's private location).

**NFS backend caveats:** writes require `--vfs-cache-mode` ≥ `writes` (default is
`full`, so this is satisfied). The NFS client couples access/modification times,
which can occasionally cause an extra re-upload after a file is merely viewed in
Finder. `--allow-non-empty` is a FUSE-only option and is ignored for the NFS backend.

**`failing create to indicate lack of support for 'exclusive' mode.` is not an error.**
go-nfs (rclone's NFS server) logs it at ERROR for every `O_CREAT|O_EXCL` create on the
mount and answers NFS3ERR_NOTSUPP; the macOS NFS client then retries the create without
`O_EXCL` (`nfs3_vnop_create`) and it succeeds. `LogParser` therefore drops the line
(`SyncLogPatterns.isBenignNFSExclusiveCreateNotice`) instead of surfacing it as a "Last
sync error" — a banner a Stream profile could never clear, since nothing but a sync
start/complete clears it. `TelemetryService.categorizeError` keeps the
`exclusive_mode_unsupported` bucket for the same predicate. Covered by `ConfigSelfTest` AC-NFS1.

**An rclone error line is never a file change.** rclone logs a failed operation at ERROR
with the file as `object` — `Failed to copy: …` (`operations/copy.go`), `Couldn't delete: …`
(`operations.go`), `Failed to rename: …` (`dedupe.go`) — and `RcloneLogEntry.fileChange`'s
substring match (`copy`/`delete`/`rename`/`update`) used to read those as Updated / Deleted /
Renamed, so a failed transfer was listed in Recent Changes and counted in `files_changed`
while its error never reached the banner or `Sync error` telemetry. `fileChange` now returns
nil for `RcloneLogEntry.isErrorLevel` (error/critical — the same predicate `LogParser` uses
for `.errorMessage`); rclone logs successful changes at INFO. Covered by `ConfigSelfTest` AC-FC1.

**macOS metadata is never a file change.** On an NFS mount Finder writes and then deletes
AppleDouble `._*` sidecars around every copy (the mount has no xattrs), plus `.DS_Store`
updates. `SyncManager`'s `.fileChange` case drops any change whose path has a component in
`FileChange.macMetadataNames` (`.DS_Store`, `.localized`, and the volume system folders of
`SyncExcludeFilter.volumeSystemFolderNames`) or starting with `._` (`FileChange.isMacMetadata`), before
Recent Changes, notifications, `files_changed` and file-operation telemetry. Covered by
`ConfigSelfTest` AC-FC2 (issue #134).

**NFS read path is sensitive to the cache disk.** NFSv3 is stateless, so rclone
serves every 32 KB READ as a full vfs open→read→close, and each open rewrites the
file's `vfsMeta` sidecar (`vfscache.Item._save`, found by sampling
`127.0.0.1:<rc-port>/debug/pprof/goroutine?debug=2`). On APFS that's free (A/B:
~108 MB/s cached reads); on an exFAT/FSKit USB drive the sidecar close dominates
(~6.6 MB/s), and a large live handle cache (~30k entries — go-nfs
`CachingHandler.FromHandle` scans `LRU.Keys()` per READ) pushed one real mount to
~0.2 MB/s. A "cached files are slow" report is therefore usually the cache disk, not a
cache miss — confirm with `core/stats` bytes (0 = served from cache; the RC API needs
auth: `curl -u synctray:$(cat ~/.local/state/synctray/rc/<rc-port>.auth) -X POST
127.0.0.1:<rc-port>/core/stats`, same for pprof), or in Dash0 via
`synctray.mount.cached_read.throughput` grouped by `cache.fs_type` (the heartbeat's
read-health probe, `SyncManager.probeMountReadHealth`, AC-RH1). User-facing
guidance lives in `docs/troubleshooting.md` → "Streaming is slow for files that are already cached".

The **macFUSE** backend additionally requires the official rclone binary
(Homebrew's rclone can't mount):

```bash
# Only needed for the macFUSE backend — the NFS backend needs none of this.
brew install --cask macfuse
# Restart Mac

# Replace Homebrew rclone with official binary
brew uninstall rclone
curl -O https://downloads.rclone.org/rclone-current-osx-arm64.zip
unzip rclone-current-osx-arm64.zip
cd rclone-*-osx-arm64
sudo cp rclone /usr/local/bin/
sudo chmod +x /usr/local/bin/rclone
```

#### Cache Directory Migration

`rclone mount`/`nfsmount` keeps **two fixed-name sibling trees** under
`--cache-dir` (`vfsCachePath`): `{root}/vfs/{key}` holds the cached file
**data**, and `{root}/vfsMeta/{key}` is a mirror tree of per-file JSON
sidecars — under `--vfs-cache-mode full` (SyncTray's default) this includes
the **downloaded byte-range list**, so `vfsMeta` is load-bearing, not
incidental: relocating `vfs` without it makes rclone treat the cache as
unpopulated and re-download everything. `{key}` is the mounted Fs's **name**
joined with its **root**, e.g. `synology/Kaiju/KAIJU`; the single home for
deriving it is `VFSCacheService.cacheRelativePath(for:)`, called by
`cacheDirectory(for:)`/`cacheSubtreeRoots(for:)`, `CacheMigrationPlanner`, and
`ProfileDetailView`'s Cache Directory move UI, so they cannot disagree about
which subtree a profile owns. Which *name* that first component is, is the
subject of the next section.

#### Cache key — pinned to the primary remote name, no pinning machinery needed

rclone derives the cache location from the Fs it is handed, and an Fs's name is
the **remote name**. `SyncProfile.primaryRemoteName` (the profile's
`rcloneRemote`, colon stripped) is that name, and it is what the mount is
ALWAYS keyed by: `{vfsCachePath}/vfs/{primaryRemoteName}/{remotePath}/…` plus the
`vfsMeta` sidecar tree. There is no per-profile "pinned identity" field, no
migration, and nothing to configure — the mount's Fs is always defined directly
from the primary remote reference (`rcloneRemote:remotePath`), so the cache key
is invariant by construction. This is also why mount mode never streams via a
fallback remote (see "Fallback Remote Pipeline" below) — swapping the Fs is
exactly what would make the key move.

**Known failure mode this guards against.** Defining a remote through
`RCLONE_CONFIG_<NAME>_*` environment variable overrides — the mechanism a PRIOR
release used to keep the cache under the primary's name while actually
connecting through a fallback's transport — makes rclone log "detected
overridden config - adding {hash} suffix to name" and land the cache at
`vfs/synology{jzZaN}/…` instead of `vfs/synology/…` (the retired
`stableCacheIdentity`/`cacheIdentity` fields and `CacheIdentityMigration` type
existed to reconcile this; both are gone). Because mount mode no longer defines
its remote through env-var overrides at all, this can't recur for a mount
going forward — but a tree a PAST run left behind under a suffixed name is
still on disk for upgrading installs.

**Cache key consolidation (`SyncSetupService`'s generated script, "CACHE KEY
CONSOLIDATION").** On every mount start — install, app launch, login, or the
Mount button, so a login mount that runs standalone under launchd (no app in
the loop) is covered too — the script scans `{cache}/vfs/` for a directory
matching `{primary}{suffix}` (`suffix` alphanumeric/`_`/`-`, from the
`{hash}`-suffix pattern above), picks the most-recently-modified candidate if
more than one exists, and renames both its `vfs` and `vfsMeta` subtree into the
unsuffixed `{primary}` location — an atomic same-directory rename, instant even
for a multi-GB cache. It never merges: if the unsuffixed destination is already
populated the stray suffixed tree is left in place untouched (reconciling two
partial `vfsMeta` byte-range sets is how you'd end up serving corrupt bytes).
`vfsMeta` is adopted before `vfs`, so an interrupted run can only ever lose
metadata — the direction rclone recovers from by re-fetching — never leave data
without the byte-ranges that prove it complete. Deferred entirely (not run) while
another rclone mount process already has the same `--cache-dir` open, since
racing a live mount's cache with a rename mid-flight is not safe; it retries on
the next mount start.

#### Cache-Only overlay mode — a union mount that stays usable with no network

**`streamCacheOnly` ("Cache Only" / "Resume Syncing" button next to Unmount in
the Stream status card, default false)** is for the case where the cache is
warm and the remote is slow, far away, or gone. Unlike a read-only mode, this
mount stays fully usable: files can be created and edited while offline, and
the SAME mount point stays valid (a project referencing absolute paths under
the mount point never needs relinking to a sibling folder).

**The mechanism is an rclone `union` remote**, `synctray_cacheonly`, generated
per-profile into a chmod-0600 config at `cacheOnlyConfigPath`
(`{shortId}.cacheonly.rclone.conf`, beside the other per-profile config files —
never inside the overlay tree). Its `upstreams` list has exactly two entries,
order load-bearing (the overlay MUST be listed first — base-first was tried and
returned stale reads from the base):

1. **`overlayPath`** (`{vfsCachePath}/synctray-overlay/{shortId}`, writable) — every
   new file and every edit lands here. Never touches the read-only streaming
   cache.
2. **`{dataPath}:ro`** (the streaming cache's `vfs` data tree, read-only) —
   already-downloaded bytes, served straight from disk.

`action_policy` / `create_policy` / `search_policy` are all `ff` ("first
found") so a listing merges both trees with no duplicates: editing a base file
writes the edit into the overlay and reads it back from there; deleting or
renaming a base-only file fails with a clean "permission denied" (the base is
read-only, by design — there are no whiteout markers, so a deleted overlay
file that shadowed a base file "undeletes" back to the base version); an
atomic save (temp file + rename over the target, Reaper's own pattern) works
because both halves land in the overlay.

**Partial files stay hidden.** `cacheOnlyExcludePath` (`{shortId}.exclude.txt`)
lists one `--exclude-from` line per cached data file whose `vfsMeta` byte ranges
don't cover it (no sidecar, size mismatch, or a gap; `Dirty` is ignored so an
unsaved local edit stays visible), so a truncated read never surfaces through
the union mount. It has two writers producing the same lines:

- **The script**, at every Cache-only mount start. Its walk is fail-loud — an
  unreadable directory aborts it rather than yield a list missing that
  directory's partial files.
- **The app** (`VFSCacheService.writeCacheOnlyExcludeList`), because under
  launchd the script's `/usr/bin/python3` is denied read access to a cache on an
  external drive (macOS privacy controls grant the app, not the interpreter).
  `SyncManager.refreshCacheOnlyExcludeLists` writes it at launch, on the
  heartbeat every 15 min while the profile is mounted **streaming** (the only
  time the cache changes), and right before a manual switch to Cache Only. A
  failed app walk deletes the list rather than leave one it can't vouch for.

When the script can't build the list it uses the app's copy; with no copy at
all it mounts **streaming** instead (logging "Cache Only unavailable") — never a
union mount without the filter. Covered by `ConfigSelfTest` AC-CO3.

**The silent fallback is measurable.** A Cache-Only-requested profile
(`streamCacheOnly == true`) that settles on `streaming` is the invisible "I turned
Cache Only on but it's still streaming/downloading" case. The mount-state reconcile
loop (`reconcileMountStatesOffMain`) detects the mismatch at the mode-change edge and
emits `TelemetryService.recordCacheOnlyFallback` — a WARN log "Cache Only fell back to
streaming" plus the `synctray.mount.cache_only_fallback` counter — guarded by
`resumingFromCacheOnly` so the legitimate flip back to streaming during a drain isn't
counted. The CLI surfaces the same fact synchronously: `synctray status` appends
`cache_only_fallback=true` when a profile requests Cache Only but its live mount mode is
`streaming` (and `offline status` reports how much of the set is actually cached).

**Cache Only uses the same long `--dir-cache-time 1000h` as streaming.** Its union
upstreams are local and static (app-side warming is disabled in Cache Only), and new
recordings are created *through* the mount so rclone keeps its own dir-cache current — a
short window would only re-list the tree and surface in Finder as "loading", the opposite
of "open files as if local". Asserted by `ConfigSelfTest` AC-CO1.

**Four mount-mode tokens** (`MountMode` in `SyncState.swift`), written to
`mountModePath` (`$(getconf DARWIN_USER_TEMP_DIR)synctray-mount-{shortId}.mode`,
the per-user 0700 temp dir — never the shared `/tmp`, see Generated Files) right
before rclone starts, all mounting the SAME union remote — the token only changes
what the status card shows and what auto-resume watches for:

| Token | Entered by | Meaning |
|-------|-----------|---------|
| `streaming` | default | Talking to the remote directly through the VFS cache |
| `cache-only-manual` | the user's own "Cache Only" toggle | Never auto-exited |
| `cache-only-pending` | AUTOMATIC — files are still queued in the overlay from a previous Cache Only session | Uploads are draining |
| `cache-only-offline` | AUTOMATIC — the primary remote failed all 3 reachability probe attempts at mount time (a first `--contimeout 3s --timeout 8s` probe, then 2 retries ~5 s apart each capped at 5 s; the retries run only on the unreachable path, so a reachable primary adds no delay and an unreachable one at most ~20 s) | Primary is unreachable right now |

**Every reachability probe is path-scoped** (`remote_path_reachable` in the script,
`SyncManager.isRemoteReachable(_:path:)` in the app, AC-P1): `rclone lsjson --stat
<remote>:<profile path>`, one round trip. It never lists the remote ROOT — `lsd remote:`
enumerates every SMB share, which on a Synology hangs past every timeout and made a
reachable NAS read as offline (a Stream profile came up `cache-only-offline`; a bisync
profile skipped every run as "Remote unreachable"). rclone's not-found exits (3/4) count
as reachable, since the remote answered — a not-yet-created bisync path still bootstraps.
If the Cache-only partial-file list can't be generated, the mount falls back to the
app-written list, or to streaming — never an unfiltered union (see "Partial files stay hidden").

A derived config written by an older app build has no cache-only keys
(`mountModePath` empty) and degrades to streaming-only rather than half-apply a
mode that build doesn't know how to fully wire.

**Sync-back (`OverlaySyncService`).** Switching Cache Only → Streaming (the
"Resume Syncing" button, or automatically — see below) detaches the union
mount and uploads the overlay with a Swift engine before remounting Streaming:
verify-then-delete per file (an overlay file is deleted only after its upload
is confirmed, so a failed or partial upload just leaves it queued — visible as
a pending-upload count in the status card and menu bar), and a conflict check
against the remote's current fingerprint. If the remote's version differs from
the version recorded at cache time (or at the last upload), the local copy
uploads as a **conflict copy** named
`dir/stem.sync-conflict-YYYYMMDD-HHMMSS.ext` (local time, last extension only,
`-2`/`-3`… appended on a name collision) and the remote's version is left
alone — never silently overwritten. **Upload Now** pushes the overlay to the
remote WITHOUT leaving Cache Only — it resolves whichever of primary/fallback
is reachable (`resolveUploadTransport`), so a fallback remote can serve as an
Upload Now target even though mount mode never streams through it (see
"Fallback Remote Pipeline" below) — tracked in `overlayManifestPath`
(`{shortId}.manifest.json`, path + size + mtime at upload time) so a later
drain can tell an already-uploaded, unchanged file from one needing re-upload.

**Pending detection is manifest-aware, in Swift AND the script.** "Pending" means
*not yet uploaded* — an overlay file with no manifest entry, or one whose size/mtime
no longer matches its entry (edited since Upload Now). A file uploaded by Upload Now
and kept in the overlay, unchanged, is **not** pending. This one rule lives in
`OverlaySyncService.isUploaded` (shared by `plan` → `.alreadyUploaded` and
`pendingCount`) and is applied identically by the generated sync script's python
mount-mode check, which now **reads** `overlayManifestPath` (never writes it) and
emits `overlayManifestPath` into the derived `{shortId}.json`. Without this, a
presence-only check counted every kept-but-uploaded file as pending, so a remount
came up `cache-only-pending` with nothing to upload, and a cache move wouldn't
count a file edited *after* Upload Now as pending (could strand the edit). Covered
by `ConfigSelfTest` AC-OU8 (Swift + script parity).

**Automatic offline entry and exit.** The mount enters Cache Only on its own
(`cache-only-offline`) when the primary is still unreachable after the
mount-time probe and its 2 retries (see the table above; the retries ride out
the login race where launchd starts the agent before Wi-Fi/DNS is up) — no user
action needed to keep working. On the way back, `SyncManager`'s auto-resume
monitor (`Self.autoResumeDecision`, pure and unit-tested) only ever acts on an
AUTOMATIC mode (never `.cacheOnlyManual` — that changes only via the user's own
toggle): it reuses the same primary-reachability probe as fallback recovery,
running every **2 minutes**, and requires 3 consecutive stable probes (~6
minutes total) before treating the primary as back. Once stable, it checks
`lsof` on the mount point for anything with a file open (macOS's own
Finder/Spotlight indexing daemons are ignored, since they are always touching
a mounted volume); nothing open resumes immediately, something open instead
posts a one-time "Back on your network" notification and waits. The busy check
**fails closed**: if `lsof` cannot confirm the mount is idle — it failed to
launch, timed out, exited with an unexpected status, or exited 1 with anything
on stderr (e.g. `status error` on an unreadable/stale mount, as opposed to the
silent exit 1 that means "nothing open") — the decision is `.notify`, never an
automatic resume, so a mount is never force-unmounted under an app that might
be mid-write (`SyncManager.lsofBusyCheckResult`, covered by AC-AO2).

**Known limits** (also documented in the Stream status card's Cache Only caption, `cacheOnlyStatusCard`):

- The app-written partial-file list can lag the cache by up to one 15-min refresh:
  a file first partly downloaded after the last refresh, followed by a launchd
  offline mount start where the script can't read the cache, isn't on the list.
- Overlay-pending detection (`cache-only-pending`) is still script-side only, so
  under the same launchd read denial it can miss files queued in the overlay and
  mount streaming, which hides them from the mount (they stay queued on disk,
  not lost) until the next Cache Only session. Known follow-up.

- Deleting or renaming an already-cached (base) file is unsupported while in
  Cache Only — the base upstream is read-only by rclone's own `union`
  semantics, so this always fails with "permission denied", not a SyncTray bug.
- Switching modes remounts the union/streaming rclone process, which is a
  brief hiccup — not seamless.
- A file uploaded via Upload Now or on resume is **not** carried forward into
  the streaming VFS cache — after remounting Streaming, opening that same file
  re-downloads it once, since the bytes only ever lived in the overlay, not in
  `vfs/`.
- Reaper's `.rpp-bak` backup-file behaviour while saving inside Cache Only has
  not been independently verified — treat it as unconfirmed until checked
  against a real project.
- The pre-existing bisync/sync fallback's cache-suffix issue (documented in
  "Fallback Remote Pipeline" below) is unrelated to and unaffected by any of
  the above — it only affects bisync/sync profiles, never mount mode.

It is an operating mode, not a staged setting: the button applies immediately
(`ProfileDetailView.setCacheOnly`) by persisting **only** `streamCacheOnly` onto
the saved profile and reinstalling with exactly that profile, so unsaved edits
elsewhere in the form are neither applied nor discarded. A **cache-directory
move is refused** while the overlay has pending (undrained) files — both the
CLI (`cache move`) and the save-time prompt check `OverlaySyncService.pendingCount`
and error out rather than relocating an overlay that still owes an upload. The
check covers **every profile the move repoints**, not only the one being moved:
an overlapping sibling (always co-migrated) or a ticked same-root sibling keeps
its own overlay under its own `vfsCachePath`, so `SyncManager.migrateCacheDirectory`
(every app entry point) and `cache move --include-overlapping` refuse via
`SyncManager.cacheMoveBlockedReason`, and `CacheMoveSheet` won't tick a blocked
same-root sibling.

#### Mount preflight — never mount with the cache silently disabled

When `--cache-dir` is not writable, rclone logs `Failed to create vfs cache -
disabling` and **mounts anyway, with no cache at all**. Every read becomes a
remote round trip, which presents as "streaming got mysteriously slow" rather
than as a failure. The usual trigger is a cache directory on an external drive
that is not attached: `/Volumes/<Drive>` is then a root-owned placeholder and
the `mkdir` fails with EPERM. The script's mount branch now preflights the
cache directory and refuses the mount with a logged error instead; launchd's
`KeepAlive` brings the profile up by itself once the drive is back, cache
intact. It releases the lock file *before* its back-off sleep, so a manual
Mount during that window isn't silently swallowed.

The script also expands a leading `~` in `vfsCachePath` **once**, up front, and
uses the result for both the preflight and `--cache-dir`. The field is stored
raw (the CLI and file-backed config keep a user-written `~`, and Swift read
sites expand on read), but the shell passes it through quoted — so an
unexpanded value made rclone create a directory literally named `~` in its
working directory, putting the cache somewhere neither the app nor the
preflight looks. Checking one path while rclone uses another would have made
the preflight worse than useless.

Changing a Stream profile's Cache Directory only re-points rclone by
default — the already-downloaded bytes at the old location are abandoned.
**Cache Directory Migration** physically relocates both trees (copy →
verify byte size → delete per file, with a same-volume atomic-rename fast
path, a free-space preflight, live progress, cancellation, resume, and
auto-rollback on an integrity failure) so a warm cache survives a directory
change. Two profiles can address the **same on-disk bytes** when one
remote path nests inside another's (e.g. `Kaiju/KAIJU` and
`Kaiju/KAIJU/Reaper` sharing a cache root) — `CacheMigrationPlanner`
classifies siblings into **overlapping** (same bytes; an unresolved
overlap rejects the move) vs merely **same-root** (disjoint bytes; offered
as an optional, separate co-migration).

Three entry points, all going through `SyncManager.startCacheMigration` /
`migrateCacheDirectory`:

- **Save-time prompt** — changing Cache Directory and pressing Save in
  `ProfileDetailView` opens `CacheMoveSheet`, offering *Move existing
  cached files* / *Leave them behind* / *Start fresh (clear the old
  cache)*; the move (with progress and cancel) runs BEFORE the profile
  remounts. `SyncManager.cachePathChangeIntent` (`ConfigReconciler.swift`,
  `nonisolated static` — the headless CLI reasons about the same overlap
  classification without a MainActor context) decides whether Save needs
  to prompt at all.
- **Offline Files "Move Cache…"** — `OfflineFilesSection` opens the same
  sheet in destination-picker mode, without editing the profile form.
- **CLI** — `synctray cache move <name|shortId> --to <path>
  [--include-overlapping]`, blocking until done; refuses an unresolved
  overlap unless `--include-overlapping` is passed (there's nobody to
  prompt non-interactively).

The orchestration (`SyncManager.migrateCacheDirectory`) cancels any
in-flight offline warm for the affected profiles first (a warm actively
reads through the mount — racing a move is a corruption path), uses the
existing `SyncSetupService.uninstall` graceful volume detach before moving,
runs the engine off the main actor, persists the new `vfsCachePath`
**only** on a `.completed` outcome (so a `.profile.json` never names an
incomplete cache), then re-installs on **every** exit path — completed,
failed, cancelled, or a thrown error — and re-pushes the FinderSync App
Group data. An external `~/.config/synctray/profiles/*.profile.json` edit
of `vfsCachePath` deliberately does NOT trigger a migration (there's no one
to prompt and a multi-hour unattended relocation from a file write would be
a hostile surprise) — it keeps today's re-point-only `.reinstall` behavior.

New source files: `SyncTray/Services/CacheMigrationPlanner.swift` (pure —
subtree/overlap/exclusion planning, no I/O), `SyncTray/Services/CacheMigrationService.swift`
(the injected-filesystem copy → verify → delete engine), `SyncTray/Models/CacheMigrationProgress.swift`
(published per-profile progress), and `SyncTray/Views/Settings/CacheMoveSheet.swift`
(the shared sheet for both UI entry points).

### How It Works
1. User configures a profile: local path, rclone remote, and sync interval
2. SyncTray generates a shell script and launchd plist for scheduled syncs
3. LogWatcher monitors the sync log file for state changes and progress
4. DirectoryWatcher monitors the local folder for file changes (triggers immediate sync)
5. NotificationService batches and displays file change notifications

## Architecture

```
SyncTray/
├── Models/           # Data models and state types
├── Services/         # Business logic and background services
├── Views/            # SwiftUI views
├── Assets.xcassets/  # App icons and images
└── SyncTrayApp.swift # App entry point and AppDelegate
SyncTrayFinderSync/   # FinderSync app extension (kext-free, sandboxed)
├── FinderSyncExtension.swift # FIFinderSync subclass — contextual menu, badges, IPC
├── Info.plist        # NSExtension point: com.apple.FinderSync
├── SyncTrayFinderSync.entitlements # App sandbox + App Group (7HVK85DZG7.group.com.synctray.app)
└── Assets.xcassets/  # Badge images (badge-cloud, badge-downloaded)
```

### FinderSync Extension

The `SyncTrayFinderSync` app extension adds a right-click Finder contextual menu
(**SyncTray ▸ Available Offline**, a single checkmarked toggle: checked = kept offline,
unchecked = streams online-only) plus cloud/checkmark file badges, for directories
inside rclone NFS mount paths. Release extension bundle ID: `com.synctray.app.findersync`.
Requires no kernel extension (kext-free NFS backend only).

#### App Group IPC Contract

Two distinct IPC mechanisms are used. Both use App Group ID `7HVK85DZG7.group.com.synctray.app`:

| Direction | Mechanism | Key / File | Contents |
|-----------|-----------|------------|----------|
| Host → Extension | `UserDefaults(suiteName: "7HVK85DZG7.group.com.synctray.app")` | `com.synctray.app.mountPaths` | `[String]` — active NFS mount paths |
| Host → Extension | `UserDefaults(suiteName: "7HVK85DZG7.group.com.synctray.app")` | `com.synctray.app.profileData` | `[[String:Any]]` — profileId, pinnedDirectories, vfsCachePath per profile |
| Extension → Host | JSON file in App Group container | `pending-pin-request.json` | `{action, profileId, paths[]}` |
| Extension ↔ Host | Darwin distributed notification | `com.synctray.app.pinRequest` | Zero-payload wake signal — **bidirectional** |

The `com.synctray.app.pinRequest` notification is used **both ways**: the extension posts
it to wake the host when a pin/unpin request file is pending; the host posts it
(`SyncManager.notifyFinderSyncReload`) after it updates the App Group data (on pin/unpin
**and** whenever mount paths change in `updateAppGroupMountPaths`) so the extension
reloads its `directoryURLs` and repaints badges. The host reads/deletes
`pending-pin-request.json` on each notification and on a 1-second fallback poll timer
(active only when mount profiles exist); its own posts find no file → harmless no-op.

#### Extension lifecycle — loading & auto-refresh

Finder (not SyncTray) owns the extension process and **does not reload the plug-in when
the app bundle is replaced** (e.g. by `brew upgrade`) — it keeps serving the pre-upgrade
binary until Finder is relaunched. SyncTray manages this so the user needn't restart
Finder by hand:

- **On quit** (`applicationWillTerminate`) it `pkill`s `SyncTrayFinderSync`, so no stale
  extension process lingers.
- **On launch** (`refreshFinderSyncExtensionIfNeeded`) it re-registers the appex with
  `pluginkit -a`, and — if the app version changed since `SyncTraySettings.finderSetupVersion`
  **and** the extension is enabled — relaunches Finder so it loads the new binary. Gated
  on *enabled* (no Finder flicker for non-Stream users) and *version changed* (at most
  once per upgrade).
- The launch relaunch can race the NFS mount coming up; the extension is re-woken when
  mount paths are written (see the bidirectional notification above), so it re-registers
  `directoryURLs` once the mount establishes.
- The cask's `uninstall quit: "com.synctray.app"` quits the app before an upgrade so the
  quit handler fires. The cask `caveats` still tells users to `killall Finder` as a manual
  fallback. **On a brand-new install the user must enable the extension once** in System
  Settings — a macOS consent gate no app can bypass; the in-app card guides it.

#### Code signing — required to test the extension; disabled on CI/release

macOS **will not load a Finder extension (or grant App Group access) in an unsigned
app**. So the FinderSync menu only appears in a **code-signed** build:

- **Local testing:** set your **Team** on *both* the `SyncTray` and `SyncTrayFinderSync`
  targets (Signing & Capabilities → Automatic), confirm the `7HVK85DZG7.group.com.synctray.app`
  App Group is on both, then Build & Run. Enable it once under System Settings →
  General → Login Items & Extensions → Extensions, and right-click a folder **inside a
  mounted Stream profile's path** (FinderSync only decorates registered mount dirs).
  `pluginkit -m -i com.synctray.app.dev.findersync` should list it once loaded.
- **Debug builds use a `.dev` bundle id** so a dev build never collides with an
  installed release. `BUNDLE_ID_SUFFIX` (`Config/Signing.xcconfig`, `[config=Debug] = .dev`)
  gives Debug the ids `com.synctray.app.dev` / `com.synctray.app.dev.findersync`;
  Release keeps `com.synctray.app` / `com.synctray.app.findersync`. Both extensions
  register independently, so `nr synctray:dev` no longer hijacks the brew app's Finder
  registration (previously the shared id made whichever built last invalidate the other).
  Caveat: if you enable **both** the dev and release extensions, Finder shows two
  "SyncTray" submenus — disable one while iterating. `scripts/dev.sh` targets the `.dev`
  id and the in-app enabled-check switches id via `#if DEBUG`.
- **CI / release build unsigned, then signed for release.** `CODE_SIGNING_ALLOWED=NO` is
  **not** hardcoded in the project — it is passed on the `xcodebuild` command line by both
  the CI `test` job (`.github/workflows/ci.yml`) and `scripts/release-ci.sh`. This keeps the
  build gate green without signing credentials while letting local dev sign normally.
  The offline menu needs Developer ID signing + notarization + App Group provisioning,
  so `scripts/release-ci.sh` re-signs the built app with Developer ID and notarizes it
  before publishing. It does this with the signing secrets and
  **refuses to publish without them** — the cask no longer strips quarantine, so an
  un-notarized release can't be installed (the local `scripts/release.sh` refuses
  outright). Setup is documented in [`docs/release-signing.md`](docs/release-signing.md).
  Local dev-setup steps live in [`DEVELOPMENT.md`](DEVELOPMENT.md).

#### Cross-Target String Constants

`kAppGroupID` (`7HVK85DZG7.group.com.synctray.app`), `kMountPathsKey`, and
`kPinRequestNotificationName` (`com.synctray.app.pinRequest`) are defined as string
literals in **both** `FinderSyncExtension.swift` and `SyncManager.swift` independently.
The two targets are separate compilation units. If you rename either constant, rename both.

#### VFS Content Warming (Bug Fix)

`VFSCacheService.warmDirectory(_:for:)` fixes a pre-existing bug: the old
`refreshPinnedDirectories` only called `/vfs/refresh` (listing-cache metadata), which
does not populate the rclone VFS content cache. `warmDirectory` now:

1. Calls `/vfs/refresh` first (listing cache pre-step).
2. Walks `profile.localSyncPath/<dir>` via `FileManager.enumerator`.
3. Opens each file ≤ 100 MB via `FileHandle` and reads 64 KB chunks — the act of
   reading through the NFS mount populates `~/.cache/rclone/vfs/…`.

I/O budget: sequential reads (not concurrent), 2 GB total ceiling per call, cancellable
between files via `try Task.checkCancellation()`.

**Skip files already fully cached (only download the missing delta).** Both
`warmDirectory` and `estimateWarmWork` check each file against the on-disk VFS cache
before reading it, and skip any that are already fully present. The decision is the pure
`VFSCacheService.isCacheComplete(metaJSON:expectedSize:)`: it reads the file's `vfsMeta`
sidecar and returns true iff the recorded `Size` matches, `Dirty` is false, and the
downloaded byte ranges (`Rs`) contiguously cover `[0, size)`. The estimate excludes cached
files from `filesTotal`/`bytesTotal` and reports them as `filesAlreadyCached`/
`bytesAlreadyCached` (surfaced in `OfflineFilesSection` as "N already offline" / "All N
files already offline"), so a re-warm of a warm cache is near-instant instead of re-fetching
the whole pinned set. `cacheSubtreeRoots(for:)` derives the `{vfs, vfsMeta}` roots purely
from the profile (sharing `cacheRelativePath(for:)` with `cacheDirectory(for:)`), and the
per-file lookup keys on the **mount-relative** path. Covered by `ConfigSelfTest`'s AC-23.

**Warm visibility + pause — a big pinned tree over a slow link, made legible.** Pinning a
large tree (e.g. `Reaper/Live`) means "download all of this now"; over a degraded link that
one-time fill runs for a long time and *saturates the link*, so interactive Finder browsing —
even of already-cached folders — stalls behind the warm's own reads. The fix is not to make
the warm faster (the link is the bound) but to make it **visible** and **yieldable**:
- **Visibility.** `WarmProgress.menuBarSummary` (pure, the single source of the compact copy,
  AC-WV1) renders the otherwise-invisible background download in the **menu bar** ("Caching
  offline — 103 GB / 180 GB") and alongside the existing detailed `OfflineFilesSection`
  progress row — so a long fill reads as temporary, not as a broken mount.
- **Pause.** The warm loop (`VFSCacheService.warmDirectory`) takes a `shouldPause` gate: while
  paused it stops *starting* new file reads (already-scheduled reads finish; at the usual low
  concurrency that's a file or two), handing the link back to the foreground. Two pause
  sources, both via `SyncManager.isWarmPaused(for:)`: the user's **manual** "Pause caching"
  toggle (`setWarmPaused`, menu bar + Offline Files), and an **auto-pause** when an app is seen
  reading the mount. Auto-pause reuses the auto-resume `lsof` busy-check:
  `SyncManager.warmInteractiveReaders(lsofOutput:)` = `blockingProcesses` (daemons already
  filtered) minus the warmer's own `"SyncTray"` process; a non-empty result arms a
  `warmAutoPauseCooldown` (30 s), re-armed each 5 s monitor tick while the app keeps reading
  (`refreshWarmAutoPause`, probed only for profiles with a LIVE warm). **Finder is deliberately
  NOT a reader** (it's in the ignored-daemon set) — it holds a mounted volume open forever, so
  counting it would pause the warm for the life of any open Finder window; the manual toggle
  covers the idle-Finder-browsing case. A failed/`nil` lsof does NOT pause (a missed pause just
  keeps warming — safe; unlike auto-resume, which fails closed). Pause state is in-memory and
  cleared when a run ends, so a later warm the user asks for starts un-paused. Telemetry:
  `synctray.offline.warm.paused` (`warm.pause_source`: manual/auto). An auto-pause also says
  WHICH process took the link: `refreshWarmAutoPause` passes the readers it found
  (`SyncManager.warmPauseReaders`) to `recordWarmPause`, whose "Offline warm paused" log carries
  `warm.pause_readers` and `warm.pause_reader_count`. The readers go on the log only (never
  the counter, for cardinality), as bounded labels (`TelemetryService.warmPauseReaderSummary`):
  an allowlisted macOS component by name (`QuickLookSatellite`, `iconservicesagent`,
  `revisiond`, `SyncTrayFinderSync`, …), `shell` for a shell or tmux with its working directory
  in the mount, and `app` for everything else, since a third-party app's name is never sent
  (the disclosure sheet says so). The full process names go to the local debug log. Covered by
  AC-WV1/AC-WV2/AC-WV3.
- **Self-healing back-off on a struggling link.** `warmDirectory`'s per-file read task reports
  whether it FAILED (threw mid-read, or got zero bytes for a non-empty file — the degraded-SMB
  "fetch a few KB, stall, retry" signature) instead of swallowing the error with `try?`. After
  `warmFailureBackoffThreshold` (3) consecutive failures the warm sleeps
  `warmFailureBackoffCooldown` (60 s) before retrying, so a link that can't complete downloads
  degrades gracefully instead of looping at ~1 MB/s re-fetching doomed files forever (observed
  thrash: one 28 MB WAV re-attempted 8× back-to-back, never completing, while the mount card
  flickered between a starting and a reset transfer). It resumes on its own. Surfaced via the
  `onStall` callback → `WarmProgress.backingOff`, which `menuBarSummary` renders as "Caching
  offline — paused (slow link)", and recorded as `synctray.offline.warm.paused` with
  `warm.pause_source=backoff`. A cancelled read is never counted as a failure.

**Warm on mount detection, not just app-driven mounts.** A Stream profile with
`mountAtStartup` is mounted by launchd at login/reboot (`RunAtLoad`) *without the app*,
so when the app later launches it finds the volume already mounted and
`mountProfilesAtStartup` skips it — meaning the app-driven mount warm never runs and
files added to the remote while away are never pulled into the offline cache. The 5s
mount monitor (`reconcileMountStatesOffMain`) closes this: when it first observes a
pinned mount-mode profile mounted, it fires a one-time `startWarm(trigger: "startup")`
(whose step 1 is a recursive `/vfs/refresh`, so newly-added remote files become visible
and download as uncached). The decision is the pure `SyncManager.shouldAutoWarmOnMount`,
gated by an `autoWarmedMounts` set so it warms **exactly once per mount session** — not
every 5s tick (`startWarm` supersedes rather than coalesces, so per-tick calls would
thrash) — and re-arms when the profile is seen unmounted, so a later remount warms again.
The app-driven mount path (`mountProfile`) sets the same flag so the two can't double-fire.
This also covers a slow fallback mount that established after `mountProfile`'s poll gave
up. Covered by `ConfigSelfTest` AC-24.

**Whole-tree listing warm on mount — the "Loading…" spinner fix, separate from the data
warm above.** rclone keeps TWO caches: the file-**data** cache (`--vfs-cache-mode full`,
populated by the pinned-dir warm above) and a separate directory-**listing** cache
(`--dir-cache-time 1000h`). They are independent — a folder can have its data warm and its
listing cold. The data warm only touches **pinned** folders (it downloads bytes, which is
expensive), so the first Finder browse of any *unpinned* folder is a live SMB `readdir`:
8–12 s on a slow Synology, sometimes intermittently failing with `directory not found`,
which is the endless "Loading…" spinner even on a plain streaming (non-Cache-Only) mount.
`SyncManager.startListingWarm` closes this: the same 5 s mount monitor, on first seeing a
profile mounted **streaming**, warms every directory listing up front
(`VFSCacheService.refreshAllListings`) — so subsequent browsing is served from the 1000 h
listing cache (~0.1 s) everywhere, not just under pinned folders. It is **metadata only —
no file bytes are downloaded**, so it is cheap enough to run tree-wide and needs no
pinned-dir gating.

**Why a per-subtree DESCENT, not one recursive `/vfs/refresh`.** rclone's recursive refresh
is unreliable on large SMB trees: it answers HTTP 200 with `{"result":{"<dir>":"directory
not found"}}` for a big subtree while succeeding on small ones (measured on the real
Synology mount, rclone 1.73.2: the whole `Reaper` subtree fails on **every** attempt,
`Reaper/Live` and `Media` succeed). So a single root recursive call reliably fails, and
retrying that same call never helps — the first implementation did exactly that and silently
no-op'd on the real mount (telemetry showed `listing_warm.outcome=failed`, 3/3 attempts,
while Finder stayed slow). The fix descends: for each directory it tries the cheap recursive
refresh first (one call warms a small subtree); only where that returns a non-`OK` result
does it cache that one level with a **non-recursive** refresh (which always succeeds once the
RC server is up) and recurse into the children, enumerated via `operations/list` (server-side
— no NFS read; its own `recurse` option returns nothing on this backend, so it is used one
level at a time). The walk is bounded (`maxDirectories` 5000, `maxDepth` 12) and honours
cancellation. Success is still "every per-dir result is `OK`" (`listingResultAllOK` — a
`directory not found` on an otherwise-200 response is the descend signal, not a success), and
a transport error on the **root** node retries with backoff (`startRetries`) to ride out the
window right after the mount edge before the RC server has started. A `failed`/partial
outcome is **non-fatal** — the mount stays fully usable and folders warm lazily on first
browse. `startListingWarm` passes `profile.fullRemotePath` as the rclone Fs so the descent
can list subdirectories.

**Back-off guard — the descent must not flood a failing backend.** The non-recursive refresh
ALWAYS succeeds against a healthy backend (the big-subtree case fails only the recursive
walk, not the shallow one), so a run of shallow failures means the backend connection itself
is dropping its reads. Continuing to walk then is actively harmful on a flaky/congested link
(e.g. SMB over a double-NAT mesh): the descent fires hundreds of listing requests at a NAS
that's already failing, which is self-amplifying — the mount never attaches, launchd's
`KeepAlive` restarts it, the warm re-fires, and the whole machine's network hangs (observed
live: 5 agent restarts, each re-flooding, until the mount was stopped). So the descent counts
CONSECUTIVE refresh failures and aborts the whole walk at `maxConsecutiveFailures` (4),
reporting `outcome=aborted` (the pure `VFSCacheService.listingDescentShouldAbort`). Two things
back this up: the per-level `shallowTimeout` (30s, not the recursive 300s) bounds each failing
call, and a cooldown (`SyncManager.warmRefireCooldown`, 180s) stops a thrashing mount from
re-firing on every restart — applied to BOTH the listing warm (`lastListingWarmStart`) and the
automatic ("startup") pinned-DATA warm (`lastAutoDataWarmStart` in `startWarm`), since the data
warm's file downloads were actually the dominant load in the observed hang. (A user-driven
`manual`/`finder_pin` warm is an explicit action and is never throttled.) These were the
amplifiers that turned one slow NAS into a network-wide hang.

Gated on `streaming` (a Cache Only union mount reads local upstreams — nothing remote to
enumerate, and no RC API) and once per mount session via the pure
`SyncManager.shouldWarmListingsOnMount` + a `listingWarmedMounts` set (re-arms on unmount,
mirroring the data warm), so the walk never fires every tick. Measurable via
`synctray.mount.listing_warm` (`listing_warm.outcome` incl. `aborted`,
`listing_warm.directories_warmed`/`_failed`) + the `Mount listing warm` log. Covered by
`ConfigSelfTest` AC-LW1 (the once-per-mount gate) and AC-LW2 (the descent's result-parsing,
path-join, and abort-threshold primitives).

**Spotlight exclusion on mount — the OTHER "Loading…" cause, and why a warm listing cache
isn't enough on its own.** Even with every folder listing warm (above), Finder can still
spin, because a warm *listing* cache doesn't stop macOS from *reading file data*. On a
freshly-mounted network volume, the Spotlight importer (`mds`/`mdworker`) — and QuickLook
thumbnailing — walk the tree and read every file THROUGH the mount to index it (observed on
a real 73 GB Kaiju mount: 10+ GB pulled at 75 MB/s right after mount, sequentially reading
media files in whatever folder the user opened). That bulk read monopolises the mount's
`--transfers` download slots, so Finder's own `readdir`/`getattr` for the folder you're
looking at queues *behind* the indexer — the spinner returns despite a warm listing cache.
The fix is the Apple-documented whole-volume opt-out: `SyncManager.writeSpotlightExclusionMarker`
drops an empty **`.metadata_never_index`** file at the mount root (`VFSCacheService.writeSpotlightExclusionMarker`,
pure/idempotent — `written`/`exists`/`failed`/`skipped`), fired on the SAME first-streaming-mount
edge as the listing warm. `mds` keys on the marker's mere presence and skips the entire
volume. Two deliberate design points:
- **App-side write, not the launchd script** — the mount root is on an external drive, where
  the script's `/usr/bin/python3` is TCC-denied (the same reason the Cache-Only exclude list
  is app-written); the app holds the grant.
- **The marker lands on the REMOTE** (mount root = remote root; there's no local shadow for a
  streaming mount), so it persists and is present at every FUTURE mount BEFORE Spotlight
  evaluates the volume — the one hidden dotfile synced to the NAS is the accepted, standard
  cost (rclone-mount setups do exactly this). The first-ever mount may still get partially
  indexed before the write lands; every mount after is clean. The marker can't be scoped
  per-client, so a side effect is that it also disables Spotlight indexing of that share for
  ANY other Mac that mounts the same NAS path directly (not just SyncTray's stream mount) —
  accepted, since a Spotlight-indexed streamed share is the very cost this removes, and a NAS
  share is rarely something users Spotlight-search as a local volume anyway.

Measurable via `synctray.mount.spotlight_marker` + the `Mount Spotlight marker` log. Covered
by `ConfigSelfTest` AC-SM1.

**The check deliberately ignores modtime — and that is the whole point.** Under
`--vfs-cache-mode full` rclone re-validates a `size,modtime` fingerprint on every open;
on a **fingerprint-unstable backend (SMB especially)** the modtime drifts, the fingerprint
check fails, and rclone re-downloads a *complete* cache copy. That is exactly the bug this
guards against (observed: a manual warm re-fetching all 12,179 files / ~95 GB over SMB at
~1.2 MB/s ≈ 22 h, per the `synctray.offline.warm.*` telemetry), so gating the app-side skip
on modtime would re-inherit it. By skipping the open entirely for a byte-complete cache
entry, rclone never gets the chance to needlessly re-fetch. Trade-off: a **same-size**
in-place remote edit won't re-warm until the cache entry is otherwise invalidated (a
different-size edit still does, since the size check fails). On the **fallback** remote the
primary-derived cache roots may not resolve, in which case the skip simply doesn't apply and
the warmer reads as before — safe degradation.

### Encrypted rclone.conf

`rclone config encryption` configs work unattended. The password lives in the macOS Keychain
(`RcloneConfigPassword`: service `com.synctray.rclone-config`, `.dev` suffix on Debug builds,
account `rclone.conf`) and never in a profile file, plist, log, telemetry or argv.

- **How rclone gets it.** The app's rclone children are built by `RcloneProcess.make` (or take `RcloneConfigPassword.rcloneEnvironment()`), which sets
  `RCLONE_PASSWORD_COMMAND="<SyncTray exe>" rclone-password get`. rclone runs it WITHOUT a shell (it splits the string itself: spaces, CSV-style double quotes with `""` for a literal quote), so the path is double-quoted — single quotes would be read as part of the path, which an end-to-end run caught. AC-EC2 drives real rclone against a hostile path.
  rclone only runs it when the config IS encrypted. The generated sync script exports the same
  command (so launchd runs work) unless `RCLONE_CONFIG_PASS` or the user's own
  `RCLONE_PASSWORD_COMMAND` is already set — theirs wins. The shared script is rewritten at every
  launch, so an app move or upgrade follows; setting or clearing the password needs no reinstall.
- **Why the app binary, not `/usr/bin/security`.** The item's default access list trusts only the
  signed SyncTray, so `security find-generic-password` from another process gets a Keychain prompt.
  **This does not make the password private from the user's own processes:** `rclone-password get`
  prints it to whoever runs it, so any process running as the same user can read it by running the
  SyncTray binary. That is a conscious acceptance, the same boundary as the rest of this app (a
  same-user process can already read `rclone.conf`'s encrypted blob, drive launchd, and run rclone
  as the user); the encryption protects the file at rest and when copied elsewhere, not against
  code already running as the user. An unsigned dev build may show a Keychain prompt once.
- **Dev and release builds have separate shared scripts.** The generated script embeds the
  launching binary's path in `RCLONE_PASSWORD_COMMAND`, so a script shared by both would send the
  release profiles' scheduled runs to a dev binary (and its `.dev` Keychain item) whenever a Debug
  build launched. `SyncProfile.sharedScriptPath` is therefore
  `~/.local/bin/synctray-dev/synctray-sync.sh` in Debug builds and `~/.local/bin/synctray-sync.sh`
  in Release; the file NAME is the same (process identification matches on it). Agents a dev build
  installs point at the dev script; the release agents are never touched by it.
- **Never block the main thread on it.** `readRemoteConfig`/`listRemotes` run rclone (and so the
  password command) on an encrypted config. View-body code uses the non-blocking
  `cachedRemoteConfig`; the wizard, `AddRemoteSheet` and `ProviderFieldsView` read off the main
  thread; `computeFallbackRequiresCacheRebuild` (profile install) uses `cachedRemoteConfig` on the
  main thread and treats a cold cache as "unreadable" (the safe REMOTE-swap default).
- **No direct parsing of an encrypted file.** `RcloneConfigService.configIsEncrypted()` looks for the
  `RCLONE_ENCRYPT_V0:` marker (rclone writes a comment line before it). When set, `readRemoteConfig`
  and telemetry's `readConfigContents` read `rclone config dump` instead (`dumpConfig`, cached 5 s),
  and the script's `check_no_cert` reads the dump too. Plain-text configs keep the file reads.
- **Remote add/edit.** On an encrypted config `addRemote`/`updateRemote` use
  `rclone config create … --non-interactive --no-obscure` instead of appending text (which would
  corrupt the file). The values are rclone arguments, so they show in `ps` for that moment. Plain-text
  configs are unchanged.
- **Errors.** `SyncLogPatterns.isRcloneConfigPasswordError` turns rclone's decrypt failures into the
  banner action "Set rclone Password" (opens App Settings via `.selectAppSettings`), and
  `categorizeError` files them under `config_decrypt_failed`. `synctray doctor` has an `rclone config`
  check. Settings has an "Encrypted rclone config" row, shown only when the file is encrypted or a
  password is stored; Save verifies the password against rclone first.
- **Known limit.** The app still hard-codes `~/.config/rclone/rclone.conf`; an `RCLONE_CONFIG`
  override isn't honoured.
Covered by `ConfigSelfTest` AC-EC1–AC-EC6 (AC-EC4 drives real rclone against an encrypted fixture).

### Models/

| File | Purpose |
|------|---------|
| `SyncProfile.swift` | Profile model with sync paths, remote config, fallback remote config, computed file paths |
| `SyncState.swift` | Sync state enum, progress struct, file change model, `ActiveTransport`, `MountMode` (the four Cache-only-aware mount states), `SyncLogPatterns` for log parsing |
| `RcloneLogEntry.swift` | JSON models for parsing rclone `--use-json-log` output |
| `Settings.swift` | Global app settings (debug logging toggle, auto-fix sync issues toggle), plus `MenuBarIconStyle` / `MenuBarIconAppearance` — the menu bar icon's look (see "Menu bar icon appearance" below) |
| `CacheMigrationProgress.swift` | Published per-profile progress for a cache-directory move (`CacheMigrationProgress`, shared `TransferFormat` byte/rate/elapsed helpers) |

### Services/

| File | Purpose |
|------|---------|
| `SyncManager.swift` | Central orchestrator - manages all profile states, log watchers, directory watchers |
| `ProfileStore.swift` | File-backed, file-authoritative profile persistence — reads/writes per-profile `{shortId}.profile.json` files (see "File-Backed Configuration" below); dual-writes the legacy `syncProfiles` UserDefaults blob write-only |
| `SyncSetupService.swift` | Generates sync scripts, launchd plists, manages agent install/uninstall |
| `LogWatcher.swift` | FSEvents + polling hybrid file watcher for rclone log files |
| `LogParser.swift` | Parses plain text and JSON log lines into typed `ParsedLogEvent` |
| `DirectoryWatcher.swift` | FSEvents-based directory monitoring with debouncing |
| `ConfigFileWatcher.swift` | FSEvents watcher on `~/.config/synctray` for external profile/settings edits; self-write suppression via `ConfigSelfWriteRegistry` |
| `ConfigReconciler.swift` | `SyncManager.reconcileAction` (shared launchd install/uninstall/reinstall delta logic), `SyncManager.applyExternalCreateIfNeeded`/`ExternalCreateOutcome` (create-from-file decision), `warmReconcileNeeded`/`applyWarmReconcileIfNeeded` (orthogonal app-side warm delta — pinned dirs / warm-exclude globs), and `SettingsReconciler` (isolated launch-at-login apply) |
| `AppSettingsFileStore.swift` | Reads/writes `~/.config/synctray/settings.json` — an enumerated mirror of the app-wide settings: on/off `SafeKey`s and validated `StringKey`s (the menu bar icon); no secrets, no telemetry IDs |
| `ConfigSchemaInstaller.swift` | Copies the committed JSON Schemas into `~/.config/synctray/schema/` at launch |
| `ConfigSelfTest.swift` | `#if DEBUG` host self-test suite (`SyncTray --self-test`) — round-trip (incl. `warmExcludePatterns`), migration + migration-integrity, reconcile-delta, warm-reconcile-trigger, warm-skips-cached, self-write, isolated-login, external-create, and CLI assertions |
| `NotificationService.swift` | Batched macOS notifications with action support |
| `TelemetryService.swift` | Opt-in OTel telemetry (traces, metrics, logs) via OTLP/HTTP |
| `CacheMigrationPlanner.swift` | Pure cache-directory-move planning — `CacheTreeKind` (`vfs`/`vfsMeta`), subtree/overlap/exclusion resolution, no I/O; refuses a move while the profile's Cache-only overlay has pending files |
| `CacheMigrationService.swift` | The cache-move engine — injected `CacheMigrationFileSystem`, free-space preflight, copy → verify → delete per file with a same-volume rename fast path, cancellation, resume, rollback |
| `OverlaySyncService.swift` | Cache-only overlay sync-back engine — scans the overlay, plans per-file upload/conflict decisions (`plan`), uploads with verify-then-delete (`run`, `.drain`/`.keep` modes), conflict-copy naming, and the manifest read/write "Upload Now" relies on |
| `LegacyOfflineLink.swift` | Cleans up the retired "(Offline)" sibling browse point left behind by an upgrading install; never creates anything |
| `DiagnosticReport.swift` | User-sent diagnostic reports (see "Diagnostic reports" under Telemetry) — `DiagnosticReport` model + `render()`, `DiagnosticReportCode` (`ST-XXXXXX`), `DiagnosticRedactor`, `DiagnosticReportBuilder` (injected `DiagnosticReportEnvironment`, never-read list), `DiagnosticOTLPEncoder` (pure OTLP/HTTP JSON), `DiagnosticReportUploader` |

### CLI/

| File | Purpose |
|------|---------|
| `SyncTrayCLI.swift` | Headless `synctray` CLI — `CLICommand`, `parse`/`execute`/`run` (pure over `CLIEnvironment`), `doctorChecks`, `resolveProfile`, `applyProfileAssignment` (bounded `profile set` key set); mutating commands (`profile create`/`show`/`set`/`enable`/`disable`/`delete`, `settings set`, `sync`, `mount`/`unmount`, `install`/`reinstall`) drive `ProfileStore.writeProfileFile` + `SyncSetupService`; `runMeasured` records one `synctray.cli.invoked` event + flushes; dispatched from `SyncTrayApp.init` before SwiftUI/`SyncManager` |
| `CLIShimInstaller.swift` | Writes/refreshes the `~/.local/bin/synctray` shim on every launch; marker-guarded so it never clobbers a non-SyncTray file |

### File-Backed Configuration

`~/.config/synctray/` is the editable, authoritative surface for SyncTray's
configuration: an external agent or human can hand-edit these files and the
running app applies the change live, without a restart.

| Path | Contents | Notes |
|------|----------|-------|
| `profiles/{shortId}.profile.json` | Full `SyncProfile`, including `isEnabled`, `isMuted`, `mountAtStartup`, and the app-side warm fields `pinnedDirectories` / `warmExcludePatterns` | NEW authoritative file. Written by `ProfileStore.save()` (encodes the whole model, so any new `SyncProfile` field flows in automatically); read by `ProfileStore.load()` (file-authoritative). References `../schema/profile.schema.json` via `$schema`. |
| `profiles/{shortId}.json` | Derived, script-only subset (frozen key set) | Unchanged, byte-for-byte — this is `SyncSetupService.generateProfileConfig`'s output, consumed only by the sync shell script. The app never reads it back, except to rewrite a stale `mountModePath` at launch (`SyncSetupService.refreshMountModePathIfChanged`). |
| `settings.json` | Every app-wide setting: the on/off `SafeKey`s (`debugLoggingEnabled`, `autoFixSyncIssues`, `telemetryEnabled`, `launchAtLogin`) and the validated `StringKey`s (`menuBarIconStyle`, `menuBarIconSyncingColor`, `menuBarIconIdleColor`) | Written by `AppSettingsFileStore`. Never contains secrets or telemetry identifiers (`installationId`, `anonymousUserId`). An invalid value is ignored (key left unchanged). Launch applies the file BEFORE rewriting it from the app's state, so an edit made while the app was closed isn't discarded — but only the keys changed outside the app since it last wrote the file (`AppSettingsFileStore.keysChangedSinceLastWrite` against the `settingsFileLastWrittenSnapshot` the app's whole-file write stores in `UserDefaults`; the CLI's merge write doesn't update it, so a CLI change counts as outside), so an in-app change made without a file write, like the telemetry banner's opt-in, is never reverted by the stale value. Never `launchAtLogin`, which a stale file must not use to undo a System Settings change. A running app's live apply (`applyExternalSettingsEdit`) uses the same filter (including `launchAtLogin`; with no snapshot every valid key counts), so an in-app change is never reverted by a stale file there either, then rewrites the file. The schema's properties must equal `AppSettingsFileStore.allKeyNames` (AC-ST1). |
| `schema/profile.schema.json`, `schema/settings.schema.json` | Committed JSON Schemas | Copied out of the app bundle by `ConfigSchemaInstaller` at every launch. Kept in lockstep with `SyncProfile.CodingKeys` by the fail-closed `scripts/check-schema-in-sync.sh`, run locally and in CI. |

**Live apply, not a struct swap.** A single `ConfigFileWatcher` (FSEvents,
~1s debounce) watches the whole `~/.config/synctray` directory. Every edit —
from the UI's Save button or an external file write — routes through the SAME
reconcile path (`SyncManager.applyExternalProfileEdit` /
`applyExternalSettingsEdit`), which mirrors the reinstall/enable/disable
decision `ProfileDetailView.saveProfile` used to compute inline (now shared
via `SyncManager.reconcileAction`, `ConfigReconciler.swift`). A watcher that
only swapped the in-memory struct would leave a running launchd agent stale
after an external edit — this is why the file, not memory, is authoritative,
and why both paths share one decision function.

**Creation via file, not just editing.** Dropping a NEW `*.profile.json` whose
`id` is UNKNOWN to `ProfileStore` creates that profile — this is no longer
silently ignored. `applyExternalProfileEdit` routes an unknown-but-decodable id
to `SyncManager.applyExternalCreateIfNeeded` (`ConfigReconciler.swift`): the
profile is always persisted; the launchd agent is installed only when it's
`isEnabled && isValid`, so an agent can stage a profile and flip it on in a
second edit. A dropped file whose basename isn't the canonical
`{shortId}.profile.json` is rewritten to the canonical name and the original
pruned (the canonical write notes its own hash in `ConfigSelfWriteRegistry`, so
this can never loop). See `ConfigSelfTest`'s AC-C1–AC-C5 for the exact
enabled/disabled/garbage/canonicalize/telemetry matrix.

**Threat model — this is a conscious acceptance, not an oversight.** Creating and
installing a launchd agent from a dropped file is the deliberate goal: an agent or
a human edits files under `~/.config/synctray` to set SyncTray up. It does not
widen the trust boundary. Every writer of `~/.config/synctray/profiles/` already
runs as the user, and a same-user process can write a `~/Library/LaunchAgents/*.plist`
and `launchctl load` it directly — SyncTray adds no privilege the attacker lacked.
The profile files are also credential-free: rclone remotes and secrets live in
`~/.config/rclone/rclone.conf`, never here, so a malicious drop can schedule an
agent but can't exfiltrate or forge credentials through this path.

**Warm reconcile is orthogonal to the launchd reconcile.** Editing an app-side
warm field — `warmExcludePatterns` or `pinnedDirectories` — changes what the VFS
warmer downloads, not the launchd script/plist/agent, so `reconcileAction`
returns `.none` for it. `applyExternalProfileEdit` therefore ALSO runs a separate
app-side warm reconcile (`applyWarmReconcileIfNeeded` → `applyWarmReconcile`): on
a currently-mounted mount-mode profile it re-pushes the App Group data and
re-warms via `VFSCacheService`, reusing the exact primitives the in-app
pin/unpin path uses (`updateAppGroupMountPaths` + `startWarm`) so the two can't
drift. A warm-only edit NEVER reinstalls the agent or remounts.

**"Don't Sync" patterns (`syncExcludePatterns`) follow the same orthogonal
pattern — and must never join the reinstall set.** Two-Way and One-Way profiles
have a "Don't Sync" list in the profile editor (`DontSyncSection`, sharing
`ExcludePatternListEditor` with "Don't Download"). The patterns use the exact
syntax and matching rules of `warmExcludePatterns`; `SyncExcludeFilter`
(`SyncSetupService.swift`) rewrites each one into the rclone rule(s) that exclude
the same files (rclone's unanchored rules match at any depth, its `**/` needs at
least one folder, and `[ ] { } \` are syntax to it) and keeps them in a managed
block at the TOP of `{shortId}-exclude.txt` (first match wins in rclone, so a
pattern beats any hand-written `+` include below). Changing the patterns never
touches the lines outside the block (when `uninstall` deletes the file, as disable
and delete always do, the next install recreates it from the defaults). The sync script re-reads that
file on every run, so an edit only needs the file rewritten, and `reconcileAction`
returns `.none` for it — never a reinstall (which would unload the agent and stop
any sync in progress for no reason a pattern edit needs). The external-edit watcher
and the CLI's `writeProfile` still write immediately, through
`applySyncFilterReconcileIfNeeded` / `writeSyncExcludeFilter`.

**The in-app editor is staged until Save, not written on every keystroke.**
`DontSyncSection` binds its list to `ProfileDetailView`'s own `@State
syncExcludePatterns` (`@Binding var patterns`, not a `SyncManager` call) — an edit
only updates the form, exactly like every other field, and the caption says so
("…apply when you Save"). `hasChanges` compares it against `profile.syncExcludePatterns`
so Save lights up on a pattern-only edit too. Pressing Save computes
`SyncManager.filterSaveFollowUp(filterChanged:needsReinstall:runLive:installed:)` —
a pure decision table: a reinstall-needing Save always wins (`.none`; the agent's own
`RunAtLoad` starts the sync); otherwise a filter-only change with nothing running is
`.syncNow` (write the filter, clear the error, trigger Sync Now immediately); with
something running it's `.confirmStopThenSync`, which shows a "**Stop the Current Sync
and Apply?**" confirmation before anything is persisted — Cancel leaves the form
exactly as dirty as it was. Confirming (`applyFilterSaveAndFollowUp`) writes the filter
and clears the error FIRST (so "saved == applied on disk" holds even if the stop gives
up or the window closes), then calls `SyncManager.stopRunThenSync`, which joins an abort
already in flight or starts one via the existing `abortSync` (CLAUDE.md Rule 9 — no new
signalling, no agent load/unload, no pause, no lock touch) and, once it has ended,
triggers Sync Now; `runSyncScript` still performs the deferred agent load a stopped
initial sync needs. Telemetry: `recordProfileLifecycleOperation(operation:
"apply_sync_filter", …)` with `result` one of `sync_now`, `stop_requested`, `restarted`,
or `not_restarted` (the stop gave up before the sync could be restarted, or the profile
was deleted or disabled while the stop was in progress).

Behaviour to know: matching files stop syncing but are never deleted on either side
(bisync sees them vanish from both listings; one-way `sync` leaves excluded files at
the destination). A new pattern that covers more than half of a two-way profile's files
trips bisync's `--max-delete` (50%) safety abort, because the newly-excluded files count
as deletions against the prior listing — and since an abort leaves that listing
unchanged, every later run aborts too until the pattern is removed. Adding broad
patterns in steps avoids it. Covered by `ConfigSelfTest` AC-DS1–AC-DS8.

**macOS blocked access — Photos/Photo Booth libraries and other privacy-protected
paths.** rclone's local backend reports a path macOS privacy controls (TCC) won't let
it read as EPERM, `… open /Users/me/Pictures/Photos Library.photoslibrary: operation
not permitted` — not POSIX permissions, so nothing but excluding the path or granting
access fixes it, and until then rclone also refuses every deletion ("not deleting files
as there were IO errors") and the run exits 1. Four pieces, one predicate
(`SyncLogPatterns.operationNotPermittedPath` / `macOSBlockedPath`, which counts a path as
a macOS block only when it is the profile's local folder or inside it — a remote
server's EPERM is not):
- **Default excludes.** `SyncExcludeFilter.DefaultExclude.photosLibrary` (`-
  *.photoslibrary/**`) and `SyncExcludeFilter.DefaultExclude.photoBoothLibrary` (`- Photo
  Booth Library/**`) are both in `defaultExcludeFilter`, so new filter files never sync
  either kind of library (a live database macOS won't let other apps read, and one a
  file-by-file copy can break while Photos/Photo Booth has it open). They are plain user
  content, not a managed block — deleting one is how a user who has granted access syncs
  that library. Existing files get the Photos rule once from migration v5, and the Photo
  Booth rule once from `MigrationV8PhotoBoothLibraryExclude` (below) — both built on the
  same shared `DefaultExcludeMigration` body, so they apply it identically (filter written
  before any resync-pending marker, rolled back if the marker write fails).
- **Banner stages, Save applies (plan: staged "Don't Sync" / stop-and-apply).**
  `ProfileDetailView` checks for a macOS block before `detectErrorAction` and offers
  **Exclude from Sync** — `stageBlockedPathExclusion()` appends the anchored pattern from
  `SyncExcludeFilter.excludePattern(forBlockedPath:localSyncPath:isDirectory:)` to the
  form's staged `syncExcludePatterns` ONLY (no filter write, no error clear, no sync
  trigger — it starts no run, so unlike every other recovery action it stays enabled
  while a sync is live). The button becomes a disabled "Excluded (unsaved)" once staged,
  with "Added to Don't Sync below — press Save to apply." underneath; actually applying it
  goes through the same staged "Don't Sync" Save flow described above — immediately
  (`.syncNow`) when nothing is running, or behind the "**Stop the Current Sync and
  Apply?**" confirm when something is. **Open Privacy Settings** (Full Disk Access) is the
  other option, unchanged. The copy deliberately doesn't name which binary needs access:
  launchd runs the sync script directly, not as a child of SyncTray, so a grant to the app
  alone may not reach a scheduled run. `LogParser` skips its 200-character truncation for
  these messages, since the path is at the end.
- **Notification.** The sync-failure notification says "macOS blocked access to “X”." instead
  of rclone's raw line.
- **Telemetry.** `.syncFailed` gives `recordSyncFailed` the run's FIRST error
  (`profileErrors`, which keeps the first error or the first critical one) rather than
  rclone's closing notice, which only says what was skipped because of it and filed every
  such failure as `error.type=other`. `categorizeError` maps "operation not permitted" to
  `permission_denied` and the closing "not deleting … as there were IO errors" notice to
  `io_errors_blocked_deletes`. The banner action itself records `recovery.result = "staged"`
  (not `"started"`) since it starts no run.
Covered by `ConfigSelfTest` AC-PL1–AC-PL6.

**The sync folder itself can be the blocked path — and a scheduled run is checked, not the app.**
launchd starts the sync script, so macOS applies its privacy controls to *that* process: an
app-launched sync (Sync Now, Fix Sync Issues, auto-fix) can read `~/Documents` while every
scheduled one gets `open /Users/me/Documents: operation not permitted` (issue #143). Three pieces:
- **No displacement.** After that line bisync logs "Error is retryable without --resync due to
  --resilient mode.", which `isCriticalError` matches (it says "resync"), so it used to replace the
  stored denial and the banner offered Fix Sync Issues, which can't lift a privacy block. The
  `.errorMessage` handler now stores through `SyncLogPatterns.shouldReplaceStoredError`, which never
  replaces a local access denial in the sync folder. So the banner, the notification and telemetry
  (`permission_denied` plus the access-denial attributes, not `out_of_sync`) see the denial, and
  auto-fix, which only acts on `isOutOfSyncError`, does not fire.
- **Folder-itself copy.** A path that is the sync folder (`SyncExcludeFilter.isSyncFolderItself`)
  can't be excluded, so the banner offers only Open Privacy Settings and says Full Disk Access must
  be granted to the program that runs scheduled syncs (`/bin/bash`) as well as SyncTray; the
  notification says "Open SyncTray to allow access."
- **Script probe.** For a Two-Way or One-Way profile whose local folder is privacy-protected
  (`SyncPathKind.isPrivacyProtected`, written by the app as `localPathPrivacyProtected` in the derived
  `{shortId}.json`; always false for a mount), the script reads the folder once with `/bin/ls` before
  rclone starts (`[[ -r ]]` can pass under TCC). On "Operation not permitted" / "Permission denied" it
  logs the JSON error line rclone would (`failed to open directory "": open <path>: …`, `source`
  `synctray-sync.sh`), the "failed with exit code 1" line, and exits 1 without starting rclone. Any other
  failure is rclone's to report.
Covered by `ConfigSelfTest` AC-PL3 (the real Documents line), AC-BA1–AC-BA4.

**"Permission denied" (EACCES) gets the same handling, and volume system folders are excluded
by default.** rclone reports a local folder whose POSIX permissions it can't read as
`… open /Volumes/Drive/.Spotlight-V100: permission denied` — EACCES, not EPERM. The local
backend logs it, keeps going, and still exits non-zero (`backend/local/local.go` `List`), so one
unreadable folder fails every run. `SyncLogPatterns.blockedAccess(in:)` matches both errnos and
returns a `BlockedAccessKind` (`macOSPrivacy` / `filePermissions`); `macOSBlockedPath`,
`LogParser`'s truncation exemption, the banner's **Exclude from Sync** and the notification all
use it. The banner offers **Open Privacy Settings** only for `macOSPrivacy` — Full Disk Access
does nothing for EACCES — and its copy names a volume system folder as such. The typical source
is the root-owned folders macOS keeps at every volume root (`SyncExcludeFilter.volumeSystemFolderNames`:
`.fseventsd`, `.Spotlight-V100`, `.Trashes`, `.DocumentRevisions-V100`, `.TemporaryItems`): a
profile whose local folder is an external drive's root used to be protected only by the "Sync
Only These Folders" block's trailing `- **`, so removing the last include folder made every run
fail (observed in production, `error.type=permission_denied`). `defaultExcludeFilter` now carries
`SyncExcludeFilter.volumeSystemFoldersSection`, one `- <name>/**` rule per folder. The `/**` is
load-bearing: in rclone a bare name (the old `- .fseventsd`) is a FILE rule (`fs/filter/filter.go`
`Filter.Add`) and rclone still descends into — and fails to list — the folder. Existing files
get the section from migration v6 (below). Telemetry keeps `error.type=permission_denied` for
both errnos and adds bounded `error.access_denial` (`operation_not_permitted` /
`permission_denied`, also a label on `synctray.sync.errors`), `error.blocked_path.kind`
(`volume_system_folder` / `photos_library` / `photo_booth_library` / `other`) and `error.blocked_path.in_sync_folder`
(`TelemetryService.accessDenialAttributes`) — never the path. Covered by `ConfigSelfTest`
AC-VS1–AC-VS4 (AC-VS3 runs the real rclone against unreadable folders, with the old default as
the failing control).

**"Sync Only These Folders" (`syncIncludeFolders`) — selective folder sync for
Two-Way and One-Way profiles.** A per-profile allowlist (profile editor's "Sync
Only These Folders" section, sharing `ExcludePatternListEditor`'s row chrome
with "Don't Sync" via a `rowIcon` parameter, plus a multi-select
`RemoteFolderBrowserSheet` rooted at the profile's `remotePath`) for the inverse
case: instead of excluding a few folders, sync ONLY the listed ones. Entries
are relative paths normalized by `SyncProfile.normalizedSyncIncludeFolders`
(leading/trailing slashes stripped, de-duplicated, validated against `.`/`..`/
empty segments via `isValidSyncIncludeFolder`). `SyncExcludeFilter.includeRules(for:)`
compiles the list into rclone filter rules — one escaped `+ /<folder>/**` per
entry (metacharacters `*?[]{}\` backslash-escaped via `rcloneLiteral`, so a
folder name that happens to contain one is matched literally, not as a glob),
followed by a single `- **` catch-all — and rclone's own unanchored-parent
traversal auto-includes every ancestor directory of a kept folder, so no
explicit parent-dir rule is needed (confirmed against a real `rclone lsf -R`
run). An empty list compiles to nothing (byte-identical to having no tail
block at all) — the feature is fully opt-in.

**A SECOND, independent managed block — the tail, not the head.** Unlike the
"Don't Sync" exclude patterns (top-of-file block, above), the include rules
live in their own managed block at the BOTTOM of `{shortId}-exclude.txt`,
because rclone's filter rules are first-match-wins top-to-bottom: the exclude
block's `-` patterns must still win over anything below them, and the
catch-all `- **` the include block ends with must come after any hand-written
`+` rules a user left in the middle. `SyncExcludeFilter.merged` therefore
manages two independent begin/end marker pairs in the same file
(`beginMarker`/`endMarker` for excludes, `includeBeginMarker`/`includeEndMarker`
for includes) and reassembles as: exclude block (if any patterns) → user's own
hand-written content → include block (if any folders) — stripping and
re-emitting both blocks on every write so the merge stays idempotent.

**Changing the list is orthogonal to the launchd reconcile, same as "Don't
Sync" — except on a bisync profile it also schedules a safe resync.**
`ConfigReconciler.syncFilterReconcileNeeded` returns `true` for a
`syncIncludeFolders` diff exactly like a `syncExcludePatterns` diff, so
`reconcileAction` still returns `.none` (no reinstall, no remount) and the
same `applySyncFilterReconcileIfNeeded` → `writeExcludeFilter` path rewrites
the file. But narrowing or widening the include list changes which files
bisync's cached listings describe — continuing with the stale listing could
delete files that are suddenly out of scope. Rather than discard the
listings (forbidden by Critical Rule 7, above), `writeExcludeFilter` detects
an include-rule CHANGE (comparing the compiled include block before/after,
so an exclude-only edit never triggers this) on a `.bisync` profile and writes
a fresh UUID token to `{shortId}.resync-pending` — right AFTER the filter file,
rolling the filter back if the marker write fails (so the next write retries
both instead of short-circuiting on an already-updated filter and losing the
resync). Filter-first is deliberate: a sync that starts between the two writes
costs at most one aborted run before the marker lands, whereas marker-first
could let that run consume the marker under the OLD rules and leave the
profile stuck on `--max-delete` aborts (covered by AC-SI6). The generated sync script
checks this marker before building its bootstrap args: a present token makes
it run `--resync --resync-mode newer` (the newer copy wins on conflict, matching every
other SyncTray-initiated resync) instead of a plain bisync, logging "sync
folders changed". The marker is removed only after a bisync that exits 0
AND whose token still matches what was read at script start (`if [[
"$CURRENT_RESYNC_TOKEN" == "$RESYNC_TOKEN" ]]; then rm -f "$RESYNC_MARKER";
fi`) — so a marker written by a second edit mid-run is never erased by the
first run's own completion; the next scheduled run picks it up instead. One-way
profiles never get a marker (there's no bisync listing to protect) and
`uninstall` removes a stale marker when the profile is disabled or deleted.

**The marker clears only once every session that could run it has consumed
it — not just whichever session happens to succeed first.** A profile with a
fallback remote configured (see "Fallback Remote Pipeline" below) can have
TWO distinct bisync sessions: the primary's own, and — only when the
fallback does a full remote-reference swap rather than an env-var transport
override, which preserves the session name — the fallback's own. Each has
its own separate listing cache on disk. If the primary session cleared the
marker on its own first success, a fallback session that later activates
would run against stale pre-edit listings with no marker to trigger its own
resync, eventually tripping bisync's `--max-delete` safety abort. The script
computes `REQUIRED_SESSIONS` (the primary's session name, plus the
fallback's full-swap session name when distinct) up front and records each
session's consumption of the current token in `{shortId}.resync-pending.consumed`
(first line: the token; following lines: consumed session names) — the
marker and its consumption record are deleted together only once every
required session appears in that file. A fallback that's configured but
never actually activates simply leaves its slot unconsumed indefinitely,
which is correct: that session's listings haven't been resynced because that
session has never run.
Covered by `ConfigSelfTest` AC-SI1–AC-SI6.

**Self-write suppression.** `ConfigSelfWriteRegistry` tracks the content hash
of every file SyncTray itself writes; `ConfigFileWatcher.shouldReconcile`
drops an FSEvent whose file content hash matches a just-noted self-write, so
the app never reacts to its own writes.

**Launch-at-login isolation.** `settings.json`'s `launchAtLogin` key is
read-write via `SMAppService.register`/`unregister`, applied through
`SettingsReconciler` in a path ISOLATED from every other safe key and from all
profile state — a thrown `SMAppService` error can never corrupt profile
reconcile or another setting.

**Migration v4 — retired.** `MigrationV4Retired` (`MigrationRunner.swift`) is a
kept-but-no-op placeholder for the removed cache-pinning migration (see "Cache
key" above) — kept, not deleted, so the schema-version numbering stays
monotonic for a machine that already ran v4; deleting the slot would make its
`schemaVersion == 4` skip whatever migration claims v4 next.

**Migration v5 — Photos libraries excluded from existing profiles.**
`MigrationV5PhotosLibraryExclude` adds `SyncExcludeFilter.photosLibraryRule` to every
existing Two-Way and One-Way `{shortId}-exclude.txt` (read from the raw `.profile.json`,
before `ProfileStore` loads), via `SyncExcludeFilter.addingPhotosLibraryDefault`: below the
managed "Don't Sync" block, above the user's own rules (so a hand-written `+` include can't
win first-match). It skips Stream profiles, missing filter files (the next install writes
the defaults, which carry the rule) and any file that already mentions `.photoslibrary`.
On a Two-Way profile whose local folder actually holds a `.photoslibrary`
(`containsPhotosLibrary`: ≤ 3 levels, hidden and package contents skipped, 20k-entry cap)
it also writes the resync-pending marker, filter first and rolled back if the marker
fails — a library the profile used to sync would otherwise vanish from bisync's listings
at once and, holding over half the files, stop every run at `--max-delete`. Per-profile
failures are logged, never thrown, so one bad file can't pin the schema version.
Covered by `ConfigSelfTest` AC-PL2.

**Migration v6 — volume system folders excluded from existing profiles.**
`MigrationV6VolumeSystemFoldersExclude` adds `SyncExcludeFilter.volumeSystemFoldersSection` to
every existing Two-Way and One-Way filter with the same placement, skips and failure handling
as v5 (`addingVolumeSystemFolderDefaults` returns nil once every rule is present). It writes the
resync-pending marker only for a Two-Way profile whose bisync listings hold one of the folders
(`VolumeSystemFolderListings.containSystemFolder`: any component of a path in the `.path1.lst` /
`.path2.lst` of exactly the sessions the sync script's `REQUIRED_SESSIONS` runs — the primary,
plus the fallback's own when it swaps the whole remote, decided from the derived `{shortId}.json` as the script reads it (no derived config: any fallback counts) — so a leftover session from an old
fallback, or another folder with the same canonical name, never counts): only then does
excluding it count as deletions. The listings sit in `~/Library/Caches`, so the decision doesn't depend on
the drive being plugged in at upgrade, and a folder "Sync Only These Folders" kept out of the
sync is never resynced for. Covered by `ConfigSelfTest` AC-VS2.

**Migration v7 — the resync the first v6 missed.** v6 first shipped (v0.122.0) deciding the
resync from the drive instead (a readable system folder at the local root), so a Two-Way
profile whose drive was unplugged at upgrade got the excludes but no marker.
`MigrationV7VolumeSystemFolderResyncFromListings` re-runs the listing decision once: for every
Two-Way profile whose filter has all the volume rules and no resync-pending marker, it writes one
when the listings hold a system folder. It never edits a filter and never replaces a marker; once
a run has synced under the new rules the listings no longer hold the folders, so it can't
schedule a second resync. Covered by `ConfigSelfTest` AC-VS5.

**Migration v8 — Photo Booth libraries excluded from existing profiles.**
`MigrationV8PhotoBoothLibraryExclude` adds `- Photo Booth Library/**` to every existing
Two-Way and One-Way `{shortId}-exclude.txt` the same way v5 adds the Photos rule — both
are now thin wrappers over a single shared `DefaultExcludeMigration` body
(`apply(_:in:hasEntry:logTag:)` for the filter-then-marker write with rollback on marker
failure, `containsEntry(under:matching:maxDepth:maxEntries:)` for the bounded filesystem
walk), parameterized by `SyncExcludeFilter.DefaultExclude` (`.photosLibrary` /
`.photoBoothLibrary`) so the two migrations can never drift in behavior. It skips Stream
profiles, missing filter files, and any file that already mentions "photo booth library"
(any case). On a Two-Way profile whose local folder actually holds a `Photo Booth
Library` package it writes the resync-pending marker the same way v5 does, for the same
reason (a library the profile used to sync would otherwise vanish from bisync's listings
at once). Covered by `ConfigSelfTest` AC-PL5 (the default rule and `addingDefault`) and
AC-PL6 (the migration itself).

**Migration.** `MigrationV3BlobToPerProfileFiles` (`MigrationRunner.swift`)
moves the legacy `syncProfiles` UserDefaults blob to per-profile files on
first launch. The blob is retained as a write-only mirror for one release
(rollback safety) — `ProfileStore.load()` only reads it back when NO
per-profile file exists yet, so the mirror can never create a split-brain.
`writeProfileFiles` returns a `WriteResult` and debug-logs an integrity mismatch
when the number of files accounted for on disk is fewer than the profiles in the
source blob, so a silent partial migration is observable.

**Testing.** SyncTray has no XCTest target (Option A — see `docs/` if this
changes). `ConfigSelfTest.swift` (`#if DEBUG`) runs as `SyncTray --self-test`
and exits non-zero on any failed assertion; `scripts/check-schema-in-sync.sh`
is the separate, fail-closed schema-drift gate.

### Views/

| File | Purpose |
|------|---------|
| `MenuBarView.swift` | Menu bar dropdown with profile status, recent changes, quick actions |
| `SettingsView.swift` | Settings window with profile list and detail editor |
| `AppSettingsView.swift` | Global app settings — launch at login, Menu Bar Icon style (with a live preview), telemetry toggle, debug logging; About shows the exact release version (`SyncTrayReleaseVersion`, falling back to `CFBundleShortVersionString`) with a **Beta** tag on `/beta` builds (`SyncTrayReleaseChannel`) or a **Development** tag on a local debug build (`#if DEBUG`, purple vs the beta's orange) — the latter is how you tell a `.dev`-id dev instance apart from the installed production app when both run at once. Version keys are build-time Info.plist keys, because a beta never bumps `CFBundleShortVersionString`; see DEVELOPMENT.md "Release Channel and Version" |
| `ProfileListView.swift` | Sidebar list of profiles with add/delete controls |
| `StatusHeaderView.swift` | Header showing current sync state and progress |
| `SyncProgressDetailView.swift` | Detailed per-file transfer progress during sync |
| `RecentChangesView.swift` | List of recently synced files. A click reveals the file — or, once it's gone, its folder — in Finder (`SyncManager.openFileInFinder`), and a file-change notification's "Open Directory" action does the same. Both use `activateFileViewerSelecting`, never `NSWorkspace.open`: the folder name comes from the remote, and opening a folder that is an `.app` bundle launches it (CWE-829). Covered by `ConfigSelfTest` AC-SEC7. |
| `TelemetryOptInBanner.swift` | Dismissable banner prompting telemetry opt-in (consent-versioned) |
| `TelemetryDetailsSheet.swift` | Full privacy disclosure sheet — reachable from wizard, banner, and settings; its "Diagnostic reports — only when you send one" section explains the manual-report carve-out |
| `DiagnosticReportSheet.swift` | "Send Diagnostic Report" sheet — scope picker, disclosure, Preview / Save to Desktop / Send, then the report code with Copy. Opened from the "Last sync error" banner and footer of `ProfileDetailView` and from App Settings → Help & Feedback |
| `SetupWizardView.swift` | New-profile creation wizard, including optional `.helpImprove` epilogue step |

**Menu bar icon appearance (App Settings → Menu Bar Icon) — an accessibility setting.**
The default ring (a `systemBlue` arc over a 40%-opacity gray track) has little contrast on a
blue-tinted menu bar: macOS tints a translucent menu bar with the wallpaper. `MenuBarIconStyle`
(`Settings.swift`) offers `color` (default — exactly the look before the setting existed),
`monochrome` (the ring is a **template** image and the status symbols drop their colors, so
macOS draws everything in the menu bar's own text color, like Apple's icons), and `custom`
(user-picked syncing and idle colors; the track follows the syncing color). The pure
`MenuBarIconAppearance.resolve(style:syncingHex:idleHex:)` turns the stored preference into
what `MenuBarIcon` / `CircularProgressIcon` draw; an unset or malformed `#RRGGBB` falls back to
the default colors. Stored in `UserDefaults.standard` under `menuBarIconStyle`,
`menuBarIconSyncingColor` and `menuBarIconIdleColor`, read with `@AppStorage` in `SyncTrayApp`
(so a change redraws the label through the App body, like a state change) and written by
`AppSettingsView`. Mirrored to `settings.json` as `AppSettingsFileStore.StringKey`s (validated by
`StringKey.normalize`: a known style, `#RRGGBB` uppercased, or `""` for the default color) and
settable with `synctray settings set`; an external edit is applied by writing the same
`UserDefaults` keys in-process, which is what notifies `@AppStorage` (so the CLI's own
cross-process write isn't relied on to redraw). The icon also carries a
VoiceOver label (`MenuBarIcon.voiceOverLabel`, e.g. "SyncTray, syncing 42 percent"). Covered
by `ConfigSelfTest` AC-MB1 (resolution, hex parsing, stored values) and AC-MB2 (template flag,
drawn pixels, VoiceOver labels, wiring).

## Agent-Editable Configuration & CLI

`~/.config/synctray/` (see **File-Backed Configuration** above) and the
headless `synctray` CLI together make SyncTray fully scriptable by an agent —
bootstrapping a new sync, checking health, and introspecting profiles, all
without opening the app UI.

### Bootstrapping a profile by dropping a file

A `*.profile.json` written into `~/.config/synctray/profiles/` with a NEW,
well-formed `id` CREATES that profile (see **Creation via file, not just
editing** above) — an agent no longer has to go through the UI to start a
sync. Validate the file against `~/.config/synctray/schema/profile.schema.json`
before writing it; the schema's top-level `description` documents the
creation behavior. Only FIVE keys are required — `id`, `name`, `rcloneRemote`,
`remotePath`, `localSyncPath` — so an agent can author a minimal profile and
let every other field take its default (the decoder fills `syncMode=bisync`,
`mountBackend=nfs`, `syncIntervalMinutes=5`, `isEnabled=false`, …, all mirrored
from the memberwise-init defaults; an app-written file that emits every key
still round-trips unchanged). A profile is created whenever the file decodes
successfully and `id` is a well-formed UUID; the launchd agent installs (i.e.
the sync actually starts running) only when the profile is also `isEnabled`
and `isValid` (non-empty `name`/`rcloneRemote`/`remotePath`/`localSyncPath`) —
so an agent can stage a profile disabled, then flip `isEnabled` in a follow-up
edit once it's confident the fields are correct.

### The `synctray` CLI

SyncTray installs a shim at `~/.local/bin/synctray` on every launch
(`CLIShimInstaller`, called from `AppDelegate.applicationDidFinishLaunching`)
that `exec`s the running app's binary with whatever subcommand you pass —
**`~/.local/bin` must be on `PATH`** for the bare `synctray` command to
resolve (matches the existing `~/.local/bin/synctray-sync.sh` convention). The
shim is idempotent and marker-guarded: it refreshes on every launch (so it
survives a `brew upgrade`/app move) but is never written over a file that
isn't SyncTray's own. The app's executable path is **single-quoted** in the shim
(`'` escaped as `'\''`), never spliced into a `"…"` string: the bundle's own name
isn't covered by its code signature, so a renamed `.app` containing `$(…)`, a
backtick or `"` would otherwise run as shell code on every `synctray` call.
Covered by `ConfigSelfTest` AC-CLI4 and AC-SEC3.

**Inspect** (read-only):

| Command | Purpose |
|---------|---------|
| `synctray doctor` | Health report: rclone found + version, config schemas installed, per-profile derived-config presence, launchd agent loaded (enabled profiles), stale lock files (judged by **holder liveness** — `SyncRunLock.isLive`, not mere file existence, so a live run's own lock reports `ok` "sync/mount running (PID …)" and only a dead holder's lock reports `warn` "stale lock file (PID … not running)"), remote reachability (probed with `rclone lsjson --stat <remote>:<path>` — never `lsd`, which lists the whole remote directory and can hang for minutes on a large folder; a watchdog timeout is reported by name as "timed out after 15s" rather than a bare non-zero exit, and the detail text prefers an ERROR/CRITICAL stderr line over rclone's shared-client_id NOTICE line). rclone's not-found exits 3/4 report `warn` "remote reachable, but path not found: <path>": the remote answered, and a Two-Way path legitimately doesn't exist before its first sync, but it is also what a `remotePath` typo looks like. Exits non-zero iff any check is `[fail]`; `[warn]` never fails the run. |
| `synctray status [name\|shortId] [--json]` | One tab-separated line per profile (or a single one): `enabled=`, `agent=loaded\|unloaded\|n/a`, `running=` (lock present), `last=started\|completed\|failed\|none` (from the log tail via the shared `SyncLogPatterns`), and `state=` — the field an agent should branch on. Stream profiles: `mounting` (rclone running, volume not attached yet — the startup cache scan takes minutes on a large cache), `mounted`, `stale` (volume in the mount table but no rclone serving it), `unmounted`, `disabled`; they also carry `mode=` (the `MountMode` token, `none` when rclone isn't running, `unknown` when the derived config predates Cache Only) and `pending_uploads=`. Sync profiles: `syncing` (lock held), `idle`, `disabled`. A Stream profile that requested Cache Only (`streamCacheOnly`) but whose live mode is `streaming` also carries `cache_only_fallback=true` — the silent script fallback surfaced synchronously (see "The silent fallback is measurable"). `--json` prints the same facts as a sorted-key array (`state`, `mountMode`, `pendingUploads`, `cacheOnlyFallback`, `syncMode`, …). `status <name|shortId> --wait <state>[,<state>] [--timeout s]` (default 600s) blocks until the profile reaches one of those states — exit 0 when reached, 1 on timeout, printing the last observed state either way. State derivation is the pure `SyncTrayCLI.runtimeState` (AC-CLI10); the mount table and the rclone process are sampled together because a `KeepAlive` agent stays loaded through every mount state. |
| `synctray offline status [name\|shortId] [--json]` | Offline-readiness of a Stream profile before flipping Cache Only: per profile, `mounted=`, and (when mounted) `missing_files=`/`missing_bytes=` (not yet fully cached), `cached_files=`/`cached_bytes=` (already offline), and `ready=<bool>` (every non-excluded file cached). Scope is the profile's `pinnedDirectories`, or the whole mount when none are pinned. A down mount reports `mounted=false ready=unknown` (the tree can't be walked). Counts come from the pure, mount-free `VFSCacheService.estimateWarmWork` (reads `vfsMeta` sidecars, no network). Stream-only — a non-mount target exits 1. Covered by `ConfigSelfTest` AC-CLI11. |
| `synctray profiles` | List every profile: name, shortId, mode, `enabled=`, `remote=` — no secrets. (`profile list` is an alias.) |
| `synctray profile show <name\|shortId>` | Print one profile's FULL config as pretty, sorted-key JSON — the same shape as its `.profile.json`, so an agent can `show` → edit → `profile create`/`profile set` round-trip. No secrets (credentials live in `rclone.conf`). |
| `synctray logs <name\|shortId> [--follow]` | Print (or `tail -f`) that profile's sync log. |
| `synctray test-remote <name\|shortId>` | Probe one profile's remote with the same path-scoped `rclone lsjson --stat <remote>:<path>` probe `doctor` uses (never `lsd`) under a hard timeout; prints `reachable: <remote>` (with ` (path not found)` appended, still exit 0, when the remote answered but the path doesn't exist) or the real rclone stderr (ERROR/CRITICAL preferred over a NOTICE line). |
| `synctray listremotes` | `rclone listremotes`, passthrough. |
| `synctray remote folders <remote>[:path] [--json]` | List a remote's folders exactly as the profile editor's folder chooser and the setup wizard show them — same `rclone lsf --dirs-only` arguments (`RcloneConfigService.folderListingArguments`, including the remote's `no_check_certificate`) and the same parser (`parseDirectoryListing`), so names with spaces come out verbatim. Needs no profile. `--json` prints a JSON array, which makes leading/trailing spaces visible. Covered by `ConfigSelfTest` AC-CLI12 (and AC-RF1 for the parser). |
| `synctray settings [show] [--json]` / `settings get <key>` | Every app-wide setting (or, with `get`, one) (`AppSettingsFileStore.allKeyNames`) with the value the app actually uses (UserDefaults, `SMAppService` for launch at login) — `key=value` lines, or a sorted-key object with `--json`. |
| `synctray telemetry [status\|on\|off] [--json]` | Show or change whether usage data is shared — the same setting as the app's telemetry toggle (see "Privacy and consent" below). `status --json` prints `{"asked":…,"enabled":…}`. `on`/`off` count as answering the first-run question. |
| `synctray rclone-password status\|set\|clear` (and `get`) | The Keychain password for an encrypted `rclone.conf` (see "Encrypted rclone.conf" below). `set` reads it from the terminal (no echo) or stdin — **never an argument** — and stores it only if `rclone config dump` accepts it. `status` prints `stored=… config_encrypted=…`. `get` prints just the password; it is what rclone runs, so it skips the telemetry consent question and records no event. |

**Configure** (mutating — headless-capable, no running app required):

| Command | Purpose |
|---------|---------|
| `synctray profile create --from <file>` / `... create -` | Create a profile from a `.profile.json` file (or stdin `-`). Validates by decoding (a bad file exits `65` with the decode error — the feedback an agent needs); refuses a colliding `id`/`shortId` (`1`); writes the authoritative file, then installs the launchd agent iff `isEnabled && isValid` — the SAME persist-then-install rule as the file-watcher create path (`applyExternalCreateIfNeeded`). |
| `synctray profile enable <name\|shortId>` | Set `isEnabled=true`, rewrite the file, install the agent. |
| `synctray profile disable <name\|shortId>` | Set `isEnabled=false`, rewrite the file, uninstall the agent. |
| `synctray profile set <name\|shortId> <key> <value> [<key> <value> …]` | Edit fields on an existing profile from a BOUNDED key set (mirrors `SyncProfile.CodingKeys` minus `id`/`isEnabled`/`fallbackRequiresCacheRebuild`; positional `key value` pairs, comma-separated lists), rewrite the authoritative `.profile.json`, then drive the launchd delta `SyncManager.reconcileAction` dictates (reinstall/remount as needed). Validates ALL assignments against a copy first — an unknown key or invalid value exits `65` and writes nothing. Use `enable`/`disable` for `isEnabled`; a `vfsCachePath` change re-points only (`cache move` for a warm relocation). |
| `synctray profile delete <name\|shortId>` | Uninstall the agent (detaching a mounted volume first) and remove the `.profile.json`. |
| `synctray install <name\|shortId>` | Install an already-enabled profile's launchd agent (idempotent; runs `SyncSetupService.install`). Complements `profile enable`, which early-returns without installing when the profile is ALREADY enabled — so `install` re-creates an agent that went missing. Refuses a disabled or incomplete profile. Never flips `isEnabled`. |
| `synctray reinstall <name\|shortId>` | Regenerate script+plist and reinstall the agent (uninstall → install), i.e. the settings-save reinstall path; for a mounted Stream profile this detaches then remounts. Works for any sync mode. Refuses a disabled profile. |
| `synctray settings set <key> <value> [<key> <value> …]` | Change app-wide settings. Every pair is validated first (`SyncTrayCLI.parseAppSetting`; a bad key or value exits `65` and writes nothing), then applied where the app reads it — `SyncTraySettings`/`UserDefaults`, `SMAppService` for `launchAtLogin`, `setTelemetryEnabledProcess` for `telemetryEnabled` (consent version + opt-out event) — and to `settings.json` through `updateSettingsFile(values:)`, which keeps the other keys (`telemetryEnabled` is written by `setTelemetryEnabledProcess` itself, so a set that includes it writes the file twice), so a running app applies it live and a stopped one already has it. Covered by `ConfigSelfTest` AC-ST1. |

**Operate:**

| Command | Purpose |
|---------|---------|
| `synctray sync <name\|shortId>` | Run one sync now and BLOCK until it finishes, returning the script's exit code — exactly what the app's `triggerManualSync` runs (`bash <sharedScript> <configPath>`), lock-file-guarded against a concurrent scheduled run. Refuses a Stream (mount) profile (use `mount`). |
| `synctray mount <name\|shortId> [--timeout s]` | Mount a Stream (mount-mode) profile now — `loadAgent` + `startAgent` (`launchctl kickstart -k`, the same pair the app's `mountProfile` uses) — then BLOCK until it attaches, up to `--timeout` (default 600s: the startup VFS cache scan alone takes minutes on a ~100 GB cache, so the old fixed 60s reported failure on a mount that was merely still scanning). Exit 0 on a confirmed mount (or if already mounted). On timeout it distinguishes *still mounting* (rclone running — resume with `status --wait mounted`) from a mount that never came up; if rclone isn't running for 60 consecutive seconds it fails early with the tail of the sync log so the real reason (auth, unreachable remote, unwritable cache dir) is visible. The wait loop lives in the pure core over `probeMount`, covered by AC-CLI10. Refuses a non-mount profile. |
| `synctray unmount <name\|shortId>` | Unmount a mounted Stream profile — graceful+forced `diskutil unmount` then unload the agent so `rclone nfsmount` actually exits (`SyncSetupService.unmount`). Refuses a non-mount profile. |
| `synctray cache move <name\|shortId> --to <path> [--include-overlapping]` | Relocate a Stream profile's rclone VFS cache (both the `vfs` content tree and the `vfsMeta` byte-range-list tree) to `<path>` and BLOCK until it finishes, returning non-zero on rejection or failure. Detaches/reinstalls around the move like the app does. Refuses a non-mount profile, and refuses an overlapping sibling profile (same on-disk bytes) unless `--include-overlapping` is passed — there's nobody to prompt non-interactively. See "Cache Directory Migration" above. |

**Support:**

| Command | Purpose |
|---------|---------|
| `synctray report [name\|shortId] [--lines N] [--output <path>] [--send] [--yes] [--json]` | Build a diagnostic report (all profiles when no target; see "Diagnostic reports" under Telemetry) via the injected `CLIEnvironment.buildDiagnosticReport`. Without `--send`: print the rendered report (or write it to `--output` and print the path) and say `Nothing was sent.` on stderr. With `--send`: print `DiagnosticReportCopy.disclosure` on stderr, then ask `Send this report? [y/N]` (default No, EOF = No) unless `--yes`/`-y`; a non-interactive `--send` without `--yes` (stdin or stderr not a terminal, or `CI` set) exits `64` before building anything. `--send --output` saves a copy, then sends; `--json` without `--send` is a usage error. On success prints `Report code: ST-XXXXXX` (or `{"code":"ST-XXXXXX"}` with `--json`) and exits 0; on failure prints the error and exits 1. Telemetry verbs `report` / `report-send`. Covered by `ConfigSelfTest` AC-DR5/AC-DR6. |

`<name|shortId>` resolution tries an exact `shortId` match first, then a
case-insensitive `name` match; an unmatched (or ambiguous) target exits
non-zero with a greppable `error: no profile matches "<target>"`.

**The mutating commands operate through the file-backed config, so they work
whether or not the menu-bar app is running:** they write the authoritative
`.profile.json` and drive `SyncSetupService` install/uninstall directly (the
launchd delta chosen by the shared `SyncManager.reconcileAction`). When the app
IS running, its `ConfigFileWatcher` also sees the write and reconciles — the two
converge on identical files and one loaded agent, so running both is redundant,
not conflicting. Profile files stay credential-free (rclone secrets live in
`~/.config/rclone/rclone.conf`), so nothing the CLI writes carries a credential.

**Dispatch and safety.** `SyncTrayCLI.dispatch` is checked at the very top of
`SyncTrayApp.init` — before `--self-test`, before `MigrationRunner`,
`TelemetryService.configure()`, or `SyncManager()` — and `exit()`s the process
before any of that runs. A CLI invocation NEVER opens a window and NEVER
starts a background watcher or timer; `dispatch` returns `nil` (falling
through to the normal app launch) for a bare launch and for `-`-prefixed args
(`--self-test`, macOS's `-psn_…`), except `-h`/`--help`.

**Measurable.** Every real invocation records exactly one `synctray.cli.invoked`
counter + `CLI invoked` structured log (bounded command verb + `ok`/`error` +
exit code + duration — never args, paths, profile names, or remotes) and flushes
before exit (`runMeasured` → `TelemetryService.recordCLIInvocation` +
`flushForExit`). It is gated on the user's telemetry opt-in, so a disabled CLI
does no setup and no network; its only extra output is the one-time consent
question on an interactive terminal (see "Privacy and consent" below). The self-test path
(`execute` with a fake `CLIEnvironment`) never touches telemetry.

**Pure core / impure shell.** `SyncTrayCLI.parse`/`execute`/`run`/`doctorChecks`
are pure over an injected `CLIEnvironment` (rclone invocation, profile reads +
writes, install/uninstall, sync-script run, `launchctl`, stdio) — `ConfigSelfTest`'s
AC-CLI1–AC-CLI6 drive the full dispatch/doctor/resolution/shim-install AND the
create/enable/disable/delete/sync side-effect routing against spies, with no real
process/filesystem/launchd touched. Every real `rclone` invocation runs through a
hard-timeout watchdog (mirrors `RcloneLocator`'s login-shell probe), since
SMB/WebDAV remotes can hang past their own timeouts.

**Privacy and consent — one setting for the app and the CLI.** The CLI's output
goes to the invoking terminal, not telemetry — `test-remote`/`profiles` printing a
remote name to stdout is fine. What the CLI *sends* is only the bounded
`synctray.cli.invoked` event above (plus the ordinary events of the operations it
drives, e.g. a `cache move`), and only when usage data is on. That is the SAME
`telemetryEnabled` setting the app's banner and Settings toggle use — the CLI is the
app's own binary, so it reads the same `UserDefaults`, and `synctray telemetry on|off`
also rewrites `telemetryEnabled` in `settings.json` (`AppSettingsFileStore.updateSettingsFile`,
which changes only that key and never `launchAtLogin`), so a running app applies it live.
A first run that has never been answered — in the app or the CLI — asks once
(`promptForTelemetryIfNeeded`, before the command runs, on stderr, with the banner's own
copy `SyncTraySettings.telemetryConsentSummary`), defaulting to **No** (`[y/N]`; an empty
line or EOF is No, Ctrl-C leaves it unanswered). It only asks when stdin AND stderr are a
terminal and `CI` is unset, never for `help` or `telemetry` itself, so scripts and agents
are never blocked. CLI telemetry carries the resource attribute `synctray.process.kind=cli`
(the app sends `app`); `service.name` stays `synctray` for both, so existing queries keep
working. Exporter diagnostics are silenced in CLI mode so they never clutter a terminal.
Covered by `ConfigSelfTest` AC-CLI13.

## Data Flow

### Sync Monitoring Pipeline
```
launchd triggers sync script
        ↓
Script writes to log file (~/.local/log/synctray-sync-{shortId}.log)
        ↓
LogWatcher detects file changes (FSEvents + polling fallback)
        ↓
LogParser parses lines → ParsedLogEvent (syncStarted, stats, fileChange, syncCompleted, etc.)
        ↓
SyncManager updates state dictionaries (profileStates, profileProgress, etc.)
        ↓
SwiftUI views react to @Published changes
```

### File Change Detection Pipeline
```
User modifies file in local sync folder
        ↓
DirectoryWatcher receives FSEvents callback
        ↓
Filters out metadata files (.DS_Store, ._*, .tmp, etc.)
        ↓
Debounces rapid changes (5 second window, set in SyncManager)
        ↓
SyncManager.triggerManualSync() called
        ↓
Sync script executed → log written → monitoring pipeline picks up
```

### Fallback Remote Pipeline
```
Sync script starts
        ↓
Check if FALLBACK_REMOTE is configured (from profile JSON)
        ↓
If set: rclone lsjson --stat primary remote:path (3s connect timeout)
        ↓
Unreachable? → Log "using fallback: X"
    ├─ Same wire type + no path change (fallbackRequiresCacheRebuild=false):
    │   env var overrides swap transport (preserves bisync cache)
    └─ Different wire type OR explicit path (fallbackRequiresCacheRebuild=true):
        swap entire REMOTE reference (bisync rebuilds listings, ~12s)
        ↓
Reachable? → Log "Using primary remote: X"
        ↓
LogParser detects transport message → SyncManager.profileTransports updated
        ↓
MenuBarView shows transport icon (wifi=primary, antenna=fallback)
```

**Primary recovery (fallback → primary switch-back).** The reachability check above runs
once per *script execution*. Sync/bisync profiles re-run on their `StartInterval`, so they
naturally return to the primary on the next scheduled sync once it's reachable. A **mount**
is a long-lived `rclone nfsmount` that picks its remote once at mount time (its launchd
agent is `RunAtLoad`+`KeepAlive`, no `StartInterval`), so it would otherwise stay on the
fallback until the next relaunch/login/manual remount. `SyncManager.startPrimaryRecoveryMonitor`
closes that gap: a 2-minute timer probes the primary (`isRemoteReachable`, hard-timeout —
SMB can hang past its own timeouts) for any mounted mount-mode profile currently on the
fallback (`ActiveTransport.fallback`), and when the primary is reachable again it remounts
on the primary (`remountOnPrimary` = unmount → mount, so the script re-picks the remote).
The switch causes a brief mount hiccup; `recoveringToPrimary` guards against stacking remounts.

**Bisync cache preservation:** When primary and fallback remotes share the same
rclone wire type (e.g., WebDAV LAN → WebDAV QuickConnect, both `type = webdav`)
and `fallbackRemotePath` is empty, the sync script uses `RCLONE_CONFIG_*`
environment variable overrides to change the transport while keeping the rclone
remote name unchanged. This means bisync's listing cache (keyed by remote name +
path) remains valid across failover events.

When primary and fallback have **different** wire types (e.g., SMB → SFTP), the
script swaps the full remote reference to `<fallbackRemote>:<path>` regardless of
whether `fallbackRemotePath` is set. This forces bisync to rebuild listings on
the first switch (~12s for 85K files, no data re-download) but avoids cache
poisoning from byte-level filename encoding differences (macOS SMB normalises to
NFD; SFTP passes NFC verbatim — same human-readable name, different byte
sequence).

**Mount mode is excluded from this branch entirely — it never streams via a
fallback remote, full stop.** The script guards the whole fallback block with
`SYNC_MODE != "mount"`, so a mount's Fs is always defined directly from the
primary `rcloneRemote:remotePath` reference; there is no env-var-override path
and no full-remote-swap path for mount. This is deliberate: the VFS cache is
keyed by `{vfsCachePath}/vfs/{primaryRemoteName}/{remotePath}/…` (see "Cache
key" above), and EITHER kind of remote swap would risk moving that key —
env-var overrides make rclone suffix the cache name (`vfs/synology{jzZaN}/…`,
the failure mode "Cache key consolidation" cleans up), and a full swap would
land the fallback's cache in a second `vfs/{fallback}/` tree and re-download
every file (observed: `vfs/synology` 640K vs `vfs/synology-sftp` 6.7G for one
profile). A mount with a fallback configured instead reacts to an unreachable
primary by entering `cache-only-offline` (see "Cache-Only overlay mode" above)
— it stays mounted on the primary's own Fs, never resolving the fallback into
a connection at all. `fallbackRemotePath` therefore stays meaningful only for
bisync/sync profiles, whose fallback branching is unchanged and still carries
the NFD/NFC cache-suffix caveat documented below.

The branching condition is determined at profile install/save time by comparing
`provider.rcloneType` for the primary and fallback remotes (read via
`RcloneConfigService.readRemoteConfig`), stored as `fallbackRequiresCacheRebuild`
in the profile JSON. Profiles created before this field was added default to
`false` (legacy env-var-override behaviour). The field re-evaluates on every
profile save, so users can correct it by re-saving the profile.

## Key Design Patterns

### Multi-Profile State Management

SyncManager maintains parallel dictionaries keyed by profile UUID:

```swift
@Published private(set) var profileStates: [UUID: SyncState] = [:]
@Published private(set) var profileProgress: [UUID: SyncProgress] = [:]
@Published private(set) var profileErrors: [UUID: String] = [:]
@Published private(set) var profileTransports: [UUID: ActiveTransport] = [:]
private var logWatchers: [UUID: LogWatcher] = [:]
private var directoryWatchers: [UUID: DirectoryWatcher] = [:]
// Auto-fix backoff (in-memory, not persisted):
private var autoFixAttempts: [UUID: [Date]] = [:]     // timestamps of recent fix attempts
private var autoFixSuppressed: Set<UUID> = []          // profiles where auto-fix is paused
// One failed run, handled once (in-memory, cleared on a run start or a success):
private var lastHandledSyncFailureAt: [UUID: Date] = [:]
private var lastSyncFailureAutoFix: [UUID: AutoFixOutcome] = [:]
// Resyncs that succeed but don't stick (AutoFixRecurrence; cleared by a NORMAL success):
private var autoFixResyncRunning: Set<UUID> = []       // current run is the auto-fix resync
private var autoFixResyncSucceeded: Set<UUID> = []     // last success was the auto-fix resync
private var autoFixRecurrences: [UUID: Int] = [:]
private var autoFixGaveUpRecurring: Set<UUID> = []
private var lastCheckSyncMismatch: [UUID: String] = [:] // "Path1 file not found in Path2: <file>", app-only
```

This allows independent state tracking per profile while maintaining a single source of truth.

**A failed run is handled once.** A failed bisync reports its end twice — rclone's "Failed to
bisync: …" notice, then the wrapper's "Bisync failed with exit code N" — and each parses to a
`.syncFailed`. `processLogEvent` sets the error, notifies, records telemetry and tries auto-fix
for the first one only: `SyncManager.syncFailureHandling` (pure) treats a failure within
`TelemetryService.duplicateSyncFailureWindow` of the last one handled, with no run start or
success in between, as the same run's — the rule `recordSyncFailed` counts by. An app-launched
recovery run (Force Sync, the editor's resync, Smart Fix, …) logs no start line, so
`beginExclusiveRun` clears that state for every source but auto-fix — auto-fix starts while
the failure's second end line is still to come. The repeat sends no notification and records
nothing; it only (1) tries auto-fix again when the first failure's attempt was refused as
`blockedAlreadyRunning` (rclone's notice is read while the script still holds its run lock, and
the script writes its own line as it exits — and when that attempt is refused too, because the
script had not exited yet, `scheduleAutoFixLockRetryIfRefused` tries once more 5 s later, for
that same failure only), (2) replaces the exit code of an error still
shown with the script's real one (rclone's notice carries none, so it parses as 1), and (3)
retries a deferred external reinstall (`retryPendingExternalReinstallIfNeeded`), so an edit
deferred between the two end lines is not left until the next run ends. Covered by
`ConfigSelfTest` AC-SF1; the 5 s lock retry by AC-AF1.

### @MainActor Thread Safety

SyncManager is marked `@MainActor` to ensure all state mutations happen on the main thread:

```swift
@MainActor
final class SyncManager: ObservableObject {
    // All @Published properties are safely mutated on main thread
}
```

Background work (process execution, file I/O) happens on dispatch queues with results marshaled back to main actor.

### Hybrid File Monitoring

LogWatcher uses FSEvents as primary mechanism with polling fallback:

1. **FSEvents**: Low-latency file change detection via `DispatchSource.makeFileSystemObjectSource`
2. **Polling fallback**: Timer-based check every 2.5-5 seconds catches missed events
3. **Inode tracking**: Detects file replacement (atomic writes) and reopens file handle

### Centralized Log Pattern Matching

`SyncLogPatterns` enum in `SyncState.swift` provides single source of truth for log parsing:

```swift
SyncLogPatterns.isSyncStarted(message)
SyncLogPatterns.isSyncCompleted(message)
SyncLogPatterns.isSyncFailed(message)
SyncLogPatterns.extractExitCode(from: message)
SyncLogPatterns.cleanErrorMessage(message)
```

Used by both `LogParser` and `SyncManager` for consistent behavior.

## Critical Rules

### 1. Threading & Main Thread Safety
**NEVER access @State, @Binding, @Published, or any UI-related properties from a background thread.**

When dispatching work to background threads:
1. Capture ALL needed values from state properties BEFORE dispatching
2. Use explicit `self.` when updating state from within closures
3. ALWAYS update UI state on the main thread via `DispatchQueue.main.async`

```swift
// CORRECT
func doBackgroundWork() {
    // Capture values on main thread FIRST
    let capturedValue = self.someStateProperty
    let capturedPath = self.localSyncPath

    DispatchQueue.global(qos: .userInitiated).async {
        // Use captured values, not state properties
        let result = process(capturedPath)

        // Update UI on main thread
        DispatchQueue.main.async {
            self.isLoading = false
            self.result = result
        }
    }
}

// WRONG - will cause freezing/crashes
func doBackgroundWork() {
    DispatchQueue.global(qos: .userInitiated).async {
        let path = self.localSyncPath  // BAD: accessing @State from background
        // ...
        isLoading = false  // BAD: updating @State from background
    }
}
```

### 2. Process Execution
- The generated sync script builds every rclone command as a bash **array** and runs
  `"${RCLONE_CMD[@]}"` — never a string passed to `eval`. Profile values (paths, remotes,
  `additionalRcloneFlags`) must reach rclone as literal arguments; extra flags are split with
  `shlex` and never evaluated. Covered by `ConfigSelfTest` AC-SEC1.
- Always run external processes (rclone, shell commands) on background threads
- Use `Process` with pipes for stdout/stderr
- Set `readabilityHandler` for real-time output streaming
- Remember to nil out handlers after process completes

### 3. SwiftUI Best Practices
- Use `.controlSize(.small)` or `.controlSize(.mini)` for inline spinners in buttons
- Avoid `scaleEffect()` for sizing ProgressView - it causes layout issues
- Keep views focused and extract complex logic into helper functions
- Use `@State` for view-local state, `@ObservedObject` for shared state

### 4. File Operations
- Use FileManager for local file operations
- Handle errors gracefully with user-friendly messages
- Create directories with `withIntermediateDirectories: true`
- Always check if files/directories exist before operations

### 5. Error Handling
- Provide actionable error messages to users
- Log detailed errors for debugging
- Offer recovery actions when possible (e.g., "Fix Sync Issues" button)
- **Clear cached errors** when config changes or fix operations start:
  ```swift
  syncManager.clearError(for: profile.id)
  ```

### 6. State Consistency
- When updating profile configuration, clear related cached state:
  ```swift
  // Profile paths changed - clear any stale errors
  syncManager.clearError(for: profile.id)
  // Restart watchers with new paths
  syncManager.refreshSettings()
  ```
- Use `SyncLogPatterns` for all log message categorization to maintain consistency

### 7. Bisync Listings Are User State — Never Discard Them on a Reinstall
The bisync listings (`<session>.path1.lst` / `.path2.lst` in `~/Library/Caches/rclone/bisync`)
are rclone's record of the last successful two-way sync. Without them the next run can only
`--resync`, which copies every file both ways, brings back files deleted since the last sync,
and overwrites the losing side of every file that differs. So:
- **Every reinstall goes through `SyncSetupService.uninstallForReinstall(from:to:)`** — the
  settings-save path (`ProfileDetailView.reinstallSync`), the Reinstall button, Mount Anyway
  (`enableNonEmptyMountAndReinstall`), an external
  `.profile.json` edit (`SyncManager.applyExternalProfileEdit`), and the CLI's `reinstall` /
  `profile set` (`CLIEnvironment.uninstallForReinstall`). It tears down the OLD profile (so a
  Stream profile detaches the volume that is actually mounted), keeps the exclude filter, and
  keeps the listings while `reinstallKeepsBisyncListings` holds (two-way before and after,
  same `fullRemotePath` and local folder — not merely the same session name, which
  `…/My Work` and `…/My_Work` share), removing only the session's `.lck` lock, which rclone
  never expires by itself. Otherwise it discards both the old and the new pair's listings.
  Plain `uninstall(profile:)` (disable, delete, cache migration) still removes everything.
- **Listing file names must match rclone's `bilib.SessionName`** —
  `SyncSetupService.bisyncSessionName(for:)` (`CanonicalPath(fullRemotePath) + ".." +
  CanonicalPath(localSyncPath)`); `hasExistingListings` and `cleanupBisyncCache` both use it,
  and the sync script's python `canon` (which names the session itself, since its REMOTE can
  be the fallback) must replace exactly the same characters — Go's ASCII-only `\s`, never
  `str.isspace()`. A mismatch (the old naming ignored spaces) makes a reinstall miss its
  listings and resync.
- **Every resync SyncTray starts uses `SyncSetupService.resyncArguments`** (`--resync-mode
  newer`), never a bare `--resync`, which means `--resync-mode path1` — remote wins.
Covered by `ConfigSelfTest` AC-RI1–AC-RI6.

### 8. One Run Per Profile — Single-Run Guard, Stale-Only Unlock
On 2026-10-04 two `rclone bisync --resync` processes ran in parallel for the same profile: a
rejected concurrent run's cleanup deleted the winner's `/tmp` lock, a scheduled run's own
`prior lock file found` failure was mistaken for the profile's failure, the recovery banner
re-enabled, and a manual recovery action swept every `.lck` and launched a second resync.
This is now structurally prevented:
- **Every resync and manual-recovery launch path — reinstall resync, Resync, Smart Fix, Unlock
  & Resync, Force Sync, and auto-fix — goes through `SyncManager.beginExclusiveRun(for:source:)`**
  before touching any state. It refuses (returns `nil`) when: a registry token is already active
  for the profile, the `/tmp` run lock's holder is live (a legacy `"pending"` sentinel counts as
  live), or the profile's rclone bisync session lock (`SyncSetupService.bisyncSessionName(for:
  profile) + ".lck"`) holder is live. A blocked launch sets `showingSyncInProgressAlert`, records
  `blocked_already_running` telemetry, and starts no process — state, errors, and the output
  panel are left untouched. The caller releases its token via `SyncManager.endExclusiveRun(_:)`
  on every exit path (success, failure, or thrown error) — a token whose owner never calls this
  self-heals after `ExclusiveRunRegistry.staleGrace` (60s) once its run lock is no longer live,
  so a missed release can never wedge a profile forever.
- **Every unlock action is stale-only and scoped to one profile's own locks.** `SyncRunLock`
  (`SyncSetupService.swift`) is the single pure core for lock liveness and unlock decisions:
  `SyncRunLock.removeStaleLocks` (used by `canStartRun`-gated recovery — Unlock & Retry, Unlock)
  refuses outright if either lock is live, and otherwise removes ONLY the `/tmp` run lock and
  this profile's own `<session>.lck` — never a directory-wide sweep of
  `~/Library/Caches/rclone/bisync/*.lck`, which used to delete a still-live winner's lock or a
  sibling profile's lock. A run releases its `/tmp` lock on exit only if the file still holds one
  of its own tokens (`SyncRunLock.releaseIfOwned`), and swaps its launch-time placeholder for the
  real child PID only if the lock still holds that placeholder (`SyncRunLock.replaceIfOwned`).
  **Resume also clears stale locks first.** Pause SIGTERMs a running sync's process group
  (`terminateRunningSync`) and removes only the `/tmp` run lock, so rclone can die without
  releasing its session `.lck`; the `RunAtLoad` agent `resumeProfile` reloads would then fail
  `prior lock file found`. `resumeProfile` therefore calls
  `SyncManager.clearStaleLocksBeforeResume` (→ `removeStaleLocks`) before `loadAgent` — Two-Way
  profiles only, and never while a registry token or an abort is active.
- **"Running" comes from real liveness, not the cosmetic `.syncing` state.** `isSyncRunningForProfile`
  and the "Last sync error" banner consult `SyncManager.isRunLive(for:)`, which is registry-token
  OR run-lock OR session-lock liveness (mount-mode profiles consult the registry only — R7: a
  Stream profile's `/tmp` lock is held for the mount daemon's entire life, so lock liveness alone
  would disable Pause/Uninstall/Reinstall forever). A `prior lock file found` failure
  (`SyncLogPatterns.isPriorLockFileError`) seen while the session lock's holder is still live
  (`SyncRunLock.isRejectedConcurrentRun`) is a rejected CONCURRENT run's own failure, not this
  profile's — it is ignored (no state change, no stored error, no auto-fix), so the real,
  still-running process is never mistaken for a failure.
- **Mount mode is unaffected** (R7, above) and **a reinstall that's blocked still loads the
  launchd agent** — the install itself already succeeded, and the scheduled script
  self-bootstraps `--resync` when listings are missing, so the live run can hand off to it.
Covered by `ConfigSelfTest` AC-SR1–AC-SR8, AC-SR16–AC-SR18 (9 original cases plus 2 added by
review — the `profile set` persist-before-refuse ordering and a source-text pin on the
`getpid()`/`uninstallForReinstall`/deferred-reinstall-retry guards); each negative assertion
was independently shown to fail once by a temporary mutation before being fixed.
AC-SR19 covers the resume-time cleanup (a dead holder's session lock is removed, a live one,
a Stream / One-Way profile and an active abort or token are left alone, and `resumeProfile`
runs it before `loadAgent`).

### 9. Aborting a Running Sync — Graceful First, Stale-Only Cleanup
While a Two-Way / One-Way profile's run is live, the profile card's Pause button becomes
**Abort** (`SyncManager.abortSync(for:)`), so a user can stop a sync, change its settings and
restart it — Save and Reinstall refuse while a run is live (Rule 8), so without Abort a long
initial sync left nothing to do but wait. Abort is not Pause: the launchd agent stays loaded,
the profile is never added to `pausedProfiles`, and Sync Now is available as soon as the run
has exited.
- **Which processes.** `SyncAbort` (`SyncSetupService.swift`, pure core next to `SyncRunLock`)
  finds the run from the profile's two lock holders — the `/tmp` run lock (the script's bash,
  or an app-launched rclone) and the bisync session `.lck` (rclone) — plus their descendants
  from one `ps -A -ww -o pid=,ppid=,comm=` read. A holder is used only when
  `SyncAbort.isRunRoot` identifies it as this profile's run: the script must be `bash` (or the
  script's own file name) AND its command line must name this profile's `configPath` (launchd
  and the app both start it as `synctray-sync.sh <configPath>`); an rclone holder must be a
  direct child of the app whose command line names this profile's local folder (an
  app-launched run — a script run's rclone is reached as bash's descendant). A holder whose
  command line cannot be read never qualifies. So a stale lock whose PID was reused, a mount
  daemon, or a script run of another profile is never signalled — nor is anything when `ps`
  fails. The app's own PID (the
  launch-gap placeholder) and PIDs ≤ 1 never are either. Every run shape is covered: the
  scheduled/Sync Now script and the initial sync, Fix / Force / Restore, and auto-fix.
  The card shows "Stopping…" from the moment Abort is pressed (`abortingProfiles`); the phase
  (`abortPhases`), which enables Force Stop while graceful, is set once something of the run
  is visible.
- **Graceful first.** SIGINT goes to rclone only — bisync's graceful shutdown then drains or
  cancels its transfers and makes a best effort to save its listings, so the next run can
  normally carry on without a resync (one-way `rclone sync` just exits). `tee` is deliberately
  not signalled: it would die first and rclone would SIGPIPE mid-shutdown. Neither is the
  script's pre-flight reachability probe (`rclone lsjson`, `SyncAbort.isPreflightProbe`):
  SIGINTing it would only make the script read the remote as unreachable and switch to its
  fallback. A script still in its pre-flight checks (no sync rclone yet) goes straight to
  SIGTERM; when nothing of the run is
  visible yet (an app-launched rclone in its launch gap), the first phase waits for it.
- **Escalation.** After `SyncAbort.gracefulTimeout` (90 s, bisync's own graceful window), or at
  once on **Force Stop** (`forceStopAbort` — the same button while the abort is in flight,
  behind a confirmation; a no-op once the abort has finished), SIGTERM goes to every process of
  the run, children before the shell, plus any orphan seen in the run earlier; SIGKILL follows
  10 s later. The monitor re-reads the locks and the process table every second.
- **No new run meanwhile.** `beginExclusiveRun` and `runSyncScript` refuse while an abort is in
  flight, and the card treats an in-flight abort as running (Sync Now, Uninstall, Reinstall
  stay disabled), so the abort's monitor can never catch a run the user just started.
- **Cleanup only after exit.** `SyncAbort.completion` finishes the abort only once no lock
  holder is live; tracked leftovers that are not rclone (the script's timeout-watchdog `sleep`,
  a `tee`) are released with SIGTERM, but a leftover rclone is waited for and escalated. Only
  then does it call `SyncRunLock.removeStaleLocks` (stale-only), for a run SIGKILL stopped
  before its own EXIT trap / session-lock release. It never deletes a lock itself. If it gives
  up (130 s) with the run still live, the state, errors and log lines are left alone.
- **Not a failure.** Before releasing abort ownership, `finishAbort` attempts to drain the
  captured log EOF (`LogWatcher.readPendingLines`) under abort suppression. A failed read
  gets at most three one-second retries within a three-second budget. Exhaustion or task
  cancellation calls `deferAbortDrain` before releasing ownership: the watcher retains the
  aborted run's EOF as a skip boundary for ordinary recovery, rather than replaying its
  unread records after suppression expires. An app-started run captures its own launch
  boundary so recovery preserves that run's later events; replacement or truncation
  invalidates the old file boundary. `wasRunAborted(for:)` — true while the abort is in flight and for
  `SyncAbort.trailingSuppression` (30 s) after, as a backstop — makes `.syncFailed` and
  `.errorMessage` drop the aborted run's lines (no error banner, no notification, no auto-fix
  `--resync`), drops `.stats` lines once the abort has finished and no run is live (while it
  is in flight they still show the files being wrapped up), makes a late `.syncStarted` from
  that run be ignored, and keeps the
  directory watcher from restarting a sync for the aborted run's own last writes. The next run
  the app starts (`runSyncScript`, `beginExclusiveRun`) or a genuine `.syncStarted` clears it.
  The view's run launchers report "aborted" from `isAborting` (an app-launched run's abort
  cannot finish before its token is released), so a quick genuine failure of a run restarted
  right after an abort still reads as a failure.
- **Pause gets the same run-end treatment.** Pause is not Abort (it unloads the agent and
  SIGTERMs the run's process group in `terminateRunningSync`, without watching it exit).
  Usually the script's bash and its `tee` die with the group and nothing more reaches the log,
  but what does — rclone's notice or "context canceled" errors, the script's exit line from a
  run Pause could not signal as a group — is the stop, not a failure. When a run was live
  (decided before `launchctl unload`, which can stop the job by itself), `pauseProfile` sets the
  same `abortSuppressUntil` window for `SyncAbort.pauseRunEndSuppression` (rclone's
  `gracefulTimeout` plus `trailingSuppression`, 120 s), so `wasRunAborted` drops those lines
  exactly as above: no error, no notification, no auto-fix `--resync`, no failure in telemetry.
  Resume clears it before it loads the `RunAtLoad` agent (whose immediate run must report its
  own failures), as do the events above. Covered by AC-AB5.
- **Aborted initial sync.** `runResync` loads the launchd agent when an install's initial sync
  ends — but the agent is `RunAtLoad`, so loading it after an abort would restart the sync at
  once. The load is deferred (`deferAgentLoadAfterAbort`) and done by the next app-started run
  (`runSyncScript`) instead — Sync Now restarts the sync AND brings back its schedule; a Save
  reinstalls it anyway. Until then the directory watcher does not restart it. The deferral is
  in memory only: after an app restart the agent comes back at the next login or Save.
- **A second caller: the staged "Don't Sync" Save flow.** `SyncManager.stopRunThenSync(for:)`
  (confirmed "Stop the Current Sync and Apply?" after a filter-changing Save while a run is
  live — see "Don't Sync" patterns above) is a second, independent caller of `abortSync`:
  it joins an abort already in flight or starts one via `abortSync` itself, awaits
  `abortTasks[profile.id]`, and only then triggers Sync Now if the run actually ended AND
  the profile still exists and is enabled (a re-read from the store, not the stale snapshot).
  It adds no new signalling, agent load/unload, pause, or lock touch of its own — every rule on
  this page still applies unchanged, `runSyncScript`'s own deferred-agent-load handles a
  stopped initial sync exactly as above.
Covered by `ConfigSelfTest` AC-AB1 (process targets and run-root identity, incl. reused-PID and
no-table refusals), AC-AB2 (escalation, signals, orphans, completion), AC-AB3 (run-end
suppression), AC-LM10 (captured-EOF drain and transient read retry under abort ownership),
AC-LM12 (bounded retry/cancellation hand-off, missing paths, external restarts, and direct
runs across replacement or truncation), and AC-AB4 (source pins: no pause/agent unload/direct lock delete in `abortSync`,
stale-only cleanup, completion-gated finish with the log read first, no new run while
aborting, the `.syncFailed` abort branch ahead of auto-fix, and the card's Pause → Abort swap).

## Debugging

### Enable Debug Logging
In Settings, toggle "Debug Logging" to enable verbose output. Debug messages are written via `SyncTraySettings.debugLog()` and appear in the sync log files.

### Inspect launchd Agents
```bash
# List SyncTray agents
launchctl list | grep synctray

# Check agent status
launchctl print gui/$(id -u)/com.synctray.sync.{shortId}

# View agent definition
cat ~/Library/LaunchAgents/com.synctray.sync.*.plist
```

### View Sync Logs
```bash
# Tail live log
tail -f ~/.local/log/synctray-sync-{shortId}.log

# View profile config
cat ~/.config/synctray/profiles/{shortId}.json
```

### rclone bisync Cache
rclone bisync maintains state in:
```
~/Library/Caches/rclone/bisync/
```

To force a fresh sync, use "Fix Sync Issues" in the app (runs `--resync --resync-mode newer`).
A reinstall keeps these files (see Critical Rule 7), so deleting a profile's listings by hand
is the only way to make its next scheduled run bootstrap from scratch.

### Lock Files
If sync appears stuck, check for stale lock files:
```bash
ls -la /tmp/synctray-sync-*.lock
```

The app automatically cleans stale locks on startup.

## Build & Test

```bash
# Build the project
xcodebuild -scheme SyncTray -destination 'platform=macOS' build

# Build with verbose output
xcodebuild -scheme SyncTray -destination 'platform=macOS' build 2>&1 | xcbeautify

# Run the app
open ~/Library/Developer/Xcode/DerivedData/SyncTray-*/Build/Products/Debug/SyncTray.app
```

## Key Files Reference

| File | Purpose |
|------|---------|
| `SyncProfile.swift` | Profile model with computed paths (configPath, logPath, plistPath, etc.) |
| `SyncSetupService.swift` | Script generation, launchd management, profile installation |
| `SyncManager.swift` | Central state manager, LogWatcher/DirectoryWatcher coordination |
| `SettingsView.swift` | Main settings UI with profile editing |
| `ProfileStore.swift` | File-backed profile persistence — authoritative `{shortId}.profile.json` per profile, write-only blob mirror (see "File-Backed Configuration") |
| `ConfigFileWatcher.swift` | Live-apply watcher for `~/.config/synctray` (profiles + settings); routes an unknown-id `.profile.json` to create-via-file |
| `SyncTrayCLI.swift` | Headless `synctray` CLI: inspect (`doctor`/`status`/`profiles`/`profile show`/`logs`/`test-remote`/`listremotes`/`remote folders`/`telemetry`/`settings show`/`settings get`), configure (`profile create`/`set`/`enable`/`disable`/`delete`, `settings set`, `install`/`reinstall`), operate (`sync`/`mount`/`unmount`/`cache move`), support (`report`); dispatched from `SyncTrayApp.init` (see "Agent-Editable Configuration & CLI") |
| `DiagnosticReport.swift` | User-sent diagnostic report: build, redact, render, OTLP-encode and upload (see "Diagnostic reports") |
| `CLIShimInstaller.swift` | Installs the `~/.local/bin/synctray` shim (`~/.local/bin` must be on `PATH`) |
| `SyncLogPatterns` | Centralized log message pattern matching (includes `isOutOfSyncError`) |
| `TelemetryService.swift` | OTel singleton — traces, metrics, logs via OTLP/HTTP |
| `TelemetryDetailsSheet.swift` | Shared privacy disclosure sheet for wizard, banner, and settings |
| `Settings.swift` | Global settings including `installationId`, `anonymousUserId`, and `autoFixSyncIssues` |

## Telemetry

Pseudonymous, opt-in telemetry using OpenTelemetry (opentelemetry-swift 1.17.1). All methods are no-ops unless `SyncTraySettings.telemetryEnabled` is true. See `.claude/rules/telemetry.md` for the full instrumentation guide and how to add new telemetry.

### Three signals
- **Traces**: Sync lifecycle spans with real duration (start→complete/fail), mount/unmount spans
- **Metrics**: 20 instruments — sync duration + check phase histograms, operation counters (sync, mount, file ops, contention, recovery, volume events, filter stats, offline pin/unpin), profile gauge (delta temporality, 30s export interval)
- **Logs**: Structured log records for all key events (sync lifecycle, mount, transport changes, errors, config snapshots, session heartbeat, per-profile progress and status, stale lock cleanup, precondition failures)

### Per-profile heartbeat: is a job progressing, or stuck behind a stale lock?
The `synctray sync` span only exports when a run ends, and the aggregate `Session heartbeat`
only counts profiles, so a multi-hour run — or one blocked by a lock whose PID was reused —
was invisible. Every 5-minute heartbeat now also emits (`SyncManager.recordProfileHeartbeatTelemetry`;
lock files, rclone.conf and `ps` read off the main actor, only when telemetry is on):
- **`Sync progress`** — one per live Two-Way / One-Way run (`isRunLive`'s rule, or `.syncing`),
  correlated to the open sync span: `sync.progress.has_stats`, `sync.progress.bytes_transferred`
  / `bytes_total`, `transfers_done` / `transfers_total`, `checks_done` / `checks_total`, `errors`,
  `speed_bps`, `eta_s`, `elapsed_s`, `listed`, and `sync.run_age_s`. Never file names
  (`TelemetryService.syncProgressAttributes`, AC-TS5).
- **`Profile status`** — one per enabled profile: `profile.state`, `profile.run_live`,
  `sync.lock_state` (the `/tmp` run lock), `sync.session_lock_state` (the bisync `.lck`),
  `error.type` (error state only), `config.local_path_kind`, `config.remote_type`,
  `config.fallback_remote_type`. Lock states (`SyncRunLock.lockState`, AC-TS1): `none`, `pending`,
  `unreadable`, `stale` (PID dead), `live_app` (the app's own placeholder PID), `live_verified`
  (alive and identified by `SyncAbort.isProfileProcess` as this profile's script or rclone),
  `live_unverified` (alive but not this profile's run — the reused-PID stuck-lock signature
  `SyncRunLock.isLive` can't see), and `n/a` for both on a Stream profile (its `/tmp` lock is
  the mount daemon's, Critical Rule 8 / R7) and for the session lock of a One-Way profile.

### Error categories and folder / backend kinds
- `error.type` (`categorizeError`) has specific buckets ahead of the generic ones: `rate_limited`,
  `quota_exceeded`, `disk_full`, `auth_failed`, `tls_certificate`, `remote_not_configured`
  (rclone's "didn't find section in config file"), `name_too_long`, `invalid_name`,
  `checksum_mismatch`, `file_changed_during_transfer`, `file_busy`, `duplicate_object`,
  `directory_not_empty`, and more `network` / `timeout` phrasings ("no such host" is `network`,
  not `file_not_found`; a token refresh that timed out is `timeout`, not `auth_failed`). A
  message the old buckets matched keeps its bucket unless it also names a more specific cause
  (e.g. a rate-limit or auth phrase), which now wins; besides that, Go's "directory not empty"
  moved from `critical` to `directory_not_empty` (AC-TS2). bisync's `--max-delete` safety abort
  ("too many deletes …", `SyncLogPatterns.isTooManyDeletesError`, the same match that offers the
  banner's Force Sync) is `too_many_deletes`, checked before everything else — in
  `categorizeError` and in the banner's `detectErrorAction` alike — since the message quotes a
  remote path; it used to be `other`. The `Sync error` log and
  the `Sync failed` log and span also carry `error.operation`: `copy` / `delete` / `move` /
  `list` / `mkdir` / `other` (the safety abort is `other`: bisync runs no operation before it).
- A failed mount or unmount carries `error.type` too (`categorizeMountFailure`: the mount-only
  `mount_point_not_empty`, `mount_backend_unavailable`, `cache_dir_unwritable`, `rc_port_in_use`
  and `mount_failed`, otherwise the sync buckets), plus `mount.failure_stage` — `agent_start`,
  `agent_exited`, `attach_timeout` or `detach` — on the span and log. The message comes from the
  latest mount attempt only: `SyncManager.lastErrorInLog(_:mountRun: true)` stops at that
  attempt's "Starting mount" line (AC-TS9, AC-TS10; `.claude/rules/telemetry.md` "Mount failures").
- A run that was stopped rather than failed is `error.type=interrupted`: rclone's cancellation
  wording that reaches `categorizeError` ("context canceled", an ERROR line, and bisync's
  "Bisync interrupted", matched ahead of the critical check — a NOTICE line, so it arrives only
  as the stored error `readLastErrorFromLog` reads back for a run picked up from its lock;
  rclone's INFO "Signal received:" and bisync's "Graceful shutdown failed" reach it on no path
  and are not matched), and — for a failed run
  (`categorizeSyncFailure`) — a stop signal's exit code, 129/130/137/141/143 (141: rclone died of
  SIGPIPE because the group signal killed the `tee` it logs through). The `Sync failed` log
  and span carry the script's real `sync.exit_code` (rclone's own "Failed to bisync" notice
  states none, so the failure is held up to `duplicateSyncFailureWindow` for the script's "Bisync
  failed with exit code N"), and leave it out when no line stated one (AC-TS8).
- `Profile configuration` carries `config.local_path_kind` (`SyncPathKind.classify`: `desktop`,
  `documents`, `downloads`, `pictures`, `music`, `movies`, `public`, `icloud_drive`,
  `cloud_storage`, `library`, `home_root`, `home_other`, `external_volume`, `other`, `unknown`),
  `config.local_path_privacy_protected` (desktop, documents, downloads, icloud_drive, library,
  external_volume — folders TCC can refuse a launchd-run script), and `config.remote_type` /
  `config.fallback_remote_type` (the rclone.conf `type`, bucketed through an allowlist of rclone
  backend names by `RemoteBackendType`: known → itself, else `other`, unreadable → `unknown`,
  no fallback → `none`). Never the path or the remote's name (AC-TS3, AC-TS4).
- Full attribute tables: `.claude/rules/telemetry.md` ("Per-profile Heartbeat Logs", "Error categories").

### User correlation
- `service.instance.id` — random UUID per install (changes on reinstall)
- `enduser.id` — HMAC-SHA256 of hardware UUID (stable across reinstalls, not reversible)

### Deployment correlation
- `service.version` — `<marketing>+<build>.g<gitSHA>` (e.g. `0.34.0+1.gabc1234`); the git SHA is injected by the `Embed Git Metadata` Xcode build phase. Primary key Dash0 uses to correlate telemetry to a release.
- `deployment.environment.name` — `development` (DEBUG) / `production` (Release), overridable via `OTEL_RESOURCE_ATTRIBUTES`.
- `App upgraded` log on version change between launches → Dash0 dashboard annotations.

### Source correlation
- `vcs.repository.url.full` — canonical https URL of the `origin` remote, normalised at build time (scp-style SSH converted, embedded credentials stripped, trailing `.git` dropped).
- `vcs.ref.head.revision` — full commit SHA the binary was built from.
- Both are injected into `Info.plist` by the `Embed Git Metadata` build phase alongside `GitCommitSHA`, and are simply absent when building from a non-git source tree. Together they let a backend resolve any signal to the exact source revision that produced it — the attribute Dash0 and agentic tooling look for to jump from a log line to the code.
- `host.arch` — `arm64` / `amd64`, resolved at compile time so a universal binary reports the executing slice; omitted entirely on any other architecture rather than sending an undocumented value.

### Privacy
No file paths, sync remote names, or credentials in telemetry. File operations tracked by normalized extension only. Error messages categorized into low-cardinality types. Local folders and remotes are described only by bounded kinds (`config.local_path_kind`, `config.remote_type`), sync progress only by counts. Profile names are user-chosen display names, not paths. Carve-out: `vcs.repository.url.full` (the source repo's origin URL, credentials stripped at build time) is exempt — it identifies the codebase, not a user's sync destination. These rules govern automatic usage data; a diagnostic report the user explicitly sends is the one exception (see "Diagnostic reports" below).

### Configuration
Priority: process env vars > `~/.config/synctray/.env` > Info.plist. Key vars: `OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_EXPORTER_OTLP_HEADERS`, `DASH0_AUTH_TOKEN`.

### Diagnostic reports (manual, per-send consent)
When a sync misbehaves, the user can send a **diagnostic report** instead of digging log files
out of `~/.local/log` by hand: **Send Report…** on a profile's "Last sync error" banner or footer,
**Send Diagnostic Report…** in App Settings → Help & Feedback (`DiagnosticReportSheet`), or
`synctray report --send`. They get a code (`ST-` + 6 characters from
`23456789ABCDEFGHJKMNPQRSTUVWXYZ`, no 0/O/1/I/L — `DiagnosticReportCode`) to hand the maintainer,
who finds the report in Dash0 by `diagnostics.report_id`.

- **The privacy carve-out.** A report is the ONE thing SyncTray sends that may carry file and
  folder names, paths (including the home folder, so the username), remote names and full error
  text — everything the Privacy rules above forbid in automatic telemetry. That is allowed only
  because the user chooses to send each report, after reading `DiagnosticReportCopy.disclosure`
  (shown verbatim by the sheet, the CLI and `TelemetryDetailsSheet`). It is independent of
  `telemetryEnabled`: a report can be sent with usage data off, and nothing about a report is
  ever sent automatically. Keep it that way — never attach report content to an automatic event.
- **Contents** (`DiagnosticReportBuilder.build(profiles:environment:lineLimit:)`, all I/O injected
  through `DiagnosticReportEnvironment`): per profile, the last `lineLimit` (default 500) lines of
  `profile.logPath`, the `.profile.json`, the `{shortId}-exclude.txt` filter, the `/tmp` run lock
  and (bisync) the session `.lck` with whether each holder PID is alive (`SyncRunLock`); globally,
  the reported profiles' `synctray-sync.sh`/rclone processes from `ps -axww -o pid=,ppid=,etime=,args=`
  (`syncProcessLines`: args naming a profile's config file, local folder or remote path as a whole
  argument (`containsArgument`, so a nested remote path or a sibling folder never matches), or a child
  of such a process — never another profile's or the user's own rclone jobs), `launchctl list`
  lines naming synctray minus other profiles' sync agents (`launchdAgentLines`), the CLI's own `status --json` (`SyncTrayCLI.statusReport`) and
  `doctor` (`SyncTrayCLI.doctorChecks`), and the app, rclone and macOS versions plus whether usage
  data is on. `render()` is the plain text used by Preview, Save and the CLI.
- **Never read**, by construction: `rclone.conf` (and any `*.rclone.conf`, including
  `{shortId}.cacheonly.rclone.conf`), `~/.config/synctray/.env`, and the RC API secrets
  `~/.local/state/synctray/rc/*.auth`. Every read is checked against
  `DiagnosticReportBuilder.isNeverRead` before the injected reader runs — including the reads the
  CLI's status/doctor helpers make — and `plannedReads(for:)` lists everything a build reads.
- **Redaction.** `DiagnosticRedactor.redact` runs on every line of every section BEFORE the 8 KB
  per-line cap (so a cut can't leave half a secret). It replaces values with `[REDACTED]` and keeps
  the key/flag name: JSON `"password": "…"`-style keys (also `secret_access_key`, `private_key`,
  `account_key`, `sas_url`), `key=value`/`key: value` for
  password/passwd/pass/token/access_token/refresh_token/client_secret/secret_access_key/
  private_key/account_key/sas_url/secret/api_key/api-key/apikey/auth_token/session_token/cookie
  (so `X-Api-Key:` and rclone connection strings like `:s3,…,secret_access_key=…:bucket` too),
  `Authorization:`/`Cookie:` headers and `Bearer` tokens, rclone flags ending in
  `-pass`/`-password`/`-token`/`-secret`/`-key`/`-sas-url` (`--x value` and `--x=value`), URL
  userinfo (`scheme://[REDACTED]@host`), signed-URL query values (`?sig=`/`&sig=`,
  `signature=`, `X-Amz-Signature=`), and `RCLONE_…_PASS/_TOKEN/_SECRET/_KEY`,
  `RCLONE_RC_PASS`, `DASH0_AUTH_TOKEN`, `OTEL_EXPORTER_OTLP_HEADERS` assignments. Every rule needs
  that context, so ordinary file names (`Keynote.key`, `passport.pdf`, `Design sig=draft.txt`)
  survive. It only removes what it recognizes — the disclosure says so ("SyncTray removes the
  passwords and tokens it recognizes").
- **Limits.** Lines are capped at 8 KB (`…[truncated]`); the whole report at ~5 MB, dropping the
  oldest log lines first (round-robin across profiles, never touching a profile's "(no sync log
  at …)" placeholder) and saying so (`notes`, `diagnostics.truncated`).
- **Transport.** `DiagnosticReportUploader.send` POSTs OTLP/HTTP JSON (`ExportLogsServiceRequest`,
  built by the pure `DiagnosticOTLPEncoder`) to `<endpoint>/v1/logs` with the telemetry exporter's
  own headers and resource attributes (read through `TelemetryService.diagnosticExportEndpoint` /
  `diagnosticExportHeaders` / `diagnosticResourceAttributes(includeInstallIdentity:)`, which don't
  change how telemetry is set up), plus `synctray.process.kind=diagnostics`, in batches of ≤ 200
  records and about 1 MB (`DiagnosticOTLPEncoder.batches`; one oversize record goes alone); a
  non-2xx response throws with its status. A failed send drops the sheet's cached report, so a
  retry builds a new one under a new code instead of re-sending the batches that already landed. One record per line, after a leading `Diagnostic
  report` summary record. Every record is stamped with the report's creation time plus its
  ordinal in nanoseconds — never rclone's own line time, which travels as `rclone.time` — so a
  report sits together at send time and keeps its order in a time-sorted view. Record and
  attribute details are in `.claude/rules/telemetry.md`.
- **Install identity only with usage data on.** With usage data off, the resource omits
  `enduser.id` and `service.instance.id` (`DiagnosticReportUploader.resourceAttributes(base:telemetryEnabled:)`)
  and `SyncTraySettings.installationId` is never read — reading it creates and persists an ID for
  someone who never opted in. With usage data on, the report is linked to the anonymous install
  and device IDs (`service.instance.id`, `enduser.id`), and the disclosure says so. A build with
  no OTLP auth headers throws "Diagnostic upload isn't configured in this build" and the sheet
  keeps **Save to Desktop** available (`SyncTray-report-<code>.txt`, written 0600).
- **Usage telemetry about it** — only when usage data is on — is one bounded `Diagnostic report
  sent`/`failed` log (`TelemetryService.recordDiagnosticReport`), never report content.

Covered by `ConfigSelfTest` AC-DR1 (code), AC-DR2 (redaction table), AC-DR3 (builder, limits,
never-read), AC-DR4 (OTLP encoding, timestamps, batching, install identity), AC-DR5 (CLI parse),
AC-DR6 (CLI consent, send routing, 0600 saved copy) and AC-DR7 (the sheet: Cancel while
collecting never sends, a retry after a failed send never re-sends).

## Generated Files (per profile)

| Path | Purpose |
|------|---------|
| `~/.config/synctray/profiles/{shortId}.json` | Profile config |
| `~/.config/synctray/profiles/{shortId}-exclude.txt` | Exclude filter (user-editable; SyncTray owns two managed blocks — the "Don't Sync" exclude block at the TOP and, when `syncIncludeFolders` is non-empty, the "Sync Only These Folders" include block at the BOTTOM) |
| `~/.config/synctray/profiles/{shortId}.resync-pending` | Two-Way (bisync) profiles only, created only when `syncIncludeFolders` changes (or once by migration v5, for a profile whose folder holds a Photos library, by migration v6 or v7, for one whose bisync listings hold a volume system folder, or by migration v8, for one holding a Photo Booth library) — a UUID token the sync script reads to schedule a safe `--resync --resync-mode newer` instead of a plain bisync, removed only after every required bisync session (see `.resync-pending.consumed`) has consumed it with an unchanged token |
| `~/.config/synctray/profiles/{shortId}.resync-pending.consumed` | Two-Way (bisync) profiles only — per-token record of which bisync session(s) have already run their one-time resync for the current `.resync-pending` token; deleted together with the marker once every required session (primary, and the fallback's own session on a full remote swap) has consumed it |
| `~/.local/bin/synctray-sync.sh` | Shared sync script (all profiles). Debug builds use `~/.local/bin/synctray-dev/synctray-sync.sh` instead |
| `~/Library/LaunchAgents/com.synctray.sync.{shortId}.plist` | launchd schedule |
| `~/.local/log/synctray-sync-{shortId}.log` | Sync logs. `~/.local/log` and `~/.config/synctray/profiles/` are created owner-only (0700) — the logs name every synced file, the profile JSON names remotes, local paths and extra rclone flags — and a directory an earlier version left 0755 is tightened at launch (`SyncSetupService.tightenPrivateDirectoriesIfLoose`). Covered by `ConfigSelfTest` AC-SEC5. |
| `/tmp/synctray-sync-{shortId}.lock` | Lock file (prevents concurrent syncs) |
| `~/.local/state/synctray/rc/{rcPort}.auth` | Mount mode only — 0600 secret for the streaming mount's rclone RC API. Generated by the sync script, passed to rclone as `RCLONE_RC_USER`/`RCLONE_RC_PASS` (env, never argv), read by `VFSCacheService.rcRequest` for HTTP Basic auth. The RC API never runs `--rc-no-auth` (any local process, or a web page via a cross-origin form POST, could otherwise drive it). It binds and is dialled on `127.0.0.1` only, never `localhost` — `localhost` also resolves to `::1`, which another local user could bind to receive the secret — and `VFSCacheService.resolvedCacheDirectory` ignores an RC-reported cache path outside `{vfsCachePath}/vfs`. Covered by `ConfigSelfTest` AC-SEC2. |
| `$(getconf DARWIN_USER_TEMP_DIR)synctray-mount-{shortId}.mode` | Mount mode only — the currently active `MountMode` token (`streaming`/`cache-only-manual`/`cache-only-pending`/`cache-only-offline`), rewritten on every mount start. Lives in the per-user temp dir (`/var/folders/…/T/`, owner-only 0700, cleared at boot; `SyncProfile.privateTempDirectory`), **never** the shared `/tmp`: the script writes it with `echo >`, which follows a symlink another local user could plant at a predictable `/tmp` name (CWE-59). A derived config still naming the old `/tmp` path is rewritten at launch (`SyncSetupService.refreshMountModePathIfChanged`). Covered by `ConfigSelfTest` AC-SEC4. |
| `$(getconf DARWIN_USER_TEMP_DIR)synctray-unmount-{shortId}.intent` | Mount mode only — empty marker touched by `SyncSetupService.noteDeliberateUnmount` right before SyncTray (app or CLI) detaches the volume or unloads the agent; its modification time lets the mount-interruption telemetry tell a requested unmount from a drop (`MountDropClassifier`). Same per-user 0700 temp dir as the mode file. |
| `~/.config/synctray/profiles/{shortId}.cacheonly.rclone.conf` | Mount mode only — chmod-0600 `union` remote config for the Cache-only overlay mount |
| `{vfsCachePath}/vfs/{primaryRemoteName}/{path}/…` | Mount mode only — VFS cached file **data**, keyed by the profile's own primary remote name (see "Cache key" above) |
| `{vfsCachePath}/vfsMeta/{primaryRemoteName}/{path}/…` | Mount mode only — VFS metadata sidecars, including the `--vfs-cache-mode full` downloaded byte-range list. Load-bearing for Cache Directory Migration: moving `vfs` without `vfsMeta` makes rclone re-download everything. |
| `{vfsCachePath}/synctray-overlay/{shortId}/…` | Mount mode only — the Cache-only overlay: every file created or edited while in Cache Only, until uploaded. The `synctray-overlay` root is owner-only (0700): the script creates it under `umask 077` and `chmod 700`s it on every Cache Only start, the Swift writers create it 0700, and the app tightens an existing 0755 root at launch. Covered by `ConfigSelfTest` AC-SEC6. |
| `{vfsCachePath}/synctray-overlay/{shortId}.manifest.json` | Mount mode only — Upload Now's manifest (path + size + mtime at upload time) |
| `{vfsCachePath}/synctray-overlay/{shortId}.exclude.txt` | Mount mode only — partial-file exclude list, regenerated on every Cache-only mount start |
| `{vfsCachePath}/synctray-overlay/{shortId}.vfscache` | Mount mode only — the Cache-only union mount's own small `--vfs-cache-mode writes` bookkeeping directory (never the streaming cache) |
