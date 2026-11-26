const std = @import("std");
const types = @import("types.zig");
const gpu = @import("gpu.zig");

pub const AtlasKind = types.AtlasKind;
pub const AtlasTile = types.AtlasTile;
pub const GlyphKey = types.GlyphKey;
pub const FontId = types.FontId;

pub const Error = error{
    TileTooLarge,
    InvalidPixelBuffer,
    OutOfMemory,
};

pub const Config = struct {
    mono_width: u32 = 1024,
    mono_height: u32 = 1024,
    poly_width: u32 = 512,
    poly_height: u32 = 512,
};

pub const BuiltinIcon = enum(u8) {
    brand,
    file,
    folder,
    folder_open,
    search,
    bug,
    terminal,
    check,
    close,
    chevron_right,
    chevron_down,
    sun,
    moon,
};

pub const AtlasStats = struct {
    mono_generation: u32,
    poly_generation: u32,
    mono_glyph_count: usize,
    poly_tile_count: usize,
    mono_width: u32,
    mono_height: u32,
    mono_used_y: u32,
    poly_width: u32,
    poly_height: u32,
    poly_used_y: u32,
    mono_overflows: u32,
    poly_overflows: u32,
};

const Shelf = struct {
    y: u16,
    height: u16,
    cursor_x: u16,
};

const IconKey = struct {
    icon: BuiltinIcon,
    size: u16,
};

const Plane = struct {
    kind: AtlasKind,
    bpp: u32,
    width: u32,
    height: u32,
    pixels: []u8,
    shelves: std.ArrayList(Shelf) = .empty,
    next_y: u16 = 1,
    dirty: bool = false,
    generation: u32 = 1,
    overflows: u32 = 0,
    tile_count: usize = 0,

    fn init(allocator: std.mem.Allocator, kind: AtlasKind, raw_w: u32, raw_h: u32) Error!Plane {
        const w = std.math.clamp(raw_w, 16, 8192);
        const h = std.math.clamp(raw_h, 16, 8192);
        const bpp: u32 = if (kind == .monochrome) 1 else 4;
        const total_bytes = @as(usize, w) * @as(usize, h) * @as(usize, bpp);
        const pixels = try allocator.alloc(u8, total_bytes);
        @memset(pixels, 0);
        return .{
            .kind = kind,
            .bpp = bpp,
            .width = w,
            .height = h,
            .pixels = pixels,
            .dirty = true,
        };
    }

    fn deinit(self: *Plane, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
        self.shelves.deinit(allocator);
        self.* = undefined;
    }

    fn resetForOverflow(self: *Plane) void {
        @memset(self.pixels, 0);
        self.shelves.clearRetainingCapacity();
        self.next_y = 1;
        self.generation +|= 1;
        self.overflows +|= 1;
        self.tile_count = 0;
        self.dirty = true;
    }

    const AllocResult = struct {
        x: u16,
        y: u16,
        overflowed: bool,
    };

    fn allocRect(self: *Plane, allocator: std.mem.Allocator, w: u16, h: u16) Error!AllocResult {
        if (w == 0 or h == 0) return .{ .x = 0, .y = 0, .overflowed = false };
        // Reserve 1px gutter border around all edges to prevent bilinear bleed.
        if (@as(u32, w) + 2 > self.width or @as(u32, h) + 2 > self.height) {
            return error.TileTooLarge;
        }

        if (self.tryPlaceOnExistingShelf(w, h)) |pos| {
            return .{ .x = pos.x, .y = pos.y, .overflowed = false };
        }
        if (try self.tryNewShelf(allocator, w, h)) |pos| {
            return .{ .x = pos.x, .y = pos.y, .overflowed = false };
        }

        // Atlas full: cleanly bump generation, wipe shelves/pixels, and re-pack.
        self.resetForOverflow();
        const pos = (try self.tryNewShelf(allocator, w, h)) orelse return error.TileTooLarge;
        return .{ .x = pos.x, .y = pos.y, .overflowed = true };
    }

    fn tryPlaceOnExistingShelf(self: *Plane, w: u16, h: u16) ?struct { x: u16, y: u16 } {
        var best_idx: ?usize = null;
        var best_h: u16 = std.math.maxInt(u16);
        const max_acceptable_h: u32 = @as(u32, h) * 2 + 4;

        for (self.shelves.items, 0..) |shelf, i| {
            if (shelf.height < h or shelf.height > max_acceptable_h) continue;
            if (@as(u32, shelf.cursor_x) + @as(u32, w) + 1 > self.width) continue;
            if (shelf.height < best_h) {
                best_h = shelf.height;
                best_idx = i;
            }
        }
        const idx = best_idx orelse return null;
        const shelf = &self.shelves.items[idx];
        const x = shelf.cursor_x;
        const y = shelf.y;
        shelf.cursor_x += w + 1;
        return .{ .x = x, .y = y };
    }

    fn tryNewShelf(self: *Plane, allocator: std.mem.Allocator, w: u16, h: u16) Error!?struct { x: u16, y: u16 } {
        if (@as(u32, self.next_y) + @as(u32, h) + 1 > self.height) return null;
        if (1 + @as(u32, w) + 1 > self.width) return null;
        const y = self.next_y;
        try self.shelves.append(allocator, .{
            .y = y,
            .height = h,
            .cursor_x = 1 + w + 1,
        });
        self.next_y = y + h + 1;
        return .{ .x = 1, .y = y };
    }

    fn blit(self: *Plane, x: u16, y: u16, w: u16, h: u16, src: []const u8) Error!void {
        const expected = @as(usize, w) * @as(usize, h) * @as(usize, self.bpp);
        if (src.len < expected) return error.InvalidPixelBuffer;

        const row_bytes = @as(usize, w) * @as(usize, self.bpp);
        const dst_stride = @as(usize, self.width) * @as(usize, self.bpp);
        const dst_x_off = @as(usize, x) * @as(usize, self.bpp);

        for (0..h) |row| {
            const dst_start = (@as(usize, y) + row) * dst_stride + dst_x_off;
            const src_start = row * row_bytes;
            @memcpy(self.pixels[dst_start .. dst_start + row_bytes], src[src_start .. src_start + row_bytes]);
        }
        self.dirty = true;
        self.tile_count += 1;
    }

    fn pendingUpload(self: *const Plane) ?gpu.AtlasUpload {
        if (!self.dirty) return null;
        return .{
            .kind = self.kind,
            .generation = self.generation,
            .width = self.width,
            .height = self.height,
            .pixels = self.pixels,
        };
    }
};

