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
    float glyphAmount;
    float codeAmount;
    float codeCellScale;

    float strobeIntensity;
    float hueFlipAmount;
    float zoomPunch;
    float masterDimmer;

    float macroX;
    float macroY;
    float resolutionX;
    float resolutionY;

    int   hasDeckA;
    int   hasDeckB;
    int   hasOverlay;
    float glyphCellScale;   // was _pad0; same size and position as the Swift struct

    float tileCount;        // TILE copies per side (1 = off)
    float slitScanDepth;    // SLIT-SCAN bottom-row delay in frames (0 = off)
    int   historyNewest;    // frame-history slice written this frame
    int   historyFilled;    // how many history slices hold frames
    int   historyCapacity;
    float typeFlashAmount;  // TYPE FLASH on/off
    float typeFlashSize;    // word width / screen width
    int   typeWordCount;    // slices in the word atlas (0 = none)
    int   sourceKind;       // generative source layer (0 = off)
    float sourceOpacity;
    int   sourceBlendMode;
    float sourceColorRange; // plasma palette: 1 = full sweep, 0 = duotone
    float sourceColorAR;    // plasma palette accent A (sRGB)
    float sourceColorAG;
    float sourceColorAB;
    float sourceColorBR;    // plasma palette accent B (sRGB)
    float sourceColorBG;
    float sourceColorBB;
    float typeFlashUnderText; // 1 = TYPE FLASH drawn into the scene, under GLYPH/CODE/SEGMENT
    float segmentAmount;      // SEGMENT punch-in: 0 = off, 1 = full segment display
    float segmentCellScale;   // SEGMENT cell size at 1080p (1 = 12x20 px)
    float xrayAmount;         // X-RAY punch-in: 0 = off, 1 = full negative
    float xraySmear;          // X-RAY smear length, fraction of the screen height
    int   hasSourceCamera;    // the source layer's camera has a picture (sourceKind 8)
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

static inline float3 srgbToLinear(float3 c) {
    return select(c / 12.92, pow((c + 0.055) / 1.055, float3(2.4)), c > 0.04045);
}

/// Shared palette of the plasma family: maps a field value in [-1, 1] onto dark violet ->
/// (accent A <-> accent B), the two colors chosen in the Control Deck (default orange-red and
/// cyan). The accent pair cycles once per bar; energy and highs brighten them.
/// `sourceColorRange` blends from the full palette (1) to a duotone (0): the field value mapped
/// from near-black to one accent, so the structure keeps its contrast. The duotone uses accent A
/// and accent B on alternate bars.
static inline float3 paletteAccentA(constant FrameUniforms& u) {
    return srgbToLinear(saturate(float3(u.sourceColorAR, u.sourceColorAG, u.sourceColorAB)));
}

static inline float3 paletteAccentB(constant FrameUniforms& u) {
    return srgbToLinear(saturate(float3(u.sourceColorBR, u.sourceColorBG, u.sourceColorBB)));
}

/// The duotone's tint: accent A and accent B on alternate bars.
static inline float3 paletteTint(constant FrameUniforms& u) {
    return fmod(floor(u.beatPosition / 4.0), 2.0) < 1.0 ? paletteAccentA(u) : paletteAccentB(u);
}

/// Accent A / B narrowed by color range: at 0 both are the bar's tint. Every generator that draws
/// its own colors (sources and glitches) uses these, so the whole picture follows the palette.
static inline float3 rangedAccentA(constant FrameUniforms& u) {
    return mix(paletteTint(u), paletteAccentA(u), saturate(u.sourceColorRange));
}

static inline float3 rangedAccentB(constant FrameUniforms& u) {
    return mix(paletteTint(u), paletteAccentB(u), saturate(u.sourceColorRange));
}

/// Re-tints a color toward the duotone as color range drops (keeps its brightness), for
/// effects like RGB splits that would otherwise pull the tint apart into other hues.
static inline float3 rangedRetint(float3 c, constant FrameUniforms& u) {
    float range = saturate(u.sourceColorRange);
    float3 tint = paletteTint(u);
    float3 mono = tint * (luminance(c) / max(luminance(tint), 1e-4));
    return mix(mono, c, range);
}

static inline float3 plasmaPalette(float v, constant FrameUniforms& u) {
    float3 accentA = paletteAccentA(u);
    float3 accentB = paletteAccentB(u);
    float3 colA = float3(0.06, 0.02, 0.12);
    float3 colB = accentA * (0.45 + u.energy * 0.9);
    float3 colC = accentB * (0.35 + u.high * 0.8);
    float3 full = mix(colA, mix(colB, colC, 0.5 + 0.5 * sin(v * 3.14159 + u.barPhase * 6.2831)), 0.5 + 0.5 * v);
    float range = saturate(u.sourceColorRange);
    if (range > 0.999) {
        return full;
    }
    float3 tint = paletteTint(u);
    float k = 0.5 + 0.5 * v;
    float3 mono = tint * mix(0.04, 0.5 + u.energy * 0.9, k * k);
    return mix(mono, full, range);
}

/// Centered, aspect-corrected coordinates: y in [-1, 1].
static inline float2 centeredCoords(float2 uv, constant FrameUniforms& u) {
    float2 p = uv * 2.0 - 1.0;
    p.x *= u.resolutionX / max(u.resolutionY, 1.0);
    return p;
}

// Generative plasma: shown on empty decks so first launch looks alive, and selectable as a generator.
/// The plasma's field value in [-1, 1] (liquid chrome uses it as a height map).
static inline float plasmaValue(float2 uv, constant FrameUniforms& u, float beat) {
    float2 p = centeredCoords(uv, u);
    float t = beat * 0.65;
    float v1 = sin(p.x * 3.0 + t + u.subBass * 2.0);
    float v2 = cos(p.y * 3.2 - t * 0.8 + u.kick * 2.4);
    float v3 = sin((p.x + p.y) * 2.5 + t * 1.1);
    return (v1 + v2 + v3) * 0.333;
}

static inline float3 fallbackPlasma(float2 uv, constant FrameUniforms& u) {
    return plasmaPalette(plasmaValue(uv, u, u.beatPosition), u);
}

// MARK: - Source Generators
//
// The plasma family: these draw their own image, all in the plasma palette. The selected one is
// blended over the decks (`sourceBlendMode`, `sourceOpacity`) before the overlay and the glitch
// generator, so glitches process it like any clip. Plasma (1) is `fallbackPlasma` above.

// 2. Moiré: two drifting ring sources interfere; the product is posterized into hard bands whose
//    count re-rolls every beat. Kicks push the rings outward, sub-bass tightens them.
static inline float3 genMoire(float2 uv, constant FrameUniforms& u) {
    float2 p = centeredCoords(uv, u);
    float t = u.beatPosition;
    float2 c1 = float2(sin(t * 0.31), cos(t * 0.27)) * 0.45;
    float2 c2 = float2(cos(t * 0.23 + 1.7), sin(t * 0.37 + 0.4)) * 0.45;
    float freq = 18.0 + u.subBass * 10.0;
    float r1 = sin(length(p - c1) * freq - t * 2.0 - u.kick * 2.0);
    float r2 = sin(length(p - c2) * freq * 1.07 + t * 1.6);
    float steps = 3.0 + floor(hash12(float2(floor(t), 11.0)) * 4.0);   // 3..6 bands
    float x = 0.5 + 0.5 * r1 * r2;
    float q = min(floor(x * steps), steps - 1.0) / (steps - 1.0);
    return plasmaPalette(q * 2.0 - 1.0, u);
}

