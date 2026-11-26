const std = @import("std");
const types = @import("types.zig");
const scene = @import("scene.zig");

inline fn sanitizeRgba(c: types.Rgba) [4]f32 {
    return .{
        std.math.clamp(types.sanitizeFloat(c.r, 0.0), 0.0, 1.0),
        std.math.clamp(types.sanitizeFloat(c.g, 0.0), 0.0, 1.0),
        std.math.clamp(types.sanitizeFloat(c.b, 0.0), 0.0, 1.0),
        std.math.clamp(types.sanitizeFloat(c.a, 0.0), 0.0, 1.0),
    };
}

/// Shared per-frame viewport & atlas constant buffer (`cbuffer` slot b0).
/// Exact 16-byte HLSL/WGSL alignment (32 bytes).
pub const ViewportUniforms = extern struct {
    viewport_size: [2]f32,
    scale_factor: f32,
    _pad0: f32 = 0,
    atlas_size: [2]f32,
    base_instance: u32 = 0,
    _pad1: u32 = 0,
};

/// Constant buffer for Primitive 6 (`PathDraw`, slot b0).
/// Exact 16-byte HLSL/WGSL alignment (48 bytes).
pub const PathUniforms = extern struct {
    viewport_size: [2]f32,
    scale_factor: f32,
    _pad0: f32 = 0,
    content_mask: [4]f32,
    color: [4]f32,
};

/// GPU StructuredBuffer instance for Primitive 1: SDF Rounded Quad (128 bytes).
pub const QuadInstance = extern struct {
    bounds: [4]f32, // x, y, w, h (logical px)
    content_mask: [4]f32, // x, y, w, h (logical px)
    corner_radii: [4]f32, // tl, tr, br, bl (logical px)
    background: [4]f32, // r, g, b, a (straight sRGB)
    background_end: [4]f32, // r, g, b, a (bottom gradient stop)
    border_widths: [4]f32, // top, right, bottom, left (logical px)
    border_color: [4]f32, // r, g, b, a (straight sRGB)
    flags: u32, // bit 0: has_gradient
    _pad: [3]u32 = .{ 0, 0, 0 },

    pub fn fromScene(q: scene.Quad) QuadInstance {
        return .{
            .bounds = .{
                types.sanitizeFloat(q.bounds.origin.x, 0),
                types.sanitizeFloat(q.bounds.origin.y, 0),
                types.sanitizeNonNeg(q.bounds.size.width),
                types.sanitizeNonNeg(q.bounds.size.height),
            },
            .content_mask = .{
                types.sanitizeFloat(q.content_mask.bounds.origin.x, 0),
                types.sanitizeFloat(q.content_mask.bounds.origin.y, 0),
                types.sanitizeNonNeg(q.content_mask.bounds.size.width),
                types.sanitizeNonNeg(q.content_mask.bounds.size.height),
            },
            .corner_radii = .{
                types.sanitizeNonNeg(q.corner_radii.top_left),
                types.sanitizeNonNeg(q.corner_radii.top_right),
                types.sanitizeNonNeg(q.corner_radii.bottom_right),
                types.sanitizeNonNeg(q.corner_radii.bottom_left),
            },
            .background = sanitizeRgba(q.background),
            .background_end = sanitizeRgba(q.background_end),
            .border_widths = .{
                types.sanitizeNonNeg(q.border_widths.top),
                types.sanitizeNonNeg(q.border_widths.right),
                types.sanitizeNonNeg(q.border_widths.bottom),
                types.sanitizeNonNeg(q.border_widths.left),
            },
            .border_color = sanitizeRgba(q.border_color),
            .flags = if (q.has_gradient) 1 else 0,
        };
    }
};

/// GPU StructuredBuffer instance for Primitive 2: Analytic Gaussian Shadow (80 bytes).
pub const ShadowInstance = extern struct {
    bounds: [4]f32, // x, y, w, h (unexpanded shadow caster box)
    content_mask: [4]f32, // x, y, w, h
    corner_radii: [4]f32, // tl, tr, br, bl
    color: [4]f32, // r, g, b, a
    blur_radius: f32,
    _pad: [3]u32 = .{ 0, 0, 0 },

    pub fn fromScene(s: scene.Shadow) ShadowInstance {
        return .{
            .bounds = .{
                types.sanitizeFloat(s.bounds.origin.x, 0),
                types.sanitizeFloat(s.bounds.origin.y, 0),
                types.sanitizeNonNeg(s.bounds.size.width),
                types.sanitizeNonNeg(s.bounds.size.height),
            },
            .content_mask = .{
                types.sanitizeFloat(s.content_mask.bounds.origin.x, 0),
                types.sanitizeFloat(s.content_mask.bounds.origin.y, 0),
                types.sanitizeNonNeg(s.content_mask.bounds.size.width),
                types.sanitizeNonNeg(s.content_mask.bounds.size.height),
            },
            .corner_radii = .{
                types.sanitizeNonNeg(s.corner_radii.top_left),
                types.sanitizeNonNeg(s.corner_radii.top_right),
                types.sanitizeNonNeg(s.corner_radii.bottom_right),
                types.sanitizeNonNeg(s.corner_radii.bottom_left),
            },
            .color = sanitizeRgba(s.color),
            .blur_radius = types.sanitizeNonNeg(s.blur_radius),
        };
    }
};

/// GPU StructuredBuffer instance for Primitive 3: Monochrome R8 Glyph Sprite (64 bytes).
pub const MonoSpriteInstance = extern struct {
    bounds: [4]f32, // x, y, w, h
    content_mask: [4]f32, // x, y, w, h
    tile_uv: [4]f32, // atlas x, y, w, h (texels)
    color: [4]f32, // r, g, b, a tint

    pub fn fromScene(m: scene.MonochromeSprite) MonoSpriteInstance {
        return .{
            .bounds = .{
                types.sanitizeFloat(m.bounds.origin.x, 0),
                types.sanitizeFloat(m.bounds.origin.y, 0),
                types.sanitizeNonNeg(m.bounds.size.width),
                types.sanitizeNonNeg(m.bounds.size.height),
            },
            .content_mask = .{
                types.sanitizeFloat(m.content_mask.bounds.origin.x, 0),
                types.sanitizeFloat(m.content_mask.bounds.origin.y, 0),
                types.sanitizeNonNeg(m.content_mask.bounds.size.width),
                types.sanitizeNonNeg(m.content_mask.bounds.size.height),
            },
            .tile_uv = .{
                @floatFromInt(m.tile.x),
                @floatFromInt(m.tile.y),
                @floatFromInt(m.tile.width),
                @floatFromInt(m.tile.height),
            },
            .color = sanitizeRgba(m.color),
        };
    }
};

