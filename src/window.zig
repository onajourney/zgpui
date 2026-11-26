const std = @import("std");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");
const gpu_mod = @import("gpu.zig");
const entity_mod = @import("entity.zig");
const focus_mod = @import("focus.zig");
const layout_mod = @import("layout.zig");
const text_mod = @import("text.zig");
const app_mod = @import("app.zig");
const frame_mod = @import("frame.zig");
const element_mod = @import("element.zig");

pub const Bounds = types.Bounds;
pub const Corners = types.Corners;
pub const Edges = types.Edges;
pub const Point = types.Point;
pub const Rgba = types.Rgba;
pub const Size = types.Size;
pub const FontId = types.FontId;
pub const FocusId = types.FocusId;
pub const HitboxId = types.HitboxId;
pub const AtlasTile = types.AtlasTile;
pub const InputEvent = types.InputEvent;
pub const Key = types.Key;
pub const KeyModifiers = types.KeyModifiers;
pub const Keystroke = types.Keystroke;
pub const MouseButton = types.MouseButton;
pub const CursorStyle = types.CursorStyle;
pub const ChromeHit = types.ChromeHit;
pub const WindowHandle = types.WindowHandle;

pub const Scene = scene_mod.Scene;
pub const ContentMask = scene_mod.ContentMask;
pub const Gpu = gpu_mod.Gpu;
pub const EntityStore = entity_mod.EntityStore;
pub const FocusTree = focus_mod.FocusTree;
pub const Keymap = focus_mod.Keymap;
pub const ActionId = focus_mod.ActionId;
pub const LayoutTree = layout_mod.LayoutTree;
pub const TextSystem = text_mod.TextSystem;
pub const App = app_mod.App;

pub const FrameContext = frame_mod.FrameContext;
pub const ClickEvent = frame_mod.ClickEvent;
pub const HoverEvent = frame_mod.HoverEvent;
pub const ScrollEvent = frame_mod.ScrollEvent;
pub const ClickHandler = frame_mod.ClickHandler;
pub const MouseDownHandler = frame_mod.MouseDownHandler;
pub const HoverHandler = frame_mod.HoverHandler;
pub const ScrollHandler = frame_mod.ScrollHandler;
pub const VirtualListStats = frame_mod.VirtualListStats;
pub const Hitbox = frame_mod.Hitbox;
pub const DeferredOverlay = frame_mod.DeferredOverlay;
pub const MAX_DEFERRED_OVERLAYS = frame_mod.MAX_DEFERRED_OVERLAYS;

pub const ActionHandler = *const fn (ctx: ?*anyopaque, action: ActionId, window: *Window) bool;
pub const KeyHandler = *const fn (ctx: ?*anyopaque, keystroke: Keystroke, window: *Window) bool;
pub const TextInputHandler = *const fn (ctx: ?*anyopaque, text: []const u8, window: *Window) bool;

