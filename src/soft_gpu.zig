const std = @import("std");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");
const gpu_mod = @import("gpu.zig");
const png = @import("png.zig");

pub const Bounds = types.Bounds;
pub const Corners = types.Corners;
pub const Rgba = types.Rgba;
pub const Scene = scene_mod.Scene;
pub const SceneStats = scene_mod.SceneStats;
pub const AtlasUpload = gpu_mod.AtlasUpload;
pub const FrameStats = gpu_mod.FrameStats;
pub const Gpu = gpu_mod.Gpu;

const AtlasStorage = struct {
    pixels: std.ArrayList(u8) = .empty,
    width: u32 = 0,
    height: u32 = 0,
    generation: u32 = 0,

    fn deinit(self: *AtlasStorage, allocator: std.mem.Allocator) void {
        self.pixels.deinit(allocator);
    }

    fn upload(self: *AtlasStorage, allocator: std.mem.Allocator, width: u32, height: u32, generation: u32, src: []const u8, bpp: usize) !void {
        const expected = std.math.mul(usize, std.math.mul(usize, @as(usize, width), @as(usize, height)) catch return error.InvalidAtlasSize, bpp) catch return error.InvalidAtlasSize;
        if (src.len < expected) return error.InvalidAtlasBuffer;
        try self.pixels.resize(allocator, expected);
        @memcpy(self.pixels.items, src[0..expected]);
        self.width = width;
        self.height = height;
        self.generation = generation;
    }
};