/// GPU StructuredBuffer instance for Primitive 4: Polychrome RGBA8 Sprite (80 bytes).
pub const PolySpriteInstance = extern struct {
    bounds: [4]f32, // x, y, w, h
    content_mask: [4]f32, // x, y, w, h
    tile_uv: [4]f32, // atlas x, y, w, h (texels)
    corner_radii: [4]f32, // tl, tr, br, bl
    opacity: f32,
    _pad: [3]u32 = .{ 0, 0, 0 },

    pub fn fromScene(p: scene.PolychromeSprite) PolySpriteInstance {
        return .{
            .bounds = .{
                types.sanitizeFloat(p.bounds.origin.x, 0),
                types.sanitizeFloat(p.bounds.origin.y, 0),
                types.sanitizeNonNeg(p.bounds.size.width),
                types.sanitizeNonNeg(p.bounds.size.height),
            },
            .content_mask = .{
                types.sanitizeFloat(p.content_mask.bounds.origin.x, 0),
                types.sanitizeFloat(p.content_mask.bounds.origin.y, 0),
                types.sanitizeNonNeg(p.content_mask.bounds.size.width),
                types.sanitizeNonNeg(p.content_mask.bounds.size.height),
            },
            .tile_uv = .{
                @floatFromInt(p.tile.x),
                @floatFromInt(p.tile.y),
                @floatFromInt(p.tile.width),
                @floatFromInt(p.tile.height),
            },
            .corner_radii = .{
                types.sanitizeNonNeg(p.corner_radii.top_left),
                types.sanitizeNonNeg(p.corner_radii.top_right),
                types.sanitizeNonNeg(p.corner_radii.bottom_right),
                types.sanitizeNonNeg(p.corner_radii.bottom_left),
            },
            .opacity = std.math.clamp(types.sanitizeFloat(p.opacity, 1.0), 0.0, 1.0),
        };
    }
};

/// GPU StructuredBuffer instance for Primitive 5: Straight or Wavy Underline (64 bytes).
pub const UnderlineInstance = extern struct {
    bounds: [4]f32, // x, y, w, h
    content_mask: [4]f32, // x, y, w, h
    color: [4]f32, // r, g, b, a
    thickness: f32,
    wavy: u32, // 0 = straight, 1 = sinusoidal wavy
    _pad: [2]u32 = .{ 0, 0 },

    pub fn fromScene(u: scene.Underline) UnderlineInstance {
        return .{
            .bounds = .{
                types.sanitizeFloat(u.bounds.origin.x, 0),
                types.sanitizeFloat(u.bounds.origin.y, 0),
                types.sanitizeNonNeg(u.bounds.size.width),
                types.sanitizeNonNeg(u.bounds.size.height),
            },
            .content_mask = .{
                types.sanitizeFloat(u.content_mask.bounds.origin.x, 0),
                types.sanitizeFloat(u.content_mask.bounds.origin.y, 0),
                types.sanitizeNonNeg(u.content_mask.bounds.size.width),
                types.sanitizeNonNeg(u.content_mask.bounds.size.height),
            },
            .color = sanitizeRgba(u.color),
            .thickness = types.sanitizeNonNeg(u.thickness),
            .wavy = if (u.wavy) 1 else 0,
        };
    }
};

comptime {
    if (@sizeOf(ViewportUniforms) != 32) @compileError("ViewportUniforms must be 32 bytes");
    if (@sizeOf(PathUniforms) != 48) @compileError("PathUniforms must be 48 bytes");
    if (@sizeOf(QuadInstance) != 128) @compileError("QuadInstance must be 128 bytes");
    if (@sizeOf(ShadowInstance) != 80) @compileError("ShadowInstance must be 80 bytes");
    if (@sizeOf(MonoSpriteInstance) != 64) @compileError("MonoSpriteInstance must be 64 bytes");
    if (@sizeOf(PolySpriteInstance) != 80) @compileError("PolySpriteInstance must be 80 bytes");
    if (@sizeOf(UnderlineInstance) != 64) @compileError("UnderlineInstance must be 64 bytes");
    if (@sizeOf(scene.PathVertex) != 8) @compileError("PathVertex must be 8 bytes");
    if (@offsetOf(QuadInstance, "flags") != 112) @compileError("QuadInstance.flags offset mismatch");
    if (@offsetOf(ShadowInstance, "blur_radius") != 64) @compileError("ShadowInstance.blur_radius offset mismatch");
    if (@offsetOf(PolySpriteInstance, "opacity") != 64) @compileError("PolySpriteInstance.opacity offset mismatch");
    if (@offsetOf(UnderlineInstance, "thickness") != 48) @compileError("UnderlineInstance.thickness offset mismatch");
}

// ============================================================================
// Direct3D 11 HLSL (Shader Model 5.0: vs_5_0 / ps_5_0)
// All 6 GPUI primitives with premultiplied alpha output (ONE, INV_SRC_ALPHA).
// ============================================================================

pub const QUAD_HLSL: []const u8 =
    \\cbuffer ViewportUniforms : register(b0) {
    \\    float2 viewport_size;
    \\    float scale_factor;
    \\    float _pad0;
    \\    float2 atlas_size;
    \\    uint base_instance;
    \\    uint _pad1;
    \\};
    \\
    \\struct QuadInstance {
    \\    float4 bounds;
    \\    float4 content_mask;
    \\    float4 corner_radii;
    \\    float4 background;
    \\    float4 background_end;
    \\    float4 border_widths;
    \\    float4 border_color;
    \\    uint flags;
    \\    uint3 _pad;
    \\};
    \\
    \\StructuredBuffer<QuadInstance> instances : register(t0);
    \\
    \\struct VSOut {
    \\    float4 position : SV_Position;
    \\    nointerpolation uint instance_id : TEXCOORD0;
    \\};
    \\
    \\float2 unit_corner(uint vid) {
    \\    static const float2 corners[6] = {
    \\        float2(0.0, 0.0), float2(1.0, 0.0), float2(0.0, 1.0),
    \\        float2(0.0, 1.0), float2(1.0, 0.0), float2(1.0, 1.0)
    \\    };
    \\    return corners[vid];
    \\}
    \\
    \\float sd_rounded_box(float2 pos, float4 rect, float4 radii) {
    \\    float2 half_size = rect.zw * 0.5;
    \\    float2 center = rect.xy + half_size;
    \\    float2 p = pos - center;
    \\    float max_r = 0.5 * min(rect.z, rect.w);
    \\    float4 r = clamp(radii, 0.0, max_r);
    \\    float corner = (p.x < 0.0) ? ((p.y < 0.0) ? r.x : r.w) : ((p.y < 0.0) ? r.y : r.z);
    \\    float2 q = abs(p) - half_size + float2(corner, corner);
    \\    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - corner;
    \\}
    \\
    \\VSOut vs_main(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    \\    uint idx = iid + base_instance;
    \\    QuadInstance q = instances[idx];
    \\    float4 rect = q.bounds * scale_factor;
    \\    float2 uv = unit_corner(vid);
    \\    float2 px = rect.xy - float2(1.0, 1.0) + uv * (rect.zw + float2(2.0, 2.0));
    \\    float2 ndc = float2((px.x / viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / viewport_size.y) * 2.0);
    \\    VSOut o;
    \\    o.position = float4(ndc, 0.0, 1.0);
    \\    o.instance_id = idx;
    \\    return o;
    \\}
    \\
    \\float4 ps_main(VSOut input) : SV_Target {
    \\    QuadInstance q = instances[input.instance_id];
    \\    float2 pos = input.position.xy;
    \\    float4 mask = q.content_mask * scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    float4 rect = q.bounds * scale_factor;
    \\    float4 radii = clamp(q.corner_radii * scale_factor, 0.0, 0.5 * min(rect.z, rect.w));
    \\    float outer_d = sd_rounded_box(pos, rect, radii);
    \\    float outer_alpha = saturate(0.5 - outer_d);
    \\    if (outer_alpha <= 0.0001) discard;
    \\
    \\    float4 fill = q.background;
    \\    if ((q.flags & 1u) != 0u) {
    \\        float t = saturate((pos.y - rect.y) / max(rect.w, 1e-5));
    \\        fill = lerp(q.background, q.background_end, t);
    \\    }
    \\    float4 out_pm = float4(fill.rgb * fill.a, fill.a);
    \\
    \\    float4 bw = q.border_widths * scale_factor;
    \\    if (q.border_color.a > 0.0001 && (bw.x > 0.0 || bw.y > 0.0 || bw.z > 0.0 || bw.w > 0.0)) {
    \\        float iw = max(0.0, rect.z - bw.w - bw.y);
    \\        float ih = max(0.0, rect.w - bw.x - bw.z);
    \\        float border_mix = 1.0;
    \\        if (iw > 0.0 && ih > 0.0) {
    \\            float4 inner_rect = float4(rect.x + bw.w, rect.y + bw.x, iw, ih);
    \\            float4 inner_radii = float4(
    \\                max(0.0, radii.x - max(bw.w, bw.x)),
    \\                max(0.0, radii.y - max(bw.y, bw.x)),
    \\                max(0.0, radii.z - max(bw.y, bw.z)),
    \\                max(0.0, radii.w - max(bw.w, bw.z))
    \\            );
    \\            float inner_d = sd_rounded_box(pos, inner_rect, inner_radii);
    \\            border_mix = saturate(0.5 + inner_d);
    \\        }
    \\        float ba = q.border_color.a * border_mix;
    \\        float4 border_pm = float4(q.border_color.rgb * ba, ba);
    \\        out_pm = border_pm + out_pm * (1.0 - ba);
    \\    }
    \\    return out_pm * outer_alpha;
    \\}
