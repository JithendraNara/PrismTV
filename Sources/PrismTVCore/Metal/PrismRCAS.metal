// AMD FidelityFX RCAS (MIT License) adapted as a CoreImage Metal CIKernel for PrismTV.
// Copyright (c) 2021 Advanced Micro Devices, Inc.
// Used only when FrameUpscaler is inactive (native 4K streams or native remote HLS fallback).
#include <CoreImage/CoreImage.h>
using namespace metal;

static inline float prism_luma(float3 rgb) {
    return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
}

extern "C" {
    float4 prismRCAS(coreimage::sampler src, float sharpness) {
        float2 dc = src.coord();
        float4 center = src.sample(dc);
        if (sharpness <= 0.005f) {
            return center;
        }
        float3 cRGB = clamp(center.rgb, 0.0f, 1.0f);
        float3 nRGB = clamp(src.sample(dc + float2(0.0f, -1.0f)).rgb, 0.0f, 1.0f);
        float3 sRGB = clamp(src.sample(dc + float2(0.0f, 1.0f)).rgb, 0.0f, 1.0f);
        float3 eRGB = clamp(src.sample(dc + float2(1.0f, 0.0f)).rgb, 0.0f, 1.0f);
        float3 wRGB = clamp(src.sample(dc + float2(-1.0f, 0.0f)).rgb, 0.0f, 1.0f);

        float c = prism_luma(cRGB);
        float n = prism_luma(nRGB);
        float s = prism_luma(sRGB);
        float e = prism_luma(eRGB);
        float w = prism_luma(wRGB);

        float mn4 = min(min(n, s), min(e, w));
        float mx4 = max(max(n, s), max(e, w));
        float hitMin = min(mn4, c) / max(4.0f * mx4, 1e-5f);
        float hitMax = (1.0f - max(mx4, c)) / min(4.0f * mn4 - 4.0f, -1e-5f);
        float lobe = max(-hitMin, hitMax);

        // Official AMD RCAS noise attenuation + hard limit 0.1875 to eliminate edge halos.
        float nz = 0.25f * (n + s + e + w) - c;
        float range = max(max(mx4, c) - min(mn4, c), 1e-5f);
        float noiseAtten = 1.0f - 0.5f * clamp(abs(nz) / range, 0.0f, 1.0f);
        lobe = max(-0.1875f, min(lobe, 0.0f)) * clamp(sharpness, 0.0f, 1.0f) * noiseAtten;

        float sharpened = (lobe * (n + s + e + w) + c) / (4.0f * lobe + 1.0f);
        float delta = sharpened - c;
        return float4(clamp(cRGB + delta, 0.0f, 1.0f), center.a);
    }
}
