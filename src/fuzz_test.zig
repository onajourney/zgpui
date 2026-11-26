const std = @import("std");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");
const gpu_mod = @import("gpu.zig");
const entity_mod = @import("entity.zig");
const focus_mod = @import("focus.zig");
const layout_mod = @import("layout.zig");
const ttf_mod = @import("ttf.zig");
const atlas_mod = @import("atlas.zig");
const text_mod = @import("text.zig");
const editor_mod = @import("editor.zig");
const app_mod = @import("app.zig");
const frame_mod = @import("frame.zig");
const element_mod = @import("element.zig");
const window_mod = @import("window.zig");
const test_platform = @import("test_platform.zig");
const soft_gpu_mod = @import("soft_gpu.zig");

/// Allocator wrapper that counts every backing alloc/resize-growth/remap call.
/// Used to verify 0 steady-state backing-heap allocations per frame.
pub const CountingAllocator = struct {
    child: std.mem.Allocator,
    alloc_count: usize = 0,
    resize_grow_count: usize = 0,
    remap_count: usize = 0,
    free_count: usize = 0,
    bytes_allocated: usize = 0,

    pub fn init(child: std.mem.Allocator) CountingAllocator {
        return .{ .child = child };
    }

    pub fn resetCounters(self: *CountingAllocator) void {
        self.alloc_count = 0;
        self.resize_grow_count = 0;
        self.remap_count = 0;
        self.free_count = 0;
        self.bytes_allocated = 0;
    }

    pub fn totalAllocOps(self: *const CountingAllocator) usize {
        return self.alloc_count + self.resize_grow_count + self.remap_count;
    }

    pub fn allocator(self: *CountingAllocator) std.mem.Allocator {
        return .{
            .ptr = self,
            .vtable = &.{
                .alloc = allocImpl,
                .resize = resizeImpl,
                .remap = remapImpl,
                .free = freeImpl,
            },
        };
    }

    fn allocImpl(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const res = self.child.rawAlloc(len, alignment, ret_addr);
        if (res != null) {
            self.alloc_count += 1;
            self.bytes_allocated += len;
        }
        return res;
    }

    fn resizeImpl(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const ok = self.child.rawResize(memory, alignment, new_len, ret_addr);
        if (ok and new_len > memory.len) {
            self.resize_grow_count += 1;
            self.bytes_allocated += (new_len - memory.len);
        }
        return ok;
    }

    fn remapImpl(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const res = self.child.rawRemap(memory, alignment, new_len, ret_addr);
        if (res != null) {
            self.remap_count += 1;
            if (new_len > memory.len) {
                self.bytes_allocated += (new_len - memory.len);
            }
        }
        return res;
    }

    fn freeImpl(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        self.free_count += 1;
        self.child.rawFree(memory, alignment, ret_addr);
    }
};

test "fuzz: CountingAllocator tracks allocations and resets cleanly" {
    var ca = CountingAllocator.init(std.testing.allocator);
    const alloc = ca.allocator();

    var list: std.ArrayList(u64) = .empty;
    defer list.deinit(alloc);

    try list.ensureTotalCapacity(alloc, 64);
    try std.testing.expect(ca.totalAllocOps() >= 1);

    ca.resetCounters();
    for (0..64) |i| {
        try list.append(alloc, i);
    }
    try std.testing.expectEqual(@as(usize, 0), ca.totalAllocOps());
}

test "fuzz: Scene steady-state clear retains capacity with 0 heap allocations" {
    var ca = CountingAllocator.init(std.testing.allocator);
    const alloc = ca.allocator();

    var scene = scene_mod.Scene.init(alloc);
    defer scene.deinit();

    const mask = scene_mod.ContentMask{ .bounds = types.Bounds.init(0, 0, 1280, 800) };

    for (0..32) |i| {
        const x: f32 = @floatFromInt(i * 10);
        try scene.insertQuad(.{
            .bounds = types.Bounds.init(x, 10, 8, 20),
            .content_mask = mask,
            .background = types.Rgba.white,
        });
    }
    try scene.finish();

    ca.resetCounters();
    for (0..50) |_| {
        scene.clear();
        for (0..32) |i| {
            const x: f32 = @floatFromInt(i * 10);
            try scene.insertQuad(.{
                .bounds = types.Bounds.init(x, 10, 8, 20),
                .content_mask = mask,
                .background = types.Rgba.white,
            });
        }
        try scene.finish();
    }
    try std.testing.expectEqual(@as(usize, 0), ca.totalAllocOps());
}

// =============================================================================
// 1. EntityStore & FocusTree Adversarial Tests
// =============================================================================

test "fuzz: EntityStore churn, stale generations, re-entrant observer removal, 0-alloc notify" {
    var ca = CountingAllocator.init(std.testing.allocator);
    const alloc = ca.allocator();

    var store = entity_mod.EntityStore.init(alloc);
    defer store.deinit();

    const Item = struct { v: u64 };
    const Other = struct { v: u64 };

    var prng = std.Random.DefaultPrng.init(0xE171_7701);
    const rand = prng.random();

    var live_ids: std.ArrayList(entity_mod.EntityId(Item)) = .empty;
    defer live_ids.deinit(std.testing.allocator);
    var dead_ids: std.ArrayList(entity_mod.EntityId(Item)) = .empty;
    defer dead_ids.deinit(std.testing.allocator);

    for (0..400) |step| {
        if (live_ids.items.len == 0 or rand.boolean()) {
            const id = try store.create(Item, .{ .v = step });
            try live_ids.append(std.testing.allocator, id);
            const forged: entity_mod.EntityId(Other) = .{ .raw = id.raw };
            try std.testing.expect(!store.isAlive(forged));
            try std.testing.expect(store.get(forged) == null);
        } else {
            const pick = rand.uintLessThan(usize, live_ids.items.len);
            const id = live_ids.swapRemove(pick);
            try std.testing.expect(store.remove(id));
            try std.testing.expect(!store.remove(id));
            try dead_ids.append(std.testing.allocator, id);
        }
        if (dead_ids.items.len > 0) {
            const d = dead_ids.items[rand.uintLessThan(usize, dead_ids.items.len)];
            try std.testing.expect(!store.isAlive(d));
            try std.testing.expect(store.get(d) == null);
        }
    }

    const target = try store.create(Item, .{ .v = 999 });
    const Ctx = struct {
        store: *entity_mod.EntityStore,
        target: entity_mod.EntityId(Item),
        fired: usize = 0,
        remove_target: bool = false,
        fn cb(raw_ctx: ?*anyopaque, _: types.RawEntityId) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.fired += 1;
            if (self.remove_target) {
                _ = self.store.remove(self.target);
            }
        }
    };
    var ctx = Ctx{ .store = &store, .target = target, .remove_target = false };
    _ = try store.observeEntity(target, &ctx, Ctx.cb);

    ca.resetCounters();
    for (0..50) |_| {
        store.notifyEntity(target);
    }
    try std.testing.expectEqual(@as(usize, 0), ca.totalAllocOps());
    try std.testing.expectEqual(@as(usize, 50), ctx.fired);

    ctx.remove_target = true;
    store.notifyEntity(target);
    try std.testing.expect(!store.isAlive(target));
    try std.testing.expectEqual(@as(usize, 51), ctx.fired);
}

test "fuzz: FocusTree cycles, destroyFocused ancestor, 0-alloc tab & keymap resolve" {
    var ca = CountingAllocator.init(std.testing.allocator);
    const alloc = ca.allocator();

    var tree = focus_mod.FocusTree.init(alloc);
    defer tree.deinit();
    var km = focus_mod.Keymap.init(alloc);
    defer km.deinit();

    const root = try tree.createHandleWithOptions(.{ .context = "Root", .tab_stop = false });
    const mid = try tree.createHandleWithOptions(.{ .parent = root, .context = "Mid", .tab_index = 2 });
    const leaf = try tree.createHandleWithOptions(.{ .parent = mid, .context = "Leaf", .tab_index = 1 });

    try std.testing.expect(!tree.setParent(root, leaf));
    try std.testing.expect(!tree.setParent(root, mid));
    try std.testing.expect(!tree.setParent(mid, leaf));

    const act_root = focus_mod.ActionId.fromName("root.act");
    const act_leaf = focus_mod.ActionId.fromName("leaf.act");
    const ks = types.Keystroke{ .key = .char, .codepoint = 'k', .modifiers = .{ .ctrl = true } };
    try km.bind("Root", ks, act_root);
    try km.bind("Leaf", ks, act_leaf);

    _ = tree.focus(leaf);
    ca.resetCounters();
    for (0..100) |_| {
        try std.testing.expectEqual(@as(?focus_mod.ActionId, act_leaf), km.resolve(&tree, ks));
        _ = tree.focusNext();
        _ = tree.focusPrev();
    }
    try std.testing.expectEqual(@as(usize, 0), ca.totalAllocOps());

    _ = tree.focus(leaf);
    tree.destroyHandle(mid);
    try std.testing.expectEqual(root, tree.focusedId());
    try std.testing.expectEqual(types.FocusId.none, tree.getParent(leaf));
}

// =============================================================================
// 2. Flexbox Torture & Randomized Invariant Fuzzer
// =============================================================================

fn hostileMeasureFn(_: ?*anyopaque, _: ?f32, _: ?f32, _: ?f32, _: ?f32) types.Size {
    return .{ .width = std.math.nan(f32), .height = std.math.inf(f32) };
}

test "fuzz: Flexbox torture (NaN, +/-inf, negative, 1e30, zero-size, 250-level deep tree)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const nan = std.math.nan(f32);
    const pos_inf = std.math.inf(f32);
    const neg_inf = -std.math.inf(f32);

    {
        var tree = layout_mod.LayoutTree.init(arena.allocator());
        const root = try tree.addContainer(.{
            .flex_direction = .row,
            .width = .{ .px = 0 },
            .height = .{ .px = 0 },
            .padding = .{ .top = nan, .right = pos_inf, .bottom = neg_inf, .left = -999 },
            .margin = .{ .top = pos_inf, .right = nan, .bottom = neg_inf, .left = -1e30 },
            .border_widths = .{ .top = -5, .right = 1e30, .bottom = nan, .left = pos_inf },
            .gap = neg_inf,
        });
        const c1 = try tree.addNode(.{
            .width = .{ .px = 1e30 },
            .height = .{ .percent = nan },
            .min_width = .{ .px = -50 },
            .max_width = .{ .px = -10 },
            .flex_grow = pos_inf,
            .flex_shrink = nan,
            .flex_basis = .{ .px = neg_inf },
        }, .{ .callback = .{ .func = hostileMeasureFn } });
        const c2 = try tree.addLeaf(.{
            .position = .absolute,
            .inset_left = nan,
            .inset_right = pos_inf,
            .inset_top = neg_inf,
            .inset_bottom = 1e30,
        }, .{ .width = -100, .height = 1e30 });
        try tree.appendChild(root, c1);
        try tree.appendChild(root, c2);

        tree.compute(root, .{ .width = nan, .height = neg_inf });
        tree.compute(root, .{ .width = 0, .height = 0 });
        tree.compute(root, .{ .width = 1e30, .height = pos_inf });

        for (0..tree.nodeCount()) |idx| {
            const b = tree.bounds(@enumFromInt(@as(u32, @intCast(idx))));
            try std.testing.expect(std.math.isFinite(b.origin.x));
            try std.testing.expect(std.math.isFinite(b.origin.y));
            try std.testing.expect(std.math.isFinite(b.size.width) and b.size.width >= 0);
            try std.testing.expect(std.math.isFinite(b.size.height) and b.size.height >= 0);
        }
    }

    for ([_]usize{ 250, 600 }) |depth_count| {
        _ = arena.reset(.retain_capacity);
        var tree = layout_mod.LayoutTree.init(arena.allocator());
        const root = try tree.addContainer(.{
            .flex_direction = .column,
            .width = .{ .px = 1280 },
            .height = .{ .px = 800 },
        });
        var parent = root;
        for (0..depth_count) |i| {
            const child = try tree.addContainer(.{
                .flex_direction = if (i % 2 == 0) .row else .column,
                .flex_grow = 1.0,
                .padding = types.Edges.all(1.0),
            });
            try tree.appendChild(parent, child);
            parent = child;
        }
        tree.compute(root, .{ .width = 1280, .height = 800 });

        for (0..tree.nodeCount()) |idx| {
            const b = tree.bounds(@enumFromInt(@as(u32, @intCast(idx))));
            try std.testing.expect(std.math.isFinite(b.origin.x));
            try std.testing.expect(std.math.isFinite(b.origin.y));
            try std.testing.expect(std.math.isFinite(b.size.width) and b.size.width >= 0);
            try std.testing.expect(std.math.isFinite(b.size.height) and b.size.height >= 0);
        }
    }
}

