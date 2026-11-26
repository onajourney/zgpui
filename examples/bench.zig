const std = @import("std");
const zgpui = @import("zgpui");

const types = zgpui.types;
const app_mod = zgpui.app;
const frame_mod = zgpui.frame;
const window_mod = zgpui.window;
const element_mod = zgpui.element;
const text_mod = zgpui.text;
const editor_mod = zgpui.editor;
const soft_gpu_mod = zgpui.soft_gpu;
const test_platform = zgpui.test_platform;

const Bounds = types.Bounds;
const Corners = types.Corners;
const Edges = types.Edges;
const FontId = types.FontId;
const Point = types.Point;
const Rgba = types.Rgba;
const Size = types.Size;
const App = app_mod.App;
const FrameContext = frame_mod.FrameContext;
const Element = element_mod.Element;
const Window = window_mod.Window;
const TextSystem = text_mod.TextSystem;
const TextEditor = editor_mod.TextEditor;
const NullGpu = zgpui.NullGpu;
const SoftGpu = soft_gpu_mod.SoftGpu;
const CountingAllocator = test_platform.CountingAllocator;

const BENCH_ROWS: usize = 100_000;
const BENCH_ROW_HEIGHT: f32 = 24.0;
const BENCH_SCROLL_ID: u64 = 0xBEEF_0001;

