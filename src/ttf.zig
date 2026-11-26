const std = @import("std");
const types = @import("types.zig");

pub const Error = error{
    InvalidFont,
    Truncated,
    MissingTable,
    UnsupportedCmap,
    InvalidGlyph,
    CompoundDepthExceeded,
    OutOfMemory,
};

pub const Metrics = struct {
    units_per_em: u16,
    ascent: i16,
    descent: i16,
    line_gap: i16,
    num_glyphs: u16,
};

pub const ScaledMetrics = struct {
    ascent: f32,
    descent: f32,
    line_gap: f32,
    line_height: f32,
    scale: f32,
};

pub const GlyphBitmap = struct {
    width: u16 = 0,
    height: u16 = 0,
    /// Horizontal offset from pen origin to left edge of bitmap (pixels).
    bearing_x: i16 = 0,
    /// Upward offset from baseline to top edge of bitmap (pixels; positive above baseline).
    bearing_y: i16 = 0,
    advance_x: f32 = 0,
    /// R8 coverage bitmap (`width * height` bytes), owned by caller.
    pixels: []u8 = &.{},

    pub fn deinit(self: *GlyphBitmap, allocator: std.mem.Allocator) void {
        if (self.pixels.len > 0) {
            allocator.free(self.pixels);
        }
        self.* = .{};
    }
};

const MAX_TABLES: usize = 512;
const MAX_COMPOUND_DEPTH: u8 = 8;
const MAX_COMPONENT_CALLS: u16 = 128;
const MAX_GLYPH_POINTS: usize = 16384;
const MAX_GLYPH_DIM: i32 = 512;

const TableSlice = struct {
    offset: usize,
    length: usize,
};

const CmapFormat4 = struct {
    subtable: []const u8,
    seg_count: usize,
    end_code_off: usize,
    start_code_off: usize,
    id_delta_off: usize,
    id_range_offset_off: usize,
};

const CmapFormat12 = struct {
    subtable: []const u8,
    num_groups: u32,
};

const Affine = struct {
    a: f32 = 1.0,
    b: f32 = 0.0,
    c: f32 = 0.0,
    d: f32 = 1.0,
    tx: f32 = 0.0,
    ty: f32 = 0.0,

    fn apply(self: Affine, x: f32, y: f32) [2]f32 {
        return .{
            self.a * x + self.c * y + self.tx,
            self.b * x + self.d * y + self.ty,
        };
    }

    fn compose(outer: Affine, inner: Affine) Affine {
        return .{
            .a = outer.a * inner.a + outer.c * inner.b,
            .b = outer.b * inner.a + outer.d * inner.b,
            .c = outer.a * inner.c + outer.c * inner.d,
            .d = outer.b * inner.c + outer.d * inner.d,
            .tx = outer.a * inner.tx + outer.c * inner.ty + outer.tx,
            .ty = outer.b * inner.tx + outer.d * inner.ty + outer.ty,
        };
    }
};

const CurvePoint = struct {
    x: f32,
    y: f32,
    on_curve: bool,
};

const ContourSpan = struct {
    start: usize,
    len: usize,
};

const OutlineBuilder = struct {
    allocator: std.mem.Allocator,
    points: std.ArrayList(CurvePoint) = .empty,
    contours: std.ArrayList(ContourSpan) = .empty,
    component_calls: u16 = 0,

    fn deinit(self: *OutlineBuilder) void {
        self.points.deinit(self.allocator);
        self.contours.deinit(self.allocator);
    }
};

const Edge = struct {
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
};

