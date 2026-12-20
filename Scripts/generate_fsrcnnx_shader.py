#!/usr/bin/env python3
"""Generates Packages/AetherEngine/Sources/AetherEngine/Video/Metal/FSRCNNXShaderSource.swift
from igv's FSRCNNX_x2_8-0-4-1.glsl (LGPL-3.0-or-later, v1.1) with:
- 6 fused dual-output conv kernels + subConv1 (13 passes -> 7 dispatches, ~50% fewer texture reads)
- fsrcnnxFinalize / upscaleLumaPostProcess (AMD FidelityFX RCAS + anti-banding + Split A/B)
- fsrcnnxChromaCfL (local 3x3 linear-regression Chroma-from-Luma with 2x2 anti-ringing clamp)

Usage:
    python3 Scripts/generate_fsrcnnx_shader.py [path/to/FSRCNNX_x2_8-0-4-1.glsl]
"""
import hashlib
import os
import re
import sys
import urllib.request

URL = "https://github.com/igv/FSRCNN-TensorFlow/releases/download/1.1/FSRCNNX_x2_8-0-4-1.glsl"
EXPECTED_SHA256 = "e800dbc5c1c95185cc82216c597724533ff5f2880179f256eef600f03e8dc2ae"
OUT = os.path.join(
    os.path.dirname(__file__),
    "..",
    "Packages",
    "AetherEngine",
    "Sources",
    "AetherEngine",
    "Video",
    "Metal",
    "FSRCNNXShaderSource.swift",
)


def load_glsl(local_path):
    if local_path and os.path.isfile(local_path):
        with open(local_path, "rb") as f:
            data = f.read()
    else:
        with urllib.request.urlopen(URL, timeout=30) as resp:
            data = resp.read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != EXPECTED_SHA256:
        raise SystemExit(f"SHA-256 mismatch: got {digest}, expected {EXPECTED_SHA256}")
    text = data.decode("utf-8")
    if "GNU Lesser General Public" not in text:
        raise SystemExit("Expected LGPL-3.0-or-later header not found in FSRCNNX GLSL")
    return text


def translate_expr(expr):
    expr = expr.replace("mat4x4(", "fsrcnnx_m4(")
    expr = expr.replace("mat4(", "fsrcnnx_m4(")
    expr = expr.replace("vec4(", "half4(")
    expr = expr.replace("vec2(", "int2(")
    expr = re.sub(r"\bfloat\((LUMA_texOff\([^)]+\))\)", r"\1", expr)
    expr = re.sub(r"([A-Z0-9]+_texOff)\(0\)", r"\1(int2(0, 0))", expr)
    expr = expr.replace("half4(0.0)", "half4(0.0h)")
    return expr


def parse_blocks(glsl):
    blocks = {}
    for blk in glsl.split("//!HOOK LUMA")[1:]:
        desc_m = re.search(r"//!DESC\s+(.+)", blk)
        if not desc_m:
            continue
        desc = desc_m.group(1).strip()
        binds = re.findall(r"//!BIND\s+(\S+)", blk)
        body = [l.strip() for l in blk[blk.find("vec4 hook()"):].splitlines()]
        blocks[desc] = (binds, body)
    return blocks


def parse_conv_pass(body):
    bias = None
    terms = []  # list of (key_str, coeff_expr, tex_name, off_expr)
    prelu = None
    skip_add = None
    for s in body:
        if not s or s.startswith("vec4 hook()") or s in ("{", "}", "return res;", "return vec4(res);"):
            continue
        if s.startswith("vec4 res = "):
            bias = translate_expr(s[len("vec4 res = "):-1])
        elif s.startswith("res += ") and "_texOff(" in s:
            if " * " in s:
                coeff, rhs = s[len("res += "):-1].split(" * ", 1)
                coeff_msl = translate_expr(coeff)
                rhs_msl = translate_expr(rhs)
                m = re.match(r"^([A-Z0-9]+)_texOff\((.+)\)$", rhs_msl)
                if not m:
                    raise SystemExit(f"Cannot parse texOff term: {rhs_msl}")
                terms.append((f"{m.group(1)}@{m.group(2)}", coeff_msl, m.group(1), m.group(2)))
            else:
                # Residual skip add like: res += FEATURE1_texOff(0);
                rhs_msl = translate_expr(s[len("res += "):-1])
                m = re.match(r"^([A-Z0-9]+)_texOff\((.+)\)$", rhs_msl)
                if not m:
                    raise SystemExit(f"Cannot parse skip term: {rhs_msl}")
                skip_add = (m.group(1), m.group(2))
        elif s.startswith("res = max(res,"):
            m = re.search(r"\+\s*(vec4\([^)]+\))\s*\*\s*min", s)
            if not m:
                raise SystemExit(f"Cannot parse PReLU: {s}")
            prelu = translate_expr(m.group(1))
        else:
            raise SystemExit(f"Unexpected GLSL line: {s}")
    return bias, terms, skip_add, prelu