test "fuzz: Flexbox CSS 9.7 pre-freeze violation when flex_base exceeds max_width under positive free space" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var tree = layout_mod.LayoutTree.init(arena.allocator());
    const root = try tree.addContainer(.{
        .flex_direction = .row,
        .width = .{ .px = 100 },
        .height = .{ .px = 40 },
    });
    const a = try tree.addLeaf(.{
        .width = .{ .px = 200 },
        .max_width = .{ .px = 50 },
        .flex_grow = 1,
        .flex_shrink = 1,
    }, types.Size.zero);
    const b = try tree.addLeaf(.{
        .width = .{ .px = 10 },
        .flex_grow = 1,
        .flex_shrink = 1,
    }, types.Size.zero);
    try tree.appendChild(root, a);
    try tree.appendChild(root, b);

    tree.compute(root, .{ .width = 100, .height = 40 });
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), tree.bounds(a).size.width, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), tree.bounds(b).size.width, 0.05);
}

test "fuzz: Flexbox 500 seeded random trees finite non-negative bounds and containment" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var prng = std.Random.DefaultPrng.init(0xF1E8_B007);
    const rand = prng.random();

    const dirs = [_]types.FlexDirection{ .row, .column };
    const justifies = [_]types.JustifyContent{ .flex_start, .center, .flex_end, .space_between, .space_around };
    const aligns = [_]types.AlignItems{ .stretch, .flex_start, .center, .flex_end };

    for (0..500) |seed_i| {
        _ = arena.reset(.retain_capacity);
        var tree = layout_mod.LayoutTree.init(arena.allocator());

        const rw: f32 = 200.0 + rand.float(f32) * 1000.0;
        const rh: f32 = 150.0 + rand.float(f32) * 700.0;
        const pad = rand.float(f32) * 12.0;

        const root = try tree.addContainer(.{
            .flex_direction = dirs[rand.uintLessThan(usize, dirs.len)],
            .justify_content = justifies[rand.uintLessThan(usize, justifies.len)],
            .align_items = aligns[rand.uintLessThan(usize, aligns.len)],
            .width = .{ .px = rw },
            .height = .{ .px = rh },
            .padding = types.Edges.all(pad),
            .gap = rand.float(f32) * 8.0,
        });

        const check_containment = (seed_i < 250);
        const node_count = 4 + rand.uintLessThan(usize, 24);
        var parents: [32]layout_mod.NodeId = undefined;
        parents[0] = root;
        var parent_len: usize = 1;

        for (0..node_count) |_| {
            const p_idx = rand.uintLessThan(usize, parent_len);
            const p_id = parents[p_idx];

            const style: layout_mod.Style = if (check_containment) .{
                .flex_direction = dirs[rand.uintLessThan(usize, dirs.len)],
                .justify_content = justifies[rand.uintLessThan(usize, justifies.len)],
                .align_items = aligns[rand.uintLessThan(usize, aligns.len)],
                .flex_grow = if (rand.boolean()) 1.0 + rand.float(f32) * 3.0 else 0.0,
                .flex_shrink = 1.0,
                .width = if (rand.uintLessThan(u8, 3) == 0) .{ .px = rand.float(f32) * 60.0 } else .auto,
                .height = if (rand.uintLessThan(u8, 3) == 0) .{ .px = rand.float(f32) * 40.0 } else .auto,
                .padding = types.Edges.all(rand.float(f32) * 2.0),
                .gap = 0,
            } else .{
                .display = if (rand.uintLessThan(u8, 10) == 0) .none else .flex,
                .position = if (rand.uintLessThan(u8, 6) == 0) .absolute else .relative,
                .flex_direction = dirs[rand.uintLessThan(usize, dirs.len)],
                .justify_content = justifies[rand.uintLessThan(usize, justifies.len)],
                .align_items = aligns[rand.uintLessThan(usize, aligns.len)],
                .flex_grow = if (rand.boolean()) rand.float(f32) * 5.0 else -1.0,
                .flex_shrink = rand.float(f32) * 3.0,
                .width = switch (rand.uintLessThan(u8, 4)) {
                    0 => .auto,
                    1 => .{ .px = rand.float(f32) * 400.0 - 50.0 },
                    2 => .{ .percent = rand.float(f32) * 120.0 - 10.0 },
                    else => .{ .px = 1e12 },
                },
                .height = switch (rand.uintLessThan(u8, 4)) {
                    0 => .auto,
                    1 => .{ .px = rand.float(f32) * 300.0 - 50.0 },
                    2 => .{ .percent = rand.float(f32) * 120.0 - 10.0 },
                    else => .{ .px = std.math.nan(f32) },
                },
                .min_width = if (rand.uintLessThan(u8, 4) == 0) .{ .px = rand.float(f32) * 80.0 } else .auto,
                .max_width = if (rand.uintLessThan(u8, 4) == 0) .{ .px = rand.float(f32) * 160.0 } else .auto,
                .padding = types.Edges.all(rand.float(f32) * 10.0 - 2.0),
                .margin = types.Edges.all(rand.float(f32) * 12.0 - 4.0),
                .gap = rand.float(f32) * 10.0 - 2.0,
                .inset_left = if (rand.boolean()) rand.float(f32) * 40.0 else null,
                .inset_top = if (rand.boolean()) rand.float(f32) * 40.0 else null,
            };

            const child = if (rand.boolean())
                try tree.addContainer(style)
            else
                try tree.addLeaf(style, .{
                    .width = rand.float(f32) * 30.0,
                    .height = rand.float(f32) * 20.0,
                });
            try tree.appendChild(p_id, child);
            if (parent_len < parents.len and rand.uintLessThan(u8, 3) == 0) {
                parents[parent_len] = child;
                parent_len += 1;
            }
        }

        tree.compute(root, .{ .width = rw, .height = rh });

        const rb = tree.bounds(root);
        try std.testing.expectApproxEqAbs(rw, rb.size.width, 0.5);
        try std.testing.expectApproxEqAbs(rh, rb.size.height, 0.5);

        for (0..tree.nodeCount()) |idx| {
            const nid: layout_mod.NodeId = @enumFromInt(@as(u32, @intCast(idx)));
            const b = tree.bounds(nid);
            try std.testing.expect(std.math.isFinite(b.origin.x));
            try std.testing.expect(std.math.isFinite(b.origin.y));
            try std.testing.expect(std.math.isFinite(b.size.width) and b.size.width >= 0);
            try std.testing.expect(std.math.isFinite(b.size.height) and b.size.height >= 0);

            if (check_containment and idx > 0) {
                try std.testing.expect(b.origin.x >= rb.left() - 0.5);
                try std.testing.expect(b.origin.y >= rb.top() - 0.5);
            }
        }
    }
}

// =============================================================================
// 3. TTF Parser Hostile-Bytes Fuzzer (250+ seeded cases + crafted exploits)
// =============================================================================

fn writeBeU16(buf: []u8, off: usize, v: u16) void {
    std.mem.writeInt(u16, buf[off..][0..2], v, .big);
}
fn writeBeI16(buf: []u8, off: usize, v: i16) void {
    std.mem.writeInt(i16, buf[off..][0..2], v, .big);
}
fn writeBeU32(buf: []u8, off: usize, v: u32) void {
    std.mem.writeInt(u32, buf[off..][0..4], v, .big);
}

/// Build a minimal valid synthetic TrueType font with custom `glyf` and `loca` payloads
/// so we can craft exact adversarial glyph exploits (cycles, scale blowups, bad cmap).
fn buildSyntheticTtf(
    allocator: std.mem.Allocator,
    units_per_em: u16,
    num_glyphs: u16,
    loca_offsets: []const u32,
    glyf_bytes: []const u8,
) ![]u8 {
    // 7 required tables: cmap, glyf, head, hhea, hmtx, loca, maxp
    const num_tables: usize = 7;
    const dir_size: usize = 12 + num_tables * 16;

    // Minimal valid cmap format 4 mapping U+0041 ('A') -> glyph 1 (and U+FFFF terminator)
    var cmap_buf: [48]u8 = @splat(0);
    writeBeU16(&cmap_buf, 0, 0); // version
    writeBeU16(&cmap_buf, 2, 1); // numTables
    writeBeU16(&cmap_buf, 4, 3); // platform 3
    writeBeU16(&cmap_buf, 6, 1); // encoding 1
    writeBeU32(&cmap_buf, 8, 12); // subtable offset
    // Format 4 at offset 12 (length 32)
    writeBeU16(&cmap_buf, 12, 4); // format
    writeBeU16(&cmap_buf, 14, 32); // length
    writeBeU16(&cmap_buf, 18, 4); // segCountX2 = 4 (2 segments)
    // endCode at 12+14 = 26
    writeBeU16(&cmap_buf, 26, 'A');
    writeBeU16(&cmap_buf, 28, 0xFFFF);
    // reservedPad at 30 = 0
    // startCode at 32
    writeBeU16(&cmap_buf, 32, 'A');
    writeBeU16(&cmap_buf, 34, 0xFFFF);
    // idDelta at 36: 'A' (65) + (-64) = 1
    writeBeI16(&cmap_buf, 36, -64);
    writeBeI16(&cmap_buf, 38, 1);
    // idRangeOffset at 40: 0, 0

    var head_buf: [54]u8 = @splat(0);
    writeBeU32(&head_buf, 12, 0x5F0F3CF5); // magic
    writeBeU16(&head_buf, 18, units_per_em);
    writeBeI16(&head_buf, 50, 1); // indexToLocFormat = 1 (long u32)

    var hhea_buf: [36]u8 = @splat(0);
    writeBeI16(&hhea_buf, 4, @intCast(@min(@as(u32, units_per_em), 1000)));
    writeBeI16(&hhea_buf, 6, -200);
    writeBeU16(&hhea_buf, 34, num_glyphs);

    var maxp_buf: [6]u8 = @splat(0);
    writeBeU32(&maxp_buf, 0, 0x00010000);
    writeBeU16(&maxp_buf, 4, num_glyphs);

    const hmtx_buf = try allocator.alloc(u8, @as(usize, num_glyphs) * 4);
    defer allocator.free(hmtx_buf);
    @memset(hmtx_buf, 0);
    for (0..num_glyphs) |g| {
        writeBeU16(hmtx_buf, g * 4, units_per_em / 2);
    }

    const loca_buf = try allocator.alloc(u8, loca_offsets.len * 4);
    defer allocator.free(loca_buf);
    for (loca_offsets, 0..) |off, i| {
        writeBeU32(loca_buf, i * 4, off);
    }

    const TableDef = struct { tag: [4]u8, data: []const u8 };
    const tables = [_]TableDef{
        .{ .tag = "cmap".*, .data = &cmap_buf },
        .{ .tag = "glyf".*, .data = glyf_bytes },
        .{ .tag = "head".*, .data = &head_buf },
        .{ .tag = "hhea".*, .data = &hhea_buf },
        .{ .tag = "hmtx".*, .data = hmtx_buf },
        .{ .tag = "loca".*, .data = loca_buf },
        .{ .tag = "maxp".*, .data = &maxp_buf },
    };

    var total: usize = dir_size;
    for (tables) |t| total += t.data.len;

    const out = try allocator.alloc(u8, total);
    @memset(out, 0);
    writeBeU32(out, 0, 0x00010000);
    writeBeU16(out, 4, num_tables);

    var data_off: usize = dir_size;
    for (tables, 0..) |t, i| {
        const rec = 12 + i * 16;
        @memcpy(out[rec .. rec + 4], &t.tag);
        writeBeU32(out, rec + 8, @intCast(data_off));
        writeBeU32(out, rec + 12, @intCast(t.data.len));
        @memcpy(out[data_off .. data_off + t.data.len], t.data);
        data_off += t.data.len;
    }
    return out;
}