// 3. Acid tunnel: a kaleidoscoped polar tunnel flying forward one ring per beat. The mirror count
//    re-rolls every bar; kicks flash the ring edges, drops lurch the camera forward.
static inline float3 genAcidTunnel(float2 uv, constant FrameUniforms& u) {
    float2 p = centeredCoords(uv, u);
    float t = u.beatPosition;
    float r = max(length(p), 1e-3);
    float segs = 3.0 + floor(hash12(float2(floor(t / 4.0), 13.0)) * 5.0);   // 3..7 mirrors
    float seg = 6.2831853 / segs;
    float a = abs(fmod(atan2(p.y, p.x) + 3.14159265 + t * 0.15, seg) - seg * 0.5);
    float z = 0.6 / r + t + u.dropImpulse * 0.5;
    float v = sin(z * 6.2831853) * 0.6 + sin(a * 8.0 + z * 2.0 + t * 0.5) * 0.4;
    float3 col = plasmaPalette(v, u);
    float ring = 1.0 - smoothstep(0.0, 0.06, fract(z));
    col += ring * (0.2 + u.kickOnset * 1.5) * float3(1.0, 0.9, 1.0);
    return col * smoothstep(0.02, 0.45, r);   // vanishing point fades to black
}

// 4. Bad signal: the plasma through a failing tape deck. Horizontal bands slip on 16ths (more on
//    snares and drops), some beats roll vertically, RGB splits apart, dead bands blank out on hats.
static inline float3 genBadSignal(float2 uv, constant FrameUniforms& u) {
    float2 res = float2(u.resolutionX, u.resolutionY);
    float t = u.beatPosition;
    float step16 = floor(t * 4.0);
    float roll = hash12(float2(floor(t), 21.0)) > 0.8 ? fract(t) * 0.35 : 0.0;
    float y = fract(uv.y + roll);
    float band = floor(y * 24.0);
    float slipChance = 0.2 + u.energy * 0.3 + u.snareOnset * 0.4;
    float slip = step(hash12(float2(band, step16 + 5.0)), slipChance)
               * (hash12(float2(band, step16)) - 0.5) * (0.06 + 0.3 * u.snareOnset + 0.4 * u.dropImpulse);
    float2 q = float2(uv.x + slip, y);
    float split = 0.004 + 0.02 * u.snareOnset + abs(slip) * 0.2;
    float3 c = float3(
        fallbackPlasma(q + float2(split, 0.0), u).r,
        fallbackPlasma(q, u).g,
        fallbackPlasma(q - float2(split, 0.0), u).b
    );
    c = rangedRetint(c, u);
    float grain = hash12(floor(uv * res) + fract(u.time) * 113.0);
    c += (grain - 0.5) * 0.08 * (1.0 + u.high);
    float dead = step(0.97 - u.hiHatOnset * 0.06, hash12(float2(band * 3.1, step16)));
    float deadLevel = hash12(float2(band, step16 + 2.0)) > 0.5 ? 1.0 : 0.0;
    return max(mix(c, float3(deadLevel), dead * 0.85), 0.0);
}

static inline float fbm4(float2 p) {
    float v = 0.0;
    float a = 0.5;
    for (int i = 0; i < 4; i++) {
        v += a * valueNoise(p);
        p = p * 2.03 + 17.1;
        a *= 0.5;
    }
    return v;   // ~[0, 0.94], mean ~0.47
}

// 5. Melt field: the plasma palette pushed through a churning flow, like ink in water (two levels
//    of domain warping). Kicks, energy and drops stir it hard; in quiet breakdowns it barely moves.
static inline float3 genMeltField(float2 uv, constant FrameUniforms& u) {
    float2 p = centeredCoords(uv, u) * 1.5;
    float t = u.beatPosition * 0.25;
    float stir = 0.4 + u.energy * 1.4 + u.kick * 1.2 + u.dropImpulse * 1.5;
    float2 q = float2(fbm4(p + float2(0.0, t)), fbm4(p + float2(5.2, 1.3) - t * 0.7));
    float2 r = float2(fbm4(p + q * stir + float2(1.7, 9.2) + t * 0.5),
                      fbm4(p + q * stir + float2(8.3, 2.8) - t * 0.3));
    float v = clamp((fbm4(p + r * stir) - 0.47) * 3.2, -1.0, 1.0);
    float3 col = plasmaPalette(v, u);
    // Bright filaments where the two warp layers disagree: the "ink" edges.
    return col * (0.75 + 0.9 * saturate(length(r - q) * 2.0 - 0.3));
}