/// High-precision reference CPU SDF rasterizer implementing all 6 GPUI primitives
/// with exact mathematical parity against `shaders.zig` (HLSL/WGSL).
/// Zero heap allocations during `drawScene` in steady state.
pub const SoftGpu = struct {
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    scale_factor: f32 = 1.0,
    pixels: std.ArrayList(u8) = .empty, // RGBA8, width * height * 4
    mono_atlas: AtlasStorage = .{}, // R8 coverage
    poly_atlas: AtlasStorage = .{}, // RGBA8 straight
    frames_presented: u64 = 0,
    atlas_uploads: usize = 0,
    last_scene_stats: SceneStats = .{},
    last_draw_calls: usize = 0,

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32) !SoftGpu {
        const w = @max(1, width);
        const h = @max(1, height);
        const byte_len = std.math.mul(usize, std.math.mul(usize, @as(usize, w), @as(usize, h)) catch return error.OutOfMemory, 4) catch return error.OutOfMemory;
        var pixels: std.ArrayList(u8) = .empty;
        errdefer pixels.deinit(allocator);
        try pixels.resize(allocator, byte_len);
        @memset(pixels.items, 0);
        return .{
            .allocator = allocator,
            .width = w,
            .height = h,
            .pixels = pixels,
        };
    }

    pub fn deinit(self: *SoftGpu) void {
        self.pixels.deinit(self.allocator);
        self.mono_atlas.deinit(self.allocator);
        self.poly_atlas.deinit(self.allocator);
    }

    pub fn gpu(self: *SoftGpu) Gpu {
        return .{
            .ptr = self,
            .vtable = &.{
                .resize = resizeVTable,
                .uploadAtlas = uploadAtlasVTable,
                .drawScene = drawSceneVTable,
                .present = presentVTable,
                .stats = statsVTable,
            },
        };
    }

    pub fn resize(self: *SoftGpu, width: u32, height: u32, scale_factor: f32) !void {
        const w = @max(1, width);
        const h = @max(1, height);
        const sf = if (std.math.isFinite(scale_factor) and scale_factor > 0.0) scale_factor else 1.0;
        const byte_len = std.math.mul(usize, std.math.mul(usize, @as(usize, w), @as(usize, h)) catch return error.OutOfMemory, 4) catch return error.OutOfMemory;
        if (self.pixels.items.len != byte_len) {
            try self.pixels.resize(self.allocator, byte_len);
            @memset(self.pixels.items, 0);
        }
        self.width = w;
        self.height = h;
        self.scale_factor = sf;
    }

    pub fn uploadAtlas(self: *SoftGpu, upload: AtlasUpload) !void {
        switch (upload.kind) {
            .monochrome => try self.mono_atlas.upload(self.allocator, upload.width, upload.height, upload.generation, upload.pixels, 1),
            .polychrome => try self.poly_atlas.upload(self.allocator, upload.width, upload.height, upload.generation, upload.pixels, 4),
        }
        self.atlas_uploads += 1;
    }

    pub fn drawScene(self: *SoftGpu, scene: *const Scene) !void {
        self.last_scene_stats = scene.stats();
        self.last_draw_calls = scene.batches.items.len;

        // Clear framebuffer with premultiplied clear_color.
        const cc = scene.clear_color;
        const ca = std.math.clamp(types.sanitizeFloat(cc.a, 1.0), 0.0, 1.0);
        const clear_px: [4]u8 = .{
            f32ToU8(std.math.clamp(types.sanitizeFloat(cc.r, 0.0), 0.0, 1.0) * ca),
            f32ToU8(std.math.clamp(types.sanitizeFloat(cc.g, 0.0), 0.0, 1.0) * ca),
            f32ToU8(std.math.clamp(types.sanitizeFloat(cc.b, 0.0), 0.0, 1.0) * ca),
            f32ToU8(ca),
        };
        const px_u32 = std.mem.bytesAsSlice(u32, self.pixels.items);
        const clear_word: u32 = @bitCast(clear_px);
        @memset(px_u32, clear_word);

        if (scene.batches.items.len > 0) {
            for (scene.batches.items) |batch| {
                const start: usize = batch.start;
                const end: usize = start +| batch.len;
                switch (batch.kind) {
                    .shadows => {
                        if (end <= scene.shadows.items.len) {
                            for (scene.shadows.items[start..end]) |s| self.drawShadow(s);
                        }
                    },
                    .quads => {
                        if (end <= scene.quads.items.len) {
                            for (scene.quads.items[start..end]) |q| self.drawQuad(q);
                        }
                    },
                    .polychrome_sprites => {
                        if (end <= scene.polychrome_sprites.items.len) {
                            for (scene.polychrome_sprites.items[start..end]) |sp| self.drawPolySprite(sp);
                        }
                    },
                    .monochrome_sprites => {
                        if (end <= scene.monochrome_sprites.items.len) {
                            for (scene.monochrome_sprites.items[start..end]) |sp| self.drawMonoSprite(sp);
                        }
                    },
                    .underlines => {
                        if (end <= scene.underlines.items.len) {
                            for (scene.underlines.items[start..end]) |u| self.drawUnderline(u);
                        }
                    },
                    .paths => {
                        if (end <= scene.paths.items.len) {
                            for (scene.paths.items[start..end]) |p| self.drawPath(p, scene.path_vertices.items);
                        }
                    },
                }
            }
        } else if (self.last_scene_stats.totalPrimitives() > 0) {
            // Defensive fallback if caller omitted scene.finish().
            for (scene.shadows.items) |s| self.drawShadow(s);
            for (scene.quads.items) |q| self.drawQuad(q);
            for (scene.polychrome_sprites.items) |sp| self.drawPolySprite(sp);
            for (scene.monochrome_sprites.items) |sp| self.drawMonoSprite(sp);
            for (scene.underlines.items) |u| self.drawUnderline(u);
            for (scene.paths.items) |p| self.drawPath(p, scene.path_vertices.items);
        }
    }

    pub fn present(self: *SoftGpu) !void {
        self.frames_presented += 1;
    }

    pub fn stats(self: *const SoftGpu) FrameStats {
        return .{
            .frame_index = self.frames_presented,
            .draw_calls = self.last_draw_calls,
            .primitives = self.last_scene_stats.totalPrimitives(),
            .atlas_uploads = self.atlas_uploads,
        };
    }

    /// Read-only view of RGBA8 framebuffer (`width * height * 4` bytes).
    pub fn pixelsRgba(self: *const SoftGpu) []const u8 {
        return self.pixels.items;
    }

    /// Read a single RGBA8 pixel (returns transparent black if out of bounds).
    pub fn pixelAt(self: *const SoftGpu, x: u32, y: u32) [4]u8 {
        if (x >= self.width or y >= self.height) return .{ 0, 0, 0, 0 };
        const off = (@as(usize, y) * @as(usize, self.width) + @as(usize, x)) * 4;
        return self.pixels.items[off..][0..4].*;
    }

    /// Convert RGBA8 framebuffer into BGRA8 / Wayland `WL_SHM_FORMAT_XRGB8888` little-endian bytes (`[B, G, R, 0xFF]`).
    pub fn copyToBgra(self: *const SoftGpu, dst: []u8) void {
        const len = @min(self.pixels.items.len, dst.len) & ~@as(usize, 3);
        const src = self.pixels.items;
        var i: usize = 0;
        while (i < len) : (i += 4) {
            dst[i + 0] = src[i + 2]; // B
            dst[i + 1] = src[i + 1]; // G
            dst[i + 2] = src[i + 0]; // R
            dst[i + 3] = 0xFF; // X (opaque alpha for XRGB8888)
        }
    }

    /// Encode current premultiplied framebuffer to an in-memory straight-RGBA PNG slice (caller frees with `allocator`).
    pub fn encodePng(self: *const SoftGpu, allocator: std.mem.Allocator) ![]u8 {
        return png.encodePremulRgba(allocator, self.width, self.height, self.pixels.items);
    }

    /// Encode current premultiplied framebuffer as straight-RGBA PNG and write it to `path` via `std.Io`.
    pub fn writePng(self: *const SoftGpu, io: std.Io, path: []const u8) !void {
        return png.writePremulRgbaFile(self.allocator, io, path, self.width, self.height, self.pixels.items);
    }

    // ------------------------------------------------------------------------
    // VTable thunks
    // ------------------------------------------------------------------------

    fn resizeVTable(ptr: *anyopaque, width: u32, height: u32, scale_factor: f32) !void {
        const self: *SoftGpu = @ptrCast(@alignCast(ptr));
        return self.resize(width, height, scale_factor);
    }

    fn uploadAtlasVTable(ptr: *anyopaque, upload: AtlasUpload) !void {
        const self: *SoftGpu = @ptrCast(@alignCast(ptr));
        return self.uploadAtlas(upload);
    }

    fn drawSceneVTable(ptr: *anyopaque, scene: *const Scene) !void {
        const self: *SoftGpu = @ptrCast(@alignCast(ptr));
        return self.drawScene(scene);
    }

    fn presentVTable(ptr: *anyopaque) !void {
        const self: *SoftGpu = @ptrCast(@alignCast(ptr));
        return self.present();
    }

    fn statsVTable(ptr: *anyopaque) FrameStats {
        const self: *SoftGpu = @ptrCast(@alignCast(ptr));
        return self.stats();
    }

    // ------------------------------------------------------------------------
    // Clipped integer pixel bounding box helper (strict ContentMask enforcement)
    // ------------------------------------------------------------------------

    const PixelRect = struct {
        x0: u32,
        y0: u32,
        x1: u32,
        y1: u32,

        inline fn isEmpty(self: PixelRect) bool {
            return self.x0 >= self.x1 or self.y0 >= self.y1;
        }
    };

    /// Intersect physical drawing bounds `[l, r) x [t, b)` with physical `mask` and framebuffer,
    /// returning the EXACT set of integer pixels whose center `(px + 0.5, py + 0.5)` lies inside BOTH.
    inline fn clipPixelRect(self: *const SoftGpu, l: f32, t: f32, r: f32, b: f32, mask: Bounds) PixelRect {
        const fw: f32 = @floatFromInt(self.width);
        const fh: f32 = @floatFromInt(self.height);

        const sf = self.scale_factor;
        const ml = types.sanitizeFloat(mask.origin.x, 0.0) * sf;
        const mt = types.sanitizeFloat(mask.origin.y, 0.0) * sf;
        const mw = types.sanitizeNonNeg(mask.size.width) * sf;
        const mh = types.sanitizeNonNeg(mask.size.height) * sf;
        if (mw <= 0.0 or mh <= 0.0) return .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };
        if (std.math.isNan(l) or std.math.isNan(t) or std.math.isNan(r) or std.math.isNan(b)) {
            return .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };
        }

        const mr = if (std.math.isFinite(ml + mw)) ml + mw else fw + 1.0;
        const mb = if (std.math.isFinite(mt + mh)) mt + mh else fh + 1.0;
        const cl = @max(@max(l, ml), 0.0);
        const ct = @max(@max(t, mt), 0.0);
        const cr = @min(@min(r, mr), fw);
        const cb = @min(@min(b, mb), fh);
        if (cr <= cl or cb <= ct) return .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };

        const fx0 = std.math.clamp(@ceil(cl - 0.5), 0.0, fw);
        const fy0 = std.math.clamp(@ceil(ct - 0.5), 0.0, fh);
        const fx1 = std.math.clamp(@ceil(cr - 0.5), 0.0, fw);
        const fy1 = std.math.clamp(@ceil(cb - 0.5), 0.0, fh);
        if (fx1 <= fx0 or fy1 <= fy0) return .{ .x0 = 0, .y0 = 0, .x1 = 0, .y1 = 0 };

        return .{
            .x0 = @intFromFloat(fx0),
            .y0 = @intFromFloat(fy0),
            .x1 = @intFromFloat(fx1),
            .y1 = @intFromFloat(fy1),
        };
    }

    // ------------------------------------------------------------------------
    // Primitive 1: SDF Rounded Quad (solid/gradient fill + per-edge borders)
    // ------------------------------------------------------------------------

    fn drawQuad(self: *SoftGpu, q: scene_mod.Quad) void {
        const sf = self.scale_factor;
        const bx = types.sanitizeFloat(q.bounds.origin.x, 0.0) * sf;
        const by = types.sanitizeFloat(q.bounds.origin.y, 0.0) * sf;
        const bw = types.sanitizeNonNeg(q.bounds.size.width) * sf;
        const bh = types.sanitizeNonNeg(q.bounds.size.height) * sf;
        if (bw <= 0.0 or bh <= 0.0) return;

        // Expand evaluation rect by 1px for AA fringes, strictly clamped by content_mask.
        const clip = self.clipPixelRect(bx - 1.0, by - 1.0, bx + bw + 1.0, by + bh + 1.0, q.content_mask.bounds);
        if (clip.isEmpty()) return;

        const max_r = 0.5 * @min(bw, bh);
        const r_tl = std.math.clamp(types.sanitizeNonNeg(q.corner_radii.top_left) * sf, 0.0, max_r);
        const r_tr = std.math.clamp(types.sanitizeNonNeg(q.corner_radii.top_right) * sf, 0.0, max_r);
        const r_br = std.math.clamp(types.sanitizeNonNeg(q.corner_radii.bottom_right) * sf, 0.0, max_r);
        const r_bl = std.math.clamp(types.sanitizeNonNeg(q.corner_radii.bottom_left) * sf, 0.0, max_r);

        const bt = types.sanitizeNonNeg(q.border_widths.top) * sf;
        const br = types.sanitizeNonNeg(q.border_widths.right) * sf;
        const bb = types.sanitizeNonNeg(q.border_widths.bottom) * sf;
        const bl = types.sanitizeNonNeg(q.border_widths.left) * sf;
        const has_border = q.border_color.isVisible() and (bt > 0.0 or br > 0.0 or bb > 0.0 or bl > 0.0);

        const bg = sanitizeRgba(q.background);
        const bg_end = sanitizeRgba(q.background_end);
        const bc = sanitizeRgba(q.border_color);

        // Inner rect for border SDF (exact match with QUAD_HLSL / QUAD_WGSL).
        const iw = @max(0.0, bw - bl - br);
        const ih = @max(0.0, bh - bt - bb);
        const has_inner = iw > 0.0 and ih > 0.0;
        const in_x = bx + bl;
        const in_y = by + bt;
        const in_max_r = 0.5 * @min(iw, ih);
        const in_r_tl = std.math.clamp(@max(0.0, r_tl - @max(bl, bt)), 0.0, in_max_r);
        const in_r_tr = std.math.clamp(@max(0.0, r_tr - @max(br, bt)), 0.0, in_max_r);
        const in_r_br = std.math.clamp(@max(0.0, r_br - @max(br, bb)), 0.0, in_max_r);
        const in_r_bl = std.math.clamp(@max(0.0, r_bl - @max(bl, bb)), 0.0, in_max_r);

        // Guaranteed strictly-interior region where outer_alpha == 1.0 and border_mix == 0.0.
        // Enables fast flat scanline fills for large solid cards/backgrounds while remaining bit-exact!
        const left_inset = @max(@max(r_tl, r_bl), bl) + 1.0;
        const right_inset = @max(@max(r_tr, r_br), br) + 1.0;
        const top_inset = @max(@max(r_tl, r_tr), bt) + 1.0;
        const bot_inset = @max(@max(r_bl, r_br), bb) + 1.0;

        const can_fast_interior = !q.has_gradient and (!has_border or has_inner) and
            std.math.isFinite(bx) and std.math.isFinite(by) and bw < 1e7 and bh < 1e7 and
            (bx + left_inset < bx + bw - right_inset) and
            (by + top_inset < by + bh - bot_inset);

        const int_x0: u32 = if (can_fast_interior) @max(clip.x0, @min(clip.x1, floatToU32Clamped(@ceil(bx + left_inset), self.width))) else clip.x1;
        const int_x1: u32 = if (can_fast_interior) @max(int_x0, @min(clip.x1, floatToU32Clamped(@floor(bx + bw - right_inset), self.width))) else clip.x1;
        const int_y0: u32 = if (can_fast_interior) @max(clip.y0, @min(clip.y1, floatToU32Clamped(@ceil(by + top_inset), self.height))) else clip.y1;
        const int_y1: u32 = if (can_fast_interior) @max(int_y0, @min(clip.y1, floatToU32Clamped(@floor(by + bh - bot_inset), self.height))) else clip.y1;

        const solid_pm_r = bg.r * bg.a;
        const solid_pm_g = bg.g * bg.a;
        const solid_pm_b = bg.b * bg.a;
        const solid_opaque = !q.has_gradient and bg.a >= 0.9995;
        const solid_word: u32 = @bitCast([4]u8{ f32ToU8(bg.r), f32ToU8(bg.g), f32ToU8(bg.b), 255 });

        const half_w = bw * 0.5;
        const half_h = bh * 0.5;
        const cx = bx + half_w;
        const cy = by + half_h;
        const in_half_w = iw * 0.5;
        const in_half_h = ih * 0.5;
        const in_cx = in_x + in_half_w;
        const in_cy = in_y + in_half_h;
        const inv_bh = 1.0 / @max(bh, 1e-5);
        const stride: usize = @as(usize, self.width) * 4;
        const px_u32 = std.mem.bytesAsSlice(u32, self.pixels.items);

        var py: u32 = clip.y0;
        while (py < clip.y1) : (py += 1) {
            const fy = @as(f32, @floatFromInt(py)) + 0.5;
            const row_off = @as(usize, py) * stride;
            const in_y_band = can_fast_interior and py >= int_y0 and py < int_y1 and int_x0 < int_x1;

            const fill_row: Rgba = if (q.has_gradient) blk: {
                const t = std.math.clamp((fy - by) * inv_bh, 0.0, 1.0);
                break :blk .{
                    .r = bg.r + (bg_end.r - bg.r) * t,
                    .g = bg.g + (bg_end.g - bg.g) * t,
                    .b = bg.b + (bg_end.b - bg.b) * t,
                    .a = bg.a + (bg_end.a - bg.a) * t,
                };
            } else bg;
            const fill_pm_r = fill_row.r * fill_row.a;
            const fill_pm_g = fill_row.g * fill_row.a;
            const fill_pm_b = fill_row.b * fill_row.a;

            var px: u32 = clip.x0;
            while (px < clip.x1) {
                if (in_y_band and px == int_x0) {
                    if (bg.a > 0.0001) {
                        if (solid_opaque) {
                            const row_u32 = @as(usize, py) * @as(usize, self.width);
                            @memset(px_u32[row_u32 + int_x0 .. row_u32 + int_x1], solid_word);
                        } else {
                            var ix = int_x0;
                            while (ix < int_x1) : (ix += 1) {
                                blendPremul(self.pixels.items, row_off + @as(usize, ix) * 4, solid_pm_r, solid_pm_g, solid_pm_b, bg.a);
                            }
                        }
                    }
                    px = int_x1;
                    continue;
                }

                const fx = @as(f32, @floatFromInt(px)) + 0.5;
                const outer_d = sdRoundedBox(fx - cx, fy - cy, half_w, half_h, r_tl, r_tr, r_br, r_bl);
                const outer_alpha = std.math.clamp(0.5 - outer_d, 0.0, 1.0);
                if (outer_alpha > 0.0001) {
                    var out_r = fill_pm_r;
                    var out_g = fill_pm_g;
                    var out_b = fill_pm_b;
                    var out_a = fill_row.a;

                    if (has_border) {
                        const border_mix: f32 = if (has_inner) blk: {
                            const inner_d = sdRoundedBox(fx - in_cx, fy - in_cy, in_half_w, in_half_h, in_r_tl, in_r_tr, in_r_br, in_r_bl);
                            break :blk std.math.clamp(0.5 + inner_d, 0.0, 1.0);
                        } else 1.0;
                        if (border_mix > 0.0001) {
                            const ba = bc.a * border_mix;
                            const inv_ba = 1.0 - ba;
                            out_r = bc.r * ba + out_r * inv_ba;
                            out_g = bc.g * ba + out_g * inv_ba;
                            out_b = bc.b * ba + out_b * inv_ba;
                            out_a = ba + out_a * inv_ba;
                        }
                    }

                    const final_a = out_a * outer_alpha;
                    if (final_a > 0.0001) {
                        blendPremul(
                            self.pixels.items,
                            row_off + @as(usize, px) * 4,
                            out_r * outer_alpha,
                            out_g * outer_alpha,
                            out_b * outer_alpha,
                            final_a,
                        );
                    }
                }
                px += 1;
            }
        }
    }

    // ------------------------------------------------------------------------
    // Primitive 2: Single-Pass Analytic Rounded-Box Gaussian Shadow (Evan Wallace / GPUI)
    // ------------------------------------------------------------------------

    fn drawShadow(self: *SoftGpu, s: scene_mod.Shadow) void {
        const sf = self.scale_factor;
        const bx = types.sanitizeFloat(s.bounds.origin.x, 0.0) * sf;
        const by = types.sanitizeFloat(s.bounds.origin.y, 0.0) * sf;
        const bw = types.sanitizeNonNeg(s.bounds.size.width) * sf;
        const bh = types.sanitizeNonNeg(s.bounds.size.height) * sf;
        if (bw <= 0.0 or bh <= 0.0) return;

        const col = sanitizeRgba(s.color);
        if (col.a <= 0.0001) return;

        const blur = types.sanitizeNonNeg(s.blur_radius) * sf;
        const is_crisp = blur <= 0.001;
        const sigma = if (is_crisp) 0.0 else @max(blur * 0.5, 0.5);
        const margin = if (is_crisp) 1.0 else (3.0 * sigma + 1.0);

        const clip = self.clipPixelRect(bx - margin, by - margin, bx + bw + margin, by + bh + margin, s.content_mask.bounds);
        if (clip.isEmpty()) return;

        const half_w = bw * 0.5;
        const half_h = bh * 0.5;
        const cx = bx + half_w;
        const cy = by + half_h;
        const max_r = @min(half_w, half_h);
        const r_tl = std.math.clamp(types.sanitizeNonNeg(s.corner_radii.top_left) * sf, 0.0, max_r);
        const r_tr = std.math.clamp(types.sanitizeNonNeg(s.corner_radii.top_right) * sf, 0.0, max_r);
        const r_br = std.math.clamp(types.sanitizeNonNeg(s.corner_radii.bottom_right) * sf, 0.0, max_r);
        const r_bl = std.math.clamp(types.sanitizeNonNeg(s.corner_radii.bottom_left) * sf, 0.0, max_r);
        const max_corner = @max(@max(r_tl, r_tr), @max(r_br, r_bl));
        const core_hw = half_w - max_corner - 3.0 * sigma;
        const core_hh = half_h - max_corner - 3.0 * sigma;

        const stride: usize = @as(usize, self.width) * 4;
        var py: u32 = clip.y0;
        while (py < clip.y1) : (py += 1) {
            const rel_y = (@as(f32, @floatFromInt(py)) + 0.5) - cy;
            const row_off = @as(usize, py) * stride;
            const in_core_y = !is_crisp and core_hh > 0.0 and @abs(rel_y) < core_hh;

            var px: u32 = clip.x0;
            while (px < clip.x1) : (px += 1) {
                const rel_x = (@as(f32, @floatFromInt(px)) + 0.5) - cx;
                const corner = if (rel_x < 0.0)
                    (if (rel_y < 0.0) r_tl else r_bl)
                else
                    (if (rel_y < 0.0) r_tr else r_br);

                const cov: f32 = if (is_crisp)
                    std.math.clamp(0.5 - sdRoundedBox(rel_x, rel_y, half_w, half_h, r_tl, r_tr, r_br, r_bl), 0.0, 1.0)
                else if (in_core_y and core_hw > 0.0 and @abs(rel_x) < core_hw)
                    1.0
                else
                    roundedBoxShadow(rel_x, rel_y, half_w, half_h, sigma, corner);

                const a = col.a * cov;
                if (a > 0.0001) {
                    blendPremul(self.pixels.items, row_off + @as(usize, px) * 4, col.r * a, col.g * a, col.b * a, a);
                }
            }
        }
    }

    // ------------------------------------------------------------------------
    // Primitive 3: Monochrome R8 Glyph Sprite
    // ------------------------------------------------------------------------

    fn drawMonoSprite(self: *SoftGpu, sp: scene_mod.MonochromeSprite) void {
        if (self.mono_atlas.width == 0 or self.mono_atlas.height == 0) return;
        const tile = sp.tile;
        if (tile.width == 0 or tile.height == 0) return;
        if (@as(u32, tile.x) + @as(u32, tile.width) > self.mono_atlas.width or
            @as(u32, tile.y) + @as(u32, tile.height) > self.mono_atlas.height)
        {
            return;
        }

        const sf = self.scale_factor;
        const bx = types.sanitizeFloat(sp.bounds.origin.x, 0.0) * sf;
        const by = types.sanitizeFloat(sp.bounds.origin.y, 0.0) * sf;
        const bw = types.sanitizeNonNeg(sp.bounds.size.width) * sf;
        const bh = types.sanitizeNonNeg(sp.bounds.size.height) * sf;
        if (bw <= 0.0 or bh <= 0.0) return;

        const col = sanitizeRgba(sp.color);
        if (col.a <= 0.0001) return;

        const clip = self.clipPixelRect(bx, by, bx + bw, by + bh, sp.content_mask.bounds);
        if (clip.isEmpty()) return;

        const aw: usize = self.mono_atlas.width;
        const atlas = self.mono_atlas.pixels.items;
        const stride: usize = @as(usize, self.width) * 4;

        const tw: f32 = @floatFromInt(tile.width);
        const th: f32 = @floatFromInt(tile.height);
        const tx0: f32 = @floatFromInt(tile.x);
        const ty0: f32 = @floatFromInt(tile.y);

        // Fast integer 1:1 path (99% of crisp UI glyph rendering!).
        const is_exact_1to1 = @abs(bw - tw) < 0.01 and @abs(bh - th) < 0.01 and
            @abs(bx) < 1e6 and @abs(by) < 1e6 and
            @abs(bx - @round(bx)) < 0.01 and @abs(by - @round(by)) < 0.01;

        if (is_exact_1to1) {
            const ibx: i32 = @intFromFloat(@round(bx));
            const iby: i32 = @intFromFloat(@round(by));
            const cr: u32 = f32ToU8(col.r);
            const cg: u32 = f32ToU8(col.g);
            const cb: u32 = f32ToU8(col.b);
            const ca: u32 = f32ToU8(col.a);

            var py: u32 = clip.y0;
            while (py < clip.y1) : (py += 1) {
                const dy_i = @as(i32, @intCast(py)) - iby;
                if (dy_i < 0 or dy_i >= @as(i32, tile.height)) continue;
                const a_row = (@as(usize, tile.y) + @as(usize, @intCast(dy_i))) * aw;
                const dst_row = @as(usize, py) * stride;

                var px: u32 = clip.x0;
                while (px < clip.x1) : (px += 1) {
                    const dx_i = @as(i32, @intCast(px)) - ibx;
                    if (dx_i < 0 or dx_i >= @as(i32, tile.width)) continue;
                    const cov: u32 = atlas[a_row + @as(usize, tile.x) + @as(usize, @intCast(dx_i))];
                    if (cov == 0) continue;
                    const eff_a: u32 = (ca * cov + 127) / 255;
                    if (eff_a == 0) continue;
                    const off = dst_row + @as(usize, px) * 4;
                    if (eff_a == 255) {
                        self.pixels.items[off + 0] = @intCast(cr);
                        self.pixels.items[off + 1] = @intCast(cg);
                        self.pixels.items[off + 2] = @intCast(cb);
                        self.pixels.items[off + 3] = 255;
                    } else {
                        const inv_a: u32 = 255 - eff_a;
                        self.pixels.items[off + 0] = @intCast((cr * eff_a + @as(u32, self.pixels.items[off + 0]) * inv_a + 127) / 255);
                        self.pixels.items[off + 1] = @intCast((cg * eff_a + @as(u32, self.pixels.items[off + 1]) * inv_a + 127) / 255);
                        self.pixels.items[off + 2] = @intCast((cb * eff_a + @as(u32, self.pixels.items[off + 2]) * inv_a + 127) / 255);
                        self.pixels.items[off + 3] = @intCast(eff_a + (@as(u32, self.pixels.items[off + 3]) * inv_a + 127) / 255);
                    }
                }
            }
            return;
        }

        // General bilinear path for scaled/fractional sprites (clamped strictly inside tile).
        const inv_bw = 1.0 / bw;
        const inv_bh = 1.0 / bh;
        const min_sx = tx0 + 0.5;
        const max_sx = @max(min_sx, tx0 + tw - 0.5);
        const min_sy = ty0 + 0.5;
        const max_sy = @max(min_sy, ty0 + th - 0.5);

        var py: u32 = clip.y0;
        while (py < clip.y1) : (py += 1) {
            const v = std.math.clamp(((@as(f32, @floatFromInt(py)) + 0.5) - by) * inv_bh, 0.0, 1.0);
            const sy = @max(0.0, std.math.clamp(ty0 + v * th, min_sy, max_sy) - 0.5);
            const max_y_idx = @as(usize, tile.y) + @as(usize, tile.height) - 1;
            const y0_i: usize = @min(@as(usize, @intFromFloat(@floor(sy))), max_y_idx);
            const y1_i: usize = @min(y0_i + 1, max_y_idx);
            const fy = std.math.clamp(sy - @floor(sy), 0.0, 1.0);
            const dst_row = @as(usize, py) * stride;

            var px: u32 = clip.x0;
            while (px < clip.x1) : (px += 1) {
                const u = std.math.clamp(((@as(f32, @floatFromInt(px)) + 0.5) - bx) * inv_bw, 0.0, 1.0);
                const sx = @max(0.0, std.math.clamp(tx0 + u * tw, min_sx, max_sx) - 0.5);
                const max_x_idx = @as(usize, tile.x) + @as(usize, tile.width) - 1;
                const x0_i: usize = @min(@as(usize, @intFromFloat(@floor(sx))), max_x_idx);
                const x1_i: usize = @min(x0_i + 1, max_x_idx);
                const fx = std.math.clamp(sx - @floor(sx), 0.0, 1.0);

                const c00: f32 = @floatFromInt(atlas[y0_i * aw + x0_i]);
                const c10: f32 = @floatFromInt(atlas[y0_i * aw + x1_i]);
                const c01: f32 = @floatFromInt(atlas[y1_i * aw + x0_i]);
                const c11: f32 = @floatFromInt(atlas[y1_i * aw + x1_i]);
                const top = c00 + (c10 - c00) * fx;
                const bot = c01 + (c11 - c01) * fx;
                const cov = (top + (bot - top) * fy) / 255.0;
                const a = col.a * cov;
                if (a > 0.0001) {
                    blendPremul(self.pixels.items, dst_row + @as(usize, px) * 4, col.r * a, col.g * a, col.b * a, a);
                }
            }
        }
    }

    // ------------------------------------------------------------------------
    // Primitive 4: Polychrome RGBA8 Sprite (with optional rounded clip & opacity)
    // ------------------------------------------------------------------------

    fn drawPolySprite(self: *SoftGpu, sp: scene_mod.PolychromeSprite) void {
        if (self.poly_atlas.width == 0 or self.poly_atlas.height == 0) return;
        const tile = sp.tile;
        if (tile.width == 0 or tile.height == 0) return;
        if (@as(u32, tile.x) + @as(u32, tile.width) > self.poly_atlas.width or
            @as(u32, tile.y) + @as(u32, tile.height) > self.poly_atlas.height)
        {
            return;
        }

        const sf = self.scale_factor;
        const bx = types.sanitizeFloat(sp.bounds.origin.x, 0.0) * sf;
        const by = types.sanitizeFloat(sp.bounds.origin.y, 0.0) * sf;
        const bw = types.sanitizeNonNeg(sp.bounds.size.width) * sf;
        const bh = types.sanitizeNonNeg(sp.bounds.size.height) * sf;
        const opacity = std.math.clamp(types.sanitizeFloat(sp.opacity, 1.0), 0.0, 1.0);
        if (bw <= 0.0 or bh <= 0.0 or opacity <= 0.0001) return;

        const clip = self.clipPixelRect(bx, by, bx + bw, by + bh, sp.content_mask.bounds);
        if (clip.isEmpty()) return;

        const max_r = 0.5 * @min(bw, bh);
        const r_tl = std.math.clamp(types.sanitizeNonNeg(sp.corner_radii.top_left) * sf, 0.0, max_r);
        const r_tr = std.math.clamp(types.sanitizeNonNeg(sp.corner_radii.top_right) * sf, 0.0, max_r);
        const r_br = std.math.clamp(types.sanitizeNonNeg(sp.corner_radii.bottom_right) * sf, 0.0, max_r);
        const r_bl = std.math.clamp(types.sanitizeNonNeg(sp.corner_radii.bottom_left) * sf, 0.0, max_r);
        const has_radii = r_tl > 0.0 or r_tr > 0.0 or r_br > 0.0 or r_bl > 0.0;

        const half_w = bw * 0.5;
        const half_h = bh * 0.5;
        const cx = bx + half_w;
        const cy = by + half_h;

        const aw: usize = self.poly_atlas.width;
        const atlas = self.poly_atlas.pixels.items;
        const stride: usize = @as(usize, self.width) * 4;
        const tw: f32 = @floatFromInt(tile.width);
        const th: f32 = @floatFromInt(tile.height);
        const tx0: f32 = @floatFromInt(tile.x);
        const ty0: f32 = @floatFromInt(tile.y);
        const inv_bw = 1.0 / bw;
        const inv_bh = 1.0 / bh;
        const min_sx = tx0 + 0.5;
        const max_sx = @max(min_sx, tx0 + tw - 0.5);
        const min_sy = ty0 + 0.5;
        const max_sy = @max(min_sy, ty0 + th - 0.5);

        var py: u32 = clip.y0;
        while (py < clip.y1) : (py += 1) {
            const fy_px = @as(f32, @floatFromInt(py)) + 0.5;
            const v = std.math.clamp((fy_px - by) * inv_bh, 0.0, 1.0);
            const sy = @max(0.0, std.math.clamp(ty0 + v * th, min_sy, max_sy) - 0.5);
            const max_y_idx = @as(usize, tile.y) + @as(usize, tile.height) - 1;
            const y0_i: usize = @min(@as(usize, @intFromFloat(@floor(sy))), max_y_idx);
            const y1_i: usize = @min(y0_i + 1, max_y_idx);
            const fy = std.math.clamp(sy - @floor(sy), 0.0, 1.0);
            const dst_row = @as(usize, py) * stride;

            var px: u32 = clip.x0;
            while (px < clip.x1) : (px += 1) {
                const fx_px = @as(f32, @floatFromInt(px)) + 0.5;
                var corner_alpha: f32 = 1.0;
                if (has_radii) {
                    corner_alpha = std.math.clamp(0.5 - sdRoundedBox(fx_px - cx, fy_px - cy, half_w, half_h, r_tl, r_tr, r_br, r_bl), 0.0, 1.0);
                    if (corner_alpha <= 0.0001) continue;
                }

                const u = std.math.clamp((fx_px - bx) * inv_bw, 0.0, 1.0);
                const sx = @max(0.0, std.math.clamp(tx0 + u * tw, min_sx, max_sx) - 0.5);
                const max_x_idx = @as(usize, tile.x) + @as(usize, tile.width) - 1;
                const x0_i: usize = @min(@as(usize, @intFromFloat(@floor(sx))), max_x_idx);
                const x1_i: usize = @min(x0_i + 1, max_x_idx);
                const fx = std.math.clamp(sx - @floor(sx), 0.0, 1.0);

                const p00 = (y0_i * aw + x0_i) * 4;
                const p10 = (y0_i * aw + x1_i) * 4;
                const p01 = (y1_i * aw + x0_i) * 4;
                const p11 = (y1_i * aw + x1_i) * 4;

                const tr = bilerpChannel(atlas[p00 + 0], atlas[p10 + 0], atlas[p01 + 0], atlas[p11 + 0], fx, fy);
                const tg = bilerpChannel(atlas[p00 + 1], atlas[p10 + 1], atlas[p01 + 1], atlas[p11 + 1], fx, fy);
                const tb = bilerpChannel(atlas[p00 + 2], atlas[p10 + 2], atlas[p01 + 2], atlas[p11 + 2], fx, fy);
                const ta = bilerpChannel(atlas[p00 + 3], atlas[p10 + 3], atlas[p01 + 3], atlas[p11 + 3], fx, fy);

                const a = ta * opacity * corner_alpha;
                if (a > 0.0001) {
                    blendPremul(self.pixels.items, dst_row + @as(usize, px) * 4, tr * a, tg * a, tb * a, a);
                }
            }
        }
    }

    // ------------------------------------------------------------------------
    // Primitive 5: Straight or Sinusoidal Wavy Underline
    // ------------------------------------------------------------------------

    fn drawUnderline(self: *SoftGpu, u: scene_mod.Underline) void {
        const sf = self.scale_factor;
        const bx = types.sanitizeFloat(u.bounds.origin.x, 0.0) * sf;
        const by = types.sanitizeFloat(u.bounds.origin.y, 0.0) * sf;
        const bw = types.sanitizeNonNeg(u.bounds.size.width) * sf;
        const bh = types.sanitizeNonNeg(u.bounds.size.height) * sf;
        if (bw <= 0.0 or bh <= 0.0) return;

        const col = sanitizeRgba(u.color);
        if (col.a <= 0.0001) return;

        const ht = @max(types.sanitizeNonNeg(u.thickness) * sf * 0.5, 0.5);
        const cy = by + bh * 0.5;
        const amp = @max(@min(bh * 0.35, 3.0 * sf), 0.75 * sf);
        const pad_y = if (u.wavy) (amp + ht + 1.5) else (ht + 1.5);
        const y_min = @min(by, cy - pad_y);
        const y_max = @max(by + bh, cy + pad_y);

        const clip = self.clipPixelRect(bx - 1.0, y_min, bx + bw + 1.0, y_max, u.content_mask.bounds);
        if (clip.isEmpty()) return;

        const period = @max(4.0 * amp, 6.0 * sf);
        const omega = (2.0 * std.math.pi) / period;
        const stride: usize = @as(usize, self.width) * 4;

        var py: u32 = clip.y0;
        while (py < clip.y1) : (py += 1) {
            const fy = @as(f32, @floatFromInt(py)) + 0.5;
            const dst_row = @as(usize, py) * stride;

            var px: u32 = clip.x0;
            while (px < clip.x1) : (px += 1) {
                const fx = @as(f32, @floatFromInt(px)) + 0.5;
                const dx = @max(bx - fx, fx - (bx + bw));
                const dy: f32 = if (u.wavy) blk: {
                    const phase = (fx - bx) * omega;
                    const wave_y = cy + amp * @sin(phase);
                    const slope = amp * omega * @cos(phase);
                    break :blk @abs(fy - wave_y) / @sqrt(1.0 + slope * slope) - ht;
                } else @abs(fy - cy) - ht;

                const cov = std.math.clamp(0.5 - @max(dx, dy), 0.0, 1.0);
                const a = col.a * cov;
                if (a > 0.0001) {
                    blendPremul(self.pixels.items, dst_row + @as(usize, px) * 4, col.r * a, col.g * a, col.b * a, a);
                }
            }
        }
    }

    // ------------------------------------------------------------------------
    // Primitive 6: 2D Tessellated Triangle Path Rasterizer (watertight top-left rule)
    // ------------------------------------------------------------------------

    fn drawPath(self: *SoftGpu, p: scene_mod.PathDraw, vertices: []const scene_mod.PathVertex) void {
        const col = sanitizeRgba(p.color);
        if (col.a <= 0.0001) return;

        const start: usize = p.vertex_start;
        const count: usize = p.vertex_count;
        if (count < 3 or start >= vertices.len) return;
        const end = @min(vertices.len, start +| count);
        const tri_verts = vertices[start..end];
        const sf = self.scale_factor;
        const stride: usize = @as(usize, self.width) * 4;
        const pm_r = col.r * col.a;
        const pm_g = col.g * col.a;
        const pm_b = col.b * col.a;

        var i: usize = 0;
        while (i + 2 < tri_verts.len) : (i += 3) {
            const v0 = types.Point{ .x = tri_verts[i].x * sf, .y = tri_verts[i].y * sf };
            var v1 = types.Point{ .x = tri_verts[i + 1].x * sf, .y = tri_verts[i + 1].y * sf };
            var v2 = types.Point{ .x = tri_verts[i + 2].x * sf, .y = tri_verts[i + 2].y * sf };
            if (!std.math.isFinite(v0.x) or !std.math.isFinite(v0.y) or
                !std.math.isFinite(v1.x) or !std.math.isFinite(v1.y) or
                !std.math.isFinite(v2.x) or !std.math.isFinite(v2.y))
            {
                continue;
            }

            const area = edgeFn(v0, v1, v2);
            if (@abs(area) < 1e-6) continue;
            if (area < 0.0) {
                const tmp = v1;
                v1 = v2;
                v2 = tmp;
            }

            const min_x = @min(@min(v0.x, v1.x), v2.x);
            const max_x = @max(@max(v0.x, v1.x), v2.x);
            const min_y = @min(@min(v0.y, v1.y), v2.y);
            const max_y = @max(@max(v0.y, v1.y), v2.y);

            const clip = self.clipPixelRect(min_x, min_y, max_x, max_y, p.content_mask.bounds);
            if (clip.isEmpty()) continue;

            const tl0 = isTopLeft(v0, v1);
            const tl1 = isTopLeft(v1, v2);
            const tl2 = isTopLeft(v2, v0);

            var py: u32 = clip.y0;
            while (py < clip.y1) : (py += 1) {
                const fy = @as(f32, @floatFromInt(py)) + 0.5;
                const dst_row = @as(usize, py) * stride;
                var px: u32 = clip.x0;
                while (px < clip.x1) : (px += 1) {
                    const fx = @as(f32, @floatFromInt(px)) + 0.5;
                    const pt = types.Point{ .x = fx, .y = fy };
                    const e0 = edgeFn(v0, v1, pt);
                    const e1 = edgeFn(v1, v2, pt);
                    const e2 = edgeFn(v2, v0, pt);
                    const inside0 = (e0 > 0.0) or (e0 == 0.0 and tl0);
                    const inside1 = (e1 > 0.0) or (e1 == 0.0 and tl1);
                    const inside2 = (e2 > 0.0) or (e2 == 0.0 and tl2);
                    if (inside0 and inside1 and inside2) {
                        blendPremul(self.pixels.items, dst_row + @as(usize, px) * 4, pm_r, pm_g, pm_b, col.a);
                    }
                }
            }
        }
    }
};

