const std = @import("std");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");
const gpu_mod = @import("gpu.zig");
const focus_mod = @import("focus.zig");
const text_mod = @import("text.zig");
const app_mod = @import("app.zig");
const frame_mod = @import("frame.zig");
const element_mod = @import("element.zig");
const window_mod = @import("window.zig");

pub const Bounds = types.Bounds;
pub const BoxShadow = types.BoxShadow;
pub const ChromeHit = types.ChromeHit;
pub const CursorStyle = types.CursorStyle;
pub const FontId = types.FontId;
pub const InputEvent = types.InputEvent;
pub const Key = types.Key;
pub const KeyModifiers = types.KeyModifiers;
pub const Keystroke = types.Keystroke;
pub const MouseButton = types.MouseButton;
pub const Point = types.Point;
pub const Rgba = types.Rgba;
pub const Size = types.Size;
pub const WindowHandle = types.WindowHandle;

pub const NullGpu = gpu_mod.NullGpu;
pub const SceneStats = scene_mod.SceneStats;
pub const FrameStats = gpu_mod.FrameStats;
pub const TextSystem = text_mod.TextSystem;
pub const App = app_mod.App;
pub const FrameContext = frame_mod.FrameContext;
pub const Window = window_mod.Window;

/// Instrumentation allocator wrapping any backing allocator to verify 0 steady-state allocations.
pub const CountingAllocator = struct {
    backing: std.mem.Allocator,
    alloc_count: usize = 0,
    resize_count: usize = 0,
    remap_count: usize = 0,
    free_count: usize = 0,
    bytes_allocated: usize = 0,
    live_bytes: usize = 0,
    peak_bytes: usize = 0,

    pub fn init(backing: std.mem.Allocator) CountingAllocator {
        return .{ .backing = backing };
    }

    pub fn resetCounts(self: *CountingAllocator) void {
        self.alloc_count = 0;
        self.resize_count = 0;
        self.remap_count = 0;
        self.free_count = 0;
        self.bytes_allocated = 0;
    }

    pub fn totalOps(self: *const CountingAllocator) usize {
        return self.alloc_count + self.resize_count + self.remap_count + self.free_count;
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
        const res = self.backing.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.alloc_count += 1;
        self.bytes_allocated += len;
        self.live_bytes += len;
        if (self.live_bytes > self.peak_bytes) self.peak_bytes = self.live_bytes;
        return res;
    }

    fn resizeImpl(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const ok = self.backing.rawResize(memory, alignment, new_len, ret_addr);
        if (ok) {
            self.resize_count += 1;
            if (new_len >= memory.len) {
                const delta = new_len - memory.len;
                self.bytes_allocated += delta;
                self.live_bytes += delta;
                if (self.live_bytes > self.peak_bytes) self.peak_bytes = self.live_bytes;
            } else {
                self.live_bytes -|= (memory.len - new_len);
            }
        }
        return ok;
    }

    fn remapImpl(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const res = self.backing.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        self.remap_count += 1;
        if (new_len >= memory.len) {
            const delta = new_len - memory.len;
            self.bytes_allocated += delta;
            self.live_bytes += delta;
            if (self.live_bytes > self.peak_bytes) self.peak_bytes = self.live_bytes;
        } else {
            self.live_bytes -|= (memory.len - new_len);
        }
        return res;
    }

    fn freeImpl(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(memory, alignment, ret_addr);
        self.free_count += 1;
        self.live_bytes -|= memory.len;
    }
};

/// Deterministic headless test harness wrapping `App` + `NullGpu` + `Window`.
/// Boxes `App` and `NullGpu` so `TestWindow` can be safely moved by value without dangling pointers.
pub const TestWindow = struct {
    allocator: std.mem.Allocator,
    app: *App,
    owns_app: bool = true,
    null_gpu: *NullGpu,
    window: Window,

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32) !TestWindow {
        return initWithScale(allocator, width, height, 1.0);
    }

    pub fn initWithScale(allocator: std.mem.Allocator, width: u32, height: u32, scale_factor: f32) !TestWindow {
        const owned_app = try allocator.create(App);
        errdefer allocator.destroy(owned_app);
        owned_app.* = try App.init(allocator);
        errdefer owned_app.deinit();

        const ng = try allocator.create(NullGpu);
        errdefer allocator.destroy(ng);
        ng.* = NullGpu.init(width, height);

        const win = try Window.init(
            allocator,
            owned_app,
            .{ .width = @floatFromInt(width), .height = @floatFromInt(height) },
            scale_factor,
            ng.gpu(),
        );

        return .{
            .allocator = allocator,
            .app = owned_app,
            .owns_app = true,
            .null_gpu = ng,
            .window = win,
        };
    }

    /// Create a headless `TestWindow` attached to an externally owned shared `App` (for multi-window tests).
    pub fn initWithSharedApp(
        allocator: std.mem.Allocator,
        shared_app: *App,
        width: u32,
        height: u32,
        scale_factor: f32,
    ) !TestWindow {
        const ng = try allocator.create(NullGpu);
        errdefer allocator.destroy(ng);
        ng.* = NullGpu.init(width, height);

        const win = try Window.init(
            allocator,
            shared_app,
            .{ .width = @floatFromInt(width), .height = @floatFromInt(height) },
            scale_factor,
            ng.gpu(),
        );

        return .{
            .allocator = allocator,
            .app = shared_app,
            .owns_app = false,
            .null_gpu = ng,
            .window = win,
        };
    }

    pub fn deinit(self: *TestWindow) void {
        self.window.deinit();
        if (self.owns_app) {
            self.app.deinit();
            self.allocator.destroy(self.app);
        }
        self.allocator.destroy(self.null_gpu);
    }

    pub fn textSystem(self: *TestWindow) *TextSystem {
        return &self.app.text_system;
    }

    pub fn renderFrame(self: *TestWindow, ctx: anytype, comptime build_fn: anytype) !void {
        try self.window.renderFrame(ctx, build_fn);
    }

    pub fn renderFrameIfDirty(self: *TestWindow, ctx: anytype, comptime build_fn: anytype) !bool {
        return self.window.renderFrameIfDirty(ctx, build_fn);
    }

    pub fn moveTo(self: *TestWindow, x: f32, y: f32) !void {
        _ = try self.window.dispatchInput(.{
            .mouse_move = .{ .pos = .{ .x = x, .y = y } },
        });
    }

    pub fn clickAt(self: *TestWindow, x: f32, y: f32) !void {
        const pt = Point{ .x = x, .y = y };
        _ = try self.window.dispatchInput(.{ .mouse_move = .{ .pos = pt } });
        _ = try self.window.dispatchInput(.{ .mouse_down = .{ .pos = pt, .button = .left } });
        _ = try self.window.dispatchInput(.{ .mouse_up = .{ .pos = pt, .button = .left } });
    }

    pub fn rightClickAt(self: *TestWindow, x: f32, y: f32) !void {
        const pt = Point{ .x = x, .y = y };
        _ = try self.window.dispatchInput(.{ .mouse_move = .{ .pos = pt } });
        _ = try self.window.dispatchInput(.{ .mouse_down = .{ .pos = pt, .button = .right } });
        _ = try self.window.dispatchInput(.{ .mouse_up = .{ .pos = pt, .button = .right } });
    }

    pub fn scrollAt(self: *TestWindow, x: f32, y: f32, dy: f32) !void {
        try self.scrollAtXY(x, y, 0.0, dy);
    }

    pub fn scrollAtXY(self: *TestWindow, x: f32, y: f32, dx: f32, dy: f32) !void {
        _ = try self.window.dispatchInput(.{
            .scroll_wheel = .{
                .pos = .{ .x = x, .y = y },
                .delta_x = dx,
                .delta_y = dy,
            },
        });
    }

    pub fn pressKey(self: *TestWindow, keystroke: Keystroke) !bool {
        return self.window.dispatchInput(.{ .key_down = keystroke });
    }

    pub fn typeText(self: *TestWindow, str: []const u8) !bool {
        return self.window.dispatchInput(.{ .text_input = str });
    }

    pub fn resize(self: *TestWindow, width: u32, height: u32, scale_factor: f32) !void {
        _ = try self.window.dispatchInput(.{
            .resize = .{
                .size = .{ .width = @floatFromInt(width), .height = @floatFromInt(height) },
                .scale_factor = scale_factor,
            },
        });
    }

    pub fn hitTestChrome(self: *const TestWindow, x: f32, y: f32) ChromeHit {
        return self.window.hitTestChrome(.{ .x = x, .y = y });
    }

    pub fn sceneStats(self: *const TestWindow) SceneStats {
        return self.window.frame.scene.stats();
    }

    pub fn gpuStats(self: *const TestWindow) FrameStats {
        return self.null_gpu.gpu().stats();
    }

    pub fn dumpGolden(self: *const TestWindow, allocator: std.mem.Allocator) ![]u8 {
        return self.window.frame.scene.dumpGolden(allocator);
    }
};