test "fuzz: TTF crafted exploits (cyclic compound glyph + compound 2x2 scale coordinate overflow)" {
    const alloc = std.testing.allocator;

    // 1. Direct self-cyclic compound glyph: glyph 1 references glyph 1
    {
        var glyf: [18]u8 = @splat(0);
        writeBeI16(&glyf, 0, -1); // compound glyph
        writeBeU16(&glyf, 10, 0x0002); // ARGS_ARE_XY_VALUES (byte args)
        writeBeU16(&glyf, 12, 1); // component glyph_id = 1 (self cycle!)
        const loca = [_]u32{ 0, 0, @intCast(glyf.len) };
        const ttf_bytes = try buildSyntheticTtf(alloc, 1000, 2, &loca, &glyf);
        defer alloc.free(ttf_bytes);

        const font = try ttf_mod.Font.parse(ttf_bytes);
        try std.testing.expectError(error.CompoundDepthExceeded, font.rasterizeCodepoint(alloc, 'A', 16.0));
    }

    // 2. Hostile nested compound scale blowup: 8 levels of 2x2 matrix (-2,-2;-2,-2) on a 2-point simple glyph
    // with units_per_em=16, font_size=256 -> coordinates exceed i32 max (>2.14e9)! Must NOT panic in @intFromFloat!
    {
        // Build 10 glyphs:
        // glyph 0: empty
        // glyphs 1..8: compound glyph i references i+1 with 2x2 matrix (-32768 = -2.0 in all 4 entries -> 4x norm per level!)
        // glyph 9: simple glyph with 2 points at (0,0) and (30000, 30000)
        var glyf_list: std.ArrayList(u8) = .empty;
        defer glyf_list.deinit(alloc);
        var loca: [11]u32 = undefined;
        loca[0] = 0;
        loca[1] = 0; // glyph 0 empty

        for (1..9) |g| {
            loca[g] = @intCast(glyf_list.items.len);
            var comp: [26]u8 = @splat(0);
            writeBeI16(&comp, 0, -1); // compound
            // flags: ARG_1_AND_2_ARE_WORDS | ARGS_ARE_XY_VALUES | WE_HAVE_A_TWO_BY_TWO
            writeBeU16(&comp, 10, 0x0001 | 0x0002 | 0x0080);
            writeBeU16(&comp, 12, @intCast(g + 1));
            writeBeI16(&comp, 14, 30000); // tx
            writeBeI16(&comp, 16, 30000); // ty
            writeBeI16(&comp, 18, -32768); // a = -2.0
            writeBeI16(&comp, 20, -32768); // b = -2.0
            writeBeI16(&comp, 22, -32768); // c = -2.0
            writeBeI16(&comp, 24, -32768); // d = -2.0
            try glyf_list.appendSlice(alloc, &comp);
        }

        // glyph 9: simple glyph with 1 contour, 3 points: (0,0), (30000,0), (30000,30000)
        loca[9] = @intCast(glyf_list.items.len);
        var simp: [32]u8 = @splat(0);
        writeBeI16(&simp, 0, 1); // 1 contour
        writeBeU16(&simp, 10, 2); // endPtsOfContours[0] = 2 -> 3 points
        writeBeU16(&simp, 12, 0); // instructionLength = 0
        // flags at 14..16: all on-curve (0x01), long signed 16-bit deltas (short=0, same=0)
        simp[14] = 0x01;
        simp[15] = 0x01;
        simp[16] = 0x01;
        // xs (6 bytes at 17..22): 0, 30000, 0
        writeBeI16(&simp, 17, 0);
        writeBeI16(&simp, 19, 30000);
        writeBeI16(&simp, 21, 0);
        // ys (6 bytes at 23..28): 0, 0, 30000
        writeBeI16(&simp, 23, 0);
        writeBeI16(&simp, 25, 0);
        writeBeI16(&simp, 27, 30000);
        try glyf_list.appendSlice(alloc, simp[0..29]);
        loca[10] = @intCast(glyf_list.items.len);

        const ttf_bytes = try buildSyntheticTtf(alloc, 16, 10, &loca, glyf_list.items);
        defer alloc.free(ttf_bytes);

        const font = try ttf_mod.Font.parse(ttf_bytes);
        // Must return error.InvalidGlyph cleanly (NEVER panic in @intFromFloat or i32 sub)!
        if (font.rasterizeCodepoint(alloc, 'A', 256.0)) |bmp_val| {
            var bmp = bmp_val;
            bmp.deinit(alloc);
        } else |err| {
            try std.testing.expectEqual(error.InvalidGlyph, err);
        }
    }
}

test "fuzz: TTF parser 250 hostile mutated/truncated/zeroed/corrupted buffers (0 panics, 0 leaks)" {
    const alloc = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x77F0_BAD5_1234);
    const rng = prng.random();

    // Load real DejaVuSans.ttf if available as mutation corpus
    var real_font_bytes: ?[]u8 = null;
    defer if (real_font_bytes) |b| alloc.free(b);
    if (std.Io.Dir.openFileAbsolute(std.testing.io, "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", .{})) |file| {
        defer file.close(std.testing.io);
        if (file.length(std.testing.io)) |len| {
            if (len > 0 and len <= 4 * 1024 * 1024) {
                const buf = try alloc.alloc(u8, @intCast(len));
                if (file.readPositionalAll(std.testing.io, buf, 0)) |n| {
                    real_font_bytes = buf[0..n];
                } else |_| {
                    alloc.free(buf);
                }
            }
        } else |_| {}
    } else |_| {}

    var scratch: [8192]u8 = undefined;
    for (0..250) |iter| {
        var buf: []u8 = undefined;
        var owned_large: ?[]u8 = null;
        defer if (owned_large) |b| alloc.free(b);

        if (iter < 30) {
            // Pure zeroed / tiny / random headers
            const l = rng.uintLessThan(usize, 512);
            buf = scratch[0..l];
            if (iter % 2 == 0) {
                @memset(buf, 0);
            } else {
                rng.bytes(buf);
            }
            if (buf.len >= 4) writeBeU32(buf, 0, 0x00010000);
        } else if (real_font_bytes) |corpus| {
            if (iter < 150) {
                // Full-file copy with targeted header/table/cmap/loca/glyf corruption
                const cp = try alloc.dupe(u8, corpus);
                owned_large = cp;
                buf = cp;
                const flips = 1 + rng.uintLessThan(usize, 32);
                for (0..flips) |_| {
                    const pos = if (rng.boolean())
                        rng.uintLessThan(usize, @min(buf.len, 4096))
                    else
                        rng.uintLessThan(usize, buf.len);
                    buf[pos] ^= (1 + rng.uintLessThan(u8, 255));
                }
            } else {
                // Truncated prefix of real font
                const cut = rng.uintLessThan(usize, @min(corpus.len, 8192));
                @memcpy(scratch[0..cut], corpus[0..cut]);
                buf = scratch[0..cut];
            }
        } else {
            const l = 12 + rng.uintLessThan(usize, 4096);
            buf = scratch[0..l];
            rng.bytes(buf);
        }

        if (ttf_mod.Font.parse(buf)) |font| {
            const test_cps = [_]u21{ 0, 'A', 'g', 0x00E9, 0x1F680, 0xFFFF };
            for (test_cps) |cp| {
                const gid = font.glyphIndex(cp);
                _ = font.advanceWidth(gid, 16.0);
                _ = font.kerning(gid, gid, 16.0);
                var bmp = font.rasterizeGlyph(alloc, gid, 16.0) catch continue;
                bmp.deinit(alloc);
            }
        } else |_| {}
    }
}

// =============================================================================
// 4. Unicode TextEditor Torture & OOM Safety Tests
// =============================================================================

test "fuzz: TextEditor 600 random Unicode ops (invalid UTF-8, emoji, combining, ZWJ, undo/redo)" {
    const alloc = std.testing.allocator;
    var ed = editor_mod.TextEditor.initWithUndoLimit(alloc, 24);
    defer ed.deinit();

    var prng = std.Random.DefaultPrng.init(0xED17_0909_5555);
    const rng = prng.random();

    const payloads = [_][]const u8{
        "x",
        "pub fn main() {}\n",
        "\n",
        "e\u{0301}\u{0323}", // multi combining marks
        "👩🏽‍🔬", // skin-tone + ZWJ emoji
        "👨‍👩‍👧‍👦", // 4-person ZWJ family
        "\u{200D}", // bare ZWJ
        "a\u{200D}", // trailing ZWJ
        "\u{200D}b", // leading ZWJ
        "🚀🔥", // 4-byte emoji
        &.{ 0xFF, 0xFE, 0x80, 0xBF }, // all invalid UTF-8
        &.{ 0xE2, 0x82 }, // truncated 3-byte
        &.{ 0xF0, 0x9F, 0x9A }, // truncated 4-byte
        &.{ 0xED, 0xA0, 0x80 }, // UTF-16 surrogate in UTF-8 (illegal!)
        &.{ 0xC0, 0xAF }, // overlong '/' (illegal!)
    };

    for (0..600) |_| {
        const op = rng.uintLessThan(u8, 16);
        const shift = rng.boolean();
        switch (op) {
            0, 1, 2 => try ed.insertText(payloads[rng.uintLessThan(usize, payloads.len)]),
            3 => try ed.backspace(),
            4 => try ed.deleteForward(),
            5 => ed.moveLeft(shift),
            6 => ed.moveRight(shift),
            7 => ed.moveWordLeft(shift),
            8 => ed.moveWordRight(shift),
            9 => ed.moveHome(shift),
            10 => ed.moveEnd(shift),
            11 => ed.moveUp(shift),
            12 => ed.moveDown(shift),
            13 => _ = try ed.undo(),
            14 => _ = try ed.redo(),
            else => {
                const idx = if (ed.len() == 0) 0 else rng.uintLessThan(usize, ed.len() + 5);
                ed.setCursor(idx, shift);
                try ed.setImePreedit(payloads[rng.uintLessThan(usize, payloads.len)]);
                if (rng.boolean()) try ed.commitIme("ok");
            },
        }
        try std.testing.expect(std.unicode.utf8ValidateSlice(ed.text()));
        try std.testing.expect(std.unicode.utf8ValidateSlice(ed.imePreedit()));
        try std.testing.expect(ed.head <= ed.len());
        try std.testing.expect(ed.anchor <= ed.len());
        try std.testing.expect(editor_mod.isUtf8Boundary(ed.text(), ed.head));
        try std.testing.expect(editor_mod.isUtf8Boundary(ed.text(), ed.anchor));
    }
}

test "fuzz: TextEditor undo/redo OOM safety (no double-free when buf append fails)" {
    // Allocate a large initial buffer, then replace it with a tiny buffer so `undo()` must grow `buf`.
    // Inject OOM right when `buf.appendSlice` tries to grow after `redo_stack` took ownership of `cur_snap`.
    var fail_idx: usize = 0;
    while (fail_idx < 10) : (fail_idx += 1) {
        var fa = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = std.math.maxInt(usize) });
        const alloc = fa.allocator();

        var ed = editor_mod.TextEditor.init(alloc);
        defer ed.deinit();

        // Step 1: start with a 1024-byte string (recorded in undo stack when replaced)
        var big: [1024]u8 = undefined;
        @memset(&big, 'A');
        try ed.setText(&big);
        ed.selectAll();
        try ed.insertText("x");

        // Shrink buf capacity by making a fresh editor-like small buffer? Actually `ed.buf` still has 1024 cap.
        // Instead, put a 4096-byte string in undo by inserting 4096 bytes, wait - undo restores SMALLER text.
        // To make `buf` grow during `undo()`, put a 4096-byte snapshot on undo while `ed.buf` has small capacity:
        // Do `undo()` from tiny -> big via `redo()`!
        // `ed` starts with "" (cap 0), insert 4096 'B's -> undo (now cap 4096). Still has cap.
        // Wait: `insertText` pushes snapshot of old text, then `undo()` pops big text into `self.buf`.
        // To force `self.buf.appendSlice` to allocate during `undo()`, test `redo()` after fresh `setText`?
        // Actually even simpler: FailingAllocator fails `makeSnapshot` (idx 0), `pushBounded` (idx 1), etc.
        fa.fail_index = fa.alloc_index + fail_idx;
        _ = ed.undo() catch {};
        fa.fail_index = std.math.maxInt(usize);
        _ = ed.redo() catch {};
    }
}

// =============================================================================
// 5. Glyph Atlas Exhaustion Chaos (64x64 hammered with 300 distinct glyphs)
// =============================================================================

