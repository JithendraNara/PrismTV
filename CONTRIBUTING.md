# Contributing to PrismTV

Thank you for helping improve PrismTV.

## Privacy & Fixture Rules
- **Never** commit or paste real IPTV portal URLs, resolved origin hostnames, MAG MAC addresses, usernames, passwords, session tokens, TMDB API keys, or exported `.prismtv` backups into issues, PRs, screenshots, or tests.
- Use reserved dummy domains (`*.test`, `*.example`, `*.local`) and dummy MACs (`00:1A:79:12:34:56`, `00:1A:79:AA:BB:CC`) in tests and bug reports.

## Project Layout
- `Sources/StalkerKit` — Stalker/Ministra, Xtream Codes, M3U/XMLTV clients, stream resolution, EPG, adaptive live buffer, backups, and security-scoped bookmarks.
- `Sources/PrismTVCore` — Player coordination, `PrismRCAS.metal` CoreImage kernel, subtitle formatting/translation/placement, Multi-View GPU policy, telemetry, display/gamepad helpers.
- `Sources/PrismTV` — Native macOS 26+ SwiftUI Liquid Glass application, player HUD, Upscaler Studio, TV Guide, Multi-View, Settings, AppIntents, Spotlight.
- `Packages/AetherEngine` — Vendored LGPL-3.0 playback engine with documented local patches in [Packages/AetherEngine/PRISMTV_PATCHES.md](Packages/AetherEngine/PRISMTV_PATCHES.md).
- `Scripts` — Build, packaging, shader generation, kernel compilation, and local mock Stalker server scripts.
- `Tests` — `StalkerKitTests` and `PrismTVTests` (Swift Testing).

## Development Conventions
- Target Swift 6 strict concurrency (`swift-tools-version: 6.2`, macOS 26.0+ SDK).
- Keep Metal shader changes reproducible via [Scripts/generate_fsrcnnx_shader.py](Scripts/generate_fsrcnnx_shader.py) and [Scripts/build_ci_kernels.sh](Scripts/build_ci_kernels.sh).
- Document user-facing changes under `## Unreleased` in [CHANGELOG.md](CHANGELOG.md).
- Document any modifications to vendored `Packages/AetherEngine` in [Packages/AetherEngine/PRISMTV_PATCHES.md](Packages/AetherEngine/PRISMTV_PATCHES.md).

## Running Tests & Local QA
```bash
# Run full test suite (StalkerKitTests + PrismTVTests including Metal GPU tests)
swift test

# Optional: start local mock Stalker portal with FFmpeg synthetic streams
python3 Scripts/mock_stalker_server.py --port 18089
# Portal URL: http://127.0.0.1:18089/c/
# MAC Address: 00:1A:79:12:34:56
```

## Submitting a Pull Request
1. Fork the repository and branch from `main`.
2. Add or update tests covering behavior changes or bug fixes.
3. Run `swift test` and verify zero compiler errors or regressions.
4. Open a pull request describing the problem, fix, and verification performed.
