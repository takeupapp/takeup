// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The scenes behind Design/DrawSampleShots.swift: ray-marched landscapes and path-traced still lifes.
#include <metal_stdlib>
using namespace metal;

struct Shot {
    float4 eye;        // xyz, field of view (as the half-height at distance 1)
    float4 look;       // xyz, exposure
    float4 sun;        // direction, cloud cover
    float4 tint;       // the sun's colour, haze
    float4 land;       // height, snow line, water level, forest (0 for dunes)
    float4 more;       // scene, seed, seconds into a clip, stars
    uint4 size;        // width, height, first sample, samples this pass
};

// MARK: Noise

static float hash(float2 p) {
    uint2 q = uint2(int2(p)) * uint2(1597334673u, 3812015801u);
    uint n = (q.x ^ q.y) * 1597334673u;
    n ^= n >> 15; n *= 2246822519u; n ^= n >> 13;
    return float(n) / 4294967296.0;
}

static float value(float2 p) {
    float2 i = floor(p), f = p - i;
    f = f * f * f * (f * (f * 6 - 15) + 10);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}

constant float2x2 turn = float2x2(float2(0.8, 0.6), float2(-0.6, 0.8));

static float fbm(float2 p, int octaves) {
    float sum = 0, amp = 0.5;
    for (int i = 0; i < octaves; i++) { sum += amp * value(p); p = turn * p * 2.03 + 17.3; amp *= 0.5; }
    return sum;
}

static float value3(float3 p) {
    float z = floor(p.z), f = p.z - z;
    f = f * f * (3 - 2 * f);
    return mix(value(p.xy + z * 37.7), value(p.xy + (z + 1) * 37.7), f);
}

struct Random {
    uint state;
    float next() {
        state = state * 747796405u + 2891336453u;
        uint w = ((state >> ((state >> 28) + 4)) ^ state) * 277803737u;
        return float((w >> 22) ^ w) / 4294967296.0;
    }
};

// MARK: Landscapes

static float ridges(float2 p, int octaves) {
    float sum = 0, amp = 0.55, carry = 1;
    for (int i = 0; i < octaves; i++) {
        float n = 1 - abs(2 * value(p) - 1);
        n *= n;
        sum += amp * n * carry;
        carry = clamp(n * 1.4, 0.0, 1.0);
        p = turn * p * 2.07 + 9.1;
        amp *= 0.48;
    }
    return sum;
}

static float ground(float2 p, constant Shot &shot, int octaves) {
    float2 q = p + shot.more.y * 31.7;
    if (shot.land.w <= 0) {
        // Dunes: long crests, steep on one side, and wind ripples.
        float2 w = q + 0.5 * float2(fbm(q * 0.7, 3), fbm(q * 0.7 + 40, 3));
        float crest = fract(w.x * 0.5 + 0.35 * fbm(w * 0.45, 3));
        float dune = crest < 0.72 ? smoothstep(0.0, 1.0, crest / 0.72) : smoothstep(1.0, 0.0, (crest - 0.72) / 0.28);
        float h = shot.land.x * (0.75 * dune * (0.4 + fbm(q * 0.3, 2)) + 0.5 * fbm(q * 0.35, 3));
        if (octaves > 7) h += 0.0016 * sin(90 * (q.x + 0.35 * fbm(q * 3, 3)));
        return h;
    }
    float broad = fbm(q * 0.22, 3);
    float h = shot.land.x * ridges(q * 0.34, octaves) * smoothstep(0.22, 0.72, broad) * 1.75;
    return h + 0.1 * fbm(q * 1.7, min(octaves, 5)) - 0.07;
}

