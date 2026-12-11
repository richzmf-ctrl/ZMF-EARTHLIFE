// ZMF EarthLife Engine — Metal Shading Language.
// Physically based forward renderer: GGX/Smith/Schlick BRDF, skin (wrap + subsurface tint),
// cloth sheen, procedural facade/road/ground materials with normal detail, analytic sky,
// sun/moon lighting with PCF soft shadows, point lights, height fog, water, rain/snow,
// auto exposure + ACES tone mapping. Original source code.
#include <metal_stdlib>
using namespace metal;

// ---------------------------------------------------------------------------------------
// Shared layouts (must match Engine/Renderer/ShaderTypes.swift)
// ---------------------------------------------------------------------------------------

#define MAX_POINT_LIGHTS 8

struct FrameUniforms {
    float4x4 viewProj;
    float4x4 view;
    float4x4 lightViewProj;
    float4x4 invViewProj;
    float4 cameraPos;      // xyz, w = time (s)
    float4 sunDir;         // xyz toward sun, w = sun illuminance scale
    float4 sunColor;       // rgb, w = moon illuminance scale
    float4 skyColor;       // ambient sky rgb, w = ambient scale
    float4 groundColor;    // rgb, w = exposure
    float4 fogParams;      // x density, y height falloff, z wetness, w snow cover
    float4 fogColor;       // rgb, w = precipitation intensity
    float4 screen;         // w, h, 1/w, 1/h
    float4 misc;           // x shadows on, y AO strength, z cloud cover, w reflections on
    float4 moonDir;        // xyz, w = moon phase 0..1
    float4 lights[MAX_POINT_LIGHTS * 2]; // [pos.xyz, radius], [color.rgb, intensity]
    float4 lightInfo;      // x = count, y = interior (1) / exterior (0)
};

struct ObjectUniforms {
    float4x4 model;
    float4x4 normalMatrix;
    float4 baseColor;      // rgb, a opacity
    float4 material;       // x roughness, y metallic, z material type, w emissive
    float4 params;         // material specific
    float4 color2;         // secondary colour (patterns), w = pattern id
};

struct InstanceData {
    float4x4 model;
    float4 color;          // rgb tint, w = variation seed
};

enum MaterialType {
    MAT_STANDARD = 0, MAT_SKIN = 1, MAT_CLOTH = 2, MAT_FACADE = 3, MAT_ROAD = 4, MAT_CONCRETE = 5,
    MAT_GRASS = 6, MAT_WATER = 7, MAT_GLASS = 8, MAT_HAIR = 9, MAT_WOOD = 10, MAT_TILE = 11,
    MAT_EYE = 12, MAT_EMISSIVE = 13, MAT_CARPET = 14, MAT_FOLIAGE = 15, MAT_CARPAINT = 16, MAT_ROOF = 17
};

struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float2 uv       [[attribute(2)]];
};

struct SkinnedVertexIn {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float2 uv       [[attribute(2)]];
    float4 joints   [[attribute(3)]];
    float4 weights  [[attribute(4)]];
};

struct VertexOut {
    float4 position [[position]];
    float3 worldPos;
    float3 normal;
    float2 uv;
    float4 shadowPos;
    float3 localPos;
    float4 tint;
};

// ---------------------------------------------------------------------------------------
// Noise
// ---------------------------------------------------------------------------------------

