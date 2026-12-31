# Changelog

All notable user-facing changes to PrismTV.

## Unreleased

## [1.0.5] - 2026-12-31

### Fixed
- Restored fullscreen HUD interaction by moving `CinemaPlayerView` into an overlay over a hit-test-disabled `NavigationSplitView` while in Theatre/Fullscreen mode and returning `nil` from `EnhancedVideoContainerView.hitTest(_:)`.
- Kept HUD controls visible while tracking native `NSMenu` popups (`More`, `Audio`, `Subtitles`) and hovering the center hero transport cluster, which now renders inside `hudOverlay`.
- Raised native fullscreen `topBarTopInset` from `18` to `42` pt (`CinemaStageSafeLayout`) to clear macOS's auto-revealed fullscreen menu bar/titlebar zone.
- Deduplicated floating player overlays (`Stats for Nerds`, `Upscaler Studio`, `Broadcast Tuning`, `Subtitle Studio`) by gating on `ownsVideoSurface` (or radio), mounted `topNotificationStack` only when a toast/OSD is active, moved `SkipIntroOverlayPill` into a tight bottom-trailing stage overlay, and updated the Upscale Studio deck tooltip to match keyboard shortcuts (`U` cycles mode, `Shift+U` A/B).

## [1.0.4] - 2026-12-31

### Added
- **Open in External Player** menu (`IINA`, `VLC`, `Infuse` auto-detected, plus **Copy Stream URL**) that pauses PrismTV first to avoid single-connection conflicts.
- Perceptual quadratic volume curve (`PlayerVolumeCurve`) with persistent volume and mute state across app launches.
- Isolated **Skip Intro / Skip Recap** Liquid Glass pill driven by chapter markers on movies and series episodes, plus automatic marking of the outgoing episode as watched when advancing early to the next episode.
- **Channel Surfing (Up / Down)** preference (`Channel Up/Down` rocker vs `List Order`).

## [1.0.3] - 2026-12-31

### Added
- Center Liquid Glass hero transport cluster (skip back/forward or prev/next channel flanking a large Play/Pause control) on regular and cinema-sized player stages.
- Isolated 1 Hz smoothed `StreamInfoChipRow` (resolution, FPS, codec, HDR, EMA-smoothed bitrate, and `4K+` badge) rendered above the floating control bar without re-rendering open menus.
- In-player quick-switch **Quality Variant** pill for channels with multiple feeds (e.g. `4K`, `FHD`, `HD`).
- Collapsible muted **EPG Guide Live Preview** pane (`Preview` toggle in TV Guide) using a secondary `AetherEngine` instance that automatically suspends while the main player or Multi-View is active.
- `PlayerMediaSwapper` 300ms cooldown guard across channel zaps, recall, quality switches, and episode navigation, paired with macOS VoiceOver swap announcements.

### Changed
- Live DVR timeshift scrubber uses calm whole-minute formatting past 60s, a 3s live-edge tolerance, and optimistic thumb placement while seeking to eliminate snap-back jitter.

## [1.0.2] - 2026-12-31

### Fixed
- Resolved a startup crash (`SIGTRAP` in `NSBundle.module`) on CI-built macOS `.app` bundles when loading `PrismRCAS.metallib` by supporting both flat and nested `Contents/Resources/` SwiftPM bundle layouts (`PrismRCASFilter.resolveMetallibURL`).

### Added
- macOS display sleep prevention (`kIOPMAssertPreventUserIdleDisplaySleep`) across primary and Multi-View playback, automatically released on pause, stop, or termination.
- Automatic credential scrubbing via `EngineLog.registerSecret(_:)` for URL userinfo, short/long Xtream path credentials, and sensitive HTTP headers (`Authorization`, `Cookie`, `Token`).
- New **Engine & Dynamic Range** settings: Untagged Video Color (`Standard` / `HDR10` / `HLG` for washed-out untagged HDR sports feeds), Dolby Vision mode (`Automatic` / `Profile 7 → HDR10 Base Layer` / `Base Layer Only`), Audio Output Bridge (`Surround Compatible` / `Lossless`), Stream Probe Depth (`Automatic` / `Fast` / `Deep`), and VOD Forward Buffer segments.
- Explicit track carry-over (`TrackCarryOver`) preserving selected audio, subtitle (including forced flag), and explicit Off across mid-stream live retunes, server hops, and series episode transitions.
- Launch-time cleanup of orphaned `aether-*` temporary cache directories (`AetherAbandonedCaches`) and deferred CoreSpotlight reindexing during active playback.

### Changed
- Live TV playback resilience and fast-zap upgrades: `maxConcurrentSourceRequests = 1` and `liveStartupGraceSeconds = 1.0` on live HLS, default `nativeRemoteHLS = false` on live TV (automatic fallback still promotes when ingest refuses), `.fastZap` join across normal and HD/60p/4K channels (`< 11s` cushion), rolling checkpoint-based startup watchdog, unrequested live-pause auto-resume, verified in-place `retryLiveSourceRecovery()` with a 60s budget and playhead-progress check, `prepareForItemReplacement()` flicker-free swaps, audio-dropped watchdog, `liveResumeClamped` OSD alerts, and disk cache caps (`512 MiB` VOD / `2 GiB` live DVR).

## [1.0.1] - 2026-12-30

### Added
- Homebrew Cask installation via `brew install --cask jithendranara/tap/prismtv`.