/// How far trees stand above the ground.
static float trees(float2 p, float h, constant Shot &shot) {
    if (shot.land.w <= 0) return 0;
    float limit = mix(0.35, 1.0, shot.land.w) * shot.land.y * 0.8;
    float cover = smoothstep(limit, limit * 0.6, h + 0.25 * fbm(p * 3, 3)) * smoothstep(shot.land.z + 0.006, shot.land.z + 0.03, h);
    if (cover <= 0.02) return 0;
    float best = 0;
    float2 g = p * 42;
    float2 cell = floor(g);
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
        float2 c = cell + float2(x, y);
        float r = hash(c + 5.5);
        if (r > cover * 0.95) continue;
        float2 at = c + 0.5 + 0.7 * (float2(hash(c), hash(c + 91)) - 0.5);
        float tall = 0.028 + 0.03 * hash(c + 13);
        best = max(best, tall * (1 - length(g - at) / 0.62));
    }
    return best;
}

static float surface(float2 p, constant Shot &shot, int octaves, bool withTrees) {
    float h = ground(p, shot, octaves);
    return withTrees ? h + trees(p, h, shot) : h;
}

static float3 sky(float3 d, constant Shot &shot, bool withClouds) {
    float3 sun = normalize(shot.sun.xyz);
    float night = shot.more.w;
    float up = max(d.y, 0.0);
    float low = 1 - smoothstep(0.02, 0.5, sun.y);
    float3 zenith = mix(float3(0.13, 0.29, 0.62), float3(0.13, 0.19, 0.42), low);
    float3 horizon = mix(float3(0.58, 0.72, 0.88), shot.tint.rgb * float3(0.85, 0.72, 0.68), low * 0.85);
    float3 c = mix(horizon, zenith, pow(clamp(up * 1.7, 0.0, 1.0), 0.55));
    float toward = max(dot(d, sun), 0.0);
    c += shot.tint.rgb * (0.3 * pow(toward, 6.0) * (0.35 + low) + 0.7 * pow(toward, 90.0) + 18 * smoothstep(0.99972, 0.99990, toward));
    if (night > 0) {
        c = mix(c, float3(0.012, 0.022, 0.055) + float3(0.05, 0.06, 0.09) * exp(-up * 5) + 0.12 * pow(toward, 18.0)
                + 8 * smoothstep(0.99955, 0.99970, toward), night);
        float2 s = float2(atan2(d.x, d.z), asin(clamp(d.y, -1.0, 1.0))) * 330;
        float2 cell = floor(s);
        float bright = hash(cell + 3);
        if (bright > 0.988) {
            float2 at = cell + 0.5 + 0.5 * (float2(hash(cell + 1), hash(cell + 2)) - 0.5);
            c += night * 2.2 * (bright - 0.988) / 0.012 * exp(-9 * length_squared(s - at)) * smoothstep(0.03, 0.2, d.y);
        }
        float band = exp(-7 * pow(dot(d, normalize(float3(0.6, 0.45, -0.5))), 2.0));
        c += night * band * float3(0.035, 0.035, 0.05) * fbm(s * 0.03, 5);
    }
    if (withClouds && shot.sun.w > 0 && d.y > 0.01) {
        float2 p = d.xz / (d.y + 0.09) * 0.9 + shot.more.y * 3.1 + float2(shot.more.z * 0.02, 0);
        float n = fbm(p * float2(0.9, 1.7) + 0.6 * fbm(p * 2, 3), 7);
        float cover = smoothstep(0.78 - 0.5 * shot.sun.w, 0.98 - 0.35 * shot.sun.w, n + 0.12);
        float lit = clamp(0.55 + 2.2 * (n - fbm((p + sun.xz * 0.16) * float2(0.9, 1.7) + 0.6 * fbm(p * 2, 3), 5)), 0.0, 1.3);
        float3 shade = mix(horizon * 0.55 + zenith * 0.35, shot.tint.rgb * 1.15 + 0.12, lit);
        c = mix(c, mix(shade, shade * 0.12, night), cover * smoothstep(0.01, 0.16, d.y) * 0.9);
    }
    return c;
}