/// Dual Shelf-Packed GPU Texture Atlas Manager (R8 monochrome glyphs + RGBA8 polychrome sprites/icons).
pub const GlyphAtlas = struct {
    allocator: std.mem.Allocator,
    mono: Plane,
    poly: Plane,
    glyphs: std.AutoHashMapUnmanaged(GlyphKey, AtlasTile) = .empty,
    icons: std.AutoHashMapUnmanaged(IconKey, AtlasTile) = .empty,

    pub fn init(allocator: std.mem.Allocator) Error!GlyphAtlas {
        return initWithConfig(allocator, .{});
    }

    pub fn initWithConfig(allocator: std.mem.Allocator, cfg: Config) Error!GlyphAtlas {
        var mono = try Plane.init(allocator, .monochrome, cfg.mono_width, cfg.mono_height);
        errdefer mono.deinit(allocator);
        var poly = try Plane.init(allocator, .polychrome, cfg.poly_width, cfg.poly_height);
        errdefer poly.deinit(allocator);
        return .{
            .allocator = allocator,
            .mono = mono,
            .poly = poly,
        };
    }

    pub fn deinit(self: *GlyphAtlas) void {
        self.glyphs.deinit(self.allocator);
        self.icons.deinit(self.allocator);
        self.mono.deinit(self.allocator);
        self.poly.deinit(self.allocator);
    }

    pub fn getGlyph(self: *const GlyphAtlas, key: GlyphKey) ?AtlasTile {
        return self.glyphs.get(key);
    }

    /// Pack and cache a monochrome R8 glyph bitmap. Handles atlas overflow cleanly by bumping generation.
    pub fn insertGlyph(
        self: *GlyphAtlas,
        key: GlyphKey,
        width: u16,
        height: u16,
        bearing_x: i16,
        bearing_y: i16,
        r8_pixels: []const u8,
    ) Error!AtlasTile {
        if (width == 0 or height == 0) {
            const empty_tile = AtlasTile{
                .atlas = .monochrome,
                .generation = self.mono.generation,
                .x = 0,
                .y = 0,
                .width = 0,
                .height = 0,
                .bearing_x = bearing_x,
                .bearing_y = bearing_y,
            };
            try self.glyphs.put(self.allocator, key, empty_tile);
            return empty_tile;
        }

        const expected = @as(usize, width) * @as(usize, height);
        if (r8_pixels.len < expected) return error.InvalidPixelBuffer;

        const placed = try self.mono.allocRect(self.allocator, width, height);
        if (placed.overflowed) {
            self.glyphs.clearRetainingCapacity();
        }
        try self.mono.blit(placed.x, placed.y, width, height, r8_pixels);

        const tile = AtlasTile{
            .atlas = .monochrome,
            .generation = self.mono.generation,
            .x = placed.x,
            .y = placed.y,
            .width = width,
            .height = height,
            .bearing_x = bearing_x,
            .bearing_y = bearing_y,
        };
        try self.glyphs.put(self.allocator, key, tile);
        return tile;
    }

    /// Pack an arbitrary RGBA8 sprite into the polychrome atlas.
    pub fn insertPolychrome(
        self: *GlyphAtlas,
        width: u16,
        height: u16,
        rgba_pixels: []const u8,
    ) Error!AtlasTile {
        if (width == 0 or height == 0) {
            return .{
                .atlas = .polychrome,
                .generation = self.poly.generation,
            };
        }
        const expected = @as(usize, width) * @as(usize, height) * 4;
        if (rgba_pixels.len < expected) return error.InvalidPixelBuffer;

        const placed = try self.poly.allocRect(self.allocator, width, height);
        if (placed.overflowed) {
            self.icons.clearRetainingCapacity();
        }
        try self.poly.blit(placed.x, placed.y, width, height, rgba_pixels);

        return .{
            .atlas = .polychrome,
            .generation = self.poly.generation,
            .x = placed.x,
            .y = placed.y,
            .width = width,
            .height = height,
            .bearing_x = 0,
            .bearing_y = 0,
        };
    }

    /// Generate (or return cached) crisp geometric RGBA8 icon tile in the polychrome atlas.
    /// Zero allocations on cache hit.
    pub fn insertPolychromeIcon(self: *GlyphAtlas, icon: BuiltinIcon, raw_size: u16) Error!AtlasTile {
        const size: u16 = std.math.clamp(raw_size, 8, 64);
        const key = IconKey{ .icon = icon, .size = size };
        if (self.icons.get(key)) |existing| {
            if (existing.generation == self.poly.generation) return existing;
        }

        // Stack-allocated pixel buffer up to 64x64x4 = 16KB (zero temporary heap allocs!)
        var rgba_buf: [64 * 64 * 4]u8 = undefined;
        const len = @as(usize, size) * @as(usize, size) * 4;
        const pixels = rgba_buf[0..len];
        rasterizeBuiltinIcon(icon, size, pixels);

        const placed = try self.poly.allocRect(self.allocator, size, size);
        if (placed.overflowed) {
            self.icons.clearRetainingCapacity();
        }
        try self.poly.blit(placed.x, placed.y, size, size, pixels);

        const tile = AtlasTile{
            .atlas = .polychrome,
            .generation = self.poly.generation,
            .x = placed.x,
            .y = placed.y,
            .width = size,
            .height = size,
        };
        try self.icons.put(self.allocator, key, tile);
        return tile;
    }

    pub fn pendingUpload(self: *const GlyphAtlas, kind: AtlasKind) ?gpu.AtlasUpload {
        return switch (kind) {
            .monochrome => self.mono.pendingUpload(),
            .polychrome => self.poly.pendingUpload(),
        };
    }

    pub fn markUploaded(self: *GlyphAtlas, kind: AtlasKind) void {
        switch (kind) {
            .monochrome => self.mono.dirty = false,
            .polychrome => self.poly.dirty = false,
        }
    }

    pub fn stats(self: *const GlyphAtlas) AtlasStats {
        return .{
            .mono_generation = self.mono.generation,
            .poly_generation = self.poly.generation,
            .mono_glyph_count = self.glyphs.count(),
            .poly_tile_count = self.poly.tile_count,
            .mono_width = self.mono.width,
            .mono_height = self.mono.height,
            .mono_used_y = self.mono.next_y,
            .poly_width = self.poly.width,
            .poly_height = self.poly.height,
            .poly_used_y = self.poly.next_y,
            .mono_overflows = self.mono.overflows,
            .poly_overflows = self.poly.overflows,
        };
    }
};

