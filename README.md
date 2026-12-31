<div align="center">
  <img src="docs/assets/app-icon.png" width="112" height="112" alt="PrismTV Icon" />
  <h1>PrismTV</h1>
  <p><b>A native macOS IPTV player built with SwiftUI, Liquid Glass, and real-time Metal 4K neural upscaling.</b></p>

  <p>
    <img src="https://img.shields.io/badge/macOS-26.0%2B-000000?logo=apple&logoColor=white" alt="macOS 26+" />
    <img src="https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white" alt="Swift 6.2+" />
    <img src="https://img.shields.io/badge/Apple_Silicon-arm64-2B2B2B?logo=apple&logoColor=white" alt="Apple Silicon" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-blue.svg" alt="License: GPL-3.0" /></a>
  </p>
</div>

> [!IMPORTANT]
> **Disclaimer:** PrismTV is strictly a client media player. **It does not provide, host, sell, bundle, or distribute any channels, playlists, streams, EPG data, or subscriptions.** You must supply your own legally authorized Stalker/Ministra, Xtream Codes, or M3U/XMLTV sources.

## Highlights

### Real-Time Metal 4K Neural Upscaling
- **Fused `FSRCNNX 2×` (`8-0-4-1`) compute pipeline:** 6 dual-output fused convolution pairs + `subConv1` (7 dispatches vs 13) with 2×2-per-thread `fsrcnnxFinalize` and exact border clamping — zero RGB round-trip.
- **2-pass hardware-bilinear Chroma-from-Luma (`CfL`):** Local 3×3 least-squares regression guided by the reconstructed high-res neural Y plane, strictly clamped to 2×2 chroma neighborhood bounds to eliminate false-color bleed and overshoot.
- **AMD FidelityFX `RCAS` + edge-preserving anti-banding:** Halo-free sharpening and interleaved-gradient dither with zero-latency live slider tuning.
- **EWA Lanczos Sharp & 4K display cap:** Maps `1080p` cleanly to `3840×2160` (`2×` exact) on 5K+ displays, keeping `1080p→4K` under **6.5 ms** median back-to-back on Apple M4 GPU (`7.4–8.7 ms` paced live with `CfL` + `RCAS` + deband).
- **Direct scanout default & live 60fps Split A/B:** `Neural Pro` ships with `Vibrancy: 0%` so WindowServer direct scanout stays enabled with zero brightness/contrast shift across the Split A/B compare wipe (`Shift+U`).

### Universal IPTV Protocols (`StalkerKit`)
- **Stalker / Ministra:** Automatic endpoint discovery (`/portal.php`, `/server/load.php`, `/stalker_portal/server/load.php`), full vs token-free detection, MAC normalization & Infomir `00:1A:79` validation, StbEmu deterministic identity derivation, `status == 2` `do_auth` login/password flow, watchdog keep-alive, and safe redirect credential handling.
- **Xtream Codes & M3U / XMLTV:** Full live TV, movies (VOD), series, catch-up archives, and bulk/short EPG parsing with gzip support.
- **Resilient live playback:** Strict server pinning (no silent channel hopping or server switching), adaptive per-channel/server live buffer cushion, multi-mirror failover, on-demand `create_link` resolution, and background episode link availability checks.

### Native macOS 26/27 Liquid Glass Experience (`PrismTV`)
- **Cinema & Theatre HUD:** Edge-to-edge fullscreen (double-click or `F`), floating `GlassEffectContainer` controls, non-overlapping subtitle safe-zone lifting, Stats for Nerds with accurate `VideoToolbox` HW/SW decoder reporting, and live Upscaler Studio.
- **Pinned 2D TV Guide & Multi-View Pro:** Timeline grid with kickoff alerts, catch-up archive browser, and 2–4 tile Multi-View with `MultiViewTilePolicy` (hardware decode, zero per-tile upscaling, zero DVR spool, gated post-filters).
- **Floating PiP & Dock:** Borderless Picture-in-Picture, movable/resizable mini-player dock, menu bar tuner, and channel family grouping.
- **Subtitles & Accessibility:** Subtitle Studio styling, zero-key online subtitles, Vision OCR, on-device AI subtitle translation (macOS 26.4+), and game controller navigation.
- **macOS Integration & Privacy:** Spotlight indexing, `prismtv://` deep links, AppIntents/Shortcuts, security-scoped bookmarks for local files/sync folders, viewer profiles, parental lock, AES-256-GCM `.prismtv` backups, `PrivacyInfo.xcprivacy`, and zero telemetry.

## Architecture