static float3 hazed(float3 c, float3 d, float t, float height, constant Shot &shot) {
    float3 sun = normalize(shot.sun.xyz);
    float3 air = sky(normalize(float3(d.x, 0.04, d.z)), shot, false);
    air = min(air, float3(1.3));
    float amount = 1 - exp(-t * shot.tint.w * (0.28 + exp(-max(height - shot.land.z, 0.0) * 7)));
    return mix(c, air * (0.85 + 0.25 * pow(max(dot(d, sun), 0.0), 4.0)), amount);
}

static bool strike(float3 o, float3 d, constant Shot &shot, float reach, int steps, int octaves, thread float &t) {
    float last = t;
    for (int i = 0; i < steps && t < reach; i++) {
        float3 p = o + d * t;
        if (p.y > shot.land.x * 1.6 + 0.3 && d.y > 0) return false;
        float gap = p.y - surface(p.xz, shot, octaves, t < 9);
        if (gap < 0.0004 * t) {
            float a = last, b = t;
            for (int k = 0; k < 8; k++) {
                float m = 0.5 * (a + b);
                float3 q = o + d * m;
                if (q.y < surface(q.xz, shot, octaves, m < 9)) b = m; else a = m;
            }
            t = 0.5 * (a + b);
            return true;
        }
        last = t;
        t += max(gap * 0.33, 0.0009 * (1 + t));
    }
    return false;
}

static float3 paint(float3 p, float3 d, float t, constant Shot &shot) {
    float3 sun = normalize(shot.sun.xyz);
    float e = max(0.0006, 0.00045 * t);
    bool near = t < 9;
    auto h = [&](float2 q) { return surface(q, shot, 11, near); };
    float3 n = normalize(float3(h(p.xz - float2(e, 0)) - h(p.xz + float2(e, 0)), 2 * e, h(p.xz - float2(0, e)) - h(p.xz + float2(0, e))));
    float wide = e * 14;
    auto g = [&](float2 q) { return ground(q, shot, 7); };
    float3 slope = normalize(float3(g(p.xz - float2(wide, 0)) - g(p.xz + float2(wide, 0)), 2 * wide, g(p.xz - float2(0, wide)) - g(p.xz + float2(0, wide))));

    float3 base;
    float patches = fbm(p.xz * 9, 5);
    float wood = 0;
    if (shot.land.w <= 0) {
        base = mix(float3(0.62, 0.36, 0.19), float3(0.74, 0.48, 0.27), patches);
    } else {
        base = mix(float3(0.17, 0.155, 0.145), float3(0.34, 0.31, 0.285), fbm(float2(p.x * 6 + p.z * 3, p.y * 34), 5));
        float grass = smoothstep(0.66, 0.86, slope.y) * smoothstep(shot.land.y * 1.05, shot.land.y * 0.5, p.y);
        base = mix(base, mix(float3(0.09, 0.12, 0.035), float3(0.27, 0.23, 0.08), patches), grass);
        wood = trees(p.xz, ground(p.xz, shot, 11), shot);
        float autumn = step(0.83, hash(floor(p.xz * 42) + 7));
        if (wood > 0.0015 || t >= 9) {
            float far = t >= 9 ? smoothstep(shot.land.y * 0.8, shot.land.y * 0.45, p.y) * grass : 1;
            base = mix(base, mix(float3(0.028, 0.055, 0.026), float3(0.33, 0.17, 0.03), autumn * shot.land.w * 0.8) * (0.7 + 0.6 * patches), far);
        }
        float snow = smoothstep(shot.land.y - 0.06, shot.land.y + 0.12, p.y + 0.22 * (fbm(p.xz * 5, 5) - 0.5)) * smoothstep(0.5, 0.74, slope.y);
        if (wood < 0.0015) base = mix(base, float3(0.86, 0.9, 0.96), snow);
        base = mix(base, float3(0.2, 0.18, 0.15) * (0.7 + 0.5 * patches), smoothstep(shot.land.z + 0.014, shot.land.z, p.y));
    }

    float light = max(dot(n, sun), 0.0);
    if (light > 0) {
        float shadow = 1, s = 0.006 + 0.002 * t;
        for (int i = 0; i < 70 && s < 7; i++) {
            float3 q = p + n * 0.0015 + sun * s;
            float gap = q.y - surface(q.xz, shot, 8, near && s < 0.5);
            shadow = min(shadow, 0.5 + 22 * gap / s);
            if (shadow <= 0) break;
            s += clamp(gap * 0.6, 0.004, 0.25);
        }
        light *= clamp(shadow, 0.0, 1.0);
    }
    float night = shot.more.w;
    float3 fill = mix(float3(0.21, 0.28, 0.42), float3(0.018, 0.026, 0.05), night) * (0.55 + 0.45 * n.y);
    float3 bounce = shot.tint.rgb * 0.07 * (1 - night) * max(0.0, dot(n, normalize(float3(-sun.x, 0.25, -sun.z))));
    float shade = wood > 0 ? 0.45 + 0.55 * smoothstep(0.0, 0.03, wood) : 1;
    return base * (shot.tint.rgb * mix(2.6, 0.28, night) * light + (fill + bounce) * shade);
}