def build_fused_feature_kernel(name, p1, p2):
    bias1, terms1, _, _ = parse_conv_pass(p1[1])
    bias2, terms2, _, _ = parse_conv_pass(p2[1])
    if [t[0] for t in terms1] != [t[0] for t in terms2]:
        raise SystemExit(f"Tap mismatch in {name}")
    lines = [
        f"kernel void {name}(",
        "    texture2d<float, access::read> LUMA [[texture(0)]],",
        "    texture2d<half, access::write> out1 [[texture(1)]],",
        "    texture2d<half, access::write> out2 [[texture(2)]],",
        "    constant FSRCNNXColorParams& p [[buffer(0)]],",
        "    uint2 gid [[thread_position_in_grid]]",
        ") {",
        "    if (gid.x >= out1.get_width() || gid.y >= out1.get_height()) return;",
        "    const int2 g = int2(gid);",
        "    const int2 lim = int2(out1.get_width() - 1, out1.get_height() - 1);",
        "    const int2 origin = int2(p.originX, p.originY);",
        f"    half4 res1 = {bias1};",
        f"    half4 res2 = {bias2};",
        "    half y;",
    ]
    for (_, c1, _, off), (_, c2, _, _) in zip(terms1, terms2):
        lines.append(f"    y = fsrcnnx_luma_read(LUMA, g, origin, lim, {off}, p);")
        lines.append(f"    res1 += {c1} * y; res2 += {c2} * y;")
    lines.append("    out1.write(res1, gid);")
    lines.append("    out2.write(res2, gid);")
    lines.append("}")
    return "\n".join(lines)


def build_fused_map_kernel(name, binds, p1, p2):
    bias1, terms1, _, prelu1 = parse_conv_pass(p1[1])
    bias2, terms2, _, prelu2 = parse_conv_pass(p2[1])
    if [t[0] for t in terms1] != [t[0] for t in terms2]:
        raise SystemExit(f"Tap mismatch in {name}")
    args = [f"texture2d<half, access::read> {b} [[texture({i})]]" for i, b in enumerate(binds)]
    args.append(f"texture2d<half, access::write> out1 [[texture({len(binds)})]]")
    args.append(f"texture2d<half, access::write> out2 [[texture({len(binds) + 1})]]")
    args.append("uint2 gid [[thread_position_in_grid]]")
    lines = [
        f"kernel void {name}(",
        "    " + ",\n    ".join(args),
        ") {",
        "    if (gid.x >= out1.get_width() || gid.y >= out1.get_height()) return;",
        "    const int2 g = int2(gid);",
        "    const int2 lim = int2(out1.get_width() - 1, out1.get_height() - 1);",
        f"    half4 res1 = {bias1};",
        f"    half4 res2 = {bias2};",
        "    half4 t;",
    ]
    for (_, c1, tex, off), (_, c2, _, _) in zip(terms1, terms2):
        lines.append(f"    t = fsrcnnx_tex({tex}, g, lim, {off});")
        lines.append(f"    res1 += {c1} * t;")
        lines.append(f"    res2 += {c2} * t;")
    lines.append(f"    res1 = max(res1, half4(0.0h)) + {prelu1} * min(res1, half4(0.0h));")
    lines.append(f"    res2 = max(res2, half4(0.0h)) + {prelu2} * min(res2, half4(0.0h));")
    lines.append("    out1.write(res1, gid);")
    lines.append("    out2.write(res2, gid);")
    lines.append("}")
    return "\n".join(lines)