```text
PrismTV/
├── Sources/
│   ├── StalkerKit/         # Stalker/MAG, Xtream, M3U/XMLTV clients, EPG, backups, bookmarks
│   ├── PrismTVCore/        # Engine helpers, PrismRCAS.metal, subtitles, MultiViewTilePolicy
│   └── PrismTV/            # macOS 26+ SwiftUI Liquid Glass app, HUD, Multi-View, Settings
├── Packages/
│   └── AetherEngine/       # Vendored LGPL-3.0 playback engine + documented Metal patches
├── Scripts/                # build_ci_kernels.sh, generate_fsrcnnx_shader.py, packaging, mock server
├── Tests/
│   ├── StalkerKitTests/    # 97 protocol, resolver, EPG, buffer, and bookmark tests
│   └── PrismTVTests/       # 17 core, shader, CfL, Multi-View, and M4 GPU benchmark tests
├── docs/assets/            # README icon and preview media
└── .github/                # CI workflow, issue/PR templates
```

## Requirements

- **OS:** macOS 26.0 or newer (Apple Silicon `arm64` recommended; `1080p→4K` neural upscaling tuned for Apple Silicon GPUs)
- **Toolchain:** Xcode 26/27 or Swift 6.2+ Command Line Tools

## Download

### Option 1: Homebrew Cask (Recommended)

```bash
brew install --cask jithendranara/tap/prismtv
```

Upgrade later with `brew upgrade --cask jithendranara/tap/prismtv`.

### Option 2: Direct DMG Download

Download the latest Apple Silicon `.dmg` and checksum from [GitHub Releases](https://github.com/JithendraNara/PrismTV/releases/latest):

```bash
# Verify checksum
shasum -a 256 -c PrismTV-<version>-arm64.dmg.sha256
```

Drag **PrismTV.app** into **Applications**. Because community releases are ad-hoc signed (no Apple Developer ID notarization yet), if macOS warns that the app cannot be opened or is damaged, clear the quarantine attribute once:

```bash
xattr -dr com.apple.quarantine /Applications/PrismTV.app
```

## Building from Source

```bash
git clone https://github.com/JithendraNara/PrismTV.git
cd PrismTV

# Run unit tests (and Metal GPU benchmark on Apple Silicon)
swift test

# Package standalone signed .app bundle (ad-hoc signed locally)
./Scripts/package_app.sh release
open build/PrismTV.app

# Optional: create compressed arm64 DMG
./Scripts/package_dmg.sh --skip-build

# Fast debug iteration
./Scripts/run_app.sh
```

> Regenerating Metal shaders:
> - `python3 Scripts/generate_fsrcnnx_shader.py` rebuilds `FSRCNNXShaderSource.swift` (verifies upstream SHA-256).
> - `./Scripts/build_ci_kernels.sh` rebuilds `PrismRCAS.metallib` via stdin so no local file paths are embedded.

## Local Testing with Mock Stalker Server

Test Live TV, EPG, Movies, Series, and Radio without any external provider using synthetic FFmpeg streams:

```bash
python3 Scripts/mock_stalker_server.py --port 18089
```

In PrismTV, click **Add IPTV Source** and enter:
- **Portal URL:** `http://127.0.0.1:18089/c/`
- **MAC Address:** `00:1A:79:12:34:56`

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `Space` | Play / Pause |
| `T` | Toggle Theatre Mode |
| `F` / Double-Click | Toggle Full Screen |
| `U` | Open Upscaler Studio |
| `Shift+U` | Toggle Live 60fps Split A/B Compare |
| `I` | Toggle Stats for Nerds |
| `G` | Toggle Channel Zapper |
| `P` | Toggle Floating Picture-in-Picture |
| `A` | Cycle / Open Audio Tracks |
| `S` / `Shift+S` / `Option+S` | Subtitles & AI Translate |
| `[` / `]` | Previous / Next Channel |
| `Cmd+K` | Global Search |
| `Cmd+N` | Add IPTV Source |
| `Cmd+R` | Refresh Catalog |
| `Cmd+L` | Jump to Live Edge |
| `Cmd+.` | Stop Playback |

## Contributing & Security

- See [CONTRIBUTING.md](CONTRIBUTING.md) for code conventions, fixture privacy rules, and PR guidelines.
- See [SECURITY.md](SECURITY.md) for our privacy model and vulnerability reporting instructions.
- See [CHANGELOG.md](CHANGELOG.md) for notable changes.

## License & Acknowledgments

PrismTV is licensed under the **[GNU General Public License v3.0](LICENSE)**.

Third-party open-source components and attribution (including vendored **AetherEngine** LGPL-3.0, **FFmpegBuild** / **LibDovi**, **FSRCNNX** weights, and **AMD FidelityFX RCAS**) are documented in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and [Packages/AetherEngine/PRISMTV_PATCHES.md](Packages/AetherEngine/PRISMTV_PATCHES.md).