static float waves(float2 p, float time, int octaves, float scale) {
    float sum = 0, amp = 0.5;
    for (int i = 0; i < octaves; i++) {
        float2 dir = float2(cos(0.5 + i * 1.9), sin(0.5 + i * 1.9) * 0.55 + 0.6);
        sum += amp * (1 - abs(sin(dot(p, dir) * scale + time * (1.1 + 0.22 * i) + 2.6 * value(p * scale * 0.45 + i * 7))));
        scale *= 1.75; amp *= 0.52;
    }
    return sum;
}

static float3 landscape(float3 o, float3 d, constant Shot &shot, thread Random &random) {
    float3 sun = normalize(shot.sun.xyz);
    float level = shot.land.z;
    float toWater = d.y < -0.0001 ? (level - o.y) / d.y : 1e9;
    bool sea = shot.more.x > 0.5;
    float t = 0.02;
    float reach = min(60.0, toWater);
    bool hit = !sea && strike(o, d, shot, reach, 420, 10, t);
    if (hit) {
        float3 p = o + d * t;
        return hazed(paint(p, d, t, shot), d, t, p.y, shot);
    }
    if (toWater > 400) return sky(d, shot, true);

    float3 p = o + d * toWater;
    float time = shot.more.z;
    float e = 0.0005 + 0.0006 * toWater;
    float3 n;
    float crest = 0;
    if (sea) {
        float fade = 1 / (1 + 0.05 * toWater);
        auto w = [&](float2 q) { return 0.055 * waves(q, time, 7, 1.3); };
        crest = w(p.xz) / 0.055;
        n = normalize(float3(w(p.xz - float2(e, 0)) - w(p.xz + float2(e, 0)), 2 * e / fade, w(p.xz - float2(0, e)) - w(p.xz + float2(0, e))));
    } else {
        auto w = [&](float2 q) { return 0.00022 * fbm(q * float2(26, 60) + time, 4) + 0.0009 * fbm(q * 2.2, 2); };
        n = normalize(float3(w(p.xz - float2(e, 0)) - w(p.xz + float2(e, 0)), 2 * e * (1 + 0.15 * toWater), w(p.xz - float2(0, e)) - w(p.xz + float2(0, e))));
    }
    float3 r = reflect(d, n);
    r.y = abs(r.y) + 0.002;
    r = normalize(r);
    float3 mirrored;
    float s = 0.01;
    if (!sea && strike(p, r, shot, 40, 260, 9, s)) {
        float3 q = p + r * s;
        mirrored = hazed(paint(q, r, toWater + s, shot), r, s, q.y, shot);
    } else {
        mirrored = sky(r, shot, true);
    }
    mirrored = min(mirrored, float3(sea ? 7 : 4));
    float fresnel = 0.03 + 0.97 * pow(1 - clamp(dot(-d, n), 0.0, 1.0), 5.0);
    float3 body = sea ? mix(float3(0.006, 0.035, 0.05), float3(0.03, 0.13, 0.14), smoothstep(0.35, 0.95, crest)) : float3(0.012, 0.04, 0.045);
    body *= mix(1.0, 0.1, shot.more.w) * (0.5 + 0.9 * shot.tint.rgb);
    if (!sea) {
        float depth = level - ground(p.xz, shot, 9);
        body = mix(float3(0.16, 0.14, 0.1) * (0.6 + 0.8 * fbm(p.xz * 60, 4)) * mix(1.0, 0.06, shot.more.w), body, smoothstep(0.0, 0.035, depth));
    }
    float3 c = mix(body, mirrored, fresnel);
    return hazed(c, d, sea ? toWater * 0.25 : toWater, level, shot);
}

