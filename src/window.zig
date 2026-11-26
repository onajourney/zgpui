const std = @import("std");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");
const gpu_mod = @import("gpu.zig");
const entity_mod = @import("entity.zig");
const focus_mod = @import("focus.zig");
const layout_mod = @import("layout.zig");
const text_mod = @import("text.zig");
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

pub const Scene = scene_mod.Scene;
pub const ContentMask = scene_mod.ContentMask;
pub const Gpu = gpu_mod.Gpu;
pub const EntityStore = entity_mod.EntityStore;
pub const FocusTree = focus_mod.FocusTree;
pub const Keymap = focus_mod.Keymap;
pub const ActionId = focus_mod.ActionId;
pub const LayoutTree = layout_mod.LayoutTree;
pub const TextSystem = text_mod.TextSystem;

pub const ClickEvent = struct {
    position: Point,
    button: MouseButton,
    click_count: u8 = 1,
    modifiers: KeyModifiers = KeyModifiers.none,
    hitbox_id: HitboxId = .none,
    element_id: u64 = 0,
    bounds: Bounds = Bounds.zero,
};

pub const HoverEvent = struct {
    position: Point,
    hovered: bool,
    hitbox_id: HitboxId = .none,
    element_id: u64 = 0,
    bounds: Bounds = Bounds.zero,
};

pub const ScrollEvent = struct {
    position: Point,
    delta_x: f32,
    delta_y: f32,
    offset: Point,
    max_offset: Point,
    scroll_id: u64,
};

pub const ClickHandler = *const fn (ctx: ?*anyopaque, event: ClickEvent, window: *Window) void;
pub const MouseDownHandler = *const fn (ctx: ?*anyopaque, event: ClickEvent, window: *Window) void;
pub const HoverHandler = *const fn (ctx: ?*anyopaque, event: HoverEvent, window: *Window) void;
pub const ScrollHandler = *const fn (ctx: ?*anyopaque, event: ScrollEvent, window: *Window) void;
pub const ActionHandler = *const fn (ctx: ?*anyopaque, action: ActionId, window: *Window) bool;
pub const KeyHandler = *const fn (ctx: ?*anyopaque, keystroke: Keystroke, window: *Window) bool;
pub const TextInputHandler = *const fn (ctx: ?*anyopaque, text: []const u8, window: *Window) bool;

/// Telemetry reported by the most recent `VirtualList` rendered in a frame.
pub const VirtualListStats = struct {
    total_items: usize = 0,
    first_visible: usize = 0,
    end_visible: usize = 0,
    rendered_items: usize = 0,
    scroll_offset_y: f32 = 0,
    total_content_height: f32 = 0,
};

/// Z-ordered, clip-masked interactive spatial region registered during `prepaint`.
pub const Hitbox = struct {
    id: HitboxId = .none,
    element_id: u64 = 0,
    bounds: Bounds = Bounds.zero,
    clip_bounds: Bounds = Bounds.zero,
    z_index: i32 = 0,
    order: u32 = 0,
    /// When true, blocks pointer clicks and scroll wheels from reaching lower hitboxes.
    opaque_hit: bool = false,
    cursor: CursorStyle = .arrow,
    focus_id: FocusId = .none,

    on_click_ctx: ?*anyopaque = null,
    on_click: ?ClickHandler = null,
    on_mouse_down_ctx: ?*anyopaque = null,
    on_mouse_down: ?MouseDownHandler = null,
    on_hover_ctx: ?*anyopaque = null,
    on_hover: ?HoverHandler = null,

    scrollable: bool = false,
    scroll_id: u64 = 0,
    scroll_content_size: Size = Size.zero,
    on_scroll_ctx: ?*anyopaque = null,
    on_scroll: ?ScrollHandler = null,

    pub fn contains(self: *const Hitbox, pt: Point) bool {
        if (self.bounds.isEmpty() or self.clip_bounds.isEmpty()) return false;
        return self.clip_bounds.contains(pt) and self.bounds.contains(pt);
    }
};

fn hitboxOrderLess(_: void, a: Hitbox, b: Hitbox) bool {
    if (a.z_index != b.z_index) return a.z_index < b.z_index;
    return a.order < b.order;
}