pub const TestApp = TestWindow;

// ============================================================================
// Built-in Verification Tests (Zero Steady-State Allocs, 100k VirtualList, Input)
// ============================================================================

test "zero steady-state frame allocations on frame N >= 2" {
    var counting = CountingAllocator.init(std.testing.allocator);
    var app = try TestWindow.init(counting.allocator(), 1280, 800);
    defer app.deinit();

    const State = struct {
        clicks: u32 = 0,
        fn onClick(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.clicks += 1;
        }
        fn build(self: *@This(), win: *Window) !element_mod.Div {
            const root = (try win.div())
                .flexCol()
                .wFull()
                .hFull()
                .bg(Rgba.fromHex(0x14171D))
                .p(12)
                .gap(8);

            const header = (try win.div())
                .flexRow()
                .h(36)
                .px(12)
                .itemsCenter()
                .justifyBetween()
                .bg(Rgba.fromHex(0x1B2028))
                .rounded(6)
                .border(1, Rgba.fromHex(0x2D3542))
                .child(try win.text("zgpui Workbench", .sans_bold, 14, Rgba.white))
                .child((try win.div())
                .id(7)
                .px(10)
                .py(4)
                .bg(Rgba.fromHex(0x61AFEF))
                .rounded(4)
                .onClick(self, onClick)
                .child(try win.text("Action", .sans, 12, Rgba.black)));

            const body = (try win.div())
                .flexRow()
                .grow()
                .gap(8)
                .child((try win.div())
                .w(240)
                .shrink0()
                .bg(Rgba.fromHex(0x1B2028))
                .rounded(6)
                .p(8)
                .child((try win.text("Explorer", .sans_bold, 13, Rgba.fromHex(0xABB2BF))).wavyUnderline(Rgba.fromHex(0xE06C75))))
                .child((try win.div())
                .grow()
                .bgGradient(Rgba.fromHex(0x1B2028), Rgba.fromHex(0x14171D))
                .rounded(6)
                .shadow(.{})
                .p(12)
                .child(try win.text("const zgpui = true;", .mono, 13, Rgba.fromHex(0x98C379))));

            return root.child(header).child(body);
        }
    };

    var state = State{};

    // Frame 1: warms glyph atlas, shaped-line cache, scene buffers, layout tree, and frame arena.
    try app.renderFrame(&state, State.build);
    try std.testing.expect(app.sceneStats().totalPrimitives() > 0);
    try std.testing.expect(!app.window.isDirty());

    // Idle check: renderFrameIfDirty must skip completely when clean (0% idle CPU).
    counting.resetCounts();
    try std.testing.expect(!try app.renderFrameIfDirty(&state, State.build));
    try std.testing.expectEqual(@as(usize, 0), counting.totalOps());

    // Frames 2..20: force redraws and verify ZERO backing-heap allocations/resizes/remaps/frees!
    for (0..19) |_| {
        app.window.markDirty();
        try app.renderFrame(&state, State.build);
        try std.testing.expectEqual(@as(usize, 0), counting.alloc_count);
        try std.testing.expectEqual(@as(usize, 0), counting.remap_count);
        try std.testing.expectEqual(@as(usize, 0), counting.resize_count);
        try std.testing.expectEqual(@as(usize, 0), counting.free_count);
    }

    try std.testing.expectEqual(@as(u64, 20), app.gpuStats().frame_index);
}

test "100,000-row VirtualList paints < 40 rows and routes click to row #54,321" {
    var app = try TestWindow.init(std.testing.allocator, 800, 600);
    defer app.deinit();

    const ListApp = struct {
        const SCROLL_ID: u64 = 0x564C_0001;
        const ROW_H: f32 = 24.0;
        const TOTAL_ROWS: usize = 100_000;

        clicked_row: ?u64 = null,
        click_count: u32 = 0,
        render_item_calls: usize = 0,

        fn onRowClick(raw_ctx: ?*anyopaque, ev: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.clicked_row = ev.element_id;
            self.click_count += 1;
        }

        fn renderRow(raw_ctx: ?*anyopaque, row_index: usize, frame: *FrameContext) !*element_mod.Element {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.render_item_calls += 1;
            const u = element_mod.ui(frame);
            const label = try u.frameAllocPrint("Row #{d}", .{row_index});
            const row_bg = if (row_index % 2 == 0) Rgba.fromHex(0x1B2028) else Rgba.fromHex(0x202630);
            const row = (try u.div())
                .id(row_index)
                .flexRow()
                .wFull()
                .h(ROW_H)
                .px(12)
                .itemsCenter()
                .bg(row_bg)
                .onClick(self, onRowClick)
                .child(try u.text(label, .mono, 12, Rgba.white));
            return row.intoElement();
        }

        fn build(self: *@This(), win: *Window) !element_mod.Div {
            // 60px top header + 540px virtual list viewport.
            return (try win.div())
                .flexCol()
                .wFull()
                .hFull()
                .bg(Rgba.fromHex(0x14171D))
                .child((try win.div()).h(60).shrink0().bg(Rgba.fromHex(0x1B2028)))
                .child((try win.virtualList(SCROLL_ID, TOTAL_ROWS, ROW_H, self, renderRow))
                .grow()
                .bg(Rgba.fromHex(0x14171D)));
        }
    };

    var list_app = ListApp{};

    // Frame 1 at scroll_y = 0.
    try app.renderFrame(&list_app, ListApp.build);
    try std.testing.expect(list_app.render_item_calls > 0 and list_app.render_item_calls < 40);
    try std.testing.expectEqual(@as(usize, 100_000), app.window.lastVirtualListStats().total_items);
    try std.testing.expect(app.window.lastVirtualListStats().rendered_items < 40);

    // Jump scroll so row #54,321 sits 120px below the top of the VirtualList (at screen y = 60 + 120 = 180..204).
    const target_row: usize = 54_321;
    const target_scroll_y: f32 = @as(f32, @floatFromInt(target_row)) * ListApp.ROW_H - 120.0;
    try app.window.setScrollOffset(ListApp.SCROLL_ID, .{ .x = 0, .y = target_scroll_y });

    list_app.render_item_calls = 0;
    try app.renderFrame(&list_app, ListApp.build);
    try std.testing.expect(list_app.render_item_calls > 0 and list_app.render_item_calls < 40);
    try std.testing.expect(app.window.lastVirtualListStats().first_visible <= target_row);
    try std.testing.expect(app.window.lastVirtualListStats().end_visible > target_row);

    // Click inside the top header (outside clipped VirtualList bounds) -> must NOT hit any row!
    try app.clickAt(200, 30);
    try std.testing.expectEqual(@as(?u64, null), list_app.clicked_row);

    // Click right on row #54,321 (y = 60 + 120 + 12 = 192)!
    try app.clickAt(200, 192);
    try std.testing.expectEqual(@as(?u64, target_row), list_app.clicked_row);
    try std.testing.expectEqual(@as(u32, 1), list_app.click_count);

    // Scroll wheel smoothly advances scroll offset by +48px (2 rows).
    try app.scrollAt(200, 200, 48.0);
    try std.testing.expectApproxEqAbs(target_scroll_y + 48.0, app.window.scrollOffset(ListApp.SCROLL_ID).y, 0.01);
}