// MARK: Still lifes

struct Hit { float d; int what; };

static float smin(float a, float b, float k) { float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * k * 0.25; }

static Hit nearer(Hit a, float d, int what) { return d < a.d ? Hit{d, what} : a; }

static float fruit(float3 p, float3 at, float r, float squash) {
    p = (p - at) / float3(1, squash, 1);
    float dimple = 0.16 * r * exp(-28 * length_squared(p.xz) / (r * r)) * step(0.0, p.y);
    return (length(p) - r + dimple) * min(1.0, squash) * 0.9;
}

static float lemon(float3 p, float3 at, float r, float a) {
    p -= at;
    float c = cos(a), s = sin(a);
    p = float3(c * p.x - s * p.z, p.y, s * p.x + c * p.z);
    float body = length(p / float3(1.28, 1, 1)) - r;
    return smin(body, length(p - float3(1.3 * r, 0, 0)) - 0.2 * r, 0.35 * r) * 0.75;
}

static float pear(float3 p, float3 at, float r, float lean) {
    p -= at;
    p.x -= lean * p.y * p.y;
    float body = length(p) - r;
    return smin(body, length((p - float3(0, 1.18 * r, 0)) / float3(1, 1.15, 1)) - 0.5 * r, 0.95 * r) * 0.8;
}

static float stalk(float3 p, float3 from, float3 to, float r) {
    float3 a = p - from, b = to - from;
    return length(a - b * clamp(dot(a, b) / dot(b, b), 0.0, 1.0)) - r;
}

static float lathe(float3 p, float bottom, float top, float r, float thick) {
    // A thin open vessel, its wall at `r`.
    float q = abs(length(p.xz) - r) - thick;
    float wall = max(q, max(bottom - p.y, p.y - top));
    return min(wall, max(length(p.xz) - r, abs(p.y - bottom) - thick));
}