;

pub const SHADOW_HLSL: []const u8 =
    \\cbuffer ViewportUniforms : register(b0) {
    \\    float2 viewport_size;
    \\    float scale_factor;
    \\    float _pad0;
    \\    float2 atlas_size;
    \\    uint base_instance;
    \\    uint _pad1;
    \\};
    \\
    \\struct ShadowInstance {
    \\    float4 bounds;
    \\    float4 content_mask;
    \\    float4 corner_radii;
    \\    float4 color;
    \\    float blur_radius;
    \\    uint3 _pad;
    \\};
    \\
    \\StructuredBuffer<ShadowInstance> instances : register(t0);
    \\
    \\struct VSOut {
    \\    float4 position : SV_Position;
    \\    nointerpolation uint instance_id : TEXCOORD0;
    \\};
    \\
    \\float2 unit_corner(uint vid) {
    \\    static const float2 corners[6] = {
    \\        float2(0.0, 0.0), float2(1.0, 0.0), float2(0.0, 1.0),
    \\        float2(0.0, 1.0), float2(1.0, 0.0), float2(1.0, 1.0)
    \\    };
    \\    return corners[vid];
    \\}
    \\
    \\float approx_erf(float x) {
    \\    float s = (x < 0.0) ? -1.0 : 1.0;
    \\    float a = abs(x);
    \\    float x1 = 1.0 + a * (0.278393 + a * (0.230389 + a * (0.000972 + a * 0.078108)));
    \\    float x2 = x1 * x1;
    \\    return s - s / (x2 * x2);
    \\}
    \\
    \\float gaussian_1d(float x, float sigma) {
    \\    static const float INV_SQRT_2PI = 0.3989422804;
    \\    return exp(-(x * x) / (2.0 * sigma * sigma)) * (INV_SQRT_2PI / sigma);
    \\}
    \\
    \\float rounded_box_shadow_x(float x, float y, float sigma, float corner, float2 half_size) {
    \\    float delta = min(half_size.y - corner - abs(y), 0.0);
    \\    float curved = half_size.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
    \\    float inv_s = 0.7071067812 / sigma;
    \\    return 0.5 * (approx_erf((x + curved) * inv_s) - approx_erf((x - curved) * inv_s));
    \\}
    \\
    \\float rounded_box_shadow(float2 p, float2 half_size, float sigma, float corner) {
    \\    float low = p.y - half_size.y;
    \\    float high = p.y + half_size.y;
    \\    float start = clamp(-3.0 * sigma, low, high);
    \\    float end = clamp(3.0 * sigma, low, high);
    \\    float step_y = (end - start) * 0.25;
    \\    if (step_y <= 1e-6) return 0.0;
    \\    float y = start + step_y * 0.5;
    \\    float value = 0.0;
    \\    [unroll]
    \\    for (int i = 0; i < 4; ++i) {
    \\        value += rounded_box_shadow_x(p.x, p.y - y, sigma, corner, half_size) * gaussian_1d(y, sigma) * step_y;
    \\        y += step_y;
    \\    }
    \\    return saturate(value);
    \\}
    \\
    \\VSOut vs_main(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    \\    uint idx = iid + base_instance;
    \\    ShadowInstance s = instances[idx];
    \\    float4 rect = s.bounds * scale_factor;
    \\    float blur = s.blur_radius * scale_factor;
    \\    float margin = (blur > 0.001) ? (max(blur * 0.5, 0.5) * 3.0 + 1.0) : 1.0;
    \\    float2 uv = unit_corner(vid);
    \\    float2 px = rect.xy - float2(margin, margin) + uv * (rect.zw + float2(margin * 2.0, margin * 2.0));
    \\    float2 ndc = float2((px.x / viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / viewport_size.y) * 2.0);
    \\    VSOut o;
    \\    o.position = float4(ndc, 0.0, 1.0);
    \\    o.instance_id = idx;
    \\    return o;
    \\}
    \\
    \\float4 ps_main(VSOut input) : SV_Target {
    \\    ShadowInstance s = instances[input.instance_id];
    \\    float2 pos = input.position.xy;
    \\    float4 mask = s.content_mask * scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    float4 rect = s.bounds * scale_factor;
    \\    float2 half_size = rect.zw * 0.5;
    \\    float2 p = pos - (rect.xy + half_size);
    \\    float max_r = min(half_size.x, half_size.y);
    \\    float4 r = clamp(s.corner_radii * scale_factor, 0.0, max_r);
    \\    float corner = (p.x < 0.0) ? ((p.y < 0.0) ? r.x : r.w) : ((p.y < 0.0) ? r.y : r.z);
    \\    float blur = s.blur_radius * scale_factor;
    \\    float cov = 0.0;
    \\    if (blur <= 0.001) {
    \\        float2 q = abs(p) - half_size + float2(corner, corner);
    \\        float d = min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - corner;
    \\        cov = saturate(0.5 - d);
    \\    } else {
    \\        float sigma = max(blur * 0.5, 0.5);
    \\        cov = rounded_box_shadow(p, half_size, sigma, corner);
    \\    }
    \\    float a = s.color.a * cov;
    \\    if (a <= 0.0001) discard;
    \\    return float4(s.color.rgb * a, a);
    \\}
;

