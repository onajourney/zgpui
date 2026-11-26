const std = @import("std");
const types = @import("types.zig");

pub const Bounds = types.Bounds;
pub const Corners = types.Corners;
pub const Edges = types.Edges;
pub const Point = types.Point;
pub const Rgba = types.Rgba;
pub const Size = types.Size;
pub const AtlasTile = types.AtlasTile;

/// Active scissor clip rect applied to primitives.
pub const ContentMask = struct {
    bounds: Bounds,

    pub fn intersect(self: ContentMask, other: Bounds) ContentMask {
        return .{ .bounds = self.bounds.intersect(other) };
    }
};

/// Primitive 1: SDF rounded rectangle with optional border and solid/vertical-gradient fill.
pub const Quad = struct {
    order: u32 = 0,
    bounds: Bounds,
    content_mask: ContentMask,
    corner_radii: Corners = Corners.zero,
    background: Rgba = Rgba.transparent,
    /// Optional bottom gradient stop; when `has_gradient == false`, `background` is solid.
    background_end: Rgba = Rgba.transparent,
    has_gradient: bool = false,
    border_widths: Edges = Edges.zero,
    border_color: Rgba = Rgba.transparent,
};

/// Primitive 2: Single-pass analytic rounded-box Gaussian shadow.
pub const Shadow = struct {
    order: u32 = 0,
    bounds: Bounds,
    content_mask: ContentMask,
    corner_radii: Corners = Corners.zero,
    blur_radius: f32 = 12,
    color: Rgba = Rgba.fromHexAlpha(0x000000, 0.35),
};

/// Primitive 3: Monochrome glyph sampled from the R8 coverage atlas and tinted by `color`.
pub const MonochromeSprite = struct {
    order: u32 = 0,
    bounds: Bounds,
    content_mask: ContentMask,
    tile: AtlasTile,
    color: Rgba = Rgba.white,
};

/// Primitive 4: Polychrome sprite/icon/emoji sampled from the RGBA8 atlas.
pub const PolychromeSprite = struct {
    order: u32 = 0,
    bounds: Bounds,
    content_mask: ContentMask,
    tile: AtlasTile,
    corner_radii: Corners = Corners.zero,
    opacity: f32 = 1.0,
};

/// Primitive 5: Straight or wavy diagnostic underline.
pub const Underline = struct {
    order: u32 = 0,
    bounds: Bounds,
    content_mask: ContentMask,
    thickness: f32 = 1.5,
    color: Rgba = Rgba.fromHex(0xE06C75),
    wavy: bool = false,
};

/// Primitive 6: Tessellated 2D vector path batch (triangles in window pixel coordinates).
pub const PathVertex = extern struct {
    x: f32,
    y: f32,
};

pub const PathDraw = struct {
    order: u32 = 0,
    bounds: Bounds,
    content_mask: ContentMask,
    color: Rgba,
    vertex_start: u32,
    vertex_count: u32,
};

pub const BatchKind = enum(u8) {
    quads,
    shadows,
    monochrome_sprites,
    polychrome_sprites,
    underlines,
    paths,
};

pub const PrimitiveBatch = struct {
    kind: BatchKind,
    start: u32,
    len: u32,
};

pub const SceneStats = struct {
    quads: usize = 0,
    shadows: usize = 0,
    monochrome_sprites: usize = 0,
    polychrome_sprites: usize = 0,
    underlines: usize = 0,
    paths: usize = 0,
    path_vertices: usize = 0,
    batches: usize = 0,

    pub fn totalPrimitives(self: SceneStats) usize {
        return self.quads + self.shadows + self.monochrome_sprites +
            self.polychrome_sprites + self.underlines + self.paths;
    }
};