// ============================================================================
// Pure Mathematical Kernels (100% parity with shaders.zig HLSL & WGSL)
// ============================================================================

inline fn sdRoundedBox(px: f32, py: f32, half_w: f32, half_h: f32, r_tl: f32, r_tr: f32, r_br: f32, r_bl: f32) f32 {
    const corner = if (px < 0.0)
        (if (py < 0.0) r_tl else r_bl)
    else
        (if (py < 0.0) r_tr else r_br);
    const qx = @abs(px) - half_w + corner;
    const qy = @abs(py) - half_h + corner;
    const ox = @max(qx, 0.0);
    const oy = @max(qy, 0.0);
    return @min(@max(qx, qy), 0.0) + @sqrt(ox * ox + oy * oy) - corner;
}

inline fn approxErf(x: f32) f32 {
    const s: f32 = if (x < 0.0) -1.0 else 1.0;
    const a = @abs(x);
    const x1 = 1.0 + a * (0.278393 + a * (0.230389 + a * (0.000972 + a * 0.078108)));
    const x2 = x1 * x1;
    return s - s / (x2 * x2);
}

inline fn gaussian1d(x: f32, sigma: f32) f32 {
    const inv_sqrt_2pi: f32 = 0.3989422804;
    return @exp(-(x * x) / (2.0 * sigma * sigma)) * (inv_sqrt_2pi / sigma);
}

