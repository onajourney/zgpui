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

/// Hard upper bound on deferred floating overlays processed in a single frame.
pub const MAX_DEFERRED_OVERLAYS: usize = 128;

/// Z-ordered, clip-masked interactive spatial region registered during `prepaint`.
pub const Hitbox = struct {
    id: HitboxId = .none,
    element_id: u64 = 0,
    bounds: Bounds = Bounds.zero,
    clip_bounds: Bounds = Bounds.zero,
    z_index: i32 = 0,
    order: u32 = 0,
    /// When true, blocks pointer clicks, hover, and scroll wheels from reaching lower hitboxes.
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
    /// Inner scrollable viewport size (content_bounds.size); falls back to `bounds.size` when null.
    scroll_viewport_size: ?Size = null,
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

fn overlayDeferredSeqLess(_: void, a: *element_mod.Element, b: *element_mod.Element) bool {
    const oa = a.kind.overlay;
    const ob = b.kind.overlay;
    if (oa.z_index != ob.z_index) return oa.z_index < ob.z_index;
    return oa.deferred_seq < ob.deferred_seq;
}

fn overlayPaintOrderLess(_: void, a: *element_mod.Element, b: *element_mod.Element) bool {
    const oa = a.kind.overlay;
    const ob = b.kind.overlay;
    if (oa.z_index != ob.z_index) return oa.z_index < ob.z_index;
    return oa.prepaint_order < ob.prepaint_order;
}

/// Stable cross-frame pointer interaction target identity (avoids transient HitboxId aliasing).
const HandlerIdentity = struct {
    element_id: u64 = 0,
    ctx: ?*anyopaque = null,
    cb: usize = 0,
    hitbox_id: HitboxId = .none,
    frame_gen: u64 = 0,

    fn matches(
        self: HandlerIdentity,
        el_id: u64,
        ctx: ?*anyopaque,
        cb: usize,
        hb_id: HitboxId,
        cur_frame_gen: u64,
    ) bool {
        if (self.cb == 0 or self.cb != cb) return false;
        if (self.frame_gen == cur_frame_gen and self.hitbox_id != hb_id) return false;
        if (self.element_id != 0 or el_id != 0) {
            return self.element_id == el_id;
        }
        return self.ctx == ctx;
    }
};

const HoveredCallbackState = struct {
    identity: HandlerIdentity,
    callback: HoverHandler,
    bounds: Bounds,
    arena_slot: u1,
};

/// Core GPUI-style window holding persistent scene/focus/keymap/entity/scroll state
/// and double-buffered per-frame arenas whose capacity is retained across frames (0 steady-state allocs).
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
    frame_arenas: [2]std.heap.ArenaAllocator,
    active_arena: u1 = 0,
    frame_generation: u64 = 1,

    scroll_offsets: std.AutoHashMapUnmanaged(u64, Point) = .empty,
    hitboxes: std.ArrayList(Hitbox) = .empty,
    deferred_overlays: std.ArrayList(*element_mod.Element) = .empty,
    frame_focusables: std.ArrayList(FocusId) = .empty,

    dirty: bool = true,
    frame_count: u64 = 0,
    window_focused: bool = true,

    mouse_position: Point = Point.zero,
    has_mouse_position: bool = false,
    hovered_hitbox_id: HitboxId = .none,
    hovered_element_id: ?u64 = null,
    hovered_cb: ?HoveredCallbackState = null,
    pressed_hitbox_id: HitboxId = .none,
    pressed_click: ?HandlerIdentity = null,
    pressed_element_id: ?u64 = null,
    cursor_style: CursorStyle = .arrow,

    ime_preedit_buf: std.ArrayList(u8) = .empty,

    next_hitbox_id: u32 = 1,
    next_hitbox_order: u32 = 1,
    next_overlay_seq: u32 = 1,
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
            .frame_arenas = .{
                std.heap.ArenaAllocator.init(allocator),
                std.heap.ArenaAllocator.init(allocator),
            },
        };
        errdefer win.deinit();

        // Pre-warm reusable containers so steady-state frames avoid growth allocations.
        try win.scroll_offsets.ensureTotalCapacity(allocator, 32);
        try win.hitboxes.ensureTotalCapacity(allocator, 64);
        try win.deferred_overlays.ensureTotalCapacity(allocator, 8);
        try win.frame_focusables.ensureTotalCapacity(allocator, 32);
        try win.layout_tree.nodes.ensureTotalCapacity(allocator, 128);

        // Pre-heat both frame arenas with single contiguous 128 KiB slabs so steady-state frames
        // allocate 0 bytes and hitboxes/hover-leave contexts stay valid across frames.
        for (&win.frame_arenas) |*arena| {
            _ = try arena.allocator().alloc(u8, 128 * 1024);
            _ = arena.reset(.retain_capacity);
        }

        const phys_w: u32 = @intFromFloat(std.math.clamp(@ceil(safe_size.width * safe_scale), 1.0, 16384.0));
        const phys_h: u32 = @intFromFloat(std.math.clamp(@ceil(safe_size.height * safe_scale), 1.0, 16384.0));
        win.text_system.setScaleFactor(safe_scale);
        try win.gpu_backend.resize(phys_w, phys_h, safe_scale);

        return win;
    }

    pub fn deinit(self: *Window) void {
        self.ime_preedit_buf.deinit(self.allocator);
        self.frame_focusables.deinit(self.allocator);
        self.deferred_overlays.deinit(self.allocator);
        self.hitboxes.deinit(self.allocator);
        self.scroll_offsets.deinit(self.allocator);
        for (&self.frame_arenas) |*arena| {
            arena.deinit();
        }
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
        return self.frame_arenas[self.active_arena].allocator();
    }

    /// Format a temporary string into the per-frame arena (0 backing-heap allocations in steady state).
    pub fn frameAllocPrint(self: *Window, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.frame_arenas[self.active_arena].allocator(), fmt, args);
    }

    pub fn currentCursorStyle(self: *const Window) CursorStyle {
        return self.cursor_style;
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
            if (slot.x == clean.x and slot.y == clean.y) return;
            slot.* = clean;
        } else {
            if (clean.x == 0.0 and clean.y == 0.0) return;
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
        if (next.x != cur.x or next.y != cur.y) {
            try self.setScrollOffset(scroll_id, next);
        }
        return next;
    }

    pub fn isElementHovered(self: *const Window, element_id: u64) bool {
        return element_id != 0 and self.hovered_element_id == element_id;
    }

    pub fn isElementPressed(self: *const Window, element_id: u64) bool {
        return element_id != 0 and self.pressed_element_id == element_id;
    }

    pub fn isBoundsHovered(self: *const Window, bounds: Bounds, clip: Bounds) bool {
        if (!self.has_mouse_position or bounds.isEmpty() or clip.isEmpty()) return false;
        return clip.contains(self.mouse_position) and bounds.contains(self.mouse_position);
    }

    /// True iff `id` is under the current pointer position and not occluded by any higher `opaque_hit` layer.
    pub fn isHitboxHovered(self: *const Window, id: HitboxId) bool {
        if (!self.has_mouse_position or id == .none) return false;
        var i: usize = self.hitboxes.items.len;
        while (i > 0) {
            i -= 1;
            const hb = &self.hitboxes.items[i];
            if (!hb.contains(self.mouse_position)) continue;
            if (hb.id == id) return true;
            if (hb.opaque_hit) return false;
        }
        return false;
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
        self.active_arena ^= 1;
        // If a stale hover callback still references the arena about to be reset, drop it
        // before resetting so no dangling callback ctx can ever be dereferenced.
        if (self.hovered_cb) |hcb| {
            if (hcb.arena_slot == self.active_arena) {
                self.hovered_cb = null;
            }
        }
        _ = self.frame_arenas[self.active_arena].reset(.retain_capacity);
        self.frame_generation +%= 1;
        if (self.frame_generation == 0) self.frame_generation = 1;
        self.text_system.beginFrame();
        self.scene.clear();
        self.layout_tree.clearRetainingCapacity();
        self.hitboxes.clearRetainingCapacity();
        self.deferred_overlays.clearRetainingCapacity();
        self.frame_focusables.clearRetainingCapacity();
        self.next_hitbox_id = 1;
        self.next_hitbox_order = 1;
        self.next_overlay_seq = 1;
        self.last_virtual_list_stats = .{};
    }

    pub fn endFrame(self: *Window) void {
        // Keep the active frame arena intact after rendering so hitbox callback contexts
        // and formatted strings remain valid across input dispatch between frames.
        self.clearDirty();
        if (self.text_system.needsRedrawAfterOverflow()) {
            self.dirty = true;
        }
        self.frame_count += 1;
    }

    fn syncHoverState(self: *Window, pos: Point, mark_dirty_on_change: bool) bool {
        const top = self.hitTest(pos);
        const new_hb_id: HitboxId = if (top) |h| h.id else .none;
        const new_el_id: ?u64 = if (top) |h| (if (h.element_id != 0) h.element_id else null) else null;
        const new_cursor: CursorStyle = if (top) |h| h.cursor else .arrow;

        const prev_hb_id = self.hovered_hitbox_id;
        const prev_el_id = self.hovered_element_id;
        const prev_cursor = self.cursor_style;

        self.cursor_style = new_cursor;

        // Resolve the topmost hitbox owning an `on_hover` callback (up to any opaque barrier).
        var new_cb_hb: ?Hitbox = null;
        {
            var j: usize = self.hitboxes.items.len;
            while (j > 0) {
                j -= 1;
                const hb = self.hitboxes.items[j];
                if (!hb.contains(pos)) continue;
                if (hb.on_hover != null) {
                    new_cb_hb = hb;
                    break;
                }
                if (hb.opaque_hit) break;
            }
        }

        var cb_changed = false;
        if (new_cb_hb) |hb| {
            const cb_fn = hb.on_hover.?;
            const cb_addr = @intFromPtr(cb_fn);
            const still_same = if (self.hovered_cb) |prev|
                prev.identity.matches(hb.element_id, hb.on_hover_ctx, cb_addr, hb.id, self.frame_generation)
            else
                false;

            if (still_same) {
                self.hovered_cb = .{
                    .identity = .{
                        .element_id = hb.element_id,
                        .ctx = hb.on_hover_ctx,
                        .cb = cb_addr,
                        .hitbox_id = hb.id,
                        .frame_gen = self.frame_generation,
                    },
                    .callback = cb_fn,
                    .bounds = hb.bounds,
                    .arena_slot = self.active_arena,
                };
            } else {
                cb_changed = true;
                const old_cb = self.hovered_cb;
                self.hovered_cb = .{
                    .identity = .{
                        .element_id = hb.element_id,
                        .ctx = hb.on_hover_ctx,
                        .cb = cb_addr,
                        .hitbox_id = hb.id,
                        .frame_gen = self.frame_generation,
                    },
                    .callback = cb_fn,
                    .bounds = hb.bounds,
                    .arena_slot = self.active_arena,
                };
                if (old_cb) |old| {
                    old.callback(old.identity.ctx, .{
                        .position = pos,
                        .hovered = false,
                        .hitbox_id = old.identity.hitbox_id,
                        .element_id = old.identity.element_id,
                        .bounds = old.bounds,
                    }, self);
                }
                cb_fn(hb.on_hover_ctx, .{
                    .position = pos,
                    .hovered = true,
                    .hitbox_id = hb.id,
                    .element_id = hb.element_id,
                    .bounds = hb.bounds,
                }, self);
            }
        } else if (self.hovered_cb) |old| {
            cb_changed = true;
            self.hovered_cb = null;
            old.callback(old.identity.ctx, .{
                .position = pos,
                .hovered = false,
                .hitbox_id = old.identity.hitbox_id,
                .element_id = old.identity.element_id,
                .bounds = old.bounds,
            }, self);
        }

        const changed = (new_hb_id != prev_hb_id) or (new_el_id != prev_el_id) or cb_changed or (new_cursor != prev_cursor);
        if (changed) {
            self.hovered_hitbox_id = new_hb_id;
            self.hovered_element_id = new_el_id;
            if (mark_dirty_on_change) {
                self.dirty = true;
            }
        }
        return top != null;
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
        // Index-based loop ensures nested overlays appended during prepaint cannot dangle a slice
        // and are always laid out, hit-tested, and painted.
        if (self.deferred_overlays.items.len > 1) {
            std.mem.sort(*element_mod.Element, self.deferred_overlays.items, {}, overlayDeferredSeqLess);
        }
        var ov_idx: usize = 0;
        while (ov_idx < self.deferred_overlays.items.len) : (ov_idx += 1) {
            const ov = self.deferred_overlays.items[ov_idx];
            try element_mod.prepaintOverlayDeferred(ov, self, vp_mask);
        }
        // Re-sort all overlays (including nested ones) so paint order == hitbox (z_index, order) order.
        if (self.deferred_overlays.items.len > 1) {
            std.mem.sort(*element_mod.Element, self.deferred_overlays.items, {}, overlayPaintOrderLess);
        }

        // Keep hitboxes strictly sorted by (z_index, painter order) for O(H) 0-alloc hit-testing.
        std.mem.sort(Hitbox, self.hitboxes.items, {}, hitboxOrderLess);

        // Collect rendered focus handles (scoped to the topmost modal overlay when any overlay is open).
        self.frame_focusables.clearRetainingCapacity();
        const modal_cutoff: ?struct { z: i32, order: u32 } = if (self.deferred_overlays.items.len > 0) blk: {
            const top_ov = self.deferred_overlays.items[self.deferred_overlays.items.len - 1].kind.overlay;
            break :blk .{ .z = top_ov.z_index, .order = top_ov.prepaint_order };
        } else null;
        for (self.hitboxes.items) |hb| {
            if (hb.focus_id == .none) continue;
            if (modal_cutoff) |cut| {
                if (hb.z_index < cut.z or (hb.z_index == cut.z and hb.order < cut.order)) continue;
            }
            var exists = false;
            for (self.frame_focusables.items) |existing| {
                if (existing == hb.focus_id) {
                    exists = true;
                    break;
                }
            }
            if (!exists) {
                try self.frame_focusables.append(self.allocator, hb.focus_id);
            }
        }

        // Keep hover state, cursor style, and hover-leave callbacks coherent after layout/scroll/modal shifts.
        if (self.has_mouse_position) {
            _ = self.syncHoverState(self.mouse_position, false);
        }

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
                self.has_mouse_position = true;
                return self.syncHoverState(pos, true);
            },

            .mouse_down => |ev| {
                const pos = Point{
                    .x = types.sanitizeFloat(ev.pos.x, 0.0),
                    .y = types.sanitizeFloat(ev.pos.y, 0.0),
                };
                self.mouse_position = pos;
                self.has_mouse_position = true;
                self.pressed_hitbox_id = .none;
                self.pressed_click = null;
                self.pressed_element_id = null;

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
                        self.pressed_element_id = if (hb.element_id != 0) hb.element_id else null;
                        set_pressed = true;
                    }
                    if (!set_click_target and hb.on_click != null) {
                        self.pressed_click = .{
                            .element_id = hb.element_id,
                            .ctx = hb.on_click_ctx,
                            .cb = @intFromPtr(hb.on_click.?),
                            .hitbox_id = hb.id,
                            .frame_gen = self.frame_generation,
                        };
                        set_click_target = true;
                    }
                    if (!focused_any and hb.focus_id != .none) {
                        if (self.focus.focus(hb.focus_id)) {
                            focused_any = true;
                            self.dirty = true;
                        }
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
                self.has_mouse_position = true;
                const had_press = (self.pressed_hitbox_id != .none);
                const expected_click = self.pressed_click;
                self.pressed_hitbox_id = .none;
                self.pressed_click = null;
                self.pressed_element_id = null;

                var handled = false;
                var i: usize = self.hitboxes.items.len;
                while (i > 0) {
                    i -= 1;
                    const hb = self.hitboxes.items[i];
                    if (!hb.contains(pos)) continue;

                    if (hb.on_click) |cb| {
                        // Only trigger click if pointer was pressed on the same logical target
                        // (matches stable element_id / callback identity across re-renders).
                        const matches_press = if (expected_click) |exp|
                            exp.matches(hb.element_id, hb.on_click_ctx, @intFromPtr(cb), hb.id, self.frame_generation)
                        else
                            false;
                        if (matches_press) {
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
                self.mouse_position = pos;
                self.has_mouse_position = true;
                const dx = types.sanitizeFloat(ev.delta_x, 0.0);
                const dy = types.sanitizeFloat(ev.delta_y, 0.0);

                var i: usize = self.hitboxes.items.len;
                while (i > 0) {
                    i -= 1;
                    const hb = self.hitboxes.items[i];
                    if (!hb.contains(pos)) continue;

                    if (hb.scrollable) {
                        const view_size = hb.scroll_viewport_size orelse hb.bounds.size;
                        const max_x = @max(0.0, hb.scroll_content_size.width - view_size.width);
                        const max_y = @max(0.0, hb.scroll_content_size.height - view_size.height);
                        const cur = self.scrollOffset(hb.scroll_id);
                        const new_off = try self.scrollBy(hb.scroll_id, dx, dy, .{ .width = max_x, .height = max_y });
                        const moved = (new_off.x != cur.x) or (new_off.y != cur.y);
                        if (!moved) {
                            if (hb.opaque_hit) return false;
                            continue; // Chain scroll to ancestor scrollable container at boundary.
                        }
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
                // 1. Contextual keymap resolution along focused ancestry chain (deepest -> parent -> global).
                if (self.action_handler) |cb| {
                    var candidates_buf: [32]ActionId = undefined;
                    const candidates = self.keymap.resolveCandidates(&self.focus, ks, &candidates_buf);
                    for (candidates) |action| {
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
                // 3. Default Tab / Shift+Tab focus traversal (scoped to rendered / modal focusables once rendered).
                if (ks.key == .tab and !ks.modifiers.ctrl and !ks.modifiers.alt and !ks.modifiers.meta) {
                    const next_id = if (self.frame_count > 0)
                        (if (ks.modifiers.shift)
                            self.focus.focusPrevAmong(self.frame_focusables.items)
                        else
                            self.focus.focusNextAmong(self.frame_focusables.items))
                    else
                        (if (ks.modifiers.shift) self.focus.focusPrev() else self.focus.focusNext());
                    if (next_id != .none) {
                        self.dirty = true;
                        return true;
                    }
                    // Trap Tab inside an open modal even if it has no tab stops.
                    return self.deferred_overlays.items.len > 0;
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