// 1 table, 2 wall, 3 ceramic, 4 orange, 5 lemon, 6 pear, 7 stalk, 8 coffee, 9 petal, 10 leaf, 11 dark glaze, 12 cloth
static Hit still(float3 p, int scene) {
    Hit hit = { p.y, 1 };
    hit = nearer(hit, 2.6 - p.z + 0.0, 2);
    if (scene == 2 || scene == 3) {
        // Oranges and lemons in a bowl.
        float3 q = p - float3(0, 0.62, 0);
        float bowl = max(abs(length(q) - 0.62) - 0.018, q.y + 0.2);
        bowl = min(bowl, max(abs(length(p.xz) - 0.2) - 0.03, abs(p.y - 0.02) - 0.02));
        hit = nearer(hit, (bowl - 0.006) * 0.8, 11);
        hit = nearer(hit, fruit(p, float3(-0.2, 0.36, -0.14), 0.2, 0.94), 4);
        hit = nearer(hit, fruit(p, float3(0.2, 0.35, -0.16), 0.205, 0.95), 4);
        hit = nearer(hit, fruit(p, float3(0.02, 0.37, 0.22), 0.21, 0.95), 4);
        hit = nearer(hit, fruit(p, float3(0.03, 0.62, -0.02), 0.195, 0.95), 4);
        hit = nearer(hit, lemon(p, float3(0.76, 0.155, -0.28), 0.155, 0.5), 5);
        hit = nearer(hit, lemon(p, float3(1.02, 0.15, 0.12), 0.15, 2.3), 5);
        hit = nearer(hit, fruit(p, float3(-0.92, 0.19, -0.2), 0.2, 0.95), 4);
    } else if (scene == 4) {
        // Three pears.
        hit = nearer(hit, pear(p, float3(-0.36, 0.25, 0.1), 0.26, 0.1), 6);
        hit = nearer(hit, stalk(p, float3(-0.32, 0.66, 0.1), float3(-0.25, 0.86, 0.08), 0.013), 7);
        hit = nearer(hit, pear(p, float3(0.28, 0.27, 0.0), 0.28, -0.12), 6);
        hit = nearer(hit, stalk(p, float3(0.21, 0.72, 0.0), float3(0.15, 0.92, 0.03), 0.013), 7);
        float3 q = p - float3(-0.02, 0.22, -0.52);
        q = float3(q.y, -q.x, q.z);
        hit = nearer(hit, pear(q, float3(0), 0.225, 0.08), 6);
        hit = nearer(hit, stalk(q, float3(0.03, 0.35, 0), float3(0.06, 0.52, 0.02), 0.012), 7);
    } else if (scene == 5) {
        // Coffee.
        float3 q = p - float3(0, 0.05, 0);
        float r = 0.3 + 0.1 * smoothstep(0.0, 0.5, q.y);
        float cup = max(abs(length(q.xz) - r) - 0.014, max(-q.y + 0.02, q.y - 0.48));
        cup = min(cup, max(length(q.xz) - r, abs(q.y - 0.03) - 0.02));
        float2 ring = float2(length(q.xy - float2(0.46, 0.26)) - 0.13, q.z);
        cup = smin(cup, max(length(ring) - 0.026, 0.385 - length(q.xz)), 0.04);
        hit = nearer(hit, (cup - 0.005) * 0.8, 3);
        hit = nearer(hit, max(length(q.xz) - r + 0.01, abs(q.y - 0.4) - 0.004), 8);
        float dish = max(abs(p.y - 0.035 - 0.12 * smoothstep(0.35, 0.75, length(p.xz))) - 0.014, length(p.xz) - 0.72);
        hit = nearer(hit, dish * 0.75, 3);
        hit = nearer(hit, lemon(p, float3(-1.05, 0.14, 0.75), 0.14, 0.9), 5);
        hit = nearer(hit, lemon(p, float3(-0.72, 0.14, 1.1), 0.14, 2.6), 5);
    } else {
        // Poppies in a vase.
        float y = p.y;
        float r = 0.15 + 0.16 * smoothstep(0.0, 0.3, y) - 0.2 * smoothstep(0.35, 0.8, y) + 0.05 * smoothstep(0.8, 0.95, y);
        float vase = max(abs(length(p.xz) - r) - 0.012, y - 0.95);
        hit = nearer(hit, (vase - 0.004) * 0.6, 11);
        float3 heads[5] = { float3(0.02, 1.95, 0), float3(-0.46, 1.62, 0.12), float3(0.5, 1.68, 0.06), float3(-0.2, 1.4, -0.32), float3(0.27, 1.36, -0.3) };
        for (int i = 0; i < 5; i++) {
            float3 h = heads[i];
            float3 mid = float3(h.x * 0.45, mix(0.8, h.y, 0.55), h.z * 0.4);
            hit = nearer(hit, min(stalk(p, float3(0, 0.6, 0), mid, 0.011), stalk(p, mid, h, 0.010)), 10);
            float3 q = p - h;
            float lean = h.x * 0.8;
            q = float3(cos(lean) * q.x - sin(lean) * q.y, sin(lean) * q.x + cos(lean) * q.y, q.z + 0.25 * q.y);
            if (length(q) > 0.55) { hit = nearer(hit, length(q) - 0.42, 9); continue; }
            float a = atan2(q.z, q.x) + i;
            float rim = 0.23 * (1 + 0.09 * cos(4 * a) + 0.03 * sin(11 * a));
            float cup = abs(length(q - float3(0, 0.23, 0)) - rim - 0.012 * sin(9 * a) * smoothstep(0.0, 0.2, q.y)) - 0.005;
            cup = max(cup, q.y - 0.23 - 0.045 * cos(4 * a));
            hit = nearer(hit, cup * 0.55, 9);
            hit = nearer(hit, length((q - float3(0, 0.09, 0)) / float3(1, 1.1, 1)) - 0.055, 7);
        }
    }
    return hit;
}