### Fixed
- Compiled `PrismRCAS.metallib` with `-mmacosx-version-min=26.0` so the RCAS CoreImage kernel loads on macOS 26.x as well as macOS 27.
- Live TV channel list builds rows lazily again (cutting idle memory on 8.4k-channel catalogs from ~957 MB to ~571 MB and realized rows 10× while keeping single-click jump-to-playing accurate).
- Release builds compile again on Swift 6.3 (`macos-26`): the per-frame upscale benchmark no longer captures key paths across actor isolation, and CI now runs a non-publishing release build + DMG packaging gate with checksum verification (#1).

### Changed
- CI now runs the full test suite including Metal `FSRCNNX`/`CfL` correctness checks on `actions/checkout@v7`, and GitHub Release notes are generated directly from `CHANGELOG.md`.

## [1.0.0] - 2026-12-20

### Fixed
- Improved Xcode/CLT portability (`swift-tools-version: 6.2`, no hardcoded testing plugin path, dynamic macOS 26 SDK fallback, multi-platform `StalkerKit`/`PrismTVCore` declarations) and thinned embedded frameworks to host architecture (`arm64`) on Apple Silicon builds.
- Added `PrivacyInfo.xcprivacy`, `NSLocalNetworkUsageDescription`, `NSPrincipalClass`, `CFBundleSupportedPlatforms`, `.prismtv` backup UTType/document declarations, and `waitsForConnectivity = true` for reliable LAN IPTV portals.
- Disabled `layerUsesCoreImageFilters` when video filters are bypassed to restore out-of-process WindowServer compositing/direct scanout, removed ANSI keyCode collisions for frame-step shortcuts on non-US keyboards, and paired `NSCursor.setHiddenUntilMouseMoves(false)` cleanly with cursor hiding.
- Live channels stay strictly pinned to the selected server during buffering and reconnects instead of silently hopping via pre-flight probes or backup URLs.
- Series episodes and movies no longer fail with "Origin answered HTTP 404" when the provider link already contains escaped characters (`%20`) next to brackets or spaces; links are no longer double-encoded.
- Series episodes on hybrid Stalker/Ministra portals now look up playable files under `type=vod` when `type=series` returns nothing.
- Episode and movie playback now keeps every returned file (signed and direct) as backups and fails over automatically on HTTP 404 instead of stopping at the first dead link.
- VOD/episode HTTP 404 errors now explain the title is unavailable on the provider and offer a one-click Next Episode button.
- The scrubber shows `--:--` instead of `-00:01` before a title's duration is known, and frame-step buttons hide until a frame has loaded.
- Subtitle background pill now hugs the text instead of stretching across 78% of the screen.
- Subtitles now sit at the bottom of the picture and move up only when the control bar is open; the video never moves or resizes when the bar appears.
- Native HLS (AVPlayer) subtitles are now drawn by PrismTV's own subtitle overlay, so they follow Subtitle Studio styling, AI translation, and control-bar lift.
- The floating control bar is slimmer and sits lower, clearing burned-in letterbox captions on 2.39:1 films.
- Subtitle menu icon now highlights when subtitles or AI translation are active.
- Liquid Glass HUD popovers and OSD bars no longer stretch into empty full-width or full-height boxes on macOS 26.
- Double-click toggles true edge-to-edge video fullscreen instead of zooming the macOS Space.
- Live streams auto-reconnect on token expiry and demuxer drops (`Operation not permitted (-1)`) instead of showing an error.
- Channel list and Movies grid scrolling no longer stutters on large catalogs.
- Multi-View, Live TV, and TV Guide toolbars adapt to window width without clipping.

### Added
- Native Metal `FSRCNNX 2×` neural upscaling (6 fused dual-output conv pairs + 2×2-per-thread finalize, 2-pass hardware-bilinear `CfL` neural chroma with 2×2 anti-ringing clamp, AMD FidelityFX `RCAS`, anti-banding deband, 4K display cap on 5K+ displays, direct-scanout `0%` Vibrancy default, and accurate `VideoToolbox` HW/SW decoder reporting).
- Security-scoped bookmarks for auto-sync folders and local M3U playlists, plus `MultiViewTilePolicy` (hardware decode, zero per-tile upscaling/DVR spool, gated post-filters, and `HW · X/Y` Multi-View badge).
- Live TV now manages buffer cushion automatically per channel and server (adapting up on stalls/reconnects and relaxing after sustained smooth playback) instead of requiring manual 3s/8s/14s presets.
- Series episode lists now check each episode's link in the background and mark dead ones (HTTP 404/410 on every link) as Unavailable, with a Check Links button for a manual re-check; Next/Previous Episode and Resume skip known-dead episodes. Automatic checks pause while something is playing so single-connection accounts never drop the active stream.
- On-device AI subtitle translation, Subtitle Studio appearance controls, and game controller support.
- Spotlight and `prismtv://` deep links, AirPlay and external display output, My List, VOD filters, and per-channel picture calibration.
- Real-time Metal live upscaling with split-wipe compare, anti-buffer cushion, and multi-server failover.
- Pinned 2D TV Guide with kickoff alerts, Multi-View Pro, catch-up archive browser, and Cmd+K search.
- Floating PiP, movable/resizable mini-player dock, menu bar tuner, channel family grouping, and held-frame zapping.
- Stream health scanner, bouquets, viewer profiles, parental lock, encrypted backups, and zero-key online subtitles.
- Xtream Codes and M3U/XMLTV providers alongside Stalker/MAG portals.

### Changed
- Automatic switching to a different channel during buffering is disabled; PrismTV stays on the channel you picked.
- UI modernized for macOS 26/27 Liquid Glass and Swift 6.4.
