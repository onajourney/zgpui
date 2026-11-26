const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");
const gpu = @import("gpu.zig");
const ttf = @import("ttf.zig");
const atlas_mod = @import("atlas.zig");

pub const FontId = types.FontId;
pub const AtlasKind = types.AtlasKind;
pub const AtlasTile = types.AtlasTile;
pub const GlyphKey = types.GlyphKey;
pub const Point = types.Point;
pub const Size = types.Size;
pub const Bounds = types.Bounds;
pub const Rgba = types.Rgba;
pub const Scene = scene_mod.Scene;
pub const ContentMask = scene_mod.ContentMask;
pub const GlyphAtlas = atlas_mod.GlyphAtlas;
pub const BuiltinIcon = atlas_mod.BuiltinIcon;

pub const PositionedGlyph = struct {
    codepoint: u21,
    glyph_id: u16,
    x_offset: f32,
    advance_x: f32,
    byte_index: usize,
    byte_len: u8,
    tile: AtlasTile,
};

pub const ShapedLine = struct {
    width: f32 = 0,
    ascent: f32 = 12,
    descent: f32 = 4,
    line_height: f32 = 18,
    font_id: FontId = .sans,
    font_size: f32 = 14,
    atlas_generation: u32 = 0,
    glyphs: []const PositionedGlyph = &.{},

    pub fn xForByteIndex(self: *const ShapedLine, byte_idx: usize) f32 {
        return TextSystem.xForByteIndex(self, byte_idx);
    }

    pub fn byteIndexForX(self: *const ShapedLine, x: f32) usize {
        return TextSystem.byteIndexForX(self, x);
    }
};

pub const TextRun = struct {
    text: []const u8,
    color: Rgba,
    font_id: ?FontId = null,
    underline: bool = false,
    wavy_underline: bool = false,
    underline_color: ?Rgba = null,
};

pub const LineMetrics = struct {
    ascent: f32,
    descent: f32,
    line_height: f32,
};

pub const CacheStats = struct {
    entries: usize,
    capacity: usize,
    hits: u64,
    misses: u64,
};

const MAX_FONT_SLOTS: usize = 8;
const CACHE_CAPACITY: usize = 2048;

const FontSlot = struct {
    owned_bytes: ?[]u8 = null,
    font: ?ttf.Font = null,

    fn deinit(self: *FontSlot, allocator: std.mem.Allocator) void {
        if (self.owned_bytes) |b| allocator.free(b);
        self.owned_bytes = null;
        self.font = null;
    }
};

const CacheKey = struct {
    text_hash: u64,
    text_len: usize,
    font_id: FontId,
    size_quarter_px: u16,
};

const CacheSlot = struct {
    key: CacheKey = .{ .text_hash = 0, .text_len = 0, .font_id = .sans, .size_quarter_px = 0 },
    occupied: bool = false,
    last_used: u64 = 0,
    text_buf: std.ArrayList(u8) = .empty,
    glyphs_buf: std.ArrayList(PositionedGlyph) = .empty,
    line: ShapedLine = .{},

    fn deinit(self: *CacheSlot, allocator: std.mem.Allocator) void {
        self.text_buf.deinit(allocator);
        self.glyphs_buf.deinit(allocator);
    }
};

