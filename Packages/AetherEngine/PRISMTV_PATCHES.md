# PrismTV Patches on Vendored AetherEngine

- **Upstream Base:** `https://github.com/superuser404notfound/AetherEngine` tag `7.83.1`
- **License:** LGPL-3.0 with App Store / DRM Exception (see `LICENSE`)
- **Unmodified Binary/Remote Dependencies:** `FFmpegBuild` (`4.1.3`), `LibDovi` (`2.2.0`), `LibTrueHD` (`3.2.1`, optional trait), `SMBClient` (`0.3.1`)

## Local Changes

1. Trimmed `Package.swift` to drop non-library targets (`aetherctl`, `ExampleSources`, `AetherEngineTests`, `AetherEngineSMBTests`).
2. Added `FSRCNNX_x2_8-0-4-1` (`igv/FSRCNN-TensorFlow` v1.1, **LGPL-3.0-or-later**) native Y-plane 2x neural super-resolution Metal compute shader (`FSRCNNXShaderSource.swift`, `FSRCNNXPlaneScaler.swift`) fused into 6 dual-output conv pairs + `subConv1` (7 dispatches vs 13) with 2x2-per-thread `fsrcnnxFinalize`.
3. Added fused Metal luma post-pass (`UpscalePostProcessPass.swift`) with **AMD FidelityFX RCAS** (**MIT**), perceptual edge-preserving anti-banding deband with interleaved-gradient dither, pixel-accurate Split A/B compare against bilinear original, and 2-pass hardware-bilinear neural-guided local 3x3 linear-regression Chroma-from-Luma (`fsrcnnxChromaCfLCoeff` + `fsrcnnxChromaCfL`) with strict 2x2 anti-ringing clamp.
4. Added 4K UHD (`3840x2160`) upscale target cap on 5K+ displays so `1080p` maps cleanly to `3840x2160` (`2x` exact for `FSRCNNX` and `EWA Lanczos Sharp`).
5. Added thread-safe `UpscaleLiveTuningStore` (`OSAllocatedUnfairLock`), `UpscaleLiveTuning`, `AetherEngine.setUpscaleLiveTuning(_:)`, `FSRCNNXCostMemory` fallback, and periodic `UpscaleStatus.meanGPUMs` telemetry.
6. Wired `SoftwareVideoDecoder.usesVideoToolboxHardware` and `onVideoToolboxStateChanged` through `SoftwarePlaybackHost` (MainActor-hopped) to `AetherEngine+Loading.swift` so Stats for Nerds accurately reports VideoToolbox HW vs SW decode on software-host live streams.
7. Split `nals.flatMap` length-prefix encoding in `PerFrameBenchmark.swift` into an explicit typed loop to avoid a Swift 6.2/6.3 type-checker timeout on `macos-26` CI runners.
8. Replaced the key-path-capturing `median` closure in `PerFrameBenchmark.upscale(_:)` with plain `Double` series and a pure `nonisolated` `medianMicroseconds(_:)` helper, fixing Swift 6.3 `#SendingRisksDataRace` in release builds.