test "overlay blocks underlying clicks, hover transitions fire, and contextual keymap dispatches" {
    var app = try TestWindow.init(std.testing.allocator, 800, 600);
    defer app.deinit();

    const act_toggle = focus_mod.ActionId.fromName("workbench::toggle_palette");
    const ws_focus = try app.window.focus.createHandleWithOptions(.{ .context = "Workspace" });
    const ed_focus = try app.window.focus.createHandleWithOptions(.{ .parent = ws_focus, .context = "Editor" });
    _ = app.window.focus.focus(ed_focus);
    try app.window.keymap.bind("Workspace", .{
        .key = .char,
        .codepoint = 'k',
        .modifiers = .{ .ctrl = true },
    }, act_toggle);

    const ModalApp = struct {
        show_modal: bool = false,
        under_clicks: u32 = 0,
        modal_clicks: u32 = 0,
        backdrop_clicks: u32 = 0,
        hover_enters: u32 = 0,
        hover_leaves: u32 = 0,
        typed_len: usize = 0,

        fn onAction(raw_ctx: ?*anyopaque, action: focus_mod.ActionId, _: *Window) bool {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            if (action == focus_mod.ActionId.fromName("workbench::toggle_palette")) {
                self.show_modal = !self.show_modal;
                return true;
            }
            return false;
        }

        fn onText(raw_ctx: ?*anyopaque, txt: []const u8, _: *Window) bool {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.typed_len += txt.len;
            return true;
        }

        fn onUnderClick(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.under_clicks += 1;
        }

        fn onModalClick(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.modal_clicks += 1;
        }

        fn onBackdropClick(raw_ctx: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.backdrop_clicks += 1;
            self.show_modal = false;
        }

        fn onHover(raw_ctx: ?*anyopaque, ev: frame_mod.HoverEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            if (ev.hovered) self.hover_enters += 1 else self.hover_leaves += 1;
        }

        fn build(self: *@This(), win: *Window) !element_mod.Div {
            const root = (try win.div())
                .flexCol()
                .wFull()
                .hFull()
                .child((try win.div())
                .id(10)
                .w(200)
                .h(100)
                .bg(Rgba.fromHex(0x232A35))
                .onClick(self, onUnderClick)
                .onHover(self, onHover));

            if (self.show_modal) {
                const card = (try win.div())
                    .id(20)
                    .w(400)
                    .h(200)
                    .bg(Rgba.fromHex(0x1B2028))
                    .rounded(8)
                    .shadow(.{})
                    .onClick(self, onModalClick);
                _ = root.child((try win.overlay())
                    .zIndex(100)
                    .centered()
                    .onBackdropClick(self, onBackdropClick)
                    .child(card));
            }
            return root;
        }
    };

    var m_app = ModalApp{};
    app.window.setActionHandler(&m_app, ModalApp.onAction);
    app.window.setTextInputHandler(&m_app, ModalApp.onText);

    try app.renderFrame(&m_app, ModalApp.build);

    // Hover enter & leave on underlying box (0..200, 0..100).
    try app.moveTo(50, 50);
    try std.testing.expectEqual(@as(u32, 1), m_app.hover_enters);
    try app.moveTo(500, 500);
    try std.testing.expectEqual(@as(u32, 1), m_app.hover_leaves);

    // Click underlying box when modal is closed.
    try app.clickAt(50, 50);
    try std.testing.expectEqual(@as(u32, 1), m_app.under_clicks);

    // Trigger Ctrl+K via contextual keymap bubbling from Editor -> Workspace!
    try std.testing.expect(try app.pressKey(.{
        .key = .char,
        .codepoint = 'K',
        .modifiers = .{ .ctrl = true },
    }));
    try std.testing.expect(m_app.show_modal);
    try app.renderFrame(&m_app, ModalApp.build);

    // Click inside modal card (centered 400x200 in 800x600 => x=200..600, y=200..400).
    try app.clickAt(400, 300);
    try std.testing.expectEqual(@as(u32, 1), m_app.modal_clicks);
    try std.testing.expectEqual(@as(u32, 0), m_app.backdrop_clicks);

    // Click at (50, 50) while modal is open -> hits backdrop, NOT underlying button!
    try app.clickAt(50, 50);
    try std.testing.expectEqual(@as(u32, 1), m_app.under_clicks); // unchanged!
    try std.testing.expectEqual(@as(u32, 1), m_app.backdrop_clicks);
    try std.testing.expect(!m_app.show_modal);

    // Text input dispatch.
    try std.testing.expect(try app.typeText("hello"));
    try std.testing.expectEqual(@as(usize, 5), m_app.typed_len);
}

// ============================================================================
// v0.1.1 Hardening Pass Regression Tests (All 4 Core HIGHs + MEDs + LOWs)
// ============================================================================

test "HIGH #1: 20 nested AnchoredOverlays lay out, hit-test, and paint with 0 UAF" {
    var app = try TestWindow.init(std.testing.allocator, 800, 600);
    defer app.deinit();

    const NestedApp = struct {
        outer_clicks: u32 = 0,
        inner_clicks: u32 = 0,
        depth: usize = 20,

        fn onOuterClick(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.outer_clicks += 1;
        }

        fn onInnerClick(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.inner_clicks += 1;
        }

        fn buildLayer(self: *@This(), win: *Window, level: usize) anyerror!element_mod.AnchoredOverlay {
            var card = (try win.div())
                .id(1000 + level)
                .w(240)
                .h(120)
                .bg(Rgba.fromHex(0x1B2028));
            if (level == 0) {
                card = card.onClick(self, onOuterClick);
            } else if (level + 1 == self.depth) {
                card = card.onClick(self, onInnerClick);
            }
            if (level + 1 < self.depth) {
                const child_ov = try self.buildLayer(win, level + 1);
                card = card.child(child_ov);
            }
            return (try win.overlay()).zIndex(@intCast(100 + level)).centered().child(card);
        }

        fn build(self: *@This(), win: *Window) !element_mod.Div {
            return (try win.div())
                .wFull()
                .hFull()
                .child(try self.buildLayer(win, 0));
        }
    };

    var st = NestedApp{};
    try app.renderFrame(&st, NestedApp.build);

    // Every nested overlay beyond initial capacity (8) must be queued, laid out, and painted.
    try std.testing.expectEqual(@as(usize, 20), app.window.frame.deferred_overlays.items.len);
    for (app.window.frame.deferred_overlays.items) |ov| {
        const ov_el: *element_mod.Element = @ptrCast(@alignCast(ov.ptr));
        const rb = ov_el.kind.overlay.resolved_content_bounds;
        try std.testing.expectApproxEqAbs(@as(f32, 240.0), rb.size.width, 0.01);
        try std.testing.expectApproxEqAbs(@as(f32, 120.0), rb.size.height, 0.01);
    }

    // Center click must hit ONLY the innermost nested overlay (depth 19), NOT the outer overlay!
    try app.clickAt(400, 300);
    try std.testing.expectEqual(@as(u32, 1), st.inner_clicks);
    try std.testing.expectEqual(@as(u32, 0), st.outer_clicks);
}