/// Flat, arena/reusable-buffer-backed display list of the 6 GPU primitives.
/// Buffers retain capacity across frames so steady-state rendering performs 0 heap allocations.
pub const Scene = struct {
    allocator: std.mem.Allocator,
    next_order: u32 = 0,
    clear_color: Rgba = Rgba.fromHex(0x14171D),

    quads: std.ArrayList(Quad) = .empty,
    shadows: std.ArrayList(Shadow) = .empty,
    monochrome_sprites: std.ArrayList(MonochromeSprite) = .empty,
    polychrome_sprites: std.ArrayList(PolychromeSprite) = .empty,
    underlines: std.ArrayList(Underline) = .empty,
    paths: std.ArrayList(PathDraw) = .empty,
    path_vertices: std.ArrayList(PathVertex) = .empty,

    /// Populated by `finish()` for strict painter-order instanced batching.
    batches: std.ArrayList(PrimitiveBatch) = .empty,

    pub fn init(allocator: std.mem.Allocator) Scene {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Scene) void {
        self.quads.deinit(self.allocator);
        self.shadows.deinit(self.allocator);
        self.monochrome_sprites.deinit(self.allocator);
        self.polychrome_sprites.deinit(self.allocator);
        self.underlines.deinit(self.allocator);
        self.paths.deinit(self.allocator);
        self.path_vertices.deinit(self.allocator);
        self.batches.deinit(self.allocator);
    }

    /// Reset for a new frame while retaining all backing buffers (0 steady-state allocs).
    pub fn clear(self: *Scene) void {
        self.next_order = 0;
        self.quads.clearRetainingCapacity();
        self.shadows.clearRetainingCapacity();
        self.monochrome_sprites.clearRetainingCapacity();
        self.polychrome_sprites.clearRetainingCapacity();
        self.underlines.clearRetainingCapacity();
        self.paths.clearRetainingCapacity();
        self.path_vertices.clearRetainingCapacity();
        self.batches.clearRetainingCapacity();
    }

    fn allocOrder(self: *Scene) u32 {
        const o = self.next_order;
        self.next_order +|= 1;
        return o;
    }

    pub fn insertQuad(self: *Scene, quad: Quad) !void {
        if (quad.bounds.isEmpty() or quad.content_mask.bounds.isEmpty()) return;
        if (!quad.background.isVisible() and !quad.border_color.isVisible()) return;
        var q = quad;
        if (q.order == 0) q.order = self.allocOrder();
        try self.quads.append(self.allocator, q);
    }

    pub fn insertShadow(self: *Scene, shadow: Shadow) !void {
        if (shadow.bounds.isEmpty() or shadow.content_mask.bounds.isEmpty()) return;
        if (!shadow.color.isVisible()) return;
        var s = shadow;
        if (s.order == 0) s.order = self.allocOrder();
        try self.shadows.append(self.allocator, s);
    }

    pub fn insertMonochromeSprite(self: *Scene, sprite: MonochromeSprite) !void {
        if (sprite.bounds.isEmpty() or sprite.content_mask.bounds.isEmpty()) return;
        if (!sprite.color.isVisible() or sprite.tile.width == 0 or sprite.tile.height == 0) return;
        var sp = sprite;
        if (sp.order == 0) sp.order = self.allocOrder();
        try self.monochrome_sprites.append(self.allocator, sp);
    }

    pub fn insertPolychromeSprite(self: *Scene, sprite: PolychromeSprite) !void {
        if (sprite.bounds.isEmpty() or sprite.content_mask.bounds.isEmpty()) return;
        if (sprite.opacity <= 0.0001 or sprite.tile.width == 0 or sprite.tile.height == 0) return;
        var sp = sprite;
        if (sp.order == 0) sp.order = self.allocOrder();
        try self.polychrome_sprites.append(self.allocator, sp);
    }

    pub fn insertUnderline(self: *Scene, underline: Underline) !void {
        if (underline.bounds.isEmpty() or underline.content_mask.bounds.isEmpty()) return;
        if (!underline.color.isVisible()) return;
        var u = underline;
        if (u.order == 0) u.order = self.allocOrder();
        try self.underlines.append(self.allocator, u);
    }

    pub fn insertPath(self: *Scene, bounds: Bounds, mask: ContentMask, color: Rgba, vertices: []const PathVertex) !void {
        if (vertices.len < 3 or (vertices.len % 3) != 0) return;
        if (bounds.isEmpty() or mask.bounds.isEmpty() or !color.isVisible()) return;
        const start: u32 = @intCast(self.path_vertices.items.len);
        try self.path_vertices.appendSlice(self.allocator, vertices);
        try self.paths.append(self.allocator, .{
            .order = self.allocOrder(),
            .bounds = bounds,
            .content_mask = mask,
            .color = color,
            .vertex_start = start,
            .vertex_count = @intCast(vertices.len),
        });
    }

    fn lessByOrder(comptime T: type) fn (void, T, T) bool {
        return struct {
            fn f(_: void, a: T, b: T) bool {
                return a.order < b.order;
            }
        }.f;
    }

    /// Sort all 6 primitive streams by painter `order` and build minimal ordered instanced batches.
    pub fn finish(self: *Scene) !void {
        std.mem.sort(Quad, self.quads.items, {}, lessByOrder(Quad));
        std.mem.sort(Shadow, self.shadows.items, {}, lessByOrder(Shadow));
        std.mem.sort(MonochromeSprite, self.monochrome_sprites.items, {}, lessByOrder(MonochromeSprite));
        std.mem.sort(PolychromeSprite, self.polychrome_sprites.items, {}, lessByOrder(PolychromeSprite));
        std.mem.sort(Underline, self.underlines.items, {}, lessByOrder(Underline));
        std.mem.sort(PathDraw, self.paths.items, {}, lessByOrder(PathDraw));

        self.batches.clearRetainingCapacity();

        var iq: usize = 0;
        var is: usize = 0;
        var im: usize = 0;
        var ip: usize = 0;
        var iu: usize = 0;
        var iv: usize = 0;

        while (true) {
            var best_kind: ?BatchKind = null;
            var best_order: u32 = std.math.maxInt(u32);

            if (is < self.shadows.items.len and self.shadows.items[is].order <= best_order) {
                best_order = self.shadows.items[is].order;
                best_kind = .shadows;
            }
            if (iq < self.quads.items.len and self.quads.items[iq].order < best_order) {
                best_order = self.quads.items[iq].order;
                best_kind = .quads;
            }
            if (ip < self.polychrome_sprites.items.len and self.polychrome_sprites.items[ip].order < best_order) {
                best_order = self.polychrome_sprites.items[ip].order;
                best_kind = .polychrome_sprites;
            }
            if (im < self.monochrome_sprites.items.len and self.monochrome_sprites.items[im].order < best_order) {
                best_order = self.monochrome_sprites.items[im].order;
                best_kind = .monochrome_sprites;
            }
            if (iu < self.underlines.items.len and self.underlines.items[iu].order < best_order) {
                best_order = self.underlines.items[iu].order;
                best_kind = .underlines;
            }
            if (iv < self.paths.items.len and self.paths.items[iv].order < best_order) {
                best_order = self.paths.items[iv].order;
                best_kind = .paths;
            }

            const kind = best_kind orelse break;
            const start_idx: u32 = switch (kind) {
                .shadows => @intCast(is),
                .quads => @intCast(iq),
                .monochrome_sprites => @intCast(im),
                .polychrome_sprites => @intCast(ip),
                .underlines => @intCast(iu),
                .paths => @intCast(iv),
            };
            switch (kind) {
                .shadows => is += 1,
                .quads => iq += 1,
                .monochrome_sprites => im += 1,
                .polychrome_sprites => ip += 1,
                .underlines => iu += 1,
                .paths => iv += 1,
            }

            if (self.batches.items.len > 0 and self.batches.items[self.batches.items.len - 1].kind == kind) {
                self.batches.items[self.batches.items.len - 1].len += 1;
            } else {
                try self.batches.append(self.allocator, .{
                    .kind = kind,
                    .start = start_idx,
                    .len = 1,
                });
            }
        }
    }

    pub fn stats(self: *const Scene) SceneStats {
        return .{
            .quads = self.quads.items.len,
            .shadows = self.shadows.items.len,
            .monochrome_sprites = self.monochrome_sprites.items.len,
            .polychrome_sprites = self.polychrome_sprites.items.len,
            .underlines = self.underlines.items.len,
            .paths = self.paths.items.len,
            .path_vertices = self.path_vertices.items.len,
            .batches = self.batches.items.len,
        };
    }

    /// Deterministic human-readable golden representation for headless tests.
    pub fn dumpGolden(self: *const Scene, allocator: std.mem.Allocator) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(allocator);
        errdefer out.deinit();
        const st = self.stats();
        try out.writer.print(
            "SCENE total={d} batches={d} quads={d} shadows={d} mono={d} poly={d} underlines={d} paths={d}\n",
            .{ st.totalPrimitives(), st.batches, st.quads, st.shadows, st.monochrome_sprites, st.polychrome_sprites, st.underlines, st.paths },
        );
        for (self.batches.items) |b| {
            try out.writer.print("  BATCH {s} start={d} len={d}\n", .{ @tagName(b.kind), b.start, b.len });
        }
        return out.toOwnedSlice();
    }
};