test "fuzz: GlyphAtlas 64x64 exhaustion chaos with 300 distinct glyphs via TextSystem" {
    const alloc = std.testing.allocator;
    var ts = try text_mod.TextSystem.initWithAtlasConfig(alloc, .{
        .mono_width = 64,
        .mono_height = 64,
        .poly_width = 64,
        .poly_height = 64,
        .allow_grow = false,
    });
    defer ts.deinit();

    ts.loadDefaultSystemFonts(std.testing.io);

    var sc = scene_mod.Scene.init(alloc);
    defer sc.deinit();
    const mask = scene_mod.ContentMask{ .bounds = types.Bounds.init(0, 0, 800, 600) };

    const initial_gen = ts.atlas.stats().mono_generation;
    var gen_bumps: usize = 0;
    var last_gen = initial_gen;

    // Hammer with 300 distinct Unicode codepoints (ASCII + Latin-1 + Greek/Cyrillic/Box)
    var utf8_buf: [4]u8 = undefined;
    for (0..300) |i| {
        ts.beginFrame();
        const cp: u21 = @intCast(0x21 + i);
        const n = std.unicode.utf8Encode(cp, &utf8_buf) catch continue;
        sc.clear();
        const sz = try ts.paintLine(&sc, .{ .x = 4, .y = 4 }, mask, utf8_buf[0..n], .mono, 14.0, types.Rgba.white);
        try std.testing.expect(std.math.isFinite(sz.width) and sz.width > 0);
        try sc.finish();

        if (ts.needsRedrawAfterOverflow()) {
            ts.beginFrame();
            sc.clear();
            _ = try ts.paintLine(&sc, .{ .x = 4, .y = 4 }, mask, utf8_buf[0..n], .mono, 14.0, types.Rgba.white);
            try sc.finish();
        }

        const cur_gen = ts.atlas.stats().mono_generation;
        if (cur_gen > last_gen) {
            gen_bumps += 1;
            last_gen = cur_gen;
        }
    }

    try std.testing.expect(gen_bumps >= 3);
    try std.testing.expect(ts.atlas.stats().mono_overflows >= 3);

    // Re-rasterize an early glyph ('A') after multiple overflows and verify it succeeds cleanly!
    ts.beginFrame();
    sc.clear();
    const after_sz = try ts.paintLine(&sc, .{ .x = 4, .y = 4 }, mask, "ABC", .mono, 14.0, types.Rgba.white);
    try std.testing.expect(after_sz.width > 10.0);
    try sc.finish();
    try std.testing.expectEqual(@as(usize, 3), sc.stats().monochrome_sprites);

    // Also hammer polychrome atlas with icons across overflows (frame-boundary reset)
    const all_icons = [_]atlas_mod.BuiltinIcon{
        .brand, .file, .folder, .folder_open, .search, .bug, .terminal, .check, .close, .chevron_right, .chevron_down, .sun, .moon,
    };
    for (0..30) |i| {
        ts.beginFrame();
        const icon = all_icons[i % all_icons.len];
        var tile = try ts.atlas.insertPolychromeIcon(icon, 24);
        if (tile.width == 0 and ts.needsRedrawAfterOverflow()) {
            ts.beginFrame();
            tile = try ts.atlas.insertPolychromeIcon(icon, 24);
        }
        try std.testing.expect(tile.width > 0 and tile.height > 0);
        try std.testing.expect(tile.x + tile.width <= 64);
        try std.testing.expect(tile.y + tile.height <= 64);
    }
    try std.testing.expect(ts.atlas.stats().poly_overflows >= 1);
}

// =============================================================================
// 6. Zero Steady-State Allocation & Leak Gate (50 frames + 100k VirtualList +
//    scrolling + resizes + theme toggles)
// =============================================================================

test "fuzz: 50-frame steady-state 0-alloc gate with 100k VirtualList, scrolling, resizes, and theme toggles" {
    var ca = CountingAllocator.init(std.testing.allocator);
    var app = try test_platform.TestWindow.init(ca.allocator(), 1280, 800);
    defer app.deinit();

    const WorkbenchMini = struct {
        const LIST_SCROLL_ID: u64 = 0xBEEF_1001;
        dark_theme: bool = true,
        show_palette: bool = false,
        rendered_rows_last: usize = 0,

        fn renderRow(raw_ctx: ?*anyopaque, row_index: usize, frame: *frame_mod.FrameContext) !*element_mod.Element {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            const u = element_mod.ui(frame);
            self.rendered_rows_last += 1;
            const bg = if (self.dark_theme)
                (if (row_index % 2 == 0) types.Rgba.fromHex(0x1B2028) else types.Rgba.fromHex(0x202630))
            else
                (if (row_index % 2 == 0) types.Rgba.fromHex(0xFFFFFF) else types.Rgba.fromHex(0xF2F4F8));
            const fg = if (self.dark_theme) types.Rgba.fromHex(0xABB2BF) else types.Rgba.fromHex(0x1F242C);
            const sev_txt = switch (row_index % 3) {
                0 => "INFO ",
                1 => "WARN ",
                else => "ERROR",
            };
            const sev_col = switch (row_index % 3) {
                0 => types.Rgba.fromHex(0x98C379),
                1 => types.Rgba.fromHex(0xE5C07B),
                else => types.Rgba.fromHex(0xE06C75),
            };
            const row = (try u.div())
                .id(row_index + 1)
                .flexRow()
                .wFull()
                .h(24)
                .px(10)
                .gap(8)
                .itemsCenter()
                .bg(bg)
                .child(try u.text(sev_txt, .mono_bold, 12, sev_col))
                .child(try u.text("steady_row_payload", .mono, 12, fg));
            return row.intoElement();
        }

        fn build(self: *@This(), win: *window_mod.Window) !element_mod.Div {
            const bg = if (self.dark_theme) types.Rgba.fromHex(0x14171D) else types.Rgba.fromHex(0xF8F9FB);
            const surf = if (self.dark_theme) types.Rgba.fromHex(0x1B2028) else types.Rgba.fromHex(0xFFFFFF);
            const fg = if (self.dark_theme) types.Rgba.white else types.Rgba.fromHex(0x1F242C);

            const root = (try win.div())
                .flexCol()
                .wFull()
                .hFull()
                .bg(bg)
                .p(8)
                .gap(8)
                .child((try win.div())
                .flexRow()
                .h(36)
                .shrink0()
                .px(12)
                .itemsCenter()
                .justifyBetween()
                .bg(surf)
                .rounded(6)
                .child(try win.text("zgpui Workbench", .sans_bold, 14, fg))
                .child((try win.text("100k rows", .mono, 12, types.Rgba.fromHex(0x61AFEF))).wavyUnderline(types.Rgba.fromHex(0xE06C75))))
                .child((try win.virtualList(LIST_SCROLL_ID, 100_000, 24.0, self, renderRow))
                .grow()
                .bg(surf)
                .rounded(6));

            if (self.show_palette) {
                const modal = (try win.div())
                    .w(460)
                    .h(200)
                    .bg(surf)
                    .rounded(8)
                    .border(1, types.Rgba.fromHex(0x61AFEF))
                    .shadow(.{})
                    .p(12)
                    .child(try win.text("Command Palette", .sans_bold, 14, fg));
                _ = root.child((try win.overlay()).zIndex(100).centered().child(modal));
            }
            return root;
        }
    };

    var wb = WorkbenchMini{};

    // Warmup across both themes, palette open/closed, and scroll state so caches & pools reach steady-state capacity.
    try app.renderFrame(&wb, WorkbenchMini.build);
    wb.dark_theme = false;
    wb.show_palette = true;
    try app.renderFrame(&wb, WorkbenchMini.build);
    wb.dark_theme = true;
    wb.show_palette = false;
    try app.window.setScrollOffset(WorkbenchMini.LIST_SCROLL_ID, .{ .x = 0, .y = 120_000.0 });
    try app.renderFrame(&wb, WorkbenchMini.build);

    // 1. Steady-state 50-frame gate: alternating dark/light themes + 100k VirtualList scrolling + palette toggle = 0 backing allocs!
    ca.resetCounters();
    for (0..50) |frame_i| {
        wb.rendered_rows_last = 0;
        wb.dark_theme = (frame_i % 2 == 0);
        wb.show_palette = (frame_i % 5 == 0);
        const scroll_y: f32 = @floatFromInt((frame_i * 1973) % 90_000);
        try app.window.setScrollOffset(WorkbenchMini.LIST_SCROLL_ID, .{ .x = 0, .y = scroll_y * 24.0 });
        try app.renderFrame(&wb, WorkbenchMini.build);
        try std.testing.expect(wb.rendered_rows_last > 0 and wb.rendered_rows_last < 45);
    }
    try std.testing.expectEqual(@as(usize, 0), ca.totalAllocOps());

    // 2. Resize stress (smaller and larger viewports) + scroll wheel + theme toggles: 0 leaks under std.testing.allocator!
    const sizes = [_][2]u32{ .{ 640, 400 }, .{ 1600, 900 }, .{ 320, 200 }, .{ 1280, 800 } };
    for (sizes) |sz| {
        try app.resize(sz[0], sz[1], 1.0);
        try app.scrollAt(@floatFromInt(sz[0] / 2), @floatFromInt(sz[1] / 2), 96.0);
        wb.dark_theme = !wb.dark_theme;
        try app.renderFrame(&wb, WorkbenchMini.build);
    }
}

// =============================================================================
// 7. SDF & Scissor Clip Invariant Test + HiDPI Physical Sizing Gate
// =============================================================================

test "fuzz: SoftGpu SDF & strict ContentMask scissor clip invariant (0 bleed across all 6 primitives + fractional + 2x HiDPI)" {
    const alloc = std.testing.allocator;

    const Case = struct {
        scale: f32,
        w: u32,
        h: u32,
        mask: types.Bounds,
    };
    const cases = [_]Case{
        // Integer clip at 1x
        .{ .scale = 1.0, .w = 160, .h = 160, .mask = types.Bounds.init(37, 29, 71, 83) },
        // Fractional clip at 1x
        .{ .scale = 1.0, .w = 160, .h = 160, .mask = types.Bounds.init(24.3, 31.7, 65.4, 58.6) },
        // 2x HiDPI clip
        .{ .scale = 2.0, .w = 240, .h = 200, .mask = types.Bounds.init(20.0, 15.0, 60.0, 50.0) },
    };

    for (cases) |tc| {
        var soft = try soft_gpu_mod.SoftGpu.init(alloc, tc.w, tc.h);
        defer soft.deinit();
        const g = soft.gpu();
        try g.resize(tc.w, tc.h, tc.scale);

        var mono_buf: [16 * 16]u8 = @splat(255);
        try g.uploadAtlas(.{ .kind = .monochrome, .generation = 1, .width = 16, .height = 16, .pixels = &mono_buf });
        var poly_buf: [16 * 16 * 4]u8 = @splat(255);
        try g.uploadAtlas(.{ .kind = .polychrome, .generation = 1, .width = 16, .height = 16, .pixels = &poly_buf });

        var sc = scene_mod.Scene.init(alloc);
        defer sc.deinit();
        sc.clear_color = types.Rgba.fromHex(0x112233);
        const clear_expected = [4]u8{ 0x11, 0x22, 0x33, 0xFF };
        const mask = scene_mod.ContentMask{ .bounds = tc.mask };

        // Overlapping primitives spanning well past the scissor mask in every direction!
        try sc.insertShadow(.{
            .bounds = types.Bounds.init(-20, -20, 260, 260),
            .content_mask = mask,
            .corner_radii = types.Corners.all(14),
            .blur_radius = 24,
            .color = types.Rgba.fromHexAlpha(0xFF3300, 0.9),
        });
        try sc.insertQuad(.{
            .bounds = types.Bounds.init(-10, -10, 260, 260),
            .content_mask = mask,
            .corner_radii = types.Corners.all(10),
            .background = types.Rgba.fromHex(0x61AFEF),
            .background_end = types.Rgba.fromHex(0xC678DD),
            .has_gradient = true,
            .border_widths = types.Edges.all(6),
            .border_color = types.Rgba.white,
        });
        // Exact 1:1 mono sprite + scaled mono sprite
        try sc.insertMonochromeSprite(.{
            .bounds = types.Bounds.init(tc.mask.origin.x - 4, tc.mask.origin.y - 4, 16, 16),
            .content_mask = mask,
            .tile = .{ .atlas = .monochrome, .x = 0, .y = 0, .width = 16, .height = 16 },
            .color = types.Rgba.fromHex(0x00FF00),
        });
        try sc.insertMonochromeSprite(.{
            .bounds = types.Bounds.init(-5, -5, 220, 220),
            .content_mask = mask,
            .tile = .{ .atlas = .monochrome, .x = 0, .y = 0, .width = 16, .height = 16 },
            .color = types.Rgba.fromHexAlpha(0xFFFF00, 0.5),
        });
        try sc.insertPolychromeSprite(.{
            .bounds = types.Bounds.init(-5, -5, 220, 220),
            .content_mask = mask,
            .tile = .{ .atlas = .polychrome, .x = 0, .y = 0, .width = 16, .height = 16 },
            .corner_radii = types.Corners.all(8),
            .opacity = 0.75,
        });
        try sc.insertUnderline(.{
            .bounds = types.Bounds.init(-10, tc.mask.origin.y + tc.mask.size.height * 0.5, 260, 8),
            .content_mask = mask,
            .thickness = 3.0,
            .color = types.Rgba.fromHex(0xE06C75),
            .wavy = true,
        });
        try sc.insertPath(
            types.Bounds.init(-10, -10, 260, 260),
            mask,
            types.Rgba.fromHex(0x98C379),
            &.{
                .{ .x = -10, .y = -10 },
                .{ .x = 260, .y = 40 },
                .{ .x = 80, .y = 260 },
            },
        );
        try sc.finish();
        try g.drawScene(&sc);

        const ml = tc.mask.origin.x * tc.scale;
        const mt = tc.mask.origin.y * tc.scale;
        const mr = (tc.mask.origin.x + tc.mask.size.width) * tc.scale;
        const mb = (tc.mask.origin.y + tc.mask.size.height) * tc.scale;

        var inside_modified: usize = 0;
        for (0..tc.h) |y| {
            const fy = @as(f32, @floatFromInt(y)) + 0.5;
            for (0..tc.w) |x| {
                const fx = @as(f32, @floatFromInt(x)) + 0.5;
                const inside = (fx >= ml and fx < mr and fy >= mt and fy < mb);
                const p = soft.pixelAt(@intCast(x), @intCast(y));
                if (!inside) {
                    try std.testing.expectEqual(clear_expected, p);
                } else if (!std.mem.eql(u8, &p, &clear_expected)) {
                    inside_modified += 1;
                }
            }
        }
        try std.testing.expect(inside_modified > 100);
    }
}