/// Font manager, dual glyph atlas owner, shaped-line LRU cache, and scene text painter.
pub const TextSystem = struct {
    allocator: std.mem.Allocator,
    atlas: GlyphAtlas,
    fonts: [MAX_FONT_SLOTS]FontSlot = @splat(.{}),

    // Bounded shaped-line cache: `slots` retains fixed capacity (pointer-stable once allocated),
    // and `cache_map` maps CacheKey -> slot index for O(1) zero-allocation steady-state hits.
    slots: []CacheSlot,
    used_slots: usize = 0,
    cache_map: std.AutoHashMapUnmanaged(CacheKey, u32) = .empty,
    use_tick: u64 = 0,

    // Advance-width cache keyed by GlyphKey so cached glyphs skip redundant font queries if needed
    advances: std.AutoHashMapUnmanaged(GlyphKey, f32) = .empty,

    // Public telemetry counters for benchmarks & workbench metrics
    cache_hits: u64 = 0,
    cache_misses: u64 = 0,

    // HiDPI display scale factor: glyphs rasterize at `font_size * scale_factor` physical pixels
    // while layout metrics remain in logical pixels so text stays 1:1 pixel-crisp on 125%/150%/200% displays.
    scale_factor: f32 = 1.0,

    pub fn init(allocator: std.mem.Allocator) !TextSystem {
        return initWithAtlasConfig(allocator, .{});
    }

    pub fn initWithAtlasConfig(allocator: std.mem.Allocator, cfg: atlas_mod.Config) !TextSystem {
        var atlas = try GlyphAtlas.initWithConfig(allocator, cfg);
        errdefer atlas.deinit();

        const slots = try allocator.alloc(CacheSlot, CACHE_CAPACITY);
        errdefer allocator.free(slots);
        for (slots) |*s| s.* = .{};

        var cache_map: std.AutoHashMapUnmanaged(CacheKey, u32) = .empty;
        errdefer cache_map.deinit(allocator);
        try cache_map.ensureTotalCapacity(allocator, CACHE_CAPACITY);

        return .{
            .allocator = allocator,
            .atlas = atlas,
            .slots = slots,
            .cache_map = cache_map,
        };
    }

    pub fn deinit(self: *TextSystem) void {
        for (&self.fonts) |*slot| slot.deinit(self.allocator);
        for (self.slots) |*s| s.deinit(self.allocator);
        self.allocator.free(self.slots);
        self.cache_map.deinit(self.allocator);
        self.advances.deinit(self.allocator);
        self.atlas.deinit();
    }

    /// Load a TrueType font from raw `.ttf` bytes into `font_id` slot.
    /// Duplicates bytes internally so caller may free `ttf_bytes` immediately.
    pub fn loadFontFromMemory(self: *TextSystem, font_id: FontId, ttf_bytes: []const u8) !void {
        const idx = @intFromEnum(font_id);
        if (idx >= MAX_FONT_SLOTS) return error.InvalidFont;

        // Validate before allocating or replacing existing font
        _ = try ttf.Font.parse(ttf_bytes);

        const copy = try self.allocator.dupe(u8, ttf_bytes);
        errdefer self.allocator.free(copy);
        const parsed = try ttf.Font.parse(copy);

        self.fonts[idx].deinit(self.allocator);
        self.fonts[idx] = .{
            .owned_bytes = copy,
            .font = parsed,
        };

        self.invalidateCache();
    }

    /// Best-effort loader for platform system TrueType fonts (DejaVu on Linux, Segoe UI + Consolas on Windows).
    /// Silently falls back to the built-in 8x14 bitmap font if any file is unavailable.
    pub fn loadDefaultSystemFonts(self: *TextSystem, io: std.Io) void {
        if (builtin.os.tag == .windows) {
            self.tryLoadFontPaths(io, .sans, &.{
                "C:\\Windows\\Fonts\\segoeui.ttf",
                "C:\\Windows\\Fonts\\arial.ttf",
            });
            self.tryLoadFontPaths(io, .sans_bold, &.{
                "C:\\Windows\\Fonts\\segoeuib.ttf",
                "C:\\Windows\\Fonts\\arialbd.ttf",
            });
            self.tryLoadFontPaths(io, .mono, &.{
                "C:\\Windows\\Fonts\\consola.ttf",
                "C:\\Windows\\Fonts\\cour.ttf",
            });
            self.tryLoadFontPaths(io, .mono_bold, &.{
                "C:\\Windows\\Fonts\\consolab.ttf",
                "C:\\Windows\\Fonts\\courbd.ttf",
            });
        } else {
            self.tryLoadFontPaths(io, .sans, &.{
                "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
                "/usr/share/fonts/TTF/DejaVuSans.ttf",
            });
            self.tryLoadFontPaths(io, .sans_bold, &.{
                "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
                "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
            });
            self.tryLoadFontPaths(io, .mono, &.{
                "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
                "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
            });
            self.tryLoadFontPaths(io, .mono_bold, &.{
                "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf",
                "/usr/share/fonts/TTF/DejaVuSansMono-Bold.ttf",
            });
        }
    }

    fn tryLoadFontPaths(self: *TextSystem, io: std.Io, font_id: FontId, paths: []const []const u8) void {
        for (paths) |p| {
            if (self.loadFontFromFile(io, font_id, p)) |_| {
                return;
            } else |_| {}
        }
    }

    fn loadFontFromFile(self: *TextSystem, io: std.Io, font_id: FontId, abs_path: []const u8) !void {
        const file = try std.Io.Dir.openFileAbsolute(io, abs_path, .{});
        defer file.close(io);
        const file_len = try file.length(io);
        if (file_len < 12 or file_len > 16 * 1024 * 1024) return error.InvalidFont;
        const buf = try self.allocator.alloc(u8, @intCast(file_len));
        defer self.allocator.free(buf);
        const n = try file.readPositionalAll(io, buf, 0);
        try self.loadFontFromMemory(font_id, buf[0..n]);
    }

    pub fn hasLoadedFont(self: *const TextSystem, font_id: FontId) bool {
        const idx = @intFromEnum(font_id);
        if (idx >= MAX_FONT_SLOTS) return false;
        return self.fonts[idx].font != null;
    }

    fn resolveFont(self: *const TextSystem, font_id: FontId) ?*const ttf.Font {
        const idx = @intFromEnum(font_id);
        if (idx < MAX_FONT_SLOTS) {
            if (self.fonts[idx].font) |*f| return f;
        }
        // Fallback bold -> regular of same family before dropping to bitmap fallback
        const fallback_id: ?FontId = switch (font_id) {
            .sans_bold => .sans,
            .mono_bold => .mono,
            else => null,
        };
        if (fallback_id) |fb| {
            const fb_idx = @intFromEnum(fb);
            if (fb_idx < MAX_FONT_SLOTS) {
                if (self.fonts[fb_idx].font) |*f| return f;
            }
        }
        return null;
    }

    pub fn lineMetrics(self: *const TextSystem, font_id: FontId, font_size: f32) LineMetrics {
        const sz = sanitizeFontSize(font_size);
        const sm = if (self.resolveFont(font_id)) |f|
            f.scaledMetrics(sz)
        else
            ttf.FallbackFont.scaledMetrics(sz);
        return .{
            .ascent = sm.ascent,
            .descent = sm.descent,
            .line_height = sm.line_height,
        };
    }

    /// Shape a single line of UTF-8 text (with kerning & atlas glyph rasterization).
    /// Returns a pointer to a cached `ShapedLine`. Cache hits perform 0 heap allocations.
    pub fn shapeLine(self: *TextSystem, text: []const u8, font_id: FontId, font_size: f32) !*const ShapedLine {
        const sz = sanitizeFontSize(font_size);
        const qpx = sizeQuarterPx(sz);
        const key = CacheKey{
            .text_hash = std.hash.Wyhash.hash(0x9E37_79B9_7F4A_7C15, text),
            .text_len = text.len,
            .font_id = font_id,
            .size_quarter_px = qpx,
        };
        const current_gen = self.atlas.mono.generation;
        self.use_tick +|= 1;

        if (self.cache_map.get(key)) |slot_idx| {
            const slot = &self.slots[slot_idx];
            if (slot.occupied and
                slot.line.atlas_generation == current_gen and
                std.mem.eql(u8, slot.text_buf.items, text))
            {
                self.cache_hits += 1;
                slot.last_used = self.use_tick;
                return &slot.line;
            }
            // Stale atlas generation or hash collision: reshape into this slot in place.
            self.cache_misses += 1;
            try self.populateSlot(slot, key, text, font_id, sz, qpx);
            return &slot.line;
        }

        self.cache_misses += 1;
        const slot_idx = self.acquireSlot();
        const slot = &self.slots[slot_idx];
        if (slot.occupied) {
            _ = self.cache_map.remove(slot.key);
        }
        try self.populateSlot(slot, key, text, font_id, sz, qpx);
        try self.cache_map.put(self.allocator, key, slot_idx);
        return &slot.line;
    }

    fn acquireSlot(self: *TextSystem) u32 {
        if (self.used_slots < self.slots.len) {
            const idx: u32 = @intCast(self.used_slots);
            self.used_slots += 1;
            return idx;
        }
        // Evict least-recently-used slot
        var oldest_idx: u32 = 0;
        var oldest_tick: u64 = std.math.maxInt(u64);
        for (self.slots, 0..) |s, i| {
            if (s.last_used < oldest_tick) {
                oldest_tick = s.last_used;
                oldest_idx = @intCast(i);
            }
        }
        return oldest_idx;
    }

    fn populateSlot(
        self: *TextSystem,
        slot: *CacheSlot,
        key: CacheKey,
        text: []const u8,
        font_id: FontId,
        font_size: f32,
        size_qpx: u16,
    ) !void {
        _ = size_qpx;
        var attempt: u8 = 0;
        while (attempt < 2) : (attempt += 1) {
            const gen_before = self.atlas.mono.generation;
            slot.text_buf.clearRetainingCapacity();
            try slot.text_buf.appendSlice(self.allocator, text);
            slot.glyphs_buf.clearRetainingCapacity();

            const font_opt = self.resolveFont(font_id);
            const sm = if (font_opt) |f|
                f.scaledMetrics(font_size)
            else
                ttf.FallbackFont.scaledMetrics(font_size);

            var pen_x: f32 = 0.0;
            var prev_gid: ?u16 = null;
            var i: usize = 0;

            while (i < text.len) {
                const decoded = decodeUtf8Resilient(text[i..]);
                const cp = decoded.cp;
                const blen = decoded.len;

                if (cp == '\r' or cp == '\n') {
                    i += blen;
                    continue;
                }

                if (cp == '\t') {
                    const space_adv = self.spaceAdvance(font_opt, font_size);
                    const tab_adv = space_adv * 4.0;
                    try slot.glyphs_buf.append(self.allocator, .{
                        .codepoint = cp,
                        .glyph_id = 0,
                        .x_offset = pen_x,
                        .advance_x = tab_adv,
                        .byte_index = i,
                        .byte_len = blen,
                        .tile = .{ .atlas = .monochrome, .generation = self.atlas.mono.generation },
                    });
                    pen_x += tab_adv;
                    prev_gid = null;
                    i += blen;
                    continue;
                }

                const gid: u16 = if (font_opt) |f| f.glyphIndex(cp) else 0;
                if (font_opt) |f| {
                    if (prev_gid) |pg| {
                        pen_x += f.kerning(pg, gid, font_size);
                    }
                }

                const scale = self.scale_factor;
                const phys_size = sanitizeFontSize(font_size * scale);
                const phys_qpx = sizeQuarterPx(phys_size);
                const gkey = GlyphKey{
                    .font_id = font_id,
                    .codepoint = cp,
                    .size_quarter_px = phys_qpx,
                };

                const cached = try self.getOrRasterizeGlyph(gkey, font_opt, gid, cp, phys_size);
                const logical_adv = if (scale > 1.001 or scale < 0.999)
                    self.computeAdvance(font_opt, gid, font_size)
                else
                    cached.advance_x;

                try slot.glyphs_buf.append(self.allocator, .{
                    .codepoint = cp,
                    .glyph_id = gid,
                    .x_offset = pen_x,
                    .advance_x = logical_adv,
                    .byte_index = i,
                    .byte_len = blen,
                    .tile = cached.tile,
                });
                pen_x += logical_adv;
                prev_gid = gid;
                i += blen;
            }

            // If a mid-line atlas overflow happened on the first pass, re-shape once so all
            // glyphs in the line share the new live atlas generation cleanly.
            if (attempt == 0 and self.atlas.mono.generation != gen_before) {
                continue;
            }

            slot.key = key;
            slot.occupied = true;
            slot.last_used = self.use_tick;
            slot.line = .{
                .width = pen_x,
                .ascent = sm.ascent,
                .descent = sm.descent,
                .line_height = sm.line_height,
                .font_id = font_id,
                .font_size = font_size,
                .atlas_generation = self.atlas.mono.generation,
                .glyphs = slot.glyphs_buf.items,
            };
            return;
        }
    }

    const GlyphEntry = struct {
        tile: AtlasTile,
        advance_x: f32,
    };

    fn getOrRasterizeGlyph(
        self: *TextSystem,
        gkey: GlyphKey,
        font_opt: ?*const ttf.Font,
        gid: u16,
        cp: u21,
        font_size: f32,
    ) !GlyphEntry {
        if (self.atlas.getGlyph(gkey)) |tile| {
            if (tile.generation == self.atlas.mono.generation) {
                const adv = self.advances.get(gkey) orelse self.computeAdvance(font_opt, gid, font_size);
                return .{ .tile = tile, .advance_x = adv };
            }
        }

        var bmp = blk: {
            if (font_opt) |f| {
                if (gid != 0 or cp == ' ') {
                    if (f.rasterizeGlyph(self.allocator, gid, font_size)) |b| {
                        break :blk b;
                    } else |_| {}
                }
            }
            break :blk try ttf.FallbackFont.rasterizeCodepoint(self.allocator, cp, font_size);
        };
        defer bmp.deinit(self.allocator);

        const tile = self.atlas.insertGlyph(
            gkey,
            bmp.width,
            bmp.height,
            bmp.bearing_x,
            bmp.bearing_y,
            bmp.pixels,
        ) catch |err| switch (err) {
            // If an oversized glyph exceeds a tiny test atlas, return an empty tile gracefully
            error.TileTooLarge => AtlasTile{
                .atlas = .monochrome,
                .generation = self.atlas.mono.generation,
                .bearing_x = bmp.bearing_x,
                .bearing_y = bmp.bearing_y,
            },
            else => return err,
        };

        try self.advances.put(self.allocator, gkey, bmp.advance_x);
        return .{ .tile = tile, .advance_x = bmp.advance_x };
    }

    fn spaceAdvance(self: *const TextSystem, font_opt: ?*const ttf.Font, font_size: f32) f32 {
        _ = self;
        if (font_opt) |f| {
            const sp_gid = f.glyphIndex(' ');
            const adv = f.advanceWidth(sp_gid, font_size);
            if (adv > 0.5) return adv;
        }
        return ttf.FallbackFont.advanceWidth(font_size);
    }

    fn computeAdvance(self: *const TextSystem, font_opt: ?*const ttf.Font, gid: u16, font_size: f32) f32 {
        _ = self;
        if (font_opt) |f| {
            return f.advanceWidth(gid, font_size);
        }
        return ttf.FallbackFont.advanceWidth(font_size);
    }

    pub fn measureText(self: *TextSystem, text: []const u8, font_id: FontId, font_size: f32) !Size {
        const line = try self.shapeLine(text, font_id, font_size);
        return .{ .width = line.width, .height = line.line_height };
    }

    /// Map a UTF-8 byte offset in a shaped line to its horizontal x coordinate (px from line start).
    pub fn xForByteIndex(line: *const ShapedLine, byte_idx: usize) f32 {
        if (line.glyphs.len == 0 or byte_idx == 0) return 0.0;
        for (line.glyphs) |g| {
            if (byte_idx <= g.byte_index) return g.x_offset;
            if (byte_idx < g.byte_index + @as(usize, g.byte_len)) return g.x_offset;
        }
        return line.width;
    }

    /// Hit-test a horizontal x coordinate (px from line start) to the nearest UTF-8 byte boundary.
    pub fn byteIndexForX(line: *const ShapedLine, x: f32) usize {
        if (std.math.isNan(x) or x <= 0.0 or line.glyphs.len == 0) return 0;
        for (line.glyphs) |g| {
            const mid = g.x_offset + g.advance_x * 0.5;
            if (x < mid) return g.byte_index;
        }
        const last = line.glyphs[line.glyphs.len - 1];
        return last.byte_index + @as(usize, last.byte_len);
    }

    /// Paint a single-color line of text into `scene` at `origin` (top-left of line box).
    pub fn paintLine(
        self: *TextSystem,
        scene: *Scene,
        origin: Point,
        mask: ContentMask,
        text: []const u8,
        font_id: FontId,
        font_size: f32,
        color: Rgba,
    ) !Size {
        const line = try self.shapeLine(text, font_id, font_size);
        if (!color.isVisible() or mask.bounds.isEmpty()) {
            return .{ .width = line.width, .height = line.line_height };
        }
        const baseline_y = origin.y + line.ascent;
        try emitShapedLineSprites(scene, origin.x, baseline_y, mask, line, color, self.atlas.mono.generation, self.scale_factor);
        return .{ .width = line.width, .height = line.line_height };
    }

    /// Paint multi-color syntax-highlighted text runs on a single baseline (with optional straight/wavy underlines).
    pub fn paintRuns(
        self: *TextSystem,
        scene: *Scene,
        origin: Point,
        mask: ContentMask,
        runs: []const TextRun,
        font_id: FontId,
        font_size: f32,
    ) !Size {
        const base = self.lineMetrics(font_id, font_size);
        if (runs.len == 0) {
            return .{ .width = 0, .height = base.line_height };
        }
        const baseline_y = origin.y + base.ascent;
        var pen_x = origin.x;

        for (runs) |run| {
            const rfont = run.font_id orelse font_id;
            const line = try self.shapeLine(run.text, rfont, font_size);
            if (run.color.isVisible() and !mask.bounds.isEmpty()) {
                try emitShapedLineSprites(scene, pen_x, baseline_y, mask, line, run.color, self.atlas.mono.generation, self.scale_factor);
            }
            if ((run.underline or run.wavy_underline) and line.width > 0.0 and !mask.bounds.isEmpty()) {
                const ucolor = run.underline_color orelse run.color;
                const u_h: f32 = if (run.wavy_underline) 3.5 else 1.5;
                try scene.insertUnderline(.{
                    .bounds = Bounds.init(pen_x, baseline_y + 2.0, line.width, u_h),
                    .content_mask = mask,
                    .thickness = 1.5,
                    .color = ucolor,
                    .wavy = run.wavy_underline,
                });
            }
            pen_x += line.width;
        }
        return .{ .width = pen_x - origin.x, .height = base.line_height };
    }

    /// Upload dirty monochrome and/or polychrome atlases to the GPU backend (no-op when clean).
    pub fn syncAtlasToGpu(self: *TextSystem, g: gpu.Gpu) !void {
        if (self.atlas.pendingUpload(.monochrome)) |up| {
            try g.uploadAtlas(up);
            self.atlas.markUploaded(.monochrome);
        }
        if (self.atlas.pendingUpload(.polychrome)) |up| {
            try g.uploadAtlas(up);
            self.atlas.markUploaded(.polychrome);
        }
    }

    pub fn setScaleFactor(self: *TextSystem, scale: f32) void {
        const safe = if (std.math.isFinite(scale) and scale > 0.0 and scale <= 16.0) scale else 1.0;
        if (@abs(safe - self.scale_factor) > 0.001) {
            self.scale_factor = safe;
            self.invalidateCache();
        }
    }

    pub fn cacheStats(self: *const TextSystem) CacheStats {
        return .{
            .entries = self.cache_map.count(),
            .capacity = self.slots.len,
            .hits = self.cache_hits,
            .misses = self.cache_misses,
        };
    }

    fn invalidateCache(self: *TextSystem) void {
        self.cache_map.clearRetainingCapacity();
        for (self.slots[0..self.used_slots]) |*s| {
            s.occupied = false;
        }
        self.used_slots = 0;
        self.advances.clearRetainingCapacity();
    }
};