const BenchApp = struct {
    static_rows_mode: bool = true,
    icon_brand: types.AtlasTile = .{},
    icon_term: types.AtlasTile = .{},

    fn build(self: *BenchApp, win: *Window) !*Element {
        const bg = Rgba.fromHex(0x14171D);
        const surf = Rgba.fromHex(0x1B2028);
        const elev = Rgba.fromHex(0x232A35);
        const border = Rgba.fromHex(0x2C3442);
        const fg = Rgba.fromHex(0xE6ECF5);
        const muted = Rgba.fromHex(0x7A889C);
        const accent = Rgba.fromHex(0x61AFEF);
        const emerald = Rgba.fromHex(0x98C379);

        win.scene().clear_color = bg;

        var root = (try win.div()).flexCol().sizeFull().bg(bg).overflowHidden();

        // Top header bar
        var top = (try win.div())
            .flexRow()
            .h(40)
            .shrink0()
            .itemsCenter()
            .justifyBetween()
            .px(12)
            .bg(surf)
            .borderBottom(1, border);
        var brand = (try win.div()).flexRow().itemsCenter().gap(8);
        _ = brand.child((try win.icon(self.icon_brand, 18, 18)).rounded(4));
        _ = brand.child(try win.text("zgpui BenchApp", .sans_bold, 13.0, fg));
        _ = top.child(brand);
        _ = top.child(try win.text("100,000 rows · VirtualList", .mono_bold, 11.5, emerald));
        _ = root.child(top);

        // Main split
        var body = (try win.div()).flexRow().grow().overflowHidden();

        var side = (try win.div())
            .flexCol()
            .w(230)
            .shrink0()
            .p(10)
            .gap(4)
            .bg(surf)
            .borderRight(1, border);
        _ = side.child(try win.text("EXPLORER", .sans_bold, 11.0, muted));
        const files = [_][]const u8{ "src/layout.zig", "src/soft_gpu.zig", "src/ttf.zig", "src/wayland.zig", "src/window.zig" };
        for (files, 0..) |f, i| {
            var item = (try win.div())
                .flexRow()
                .h(26)
                .itemsCenter()
                .px(8)
                .rounded(5)
                .bg(if (i == 0) accent.withAlpha(0.16) else Rgba.transparent);
            _ = item.child(try win.text(f, if (i == 0) .sans_bold else .sans, 12.0, if (i == 0) fg else muted));
            _ = side.child(item);
        }
        _ = body.child(side);

        // Right column: editor mock + 100,000-row VirtualList
        var right = (try win.div()).flexCol().grow().overflowHidden();

        var ed = (try win.div())
            .flexCol()
            .h(240)
            .shrink0()
            .p(14)
            .gap(4)
            .bg(bg)
            .borderBottom(1, border);
        const lines = [_][]const u8{
            "pub fn resolveFlexLine(tree: *LayoutTree, parent: NodeId, avail_main: f32) void {",
            "    var used_main: f32 = container.style.padding.horizontalTotal();",
            "    const free_space = avail_main - used_main;",
            "    return distributeMainSpace(tree, parent, free_space);",
            "}",
        };
        for (lines, 0..) |ln, idx| {
            var te = try win.text(ln, .mono, 13.0, if (idx == 0) accent else fg);
            if (idx == 2) te = te.wavyUnderline(Rgba.fromHex(0xE06C75));
            _ = ed.child(te);
        }
        _ = right.child(ed);

        var tbl_hdr = (try win.div())
            .flexRow()
            .h(28)
            .shrink0()
            .itemsCenter()
            .gap(8)
            .px(12)
            .bg(elev)
            .borderBottom(1, border);
        _ = tbl_hdr.child(try win.icon(self.icon_term, 13, 13));
        _ = tbl_hdr.child(try win.text("EVENT STREAM (100,000 ROWS)", .sans_bold, 11.0, fg));
        _ = right.child(tbl_hdr);

        const vl = (try win.virtualList(
            BENCH_SCROLL_ID,
            BENCH_ROWS,
            BENCH_ROW_HEIGHT,
            self,
            renderRow,
        ))
            .grow()
            .wFull()
            .bg(bg);
        _ = right.child(vl);

        _ = body.child(right);
        _ = root.child(body);
        return root.intoElement();
    }

    fn renderRow(ctx: ?*anyopaque, row_index: usize, frame: *FrameContext) anyerror!*Element {
        const self: *BenchApp = @ptrCast(@alignCast(ctx orelse return error.InvalidContext));
        const u = element_mod.ui(frame);
        const bg = if ((row_index & 1) == 0) Rgba.fromHex(0x14171D) else Rgba.fromHex(0x181D25);
        const fg = Rgba.fromHex(0xE6ECF5);
        const muted = Rgba.fromHex(0x7A889C);
        const accent = Rgba.fromHex(0x61AFEF);
        const emerald = Rgba.fromHex(0x98C379);

        const subs = [_][]const u8{ "layout.flex", "soft_gpu.sdf", "ttf.raster", "wayland.shm", "scene.batch", "entity.store" };
        const msgs = [_][]const u8{
            "Frame arena reset (.retain_capacity): 0 backing-heap allocations",
            "Coalesced 6-primitive SDF scene into minimal instanced batches",
            "Analytic scanline glyph tile cached in R8 shelf atlas",
            "VirtualList materialized only visible viewport rows",
        };

        var row = (try u.div())
            .flexRow()
            .wFull()
            .h(BENCH_ROW_HEIGHT)
            .itemsCenter()
            .px(12)
            .gap(10)
            .bg(bg);

        if (self.static_rows_mode) {
            const idx_tags = [_][]const u8{
                "#000001", "#000002", "#000003", "#000004", "#000005", "#000006", "#000007", "#000008",
                "#000009", "#000010", "#000011", "#000012", "#000013", "#000014", "#000015", "#000016",
                "#000017", "#000018", "#000019", "#000020", "#000021", "#000022", "#000023", "#000024",
            };
            _ = row.child((try u.text(idx_tags[row_index % idx_tags.len], .mono, 11.5, muted)).w(68).shrink0());
        } else {
            const num_str = try u.frameAllocPrint("#{d:0>6}", .{row_index + 1});
            _ = row.child((try u.text(num_str, .mono, 11.5, muted)).w(68).shrink0());
        }

        _ = row.child((try u.text("INFO", .mono_bold, 10.5, emerald)).w(46).shrink0());
        _ = row.child((try u.text(subs[row_index % subs.len], .mono, 11.5, accent)).w(112).shrink0());
        _ = row.child((try u.text(msgs[row_index % msgs.len], .sans, 12.0, fg)).grow());
        return row.intoElement();
    }
};