static float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static float valueNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash12(i), b = hash12(i + float2(1, 0)), c = hash12(i + float2(0, 1)), d = hash12(i + float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static float fbm(float2 p) {
    float v = 0.0, a = 0.5;
    for (int i = 0; i < 4; i++) { v += a * valueNoise(p); p = p * 2.03 + 17.1; a *= 0.5; }
    return v;
}

// Bump-mapped normal from a height function sampled around p (tangent-space-free; uses
// world-space derivatives so procedural normal detail works on any surface).
static float3 perturbNormal(float3 N, float3 worldPos, float height) {
    float3 dpdx = dfdx(worldPos), dpdy = dfdy(worldPos);
    float dhdx = dfdx(height), dhdy = dfdy(height);
    float3 r1 = cross(dpdy, N), r2 = cross(N, dpdx);
    float det = dot(dpdx, r1);
    if (abs(det) < 1e-8) return N;
    float3 grad = sign(det) * (dhdx * r1 + dhdy * r2);
    return normalize(abs(det) * N - grad);
}

// ---------------------------------------------------------------------------------------
// BRDF
// ---------------------------------------------------------------------------------------

static float D_GGX(float NoH, float a) {
    float a2 = a * a;
    float d = NoH * NoH * (a2 - 1.0) + 1.0;
    return a2 / (M_PI_F * d * d + 1e-7);
}

static float V_SmithGGX(float NoV, float NoL, float a) {
    float k = a * 0.5;
    float gv = NoV / (NoV * (1.0 - k) + k);
    float gl = NoL / (NoL * (1.0 - k) + k);
    return gv * gl / max(4.0 * NoV * NoL, 1e-4);
}

static float3 F_Schlick(float3 f0, float VoH) {
    return f0 + (1.0 - f0) * pow(1.0 - VoH, 5.0);
}

struct Surface {
    float3 albedo;
    float3 N;
    float roughness;
    float metallic;
    float ao;
    float3 emissive;
    float opacity;
    int type;
    float sheen;
    float3 subsurface;
};

static float3 shadeLight(Surface s, float3 V, float3 L, float3 radiance) {
    float3 H = normalize(V + L);
    float NoL_raw = dot(s.N, L);
    float NoL = saturate(NoL_raw);
    float NoV = max(dot(s.N, V), 1e-3);
    float NoH = saturate(dot(s.N, H));
    float VoH = saturate(dot(V, H));
    float a = max(s.roughness * s.roughness, 0.002);
    float3 f0 = mix(float3(0.04), s.albedo, s.metallic);
    float3 F = F_Schlick(f0, VoH);
    float3 spec = D_GGX(NoH, a) * V_SmithGGX(NoV, NoL, a) * F;
    float3 kd = (1.0 - F) * (1.0 - s.metallic);
    float3 diffuse = kd * s.albedo / M_PI_F;

    if (s.type == MAT_SKIN) {
        // Wrapped diffuse with a reddish subsurface term approximating light bleeding.
        float wrap = 0.45;
        float wrapped = saturate((NoL_raw + wrap) / (1.0 + wrap));
        float3 sss = s.subsurface * saturate((NoL_raw + 0.6) / 1.6) * (1.0 - NoL) * 0.6;
        return (kd * s.albedo / M_PI_F * wrapped + sss / M_PI_F) * radiance + spec * radiance * NoL;
    }
    float3 result = (diffuse + spec) * radiance * NoL;
    if (s.sheen > 0.0) {
        // Charlie-like cloth sheen at grazing angles.
        float sheenTerm = pow(1.0 - NoV, 4.0) * s.sheen;
        result += s.albedo * sheenTerm * radiance * saturate(NoL_raw + 0.3);
    }
    if (s.type == MAT_FOLIAGE) {
        // Light transmission through leaves.
        result += s.albedo * 0.25 * saturate(-NoL_raw) * radiance / M_PI_F;
    }
    return result;
}

// ---------------------------------------------------------------------------------------
// Sky
// ---------------------------------------------------------------------------------------

static float3 skyRadiance(float3 dir, constant FrameUniforms &f) {
    float3 sun = f.sunDir.xyz;
    float sunUp = sun.y;
    float h = max(dir.y, 0.0);
    float day = smoothstep(-0.12, 0.25, sunUp);
    float dusk = smoothstep(-0.2, 0.05, sunUp) * (1.0 - smoothstep(0.05, 0.4, sunUp));
    float3 zenithDay = float3(0.20, 0.42, 0.85);
    float3 horizonDay = float3(0.72, 0.82, 0.95);
    float3 zenithNight = float3(0.004, 0.007, 0.02);
    float3 horizonNight = float3(0.02, 0.03, 0.06);
    float3 zenith = mix(zenithNight, zenithDay, day);
    float3 horizon = mix(horizonNight, horizonDay, day);
    horizon = mix(horizon, float3(1.0, 0.55, 0.3), dusk * (0.6 + 0.4 * saturate(dot(normalize(float3(dir.x, 0, dir.z)), normalize(float3(sun.x, 0, sun.z) + 1e-4)))));
    float3 col = mix(horizon, zenith, pow(h, 0.45));
    // Mie glow around the sun and sun disk.
    float cosSun = dot(dir, sun);
    col += float3(1.0, 0.85, 0.6) * pow(saturate(cosSun), 64.0) * 0.6 * day;
    col += float3(1.0, 0.95, 0.85) * smoothstep(0.9997, 0.99985, cosSun) * 40.0 * smoothstep(-0.05, 0.02, sunUp);
    // Moon disk (lit fraction from phase) and stars at night.
    float night = 1.0 - day;
    float cosMoon = dot(dir, f.moonDir.xyz);
    float phase = f.moonDir.w;
    float lit = 1.0 - abs(phase * 2.0 - 1.0);   // 0 new moon .. 1 full moon
    col += float3(0.8, 0.85, 1.0) * smoothstep(0.99955, 0.9997, cosMoon) * (0.3 + 2.0 * lit) * night;
    if (dir.y > 0.0) {
        float2 sp = float2(atan2(dir.z, dir.x), asin(dir.y)) * 180.0;
        float star = step(0.9975, hash12(floor(sp)));
        col += star * night * (1.0 - f.misc.z) * 0.8 * float3(0.9, 0.95, 1.0);
    }
    // Clouds: darken/greyen with cloud cover.
    float cc = f.misc.z;
    if (dir.y > 0.02) {
        float2 cuv = dir.xz / (dir.y + 0.15) * 1.6 + f.cameraPos.w * 0.004;
        float clouds = smoothstep(1.0 - cc, 1.0, fbm(cuv * 1.2) + cc * 0.35);
        float3 cloudCol = mix(float3(0.05, 0.05, 0.07), float3(0.92, 0.93, 0.95), day) * (0.6 + 0.4 * saturate(sunUp + 0.3));
        col = mix(col, cloudCol, clouds * 0.9);
    }
    col = mix(col, float3(dot(col, float3(0.33))) * 0.8, cc * 0.5);
    // Below horizon: ground haze.
    if (dir.y < 0.0) col = mix(horizon, f.groundColor.rgb * 0.3, saturate(-dir.y * 3.0));
    return col;
}

// ---------------------------------------------------------------------------------------
// Shadows (PCF, rotated Poisson disc for soft penumbrae)
// ---------------------------------------------------------------------------------------

constant float2 poisson[12] = {
    float2(-0.326, -0.406), float2(-0.840, -0.074), float2(-0.696, 0.457), float2(-0.203, 0.621),
    float2(0.962, -0.195), float2(0.473, -0.480), float2(0.519, 0.767), float2(0.185, -0.893),
    float2(0.507, 0.064), float2(0.896, 0.412), float2(-0.322, -0.933), float2(-0.792, -0.598)
};

static float sampleShadow(depth2d<float> shadowMap, float4 shadowPos, float3 worldPos, float NoL) {
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float3 p = shadowPos.xyz / shadowPos.w;
    float2 uv = p.xy * float2(0.5, -0.5) + 0.5;
    if (any(uv < 0.0) || any(uv > 1.0) || p.z > 1.0) return 1.0;
    float bias = 0.0008 + 0.0025 * (1.0 - saturate(NoL));
    float texel = 1.0 / float(shadowMap.get_width());
    float angle = hash12(worldPos.xz * 37.0) * 6.2831;
    float2x2 rot = float2x2(cos(angle), sin(angle), -sin(angle), cos(angle));
    float sum = 0.0;
    for (int i = 0; i < 12; i++) {
        sum += shadowMap.sample_compare(s, uv + rot * poisson[i] * texel * 2.2, p.z - bias);
    }
    return sum / 12.0;
}

// ---------------------------------------------------------------------------------------
// Procedural materials
// ---------------------------------------------------------------------------------------

static Surface makeSurface(VertexOut in, constant ObjectUniforms &o, constant FrameUniforms &f,
                           texture2d<float> albedoTex, bool hasTexture) {
    Surface s;
    s.albedo = o.baseColor.rgb * in.tint.rgb;
    s.N = normalize(in.normal);
    s.roughness = o.material.x;
    s.metallic = o.material.y;
    s.type = int(o.material.z + 0.5);
    s.emissive = float3(0);
    s.opacity = o.baseColor.a;
    s.ao = 1.0;
    s.sheen = 0.0;
    s.subsurface = float3(0);
    float3 wp = in.worldPos;
    float wet = f.fogParams.z;
    constexpr sampler ls(filter::linear, address::clamp_to_edge, mip_filter::linear);

    switch (s.type) {
    case MAT_SKIN: {
        float pores = valueNoise(in.localPos.xy * 900.0) * 0.5 + valueNoise(in.localPos.yz * 1300.0) * 0.5;
        s.N = perturbNormal(s.N, wp, pores * 0.00025);
        s.albedo *= 0.95 + 0.1 * valueNoise(in.localPos.xz * 60.0);
        // Freckles (params.x) and blush (params.y).
        float fr = step(1.0 - o.params.x * 0.12, valueNoise(in.localPos.xy * 220.0));
        s.albedo = mix(s.albedo, s.albedo * float3(0.62, 0.42, 0.3), fr * 0.6);
        if (hasTexture && in.uv.x >= 0.0) {
            float4 t = albedoTex.sample(ls, in.uv);
            float facing = saturate(dot(s.N, normalize(float3(o.model[2].xyz))) * 1.3);
            s.albedo = mix(s.albedo, t.rgb * t.rgb, t.a * facing * o.params.z);
        }
        s.subsurface = float3(0.9, 0.25, 0.15) * s.albedo * 1.4;
        s.roughness = 0.5 - 0.1 * pores;
        break;
    }
    case MAT_EYE: {
        // Iris/pupil from local position on the eyeball front.
        float r = length(in.localPos.xy);
        float3 sclera = float3(0.92, 0.9, 0.88);
        float iris = smoothstep(0.0062, 0.0055, r);
        float pupil = smoothstep(0.0026, 0.0022, r);
        float3 irisCol = o.color2.rgb * (0.7 + 0.5 * valueNoise(float2(atan2(in.localPos.y, in.localPos.x) * 8.0, r * 600.0)));
        s.albedo = mix(sclera, irisCol, iris * step(0.0, in.localPos.z));
        s.albedo = mix(s.albedo, float3(0.01), pupil * step(0.0, in.localPos.z));
        s.roughness = 0.05;
        break;
    }
    case MAT_HAIR: {
        float strands = valueNoise(float2(in.uv.x * 420.0, in.uv.y * 9.0));
        s.albedo *= 0.75 + 0.45 * strands;
        s.N = perturbNormal(s.N, wp, strands * 0.0015);
        s.roughness = 0.45;
        s.sheen = 0.35;
        break;
    }
    case MAT_CLOTH: {
        int pattern = int(o.color2.w + 0.5);
        float2 uv = in.uv * o.params.x;
        float m = 0.0;
        if (pattern == 1) m = step(0.5, fract(uv.y * 6.0));                                   // stripes
        else if (pattern == 2) m = abs(step(0.5, fract(uv.x * 4.0)) - step(0.5, fract(uv.y * 4.0))); // check
        else if (pattern == 3) m = step(length(fract(uv * 8.0) - 0.5), 0.2);                  // dots
        else if (pattern == 4) m = step(0.62, fbm(uv * 6.0));                                 // floral-ish blotches
        else if (pattern == 5) s.albedo *= 0.85 + 0.3 * valueNoise(uv * 180.0);               // heather
        s.albedo = mix(s.albedo, o.color2.rgb, m);
        float weave = valueNoise(in.uv * 700.0);
        s.N = perturbNormal(s.N, wp, weave * 0.0004);
        s.sheen = o.params.y;
        break;
    }
    case MAT_FACADE: {
        // uv = (metres along perimeter, metres up). params: x floor height, y window width ratio, z seed, w style.
        float floorH = max(o.params.x, 2.8);
        float bay = 1.6 + fract(o.params.z * 7.13) * 1.4;
        float2 cell = float2(in.uv.x / bay, in.uv.y / floorH);
        float2 fc = fract(cell);
        float isGround = step(in.uv.y, floorH * 1.1);
        float win = step(0.18, fc.x) * step(fc.x, 0.18 + o.params.y) * step(0.25, fc.y) * step(fc.y, 0.85);
        win = mix(win, step(0.08, fc.x) * step(fc.x, 0.92) * step(0.1, fc.y) * step(fc.y, 0.9), isGround); // storefronts
        float isWall = 1.0 - step(0.5, abs(s.N.y));
        win *= isWall;
        float3 wallCol = s.albedo * (0.85 + 0.25 * fbm(in.uv * 0.35 + o.params.z));
        float brick = (o.params.w > 0.5) ? step(0.92, fract(in.uv.y * 13.0)) + step(0.95, fract(in.uv.x * 4.0 + step(0.5, fract(in.uv.y * 6.5)) * 0.5)) : 0.0;
        wallCol *= 1.0 - 0.18 * saturate(brick);
        float ledge = step(0.96, fc.y) * isWall;
        // Lit windows at night, randomised per window.
        float h = hash12(floor(cell) + o.params.z * 31.0);
        float night = 1.0 - smoothstep(-0.1, 0.15, f.sunDir.y);
        float3 lit = float3(1.0, 0.78, 0.5) * step(0.55, h) * night * 2.2;
        s.albedo = mix(wallCol * (1.0 - ledge * 0.25), float3(0.05, 0.07, 0.09), win);
        s.roughness = mix(0.85, 0.05, win);
        s.metallic = mix(0.0, 0.6, win);
        s.emissive = lit * win;
        float height = (win > 0.5) ? -0.03 : (brick * 0.004 + ledge * 0.02);
        s.N = perturbNormal(s.N, wp, height);
        break;
    }
    case MAT_ROOF: {
        s.albedo *= 0.8 + 0.3 * fbm(wp.xz * 0.5);
        s.roughness = 0.9;
        break;
    }
    case MAT_ROAD: {
        // uv.x = metres along road, uv.y = -1..1 across. params.x = lanes, y = oneway
        float n = fbm(wp.xz * 1.7);
        float3 asphalt = float3(0.06, 0.06, 0.065) * (0.8 + 0.5 * n);
        float across = in.uv.y;
        float dash = step(0.5, fract(in.uv.x / 6.0));
        float center = (o.params.y > 0.5) ? 0.0 : step(abs(across), 0.012) * 1.0;
        float lanes = max(o.params.x, 1.0);
        float laneLines = 0.0;
        if (lanes > 1.0) {
            float lp = (across * 0.5 + 0.5) * lanes;
            laneLines = step(abs(fract(lp + 0.5) - 0.5), 0.02 * lanes * 0.5) * dash * step(abs(across), 0.96);
        }
        float edge = step(0.94, abs(across)) * step(abs(across), 0.965);
        float3 paint = (o.params.y > 0.5) ? float3(0.85) : float3(0.85, 0.65, 0.1);
        s.albedo = mix(asphalt, float3(0.8), saturate(laneLines + edge));
        s.albedo = mix(s.albedo, paint, center);
        s.roughness = mix(0.92, 0.25, wet);
        s.albedo *= mix(1.0, 0.55, wet);
        s.N = perturbNormal(s.N, wp, n * 0.01);
        break;
    }
    case MAT_CONCRETE: {
        float n = fbm(wp.xz * 2.3);
        float slab = step(0.97, fract(wp.x / 1.5)) + step(0.97, fract(wp.z / 1.5));
        s.albedo *= (0.85 + 0.25 * n) * (1.0 - 0.25 * saturate(slab));
        s.roughness = mix(0.85, 0.35, wet);
        s.albedo *= mix(1.0, 0.7, wet);
        s.albedo = mix(s.albedo, float3(0.95), f.fogParams.w * saturate(s.N.y));
        s.N = perturbNormal(s.N, wp, n * 0.004 - slab * 0.002);
        break;
    }
    case MAT_GRASS: {
        float n = fbm(wp.xz * 0.6), d = valueNoise(wp.xz * 9.0);
        s.albedo = mix(float3(0.07, 0.16, 0.04), float3(0.17, 0.28, 0.07), n) * (0.85 + 0.3 * d);
        s.albedo = mix(s.albedo, float3(0.93, 0.94, 0.96), f.fogParams.w);
        s.roughness = 0.95;
        s.N = perturbNormal(s.N, wp, d * 0.02);
        break;
    }
    case MAT_FOLIAGE: {
        float n = valueNoise(in.localPos.xz * 6.0 + in.localPos.y * 4.0);
        s.albedo *= 0.7 + 0.5 * n;
        s.roughness = 0.8;
        s.N = perturbNormal(s.N, wp, n * 0.08);
        break;
    }
    case MAT_WATER: {
        float t = f.cameraPos.w;
        float h = fbm(wp.xz * 0.15 + float2(t * 0.05, t * 0.03)) * 0.6 + valueNoise(wp.xz * 1.3 - t * 0.4) * 0.15;
        s.N = perturbNormal(float3(0, 1, 0), wp, h * 0.25);
        s.albedo = float3(0.01, 0.04, 0.05);
        s.roughness = 0.04;
        break;
    }
    case MAT_GLASS: {
        s.roughness = 0.03; s.metallic = 0.0;
        break;
    }
    case MAT_WOOD: {
        float2 p = in.localPos.xz;
        float plank = floor(p.x / 0.18);
        float grain = valueNoise(float2(p.x * 40.0, (p.y + hash12(float2(plank)) * 10.0) * 2.0));
        float seam = step(0.97, fract(p.x / 0.18)) + step(0.995, fract((p.y + hash12(float2(plank, 3.0)) * 2.0) / 1.2));
        s.albedo *= (0.8 + 0.35 * grain) * (0.85 + 0.3 * hash12(float2(plank, 1.0))) * (1.0 - 0.4 * saturate(seam));
        s.roughness = 0.45 + 0.2 * grain;
        s.N = perturbNormal(s.N, wp, -saturate(seam) * 0.001 + grain * 0.0003);
        break;
    }
    case MAT_TILE: {
        float2 p = in.localPos.xz / max(o.params.x, 0.1);
        float grout = step(0.95, fract(p.x)) + step(0.95, fract(p.y));
        s.albedo *= mix(1.0, 0.55, saturate(grout)) * (0.95 + 0.1 * fbm(p * 3.0));
        s.roughness = mix(o.material.x, 0.8, saturate(grout));
        s.N = perturbNormal(s.N, wp, -saturate(grout) * 0.0015);
        break;
    }
    case MAT_CARPET: {
        float n = valueNoise(in.localPos.xz * 300.0);
        s.albedo *= 0.85 + 0.3 * n; s.roughness = 0.98; s.sheen = 0.3;
        break;
    }
    case MAT_EMISSIVE: {
        s.emissive = s.albedo * o.material.w;
        break;
    }
    case MAT_CARPAINT: {
        s.roughness = 0.25; s.metallic = 0.5;
        break;
    }
    default: break;
    }
    // Ambient occlusion: contact darkening near the ground and in creases (cheap world-space term).
    float aoStrength = f.misc.y;
    s.ao = mix(1.0, saturate(0.55 + wp.y * 0.6), aoStrength * (1.0 - step(0.5, s.N.y)) * step(wp.y, 1.0));
    return s;
}

static float3 lightSurface(Surface s, VertexOut in, constant FrameUniforms &f, depth2d<float> shadowMap) {
    float3 V = normalize(f.cameraPos.xyz - in.worldPos);
    float3 color = float3(0);
    float3 L = normalize(f.sunDir.xyz);
    float sunVis = (f.misc.x > 0.5 && f.lightInfo.y < 0.5) ? sampleShadow(shadowMap, in.shadowPos, in.worldPos, dot(s.N, L)) : 1.0;
    if (f.lightInfo.y > 0.5) sunVis = 0.15;  // interiors receive mostly indirect daylight
    float3 sunRad = f.sunColor.rgb * f.sunDir.w * sunVis * (1.0 - f.misc.z * 0.75);
    if (f.sunDir.y > -0.05) color += shadeLight(s, V, L, sunRad);
    // Moonlight
    float3 M = normalize(f.moonDir.xyz);
    if (M.y > 0.0) color += shadeLight(s, V, M, float3(0.55, 0.62, 0.8) * f.sunColor.w);
    // Point lights (interior lamps, street lights)
    int n = int(f.lightInfo.x);
    for (int i = 0; i < n && i < MAX_POINT_LIGHTS; i++) {
        float3 lp = f.lights[i * 2].xyz;
        float radius = f.lights[i * 2].w;
        float3 d = lp - in.worldPos;
        float dist = length(d);
        float att = saturate(1.0 - pow(dist / radius, 4.0));
        att = att * att / (dist * dist + 1.0);
        color += shadeLight(s, V, d / max(dist, 1e-4), f.lights[i * 2 + 1].rgb * f.lights[i * 2 + 1].w * att);
    }
    // Hemispherical ambient + environment reflection.
    float up = s.N.y * 0.5 + 0.5;
    float3 ambient = mix(f.groundColor.rgb, f.skyColor.rgb, up) * f.skyColor.w;
    float3 f0 = mix(float3(0.04), s.albedo, s.metallic);
    float NoV = max(dot(s.N, V), 1e-3);
    float3 Fr = f0 + (max(float3(1.0 - s.roughness), f0) - f0) * pow(1.0 - NoV, 5.0);
    color += ambient * s.albedo * (1.0 - s.metallic) * s.ao;
    if (f.misc.w > 0.5 || s.type == MAT_WATER || s.type == MAT_GLASS || s.type == MAT_FACADE) {
        float3 R = reflect(-V, s.N);
        float3 env = (f.lightInfo.y > 0.5) ? ambient * 1.5 : skyRadiance(R, f);
        color += env * Fr * (1.0 - s.roughness * 0.85) * s.ao;
    } else {
        color += ambient * Fr * 0.5 * s.ao;
    }
    color += s.emissive;
    return color;
}

static float3 applyFog(float3 color, float3 worldPos, constant FrameUniforms &f) {
    float3 cam = f.cameraPos.xyz;
    float dist = length(worldPos - cam);
    float density = f.fogParams.x;
    float hf = f.fogParams.y;
    float heightTerm = exp(-max(worldPos.y, 0.0) * hf);
    float fog = 1.0 - exp(-dist * density * heightTerm);
    return mix(color, f.fogColor.rgb, saturate(fog));
}

// ---------------------------------------------------------------------------------------
// Vertex shaders
// ---------------------------------------------------------------------------------------

static VertexOut finishVertex(float4 world, float3 normal, float2 uv, float3 local, float4 tint,
                              constant FrameUniforms &f) {
    VertexOut out;
    out.position = f.viewProj * world;
    out.worldPos = world.xyz;
    out.normal = normal;
    out.uv = uv;
    out.shadowPos = f.lightViewProj * world;
    out.localPos = local;
    out.tint = tint;
    return out;
}

vertex VertexOut vertex_main(VertexIn in [[stage_in]],
                             constant FrameUniforms &f [[buffer(1)]],
                             constant ObjectUniforms &o [[buffer(2)]]) {
    float4 world = o.model * float4(in.position, 1.0);
    float3 n = normalize((o.normalMatrix * float4(in.normal, 0.0)).xyz);
    return finishVertex(world, n, in.uv, in.position, float4(1), f);
}

vertex VertexOut vertex_instanced(VertexIn in [[stage_in]],
                                  constant FrameUniforms &f [[buffer(1)]],
                                  constant ObjectUniforms &o [[buffer(2)]],
                                  const device InstanceData *instances [[buffer(3)]],
                                  uint iid [[instance_id]]) {
    InstanceData inst = instances[iid];
    float4 world = inst.model * float4(in.position, 1.0);
    float3 n = normalize((inst.model * float4(in.normal, 0.0)).xyz);
    return finishVertex(world, n, in.uv, in.position, float4(inst.color.rgb, 1.0), f);
}

vertex VertexOut vertex_skinned(SkinnedVertexIn in [[stage_in]],
                                constant FrameUniforms &f [[buffer(1)]],
                                constant ObjectUniforms &o [[buffer(2)]],
                                constant float4x4 *bones [[buffer(4)]]) {
    float4x4 skin = bones[uint(in.joints.x)] * in.weights.x + bones[uint(in.joints.y)] * in.weights.y +
                    bones[uint(in.joints.z)] * in.weights.z + bones[uint(in.joints.w)] * in.weights.w;
    float4 local = skin * float4(in.position, 1.0);
    float4 world = o.model * local;
    float3 n = normalize((o.normalMatrix * (skin * float4(in.normal, 0.0))).xyz);
    return finishVertex(world, n, in.uv, in.position, float4(1), f);
}

// Shadow pass variants (depth only).
struct ShadowOut { float4 position [[position]]; };

vertex ShadowOut shadow_vertex(VertexIn in [[stage_in]], constant FrameUniforms &f [[buffer(1)]],
                               constant ObjectUniforms &o [[buffer(2)]]) {
    ShadowOut out; out.position = f.lightViewProj * (o.model * float4(in.position, 1.0)); return out;
}

vertex ShadowOut shadow_vertex_instanced(VertexIn in [[stage_in]], constant FrameUniforms &f [[buffer(1)]],
                                         const device InstanceData *instances [[buffer(3)]], uint iid [[instance_id]]) {
    ShadowOut out; out.position = f.lightViewProj * (instances[iid].model * float4(in.position, 1.0)); return out;
}

vertex ShadowOut shadow_vertex_skinned(SkinnedVertexIn in [[stage_in]], constant FrameUniforms &f [[buffer(1)]],
                                       constant ObjectUniforms &o [[buffer(2)]], constant float4x4 *bones [[buffer(4)]]) {
    float4x4 skin = bones[uint(in.joints.x)] * in.weights.x + bones[uint(in.joints.y)] * in.weights.y +
                    bones[uint(in.joints.z)] * in.weights.z + bones[uint(in.joints.w)] * in.weights.w;
    ShadowOut out; out.position = f.lightViewProj * (o.model * (skin * float4(in.position, 1.0))); return out;
}

// ---------------------------------------------------------------------------------------
// Fragment shaders
// ---------------------------------------------------------------------------------------

fragment float4 fragment_main(VertexOut in [[stage_in]],
                              constant FrameUniforms &f [[buffer(1)]],
                              constant ObjectUniforms &o [[buffer(2)]],
                              depth2d<float> shadowMap [[texture(0)]],
                              texture2d<float> albedoTex [[texture(1)]],
                              bool front [[front_facing]]) {
    Surface s = makeSurface(in, o, f, albedoTex, !is_null_texture(albedoTex));
    if (!front && s.type != MAT_FOLIAGE) s.N = -s.N;
    float3 c = lightSurface(s, in, f, shadowMap);
    c = applyFog(c, in.worldPos, f);
    float alpha = s.opacity;
    if (s.type == MAT_WATER) {
        float3 V = normalize(f.cameraPos.xyz - in.worldPos);
        alpha = mix(0.75, 1.0, pow(1.0 - saturate(dot(s.N, V)), 3.0));
    }
    if (s.type == MAT_GLASS) alpha = 0.35;
    return float4(c, alpha);
}

// ---------------------------------------------------------------------------------------
// Sky (full-screen triangle drawn at the far plane)
// ---------------------------------------------------------------------------------------

struct SkyOut { float4 position [[position]]; float2 ndc; };

vertex SkyOut sky_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2)) * 2.0 - 1.0;
    SkyOut o; o.position = float4(p, 1.0, 1.0); o.ndc = p; return o;
}