fn emitShapedLineSprites(
    scene: *Scene,
    start_x: f32,
    baseline_y: f32,
    mask: ContentMask,
    line: *const ShapedLine,
    color: Rgba,
    live_gen: u32,
    scale_factor: f32,
) !void {
    const scale = if (std.math.isFinite(scale_factor) and scale_factor > 0.0) scale_factor else 1.0;
    const inv = 1.0 / scale;
    const snapped_base_phys = @floor(baseline_y * scale);
    for (line.glyphs) |g| {
        if (g.tile.width == 0 or g.tile.height == 0) continue;
        if (g.tile.generation != live_gen) continue;
        const gx = (@floor((start_x + g.x_offset) * scale) + @as(f32, @floatFromInt(g.tile.bearing_x))) * inv;
        const gy = (snapped_base_phys - @as(f32, @floatFromInt(g.tile.bearing_y))) * inv;
        try scene.insertMonochromeSprite(.{
            .bounds = Bounds.init(
                gx,
                gy,
                @as(f32, @floatFromInt(g.tile.width)) * inv,
                @as(f32, @floatFromInt(g.tile.height)) * inv,
            ),
            .content_mask = mask,
            .tile = g.tile,
            .color = color,
        });
    }
}

fn sanitizeFontSize(size: f32) f32 {
    return std.math.clamp(types.sanitizeFloat(size, 14.0), 4.0, 256.0);
}