/// Layer-7 GPUI window binding an OS/test GPU surface, window-local `FocusTree` + `Keymap`,
/// and per-frame `FrameContext` onto a shared multi-window `App` (`EntityStore` + `TextSystem`).
pub const Window = struct {
    allocator: std.mem.Allocator,
    app: *App,
    gpu_backend: Gpu,
    synced_mono_rev: u64 = 0,
    synced_poly_rev: u64 = 0,
    /// Heap-boxed so `Window` can be safely moved/returned by value without dangling `frame.focus`.
    focus: *FocusTree,
    /// Heap-boxed stable dirty flag registered with `app` so `Window` moves never dangle `App.dirty_flags`.
    dirty_slot: *bool,
    keymap: Keymap,
    frame: FrameContext,

    action_ctx: ?*anyopaque = null,
    action_handler: ?ActionHandler = null,
    key_ctx: ?*anyopaque = null,
    key_handler: ?KeyHandler = null,
    text_input_ctx: ?*anyopaque = null,
    text_input_handler: ?TextInputHandler = null,

    pub fn init(
        allocator: std.mem.Allocator,
        app: *App,
        viewport_size: Size,
        scale_factor: f32,
        gpu_backend: Gpu,
    ) !Window {
        const safe_size = Size{
            .width = std.math.clamp(types.sanitizeNonNeg(viewport_size.width), 1.0, 16384.0),
            .height = std.math.clamp(types.sanitizeNonNeg(viewport_size.height), 1.0, 16384.0),
        };
        const safe_scale = if (std.math.isFinite(scale_factor) and scale_factor > 0.0 and scale_factor <= 16.0)
            scale_factor
        else
            1.0;

        const focus_ptr = try allocator.create(FocusTree);
        errdefer allocator.destroy(focus_ptr);
        focus_ptr.* = FocusTree.init(allocator);
        errdefer focus_ptr.deinit();

        const dirty_slot = try allocator.create(bool);
        errdefer allocator.destroy(dirty_slot);
        dirty_slot.* = true;

        try app.registerWindowDirtyFlag(dirty_slot);
        errdefer app.unregisterWindowDirtyFlag(dirty_slot);

        var frame = try FrameContext.init(
            allocator,
            safe_size,
            safe_scale,
            &app.entities,
            focus_ptr,
            &app.text_system,
        );
        errdefer frame.deinit();
        frame.bindExternalDirtyFlag(dirty_slot);

        var keymap = Keymap.init(allocator);
        errdefer keymap.deinit();

        const phys_w: u32 = @intFromFloat(std.math.clamp(@ceil(safe_size.width * safe_scale), 1.0, 16384.0));
        const phys_h: u32 = @intFromFloat(std.math.clamp(@ceil(safe_size.height * safe_scale), 1.0, 16384.0));
        try gpu_backend.resize(phys_w, phys_h, safe_scale);

        return .{
            .allocator = allocator,
            .app = app,
            .gpu_backend = gpu_backend,
            .focus = focus_ptr,
            .dirty_slot = dirty_slot,
            .keymap = keymap,
            .frame = frame,
        };
    }

    pub fn deinit(self: *Window) void {
        self.app.unregisterWindowDirtyFlag(self.dirty_slot);
        self.frame.deinit();
        self.keymap.deinit();
        self.allocator.destroy(self.dirty_slot);
        self.focus.deinit();
        self.allocator.destroy(self.focus);
    }

    pub fn setGpu(self: *Window, g: Gpu) void {
        if (self.gpu_backend.ptr != g.ptr or self.gpu_backend.vtable != g.vtable) {
            self.synced_mono_rev = 0;
            self.synced_poly_rev = 0;
        }
        self.gpu_backend = g;
    }

    pub fn setWindowHandle(self: *Window, handle: WindowHandle) void {
        self.frame.setWindowHandle(handle);
    }

    pub fn windowHandle(self: *const Window) WindowHandle {
        return self.frame.window_handle;
    }

    pub fn setActionHandler(self: *Window, ctx: ?*anyopaque, handler: ?ActionHandler) void {
        self.action_ctx = ctx;
        self.action_handler = handler;
    }

    pub fn setKeyHandler(self: *Window, ctx: ?*anyopaque, handler: ?KeyHandler) void {
        self.key_ctx = ctx;
        self.key_handler = handler;
    }

    pub fn setTextInputHandler(self: *Window, ctx: ?*anyopaque, handler: ?TextInputHandler) void {
        self.text_input_ctx = ctx;
        self.text_input_handler = handler;
    }

    // ---- Shared subsystem & FrameContext accessors ----

    pub fn entities(self: *Window) *EntityStore {
        return &self.app.entities;
    }

    pub fn entitiesConst(self: *const Window) *const EntityStore {
        return &self.app.entities;
    }

    pub fn textSystem(self: *Window) *TextSystem {
        return &self.app.text_system;
    }

    pub fn textSystemConst(self: *const Window) *const TextSystem {
        return &self.app.text_system;
    }

    pub fn scene(self: *Window) *Scene {
        return &self.frame.scene;
    }

    pub fn sceneConst(self: *const Window) *const Scene {
        return &self.frame.scene;
    }

    pub fn frameContext(self: *Window) *FrameContext {
        return &self.frame;
    }

    pub fn frameContextConst(self: *const Window) *const FrameContext {
        return &self.frame;
    }

    pub fn viewportSize(self: *const Window) Size {
        return self.frame.viewport_size;
    }

    pub fn scaleFactor(self: *const Window) f32 {
        return self.frame.scale_factor;
    }

    pub fn lastVirtualListStats(self: *const Window) VirtualListStats {
        return self.frame.last_virtual_list_stats;
    }

    // ---- Ergonomic forwarding helpers into `FrameContext` ----

    pub fn frameAllocator(self: *Window) std.mem.Allocator {
        return self.frame.frameAllocator();
    }

    /// Format a temporary string into the per-frame arena (0 backing-heap allocations in steady state).
    pub fn frameAllocPrint(self: *Window, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return self.frame.frameAllocPrint(fmt, args);
    }

    pub fn currentCursorStyle(self: *const Window) CursorStyle {
        return self.frame.currentCursorStyle();
    }

    pub fn markDirty(self: *Window) void {
        self.frame.markDirty();
    }

    pub fn isDirty(self: *const Window) bool {
        return self.frame.isDirty();
    }

    pub fn clearDirty(self: *Window) void {
        self.frame.clearDirty();
    }

    pub fn viewportBounds(self: *const Window) Bounds {
        return self.frame.viewportBounds();
    }

    pub fn viewportMask(self: *const Window) ContentMask {
        return self.frame.viewportMask();
    }

    pub fn scrollOffset(self: *const Window, scroll_id: u64) Point {
        return self.frame.scrollOffset(scroll_id);
    }

    pub fn setScrollOffset(self: *Window, scroll_id: u64, offset: Point) !void {
        return self.frame.setScrollOffset(scroll_id, offset);
    }

    pub fn scrollBy(self: *Window, scroll_id: u64, dx: f32, dy: f32, max_offset: Size) !Point {
        return self.frame.scrollBy(scroll_id, dx, dy, max_offset);
    }

    pub fn isElementHovered(self: *const Window, element_id: u64) bool {
        return self.frame.isElementHovered(element_id);
    }

    pub fn isElementPressed(self: *const Window, element_id: u64) bool {
        return self.frame.isElementPressed(element_id);
    }

    pub fn isBoundsHovered(self: *const Window, bounds: Bounds, clip: Bounds) bool {
        return self.frame.isBoundsHovered(bounds, clip);
    }

    pub fn isHitboxHovered(self: *const Window, id: HitboxId) bool {
        return self.frame.isHitboxHovered(id);
    }

    pub fn isFocused(self: *const Window, id: FocusId) bool {
        return self.frame.isFocused(id);
    }

    pub fn isWithinFocused(self: *const Window, id: FocusId) bool {
        return self.frame.isWithinFocused(id);
    }

    pub fn imePreedit(self: *const Window) []const u8 {
        return self.frame.imePreedit();
    }

    pub fn registerHitbox(self: *Window, hb: Hitbox) !HitboxId {
        return self.frame.registerHitbox(hb);
    }

    pub fn hitTest(self: *const Window, pos: Point) ?*const Hitbox {
        return self.frame.hitTest(pos);
    }

    pub fn hitTestChrome(self: *const Window, pt: Point) ChromeHit {
        return self.frame.hitTestChrome(pt);
    }

    pub fn beginFrame(self: *Window) void {
        self.frame.beginFrame();
    }

    pub fn endFrame(self: *Window) void {
        self.frame.endFrame();
    }

    /// Execute the full 3-phase GPUI element pipeline (`layout` -> `prepaint` -> `paint`),
    /// upload dirty atlas tiles, finish scene batches, draw, and present.
    pub fn renderElement(self: *Window, root: *element_mod.Element) !void {
        const vp_mask = self.frame.viewportMask();

        // Phase 1: Layout normal flow tree in the flat arena-backed flexbox solver (0 atlas mutations!).
        const root_layout_id = try element_mod.layoutElement(root, &self.frame);
        self.frame.layout_tree.compute(root_layout_id, self.frame.viewport_size);

        // Phase 2: Prepaint (compute final scrolled bounds, virtualize visible rows, register hitboxes).
        try element_mod.prepaintElement(root, &self.frame, vp_mask, Point.zero, 0);

        // Prepaint type-erased deferred overlays (including nested overlays) in ascending z-order.
        try self.frame.prepaintDeferredOverlays();

        // Keep hitboxes strictly sorted by (z_index, painter order) for O(H) 0-alloc hit-testing.
        self.frame.sortHitboxes();

        // Collect rendered focus handles (scoped to the topmost modal overlay when any overlay is open).
        try self.frame.collectFrameFocusables();

        // Keep hover state, cursor style, and hover-leave callbacks coherent after layout/scroll/modal shifts.
        if (self.frame.has_mouse_position) {
            _ = self.frame.syncHoverState(self.frame.mouse_position, false);
        }

        // Phase 3: Paint normal flow primitives, then deferred overlays on top.
        try element_mod.paintElement(root, &self.frame, vp_mask);
        try self.frame.paintDeferredOverlays();

        // Upload any newly rasterized glyphs/icons to this window's GPU (multi-window safe),
        // sort & batch scene primitives, draw, present.
        try self.app.text_system.syncAtlasToGpuTracked(
            self.gpu_backend,
            &self.synced_mono_rev,
            &self.synced_poly_rev,
        );
        try self.frame.scene.finish();
        try self.gpu_backend.drawScene(&self.frame.scene);
        try self.gpu_backend.present();

        self.endFrame();
    }

    /// Build a view via `build_fn(ctx, window)` and render a complete frame.
    pub fn renderFrame(self: *Window, ctx: anytype, comptime build_fn: anytype) !void {
        self.beginFrame();
        const raw_root = try build_fn(ctx, self);
        const root = element_mod.asElementPtr(raw_root);
        try self.renderElement(root);
    }

    /// Only render if this window or any shared entity changed since last frame (0% idle CPU).
    pub fn renderFrameIfDirty(self: *Window, ctx: anytype, comptime build_fn: anytype) !bool {
        if (!self.isDirty()) return false;
        try self.renderFrame(ctx, build_fn);
        return true;
    }

    /// Dispatch a platform or test input event through spatial hitboxes, scroll containers,
    /// focus tree, contextual keymap, and text handlers. Returns true if handled/consumed.
    pub fn dispatchInput(self: *Window, event: InputEvent) !bool {
        switch (event) {
            .mouse_move => |ev| {
                return self.frame.dispatchMouseMove(ev.pos);
            },

            .mouse_down => |ev| {
                return self.frame.dispatchMouseDown(ev.pos, ev.button, ev.click_count, ev.modifiers);
            },

            .mouse_up => |ev| {
                return self.frame.dispatchMouseUp(ev.pos, ev.button, ev.modifiers);
            },

            .scroll_wheel => |ev| {
                return self.frame.dispatchScrollWheel(ev.pos, ev.delta_x, ev.delta_y);
            },

            .key_down => |ks| {
                // 1. Contextual keymap resolution along focused ancestry chain (deepest -> parent -> global).
                if (self.action_handler) |cb| {
                    var candidates_buf: [32]ActionId = undefined;
                    const candidates = self.keymap.resolveCandidates(self.focus, ks, &candidates_buf);
                    for (candidates) |action| {
                        if (cb(self.action_ctx, action, self)) {
                            self.frame.markDirty();
                            return true;
                        }
                    }
                }
                // 2. Direct key handler (e.g. active TextEditor).
                if (self.key_handler) |cb| {
                    if (cb(self.key_ctx, ks, self)) {
                        self.frame.markDirty();
                        return true;
                    }
                }
                // 3. Default Tab / Shift+Tab focus traversal (scoped to rendered / modal focusables once rendered).
                if (ks.key == .tab and !ks.modifiers.ctrl and !ks.modifiers.alt and !ks.modifiers.meta) {
                    const next_id = if (self.frame.frame_count > 0)
                        (if (ks.modifiers.shift)
                            self.focus.focusPrevAmong(self.frame.frame_focusables.items)
                        else
                            self.focus.focusNextAmong(self.frame.frame_focusables.items))
                    else
                        (if (ks.modifiers.shift) self.focus.focusPrev() else self.focus.focusNext());
                    if (next_id != .none) {
                        self.frame.markDirty();
                        return true;
                    }
                    // Trap Tab inside an open modal even if it has no tab stops.
                    return self.frame.deferred_overlays.items.len > 0;
                }
                return false;
            },

            .text_input => |txt| {
                if (self.text_input_handler) |cb| {
                    const consumed = cb(self.text_input_ctx, txt, self);
                    if (consumed) self.frame.markDirty();
                    return consumed;
                }
                return false;
            },

            .ime_preedit => |txt| {
                try self.frame.setImePreedit(txt);
                return true;
            },

            .ime_commit => |txt| {
                self.frame.clearImePreedit();
                if (self.text_input_handler) |cb| {
                    const consumed = cb(self.text_input_ctx, txt, self);
                    self.frame.markDirty();
                    return consumed;
                }
                self.frame.markDirty();
                return true;
            },

            .resize => |ev| {
                const safe_w = std.math.clamp(types.sanitizeNonNeg(ev.size.width), 1.0, 16384.0);
                const safe_h = std.math.clamp(types.sanitizeNonNeg(ev.size.height), 1.0, 16384.0);
                const safe_scale = if (std.math.isFinite(ev.scale_factor) and ev.scale_factor > 0.0 and ev.scale_factor <= 16.0)
                    ev.scale_factor
                else
                    self.frame.scale_factor;
                self.frame.viewport_size = .{ .width = safe_w, .height = safe_h };
                self.frame.scale_factor = safe_scale;
                // Stateless DPI: NO global text_system.setScaleFactor mutation!
                const phys_w: u32 = @intFromFloat(std.math.clamp(@ceil(safe_w * safe_scale), 1.0, 16384.0));
                const phys_h: u32 = @intFromFloat(std.math.clamp(@ceil(safe_h * safe_scale), 1.0, 16384.0));
                try self.gpu_backend.resize(phys_w, phys_h, safe_scale);
                self.frame.markDirty();
                return true;
            },

            .focus_changed => |focused| {
                self.frame.window_focused = focused;
                self.frame.markDirty();
                return true;
            },
        }
    }

    // ---- Fluent element factory helpers bound to this window's frame arena ----

    pub fn div(self: *Window) !element_mod.Div {
        return element_mod.div(self.frame.frameAllocator());
    }

    pub fn text(self: *Window, str: []const u8, font_id: FontId, font_size: f32, color: Rgba) !element_mod.TextElement {
        return element_mod.text(self.frame.frameAllocator(), str, font_id, font_size, color);
    }

    pub fn textRuns(self: *Window, runs: []const text_mod.TextRun, font_id: FontId, font_size: f32) !element_mod.TextElement {
        return element_mod.textRuns(self.frame.frameAllocator(), runs, font_id, font_size);
    }

    pub fn virtualList(
        self: *Window,
        scroll_id: u64,
        item_count: usize,
        item_height: f32,
        ctx: ?*anyopaque,
        render_item: element_mod.RenderItemFn,
    ) !element_mod.VirtualList {
        return element_mod.virtualList(self.frame.frameAllocator(), scroll_id, item_count, item_height, ctx, render_item);
    }

    pub fn overlay(self: *Window) !element_mod.AnchoredOverlay {
        return element_mod.overlay(self.frame.frameAllocator());
    }

    pub fn icon(self: *Window, tile: AtlasTile, width: f32, height: f32) !element_mod.IconElement {
        return element_mod.icon(self.frame.frameAllocator(), tile, width, height);
    }

    pub fn custom(
        self: *Window,
        style: layout_mod.Style,
        ctx: ?*anyopaque,
        paint_fn: element_mod.CustomPaintFn,
    ) !element_mod.CustomElement {
        return element_mod.custom(self.frame.frameAllocator(), style, ctx, paint_fn);
    }
};