fragment float4 sky_fragment(SkyOut in [[stage_in]], constant FrameUniforms &f [[buffer(1)]]) {
    float4 wp = f.invViewProj * float4(in.ndc, 1.0, 1.0);
    float3 dir = normalize(wp.xyz / wp.w - f.cameraPos.xyz);
    float3 c = skyRadiance(dir, f);
    c = mix(c, f.fogColor.rgb, saturate(f.fogParams.x * 400.0) * (1.0 - saturate(dir.y * 2.0)));
    return float4(c, 1.0);
}

// ---------------------------------------------------------------------------------------
// Rain / snow particles: camera-relative wrapping volume, instanced quads (no CPU work).
// ---------------------------------------------------------------------------------------

struct ParticleOut { float4 position [[position]]; float alpha; float2 uv; };

vertex ParticleOut particle_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   constant FrameUniforms &f [[buffer(1)]]) {
    float t = f.cameraPos.w;
    bool snow = f.fogParams.w > 0.5;
    float fid = float(iid);
    float3 seed = float3(hash12(float2(fid, 1.0)), hash12(float2(fid, 2.0)), hash12(float2(fid, 3.0)));
    float box = 24.0;
    float fall = snow ? 1.2 : 9.0;
    float3 p = seed * box;
    p.y = box - fmod(seed.y * box + t * fall * (0.8 + 0.4 * seed.x), box);
    if (snow) p.xz += float2(sin(t * 0.7 + seed.x * 30.0), cos(t * 0.5 + seed.z * 30.0)) * 0.4;
    float3 cam = f.cameraPos.xyz;
    float3 base = floor(cam / box) * box;
    float3 world = base + p;
    world.x += (world.x < cam.x - box * 0.5) ? box : ((world.x > cam.x + box * 0.5) ? -box : 0.0);
    world.z += (world.z < cam.z - box * 0.5) ? box : ((world.z > cam.z + box * 0.5) ? -box : 0.0);
    world.y = cam.y - box * 0.5 + p.y;
    float2 corner = float2(float(vid & 1), float(vid >> 1)) - 0.5;
    float3 right = normalize(float3(f.view[0][0], f.view[1][0], f.view[2][0]));
    float w = snow ? 0.03 : 0.006, h = snow ? 0.03 : 0.35;
    world += right * corner.x * w + float3(0, 1, 0) * corner.y * h;
    ParticleOut o;
    o.position = f.viewProj * float4(world, 1.0);
    o.alpha = f.fogColor.w * (snow ? 0.9 : 0.35);
    o.uv = corner + 0.5;
    return o;
}