fn sizeQuarterPx(size: f32) u16 {
    return @intFromFloat(std.math.clamp(@round(size * 4.0), 16.0, 1024.0));
}

fn decodeUtf8Resilient(bytes: []const u8) struct { cp: u21, len: u8 } {
    if (bytes.len == 0) return .{ .cp = 0xFFFD, .len = 0 };
    const b0 = bytes[0];
    if (b0 < 0x80) return .{ .cp = b0, .len = 1 };
    const seq_len = std.unicode.utf8ByteSequenceLength(b0) catch return .{ .cp = 0xFFFD, .len = 1 };
    if (seq_len > bytes.len) return .{ .cp = 0xFFFD, .len = 1 };
    const cp = std.unicode.utf8Decode(bytes[0..seq_len]) catch return .{ .cp = 0xFFFD, .len = 1 };
    return .{ .cp = cp, .len = seq_len };
}

// ============================================================================
// Unit Tests
// ============================================================================

test "TextSystem loads real system fonts, caches shaped lines, paints runs, and syncs GPU" {
    const alloc = std.testing.allocator;
    var ts = try TextSystem.init(alloc);
    defer ts.deinit();

    ts.loadDefaultSystemFonts(std.testing.io);
    // On Linux with DejaVu installed, .sans and .mono should load cleanly
    try std.testing.expect(ts.hasLoadedFont(.sans));
    try std.testing.expect(ts.hasLoadedFont(.mono));

    // Shape line twice -> 1 miss, 1 hit
    const text_sample = "Hello zgpui! café → 100k";
    const line1 = try ts.shapeLine(text_sample, .sans, 16.0);
    try std.testing.expect(line1.width > 80.0);
    try std.testing.expect(line1.line_height >= 16.0);
    try std.testing.expectEqual(@as(u64, 1), ts.cache_misses);
    try std.testing.expectEqual(@as(u64, 0), ts.cache_hits);

    const line2 = try ts.shapeLine(text_sample, .sans, 16.0);
    try std.testing.expectEqual(line1, line2);
    try std.testing.expectEqual(@as(u64, 1), ts.cache_hits);

    // Byte index <-> X coordinate round-trip across ASCII and multi-byte UTF-8
    const x0 = TextSystem.xForByteIndex(line1, 0);
    try std.testing.expectEqual(@as(f32, 0.0), x0);
    const x_end = TextSystem.xForByteIndex(line1, text_sample.len);
    try std.testing.expectApproxEqAbs(line1.width, x_end, 0.01);
    const hit_mid = TextSystem.byteIndexForX(line1, TextSystem.xForByteIndex(line1, 6) + 0.5);
    try std.testing.expectEqual(@as(usize, 6), hit_mid);
    try std.testing.expectEqual(@as(usize, text_sample.len), TextSystem.byteIndexForX(line1, line1.width + 50.0));

    // Paint single line & syntax-highlighted runs into Scene
    var sc = Scene.init(alloc);
    defer sc.deinit();
    const mask = ContentMask{ .bounds = Bounds.init(0, 0, 1280, 800) };

    const sz_line = try ts.paintLine(&sc, .{ .x = 12, .y = 12 }, mask, "const x = 42;", .mono, 14.0, Rgba.white);
    try std.testing.expect(sz_line.width > 50.0);

    const runs = [_]TextRun{
        .{ .text = "pub fn ", .color = Rgba.fromHex(0xC678DD), .font_id = .mono_bold },
        .{ .text = "render", .color = Rgba.fromHex(0x61AFEF), .wavy_underline = true, .underline_color = Rgba.fromHex(0xE06C75) },
        .{ .text = "() !void", .color = Rgba.fromHex(0xABB2BF) },
    };
    const sz_runs = try ts.paintRuns(&sc, .{ .x = 12, .y = 36 }, mask, &runs, .mono, 14.0);
    try std.testing.expect(sz_runs.width > 80.0);
    try sc.finish();
    try std.testing.expect(sc.stats().monochrome_sprites > 20);
    try std.testing.expectEqual(@as(usize, 1), sc.stats().underlines);

    // Sync atlas to NullGpu -> uploads only when dirty
    var null_gpu = gpu.NullGpu.init(1280, 800);
    const g = null_gpu.gpu();
    try ts.syncAtlasToGpu(g);
    const uploads_after_first = g.stats().atlas_uploads;
    try std.testing.expect(uploads_after_first >= 1);
    // Second sync with no new glyphs -> 0 additional uploads
    try ts.syncAtlasToGpu(g);
    try std.testing.expectEqual(uploads_after_first, g.stats().atlas_uploads);
}