def build_fused_res_kernel(name, p1, p2):
    bias1, terms1, skip1, prelu1 = parse_conv_pass(p1[1])
    bias2, terms2, skip2, prelu2 = parse_conv_pass(p2[1])
    if [t[0] for t in terms1] != [t[0] for t in terms2]:
        raise SystemExit(f"Tap mismatch in {name}")
    lines = [
        f"kernel void {name}(",
        "    texture2d<half, access::read> MODEL1 [[texture(0)]],",
        "    texture2d<half, access::read> MODEL2 [[texture(1)]],",
        "    texture2d<half, access::read> FEATURE1 [[texture(2)]],",
        "    texture2d<half, access::read> FEATURE2 [[texture(3)]],",
        "    texture2d<half, access::write> out1 [[texture(4)]],",
        "    texture2d<half, access::write> out2 [[texture(5)]],",
        "    uint2 gid [[thread_position_in_grid]]",
        ") {",
        "    if (gid.x >= out1.get_width() || gid.y >= out1.get_height()) return;",
        "    const int2 g = int2(gid);",
        "    const int2 lim = int2(out1.get_width() - 1, out1.get_height() - 1);",
        f"    half4 res1 = {bias1};",
        f"    half4 res2 = {bias2};",
        "    half4 t;",
    ]
    for (_, c1, tex, off), (_, c2, _, _) in zip(terms1, terms2):
        lines.append(f"    t = fsrcnnx_tex({tex}, g, lim, {off});")
        lines.append(f"    res1 += {c1} * t;")
        lines.append(f"    res2 += {c2} * t;")
    lines.append(f"    res1 += fsrcnnx_tex({skip1[0]}, g, lim, {skip1[1]});")
    lines.append(f"    res2 += fsrcnnx_tex({skip2[0]}, g, lim, {skip2[1]});")
    lines.append(f"    res1 = max(res1, half4(0.0h)) + {prelu1} * min(res1, half4(0.0h));")
    lines.append(f"    res2 = max(res2, half4(0.0h)) + {prelu2} * min(res2, half4(0.0h));")
    lines.append("    out1.write(res1, gid);")
    lines.append("    out2.write(res2, gid);")
    lines.append("}")
    return "\n".join(lines)


def build_single_kernel(name, binds, body):
    bias, terms, _, _ = parse_conv_pass(body)
    args = [f"texture2d<half, access::read> {b} [[texture({i})]]" for i, b in enumerate(binds)]
    args.append(f"texture2d<half, access::write> out [[texture({len(binds)})]]")
    args.append("uint2 gid [[thread_position_in_grid]]")
    lines = [
        f"kernel void {name}(",
        "    " + ",\n    ".join(args),
        ") {",
        "    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;",
        "    const int2 g = int2(gid);",
        "    const int2 lim = int2(out.get_width() - 1, out.get_height() - 1);",
        f"    half4 res = {bias};",
    ]
    for _, c, tex, off in terms:
        lines.append(f"    res += {c} * fsrcnnx_tex({tex}, g, lim, {off});")
    lines.append("    out.write(res, gid);")
    lines.append("}")
    return "\n".join(lines)