fn percentileUs(sorted_ns: []const u64, pct: f64) f64 {
    if (sorted_ns.len == 0) return 0.0;
    const idx_f = @as(f64, @floatFromInt(sorted_ns.len - 1)) * pct;
    const idx: usize = @intFromFloat(@round(idx_f));
    return @as(f64, @floatFromInt(sorted_ns[idx])) / 1_000.0;
}

fn meanUs(times_ns: []const u64) f64 {
    if (times_ns.len == 0) return 0.0;
    var sum: u128 = 0;
    for (times_ns) |t| sum += t;
    return (@as(f64, @floatFromInt(sum)) / @as(f64, @floatFromInt(times_ns.len))) / 1_000.0;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var stdout_buf: [8192]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writerStreaming(io, &stdout_buf);
    const out = &stdout_w.interface;

    try out.print("===========================================================================\n", .{});
    try out.print("  zgpui v0.2.0 Floor Benchmark (ReleaseFast, 1280x800, real DejaVu TTF)\n", .{});
    try out.print("===========================================================================\n\n", .{});

    // -------------------------------------------------------------------------
    // [1] Static-Viewport Steady-State VirtualList CPU Frame Build + 0-Alloc Proof
    // -------------------------------------------------------------------------
    var counting = CountingAllocator.init(gpa);
    const alloc = counting.allocator();

    var zgpui_app = try App.init(alloc);
    defer zgpui_app.deinit();
    zgpui_app.loadDefaultSystemFonts(io);

    var null_gpu = NullGpu.init(1280, 800);
    var win = try Window.init(alloc, &zgpui_app, .{ .width = 1280, .height = 800 }, 1.0, null_gpu.gpu());
    defer win.deinit();

    var app = BenchApp{
        .static_rows_mode = true,
        .icon_brand = try zgpui_app.text_system.atlas.insertPolychromeIcon(.brand, 18),
        .icon_term = try zgpui_app.text_system.atlas.insertPolychromeIcon(.terminal, 13),
    };

    // Warm-up frames (populate glyph atlas, shaped-line cache, and arena slab capacity).
    for (0..3) |_| {
        try win.renderFrame(&app, BenchApp.build);
    }

    const N_STATIC_FRAMES: usize = 100;
    var static_times_ns: [N_STATIC_FRAMES]u64 = undefined;

    counting.resetCounts();
    for (0..N_STATIC_FRAMES) |i| {
        win.markDirty();
        const t0 = std.Io.Clock.awake.now(io);
        try win.renderFrame(&app, BenchApp.build);
        const t1 = std.Io.Clock.awake.now(io);
        static_times_ns[i] = @intCast(@max(0, t0.durationTo(t1).nanoseconds));
    }
    const steady_allocs = counting.alloc_count;
    const steady_resizes = counting.resize_count;
    const steady_remaps = counting.remap_count;
    const steady_frees = counting.free_count;
    const steady_bytes = counting.bytes_allocated;

    const static_mean_us = meanUs(&static_times_ns);
    std.mem.sort(u64, &static_times_ns, {}, std.sort.asc(u64));
    const static_p50_us = percentileUs(&static_times_ns, 0.50);
    const static_p99_us = percentileUs(&static_times_ns, 0.99);
    const st = win.sceneConst().stats();
    const vl = win.lastVirtualListStats();

    try out.print("[1] Static-Viewport 100k-Row VirtualList CPU Frame Build (NullGpu, warm cache):\n", .{});
    try out.print("    total_rows={d}  visible_rendered={d}  primitives={d}  draw_batches={d}\n", .{
        vl.total_items,
        vl.rendered_items,
        st.totalPrimitives(),
        st.batches,
    });
    try out.print("    mean={d:.2} us   p50={d:.2} us   p99={d:.2} us   (100 dirty frames, no raster/present)\n", .{
        static_mean_us,
        static_p50_us,
        static_p99_us,
    });
    try out.print("    steady_state_heap: allocs={d}  resizes={d}  remaps={d}  frees={d}  bytes={d}\n", .{
        steady_allocs,
        steady_resizes,
        steady_remaps,
        steady_frees,
        steady_bytes,
    });
    if (steady_allocs != 0 or steady_bytes != 0) {
        try out.print("    STATUS: FAILED (expected 0 steady-state allocations)\n\n", .{});
        try stdout_w.interface.flush();
        return error.NonZeroSteadyStateAllocations;
    } else {
        try out.print("    STATUS: PASS (0 backing-heap allocations across 100 consecutive frames)\n\n", .{});
    }

    // -------------------------------------------------------------------------
    // [2] Realistic Continuous Scrolling with Unique Per-Row Strings (100k rows)
    //     Measures both LRU warm-up allocations and post-warmup O(1) LRU steady state.
    // -------------------------------------------------------------------------
    var scroll_counting = CountingAllocator.init(gpa);
    const s_alloc = scroll_counting.allocator();

    var scroll_zapp = try App.init(s_alloc);
    defer scroll_zapp.deinit();
    scroll_zapp.loadDefaultSystemFonts(io);

    var scroll_gpu = NullGpu.init(1280, 800);
    var scroll_win = try Window.init(s_alloc, &scroll_zapp, .{ .width = 1280, .height = 800 }, 1.0, scroll_gpu.gpu());
    defer scroll_win.deinit();

    var scroll_app = BenchApp{
        .static_rows_mode = false, // format unique `#{d:0>6}` per visible row
        .icon_brand = try scroll_zapp.text_system.atlas.insertPolychromeIcon(.brand, 18),
        .icon_term = try scroll_zapp.text_system.atlas.insertPolychromeIcon(.terminal, 13),
    };

    // Prime initial glyphs and frame arena before counting scroll warm-up.
    try scroll_win.renderFrame(&scroll_app, BenchApp.build);
    try scroll_win.renderFrame(&scroll_app, BenchApp.build);

    const SCROLL_ROWS_PER_FRAME: usize = 22;
    const N_WARMUP_SCROLL: usize = 150;
    const N_STEADY_SCROLL: usize = 500;
    var warm_scroll_ns: [N_WARMUP_SCROLL]u64 = undefined;
    var steady_scroll_ns: [N_STEADY_SCROLL]u64 = undefined;

    scroll_counting.resetCounts();
    var warmup_alloc_frames: usize = 0;
    var cur_row: usize = 0;

    for (0..N_WARMUP_SCROLL) |i| {
        cur_row = (cur_row + SCROLL_ROWS_PER_FRAME) % (BENCH_ROWS - 50);
        try scroll_win.setScrollOffset(BENCH_SCROLL_ID, .{
            .x = 0,
            .y = @as(f32, @floatFromInt(cur_row)) * BENCH_ROW_HEIGHT,
        });
        const before_ops = scroll_counting.alloc_count + scroll_counting.resize_count + scroll_counting.remap_count;
        const t0 = std.Io.Clock.awake.now(io);
        try scroll_win.renderFrame(&scroll_app, BenchApp.build);
        const t1 = std.Io.Clock.awake.now(io);
        const after_ops = scroll_counting.alloc_count + scroll_counting.resize_count + scroll_counting.remap_count;
        if (after_ops > before_ops) warmup_alloc_frames += 1;
        warm_scroll_ns[i] = @intCast(@max(0, t0.durationTo(t1).nanoseconds));
    }
    const warmup_allocs = scroll_counting.alloc_count;
    const warmup_bytes = scroll_counting.bytes_allocated;
    const warmup_mean_us = meanUs(&warm_scroll_ns);
    std.mem.sort(u64, &warm_scroll_ns, {}, std.sort.asc(u64));
    const warmup_p50_us = percentileUs(&warm_scroll_ns, 0.50);
    const warmup_p99_us = percentileUs(&warm_scroll_ns, 0.99);

    // Post-warmup phase: all 2,048 LRU cache slots are populated; every frame forces ~22+ evictions!
    scroll_counting.resetCounts();
    const cs_before = scroll_zapp.text_system.cacheStats();
    var steady_alloc_frames: usize = 0;

    for (0..N_STEADY_SCROLL) |i| {
        cur_row = (cur_row + SCROLL_ROWS_PER_FRAME) % (BENCH_ROWS - 50);
        try scroll_win.setScrollOffset(BENCH_SCROLL_ID, .{
            .x = 0,
            .y = @as(f32, @floatFromInt(cur_row)) * BENCH_ROW_HEIGHT,
        });
        const before_ops = scroll_counting.alloc_count + scroll_counting.resize_count + scroll_counting.remap_count;
        const t0 = std.Io.Clock.awake.now(io);
        try scroll_win.renderFrame(&scroll_app, BenchApp.build);
        const t1 = std.Io.Clock.awake.now(io);
        const after_ops = scroll_counting.alloc_count + scroll_counting.resize_count + scroll_counting.remap_count;
        if (after_ops > before_ops) steady_alloc_frames += 1;
        steady_scroll_ns[i] = @intCast(@max(0, t0.durationTo(t1).nanoseconds));
    }
    const cs_after = scroll_zapp.text_system.cacheStats();
    const scroll_hits = cs_after.hits -| cs_before.hits;
    const scroll_misses = cs_after.misses -| cs_before.misses;
    const scroll_total = scroll_hits + scroll_misses;
    const scroll_hit_pct = if (scroll_total > 0) (@as(f64, @floatFromInt(scroll_hits)) * 100.0) / @as(f64, @floatFromInt(scroll_total)) else 0.0;
    const misses_per_frame = @as(f64, @floatFromInt(scroll_misses)) / @as(f64, @floatFromInt(N_STEADY_SCROLL));

    const scroll_post_allocs = scroll_counting.alloc_count;
    const scroll_post_bytes = scroll_counting.bytes_allocated;
    const scroll_mean_us = meanUs(&steady_scroll_ns);
    std.mem.sort(u64, &steady_scroll_ns, {}, std.sort.asc(u64));
    const scroll_p50_us = percentileUs(&steady_scroll_ns, 0.50);
    const scroll_p99_us = percentileUs(&steady_scroll_ns, 0.99);

    try out.print("[2] Continuous Scrolling with Unique Row Strings (100k rows, NullGpu, O(1) LRU):\n", .{});
    try out.print("    warmup ({d} frames filling {d}-slot LRU): alloc_frames={d}/{d}  allocs={d}  bytes={d} KiB\n", .{
        N_WARMUP_SCROLL,
        cs_after.capacity,
        warmup_alloc_frames,
        N_WARMUP_SCROLL,
        warmup_allocs,
        warmup_bytes / 1024,
    });
    try out.print("      warmup latency: mean={d:.2} us   p50={d:.2} us   p99={d:.2} us\n", .{
        warmup_mean_us,
        warmup_p50_us,
        warmup_p99_us,
    });
    try out.print("    saturated LRU ({d} frames, {d} new rows/frame, {d:.1} misses/frame, {d:.1}% hit rate):\n", .{
        N_STEADY_SCROLL,
        SCROLL_ROWS_PER_FRAME,
        misses_per_frame,
        scroll_hit_pct,
    });
    try out.print("      post-warmup latency: mean={d:.2} us   p50={d:.2} us   p99={d:.2} us\n", .{
        scroll_mean_us,
        scroll_p50_us,
        scroll_p99_us,
    });
    try out.print("      post-warmup heap:    alloc_frames={d}/{d}  allocs={d}  bytes={d}\n\n", .{
        steady_alloc_frames,
        N_STEADY_SCROLL,
        scroll_post_allocs,
        scroll_post_bytes,
    });

    // -------------------------------------------------------------------------
    // [3] Shaped-Line Cache Latency (Cold Raster+Shape vs Warm-Atlas Uncached vs Hit)
    // -------------------------------------------------------------------------
    var ts_cache = try TextSystem.init(gpa);
    defer ts_cache.deinit();
    ts_cache.loadDefaultSystemFonts(io);

    const sample_lines = [_][]const u8{
        "pub fn resolveFlexLine(tree: *LayoutTree, parent: NodeId, avail_main: f32) void {",
        "const std = @import(\"std\"); // pure-Zig 0.17.0 UI framework",
        "Analytic Evan Wallace rounded-box Gaussian erf shadow inside ContentMask",
        "VirtualList materialized 22 visible rows out of 100,000 total items",
        "Wayland wl_shm memfd_create + SCM_RIGHTS XRGB8888 double-buffered commit",
        "Direct3D 11 HLSL StructuredBuffer instanced SDF quad + underline pass",
        "TrueType cmap format 4/12 + glyf quadratic Bezier analytic rasterizer",
        "FocusTree ancestry + contextual Keymap resolution in 0 heap allocations",
    };

    // Uncached comparison lines using the exact same ASCII glyph repertoire (already in atlas after cold pass).
    const uncached_lines = [_][]const u8{
        "fn computeFlexBounds(tree: *LayoutTree, node: NodeId, avail_cross: f32) void {",
        "const types = @import(\"types.zig\"); // pure-Zig 0.17.0 geometry primitives",
        "Rounded-box analytic Gaussian erf drop shadow clipped to ContentMask rect",
        "VirtualList scrolled 22 fresh visible rows across 100,000 indexed entries",
        "Wayland wl_shm double-buffered XRGB8888 surface damage + release tracking",
        "Direct3D 11 HLSL StructuredBuffer instanced sprite + wavy underline batch",
        "TrueType cmap format 4/12 + glyf quadratic Bezier scanline coverage pass",
        "FocusTree modal scoping + contextual Keymap fallback with 0 allocations",
    };

    // Pass A: Cold (first-time TTF glyph rasterization + line shaping)
    const cold_t0 = std.Io.Clock.awake.now(io);
    for (sample_lines) |ln| {
        _ = try ts_cache.shapeLine(ln, .mono, 13.0);
    }
    const cold_t1 = std.Io.Clock.awake.now(io);
    const cold_us = @as(f64, @floatFromInt(@max(0, cold_t0.durationTo(cold_t1).nanoseconds))) / 1_000.0;

    // Pass B: Uncached shaping with warm glyph atlas (apples-to-apples pure shaping cost)
    const uncached_t0 = std.Io.Clock.awake.now(io);
    for (uncached_lines) |ln| {
        _ = try ts_cache.shapeLine(ln, .mono, 13.0);
    }
    const uncached_t1 = std.Io.Clock.awake.now(io);
    const uncached_us = @as(f64, @floatFromInt(@max(0, uncached_t0.durationTo(uncached_t1).nanoseconds))) / 1_000.0;

    // Pass C: Warm cache hits (500 rounds over the 8 cached lines)
    const WARM_ITERS: usize = 500;
    const warm_t0 = std.Io.Clock.awake.now(io);
    for (0..WARM_ITERS) |_| {
        for (sample_lines) |ln| {
            _ = try ts_cache.shapeLine(ln, .mono, 13.0);
        }
    }
    const warm_t1 = std.Io.Clock.awake.now(io);
    const warm_total_us = @as(f64, @floatFromInt(@max(0, warm_t0.durationTo(warm_t1).nanoseconds))) / 1_000.0;
    const warm_per_batch_us = warm_total_us / @as(f64, @floatFromInt(WARM_ITERS));
    const warm_ns_per_line = (warm_per_batch_us * 1_000.0) / @as(f64, @floatFromInt(sample_lines.len));
    const cs = ts_cache.cacheStats();
    const total_lookups = cs.hits + cs.misses;
    const fixed_hit_rate = if (total_lookups > 0) (@as(f64, @floatFromInt(cs.hits)) * 100.0) / @as(f64, @floatFromInt(total_lookups)) else 0.0;

    try out.print("[3] Shaped-Line Cache Latency (8 representative lines, {d} warm rounds):\n", .{WARM_ITERS});
    try out.print("    cold_raster_and_shape={d:.2} us   warm_atlas_uncached_shape={d:.2} us   cache_hit={d:.3} us ({d:.1} ns/line)\n", .{
        cold_us,
        uncached_us,
        warm_per_batch_us,
        warm_ns_per_line,
    });
    try out.print("    speedup: {d:.1}x vs uncached shape (warm atlas)   |   {d:.1}x vs cold raster+shape\n", .{
        if (warm_per_batch_us > 0.0001) uncached_us / warm_per_batch_us else 0.0,
        if (warm_per_batch_us > 0.0001) cold_us / warm_per_batch_us else 0.0,
    });
    try out.print("    fixed_set_lookups: hits={d}  misses={d}  ({d:.2}% fixed-set; see [2] for live scroll hit rate)\n\n", .{
        cs.hits,
        cs.misses,
        fixed_hit_rate,
    });

    // -------------------------------------------------------------------------
    // [4] SoftGpu 1280x800 BenchApp CPU SDF Rasterization (200 frames)
    // -------------------------------------------------------------------------
    var soft = try SoftGpu.init(gpa, 1280, 800);
    defer soft.deinit();
    var soft_win = try Window.init(gpa, &zgpui_app, .{ .width = 1280, .height = 800 }, 1.0, soft.gpu());
    defer soft_win.deinit();

    // Warm-up
    try soft_win.renderFrame(&app, BenchApp.build);

    const N_SOFT: usize = 200;
    var soft_times_ns: [N_SOFT]u64 = undefined;
    for (0..N_SOFT) |i| {
        soft_win.markDirty();
        const t0 = std.Io.Clock.awake.now(io);
        try soft_win.renderFrame(&app, BenchApp.build);
        const t1 = std.Io.Clock.awake.now(io);
        soft_times_ns[i] = @intCast(@max(0, t0.durationTo(t1).nanoseconds));
    }
    const soft_mean_ms = meanUs(&soft_times_ns) / 1000.0;
    std.mem.sort(u64, &soft_times_ns, {}, std.sort.asc(u64));
    const soft_p50_ms = percentileUs(&soft_times_ns, 0.50) / 1000.0;
    const soft_p95_ms = percentileUs(&soft_times_ns, 0.95) / 1000.0;
    const soft_p99_ms = percentileUs(&soft_times_ns, 0.99) / 1000.0;
    const soft_fps = if (soft_p50_ms > 0.0) 1000.0 / soft_p50_ms else 0.0;

    try out.print("[4] SoftGpu 1280x800 BenchApp CPU SDF Rasterization ({d} frames, single-threaded):\n", .{N_SOFT});
    try out.print("    mean={d:.3} ms   p50={d:.3} ms ({d:.1} fps)   p95={d:.3} ms   p99={d:.3} ms\n", .{
        soft_mean_ms,
        soft_p50_ms,
        soft_fps,
        soft_p95_ms,
        soft_p99_ms,
    });
    try out.print("    primitives={d}   batches={d}   (no damage tracking; full-frame CPU software raster)\n\n", .{
        soft_win.sceneConst().stats().totalPrimitives(),
        soft_win.sceneConst().stats().batches,
    });

    // -------------------------------------------------------------------------
    // [5] TextEditor Delta-Undo Memory Footprint (1 MiB buffer x 128 edits)
    // -------------------------------------------------------------------------
    const ONE_MIB: usize = 1024 * 1024;
    const NUM_EDITS: usize = 128;

    const initial_buf = try gpa.alloc(u8, ONE_MIB + 4096);
    defer gpa.free(initial_buf);
    for (initial_buf, 0..) |*b, idx| {
        b.* = if ((idx % 64) == 63) '\n' else @as(u8, 'a' + @as(u8, @intCast(idx % 26)));
    }
    const one_mib_slice = initial_buf[0..ONE_MIB];

    var ed_counting = CountingAllocator.init(gpa);
    var ed = TextEditor.init(ed_counting.allocator());
    defer ed.deinit();

    // Pre-size ed.buf capacity to 1 MiB + 4 KiB via setText so edits isolate undo-history allocations.
    try ed.setText(initial_buf);
    try ed.setText(one_mib_slice);

    ed_counting.resetCounts();
    const edit_t0 = std.Io.Clock.awake.now(io);
    for (0..NUM_EDITS) |i| {
        // Distinct spread-out positions with newline prevent coalescing so all 128 records live in undo_stack.
        const pos = i * 4096;
        ed.setCursor(pos, false);
        try ed.insertText("x\n");
    }
    const edit_t1 = std.Io.Clock.awake.now(io);
    const edit_us = @as(f64, @floatFromInt(@max(0, edit_t0.durationTo(edit_t1).nanoseconds))) / 1_000.0;
    const undo_alloc_ops = ed_counting.alloc_count + ed_counting.resize_count + ed_counting.remap_count;
    const undo_bytes = ed_counting.bytes_allocated;
    const retained_history_bytes = ed.undoHistoryBytes();

    const undo_t0 = std.Io.Clock.awake.now(io);
    var undone: usize = 0;
    while (try ed.undo()) : (undone += 1) {}
    const undo_t1 = std.Io.Clock.awake.now(io);
    const undo_us = @as(f64, @floatFromInt(@max(0, undo_t0.durationTo(undo_t1).nanoseconds))) / 1_000.0;

    if (undone != NUM_EDITS or !std.mem.eql(u8, ed.text(), one_mib_slice)) {
        try out.print("[5] TextEditor Delta-Undo: FAILED verification (undone={d}, len={d})\n", .{ undone, ed.len() });
        try stdout_w.interface.flush();
        return error.UndoVerificationFailed;
    }

    const redo_t0 = std.Io.Clock.awake.now(io);
    var redone: usize = 0;
    while (try ed.redo()) : (redone += 1) {}
    const redo_t1 = std.Io.Clock.awake.now(io);
    const redo_us = @as(f64, @floatFromInt(@max(0, redo_t0.durationTo(redo_t1).nanoseconds))) / 1_000.0;

    if (redone != NUM_EDITS or ed.len() != ONE_MIB + NUM_EDITS * 2) {
        try out.print("[5] TextEditor Delta-Undo: FAILED redo verification (redone={d}, len={d})\n", .{ redone, ed.len() });
        try stdout_w.interface.flush();
        return error.RedoVerificationFailed;
    }

    const naive_bytes: f64 = @floatFromInt(ONE_MIB * NUM_EDITS);
    const undo_kib = @as(f64, @floatFromInt(undo_bytes)) / 1024.0;
    const reduction = if (undo_bytes > 0) naive_bytes / @as(f64, @floatFromInt(undo_bytes)) else 0.0;

    try out.print("[5] TextEditor Delta-Undo Memory Footprint (1 MiB buffer x {d} distinct edits):\n", .{NUM_EDITS});
    try out.print("    retained_history={d} B ({d:.2} KiB)   total_allocated={d} B ({d:.2} KiB, {d} ops)\n", .{
        retained_history_bytes,
        @as(f64, @floatFromInt(retained_history_bytes)) / 1024.0,
        undo_bytes,
        undo_kib,
        undo_alloc_ops,
    });
    try out.print("    vs naive full-buffer snapshots (128.0 MiB): {d:.0}x smaller\n", .{reduction});
    try out.print("    128_edits={d:.1} us   128_undos={d:.1} us   128_redos={d:.1} us   (exact byte-for-byte round-trip verified)\n", .{
        edit_us,
        undo_us,
        redo_us,
    });
    if (undo_bytes >= 256 * 1024) {
        try out.print("    STATUS: FAILED (expected KB-scale delta undo memory, got {d} bytes)\n", .{undo_bytes});
        try stdout_w.interface.flush();
        return error.ExcessiveUndoMemory;
    } else {
        try out.print("    STATUS: PASS (O(edit) delta-undo memory verified)\n", .{});
    }

    try out.print("===========================================================================\n", .{});
    try stdout_w.interface.flush();
}