inline fn roundedBoxShadowX(x: f32, y: f32, sigma: f32, corner: f32, half_w: f32, half_h: f32) f32 {
    const delta = @min(half_h - corner - @abs(y), 0.0);
    const curved = half_w - corner + @sqrt(@max(0.0, corner * corner - delta * delta));
    const inv_s = 0.7071067812 / sigma;
    return 0.5 * (approxErf((x + curved) * inv_s) - approxErf((x - curved) * inv_s));
}

inline fn roundedBoxShadow(px: f32, py: f32, half_w: f32, half_h: f32, sigma: f32, corner: f32) f32 {
    const low = py - half_h;
    const high = py + half_h;
    const start = std.math.clamp(-3.0 * sigma, low, high);
    const end = std.math.clamp(3.0 * sigma, low, high);
    const step_y = (end - start) * 0.25;
    if (step_y <= 1e-6) return 0.0;

    var y = start + step_y * 0.5;
    var value: f32 = 0.0;
    inline for (0..4) |_| {
        value += roundedBoxShadowX(px, py - y, sigma, corner, half_w, half_h) * gaussian1d(y, sigma) * step_y;
        y += step_y;
    }
    return std.math.clamp(value, 0.0, 1.0);
}

inline fn edgeFn(a: types.Point, b: types.Point, c: types.Point) f32 {
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
}

