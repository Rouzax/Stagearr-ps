# Changelog

All notable changes to this project are documented here. This file starts at v2.10.0; for earlier history see the [GitHub Releases](https://github.com/Rouzax/Stagearr-ps/releases).

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [2.19.2] - 2026-12-18

### Fixes
- **Emails and Pushover messages show the real poster.** The poster came from OMDb, which passes on IMDb's main image for the title. For new films and shows that is often a scene from it. The poster now comes from Radarr or Sonarr, the same one your library shows. OMDb's image is the fallback, and is used only if it is taller than it is wide; otherwise the message has no poster.

## [2.19.1] - 2026-12-17

### Fixes
- **A job is no longer processed twice when its queue file is briefly in use.** If the file could not be moved out of `pending/`, Stagearr processed the job anyway, found the file still waiting, and processed it again. The move is now tried up to 5 times. If it still fails, the job stays queued for the next run.
- **The import warning says what happened.** `some silently skipped by Sonarr` did not say why files were missing. When the same download was imported before from another folder, the warning now names the episodes and says that the library may have the unprocessed version. When an earlier Stagearr run had already imported the files, there is no warning.

## [2.19.0] - 2026-12-17

### Added
- **The email time limit is a setting.** `timeoutSeconds` under `[notifications.email]` sets how long a send may take, in seconds. You only need to add it to change the default.

### Changed
- **Emails get 60 seconds to send instead of 10.** Slow but working sends were cut off and reported as failed. The limit is now also passed to Mailozaurr, which has a shorter limit of its own (12 seconds in version 3.1.5).
- **A failed email is a warning, not an error.** The job log ended with `Result:   Failed` when only the email had failed, even though the import had succeeded. It now ends with `Completed with warnings`.

### Fixes
- **An email that runs out of time is really stopped.** The send kept running in the background after Stagearr had reported it as timed out.

## [2.18.0] - 2026-11-29

### Changed
- **Pushover messages start with the name; the title says what happened.** Android hides the title once several notifications are grouped and shows only the first line of each message, so the show or movie name now leads the message in bold, with the emoji for an outcome that needs attention in front of it (`❌ Lanterns S01`). The title names the outcome: `Movie imported`, `TV imported`, `TV failed`, `Movie not imported`, `TV already in library`, `TV waiting for retry`, or `Download done` and `Download failed` for passthrough jobs.

## [2.17.2] - 2026-11-25

### Fixes
- **A title Radarr or Sonarr does not know is reported as such.** When Radarr rejected a file as "Unknown Movie" (or Sonarr as "Unknown Series"), the log and email said `1 file skipped (Cannot parse)`, which pointed at the release name instead of the library. They now say `1 file skipped (Unknown movie)` or `(Unknown series)`, followed by a hint to add the title, or correct its title or year in Radarr or Sonarr, and use `-Rerun`.
- **The hint for a release name that cannot be parsed is shown again.** A `Cannot parse` rejection mapped to an error type with no hint, so its hint never appeared. It now shows `Check release naming; use Manual Import in Radarr to see rejections` (or Sonarr).

## [2.17.1] - 2026-11-25

### Fixes
- **The job log records the email result.** The log file was written before the email was sent, so `Email: Sent to ...` or `Email: Failed: ...` only ever appeared on the console, and a missing email could not be traced from the log. The email is now sent first and the log written after it; the email still shows the log file's path.

## [2.17.0] - 2026-11-25

### Changed
- **Pushover titles lead with the name.** The lock screen shows little more than the title, so it is now just the show or movie name, for example `Lanterns S01` instead of `✅ Imported · Lanterns S01`. An imported job has no emoji, including one with a missing subtitle language. Outcomes that need attention keep theirs in front of the name: `❌` failed, `⚠️` not imported, `⏳` waiting for a TBA retry, `ℹ️` already in library. The message body still says what happened.

## [2.16.0] - 2026-11-24

### Added
- **Stagearr has an icon.** A violet S logo in a light and a dark version now appears on the docs site, the landing page, and the README, along with a favicon and a GitHub social preview banner.
- **Icons ship with the release.** The release ZIP has a new `Assets/` folder with PNG icons: `pushover-128.png` for the Pushover application icon (see [Pushover Notifications](https://rouzax.github.io/Stagearr-ps/docs/pushover/)), and 512 px light and dark versions for dashboards. Self-update keeps this folder in sync like the other release files.
- **The job log records the Pushover sound.** Each job's log has a verbose line such as `Pushover: state Imported, sound none` with the sound the message was sent with, so a message that plays an unexpected sound can be traced. A job reads `config.toml` when it starts, so a job already running when `sound` is changed still uses the old one.

### Changed
- **The Pushover test message plays your `sound`.** `Test-SAPushoverConfig` now sends the configured `sound`, so a test sounds like a real job. With `sound` empty it still uses each phone's default.

## [2.15.0] - 2026-11-09

### Added
- **Pushover notifications.** Stagearr can send a formatted Pushover message when a job finishes: the state, a short plot (optional, from OMDb or else Radarr/Sonarr, independent of the email's plot setting), what was imported, quality, subtitles, IMDb rating with a link, the Kodi result, the poster (optional), and a button to open the title in Radarr or Sonarr. Routes send each download label to the people you choose, with a catch-all for labels you did not list. Each person gets either every message or only jobs that imported something, without warnings. Failures are sent at high priority with their own sound. Pushover problems never fail a job. Off by default; see [Pushover Notifications](https://rouzax.github.io/Stagearr-ps/docs/pushover/).

### Changed
- **`NoMail` silences every notification.** The `NoMail` label and the `-SkipEmail` / `-NoMail` switch now also stop the Pushover message for that job.

## [2.14.1] - 2026-11-08

### Fixes
- **A TBA retry waits until Sonarr will accept the episode.** Sonarr accepts a TBA title 48 hours after the episode airs, counted from the air date in its own database. The retry was timed 49 hours after the download, so a release that came out before its broadcast date was retried too early, rejected again, and dropped. The retry is now timed 49 hours after the latest air date of the episodes, at most 7 days away; without an air date it still runs 49 hours later.

### Changed
- **Kodi setup keeps Radarr and Sonarr scanning for renames and deletes.** The [Kodi Library Updates](https://rouzax.github.io/Stagearr-ps/docs/kodi/) page and the `[kodi]` comment in `config-sample.toml` no longer say to untick Update Library and Clean Library. Leave them on and untick only the import triggers (On File Import, and On Import Complete and On Series Add in Sonarr), so renamed and deleted files still reach Kodi.

## [2.14.0] - 2026-11-07

### Added
- **Targeted Kodi library updates.** After a Radarr or Sonarr import, Stagearr can scan just that title's folder in Kodi, confirm it appeared, and report the result in the log and email, instead of the whole-library scans Radarr and Sonarr usually trigger. Paths are matched to Kodi's sources automatically, with an optional `pathMap` for setups where folder names differ, a missed scan is retried by a later job, `host` takes a list for Kodi devices that each keep their own library, and `timeoutSeconds` sets how long to wait for Kodi to answer. Optional and off by default, under the new `[kodi]` config section. See the [Kodi Library Updates](https://rouzax.github.io/Stagearr-ps/docs/kodi/) page.

### Fixes
- **A TBA retry overtaken by a better release ends quietly.** When a better release of the same episodes was imported while a TBA retry waited, the retry used to end with `Automatic TBA retry failed: ... (Quality exists)` and `Use -Rerun to retry manually` as warnings, although a rerun would be rejected the same way. It now ends with `Already in library at equal or better quality`, removes the staged files as before, and the email stays green.

## [2.13.0] - 2026-10-26

### Added
- **Free-space check before staging.** Stagearr now checks that the staging folder's volume has room for the job before it copies, remuxes or extracts anything. If it does not, the job fails at once with `Not enough disk space`, showing how much is needed and how much is free, instead of failing partway through the copy. For RAR sources the estimate is the size of the archive set being extracted; proof and sample archives are not counted. The check follows symbolic links and junctions, so a staging folder that links to a network share is measured on the share. When free space cannot be determined, staging goes ahead as before.

### Fixes
- **A failed copy to staging no longer reports success.** When robocopy failed, staging still logged `Staging: 1 file ready` and the job went on to an import of an empty folder, which Radarr/Sonarr answered with `No files found`. The job now fails at staging, and the failure email names the file. The same defect let a failed RAR extraction count as successful.
- **Robocopy errors show the real cause.** Robocopy writes its errors to stdout, which was not captured, so every copy failure showed the generic `Files may be in use or you may lack permission`. The Windows error is now read from robocopy's output, so a full disk shows as `Disk is full`, and the raw message (for example `ERROR 112 (0x00000070): There is not enough space on the disk.`) is in the log.

## [2.12.0] - 2026-10-16

### Added
- **`subtitles.cleanup.removeMixedCaseSpeakerLabels`** (seconv only, default `true`) controls whether hearing-impaired removal strips mixed-case speaker labels such as `Janine:` in addition to ALL-CAPS ones such as `MAN:`. `true` matches the usual SubtitleEdit.exe setup, at the cost of clipping text before a colon in lines like `the Mission: Impossible team`. It overrides the value in a custom `seconvSettings` file.

### Changed
- **seconv now removes mixed-case speaker labels by default.** The bundled profile left seconv's own default in place, which only removed ALL-CAPS labels, so labels such as `Janine:` survived where SubtitleEdit.exe removed them. Set `removeMixedCaseSpeakerLabels = false` to keep the 2.10/2.11 behavior. The bundled profile now also pins `removeTextBeforeColonOnlyOnSeparateLine`, `removeTextBetweenOnlySeparateLines` and `removeInterjectionsOnlyOnSeparateLine` to `false` (their current value), so a future seconv default change cannot alter them. (#5)

### Fixes
- `QueueRetryAfter` test no longer fails on non-US system cultures. Test-only change. (#6)

## [2.11.0] - 2026-10-15

### Added
- **Radarr/Sonarr link in emails.** After a Radarr or Sonarr import, the email title section links to the movie or series page (`View in Radarr` / `View in Sonarr`). New optional `linkUrl` setting under `[importers.radarr]` and `[importers.sonarr]` sets the address used for the link; when empty it is built from `host`, `port`, `ssl`, and `urlRoot`.
- Ko-fi support links in the README, the docs site footer, the landing page footer, and a GitHub Sponsor button via `.github/FUNDING.yml`. Documentation only: running Stagearr is unchanged, and nothing prompts at runtime.

### Changed
- Removed dead PowerShell 5.1 compatibility code now that PowerShell 7.0 is required: TLS 1.2 forcing in HTTP/OMDb/email/update paths, and the `$IsWindows` and `Invoke-WebRequest -UseBasicParsing` polyfills. No behavior change on PowerShell 7.

## [2.10.0] - 2026-06-26

### Added
- **seconv subtitle-cleanup engine.** Auto-detected from the `tools.subtitleEdit` path (install folder or binary; seconv is preferred over the SubtitleEdit GUI when both are present), enabling cross-platform cleanup. Ships a bundled SE4-profile settings JSON (override via `subtitles.cleanup.seconvSettings`), validated to roughly 99.7% output parity with SubtitleEdit 4.0.16.
- New `[subtitles.cleanup]` options: `removeHearingImpaired`, `mergeSameTexts`, `fixCommonErrors`, `splitLongLines`, plus the seconv-only `fixCommonErrorsRules` and `seconvSettings`. The seconv engine requires SubtitleEdit/seconv v5.1.0-beta1 or newer.

### Changed
- **Breaking:** Stagearr now requires PowerShell 7.0. Windows PowerShell 5.1 is no longer supported.

### Notes
- Existing configs that point `tools.subtitleEdit` at `SubtitleEdit.exe` continue to use the GUI engine unchanged.
- seconv does not perform dictionary or OCR-error repair (the GUI's `FixCommonOcrErrors` rule is excluded from the CLI); it applies structural, formatting, casing, punctuation, and timing fixes.

## [2.9.5] - 2026-06-23

### Fixes

#### TBA retry handling
- **Honor the retry delay on every system locale.** On non-US date cultures (for example nl-NL/Dutch), a scheduled TBA retry was parsed incorrectly and fired immediately instead of waiting. That burned the single retry, removed the staged files, and never rescheduled, so the release was effectively skipped. Retries now wait the full window regardless of locale.
- **A pending retry no longer shows as completed.** Previously a TBA-rejected job could appear as both pending and completed at once (and as completed under `-Rerun`) while a retry was genuinely waiting. The job now stays as a single pending retry until it runs.

#### Culture-safe matching (Turkish/Azeri locales)
- Dangerous-extension checks, language-code resolution, email subject style/template names, *arr rejection-reason mapping, and the OpenSubtitles upload blocklist now use invariant case folding. Identifiers containing `I`/`i` (for example `.MSI`, language codes like `id`/`fi`) now match correctly under `tr-TR`/`az` locales.

## [2.9.4] - 2026-06-22

### Fix: TBA retry now fires at 49h to clear Sonarr's TBA window

When Sonarr rejects an episode import because the title is still **TBA**, Stagearr schedules an automatic retry. That retry was scheduled exactly 48 hours later, which could land right on the boundary of Sonarr's own 48h TBA auto-accept window and still be rejected.

- The automatic TBA retry now fires at **49 hours** (was 48), giving a 1-hour margin so the retry runs safely past Sonarr's window.
- Documentation describing the scheduled retry was updated to match.

No configuration or behavior changes beyond the retry timing. References to Sonarr's own 48h auto-accept behavior are unchanged because that describes Sonarr, not Stagearr.

## [2.9.3] - 2026-06-20

### Fix: MDBList marks fully-downloaded TV shows at the show level

2.9.0 marked TV only at the episode level, but MDBList's list filters (e.g. "not collected") only treat a show as collected when it has a **show-level** entry. Per-episode marking did not remove a show from those lists, even at 100% episode coverage.

- A **fully-downloaded** show (all aired, monitored episodes on disk) is now marked at the show level, so it drops off "not collected" lists.
- A **partial** show is still marked per-episode, so it stays on "get more" lists until you are caught up.
- Trakt-safe: a whole-show entry is only created when the show is genuinely complete.
- Movies are unchanged (already correct).

Also: CI now gates on PowerShell parse errors, and local pre-commit hooks were added that mirror the CI lint/test jobs.

## [2.9.2] - 2026-06-17

### Fixes

**Import verification could turn successful imports into failures.** Since v2.9.1, the import verification window (`-Since`) mishandled history timestamps: dates parsed by `ConvertFrom-Json` arrive as UTC `[datetime]` values, but were stringified and re-parsed in a way that shifted them backward by the host's UTC offset. On any host east of UTC this pushed every current-run import before the cutoff, so verification reported 0 files imported.

Symptoms this resolves:
- **Sonarr:** successful imports flagged with a false "imported 0 of N (some silently skipped)" warning.
- **Radarr:** successful imports reported as hard failures, because the benign post-import `NullReferenceException` could no longer be recovered.

No data was lost by the bug; it only mis-reported imports that had actually succeeded.

## [2.9.1] - 2026-06-16

Bug-fix release.

### Fixes

- **Import verification scoped to the current run.** `Get-SAImportVerification` previously counted all-time `downloadFolderImported` history events for a download hash. Because the *arr history is retained indefinitely, a hash re-imported on a later run (an upgrade or `-Rerun`) accumulated multiple events, producing a confusing "2 of 1 files confirmed imported" message and, for season packs, a possible false "complete" that masked silently skipped files. Verification is now scoped to events at or after the current run's start time.

- **Clearer OpenSubtitles failure message.** A login failure caused by an upstream outage (HTTP 500/504) previously reported a flat "Authentication failed", which read like a credentials problem. The warning now distinguishes a real credential rejection (401/403) from OpenSubtitles being unavailable (server error / timeout).

No configuration changes required.

## [2.9.0] - 2026-06-15

### MDBList collection sync

After a successful import, Stagearr can now mark the item as **collected / In Library** on [MDBList](https://mdblist.com) (opt-in, free account, no Patreon needed). Movies are marked at the title level and TV at the episode level, using the tmdb/tvdb/imdb IDs Radarr/Sonarr already provide. It is best-effort: a failure never fails the job.

Enable it with a new `[mdblist]` section in `config.toml` (or via `-Setup`). See the [MDBList Collection Sync](https://rouzax.github.io/Stagearr-ps/docs/mdblist/) docs.

#### Also in this release
- **CI:** new GitHub Actions workflow running PScriptAnalyzer (lint) and the Pester suite (tests previously did not run in CI), plus a tuned `PSScriptAnalyzerSettings.psd1`.
- **Cleanup:** removed em-dashes from PowerShell comments (PS 5.1 encoding safety).

## [2.8.0] - 2026-06-10

### Safer self-updates

Hardens the ZIP self-update path so an update can no longer corrupt an install or collide with a running job. No config changes; most users need no action.

#### Atomic apply with rollback
- Each release file is staged, the existing one is backed up, then swapped into place. On the same disk these moves are effectively atomic.
- If anything fails partway (disk full, locked file, interrupted run), every completed swap is rolled back from its backup, so the previous working install is left intact. A failed or interrupted update can no longer leave `Modules/` deleted-but-not-replaced.

#### Orphan pruning
- Files that a previous release shipped but the new one removed or renamed (for example a module script) are now deleted on update, so stale code cannot be loaded alongside the updated files.
- Pruning is bounded to the files the release owns (`Stagearr.ps1`, `Modules/`, `config-sample.toml`, `LICENSE`, `README.md`). User data is never touched: `config.toml`, `queueRoot/`, `logArchive/`, `stagingRoot/`, and `.git` are all left intact.

#### Updates never run while a job is processing
- An update is applied only when no other worker holds the global lock. If a second run starts mid-job (for example two torrents finishing close together), the update is deferred to a later check instead of being applied on top of the running worker.
- `-Update` behaves the same way: if a worker is busy it reports the update as deferred and asks you to re-run when idle (check with `.\Stagearr.ps1 -Status`).

#### Unchanged
- Whole-ZIP SHA256 verification still runs before extraction; a corrupted or tampered download is rejected.

#### Upgrade note
Because this release changes the updater itself, the safe-apply behavior takes effect on the **next** update after this one. Run `.\Stagearr.ps1 -SyncConfig` after updating; no new settings were added in this release.

## [2.7.0] - 2026-06-10

### Heartbeat-based global lock

Replaces the wall-clock stale-lock timeout with a heartbeat-based global lock. This fixes a bug where a long-running job (for example, staging a large remux) could have its lock stolen by a second worker, causing the same download to be imported twice.

#### What changed
- The lock holder now refreshes a heartbeat every 30s. Another worker only takes over a lock after 120s with no heartbeat, so a live worker is never displaced no matter how long the job runs.
- Atomic compare-and-swap takeover when a lock is genuinely dead (also fixes a latent remove-then-create race).
- Works across two machines that share a queue folder (assumes NTP-synced clocks).
- An import-time ownership guard plus phase-boundary checks prevent a double import even in rare freeze-then-recover cases.

#### Breaking config change
`processing.staleLockMinutes` has been removed and replaced by two settings (defaults shown):

- `heartbeatSeconds = 30`
- `staleHeartbeatSeconds = 120`

If you customized `staleLockMinutes`, remove it. Run `.\Stagearr.ps1 -SyncConfig` to reconcile your config. Most users need no action.

#### Upgrade note
Upgrade all machines that share a queue folder together.

## [2.6.0] - 2026-06-03

### TBA Auto-Retry for Sonarr Imports

When Sonarr rejects an import because the episode title is "TBA" (common for recently-aired episodes), Stagearr now automatically schedules a retry job for 48 hours later.

#### How it works

1. **Immediate refresh:** On the first run, Stagearr refreshes the series metadata in Sonarr and re-scans. If the title is now available, the import proceeds normally.
2. **Auto-retry:** If the title is still TBA, a retry job is scheduled for 48 hours later. Sonarr auto-accepts TBA titles after 48 hours.
3. **Import-only retry:** Staged files are preserved so the retry skips video/subtitle processing and goes straight to import. If staged files are gone, it falls back to a full pipeline re-run.
4. **One retry only:** If the automatic retry also fails, a warning email is sent with instructions to use `-Rerun` manually.

The retry runs on the next torrent completion after the 48-hour window. No additional setup or scheduled tasks required.

#### Email notifications

- **Original run:** Shows `Import: Pending retry` with the expected retry date (informational tone, not a warning)
- **Retry success:** Full normal email with a note that it was an automatic retry
- **Retry failure:** Warning email with `-Rerun` instructions

#### Queue changes

- `Add-SAJob` now accepts `-RetryAfter`, `-TbaRetry`, and `-StagingPath` parameters
- `Get-SANextPendingJob` skips jobs whose `retryAfter` timestamp is still in the future
- Existing queue behavior is unchanged for non-retry jobs

#### Testing

26 new tests across 4 test files. 192 total tests pass.

## [2.5.5] - 2026-05-09

### Fixes

- **GuessIt API array field crash**: The OpenSubtitles GuessIt API can return `source` and `streaming_service` as arrays instead of strings. When this happened, `Get-SASourceDisplayName` threw "Cannot process argument transformation on parameter 'Source'. Cannot convert value to type System.String", crashing the entire job at startup. Both fields are now normalized to scalars in `Get-SAGuessItInfo`, matching the existing pattern used for the `other` field.

## [2.5.4] - 2026-05-07

### Fixes

- **Pipeline leak in `Test-SAProcessResult` swallowed mkvmerge errors**: `Write-SAToolError` returns an `$errorInfo` object which leaked into `Test-SAProcessResult`'s output pipeline, making it return `@($errorInfo, $false)` instead of just `$false`. PowerShell evaluates non-empty arrays as truthy, so callers (`Start-SAMkvRemux`, `Start-SARemuxMP4`) treated failures as successes — deleting the original file and continuing with a corrupt partial output. The import then failed on the truncated file (e.g. Radarr rejecting it as "Sample") with no indication of the real cause.
- **Generic email on video processing failure**: When video processing failed, the email showed "Phase: Processing" / "Error: An error occurred" because the result objects never populated `Error` or `FailedFile`. These properties are now set on all failure paths (MKV analysis, subtitle stripping, MP4 remux) and propagated through `Invoke-SAVideoProcessing`, so the email shows the actual failure (e.g. "Remux failed during subtitle stripping") with context-aware troubleshooting suggestions.

## [2.5.3] - 2026-04-08

### Fixes

- **Misleading "Imported 1 file" note**: When Sonarr/Radarr `ManualImport` silently failed (e.g. an existing episode file was locked by Plex/Kodi/Emby and couldn't be deleted to make room for an upgrade), the email Notes section emitted "Imported 1 file" alongside the correct "Imported 0 files" main result. `ImportedFiles` is now populated only after history verification confirms the import, so the email Notes reflect what actually happened.
- **Verbose surfacing of silent ManualImport failures**: `Wait-SAImporterCommand` now logs `exception`, `message`, and `completionMessage` from the `*arr` command response on terminal states. Silent failures (where the command completes without throwing but no files actually move) are now visible in the Stagearr verbose log without having to dig through `sonarr.txt`.
- **Defensive `Get-SAImportableFiles` array shape**: Returns `, $importable` so a single-element result preserves array shape across the function boundary instead of being unwrapped to a scalar.

## [2.5.2] - 2026-03-30

### Fixes

- **Sample file detection**: Files named `Sample.mkv` at the release root are now excluded from staging. Previously only `\Sample\` subdirectories and `.sample.` mid-filename patterns were detected.
- **Email terminology**: Movie downloads now correctly show "video/videos" instead of "episodes" in the email Files row. "Episodes" is now only used for TV content (Sonarr/Medusa).

## [2.5.1] - 2026-03-30

### What's New

#### TBA Episode Title Handling
- When Sonarr rejects an import because the episode title is "TBA" (common for recently-aired shows), Stagearr now automatically refreshes the series metadata and retries the import
- If the title is still TBA after refresh, a clear hint is shown: "Sonarr auto-accepts TBA titles after 48 hours. Use -Rerun to retry."

#### Improved Import Rejection Messages
- All import rejection messages in emails and logs now show which importer (Sonarr/Radarr) produced the rejection
- 10 new rejection categories with user-friendly names: Episode title TBA, Not enough disk space, Unverified scene mapping, No audio tracks, Full season file, Partial season pack, Missing absolute episode number, Unexpected episode, Existing file has more episodes
- Actionable hints for all rejection types (disk space, scene mapping, corrupt files, etc.)

#### Before/After

**Email notes before:**
`1 file skipped (Episode has a TBA title and...)`

**Email notes after:**
`Sonarr: 1 file skipped (Episode title TBA)`

## [2.5.0] - 2026-03-29

### What's New

#### Bug Fix: Non-content RAR filtering

Fixed an issue where proof, sample, or NFO RAR archives in a download folder would incorrectly trigger RAR extraction mode, causing the actual video file to be ignored entirely.

**Example:** A download containing `movie.mkv` + `group-proof.rar` (1.1 MB proof image) would extract the proof RAR, find no video files, and fail -- instead of processing the MKV.

#### Changes

- Added `Test-SANonContentRar` function to detect proof/sample/nfo archives by filename pattern
- RAR detection now filters out non-content archives before deciding whether to enter RAR mode
- Defense-in-depth filtering in RAR file selection during staging
- Verbose logging when non-content RARs are skipped

## [2.4.2] - 2026-03-22

### Bug Fixes

- **fix(http):** Coerce byte[] response content to string for PS Core compatibility -- Sonarr DELETE responses returned empty body as byte[], causing blocklist success to be swallowed and retries to fail with 404
- **fix(email):** Populate failure details (phase, error, path) for dangerous file detections -- "What Happened" card now shows "Security" phase with actual file names instead of generic defaults

### Features

- **feat(email):** Add "Blocked" subject prefix for dangerous file detections -- email subject now reads "Blocked: TV: ..." instead of "Failed: TV: ...", with "BLOCKED" status badge
- **feat(email):** Add security-specific troubleshooting suggestions -- "What to Check" card now shows malware-specific guidance (blocklist confirmation, report to indexer) instead of generic suggestions

## [2.4.1] - 2026-03-22

### Bug Fixes

#### Orphan recovery no longer crashes on temp files
Atomic write temp files (`.tmp.<PID>.<hash>.json`) in the `running/` queue directory were being picked up by orphan recovery, causing warnings on every worker start. They are now filtered out and cleaned up automatically.

#### Cross-server `-Rerun` with `paths.downloadRoot`
New `paths.downloadRoot` config setting enables `-Rerun` on multi-server setups sharing a queue folder. Each server sets its own download root path; Stagearr translates stored paths when re-running jobs from another server.

```toml
[paths]
downloadRoot = "D:/TEMP/Torrent/Downloads"
```

#### Download path validation before re-run
`-Rerun` now checks if the download path still exists before dispatching. Shows a clear error if source files have been removed after import.

#### Mailozaurr v1.x compatibility
Email sending no longer crashes when Mailozaurr v1.x is installed. Inline poster images (which require v2.x) are gracefully skipped with a verbose log message. Plain email sending works on both versions.

#### ManualImport scan now passes seriesId/movieId
When re-running completed jobs, the ManualImport scan now includes the series/movie ID from the history lookup. This prevents "Unknown Series" / "Unknown Movie" rejections when Sonarr/Radarr can't identify the content from the filename alone. History data is also cached for the enrichment pipeline as a fallback.

#### Files Changed
- `Public/Queue.ps1` -- Temp file filter in orphan recovery; `downloadRoot` in job input
- `Public/Rerun.ps1` -- Path translation + validation
- `Public/Notification.ps1` -- Mailozaurr version check
- `Public/JobProcessor.ps1` -- Cache media ID from history, wrap history in queue structure
- `Public/Import.ps1` -- Pass media ID to importers
- `Public/ImportArr.ps1` -- Add `MediaId` param to scan functions, append to URL
- `Private/Config.ps1` -- `downloadRoot` default
- `config-sample.toml` -- `downloadRoot` setting
- `Stagearr.ps1` -- Pass `downloadRoot` through to job params
- `Tests/OrphanRecovery.Tests.ps1` -- New: 3 tests
- `Tests/Rerun.Tests.ps1` -- 3 new tests

## [2.4.0] - 2026-03-22

### What's New

#### Interactive Job Re-runner (-Rerun)

New `-Rerun` flag to interactively re-run recent completed or failed jobs without needing to remember the original download path and label.

```powershell
## Show last 10 completed/failed jobs and pick one to re-run
.\Stagearr.ps1 -Rerun

## Show last 20 jobs
.\Stagearr.ps1 -Rerun -RerunLimit 20
```

Displays a numbered table with state (color-coded), date, label, and name. Pick a number, confirm, and it re-runs with `-Force -Wait` so you see full console output.

#### Files Changed
- `Public/Rerun.ps1` -- New: `Get-SARerunJobList`, `Invoke-SARerun`
- `Stagearr.ps1` -- Added `-Rerun` and `-RerunLimit` parameter set
- `Stagearr.Core.psm1` / `Stagearr.Core.psd1` -- Registered new module
- `Tests/Rerun.Tests.ps1` -- New: 4 tests for job listing and edge cases

## [2.3.0] - 2026-03-21

### What's New

#### Security: Dangerous File Detection & Blocklisting

Stagearr now detects downloads containing only executable/script files (`.exe`, `.msi`, `.bat`, `.scr`, `.lnk`, etc.) disguised as TV/Movie releases -- a pattern seen with fake torrents uploaded to indexers using legitimate scene group names.

When detected:
- **Blocklists** the release in Sonarr/Radarr (prevents re-grab)
- **Removes** the download from qBittorrent
- **Fails** the job with a clear security error in the log and email notification

This check only applies to TV/Movie labels. Passthrough jobs are unaffected and continue to handle any file type.

#### Files Changed
- `Private/Constants.ps1` -- Added `DangerousExtensions` list
- `Private/SafetyCheck.ps1` -- New: `Test-SADangerousDownload`, `Remove-SAArrQueueItem`
- `Stagearr.Core.psm1` -- Registered new module
- `Public/JobProcessor.ps1` -- Integrated safety check into TV/Movie processing

## [2.2.0] - 2026-03-20

### Stagearr v2.2.0

ZIP-based auto-update system — replaces git pull with release asset downloads.

#### New Features

- **ZIP-based auto-update** — Updates now download release ZIPs from GitHub instead of requiring Git. Works for all users regardless of install method.
- **SHA256 checksum verification** — Downloaded updates are verified against checksums before applying.
- **GitHub Actions release workflow** — Release ZIPs and checksums are automatically built and attached when a release is published.

#### Internal

- Removed `Invoke-SAGitPull` — replaced by `Invoke-SAZipUpdate` and `Invoke-SADownloadFile`
- Extended `Get-SALatestRelease` to scan release assets for ZIP and checksum URLs
- Added zip-slip path validation using existing `Assert-SAPathUnderRoot`
- Added `UpdateAssetPattern` and `UpdateChecksumFile` constants

## [2.1.5] - 2026-03-19

### Fix: Radarr ManualImport downloadId placement

**Bug:** Post-import verification reported "Imported 0 files" as a warning even when Radarr successfully imported the file. This caused false warning emails.

**Root cause:** Radarr's `ManualImportFile` expects `downloadId` per-file, but `ManualImportCommand` has no such property at command level. Our code sent it at command level where it was silently ignored during JSON deserialization. Radarr's fallback `FindDownloadId()` fails for movies with multiple grab events (upgrades), leaving history records without `downloadId` -- making our verification unable to confirm the import.

**Fix:** Send `downloadId` per-file for both Radarr and Sonarr, matching the actual API contract confirmed from Radarr/Sonarr source code. Also generalized NRE recovery to cover both apps.

#### Changes
- `fix(import)`: Send downloadId per-file for Radarr ManualImport
- `test`: Radarr downloadId placement test + Radarr NRE recovery test

## [2.1.4] - 2026-03-18

### Bug Fixes

- **Import:** Surface partial Arr imports in email notifications -- when Sonarr/Radarr silently skips files (e.g., file in use), the email now reports which files were not imported with a warning
- **Email:** Suppress "Up to Date" card when there is nothing actionable to report

### Tests

- Added tests for partial Arr import verification
- Updated email update section test for new behavior

## [2.1.3] - 2026-03-17

#### Bug Fix

- **Import:** Recover from Sonarr NullReferenceException when import actually succeeded. Sonarr's tracked download path can throw NRE after the file is already imported; Stagearr now verifies via history API before reporting failure.

## [2.1.2] - 2026-03-16

### Bug Fixes

- **Radarr import**: Fix NullReferenceException caused by sending `downloadId` per-file instead of on the command body. Radarr and Sonarr have different API contracts -- downloadId is now placed correctly for each app.
- **PS5 email timeout**: Add TLS 1.2 enforcement in the `Send-MailMessage` fallback job, fixing SMTP handshake hangs on PowerShell 5.1 when Mailozaurr is not installed.
- **Auto-update default**: Change default `updates.mode` from `off` to `auto` so auto-update works out of the box.
- **Update failure handling**: When `git pull` fails (e.g., diverged history), fall back to notify mode instead of reporting an error. Email shows amber "Update Available" card.
- **Email timeout constant**: Use `EmailSendTimeoutSeconds` from constants instead of hardcoded value.

### Improvements

- **Tool logging**: Log Mailozaurr module availability (version or "not installed") alongside other external tools in both console and log file output.
- Gitignore config backup files (`config.toml.backup-*`)

## [2.0.7] - 2026-03-16

### What's New

#### Features
- **Upload exclude list** - Skip subtitle uploads for specific shows/movies by IMDB ID or title (`uploadExclude` config setting). Useful for shows with bad embedded subtitles
- **Import verification** - Verify actual import count from *arr history after ManualImport completes, detecting silently skipped files

#### Fixes
- **OpenSubtitles rate limiting** - Add 250ms delay between API calls (search and upload eligibility checks) to prevent 429 errors on season packs
- **Redundant log output** - Demote duplicate "No subtitles found" message to verbose (the batch-aware `!: [n/N] Language not available` line remains at info)
- **Import downloadId** - Send downloadId per-file in ManualImport command for reliable queue matching

#### Documentation
- Added subtitle upload documentation to wiki (guards, exclude list, diagnostic mode)
- Added upload functions to FUNCTION-REFERENCE.md
- Added Sonarr/Radarr prerequisite setup instructions to wiki
- Added update notification card to landing page email showcase

## [2.0.6] - 2026-03-13

#### What's New
- **Log header: version and update status** - The file log header now includes the running Stagearr version and the result of the update check (up to date / update available / auto-updated). Previously, update check results were only visible in console and email.

## [2.0.5] - 2026-03-13

#### Bug Fix
- **Fix PS5 parse error in Update.ps1** — Em dash characters (`—`) inside double-quoted strings caused PowerShell 5.1 to fail parsing the file. PS5 reads UTF-8 files without BOM using Windows-1252, where the em dash byte `0x94` maps to a smart double quote `"`, which PS5 treats as a string terminator. Replaced with ASCII dashes.

## [2.0.4] - 2026-03-13

#### What's New
- **Email: up-to-date confirmation** — The email notification now shows a gray card when the update check ran but no update is available, giving visual confirmation the check executed successfully.

#### Details
- Three update card states in email: green (updated), amber (update available), gray (up to date)

## [2.0.3] - 2026-03-13

### What's New

#### Auto-Update Support
Stagearr can now check for new releases automatically and optionally self-update via `git pull`.

```toml
[updates]
mode = "notify"         # "auto", "notify", or "off"
checkIntervalHours = 24
```

- **notify** — Shows update available in email and console
- **auto** — Automatically pulls updates before processing
- **off** — Disables update checking (default)

Update notifications appear as a dedicated section in the email with a colored left bar (green for applied, amber for available) and a link to the release notes.

#### OpenSubtitles Upload Guards
- Upload guard system prevents uploading unsuitable subtitles (generic filenames, wrong label types)
- Diagnostic mode (`uploadDiagnosticMode = true`) logs what would be uploaded without actually uploading
- Upload guard warnings now written to file log instead of console only

#### Queue-Based Scan Enrichment
- ManualImport scan results are now enriched with data from the *arr download queue
- Early queue lookup improves OMDb metadata resolution accuracy
- History API fallback when queue returns no records
- Fixes for episode number parsing, nested arrays, and PSCustomObject property assignment

#### Landing Page
- New GitHub Pages landing page with pipeline visualization, email showcase, and integrations overview

### Bug Fixes
- Fix manifest path resolution in email footer version lookup
- Fix queue record client-side filtering by downloadId
- Inline SVG icons and add scroll indicator to hero section

### Housekeeping
- Auto-deploy site to gh-pages on push
- Reorganized docs/plans directory structure
- Version comment in Stagearr.ps1 synced with module manifest

## [2.0.2] - 2026-03-07

### What's Changed

#### Unified metadata flow
- **Fixed**: Poster corruption in email notifications — posters now always come from OMDb (~25KB, reliable) instead of external CDNs that could truncate on slow connections
- **Improved**: Single OMDb API call early in pipeline, cached for both subtitle upload (IMDB ID) and email enrichment — eliminates duplicate API calls
- **Improved**: Email metadata merges *arr ratings/genre/plot with OMDb poster for best of both worlds
- **Removed**: Dead `poster.size` config option (`notifications.email.metadata.poster.size`) — OMDb poster is used as-is
- **Removed**: Local *arr poster download code (was unreliable due to ManualImport API not returning images for Sonarr)
- **Cleaned up**: Removed unused functions (`Get-SAArrPosterData`, `Get-SAArrMetadataFromScan`, `Get-SAEmailMetadataSource`) — net reduction of ~450 lines

## [2.0.1] - 2026-03-07

### What's New

- **Fix `-Wait` race condition** — Jobs are no longer stolen by the background worker when using `-Wait`. Job creation is deferred until the lock is acquired.
- **Fix `-Verbose` flag** — Console output now works correctly with `-Verbose`, including proper propagation through the output system.
- **Cross-platform unicode safety** — Unicode literals replaced with `[char]` codes to avoid encoding issues across PowerShell hosts.
- **Version now read from module manifest** — No more hardcoded version strings in the entrypoint.

## [2.0.0] - 2026-03-06

### Stagearr-ps v2.0.0

Complete rewrite of [TorrentScript](https://github.com/Rouzax/TorrentScript) — rebuilt from the ground up with a modular architecture and many new features.

#### Highlights

- **Modular PowerShell module** — Clean separation of public API and private helpers with strict dependency ordering
- **Event-based output system** — Business logic emits structured events; console, file log, and email renderers handle presentation independently
- **Persistent job queue** — File-backed JSON queue with global locking, survives reboots and crashes
- **RAR extraction** — Automatic archive detection and extraction via WinRAR
- **Video processing** — MP4→MKV remux and subtitle track stripping via MKVToolNix
- **Subtitle pipeline** — Extract from MKV, download from OpenSubtitles API, clean with SubtitleEdit, with language-aware deduplication
- **Media server import** — Radarr, Sonarr, and Medusa integration via ManualImport API with scan → execute → poll workflow
- **Email notifications** — Dark-themed HTML emails with success/warning/failed/passthrough states, configurable subject templates, and metadata enrichment (posters, IMDb/RT/Metacritic ratings via OMDb)
- **Interactive setup wizard** — Guided configuration with validation
- **Config sync** — Detect missing/extra settings when upgrading
- **Label routing** — Automatic content-type detection with passthrough mode for unknown labels
- **Security** — Path traversal prevention, zip-slip protection, safe atomic operations

#### Requirements

- PowerShell 5.1+ or 7.x (Windows)
- [WinRAR](https://www.win-rar.com/), [MKVToolNix](https://mkvtoolnix.download/) (required)
- [SubtitleEdit](https://github.com/SubtitleEdit/subtitleedit), [Mailozaurr](https://github.com/EvotecIT/Mailozaurr) (optional)

#### Getting Started

See the [README](https://github.com/Rouzax/Stagearr-ps#-installation) for installation and the [Wiki](https://github.com/Rouzax/Stagearr-ps/wiki) for full documentation.