test "window shared App entity propagation, hitbox clip-masking, chrome hit, tab focus, scroll, and IME" {
    var app = try App.init(std.testing.allocator);
    defer app.deinit();

    var ng = gpu_mod.NullGpu.init(640, 480);
    var win = try Window.init(std.testing.allocator, &app, .{ .width = 640, .height = 480 }, 1.0, ng.gpu());
    defer win.deinit();

    // Shared App entity mutation marks Window dirty for 0%-idle-CPU render loops.
    win.clearDirty();
    try std.testing.expect(!win.isDirty());
    const Counter = struct { n: u32 };
    const ent = try win.entities().create(Counter, .{ .n = 1 });
    try std.testing.expect(win.isDirty());
    win.clearDirty();
    try std.testing.expect(!win.isDirty());
    win.entities().notifyEntity(ent);
    try std.testing.expect(win.isDirty());

    // Focus tab traversal via key_down.
    const f1 = try win.focus.createHandle();
    const f2 = try win.focus.createHandle();
    _ = try win.dispatchInput(.{ .key_down = .{ .key = .tab } });
    try std.testing.expect(win.isFocused(f1));
    _ = try win.dispatchInput(.{ .key_down = .{ .key = .tab } });
    try std.testing.expect(win.isFocused(f2));
    _ = try win.dispatchInput(.{ .key_down = .{ .key = .tab, .modifiers = .{ .shift = true } } });
    try std.testing.expect(win.isFocused(f1));

    // Hitbox z-ordering, clip mask enforcement, and chrome hit-testing.
    _ = try win.registerHitbox(.{
        .element_id = 1,
        .bounds = Bounds.init(0, 0, 200, 200),
        .clip_bounds = Bounds.init(0, 0, 100, 100), // clipped to 100x100
        .z_index = 0,
        .chrome_hit = .caption,
    });
    _ = try win.registerHitbox(.{
        .element_id = 2,
        .bounds = Bounds.init(20, 20, 60, 60),
        .clip_bounds = Bounds.init(0, 0, 640, 480),
        .z_index = 10,
        .opaque_hit = true,
    });
    win.frame.sortHitboxes();

    try std.testing.expectEqual(@as(u64, 2), win.hitTest(.{ .x = 40, .y = 40 }).?.element_id);
    try std.testing.expectEqual(@as(u64, 1), win.hitTest(.{ .x = 10, .y = 10 }).?.element_id);
    try std.testing.expect(win.hitTest(.{ .x = 150, .y = 150 }) == null); // outside clip_bounds!
    try std.testing.expectEqual(ChromeHit.caption, win.hitTestChrome(.{ .x = 10, .y = 10 }));
    try std.testing.expectEqual(ChromeHit.client, win.hitTestChrome(.{ .x = 40, .y = 40 }));

    // Scroll clamping + NaN resilience.
    const sc = try win.scrollBy(99, std.math.nan(f32), 250.0, .{ .width = 100, .height = 120 });
    try std.testing.expectEqual(@as(f32, 0.0), sc.x);
    try std.testing.expectEqual(@as(f32, 120.0), sc.y);

    // IME preedit + commit + stateless-DPI resize.
    _ = try win.dispatchInput(.{ .ime_preedit = "nihon" });
    try std.testing.expectEqualStrings("nihon", win.imePreedit());
    _ = try win.dispatchInput(.{ .ime_commit = "日本" });
    try std.testing.expectEqual(@as(usize, 0), win.imePreedit().len);
    _ = try win.dispatchInput(.{ .resize = .{ .size = .{ .width = 1024, .height = 768 }, .scale_factor = 2.0 } });
    try std.testing.expectEqual(@as(f32, 1024), win.viewportSize().width);
    try std.testing.expectEqual(@as(f32, 2.0), win.scaleFactor());
    try std.testing.expectEqual(@as(u32, 2048), ng.width);
    try std.testing.expectEqual(@as(u32, 1536), ng.height);
}