test "TextSystem works cleanly with built-in fallback font when no TTF loaded" {
    const alloc = std.testing.allocator;
    var ts = try TextSystem.init(alloc);
    defer ts.deinit();

    try std.testing.expect(!ts.hasLoadedFont(.sans));
    const sz = try ts.measureText("Fallback works!", .sans, 14.0);
    try std.testing.expect(sz.width > 60.0);
    try std.testing.expect(sz.height >= 14.0);
}

test "TextSystem handles NaN font size, invalid UTF-8, and tiny atlas overflow safely" {
    const alloc = std.testing.allocator;
    var ts = try TextSystem.initWithAtlasConfig(alloc, .{
        .mono_width = 64,
        .mono_height = 64,
        .poly_width = 64,
        .poly_height = 64,
    });
    defer ts.deinit();

    // NaN & invalid UTF-8 bytes must never crash
    const bad_utf8 = "ok\xFF\xFE\x80end";
    const line = try ts.shapeLine(bad_utf8, .mono, std.math.nan(f32));
    try std.testing.expect(std.math.isFinite(line.width));
    try std.testing.expect(line.width > 0);

    // Hammer tiny 64x64 atlas across many distinct ASCII characters
    var buf: [4]u8 = undefined;
    for (33..126) |ch| {
        buf[0] = @intCast(ch);
        _ = try ts.shapeLine(buf[0..1], .mono, 14.0);
    }
    try std.testing.expect(ts.atlas.stats().mono_overflows >= 1);
}

