#include <metal_stdlib>
using namespace metal;

// MARK: - Shared Per-Frame Uniforms (Must match Swift `MetalFrameUniforms` byte-for-byte)

struct FrameUniforms {
    float time;
    float bpm;
    float beatPosition;
    float beatPhase;

    float barPhase;
    float subBass;
    float kick;
    float lowMid;

    float mid;
    float high;
    float air;
    float rms;

    float kickOnset;
    float snareOnset;
    float hiHatOnset;
    float energy;

    float buildupTension;
    float dropImpulse;
    float crossfader;
    int   morphMode;

    float overlayOpacity;
    int   overlayBlendMode;
    int   proceduralKind;
    float proceduralOpacity;

    int   proceduralBlendMode;
    float feedbackDecay;
    float feedbackZoom;
    float feedbackRotation;

    float crtIntensity;
    float scanlineDensity;
    float curvature;
    float bloomAmount;

    float glitchAmount;
    float liquidWarp;
    float chromaticAberration;
    float kaleidoscopeSlices;

    float strobeIntensity;
    float invertAmount;
    float zoomPunch;
    float masterDimmer;

    float macroX;
    float macroY;
    float resolutionX;
    float resolutionY;

    int   hasDeckA;
    int   hasDeckB;
    int   hasOverlay;
    int   _pad0;
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

// Zero-VBO full-screen triangle vertex shader (fastest possible Metal fullscreen pass)
vertex VertexOut fullscreen_vertex(uint vid [[vertex_id]]) {
    float2 pos[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    float2 uv[3] = {
        float2(0.0, 1.0),
        float2(2.0, 1.0),
        float2(0.0, -1.0)
    };
    VertexOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = uv[vid];
    return out;
}

// MARK: - Math, Noise & Color Helpers

static inline float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static inline float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash12(i + float2(0.0, 0.0));
    float b = hash12(i + float2(1.0, 0.0));
    float c = hash12(i + float2(0.0, 1.0));
    float d = hash12(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float luminance(float3 c) {
    return dot(c, float3(0.2126, 0.7152, 0.0722));
}

static inline float3 applyBlendMode(float3 base, float3 over, float alpha, int mode) {
    float3 blended = over;
    switch (mode) {
        case 0: // Normal
            blended = over;
            break;
        case 1: // Add
            blended = base + over;
            break;
        case 2: // Screen
            blended = 1.0 - (1.0 - saturate(base)) * (1.0 - saturate(over));
            break;
        case 3: // Multiply
            blended = base * over;
            break;
        case 4: // Difference
            blended = abs(base - over);
            break;
        case 5: // Exclusion
            blended = base + over - 2.0 * base * over;
            break;
        case 6: // Hard Light
            blended = mix(2.0 * base * over, 1.0 - 2.0 * (1.0 - base) * (1.0 - over), step(0.5, over));
            break;
        case 7: { // Luma Key
            float lumaAlpha = smoothstep(0.12, 0.45, luminance(over));
            return mix(base, over, alpha * lumaAlpha);
        }
        default:
            blended = over;
            break;
    }
    return mix(base, blended, alpha);
}

// Fallback generative plasma so first launch looks alive before videos are dropped in
static inline float3 fallbackPlasma(float2 uv, constant FrameUniforms& u) {
    float2 p = uv * 2.0 - 1.0;
    p.x *= u.resolutionX / max(u.resolutionY, 1.0);
    float t = u.beatPosition * 0.65;
    float v1 = sin(p.x * 3.0 + t + u.subBass * 2.0);
    float v2 = cos(p.y * 3.2 - t * 0.8 + u.kick * 2.4);
    float v3 = sin((p.x + p.y) * 2.5 + t * 1.1);
    float v = (v1 + v2 + v3) * 0.333;
    float3 colA = float3(0.06, 0.02, 0.12);
    float3 colB = float3(0.95, 0.22, 0.08) * (0.45 + u.energy * 0.9);
    float3 colC = float3(0.05, 0.72, 0.95) * (0.35 + u.high * 0.8);
    return mix(colA, mix(colB, colC, 0.5 + 0.5 * sin(v * 3.14159 + u.barPhase * 6.2831)), 0.5 + 0.5 * v);
}

// MARK: - Built-in Procedural Audio-Reactive Generators

static inline float4 evaluateProcedural(
    float2 uv,
    constant FrameUniforms& u,
    texture1d<float> waveformTex,
    texture1d<float> spectrumTex,
    sampler linSamp
) {
    if (u.proceduralKind == 0 || u.proceduralOpacity <= 0.001) {
        return float4(0.0);
    }

    float aspect = u.resolutionX / max(u.resolutionY, 1.0);
    float2 p = uv * 2.0 - 1.0;
    p.x *= aspect;

    // 1. CRT Phosphor Oscilloscope
    if (u.proceduralKind == 1) {
        float wf = waveformTex.sample(linSamp, uv.x).r;
        float gain = 0.45 + u.energy * 0.55;
        float dist = abs((uv.y * 2.0 - 1.0) - wf * gain);
        float core = exp(-dist * 75.0);
        float halo = exp(-dist * 14.0) * (0.4 + u.kickOnset * 0.8);
        float3 phosphor = mix(float3(0.10, 1.0, 0.55), float3(1.0, 0.35, 0.10), u.dropImpulse);
        float3 col = phosphor * (core * 1.8 + halo * 0.65);
        return float4(col, saturate(core + halo * 0.7));
    }

    // 2. 3D Perspective Synthwave Grid locked to beatPosition
    if (u.proceduralKind == 2) {
        float horizon = -0.05;
        if (p.y > horizon) {
            // Audio-reactive sun disc above horizon
            float d = length(p - float2(0.0, 0.25));
            float sun = smoothstep(0.32 + u.kickOnset * 0.05, 0.28, d);
            float stripes = smoothstep(0.2, 0.5, fract(p.y * 16.0 - u.beatPhase * 0.5));
            float3 sunCol = mix(float3(1.0, 0.18, 0.35), float3(1.0, 0.78, 0.15), saturate((p.y + 0.05) * 2.0));
            return float4(sunCol * sun * mix(0.35, 1.0, stripes) * 1.3, sun);
        } else {
            float z = 0.65 / max(horizon - p.y, 0.015);
            float x = p.x * z;
            float spec = spectrumTex.sample(linSamp, saturate(abs(p.x) * 0.5)).r;
            float2 gridUV = float2(x * 0.45, z * 0.55 - u.beatPosition * 1.0);
            float2 gridLine = abs(fract(gridUV - 0.5) - 0.5) / max(fwidth(gridUV), float2(0.002));
            float line = 1.0 - min(min(gridLine.x, gridLine.y), 1.0);
            float fade = exp(-z * 0.14);
            float3 col = mix(float3(0.0, 0.85, 1.0), float3(1.0, 0.15, 0.65), spec) * line * fade * (1.2 + u.kick * 0.8);
            return float4(col, line * fade);
        }
    }

    // 3. Radial FFT Spectrum Halo
    if (u.proceduralKind == 3) {
        float r = length(p);
        float angle = atan2(p.y, p.x);
        float normAngle = abs(angle) / 3.14159265;
        float spec = spectrumTex.sample(linSamp, normAngle).r;
        float targetR = 0.38 + spec * 0.38 + u.kickOnset * 0.07;
        float ringDist = abs(r - targetR);
        float glow = exp(-ringDist * 42.0) * 1.5 + exp(-ringDist * 10.0) * 0.45;
        float3 col = mix(float3(0.12, 0.75, 1.0), float3(1.0, 0.25, 0.12), spec + u.dropImpulse * 0.5) * glow;
        return float4(col, saturate(glow));
    }

    // 4. Kick-Driven Reactive Particle Field
    if (u.proceduralKind == 4) {
        float3 accum = float3(0.0);
        for (int i = 0; i < 16; i++) {
            float fi = float(i);
            float angle = fi * 2.39996 + u.beatPosition * 0.22;
            float radius = fract(fi * 0.173 + u.beatPosition * 0.12) * 1.15;
            float2 center = float2(cos(angle), sin(angle)) * radius;
            float d = length(p - center);
            float size = 0.015 + u.kickOnset * 0.025 + (u.subBass * 0.015);
            float spark = smoothstep(size * 3.5, 0.0, d);
            float3 tint = mix(float3(1.0, 0.45, 0.12), float3(0.25, 0.85, 1.0), fract(fi * 0.37));
            accum += tint * spark * (0.9 + u.energy);
        }
        return float4(accum, saturate(luminance(accum)));
    }

    return float4(0.0);
}

// MARK: - Pass 1: Dual-Deck Morph & Overlay Compositor (Linear 16-bit HDR)

fragment float4 composite_decks_fragment(
    VertexOut in [[stage_in]],
    constant FrameUniforms& u [[buffer(0)]],
    texture2d<float> deckATex [[texture(0)]],
    texture2d<float> deckBTex [[texture(1)]],
    texture2d<float> overlayTex [[texture(2)]],
    texture1d<float> waveformTex [[texture(3)]],
    texture1d<float> spectrumTex [[texture(4)]],
    texture2d<float> prevFeedbackTex [[texture(5)]]
) {
    constexpr sampler linSamp(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;

    float3 colA = u.hasDeckA != 0 ? deckATex.sample(linSamp, uv).rgb : fallbackPlasma(uv, u);
    float3 colB = u.hasDeckB != 0 ? deckBTex.sample(linSamp, uv).rgb : fallbackPlasma(uv + float2(0.15, -0.1), u);

    // Dual-deck Video-to-Video Morph / Transition
    float t = saturate(u.crossfader);
    float3 baseCol = colA;

    if (t > 0.0001) {
        if (u.morphMode == 0) {
            // Smoothstep Crossfade
            baseCol = mix(colA, colB, smoothstep(0.0, 1.0, t));
        } else if (u.morphMode == 1) {
            // Luma Wipe
            float lumaB = luminance(colB);
            float mask = smoothstep(t - 0.18, t + 0.18, lumaB);
            baseCol = mix(colA, colB, 1.0 - mask);
        } else if (u.morphMode == 2) {
            // Audio-Reactive Liquid Displacement Melt
            float dispStrength = sin(t * 3.14159265) * (0.14 + u.subBass * 0.16);
            float2 flowA = float2(luminance(colB) - 0.5, valueNoise(uv * 5.0 + u.time) - 0.5) * dispStrength;
            float2 flowB = float2(luminance(colA) - 0.5, valueNoise(uv * 5.0 - u.time) - 0.5) * dispStrength;
            float3 warpedA = u.hasDeckA != 0 ? deckATex.sample(linSamp, uv + flowA).rgb : fallbackPlasma(uv + flowA, u);
            float3 warpedB = u.hasDeckB != 0 ? deckBTex.sample(linSamp, uv - flowB).rgb : fallbackPlasma(uv - flowB, u);
            baseCol = mix(warpedA, warpedB, smoothstep(0.0, 1.0, t));
        } else {
            // Feedback Smear Cut
            float3 smear = prevFeedbackTex.sample(linSamp, uv).rgb;
            float midArc = sin(t * 3.14159265);
            baseCol = mix(mix(colA, colB, smoothstep(0.15, 0.85, t)), smear * 1.15, midArc * 0.65);
        }
    }

    // Layer 2A: ProRes 4444 Alpha Video / Image Overlay
    if (u.hasOverlay != 0 && u.overlayOpacity > 0.001) {
        float4 ov = overlayTex.sample(linSamp, uv);
        baseCol = applyBlendMode(baseCol, ov.rgb, ov.a * u.overlayOpacity, u.overlayBlendMode);
    }

    // Layer 2B: Procedural Audio-Reactive Generator Overlay
    if (u.proceduralKind != 0 && u.proceduralOpacity > 0.001) {
        float4 proc = evaluateProcedural(uv, u, waveformTex, spectrumTex, linSamp);
        baseCol = applyBlendMode(baseCol, proc.rgb, proc.a * u.proceduralOpacity, u.proceduralBlendMode);
    }

    return float4(baseCol, 1.0);
}

// MARK: - Pass 2: Ping-Pong Feedback Trails & Tunnel Buffer

fragment float4 feedback_fragment(
    VertexOut in [[stage_in]],
    constant FrameUniforms& u [[buffer(0)]],
    texture2d<float> currentTex [[texture(0)]],
    texture2d<float> prevFeedbackTex [[texture(1)]]
) {
    constexpr sampler linSamp(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float3 current = currentTex.sample(linSamp, uv).rgb;

    if (u.feedbackDecay <= 0.001) {
        return float4(current, 1.0);
    }

    float2 centered = uv - 0.5;
    float zoom = 1.0 - u.feedbackZoom;
    float c = cos(u.feedbackRotation);
    float s = sin(u.feedbackRotation);
    float2 rotUV = float2(centered.x * c - centered.y * s, centered.x * s + centered.y * c) * zoom + 0.5;

    // Slight RGB prism separation inside feedback trails for lush analog depth
    float prism = 0.002 + u.energy * 0.003;
    float3 prev;
    prev.r = prevFeedbackTex.sample(linSamp, rotUV + float2(prism, 0.0)).r;
    prev.g = prevFeedbackTex.sample(linSamp, rotUV).g;
    prev.b = prevFeedbackTex.sample(linSamp, rotUV - float2(prism, 0.0)).b;

    float3 blended = max(current, prev * u.feedbackDecay);
    float3 outCol = mix(current, blended, saturate(u.feedbackDecay * 1.15));
    return float4(outCol, 1.0);
}

// MARK: - Pass 3: Master FX Stack (Liquid Warp, Kaleidoscope, Glitch, CRT Analog, Highlight Rolloff, sRGB Encode)

static inline float2 applyCRTCurvature(float2 uv, float curvature) {
    if (curvature <= 0.0001) return uv;
    float2 cc = uv * 2.0 - 1.0;
    float2 offset = abs(cc.yx) * curvature;
    cc = cc + cc * offset * offset;
    return cc * 0.5 + 0.5;
}

// Linear-light highlight rolloff. Identity below the knee, so ordinary video passes through
// unchanged; values above it (bloom, strobe at 2.2, stacked feedback) ease toward 1.0 instead of
// clipping. Continuous with slope 1 at the knee. Linear 1.0 lands at ~0.963 (sRGB ~251/255).
static inline float3 highlightRolloff(float3 x) {
    const float knee = 0.9;
    float3 over = max(x - knee, float3(0.0));
    float3 shoulder = knee + (1.0 - knee) * (1.0 - exp(-over / (1.0 - knee)));
    return select(x, shoulder, x > knee);
}

// Linear light -> sRGB-encoded values for the plain bgra8Unorm output targets. Video is
// decoded through bgra8Unorm_srgb textures (sRGB -> linear) and every pass works in linear
// light, so the output must be encoded again or the display shows linear values as if they
// were encoded (mid-grey 127 came out as ~80).
static inline float3 linearToSRGB(float3 c) {
    c = saturate(c);
    return select(12.92 * c, 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, c > 0.0031308);
}

fragment float4 master_fx_fragment(
    VertexOut in [[stage_in]],
    constant FrameUniforms& u [[buffer(0)]],
    texture2d<float> sceneTex [[texture(0)]]
) {
    constexpr sampler linSamp(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;

    // 1. CRT Barrel Curvature
    uv = applyCRTCurvature(uv, u.curvature * u.crtIntensity);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
        return float4(0.0, 0.0, 0.0, 1.0);
    }

    // 2. Beat / Kick Zoom Punch
    if (u.zoomPunch > 0.0001) {
        uv = (uv - 0.5) / (1.0 + u.zoomPunch) + 0.5;
    }

    // 3. Kaleidoscope Mirror Fold (K.O. II Punch-In FX)
    if (u.kaleidoscopeSlices >= 2.0) {
        float2 c = uv - 0.5;
        float r = length(c);
        float a = atan2(c.y, c.x);
        float slice = 6.2831853 / u.kaleidoscopeSlices;
        a = fmod(a + 6.2831853, slice);
        a = abs(a - slice * 0.5);
        uv = float2(cos(a), sin(a)) * r + 0.5;
    }

    // 4. Audio-Reactive Liquid Displacement Warp
    if (u.liquidWarp > 0.001) {
        float n1 = valueNoise(uv * 6.0 + float2(u.time * 0.8, u.beatPosition * 0.35)) - 0.5;
        float n2 = valueNoise(uv * 6.0 - float2(u.beatPosition * 0.35, u.time * 0.7)) - 0.5;
        uv += float2(n1, n2) * u.liquidWarp * 0.075;
    }

    // 5. VHS / Databend Horizontal Slice Glitch
    float glitchTear = 0.0;
    if (u.glitchAmount > 0.001) {
        float sliceY = floor(uv.y * 28.0);
        float rnd = hash12(float2(sliceY, floor(u.time * 24.0)));
        if (rnd > (1.0 - u.glitchAmount * 0.55)) {
            glitchTear = (hash12(float2(sliceY + 13.0, floor(u.time * 30.0))) - 0.5) * 0.14 * u.glitchAmount;
            uv.x = fract(uv.x + glitchTear);
        }
    }

    // 6. Chromatic Aberration / RGB Split
    float2 radialDir = (uv - 0.5) * (u.chromaticAberration * 1.8) + float2(glitchTear * 0.35, 0.0);
    float3 col;
    col.r = sceneTex.sample(linSamp, uv + radialDir).r;
    col.g = sceneTex.sample(linSamp, uv).g;
    col.b = sceneTex.sample(linSamp, uv - radialDir).b;

    // 7. Soft 4-Tap Phosphor Bloom / Halation (Linear HDR)
    if (u.bloomAmount > 0.001) {
        float2 px = float2(2.5 / max(u.resolutionX, 1.0), 2.5 / max(u.resolutionY, 1.0));
        float3 blur =
            sceneTex.sample(linSamp, uv + float2( px.x,  px.y)).rgb +
            sceneTex.sample(linSamp, uv + float2(-px.x,  px.y)).rgb +
            sceneTex.sample(linSamp, uv + float2( px.x, -px.y)).rgb +
            sceneTex.sample(linSamp, uv + float2(-px.x, -px.y)).rgb;
        blur *= 0.25;
        float3 bright = max(blur - float3(0.42), float3(0.0));
        col += bright * u.bloomAmount * 0.85;
    }

    // 8. Analog CRT Scanlines, RGB Aperture Grille, Hum Bar & Vignette
    if (u.crtIntensity > 0.001) {
        float scan = 0.84 + 0.16 * sin(uv.y * u.scanlineDensity * 3.14159265);
        float grillePhase = fract(in.position.x / 3.0);
        float3 mask = float3(
            smoothstep(0.0, 0.33, grillePhase) * (1.0 - smoothstep(0.33, 0.66, grillePhase)),
            smoothstep(0.33, 0.66, grillePhase) * (1.0 - smoothstep(0.66, 1.0, grillePhase)),
            smoothstep(0.66, 1.0, grillePhase) + (1.0 - smoothstep(0.0, 0.33, grillePhase))
        );
        float3 phosphorMask = mix(float3(1.0), 0.78 + mask * 0.44, u.crtIntensity * 0.55);

        // Subtle rolling 60Hz analog hum bar
        float hum = 1.0 + 0.04 * u.crtIntensity * sin((uv.y - fract(u.time * 0.25)) * 6.2831853);

        // Edge vignette
        float2 vigUV = uv * (1.0 - uv.yx);
        float vig = pow(saturate(vigUV.x * vigUV.y * 16.0), 0.22 * u.crtIntensity);

        col = col * mix(1.0, scan, u.crtIntensity) * phosphorMask * hum * vig;
    }

    // 9. Tape Snow / Grain on Glitch
    if (u.glitchAmount > 0.05) {
        float grain = (hash12(in.position.xy + fract(u.time) * 512.0) - 0.5) * 0.18 * u.glitchAmount;
        col += grain;
    }

    // 10. Beat Strobe & Invert Flash (K.O. II Punch-In FX)
    if (u.strobeIntensity > 0.001) {
        col = mix(col, float3(2.2), u.strobeIntensity);
    }
    if (u.invertAmount > 0.001) {
        col = mix(col, max(float3(1.0) - saturate(col), float3(0.0)), u.invertAmount);
    }

    // 11. Highlight rolloff + Master Dimmer (Blackout) in linear light, then sRGB encode
    col = highlightRolloff(max(col, float3(0.0))) * u.masterDimmer;
    return float4(linearToSRGB(col), 1.0);
}

// MARK: - Pass 4: Zero-Copy Aspect-Preserving Output Blit (HDMI & Control Preview)

fragment float4 blit_output_fragment(
    VertexOut in [[stage_in]],
    texture2d<float> masterTex [[texture(0)]]
) {
    constexpr sampler linSamp(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    return masterTex.sample(linSamp, in.uv);
}