test "HIGH #2: frame-arena hitbox click & hover-leave ctx survive endFrame across multi-chunk growth" {
    var app = try TestWindow.init(std.testing.allocator, 800, 600);
    defer app.deinit();

    const ArenaCtx = struct {
        magic: u32,
        out_clicks: *u32,
        out_leaves: *u32,
        out_enters: *u32,
        out_seen_magic: *u32,
    };

    const ArenaApp = struct {
        show_box: bool = true,
        clicks: u32 = 0,
        enters: u32 = 0,
        leaves: u32 = 0,
        seen_magic: u32 = 0,

        fn onClick(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const c: *ArenaCtx = @ptrCast(@alignCast(raw.?));
            c.out_seen_magic.* = c.magic;
            c.out_clicks.* += 1;
        }

        fn onHover(raw: ?*anyopaque, ev: frame_mod.HoverEvent, _: *FrameContext) void {
            const c: *ArenaCtx = @ptrCast(@alignCast(raw.?));
            c.out_seen_magic.* = c.magic;
            if (ev.hovered) c.out_enters.* += 1 else c.out_leaves.* += 1;
        }

        fn build(self: *@This(), win: *Window) !element_mod.Div {
            // Allocate > 128 KiB to force multi-chunk arena allocation beyond prewarm slab!
            _ = try win.frameAllocator().alloc(u8, 200 * 1024);

            var root = (try win.div()).wFull().hFull();
            if (self.show_box) {
                const ctx = try win.frameAllocator().create(ArenaCtx);
                ctx.* = .{
                    .magic = 0xCAFE_BABE,
                    .out_clicks = &self.clicks,
                    .out_leaves = &self.leaves,
                    .out_enters = &self.enters,
                    .out_seen_magic = &self.seen_magic,
                };
                // Allocate another chunk after ctx so single-chunk retention would have freed ctx's chunk!
                _ = try win.frameAllocator().alloc(u8, 200 * 1024);
                root = root.child((try win.div())
                    .id(77)
                    .w(200)
                    .h(100)
                    .bg(Rgba.fromHex(0x61AFEF))
                    .onClick(ctx, onClick)
                    .onHover(ctx, onHover));
            }
            return root;
        }
    };

    var st = ArenaApp{};
    try app.renderFrame(&st, ArenaApp.build);

    // Clicking after endFrame() must dereference the arena-allocated ctx cleanly (0 UAF!).
    try app.clickAt(50, 50);
    try std.testing.expectEqual(@as(u32, 1), st.clicks);
    try std.testing.expectEqual(@as(u32, 1), st.enters);
    try std.testing.expectEqual(@as(u32, 0xCAFE_BABE), st.seen_magic);

    // Re-render without the hovered box while overflowing the second arena: hover-leave
    // must still read Frame 1's arena-allocated ctx cleanly from the previous double-buffered arena!
    st.show_box = false;
    st.seen_magic = 0;
    try app.renderFrame(&st, ArenaApp.build);
    try std.testing.expectEqual(@as(u32, 1), st.leaves);
    try std.testing.expectEqual(@as(u32, 0xCAFE_BABE), st.seen_magic);
}

test "HIGH #3: stable click & hover identity prevent HitboxId misfire and misrouted hover-leave across re-renders" {
    var app = try TestWindow.init(std.testing.allocator, 800, 600);
    defer app.deinit();

    const ReorderApp = struct {
        insert_prefix: bool = false,
        a_clicks: u32 = 0,
        b_clicks: u32 = 0,
        a_enters: u32 = 0,
        a_leaves: u32 = 0,
        x_enters: u32 = 0,
        x_leaves: u32 = 0,

        fn onClickCounter(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const p: *u32 = @ptrCast(@alignCast(raw.?));
            p.* += 1;
        }

        fn onHoverA(raw: ?*anyopaque, ev: frame_mod.HoverEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            if (ev.hovered) self.a_enters += 1 else self.a_leaves += 1;
        }

        fn onHoverX(raw: ?*anyopaque, ev: frame_mod.HoverEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            if (ev.hovered) self.x_enters += 1 else self.x_leaves += 1;
        }

        fn build(self: *@This(), win: *Window) !element_mod.Div {
            var root = (try win.div()).flexRow().wFull().hFull();
            if (self.insert_prefix) {
                // Inserted at x=0..100, shifting every subsequent HitboxId by +1!
                root = root.child((try win.div())
                    .id(1)
                    .w(100)
                    .h(100)
                    .onClick(&self.a_clicks, onClickCounter)
                    .onHover(self, onHoverX));
            }
            // A sits at x=0..100 (or 100..200 when prefix inserted), B sits next to it.
            root = root.child((try win.div())
                .id(10)
                .w(100)
                .h(100)
                .onClick(&self.a_clicks, onClickCounter)
                .onHover(self, onHoverA));
            root = root.child((try win.div())
                .id(20)
                .w(100)
                .h(100)
                .onClick(&self.b_clicks, onClickCounter));
            return root;
        }
    };

    var st = ReorderApp{};
    try app.renderFrame(&st, ReorderApp.build);

    // 1. Press on B (x=150), re-render inserting prefix X so A takes B's old HitboxId, release on A (x=150):
    //    MUST NOT fire a click on A!
    _ = try app.window.dispatchInput(.{ .mouse_down = .{ .pos = .{ .x = 150, .y = 50 }, .button = .left } });
    st.insert_prefix = true;
    try app.renderFrame(&st, ReorderApp.build);
    _ = try app.window.dispatchInput(.{ .mouse_up = .{ .pos = .{ .x = 150, .y = 50 }, .button = .left } });
    try std.testing.expectEqual(@as(u32, 0), st.a_clicks);
    try std.testing.expectEqual(@as(u32, 0), st.b_clicks);

    // 2. Press on B (now at x=250), re-render removing prefix so B shifts back to x=150, release on B (x=150):
    //    Stable element_id (20) MUST allow click on B to succeed!
    _ = try app.window.dispatchInput(.{ .mouse_down = .{ .pos = .{ .x = 250, .y = 50 }, .button = .left } });
    st.insert_prefix = false;
    try app.renderFrame(&st, ReorderApp.build);
    _ = try app.window.dispatchInput(.{ .mouse_up = .{ .pos = .{ .x = 150, .y = 50 }, .button = .left } });
    try std.testing.expectEqual(@as(u32, 1), st.b_clicks);
    try std.testing.expectEqual(@as(u32, 0), st.a_clicks);

    // 3. Hover A (at x=50), insert prefix X before A (shifts A to x=150):
    //    After X replaces A under (50, 50), A leaves once and X enters once (0 spurious leaves on X!).
    st.a_enters = 0;
    st.a_leaves = 0;
    st.x_enters = 0;
    st.x_leaves = 0;
    try app.moveTo(50, 50);
    try std.testing.expectEqual(@as(u32, 1), st.a_enters);
    try std.testing.expectEqual(@as(u32, 0), st.a_leaves);
    st.insert_prefix = true;
    try app.renderFrame(&st, ReorderApp.build);
    try std.testing.expectEqual(@as(u32, 1), st.a_leaves);
    try std.testing.expectEqual(@as(u32, 1), st.x_enters);
    try std.testing.expectEqual(@as(u32, 0), st.x_leaves);

    // 4. Anonymous (element_id == 0) click & hover targets with distinct ctx must also never misfire on reorder!
    const AnonReorderApp = struct {
        add_prefix: bool = false,
        a_clicks: u32 = 0,
        b_clicks: u32 = 0,

        fn onClick(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const p: *u32 = @ptrCast(@alignCast(raw.?));
            p.* += 1;
        }
        fn build(self: *@This(), win: *Window) !element_mod.Div {
            var root = (try win.div()).flexRow().wFull().hFull();
            if (self.add_prefix) {
                root = root.child((try win.div()).w(100).h(100).onClick(&self.a_clicks, onClick));
            }
            root = root.child((try win.div()).w(100).h(100).onClick(&self.a_clicks, onClick));
            root = root.child((try win.div()).w(100).h(100).onClick(&self.b_clicks, onClick));
            return root;
        }
    };
    var anon_app = try TestWindow.init(std.testing.allocator, 800, 600);
    defer anon_app.deinit();
    var as = AnonReorderApp{};
    try anon_app.renderFrame(&as, AnonReorderApp.build);
    _ = try anon_app.window.dispatchInput(.{ .mouse_down = .{ .pos = .{ .x = 150, .y = 50 }, .button = .left } });
    as.add_prefix = true;
    try anon_app.renderFrame(&as, AnonReorderApp.build);
    // Release on A (which now holds B's old HitboxId): must NOT fire A!
    _ = try anon_app.window.dispatchInput(.{ .mouse_up = .{ .pos = .{ .x = 150, .y = 50 }, .button = .left } });
    try std.testing.expectEqual(@as(u32, 0), as.a_clicks);
    try std.testing.expectEqual(@as(u32, 0), as.b_clicks);
    // Press on B (now x=250), remove prefix so B moves back to x=150, release on B -> fires B!
    _ = try anon_app.window.dispatchInput(.{ .mouse_down = .{ .pos = .{ .x = 250, .y = 50 }, .button = .left } });
    as.add_prefix = false;
    try anon_app.renderFrame(&as, AnonReorderApp.build);
    _ = try anon_app.window.dispatchInput(.{ .mouse_up = .{ .pos = .{ .x = 150, .y = 50 }, .button = .left } });
    try std.testing.expectEqual(@as(u32, 1), as.b_clicks);
    try std.testing.expectEqual(@as(u32, 0), as.a_clicks);

    // Also test W5 exact scenario: A stays under cursor while an off-cursor prefix X shifts HitboxIds!
    const HoverShiftApp = struct {
        add_x: bool = false,
        a_enters: u32 = 0,
        a_leaves: u32 = 0,
        x_enters: u32 = 0,
        x_leaves: u32 = 0,

        fn onA(raw: ?*anyopaque, ev: frame_mod.HoverEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            if (ev.hovered) self.a_enters += 1 else self.a_leaves += 1;
        }
        fn onX(raw: ?*anyopaque, ev: frame_mod.HoverEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            if (ev.hovered) self.x_enters += 1 else self.x_leaves += 1;
        }
        fn build(self: *@This(), win: *Window) !element_mod.Div {
            var root = (try win.div()).wFull().hFull();
            if (self.add_x) {
                root = root.child((try win.div()).absolute().left(0).top(0).w(50).h(50).onHover(self, onX));
            }
            root = root.child((try win.div()).absolute().left(200).top(200).w(100).h(100).onHover(self, onA));
            return root;
        }
    };
    var app2 = try TestWindow.init(std.testing.allocator, 800, 600);
    defer app2.deinit();
    var hs = HoverShiftApp{};
    try app2.renderFrame(&hs, HoverShiftApp.build);
    try app2.moveTo(250, 250);
    try std.testing.expectEqual(@as(u32, 1), hs.a_enters);
    hs.add_x = true;
    try app2.renderFrame(&hs, HoverShiftApp.build);
    try app2.moveTo(260, 260);
    try std.testing.expectEqual(@as(u32, 1), hs.a_enters);
    try std.testing.expectEqual(@as(u32, 0), hs.a_leaves);
    try std.testing.expectEqual(@as(u32, 0), hs.x_enters);
    try std.testing.expectEqual(@as(u32, 0), hs.x_leaves);
    try app2.moveTo(500, 500);
    try std.testing.expectEqual(@as(u32, 1), hs.a_leaves);
    try std.testing.expectEqual(@as(u32, 0), hs.x_leaves);
}