/// Core GPUI-style window holding persistent scene/focus/keymap/entity/scroll state
/// and a per-frame arena whose capacity is retained across frames (0 steady-state allocs).
pub const Window = struct {
    allocator: std.mem.Allocator,
    viewport_size: Size,
    scale_factor: f32 = 1.0,

    gpu_backend: Gpu,
    text_system: *TextSystem,

    scene: Scene,
    layout_tree: LayoutTree,
    focus: FocusTree,
    keymap: Keymap,
    entities: EntityStore,
    frame_arena: std.heap.ArenaAllocator,

    scroll_offsets: std.AutoHashMapUnmanaged(u64, Point) = .empty,
    hitboxes: std.ArrayList(Hitbox) = .empty,
    deferred_overlays: std.ArrayList(*element_mod.Element) = .empty,

    dirty: bool = true,
    frame_count: u64 = 0,
    window_focused: bool = true,

    mouse_position: Point = Point.zero,
    hovered_hitbox_id: HitboxId = .none,
    hovered_element_id: u64 = 0,
    hovered_callback_hitbox_id: HitboxId = .none,
    pressed_hitbox_id: HitboxId = .none,
    pressed_click_hitbox_id: HitboxId = .none,
    pressed_element_id: u64 = 0,
    cursor_style: CursorStyle = .arrow,

    ime_preedit_buf: std.ArrayList(u8) = .empty,

    next_hitbox_id: u32 = 1,
    next_hitbox_order: u32 = 1,
    last_virtual_list_stats: VirtualListStats = .{},

    action_ctx: ?*anyopaque = null,
    action_handler: ?ActionHandler = null,
    key_ctx: ?*anyopaque = null,
    key_handler: ?KeyHandler = null,
    text_input_ctx: ?*anyopaque = null,
    text_input_handler: ?TextInputHandler = null,

    pub fn init(
        allocator: std.mem.Allocator,
        viewport_size: Size,
        scale_factor: f32,
        gpu_backend: Gpu,
        text_system: *TextSystem,
    ) !Window {
        const safe_size = Size{
            .width = std.math.clamp(types.sanitizeNonNeg(viewport_size.width), 1.0, 16384.0),
            .height = std.math.clamp(types.sanitizeNonNeg(viewport_size.height), 1.0, 16384.0),
        };
        const safe_scale = if (std.math.isFinite(scale_factor) and scale_factor > 0.0 and scale_factor <= 16.0)
            scale_factor
        else
            1.0;

        var win = Window{
            .allocator = allocator,
            .viewport_size = safe_size,
            .scale_factor = safe_scale,
            .gpu_backend = gpu_backend,
            .text_system = text_system,
            .scene = Scene.init(allocator),
            .layout_tree = LayoutTree.init(allocator),
            .focus = FocusTree.init(allocator),
            .keymap = Keymap.init(allocator),
            .entities = EntityStore.init(allocator),
            .frame_arena = std.heap.ArenaAllocator.init(allocator),
        };
        errdefer win.deinit();

        // Pre-warm reusable containers so steady-state frames avoid growth allocations.
        try win.scroll_offsets.ensureTotalCapacity(allocator, 32);
        try win.hitboxes.ensureTotalCapacity(allocator, 64);
        try win.deferred_overlays.ensureTotalCapacity(allocator, 8);
        try win.layout_tree.nodes.ensureTotalCapacity(allocator, 128);

        // Pre-heat the frame arena with a single contiguous 32 KiB slab.
        _ = try win.frame_arena.allocator().alloc(u8, 32 * 1024);
        _ = win.frame_arena.reset(.retain_capacity);

        const phys_w: u32 = @intFromFloat(std.math.clamp(@ceil(safe_size.width * safe_scale), 1.0, 16384.0));
        const phys_h: u32 = @intFromFloat(std.math.clamp(@ceil(safe_size.height * safe_scale), 1.0, 16384.0));
        win.text_system.setScaleFactor(safe_scale);
        try win.gpu_backend.resize(phys_w, phys_h, safe_scale);

        return win;
    }

    pub fn deinit(self: *Window) void {
        self.ime_preedit_buf.deinit(self.allocator);
        self.deferred_overlays.deinit(self.allocator);
        self.hitboxes.deinit(self.allocator);
        self.scroll_offsets.deinit(self.allocator);
        self.frame_arena.deinit();
        self.entities.deinit();
        self.keymap.deinit();
        self.focus.deinit();
        self.layout_tree.deinit();
        self.scene.deinit();
    }

    pub fn setGpu(self: *Window, g: Gpu) void {
        self.gpu_backend = g;
    }

    pub fn setTextSystem(self: *Window, ts: *TextSystem) void {
        self.text_system = ts;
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

    pub fn frameAllocator(self: *Window) std.mem.Allocator {
        return self.frame_arena.allocator();
    }

    /// Format a temporary string into the per-frame arena (0 backing-heap allocations in steady state).
    pub fn frameAllocPrint(self: *Window, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.frame_arena.allocator(), fmt, args);
    }

    pub fn markDirty(self: *Window) void {
        self.dirty = true;
    }

    pub fn isDirty(self: *const Window) bool {
        return self.dirty or self.entities.isDirty();
    }

    pub fn clearDirty(self: *Window) void {
        self.dirty = false;
        self.entities.clearDirty();
    }

    pub fn viewportBounds(self: *const Window) Bounds {
        return Bounds.init(0, 0, self.viewport_size.width, self.viewport_size.height);
    }

    pub fn viewportMask(self: *const Window) ContentMask {
        return .{ .bounds = self.viewportBounds() };
    }

    pub fn scrollOffset(self: *const Window, scroll_id: u64) Point {
        return self.scroll_offsets.get(scroll_id) orelse Point.zero;
    }

    pub fn setScrollOffset(self: *Window, scroll_id: u64, offset: Point) !void {
        const clean = Point{
            .x = types.sanitizeNonNeg(offset.x),
            .y = types.sanitizeNonNeg(offset.y),
        };
        if (self.scroll_offsets.getPtr(scroll_id)) |slot| {
            slot.* = clean;
        } else {
            try self.scroll_offsets.put(self.allocator, scroll_id, clean);
        }
        self.dirty = true;
    }

    pub fn scrollBy(self: *Window, scroll_id: u64, dx: f32, dy: f32, max_offset: Size) !Point {
        const cur = self.scrollOffset(scroll_id);
        const safe_dx = types.sanitizeFloat(dx, 0.0);
        const safe_dy = types.sanitizeFloat(dy, 0.0);
        const max_x = types.sanitizeNonNeg(max_offset.width);
        const max_y = types.sanitizeNonNeg(max_offset.height);
        const next = Point{
            .x = std.math.clamp(cur.x + safe_dx, 0.0, max_x),
            .y = std.math.clamp(cur.y + safe_dy, 0.0, max_y),
        };
        try self.setScrollOffset(scroll_id, next);
        return next;
    }

    pub fn isElementHovered(self: *const Window, element_id: u64) bool {
        return element_id != 0 and self.hovered_element_id == element_id;
    }

    pub fn isElementPressed(self: *const Window, element_id: u64) bool {
        return element_id != 0 and self.pressed_element_id == element_id;
    }

    pub fn isBoundsHovered(self: *const Window, bounds: Bounds, clip: Bounds) bool {
        if (bounds.isEmpty() or clip.isEmpty()) return false;
        return clip.contains(self.mouse_position) and bounds.contains(self.mouse_position);
    }

    pub fn isFocused(self: *const Window, id: FocusId) bool {
        return self.focus.isFocused(id);
    }

    pub fn isWithinFocused(self: *const Window, id: FocusId) bool {
        return self.focus.isWithinFocused(id);
    }

    pub fn imePreedit(self: *const Window) []const u8 {
        return self.ime_preedit_buf.items;
    }

    pub fn registerHitbox(self: *Window, hb: Hitbox) !HitboxId {
        if (hb.bounds.isEmpty() or hb.clip_bounds.isEmpty()) return .none;
        const id: HitboxId = @enumFromInt(self.next_hitbox_id);
        self.next_hitbox_id +|= 1;
        var entry = hb;
        entry.id = id;
        if (entry.order == 0) {
            entry.order = self.next_hitbox_order;
            self.next_hitbox_order +|= 1;
        }
        try self.hitboxes.append(self.allocator, entry);
        return id;
    }

    /// Return the topmost hitbox containing `pos` (respecting z-order and scissor clips).
    pub fn hitTest(self: *const Window, pos: Point) ?*const Hitbox {
        var i: usize = self.hitboxes.items.len;
        while (i > 0) {
            i -= 1;
            const hb = &self.hitboxes.items[i];
            if (hb.contains(pos)) return hb;
        }
        return null;
    }

    pub fn beginFrame(self: *Window) void {
        _ = self.frame_arena.reset(.retain_capacity);
        self.scene.clear();
        self.layout_tree.clearRetainingCapacity();
        self.hitboxes.clearRetainingCapacity();
        self.deferred_overlays.clearRetainingCapacity();
        self.next_hitbox_id = 1;
        self.next_hitbox_order = 1;
        self.last_virtual_list_stats = .{};
    }

    pub fn endFrame(self: *Window) void {
        // Consolidate any multi-chunk arena growth at the end of frame 1 so frame >= 2 allocates 0 bytes.
        _ = self.frame_arena.reset(.retain_capacity);
        self.clearDirty();
        self.frame_count += 1;
    }

    /// Execute the full 3-phase GPUI element pipeline (`layout` -> `prepaint` -> `paint`),
    /// upload dirty atlas tiles, finish scene batches, draw, and present.
    pub fn renderElement(self: *Window, root: *element_mod.Element) !void {
        const vp_mask = self.viewportMask();

        // Phase 1: Layout normal flow tree in the flat arena-backed flexbox solver.
        const root_layout_id = try element_mod.layoutElement(root, self);
        self.layout_tree.compute(root_layout_id, self.viewport_size);

        // Phase 2: Prepaint (compute final scrolled bounds, virtualize visible rows, register hitboxes).
        try element_mod.prepaintElement(root, self, vp_mask, Point.zero, 0);

        // Prepaint deferred floating overlays in ascending z-order with full viewport mask.
        if (self.deferred_overlays.items.len > 1) {
            std.mem.sort(*element_mod.Element, self.deferred_overlays.items, {}, struct {
                fn less(_: void, a: *element_mod.Element, b: *element_mod.Element) bool {
                    return a.kind.overlay.z_index < b.kind.overlay.z_index;
                }
            }.less);
        }
        for (self.deferred_overlays.items) |ov| {
            try element_mod.prepaintOverlayDeferred(ov, self, vp_mask);
        }

        // Keep hitboxes strictly sorted by (z_index, painter order) for O(H) 0-alloc hit-testing.
        std.mem.sort(Hitbox, self.hitboxes.items, {}, hitboxOrderLess);

        // Phase 3: Paint normal flow primitives, then deferred overlays on top.
        try element_mod.paintElement(root, self, vp_mask);
        for (self.deferred_overlays.items) |ov| {
            try element_mod.paintOverlayDeferred(ov, self, vp_mask);
        }

        // Upload any newly rasterized glyphs/icons, sort & batch scene primitives, draw, present.
        try self.text_system.syncAtlasToGpu(self.gpu_backend);
        try self.scene.finish();
        try self.gpu_backend.drawScene(&self.scene);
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

    /// Only render if the window or any observed entity is dirty (enables 0% idle CPU).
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
                const pos = Point{
                    .x = types.sanitizeFloat(ev.pos.x, 0.0),
                    .y = types.sanitizeFloat(ev.pos.y, 0.0),
                };
                self.mouse_position = pos;

                const top = self.hitTest(pos);
                const new_hb_id: HitboxId = if (top) |h| h.id else .none;
                const new_el_id: u64 = if (top) |h| h.element_id else 0;
                const new_cursor: CursorStyle = if (top) |h| h.cursor else .arrow;
                self.cursor_style = new_cursor;

                const prev_hb_id = self.hovered_hitbox_id;
                const prev_el_id = self.hovered_element_id;
                const prev_cb_id = self.hovered_callback_hitbox_id;

                // Resolve the topmost hitbox owning an `on_hover` callback (up to any opaque barrier).
                var new_cb_idx: ?usize = null;
                {
                    var j: usize = self.hitboxes.items.len;
                    while (j > 0) {
                        j -= 1;
                        const hb = &self.hitboxes.items[j];
                        if (!hb.contains(pos)) continue;
                        if (hb.on_hover != null) {
                            new_cb_idx = j;
                            break;
                        }
                        if (hb.opaque_hit) break;
                    }
                }
                const new_cb_id: HitboxId = if (new_cb_idx) |idx| self.hitboxes.items[idx].id else .none;

                const changed = (new_hb_id != prev_hb_id) or (new_el_id != prev_el_id) or (new_cb_id != prev_cb_id);
                if (changed) {
                    self.hovered_hitbox_id = new_hb_id;
                    self.hovered_element_id = new_el_id;
                    self.hovered_callback_hitbox_id = new_cb_id;

                    if (new_cb_id != prev_cb_id) {
                        if (prev_cb_id != .none) {
                            for (self.hitboxes.items) |*hb| {
                                if (hb.id == prev_cb_id) {
                                    if (hb.on_hover) |cb| {
                                        cb(hb.on_hover_ctx, .{
                                            .position = pos,
                                            .hovered = false,
                                            .hitbox_id = hb.id,
                                            .element_id = hb.element_id,
                                            .bounds = hb.bounds,
                                        }, self);
                                    }
                                    break;
                                }
                            }
                        }
                        if (new_cb_idx) |idx| {
                            const hb = &self.hitboxes.items[idx];
                            if (hb.on_hover) |cb| {
                                cb(hb.on_hover_ctx, .{
                                    .position = pos,
                                    .hovered = true,
                                    .hitbox_id = hb.id,
                                    .element_id = hb.element_id,
                                    .bounds = hb.bounds,
                                }, self);
                            }
                        }
                    }
                    self.dirty = true;
                }
                return top != null;
            },

            .mouse_down => |ev| {
                const pos = Point{
                    .x = types.sanitizeFloat(ev.pos.x, 0.0),
                    .y = types.sanitizeFloat(ev.pos.y, 0.0),
                };
                self.mouse_position = pos;
                self.pressed_hitbox_id = .none;
                self.pressed_click_hitbox_id = .none;
                self.pressed_element_id = 0;

                var handled = false;
                var focused_any = false;
                var set_pressed = false;
                var set_click_target = false;

                // Bubble from topmost (highest z_index / painter order) downward, stopping at opaque layers.
                var i: usize = self.hitboxes.items.len;
                while (i > 0) {
                    i -= 1;
                    const hb = self.hitboxes.items[i];
                    if (!hb.contains(pos)) continue;

                    if (!set_pressed) {
                        self.pressed_hitbox_id = hb.id;
                        self.pressed_element_id = hb.element_id;
                        set_pressed = true;
                    }
                    if (!set_click_target and hb.on_click != null) {
                        self.pressed_click_hitbox_id = hb.id;
                        set_click_target = true;
                    }
                    if (!focused_any and hb.focus_id != .none) {
                        _ = self.focus.focus(hb.focus_id);
                        focused_any = true;
                        self.dirty = true;
                    }
                    if (hb.on_mouse_down) |cb| {
                        cb(hb.on_mouse_down_ctx, .{
                            .position = pos,
                            .button = ev.button,
                            .click_count = ev.click_count,
                            .modifiers = ev.modifiers,
                            .hitbox_id = hb.id,
                            .element_id = hb.element_id,
                            .bounds = hb.bounds,
                        }, self);
                        handled = true;
                        self.dirty = true;
                        break;
                    }
                    if (hb.opaque_hit) {
                        handled = true;
                        break;
                    }
                }
                if (set_pressed) self.dirty = true;
                return handled or focused_any;
            },

            .mouse_up => |ev| {
                const pos = Point{
                    .x = types.sanitizeFloat(ev.pos.x, 0.0),
                    .y = types.sanitizeFloat(ev.pos.y, 0.0),
                };
                self.mouse_position = pos;
                const had_press = (self.pressed_hitbox_id != .none);
                const expected_click_id = self.pressed_click_hitbox_id;
                self.pressed_hitbox_id = .none;
                self.pressed_click_hitbox_id = .none;
                self.pressed_element_id = 0;

                var handled = false;
                var i: usize = self.hitboxes.items.len;
                while (i > 0) {
                    i -= 1;
                    const hb = self.hitboxes.items[i];
                    if (!hb.contains(pos)) continue;

                    if (hb.on_click) |cb| {
                        // Only trigger click if pointer was also pressed on this clickable target
                        // (prevents drag-off releases from firing unrelated buttons).
                        if (expected_click_id == hb.id) {
                            cb(hb.on_click_ctx, .{
                                .position = pos,
                                .button = ev.button,
                                .click_count = 1,
                                .modifiers = ev.modifiers,
                                .hitbox_id = hb.id,
                                .element_id = hb.element_id,
                                .bounds = hb.bounds,
                            }, self);
                            handled = true;
                            self.dirty = true;
                        }
                        break;
                    }
                    if (hb.opaque_hit) {
                        handled = true;
                        break;
                    }
                }
                if (had_press) self.dirty = true;
                return handled;
            },

            .scroll_wheel => |ev| {
                const pos = Point{
                    .x = types.sanitizeFloat(ev.pos.x, 0.0),
                    .y = types.sanitizeFloat(ev.pos.y, 0.0),
                };
                const dx = types.sanitizeFloat(ev.delta_x, 0.0);
                const dy = types.sanitizeFloat(ev.delta_y, 0.0);

                var i: usize = self.hitboxes.items.len;
                while (i > 0) {
                    i -= 1;
                    const hb = self.hitboxes.items[i];
                    if (!hb.contains(pos)) continue;

                    if (hb.scrollable) {
                        const max_x = @max(0.0, hb.scroll_content_size.width - hb.bounds.size.width);
                        const max_y = @max(0.0, hb.scroll_content_size.height - hb.bounds.size.height);
                        const new_off = try self.scrollBy(hb.scroll_id, dx, dy, .{ .width = max_x, .height = max_y });
                        if (hb.on_scroll) |cb| {
                            cb(hb.on_scroll_ctx, .{
                                .position = pos,
                                .delta_x = dx,
                                .delta_y = dy,
                                .offset = new_off,
                                .max_offset = .{ .x = max_x, .y = max_y },
                                .scroll_id = hb.scroll_id,
                            }, self);
                        }
                        self.dirty = true;
                        return true;
                    }
                    if (hb.opaque_hit) return false;
                }
                return false;
            },

            .key_down => |ks| {
                // 1. Contextual keymap resolution along focused ancestry chain.
                if (self.keymap.resolve(&self.focus, ks)) |action| {
                    if (self.action_handler) |cb| {
                        if (cb(self.action_ctx, action, self)) {
                            self.dirty = true;
                            return true;
                        }
                    }
                }
                // 2. Direct key handler (e.g. active TextEditor).
                if (self.key_handler) |cb| {
                    if (cb(self.key_ctx, ks, self)) {
                        self.dirty = true;
                        return true;
                    }
                }
                // 3. Default Tab / Shift+Tab focus traversal.
                if (ks.key == .tab and !ks.modifiers.ctrl and !ks.modifiers.alt and !ks.modifiers.meta) {
                    const next_id = if (ks.modifiers.shift) self.focus.focusPrev() else self.focus.focusNext();
                    self.dirty = true;
                    return next_id != .none;
                }
                return false;
            },

            .text_input => |txt| {
                if (self.text_input_handler) |cb| {
                    const consumed = cb(self.text_input_ctx, txt, self);
                    if (consumed) self.dirty = true;
                    return consumed;
                }
                return false;
            },

            .ime_preedit => |txt| {
                self.ime_preedit_buf.clearRetainingCapacity();
                try self.ime_preedit_buf.appendSlice(self.allocator, txt);
                self.dirty = true;
                return true;
            },

            .ime_commit => |txt| {
                self.ime_preedit_buf.clearRetainingCapacity();
                if (self.text_input_handler) |cb| {
                    const consumed = cb(self.text_input_ctx, txt, self);
                    self.dirty = true;
                    return consumed;
                }
                self.dirty = true;
                return true;
            },

            .resize => |ev| {
                const safe_w = std.math.clamp(types.sanitizeNonNeg(ev.size.width), 1.0, 16384.0);
                const safe_h = std.math.clamp(types.sanitizeNonNeg(ev.size.height), 1.0, 16384.0);
                const safe_scale = if (std.math.isFinite(ev.scale_factor) and ev.scale_factor > 0.0 and ev.scale_factor <= 16.0)
                    ev.scale_factor
                else
                    self.scale_factor;
                self.viewport_size = .{ .width = safe_w, .height = safe_h };
                self.scale_factor = safe_scale;
                self.text_system.setScaleFactor(safe_scale);
                const phys_w: u32 = @intFromFloat(std.math.clamp(@ceil(safe_w * safe_scale), 1.0, 16384.0));
                const phys_h: u32 = @intFromFloat(std.math.clamp(@ceil(safe_h * safe_scale), 1.0, 16384.0));
                try self.gpu_backend.resize(phys_w, phys_h, safe_scale);
                self.dirty = true;
                return true;
            },

            .focus_changed => |focused| {
                self.window_focused = focused;
                self.dirty = true;
                return true;
            },
        }
    }

    // ---- Fluent element factory helpers bound to this window's frame arena ----

    pub fn div(self: *Window) !element_mod.Div {
        return element_mod.div(self.frameAllocator());
    }

    pub fn text(self: *Window, str: []const u8, font_id: FontId, font_size: f32, color: Rgba) !element_mod.TextElement {
        return element_mod.text(self.frameAllocator(), str, font_id, font_size, color);
    }

    pub fn textRuns(self: *Window, runs: []const text_mod.TextRun, font_id: FontId, font_size: f32) !element_mod.TextElement {
        return element_mod.textRuns(self.frameAllocator(), runs, font_id, font_size);
    }

    pub fn virtualList(
        self: *Window,
        scroll_id: u64,
        item_count: usize,
        item_height: f32,
        ctx: ?*anyopaque,
        render_item: element_mod.RenderItemFn,
    ) !element_mod.VirtualList {
        return element_mod.virtualList(self.frameAllocator(), scroll_id, item_count, item_height, ctx, render_item);
    }

    pub fn overlay(self: *Window) !element_mod.AnchoredOverlay {
        return element_mod.overlay(self.frameAllocator());
    }

    pub fn icon(self: *Window, tile: AtlasTile, width: f32, height: f32) !element_mod.IconElement {
        return element_mod.icon(self.frameAllocator(), tile, width, height);
    }

    pub fn custom(
        self: *Window,
        style: layout_mod.Style,
        ctx: ?*anyopaque,
        paint_fn: element_mod.CustomPaintFn,
    ) !element_mod.CustomElement {
        return element_mod.custom(self.frameAllocator(), style, ctx, paint_fn);
    }
};