/// Zero-dependency pure-Zig TrueType (`.ttf`) font handle borrowing `data`.
pub const Font = struct {
    data: []const u8,

    // Core metrics
    units_per_em: u16,
    ascent: i16,
    descent: i16,
    line_gap: i16,
    num_glyphs: u16,
    num_hmetrics: u16,
    index_to_loc_format: i16,

    // Validated table slices
    hmtx: []const u8,
    loca: []const u8,
    glyf: []const u8,

    // Cmap subtables (prefer format 12 for full Unicode, fallback to format 4 for BMP)
    cmap_fmt4: ?CmapFormat4,
    cmap_fmt12: ?CmapFormat12,

    // Optional format-0 horizontal kerning pairs
    kern_pairs: []const u8,
    kern_n_pairs: u16,

    /// Parse and strictly validate a TrueType font buffer. Never panics on hostile bytes.
    pub fn parse(data: []const u8) Error!Font {
        if (data.len < 12) return error.Truncated;

        const sfnt_version = readU32(data, 0);
        // TrueType: 0x00010000 or 'true' (0x74727565). Reject CFF ('OTTO') or garbage.
        if (sfnt_version != 0x00010000 and sfnt_version != 0x74727565) {
            return error.InvalidFont;
        }

        const num_tables = readU16(data, 4);
        if (num_tables == 0 or num_tables > MAX_TABLES) return error.InvalidFont;

        const dir_end: u64 = 12 + @as(u64, num_tables) * 16;
        if (dir_end > data.len) return error.Truncated;

        var head_ts: ?TableSlice = null;
        var maxp_ts: ?TableSlice = null;
        var hhea_ts: ?TableSlice = null;
        var hmtx_ts: ?TableSlice = null;
        var cmap_ts: ?TableSlice = null;
        var loca_ts: ?TableSlice = null;
        var glyf_ts: ?TableSlice = null;
        var kern_ts: ?TableSlice = null;

        for (0..num_tables) |i| {
            const rec_off = 12 + i * 16;
            const tag = data[rec_off .. rec_off + 4];
            const tbl_off: u64 = readU32(data, rec_off + 8);
            const tbl_len: u64 = readU32(data, rec_off + 12);
            if (tbl_off > data.len or tbl_len > data.len - tbl_off) {
                return error.Truncated;
            }
            const ts = TableSlice{
                .offset = @intCast(tbl_off),
                .length = @intCast(tbl_len),
            };
            if (std.mem.eql(u8, tag, "head")) {
                head_ts = ts;
            } else if (std.mem.eql(u8, tag, "maxp")) {
                maxp_ts = ts;
            } else if (std.mem.eql(u8, tag, "hhea")) {
                hhea_ts = ts;
            } else if (std.mem.eql(u8, tag, "hmtx")) {
                hmtx_ts = ts;
            } else if (std.mem.eql(u8, tag, "cmap")) {
                cmap_ts = ts;
            } else if (std.mem.eql(u8, tag, "loca")) {
                loca_ts = ts;
            } else if (std.mem.eql(u8, tag, "glyf")) {
                glyf_ts = ts;
            } else if (std.mem.eql(u8, tag, "kern")) {
                kern_ts = ts;
            }
        }

        const head_s = sliceTable(data, head_ts orelse return error.MissingTable);
        const maxp_s = sliceTable(data, maxp_ts orelse return error.MissingTable);
        const hhea_s = sliceTable(data, hhea_ts orelse return error.MissingTable);
        const hmtx_s = sliceTable(data, hmtx_ts orelse return error.MissingTable);
        const cmap_s = sliceTable(data, cmap_ts orelse return error.MissingTable);
        const loca_s = sliceTable(data, loca_ts orelse return error.MissingTable);
        const glyf_s = sliceTable(data, glyf_ts orelse return error.MissingTable);

        // Validate head
        if (head_s.len < 54) return error.Truncated;
        const magic = readU32(head_s, 12);
        if (magic != 0x5F0F3CF5) return error.InvalidFont;
        const units_per_em = readU16(head_s, 18);
        if (units_per_em < 16 or units_per_em > 16384) return error.InvalidFont;
        const index_to_loc_format = readI16(head_s, 50);
        if (index_to_loc_format != 0 and index_to_loc_format != 1) return error.InvalidFont;

        // Validate maxp
        if (maxp_s.len < 6) return error.Truncated;
        const num_glyphs = readU16(maxp_s, 4);
        if (num_glyphs == 0) return error.InvalidFont;

        // Validate hhea
        if (hhea_s.len < 36) return error.Truncated;
        const ascent = readI16(hhea_s, 4);
        const descent = readI16(hhea_s, 6);
        const line_gap = readI16(hhea_s, 8);
        const num_hmetrics = readU16(hhea_s, 34);
        if (num_hmetrics == 0 or num_hmetrics > num_glyphs) return error.InvalidFont;

        // Validate hmtx size
        const hmtx_needed: u64 = @as(u64, num_hmetrics) * 4 + @as(u64, num_glyphs - num_hmetrics) * 2;
        if (hmtx_needed > hmtx_s.len) return error.Truncated;

        // Validate loca size
        const loca_stride: u64 = if (index_to_loc_format == 0) 2 else 4;
        const loca_needed: u64 = (@as(u64, num_glyphs) + 1) * loca_stride;
        if (loca_needed > loca_s.len) return error.Truncated;

        // Parse cmap (format 4 + format 12)
        const cmaps = try parseCmap(cmap_s);
        if (cmaps.fmt4 == null and cmaps.fmt12 == null) {
            return error.UnsupportedCmap;
        }

        // Parse optional kern format 0
        var kern_pairs: []const u8 = &.{};
        var kern_n_pairs: u16 = 0;
        if (kern_ts) |kts| {
            const kern_s = sliceTable(data, kts);
            const parsed_kern = parseKern(kern_s);
            kern_pairs = parsed_kern.pairs;
            kern_n_pairs = parsed_kern.n_pairs;
        }

        return .{
            .data = data,
            .units_per_em = units_per_em,
            .ascent = ascent,
            .descent = descent,
            .line_gap = line_gap,
            .num_glyphs = num_glyphs,
            .num_hmetrics = num_hmetrics,
            .index_to_loc_format = index_to_loc_format,
            .hmtx = hmtx_s,
            .loca = loca_s,
            .glyf = glyf_s,
            .cmap_fmt4 = cmaps.fmt4,
            .cmap_fmt12 = cmaps.fmt12,
            .kern_pairs = kern_pairs,
            .kern_n_pairs = kern_n_pairs,
        };
    }

    pub fn metrics(self: *const Font) Metrics {
        return .{
            .units_per_em = self.units_per_em,
            .ascent = self.ascent,
            .descent = self.descent,
            .line_gap = self.line_gap,
            .num_glyphs = self.num_glyphs,
        };
    }

    pub fn scaledMetrics(self: *const Font, font_size_px: f32) ScaledMetrics {
        const size = std.math.clamp(types.sanitizeFloat(font_size_px, 14.0), 4.0, 1024.0);
        const scale = size / @as(f32, @floatFromInt(self.units_per_em));
        const asc = @max(1.0, @as(f32, @floatFromInt(self.ascent)) * scale);
        // TrueType descent is normally negative (below baseline); return positive magnitude for layout convenience?
        // Keep standard negative descent sign or positive? Let's keep `descent` as positive downward extent below baseline
        // so `line_height = ascent + descent + line_gap` is unambiguous and always >= ascent!
        const desc_raw = @as(f32, @floatFromInt(self.descent)) * scale;
        const desc = @abs(desc_raw);
        const gap = @max(0.0, @as(f32, @floatFromInt(self.line_gap)) * scale);
        const lh = @max(size, @ceil(asc + desc + gap));
        return .{
            .ascent = asc,
            .descent = desc,
            .line_gap = gap,
            .line_height = lh,
            .scale = scale,
        };
    }

    /// Map Unicode scalar to TrueType glyph ID (`0` = `.notdef` if unmapped).
    pub fn glyphIndex(self: *const Font, codepoint: u21) u16 {
        if (self.cmap_fmt12) |f12| {
            const gid = lookupCmap12(f12, codepoint);
            if (gid < self.num_glyphs) return gid;
            return 0;
        }
        if (self.cmap_fmt4) |f4| {
            if (codepoint <= 0xFFFF) {
                const gid = lookupCmap4(f4, @intCast(codepoint));
                if (gid < self.num_glyphs) return gid;
            }
        }
        return 0;
    }

    /// Horizontal advance width in pixels for `glyph_id` at `font_size_px`.
    pub fn advanceWidth(self: *const Font, glyph_id: u16, font_size_px: f32) f32 {
        const sm = self.scaledMetrics(font_size_px);
        const idx: usize = if (glyph_id < self.num_hmetrics)
            glyph_id
        else
            self.num_hmetrics - 1;
        const adv_units = readU16(self.hmtx, idx * 4);
        return @as(f32, @floatFromInt(adv_units)) * sm.scale;
    }

    /// Kerning adjustment in pixels between `left_glyph` and `right_glyph`.
    pub fn kerning(self: *const Font, left_glyph: u16, right_glyph: u16, font_size_px: f32) f32 {
        if (self.kern_n_pairs == 0) return 0.0;
        const target: u32 = (@as(u32, left_glyph) << 16) | @as(u32, right_glyph);
        var lo: usize = 0;
        var hi: usize = self.kern_n_pairs;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const off = mid * 6;
            const pair = readU32(self.kern_pairs, off);
            if (pair < target) {
                lo = mid + 1;
            } else if (pair > target) {
                hi = mid;
            } else {
                const val = readI16(self.kern_pairs, off + 4);
                const sm = self.scaledMetrics(font_size_px);
                return @as(f32, @floatFromInt(val)) * sm.scale;
            }
        }
        return 0.0;
    }

    /// Rasterize `codepoint` into an R8 antialiased `GlyphBitmap`.
    pub fn rasterizeCodepoint(self: *const Font, allocator: std.mem.Allocator, codepoint: u21, font_size_px: f32) Error!GlyphBitmap {
        return self.rasterizeGlyph(allocator, self.glyphIndex(codepoint), font_size_px);
    }

    /// Rasterize `glyph_id` into an R8 antialiased `GlyphBitmap` using analytic signed-area scanline coverage.
    pub fn rasterizeGlyph(self: *const Font, allocator: std.mem.Allocator, glyph_id: u16, font_size_px: f32) Error!GlyphBitmap {
        if (glyph_id >= self.num_glyphs) return error.InvalidGlyph;
        const sm = self.scaledMetrics(font_size_px);
        const adv = self.advanceWidth(glyph_id, font_size_px);

        var outline = OutlineBuilder{ .allocator = allocator };
        defer outline.deinit();

        try self.extractOutline(glyph_id, Affine{}, 0, &outline);

        if (outline.contours.items.len == 0 or outline.points.items.len == 0) {
            return .{
                .width = 0,
                .height = 0,
                .bearing_x = 0,
                .bearing_y = 0,
                .advance_x = adv,
                .pixels = &.{},
            };
        }

        // Flatten quadratic Bezier contours into screen-space line segments (+Y DOWN, baseline = 0).
        var edges: std.ArrayList(Edge) = .empty;
        defer edges.deinit(allocator);

        var min_x: f32 = std.math.inf(f32);
        var max_x: f32 = -std.math.inf(f32);
        var min_y: f32 = std.math.inf(f32);
        var max_y: f32 = -std.math.inf(f32);

        for (outline.contours.items) |span| {
            const pts = outline.points.items[span.start .. span.start + span.len];
            if (pts.len < 2) continue;
            try flattenContour(allocator, pts, sm.scale, &edges, &min_x, &max_x, &min_y, &max_y);
        }

        if (edges.items.len == 0 or !std.math.isFinite(min_x) or !std.math.isFinite(max_x) or
            !std.math.isFinite(min_y) or !std.math.isFinite(max_y))
        {
            return .{
                .width = 0,
                .height = 0,
                .bearing_x = 0,
                .bearing_y = 0,
                .advance_x = adv,
                .pixels = &.{},
            };
        }

        // Guard against extreme coordinates in hostile/fuzzed fonts before integer conversion.
        if (min_x < -32768.0 or max_x > 32768.0 or min_y < -32768.0 or max_y > 32768.0 or
            (max_x - min_x) > @as(f32, MAX_GLYPH_DIM) or (max_y - min_y) > @as(f32, MAX_GLYPH_DIM))
        {
            return error.InvalidGlyph;
        }

        const ix0: i32 = @intFromFloat(@floor(min_x));
        const ix1: i32 = @intFromFloat(@ceil(max_x));
        const iy0: i32 = @intFromFloat(@floor(min_y));
        const iy1: i32 = @intFromFloat(@ceil(max_y));

        const raw_w = ix1 - ix0;
        const raw_h = iy1 - iy0;
        if (raw_w <= 0 or raw_h <= 0) {
            return .{
                .width = 0,
                .height = 0,
                .bearing_x = 0,
                .bearing_y = 0,
                .advance_x = adv,
                .pixels = &.{},
            };
        }
        if (raw_w > MAX_GLYPH_DIM or raw_h > MAX_GLYPH_DIM) {
            return error.InvalidGlyph;
        }

        const width: usize = @intCast(raw_w);
        const height: usize = @intCast(raw_h);
        const stride = width + 1;

        const accum = try allocator.alloc(f32, stride * height);
        defer allocator.free(accum);
        @memset(accum, 0.0);

        const ox: f32 = @floatFromInt(ix0);
        const oy: f32 = @floatFromInt(iy0);

        for (edges.items) |e| {
            rasterizeEdgeAnalytic(
                accum,
                width,
                height,
                e.x0 - ox,
                e.y0 - oy,
                e.x1 - ox,
                e.y1 - oy,
            );
        }

        const pixels = try allocator.alloc(u8, width * height);
        errdefer allocator.free(pixels);

        for (0..height) |row| {
            var winding: f32 = 0.0;
            const row_acc = accum[row * stride .. row * stride + width];
            const row_pix = pixels[row * width .. row * width + width];
            for (0..width) |col| {
                winding += row_acc[col];
                const cov = @min(1.0, @abs(winding));
                row_pix[col] = @intFromFloat(std.math.clamp(cov * 255.0 + 0.5, 0.0, 255.0));
            }
        }

        const bx_clamped = std.math.clamp(ix0, std.math.minInt(i16), std.math.maxInt(i16));
        const by_clamped = std.math.clamp(-iy0, std.math.minInt(i16), std.math.maxInt(i16));

        return .{
            .width = @intCast(width),
            .height = @intCast(height),
            .bearing_x = @intCast(bx_clamped),
            .bearing_y = @intCast(by_clamped),
            .advance_x = adv,
            .pixels = pixels,
        };
    }

    fn glyphSlice(self: *const Font, glyph_id: u16) Error![]const u8 {
        if (glyph_id >= self.num_glyphs) return error.InvalidGlyph;
        const off0: u64 = if (self.index_to_loc_format == 0)
            @as(u64, readU16(self.loca, @as(usize, glyph_id) * 2)) * 2
        else
            readU32(self.loca, @as(usize, glyph_id) * 4);
        const off1: u64 = if (self.index_to_loc_format == 0)
            @as(u64, readU16(self.loca, (@as(usize, glyph_id) + 1) * 2)) * 2
        else
            readU32(self.loca, (@as(usize, glyph_id) + 1) * 4);

        if (off0 > off1 or off1 > self.glyf.len) return error.InvalidGlyph;
        if (off0 == off1) return &.{};
        return self.glyf[@intCast(off0)..@intCast(off1)];
    }

    fn extractOutline(self: *const Font, glyph_id: u16, xform: Affine, depth: u8, out: *OutlineBuilder) Error!void {
        if (depth > MAX_COMPOUND_DEPTH) return error.CompoundDepthExceeded;
        if (out.component_calls >= MAX_COMPONENT_CALLS) return error.CompoundDepthExceeded;
        out.component_calls += 1;

        const slice = try self.glyphSlice(glyph_id);
        if (slice.len == 0) return;
        if (slice.len < 10) return error.Truncated;

        const num_contours = readI16(slice, 0);
        if (num_contours == 0) return;

        if (num_contours > 0) {
            try extractSimpleGlyph(slice, @intCast(num_contours), xform, out);
        } else {
            try self.extractCompoundGlyph(slice, xform, depth, out);
        }
    }

    fn extractCompoundGlyph(self: *const Font, slice: []const u8, parent_xform: Affine, depth: u8, out: *OutlineBuilder) Error!void {
        const ARG_1_AND_2_ARE_WORDS: u16 = 0x0001;
        const ARGS_ARE_XY_VALUES: u16 = 0x0002;
        const WE_HAVE_A_SCALE: u16 = 0x0008;
        const MORE_COMPONENTS: u16 = 0x0020;
        const WE_HAVE_AN_X_AND_Y_SCALE: u16 = 0x0040;
        const WE_HAVE_A_TWO_BY_TWO: u16 = 0x0080;
        const SCALED_COMPONENT_OFFSET: u16 = 0x0800;

        const parent_base = out.points.items.len;
        var cursor: usize = 10;
        var guard: usize = 0;
        while (guard < MAX_COMPONENT_CALLS) : (guard += 1) {
            if (cursor + 4 > slice.len) return error.Truncated;
            const flags = readU16(slice, cursor);
            const comp_gid = readU16(slice, cursor + 2);
            cursor += 4;

            if (comp_gid >= self.num_glyphs) return error.InvalidGlyph;

            var tx: f32 = 0.0;
            var ty: f32 = 0.0;
            var match_parent_pt: ?usize = null;
            var match_child_pt: ?usize = null;
            if ((flags & ARG_1_AND_2_ARE_WORDS) != 0) {
                if (cursor + 4 > slice.len) return error.Truncated;
                if ((flags & ARGS_ARE_XY_VALUES) != 0) {
                    tx = @floatFromInt(readI16(slice, cursor));
                    ty = @floatFromInt(readI16(slice, cursor + 2));
                } else {
                    match_parent_pt = readU16(slice, cursor);
                    match_child_pt = readU16(slice, cursor + 2);
                }
                cursor += 4;
            } else {
                if (cursor + 2 > slice.len) return error.Truncated;
                if ((flags & ARGS_ARE_XY_VALUES) != 0) {
                    tx = @floatFromInt(@as(i8, @bitCast(slice[cursor])));
                    ty = @floatFromInt(@as(i8, @bitCast(slice[cursor + 1])));
                } else {
                    match_parent_pt = slice[cursor];
                    match_child_pt = slice[cursor + 1];
                }
                cursor += 2;
            }

            var comp_xform = Affine{ .tx = tx, .ty = ty };
            if ((flags & WE_HAVE_A_SCALE) != 0) {
                if (cursor + 2 > slice.len) return error.Truncated;
                const s = f2Dot14ToF32(readI16(slice, cursor));
                cursor += 2;
                comp_xform.a = s;
                comp_xform.d = s;
            } else if ((flags & WE_HAVE_AN_X_AND_Y_SCALE) != 0) {
                if (cursor + 4 > slice.len) return error.Truncated;
                comp_xform.a = f2Dot14ToF32(readI16(slice, cursor));
                comp_xform.d = f2Dot14ToF32(readI16(slice, cursor + 2));
                cursor += 4;
            } else if ((flags & WE_HAVE_A_TWO_BY_TWO) != 0) {
                if (cursor + 8 > slice.len) return error.Truncated;
                comp_xform.a = f2Dot14ToF32(readI16(slice, cursor));
                comp_xform.b = f2Dot14ToF32(readI16(slice, cursor + 2));
                comp_xform.c = f2Dot14ToF32(readI16(slice, cursor + 4));
                comp_xform.d = f2Dot14ToF32(readI16(slice, cursor + 6));
                cursor += 8;
            }

            if ((flags & ARGS_ARE_XY_VALUES) != 0 and (flags & SCALED_COMPONENT_OFFSET) != 0) {
                const stx = comp_xform.a * tx + comp_xform.c * ty;
                const sty = comp_xform.b * tx + comp_xform.d * ty;
                comp_xform.tx = stx;
                comp_xform.ty = sty;
            }

            const child_base = out.points.items.len;
            const combined = Affine.compose(parent_xform, comp_xform);
            try self.extractOutline(comp_gid, combined, depth + 1, out);

            if (match_parent_pt) |p1| {
                if (match_child_pt) |p2| {
                    if (parent_base + p1 < child_base and child_base + p2 < out.points.items.len) {
                        const pp = out.points.items[parent_base + p1];
                        const cp = out.points.items[child_base + p2];
                        const dx = pp.x - cp.x;
                        const dy = pp.y - cp.y;
                        for (out.points.items[child_base..]) |*pt| {
                            pt.x += dx;
                            pt.y += dy;
                        }
                    }
                }
            }

            if ((flags & MORE_COMPONENTS) == 0) break;
        }
    }
};