test "fuzz: Window HiDPI 2x scale resizes GPU backend to physical pixels without cropping bottom-right quadrant" {
    const alloc = std.testing.allocator;
    var soft = try soft_gpu_mod.SoftGpu.init(alloc, 100, 100);
    defer soft.deinit();
    var zgpui_app = try app_mod.App.init(alloc);
    defer zgpui_app.deinit();

    // Logical 200x100 window at 2.0 scale -> physical framebuffer must be 400x200!
    var win = try window_mod.Window.init(alloc, &zgpui_app, .{ .width = 200, .height = 100 }, 2.0, soft.gpu());
    defer win.deinit();

    try std.testing.expectEqual(@as(u32, 400), soft.width);
    try std.testing.expectEqual(@as(u32, 200), soft.height);

    // Draw a full-viewport green quad -> bottom-right corner at physical (395, 195) must be green!
    const View = struct {
        fn build(_: *@This(), w: *window_mod.Window) !element_mod.Div {
            return (try w.div()).wFull().hFull().bg(types.Rgba.fromHex(0x00FF00));
        }
    };
    var view = View{};
    try win.renderFrame(&view, View.build);
    try std.testing.expectEqual([4]u8{ 0x00, 0xFF, 0x00, 0xFF }, soft.pixelAt(395, 195));

    // Also test resize event at 1.5x scale: logical 200x100 -> physical 300x150!
    _ = try win.dispatchInput(.{ .resize = .{ .size = .{ .width = 200, .height = 100 }, .scale_factor = 1.5 } });
    try std.testing.expectEqual(@as(u32, 300), soft.width);
    try std.testing.expectEqual(@as(u32, 150), soft.height);
}

// =============================================================================
// 8. v0.1.1 Hardening Regression Suite (Core, Overlay, Hitbox, Editor, Atlas)
// =============================================================================

test "fuzz: nested AnchoredOverlay stress (20 nested overlays + 32 top-level growth -> 0 UAF, all laid out & painted)" {
    const alloc = std.testing.allocator;

    // Part A: 20 nested AnchoredOverlays inside each other's content
    {
        var app = try test_platform.TestWindow.init(alloc, 800, 600);
        defer app.deinit();

        const State = struct {
            clicks: usize = 0,
            last_id: u64 = 0,

            fn onClick(raw_ctx: ?*anyopaque, ev: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
                const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
                self.clicks += 1;
                self.last_id = ev.element_id;
            }

            fn build(self: *@This(), win: *window_mod.Window) !element_mod.Div {
                var inner: ?*element_mod.Element = null;
                var level: usize = 20;
                while (level > 0) {
                    level -= 1;
                    const side: f32 = 240.0 - @as(f32, @floatFromInt(level)) * 8.0;
                    var card = (try win.div())
                        .id(5000 + level)
                        .w(side)
                        .h(side)
                        .bg(types.Rgba.fromHex(0x232A35))
                        .onClick(self, onClick);
                    if (inner) |child_ov| {
                        _ = card.child(child_ov);
                    }
                    const ov = (try win.overlay())
                        .zIndex(@intCast(100 + level))
                        .centered()
                        .child(card);
                    inner = ov.intoElement();
                }
                return (try win.div()).wFull().hFull().bg(types.Rgba.fromHex(0x14171D)).child(inner.?);
            }
        };

        var st = State{};
        try app.renderFrame(&st, State.build);
        // Root quad + all 20 nested overlay cards must be laid out & painted
        try std.testing.expect(app.sceneStats().quads >= 21);

        try app.clickAt(400, 300);
        try std.testing.expectEqual(@as(usize, 1), st.clicks);
        try std.testing.expectEqual(@as(u64, 5019), st.last_id);
    }

    // Part B: 32 top-level overlays + nested overlay inside overlay #0 (forces ArrayList growth mid-iteration)
    {
        var app = try test_platform.TestWindow.init(alloc, 800, 600);
        defer app.deinit();

        const State = struct {
            nested_clicks: usize = 0,

            fn onNested(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
                const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
                self.nested_clicks += 1;
            }

            fn build(self: *@This(), win: *window_mod.Window) !element_mod.Div {
                var root = (try win.div()).wFull().hFull().bg(types.Rgba.fromHex(0x14171D));

                const nested_card = (try win.div())
                    .id(6000)
                    .w(90)
                    .h(90)
                    .bg(types.Rgba.fromHex(0x61AFEF))
                    .onClick(self, onNested);
                const nested_ov = (try win.overlay()).zIndex(500).centered().child(nested_card);

                const outer_card = (try win.div()).w(160).h(160).bg(types.Rgba.fromHex(0x232A35)).child(nested_ov);
                _ = root.child((try win.overlay()).zIndex(10).centered().child(outer_card));

                for (1..32) |i| {
                    const small = (try win.div()).w(20).h(20).bg(types.Rgba.fromHex(0x2B3341));
                    _ = root.child((try win.overlay()).zIndex(@intCast(20 + i)).atPoint(.{ .x = 4, .y = 4 }).child(small));
                }
                return root;
            }
        };

        var st = State{};
        try app.renderFrame(&st, State.build);
        try std.testing.expect(app.sceneStats().quads >= 34);
        try app.clickAt(400, 300);
        try std.testing.expectEqual(@as(usize, 1), st.nested_clicks);
    }
}

test "fuzz: frame-arena hitbox callback ctx survives endFrame() into dispatchInput() (0 UAF)" {
    const alloc = std.testing.allocator;
    var app = try test_platform.TestWindow.init(alloc, 640, 480);
    defer app.deinit();

    const MAGIC: u64 = 0xCAFE_BABE_1234_5678;

    const ArenaClickCtx = struct {
        magic: u64,
        hits: *usize,
        magic_ok: *bool,
    };

    const State = struct {
        hits: usize = 0,
        magic_ok: bool = false,

        fn onArenaClick(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
            const ctx: *ArenaClickCtx = @ptrCast(@alignCast(raw_ctx.?));
            if (ctx.magic == MAGIC) {
                ctx.magic_ok.* = true;
            }
            ctx.hits.* += 1;
        }

        fn build(self: *@This(), win: *window_mod.Window) !element_mod.Div {
            // Allocate >48 KiB in the frame arena to force multi-chunk growth past the 32 KiB pre-heat.
            const scratch = try win.frameAllocator().alloc(u8, 48 * 1024);
            @memset(scratch, 0xAA);

            // Allocate callback ctx directly inside the frame arena.
            const click_ctx = try win.frameAllocator().create(ArenaClickCtx);
            click_ctx.* = .{
                .magic = MAGIC,
                .hits = &self.hits,
                .magic_ok = &self.magic_ok,
            };

            return (try win.div())
                .id(7001)
                .wFull()
                .hFull()
                .bg(types.Rgba.fromHex(0x14171D))
                .onClick(click_ctx, onArenaClick);
        }
    };

    var st = State{};
    for (0..5) |i| {
        st.magic_ok = false;
        try app.renderFrame(&st, State.build);
        // Dispatch after renderFrame/endFrame completes — arena ctx must still be alive & intact!
        try app.clickAt(120, 120);
        try std.testing.expect(st.magic_ok);
        try std.testing.expectEqual(i + 1, st.hits);
    }
}

test "fuzz: stable element_id click survives tree reorder & mismatched press/release never misfires" {
    const alloc = std.testing.allocator;
    var app = try test_platform.TestWindow.init(alloc, 640, 480);
    defer app.deinit();

    const ClickState = struct {
        show_chip: bool = false,
        chip_clicks: usize = 0,
        a_clicks: usize = 0,
        b_clicks: usize = 0,

        fn onChip(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.chip_clicks += 1;
        }
        fn onA(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.a_clicks += 1;
        }
        fn onB(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.b_clicks += 1;
        }

        fn build(self: *@This(), win: *window_mod.Window) !element_mod.Div {
            var root = (try win.div()).wFull().hFull().bg(types.Rgba.fromHex(0x14171D));
            if (self.show_chip) {
                _ = root.child((try win.div()).id(100).absolute().left(0).top(0).w(40).h(40).bg(types.Rgba.fromHex(0x98C379)).onClick(self, onChip));
            }
            _ = root.child((try win.div()).id(101).absolute().left(0).top(100).w(100).h(40).bg(types.Rgba.fromHex(0x61AFEF)).onClick(self, onA));
            _ = root.child((try win.div()).id(102).absolute().left(0).top(200).w(100).h(40).bg(types.Rgba.fromHex(0xC678DD)).onClick(self, onB));
            return root;
        }
    };

    // Case A: press B -> re-render with Chip inserted before A/B -> release on B -> B still fires!
    {
        var st = ClickState{};
        try app.renderFrame(&st, ClickState.build);
        _ = try app.window.dispatchInput(.{ .mouse_down = .{ .pos = .{ .x = 50, .y = 220 }, .button = .left } });
        st.show_chip = true;
        try app.renderFrame(&st, ClickState.build);
        _ = try app.window.dispatchInput(.{ .mouse_up = .{ .pos = .{ .x = 50, .y = 220 }, .button = .left } });
        try std.testing.expectEqual(@as(usize, 1), st.b_clicks);
        try std.testing.expectEqual(@as(usize, 0), st.a_clicks);
        try std.testing.expectEqual(@as(usize, 0), st.chip_clicks);
    }

    // Case B: press B (old HitboxId 2) -> re-render with Chip inserted (A now gets HitboxId 2!) -> release on A -> NEVER misfires A!
    {
        var st = ClickState{};
        try app.renderFrame(&st, ClickState.build);
        _ = try app.window.dispatchInput(.{ .mouse_down = .{ .pos = .{ .x = 50, .y = 220 }, .button = .left } });
        st.show_chip = true;
        try app.renderFrame(&st, ClickState.build);
        _ = try app.window.dispatchInput(.{ .mouse_up = .{ .pos = .{ .x = 50, .y = 120 }, .button = .left } });
        try std.testing.expectEqual(@as(usize, 0), st.a_clicks);
        try std.testing.expectEqual(@as(usize, 0), st.b_clicks);
        try std.testing.expectEqual(@as(usize, 0), st.chip_clicks);
    }

    // Case C: hover A -> re-render with X inserted before A -> move inside A -> X never receives spurious hover-leave!
    {
        const HoverState = struct {
            show_x: bool = false,
            x_enters: usize = 0,
            x_leaves: usize = 0,
            a_enters: usize = 0,
            a_leaves: usize = 0,

            fn onX(raw_ctx: ?*anyopaque, ev: frame_mod.HoverEvent, _: *frame_mod.FrameContext) void {
                const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
                if (ev.hovered) self.x_enters += 1 else self.x_leaves += 1;
            }
            fn onA(raw_ctx: ?*anyopaque, ev: frame_mod.HoverEvent, _: *frame_mod.FrameContext) void {
                const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
                if (ev.hovered) self.a_enters += 1 else self.a_leaves += 1;
            }

            fn build(self: *@This(), win: *window_mod.Window) !element_mod.Div {
                var root = (try win.div()).wFull().hFull().bg(types.Rgba.fromHex(0x14171D));
                if (self.show_x) {
                    _ = root.child((try win.div()).id(300).absolute().left(0).top(0).w(40).h(40).onHover(self, onX));
                }
                _ = root.child((try win.div()).id(301).absolute().left(0).top(100).w(100).h(40).onHover(self, onA));
                return root;
            }
        };

        var hs = HoverState{};
        try app.renderFrame(&hs, HoverState.build);
        try app.moveTo(50, 120);
        try std.testing.expectEqual(@as(usize, 1), hs.a_enters);

        hs.show_x = true;
        try app.renderFrame(&hs, HoverState.build);
        try app.moveTo(55, 120);
        try std.testing.expectEqual(@as(usize, 0), hs.x_enters);
        try std.testing.expectEqual(@as(usize, 0), hs.x_leaves);
    }
}