test "HIGH #4: stacked modal z-bands (100 vs 101), zIndex(maxInt(i32)), and hover-bleed occlusion" {
    var app = try TestWindow.init(std.testing.allocator, 800, 600);
    defer app.deinit();

    const StackApp = struct {
        lower_card_clicks: u32 = 0,
        top_backdrop_clicks: u32 = 0,
        max_z_clicks: u32 = 0,
        use_max_z: bool = false,
        under_btn_hb: types.HitboxId = .none,

        fn onLower(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.lower_card_clicks += 1;
        }
        fn onTopBackdrop(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.top_backdrop_clicks += 1;
        }
        fn onMaxZ(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.max_z_clicks += 1;
        }

        fn build(self: *@This(), win: *Window) !element_mod.Div {
            const under_btn = (try win.div())
                .id(5)
                .w(200)
                .h(100)
                .bg(Rgba.fromHex(0x112233))
                .hoverBg(Rgba.fromHex(0xFF0000));

            const lower_card = (try win.div())
                .id(10)
                .w(400)
                .h(200)
                .bg(Rgba.fromHex(0x222222))
                .onClick(self, onLower);

            const top_card = (try win.div())
                .id(20)
                .w(200)
                .h(60)
                .bg(Rgba.fromHex(0x333333))
                .onClick(self, onMaxZ);

            var root = (try win.div())
                .wFull()
                .hFull()
                .child(under_btn)
                .child((try win.overlay()).zIndex(100).centered().child(lower_card));

            if (self.use_max_z) {
                root = root.child((try win.overlay())
                    .zIndex(std.math.maxInt(i32))
                    .topCenter(0)
                    .onBackdropClick(self, onTopBackdrop)
                    .child(top_card));
            } else {
                root = root.child((try win.overlay())
                    .zIndex(101)
                    .topCenter(0)
                    .onBackdropClick(self, onTopBackdrop)
                    .child(top_card));
            }
            return root;
        }
    };

    var st = StackApp{};
    try app.renderFrame(&st, StackApp.build);

    // Cursor over underlying hoverBg button (50, 50) while modal backdrop covers it:
    // hover MUST NOT bleed through the opaque modal backdrop!
    try app.moveTo(50, 50);
    try app.renderFrame(&st, StackApp.build);
    for (app.window.sceneConst().quads.items) |q| {
        // Underlying button quad is at (0,0,200,100); its background must remain 0x112233, not hover red 0xFF0000!
        if (q.bounds.size.width == 200 and q.bounds.size.height == 100) {
            try std.testing.expect(q.background.r < 0.2);
        }
    }

    // Click center (400, 300): hits overlay B's backdrop (z=101), NOT overlay A's card (z=100)!
    try app.clickAt(400, 300);
    try std.testing.expectEqual(@as(u32, 1), st.top_backdrop_clicks);
    try std.testing.expectEqual(@as(u32, 0), st.lower_card_clicks);

    // zIndex(std.math.maxInt(i32)) must NEVER panic on integer overflow!
    st.use_max_z = true;
    try app.renderFrame(&st, StackApp.build);
    try app.clickAt(400, 30);
    try std.testing.expectEqual(@as(u32, 1), st.max_z_clicks);
    try app.clickAt(400, 300);
    try std.testing.expectEqual(@as(u32, 2), st.top_backdrop_clicks);
    try std.testing.expectEqual(@as(u32, 0), st.lower_card_clicks);
}