test "scene painter ordering and instanced batch coalescing" {
    var scene = Scene.init(std.testing.allocator);
    defer scene.deinit();

    const mask = ContentMask{ .bounds = Bounds.init(0, 0, 800, 600) };
    try scene.insertShadow(.{ .bounds = Bounds.init(10, 10, 100, 50), .content_mask = mask });
    try scene.insertQuad(.{ .bounds = Bounds.init(10, 10, 100, 50), .content_mask = mask, .background = Rgba.white });
    try scene.insertQuad(.{ .bounds = Bounds.init(20, 20, 40, 20), .content_mask = mask, .background = Rgba.fromHex(0x61AFEF) });
    try scene.insertUnderline(.{ .bounds = Bounds.init(20, 38, 40, 2), .content_mask = mask, .wavy = true });
    try scene.finish();

    const st = scene.stats();
    try std.testing.expectEqual(@as(usize, 4), st.totalPrimitives());
    try std.testing.expectEqual(@as(usize, 3), st.batches); // shadow(1), quads(2), underline(1)
    try std.testing.expectEqual(BatchKind.shadows, scene.batches.items[0].kind);
    try std.testing.expectEqual(BatchKind.quads, scene.batches.items[1].kind);
    try std.testing.expectEqual(@as(u32, 2), scene.batches.items[1].len);
    try std.testing.expectEqual(BatchKind.underlines, scene.batches.items[2].kind);

    const dump = try scene.dumpGolden(std.testing.allocator);
    defer std.testing.allocator.free(dump);
    try std.testing.expect(std.mem.indexOf(u8, dump, "SCENE total=4 batches=3") != null);
}