test "fuzz: stacked modal overlays (z=100, z=101) block click-through cleanly & zIndex(maxInt) never panics" {
    const alloc = std.testing.allocator;
    var app = try test_platform.TestWindow.init(alloc, 800, 600);
    defer app.deinit();

    // Part A: Modal A (z=100) centered card vs Modal B (z=101) backdrop + small top card
    {
        const State = struct {
            lower_card_clicks: usize = 0,
            upper_backdrop_clicks: usize = 0,
            upper_card_clicks: usize = 0,

            fn onLower(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
                const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
                self.lower_card_clicks += 1;
            }
            fn onUpperBackdrop(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
                const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
                self.upper_backdrop_clicks += 1;
            }
            fn onUpperCard(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
                const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
                self.upper_card_clicks += 1;
            }

            fn build(self: *@This(), win: *window_mod.Window) !element_mod.Div {
                var root = (try win.div()).wFull().hFull().bg(types.Rgba.fromHex(0x14171D));

                const lower_card = (try win.div())
                    .id(8001)
                    .w(240)
                    .h(240)
                    .bg(types.Rgba.fromHex(0x232A35))
                    .onClick(self, onLower);
                _ = root.child((try win.overlay())
                    .zIndex(100)
                    .backdrop(types.Rgba.fromHexAlpha(0x000000, 0.5))
                    .centered()
                    .child(lower_card));

                const upper_card = (try win.div())
                    .id(8002)
                    .w(120)
                    .h(40)
                    .bg(types.Rgba.fromHex(0x61AFEF))
                    .onClick(self, onUpperCard);
                _ = root.child((try win.overlay())
                    .zIndex(101)
                    .backdrop(types.Rgba.fromHexAlpha(0x000000, 0.5))
                    .topCenter(10)
                    .onBackdropClick(self, onUpperBackdrop)
                    .child(upper_card));

                return root;
            }
        };

        var st = State{};
        try app.renderFrame(&st, State.build);
        // Center (400, 300) is over lower_card AND under upper modal's backdrop -> upper backdrop MUST win!
        try app.clickAt(400, 300);
        try std.testing.expectEqual(@as(usize, 0), st.lower_card_clicks);
        try std.testing.expectEqual(@as(usize, 1), st.upper_backdrop_clicks);
        try std.testing.expectEqual(@as(usize, 0), st.upper_card_clicks);
    }

    // Part B: zIndex(maxInt(i32)) must never overflow/panic
    {
        const MaxZState = struct {
            clicks: usize = 0,
            fn onClick(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
                const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
                self.clicks += 1;
            }
            fn build(self: *@This(), win: *window_mod.Window) !element_mod.Div {
                const card = (try win.div()).id(8003).w(120).h(80).bg(types.Rgba.fromHex(0x98C379)).onClick(self, onClick);
                return (try win.div())
                    .wFull()
                    .hFull()
                    .child((try win.overlay())
                    .zIndex(std.math.maxInt(i32))
                    .backdrop(types.Rgba.fromHexAlpha(0x000000, 0.4))
                    .centered()
                    .child(card));
            }
        };

        var st = MaxZState{};
        try app.renderFrame(&st, MaxZState.build);
        try app.clickAt(400, 300);
        try std.testing.expectEqual(@as(usize, 1), st.clicks);
    }
}

test "fuzz: TextEditor delta undo/redo restores diagnostic offsets cleanly & uses O(edit) memory" {
    const alloc = std.testing.allocator;

    // Part A: Diagnostic span restoration across insert/delete -> undo -> redo
    {
        var ed = editor_mod.TextEditor.init(alloc);
        defer ed.deinit();

        try ed.setText("abc def ghi");
        try ed.addDiagnostic(.{ .start_byte = 4, .end_byte = 7, .message = "target" });

        // Insert before diagnostic -> shifts [4, 7] to [10, 13]
        ed.setCursor(0, false);
        try ed.insertText("XYZ123");
        try std.testing.expectEqual(@as(usize, 10), ed.diagnosticsSlice()[0].start_byte);
        try std.testing.expectEqual(@as(usize, 13), ed.diagnosticsSlice()[0].end_byte);

        // Undo -> restores text AND exact [4, 7] diagnostic bounds
        try std.testing.expect(try ed.undo());
        try std.testing.expectEqualStrings("abc def ghi", ed.text());
        try std.testing.expectEqual(@as(usize, 4), ed.diagnosticsSlice()[0].start_byte);
        try std.testing.expectEqual(@as(usize, 7), ed.diagnosticsSlice()[0].end_byte);

        // Redo -> shifts back to [10, 13]
        try std.testing.expect(try ed.redo());
        try std.testing.expectEqualStrings("XYZ123abc def ghi", ed.text());
        try std.testing.expectEqual(@as(usize, 10), ed.diagnosticsSlice()[0].start_byte);
        try std.testing.expectEqual(@as(usize, 13), ed.diagnosticsSlice()[0].end_byte);

        // Delete selection before diagnostic -> shifts [10, 13] to [7, 10], undo restores [10, 13]
        ed.setCursor(0, false);
        ed.setCursor(3, true);
        try std.testing.expect(try ed.deleteSelection());
        try std.testing.expectEqual(@as(usize, 7), ed.diagnosticsSlice()[0].start_byte);
        try std.testing.expectEqual(@as(usize, 10), ed.diagnosticsSlice()[0].end_byte);

        try std.testing.expect(try ed.undo());
        try std.testing.expectEqualStrings("XYZ123abc def ghi", ed.text());
        try std.testing.expectEqual(@as(usize, 10), ed.diagnosticsSlice()[0].start_byte);
        try std.testing.expectEqual(@as(usize, 13), ed.diagnosticsSlice()[0].end_byte);
    }

    // Part B: O(edit) memory proof on 256 KiB buffer x 64 distinct edits
    {
        const BUF_LEN: usize = 256 * 1024;
        const raw = try alloc.alloc(u8, BUF_LEN + 4096);
        defer alloc.free(raw);
        @memset(raw, 'a');

        var ca = CountingAllocator.init(alloc);
        var ed = editor_mod.TextEditor.init(ca.allocator());
        defer ed.deinit();

        // Pre-reserve ed.buf headroom so edits isolate undo-history allocations.
        try ed.setText(raw);
        try ed.setText(raw[0..BUF_LEN]);

        ca.resetCounters();
        for (0..64) |i| {
            ed.setCursor(i * 2048, false);
            try ed.insertText("!\n");
        }
        // Delta undo must use KB-scale memory (far under 64 KiB, vs 16 MiB for full-buffer snapshots!)
        try std.testing.expect(ca.bytes_allocated < 64 * 1024);
        try std.testing.expect(ed.undoHistoryBytes() < 16 * 1024);

        var undone: usize = 0;
        while (try ed.undo()) : (undone += 1) {}
        try std.testing.expectEqual(@as(usize, 64), undone);
        try std.testing.expectEqualSlices(u8, raw[0..BUF_LEN], ed.text());

        var redone: usize = 0;
        while (try ed.redo()) : (redone += 1) {}
        try std.testing.expectEqual(@as(usize, 64), redone);
        try std.testing.expectEqual(BUF_LEN + 128, ed.len());
    }
}

fn snapshotTilePixels(
    allocator: std.mem.Allocator,
    pixels: []const u8,
    atlas_w: u32,
    tile: types.AtlasTile,
) ![]u8 {
    const out = try allocator.alloc(u8, @as(usize, tile.width) * @as(usize, tile.height));
    for (0..tile.height) |row| {
        const src_off = (@as(usize, tile.y) + row) * @as(usize, atlas_w) + @as(usize, tile.x);
        const dst_off = row * @as(usize, tile.width);
        @memcpy(out[dst_off .. dst_off + tile.width], pixels[src_off .. src_off + tile.width]);
    }
    return out;
}

test "fuzz: mid-frame GlyphAtlas overflow growth and fixed-cap deferral never corrupt earlier Scene sprites" {
    const alloc = std.testing.allocator;
    const mask = scene_mod.ContentMask{ .bounds = types.Bounds.init(0, 0, 800, 600) };
    const burst = "CDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!@#$%^&*()-_=+[]{}";

    // Part A: Growable atlas (default allow_grow=true) starting at 64x64 grows in place with 0 pixel corruption & 0 gen bump!
    {
        var ts = try text_mod.TextSystem.initWithAtlasConfig(alloc, .{
            .mono_width = 64,
            .mono_height = 64,
            .mono_max_width = 512,
            .mono_max_height = 512,
            .allow_grow = true,
        });
        defer ts.deinit();

        var sc = scene_mod.Scene.init(alloc);
        defer sc.deinit();

        _ = try ts.paintLine(&sc, .{ .x = 4, .y = 4 }, mask, "AB", .mono, 14.0, types.Rgba.white);
        try std.testing.expectEqual(@as(usize, 2), sc.monochrome_sprites.items.len);
        const first_tile = sc.monochrome_sprites.items[0].tile;
        const second_tile = sc.monochrome_sprites.items[1].tile;
        const gen_before = ts.atlas.stats().mono_generation;

        const snap_a = try snapshotTilePixels(alloc, ts.atlas.mono.pixels, ts.atlas.mono.width, first_tile);
        defer alloc.free(snap_a);
        const snap_b = try snapshotTilePixels(alloc, ts.atlas.mono.pixels, ts.atlas.mono.width, second_tile);
        defer alloc.free(snap_b);

        // Same frame: burst 78 distinct glyphs past 64x64 capacity -> grows in place!
        _ = try ts.paintLine(&sc, .{ .x = 4, .y = 24 }, mask, burst, .mono, 14.0, types.Rgba.white);
        try sc.finish();

        const st = ts.atlas.stats();
        try std.testing.expect(st.mono_height > 64 or st.mono_width > 64);
        try std.testing.expectEqual(gen_before, st.mono_generation);
        try std.testing.expect(!ts.needsRedrawAfterOverflow());

        const after_a = try snapshotTilePixels(alloc, ts.atlas.mono.pixels, ts.atlas.mono.width, first_tile);
        defer alloc.free(after_a);
        const after_b = try snapshotTilePixels(alloc, ts.atlas.mono.pixels, ts.atlas.mono.width, second_tile);
        defer alloc.free(after_b);
        try std.testing.expectEqualSlices(u8, snap_a, after_a);
        try std.testing.expectEqualSlices(u8, snap_b, after_b);
    }

    // Part B: Fixed-cap atlas (allow_grow=false, 64x64) defers reset to beginFrame() so earlier sprites stay 100% intact mid-frame!
    {
        var ts = try text_mod.TextSystem.initWithAtlasConfig(alloc, .{
            .mono_width = 64,
            .mono_height = 64,
            .allow_grow = false,
        });
        defer ts.deinit();

        var sc = scene_mod.Scene.init(alloc);
        defer sc.deinit();

        _ = try ts.paintLine(&sc, .{ .x = 4, .y = 4 }, mask, "AB", .mono, 14.0, types.Rgba.white);
        try std.testing.expectEqual(@as(usize, 2), sc.monochrome_sprites.items.len);
        const first_tile = sc.monochrome_sprites.items[0].tile;
        const second_tile = sc.monochrome_sprites.items[1].tile;
        const gen_before = ts.atlas.stats().mono_generation;

        const snap_a = try snapshotTilePixels(alloc, ts.atlas.mono.pixels, ts.atlas.mono.width, first_tile);
        defer alloc.free(snap_a);
        const snap_b = try snapshotTilePixels(alloc, ts.atlas.mono.pixels, ts.atlas.mono.width, second_tile);
        defer alloc.free(snap_b);

        // Same frame: overflow fixed 64x64 atlas -> MUST NOT wipe/corrupt earlier tiles mid-frame!
        _ = try ts.paintLine(&sc, .{ .x = 4, .y = 24 }, mask, burst, .mono, 14.0, types.Rgba.white);
        try sc.finish();

        try std.testing.expectEqual(gen_before, ts.atlas.stats().mono_generation);
        try std.testing.expect(ts.needsRedrawAfterOverflow());

        const after_a = try snapshotTilePixels(alloc, ts.atlas.mono.pixels, ts.atlas.mono.width, first_tile);
        defer alloc.free(after_a);
        const after_b = try snapshotTilePixels(alloc, ts.atlas.mono.pixels, ts.atlas.mono.width, second_tile);
        defer alloc.free(after_b);
        try std.testing.expectEqualSlices(u8, snap_a, after_a);
        try std.testing.expectEqualSlices(u8, snap_b, after_b);

        // Next frame boundary executes the deferred reset cleanly and re-rasterization succeeds.
        ts.beginFrame();
        try std.testing.expectEqual(gen_before + 1, ts.atlas.stats().mono_generation);
        try std.testing.expect(!ts.needsRedrawAfterOverflow());
        sc.clear();
        _ = try ts.paintLine(&sc, .{ .x = 4, .y = 4 }, mask, "AB", .mono, 14.0, types.Rgba.white);
        try sc.finish();
        try std.testing.expectEqual(@as(usize, 2), sc.stats().monochrome_sprites);
    }
}

