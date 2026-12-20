# Third-Party Licenses & Attribution

PrismTV is distributed under the [GNU General Public License v3.0](LICENSE). It incorporates or links the following open-source projects:

## AetherEngine (Vendored)
- **Upstream:** <https://github.com/superuser404notfound/AetherEngine> (tag `7.83.1`)
- **Copyright:** Copyright (C) 2026 Vincent Herbst
- **License:** GNU Lesser General Public License v3.0 with App Store / DRM Exception — see [Packages/AetherEngine/LICENSE](Packages/AetherEngine/LICENSE)
- **Local Modifications:** Documented in [Packages/AetherEngine/PRISMTV_PATCHES.md](Packages/AetherEngine/PRISMTV_PATCHES.md)

## Media & Demux/Decode Binary Dependencies (via AetherEngine)
Declared in [Packages/AetherEngine/Package.swift](Packages/AetherEngine/Package.swift):
- **FFmpegBuild** (`4.1.3` — FFmpeg, dav1d, zimg, zvbi)
- **LibDovi** (`2.2.0` — Dolby Vision metadata parsing)
- **SMBClient** (`0.3.1` — optional SMB playback support)
- **LibTrueHD** (`3.2.1` — optional package trait)

Each binary framework retains its upstream license notices inside its distributed artifact.

## FSRCNNX Neural Upscaling Weights
- **Upstream:** `FSRCNNX_x2_8-0-4-1.glsl` (`igv/FSRCNN-TensorFlow` v1.1) — <https://github.com/igv/FSRCNN-TensorFlow>
- **Copyright:** Copyright (C) 2017-2021 igv
- **License:** GNU Lesser General Public License v3.0 or later (LGPL-3.0-or-later)
- **Integration:** Converted and fused into Metal dual-output compute kernels via [Scripts/generate_fsrcnnx_shader.py](Scripts/generate_fsrcnnx_shader.py) producing [FSRCNNXShaderSource.swift](Packages/AetherEngine/Sources/AetherEngine/Video/Metal/FSRCNNXShaderSource.swift)

## AMD FidelityFX RCAS
- **Upstream:** AMD FidelityFX Super Resolution — Robust Contrast Adaptive Sharpening (RCAS)
- **Copyright:** Copyright (c) 2021 Advanced Micro Devices, Inc.
- **License:** MIT License
- **Integration:** Adapted in [PrismRCAS.metal](Sources/PrismTVCore/Metal/PrismRCAS.metal) and inside `fsrcnnxFinalize` / `upscaleLumaPostProcess` in [FSRCNNXShaderSource.swift](Packages/AetherEngine/Sources/AetherEngine/Video/Metal/FSRCNNXShaderSource.swift)

## Chroma-from-Luma (CfL) Shaders
- Implemented in Metal from published AV1/CfL local least-squares linear regression equations with strict 2×2 neighborhood anti-ringing bounds.