def main():
    local_path = sys.argv[1] if len(sys.argv) > 1 else None
    glsl = load_glsl(local_path)
    blocks = parse_blocks(glsl)

    kernels = [
        build_fused_feature_kernel("fsrcnnxFeature12", blocks["feature map 1"], blocks["feature map 2"]),
        build_fused_map_kernel("fsrcnnxMap1_12", ["FEATURE1", "FEATURE2"], blocks["mapping 1_1"], blocks["mapping 1_2"]),
        build_fused_map_kernel("fsrcnnxMap2_12", ["MODEL21", "MODEL22"], blocks["mapping 2_1"], blocks["mapping 2_2"]),
        build_fused_map_kernel("fsrcnnxMap3_12", ["MODEL1", "MODEL2"], blocks["mapping 3_1"], blocks["mapping 3_2"]),
        build_fused_map_kernel("fsrcnnxMap4_12", ["MODEL21", "MODEL22"], blocks["mapping 4_1"], blocks["mapping 4_2"]),
        build_fused_res_kernel("fsrcnnxRes12", blocks["sub-band residuals 1"], blocks["sub-band residuals 2"]),
        build_single_kernel("fsrcnnxSubConv1", ["RES1", "RES2"], blocks["sub-pixel convolution 1"][1]),
    ]

    swift_src = '''// Generated by Scripts/generate_fsrcnnx_shader.py from FSRCNNX_x2_8-0-4-1.glsl (v1.1)
// SHA-256: ''' + EXPECTED_SHA256 + '''
// Do not edit by hand.
//
// Copyright (C) 2017-2021 igv
//
// This program is free software; you can redistribute it and/or
// modify it under the terms of the GNU Lesser General Public
// License as published by the Free Software Foundation; either
// version 3.0 of the License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// Lesser General Public License for more details.
//
// You should have received a copy of the GNU Lesser General Public
// License along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
// AMD FidelityFX RCAS (fsrcnnxFinalize / upscaleLumaPostProcess) Copyright (c) 2021 Advanced Micro Devices, Inc. (MIT License).
// Local 3x3 linear-regression Chroma-from-Luma (fsrcnnxChromaCfL) written from published AV1/CfL least-squares math.

enum FSRCNNXShaderSource {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

struct FSRCNNXColorParams {
    uint originX;
    uint originY;
    uint srcWidth;
    uint srcHeight;
    uint outWidth;
    uint outHeight;
    float codeScale;
    float maxCode;
    float yOffset;
    float yRange;
};

struct FSRCNNXChromaParams {
    uint originX;
    uint originY;
    uint srcLumaW;
    uint srcLumaH;
    uint outLumaW;
    uint outLumaH;
    float codeScale;
    float maxCode;
    float yOffset;
    float yRange;
    float cOffset;
    float cRange;
    float cMinCode;
    float cMaxCode;
    float sitingX;
    float sitingY;
};

struct UpscalePostProcessUniforms {
    float rcasStrength;
    float debandStrength;
    uint compareMode;   // 0 = enhanced, 1 = splitWipe, 2 = originalFull
    float splitFraction;
};

static inline half4x4 fsrcnnx_m4(
    float a0, float a1, float a2, float a3,
    float b0, float b1, float b2, float b3,
    float c0, float c1, float c2, float c3,
    float d0, float d1, float d2, float d3
) {
    return half4x4(
        half4(a0, a1, a2, a3),
        half4(b0, b1, b2, b3),
        half4(c0, c1, c2, c3),
        half4(d0, d1, d2, d3)
    );
}

static inline half fsrcnnx_luma_read(
    texture2d<float, access::read> luma,
    int2 g,
    int2 origin,
    int2 lim,
    int2 off,
    constant FSRCNNXColorParams& p
) {
    int2 coord = origin + clamp(g + off, int2(0), lim);
    float raw = luma.read(uint2(coord)).r;
    float y = (raw * p.codeScale - p.yOffset) / max(p.yRange, 1.0f);
    return half(clamp(y, 0.0f, 1.0f));
}

static inline half4 fsrcnnx_tex(
    texture2d<half, access::read> t,
    int2 g,
    int2 lim,
    int2 off
) {
    return t.read(uint2(clamp(g + off, int2(0), lim)));
}

static inline float fsrcnnx_subconv_sample(
    texture2d<half, access::read> sub,
    int2 coord,
    int2 lim2
) {
    int2 c = clamp(coord, int2(0), lim2);
    half4 v = sub.read(uint2(c.x >> 1, c.y >> 1));
    int idx = (c.x & 1) * 2 + (c.y & 1);
    return clamp(float(v[idx]), 0.0f, 1.0f);
}

static inline float fsrcnnx_apply_deband_rcas(
    float c, float n, float s, float e, float w,
    float d0, float d1, float d2, float d3,
    uint2 gid,
    constant FSRCNNXColorParams& p,
    constant UpscalePostProcessUniforms& u
) {
    if (u.debandStrength > 0.005f) {
        float thr = 0.012f + u.debandStrength * 0.024f;
        float sum = c;
        float cnt = 1.0f;
        if (abs(d0 - c) < thr) { sum += d0; cnt += 1.0f; }
        if (abs(d1 - c) < thr) { sum += d1; cnt += 1.0f; }
        if (abs(d2 - c) < thr) { sum += d2; cnt += 1.0f; }
        if (abs(d3 - c) < thr) { sum += d3; cnt += 1.0f; }
        float avg = sum / cnt;
        c = mix(c, avg, clamp(u.debandStrength * 0.65f, 0.0f, 0.65f));
        float ign = fract(52.9829189f * fract(dot(float2(gid), float2(0.06711056f, 0.00583715f))));
        c += (ign - 0.5f) / max(p.yRange, 1.0f);
    }

    if (u.rcasStrength > 0.005f) {
        // Official AMD FidelityFX RCAS with noise attenuation and hard limit 0.1875 (halo-free).
        float mn4 = min(min(n, s), min(e, w));
        float mx4 = max(max(n, s), max(e, w));
        float hitMin = min(mn4, c) / max(4.0f * mx4, 1e-5f);
        float hitMax = (1.0f - max(mx4, c)) / min(4.0f * mn4 - 4.0f, -1e-5f);
        float lobe = max(-hitMin, hitMax);
        float nz = 0.25f * (n + s + e + w) - c;
        float range = max(max(mx4, c) - min(mn4, c), 1e-5f);
        float noiseAtten = 1.0f - 0.5f * clamp(abs(nz) / range, 0.0f, 1.0f);
        lobe = max(-0.1875f, min(lobe, 0.0f)) * clamp(u.rcasStrength, 0.0f, 1.0f) * noiseAtten;
        c = clamp((lobe * (n + s + e + w) + c) / (4.0f * lobe + 1.0f), 0.0f, 1.0f);
    }
    return clamp(c, 0.0f, 1.0f);
}

static inline float fsrcnnx_sample_bilinear_orig(
    texture2d<float, access::sample> origLuma,
    uint2 gid,
    constant FSRCNNXColorParams& p
) {
    constexpr sampler linearClamp(coord::pixel, address::clamp_to_edge, filter::linear);
    float2 srcOrigin = float2(float(p.originX), float(p.originY));
    float2 srcSize = float2(float(p.srcWidth), float(p.srcHeight));
    float2 uv = ((float2(gid) + 0.5f) / float2(float(p.outWidth), float(p.outHeight))) * srcSize + srcOrigin;
    float2 minC = srcOrigin + 0.5f;
    float2 maxC = srcOrigin + srcSize - 0.5f;
    float raw = origLuma.sample(linearClamp, clamp(uv, minC, maxC)).r;
    return clamp((raw * p.codeScale - p.yOffset) / max(p.yRange, 1.0f), 0.0f, 1.0f);
}

static inline float fsrcnnx_quantize(float y, constant FSRCNNXColorParams& p) {
    float code = clamp(rint(clamp(y, 0.0f, 1.0f) * p.yRange + p.yOffset), 0.0f, p.maxCode);
    return code / p.codeScale;
}

static inline float fsrcnnx_norm_y(float raw, constant FSRCNNXChromaParams& cp) {
    return clamp((raw * cp.codeScale - cp.yOffset) / max(cp.yRange, 1.0f), 0.0f, 1.0f);
}

static inline float2 fsrcnnx_norm_c(float2 raw, constant FSRCNNXChromaParams& cp) {
    return (raw * cp.codeScale - cp.cOffset) / max(cp.cRange, 1.0f);
}

static inline float2 fsrcnnx_quantize_c(float2 c, constant FSRCNNXChromaParams& cp) {
    float2 code = clamp(rint(c * cp.cRange + cp.cOffset), cp.cMinCode, cp.cMaxCode);
    return code / cp.codeScale;
}

''' + "\n\n".join(kernels) + '''

kernel void fsrcnnxAggregate(
    texture2d<half, access::read> SUBCONV1 [[texture(0)]],
    texture2d<float, access::write> outLuma [[texture(1)]],
    constant FSRCNNXColorParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outLuma.get_width() || gid.y >= outLuma.get_height()) return;
    int2 lim2 = int2(int(SUBCONV1.get_width()) * 2 - 1, int(SUBCONV1.get_height()) * 2 - 1);
    float y = fsrcnnx_subconv_sample(SUBCONV1, int2(gid), lim2);
    outLuma.write(float4(fsrcnnx_quantize(y, p), 0.0f, 0.0f, 1.0f), gid);
}

static inline void fsrcnnx_emit_pixel(
    float c, float n, float s, float e, float w,
    float d0, float d1, float d2, float d3,
    uint2 outCoord,
    texture2d<float, access::sample> origLuma,
    texture2d<float, access::write> outLuma,
    constant FSRCNNXColorParams& p,
    constant UpscalePostProcessUniforms& u
) {
    if (u.compareMode == 2u || (u.compareMode == 1u && float(outCoord.x) < u.splitFraction * float(p.outWidth))) {
        float y = fsrcnnx_sample_bilinear_orig(origLuma, outCoord, p);
        outLuma.write(float4(fsrcnnx_quantize(y, p), 0.0f, 0.0f, 1.0f), outCoord);
        return;
    }
    if (u.rcasStrength <= 0.005f && u.debandStrength <= 0.005f) {
        outLuma.write(float4(fsrcnnx_quantize(c, p), 0.0f, 0.0f, 1.0f), outCoord);
        return;
    }
    float y = fsrcnnx_apply_deband_rcas(c, n, s, e, w, d0, d1, d2, d3, outCoord, p, u);
    outLuma.write(float4(fsrcnnx_quantize(y, p), 0.0f, 0.0f, 1.0f), outCoord);
}

// Dispatched at source resolution (1 thread per 2x2 output block) so SUBCONV1 texels are read once.
kernel void fsrcnnxFinalize(
    texture2d<half, access::read> SUBCONV1 [[texture(0)]],
    texture2d<float, access::sample> origLuma [[texture(1)]],
    texture2d<float, access::write> outLuma [[texture(2)]],
    constant FSRCNNXColorParams& p [[buffer(0)]],
    constant UpscalePostProcessUniforms& u [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= p.srcWidth || gid.y >= p.srcHeight) return;
    const uint2 baseOut = gid * 2u;
    if (u.compareMode == 2u) {
        for (uint dy = 0u; dy < 2u; ++dy) {
            for (uint dx = 0u; dx < 2u; ++dx) {
                uint2 outCoord = baseOut + uint2(dx, dy);
                float y = fsrcnnx_sample_bilinear_orig(origLuma, outCoord, p);
                outLuma.write(float4(fsrcnnx_quantize(y, p), 0.0f, 0.0f, 1.0f), outCoord);
            }
        }
        return;
    }

    const int2 g = int2(gid);
    const int2 srcLim = int2(int(SUBCONV1.get_width()) - 1, int(SUBCONV1.get_height()) - 1);
    const float4 vC = clamp(float4(SUBCONV1.read(gid)), 0.0f, 1.0f);
    const bool needFilter = (u.rcasStrength > 0.005f || u.debandStrength > 0.005f);

    float4 vN = float4(0.0f), vS = float4(0.0f), vW = float4(0.0f), vE = float4(0.0f);
    if (needFilter) {
        vN = clamp(float4(SUBCONV1.read(uint2(clamp(g + int2(0, -1), int2(0), srcLim)))), 0.0f, 1.0f);
        vS = clamp(float4(SUBCONV1.read(uint2(clamp(g + int2(0, 1), int2(0), srcLim)))), 0.0f, 1.0f);
        vW = clamp(float4(SUBCONV1.read(uint2(clamp(g + int2(-1, 0), int2(0), srcLim)))), 0.0f, 1.0f);
        vE = clamp(float4(SUBCONV1.read(uint2(clamp(g + int2(1, 0), int2(0), srcLim)))), 0.0f, 1.0f);
    }

    float4 vD0 = float4(0.0f), vD1 = float4(0.0f), vD2 = float4(0.0f), vD3 = float4(0.0f);
    if (u.debandStrength > 0.005f) {
        vD0 = clamp(float4(SUBCONV1.read(uint2(clamp(g + int2(-2, -2), int2(0), srcLim)))), 0.0f, 1.0f);
        vD1 = clamp(float4(SUBCONV1.read(uint2(clamp(g + int2(2, -2), int2(0), srcLim)))), 0.0f, 1.0f);
        vD2 = clamp(float4(SUBCONV1.read(uint2(clamp(g + int2(-2, 2), int2(0), srcLim)))), 0.0f, 1.0f);
        vD3 = clamp(float4(SUBCONV1.read(uint2(clamp(g + int2(2, 2), int2(0), srcLim)))), 0.0f, 1.0f);
    }

    // Channel layout: [0]=(0,0), [1]=(0,1), [2]=(1,0), [3]=(1,1). Clamp at frame border to exact edge pixel.
    fsrcnnx_emit_pixel(
        vC[0], (g.y == 0) ? vC[0] : vN[1], vC[1], vC[2], (g.x == 0) ? vC[0] : vW[2],
        vD0[0], vD1[0], vD2[0], vD3[0], baseOut + uint2(0u, 0u), origLuma, outLuma, p, u
    );
    fsrcnnx_emit_pixel(
        vC[2], (g.y == 0) ? vC[2] : vN[3], vC[3], (g.x == srcLim.x) ? vC[2] : vE[0], vC[0],
        vD0[2], vD1[2], vD2[2], vD3[2], baseOut + uint2(1u, 0u), origLuma, outLuma, p, u
    );
    fsrcnnx_emit_pixel(
        vC[1], vC[0], (g.y == srcLim.y) ? vC[1] : vS[0], vC[3], (g.x == 0) ? vC[1] : vW[3],
        vD0[1], vD1[1], vD2[1], vD3[1], baseOut + uint2(0u, 1u), origLuma, outLuma, p, u
    );
    fsrcnnx_emit_pixel(
        vC[3], vC[2], (g.y == srcLim.y) ? vC[3] : vS[2], (g.x == srcLim.x) ? vC[3] : vE[1], vC[1],
        vD0[3], vD1[3], vD2[3], vD3[3], baseOut + uint2(1u, 1u), origLuma, outLuma, p, u
    );
}

static inline float fsrcnnx_read_norm(
    texture2d<float, access::read> tex,
    int2 coord,
    int2 lim,
    constant FSRCNNXColorParams& p
) {
    float raw = tex.read(uint2(clamp(coord, int2(0), lim))).r;
    return clamp((raw * p.codeScale - p.yOffset) / max(p.yRange, 1.0f), 0.0f, 1.0f);
}

kernel void upscaleLumaPostProcess(
    texture2d<float, access::read> upscaledLuma [[texture(0)]],
    texture2d<float, access::sample> origLuma [[texture(1)]],
    texture2d<float, access::write> outLuma [[texture(2)]],
    constant FSRCNNXColorParams& p [[buffer(0)]],
    constant UpscalePostProcessUniforms& u [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= outLuma.get_width() || gid.y >= outLuma.get_height()) return;
    if (u.compareMode == 2u || (u.compareMode == 1u && float(gid.x) < u.splitFraction * float(p.outWidth))) {
        float y = fsrcnnx_sample_bilinear_orig(origLuma, gid, p);
        outLuma.write(float4(fsrcnnx_quantize(y, p), 0.0f, 0.0f, 1.0f), gid);
        return;
    }
    int2 g = int2(gid);
    int2 lim = int2(int(upscaledLuma.get_width()) - 1, int(upscaledLuma.get_height()) - 1);
    float c = fsrcnnx_read_norm(upscaledLuma, g, lim, p);
    if (u.rcasStrength <= 0.005f && u.debandStrength <= 0.005f) {
        outLuma.write(float4(fsrcnnx_quantize(c, p), 0.0f, 0.0f, 1.0f), gid);
        return;
    }
    float n = fsrcnnx_read_norm(upscaledLuma, g + int2(0, -1), lim, p);
    float s = fsrcnnx_read_norm(upscaledLuma, g + int2(0, 1), lim, p);
    float e = fsrcnnx_read_norm(upscaledLuma, g + int2(1, 0), lim, p);
    float w = fsrcnnx_read_norm(upscaledLuma, g + int2(-1, 0), lim, p);
    float d0 = 0.0f, d1 = 0.0f, d2 = 0.0f, d3 = 0.0f;
    if (u.debandStrength > 0.005f) {
        d0 = fsrcnnx_read_norm(upscaledLuma, g + int2(-3, -3), lim, p);
        d1 = fsrcnnx_read_norm(upscaledLuma, g + int2(3, -3), lim, p);
        d2 = fsrcnnx_read_norm(upscaledLuma, g + int2(-3, 3), lim, p);
        d3 = fsrcnnx_read_norm(upscaledLuma, g + int2(3, 3), lim, p);
    }
    float y = fsrcnnx_apply_deband_rcas(c, n, s, e, w, d0, d1, d2, d3, gid, p, u);
    outLuma.write(float4(fsrcnnx_quantize(y, p), 0.0f, 0.0f, 1.0f), gid);
}

// Pass 1 of 2-pass CfL: computes local 3x3 least-squares (w * alphaCb, w * alphaCr) at source chroma resolution.
kernel void fsrcnnxChromaCfLCoeff(
    texture2d<float, access::sample> origLuma [[texture(0)]],
    texture2d<float, access::read> origChroma [[texture(1)]],
    texture2d<half, access::write> outCoeff [[texture(2)]],
    constant FSRCNNXChromaParams& cp [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint coeffW = outCoeff.get_width();
    uint coeffH = outCoeff.get_height();
    if (gid.x >= coeffW || gid.y >= coeffH) return;

    int srcChromaW = int((cp.srcLumaW + 1u) >> 1);
    int srcChromaH = int((cp.srcLumaH + 1u) >> 1);
    int2 srcChromaLim = int2(max(srcChromaW - 1, 0), max(srcChromaH - 1, 0));
    int2 lumaOrigin = int2(int(cp.originX), int(cp.originY));
    int2 chromaOrigin = int2(int(cp.originX >> 1), int(cp.originY >> 1));
    float2 minLuma = float2(lumaOrigin) + 0.5f;
    float2 maxLuma = float2(lumaOrigin) + float2(float(cp.srcLumaW), float(cp.srcLumaH)) - 0.5f;
    constexpr sampler linearClamp(coord::pixel, address::clamp_to_edge, filter::linear);

    float ys[9];
    float2 cs[9];
    float meanY = 0.0f;
    float2 meanC = float2(0.0f);
    int k = 0;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            int2 tap = clamp(int2(gid) + int2(dx, dy), int2(0), srcChromaLim);
            float2 lumaPos = clamp(float2(lumaOrigin + tap * 2) + 1.0f, minLuma, maxLuma);
            float yVal = fsrcnnx_norm_y(origLuma.sample(linearClamp, lumaPos).r, cp);
            float2 cVal = fsrcnnx_norm_c(origChroma.read(uint2(chromaOrigin + tap)).rg, cp);
            ys[k] = yVal;
            cs[k] = cVal;
            meanY += yVal;
            meanC += cVal;
            ++k;
        }
    }
    meanY *= (1.0f / 9.0f);
    meanC *= (1.0f / 9.0f);

    float varY = 0.0f;
    float2 cov = float2(0.0f);
    for (int i = 0; i < 9; ++i) {
        float dy = ys[i] - meanY;
        varY += dy * dy;
        cov += dy * (cs[i] - meanC);
    }

    float2 alpha = clamp(cov / (varY + 1e-3f), float2(-1.25f), float2(1.25f));
    float w = smoothstep(0.0004f, 0.005f, varY);
    outCoeff.write(half4(half(w * alpha.x), half(w * alpha.y), 0.0h, 0.0h), gid);
}

// Pass 2 of 2-pass CfL: applies bilinear-sampled (w * alpha) to (yHi - yLo) with strict 2x2 anti-ringing clamp.
kernel void fsrcnnxChromaCfL(
    texture2d<float, access::sample> origLuma [[texture(0)]],
    texture2d<float, access::sample> origChroma [[texture(1)]],
    texture2d<float, access::sample> upscaledLuma [[texture(2)]],
    texture2d<half, access::sample> cflCoeff [[texture(3)]],
    texture2d<float, access::write> outChroma [[texture(4)]],
    constant FSRCNNXChromaParams& cp [[buffer(0)]],
    constant UpscalePostProcessUniforms& u [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint outChromaW = outChroma.get_width();
    uint outChromaH = outChroma.get_height();
    if (gid.x >= outChromaW || gid.y >= outChromaH) return;

    int srcChromaW = int((cp.srcLumaW + 1u) >> 1);
    int srcChromaH = int((cp.srcLumaH + 1u) >> 1);
    int2 srcChromaLim = int2(max(srcChromaW - 1, 0), max(srcChromaH - 1, 0));
    int2 lumaOrigin = int2(int(cp.originX), int(cp.originY));
    int2 chromaOrigin = int2(int(cp.originX >> 1), int(cp.originY >> 1));

    float2 ratio = float2(float(srcChromaW) / float(outChromaW), float(srcChromaH) / float(outChromaH));
    float2 center = (float2(gid) + 0.5f) * ratio - 0.5f + float2(cp.sitingX, cp.sitingY) * (ratio - 1.0f);
    float2 samplePos = float2(chromaOrigin) + center + 0.5f;
    float2 minC = float2(chromaOrigin) + 0.5f;
    float2 maxC = float2(chromaOrigin) + float2(float(srcChromaW), float(srcChromaH)) - 0.5f;

    constexpr sampler linearClamp(coord::pixel, address::clamp_to_edge, filter::linear);
    float2 baseRaw = origChroma.sample(linearClamp, clamp(samplePos, minC, maxC)).rg;
    float2 baseC = fsrcnnx_norm_c(baseRaw, cp);

    if (u.compareMode == 2u || (u.compareMode == 1u && float(gid.x * 2u) < u.splitFraction * float(cp.outLumaW))) {
        outChroma.write(float4(fsrcnnx_quantize_c(baseC, cp), 0.0f, 1.0f), gid);
        return;
    }

    // Immediate 2x2 chroma bounds for strict anti-ringing clamping (eliminates false-color bleed).
    int2 baseIdx = clamp(int2(floor(center)), int2(0), srcChromaLim);
    int2 baseIdx1 = clamp(baseIdx + int2(1, 1), int2(0), srcChromaLim);
    float2 c00 = fsrcnnx_norm_c(origChroma.read(uint2(chromaOrigin + int2(baseIdx.x, baseIdx.y))).rg, cp);
    float2 c10 = fsrcnnx_norm_c(origChroma.read(uint2(chromaOrigin + int2(baseIdx1.x, baseIdx.y))).rg, cp);
    float2 c01 = fsrcnnx_norm_c(origChroma.read(uint2(chromaOrigin + int2(baseIdx.x, baseIdx1.y))).rg, cp);
    float2 c11 = fsrcnnx_norm_c(origChroma.read(uint2(chromaOrigin + int2(baseIdx1.x, baseIdx1.y))).rg, cp);
    float2 cMin = min(min(c00, c10), min(c01, c11));
    float2 cMax = max(max(c00, c10), max(c01, c11));

    // Co-sited low-res luma (1 hardware bilinear sample instead of 16 scalar reads).
    float2 minLuma = float2(lumaOrigin) + 0.5f;
    float2 maxLuma = float2(lumaOrigin) + float2(float(cp.srcLumaW), float(cp.srcLumaH)) - 0.5f;
    float yLo = fsrcnnx_norm_y(
        origLuma.sample(linearClamp, clamp(float2(lumaOrigin) + (center + 0.5f) * 2.0f, minLuma, maxLuma)).r,
        cp
    );

    // Co-sited high-res neural luma (1 hardware bilinear sample instead of 4 scalar reads).
    float2 outLumaPos = clamp(float2(gid * 2u) + 1.0f, float2(0.5f), float2(float(cp.outLumaW), float(cp.outLumaH)) - 0.5f);
    float yHi = fsrcnnx_norm_y(upscaledLuma.sample(linearClamp, outLumaPos).r, cp);

    // Bilinear-sampled precomputed regression coefficient (w * alpha).
    float2 coeffPos = clamp(center + 0.5f, float2(0.5f), float2(float(srcChromaW), float(srcChromaH)) - 0.5f);
    float2 wAlpha = float2(cflCoeff.sample(linearClamp, coeffPos).rg);
    float2 pred = clamp(baseC + wAlpha * (yHi - yLo), cMin, cMax);
    outChroma.write(float4(fsrcnnx_quantize_c(pred, cp), 0.0f, 1.0f), gid);
}
"""#
}
'''
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(swift_src)
    print(f"Wrote {OUT} ({len(kernels)} fused conv kernels + aggregate + finalize + postProcess + chromaCfL, {len(swift_src)} bytes)")


if __name__ == "__main__":
    main()