pub const MONO_SPRITE_HLSL: []const u8 =
    \\cbuffer ViewportUniforms : register(b0) {
    \\    float2 viewport_size;
    \\    float scale_factor;
    \\    float _pad0;
    \\    float2 atlas_size;
    \\    uint base_instance;
    \\    uint _pad1;
    \\};
    \\
    \\struct MonoSpriteInstance {
    \\    float4 bounds;
    \\    float4 content_mask;
    \\    float4 tile_uv;
    \\    float4 color;
    \\};
    \\
    \\StructuredBuffer<MonoSpriteInstance> instances : register(t0);
    \\Texture2D<float> atlas_tex : register(t1);
    \\SamplerState atlas_sampler : register(s0);
    \\
    \\struct VSOut {
    \\    float4 position : SV_Position;
    \\    float2 uv : TEXCOORD0;
    \\    nointerpolation uint instance_id : TEXCOORD1;
    \\};
    \\
    \\float2 unit_corner(uint vid) {
    \\    static const float2 corners[6] = {
    \\        float2(0.0, 0.0), float2(1.0, 0.0), float2(0.0, 1.0),
    \\        float2(0.0, 1.0), float2(1.0, 0.0), float2(1.0, 1.0)
    \\    };
    \\    return corners[vid];
    \\}
    \\
    \\VSOut vs_main(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    \\    uint idx = iid + base_instance;
    \\    MonoSpriteInstance sp = instances[idx];
    \\    float4 rect = sp.bounds * scale_factor;
    \\    float2 uv = unit_corner(vid);
    \\    float2 px = rect.xy + uv * rect.zw;
    \\    float2 ndc = float2((px.x / viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / viewport_size.y) * 2.0);
    \\    VSOut o;
    \\    o.position = float4(ndc, 0.0, 1.0);
    \\    o.uv = uv;
    \\    o.instance_id = idx;
    \\    return o;
    \\}
    \\
    \\float4 ps_main(VSOut input) : SV_Target {
    \\    MonoSpriteInstance sp = instances[input.instance_id];
    \\    float2 pos = input.position.xy;
    \\    float4 mask = sp.content_mask * scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    float2 texel = sp.tile_uv.xy + clamp(input.uv, 0.0, 1.0) * sp.tile_uv.zw;
    \\    float2 min_tc = sp.tile_uv.xy + float2(0.5, 0.5);
    \\    float2 max_tc = max(min_tc, sp.tile_uv.xy + sp.tile_uv.zw - float2(0.5, 0.5));
    \\    float2 clamped = clamp(texel, min_tc, max_tc) / max(atlas_size, float2(1.0, 1.0));
    \\    float cov = atlas_tex.Sample(atlas_sampler, clamped);
    \\    float a = sp.color.a * cov;
    \\    if (a <= 0.0001) discard;
    \\    return float4(sp.color.rgb * a, a);
    \\}
;

pub const POLY_SPRITE_HLSL: []const u8 =
    \\cbuffer ViewportUniforms : register(b0) {
    \\    float2 viewport_size;
    \\    float scale_factor;
    \\    float _pad0;
    \\    float2 atlas_size;
    \\    uint base_instance;
    \\    uint _pad1;
    \\};
    \\
    \\struct PolySpriteInstance {
    \\    float4 bounds;
    \\    float4 content_mask;
    \\    float4 tile_uv;
    \\    float4 corner_radii;
    \\    float opacity;
    \\    uint3 _pad;
    \\};
    \\
    \\StructuredBuffer<PolySpriteInstance> instances : register(t0);
    \\Texture2D<float4> atlas_tex : register(t1);
    \\SamplerState atlas_sampler : register(s0);
    \\
    \\struct VSOut {
    \\    float4 position : SV_Position;
    \\    float2 uv : TEXCOORD0;
    \\    nointerpolation uint instance_id : TEXCOORD1;
    \\};
    \\
    \\float2 unit_corner(uint vid) {
    \\    static const float2 corners[6] = {
    \\        float2(0.0, 0.0), float2(1.0, 0.0), float2(0.0, 1.0),
    \\        float2(0.0, 1.0), float2(1.0, 0.0), float2(1.0, 1.0)
    \\    };
    \\    return corners[vid];
    \\}
    \\
    \\float sd_rounded_box(float2 pos, float4 rect, float4 radii) {
    \\    float2 half_size = rect.zw * 0.5;
    \\    float2 p = pos - (rect.xy + half_size);
    \\    float max_r = 0.5 * min(rect.z, rect.w);
    \\    float4 r = clamp(radii, 0.0, max_r);
    \\    float corner = (p.x < 0.0) ? ((p.y < 0.0) ? r.x : r.w) : ((p.y < 0.0) ? r.y : r.z);
    \\    float2 q = abs(p) - half_size + float2(corner, corner);
    \\    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - corner;
    \\}
    \\
    \\VSOut vs_main(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    \\    uint idx = iid + base_instance;
    \\    PolySpriteInstance sp = instances[idx];
    \\    float4 rect = sp.bounds * scale_factor;
    \\    float2 uv = unit_corner(vid);
    \\    float2 px = rect.xy + uv * rect.zw;
    \\    float2 ndc = float2((px.x / viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / viewport_size.y) * 2.0);
    \\    VSOut o;
    \\    o.position = float4(ndc, 0.0, 1.0);
    \\    o.uv = uv;
    \\    o.instance_id = idx;
    \\    return o;
    \\}
    \\
    \\float4 ps_main(VSOut input) : SV_Target {
    \\    PolySpriteInstance sp = instances[input.instance_id];
    \\    float2 pos = input.position.xy;
    \\    float4 mask = sp.content_mask * scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    float4 rect = sp.bounds * scale_factor;
    \\    float4 radii = sp.corner_radii * scale_factor;
    \\    float corner_alpha = 1.0;
    \\    if (radii.x > 0.0 || radii.y > 0.0 || radii.z > 0.0 || radii.w > 0.0) {
    \\        corner_alpha = saturate(0.5 - sd_rounded_box(pos, rect, radii));
    \\        if (corner_alpha <= 0.0001) discard;
    \\    }
    \\    float2 texel = sp.tile_uv.xy + clamp(input.uv, 0.0, 1.0) * sp.tile_uv.zw;
    \\    float2 min_tc = sp.tile_uv.xy + float2(0.5, 0.5);
    \\    float2 max_tc = max(min_tc, sp.tile_uv.xy + sp.tile_uv.zw - float2(0.5, 0.5));
    \\    float2 clamped = clamp(texel, min_tc, max_tc) / max(atlas_size, float2(1.0, 1.0));
    \\    float4 tex = atlas_tex.Sample(atlas_sampler, clamped);
    \\    float a = tex.a * sp.opacity * corner_alpha;
    \\    if (a <= 0.0001) discard;
    \\    return float4(tex.rgb * a, a);
    \\}
;

