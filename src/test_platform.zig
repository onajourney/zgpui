const std = @import("std");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");
const gpu_mod = @import("gpu.zig");
const focus_mod = @import("focus.zig");
const text_mod = @import("text.zig");
const element_mod = @import("element.zig");
const window_mod = @import("window.zig");

pub const Bounds = types.Bounds;
pub const BoxShadow = types.BoxShadow;
pub const FontId = types.FontId;
pub const InputEvent = types.InputEvent;
pub const Key = types.Key;
pub const KeyModifiers = types.KeyModifiers;
pub const Keystroke = types.Keystroke;
pub const MouseButton = types.MouseButton;
pub const Point = types.Point;
pub const Rgba = types.Rgba;
pub const Size = types.Size;

pub const NullGpu = gpu_mod.NullGpu;
pub const SceneStats = scene_mod.SceneStats;
pub const FrameStats = gpu_mod.FrameStats;
pub const TextSystem = text_mod.TextSystem;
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

/// Deterministic headless test harness wrapping `Window` + `NullGpu` + `TextSystem`.
/// Boxes `NullGpu` and `TextSystem` so `TestWindow` can be safely moved by value.
pub const TestWindow = struct {
    allocator: std.mem.Allocator,
    null_gpu: *NullGpu,
    text_system: *TextSystem,
    window: Window,

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32) !TestWindow {
        return initWithScale(allocator, width, height, 1.0);
    }

    pub fn initWithScale(allocator: std.mem.Allocator, width: u32, height: u32, scale_factor: f32) !TestWindow {
        const ng = try allocator.create(NullGpu);
        errdefer allocator.destroy(ng);
        ng.* = NullGpu.init(width, height);

        const ts = try allocator.create(TextSystem);
        errdefer allocator.destroy(ts);
        ts.* = try TextSystem.init(allocator);
        errdefer ts.deinit();

        const win = try Window.init(
            allocator,
            .{ .width = @floatFromInt(width), .height = @floatFromInt(height) },
            scale_factor,
            ng.gpu(),
            ts,
        );

        return .{
            .allocator = allocator,
            .null_gpu = ng,
            .text_system = ts,
            .window = win,
        };
    }

    pub fn deinit(self: *TestWindow) void {
        self.window.deinit();
        self.text_system.deinit();
        self.allocator.destroy(self.text_system);
        self.allocator.destroy(self.null_gpu);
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

    pub fn sceneStats(self: *const TestWindow) SceneStats {
        return self.window.scene.stats();
    }

    pub fn gpuStats(self: *const TestWindow) FrameStats {
        return self.null_gpu.gpu().stats();
    }

    pub fn dumpGolden(self: *const TestWindow, allocator: std.mem.Allocator) ![]u8 {
        return self.window.scene.dumpGolden(allocator);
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
        fn onClick(raw_ctx: ?*anyopaque, _: window_mod.ClickEvent, _: *Window) void {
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

        fn onRowClick(raw_ctx: ?*anyopaque, ev: window_mod.ClickEvent, _: *Window) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.clicked_row = ev.element_id;
            self.click_count += 1;
        }

        fn renderRow(raw_ctx: ?*anyopaque, row_index: usize, win: *Window) !*element_mod.Element {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.render_item_calls += 1;
            const label = try win.frameAllocPrint("Row #{d}", .{row_index});
            const row_bg = if (row_index % 2 == 0) Rgba.fromHex(0x1B2028) else Rgba.fromHex(0x202630);
            const row = (try win.div())
                .id(row_index)
                .flexRow()
                .wFull()
                .h(ROW_H)
                .px(12)
                .itemsCenter()
                .bg(row_bg)
                .onClick(self, onRowClick)
                .child(try win.text(label, .mono, 12, Rgba.white));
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
    try std.testing.expectEqual(@as(usize, 100_000), app.window.last_virtual_list_stats.total_items);
    try std.testing.expect(app.window.last_virtual_list_stats.rendered_items < 40);

    // Jump scroll so row #54,321 sits 120px below the top of the VirtualList (at screen y = 60 + 120 = 180..204).
    const target_row: usize = 54_321;
    const target_scroll_y: f32 = @as(f32, @floatFromInt(target_row)) * ListApp.ROW_H - 120.0;
    try app.window.setScrollOffset(ListApp.SCROLL_ID, .{ .x = 0, .y = target_scroll_y });

    list_app.render_item_calls = 0;
    try app.renderFrame(&list_app, ListApp.build);
    try std.testing.expect(list_app.render_item_calls > 0 and list_app.render_item_calls < 40);
    try std.testing.expect(app.window.last_virtual_list_stats.first_visible <= target_row);
    try std.testing.expect(app.window.last_virtual_list_stats.end_visible > target_row);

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

        fn onUnderClick(raw_ctx: ?*anyopaque, _: window_mod.ClickEvent, _: *Window) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.under_clicks += 1;
        }

        fn onModalClick(raw_ctx: ?*anyopaque, _: window_mod.ClickEvent, _: *Window) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.modal_clicks += 1;
        }

        fn onBackdropClick(raw_ctx: ?*anyopaque, _: window_mod.ClickEvent, _: *Window) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.backdrop_clicks += 1;
            self.show_modal = false;
        }

        fn onHover(raw_ctx: ?*anyopaque, ev: window_mod.HoverEvent, _: *Window) void {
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