fn extractSimpleGlyph(slice: []const u8, num_contours: usize, xform: Affine, out: *OutlineBuilder) Error!void {
    const end_pts_bytes: u64 = @as(u64, num_contours) * 2;
    if (10 + end_pts_bytes + 2 > slice.len) return error.Truncated;

    var prev_end: u16 = 0;
    for (0..num_contours) |c| {
        const end_pt = readU16(slice, 10 + c * 2);
        if (c > 0 and end_pt <= prev_end) return error.InvalidGlyph;
        prev_end = end_pt;
    }
    const n_points: usize = @as(usize, prev_end) + 1;
    if (n_points == 0 or out.points.items.len + n_points > MAX_GLYPH_POINTS) {
        return error.InvalidGlyph;
    }

    const instr_len_off: usize = 10 + num_contours * 2;
    const instr_len = readU16(slice, instr_len_off);
    var cursor: usize = instr_len_off + 2 + @as(usize, instr_len);
    if (cursor > slice.len) return error.Truncated;

    const flags = try out.allocator.alloc(u8, n_points);
    defer out.allocator.free(flags);

    var fi: usize = 0;
    while (fi < n_points) {
        if (cursor >= slice.len) return error.Truncated;
        const f = slice[cursor];
        cursor += 1;
        flags[fi] = f;
        fi += 1;
        if ((f & 0x08) != 0) {
            if (cursor >= slice.len) return error.Truncated;
            const repeat: usize = slice[cursor];
            cursor += 1;
            if (fi + repeat > n_points) return error.InvalidGlyph;
            @memset(flags[fi .. fi + repeat], f);
            fi += repeat;
        }
    }

    const xs = try out.allocator.alloc(i32, n_points);
    defer out.allocator.free(xs);
    var x_acc: i32 = 0;
    for (0..n_points) |i| {
        const f = flags[i];
        const short = (f & 0x02) != 0;
        const same_or_pos = (f & 0x10) != 0;
        if (short) {
            if (cursor >= slice.len) return error.Truncated;
            const dx: i32 = slice[cursor];
            cursor += 1;
            x_acc +|= if (same_or_pos) dx else -dx;
        } else if (!same_or_pos) {
            if (cursor + 2 > slice.len) return error.Truncated;
            const dx: i32 = readI16(slice, cursor);
            cursor += 2;
            x_acc +|= dx;
        }
        xs[i] = x_acc;
    }

    const ys = try out.allocator.alloc(i32, n_points);
    defer out.allocator.free(ys);
    var y_acc: i32 = 0;
    for (0..n_points) |i| {
        const f = flags[i];
        const short = (f & 0x04) != 0;
        const same_or_pos = (f & 0x20) != 0;
        if (short) {
            if (cursor >= slice.len) return error.Truncated;
            const dy: i32 = slice[cursor];
            cursor += 1;
            y_acc +|= if (same_or_pos) dy else -dy;
        } else if (!same_or_pos) {
            if (cursor + 2 > slice.len) return error.Truncated;
            const dy: i32 = readI16(slice, cursor);
            cursor += 2;
            y_acc +|= dy;
        }
        ys[i] = y_acc;
    }

    const base_point_idx = out.points.items.len;
    try out.points.ensureUnusedCapacity(out.allocator, n_points);
    for (0..n_points) |i| {
        const p = xform.apply(@floatFromInt(xs[i]), @floatFromInt(ys[i]));
        out.points.appendAssumeCapacity(.{
            .x = p[0],
            .y = p[1],
            .on_curve = (flags[i] & 0x01) != 0,
        });
    }

    var contour_start: usize = 0;
    for (0..num_contours) |c| {
        const end_pt: usize = readU16(slice, 10 + c * 2);
        const contour_len = end_pt - contour_start + 1;
        try out.contours.append(out.allocator, .{
            .start = base_point_idx + contour_start,
            .len = contour_len,
        });
        contour_start = end_pt + 1;
    }
}

fn flattenContour(
    allocator: std.mem.Allocator,
    pts: []const CurvePoint,
    scale: f32,
    edges: *std.ArrayList(Edge),
    min_x: *f32,
    max_x: *f32,
    min_y: *f32,
    max_y: *f32,
) Error!void {
    const n = pts.len;
    if (n < 2) return;

    // Determine starting on-curve point in screen space (+Y DOWN).
    var start_x: f32 = undefined;
    var start_y: f32 = undefined;
    var first_idx: usize = 0;

    if (pts[0].on_curve) {
        start_x = pts[0].x * scale;
        start_y = -pts[0].y * scale;
        first_idx = 1;
    } else if (pts[n - 1].on_curve) {
        start_x = pts[n - 1].x * scale;
        start_y = -pts[n - 1].y * scale;
        first_idx = 0;
    } else {
        start_x = 0.5 * (pts[0].x + pts[n - 1].x) * scale;
        start_y = -0.5 * (pts[0].y + pts[n - 1].y) * scale;
        first_idx = 0;
    }

    var cur_x = start_x;
    var cur_y = start_y;
    var has_ctrl = false;
    var ctrl_x: f32 = 0;
    var ctrl_y: f32 = 0;

    const count = if (pts[0].on_curve) n - 1 else n;
    for (0..count) |step| {
        const p = pts[(first_idx + step) % n];
        const px = p.x * scale;
        const py = -p.y * scale;

        if (p.on_curve) {
            if (has_ctrl) {
                try flattenQuad(allocator, cur_x, cur_y, ctrl_x, ctrl_y, px, py, edges, min_x, max_x, min_y, max_y);
                has_ctrl = false;
            } else {
                try emitEdge(allocator, cur_x, cur_y, px, py, edges, min_x, max_x, min_y, max_y);
            }
            cur_x = px;
            cur_y = py;
        } else {
            if (has_ctrl) {
                const mid_x = 0.5 * (ctrl_x + px);
                const mid_y = 0.5 * (ctrl_y + py);
                try flattenQuad(allocator, cur_x, cur_y, ctrl_x, ctrl_y, mid_x, mid_y, edges, min_x, max_x, min_y, max_y);
                cur_x = mid_x;
                cur_y = mid_y;
            }
            ctrl_x = px;
            ctrl_y = py;
            has_ctrl = true;
        }
    }

    // Close contour back to start
    if (has_ctrl) {
        try flattenQuad(allocator, cur_x, cur_y, ctrl_x, ctrl_y, start_x, start_y, edges, min_x, max_x, min_y, max_y);
    } else if (cur_x != start_x or cur_y != start_y) {
        try emitEdge(allocator, cur_x, cur_y, start_x, start_y, edges, min_x, max_x, min_y, max_y);
    }
}