pub const UNDERLINE_HLSL: []const u8 =
    \\cbuffer ViewportUniforms : register(b0) {
    \\    float2 viewport_size;
    \\    float scale_factor;
    \\    float _pad0;
    \\    float2 atlas_size;
    \\    uint base_instance;
    \\    uint _pad1;
    \\};
    \\
    \\struct UnderlineInstance {
    \\    float4 bounds;
    \\    float4 content_mask;
    \\    float4 color;
    \\    float thickness;
    \\    uint wavy;
    \\    uint2 _pad;
    \\};
    \\
    \\StructuredBuffer<UnderlineInstance> instances : register(t0);
    \\
    \\struct VSOut {
    \\    float4 position : SV_Position;
    \\    nointerpolation uint instance_id : TEXCOORD0;
    \\};
    \\
    \\float2 unit_corner(uint vid) {
    \\    static const float2 corners[6] = {
    \\        float2(0.0, 0.0), float2(1.0, 0.0), float2(0.0, 1.0),
    \\        float2(0.0, 1.0), float2(1.0, 0.0), float2(1.0, 1.0)
    \\    };
    \\    return corners[vid];
    \\}
    \\
    \\VSOut vs_main(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    \\    uint idx = iid + base_instance;
    \\    UnderlineInstance u = instances[idx];
    \\    float4 rect = u.bounds * scale_factor;
    \\    float ht = max(u.thickness * scale_factor * 0.5, 0.5);
    \\    float pad_y = (u.wavy != 0u) ? (max(min(rect.w * 0.35, 3.0 * scale_factor), 0.75 * scale_factor) + ht + 1.5) : (ht + 1.5);
    \\    float cy = rect.y + rect.w * 0.5;
    \\    float y0 = min(rect.y, cy - pad_y);
    \\    float y1 = max(rect.y + rect.w, cy + pad_y);
    \\    float2 uv = unit_corner(vid);
    \\    float2 px = float2(rect.x - 1.0 + uv.x * (rect.z + 2.0), y0 + uv.y * (y1 - y0));
    \\    float2 ndc = float2((px.x / viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / viewport_size.y) * 2.0);
    \\    VSOut o;
    \\    o.position = float4(ndc, 0.0, 1.0);
    \\    o.instance_id = idx;
    \\    return o;
    \\}
    \\
    \\float4 ps_main(VSOut input) : SV_Target {
    \\    UnderlineInstance u = instances[input.instance_id];
    \\    float2 pos = input.position.xy;
    \\    float4 mask = u.content_mask * scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    float4 rect = u.bounds * scale_factor;
    \\    float ht = max(u.thickness * scale_factor * 0.5, 0.5);
    \\    float cy = rect.y + rect.w * 0.5;
    \\    float dx = max(rect.x - pos.x, pos.x - (rect.x + rect.z));
    \\    float dy;
    \\    if (u.wavy != 0u) {
    \\        float amp = max(min(rect.w * 0.35, 3.0 * scale_factor), 0.75 * scale_factor);
    \\        float period = max(4.0 * amp, 6.0 * scale_factor);
    \\        float omega = 6.28318530718 / period;
    \\        float phase = (pos.x - rect.x) * omega;
    \\        float wave_y = cy + amp * sin(phase);
    \\        float slope = amp * omega * cos(phase);
    \\        dy = abs(pos.y - wave_y) * rsqrt(1.0 + slope * slope) - ht;
    \\    } else {
    \\        dy = abs(pos.y - cy) - ht;
    \\    }
    \\    float cov = saturate(0.5 - max(dx, dy));
    \\    float a = u.color.a * cov;
    \\    if (a <= 0.0001) discard;
    \\    return float4(u.color.rgb * a, a);
    \\}
;

pub const PATH_HLSL: []const u8 =
    \\cbuffer PathUniforms : register(b0) {
    \\    float2 viewport_size;
    \\    float scale_factor;
    \\    float _pad0;
    \\    float4 content_mask;
    \\    float4 color;
    \\};
    \\
    \\struct VSIn {
    \\    float2 pos : POSITION;
    \\};
    \\
    \\struct VSOut {
    \\    float4 position : SV_Position;
    \\};
    \\
    \\VSOut vs_main(VSIn input) {
    \\    float2 px = input.pos * scale_factor;
    \\    float2 ndc = float2((px.x / viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / viewport_size.y) * 2.0);
    \\    VSOut o;
    \\    o.position = float4(ndc, 0.0, 1.0);
    \\    return o;
    \\}
    \\
    \\float4 ps_main(VSOut input) : SV_Target {
    \\    float2 pos = input.position.xy;
    \\    float4 mask = content_mask * scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    return float4(color.rgb * color.a, color.a);
    \\}
;

// ============================================================================
// WebGPU / Vulkan-ready WGSL (exact mathematical parity with HLSL & SoftGpu)
// ============================================================================

pub const QUAD_WGSL: []const u8 =
    \\struct ViewportUniforms {
    \\    viewport_size: vec2<f32>,
    \\    scale_factor: f32,
    \\    _pad0: f32,
    \\    atlas_size: vec2<f32>,
    \\    _pad1: vec2<f32>,
    \\};
    \\struct QuadInstance {
    \\    bounds: vec4<f32>,
    \\    content_mask: vec4<f32>,
    \\    corner_radii: vec4<f32>,
    \\    background: vec4<f32>,
    \\    background_end: vec4<f32>,
    \\    border_widths: vec4<f32>,
    \\    border_color: vec4<f32>,
    \\    flags: u32,
    \\    _pad0: u32,
    \\    _pad1: u32,
    \\    _pad2: u32,
    \\};
    \\@group(0) @binding(0) var<uniform> u_view: ViewportUniforms;
    \\@group(0) @binding(1) var<storage, read> instances: array<QuadInstance>;
    \\
    \\struct VSOut {
    \\    @builtin(position) position: vec4<f32>,
    \\    @location(0) @interpolate(flat) instance_id: u32,
    \\};
    \\
    \\fn unit_corner(vid: u32) -> vec2<f32> {
    \\    var corners = array<vec2<f32>, 6>(
    \\        vec2<f32>(0.0, 0.0), vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0),
    \\        vec2<f32>(0.0, 1.0), vec2<f32>(1.0, 0.0), vec2<f32>(1.0, 1.0),
    \\    );
    \\    return corners[vid];
    \\}
    \\
    \\fn sd_rounded_box(pos: vec2<f32>, rect: vec4<f32>, radii: vec4<f32>) -> f32 {
    \\    let half_size = rect.zw * 0.5;
    \\    let p = pos - (rect.xy + half_size);
    \\    let max_r = 0.5 * min(rect.z, rect.w);
    \\    let r = clamp(radii, vec4<f32>(0.0), vec4<f32>(max_r));
    \\    let corner = select(select(r.z, r.y, p.y < 0.0), select(r.w, r.x, p.y < 0.0), p.x < 0.0);
    \\    let q = abs(p) - half_size + vec2<f32>(corner, corner);
    \\    return min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - corner;
    \\}
    \\
    \\@vertex fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VSOut {
    \\    let q = instances[iid];
    \\    let rect = q.bounds * u_view.scale_factor;
    \\    let uv = unit_corner(vid);
    \\    let px = rect.xy - vec2<f32>(1.0) + uv * (rect.zw + vec2<f32>(2.0));
    \\    let ndc = vec2<f32>((px.x / u_view.viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / u_view.viewport_size.y) * 2.0);
    \\    return VSOut(vec4<f32>(ndc, 0.0, 1.0), iid);
    \\}
    \\
    \\@fragment fn fs_main(in: VSOut) -> @location(0) vec4<f32> {
    \\    let q = instances[in.instance_id];
    \\    let pos = in.position.xy;
    \\    let mask = q.content_mask * u_view.scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    let rect = q.bounds * u_view.scale_factor;
    \\    let radii = clamp(q.corner_radii * u_view.scale_factor, vec4<f32>(0.0), vec4<f32>(0.5 * min(rect.z, rect.w)));
    \\    let outer_alpha = clamp(0.5 - sd_rounded_box(pos, rect, radii), 0.0, 1.0);
    \\    if (outer_alpha <= 0.0001) { discard; }
    \\    var fill = q.background;
    \\    if ((q.flags & 1u) != 0u) {
    \\        let t = clamp((pos.y - rect.y) / max(rect.w, 1e-5), 0.0, 1.0);
    \\        fill = mix(q.background, q.background_end, t);
    \\    }
    \\    var out_pm = vec4<f32>(fill.rgb * fill.a, fill.a);
    \\    let bw = q.border_widths * u_view.scale_factor;
    \\    if (q.border_color.a > 0.0001 && (bw.x > 0.0 || bw.y > 0.0 || bw.z > 0.0 || bw.w > 0.0)) {
    \\        let iw = max(0.0, rect.z - bw.w - bw.y);
    \\        let ih = max(0.0, rect.w - bw.x - bw.z);
    \\        var border_mix = 1.0;
    \\        if (iw > 0.0 && ih > 0.0) {
    \\            let inner_rect = vec4<f32>(rect.x + bw.w, rect.y + bw.x, iw, ih);
    \\            let inner_radii = vec4<f32>(
    \\                max(0.0, radii.x - max(bw.w, bw.x)),
    \\                max(0.0, radii.y - max(bw.y, bw.x)),
    \\                max(0.0, radii.z - max(bw.y, bw.z)),
    \\                max(0.0, radii.w - max(bw.w, bw.z)),
    \\            );
    \\            border_mix = clamp(0.5 + sd_rounded_box(pos, inner_rect, inner_radii), 0.0, 1.0);
    \\        }
    \\        let ba = q.border_color.a * border_mix;
    \\        let border_pm = vec4<f32>(q.border_color.rgb * ba, ba);
    \\        out_pm = border_pm + out_pm * (1.0 - ba);
    \\    }
    \\    return out_pm * outer_alpha;
    \\}
