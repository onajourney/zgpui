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
    scale_factor: f32 = 1.0,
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
    evictions: u64 = 0,
};

const MAX_FONT_SLOTS: usize = 8;
const CACHE_CAPACITY: usize = 2048;
const MAX_ADVANCES_ENTRIES: usize = 16384;
const LRU_NONE: u32 = std.math.maxInt(u32);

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
    scale_q64: u16,
};

const CacheSlot = struct {
    key: CacheKey = .{ .text_hash = 0, .text_len = 0, .font_id = .sans, .size_quarter_px = 0, .scale_q64 = 64 },
    occupied: bool = false,
    in_lru: bool = false,
    in_free: bool = false,
    lru_prev: u32 = LRU_NONE,
    lru_next: u32 = LRU_NONE,
    text_buf: std.ArrayList(u8) = .empty,
    glyphs_buf: std.ArrayList(PositionedGlyph) = .empty,
    line: ShapedLine = .{},

    fn deinit(self: *CacheSlot, allocator: std.mem.Allocator) void {
        self.text_buf.deinit(allocator);
        self.glyphs_buf.deinit(allocator);
    }
};

/// Stateless-DPI font manager, dual glyph atlas owner, O(1) doubly-linked LRU shaped-line cache,
/// and scene text painter. Safe to share across multiple windows at different DPI scales.
pub const TextSystem = struct {
    allocator: std.mem.Allocator,
    atlas: GlyphAtlas,
    fonts: [MAX_FONT_SLOTS]FontSlot = @splat(.{}),

    // Bounded shaped-line cache: `slots` retains fixed capacity (pointer-stable once allocated),
    // `cache_map` maps CacheKey -> slot index, and an intrusive doubly-linked list (`lru_head`/`lru_tail`)
    // gives strictly O(1) touch on hit and O(1) eviction on miss with 0 extra allocations.
    slots: []CacheSlot,
    used_slots: usize = 0,
    lru_head: u32 = LRU_NONE,
    lru_tail: u32 = LRU_NONE,
    free_head: u32 = LRU_NONE,
    cache_map: std.AutoHashMapUnmanaged(CacheKey, u32) = .empty,

    // Bounded logical-advance cache keyed by logical GlyphKey (cleared on atlas generation bump or cap).
    advances: std.AutoHashMapUnmanaged(GlyphKey, f32) = .empty,
    advances_gen: u32 = 1,

    // Public telemetry counters for benchmarks & workbench metrics
    cache_hits: u64 = 0,
    cache_misses: u64 = 0,
    cache_evictions: u64 = 0,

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

        const init_gen = atlas.mono.generation;
        return .{
            .allocator = allocator,
            .atlas = atlas,
            .slots = slots,
            .cache_map = cache_map,
            .advances_gen = init_gen,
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

    /// Execute any deferred atlas overflow reset cleanly at frame start and sync the advances cache.
    /// Zero-cost no-op in steady state.
    pub fn beginFrame(self: *TextSystem) void {
        const gen_before = self.atlas.mono.generation;
        self.atlas.beginFrame();
        if (self.atlas.mono.generation != gen_before) {
            self.advances.clearRetainingCapacity();
            self.advances_gen = self.atlas.mono.generation;
        }
    }

    /// Returns true when a fixed-cap atlas overflowed mid-frame and deferred glyphs need a follow-up frame.
    pub fn needsRedrawAfterOverflow(self: *const TextSystem) bool {
        return self.atlas.needsRedrawAfterOverflow();
    }

    /// Load a TrueType font from raw `.ttf` bytes into `font_id` slot.
    /// Duplicates bytes internally so caller may free `ttf_bytes` immediately.
    /// Resets cached monochrome glyph bitmaps so replaced fonts (or bold->regular fallbacks)
    /// never render stale bitmaps with new font advances.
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

        self.atlas.resetMonochrome();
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

    /// Shape a single line of UTF-8 text at `scale_factor = 1.0` (convenience wrapper over `shapeLineScaled`).
    pub fn shapeLine(self: *TextSystem, text: []const u8, font_id: FontId, font_size: f32) !*const ShapedLine {
        return self.shapeLineScaled(text, font_id, font_size, 1.0);
    }

    /// Shape a single line of UTF-8 text at an explicit DPI `scale_factor` (with kerning & atlas glyph rasterization).
    /// Multiple scales (e.g. 1.0x, 1.25x, 1.5x, 2.0x) coexist in the same O(1) doubly-linked LRU cache with 0 thrashing.
    /// Returns a pointer to a cached `ShapedLine` valid until the slot is evicted by subsequent
    /// `shapeLine*` misses or cleared by `loadFont*`.
    /// Cache hits perform strictly O(1) work and 0 heap allocations.
    pub fn shapeLineScaled(
        self: *TextSystem,
        text: []const u8,
        font_id: FontId,
        font_size: f32,
        scale_factor: f32,
    ) !*const ShapedLine {
        const sz = sanitizeFontSize(font_size);
        const qpx = sizeQuarterPx(sz);
        const safe_scale = sanitizeScaleFactor(scale_factor);
        const sq64 = scaleQ64(safe_scale);
        const eff_scale = @as(f32, @floatFromInt(sq64)) / 64.0;
        const key = CacheKey{
            .text_hash = std.hash.Wyhash.hash(0x9E37_79B9_7F4A_7C15, text),
            .text_len = text.len,
            .font_id = font_id,
            .size_quarter_px = qpx,
            .scale_q64 = sq64,
        };
        const current_gen = self.atlas.mono.generation;

        if (self.cache_map.get(key)) |slot_idx| {
            const slot = &self.slots[slot_idx];
            if (slot.occupied and
                slot.line.atlas_generation == current_gen and
                std.mem.eql(u8, slot.text_buf.items, text))
            {
                self.cache_hits += 1;
                self.lruTouch(slot_idx);
                return &slot.line;
            }
            // Stale atlas generation or hash collision: reshape into this slot in place.
            self.cache_misses += 1;
            errdefer {
                _ = self.cache_map.remove(key);
                self.releaseSlot(slot_idx);
            }
            try self.populateSlot(slot, key, text, font_id, sz, qpx, eff_scale);
            self.lruTouch(slot_idx);
            return &slot.line;
        }

        self.cache_misses += 1;
        const slot_idx = self.acquireSlot();
        const slot = &self.slots[slot_idx];
        if (slot.occupied) {
            _ = self.cache_map.remove(slot.key);
            slot.occupied = false;
            self.cache_evictions += 1;
        }
        self.lruRemove(slot_idx);
        errdefer {
            _ = self.cache_map.remove(key);
            self.releaseSlot(slot_idx);
        }
        try self.populateSlot(slot, key, text, font_id, sz, qpx, eff_scale);
        try self.cache_map.put(self.allocator, key, slot_idx);
        self.lruPushFront(slot_idx);
        return &slot.line;
    }

    fn lruRemove(self: *TextSystem, idx: u32) void {
        const slot = &self.slots[idx];
        if (!slot.in_lru) return;
        const prev = slot.lru_prev;
        const next = slot.lru_next;
        if (prev != LRU_NONE) {
            self.slots[prev].lru_next = next;
        } else {
            self.lru_head = next;
        }
        if (next != LRU_NONE) {
            self.slots[next].lru_prev = prev;
        } else {
            self.lru_tail = prev;
        }
        slot.lru_prev = LRU_NONE;
        slot.lru_next = LRU_NONE;
        slot.in_lru = false;
    }

    fn lruPushFront(self: *TextSystem, idx: u32) void {
        const slot = &self.slots[idx];
        if (slot.in_lru) self.lruRemove(idx);
        slot.lru_prev = LRU_NONE;
        slot.lru_next = self.lru_head;
        if (self.lru_head != LRU_NONE) {
            self.slots[self.lru_head].lru_prev = idx;
        } else {
            self.lru_tail = idx;
        }
        self.lru_head = idx;
        slot.in_lru = true;
    }

    fn lruTouch(self: *TextSystem, idx: u32) void {
        if (self.lru_head == idx and self.slots[idx].in_lru) return;
        self.lruPushFront(idx);
    }

    fn releaseSlot(self: *TextSystem, idx: u32) void {
        const slot = &self.slots[idx];
        self.lruRemove(idx);
        slot.occupied = false;
        slot.line.glyphs = &.{};
        if (!slot.in_free) {
            slot.lru_prev = LRU_NONE;
            slot.lru_next = self.free_head;
            self.free_head = idx;
            slot.in_free = true;
        }
    }

    fn acquireSlot(self: *TextSystem) u32 {
        if (self.free_head != LRU_NONE) {
            const idx = self.free_head;
            const slot = &self.slots[idx];
            self.free_head = slot.lru_next;
            slot.lru_next = LRU_NONE;
            slot.in_free = false;
            return idx;
        }
        if (self.used_slots < self.slots.len) {
            const idx: u32 = @intCast(self.used_slots);
            self.used_slots += 1;
            return idx;
        }
        // Strictly O(1) eviction from the tail of the intrusive doubly-linked LRU list.
        if (self.lru_tail != LRU_NONE) {
            return self.lru_tail;
        }
        return 0;
    }

    fn populateSlot(
        self: *TextSystem,
        slot: *CacheSlot,
        key: CacheKey,
        text: []const u8,
        font_id: FontId,
        font_size: f32,
        logical_qpx: u16,
        scale_factor: f32,
    ) !void {
        // Never leave `slot.occupied = true` with a dangling `slot.line.glyphs` if any
        // subsequent allocation fails partway through shaping.
        slot.occupied = false;
        slot.line.glyphs = &.{};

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

        const phys_size = sanitizePhysicalFontSize(font_size * scale_factor);
        const phys_qpx = sizeQuarterPx(phys_size);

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

            const gkey = GlyphKey{
                .font_id = font_id,
                .codepoint = cp,
                .size_quarter_px = phys_qpx,
            };
            const adv_key = GlyphKey{
                .font_id = font_id,
                .codepoint = cp,
                .size_quarter_px = logical_qpx,
            };

            const cached = try self.getOrRasterizeGlyph(gkey, adv_key, font_opt, gid, cp, font_size, phys_size);
            const logical_adv = cached.advance_x;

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

        slot.key = key;
        slot.occupied = true;
        slot.line = .{
            .width = pen_x,
            .ascent = sm.ascent,
            .descent = sm.descent,
            .line_height = sm.line_height,
            .font_id = font_id,
            .font_size = font_size,
            .scale_factor = scale_factor,
            .atlas_generation = self.atlas.mono.generation,
            .glyphs = slot.glyphs_buf.items,
        };
    }

    const GlyphEntry = struct {
        tile: AtlasTile,
        advance_x: f32,
    };

    fn getOrRasterizeGlyph(
        self: *TextSystem,
        gkey: GlyphKey,
        adv_key: GlyphKey,
        font_opt: ?*const ttf.Font,
        gid: u16,
        cp: u21,
        logical_size: f32,
        phys_size: f32,
    ) !GlyphEntry {
        if (self.atlas.mono.generation != self.advances_gen or self.advances.count() >= MAX_ADVANCES_ENTRIES) {
            self.advances.clearRetainingCapacity();
            self.advances_gen = self.atlas.mono.generation;
        }

        if (self.atlas.getGlyph(gkey)) |tile| {
            if (tile.generation == self.atlas.mono.generation) {
                const adv = self.advances.get(adv_key) orelse self.computeLogicalAdvance(font_opt, gid, cp, logical_size, false);
                return .{ .tile = tile, .advance_x = adv };
            }
        }

        var used_fallback = true;
        var bmp = blk: {
            if (font_opt) |f| {
                if (gid != 0 or cp == ' ') {
                    if (f.rasterizeGlyph(self.allocator, gid, phys_size)) |b| {
                        used_fallback = false;
                        break :blk b;
                    } else |_| {}
                }
            }
            break :blk try ttf.FallbackFont.rasterizeCodepoint(self.allocator, cp, phys_size);
        };
        defer bmp.deinit(self.allocator);

        const logical_adv = self.computeLogicalAdvance(font_opt, gid, cp, logical_size, used_fallback);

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

        try self.advances.put(self.allocator, adv_key, logical_adv);
        return .{ .tile = tile, .advance_x = logical_adv };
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

    fn computeLogicalAdvance(
        self: *const TextSystem,
        font_opt: ?*const ttf.Font,
        gid: u16,
        cp: u21,
        logical_size: f32,
        used_fallback: bool,
    ) f32 {
        _ = self;
        if (!used_fallback) {
            if (font_opt) |f| {
                if (gid != 0 or cp == ' ') {
                    return f.advanceWidth(gid, logical_size);
                }
            }
        }
        return ttf.FallbackFont.advanceWidth(logical_size);
    }

    /// Pure-metric text measurement: computes exact logical `(width, line_height)` directly from
    /// font `advanceWidth` + `kerning` (or `FallbackFont`) with ZERO atlas mutation, ZERO cache
    /// mutation, and ZERO heap allocations. Matches `shapeLine` / `shapeLineScaled`'s `.width` and
    /// `.line_height` for all loaded fonts and fallback codepoints.
    pub fn measureText(self: *const TextSystem, text: []const u8, font_id: FontId, font_size: f32) Size {
        const sz = sanitizeFontSize(font_size);
        const font_opt = self.resolveFont(font_id);
        const sm = if (font_opt) |f|
            f.scaledMetrics(sz)
        else
            ttf.FallbackFont.scaledMetrics(sz);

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
                const space_adv = self.spaceAdvance(font_opt, sz);
                pen_x += space_adv * 4.0;
                prev_gid = null;
                i += blen;
                continue;
            }

            const gid: u16 = if (font_opt) |f| f.glyphIndex(cp) else 0;
            if (font_opt) |f| {
                if (prev_gid) |pg| {
                    pen_x += f.kerning(pg, gid, sz);
                }
            }

            pen_x += self.computeLogicalAdvance(font_opt, gid, cp, sz, false);
            prev_gid = gid;
            i += blen;
        }

        return .{ .width = pen_x, .height = sm.line_height };
    }

    /// Pure-metric measurement across multiple styled runs (0 atlas mutations, 0 heap allocations).
    pub fn measureRuns(self: *const TextSystem, runs: []const TextRun, font_id: FontId, font_size: f32) Size {
        const base = self.lineMetrics(font_id, font_size);
        var total_w: f32 = 0.0;
        var max_h: f32 = base.line_height;
        for (runs) |run| {
            const fid = run.font_id orelse font_id;
            const s = self.measureText(run.text, fid, font_size);
            total_w += s.width;
            max_h = @max(max_h, s.height);
        }
        return .{ .width = total_w, .height = max_h };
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

    /// Paint a single-color line of text into `scene` at `origin` with `scale_factor = 1.0`.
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
        return self.paintLineScaled(scene, origin, mask, text, font_id, font_size, color, 1.0);
    }

    /// Paint a single-color line of text into `scene` at `origin` (top-left of line box)
    /// rasterized for the specified DPI `scale_factor`.
    pub fn paintLineScaled(
        self: *TextSystem,
        scene: *Scene,
        origin: Point,
        mask: ContentMask,
        text: []const u8,
        font_id: FontId,
        font_size: f32,
        color: Rgba,
        scale_factor: f32,
    ) !Size {
        const line = try self.shapeLineScaled(text, font_id, font_size, scale_factor);
        if (!color.isVisible() or mask.bounds.isEmpty()) {
            return .{ .width = line.width, .height = line.line_height };
        }
        const baseline_y = origin.y + line.ascent;
        try emitShapedLineSprites(scene, origin.x, baseline_y, mask, line, color, self.atlas.mono.generation, line.scale_factor);
        return .{ .width = line.width, .height = line.line_height };
    }

    /// Paint multi-color syntax-highlighted text runs on a single baseline at `scale_factor = 1.0`.
    pub fn paintRuns(
        self: *TextSystem,
        scene: *Scene,
        origin: Point,
        mask: ContentMask,
        runs: []const TextRun,
        font_id: FontId,
        font_size: f32,
    ) !Size {
        return self.paintRunsScaled(scene, origin, mask, runs, font_id, font_size, 1.0);
    }

    /// Paint multi-color syntax-highlighted text runs on a single baseline (with optional straight/wavy
    /// underlines) rasterized for the specified DPI `scale_factor`.
    pub fn paintRunsScaled(
        self: *TextSystem,
        scene: *Scene,
        origin: Point,
        mask: ContentMask,
        runs: []const TextRun,
        font_id: FontId,
        font_size: f32,
        scale_factor: f32,
    ) !Size {
        const base = self.lineMetrics(font_id, font_size);
        if (runs.len == 0) {
            return .{ .width = 0, .height = base.line_height };
        }
        const baseline_y = origin.y + base.ascent;
        var pen_x = origin.x;

        for (runs) |run| {
            const rfont = run.font_id orelse font_id;
            const line = try self.shapeLineScaled(run.text, rfont, font_size, scale_factor);
            if (run.color.isVisible() and !mask.bounds.isEmpty()) {
                try emitShapedLineSprites(scene, pen_x, baseline_y, mask, line, run.color, self.atlas.mono.generation, line.scale_factor);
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

    /// Upload dirty monochrome and/or polychrome atlases to a single GPU backend (no-op when clean).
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

    /// Multi-window GPU sync: uploads monochrome/polychrome atlas planes whenever the atlas revision
    /// exceeds the caller window's tracked revision (0 mutations to shared `TextSystem`, no-op when synced).
    pub fn syncAtlasToGpuTracked(
        self: *const TextSystem,
        g: gpu.Gpu,
        synced_mono_rev: *u64,
        synced_poly_rev: *u64,
    ) !void {
        const mono_rev = self.atlas.uploadRevision(.monochrome);
        if (mono_rev != synced_mono_rev.*) {
            if (self.atlas.uploadSnapshot(.monochrome)) |up| {
                try g.uploadAtlas(up);
                synced_mono_rev.* = mono_rev;
            }
        }
        const poly_rev = self.atlas.uploadRevision(.polychrome);
        if (poly_rev != synced_poly_rev.*) {
            if (self.atlas.uploadSnapshot(.polychrome)) |up| {
                try g.uploadAtlas(up);
                synced_poly_rev.* = poly_rev;
            }
        }
    }

    pub fn cacheStats(self: *const TextSystem) CacheStats {
        return .{
            .entries = self.cache_map.count(),
            .capacity = self.slots.len,
            .hits = self.cache_hits,
            .misses = self.cache_misses,
            .evictions = self.cache_evictions,
        };
    }

    fn invalidateCache(self: *TextSystem) void {
        self.cache_map.clearRetainingCapacity();
        for (self.slots[0..self.used_slots]) |*s| {
            s.occupied = false;
            s.in_lru = false;
            s.in_free = false;
            s.lru_prev = LRU_NONE;
            s.lru_next = LRU_NONE;
            s.line.glyphs = &.{};
        }
        self.used_slots = 0;
        self.lru_head = LRU_NONE;
        self.lru_tail = LRU_NONE;
        self.free_head = LRU_NONE;
        self.advances.clearRetainingCapacity();
        self.advances_gen = self.atlas.mono.generation;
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

fn sanitizePhysicalFontSize(size: f32) f32 {
    return std.math.clamp(types.sanitizeFloat(size, 14.0), 4.0, 512.0);
}

fn sizeQuarterPx(size: f32) u16 {
    return @intFromFloat(std.math.clamp(@round(size * 4.0), 16.0, 2048.0));
}

fn sanitizeScaleFactor(scale: f32) f32 {
    if (std.math.isFinite(scale) and scale > 0.0) {
        return std.math.clamp(scale, 0.25, 16.0);
    }
    return 1.0;
}

fn scaleQ64(scale: f32) u16 {
    return @intFromFloat(std.math.clamp(@round(scale * 64.0), 16.0, 1024.0));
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
    const sz = ts.measureText("Fallback works!", .sans, 14.0);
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
        .allow_grow = false,
    });
    defer ts.deinit();

    // NaN & invalid UTF-8 bytes must never crash
    const bad_utf8 = "ok\xFF\xFE\x80end";
    const line = try ts.shapeLine(bad_utf8, .mono, std.math.nan(f32));
    try std.testing.expect(std.math.isFinite(line.width));
    try std.testing.expect(line.width > 0);

    // Hammer tiny fixed 64x64 atlas across frames with beginFrame() -> overflows cleanly without corruption
    var buf: [4]u8 = undefined;
    var saw_advances_cleared = false;
    for (33..126) |ch| {
        const had_overflow = ts.needsRedrawAfterOverflow();
        ts.beginFrame();
        if (had_overflow) {
            try std.testing.expectEqual(@as(usize, 0), ts.advances.count());
            saw_advances_cleared = true;
        }
        buf[0] = @intCast(ch);
        _ = try ts.shapeLine(buf[0..1], .mono, 14.0);
    }
    ts.beginFrame();
    try std.testing.expect(ts.atlas.stats().mono_overflows >= 1);
    try std.testing.expect(saw_advances_cleared);
    // Advances cache stays synced & strictly bounded across resets (never retains all 93+ entries)
    try std.testing.expectEqual(ts.atlas.mono.generation, ts.advances_gen);
    try std.testing.expect(ts.advances.count() < 40);
}

test "TextSystem mid-frame atlas safety: growth & fixed-cap never corrupt earlier Scene sprites" {
    const alloc = std.testing.allocator;
    const mask = ContentMask{ .bounds = Bounds.init(0, 0, 800, 600) };

    // Case 1: default allow_grow=true grows 64x64 in place -> 0 stale sprites, 0 pixel changes, all glyphs present!
    {
        var ts = try TextSystem.initWithAtlasConfig(alloc, .{
            .mono_width = 64,
            .mono_height = 64,
        });
        defer ts.deinit();

        var sc = Scene.init(alloc);
        defer sc.deinit();

        _ = try ts.paintLine(&sc, .{ .x = 0, .y = 0 }, mask, "AB", .mono, 14.0, Rgba.white);
        try std.testing.expectEqual(@as(usize, 2), sc.monochrome_sprites.items.len);
        const t0 = sc.monochrome_sprites.items[0].tile;
        const orig_w = ts.atlas.mono.width;
        const snap_len = @as(usize, t0.width) * @as(usize, t0.height);
        const snap = try alloc.alloc(u8, snap_len);
        defer alloc.free(snap);
        for (0..t0.height) |r| {
            const off = (t0.y + r) * orig_w + t0.x;
            @memcpy(snap[r * t0.width .. (r + 1) * t0.width], ts.atlas.mono.pixels[off .. off + t0.width]);
        }

        // Paint 50 new glyphs in the SAME frame
        _ = try ts.paintLine(&sc, .{ .x = 0, .y = 20 }, mask, "CDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz", .mono, 14.0, Rgba.white);
        try std.testing.expectEqual(t0.generation, ts.atlas.mono.generation);
        try std.testing.expectEqual(@as(usize, 52), sc.monochrome_sprites.items.len);
        const new_w = ts.atlas.mono.width;
        for (0..t0.height) |r| {
            const off = (t0.y + r) * new_w + t0.x;
            try std.testing.expectEqualSlices(u8, snap[r * t0.width .. (r + 1) * t0.width], ts.atlas.mono.pixels[off .. off + t0.width]);
        }
    }

    // Case 2: fixed-cap allow_grow=false -> defers reset to beginFrame(), earlier sprite pixels 100% untouched!
    {
        var ts = try TextSystem.initWithAtlasConfig(alloc, .{
            .mono_width = 64,
            .mono_height = 64,
            .allow_grow = false,
        });
        defer ts.deinit();

        var sc = Scene.init(alloc);
        defer sc.deinit();

        _ = try ts.paintLine(&sc, .{ .x = 0, .y = 0 }, mask, "AB", .mono, 14.0, Rgba.white);
        const t0 = sc.monochrome_sprites.items[0].tile;
        const snap_len = @as(usize, t0.width) * @as(usize, t0.height);
        const snap = try alloc.alloc(u8, snap_len);
        defer alloc.free(snap);
        for (0..t0.height) |r| {
            const off = (t0.y + r) * 64 + t0.x;
            @memcpy(snap[r * t0.width .. (r + 1) * t0.width], ts.atlas.mono.pixels[off .. off + t0.width]);
        }

        _ = try ts.paintLine(&sc, .{ .x = 0, .y = 20 }, mask, "CDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz", .mono, 14.0, Rgba.white);
        try std.testing.expect(ts.needsRedrawAfterOverflow());
        try std.testing.expectEqual(t0.generation, ts.atlas.mono.generation);
        for (sc.monochrome_sprites.items) |sp| {
            try std.testing.expectEqual(ts.atlas.mono.generation, sp.tile.generation);
        }
        for (0..t0.height) |r| {
            const off = (t0.y + r) * 64 + t0.x;
            try std.testing.expectEqualSlices(u8, snap[r * t0.width .. (r + 1) * t0.width], ts.atlas.mono.pixels[off .. off + t0.width]);
        }

        // Next frame: beginFrame() resets cleanly and allows fresh shaping
        ts.beginFrame();
        try std.testing.expect(!ts.needsRedrawAfterOverflow());
        try std.testing.expect(ts.atlas.mono.generation > t0.generation);
        sc.clear();
        _ = try ts.paintLine(&sc, .{ .x = 0, .y = 0 }, mask, "XY", .mono, 14.0, Rgba.white);
        try std.testing.expectEqual(@as(usize, 2), sc.monochrome_sprites.items.len);
    }
}

test "TextSystem O(1) doubly-linked LRU evicts least-recently-used slot accurately" {
    const alloc = std.testing.allocator;
    var ts = try TextSystem.init(alloc);
    defer ts.deinit();

    var label_buf: [32]u8 = undefined;
    // Fill all CACHE_CAPACITY (2048) slots with unique strings "L0000".."L2047"
    for (0..CACHE_CAPACITY) |i| {
        const s = try std.fmt.bufPrint(&label_buf, "L{d:0>4}", .{i});
        _ = try ts.shapeLine(s, .mono, 14.0);
    }
    try std.testing.expectEqual(@as(usize, CACHE_CAPACITY), ts.cacheStats().entries);

    // Touch "L0000" -> moves it to MRU head; "L0001" becomes LRU tail!
    const hits_before_touch = ts.cache_hits;
    _ = try ts.shapeLine("L0000", .mono, 14.0);
    try std.testing.expectEqual(hits_before_touch + 1, ts.cache_hits);

    // Insert one new string -> MUST evict "L0001", keeping "L0000"!
    _ = try ts.shapeLine("L_NEW", .mono, 14.0);
    try std.testing.expectEqual(@as(usize, CACHE_CAPACITY), ts.cacheStats().entries);

    const hits_check = ts.cache_hits;
    const misses_check = ts.cache_misses;
    _ = try ts.shapeLine("L0000", .mono, 14.0);
    try std.testing.expectEqual(hits_check + 1, ts.cache_hits);
    try std.testing.expectEqual(misses_check, ts.cache_misses);

    _ = try ts.shapeLine("L0001", .mono, 14.0);
    try std.testing.expectEqual(misses_check + 1, ts.cache_misses);
}

test "TextSystem loadFontFromMemory invalidates cached monochrome glyph bitmaps" {
    const alloc = std.testing.allocator;
    var ts = try TextSystem.init(alloc);
    defer ts.deinit();

    const readBytes = struct {
        fn f(a: std.mem.Allocator, path: []const u8) !?[]u8 {
            const file = std.Io.Dir.openFileAbsolute(std.testing.io, path, .{}) catch return null;
            defer file.close(std.testing.io);
            const len = file.length(std.testing.io) catch return null;
            if (len == 0 or len > 16 * 1024 * 1024) return null;
            const buf = try a.alloc(u8, @intCast(len));
            errdefer a.free(buf);
            const n = try file.readPositionalAll(std.testing.io, buf, 0);
            return buf[0..n];
        }
    }.f;

    const sans_bytes = (try readBytes(alloc, "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")) orelse return;
    defer alloc.free(sans_bytes);
    const mono_bytes = (try readBytes(alloc, "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf")) orelse return;
    defer alloc.free(mono_bytes);

    try ts.loadFontFromMemory(.sans, sans_bytes);
    const l_sans = try ts.shapeLine("W", .sans, 32.0);
    const sans_tile_w = l_sans.glyphs[0].tile.width;
    const sans_adv = l_sans.glyphs[0].advance_x;

    // Reload .sans slot with DejaVuSansMono -> MUST rasterize fresh Mono bitmap, NOT keep wide Sans bitmap!
    try ts.loadFontFromMemory(.sans, mono_bytes);
    const l_mono = try ts.shapeLine("W", .sans, 32.0);
    const mono_tile_w = l_mono.glyphs[0].tile.width;
    const mono_adv = l_mono.glyphs[0].advance_x;

    try std.testing.expect(mono_tile_w < sans_tile_w);
    try std.testing.expect(mono_adv < sans_adv);
}

test "TextSystem HiDPI physical size clamp (512px) and DPI-consistent fallback advance" {
    const alloc = std.testing.allocator;
    var ts = try TextSystem.init(alloc);
    defer ts.deinit();
    ts.loadDefaultSystemFonts(std.testing.io);

    // Fallback-rendered PUA codepoints must have identical logical width at 1.0x, 1.5x, and 2.0x.
    const pua = "\u{E000}\u{E001}\u{E002}";
    const w_1x = (try ts.shapeLineScaled(pua, .sans, 14.0, 1.0)).width;
    const w_15x = (try ts.shapeLineScaled(pua, .sans, 14.0, 1.5)).width;
    const w_2x = (try ts.shapeLineScaled(pua, .sans, 14.0, 2.0)).width;
    try std.testing.expectApproxEqAbs(w_1x, w_15x, 0.001);
    try std.testing.expectApproxEqAbs(w_1x, w_2x, 0.001);

    // At 2.0x HiDPI, 200px logical text rasterizes at 400px physical (NOT clamped to 256px!).
    if (ts.hasLoadedFont(.sans)) {
        const big = try ts.shapeLineScaled("H", .sans, 200.0, 2.0);
        try std.testing.expect(big.glyphs.len == 1);
        // Cap height at 400px physical is ~292px (old 256px clamp shrunk it to ~187px).
        try std.testing.expect(big.glyphs[0].tile.height > 250);
    }
}

test "TextSystem pure-metric measureText performs 0 atlas mutations, 0 allocs, and matches shapeLineScaled" {
    const samples = [_][]const u8{
        "",
        "Hello zgpui!",
        "AVAWToVaTe", // kerning-sensitive pairs
        "tab\tseparated\tcolumns",
        "ignore\r\nnewlines",
        "café → 100k • zgpui",
        "\u{E000}\u{E001}\u{E002}", // PUA fallback glyphs
        "bad\xFF\xFE\x80utf8",
    };

    // Verify BOTH fallback-only AND system-font-loaded configurations.
    inline for (.{ false, true }) |load_fonts| {
        var fa = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = std.math.maxInt(usize) });
        var ts = try TextSystem.init(fa.allocator());
        defer ts.deinit();
        if (load_fonts) {
            ts.loadDefaultSystemFonts(std.testing.io);
        }

        // Fresh TextSystem has 0 cached glyphs and clean monochrome atlas.
        try std.testing.expectEqual(@as(usize, 0), ts.atlas.stats().mono_glyph_count);
        try std.testing.expect(ts.atlas.pendingUpload(.monochrome) == null);

        // Lock allocator so ANY allocation inside `measureText` would immediately fail or register.
        const allocs_before = fa.alloc_index;
        fa.fail_index = allocs_before;

        var measured: [samples.len]Size = undefined;
        for (samples, 0..) |s, idx| {
            measured[idx] = ts.measureText(s, .sans, 16.0);
        }
        // Also test NaN font size resilience with 0 allocations.
        const nan_sz = ts.measureText("NaN size", .mono, std.math.nan(f32));
        try std.testing.expect(std.math.isFinite(nan_sz.width) and nan_sz.width > 0.0);
        try std.testing.expect(std.math.isFinite(nan_sz.height) and nan_sz.height >= 14.0);

        // Also test measureRuns (0 allocs, 0 atlas mutations)
        const runs = [_]TextRun{
            .{ .text = "pub fn ", .color = Rgba.white, .font_id = .mono_bold },
            .{ .text = "measure", .color = Rgba.white },
            .{ .text = "(x: f32)", .color = Rgba.white, .font_id = .mono },
        };
        const runs_sz = ts.measureRuns(&runs, .sans, 14.0);
        try std.testing.expect(runs_sz.width > 50.0);

        // Assert ZERO heap allocations, ZERO atlas tiles rasterized, ZERO pending upload, ZERO cache entries!
        try std.testing.expectEqual(allocs_before, fa.alloc_index);
        try std.testing.expectEqual(@as(usize, 0), ts.atlas.stats().mono_glyph_count);
        try std.testing.expect(ts.atlas.pendingUpload(.monochrome) == null);
        try std.testing.expectEqual(@as(usize, 0), ts.cacheStats().entries);

        // Unlock allocator and verify `measureText` matches `shapeLineScaled` at 1.0x AND 2.0x within < 1e-4 px!
        fa.fail_index = std.math.maxInt(usize);
        for (samples, 0..) |s, idx| {
            const line_1x = try ts.shapeLineScaled(s, .sans, 16.0, 1.0);
            const line_2x = try ts.shapeLineScaled(s, .sans, 16.0, 2.0);
            try std.testing.expectApproxEqAbs(measured[idx].width, line_1x.width, 1e-4);
            try std.testing.expectApproxEqAbs(measured[idx].width, line_2x.width, 1e-4);
            try std.testing.expectApproxEqAbs(measured[idx].height, line_1x.line_height, 1e-4);
            try std.testing.expectApproxEqAbs(measured[idx].height, line_2x.line_height, 1e-4);
        }

        // Verify paintLineScaled & paintRunsScaled match measureText / measureRuns at 1.0x and 2.0x.
        var sc1 = Scene.init(fa.allocator());
        defer sc1.deinit();
        var sc2 = Scene.init(fa.allocator());
        defer sc2.deinit();
        const mask = ContentMask{ .bounds = Bounds.init(0, 0, 800, 600) };
        const p1 = try ts.paintLineScaled(&sc1, .{ .x = 10, .y = 10 }, mask, "Hello", .sans, 16.0, Rgba.white, 1.0);
        const p2 = try ts.paintLineScaled(&sc2, .{ .x = 10, .y = 10 }, mask, "Hello", .sans, 16.0, Rgba.white, 2.0);
        try std.testing.expectApproxEqAbs(p1.width, p2.width, 1e-4);
        try std.testing.expectEqual(sc1.monochrome_sprites.items.len, sc2.monochrome_sprites.items.len);
        try std.testing.expect(sc2.monochrome_sprites.items[0].tile.height > sc1.monochrome_sprites.items[0].tile.height);

        const pr1 = try ts.paintRunsScaled(&sc1, .{ .x = 10, .y = 40 }, mask, &runs, .sans, 14.0, 1.0);
        const pr2 = try ts.paintRunsScaled(&sc2, .{ .x = 10, .y = 40 }, mask, &runs, .sans, 14.0, 2.0);
        try std.testing.expectApproxEqAbs(runs_sz.width, pr1.width, 1e-4);
        try std.testing.expectApproxEqAbs(runs_sz.width, pr2.width, 1e-4);
    }
}

test "TextSystem stateless multi-DPI cache coexists across 1.0x/1.25x/1.5x/2.0x with 0 evictions and 100% repeat hits" {
    const alloc = std.testing.allocator;
    var ts = try TextSystem.init(alloc);
    defer ts.deinit();
    ts.loadDefaultSystemFonts(std.testing.io);

    const lines = [_][]const u8{
        "zgpui v0.2.0 — Multi-Window HiDPI",
        "pub fn shapeLineScaled(self: *TextSystem) !*const ShapedLine",
        "Window A @ 1.0x | Window B @ 2.0x",
    };
    const scales = [_]f32{ 1.0, 1.25, 1.5, 2.0 };

    // Warmup pass across all scales & lines.
    for (scales) |sc| {
        for (lines) |ln| {
            _ = try ts.shapeLineScaled(ln, .sans, 14.0, sc);
        }
    }
    try std.testing.expectEqual(@as(usize, lines.len * scales.len), ts.cacheStats().entries);
    try std.testing.expectEqual(@as(u64, 0), ts.cacheStats().evictions);

    // Distinct DPI scales produce distinct cached ShapedLines and distinct physical atlas tile sizes.
    const l1 = try ts.shapeLineScaled(lines[0], .sans, 14.0, 1.0);
    const l2 = try ts.shapeLineScaled(lines[0], .sans, 14.0, 2.0);
    try std.testing.expect(l1 != l2);
    try std.testing.expectApproxEqAbs(l1.width, l2.width, 1e-4);
    try std.testing.expect(l2.glyphs[0].tile.height > l1.glyphs[0].tile.height);

    // Alternate 1.0x and 2.0x (and fractional scales) for 20 rounds -> 0 misses, 0 evictions, 100% hits!
    const hits_before = ts.cache_hits;
    const misses_before = ts.cache_misses;
    var expected_hits: u64 = 0;
    for (0..20) |_| {
        for (lines) |ln| {
            _ = try ts.shapeLineScaled(ln, .sans, 14.0, 1.0);
            _ = try ts.shapeLineScaled(ln, .sans, 14.0, 2.0);
            _ = try ts.shapeLineScaled(ln, .sans, 14.0, 1.25);
            _ = try ts.shapeLineScaled(ln, .sans, 14.0, 1.5);
            expected_hits += 4;
        }
    }
    try std.testing.expectEqual(misses_before, ts.cache_misses);
    try std.testing.expectEqual(hits_before + expected_hits, ts.cache_hits);
    try std.testing.expectEqual(@as(u64, 0), ts.cache_evictions);

    // Verify independent multi-window GPU sync via syncAtlasToGpuTracked.
    var gpu_a = gpu.NullGpu.init(800, 600);
    var gpu_b = gpu.NullGpu.init(1600, 1200);
    var a_mono: u64 = 0;
    var a_poly: u64 = 0;
    var b_mono: u64 = 0;
    var b_poly: u64 = 0;

    try ts.syncAtlasToGpuTracked(gpu_a.gpu(), &a_mono, &a_poly);
    try ts.syncAtlasToGpuTracked(gpu_b.gpu(), &b_mono, &b_poly);
    try std.testing.expectEqual(@as(usize, 1), gpu_a.atlas_uploads);
    try std.testing.expectEqual(@as(usize, 1), gpu_b.atlas_uploads);

    // Steady-state repeat -> 0 additional uploads on either GPU.
    try ts.syncAtlasToGpuTracked(gpu_a.gpu(), &a_mono, &a_poly);
    try ts.syncAtlasToGpuTracked(gpu_b.gpu(), &b_mono, &b_poly);
    try std.testing.expectEqual(@as(usize, 1), gpu_a.atlas_uploads);
    try std.testing.expectEqual(@as(usize, 1), gpu_b.atlas_uploads);
}

test "TextSystem populateSlot OOM leaves no dangling slot or leak" {
    var fail_idx: usize = 0;
    while (fail_idx < 12) : (fail_idx += 1) {
        var fa = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = std.math.maxInt(usize) });
        const alloc = fa.allocator();

        var ts = try TextSystem.init(alloc);
        defer ts.deinit();

        _ = try ts.shapeLine("seed", .mono, 14.0);
        fa.fail_index = fa.alloc_index + fail_idx;
        _ = ts.shapeLine("trigger oom mid-shape abcdefghijklmnop", .mono, 14.0) catch {};
        fa.fail_index = std.math.maxInt(usize);

        // Subsequent shaping must still work cleanly with zero dangling slots!
        const ok = try ts.shapeLine("recovered", .mono, 14.0);
        try std.testing.expectEqual(@as(usize, 9), ok.glyphs.len);
        const seed_again = try ts.shapeLine("seed", .mono, 14.0);
        try std.testing.expectEqual(@as(usize, 4), seed_again.glyphs.len);
    }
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