static float3 stillNormal(float3 p, int scene) {
    float2 e = float2(0.0006, -0.0006);
    return normalize(e.xyy * still(p + e.xyy, scene).d + e.yyx * still(p + e.yyx, scene).d + e.yxy * still(p + e.yxy, scene).d + e.xxx * still(p + e.xxx, scene).d);
}

/// What lies past the table: a tall window to the left, and a dim room.
static float3 room(float3 d, constant Shot &shot) {
    float3 toward = normalize(shot.sun.xyz);
    float window = smoothstep(0.80, 0.94, dot(d, toward));
    return shot.tint.rgb * 9 * window + float3(0.17, 0.17, 0.19) * (0.6 + 0.6 * d.y);
}

static float3 stillLife(float3 o, float3 d, constant Shot &shot, thread Random &random) {
    int scene = int(shot.more.x + 0.5);
    float3 light = 0, through = 1;
    for (int bounce = 0; bounce < 5; bounce++) {
        float t = 0.003;
        Hit hit = { 1, 0 };
        for (int i = 0; i < 170 && t < 14; i++) {
            hit = still(o + d * t, scene);
            if (hit.d < 0.0005) break;
            t += hit.d * 0.92;
        }
        if (hit.d >= 0.004 || t >= 14) { light += through * room(d, shot); break; }
        float3 p = o + d * t;
        float3 n = stillNormal(p, scene);
        if (dot(n, d) > 0) n = -n;
        float3 base = 0.8;
        float shine = 0.04, rough = 0.5;
        switch (hit.what) {
        case 1: {
            // Boards, with a grain along each.
            float board = floor(p.z * 1.15 + 0.3);
            float2 g = float2(p.x * 0.8 + board * 13.7, p.z * 1.15);
            float grain = fbm(float2(g.x * 1.4, g.y * 26) + 1.3 * fbm(g * float2(1.2, 4), 3), 6);
            base = mix(float3(0.2, 0.105, 0.052), float3(0.44, 0.27, 0.145), grain) * (0.8 + 0.35 * hash(float2(board, 3)));
            float seam = abs(fract(p.z * 1.15 + 0.3) - 0.5);
            base *= 1 - 0.75 * smoothstep(0.492, 0.499, seam);
            rough = 0.32 + 0.2 * grain;
            break;
        }
        case 2: base = shot.land.xyz * (0.93 + 0.14 * fbm(p.xy * 3, 5)); shine = 0.01; rough = 0.9; break;
        case 3: base = float3(0.8, 0.78, 0.73); rough = 0.12; break;
        case 4: {
            base = mix(float3(0.86, 0.27, 0.02), float3(0.92, 0.39, 0.04), value3(p * 7));
            n = normalize(n + 0.11 * (float3(value3(p * 95), value3(p * 95 + 31), value3(p * 95 + 57)) - 0.5));
            rough = 0.3;
            break;
        }
        case 5: {
            base = mix(float3(0.88, 0.62, 0.05), float3(0.93, 0.74, 0.12), value3(p * 6));
            n = normalize(n + 0.09 * (float3(value3(p * 80), value3(p * 80 + 31), value3(p * 80 + 57)) - 0.5));
            rough = 0.28;
            break;
        }
        case 6: {
            float blush = smoothstep(0.35, 0.75, value3(p * 2.3 + 4));
            base = mix(float3(0.5, 0.53, 0.11), float3(0.62, 0.24, 0.07), blush * 0.75);
            base *= 1 - 0.45 * smoothstep(0.73, 0.82, value3(p * 62));
            rough = 0.33;
            break;
        }
        case 7: base = float3(0.06, 0.045, 0.03); rough = 0.7; break;
        case 8: base = mix(float3(0.055, 0.022, 0.009), float3(0.36, 0.2, 0.09), smoothstep(0.3, 0.385, length(p.xz) + 0.05 * value(p.xz * 22))); rough = 0.06; break;
        case 9: base = mix(float3(0.8, 0.09, 0.035), float3(0.9, 0.2, 0.06), value3(p * float3(9, 3, 9))); rough = 0.6; shine = 0.02; break;
        case 10: base = float3(0.12, 0.2, 0.06); rough = 0.6; break;
        default: base = mix(float3(0.05, 0.13, 0.17), float3(0.12, 0.25, 0.29), value3(p * float3(5, 14, 5))); rough = 0.14; break;
        }
        float fresnel = shine + (1 - shine) * pow(1 - clamp(dot(-d, n), 0.0, 1.0), 5.0) * (1 - rough);
        float a = 6.2831853 * random.next(), z = 1 - 2 * random.next(), r = sqrt(max(0.0, 1 - z * z));
        float3 ball = float3(r * cos(a), r * sin(a), z);
        if (random.next() < fresnel) {
            d = normalize(reflect(d, n) + ball * rough * rough * 0.9);
            if (dot(d, n) <= 0) break;
        } else {
            through *= base;
            d = normalize(n * 1.0005 + ball);
        }
        o = p + n * 0.0015;
    }
    return min(light, float3(12));
}