;

pub const SHADOW_WGSL: []const u8 =
    \\struct ViewportUniforms {
    \\    viewport_size: vec2<f32>,
    \\    scale_factor: f32,
    \\    _pad0: f32,
    \\    atlas_size: vec2<f32>,
    \\    _pad1: vec2<f32>,
    \\};
    \\struct ShadowInstance {
    \\    bounds: vec4<f32>,
    \\    content_mask: vec4<f32>,
    \\    corner_radii: vec4<f32>,
    \\    color: vec4<f32>,
    \\    blur_radius: f32,
    \\    _pad0: u32,
    \\    _pad1: u32,
    \\    _pad2: u32,
    \\};
    \\@group(0) @binding(0) var<uniform> u_view: ViewportUniforms;
    \\@group(0) @binding(1) var<storage, read> instances: array<ShadowInstance>;
    \\
    \\struct VSOut {
    \\    @builtin(position) position: vec4<f32>,
    \\    @location(0) @interpolate(flat) instance_id: u32,
    \\};
    \\
    \\fn approx_erf(x: f32) -> f32 {
    \\    let s = select(1.0, -1.0, x < 0.0);
    \\    let a = abs(x);
    \\    let x1 = 1.0 + a * (0.278393 + a * (0.230389 + a * (0.000972 + a * 0.078108)));
    \\    let x2 = x1 * x1;
    \\    return s - s / (x2 * x2);
    \\}
    \\
    \\fn gaussian_1d(x: f32, sigma: f32) -> f32 {
    \\    return exp(-(x * x) / (2.0 * sigma * sigma)) * (0.3989422804 / sigma);
    \\}
    \\
    \\fn rounded_box_shadow_x(x: f32, y: f32, sigma: f32, corner: f32, half_size: vec2<f32>) -> f32 {
    \\    let delta = min(half_size.y - corner - abs(y), 0.0);
    \\    let curved = half_size.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
    \\    let inv_s = 0.7071067812 / sigma;
    \\    return 0.5 * (approx_erf((x + curved) * inv_s) - approx_erf((x - curved) * inv_s));
    \\}
    \\
    \\fn rounded_box_shadow(p: vec2<f32>, half_size: vec2<f32>, sigma: f32, corner: f32) -> f32 {
    \\    let low = p.y - half_size.y;
    \\    let high = p.y + half_size.y;
    \\    let start = clamp(-3.0 * sigma, low, high);
    \\    let end_y = clamp(3.0 * sigma, low, high);
    \\    let step_y = (end_y - start) * 0.25;
    \\    if (step_y <= 1e-6) { return 0.0; }
    \\    var y = start + step_y * 0.5;
    \\    var value = 0.0;
    \\    for (var i = 0; i < 4; i = i + 1) {
    \\        value = value + rounded_box_shadow_x(p.x, p.y - y, sigma, corner, half_size) * gaussian_1d(y, sigma) * step_y;
    \\        y = y + step_y;
    \\    }
    \\    return clamp(value, 0.0, 1.0);
    \\}
    \\
    \\@vertex fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VSOut {
    \\    var corners = array<vec2<f32>, 6>(
    \\        vec2<f32>(0.0, 0.0), vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0),
    \\        vec2<f32>(0.0, 1.0), vec2<f32>(1.0, 0.0), vec2<f32>(1.0, 1.0),
    \\    );
    \\    let s = instances[iid];
    \\    let rect = s.bounds * u_view.scale_factor;
    \\    let blur = s.blur_radius * u_view.scale_factor;
    \\    let margin = select(1.0, max(blur * 0.5, 0.5) * 3.0 + 1.0, blur > 0.001);
    \\    let px = rect.xy - vec2<f32>(margin) + corners[vid] * (rect.zw + vec2<f32>(margin * 2.0));
    \\    let ndc = vec2<f32>((px.x / u_view.viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / u_view.viewport_size.y) * 2.0);
    \\    return VSOut(vec4<f32>(ndc, 0.0, 1.0), iid);
    \\}
    \\
    \\@fragment fn fs_main(in: VSOut) -> @location(0) vec4<f32> {
    \\    let s = instances[in.instance_id];
    \\    let pos = in.position.xy;
    \\    let mask = s.content_mask * u_view.scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    let rect = s.bounds * u_view.scale_factor;
    \\    let half_size = rect.zw * 0.5;
    \\    let p = pos - (rect.xy + half_size);
    \\    let max_r = min(half_size.x, half_size.y);
    \\    let r = clamp(s.corner_radii * u_view.scale_factor, vec4<f32>(0.0), vec4<f32>(max_r));
    \\    let corner = select(select(r.z, r.y, p.y < 0.0), select(r.w, r.x, p.y < 0.0), p.x < 0.0);
    \\    let blur = s.blur_radius * u_view.scale_factor;
    \\    var cov = 0.0;
    \\    if (blur <= 0.001) {
    \\        let q = abs(p) - half_size + vec2<f32>(corner);
    \\        let d = min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - corner;
    \\        cov = clamp(0.5 - d, 0.0, 1.0);
    \\    } else {
    \\        cov = rounded_box_shadow(p, half_size, max(blur * 0.5, 0.5), corner);
    \\    }
    \\    let a = s.color.a * cov;
    \\    if (a <= 0.0001) { discard; }
    \\    return vec4<f32>(s.color.rgb * a, a);
    \\}
;