test "MED: scroll inner content_bounds clamp, nested chaining, boundary clean dirty, auto scroll ID namespace" {
    var app = try TestWindow.init(std.testing.allocator, 600, 400);
    defer app.deinit();

    // 1. M1: padding+border inner content_bounds scroll clamping (h=100, p=12 -> view_h=76, child=300 -> max=224).
    const PadScrollApp = struct {
        const SID: u64 = 555;
        fn build(_: *@This(), win: *Window) !element_mod.Div {
            return (try win.div())
                .wFull()
                .hFull()
                .child((try win.div())
                .scrollId(SID)
                .overflowScroll()
                .flexCol()
                .w(200)
                .h(100)
                .p(12)
                .child((try win.div()).h(300).shrink0()));
        }
    };
    var psa = PadScrollApp{};
    try app.renderFrame(&psa, PadScrollApp.build);
    try app.scrollAt(50, 50, 10000.0);
    try std.testing.expectApproxEqAbs(@as(f32, 224.0), app.window.scrollOffset(PadScrollApp.SID).y, 0.01);

    // Boundary no-op scroll must NOT mark window dirty (0% idle CPU).
    app.window.clearDirty();
    try app.scrollAt(50, 50, 100.0);
    try std.testing.expect(!app.window.isDirty());

    // 2. M6: Nested scroll chaining when inner container cannot scroll further.
    const ChainApp = struct {
        const OUTER_ID: u64 = 701;
        const INNER_ID: u64 = 702;
        fn build(_: *@This(), win: *Window) !element_mod.Div {
            const inner = (try win.div())
                .scrollId(INNER_ID)
                .overflowScroll()
                .flexCol()
                .w(200)
                .h(100)
                .shrink0()
                .child((try win.div()).h(50).shrink0());
            const outer = (try win.div())
                .scrollId(OUTER_ID)
                .overflowScroll()
                .flexCol()
                .w(250)
                .h(200)
                .child(inner)
                .child((try win.div()).h(400).shrink0());
            return (try win.div()).wFull().hFull().child(outer);
        }
    };
    var ca = ChainApp{};
    try app.renderFrame(&ca, ChainApp.build);
    try app.scrollAt(50, 50, 40.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), app.window.scrollOffset(ChainApp.INNER_ID).y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 40.0), app.window.scrollOffset(ChainApp.OUTER_ID).y, 0.01);

    // 3. M2: Auto-generated scroll IDs use high-bit namespace and never collide with user element_id=1..N.
    const NamespaceApp = struct {
        fn build(_: *@This(), win: *Window) !element_mod.Div {
            return (try win.div())
                .flexRow()
                .wFull()
                .hFull()
                .child((try win.div())
                .overflowScroll()
                .flexCol()
                .w(150)
                .h(100)
                .child((try win.div()).h(300).shrink0()))
                .child((try win.div())
                .id(2)
                .overflowScroll()
                .flexCol()
                .w(150)
                .h(100)
                .child((try win.div()).h(300).shrink0()));
        }
    };
    var na = NamespaceApp{};
    try app.renderFrame(&na, NamespaceApp.build);
    try app.scrollAt(50, 50, 40.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), app.window.scrollOffset(2).y, 0.01);
}