fn emitEdge(
    allocator: std.mem.Allocator,
    x0: f32,
    y0: f32,
    x1: f32,
    y1: f32,
    edges: *std.ArrayList(Edge),
    min_x: *f32,
    max_x: *f32,
    min_y: *f32,
    max_y: *f32,
) Error!void {
    if (!std.math.isFinite(x0) or !std.math.isFinite(y0) or !std.math.isFinite(x1) or !std.math.isFinite(y1)) {
        return;
    }
    min_x.* = @min(min_x.*, @min(x0, x1));
    max_x.* = @max(max_x.*, @max(x0, x1));
    min_y.* = @min(min_y.*, @min(y0, y1));
    max_y.* = @max(max_y.*, @max(y0, y1));
    if (y0 == y1) return;
    try edges.append(allocator, .{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1 });
}

fn flattenQuad(
    allocator: std.mem.Allocator,
    x0: f32,
    y0: f32,
    cx: f32,
    cy: f32,
    x1: f32,
    y1: f32,
    edges: *std.ArrayList(Edge),
    min_x: *f32,
    max_x: *f32,
    min_y: *f32,
    max_y: *f32,
) Error!void {
    // Curvature deviation estimate: distance from midpoint of chord to control point.
    const dx = 0.5 * (x0 + x1) - cx;
    const dy = 0.5 * (y0 + y1) - cy;
    const dist = @sqrt(dx * dx + dy * dy);
    const steps_f = @ceil(@sqrt(dist / 0.12));
    const steps: usize = if (!std.math.isFinite(steps_f) or steps_f < 1.0)
        1
    else if (steps_f > 32.0)
        32
    else
        @intFromFloat(steps_f);

    var px = x0;
    var py = y0;
    for (1..steps + 1) |i| {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        const mt = 1.0 - t;
        const nx = mt * mt * x0 + 2.0 * mt * t * cx + t * t * x1;
        const ny = mt * mt * y0 + 2.0 * mt * t * cy + t * t * y1;
        try emitEdge(allocator, px, py, nx, ny, edges, min_x, max_x, min_y, max_y);
        px = nx;
        py = ny;
    }
}

/// Exact analytic signed-area scanline coverage accumulator (Raph Levien / stb_truetype v2 method).
fn rasterizeEdgeAnalytic(
    accum: []f32,
    width: usize,
    height: usize,
    in_x0: f32,
    in_y0: f32,
    in_x1: f32,
    in_y1: f32,
) void {
    if (in_y0 == in_y1) return;

    var x0 = in_x0;
    var y0 = in_y0;
    var x1 = in_x1;
    var y1 = in_y1;
    var dir: f32 = 1.0;
    if (y0 > y1) {
        std.mem.swap(f32, &x0, &x1);
        std.mem.swap(f32, &y0, &y1);
        dir = -1.0;
    }

    const h_f: f32 = @floatFromInt(height);
    if (y1 <= 0.0 or y0 >= h_f) return;
    const total_dy = y1 - y0;
    if (total_dy <= 1e-6) return;

    const inv_dy = 1.0 / total_dy;
    const dx_dy = (x1 - x0) * inv_dy;
    if (!std.math.isFinite(dx_dy)) return;

    if (y0 < 0.0) {
        x0 += (0.0 - y0) * dx_dy;
        y0 = 0.0;
    }
    if (y1 > h_f) {
        x1 += (h_f - y1) * dx_dy;
        y1 = h_f;
    }

    const row_start_i: i32 = @intFromFloat(@floor(y0));
    const row_end_i: i32 = @intFromFloat(@ceil(y1));
    const row_start: usize = @min(height, @as(usize, @intCast(@max(0, row_start_i))));
    const row_end: usize = @min(height, @as(usize, @intCast(@max(0, row_end_i))));
    if (row_start >= row_end) return;
    const stride = width + 1;
    const w_f: f32 = @floatFromInt(width);
    const max_col_i: i32 = @as(i32, @intCast(width)) - 1;

    for (row_start..row_end) |row| {
        const rf: f32 = @floatFromInt(row);
        const sy0 = @max(y0, rf);
        const sy1 = @min(y1, rf + 1.0);
        const dy = sy1 - sy0;
        if (dy <= 1e-6) continue;

        const sx0 = x0 + (sy0 - y0) * dx_dy;
        const sx1 = x0 + (sy1 - y0) * dx_dy;
        const row_acc = accum[row * stride .. row * stride + stride];

        // Subdivide across crossed vertical pixel boundaries so every sub-segment lives inside one pixel.
        const xmin = @min(sx0, sx1);
        const xmax = @max(sx0, sx1);

        if (xmax <= 0.0) {
            row_acc[0] += dir * dy;
            continue;
        }
        if (xmin >= w_f) {
            continue;
        }

        const c_start_i: i32 = @intFromFloat(@floor(xmin));
        const c_end_i: i32 = @intFromFloat(@floor(xmax));

        if (c_start_i == c_end_i) {
            accumulateSinglePixel(row_acc, width, c_start_i, sx0, sx1, dy, dir);
        } else {
            const total_dx = xmax - xmin;
            if (total_dx <= 1e-6) {
                accumulateSinglePixel(row_acc, width, c_start_i, sx0, sx1, dy, dir);
            } else {
                // Handle any portion strictly to the left of column 0 in O(1)
                if (xmin < 0.0) {
                    const left_frac = (0.0 - xmin) / total_dx;
                    row_acc[0] += dir * dy * left_frac;
                }
                const loop_start: i32 = @max(0, c_start_i);
                const loop_end: i32 = @min(max_col_i, c_end_i);
                var col_i = loop_start;
                while (col_i <= loop_end) : (col_i += 1) {
                    const cf: f32 = @floatFromInt(col_i);
                    const seg_x0 = @max(xmin, cf);
                    const seg_x1 = @min(xmax, cf + 1.0);
                    const frac = (seg_x1 - seg_x0) / total_dx;
                    if (frac <= 0.0) continue;
                    accumulateSinglePixel(row_acc, width, col_i, seg_x0, seg_x1, dy * frac, dir);
                }
            }
        }
    }
}

inline fn accumulateSinglePixel(
    row_acc: []f32,
    width: usize,
    col_i: i32,
    sx0: f32,
    sx1: f32,
    dy: f32,
    dir: f32,
) void {
    const signed_dy = dir * dy;
    if (col_i < 0) {
        row_acc[0] += signed_dy;
        return;
    }
    const col: usize = @intCast(col_i);
    if (col >= width) return;

    const x_mid = std.math.clamp(0.5 * (sx0 + sx1) - @as(f32, @floatFromInt(col)), 0.0, 1.0);
    const area_in_cell = (1.0 - x_mid) * signed_dy;
    row_acc[col] += area_in_cell;
    row_acc[col + 1] += signed_dy - area_in_cell;
}

const ParsedCmaps = struct {
    fmt4: ?CmapFormat4 = null,
    fmt12: ?CmapFormat12 = null,
};

fn parseCmap(cmap: []const u8) Error!ParsedCmaps {
    if (cmap.len < 4) return error.Truncated;
    const num_subtables = readU16(cmap, 2);
    const records_end: u64 = 4 + @as(u64, num_subtables) * 8;
    if (records_end > cmap.len) return error.Truncated;

    var res: ParsedCmaps = .{};
    var best_fmt4_score: u8 = 0;
    var best_fmt12_score: u8 = 0;

    for (0..num_subtables) |i| {
        const rec_off = 4 + i * 8;
        const platform_id = readU16(cmap, rec_off);
        const encoding_id = readU16(cmap, rec_off + 2);
        const sub_off: u64 = readU32(cmap, rec_off + 4);
        if (sub_off + 2 > cmap.len) continue;
        const sub_off_u: usize = @intCast(sub_off);
        const format = readU16(cmap, sub_off_u);

        if (format == 4) {
            const score: u8 = if (platform_id == 3 and encoding_id == 1)
                3
            else if (platform_id == 0 and encoding_id == 3)
                2
            else
                1;
            if (score > best_fmt4_score) {
                if (validateCmap4(cmap[sub_off_u..])) |f4| {
                    res.fmt4 = f4;
                    best_fmt4_score = score;
                }
            }
        } else if (format == 12) {
            const score: u8 = if (platform_id == 3 and encoding_id == 10)
                3
            else if (platform_id == 0 and encoding_id == 4)
                2
            else
                1;
            if (score > best_fmt12_score) {
                if (validateCmap12(cmap[sub_off_u..])) |f12| {
                    res.fmt12 = f12;
                    best_fmt12_score = score;
                }
            }
        }
    }

    return res;
}

fn validateCmap4(sub: []const u8) ?CmapFormat4 {
    if (sub.len < 16) return null;
    const length: usize = readU16(sub, 2);
    const seg_count_x2 = readU16(sub, 6);
    if (seg_count_x2 < 2 or (seg_count_x2 & 1) != 0) return null;
    const seg_count: usize = seg_count_x2 / 2;
    const needed: u64 = 16 + @as(u64, seg_count) * 8;
    if (needed > sub.len) return null;

    // Large CJK format-4 subtables (>64 KiB) can wrap the u16 `length` field.
    // Match FreeType: validate `length` when subtable fits in 64 KiB, otherwise bound by outer `sub`.
    const effective_len: usize = if (sub.len <= 65535) blk: {
        if (length < 14 or length > sub.len or needed > length) return null;
        break :blk length;
    } else sub.len;

    const end_code_off: usize = 14;
    const start_code_off: usize = end_code_off + seg_count * 2 + 2;
    const id_delta_off: usize = start_code_off + seg_count * 2;
    const id_range_offset_off: usize = id_delta_off + seg_count * 2;

    return .{
        .subtable = sub[0..effective_len],
        .seg_count = seg_count,
        .end_code_off = end_code_off,
        .start_code_off = start_code_off,
        .id_delta_off = id_delta_off,
        .id_range_offset_off = id_range_offset_off,
    };
}

