/// The monitor shader. Compiled when the app starts (see `Monitor`), so the
/// project builds without Xcode's separate Metal toolchain.
let monitorShaderSource = #"""
#include <metal_stdlib>
using namespace metal;

// The monitor: turns one camera frame into what you see in the frame on
// screen, with the LUT, false colour, zebras and focus peaking.

struct Uni {
    float4 crop;        // recorded area in upright 0…1 coordinates: x, y, w, h
    float4 peak;        // peaking colour
    float2 view;        // drawable size in pixels
    int input;          // 0 = Y'CbCr two planes, 1 = BGRA
    int rotated;        // 1 = sensor landscape buffer, turn a quarter clockwise
    int transfer;       // 0 = Rec.709, 1 = HLG, 2 = Apple Log
    int lut;            // 0 = off, 1 = Film 709, 2 = neutral 709, 3 = custom .cube
    int zebra;
    float zebraLevel;
    int peaking;
    int falseColor;
    int wide;           // BT.2020 Y'CbCr matrix
    int fullRange;
};

struct VOut { float4 pos [[position]]; float2 uv; };

vertex VOut monitorVertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut o;
    o.pos = float4(p * 2 - 1, 0, 1);
    o.uv = float2(p.x, 1 - p.y);
    return o;
}

constexpr sampler smp(filter::linear, address::clamp_to_edge);

static float3 toRGB(float y, float2 c, constant Uni &u) {
    float Y = y, U = c.x, V = c.y;
    if (u.fullRange) { U -= 0.5; V -= 0.5; }
    else { Y = (Y - 16.0 / 255.0) * (255.0 / 219.0); U = (U - 0.5) * (255.0 / 224.0); V = (V - 0.5) * (255.0 / 224.0); }
    if (u.wide) return float3(Y + 1.4746 * V, Y - 0.16455 * U - 0.57135 * V, Y + 1.8814 * U);
    return float3(Y + 1.5748 * V, Y - 0.1873 * U - 0.4681 * V, Y + 1.8556 * U);
}

static float lumaAt(float2 bc, texture2d<float> t0, constant Uni &u) {
    if (u.input == 1) return dot(t0.sample(smp, bc).rgb, float3(0.2126, 0.7152, 0.0722));
    return t0.sample(smp, bc).r;
}

// Apple Log to scene linear (Apple Log Profile white paper).
static float appleLog(float p) {
    const float R0 = -0.05641088, Rt = 0.01, c = 47.28711236, b = 0.00964052, g = 0.08550479, d = 0.69336945;
    const float Pt = c * (Rt - R0) * (Rt - R0);
    if (p >= Pt) return exp2((p - d) / g) - b;
    if (p > 0.0) return sqrt(p / c) + R0;
    return R0;
}

static float hlg(float e) {
    const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
    return e <= 0.5 ? e * e / 3.0 : (exp((e - c) / a) + b) / 12.0;
}

static float3 aces(float3 x) {
    return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
}

constant float3x3 bt2020to709 = float3x3(float3(1.6605, -0.1246, -0.0182),
                                         float3(-0.5876, 1.1329, -0.1006),
                                         float3(-0.0728, -0.0083, 1.1187));

// A softer-coloured print look. Neutral: no colour cast, so white stays white
// and the picture matches what white balance says.
static float3 film(float3 t) {
    float l = dot(t, float3(0.2126, 0.7152, 0.0722));
    return clamp(mix(float3(l), t, 0.9), 0.0, 1.0);
}

static float3 display(float3 rgb, constant Uni &u, texture3d<float> lut) {
    rgb = clamp(rgb, 0.0, 1.0);
    if (u.lut == 3) {
        float n = float(lut.get_width());
        return lut.sample(smp, rgb * ((n - 1.0) / n) + 0.5 / n).rgb;
    }
    if (u.transfer == 2) {                       // Apple Log: flat unless a LUT is on
        if (u.lut == 0) return rgb;
        float3 lin = float3(appleLog(rgb.r), appleLog(rgb.g), appleLog(rgb.b));
        lin = max(bt2020to709 * lin, 0.0);
        float3 t = aces(lin * 0.8);
        if (u.lut == 1) t = film(t);
        return pow(t, 1.0 / 2.2);
    }
    if (u.transfer == 1) {                       // HLG: always shown as SDR on this monitor
        float3 lin = float3(hlg(rgb.r), hlg(rgb.g), hlg(rgb.b)) * 2.6;
        lin = max(bt2020to709 * lin, 0.0);
        float3 t = aces(lin * 0.8);
        if (u.lut == 1) t = film(t);
        return pow(t, 1.0 / 2.2);
    }
    if (u.lut == 1) {                            // Rec.709 source: the look only
        float3 s = rgb * rgb * (3.0 - 2.0 * rgb);
        return film(mix(rgb, s, 0.3));
    }
    return rgb;
}

fragment float4 monitorFragment(VOut in [[stage_in]],
                                texture2d<float> t0 [[texture(0)]],
                                texture2d<float> t1 [[texture(1)]],
                                texture3d<float> lut [[texture(2)]],
                                constant Uni &u [[buffer(0)]]) {
    float2 up = u.crop.xy + in.uv * u.crop.zw;
    float2 bc = u.rotated ? float2(up.y, 1.0 - up.x) : up;

    float3 rgb;
    if (u.input == 1) rgb = t0.sample(smp, bc).rgb;
    else rgb = toRGB(t0.sample(smp, bc).r, t1.sample(smp, bc).rg, u);

    float3 out = display(rgb, u, lut);
    float L = dot(out, float3(0.2126, 0.7152, 0.0722));

    if (u.falseColor) {
        float3 f = float3(L);
        if (L < 0.025) f = float3(0.55, 0.1, 0.75);
        else if (L < 0.045) f = float3(0.15, 0.35, 1.0);
        else if (L > 0.38 && L < 0.43) f = float3(0.25, 0.85, 0.35);
        else if (L > 0.52 && L < 0.57) f = float3(1.0, 0.55, 0.7);
        else if (L >= 0.99) f = float3(1.0, 0.15, 0.1);
        else if (L >= 0.96) f = float3(1.0, 0.9, 0.2);
        out = f;
    }

    if (u.zebra && L >= u.zebraLevel) {
        float s = fract((in.pos.x + in.pos.y) / 11.0);
        out = s < 0.45 ? mix(out, float3(1.0), 0.85) : mix(out, float3(0.0), 0.55);
    }

    if (u.peaking) {
        // One camera pixel apart: only fine, in-focus detail is that sharp.
        float2 d = 1.0 / float2(t0.get_width(), t0.get_height());
        float tl = lumaAt(bc + float2(-d.x, -d.y), t0, u), t = lumaAt(bc + float2(0, -d.y), t0, u), tr = lumaAt(bc + float2(d.x, -d.y), t0, u);
        float l = lumaAt(bc + float2(-d.x, 0), t0, u), r = lumaAt(bc + float2(d.x, 0), t0, u);
        float bl = lumaAt(bc + float2(-d.x, d.y), t0, u), b = lumaAt(bc + float2(0, d.y), t0, u), br = lumaAt(bc + float2(d.x, d.y), t0, u);
        float gx = (tr + 2 * r + br) - (tl + 2 * l + bl);
        float gy = (bl + 2 * b + br) - (tl + 2 * t + tr);
        float g = sqrt(gx * gx + gy * gy);
        float th = u.transfer == 2 ? 0.22 : 0.32;
        if (g > th) out = mix(out, u.peak.rgb, smoothstep(th, th * 1.5, g));
    }

    return float4(out, 1.0);
}
"""#