// ============================================================================
// Procedural Antialiased Geometric SDF Polychrome Icon Rasterizer
// ============================================================================

fn sdBox(px: f32, py: f32, bx: f32, by: f32) f32 {
    const dx = @abs(px) - bx;
    const dy = @abs(py) - by;
    return @sqrt(@max(dx, 0.0) * @max(dx, 0.0) + @max(dy, 0.0) * @max(dy, 0.0)) + @min(@max(dx, dy), 0.0);
}

fn sdRoundedBox(px: f32, py: f32, bx: f32, by: f32, r: f32) f32 {
    return sdBox(px, py, bx - r, by - r) - r;
}

fn sdCircle(px: f32, py: f32, r: f32) f32 {
    return @sqrt(px * px + py * py) - r;
}

fn sdSegment(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32) f32 {
    const pax = px - ax;
    const pay = py - ay;
    const bax = bx - ax;
    const bay = by - ay;
    const denom = bax * bax + bay * bay;
    const h = if (denom > 1e-6) std.math.clamp((pax * bax + pay * bay) / denom, 0.0, 1.0) else 0.0;
    const dx = pax - bax * h;
    const dy = pay - bay * h;
    return @sqrt(dx * dx + dy * dy);
}

fn aaCov(dist: f32, aa: f32) f32 {
    return std.math.clamp(0.5 - dist / aa, 0.0, 1.0);
}

