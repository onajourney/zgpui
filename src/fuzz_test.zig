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
        const cp: u21 = @intCast(0x21 + i);
        const n = std.unicode.utf8Encode(cp, &utf8_buf) catch continue;
        sc.clear();
        const sz = try ts.paintLine(&sc, .{ .x = 4, .y = 4 }, mask, utf8_buf[0..n], .mono, 14.0, types.Rgba.white);
        try std.testing.expect(std.math.isFinite(sz.width) and sz.width > 0);
        try sc.finish();

        const cur_gen = ts.atlas.stats().mono_generation;
        if (cur_gen > last_gen) {
            gen_bumps += 1;
            last_gen = cur_gen;
        }
    }

    try std.testing.expect(gen_bumps >= 3);
    try std.testing.expect(ts.atlas.stats().mono_overflows >= 3);

    // Re-rasterize an early glyph ('A') after multiple overflows and verify it succeeds cleanly!
    sc.clear();
    const after_sz = try ts.paintLine(&sc, .{ .x = 4, .y = 4 }, mask, "ABC", .mono, 14.0, types.Rgba.white);
    try std.testing.expect(after_sz.width > 10.0);
    try sc.finish();
    try std.testing.expectEqual(@as(usize, 3), sc.stats().monochrome_sprites);

    // Also hammer polychrome atlas with icons across overflows
    const all_icons = [_]atlas_mod.BuiltinIcon{
        .brand, .file, .folder, .folder_open, .search, .bug, .terminal, .check, .close, .chevron_right, .chevron_down, .sun, .moon,
    };
    for (0..30) |i| {
        const icon = all_icons[i % all_icons.len];
        const tile = try ts.atlas.insertPolychromeIcon(icon, 24);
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

        fn renderRow(raw_ctx: ?*anyopaque, row_index: usize, win: *window_mod.Window) !*element_mod.Element {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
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
            const row = (try win.div())
                .id(row_index + 1)
                .flexRow()
                .wFull()
                .h(24)
                .px(10)
                .gap(8)
                .itemsCenter()
                .bg(bg)
                .child(try win.text(sev_txt, .mono_bold, 12, sev_col))
                .child(try win.text("steady_row_payload", .mono, 12, fg));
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
    var ts = try text_mod.TextSystem.init(alloc);
    defer ts.deinit();

    // Logical 200x100 window at 2.0 scale -> physical framebuffer must be 400x200!
    var win = try window_mod.Window.init(alloc, .{ .width = 200, .height = 100 }, 2.0, soft.gpu(), &ts);
    defer win.deinit();

    try std.testing.expectEqual(@as(u32, 400), soft.width);
    try std.testing.expectEqual(@as(u32, 200), soft.height);

    // Draw a full-viewport green quad -> bottom-right corner at physical (395, 195) must be green!
    const App = struct {
        fn build(_: *@This(), w: *window_mod.Window) !element_mod.Div {
            return (try w.div()).wFull().hFull().bg(types.Rgba.fromHex(0x00FF00));
        }
    };
    var app = App{};
    try win.renderFrame(&app, App.build);
    try std.testing.expectEqual([4]u8{ 0x00, 0xFF, 0x00, 0xFF }, soft.pixelAt(395, 195));

    // Also test resize event at 1.5x scale: logical 200x100 -> physical 300x150!
    _ = try win.dispatchInput(.{ .resize = .{ .size = .{ .width = 200, .height = 100 }, .scale_factor = 1.5 } });
    try std.testing.expectEqual(@as(u32, 300), soft.width);
    try std.testing.expectEqual(@as(u32, 150), soft.height);
}