test "MED: keymap decline bubbles to parent/global, modal/rendered Tab trap, cursor style, layout overflow & VirtualList partial row" {
    var app = try TestWindow.init(std.testing.allocator, 800, 600);
    defer app.deinit();

    // 1. M4: Keymap decline bubbling (Editor declines Esc -> Workspace accepts Esc; both decline -> global).
    const act_ed = focus_mod.ActionId.fromName("ed::clear");
    const act_ws = focus_mod.ActionId.fromName("ws::close");
    const act_gl = focus_mod.ActionId.fromName("global::cancel");

    const ws_f = try app.window.focus.createHandleWithOptions(.{ .context = "Workspace", .tab_stop = false });
    const ed_f = try app.window.focus.createHandleWithOptions(.{ .parent = ws_f, .context = "Editor", .tab_index = 1 });
    const unrendered_f = try app.window.focus.createHandleWithOptions(.{ .parent = ws_f, .context = "Hidden", .tab_index = 2 });
    const modal_f1 = try app.window.focus.createHandleWithOptions(.{ .parent = ws_f, .context = "Modal", .tab_index = 1 });
    const modal_f2 = try app.window.focus.createHandleWithOptions(.{ .parent = ws_f, .context = "Modal", .tab_index = 2 });

    const esc: Keystroke = .{ .key = .escape };
    try app.window.keymap.bind(null, esc, act_gl);
    try app.window.keymap.bind("Workspace", esc, act_ws);
    try app.window.keymap.bind("Editor", esc, act_ed);

    const KeyApp = struct {
        ed_accepts: bool = false,
        ws_accepts: bool = true,
        ed_calls: u32 = 0,
        ws_calls: u32 = 0,
        gl_calls: u32 = 0,
        show_modal: bool = false,
        ed_focus: types.FocusId,
        m1_focus: types.FocusId,
        m2_focus: types.FocusId,

        fn onAction(raw: ?*anyopaque, act: focus_mod.ActionId, _: *Window) bool {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            if (act == focus_mod.ActionId.fromName("ed::clear")) {
                self.ed_calls += 1;
                return self.ed_accepts;
            }
            if (act == focus_mod.ActionId.fromName("ws::close")) {
                self.ws_calls += 1;
                return self.ws_accepts;
            }
            if (act == focus_mod.ActionId.fromName("global::cancel")) {
                self.gl_calls += 1;
                return true;
            }
            return false;
        }

        fn dummyClick(_: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {}

        fn build(self: *@This(), win: *Window) !element_mod.Div {
            var root = (try win.div())
                .wFull()
                .hFull()
                .child((try win.div())
                .w(200)
                .h(80)
                .focusable(self.ed_focus)
                .onClick(self, dummyClick));
            if (self.show_modal) {
                const card = (try win.div())
                    .flexCol()
                    .w(300)
                    .h(160)
                    .child((try win.div()).w(100).h(40).focusable(self.m1_focus))
                    .child((try win.div()).w(100).h(40).focusable(self.m2_focus));
                root = root.child((try win.overlay()).zIndex(100).centered().child(card));
            }
            return root;
        }
    };

    var ka = KeyApp{ .ed_focus = ed_f, .m1_focus = modal_f1, .m2_focus = modal_f2 };
    app.window.setActionHandler(&ka, KeyApp.onAction);
    _ = app.window.focus.focus(ed_f);

    try std.testing.expect(try app.pressKey(esc));
    try std.testing.expectEqual(@as(u32, 1), ka.ed_calls);
    try std.testing.expectEqual(@as(u32, 1), ka.ws_calls);
    try std.testing.expectEqual(@as(u32, 0), ka.gl_calls);

    ka.ws_accepts = false;
    try std.testing.expect(try app.pressKey(esc));
    try std.testing.expectEqual(@as(u32, 1), ka.gl_calls);

    // 2. M5: Rendered-only & modal-trapped Tab navigation + currentCursorStyle().
    try app.renderFrame(&ka, KeyApp.build);
    try app.moveTo(50, 40);
    try std.testing.expectEqual(types.CursorStyle.pointer, app.window.currentCursorStyle());
    try app.moveTo(500, 500);
    try std.testing.expectEqual(types.CursorStyle.arrow, app.window.currentCursorStyle());

    // Only ed_f is rendered (unrendered_f is NOT rendered -> Tab must NEVER jump to unrendered_f!).
    app.window.focus.blur();
    _ = try app.pressKey(.{ .key = .tab });
    try std.testing.expectEqual(ed_f, app.window.focus.focusedId());
    _ = try app.pressKey(.{ .key = .tab });
    try std.testing.expectEqual(ed_f, app.window.focus.focusedId());
    try std.testing.expect(app.window.focus.focusedId() != unrendered_f);

    // Open modal -> Tab must trap strictly between modal_f1 and modal_f2!
    ka.show_modal = true;
    try app.renderFrame(&ka, KeyApp.build);
    _ = try app.pressKey(.{ .key = .tab });
    try std.testing.expectEqual(modal_f1, app.window.focus.focusedId());
    _ = try app.pressKey(.{ .key = .tab });
    try std.testing.expectEqual(modal_f2, app.window.focus.focusedId());
    _ = try app.pressKey(.{ .key = .tab });
    try std.testing.expectEqual(modal_f1, app.window.focus.focusedId());

    // 3. L5: FocusTree recycles destroyed slots without unbounded growth or stale handle aliasing.
    const tmp_base_len = app.window.focus.nodes.items.len;
    var stale: types.FocusId = .none;
    for (0..100) |_| {
        const h = try app.window.focus.createHandle();
        stale = h;
        app.window.focus.destroyHandle(h);
    }
    try std.testing.expect(app.window.focus.nodes.items.len <= tmp_base_len + 1);
    try std.testing.expect(!app.window.focus.focus(stale));

    // 4. M3 + L1 + L2: Layout automatic min-size for overflow:scroll, flex-grow < 1, negative margin sums.
    const layout_mod = @import("layout.zig");
    var lt = layout_mod.LayoutTree.init(std.testing.allocator);
    defer lt.deinit();

    // M3: Column overflow:scroll h=100 holding 10 leaves of intrinsic height 16 (default flex_shrink=1).
    const sc_col = try lt.addContainer(.{
        .flex_direction = .column,
        .overflow = .scroll,
        .width = .{ .px = 200 },
        .height = .{ .px = 100 },
    });
    var first_leaf: layout_mod.NodeId = .none;
    for (0..10) |idx| {
        const lf = try lt.addLeaf(.{}, .{ .width = 100, .height = 16 });
        if (idx == 0) first_leaf = lf;
        try lt.appendChild(sc_col, lf);
    }
    lt.compute(sc_col, .{ .width = 200, .height = 100 });
    try std.testing.expectApproxEqAbs(@as(f32, 16.0), lt.bounds(first_leaf).size.height, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 160.0), lt.layout(sc_col).content_size.height, 0.01);

    // L1: flex_grow = 0.5 in 100px row gets 50px (CSS §9.7 Step 4c).
    lt.clearRetainingCapacity();
    const g_row = try lt.addContainer(.{ .flex_direction = .row, .width = .{ .px = 100 }, .height = .{ .px = 20 } });
    const g_child = try lt.addLeaf(.{ .flex_grow = 0.5 }, Size.zero);
    try lt.appendChild(g_row, g_child);
    lt.compute(g_row, .{ .width = 100, .height = 20 });
    try std.testing.expectApproxEqAbs(@as(f32, 50.0), lt.bounds(g_child).size.width, 0.01);

    // L2: Negative margins accumulate signed before clamping.
    lt.clearRetainingCapacity();
    const m_row = try lt.addContainer(.{
        .flex_direction = .row,
        .justify_content = .center,
        .width = .{ .px = 200 },
        .height = .{ .px = 40 },
    });
    const ma = try lt.addLeaf(.{ .width = .{ .px = 10 }, .margin = .{ .left = -50 } }, Size.zero);
    const mb = try lt.addLeaf(.{ .width = .{ .px = 100 } }, Size.zero);
    try lt.appendChild(m_row, ma);
    try lt.appendChild(m_row, mb);
    lt.compute(m_row, .{ .width = 200, .height = 40 });
    try std.testing.expectApproxEqAbs(@as(f32, 20.0), lt.bounds(ma).origin.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 30.0), lt.bounds(mb).origin.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 60.0), lt.layout(m_row).content_size.width, 0.01);

    // 5. L3: VirtualList with overscan(0) and unaligned scroll_y=12 over 48px viewport renders 3 rows [0,3).
    const VlApp = struct {
        fn renderRow(_: ?*anyopaque, _: usize, frame: *FrameContext) !*element_mod.Element {
            return (try element_mod.div(frame.frameAllocator())).wFull().h(24).intoElement();
        }
        fn build(_: *@This(), win: *Window) !element_mod.Div {
            return (try win.div())
                .w(200)
                .h(48)
                .child((try win.virtualList(909, 20, 24.0, null, renderRow)).overscan(0).scrollOffsetY(12.0).wFull().hFull());
        }
    };
    var vla = VlApp{};
    try app.renderFrame(&vla, VlApp.build);
    try std.testing.expectEqual(@as(usize, 0), app.window.lastVirtualListStats().first_visible);
    try std.testing.expectEqual(@as(usize, 3), app.window.lastVirtualListStats().end_visible);
    try std.testing.expectEqual(@as(usize, 3), app.window.lastVirtualListStats().rendered_items);

    // 6. L8: Duplicate Div.child(x).child(x) never loops forever.
    const DupApp = struct {
        fn build(_: *@This(), win: *Window) !element_mod.Div {
            const x = (try win.div()).w(20).h(20);
            return (try win.div()).wFull().hFull().child(x).child(x);
        }
    };
    var da = DupApp{};
    try app.renderFrame(&da, DupApp.build);

    // 7. M7 (scroll hover refresh) + L6 (destroyed focus handle bubbles click to live focusable ancestor).
    const ScrollHoverApp = struct {
        const SID: u64 = 4242;
        fn renderRow(_: ?*anyopaque, row_index: usize, frame: *FrameContext) !*element_mod.Element {
            return (try element_mod.div(frame.frameAllocator())).id(100 + row_index).wFull().h(24).hoverBg(Rgba.fromHex(0x334455)).intoElement();
        }
        fn build(_: *@This(), win: *Window) !element_mod.Div {
            return (try win.div())
                .w(200)
                .h(120)
                .child((try win.virtualList(SID, 50, 24.0, null, renderRow)).wFull().hFull());
        }
    };
    var sha = ScrollHoverApp{};
    try app.renderFrame(&sha, ScrollHoverApp.build);
    try app.moveTo(50, 12);
    try std.testing.expect(app.window.isElementHovered(100));
    // Scroll down 2 rows (48px) and re-render without moving mouse -> row 102 is now hovered, NOT row 100!
    try app.scrollAt(50, 12, 48.0);
    try app.renderFrame(&sha, ScrollHoverApp.build);
    try std.testing.expect(!app.window.isElementHovered(100));
    try std.testing.expect(app.window.isElementHovered(102));

    // L6: Destroyed child focus handle must not stop click from focusing a live focusable ancestor.
    const parent_f = try app.window.focus.createHandle();
    const dead_child_f = try app.window.focus.createHandle();
    const DeadFocusApp = struct {
        pf: types.FocusId,
        cf: types.FocusId,
        fn build(self: *@This(), win: *Window) !element_mod.Div {
            return (try win.div())
                .w(200)
                .h(100)
                .focusable(self.pf)
                .child((try win.div()).w(200).h(100).focusable(self.cf));
        }
    };
    var dfa = DeadFocusApp{ .pf = parent_f, .cf = dead_child_f };
    try app.renderFrame(&dfa, DeadFocusApp.build);
    app.window.focus.blur();
    app.window.focus.destroyHandle(dead_child_f);
    try app.clickAt(50, 50);
    try std.testing.expectEqual(parent_f, app.window.focus.focusedId());
}

// ============================================================================
// v0.2.0 Decoupling Tests (Multi-Window Mixed-DPI Shared App + Chrome Drag Regions)
// ============================================================================