pub const MONO_SPRITE_WGSL: []const u8 =
    \\struct ViewportUniforms {
    \\    viewport_size: vec2<f32>,
    \\    scale_factor: f32,
    \\    _pad0: f32,
    \\    atlas_size: vec2<f32>,
    \\    _pad1: vec2<f32>,
    \\};
    \\struct MonoSpriteInstance {
    \\    bounds: vec4<f32>,
    \\    content_mask: vec4<f32>,
    \\    tile_uv: vec4<f32>,
    \\    color: vec4<f32>,
    \\};
    \\@group(0) @binding(0) var<uniform> u_view: ViewportUniforms;
    \\@group(0) @binding(1) var<storage, read> instances: array<MonoSpriteInstance>;
    \\@group(0) @binding(2) var atlas_tex: texture_2d<f32>;
    \\@group(0) @binding(3) var atlas_sampler: sampler;
    \\
    \\struct VSOut {
    \\    @builtin(position) position: vec4<f32>,
    \\    @location(0) uv: vec2<f32>,
    \\    @location(1) @interpolate(flat) instance_id: u32,
    \\};
    \\
    \\@vertex fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VSOut {
    \\    var corners = array<vec2<f32>, 6>(
    \\        vec2<f32>(0.0, 0.0), vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0),
    \\        vec2<f32>(0.0, 1.0), vec2<f32>(1.0, 0.0), vec2<f32>(1.0, 1.0),
    \\    );
    \\    let sp = instances[iid];
    \\    let rect = sp.bounds * u_view.scale_factor;
    \\    let uv = corners[vid];
    \\    let px = rect.xy + uv * rect.zw;
    \\    let ndc = vec2<f32>((px.x / u_view.viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / u_view.viewport_size.y) * 2.0);
    \\    return VSOut(vec4<f32>(ndc, 0.0, 1.0), uv, iid);
    \\}
    \\
    \\@fragment fn fs_main(in: VSOut) -> @location(0) vec4<f32> {
    \\    let sp = instances[in.instance_id];
    \\    let pos = in.position.xy;
    \\    let mask = sp.content_mask * u_view.scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    let texel = sp.tile_uv.xy + clamp(in.uv, vec2<f32>(0.0), vec2<f32>(1.0)) * sp.tile_uv.zw;
    \\    let min_tc = sp.tile_uv.xy + vec2<f32>(0.5);
    \\    let max_tc = max(min_tc, sp.tile_uv.xy + sp.tile_uv.zw - vec2<f32>(0.5));
    \\    let clamped = clamp(texel, min_tc, max_tc) / max(u_view.atlas_size, vec2<f32>(1.0));
    \\    let cov = textureSample(atlas_tex, atlas_sampler, clamped).r;
    \\    let a = sp.color.a * cov;
    \\    if (a <= 0.0001) { discard; }
    \\    return vec4<f32>(sp.color.rgb * a, a);
    \\}
;

pub const POLY_SPRITE_WGSL: []const u8 =
    \\struct ViewportUniforms {
    \\    viewport_size: vec2<f32>,
    \\    scale_factor: f32,
    \\    _pad0: f32,
    \\    atlas_size: vec2<f32>,
    \\    _pad1: vec2<f32>,
    \\};
    \\struct PolySpriteInstance {
    \\    bounds: vec4<f32>,
    \\    content_mask: vec4<f32>,
    \\    tile_uv: vec4<f32>,
    \\    corner_radii: vec4<f32>,
    \\    opacity: f32,
    \\    _pad0: u32,
    \\    _pad1: u32,
    \\    _pad2: u32,
    \\};
    \\@group(0) @binding(0) var<uniform> u_view: ViewportUniforms;
    \\@group(0) @binding(1) var<storage, read> instances: array<PolySpriteInstance>;
    \\@group(0) @binding(2) var atlas_tex: texture_2d<f32>;
    \\@group(0) @binding(3) var atlas_sampler: sampler;
    \\
    \\struct VSOut {
    \\    @builtin(position) position: vec4<f32>,
    \\    @location(0) uv: vec2<f32>,
    \\    @location(1) @interpolate(flat) instance_id: u32,
    \\};
    \\
    \\fn sd_rounded_box(pos: vec2<f32>, rect: vec4<f32>, radii: vec4<f32>) -> f32 {
    \\    let half_size = rect.zw * 0.5;
    \\    let p = pos - (rect.xy + half_size);
    \\    let max_r = 0.5 * min(rect.z, rect.w);
    \\    let r = clamp(radii, vec4<f32>(0.0), vec4<f32>(max_r));
    \\    let corner = select(select(r.z, r.y, p.y < 0.0), select(r.w, r.x, p.y < 0.0), p.x < 0.0);
    \\    let q = abs(p) - half_size + vec2<f32>(corner);
    \\    return min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - corner;
    \\}
    \\
    \\@vertex fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VSOut {
    \\    var corners = array<vec2<f32>, 6>(
    \\        vec2<f32>(0.0, 0.0), vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0),
    \\        vec2<f32>(0.0, 1.0), vec2<f32>(1.0, 0.0), vec2<f32>(1.0, 1.0),
    \\    );
    \\    let sp = instances[iid];
    \\    let rect = sp.bounds * u_view.scale_factor;
    \\    let uv = corners[vid];
    \\    let px = rect.xy + uv * rect.zw;
    \\    let ndc = vec2<f32>((px.x / u_view.viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / u_view.viewport_size.y) * 2.0);
    \\    return VSOut(vec4<f32>(ndc, 0.0, 1.0), uv, iid);
    \\}
    \\
    \\@fragment fn fs_main(in: VSOut) -> @location(0) vec4<f32> {
    \\    let sp = instances[in.instance_id];
    \\    let pos = in.position.xy;
    \\    let mask = sp.content_mask * u_view.scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    let rect = sp.bounds * u_view.scale_factor;
    \\    let radii = sp.corner_radii * u_view.scale_factor;
    \\    var corner_alpha = 1.0;
    \\    if (radii.x > 0.0 || radii.y > 0.0 || radii.z > 0.0 || radii.w > 0.0) {
    \\        corner_alpha = clamp(0.5 - sd_rounded_box(pos, rect, radii), 0.0, 1.0);
    \\        if (corner_alpha <= 0.0001) { discard; }
    \\    }
    \\    let texel = sp.tile_uv.xy + clamp(in.uv, vec2<f32>(0.0), vec2<f32>(1.0)) * sp.tile_uv.zw;
    \\    let min_tc = sp.tile_uv.xy + vec2<f32>(0.5);
    \\    let max_tc = max(min_tc, sp.tile_uv.xy + sp.tile_uv.zw - vec2<f32>(0.5));
    \\    let clamped = clamp(texel, min_tc, max_tc) / max(u_view.atlas_size, vec2<f32>(1.0));
    \\    let tex = textureSample(atlas_tex, atlas_sampler, clamped);
    \\    let a = tex.a * sp.opacity * corner_alpha;
    \\    if (a <= 0.0001) { discard; }
    \\    return vec4<f32>(tex.rgb * a, a);
    \\}
;