fn validateCmap12(sub: []const u8) ?CmapFormat12 {
    if (sub.len < 16) return null;
    const length: u64 = readU32(sub, 4);
    if (length < 16 or length > sub.len) return null;
    const num_groups = readU32(sub, 12);
    const needed: u64 = 16 + @as(u64, num_groups) * 12;
    if (needed > length) return null;

    return .{
        .subtable = sub[0..@intCast(length)],
        .num_groups = num_groups,
    };
}

fn lookupCmap4(f4: CmapFormat4, cp: u16) u16 {
    var lo: usize = 0;
    var hi: usize = f4.seg_count;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const end_code = readU16(f4.subtable, f4.end_code_off + mid * 2);
        if (end_code < cp) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    if (lo >= f4.seg_count) return 0;

    const end_code = readU16(f4.subtable, f4.end_code_off + lo * 2);
    const start_code = readU16(f4.subtable, f4.start_code_off + lo * 2);
    if (cp < start_code or cp > end_code) return 0;

    const id_delta: i32 = readI16(f4.subtable, f4.id_delta_off + lo * 2);
    const ro_pos = f4.id_range_offset_off + lo * 2;
    const range_off = readU16(f4.subtable, ro_pos);

    if (range_off == 0) {
        return @truncate(@as(u32, cp) +% @as(u32, @bitCast(id_delta)));
    }

    const gid_off: u64 = @as(u64, ro_pos) + @as(u64, range_off) + @as(u64, cp - start_code) * 2;
    if (gid_off + 2 > f4.subtable.len) return 0;
    const raw_gid = readU16(f4.subtable, @intCast(gid_off));
    if (raw_gid == 0) return 0;
    return @truncate(@as(u32, raw_gid) +% @as(u32, @bitCast(id_delta)));
}

fn lookupCmap12(f12: CmapFormat12, cp: u21) u16 {
    const target: u32 = cp;
    var lo: usize = 0;
    var hi: usize = f12.num_groups;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const off = 16 + mid * 12;
        const start_char = readU32(f12.subtable, off);
        const end_char = readU32(f12.subtable, off + 4);
        if (target < start_char) {
            hi = mid;
        } else if (target > end_char) {
            lo = mid + 1;
        } else {
            if (start_char > end_char) return 0;
            const start_gid = readU32(f12.subtable, off + 8);
            const gid: u64 = @as(u64, start_gid) + @as(u64, target - start_char);
            if (gid > std.math.maxInt(u16)) return 0;
            return @intCast(gid);
        }
    }
    return 0;
}

fn parseKern(kern: []const u8) struct { pairs: []const u8, n_pairs: u16 } {
    if (kern.len < 4) return .{ .pairs = &.{}, .n_pairs = 0 };
    const version = readU16(kern, 0);
    if (version != 0) return .{ .pairs = &.{}, .n_pairs = 0 };
    const n_tables = readU16(kern, 2);

    var pos: usize = 4;
    for (0..n_tables) |_| {
        if (pos + 6 > kern.len) break;
        const sub_len: usize = readU16(kern, pos + 2);
        const coverage = readU16(kern, pos + 4);

        const format = coverage >> 8;
        const horizontal = (coverage & 0x0001) != 0;
        const minimum = (coverage & 0x0002) != 0;
        const cross_stream = (coverage & 0x0004) != 0;

        // Check format-0 subtables against remaining `kern` slice rather than u16 `sub_len`,
        // which wraps mod 65536 for fonts with >10,920 kerning pairs.
        if (format == 0 and horizontal and !minimum and !cross_stream and pos + 14 <= kern.len) {
            const n_pairs = readU16(kern, pos + 6);
            const pairs_bytes: u64 = 14 + @as(u64, n_pairs) * 6;
            if (pairs_bytes <= kern.len - pos) {
                return .{
                    .pairs = kern[pos + 14 .. pos + 14 + @as(usize, n_pairs) * 6],
                    .n_pairs = n_pairs,
                };
            }
        }
        if (sub_len < 6 or pos + sub_len > kern.len) break;
        pos += sub_len;
    }
    return .{ .pairs = &.{}, .n_pairs = 0 };
}

inline fn sliceTable(data: []const u8, ts: TableSlice) []const u8 {
    return data[ts.offset .. ts.offset + ts.length];
}

inline fn readU16(buf: []const u8, off: usize) u16 {
    return std.mem.readInt(u16, buf[off..][0..2], .big);
}

inline fn readI16(buf: []const u8, off: usize) i16 {
    return std.mem.readInt(i16, buf[off..][0..2], .big);
}

inline fn readU32(buf: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, buf[off..][0..4], .big);
}

inline fn f2Dot14ToF32(v: i16) f32 {
    return @as(f32, @floatFromInt(v)) / 16384.0;
}

// ============================================================================
// Built-in Crisp 8x14 Bitmap Fallback Font (zero external file dependency)
// ============================================================================

pub const FallbackFont = struct {
    pub const BASE_W: usize = 8;
    pub const BASE_H: usize = 14;
    pub const BASE_ASCENT: f32 = 11.0;

    pub fn scaledMetrics(font_size_px: f32) ScaledMetrics {
        const size = std.math.clamp(types.sanitizeFloat(font_size_px, 14.0), 6.0, 512.0);
        const scale = size / @as(f32, BASE_H);
        const asc = BASE_ASCENT * scale;
        const desc = 3.0 * scale;
        return .{
            .ascent = asc,
            .descent = desc,
            .line_gap = @max(1.0, 2.0 * scale),
            .line_height = @ceil(asc + desc + @max(1.0, 2.0 * scale)),
            .scale = scale,
        };
    }

    pub fn advanceWidth(font_size_px: f32) f32 {
        const size = std.math.clamp(types.sanitizeFloat(font_size_px, 14.0), 6.0, 512.0);
        return @round(size * 0.6);
    }

    pub fn rasterizeCodepoint(allocator: std.mem.Allocator, codepoint: u21, font_size_px: f32) Error!GlyphBitmap {
        const size = std.math.clamp(types.sanitizeFloat(font_size_px, 14.0), 6.0, 512.0);
        const adv = advanceWidth(size);

        if (codepoint == ' ' or codepoint == '\t' or codepoint == '\n' or codepoint == '\r') {
            return .{
                .width = 0,
                .height = 0,
                .bearing_x = 0,
                .bearing_y = 0,
                .advance_x = if (codepoint == '\t') adv * 4.0 else adv,
                .pixels = &.{},
            };
        }

        const glyph_rows = glyphRows8x14(codepoint);
        const out_w: usize = @max(4, @as(usize, @intFromFloat(@round(size * 0.57))));
        const out_h: usize = @max(7, @as(usize, @intFromFloat(@round(size))));
        const pixels = try allocator.alloc(u8, out_w * out_h);

        // Smooth bilinear resample from 8x14 bitmap so scaled sizes stay legible.
        for (0..out_h) |y| {
            const sy = (@as(f32, @floatFromInt(y)) + 0.5) * (@as(f32, BASE_H) / @as(f32, @floatFromInt(out_h))) - 0.5;
            const y0_i: i32 = @intFromFloat(@floor(sy));
            const fy = sy - @as(f32, @floatFromInt(y0_i));
            const y0: usize = @intCast(std.math.clamp(y0_i, 0, @as(i32, BASE_H) - 1));
            const y1: usize = @intCast(std.math.clamp(y0_i + 1, 0, @as(i32, BASE_H) - 1));

            for (0..out_w) |x| {
                const sx = (@as(f32, @floatFromInt(x)) + 0.5) * (@as(f32, BASE_W) / @as(f32, @floatFromInt(out_w))) - 0.5;
                const x0_i: i32 = @intFromFloat(@floor(sx));
                const fx = sx - @as(f32, @floatFromInt(x0_i));
                const x0: usize = @intCast(std.math.clamp(x0_i, 0, @as(i32, BASE_W) - 1));
                const x1: usize = @intCast(std.math.clamp(x0_i + 1, 0, @as(i32, BASE_W) - 1));

                const p00: f32 = if ((glyph_rows[y0] & (@as(u8, 0x80) >> @intCast(x0))) != 0) 1.0 else 0.0;
                const p10: f32 = if ((glyph_rows[y0] & (@as(u8, 0x80) >> @intCast(x1))) != 0) 1.0 else 0.0;
                const p01: f32 = if ((glyph_rows[y1] & (@as(u8, 0x80) >> @intCast(x0))) != 0) 1.0 else 0.0;
                const p11: f32 = if ((glyph_rows[y1] & (@as(u8, 0x80) >> @intCast(x1))) != 0) 1.0 else 0.0;

                const top = p00 * (1.0 - fx) + p10 * fx;
                const bot = p01 * (1.0 - fx) + p11 * fx;
                const val = top * (1.0 - fy) + bot * fy;
                pixels[y * out_w + x] = @intFromFloat(std.math.clamp(val * 255.0 + 0.5, 0.0, 255.0));
            }
        }

        const sm = scaledMetrics(size);
        return .{
            .width = @intCast(out_w),
            .height = @intCast(out_h),
            .bearing_x = 0,
            .bearing_y = @intFromFloat(@round(sm.ascent)),
            .advance_x = adv,
            .pixels = pixels,
        };
    }
};

/// Crisp 8x14 bitmap patterns (MSB = left pixel, rows 0..13, baseline at row 11).
fn glyphRows8x14(cp: u21) [14]u8 {
    // Expand 8x8 crisp VGA-style patterns into 8x14 with proper baseline alignment (ascenders rows 2..10, descenders 5..12).
    const descender = switch (cp) {
        'g', 'j', 'p', 'q', 'y', ',', ';' => true,
        else => false,
    };
    const g8 = glyph8x8(cp);
    var out: [14]u8 = @splat(0);
    const base_row: usize = if (descender) 4 else 2;
    for (0..8) |r| {
        if (base_row + r < 14) {
            out[base_row + r] = g8[r];
        }
    }
    return out;
}