fragment float4 particle_fragment(ParticleOut in [[stage_in]], constant FrameUniforms &f [[buffer(1)]]) {
    float d = length(in.uv - 0.5) * 2.0;
    float a = in.alpha * (f.fogParams.w > 0.5 ? saturate(1.0 - d) : 1.0);
    float3 c = mix(f.skyColor.rgb * 1.5, float3(1.0), f.fogParams.w > 0.5 ? 0.8 : 0.3);
    return float4(c * a, a);
}

// ---------------------------------------------------------------------------------------
// Post-processing: exposure, ACES filmic tone mapping, vignette (sRGB target applies gamma)
// ---------------------------------------------------------------------------------------

struct PostOut { float4 position [[position]]; float2 uv; };

vertex PostOut post_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    PostOut o; o.position = float4(p * 2.0 - 1.0, 0.0, 1.0); o.uv = float2(p.x, 1.0 - p.y); return o;
}

static float3 acesFilm(float3 x) {
    const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
    return saturate((x * (a * x + b)) / (x * (c * x + d) + e));
}

fragment float4 post_fragment(PostOut in [[stage_in]], texture2d<float> hdr [[texture(0)]],
                              constant FrameUniforms &f [[buffer(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 c = hdr.sample(s, in.uv).rgb * f.groundColor.w;
    c = acesFilm(c);
    float2 v = in.uv - 0.5;
    c *= 1.0 - dot(v, v) * 0.35;
    return float4(c, 1.0);
}

// Average luminance of a low-resolution HDR mip for auto exposure (written to a 1-float buffer).
kernel void luminance_kernel(texture2d<float, access::sample> hdr [[texture(0)]],
                             device float *outLum [[buffer(0)]],
                             uint tid [[thread_index_in_threadgroup]]) {
    threadgroup float partial[64];
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float sum = 0.0;
    for (int i = 0; i < 4; i++) {
        float2 uv = float2((float(tid % 8) + 0.5) / 8.0, (float(tid / 8) + 0.25 + float(i) * 0.125) / 8.0);
        float3 c = hdr.sample(s, uv).rgb;
        sum += log(max(dot(c, float3(0.2126, 0.7152, 0.0722)), 1e-4));
    }
    partial[tid] = sum / 4.0;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (tid == 0) {
        float total = 0.0;
        for (int i = 0; i < 64; i++) total += partial[i];
        outLum[0] = exp(total / 64.0);
    }
}