fn blendOver(dst: *[4]f32, col: types.Rgba, cov: f32) void {
    const a = std.math.clamp(col.a * cov, 0.0, 1.0);
    if (a <= 0.0001) return;
    const out_a = a + dst[3] * (1.0 - a);
    if (out_a <= 0.0001) return;
    dst[0] = (col.r * a + dst[0] * dst[3] * (1.0 - a)) / out_a;
    dst[1] = (col.g * a + dst[1] * dst[3] * (1.0 - a)) / out_a;
    dst[2] = (col.b * a + dst[2] * dst[3] * (1.0 - a)) / out_a;
    dst[3] = out_a;
}

fn rasterizeBuiltinIcon(icon: BuiltinIcon, size: u16, dst_rgba: []u8) void {
    const n: usize = size;
    const nf: f32 = @floatFromInt(n);
    const aa = 2.0 / nf;

    for (0..n) |iy| {
        const y = ((@as(f32, @floatFromInt(iy)) + 0.5) / nf) * 2.0 - 1.0;
        for (0..n) |ix| {
            const x = ((@as(f32, @floatFromInt(ix)) + 0.5) / nf) * 2.0 - 1.0;
            var px = [4]f32{ 0, 0, 0, 0 };

            switch (icon) {
                .brand => {
                    // Sleek sapphire-to-cyan rounded badge with glowing 'Z' bolt
                    const bg_d = sdRoundedBox(x, y, 0.88, 0.88, 0.34);
                    const t = std.math.clamp((y + 1.0) * 0.5, 0.0, 1.0);
                    const c_top = types.Rgba.fromHex(0x61AFEF);
                    const c_bot = types.Rgba.fromHex(0x3B7DDD);
                    const grad = types.Rgba{
                        .r = c_top.r * (1.0 - t) + c_bot.r * t,
                        .g = c_top.g * (1.0 - t) + c_bot.g * t,
                        .b = c_top.b * (1.0 - t) + c_bot.b * t,
                        .a = 1.0,
                    };
                    blendOver(&px, grad, aaCov(bg_d, aa));
                    const s1 = sdSegment(x, y, -0.40, -0.38, 0.40, -0.38) - 0.13;
                    const s2 = sdSegment(x, y, 0.40, -0.38, -0.40, 0.38) - 0.13;
                    const s3 = sdSegment(x, y, -0.40, 0.38, 0.40, 0.38) - 0.13;
                    const z_d = @min(s1, @min(s2, s3));
                    blendOver(&px, types.Rgba.white, aaCov(z_d, aa));
                },
                .file => {
                    // Page silhouette with accent code lines
                    const body = @max(sdRoundedBox(x, y, 0.62, 0.78, 0.12), (x + y - 0.82) * 0.7071);
                    blendOver(&px, types.Rgba.fromHex(0x8FA3BF), aaCov(body, aa));
                    const fold = @max(sdBox(x - 0.36, y + 0.52, 0.26, 0.26), -(x + y - 0.82) * 0.7071);
                    blendOver(&px, types.Rgba.fromHex(0xC5D4E8), aaCov(fold, aa));
                    const l1 = sdSegment(x, y, -0.34, -0.05, 0.30, -0.05) - 0.06;
                    const l2 = sdSegment(x, y, -0.34, 0.22, 0.34, 0.22) - 0.06;
                    const l3 = sdSegment(x, y, -0.34, 0.48, 0.10, 0.48) - 0.06;
                    blendOver(&px, types.Rgba.fromHex(0x1B2028), aaCov(@min(l1, @min(l2, l3)), aa));
                },
                .folder => {
                    const tab = sdRoundedBox(x + 0.32, y + 0.44, 0.44, 0.22, 0.10);
                    const main = sdRoundedBox(x, y - 0.08, 0.80, 0.56, 0.12);
                    blendOver(&px, types.Rgba.fromHex(0xE5C07B), aaCov(@min(tab, main), aa));
                    const hi = sdBox(x, y + 0.26, 0.68, 0.06);
                    blendOver(&px, types.Rgba.fromHex(0xF3D99B), aaCov(hi, aa));
                },
                .folder_open => {
                    const back = @min(
                        sdRoundedBox(x + 0.32, y + 0.44, 0.44, 0.22, 0.10),
                        sdRoundedBox(x, y - 0.02, 0.76, 0.50, 0.10),
                    );
                    blendOver(&px, types.Rgba.fromHex(0xC89E54), aaCov(back, aa));
                    const front = sdRoundedBox(x + y * 0.12, y - 0.20, 0.80, 0.42, 0.10);
                    blendOver(&px, types.Rgba.fromHex(0xE5C07B), aaCov(front, aa));
                },
                .search => {
                    const ring = @abs(sdCircle(x + 0.16, y + 0.16, 0.48)) - 0.11;
                    const handle = sdSegment(x, y, 0.20, 0.20, 0.72, 0.72) - 0.13;
                    blendOver(&px, types.Rgba.fromHex(0x61AFEF), aaCov(@min(ring, handle), aa));
                },
                .bug => {
                    const body = sdRoundedBox(x, y - 0.08, 0.36, 0.50, 0.32);
                    const head = sdCircle(x, y + 0.52, 0.22);
                    const l1 = sdSegment(x, y, -0.68, -0.10, 0.68, -0.10) - 0.07;
                    const l2 = sdSegment(x, y, -0.72, 0.18, 0.72, 0.18) - 0.07;
                    const l3 = sdSegment(x, y, -0.60, 0.46, 0.60, 0.46) - 0.07;
                    blendOver(&px, types.Rgba.fromHex(0xE06C75), aaCov(@min(@min(body, head), @min(l1, @min(l2, l3))), aa));
                },
                .terminal => {
                    const frame = sdRoundedBox(x, y, 0.84, 0.72, 0.18);
                    blendOver(&px, types.Rgba.fromHex(0x283140), aaCov(frame, aa));
                    const border = @abs(frame) - 0.07;
                    blendOver(&px, types.Rgba.fromHex(0x56B6C2), aaCov(border, aa));
                    const c1 = sdSegment(x, y, -0.48, -0.26, -0.14, 0.02) - 0.09;
                    const c2 = sdSegment(x, y, -0.48, 0.30, -0.14, 0.02) - 0.09;
                    const bar = sdSegment(x, y, 0.06, 0.30, 0.48, 0.30) - 0.09;
                    blendOver(&px, types.Rgba.fromHex(0x98C379), aaCov(@min(c1, @min(c2, bar)), aa));
                },
                .check => {
                    const bg = sdCircle(x, y, 0.82);
                    blendOver(&px, types.Rgba.fromHex(0x98C379), aaCov(bg, aa));
                    const s1 = sdSegment(x, y, -0.40, 0.02, -0.10, 0.34) - 0.12;
                    const s2 = sdSegment(x, y, -0.10, 0.34, 0.44, -0.28) - 0.12;
                    blendOver(&px, types.Rgba.fromHex(0x14171D), aaCov(@min(s1, s2), aa));
                },
                .close => {
                    const s1 = sdSegment(x, y, -0.48, -0.48, 0.48, 0.48) - 0.12;
                    const s2 = sdSegment(x, y, 0.48, -0.48, -0.48, 0.48) - 0.12;
                    blendOver(&px, types.Rgba.fromHex(0x9AA5B8), aaCov(@min(s1, s2), aa));
                },
                .chevron_right => {
                    const s1 = sdSegment(x, y, -0.22, -0.44, 0.26, 0.0) - 0.11;
                    const s2 = sdSegment(x, y, -0.22, 0.44, 0.26, 0.0) - 0.11;
                    blendOver(&px, types.Rgba.fromHex(0x9AA5B8), aaCov(@min(s1, s2), aa));
                },
                .chevron_down => {
                    const s1 = sdSegment(x, y, -0.44, -0.20, 0.0, 0.28) - 0.11;
                    const s2 = sdSegment(x, y, 0.44, -0.20, 0.0, 0.28) - 0.11;
                    blendOver(&px, types.Rgba.fromHex(0x9AA5B8), aaCov(@min(s1, s2), aa));
                },
                .sun => {
                    const core = sdCircle(x, y, 0.38);
                    var rays: f32 = 10.0;
                    for (0..8) |ri| {
                        const ang = @as(f32, @floatFromInt(ri)) * (std.math.pi / 4.0);
                        const cs = @cos(ang);
                        const sn = @sin(ang);
                        rays = @min(rays, sdSegment(x, y, cs * 0.58, sn * 0.58, cs * 0.82, sn * 0.82) - 0.08);
                    }
                    blendOver(&px, types.Rgba.fromHex(0xE5C07B), aaCov(@min(core, rays), aa));
                },
                .moon => {
                    const outer = sdCircle(x, y, 0.68);
                    const cutout = sdCircle(x - 0.34, y + 0.26, 0.56);
                    const cres = @max(outer, -cutout);
                    blendOver(&px, types.Rgba.fromHex(0xC678DD), aaCov(cres, aa));
                },
            }

            const out_off = (iy * n + ix) * 4;
            dst_rgba[out_off + 0] = @intFromFloat(std.math.clamp(px[0], 0.0, 1.0) * 255.0 + 0.5);
            dst_rgba[out_off + 1] = @intFromFloat(std.math.clamp(px[1], 0.0, 1.0) * 255.0 + 0.5);
            dst_rgba[out_off + 2] = @intFromFloat(std.math.clamp(px[2], 0.0, 1.0) * 255.0 + 0.5);
            dst_rgba[out_off + 3] = @intFromFloat(std.math.clamp(px[3], 0.0, 1.0) * 255.0 + 0.5);
        }
    }
}