pub const UNDERLINE_WGSL: []const u8 =
    \\struct ViewportUniforms {
    \\    viewport_size: vec2<f32>,
    \\    scale_factor: f32,
    \\    _pad0: f32,
    \\    atlas_size: vec2<f32>,
    \\    _pad1: vec2<f32>,
    \\};
    \\struct UnderlineInstance {
    \\    bounds: vec4<f32>,
    \\    content_mask: vec4<f32>,
    \\    color: vec4<f32>,
    \\    thickness: f32,
    \\    wavy: u32,
    \\    _pad0: u32,
    \\    _pad1: u32,
    \\};
    \\@group(0) @binding(0) var<uniform> u_view: ViewportUniforms;
    \\@group(0) @binding(1) var<storage, read> instances: array<UnderlineInstance>;
    \\
    \\struct VSOut {
    \\    @builtin(position) position: vec4<f32>,
    \\    @location(0) @interpolate(flat) instance_id: u32,
    \\};
    \\
    \\@vertex fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VSOut {
    \\    var corners = array<vec2<f32>, 6>(
    \\        vec2<f32>(0.0, 0.0), vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0),
    \\        vec2<f32>(0.0, 1.0), vec2<f32>(1.0, 0.0), vec2<f32>(1.0, 1.0),
    \\    );
    \\    let u = instances[iid];
    \\    let rect = u.bounds * u_view.scale_factor;
    \\    let ht = max(u.thickness * u_view.scale_factor * 0.5, 0.5);
    \\    let amp = max(min(rect.w * 0.35, 3.0 * u_view.scale_factor), 0.75 * u_view.scale_factor);
    \\    let pad_y = select(ht + 1.5, amp + ht + 1.5, u.wavy != 0u);
    \\    let cy = rect.y + rect.w * 0.5;
    \\    let y0 = min(rect.y, cy - pad_y);
    \\    let y1 = max(rect.y + rect.w, cy + pad_y);
    \\    let uv = corners[vid];
    \\    let px = vec2<f32>(rect.x - 1.0 + uv.x * (rect.z + 2.0), y0 + uv.y * (y1 - y0));
    \\    let ndc = vec2<f32>((px.x / u_view.viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / u_view.viewport_size.y) * 2.0);
    \\    return VSOut(vec4<f32>(ndc, 0.0, 1.0), iid);
    \\}
    \\
    \\@fragment fn fs_main(in: VSOut) -> @location(0) vec4<f32> {
    \\    let u = instances[in.instance_id];
    \\    let pos = in.position.xy;
    \\    let mask = u.content_mask * u_view.scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    let rect = u.bounds * u_view.scale_factor;
    \\    let ht = max(u.thickness * u_view.scale_factor * 0.5, 0.5);
    \\    let cy = rect.y + rect.w * 0.5;
    \\    let dx = max(rect.x - pos.x, pos.x - (rect.x + rect.z));
    \\    var dy: f32;
    \\    if (u.wavy != 0u) {
    \\        let amp = max(min(rect.w * 0.35, 3.0 * u_view.scale_factor), 0.75 * u_view.scale_factor);
    \\        let period = max(4.0 * amp, 6.0 * u_view.scale_factor);
    \\        let omega = 6.28318530718 / period;
    \\        let phase = (pos.x - rect.x) * omega;
    \\        let wave_y = cy + amp * sin(phase);
    \\        let slope = amp * omega * cos(phase);
    \\        dy = abs(pos.y - wave_y) * inverseSqrt(1.0 + slope * slope) - ht;
    \\    } else {
    \\        dy = abs(pos.y - cy) - ht;
    \\    }
    \\    let cov = clamp(0.5 - max(dx, dy), 0.0, 1.0);
    \\    let a = u.color.a * cov;
    \\    if (a <= 0.0001) { discard; }
    \\    return vec4<f32>(u.color.rgb * a, a);
    \\}
;

pub const PATH_WGSL: []const u8 =
    \\struct PathUniforms {
    \\    viewport_size: vec2<f32>,
    \\    scale_factor: f32,
    \\    _pad0: f32,
    \\    content_mask: vec4<f32>,
    \\    color: vec4<f32>,
    \\};
    \\@group(0) @binding(0) var<uniform> u_path: PathUniforms;
    \\
    \\@vertex fn vs_main(@location(0) pos: vec2<f32>) -> @builtin(position) vec4<f32> {
    \\    let px = pos * u_path.scale_factor;
    \\    let ndc = vec2<f32>((px.x / u_path.viewport_size.x) * 2.0 - 1.0, 1.0 - (px.y / u_path.viewport_size.y) * 2.0);
    \\    return vec4<f32>(ndc, 0.0, 1.0);
    \\}
    \\
    \\@fragment fn fs_main(@builtin(position) pos: vec4<f32>) -> @location(0) vec4<f32> {
    \\    let mask = u_path.content_mask * u_path.scale_factor;
    \\    if (pos.x < mask.x || pos.x >= mask.x + mask.z || pos.y < mask.y || pos.y >= mask.y + mask.w) {
    \\        discard;
    \\    }
    \\    return vec4<f32>(u_path.color.rgb * u_path.color.a, u_path.color.a);
    \\}
;

test "GPU instance layouts match HLSL/WGSL StructuredBuffer strides" {
    try std.testing.expectEqual(@as(usize, 32), @sizeOf(ViewportUniforms));
    try std.testing.expectEqual(@as(usize, 48), @sizeOf(PathUniforms));
    try std.testing.expectEqual(@as(usize, 128), @sizeOf(QuadInstance));
    try std.testing.expectEqual(@as(usize, 80), @sizeOf(ShadowInstance));
    try std.testing.expectEqual(@as(usize, 64), @sizeOf(MonoSpriteInstance));
    try std.testing.expectEqual(@as(usize, 80), @sizeOf(PolySpriteInstance));
    try std.testing.expectEqual(@as(usize, 64), @sizeOf(UnderlineInstance));
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(QuadInstance) % 16);
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(ShadowInstance) % 16);
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(MonoSpriteInstance) % 16);
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(PolySpriteInstance) % 16);
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(UnderlineInstance) % 16);

    // Verify all 6 HLSL and WGSL shader sources are non-empty and declare entry points.
    const hlsl_all = [_][]const u8{
        QUAD_HLSL,        SHADOW_HLSL,    MONO_SPRITE_HLSL,
        POLY_SPRITE_HLSL, UNDERLINE_HLSL, PATH_HLSL,
    };
    for (hlsl_all) |src| {
        try std.testing.expect(std.mem.indexOf(u8, src, "vs_main") != null);
        try std.testing.expect(std.mem.indexOf(u8, src, "ps_main") != null);
    }
    const wgsl_all = [_][]const u8{
        QUAD_WGSL,        SHADOW_WGSL,    MONO_SPRITE_WGSL,
        POLY_SPRITE_WGSL, UNDERLINE_WGSL, PATH_WGSL,
    };
    for (wgsl_all) |src| {
        try std.testing.expect(std.mem.indexOf(u8, src, "vs_main") != null);
        try std.testing.expect(std.mem.indexOf(u8, src, "fs_main") != null);
    }

    // Conversion sanity & NaN sanitization (bounds & colors).
    const mask = scene.ContentMask{ .bounds = types.Bounds.init(0, 0, 1280, 800) };
    const q = QuadInstance.fromScene(.{
        .bounds = types.Bounds.init(std.math.nan(f32), 10, 100, 50),
        .content_mask = mask,
        .background = .{ .r = std.math.nan(f32), .g = 2.5, .b = -0.5, .a = std.math.inf(f32) },
        .has_gradient = true,
    });
    try std.testing.expectEqual(@as(f32, 0.0), q.bounds[0]);
    try std.testing.expectEqual(@as(f32, 0.0), q.background[0]);
    try std.testing.expectEqual(@as(f32, 1.0), q.background[1]);
    try std.testing.expectEqual(@as(f32, 0.0), q.background[2]);
    try std.testing.expectEqual(@as(f32, 0.0), q.background[3]);
    try std.testing.expectEqual(@as(u32, 1), q.flags);

    // Parity check: both HLSL and WGSL clamp outer corner_radii to 0.5*min(w,h) before computing inner_radii.
    const hlsl_clamp = std.mem.indexOf(u8, QUAD_HLSL, "float4 radii = clamp(q.corner_radii * scale_factor, 0.0, 0.5 * min(rect.z, rect.w));") orelse return error.MissingHlslRadiusClamp;
    const hlsl_inner = std.mem.indexOf(u8, QUAD_HLSL, "float4 inner_radii") orelse return error.MissingHlslInnerRadii;
    try std.testing.expect(hlsl_clamp < hlsl_inner);

    const wgsl_clamp = std.mem.indexOf(u8, QUAD_WGSL, "let radii = clamp(q.corner_radii * u_view.scale_factor, vec4<f32>(0.0), vec4<f32>(0.5 * min(rect.z, rect.w)));") orelse return error.MissingWgslRadiusClamp;
    const wgsl_inner = std.mem.indexOf(u8, QUAD_WGSL, "let inner_radii") orelse return error.MissingWgslInnerRadii;
    try std.testing.expect(wgsl_clamp < wgsl_inner);
}