test "TextSystem performs strictly 0 steady-state heap allocations across 50 repeated frames" {
    const CountingAllocator = struct {
        child: std.mem.Allocator,
        alloc_calls: usize = 0,

        fn allocator(self: *@This()) std.mem.Allocator {
            return .{
                .ptr = self,
                .vtable = &.{
                    .alloc = allocFn,
                    .resize = resizeFn,
                    .remap = remapFn,
                    .free = freeFn,
                },
            };
        }

        fn allocFn(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.alloc_calls += 1;
            return self.child.rawAlloc(len, alignment, ret_addr);
        }

        fn resizeFn(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return self.child.rawResize(memory, alignment, new_len, ret_addr);
        }

        fn remapFn(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.alloc_calls += 1;
            return self.child.rawRemap(memory, alignment, new_len, ret_addr);
        }

        fn freeFn(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.child.rawFree(memory, alignment, ret_addr);
        }
    };

    var counter = CountingAllocator{ .child = std.testing.allocator };
    const alloc = counter.allocator();

    var ts = try TextSystem.init(alloc);
    defer ts.deinit();
    ts.loadDefaultSystemFonts(std.testing.io);

    var sc = Scene.init(alloc);
    defer sc.deinit();
    var null_gpu = gpu.NullGpu.init(1280, 800);
    const g = null_gpu.gpu();
    const mask = ContentMask{ .bounds = Bounds.init(0, 0, 1280, 800) };
    const runs = [_]TextRun{
        .{ .text = "pub const ", .color = Rgba.fromHex(0xC678DD), .font_id = .mono_bold },
        .{ .text = "zgpui", .color = Rgba.fromHex(0x61AFEF), .wavy_underline = true },
        .{ .text = " = @import(\"zgpui\");", .color = Rgba.fromHex(0xABB2BF) },
    };

    // Frame 0: warmup
    sc.clear();
    _ = try ts.paintLine(&sc, .{ .x = 10, .y = 10 }, mask, "zgpui Workbench — 100,000 rows", .sans_bold, 15.0, Rgba.white);
    _ = try ts.paintRuns(&sc, .{ .x = 10, .y = 34 }, mask, &runs, .mono, 14.0);
    _ = try ts.atlas.insertPolychromeIcon(.brand, 20);
    try sc.finish();
    try ts.syncAtlasToGpu(g);
    try g.drawScene(&sc);
    try g.present();

    // Frames 1..50: MUST perform 0 backing-heap allocations and 0 atlas re-uploads!
    const allocs_before = counter.alloc_calls;
    const uploads_before = g.stats().atlas_uploads;
    for (0..50) |_| {
        sc.clear();
        _ = try ts.paintLine(&sc, .{ .x = 10, .y = 10 }, mask, "zgpui Workbench — 100,000 rows", .sans_bold, 15.0, Rgba.white);
        _ = try ts.paintRuns(&sc, .{ .x = 10, .y = 34 }, mask, &runs, .mono, 14.0);
        _ = try ts.atlas.insertPolychromeIcon(.brand, 20);
        try sc.finish();
        try ts.syncAtlasToGpu(g);
        try g.drawScene(&sc);
        try g.present();
    }
    try std.testing.expectEqual(allocs_before, counter.alloc_calls);
    try std.testing.expectEqual(uploads_before, g.stats().atlas_uploads);
    try std.testing.expect(ts.cache_hits >= 200);
}