static inline float3 hsv2rgb(float3 c) {
    float3 k = fract(c.x + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0;
    return c.z * mix(float3(1.0), saturate(abs(k) - 1.0), c.y);
}

// 6. Corrupt gradient: a slow smooth gradient posterized into dithered bands, where some bands
//    snap to wrong, oversaturated colors like a broken GIF palette. The wrong palette re-rolls each
//    beat and flashes a fresh one on every snare; build-ups and energy corrupt more bands. Some
//    scanline rows read the palette off by one.
static inline float3 genCorruptGradient(float2 uv, constant FrameUniforms& u) {
    float2 p = centeredCoords(uv, u);
    float t = u.beatPosition;
    float g = 0.5 + 0.5 * sin(p.x * 1.3 + p.y * 0.9 + t * 0.4) * cos(p.y * 1.1 - p.x * 0.4 - t * 0.27);
    float levels = 6.0 + floor(hash12(float2(floor(t / 4.0), 51.0)) * 7.0);   // 6..12 per bar
    float2 pix = floor(uv * float2(u.resolutionX, u.resolutionY) / 2.0);       // 2 px dither cells
    g += (hash12(pix) - 0.5) / levels;
    float idx = clamp(floor(g * levels), 0.0, levels - 1.0);

    float row = floor(uv.y * u.resolutionY / 3.0);
    if (hash12(float2(row, floor(t * 4.0))) < 0.04 + u.snareOnset * 0.1) {
        idx = fmod(idx + 1.0, levels);   // misindexed scanline row
    }

    float seed = u.snareOnset > 0.3 ? floor(t * 4.0) + 97.0 : floor(t);
    float corrupt = 0.25 + u.energy * 0.35 + u.buildupTension * 0.3 + u.dropImpulse * 0.3;
    float bandV = (idx + 0.5) / levels * 2.0 - 1.0;
    if (hash12(float2(idx, seed + 3.0)) < corrupt) {
        // Wrong hues scatter around a per-seed anchor; color range narrows the scatter.
        float hue = fract(hash12(float2(seed, 5.0)) + (hash12(float2(idx, seed)) - 0.5) * saturate(u.sourceColorRange));
        float val = 0.55 + 0.45 * hash12(float2(idx, seed + 7.0));
        float3 wild = srgbToLinear(hsv2rgb(float3(hue, 0.9, val)));
        float3 tame = (hash12(float2(idx, seed + 9.0)) > 0.5 ? rangedAccentA(u) : rangedAccentB(u)) * val * 1.3;
        return mix(tame, wild, saturate(u.sourceColorRange));
    }
    return plasmaPalette(bandV, u);
}

// 7. Liquid chrome: the plasma read as a height map and lit like molten metal. The surface
//    reflects a dark/bright chrome horizon tinted by the palette; hi-hats sharpen and flare the
//    specular highlights, sub-bass deepens the relief.
static inline float3 genLiquidChrome(float2 uv, constant FrameUniforms& u) {
    float t = u.beatPosition;
    float e = 2.0 / max(u.resolutionY, 1.0);
    float aspect = u.resolutionX / max(u.resolutionY, 1.0);
    float dx = plasmaValue(uv + float2(e / aspect, 0.0), u, t) - plasmaValue(uv - float2(e / aspect, 0.0), u, t);
    float dy = plasmaValue(uv + float2(0.0, e), u, t) - plasmaValue(uv - float2(0.0, e), u, t);
    float relief = (0.035 + u.subBass * 0.03) / e;
    float3 n = normalize(float3(-dx * relief, -dy * relief, 1.0));
    float3 r = reflect(float3(0.0, 0.0, -1.0), n);
    // Chrome horizon: dark below, palette-tinted sky above, with a hard bright band at the horizon.
    float h = r.y + sin(r.x * 3.0 + t * 0.25) * 0.15;
    float3 ground = mix(paletteTint(u) * 0.03, float3(0.03, 0.01, 0.05), saturate(u.sourceColorRange));
    float3 sky = plasmaPalette(saturate(h * 2.0) * 2.0 - 1.0, u) * 1.2;
    float3 env = mix(ground, sky, smoothstep(-0.05, 0.05, h));
    env += float3(1.0) * exp(-abs(h) * 30.0) * 0.8;
    float3 light = normalize(float3(-0.4, -0.6, 0.7));
    float sharp = mix(40.0, 160.0, saturate(u.hiHatOnset + u.high * 0.5));
    float spec = pow(max(dot(r, light), 0.0), sharp) * (1.5 + u.hiHatOnset * 4.0);
    return env * 0.85 + spec;
}

/// Blends the selected source generator over `col` (no-op when the source layer is off).
static inline float3 applySource(
    float3 col, float2 uv, constant FrameUniforms& u, texture2d<float> cameraTex, sampler s
) {
    if (u.sourceKind == 0 || u.sourceOpacity <= 0.001) {
        return col;
    }
    float3 src;
    switch (u.sourceKind) {
        case 8:
            // A live camera; nothing until its first frame.
            if (u.hasSourceCamera == 0) { return col; }
            src = cameraTex.sample(s, uv).rgb;
            break;
        case 1: src = fallbackPlasma(uv, u); break;
        case 2: src = genMoire(uv, u); break;
        case 3: src = genAcidTunnel(uv, u); break;
        case 4: src = genBadSignal(uv, u); break;
        case 5: src = genMeltField(uv, u); break;
        case 6: src = genCorruptGradient(uv, u); break;
        case 7: src = genLiquidChrome(uv, u); break;
        default: return col;
    }
    return applyBlendMode(col, src, u.sourceOpacity, u.sourceBlendMode);
}

// MARK: - Glitch Generators
//
// Audio-reactive processors that break the image instead of drawing on top of it. Each takes the
// composited scene and returns a processed color; `proceduralOpacity` mixes clean -> glitched.
// Palette colors are authored in sRGB and linearized, since the pipeline works in linear light.

static inline float2 hash22(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

/// The two decks mixed by the crossfader (morph modes ignored), or the fallback plasma, with the
/// source layer on top, so glitches that resample the scene also process the source.
static inline float3 sampleScene(
    float2 uv, constant FrameUniforms& u,
    texture2d<float> deckA, texture2d<float> deckB, texture2d<float> sourceCamera, sampler s
) {
    float3 a = u.hasDeckA != 0 ? deckA.sample(s, uv).rgb : fallbackPlasma(uv, u);
    float3 b = u.hasDeckB != 0 ? deckB.sample(s, uv).rgb : fallbackPlasma(uv + float2(0.15, -0.1), u);
    return applySource(mix(a, b, smoothstep(0.0, 1.0, saturate(u.crossfader))), uv, u, sourceCamera, s);
}

// 1. Datamosh: blocks keep dragging the previous frame along a motion vector, like P-frames applied
//    to stale pixels. Re-rolled every 16th note; kicks, snares and drops raise the hit rate.
static inline float3 genDatamosh(
    float2 uv, float3 baseCol, constant FrameUniforms& u,
    texture2d<float> prevTex, sampler s
) {
    float2 res = float2(u.resolutionX, u.resolutionY);
    float step16 = floor(u.beatPosition * 4.0);
    float blockPx = mix(24.0, 72.0, hash12(float2(step16, 7.0)));
    float2 block = floor(uv * res / blockPx);
    float hitRate = 0.10 + u.kickOnset * 0.45 + u.snareOnset * 0.40 + u.dropImpulse * 0.60 + u.buildupTension * 0.20;
    if (hash12(block + step16 * 17.31) > hitRate) {
        return baseCol;
    }
    float2 motion = (hash22(block + step16 * 3.7) - 0.5) * (0.025 + 0.08 * u.energy + 0.10 * u.dropImpulse);
    if (hash12(block * 1.37 + step16) < 0.25) {
        motion = float2(0.0);  // frozen block: a dropped keyframe
    }
    float2 suv = uv + motion;
    float split = 0.003 + 0.006 * u.snareOnset;
    return float3(
        prevTex.sample(s, suv + float2(split, 0.0)).r,
        prevTex.sample(s, suv).g,
        prevTex.sample(s, suv - float2(split, 0.0)).b
    );
}

static inline float bayer4(float2 cell) {
    const int m[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
    int x = int(cell.x) & 3;
    int y = int(cell.y) & 3;
    return (float(m[y * 4 + x]) + 0.5) / 16.0;
}

// 2. Bitcrush: chunky pixels, ordered dither, gradient-mapped onto a five-color palette (near-black, the two palette accents, pale accent A, white)
//    that rotates every bar. Pixel size jumps on the beat; snares tear horizontal strips.
static inline float3 genBitcrush(
    float2 uv, constant FrameUniforms& u,
    texture2d<float> deckA, texture2d<float> deckB, texture2d<float> sourceCamera, sampler nearSamp
) {
    float2 res = float2(u.resolutionX, u.resolutionY);
    const float sizes[5] = { 4.0, 6.0, 8.0, 12.0, 16.0 };
    float px = sizes[int(hash12(float2(floor(u.beatPosition), 3.1)) * 4.999)] * (1.0 + u.dropImpulse * 2.0);

    // Snare tears: random horizontal bands slide sideways with an RGB split.
    float band = floor(uv.y * res.y / 18.0);
    float tearChance = u.snareOnset * 0.5 + u.dropImpulse * 0.3;
    float tear = step(hash12(float2(band, floor(u.beatPosition * 4.0))), tearChance);
    float2 tuv = uv + float2(tear * (hash12(float2(band, 9.0)) - 0.5) * 0.2, 0.0);

    float2 cell = floor(tuv * res / px);
    float2 cuv = (cell + 0.5) * px / res;
    float split = tear * 0.01;
    float3 c = float3(
        sampleScene(cuv + float2(split, 0.0), u, deckA, deckB, sourceCamera, nearSamp).r,
        sampleScene(cuv, u, deckA, deckB, sourceCamera, nearSamp).g,
        sampleScene(cuv - float2(split, 0.0), u, deckA, deckB, sourceCamera, nearSamp).b
    );

    // Perceptual luminance + dither -> palette index.
    float l = pow(saturate(luminance(c)), 1.0 / 2.2) + (bayer4(cell) - 0.5) * 0.25;
    // Near-black, the two palette accents, a pale accent A, white (linear).
    float3 a = rangedAccentA(u);
    float3 b = rangedAccentB(u);
    const float3 palette[5] = {
        mix(paletteTint(u) * 0.01, srgbToLinear(float3(0.043, 0.016, 0.094)), saturate(u.sourceColorRange)),
        a,
        b,
        mix(a, float3(1.0), 0.5),
        float3(1.0)
    };
    int idx = clamp(int(saturate(l) * 4.999), 0, 4);
    // Rotate the three accent colors every bar; keep black and white anchored.
    if (idx >= 1 && idx <= 3) {
        idx = 1 + (idx - 1 + int(floor(u.beatPosition / 4.0))) % 3;
    }
    return palette[idx];
}

// 3. Pixel drip: bright pixels smear into streaks like a pixel sort. Streak length per column comes
//    from the spectrum; the direction flips between down and sideways every bar.
static inline float3 genPixelDrip(
    float2 uv, float3 baseCol, constant FrameUniforms& u,
    texture2d<float> deckA, texture2d<float> deckB, texture2d<float> sourceCamera,
    texture1d<float> spectrumTex, sampler s
) {
    float2 res = float2(u.resolutionX, u.resolutionY);
    bool sideways = hash12(float2(floor(u.beatPosition / 4.0), 5.0)) > 0.5;
    float2 dir = sideways ? float2(1.0, 0.0) : float2(0.0, 1.0);   // uv.y grows downward

    // Quantize the across-streak coordinate to 4 px columns so streaks have hard edges.
    float across = sideways ? uv.y : uv.x;
    float acrossPx = sideways ? res.y : res.x;
    float column = (floor(across * acrossPx / 4.0) * 4.0 + 2.0) / acrossPx;
    float spec = spectrumTex.sample(s, column).r;
    float len = 0.04 + spec * 0.35 + u.energy * 0.15 + u.dropImpulse * 0.2;
    float threshold = mix(0.60, 0.25, saturate(u.energy + u.buildupTension * 0.5));

    float3 best = baseCol;
    float bestScore = luminance(baseCol);
    for (int i = 1; i <= 16; i++) {
        float t = float(i) / 16.0;
        float3 c = sampleScene(uv - dir * t * len, u, deckA, deckB, sourceCamera, s);
        float l = luminance(c);
        float score = l * (1.0 - t * 0.6);
        if (l > threshold && score > bestScore) {
            bestScore = score;
            best = c * (1.0 - t * 0.45);
        }
    }
    return best;
}

// 4. Sparkle: four-point glints. A fine layer twinkles on hi-hats, a coarse layer flashes big stars
//    on kicks. Pushed above 1.0 so bloom catches them.
static inline float3 starGlint(float2 d, float size, float rotate45) {
    if (rotate45 > 0.5) {
        d = float2(d.x + d.y, d.y - d.x) * 0.70710678;
    }
    float2 ad = abs(d);
    float spikes = exp(-ad.x / (size * 0.12)) * exp(-ad.y / (size * 2.5))
                 + exp(-ad.y / (size * 0.12)) * exp(-ad.x / (size * 2.5));
    float core = exp(-length(d) / (size * 0.35));
    return float3(spikes, core, 0.0);
}

static inline float3 genSparkle(float2 uv, float3 baseCol, constant FrameUniforms& u) {
    float aspect = u.resolutionX / max(u.resolutionY, 1.0);
    float2 p = float2(uv.x * aspect, uv.y);
    float3 add = float3(0.0);
    const float3 pink = rangedAccentA(u);   // palette accents (were fixed hot pink / cyan)
    const float3 cyan = rangedAccentB(u);

    for (int layer = 0; layer < 2; layer++) {
        bool big = layer == 1;
        float cells = big ? 3.5 : 9.0;
        float rate = big ? 1.0 : 4.0;            // re-roll per beat / per 16th
        float trigger = big ? (u.kickOnset + u.dropImpulse) : (u.hiHatOnset + u.high * 0.3);
        float chance = big ? (0.12 + trigger * 0.7) : (0.22 + trigger * 0.6);
        float size = big ? 0.018 * (1.0 + min(trigger, 1.0) * 0.6) : 0.006;
        float2 g = p * cells;
        float2 home = floor(g);
        int reach = big ? 1 : 0;                 // big stars spill into neighbouring cells
        for (int oy = -reach; oy <= reach; oy++) {
            for (int ox = -reach; ox <= reach; ox++) {
                float2 id = home + float2(ox, oy);
                float2 rnd = hash22(id + float(layer) * 31.7);
                float stepIdx = floor(u.beatPosition * rate + rnd.y);
                if (hash12(id + stepIdx * 5.13) > chance) {
                    continue;
                }
                float life = 1.0 - fract(u.beatPosition * rate + rnd.y);   // decays through the step
                float2 d = (g - (id + 0.2 + rnd * 0.6)) / cells;
                float3 sc = starGlint(d, size, rnd.x);
                float3 tint = mix(pink, cyan, step(0.5, rnd.y));
                add += (mix(tint, float3(1.0), 0.35) * sc.x + float3(1.0) * sc.y) * life * life * (big ? 2.4 : 1.6);
            }
        }
    }
    return baseCol + add;
}

// 5. Window cascade: copies of the scene pop up as a staircase of retro desktop windows, one per
//    8th note, resetting each bar. Drops add extra windows.
static inline float3 genWindowCascade(
    float2 uv, float3 baseCol, constant FrameUniforms& u,
    texture2d<float> deckA, texture2d<float> deckB, texture2d<float> sourceCamera, sampler s
) {
    float2 res = float2(u.resolutionX, u.resolutionY);
    float bar = floor(u.beatPosition / 4.0);
    int count = 1 + int(floor(fract(u.beatPosition / 4.0) * 8.0)) + int(u.dropImpulse * 4.0);
    count = min(count, 12);
    float2 origin = 0.08 + hash22(float2(bar, 2.0)) * float2(0.16, 0.12);
    float2 stride = float2(0.034, 0.042) * float2(hash12(float2(bar, 4.0)) > 0.5 ? 1.0 : -1.0, 1.0);
    if (stride.x < 0.0) {
        origin.x += 0.42;
    }
    float2 size = float2(0.44, 0.44);
    float2 onePx = 1.0 / (size * res);
    const float3 pink = rangedAccentA(u);   // palette accents (were fixed hot pink / cyan)
    const float3 cyan = rangedAccentB(u);

    float3 col = baseCol;
    for (int k = 0; k < 12; k++) {
        if (k >= count) {
            break;
        }
        float2 tl = origin + stride * float(k);
        // Hard drop shadow, 6 px down-right.
        float2 shadowLocal = (uv - tl - 6.0 / res) / size;
        if (all(shadowLocal >= 0.0) && all(shadowLocal <= 1.0)) {
            col *= 0.2;
        }
        float2 local = (uv - tl) / size;
        if (any(local < 0.0) || any(local > 1.0)) {
            continue;
        }
        const float titleH = 0.075;
        float3 w;
        if (local.y < titleH) {
            w = mix(pink, cyan, local.x);
            // Three square buttons at the right end of the title bar.
            float fromRight = (1.0 - local.x) / onePx.x;   // px from the right edge
            float fromTop = local.y / onePx.y;             // px from the top edge
            float titlePx = titleH / onePx.y;
            float slot = fmod(fromRight - 6.0, 22.0);
            if (fromRight > 6.0 && fromRight < 72.0 && slot < 14.0 && fromTop > 6.0 && fromTop < titlePx - 6.0) {
                w = float3(1.0);
            }
        } else {
            float2 content = float2(local.x, (local.y - titleH) / (1.0 - titleH));
            w = sampleScene(content, u, deckA, deckB, sourceCamera, s) * (0.55 + 0.45 * float(k + 1) / float(count));
        }
        // 2 px light frame.
        float2 edge = min(local, 1.0 - local) / onePx;
        if (min(edge.x, edge.y) < 2.0) {
            w = float3(0.92);
        }
        col = w;
    }
    return col;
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
    texture2d<float> prevFeedbackTex [[texture(5)]],
    texture2d<float> sourceCameraTex [[texture(6)]]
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

    // Layer 1B: Generative source layer (plasma family)
    baseCol = applySource(baseCol, uv, u, sourceCameraTex, linSamp);

    // Layer 2A: ProRes 4444 Alpha Video / Image Overlay
    if (u.hasOverlay != 0 && u.overlayOpacity > 0.001) {
        float4 ov = overlayTex.sample(linSamp, uv);
        baseCol = applyBlendMode(baseCol, ov.rgb, ov.a * u.overlayOpacity, u.overlayBlendMode);
    }

    // Layer 2B: Glitch generator (processes the scene; opacity mixes clean -> glitched)
    if (u.proceduralKind != 0 && u.proceduralOpacity > 0.001) {
        constexpr sampler nearSamp(mag_filter::nearest, min_filter::nearest, address::clamp_to_edge);
        float3 glitched = baseCol;
        switch (u.proceduralKind) {
            case 1: glitched = genDatamosh(uv, baseCol, u, prevFeedbackTex, linSamp); break;
            case 2: glitched = genBitcrush(uv, u, deckATex, deckBTex, sourceCameraTex, nearSamp); break;
            case 3: glitched = genPixelDrip(uv, baseCol, u, deckATex, deckBTex, sourceCameraTex, spectrumTex, linSamp); break;
            case 4: glitched = genSparkle(uv, baseCol, u); break;
            case 5: glitched = genWindowCascade(uv, baseCol, u, deckATex, deckBTex, sourceCameraTex, linSamp); break;
            default: break;
        }
        baseCol = mix(baseCol, glitched, u.proceduralOpacity);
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

// MARK: - Pass 3: Master FX Stack (Liquid Warp, Glitch, Code, CRT Analog, Hue Flip, Highlight Rolloff, sRGB Encode)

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

// MARK: - GLYPH punch-in

// 5x6 bitmap glyphs, sorted by ink coverage (sparse -> dense) so brightness picks the glyph:
//   space . : - ; ( + / < > _ = 1 { * x % 8 0 # $ @ and a solid block.
// Bit (row * 5 + col) is set when the pixel is lit, row 0 at the top, col 0 on the left.
constant uint kCodeGlyphs[23] = {
    0x00000000u, 0x08000000u, 0x00400080u, 0x00003800u, 0x00220004u, 0x00821088u, 0x00023880u,
    0x00111110u, 0x00820888u, 0x00222082u, 0x3E000000u, 0x000701C0u, 0x00E210C4u, 0x00C2188Cu,
    0x000ABAA0u, 0x22A22A20u, 0x019D1173u, 0x00E8BA2Eu, 0x00E9D72Eu, 0x00AFABEAu, 0x08FA38BEu,
    0x1C1EF62Eu, 0x3FFFFFFFu
};

// How much of the cell's own colour fills the gaps between glyph dots, for a glyph size (pixel
// size at 1080p) between 1 and `largest`. Small glyphs on pure black read as noise at full size
// on the TV (the downscaled preview hides this, as it averages each cell back into its colour),
// so the finest sizes keep a dim copy of the picture behind the glyphs; the largest are pure text.
static inline float glyphBackfill(float cellScale, float largest) {
    float t = saturate((max(cellScale, 1.0) - 1.0) / max(largest - 1.0, 1.0));
    return 0.38 * (1.0 - t) * (1.0 - t);
}

// The scene as a glitchy glyph field: one glyph per cell picked by brightness, drawn in the cell's own
// hue. Rows slip sideways like a scrolling terminal on 16ths (more on kicks and drops), and random
// cells corrupt into pink/cyan glyphs on snares and hats.
static inline float3 glyphField(
    float2 fragPx, constant FrameUniforms& u, texture2d<float> sceneTex, sampler s
) {
    float2 res = float2(u.resolutionX, u.resolutionY);
    // Glyph pixel size from pad pressure (1...8 at 1080p, scaled with resolution, whole pixels).
    float scale = max(1.0, round(max(u.glyphCellScale, 1.0) * res.y / 1080.0));
    float2 cellPx = float2(6.0, 8.0) * scale;            // 5x6 glyph + 1 px gap + 2 px leading
    float step16 = floor(u.beatPosition * 4.0);
    float2 gridCell = floor(fragPx / cellPx);
    float2 cell = gridCell;

    float slipChance = 0.10 + u.kickOnset * 0.25 + u.dropImpulse * 0.40;
    if (hash12(float2(cell.y, step16)) < slipChance) {
        cell.x += floor((hash12(float2(cell.y, step16 + 3.0)) - 0.5) * 24.0);
    }

    float3 c = sceneTex.sample(s, (cell + 0.5) * cellPx / res).rgb;
    float l = pow(saturate(luminance(c)), 1.0 / 2.2);
    int idx = clamp(int(l * 22.0 + 0.5), 0, 22);

    float corruptChance = 0.04 + u.snareOnset * 0.15 + u.hiHatOnset * 0.05 + u.dropImpulse * 0.2;
    float corruptRoll = hash12(cell + step16 * 7.13);
    bool corrupted = corruptRoll < corruptChance;
    if (corrupted) {
        idx = 1 + int(hash12(cell * 1.7 + step16) * 21.0);
    }

    float2 local = fragPx - gridCell * cellPx;
    int gx = int(local.x / scale);
    int gy = int(local.y / scale);
    bool lit = gx < 5 && gy < 6 && ((kCodeGlyphs[idx] >> uint(gy * 5 + gx)) & 1u) != 0u;
    if (!lit) {
        float back = corrupted ? 0.0 : glyphBackfill(u.glyphCellScale, 8.0);
        return max(float3(0.003, 0.002, 0.006), c * back);
    }

    float3 ink;
    if (corrupted) {
        ink = srgbToLinear(corruptRoll < corruptChance * 0.5 ? float3(1.0, 0.122, 0.557) : float3(0.094, 0.906, 1.0));
    } else {
        float peak = max(c.r, max(c.g, c.b));
        float3 hue = peak > 1e-4 ? c / peak : float3(1.0);
        ink = mix(float3(1.0), hue, 0.8) * mix(0.18, 1.15, l);
    }
    return ink;
}

// MARK: - CODE punch-in: ASCII art

// 52 printable ASCII characters as 5x6 bitmaps (same bit layout as kCodeGlyphs):
//    .,'`-_=:;!|/\()[]<>^v~+*xocilrnu7LTYJ%&#@08OMWNHBE$
constant int kAsciiGlyphCount = 52;
constant uint kAsciiGlyphs[52] = {
    0x00000000u, 0x08000000u, 0x04400000u, 0x00000084u, 0x00000082u, 0x00003C00u, 0x3E000000u,
    0x000F83E0u, 0x00400080u, 0x00220080u, 0x08021084u, 0x08421084u, 0x02222110u, 0x20820841u,
    0x10410888u, 0x04442082u, 0x1C21084Eu, 0x1C84210Eu, 0x00820888u, 0x00222082u, 0x00004544u,
    0x08A8C400u, 0x0006C800u, 0x084F9080u, 0x000ABAA0u, 0x22A22A20u, 0x1D18B800u, 0x3C10F800u,
    0x1C421804u, 0x1C421086u, 0x0219B400u, 0x2318BC00u, 0x3D18C400u, 0x0842221Fu, 0x3E108421u,
    0x0842109Fu, 0x08421151u, 0x0C94211Cu, 0x019D1173u, 0x2C9A9926u, 0x00AFABEAu, 0x1C16F62Eu,
    0x1D19D72Eu, 0x1D18BA2Eu, 0x1D18C62Eu, 0x2318D771u, 0x23BAC631u, 0x231CD671u, 0x2318FE31u,
    0x1F18BE2Fu, 0x3E10BC3Fu, 0x08FA38BEu
};

// The scene redrawn as ASCII art that still reads as the image. Each 6x8 cell samples the scene on
// the character's 5x6 grid and picks the ASCII character that best matches the patch: by shape
// (Hamming distance to the patch thresholded at its mean) where the patch has contrast, and by ink
// density where it is flat. Characters take the cell's average colour, with brightness scaled so
// the cell's overall brightness matches the source.
static inline float3 asciiCode(
    float2 fragPx, constant FrameUniforms& u, texture2d<float> sceneTex, sampler s
) {
    float2 res = float2(u.resolutionX, u.resolutionY);
    // Glyph pixel size from pad pressure (1...4 at 1080p, scaled with resolution, whole pixels).
    float scale = max(1.0, round(max(u.codeCellScale, 1.0) * res.y / 1080.0));
    float2 cellPx = float2(6.0, 8.0) * scale;
    float2 cellOrigin = floor(fragPx / cellPx) * cellPx;

    float lum[30];
    float3 rgbSum = float3(0.0);
    float sum = 0.0;
    float lo = 1.0;
    float hi = 0.0;
    for (int r = 0; r < 6; r++) {
        for (int c = 0; c < 5; c++) {
            float2 p = cellOrigin + float2((float(c) + 0.5) / 5.0, (float(r) + 0.5) / 6.0) * cellPx;
            float3 rgb = sceneTex.sample(s, p / res).rgb;
            float l = pow(saturate(luminance(rgb)), 1.0 / 2.2);
            lum[r * 5 + c] = l;
            rgbSum += rgb;
            sum += l;
            lo = min(lo, l);
            hi = max(hi, l);
        }
    }
    float mean = sum / 30.0;
    uint pattern = 0u;
    for (int i = 0; i < 30; i++) {
        if (lum[i] > mean) {
            pattern |= 1u << uint(i);
        }
    }

    // Only real edges get shape-matched; gentle gradients use the density ramp, which reads cleaner.
    float contrast = smoothstep(0.12, 0.35, hi - lo);
    float targetInk = mean * 20.0;                       // the densest characters light ~20 pixels
    uint best = 0u;
    float bestScore = 1e9;
    for (int g = 0; g < kAsciiGlyphCount; g++) {
        uint bits = kAsciiGlyphs[g];
        float shapeError = float(popcount(bits ^ pattern));
        float densityError = abs(float(popcount(bits)) - targetInk);
        float score = shapeError * contrast + densityError * (1.2 - 0.6 * contrast);
        if (score < bestScore) {
            bestScore = score;
            best = bits;
        }
    }

    float2 local = fragPx - cellOrigin;
    int gx = int(local.x / scale);
    int gy = int(local.y / scale);
    bool lit = gx < 5 && gy < 6 && ((best >> uint(gy * 5 + gx)) & 1u) != 0u;
    float3 avg = rgbSum / 30.0;
    if (!lit) {
        return max(float3(0.002, 0.002, 0.003), avg * glyphBackfill(u.codeCellScale, 16.0));
    }

    float peak = max(avg.r, max(avg.g, avg.b));
    float3 hue = peak > 1e-4 ? avg / peak : float3(1.0);
    float inkCount = max(float(popcount(best)), 1.0);
    float brightness = clamp(luminance(avg) * 48.0 / inkCount, 0.0, 1.3);   // 48 px per cell
    return mix(float3(1.0), hue, 0.75) * brightness;
}


// MARK: - X-RAY punch-in

// A bright black-and-white negative: texture sharpened so surfaces look etched, then smeared
// along a diagonal (longer on kicks and drops) and inverted with the tones pushed towards white,
// like a scanned photo negative with motion streaks.
static inline float3 xrayNegative(float2 uv, constant FrameUniforms& u, texture2d<float> sceneTex, sampler s) {
    float2 res = float2(u.resolutionX, u.resolutionY);
    float aspect = res.x / max(res.y, 1.0);
    float l = pow(saturate(luminance(sceneTex.sample(s, uv).rgb)), 1.0 / 2.2);

    // Etched texture: unsharp mask against a small blur.
    float2 px = 2.5 / res;
    float blur = 0.0;
    blur += pow(saturate(luminance(sceneTex.sample(s, uv + float2( px.x, 0.0)).rgb)), 1.0 / 2.2);
    blur += pow(saturate(luminance(sceneTex.sample(s, uv + float2(-px.x, 0.0)).rgb)), 1.0 / 2.2);
    blur += pow(saturate(luminance(sceneTex.sample(s, uv + float2(0.0,  px.y)).rgb)), 1.0 / 2.2);
    blur += pow(saturate(luminance(sceneTex.sample(s, uv + float2(0.0, -px.y)).rgb)), 1.0 / 2.2);
    blur *= 0.25;
    float etched = saturate(l + (l - blur) * 2.2);

    // Diagonal smear (down-right), trailing the brightest of what it passes over.
    float len = u.xraySmear * (1.0 + u.kickOnset * 0.8 + u.dropImpulse * 1.2);
    float2 dir = normalize(float2(1.0, 0.75)) * float2(1.0 / aspect, 1.0) * len;
    float jitter = hash12(floor(uv * res / float2(1.0, 3.0)));   // streaky, not smooth
    float smear = 0.0;
    float smearMax = 0.0;
    for (int i = 1; i <= 8; i++) {
        float t = (float(i) - jitter) / 8.0;
        float v = pow(saturate(luminance(sceneTex.sample(s, uv - dir * t).rgb)), 1.0 / 2.2);
        smear += v;
        smearMax = max(smearMax, v * (1.0 - t * 0.6));
    }
    smear /= 8.0;
    float v = mix(etched, max(etched, smearMax), 0.45);
    v = mix(v, smear, 0.2);

    // Negative, pushed high-key: darks become white, brights become mid grey to black.
    float n = 1.0 - v;
    n = pow(saturate(n), 0.65);
    n = saturate((n - 0.08) * 1.12);
    return srgbToLinear(float3(n));
}

// MARK: - SEGMENT punch-in: 14-segment display

// Distance (in character units) to a display segment from a to b with half-thickness t: a bar
// with pointed ends, like the segments of a K.O. II-style alphanumeric LCD.
static inline float segmentDistance(float2 p, float2 a, float2 b, float t) {
    float2 dir = b - a;
    float len = length(dir);
    dir /= max(len, 1e-4);
    float2 q = p - (a + b) * 0.5;
    float along = abs(dot(q, dir));
    float across = abs(dot(q, float2(-dir.y, dir.x)));
    return across + max(along - len * 0.5 + t, 0.0) - t;
}

// The image as a wall of 14-segment display characters: white segments on a black panel, unlit
// segments still faintly visible. Each segment lights from the picture's brightness under it,
// nudged towards edges (brighter than the cell around it), filling like a real display: middle
// bars first, then top and bottom, the sides, the centre verticals and the diagonals last.
// Decimal points blink on kicks.
static inline float3 segmentDisplay(
    float2 fragPx, constant FrameUniforms& u, texture2d<float> sceneTex, sampler s
) {
    float2 res = float2(u.resolutionX, u.resolutionY);
    float scale = max(1.0, round(max(u.segmentCellScale, 1.0) * res.y / 1080.0));
    float2 cellPx = float2(12.0, 20.0) * scale;
    float2 cell = floor(fragPx / cellPx);
    float2 cellOrigin = cell * cellPx;

    // Character space: x 0...1, y 0...2 (y down), sitting a little left of centre for the dot.
    float unit = min(cellPx.x * 0.60, cellPx.y * 0.41);
    float2 charOrigin = cellOrigin + float2(cellPx.x * 0.12, (cellPx.y - unit * 2.0) * 0.5);
    float2 p = (fragPx - charOrigin) / unit;

    // a, b, c, d, e, f, g1, g2, h, i, j, k, l, m (top, right top, right bottom, bottom, left
    // bottom, left top, middle left, middle right, diagonal top-left, centre top, diagonal
    // top-right, diagonal bottom-left, centre bottom, diagonal bottom-right).
    const float g = 0.10;   // gap between segments
    float2 A[14] = {
        float2(0.0, 0.0), float2(1.0, 0.0), float2(1.0, 1.0), float2(0.0, 2.0), float2(0.0, 1.0),
        float2(0.0, 0.0), float2(0.0, 1.0), float2(0.5, 1.0), float2(0.0, 0.0), float2(0.5, 0.0),
        float2(1.0, 0.0), float2(0.5, 1.0), float2(0.5, 1.0), float2(0.5, 1.0)
    };
    float2 B[14] = {
        float2(1.0, 0.0), float2(1.0, 1.0), float2(1.0, 2.0), float2(1.0, 2.0), float2(0.0, 2.0),
        float2(0.0, 1.0), float2(0.5, 1.0), float2(1.0, 1.0), float2(0.5, 1.0), float2(0.5, 1.0),
        float2(0.5, 1.0), float2(0.0, 2.0), float2(0.5, 2.0), float2(1.0, 2.0)
    };
    // Brightness each segment needs before it lights (the display's fill order).
    const float threshold[14] = {
        0.30, 0.45, 0.45, 0.30, 0.45, 0.45, 0.15, 0.15, 0.75, 0.60, 0.75, 0.75, 0.60, 0.75
    };

    float lum[14];
    float3 rgbSum = float3(0.0);
    float mean = 0.0;
    for (int i = 0; i < 14; i++) {
        float2 mid = charOrigin + (A[i] + B[i]) * 0.5 * unit;
        float3 rgb = sceneTex.sample(s, mid / res).rgb;
        lum[i] = pow(saturate(luminance(rgb)), 1.0 / 2.2);
        rgbSum += rgb;
        mean += lum[i];
    }
    mean /= 14.0;

    // Nearest segment to this pixel, and whether it is lit.
    float t = 0.075;
    float best = 1e9;
    int nearest = -1;
    for (int i = 0; i < 14; i++) {
        float2 dir = normalize(B[i] - A[i]);
        float d = segmentDistance(p, A[i] + dir * g, B[i] - dir * g, t);
        if (d < best) {
            best = d;
            nearest = i;
        }
    }
    float coverage = saturate(0.5 - best * unit);   // anti-aliased edge, in pixels

    // Decimal point, bottom right.
    float dot = length(p - float2(1.28, 1.93)) - 0.09;
    float dotCover = saturate(0.5 - dot * unit);
    float step16 = floor(u.beatPosition * 4.0);
    bool dotLit = hash12(cell + step16 * 3.1) < u.kickOnset * 0.35 + u.dropImpulse * 0.3;

    float3 panel = float3(0.004, 0.004, 0.005);
    float3 ghost = float3(0.014, 0.014, 0.016);
    float3 avg = rgbSum / 14.0;
    float peak = max(avg.r, max(avg.g, avg.b));
    float3 hue = peak > 1e-4 ? avg / peak : float3(1.0);
    float3 ink = mix(float3(1.0), hue, 0.3) * mix(0.55, 1.2, mean);

    float3 col = panel;
    if (nearest >= 0) {
        float l = lum[nearest];
        bool lit = l + (l - mean) * 1.5 > threshold[nearest];
        col = mix(col, lit ? ink : ghost, coverage);
    }
    col = mix(col, dotLit ? ink : ghost, dotCover);
    return col;
}

// MARK: - Frame history + scene punch-ins (TILE, SLIT-SCAN), before the master FX stack

// Copies the scene into one slice of the downscaled frame history (for SLIT-SCAN).
fragment float4 history_copy_fragment(
    VertexOut in [[stage_in]],
    texture2d<float> sceneTex [[texture(0)]]
) {
    constexpr sampler linSamp(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    return float4(sceneTex.sample(linSamp, in.uv).rgb, 1.0);
}

// Reshapes the scene before the master FX, so CODE, GLYPH, RGB split etc. act on the result.
// TYPE FLASH: one word per beat from the atlas, slamming in big and snapping to size, jittering
// on 16ths, with hot-pink / cyan offset copies behind it.
static inline float3 applyTypeFlash(
    float3 col, float2 fragPx, constant FrameUniforms& u, texture2d_array<float> typeAtlas, sampler linSamp
) {
    if (u.typeFlashAmount <= 0.001 || u.typeWordCount <= 0) {
        return col;
    }
    float beat = max(u.beatPosition, 0.0);
    uint word = uint(floor(beat)) % uint(u.typeWordCount);
    float slam = 1.0 + 0.35 * exp(-fract(beat) * 10.0);
    float2 res = float2(u.resolutionX, u.resolutionY);
    float2 size = float2(u.typeFlashSize * res.x * slam, 0.0);
    size.y = size.x * 0.25;   // atlas slices are 4:1
    float2 jitter = (hash22(float2(floor(beat * 4.0), 7.0)) - 0.5) * res.y * 0.012;
    float2 tuv = (fragPx - (res * 0.5 - size * 0.5 + jitter)) / size;
    if (all(tuv >= 0.0) && all(tuv <= 1.0)) {
        float2 off = float2(0.006, 0.0);
        float a = typeAtlas.sample(linSamp, tuv, word).r;
        float ap = typeAtlas.sample(linSamp, tuv + off, word).r;
        float ac = typeAtlas.sample(linSamp, tuv - off, word).r;
        col = mix(col, srgbToLinear(float3(1.0, 0.122, 0.557)) * 1.2, ap * 0.9 * u.typeFlashAmount);
        col = mix(col, srgbToLinear(float3(0.094, 0.906, 1.0)) * 1.2, ac * 0.9 * u.typeFlashAmount);
        col = mix(col, float3(1.3), a * u.typeFlashAmount);
    }
    return col;
}

// TILE: the image repeats as an n×n grid; on alternate beats odd rows slide half a tile sideways
// and odd columns half a tile down, a few tiles mirror per bar, with thin dark gaps.
// SLIT-SCAN: each row comes from a slightly earlier frame (top live, bottom oldest), so motion
// bends and melts.
fragment float4 punch_prefx_fragment(
    VertexOut in [[stage_in]],
    constant FrameUniforms& u [[buffer(0)]],
    texture2d<float> sceneTex [[texture(0)]],
    texture2d_array<float> history [[texture(1)]],
    texture2d_array<float> typeAtlas [[texture(2)]]
) {
    constexpr sampler linSamp(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float gap = 1.0;

    if (u.tileCount > 1.01) {
        float n = u.tileCount;
        float beat = floor(max(u.beatPosition, 0.0));
        float2 g = uv * n;
        float rowOdd = fmod(floor(g.y), 2.0);
        g.x += rowOdd * 0.5 * fmod(beat, 2.0);
        float colOdd = fmod(floor(g.x), 2.0);
        g.y += colOdd * 0.5 * fmod(floor(beat / 2.0), 2.0);
        float2 cell = floor(g);
        float2 local = fract(g);
        if (hash12(cell + floor(beat / 4.0) * 17.0) > 0.8) {
            local.x = 1.0 - local.x;
        }
        float2 tilePx = float2(u.resolutionX, u.resolutionY) / n;
        float2 edge = min(local, 1.0 - local) * tilePx;
        gap = smoothstep(0.5, 1.5, min(edge.x, edge.y)) * 0.92 + 0.08;
        uv = local;
    }

    float3 col = sceneTex.sample(linSamp, uv).rgb;

    if (u.slitScanDepth > 0.5 && u.historyFilled > 1 && u.historyCapacity > 0) {
        float delay = min(in.uv.y * u.slitScanDepth, float(u.historyFilled - 1));
        float d0 = floor(delay);
        int cap = u.historyCapacity;
        int i0 = (u.historyNewest - int(d0) + cap * 4) % cap;
        int i1 = (i0 - 1 + cap) % cap;
        float3 past = mix(history.sample(linSamp, uv, uint(i0)).rgb,
                          history.sample(linSamp, uv, uint(i1)).rgb, delay - d0);
        // Keep the sharp full-resolution frame for the live rows at the top.
        col = mix(col, past, saturate(delay));
    }

    col *= gap;
    // TYPE FLASH pressed before GLYPH/CODE: into the picture, so they turn the words into glyphs.
    if (u.typeFlashUnderText > 0.5) {
        col = applyTypeFlash(col, in.position.xy, u, typeAtlas, linSamp);
    }
    return float4(col, 1.0);
}

fragment float4 master_fx_fragment(
    VertexOut in [[stage_in]],
    constant FrameUniforms& u [[buffer(0)]],
    texture2d<float> sceneTex [[texture(0)]],
    texture2d_array<float> typeAtlas [[texture(1)]]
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

    // 7a. X-RAY: bright black-and-white negative (under the text punch-ins, like the warps).
    if (u.xrayAmount > 0.001) {
        col = mix(col, xrayNegative(uv, u, sceneTex, linSamp), u.xrayAmount);
    }

    // 7b. Text punch-ins, before CRT so scanlines land on them.
    //     GLYPH: glitchy glyph field. CODE: shape-matched ASCII art of the image.
    if (u.glyphAmount > 0.001) {
        col = mix(col, glyphField(in.position.xy, u, sceneTex, linSamp), u.glyphAmount);
    }
    if (u.codeAmount > 0.001) {
        col = mix(col, asciiCode(in.position.xy, u, sceneTex, linSamp), u.codeAmount);
    }
    if (u.segmentAmount > 0.001) {
        col = mix(col, segmentDisplay(in.position.xy, u, sceneTex, linSamp), u.segmentAmount);
    }

    // 7c. TYPE FLASH on top of everything, unless it was pressed before GLYPH/CODE: then the
    //     scene pass already drew it into the picture, so the words came out as glyphs too.
    if (u.typeFlashUnderText < 0.5) {
        col = applyTypeFlash(col, in.position.xy, u, typeAtlas, linSamp);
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

    // 10. Beat Strobe & Hue Flip (K.O. II Punch-In FX)
    if (u.strobeIntensity > 0.001) {
        col = mix(col, float3(2.2), u.strobeIntensity);
    }
    if (u.hueFlipAmount > 0.001) {
        // Complementary colours at the same luminance: 2Y - c keeps Y exactly, so dark stays dark
        // (a plain 1 - c invert turned dark scenes into a blinding white frame).
        float y = luminance(col);
        float3 flipped = max(2.0 * y - col, float3(0.0));
        col = mix(col, flipped, u.hueFlipAmount);
    }

    // 11. Highlight rolloff + Master Dimmer (Blackout) in linear light, then sRGB encode
    col = highlightRolloff(max(col, float3(0.0))) * u.masterDimmer;
    return float4(linearToSRGB(col), 1.0);
}

// MARK: - Pass 0: Camera framing (crop to the output's shape, mirror, zoom)

struct CameraFitUniforms {
    float2 scale;   // part of the camera picture shown, around its centre; negative x mirrors
};

fragment float4 camera_fit_fragment(
    VertexOut in [[stage_in]],
    constant CameraFitUniforms& fit [[buffer(0)]],
    texture2d<float> cameraTex [[texture(0)]]
) {
    constexpr sampler linSamp(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    return cameraTex.sample(linSamp, 0.5 + (in.uv - 0.5) * fit.scale);
}

// MARK: - Pass 4: Zero-Copy Aspect-Preserving Output Blit (HDMI & Control Preview)

fragment float4 blit_output_fragment(
    VertexOut in [[stage_in]],
    texture2d<float> masterTex [[texture(0)]]
) {
    constexpr sampler linSamp(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    return masterTex.sample(linSamp, in.uv);
}
