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
    mono_max_width: u32 = 4096,
    mono_max_height: u32 = 4096,
    poly_width: u32 = 512,
    poly_height: u32 = 512,
    poly_max_width: u32 = 2048,
    poly_max_height: u32 = 2048,
    allow_grow: bool = true,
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
    mono_needs_reset: bool = false,
    poly_needs_reset: bool = false,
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
    max_width: u32,
    max_height: u32,
    allow_grow: bool,
    pixels: []u8,
    shelves: std.ArrayList(Shelf) = .empty,
    next_y: u16 = 1,
    dirty: bool = false,
    revision: u64 = 0,
    needs_reset: bool = false,
    generation: u32 = 1,
    overflows: u32 = 0,
    tile_count: usize = 0,

    fn init(
        allocator: std.mem.Allocator,
        kind: AtlasKind,
        raw_w: u32,
        raw_h: u32,
        raw_max_w: u32,
        raw_max_h: u32,
        allow_grow: bool,
    ) Error!Plane {
        const w = std.math.clamp(raw_w, 16, 8192);
        const h = std.math.clamp(raw_h, 16, 8192);
        const max_w = if (allow_grow) @max(w, std.math.clamp(raw_max_w, 16, 8192)) else w;
        const max_h = if (allow_grow) @max(h, std.math.clamp(raw_max_h, 16, 8192)) else h;
        const bpp: u32 = if (kind == .monochrome) 1 else 4;
        const total_bytes = @as(usize, w) * @as(usize, h) * @as(usize, bpp);
        const pixels = try allocator.alloc(u8, total_bytes);
        @memset(pixels, 0);
        return .{
            .kind = kind,
            .bpp = bpp,
            .width = w,
            .height = h,
            .max_width = max_w,
            .max_height = max_h,
            .allow_grow = allow_grow,
            .pixels = pixels,
            .dirty = false,
            .revision = 0,
        };
    }

    fn deinit(self: *Plane, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
        self.shelves.deinit(allocator);
        self.* = undefined;
    }

    fn reset(self: *Plane, count_as_overflow: bool) void {
        @memset(self.pixels, 0);
        self.shelves.clearRetainingCapacity();
        self.next_y = 1;
        self.generation +|= 1;
        if (count_as_overflow) self.overflows +|= 1;
        self.tile_count = 0;
        self.needs_reset = false;
        self.dirty = true;
        self.revision +%= 1;
        if (self.revision == 0) self.revision = 1;
    }

    /// Grow the atlas plane in place (height or width, doubling up to `max_width`/`max_height`)
    /// while preserving every existing tile at its exact `(x, y)` pixel coordinates.
    /// Does NOT bump `generation` because all already-emitted `Scene` sprites remain valid.
    fn growFor(self: *Plane, allocator: std.mem.Allocator, w: u16, h: u16) Error!bool {
        if (!self.allow_grow) return false;
        if (self.width >= self.max_width and self.height >= self.max_height) return false;

        const need_w = @as(u32, w) + 2 > self.width;
        const need_h = @as(u32, h) + 2 > self.height;

        const grow_height = if (need_w and self.width < self.max_width)
            false
        else if (need_h and self.height < self.max_height)
            true
        else if (self.height < self.max_height and (self.height <= self.width or self.width >= self.max_width))
            true
        else if (self.width < self.max_width)
            false
        else
            true;

        if (grow_height) {
            const new_h: u32 = @min(self.max_height, self.height * 2);
            if (new_h == self.height) return false;
            const row_bytes = @as(usize, self.width) * @as(usize, self.bpp);
            const new_px = try allocator.alloc(u8, row_bytes * @as(usize, new_h));
            @memcpy(new_px[0..self.pixels.len], self.pixels);
            @memset(new_px[self.pixels.len..], 0);
            allocator.free(self.pixels);
            self.pixels = new_px;
            self.height = new_h;
            self.dirty = true;
            self.revision +%= 1;
            if (self.revision == 0) self.revision = 1;
            return true;
        } else {
            const new_w: u32 = @min(self.max_width, self.width * 2);
            if (new_w == self.width) return false;
            const old_stride = @as(usize, self.width) * @as(usize, self.bpp);
            const new_stride = @as(usize, new_w) * @as(usize, self.bpp);
            const new_px = try allocator.alloc(u8, new_stride * @as(usize, self.height));
            @memset(new_px, 0);
            for (0..self.height) |row| {
                const src_off = row * old_stride;
                const dst_off = row * new_stride;
                @memcpy(new_px[dst_off .. dst_off + old_stride], self.pixels[src_off .. src_off + old_stride]);
            }
            allocator.free(self.pixels);
            self.pixels = new_px;
            self.width = new_w;
            self.dirty = true;
            self.revision +%= 1;
            if (self.revision == 0) self.revision = 1;
            return true;
        }
    }

    const AllocResult = struct {
        x: u16,
        y: u16,
        deferred: bool,
    };

    fn allocRect(self: *Plane, allocator: std.mem.Allocator, w: u16, h: u16) Error!AllocResult {
        if (w == 0 or h == 0) return .{ .x = 0, .y = 0, .deferred = false };
        // Reserve 1px gutter border around all edges to prevent bilinear bleed.
        if (@as(u32, w) + 2 > self.max_width or @as(u32, h) + 2 > self.max_height) {
            return error.TileTooLarge;
        }

        if (@as(u32, w) + 2 <= self.width and @as(u32, h) + 2 <= self.height) {
            if (self.tryPlaceOnExistingShelf(w, h)) |pos| {
                return .{ .x = pos.x, .y = pos.y, .deferred = false };
            }
            if (try self.tryNewShelf(allocator, w, h)) |pos| {
                return .{ .x = pos.x, .y = pos.y, .deferred = false };
            }
        }

        // Grow in place while preserving existing tile coordinates and pixels.
        while (try self.growFor(allocator, w, h)) {
            if (@as(u32, w) + 2 <= self.width and @as(u32, h) + 2 <= self.height) {
                if (self.tryPlaceOnExistingShelf(w, h)) |pos| {
                    return .{ .x = pos.x, .y = pos.y, .deferred = false };
                }
                if (try self.tryNewShelf(allocator, w, h)) |pos| {
                    return .{ .x = pos.x, .y = pos.y, .deferred = false };
                }
            }
        }

        // At max capacity: NEVER wipe existing tile pixels mid-frame while earlier Scene sprites
        // reference them. Mark reset pending for `beginFrame()` and return a deferred empty tile.
        self.needs_reset = true;
        return .{ .x = 0, .y = 0, .deferred = true };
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
        self.revision +%= 1;
        if (self.revision == 0) self.revision = 1;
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

    fn uploadSnapshot(self: *const Plane) ?gpu.AtlasUpload {
        if (self.revision == 0) return null;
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
        var mono = try Plane.init(
            allocator,
            .monochrome,
            cfg.mono_width,
            cfg.mono_height,
            cfg.mono_max_width,
            cfg.mono_max_height,
            cfg.allow_grow,
        );
        errdefer mono.deinit(allocator);
        var poly = try Plane.init(
            allocator,
            .polychrome,
            cfg.poly_width,
            cfg.poly_height,
            cfg.poly_max_width,
            cfg.poly_max_height,
            cfg.allow_grow,
        );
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

    /// Execute any deferred overflow reset cleanly at a frame boundary (before any sprites
    /// for the new frame are emitted). Zero-cost no-op in steady state.
    pub fn beginFrame(self: *GlyphAtlas) void {
        if (self.mono.needs_reset) {
            self.mono.reset(true);
            self.glyphs.clearRetainingCapacity();
        }
        if (self.poly.needs_reset) {
            self.poly.reset(true);
            self.icons.clearRetainingCapacity();
        }
    }

    /// True if a capped plane overflowed during the current frame and needs a follow-up frame
    /// (starting with `beginFrame()`) to reset and rasterize deferred entries.
    pub fn needsRedrawAfterOverflow(self: *const GlyphAtlas) bool {
        return self.mono.needs_reset or self.poly.needs_reset;
    }

    /// Immediately clear all cached monochrome glyphs and reclaim pixel space (e.g. on font reload).
    /// Must only be called outside active scene paint.
    pub fn resetMonochrome(self: *GlyphAtlas) void {
        if (self.mono.tile_count == 0 and self.glyphs.count() == 0 and !self.mono.needs_reset) {
            return;
        }
        self.mono.reset(false);
        self.glyphs.clearRetainingCapacity();
    }

    pub fn getGlyph(self: *const GlyphAtlas, key: GlyphKey) ?AtlasTile {
        return self.glyphs.get(key);
    }

    /// Pack and cache a monochrome R8 glyph bitmap.
    /// Grows the atlas in place when permitted (preserving all existing pixel coordinates).
    /// When at capacity, defers reset to `beginFrame()` and returns an empty tile so earlier
    /// sprites in the current `Scene` are never corrupted.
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
        if (placed.deferred) {
            return .{
                .atlas = .monochrome,
                .generation = self.mono.generation,
                .x = 0,
                .y = 0,
                .width = 0,
                .height = 0,
                .bearing_x = bearing_x,
                .bearing_y = bearing_y,
            };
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
        if (placed.deferred) {
            return .{
                .atlas = .polychrome,
                .generation = self.poly.generation,
                .x = 0,
                .y = 0,
                .width = 0,
                .height = 0,
                .bearing_x = 0,
                .bearing_y = 0,
            };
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
        if (placed.deferred) {
            return .{
                .atlas = .polychrome,
                .generation = self.poly.generation,
                .x = 0,
                .y = 0,
                .width = 0,
                .height = 0,
            };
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

    /// Monotonic revision counter for `kind` (`0` when freshly initialized with no uploads needed).
    /// Enables multiple windows with independent GPU backends to share one `GlyphAtlas` cleanly.
    pub fn uploadRevision(self: *const GlyphAtlas, kind: AtlasKind) u64 {
        return switch (kind) {
            .monochrome => self.mono.revision,
            .polychrome => self.poly.revision,
        };
    }

    /// Read-only upload view for `kind` whenever any tile/reset has occurred (`revision > 0`),
    /// independent of single-GPU `markUploaded` clearing.
    pub fn uploadSnapshot(self: *const GlyphAtlas, kind: AtlasKind) ?gpu.AtlasUpload {
        return switch (kind) {
            .monochrome => self.mono.uploadSnapshot(),
            .polychrome => self.poly.uploadSnapshot(),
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
            .mono_needs_reset = self.mono.needs_reset,
            .poly_needs_reset = self.poly.needs_reset,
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

    // Fresh empty atlas starts clean (zero wasted empty GPU uploads).
    try std.testing.expect(atlas.pendingUpload(.monochrome) == null);
    try std.testing.expect(atlas.pendingUpload(.polychrome) == null);
    try std.testing.expectEqual(@as(u64, 0), atlas.uploadRevision(.monochrome));

    var pix_a: [10 * 12]u8 = @splat(200);
    const key_a = GlyphKey{ .font_id = .sans, .codepoint = 'A', .size_quarter_px = 64 };
    const t_a = try atlas.insertGlyph(key_a, 10, 12, 1, 11, &pix_a);
    try std.testing.expectEqual(@as(u16, 1), t_a.x);
    try std.testing.expectEqual(@as(u16, 1), t_a.y);
    try std.testing.expect(atlas.pendingUpload(.monochrome) != null);
    try std.testing.expectEqual(@as(u64, 1), atlas.uploadRevision(.monochrome));
    atlas.markUploaded(.monochrome);
    try std.testing.expect(atlas.pendingUpload(.monochrome) == null);
    try std.testing.expect(atlas.uploadSnapshot(.monochrome) != null);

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

test "atlas small 64x64 fixed-cap overflow defers reset to beginFrame without mid-frame pixel corruption" {
    const alloc = std.testing.allocator;
    var atlas = try GlyphAtlas.initWithConfig(alloc, .{
        .mono_width = 64,
        .mono_height = 64,
        .poly_width = 64,
        .poly_height = 64,
        .allow_grow = false,
    });
    defer atlas.deinit();

    // First tile has distinctive pixel value 0xAB at (1, 1).
    var pix_first: [10 * 10]u8 = @splat(0xAB);
    const first_key = GlyphKey{ .font_id = .mono, .codepoint = 'A', .size_quarter_px = 56 };
    const first_tile = try atlas.insertGlyph(first_key, 10, 10, 0, 9, &pix_first);
    try std.testing.expectEqual(@as(u16, 1), first_tile.x);
    try std.testing.expectEqual(@as(u16, 1), first_tile.y);
    const gen_initial = first_tile.generation;

    // Insert 60 more tiles in the SAME frame -> overflows 64x64 cap, MUST NOT corrupt (1,1) or bump gen!
    var pix_other: [10 * 10]u8 = @splat(0x55);
    var saw_deferred = false;
    for (0..60) |i| {
        const key = GlyphKey{
            .font_id = .mono,
            .codepoint = @intCast(66 + i),
            .size_quarter_px = 56,
        };
        const tile = try atlas.insertGlyph(key, 10, 10, 0, 9, &pix_other);
        try std.testing.expectEqual(gen_initial, tile.generation);
        if (tile.width == 0) saw_deferred = true;
    }
    try std.testing.expect(saw_deferred);
    try std.testing.expect(atlas.needsRedrawAfterOverflow());
    try std.testing.expectEqual(gen_initial, atlas.stats().mono_generation);
    // Verify every single pixel of the first tile at (1, 1) is 100% intact!
    for (0..10) |r| {
        for (0..10) |c| {
            const idx = (first_tile.y + r) * atlas.mono.width + (first_tile.x + c);
            try std.testing.expectEqual(@as(u8, 0xAB), atlas.mono.pixels[idx]);
        }
    }

    // Across multiple frames with beginFrame(), overflows cleanly reset and bump generation.
    var last_gen: u32 = atlas.stats().mono_generation;
    var saw_bump = false;
    for (0..300) |i| {
        atlas.beginFrame();
        const key = GlyphKey{
            .font_id = .mono,
            .codepoint = @intCast(32 + i),
            .size_quarter_px = 56,
        };
        var tile = try atlas.insertGlyph(key, 10, 10, 0, 9, &pix_other);
        if (tile.width == 0 and atlas.needsRedrawAfterOverflow()) {
            atlas.beginFrame();
            tile = try atlas.insertGlyph(key, 10, 10, 0, 9, &pix_other);
        }
        try std.testing.expect(tile.width == 10 and tile.height == 10);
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

test "atlas in-place growth preserves existing tile coordinates and pixels with zero generation bumps" {
    const alloc = std.testing.allocator;
    var atlas = try GlyphAtlas.initWithConfig(alloc, .{
        .mono_width = 64,
        .mono_height = 64,
        .mono_max_width = 256,
        .mono_max_height = 256,
        .allow_grow = true,
    });
    defer atlas.deinit();

    var pix_first: [10 * 10]u8 = @splat(0xCD);
    const t0 = try atlas.insertGlyph(.{ .font_id = .sans, .codepoint = 'A', .size_quarter_px = 56 }, 10, 10, 0, 9, &pix_first);
    const gen0 = t0.generation;

    // Insert 120 tiles in a single frame -> forces BOTH height and width growth (64x64 -> 64x128 -> 128x128 -> 128x256 -> 256x256).
    var pix_fill: [10 * 10]u8 = @splat(0x77);
    for (0..120) |i| {
        const key = GlyphKey{ .font_id = .sans, .codepoint = @intCast(66 + i), .size_quarter_px = 56 };
        const t = try atlas.insertGlyph(key, 10, 10, 0, 9, &pix_fill);
        try std.testing.expectEqual(@as(u16, 10), t.width);
        try std.testing.expectEqual(@as(u16, 10), t.height);
        try std.testing.expectEqual(gen0, t.generation);
    }

    const st = atlas.stats();
    try std.testing.expect(st.mono_height > 64);
    try std.testing.expect(st.mono_width > 64);
    try std.testing.expectEqual(gen0, st.mono_generation);
    try std.testing.expect(!atlas.needsRedrawAfterOverflow());

    // First tile's pixels MUST still be intact at its exact original (t0.x, t0.y) after both height & width growths!
    for (0..10) |r| {
        for (0..10) |c| {
            const idx = (t0.y + r) * st.mono_width + (t0.x + c);
            try std.testing.expectEqual(@as(u8, 0xCD), atlas.mono.pixels[idx]);
        }
    }
}