inline fn isTopLeft(a: types.Point, b: types.Point) bool {
    return (b.y < a.y) or (b.y == a.y and b.x > a.x);
}

inline fn bilerpChannel(c00: u8, c10: u8, c01: u8, c11: u8, fx: f32, fy: f32) f32 {
    const f00: f32 = @floatFromInt(c00);
    const f10: f32 = @floatFromInt(c10);
    const f01: f32 = @floatFromInt(c01);
    const f11: f32 = @floatFromInt(c11);
    const top = f00 + (f10 - f00) * fx;
    const bot = f01 + (f11 - f01) * fx;
    return (top + (bot - top) * fy) / 255.0;
}

inline fn sanitizeRgba(c: Rgba) Rgba {
    return .{
        .r = std.math.clamp(types.sanitizeFloat(c.r, 0.0), 0.0, 1.0),
        .g = std.math.clamp(types.sanitizeFloat(c.g, 0.0), 0.0, 1.0),
        .b = std.math.clamp(types.sanitizeFloat(c.b, 0.0), 0.0, 1.0),
        .a = std.math.clamp(types.sanitizeFloat(c.a, 0.0), 0.0, 1.0),
    };
}

inline fn f32ToU8(v: f32) u8 {
    return @intFromFloat(std.math.clamp(v, 0.0, 1.0) * 255.0 + 0.5);
}