test "v0.2.0: multi-window mixed-DPI (1.0x + 2.0x) shared App with zero cache thrashing" {
    var shared_app = try App.init(std.testing.allocator);
    defer shared_app.deinit();

    var win_1x = try TestWindow.initWithSharedApp(std.testing.allocator, &shared_app, 640, 480, 1.0);
    defer win_1x.deinit();
    var win_2x = try TestWindow.initWithSharedApp(std.testing.allocator, &shared_app, 640, 480, 2.0);
    defer win_2x.deinit();

    const Counter = struct { label: []const u8 };
    const ent = try shared_app.entities.create(Counter, .{ .label = "Hello Multi-DPI" });

    const View = struct {
        ent_id: @TypeOf(ent),
        fn build(self: *@This(), win: *Window) !element_mod.Div {
            const txt = win.entitiesConst().get(self.ent_id).?.label;
            return (try win.div())
                .flexCol()
                .wFull()
                .hFull()
                .p(16)
                .bg(Rgba.fromHex(0x14171D))
                .child(try win.text(txt, .mono, 14.0, Rgba.white));
        }
    };

    var view = View{ .ent_id = ent };

    // Warm frame on 1.0x window and 2.0x window.
    try win_1x.renderFrame(&view, View.build);
    try win_2x.renderFrame(&view, View.build);
    try std.testing.expect(!win_1x.window.isDirty());
    try std.testing.expect(!win_2x.window.isDirty());

    // Verify 2.0x sprites sample physically larger rasterized atlas tiles than 1.0x sprites!
    try std.testing.expect(win_1x.window.sceneConst().monochrome_sprites.items.len > 0);
    try std.testing.expect(win_2x.window.sceneConst().monochrome_sprites.items.len > 0);
    const tile_1x = win_1x.window.sceneConst().monochrome_sprites.items[0].tile;
    const tile_2x = win_2x.window.sceneConst().monochrome_sprites.items[0].tile;
    try std.testing.expect(tile_2x.height > tile_1x.height);

    // Mutate shared entity -> BOTH windows become dirty independently!
    shared_app.entities.notifyEntity(ent);
    try std.testing.expect(win_1x.window.isDirty());
    try std.testing.expect(win_2x.window.isDirty());

    // Rendering 1.0x clears ONLY 1.0x; 2.0x stays dirty until it renders too!
    try std.testing.expect(try win_1x.renderFrameIfDirty(&view, View.build));
    try std.testing.expect(!win_1x.window.isDirty());
    try std.testing.expect(win_2x.window.isDirty());
    try std.testing.expect(try win_2x.renderFrameIfDirty(&view, View.build));
    try std.testing.expect(!win_2x.window.isDirty());

    // Alternating frames across 1.0x and 2.0x must achieve 100% shaped-line cache hits (0 misses / 0 thrashing)!
    const cs_before = shared_app.text_system.cacheStats();
    const glyphs_before = shared_app.text_system.atlas.stats().mono_glyph_count;
    for (0..10) |_| {
        win_1x.window.markDirty();
        try win_1x.renderFrame(&view, View.build);
        win_2x.window.markDirty();
        try win_2x.renderFrame(&view, View.build);
    }
    const cs_after = shared_app.text_system.cacheStats();
    try std.testing.expectEqual(@as(u64, 0), cs_after.evictions);
    try std.testing.expectEqual(cs_before.misses, cs_after.misses);
    try std.testing.expect(cs_after.hits >= cs_before.hits + 20);
    try std.testing.expectEqual(glyphs_before, shared_app.text_system.atlas.stats().mono_glyph_count);
    // Both independent GPU backends received the shared atlas updates cleanly!
    try std.testing.expect(win_1x.gpuStats().atlas_uploads > 0);
    try std.testing.expect(win_2x.gpuStats().atlas_uploads > 0);
}

test "v0.2.0: chrome drag-region hitTestChrome returns .caption on empty bar, .client on buttons and behind modal" {
    var app = try TestWindow.init(std.testing.allocator, 800, 600);
    defer app.deinit();

    const MockOs = struct {
        min_calls: u32 = 0,
        max_calls: u32 = 0,
        close_calls: u32 = 0,
        last_cursor: CursorStyle = .arrow,

        fn minFn(ptr: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.min_calls += 1;
        }
        fn maxFn(ptr: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.max_calls += 1;
        }
        fn closeFn(ptr: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.close_calls += 1;
        }
        fn cursorFn(ptr: *anyopaque, style: CursorStyle) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.last_cursor = style;
        }
        fn handle(self: *@This()) WindowHandle {
            return .{
                .ptr = self,
                .vtable = &.{
                    .minimize = minFn,
                    .toggle_maximize = maxFn,
                    .close = closeFn,
                    .set_cursor = cursorFn,
                },
            };
        }
    };

    var os = MockOs{};
    app.window.setWindowHandle(os.handle());

    const ChromeApp = struct {
        tab_clicks: u32 = 0,
        show_modal: bool = false,

        fn onTabClick(raw: ?*anyopaque, _: frame_mod.ClickEvent, _: *FrameContext) void {
            const self: *@This() = @ptrCast(@alignCast(raw.?));
            self.tab_clicks += 1;
        }
        fn onMinClick(_: ?*anyopaque, _: frame_mod.ClickEvent, frame: *FrameContext) void {
            frame.window_handle.minimize();
        }
        fn onMaxClick(_: ?*anyopaque, _: frame_mod.ClickEvent, frame: *FrameContext) void {
            frame.window_handle.toggleMaximize();
        }
        fn onCloseClick(_: ?*anyopaque, _: frame_mod.ClickEvent, frame: *FrameContext) void {
            frame.window_handle.close();
        }

        fn build(self: *@This(), win: *Window) !element_mod.Div {
            const top_bar = (try win.div())
                .flexRow()
                .wFull()
                .h(42)
                .itemsCenter()
                .justifyBetween()
                .px(10)
                .bg(Rgba.fromHex(0x1B2028))
                .windowDragRegion()
                .child((try win.div())
                .flexRow()
                .itemsCenter()
                .gap(8)
                .child((try win.div()).w(100).h(28).child(try win.text("Brand", .sans_bold, 13, Rgba.white)))
                .child((try win.div()).id(101).w(90).h(28).onClick(self, onTabClick)))
                .child((try win.div())
                .flexRow()
                .itemsCenter()
                .gap(4)
                .child((try win.div()).id(201).w(30).h(26).onClick(self, onMinClick))
                .child((try win.div()).id(202).w(30).h(26).onClick(self, onMaxClick))
                .child((try win.div()).id(203).w(30).h(26).onClick(self, onCloseClick)));

            var root = (try win.div())
                .flexCol()
                .wFull()
                .hFull()
                .child(top_bar)
                .child((try win.div()).grow().bg(Rgba.fromHex(0x14171D)));

            if (self.show_modal) {
                const modal = (try win.div()).w(300).h(180).bg(Rgba.fromHex(0x232A35));
                root = root.child((try win.overlay()).zIndex(200).centered().child(modal));
            }
            return root;
        }
    };

    var st = ChromeApp{};
    try app.renderFrame(&st, ChromeApp.build);

    // Brand badge (non-interactive inside drag bar) and empty middle stretch -> .caption!
    try std.testing.expectEqual(ChromeHit.caption, app.hitTestChrome(50, 20));
    try std.testing.expectEqual(ChromeHit.caption, app.hitTestChrome(400, 20));

    // Interactive tab button (x ~ 118..208) -> .client!
    try std.testing.expectEqual(ChromeHit.client, app.hitTestChrome(150, 20));
    try app.clickAt(150, 20);
    try std.testing.expectEqual(@as(u32, 1), st.tab_clicks);

    // Window controls (right edge: close ~760..790, max ~726..756, min ~692..722) -> .client + drive WindowHandle!
    try std.testing.expectEqual(ChromeHit.client, app.hitTestChrome(705, 20));
    try std.testing.expectEqual(ChromeHit.client, app.hitTestChrome(740, 20));
    try std.testing.expectEqual(ChromeHit.client, app.hitTestChrome(775, 20));
    try app.clickAt(705, 20);
    try app.clickAt(740, 20);
    try app.clickAt(775, 20);
    try std.testing.expectEqual(@as(u32, 1), os.min_calls);
    try std.testing.expectEqual(@as(u32, 1), os.max_calls);
    try std.testing.expectEqual(@as(u32, 1), os.close_calls);
    try std.testing.expectEqual(CursorStyle.pointer, os.last_cursor);

    // Body below top bar -> .client!
    try std.testing.expectEqual(ChromeHit.client, app.hitTestChrome(400, 200));

    // Behind an open modal overlay backdrop -> empty top bar MUST return .client (never drag through modal)!
    st.show_modal = true;
    try app.renderFrame(&st, ChromeApp.build);
    try std.testing.expectEqual(ChromeHit.client, app.hitTestChrome(400, 20));
    try std.testing.expectEqual(ChromeHit.client, app.hitTestChrome(50, 20));
}