// ============================================================================
// Unit Tests
// ============================================================================

test "atlas shelf packing, gutter padding, dirty tracking, and polychrome icons" {
    const alloc = std.testing.allocator;
    var atlas = try GlyphAtlas.initWithConfig(alloc, .{
        .mono_width = 128,
        .mono_height = 128,
        .poly_width = 128,
        .poly_height = 128,
    });
    defer atlas.deinit();

    // Initial dirty state
    try std.testing.expect(atlas.pendingUpload(.monochrome) != null);
    atlas.markUploaded(.monochrome);
    try std.testing.expect(atlas.pendingUpload(.monochrome) == null);

    var pix_a: [10 * 12]u8 = @splat(200);
    const key_a = GlyphKey{ .font_id = .sans, .codepoint = 'A', .size_quarter_px = 64 };
    const t_a = try atlas.insertGlyph(key_a, 10, 12, 1, 11, &pix_a);
    try std.testing.expectEqual(@as(u16, 1), t_a.x);
    try std.testing.expectEqual(@as(u16, 1), t_a.y);
    try std.testing.expect(atlas.pendingUpload(.monochrome) != null);

    var pix_b: [10 * 12]u8 = @splat(150);
    const key_b = GlyphKey{ .font_id = .sans, .codepoint = 'B', .size_quarter_px = 64 };
    const t_b = try atlas.insertGlyph(key_b, 10, 12, 1, 11, &pix_b);
    // 1px gutter between t_a (x=1..10) and t_b (x=12..21)
    try std.testing.expectEqual(@as(u16, 12), t_b.x);
    try std.testing.expectEqual(@as(u8, 0), atlas.mono.pixels[1 * 128 + 11]); // gutter is 0

    // Polychrome icons cache & render non-zero RGBA pixels
    const icon1 = try atlas.insertPolychromeIcon(.brand, 20);
    const icon1_cached = try atlas.insertPolychromeIcon(.brand, 20);
    try std.testing.expectEqual(icon1.x, icon1_cached.x);
    try std.testing.expectEqual(icon1.y, icon1_cached.y);
    try std.testing.expectEqual(@as(u16, 20), icon1.width);
    const up = atlas.pendingUpload(.polychrome) orelse return error.TestUnexpectedResult;
    var alpha_sum: u64 = 0;
    for (0..icon1.height) |r| {
        for (0..icon1.width) |c| {
            const idx = ((icon1.y + r) * up.width + (icon1.x + c)) * 4 + 3;
            alpha_sum += up.pixels[idx];
        }
    }
    try std.testing.expect(alpha_sum > 2000);
}

test "atlas small 64x64 overflow cleanly bumps generation without crashes or leaks" {
    const alloc = std.testing.allocator;
    var atlas = try GlyphAtlas.initWithConfig(alloc, .{
        .mono_width = 64,
        .mono_height = 64,
        .poly_width = 64,
        .poly_height = 64,
    });
    defer atlas.deinit();

    var pix: [10 * 10]u8 = @splat(255);
    var last_gen: u32 = atlas.stats().mono_generation;
    var saw_bump = false;

    for (0..300) |i| {
        const key = GlyphKey{
            .font_id = .mono,
            .codepoint = @intCast(32 + i),
            .size_quarter_px = 56,
        };
        const tile = try atlas.insertGlyph(key, 10, 10, 0, 9, &pix);
        try std.testing.expect(tile.x + tile.width < 64);
        try std.testing.expect(tile.y + tile.height < 64);
        if (tile.generation > last_gen) {
            saw_bump = true;
            last_gen = tile.generation;
        }
    }
    try std.testing.expect(saw_bump);
    try std.testing.expect(atlas.stats().mono_overflows >= 5);
}