// MARK: The camera

kernel void render(texture2d<float, access::read_write> sum [[texture(0)]], constant Shot &shot [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    float2 size = float2(shot.size.xy);
    if (at.x >= shot.size.x || at.y >= shot.size.y) return;
    float3 eye = shot.eye.xyz;
    float3 ahead = normalize(shot.look.xyz - eye);
    float3 right = normalize(cross(float3(0, 1, 0), ahead));
    float3 up = cross(ahead, right);
    bool indoors = shot.more.x > 1.5;
    float3 total = 0;
    for (uint i = 0; i < shot.size.w; i++) {
        Random random = { (at.x * 1973u + at.y * 9277u + (shot.size.z + i) * 26699u) | 1u };
        random.next(); random.next();
        float2 px = (float2(at) + float2(random.next(), random.next()) - 0.5 * size) / (0.5 * size.y);
        float3 d = normalize(ahead + shot.eye.w * (px.x * right - px.y * up));
        float3 o = eye;
        if (indoors) {
            // A wide aperture, focused on what's looked at.
            float focus = length(shot.look.xyz - eye) / dot(d, ahead);
            float a = 6.2831853 * random.next(), r = shot.land.w * sqrt(random.next());
            o += r * (cos(a) * right + sin(a) * up);
            d = normalize(eye + d * focus - o);
        }
        float3 c = indoors ? stillLife(o, d, shot, random) : landscape(o, d, shot, random);
        total += select(c, float3(0), isnan(c));
    }
    sum.write(sum.read(at) + float4(total, float(shot.size.w)), at);
}

/// Exposure, a film-like curve, a little vignette and grain.
kernel void develop(texture2d<float, access::read> sum [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], constant Shot &shot [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    float4 s = sum.read(at);
    float3 c = s.rgb / max(s.w, 1.0) * shot.look.w;
    float2 uv = (float2(at) + 0.5) / float2(shot.size.xy) - 0.5;
    c *= 1 - 0.62 * dot(uv, uv);
    c = (c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14);
    c = pow(clamp(c, 0.0, 1.0), 1 / 2.2);
    float grain = hash(float2(at)) + hash(float2(at) + 4001) - 1;
    c += 0.005 * grain * (1 - 0.5 * c.g);
    out.write(float4(clamp(c, 0.0, 1.0), 1), at);
}