fn glyph8x8(cp: u21) [8]u8 {
    return switch (cp) {
        '!' => .{ 0x18, 0x18, 0x18, 0x18, 0x18, 0x00, 0x18, 0x00 },
        '"' => .{ 0x66, 0x66, 0x24, 0x00, 0x00, 0x00, 0x00, 0x00 },
        '#' => .{ 0x24, 0x7E, 0x24, 0x24, 0x7E, 0x24, 0x00, 0x00 },
        '$' => .{ 0x18, 0x3E, 0x60, 0x3C, 0x06, 0x7C, 0x18, 0x00 },
        '%' => .{ 0x62, 0x64, 0x08, 0x10, 0x26, 0x46, 0x00, 0x00 },
        '&' => .{ 0x38, 0x44, 0x38, 0x4A, 0x44, 0x3A, 0x00, 0x00 },
        '\'' => .{ 0x18, 0x18, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00 },
        '(' => .{ 0x0C, 0x18, 0x30, 0x30, 0x30, 0x18, 0x0C, 0x00 },
        ')' => .{ 0x30, 0x18, 0x0C, 0x0C, 0x0C, 0x18, 0x30, 0x00 },
        '*' => .{ 0x00, 0x66, 0x3C, 0x7E, 0x3C, 0x66, 0x00, 0x00 },
        '+' => .{ 0x00, 0x18, 0x18, 0x7E, 0x18, 0x18, 0x00, 0x00 },
        ',' => .{ 0x00, 0x00, 0x00, 0x00, 0x18, 0x18, 0x30, 0x00 },
        '-' => .{ 0x00, 0x00, 0x00, 0x7E, 0x00, 0x00, 0x00, 0x00 },
        '.' => .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x18, 0x18, 0x00 },
        '/' => .{ 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x00, 0x00 },
        '0' => .{ 0x3C, 0x66, 0x6E, 0x76, 0x66, 0x66, 0x3C, 0x00 },
        '1' => .{ 0x18, 0x38, 0x18, 0x18, 0x18, 0x18, 0x7E, 0x00 },
        '2' => .{ 0x3C, 0x66, 0x06, 0x1C, 0x30, 0x60, 0x7E, 0x00 },
        '3' => .{ 0x3C, 0x66, 0x06, 0x1C, 0x06, 0x66, 0x3C, 0x00 },
        '4' => .{ 0x0C, 0x1C, 0x3C, 0x6C, 0x7E, 0x0C, 0x0C, 0x00 },
        '5' => .{ 0x7E, 0x60, 0x7C, 0x06, 0x06, 0x66, 0x3C, 0x00 },
        '6' => .{ 0x3C, 0x60, 0x7C, 0x66, 0x66, 0x66, 0x3C, 0x00 },
        '7' => .{ 0x7E, 0x06, 0x0C, 0x18, 0x30, 0x30, 0x30, 0x00 },
        '8' => .{ 0x3C, 0x66, 0x66, 0x3C, 0x66, 0x66, 0x3C, 0x00 },
        '9' => .{ 0x3C, 0x66, 0x66, 0x3E, 0x06, 0x0C, 0x38, 0x00 },
        ':' => .{ 0x00, 0x18, 0x18, 0x00, 0x18, 0x18, 0x00, 0x00 },
        ';' => .{ 0x00, 0x18, 0x18, 0x00, 0x18, 0x18, 0x30, 0x00 },
        '<' => .{ 0x0C, 0x18, 0x30, 0x60, 0x30, 0x18, 0x0C, 0x00 },
        '=' => .{ 0x00, 0x00, 0x7E, 0x00, 0x7E, 0x00, 0x00, 0x00 },
        '>' => .{ 0x30, 0x18, 0x0C, 0x06, 0x0C, 0x18, 0x30, 0x00 },
        '?' => .{ 0x3C, 0x66, 0x06, 0x1C, 0x18, 0x00, 0x18, 0x00 },
        '@' => .{ 0x3C, 0x66, 0x6E, 0x6E, 0x60, 0x62, 0x3C, 0x00 },
        'A' => .{ 0x18, 0x3C, 0x66, 0x7E, 0x66, 0x66, 0x66, 0x00 },
        'B' => .{ 0x7C, 0x66, 0x66, 0x7C, 0x66, 0x66, 0x7C, 0x00 },
        'C' => .{ 0x3C, 0x66, 0x60, 0x60, 0x60, 0x66, 0x3C, 0x00 },
        'D' => .{ 0x78, 0x6C, 0x66, 0x66, 0x66, 0x6C, 0x78, 0x00 },
        'E' => .{ 0x7E, 0x60, 0x60, 0x78, 0x60, 0x60, 0x7E, 0x00 },
        'F' => .{ 0x7E, 0x60, 0x60, 0x78, 0x60, 0x60, 0x60, 0x00 },
        'G' => .{ 0x3C, 0x66, 0x60, 0x6E, 0x66, 0x66, 0x3E, 0x00 },
        'H' => .{ 0x66, 0x66, 0x66, 0x7E, 0x66, 0x66, 0x66, 0x00 },
        'I' => .{ 0x3C, 0x18, 0x18, 0x18, 0x18, 0x18, 0x3C, 0x00 },
        'J' => .{ 0x1E, 0x0C, 0x0C, 0x0C, 0x6C, 0x6C, 0x38, 0x00 },
        'K' => .{ 0x66, 0x6C, 0x78, 0x70, 0x78, 0x6C, 0x66, 0x00 },
        'L' => .{ 0x60, 0x60, 0x60, 0x60, 0x60, 0x60, 0x7E, 0x00 },
        'M' => .{ 0x63, 0x77, 0x7F, 0x6B, 0x63, 0x63, 0x63, 0x00 },
        'N' => .{ 0x66, 0x76, 0x7E, 0x7E, 0x6E, 0x66, 0x66, 0x00 },
        'O' => .{ 0x3C, 0x66, 0x66, 0x66, 0x66, 0x66, 0x3C, 0x00 },
        'P' => .{ 0x7C, 0x66, 0x66, 0x7C, 0x60, 0x60, 0x60, 0x00 },
        'Q' => .{ 0x3C, 0x66, 0x66, 0x66, 0x6A, 0x6C, 0x36, 0x00 },
        'R' => .{ 0x7C, 0x66, 0x66, 0x7C, 0x6C, 0x66, 0x66, 0x00 },
        'S' => .{ 0x3C, 0x66, 0x60, 0x3C, 0x06, 0x66, 0x3C, 0x00 },
        'T' => .{ 0x7E, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x00 },
        'U' => .{ 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x3C, 0x00 },
        'V' => .{ 0x66, 0x66, 0x66, 0x66, 0x66, 0x3C, 0x18, 0x00 },
        'W' => .{ 0x63, 0x63, 0x63, 0x6B, 0x7F, 0x77, 0x63, 0x00 },
        'X' => .{ 0x66, 0x66, 0x3C, 0x18, 0x3C, 0x66, 0x66, 0x00 },
        'Y' => .{ 0x66, 0x66, 0x66, 0x3C, 0x18, 0x18, 0x18, 0x00 },
        'Z' => .{ 0x7E, 0x06, 0x0C, 0x18, 0x30, 0x60, 0x7E, 0x00 },
        '[' => .{ 0x3C, 0x30, 0x30, 0x30, 0x30, 0x30, 0x3C, 0x00 },
        '\\' => .{ 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x00, 0x00 },
        ']' => .{ 0x3C, 0x0C, 0x0C, 0x0C, 0x0C, 0x0C, 0x3C, 0x00 },
        '^' => .{ 0x18, 0x3C, 0x66, 0x00, 0x00, 0x00, 0x00, 0x00 },
        '_' => .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x7E, 0x00 },
        '`' => .{ 0x30, 0x18, 0x0C, 0x00, 0x00, 0x00, 0x00, 0x00 },
        'a' => .{ 0x00, 0x00, 0x3C, 0x06, 0x3E, 0x66, 0x3E, 0x00 },
        'b' => .{ 0x60, 0x60, 0x7C, 0x66, 0x66, 0x66, 0x7C, 0x00 },
        'c' => .{ 0x00, 0x00, 0x3C, 0x60, 0x60, 0x60, 0x3C, 0x00 },
        'd' => .{ 0x06, 0x06, 0x3E, 0x66, 0x66, 0x66, 0x3E, 0x00 },
        'e' => .{ 0x00, 0x00, 0x3C, 0x66, 0x7E, 0x60, 0x3C, 0x00 },
        'f' => .{ 0x1C, 0x30, 0x7C, 0x30, 0x30, 0x30, 0x30, 0x00 },
        'g' => .{ 0x00, 0x3E, 0x66, 0x66, 0x3E, 0x06, 0x3C, 0x00 },
        'h' => .{ 0x60, 0x60, 0x7C, 0x66, 0x66, 0x66, 0x66, 0x00 },
        'i' => .{ 0x18, 0x00, 0x38, 0x18, 0x18, 0x18, 0x3C, 0x00 },
        'j' => .{ 0x0C, 0x00, 0x1C, 0x0C, 0x0C, 0x6C, 0x38, 0x00 },
        'k' => .{ 0x60, 0x60, 0x66, 0x6C, 0x78, 0x6C, 0x66, 0x00 },
        'l' => .{ 0x38, 0x18, 0x18, 0x18, 0x18, 0x18, 0x3C, 0x00 },
        'm' => .{ 0x00, 0x00, 0x66, 0x7F, 0x7F, 0x6B, 0x63, 0x00 },
        'n' => .{ 0x00, 0x00, 0x7C, 0x66, 0x66, 0x66, 0x66, 0x00 },
        'o' => .{ 0x00, 0x00, 0x3C, 0x66, 0x66, 0x66, 0x3C, 0x00 },
        'p' => .{ 0x00, 0x7C, 0x66, 0x66, 0x7C, 0x60, 0x60, 0x00 },
        'q' => .{ 0x00, 0x3E, 0x66, 0x66, 0x3E, 0x06, 0x06, 0x00 },
        'r' => .{ 0x00, 0x00, 0x7C, 0x66, 0x60, 0x60, 0x60, 0x00 },
        's' => .{ 0x00, 0x00, 0x3E, 0x60, 0x3C, 0x06, 0x7C, 0x00 },
        't' => .{ 0x30, 0x30, 0x7C, 0x30, 0x30, 0x30, 0x1C, 0x00 },
        'u' => .{ 0x00, 0x00, 0x66, 0x66, 0x66, 0x66, 0x3E, 0x00 },
        'v' => .{ 0x00, 0x00, 0x66, 0x66, 0x66, 0x3C, 0x18, 0x00 },
        'w' => .{ 0x00, 0x00, 0x63, 0x6B, 0x7F, 0x7F, 0x36, 0x00 },
        'x' => .{ 0x00, 0x00, 0x66, 0x3C, 0x18, 0x3C, 0x66, 0x00 },
        'y' => .{ 0x00, 0x66, 0x66, 0x66, 0x3E, 0x06, 0x3C, 0x00 },
        'z' => .{ 0x00, 0x00, 0x7E, 0x0C, 0x18, 0x30, 0x7E, 0x00 },
        '{' => .{ 0x0E, 0x18, 0x18, 0x70, 0x18, 0x18, 0x0E, 0x00 },
        '|' => .{ 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x00 },
        '}' => .{ 0x70, 0x18, 0x18, 0x0E, 0x18, 0x18, 0x70, 0x00 },
        '~' => .{ 0x32, 0x4C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 },
        // Crisp replacement box for unknown glyphs
        else => .{ 0x7E, 0x42, 0x42, 0x42, 0x42, 0x42, 0x7E, 0x00 },
    };
}