inline fn floatToU32Clamped(v: f32, max_val: u32) u32 {
    if (!std.math.isFinite(v) or v <= 0.0) return 0;
    const fmax: f32 = @floatFromInt(max_val);
    if (v >= fmax) return max_val;
    return @intFromFloat(v);
}

/// Premultiplied Porter-Duff source-over blend into RGBA8 framebuffer.
inline fn blendPremul(pixels: []u8, off: usize, sr: f32, sg: f32, sb: f32, sa: f32) void {
    if (sa >= 0.9995) {
        pixels[off + 0] = f32ToU8(sr);
        pixels[off + 1] = f32ToU8(sg);
        pixels[off + 2] = f32ToU8(sb);
        pixels[off + 3] = 255;
        return;
    }
    const inv_a = 1.0 - sa;
    const dr: f32 = @as(f32, @floatFromInt(pixels[off + 0])) / 255.0;
    const dg: f32 = @as(f32, @floatFromInt(pixels[off + 1])) / 255.0;
    const db: f32 = @as(f32, @floatFromInt(pixels[off + 2])) / 255.0;
    const da: f32 = @as(f32, @floatFromInt(pixels[off + 3])) / 255.0;

    pixels[off + 0] = f32ToU8(sr + dr * inv_a);
    pixels[off + 1] = f32ToU8(sg + dg * inv_a);
    pixels[off + 2] = f32ToU8(sb + db * inv_a);
    pixels[off + 3] = f32ToU8(sa + da * inv_a);
}