test "window entity dirty propagation, hitbox clip-masking, tab focus, scroll, and IME" {
    var ng = gpu_mod.NullGpu.init(640, 480);
    var ts = try TextSystem.init(std.testing.allocator);
    defer ts.deinit();

    var win = try Window.init(std.testing.allocator, .{ .width = 640, .height = 480 }, 1.0, ng.gpu(), &ts);
    defer win.deinit();

    // Entity mutation marks Window dirty for 0%-idle-CPU render loops.
    win.clearDirty();
    try std.testing.expect(!win.isDirty());
    const Counter = struct { n: u32 };
    const ent = try win.entities.create(Counter, .{ .n = 1 });
    try std.testing.expect(win.isDirty());
    win.clearDirty();
    try std.testing.expect(!win.isDirty());
    win.entities.notifyEntity(ent);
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

    // Hitbox z-ordering and clip mask enforcement.
    _ = try win.registerHitbox(.{
        .element_id = 1,
        .bounds = Bounds.init(0, 0, 200, 200),
        .clip_bounds = Bounds.init(0, 0, 100, 100), // clipped to 100x100
        .z_index = 0,
    });
    _ = try win.registerHitbox(.{
        .element_id = 2,
        .bounds = Bounds.init(20, 20, 60, 60),
        .clip_bounds = Bounds.init(0, 0, 640, 480),
        .z_index = 10,
    });
    std.mem.sort(Hitbox, win.hitboxes.items, {}, hitboxOrderLess);

    try std.testing.expectEqual(@as(u64, 2), win.hitTest(.{ .x = 40, .y = 40 }).?.element_id);
    try std.testing.expectEqual(@as(u64, 1), win.hitTest(.{ .x = 10, .y = 10 }).?.element_id);
    try std.testing.expect(win.hitTest(.{ .x = 150, .y = 150 }) == null); // outside clip_bounds!

    // Scroll clamping + NaN resilience.
    const sc = try win.scrollBy(99, std.math.nan(f32), 250.0, .{ .width = 100, .height = 120 });
    try std.testing.expectEqual(@as(f32, 0.0), sc.x);
    try std.testing.expectEqual(@as(f32, 120.0), sc.y);

    // IME preedit + commit + resize.
    _ = try win.dispatchInput(.{ .ime_preedit = "nihon" });
    try std.testing.expectEqualStrings("nihon", win.imePreedit());
    _ = try win.dispatchInput(.{ .ime_commit = "日本" });
    try std.testing.expectEqual(@as(usize, 0), win.imePreedit().len);
    _ = try win.dispatchInput(.{ .resize = .{ .size = .{ .width = 1024, .height = 768 }, .scale_factor = 2.0 } });
    try std.testing.expectEqual(@as(f32, 1024), win.viewport_size.width);
    try std.testing.expectEqual(@as(f32, 2.0), win.scale_factor);
    try std.testing.expectEqual(@as(u32, 2048), ng.width);
    try std.testing.expectEqual(@as(u32, 1536), ng.height);
}