// ============================================================================
// Unit Tests
// ============================================================================

fn readTestFont(allocator: std.mem.Allocator, path: []const u8) !?[]u8 {
    const file = std.Io.Dir.openFileAbsolute(std.testing.io, path, .{}) catch return null;
    defer file.close(std.testing.io);
    const len = file.length(std.testing.io) catch return null;
    if (len == 0 or len > 16 * 1024 * 1024) return null;
    const buf = try allocator.alloc(u8, @intCast(len));
    errdefer allocator.free(buf);
    const n = file.readPositionalAll(std.testing.io, buf, 0) catch {
        allocator.free(buf);
        return null;
    };
    return buf[0..n];
}

test "ttf parses real DejaVuSans and DejaVuSansMono and rasterizes crisp antialiased glyphs" {
    const alloc = std.testing.allocator;
    const paths = [_][]const u8{
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
    };

    var tested_any = false;
    for (paths) |path| {
        const bytes = (try readTestFont(alloc, path)) orelse continue;
        defer alloc.free(bytes);
        tested_any = true;

        const font = try Font.parse(bytes);
        const m = font.metrics();
        try std.testing.expect(m.units_per_em >= 256);
        try std.testing.expect(m.num_glyphs > 200);
        try std.testing.expect(m.ascent > 0);

        const sm = font.scaledMetrics(16.0);
        try std.testing.expect(sm.ascent > 8.0 and sm.ascent < 24.0);
        try std.testing.expect(sm.line_height >= 16.0);

        // Verify key ASCII + multi-byte Unicode glyphs rasterize with real antialiased coverage
        const samples = [_]u21{ 'A', 'g', '@', 'W', 'T', 'L', 0x00E9, 0x2192, 0x2022 }; // é, →, •
        for (samples) |cp| {
            const gid = font.glyphIndex(cp);
            try std.testing.expect(gid != 0);
            var bmp = try font.rasterizeGlyph(alloc, gid, 18.0);
            defer bmp.deinit(alloc);
            try std.testing.expect(bmp.width >= 4);
            try std.testing.expect(bmp.height >= 4);
            try std.testing.expect(bmp.advance_x > 2.0);

            var nonzero: usize = 0;
            var partial_aa: usize = 0;
            for (bmp.pixels) |p| {
                if (p > 0) nonzero += 1;
                if (p > 0 and p < 255) partial_aa += 1;
            }
            try std.testing.expect(nonzero > 8);
            // Curved/diagonal glyphs must exhibit true gray antialiasing
            if (cp == 'A' or cp == 'g' or cp == '@' or cp == 'W') {
                try std.testing.expect(partial_aa > 0);
            }
        }

        // Verify orientation (NEVER upside-down): 'T' has far more ink in top 25% than bottom 25%
        {
            var bmp_t = try font.rasterizeCodepoint(alloc, 'T', 24.0);
            defer bmp_t.deinit(alloc);
            const quarter = @max(@as(usize, 1), bmp_t.height / 4);
            var top_sum: u64 = 0;
            var bot_sum: u64 = 0;
            for (0..quarter) |r| {
                for (0..bmp_t.width) |c| {
                    top_sum += bmp_t.pixels[r * bmp_t.width + c];
                }
            }
            for (bmp_t.height - quarter .. bmp_t.height) |r| {
                for (0..bmp_t.width) |c| {
                    bot_sum += bmp_t.pixels[r * bmp_t.width + c];
                }
            }
            try std.testing.expect(top_sum > bot_sum * 2);
        }

        // Verify descender geometry: 'g' extends below baseline (height > bearing_y)
        {
            var bmp_g = try font.rasterizeCodepoint(alloc, 'g', 20.0);
            defer bmp_g.deinit(alloc);
            try std.testing.expect(@as(i32, bmp_g.height) > @as(i32, bmp_g.bearing_y));
        }

        // Space has zero bitmap but positive advance
        {
            var bmp_sp = try font.rasterizeCodepoint(alloc, ' ', 16.0);
            defer bmp_sp.deinit(alloc);
            try std.testing.expectEqual(@as(u16, 0), bmp_sp.width);
            try std.testing.expectEqual(@as(u16, 0), bmp_sp.height);
            try std.testing.expect(bmp_sp.advance_x > 2.0);
        }
    }
    try std.testing.expect(tested_any);
}

test "ttf compound glyph (accented é) rasterizes both base and diacritic" {
    const alloc = std.testing.allocator;
    const bytes = (try readTestFont(alloc, "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")) orelse return;
    defer alloc.free(bytes);

    const font = try Font.parse(bytes);
    var bmp_e = try font.rasterizeCodepoint(alloc, 'e', 20.0);
    defer bmp_e.deinit(alloc);
    var bmp_eacute = try font.rasterizeCodepoint(alloc, 0x00E9, 20.0); // 'é' is compound in DejaVuSans
    defer bmp_eacute.deinit(alloc);
    // 'é' must be taller than plain 'e' because of the accent component
    try std.testing.expect(bmp_eacute.height > bmp_e.height);
    try std.testing.expect(bmp_eacute.bearing_y > bmp_e.bearing_y);
}

test "ttf hostile and truncated buffers return clean errors without panics or leaks" {
    const alloc = std.testing.allocator;
    // Empty & short buffers
    try std.testing.expectError(error.Truncated, Font.parse(&.{}));
    try std.testing.expectError(error.Truncated, Font.parse("short"));
    try std.testing.expectError(error.InvalidFont, Font.parse("NOT_A_TTF_HEADER_123456"));

    // Mutate a real font (or synthetic header) across 64 adversarial fuzz cases
    var prng = std.Random.DefaultPrng.init(0x5EED_CAFE_1234);
    const rng = prng.random();

    const real_opt = try readTestFont(alloc, "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf");
    defer if (real_opt) |b| alloc.free(b);

    var scratch: [4096]u8 = undefined;
    for (0..64) |iter| {
        if (real_opt) |real_bytes| {
            // Take truncated prefix or mutated copy of first 4KB
            const copy_len = @min(scratch.len, real_bytes.len);
            @memcpy(scratch[0..copy_len], real_bytes[0..copy_len]);
            const mut_len = if (iter < 16) iter * 17 else copy_len;
            const buf = scratch[0..@min(mut_len, copy_len)];
            if (buf.len > 12) {
                for (0..8) |_| {
                    const idx = rng.uintLessThan(usize, buf.len);
                    buf[idx] ^= rng.int(u8);
                }
            }
            if (Font.parse(buf)) |f| {
                // Even if header survived mutation, glyph lookup & rasterization must never panic or leak
                var bmp = f.rasterizeCodepoint(alloc, 'A', 16.0) catch continue;
                bmp.deinit(alloc);
            } else |_| {}
        } else {
            rng.bytes(&scratch);
            _ = Font.parse(&scratch) catch {};
        }
    }
}

test "FallbackFont rasterizes printable ASCII cleanly" {
    const alloc = std.testing.allocator;
    var bmp = try FallbackFont.rasterizeCodepoint(alloc, 'A', 14.0);
    defer bmp.deinit(alloc);
    try std.testing.expect(bmp.width >= 6);
    try std.testing.expect(bmp.height >= 12);
    var sum: u64 = 0;
    for (bmp.pixels) |p| sum += p;
    try std.testing.expect(sum > 500);
}

test "ttf non-zero winding preserves interior hole in letter O" {
    const alloc = std.testing.allocator;
    const bytes = (try readTestFont(alloc, "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")) orelse return;
    defer alloc.free(bytes);

    const font = try Font.parse(bytes);
    var bmp_o = try font.rasterizeCodepoint(alloc, 'O', 28.0);
    defer bmp_o.deinit(alloc);
    try std.testing.expect(bmp_o.width >= 12);
    try std.testing.expect(bmp_o.height >= 16);

    // Center of 'O' must be hollow (coverage == 0) while left/right strokes have strong ink
    const mid_y = bmp_o.height / 2;
    const mid_x = bmp_o.width / 2;
    try std.testing.expectEqual(@as(u8, 0), bmp_o.pixels[mid_y * bmp_o.width + mid_x]);

    var left_max: u8 = 0;
    for (0..mid_x) |x| left_max = @max(left_max, bmp_o.pixels[mid_y * bmp_o.width + x]);
    var right_max: u8 = 0;
    for (mid_x..bmp_o.width) |x| right_max = @max(right_max, bmp_o.pixels[mid_y * bmp_o.width + x]);
    try std.testing.expect(left_max >= 200);
    try std.testing.expect(right_max >= 200);
}