// ============================================================================
// Unit Tests
// ============================================================================

test "SoftGpu renders all 6 GPUI primitives with exact SDF math and zero leaks" {
    const alloc = std.testing.allocator;
    var soft = try SoftGpu.init(alloc, 256, 256);
    defer soft.deinit();
    const g = soft.gpu();

    // Upload a 16x16 R8 monochrome atlas (solid white glyph at 0,0..8,8)
    var mono_buf: [16 * 16]u8 = @splat(0);
    for (0..8) |y| {
        for (0..8) |x| mono_buf[y * 16 + x] = 255;
    }
    try g.uploadAtlas(.{ .kind = .monochrome, .generation = 1, .width = 16, .height = 16, .pixels = &mono_buf });

    // Upload a 16x16 RGBA8 polychrome atlas (emerald green square at 0,0..8,8)
    var poly_buf: [16 * 16 * 4]u8 = @splat(0);
    for (0..8) |y| {
        for (0..8) |x| {
            const idx = (y * 16 + x) * 4;
            poly_buf[idx + 0] = 0x40;
            poly_buf[idx + 1] = 0xE0;
            poly_buf[idx + 2] = 0x70;
            poly_buf[idx + 3] = 0xFF;
        }
    }
    try g.uploadAtlas(.{ .kind = .polychrome, .generation = 1, .width = 16, .height = 16, .pixels = &poly_buf });

    var sc = Scene.init(alloc);
    defer sc.deinit();
    sc.clear_color = Rgba.fromHex(0x101010);
    const full_mask = scene_mod.ContentMask{ .bounds = Bounds.init(0, 0, 256, 256) };

    // 1. Analytic Gaussian Shadow at (20, 20, 40, 40)
    try sc.insertShadow(.{
        .bounds = Bounds.init(20, 20, 40, 40),
        .content_mask = full_mask,
        .corner_radii = Corners.all(8),
        .blur_radius = 12,
        .color = Rgba.fromHexAlpha(0xFF0000, 0.8),
    });

    // 2. Rounded Quad with gradient & border at (100, 20, 60, 40)
    try sc.insertQuad(.{
        .bounds = Bounds.init(100, 20, 60, 40),
        .content_mask = full_mask,
        .corner_radii = Corners.all(8),
        .background = Rgba.fromHex(0x204080),
        .background_end = Rgba.fromHex(0x4080FF),
        .has_gradient = true,
        .border_widths = types.Edges.all(2),
        .border_color = Rgba.fromHex(0xFFFFFF),
    });

    // 3. Monochrome Sprite at (20, 100, 8, 8) tinted cyan
    try sc.insertMonochromeSprite(.{
        .bounds = Bounds.init(20, 100, 8, 8),
        .content_mask = full_mask,
        .tile = .{ .atlas = .monochrome, .x = 0, .y = 0, .width = 8, .height = 8 },
        .color = Rgba.fromHex(0x00FFFF),
    });

    // 4. Polychrome Sprite at (60, 100, 16, 16) with rounded clip
    try sc.insertPolychromeSprite(.{
        .bounds = Bounds.init(60, 100, 16, 16),
        .content_mask = full_mask,
        .tile = .{ .atlas = .polychrome, .x = 0, .y = 0, .width = 8, .height = 8 },
        .corner_radii = Corners.all(4),
        .opacity = 1.0,
    });

    // 5. Wavy Underline at (20, 150, 80, 6)
    try sc.insertUnderline(.{
        .bounds = Bounds.init(20, 150, 80, 6),
        .content_mask = full_mask,
        .thickness = 1.5,
        .color = Rgba.fromHex(0xE06C75),
        .wavy = true,
    });

    // 6. Triangle Path at (140, 140) .. (190, 140) .. (165, 190)
    try sc.insertPath(
        Bounds.init(140, 140, 50, 50),
        full_mask,
        Rgba.fromHex(0xE5C07B),
        &.{
            .{ .x = 140, .y = 140 },
            .{ .x = 190, .y = 140 },
            .{ .x = 165, .y = 190 },
        },
    );

    try sc.finish();
    try g.drawScene(&sc);
    try g.present();

    // Verify clear background pixel
    try std.testing.expectEqual([4]u8{ 0x10, 0x10, 0x10, 0xFF }, soft.pixelAt(2, 2));

    // Verify 1. Shadow renders bright red inside core AND softer glow outside caster box (e.g. x=16, y=40)
    const sh_core = soft.pixelAt(40, 40);
    const sh_halo = soft.pixelAt(16, 40);
    try std.testing.expect(sh_core[0] > sh_halo[0]);
    try std.testing.expect(sh_halo[0] > 0x10);

    // Verify 2. Quad corner (100,20) is clipped away by radius=8, border at (130,20) is white, gradient top < bottom blue
    try std.testing.expectEqual([4]u8{ 0x10, 0x10, 0x10, 0xFF }, soft.pixelAt(100, 20));
    try std.testing.expectEqual([4]u8{ 0xFF, 0xFF, 0xFF, 0xFF }, soft.pixelAt(130, 20));
    const q_top = soft.pixelAt(130, 24);
    const q_bot = soft.pixelAt(130, 55);
    try std.testing.expect(q_bot[2] > q_top[2]);

    // Verify 3. Monochrome sprite tinted cyan
    try std.testing.expectEqual([4]u8{ 0x00, 0xFF, 0xFF, 0xFF }, soft.pixelAt(24, 104));

    // Verify 4. Polychrome sprite emerald center and rounded corner clip
    const poly_center = soft.pixelAt(68, 108);
    try std.testing.expectEqual(@as(u8, 0x40), poly_center[0]);
    try std.testing.expectEqual(@as(u8, 0xE0), poly_center[1]);
    try std.testing.expectEqual([4]u8{ 0x10, 0x10, 0x10, 0xFF }, soft.pixelAt(60, 100));

    // Verify 5. Wavy underline hits at least several pixels with coral red across its span
    var wavy_hits: usize = 0;
    for (20..100) |x| {
        for (148..158) |y| {
            const p = soft.pixelAt(@intCast(x), @intCast(y));
            if (p[0] > 0x60) wavy_hits += 1;
        }
    }
    try std.testing.expect(wavy_hits > 60);

    // Verify 6. Path triangle interior filled amber and outside untouched
    try std.testing.expectEqual([4]u8{ 0xE5, 0xC0, 0x7B, 0xFF }, soft.pixelAt(165, 155));
    try std.testing.expectEqual([4]u8{ 0x10, 0x10, 0x10, 0xFF }, soft.pixelAt(142, 185));

    // Verify BGRA8 conversion for Wayland XRGB8888
    var bgra: [256 * 256 * 4]u8 = undefined;
    soft.copyToBgra(&bgra);
    const tri_off = (155 * 256 + 165) * 4;
    try std.testing.expectEqual([4]u8{ 0x7B, 0xC0, 0xE5, 0xFF }, bgra[tri_off..][0..4].*);

    // Verify PNG encoding produces a valid chunk-verified PNG
    const encoded = try soft.encodePng(alloc);
    defer alloc.free(encoded);
    const info = try png.verifyPngChunks(encoded);
    try std.testing.expectEqual(@as(u32, 256), info.width);
    try std.testing.expectEqual(@as(u32, 256), info.height);
}