// =============================================================================
// 9. v0.2.0 MIT Axiomatic Design Decoupling & Invariant Suite
// =============================================================================

test "fuzz: v0.2.0 strict zero-cycle import DAG invariant across all src/*.zig library modules" {
    const alloc = std.testing.allocator;

    var dir = try std.Io.Dir.cwd().openDir(std.testing.io, "src", .{ .iterate = true });
    defer dir.close(std.testing.io);

    var mod_names: std.ArrayList([]u8) = .empty;
    defer {
        for (mod_names.items) |name| alloc.free(name);
        mod_names.deinit(alloc);
    }

    var it = dir.iterate();
    while (try it.next(std.testing.io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".zig")) continue;
        // Exclude test harness drivers; verify the entire library module graph.
        if (std.mem.eql(u8, entry.name, "all_test.zig") or std.mem.eql(u8, entry.name, "fuzz_test.zig")) continue;
        try mod_names.append(alloc, try alloc.dupe(u8, entry.name));
    }

    // Must discover all 21 v0.2.0 library modules (sanity guard against empty/misconfigured cwd).
    try std.testing.expect(mod_names.items.len >= 21);

    // Deterministic sort for reproducible topological verification.
    std.mem.sort([]u8, mod_names.items, {}, struct {
        fn less(_: void, a: []u8, b: []u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.less);

    const n = mod_names.items.len;
    const adj = try alloc.alloc(bool, n * n);
    defer alloc.free(adj);
    @memset(adj, false);

    // Parse every active `@import("<target>.zig")` outside comments and string literals.
    for (mod_names.items, 0..) |fname, u| {
        const file = try dir.openFile(std.testing.io, fname, .{});
        defer file.close(std.testing.io);
        const len: usize = @intCast(try file.length(std.testing.io));
        const src = try alloc.alloc(u8, len);
        defer alloc.free(src);
        const nread = try file.readPositionalAll(std.testing.io, src, 0);
        const bytes = src[0..nread];

        var line_it = std.mem.splitScalar(u8, bytes, '\n');
        while (line_it.next()) |raw_line| {
            const trimmed = std.mem.trimStart(u8, raw_line, " \t\r");
            // Skip comments and multiline string literals (`\\...`).
            if (std.mem.startsWith(u8, trimmed, "//") or std.mem.startsWith(u8, trimmed, "\\\\")) continue;

            // Strip trailing line comment outside quotes.
            var in_str = false;
            var esc = false;
            var code_end: usize = trimmed.len;
            for (trimmed, 0..) |ch, idx| {
                if (esc) {
                    esc = false;
                    continue;
                }
                if (in_str) {
                    if (ch == '\\') {
                        esc = true;
                    } else if (ch == '"') {
                        in_str = false;
                    }
                } else {
                    if (ch == '"') {
                        in_str = true;
                    } else if (ch == '/' and idx + 1 < trimmed.len and trimmed[idx + 1] == '/') {
                        code_end = idx;
                        break;
                    }
                }
            }
            const code = trimmed[0..code_end];

            var pos: usize = 0;
            const needle = "@import(\"";
            while (std.mem.indexOfPos(u8, code, pos, needle)) |hit| {
                // Ensure `@import("` is not inside a string literal by counting unescaped `"` before `hit`.
                var quotes: usize = 0;
                var q_esc = false;
                for (code[0..hit]) |ch| {
                    if (q_esc) {
                        q_esc = false;
                    } else if (ch == '\\') {
                        q_esc = true;
                    } else if (ch == '"') {
                        quotes += 1;
                    }
                }
                const start = hit + needle.len;
                if (quotes % 2 == 0) {
                    if (std.mem.indexOfScalarPos(u8, code, start, '"')) |end_q| {
                        const target = code[start..end_q];
                        if (std.mem.endsWith(u8, target, ".zig")) {
                            for (mod_names.items, 0..) |cand, v| {
                                if (std.mem.eql(u8, cand, target)) {
                                    adj[u * n + v] = true;
                                    break;
                                }
                            }
                        }
                        pos = end_q + 1;
                        continue;
                    }
                }
                pos = start;
            }
        }
    }

    // 1. Assert 0 self-loops and run Tarjan's Strongly Connected Components (SCC) algorithm:
    //    assert ZERO SCCs of size > 1 across the entire library!
    for (0..n) |i| {
        try std.testing.expect(!adj[i * n + i]);
    }

    const Tarjan = struct {
        n: usize,
        adj: []const bool,
        index: usize = 0,
        indices: []?usize,
        lowlink: []usize,
        on_stack: []bool,
        stack: std.ArrayList(usize) = .empty,
        scc_gt1: usize = 0,

        fn strongConnect(self: *@This(), alloc_inner: std.mem.Allocator, v: usize) !void {
            self.indices[v] = self.index;
            self.lowlink[v] = self.index;
            self.index += 1;
            try self.stack.append(alloc_inner, v);
            self.on_stack[v] = true;

            for (0..self.n) |w| {
                if (!self.adj[v * self.n + w]) continue;
                if (self.indices[w] == null) {
                    try self.strongConnect(alloc_inner, w);
                    self.lowlink[v] = @min(self.lowlink[v], self.lowlink[w]);
                } else if (self.on_stack[w]) {
                    self.lowlink[v] = @min(self.lowlink[v], self.indices[w].?);
                }
            }

            if (self.lowlink[v] == self.indices[v].?) {
                var size: usize = 0;
                while (true) {
                    const w = self.stack.pop().?;
                    self.on_stack[w] = false;
                    size += 1;
                    if (w == v) break;
                }
                if (size > 1) self.scc_gt1 += 1;
            }
        }
    };

    const indices = try alloc.alloc(?usize, n);
    defer alloc.free(indices);
    @memset(indices, null);
    const lowlink = try alloc.alloc(usize, n);
    defer alloc.free(lowlink);
    @memset(lowlink, 0);
    const on_stack = try alloc.alloc(bool, n);
    defer alloc.free(on_stack);
    @memset(on_stack, false);

    var tarjan = Tarjan{
        .n = n,
        .adj = adj,
        .indices = indices,
        .lowlink = lowlink,
        .on_stack = on_stack,
    };
    defer tarjan.stack.deinit(alloc);

    for (0..n) |v| {
        if (tarjan.indices[v] == null) {
            try tarjan.strongConnect(alloc, v);
        }
    }
    try std.testing.expectEqual(@as(usize, 0), tarjan.scc_gt1);

    // 2. Kahn's topological sort confirms a 100% strictly lower-triangular dependency ordering.
    const in_deg = try alloc.alloc(usize, n);
    defer alloc.free(in_deg);
    @memset(in_deg, 0);
    for (0..n) |u| {
        for (0..n) |v| {
            if (adj[u * n + v]) in_deg[v] += 1;
        }
    }
    var queue: std.ArrayList(usize) = .empty;
    defer queue.deinit(alloc);
    for (0..n) |i| {
        if (in_deg[i] == 0) try queue.append(alloc, i);
    }
    var q_head: usize = 0;
    while (q_head < queue.items.len) : (q_head += 1) {
        const u = queue.items[q_head];
        for (0..n) |v| {
            if (!adj[u * n + v]) continue;
            in_deg[v] -= 1;
            if (in_deg[v] == 0) try queue.append(alloc, v);
        }
    }
    try std.testing.expectEqual(n, queue.items.len);

    // 3. Assert explicit MIT Axiomatic Design decoupling invariants (zero upward imports).
    const findMod = struct {
        fn idx(names: []const []u8, target: []const u8) usize {
            for (names, 0..) |nm, i| {
                if (std.mem.eql(u8, nm, target)) return i;
            }
            unreachable;
        }
    }.idx;

    const i_element = findMod(mod_names.items, "element.zig");
    const i_frame = findMod(mod_names.items, "frame.zig");
    const i_window = findMod(mod_names.items, "window.zig");
    const i_app = findMod(mod_names.items, "app.zig");
    const i_text = findMod(mod_names.items, "text.zig");
    const i_d3d11 = findMod(mod_names.items, "d3d11_win32.zig");

    try std.testing.expect(!adj[i_element * n + i_window]);
    try std.testing.expect(!adj[i_frame * n + i_element]);
    try std.testing.expect(!adj[i_frame * n + i_window]);
    try std.testing.expect(!adj[i_app * n + i_frame]);
    try std.testing.expect(!adj[i_app * n + i_element]);
    try std.testing.expect(!adj[i_app * n + i_window]);
    try std.testing.expect(!adj[i_text * n + i_window]);
    try std.testing.expect(!adj[i_text * n + i_frame]);
    try std.testing.expect(!adj[i_text * n + i_element]);
    try std.testing.expect(!adj[i_d3d11 * n + i_window]);
    try std.testing.expect(!adj[i_d3d11 * n + i_frame]);
    try std.testing.expect(!adj[i_d3d11 * n + i_element]);
    try std.testing.expect(!adj[i_d3d11 * n + i_app]);
}

test "fuzz: v0.2.0 pure-metric measureText zero-atlas-side-effect and zero-heap-allocation invariant" {
    var ca = CountingAllocator.init(std.testing.allocator);
    const alloc = ca.allocator();

    var ts = try text_mod.TextSystem.init(alloc);
    defer ts.deinit();
    ts.loadDefaultSystemFonts(std.testing.io);

    // Fresh TextSystem must start with 0 rasterized glyphs and no pending monochrome upload.
    try std.testing.expectEqual(@as(usize, 0), ts.atlas.stats().mono_glyph_count);
    try std.testing.expect(ts.atlas.pendingUpload(.monochrome) == null);

    const fonts = [_]types.FontId{ .sans, .sans_bold, .mono, .mono_bold };
    const sizes = [_]f32{ 10.0, 11.5, 13.0, 14.0, 18.0, 22.0 };
    const samples = [_][]const u8{
        "",
        "A",
        "AVATAR To Wa Yo We LT",
        "pub fn resolveFlexLine(tree: *LayoutTree, parent: NodeId) void {",
        "zgpui v0.2.0 — Pure-Metric Zero-Atlas-Mutation Measurement",
        "Café naïve résumé ΔλΩ 0123456789 !@#$%^&*()",
    };

    // Measure 100 strings on a `*const TextSystem` and prove 0 atlas mutations and 0 heap allocations.
    ca.resetCounters();
    const const_ts: *const text_mod.TextSystem = &ts;
    var buf: [96]u8 = undefined;
    for (0..100) |i| {
        const font_id = fonts[i % fonts.len];
        const font_size = sizes[i % sizes.len];
        const str = if (i < samples.len)
            samples[i]
        else
            std.fmt.bufPrint(&buf, "Row #{d:0>6} · layout.flex · AVATAR To Wa [{d}]", .{ i + 1, i * 17 }) catch unreachable;

        const sz = const_ts.measureText(str, font_id, font_size);
        try std.testing.expect(std.math.isFinite(sz.width) and sz.width >= 0.0);
        try std.testing.expect(std.math.isFinite(sz.height) and sz.height > 0.0);
        if (str.len > 0) try std.testing.expect(sz.width > 0.0);
    }

    try std.testing.expectEqual(@as(usize, 0), ts.atlas.stats().mono_glyph_count);
    try std.testing.expect(ts.atlas.pendingUpload(.monochrome) == null);
    try std.testing.expectEqual(@as(usize, 0), ca.totalAllocOps());

    // After pure-metric check passes, verify width parity with shapeLine within < 1e-3 px.
    for (samples) |s| {
        const m = const_ts.measureText(s, .mono, 13.0);
        const shaped = try ts.shapeLine(s, .mono, 13.0);
        try std.testing.expectApproxEqAbs(shaped.width, m.width, 1e-3);
    }
}

test "fuzz: v0.2.0 multi-window mixed-DPI (1.0x + 2.0x) shared-App dirty fanout and zero cache thrashing" {
    const alloc = std.testing.allocator;

    var app = try app_mod.App.init(alloc);
    defer app.deinit();
    app.loadDefaultSystemFonts(std.testing.io);

    var soft_a = try soft_gpu_mod.SoftGpu.init(alloc, 320, 200);
    defer soft_a.deinit();
    var soft_b = try soft_gpu_mod.SoftGpu.init(alloc, 640, 400);
    defer soft_b.deinit();

    var win_a = try window_mod.Window.init(alloc, &app, .{ .width = 320, .height = 200 }, 1.0, soft_a.gpu());
    defer win_a.deinit();
    var win_b = try window_mod.Window.init(alloc, &app, .{ .width = 320, .height = 200 }, 2.0, soft_b.gpu());
    defer win_b.deinit();

    const SharedDoc = struct { rev: u32 };
    const doc_id = try app.entities.create(SharedDoc, .{ .rev = 1 });

    const SharedView = struct {
        doc_id: entity_mod.EntityId(SharedDoc),

        fn build(self: *@This(), win: *window_mod.Window) !element_mod.Div {
            const rev = if (win.entitiesConst().get(self.doc_id)) |d| d.rev else 0;
            const title = try win.frameAllocPrint("SharedApp Rev #{d}", .{rev});
            win.scene().clear_color = types.Rgba.fromHex(0x10141C);
            return (try win.div())
                .flexCol()
                .wFull()
                .hFull()
                .p(12)
                .gap(6)
                .bg(types.Rgba.fromHex(0x10141C))
                .child(try win.text(title, .sans_bold, 16.0, types.Rgba.white))
                .child(try win.text("Mixed-DPI 1.0x and 2.0x Typography", .mono, 14.0, types.Rgba.fromHex(0x61AFEF)));
        }
    };

    var view = SharedView{ .doc_id = doc_id };

    // Initial render clears both windows' dirty flags.
    try win_a.renderFrame(&view, SharedView.build);
    try win_b.renderFrame(&view, SharedView.build);
    try std.testing.expect(!win_a.isDirty());
    try std.testing.expect(!win_b.isDirty());

    // Mutate shared entity -> BOTH windows become dirty simultaneously!
    app.entities.getMut(doc_id).?.rev = 2;
    app.entities.notifyEntity(doc_id);
    try std.testing.expect(win_a.isDirty());
    try std.testing.expect(win_b.isDirty());

    // Rendering Window A clears A while leaving Window B dirty (independent dirty state!).
    try win_a.renderFrame(&view, SharedView.build);
    try std.testing.expect(!win_a.isDirty());
    try std.testing.expect(win_b.isDirty());

    try win_b.renderFrame(&view, SharedView.build);
    try std.testing.expect(!win_b.isDirty());

    // Alternating 1.0x and 2.0x frames must experience 0 cache evictions and 0 misses!
    const stats_before = app.text_system.cacheStats();
    for (0..20) |_| {
        win_a.markDirty();
        try win_a.renderFrame(&view, SharedView.build);
        win_b.markDirty();
        try win_b.renderFrame(&view, SharedView.build);
    }
    const stats_after = app.text_system.cacheStats();
    try std.testing.expectEqual(@as(u64, 0), stats_after.evictions -| stats_before.evictions);
    try std.testing.expectEqual(@as(u64, 0), stats_after.misses -| stats_before.misses);
    try std.testing.expect(stats_after.hits > stats_before.hits);

    // Verify distinct physical glyph tile sizes in the shared atlas (2.0x tiles physically taller than 1.0x tiles).
    var max_h_a: u16 = 0;
    for (win_a.sceneConst().monochrome_sprites.items) |sp| {
        if (sp.tile.height > max_h_a) max_h_a = sp.tile.height;
    }
    var max_h_b: u16 = 0;
    for (win_b.sceneConst().monochrome_sprites.items) |sp| {
        if (sp.tile.height > max_h_b) max_h_b = sp.tile.height;
    }
    try std.testing.expect(max_h_a > 0);
    try std.testing.expect(max_h_b > max_h_a);

    // Verify both independent SoftGpu framebuffers actually painted visible non-background text pixels!
    const bg_px = types.Rgba.fromHex(0x10141C).toU8();
    var lit_a: usize = 0;
    for (0..soft_a.height) |y| {
        for (0..soft_a.width) |x| {
            if (!std.mem.eql(u8, &soft_a.pixelAt(@intCast(x), @intCast(y)), &bg_px)) lit_a += 1;
        }
    }
    var lit_b: usize = 0;
    for (0..soft_b.height) |y| {
        for (0..soft_b.width) |x| {
            if (!std.mem.eql(u8, &soft_b.pixelAt(@intCast(x), @intCast(y)), &bg_px)) lit_b += 1;
        }
    }
    try std.testing.expect(lit_a > 50);
    try std.testing.expect(lit_b > lit_a);
}

test "fuzz: v0.2.0 chrome drag-region hitTestChrome (caption on empty bar, client on controls and behind modal)" {
    const alloc = std.testing.allocator;
    var tw = try test_platform.TestWindow.init(alloc, 1280, 800);
    defer tw.deinit();

    const MockOsWindow = struct {
        min_calls: usize = 0,
        max_calls: usize = 0,
        close_calls: usize = 0,
        cursor_calls: usize = 0,

        fn onMin(ptr: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.min_calls += 1;
        }
        fn onMax(ptr: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.max_calls += 1;
        }
        fn onClose(ptr: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.close_calls += 1;
        }
        fn onCursor(ptr: *anyopaque, _: types.CursorStyle) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.cursor_calls += 1;
        }

        const vtable = types.WindowControlVTable{
            .minimize = onMin,
            .toggle_maximize = onMax,
            .close = onClose,
            .set_cursor = onCursor,
        };

        fn handle(self: *@This()) types.WindowHandle {
            return .{ .ptr = self, .vtable = &vtable };
        }
    };

    var mock_os = MockOsWindow{};
    tw.window.setWindowHandle(mock_os.handle());

    const ChromeView = struct {
        modal_open: bool = false,
        tab_clicks: usize = 0,
        action_clicks: usize = 0,

        const ID_TAB: u64 = 9101;
        const ID_BTN: u64 = 9102;
        const ID_MIN: u64 = 9103;
        const ID_MAX: u64 = 9104;
        const ID_CLOSE: u64 = 9105;

        fn onTab(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.tab_clicks += 1;
        }
        fn onAction(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *frame_mod.FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.action_clicks += 1;
        }
        fn onWinCtrl(_: ?*anyopaque, ev: frame_mod.ClickEvent, frame: *frame_mod.FrameContext) void {
            if (ev.element_id == ID_MIN) {
                frame.window_handle.minimize();
            } else if (ev.element_id == ID_MAX) {
                frame.window_handle.toggleMaximize();
            } else if (ev.element_id == ID_CLOSE) {
                frame.window_handle.close();
            }
        }

        fn build(self: *@This(), win: *window_mod.Window) !element_mod.Div {
            var left = (try win.div()).flexRow().itemsCenter().gap(10);
            // Non-interactive brand badge inside drag region -> drags natively!
            _ = left.child((try win.div()).w(140).h(28).itemsCenter().child(try win.text("zgpui", .sans_bold, 13, types.Rgba.white)));
            // Interactive clickable tab -> returns .client!
            _ = left.child((try win.div())
                .id(ID_TAB)
                .w(110)
                .h(28)
                .bg(types.Rgba.fromHex(0x232A35))
                .onClick(self, onTab)
                .child(try win.text("layout.zig", .sans, 12, types.Rgba.white)));

            var right = (try win.div()).flexRow().itemsCenter().gap(6);
            _ = right.child((try win.div())
                .id(ID_BTN)
                .w(80)
                .h(26)
                .bg(types.Rgba.fromHex(0x232A35))
                .onClick(self, onAction));
            _ = right.child((try win.div()).id(ID_MIN).w(30).h(26).onClick(self, onWinCtrl));
            _ = right.child((try win.div()).id(ID_MAX).w(30).h(26).onClick(self, onWinCtrl));
            _ = right.child((try win.div()).id(ID_CLOSE).w(30).h(26).onClick(self, onWinCtrl));

            const top_bar = (try win.div())
                .flexRow()
                .wFull()
                .h(42)
                .px(12)
                .itemsCenter()
                .justifyBetween()
                .bg(types.Rgba.fromHex(0x1B2028))
                .windowDragRegion()
                .child(left)
                .child(right);

            var root = (try win.div())
                .flexCol()
                .wFull()
                .hFull()
                .bg(types.Rgba.fromHex(0x14171D))
                .child(top_bar)
                .child((try win.div()).grow().wFull());

            if (self.modal_open) {
                const modal = (try win.div()).w(400).h(200).bg(types.Rgba.fromHex(0x232A35));
                _ = root.child((try win.overlay())
                    .zIndex(200)
                    .backdrop(types.Rgba.fromHexAlpha(0x000000, 0.5))
                    .centered()
                    .child(modal));
            }
            return root;
        }
    };

    var cv = ChromeView{};
    try tw.renderFrame(&cv, ChromeView.build);

    // 1. Empty middle stretch and brand badge inside `.windowDragRegion()` return `.caption`.
    try std.testing.expectEqual(types.ChromeHit.caption, tw.hitTestChrome(50, 20));
    try std.testing.expectEqual(types.ChromeHit.caption, tw.hitTestChrome(640, 20));

    // 2. Clickable tab (`x = 12 + 140 + 10 = 162 .. 272`), button, and window controls return `.client` and click cleanly!
    try std.testing.expectEqual(types.ChromeHit.client, tw.hitTestChrome(210, 20));
    try std.testing.expectEqual(types.ChromeHit.client, tw.hitTestChrome(1110, 20));
    try std.testing.expectEqual(types.ChromeHit.client, tw.hitTestChrome(1250, 20));
    // Body below the top bar returns `.client`.
    try std.testing.expectEqual(types.ChromeHit.client, tw.hitTestChrome(640, 300));

    try tw.clickAt(210, 20);
    try std.testing.expectEqual(@as(usize, 1), cv.tab_clicks);

    // Right group layout: right edge = 1280 - 12 = 1268.
    // close: [1238, 1268], max: [1202, 1232], min: [1166, 1196], btn: [1080, 1160]
    try tw.clickAt(1120, 20);
    try std.testing.expectEqual(@as(usize, 1), cv.action_clicks);
    try tw.clickAt(1180, 20);
    try tw.clickAt(1217, 20);
    try tw.clickAt(1253, 20);
    try std.testing.expectEqual(@as(usize, 1), mock_os.min_calls);
    try std.testing.expectEqual(@as(usize, 1), mock_os.max_calls);
    try std.testing.expectEqual(@as(usize, 1), mock_os.close_calls);

    // 3. When a modal overlay is open, its backdrop MUST block dragging (returns `.client` everywhere on the top bar!).
    cv.modal_open = true;
    try tw.renderFrame(&cv, ChromeView.build);
    try std.testing.expectEqual(types.ChromeHit.client, tw.hitTestChrome(50, 20));
    try std.testing.expectEqual(types.ChromeHit.client, tw.hitTestChrome(640, 20));
}