test "ttf synthetic font verifies kern format 0 and cyclic compound depth guard" {
    const alloc = std.testing.allocator;
    // Build a tiny valid SFNT with 8 tables: head, maxp, hhea, hmtx, cmap(fmt4), loca(long), glyf(cyclic), kern(fmt0)
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);

    const writeBE16 = struct {
        fn f(a: std.mem.Allocator, list: *std.ArrayList(u8), v: u16) !void {
            var b: [2]u8 = undefined;
            std.mem.writeInt(u16, &b, v, .big);
            try list.appendSlice(a, &b);
        }
    }.f;
    const writeBE32 = struct {
        fn f(a: std.mem.Allocator, list: *std.ArrayList(u8), v: u32) !void {
            var b: [4]u8 = undefined;
            std.mem.writeInt(u32, &b, v, .big);
            try list.appendSlice(a, &b);
        }
    }.f;

    const num_tables: u16 = 8;
    // SFNT header (12 bytes) + 8 directory records (128 bytes) = 140 bytes
    try buf.resize(alloc, 12 + num_tables * 16);
    @memset(buf.items, 0);
    std.mem.writeInt(u32, buf.items[0..4], 0x00010000, .big);
    std.mem.writeInt(u16, buf.items[4..6], num_tables, .big);

    const TableDef = struct { tag: [4]u8, off: u32, len: u32 };
    var defs: [8]TableDef = undefined;

    // 0: head (54 bytes)
    {
        const off: u32 = @intCast(buf.items.len);
        var head: [54]u8 = @splat(0);
        std.mem.writeInt(u32, head[12..16], 0x5F0F3CF5, .big);
        std.mem.writeInt(u16, head[18..20], 1000, .big); // unitsPerEm
        std.mem.writeInt(i16, head[50..52], 1, .big); // long loca
        try buf.appendSlice(alloc, &head);
        defs[0] = .{ .tag = "head".*, .off = off, .len = 54 };
    }
    // 1: maxp (6 bytes, 3 glyphs: 0=.notdef, 1='A', 2='V')
    {
        const off: u32 = @intCast(buf.items.len);
        try writeBE32(alloc, &buf, 0x00010000);
        try writeBE16(alloc, &buf, 3);
        defs[1] = .{ .tag = "maxp".*, .off = off, .len = 6 };
    }
    // 2: hhea (36 bytes)
    {
        const off: u32 = @intCast(buf.items.len);
        var hhea: [36]u8 = @splat(0);
        std.mem.writeInt(i16, hhea[4..6], 800, .big);
        std.mem.writeInt(i16, hhea[6..8], -200, .big);
        std.mem.writeInt(u16, hhea[34..36], 3, .big);
        try buf.appendSlice(alloc, &hhea);
        defs[2] = .{ .tag = "hhea".*, .off = off, .len = 36 };
    }
    // 3: hmtx (3 * 4 = 12 bytes)
    {
        const off: u32 = @intCast(buf.items.len);
        for (0..3) |_| {
            try writeBE16(alloc, &buf, 600);
            try writeBE16(alloc, &buf, 0);
        }
        defs[3] = .{ .tag = "hmtx".*, .off = off, .len = 12 };
    }
    // 4: cmap (format 4 mapping 'A'->1, 'V'->2)
    {
        const off: u32 = @intCast(buf.items.len);
        // header (4) + 1 encoding record (8) = 12, subtable starts at 12
        try writeBE16(alloc, &buf, 0); // version
        try writeBE16(alloc, &buf, 1); // numTables
        try writeBE16(alloc, &buf, 3); // platform Windows
        try writeBE16(alloc, &buf, 1); // encoding BMP
        try writeBE32(alloc, &buf, 12); // subtable offset
        // format 4: 3 segments ('A', 'V', 0xFFFF): len = 14 + 3*2 + 2 + 3*2 + 3*2 + 3*2 = 40
        try writeBE16(alloc, &buf, 4); // format
        try writeBE16(alloc, &buf, 40); // length
        try writeBE16(alloc, &buf, 0); // lang
        try writeBE16(alloc, &buf, 6); // segCountX2 = 3*2
        try writeBE16(alloc, &buf, 4); // searchRange
        try writeBE16(alloc, &buf, 1); // entrySelector
        try writeBE16(alloc, &buf, 2); // rangeShift
        // endCode
        try writeBE16(alloc, &buf, 'A');
        try writeBE16(alloc, &buf, 'V');
        try writeBE16(alloc, &buf, 0xFFFF);
        try writeBE16(alloc, &buf, 0); // reservedPad
        // startCode
        try writeBE16(alloc, &buf, 'A');
        try writeBE16(alloc, &buf, 'V');
        try writeBE16(alloc, &buf, 0xFFFF);
        // idDelta: 'A'(65)+delta=1 => -64, 'V'(86)+delta=2 => -84, 0xFFFF+1=0
        try writeBE16(alloc, &buf, @bitCast(@as(i16, 1 - @as(i16, 'A'))));
        try writeBE16(alloc, &buf, @bitCast(@as(i16, 2 - @as(i16, 'V'))));
        try writeBE16(alloc, &buf, 1);
        // idRangeOffset
        try writeBE16(alloc, &buf, 0);
        try writeBE16(alloc, &buf, 0);
        try writeBE16(alloc, &buf, 0);
        defs[4] = .{ .tag = "cmap".*, .off = off, .len = @as(u32, @intCast(buf.items.len)) - off };
    }
    // 5: glyf (glyph 0 empty; glyph 1 compound referencing glyph 2; glyph 2 compound referencing glyph 1 -> CYCLE!)
    const glyf_off: u32 = @intCast(buf.items.len);
    const comp_len: u32 = 16; // 10 header + 2 flags + 2 gid + 2 args
    {
        // glyph 1 -> refs glyph 2
        try writeBE16(alloc, &buf, @bitCast(@as(i16, -1))); // compound
        try writeBE16(alloc, &buf, 0);
        try writeBE16(alloc, &buf, 0);
        try writeBE16(alloc, &buf, 500);
        try writeBE16(alloc, &buf, 500);
        try writeBE16(alloc, &buf, 0x0002); // ARGS_ARE_XY_VALUES
        try writeBE16(alloc, &buf, 2); // component = glyph 2
        try writeBE16(alloc, &buf, 0); // dx=0, dy=0
        // glyph 2 -> refs glyph 1
        try writeBE16(alloc, &buf, @bitCast(@as(i16, -1)));
        try writeBE16(alloc, &buf, 0);
        try writeBE16(alloc, &buf, 0);
        try writeBE16(alloc, &buf, 500);
        try writeBE16(alloc, &buf, 500);
        try writeBE16(alloc, &buf, 0x0002);
        try writeBE16(alloc, &buf, 1); // component = glyph 1
        try writeBE16(alloc, &buf, 0);
        defs[5] = .{ .tag = "glyf".*, .off = glyf_off, .len = comp_len * 2 };
    }
    // 6: loca (4 u32 offsets: [0, 0, 16, 32])
    {
        const off: u32 = @intCast(buf.items.len);
        try writeBE32(alloc, &buf, 0);
        try writeBE32(alloc, &buf, 0);
        try writeBE32(alloc, &buf, comp_len);
        try writeBE32(alloc, &buf, comp_len * 2);
        defs[6] = .{ .tag = "loca".*, .off = off, .len = 16 };
    }
    // 7: kern (format 0 with 1 pair: (1, 2) -> -100 units)
    {
        const off: u32 = @intCast(buf.items.len);
        try writeBE16(alloc, &buf, 0); // version
        try writeBE16(alloc, &buf, 1); // nTables
        try writeBE16(alloc, &buf, 0); // subtable version
        try writeBE16(alloc, &buf, 20); // subtable length (14 + 6)
        try writeBE16(alloc, &buf, 0x0001); // format 0 + horizontal
        try writeBE16(alloc, &buf, 1); // nPairs
        try writeBE16(alloc, &buf, 6); // searchRange
        try writeBE16(alloc, &buf, 0); // entrySelector
        try writeBE16(alloc, &buf, 0); // rangeShift
        try writeBE16(alloc, &buf, 1); // left = 'A'
        try writeBE16(alloc, &buf, 2); // right = 'V'
        try writeBE16(alloc, &buf, @bitCast(@as(i16, -100))); // kern value
        defs[7] = .{ .tag = "kern".*, .off = off, .len = 24 };
    }

    // Fill table directory
    for (defs, 0..) |d, i| {
        const rec = 12 + i * 16;
        @memcpy(buf.items[rec .. rec + 4], &d.tag);
        std.mem.writeInt(u32, buf.items[rec + 8 ..][0..4], d.off, .big);
        std.mem.writeInt(u32, buf.items[rec + 12 ..][0..4], d.len, .big);
    }

    const font = try Font.parse(buf.items);
    const gid_a = font.glyphIndex('A');
    const gid_v = font.glyphIndex('V');
    try std.testing.expectEqual(@as(u16, 1), gid_a);
    try std.testing.expectEqual(@as(u16, 2), gid_v);
    // Kerning pair ('A', 'V') = -100 / 1000 * 20.0 = -2.0 px
    try std.testing.expectApproxEqAbs(@as(f32, -2.0), font.kerning(gid_a, gid_v, 20.0), 0.001);
    // Cyclic compound glyph 1 <-> 2 MUST return CompoundDepthExceeded cleanly!
    try std.testing.expectError(error.CompoundDepthExceeded, font.rasterizeGlyph(alloc, gid_a, 16.0));
}

test "ttf FallbackFont and Font scaledMetrics support >256px HiDPI sizes cleanly" {
    const alloc = std.testing.allocator;
    const sm_fb = FallbackFont.scaledMetrics(400.0);
    try std.testing.expect(sm_fb.line_height >= 400.0);
    try std.testing.expectApproxEqAbs(@as(f32, 240.0), FallbackFont.advanceWidth(400.0), 0.01);

    var bmp = try FallbackFont.rasterizeCodepoint(alloc, 'H', 300.0);
    defer bmp.deinit(alloc);
    try std.testing.expectEqual(@as(u16, 300), bmp.height);

    const bytes = (try readTestFont(alloc, "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")) orelse return;
    defer alloc.free(bytes);
    const font = try Font.parse(bytes);
    const sm_ttf = font.scaledMetrics(400.0);
    try std.testing.expect(sm_ttf.line_height >= 400.0);
    var bmp_h = try font.rasterizeCodepoint(alloc, 'H', 400.0);
    defer bmp_h.deinit(alloc);
    try std.testing.expect(bmp_h.height > 250);
}