test "SoftGpu strictly enforces ContentMask scissor clip across all 6 primitives" {
    const alloc = std.testing.allocator;
    var soft = try SoftGpu.init(alloc, 128, 128);
    defer soft.deinit();
    const g = soft.gpu();

    var mono_buf: [8 * 8]u8 = @splat(255);
    try g.uploadAtlas(.{ .kind = .monochrome, .generation = 1, .width = 8, .height = 8, .pixels = &mono_buf });
    var poly_buf: [8 * 8 * 4]u8 = @splat(255);
    try g.uploadAtlas(.{ .kind = .polychrome, .generation = 1, .width = 8, .height = 8, .pixels = &poly_buf });

    var sc = Scene.init(alloc);
    defer sc.deinit();
    sc.clear_color = Rgba.fromHex(0x000000);

    // Tight scissor box [32, 96) x [32, 96)
    const clip_rect = Bounds.init(32, 32, 64, 64);
    const mask = scene_mod.ContentMask{ .bounds = clip_rect };

    // Every primitive intentionally overflows far outside [32, 96) x [32, 96)!
    try sc.insertShadow(.{ .bounds = Bounds.init(10, 10, 108, 108), .content_mask = mask, .blur_radius = 20, .color = Rgba.white });
    try sc.insertQuad(.{ .bounds = Bounds.init(0, 0, 128, 128), .content_mask = mask, .background = Rgba.fromHex(0x61AFEF), .border_widths = types.Edges.all(4), .border_color = Rgba.white });
    try sc.insertMonochromeSprite(.{ .bounds = Bounds.init(0, 0, 128, 128), .content_mask = mask, .tile = .{ .atlas = .monochrome, .x = 0, .y = 0, .width = 8, .height = 8 }, .color = Rgba.white });
    try sc.insertPolychromeSprite(.{ .bounds = Bounds.init(0, 0, 128, 128), .content_mask = mask, .tile = .{ .atlas = .polychrome, .x = 0, .y = 0, .width = 8, .height = 8 }, .opacity = 1.0 });
    try sc.insertUnderline(.{ .bounds = Bounds.init(0, 60, 128, 6), .content_mask = mask, .thickness = 2, .color = Rgba.fromHex(0xE06C75), .wavy = true });
    try sc.insertPath(Bounds.init(0, 0, 128, 128), mask, Rgba.fromHex(0x98C379), &.{
        .{ .x = 0, .y = 0 },
        .{ .x = 128, .y = 0 },
        .{ .x = 64, .y = 128 },
    });
    try sc.finish();
    try g.drawScene(&sc);

    // Assert ZERO pixels outside [32, 96) x [32, 96) were modified!
    for (0..128) |y| {
        for (0..128) |x| {
            const inside = (x >= 32 and x < 96 and y >= 32 and y < 96);
            const p = soft.pixelAt(@intCast(x), @intCast(y));
            if (!inside) {
                try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, p);
            }
        }
    }
    // And verify inside IS drawn!
    const center = soft.pixelAt(64, 64);
    try std.testing.expect(center[0] != 0 or center[1] != 0 or center[2] != 0);
}
