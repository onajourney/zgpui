const std = @import("std");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");
const layout_mod = @import("layout.zig");
const focus_mod = @import("focus.zig");
const entity_mod = @import("entity.zig");
const text_mod = @import("text.zig");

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
pub const WindowControlVTable = types.WindowControlVTable;
pub const WindowHandle = types.WindowHandle;

pub const Scene = scene_mod.Scene;
pub const ContentMask = scene_mod.ContentMask;
pub const LayoutTree = layout_mod.LayoutTree;
pub const FocusTree = focus_mod.FocusTree;
pub const EntityStore = entity_mod.EntityStore;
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

pub const ClickHandler = *const fn (ctx: ?*anyopaque, event: ClickEvent, frame: *FrameContext) void;
pub const MouseDownHandler = *const fn (ctx: ?*anyopaque, event: ClickEvent, frame: *FrameContext) void;
pub const HoverHandler = *const fn (ctx: ?*anyopaque, event: HoverEvent, frame: *FrameContext) void;
pub const ScrollHandler = *const fn (ctx: ?*anyopaque, event: ScrollEvent, frame: *FrameContext) void;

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
    /// When true, blocks pointer clicks, hover, scroll wheels, and chrome drag from reaching lower hitboxes.
    opaque_hit: bool = false,
    /// Window chrome classification returned to OS backends (e.g. `.caption` for draggable titlebars).
    chrome_hit: ChromeHit = .client,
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

    pub fn hasPointerHandler(self: *const Hitbox) bool {
        return self.on_click != null or
            self.on_mouse_down != null or
            self.on_hover != null or
            self.on_scroll != null;
    }
};

pub fn hitboxOrderLess(_: void, a: Hitbox, b: Hitbox) bool {
    if (a.z_index != b.z_index) return a.z_index < b.z_index;
    return a.order < b.order;
}

pub const OverlayPrepaintFn = *const fn (ptr: *anyopaque, frame: *FrameContext) anyerror!void;
pub const OverlayPaintFn = *const fn (ptr: *anyopaque, frame: *FrameContext) anyerror!void;

/// Type-erased deferred overlay entry breaking any dependency from `frame.zig` onto `element.zig`.
pub const DeferredOverlay = struct {
    ptr: *anyopaque,
    z_index: i32,
    prepaint_order: u32 = 0,
    seq: u32 = 0,
    prepaint_fn: OverlayPrepaintFn,
    paint_fn: OverlayPaintFn,
};

fn overlayDeferredSeqLess(_: void, a: DeferredOverlay, b: DeferredOverlay) bool {
    if (a.z_index != b.z_index) return a.z_index < b.z_index;
    return a.seq < b.seq;
}

fn overlayPaintOrderLess(_: void, a: DeferredOverlay, b: DeferredOverlay) bool {
    if (a.z_index != b.z_index) return a.z_index < b.z_index;
    return a.prepaint_order < b.prepaint_order;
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

/// Layer-5 strictly one-way per-frame rendering & interaction context.
/// Owns double-buffered frame arenas, scene display list, layout tree, z-ordered hitboxes,
/// type-erased deferred overlays, scroll offsets, and pointer/IME state, while borrowing
/// application-wide `EntityStore` + `TextSystem` and window-scoped `FocusTree`.
pub const FrameContext = struct {
    allocator: std.mem.Allocator,
    viewport_size: Size,
    scale_factor: f32 = 1.0,
    dirty: bool = true,
    /// Optional stable heap-allocated dirty flag shared with `App` for multi-window notifications.
    external_dirty: ?*bool = null,
    seen_entity_gen: u64 = 0,
    frame_count: u64 = 0,
    window_focused: bool = true,

    frame_arenas: [2]std.heap.ArenaAllocator,
    active_arena: u1 = 0,
    frame_generation: u64 = 1,

    scene: Scene,
    layout_tree: LayoutTree,
    hitboxes: std.ArrayList(Hitbox) = .empty,
    deferred_overlays: std.ArrayList(DeferredOverlay) = .empty,
    frame_focusables: std.ArrayList(FocusId) = .empty,
    scroll_offsets: std.AutoHashMapUnmanaged(u64, Point) = .empty,

    mouse_position: Point = Point.zero,
    has_mouse_position: bool = false,
    hovered_hitbox_id: HitboxId = .none,
    hovered_element_id: ?u64 = null,
    hovered_cb: ?HoveredCallbackState = null,
    pressed_hitbox_id: HitboxId = .none,
    pressed_click: ?HandlerIdentity = null,
    pressed_element_id: ?u64 = null,
    cursor_style: CursorStyle = .arrow,

    last_virtual_list_stats: VirtualListStats = .{},
    ime_preedit_buf: std.ArrayList(u8) = .empty,

    next_hitbox_id: u32 = 1,
    next_hitbox_order: u32 = 1,
    next_overlay_seq: u32 = 1,

    window_handle: WindowHandle = WindowHandle.noop,

    // Borrowed handles into App / Window subsystems (never owned by FrameContext).
    entities: *EntityStore,
    focus: *FocusTree,
    text_system: *TextSystem,

    pub fn init(
        allocator: std.mem.Allocator,
        viewport_size: Size,
        scale_factor: f32,
        entities: *EntityStore,
        focus: *FocusTree,
        text_system: *TextSystem,
    ) !FrameContext {
        const safe_size = Size{
            .width = std.math.clamp(types.sanitizeNonNeg(viewport_size.width), 1.0, 16384.0),
            .height = std.math.clamp(types.sanitizeNonNeg(viewport_size.height), 1.0, 16384.0),
        };
        const safe_scale = if (std.math.isFinite(scale_factor) and scale_factor > 0.0 and scale_factor <= 16.0)
            scale_factor
        else
            1.0;

        var ctx = FrameContext{
            .allocator = allocator,
            .viewport_size = safe_size,
            .scale_factor = safe_scale,
            .seen_entity_gen = entities.change_generation,
            .frame_arenas = .{
                std.heap.ArenaAllocator.init(allocator),
                std.heap.ArenaAllocator.init(allocator),
            },
            .scene = Scene.init(allocator),
            .layout_tree = LayoutTree.init(allocator),
            .entities = entities,
            .focus = focus,
            .text_system = text_system,
        };
        errdefer ctx.deinit();

        // Pre-warm reusable containers so steady-state frames avoid growth allocations.
        try ctx.scroll_offsets.ensureTotalCapacity(allocator, 32);
        try ctx.hitboxes.ensureTotalCapacity(allocator, 64);
        try ctx.deferred_overlays.ensureTotalCapacity(allocator, 8);
        try ctx.frame_focusables.ensureTotalCapacity(allocator, 32);
        try ctx.layout_tree.nodes.ensureTotalCapacity(allocator, 128);

        // Pre-heat both frame arenas with single contiguous 128 KiB slabs so steady-state frames
        // allocate 0 bytes and hitboxes/hover-leave contexts stay valid across frames.
        for (&ctx.frame_arenas) |*arena| {
            _ = try arena.allocator().alloc(u8, 128 * 1024);
            _ = arena.reset(.retain_capacity);
        }

        return ctx;
    }

    pub fn deinit(self: *FrameContext) void {
        self.ime_preedit_buf.deinit(self.allocator);
        self.frame_focusables.deinit(self.allocator);
        self.deferred_overlays.deinit(self.allocator);
        self.hitboxes.deinit(self.allocator);
        self.scroll_offsets.deinit(self.allocator);
        for (&self.frame_arenas) |*arena| {
            arena.deinit();
        }
        self.layout_tree.deinit();
        self.scene.deinit();
    }

    pub fn bindExternalDirtyFlag(self: *FrameContext, flag: ?*bool) void {
        self.external_dirty = flag;
        if (flag) |f| {
            if (self.dirty) f.* = true;
        }
    }

    pub fn setWindowHandle(self: *FrameContext, handle: WindowHandle) void {
        self.window_handle = handle;
    }

    pub fn frameAllocator(self: *FrameContext) std.mem.Allocator {
        return self.frame_arenas[self.active_arena].allocator();
    }

    /// Format a temporary string into the per-frame arena (0 backing-heap allocations in steady state).
    pub fn frameAllocPrint(self: *FrameContext, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.frame_arenas[self.active_arena].allocator(), fmt, args);
    }

    pub fn currentCursorStyle(self: *const FrameContext) CursorStyle {
        return self.cursor_style;
    }

    pub fn markDirty(self: *FrameContext) void {
        self.dirty = true;
        if (self.external_dirty) |f| {
            f.* = true;
        }
    }

    pub fn isDirty(self: *const FrameContext) bool {
        if (self.dirty) return true;
        if (self.external_dirty) |f| {
            if (f.*) return true;
        }
        return self.entities.change_generation != self.seen_entity_gen;
    }

    pub fn clearDirty(self: *FrameContext) void {
        self.dirty = false;
        if (self.external_dirty) |f| {
            f.* = false;
        }
        self.seen_entity_gen = self.entities.change_generation;
    }

    pub fn viewportBounds(self: *const FrameContext) Bounds {
        return Bounds.init(0, 0, self.viewport_size.width, self.viewport_size.height);
    }

    pub fn viewportMask(self: *const FrameContext) ContentMask {
        return .{ .bounds = self.viewportBounds() };
    }

    pub fn scrollOffset(self: *const FrameContext, scroll_id: u64) Point {
        return self.scroll_offsets.get(scroll_id) orelse Point.zero;
    }

    pub fn setScrollOffset(self: *FrameContext, scroll_id: u64, offset: Point) !void {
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
        self.markDirty();
    }

    pub fn scrollBy(self: *FrameContext, scroll_id: u64, dx: f32, dy: f32, max_offset: Size) !Point {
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

    pub fn isElementHovered(self: *const FrameContext, element_id: u64) bool {
        return element_id != 0 and self.hovered_element_id == element_id;
    }

    pub fn isElementPressed(self: *const FrameContext, element_id: u64) bool {
        return element_id != 0 and self.pressed_element_id == element_id;
    }

    pub fn isBoundsHovered(self: *const FrameContext, bounds: Bounds, clip: Bounds) bool {
        if (!self.has_mouse_position or bounds.isEmpty() or clip.isEmpty()) return false;
        return clip.contains(self.mouse_position) and bounds.contains(self.mouse_position);
    }

    /// True iff `id` is under the current pointer position and not occluded by any higher `opaque_hit` layer.
    pub fn isHitboxHovered(self: *const FrameContext, id: HitboxId) bool {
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

    pub fn isFocused(self: *const FrameContext, id: FocusId) bool {
        return self.focus.isFocused(id);
    }

    pub fn isWithinFocused(self: *const FrameContext, id: FocusId) bool {
        return self.focus.isWithinFocused(id);
    }

    pub fn imePreedit(self: *const FrameContext) []const u8 {
        return self.ime_preedit_buf.items;
    }

    pub fn setImePreedit(self: *FrameContext, txt: []const u8) !void {
        self.ime_preedit_buf.clearRetainingCapacity();
        try self.ime_preedit_buf.appendSlice(self.allocator, txt);
        self.markDirty();
    }

    pub fn clearImePreedit(self: *FrameContext) void {
        self.ime_preedit_buf.clearRetainingCapacity();
    }

    pub fn registerHitbox(self: *FrameContext, hb: Hitbox) !HitboxId {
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

    pub fn registerFocusable(self: *FrameContext, id: FocusId) !void {
        if (id == .none) return;
        for (self.frame_focusables.items) |existing| {
            if (existing == id) return;
        }
        try self.frame_focusables.append(self.allocator, id);
    }

    /// Queue a type-erased deferred floating overlay up to `MAX_DEFERRED_OVERLAYS`.
    /// Returns the monotonically assigned sequence number, or `null` if the per-frame cap was reached.
    pub fn pushDeferredOverlay(self: *FrameContext, ov: DeferredOverlay) !?u32 {
        if (self.deferred_overlays.items.len >= MAX_DEFERRED_OVERLAYS) return null;
        const seq = self.next_overlay_seq;
        self.next_overlay_seq +|= 1;
        var entry = ov;
        entry.seq = seq;
        try self.deferred_overlays.append(self.allocator, entry);
        return seq;
    }

    pub fn sortHitboxes(self: *FrameContext) void {
        if (self.hitboxes.items.len > 1) {
            std.mem.sort(Hitbox, self.hitboxes.items, {}, hitboxOrderLess);
        }
    }

    /// Prepaint all queued deferred overlays in ascending `(z_index, seq)` order using an
    /// index-based loop so nested overlays appended during prepaint cannot dangle slices,
    /// then re-sort into final `(z_index, prepaint_order)` order matching hitbox precedence.
    pub fn prepaintDeferredOverlays(self: *FrameContext) !void {
        if (self.deferred_overlays.items.len > 1) {
            std.mem.sort(DeferredOverlay, self.deferred_overlays.items, {}, overlayDeferredSeqLess);
        }
        var ov_idx: usize = 0;
        while (ov_idx < self.deferred_overlays.items.len) : (ov_idx += 1) {
            const order = self.next_hitbox_order;
            self.deferred_overlays.items[ov_idx].prepaint_order = order;
            const entry = self.deferred_overlays.items[ov_idx];
            try entry.prepaint_fn(entry.ptr, self);
        }
        if (self.deferred_overlays.items.len > 1) {
            std.mem.sort(DeferredOverlay, self.deferred_overlays.items, {}, overlayPaintOrderLess);
        }
    }

    /// Paint all prepainted deferred overlays in final ascending `(z_index, prepaint_order)` order.
    pub fn paintDeferredOverlays(self: *FrameContext) !void {
        for (self.deferred_overlays.items) |ov| {
            try ov.paint_fn(ov.ptr, self);
        }
    }

    /// Collect rendered focus handles from sorted hitboxes, scoped to the topmost modal overlay when open.
    pub fn collectFrameFocusables(self: *FrameContext) !void {
        self.frame_focusables.clearRetainingCapacity();
        const modal_cutoff: ?struct { z: i32, order: u32 } = if (self.deferred_overlays.items.len > 0) blk: {
            const top_ov = self.deferred_overlays.items[self.deferred_overlays.items.len - 1];
            break :blk .{ .z = top_ov.z_index, .order = top_ov.prepaint_order };
        } else null;

        for (self.hitboxes.items) |hb| {
            if (hb.focus_id == .none) continue;
            if (modal_cutoff) |cut| {
                if (hb.z_index < cut.z or (hb.z_index == cut.z and hb.order < cut.order)) continue;
            }
            try self.registerFocusable(hb.focus_id);
        }
    }

    /// Return the topmost hitbox containing `pos` (respecting z-order and scissor clips).
    pub fn hitTest(self: *const FrameContext, pos: Point) ?*const Hitbox {
        var i: usize = self.hitboxes.items.len;
        while (i > 0) {
            i -= 1;
            const hb = &self.hitboxes.items[i];
            if (hb.contains(pos)) return hb;
        }
        return null;
    }

    /// Return window chrome hit classification at logical coordinate `pt`.
    /// Walks hitboxes top-down in strict `(z_index, order)` order; the topmost hitbox containing `pt`
    /// (clipped by `clip_bounds`) with `chrome_hit != .client`, `opaque_hit`, or any click/mouse_down/
    /// hover/scroll handler decides the return value.
    pub fn hitTestChrome(self: *const FrameContext, pt: Point) ChromeHit {
        var i: usize = self.hitboxes.items.len;
        while (i > 0) {
            i -= 1;
            const hb = &self.hitboxes.items[i];
            if (!hb.contains(pt)) continue;
            if (hb.chrome_hit != .client or hb.opaque_hit or hb.hasPointerHandler()) {
                return hb.chrome_hit;
            }
        }
        return .client;
    }

    pub fn beginFrame(self: *FrameContext) void {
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

    pub fn endFrame(self: *FrameContext) void {
        // Keep the active frame arena intact after rendering so hitbox callback contexts
        // and formatted strings remain valid across input dispatch between frames.
        self.clearDirty();
        if (self.text_system.needsRedrawAfterOverflow()) {
            self.markDirty();
        }
        self.frame_count += 1;
    }

    pub fn syncHoverState(self: *FrameContext, pos: Point, mark_dirty_on_change: bool) bool {
        const top = self.hitTest(pos);
        const new_hb_id: HitboxId = if (top) |h| h.id else .none;
        const new_el_id: ?u64 = if (top) |h| (if (h.element_id != 0) h.element_id else null) else null;
        const new_cursor: CursorStyle = if (top) |h| h.cursor else .arrow;

        const prev_hb_id = self.hovered_hitbox_id;
        const prev_el_id = self.hovered_element_id;
        const prev_cursor = self.cursor_style;

        self.cursor_style = new_cursor;
        if (new_cursor != prev_cursor) {
            self.window_handle.setCursorStyle(new_cursor);
        }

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
                self.markDirty();
            }
        }
        return top != null;
    }

    pub fn dispatchMouseMove(self: *FrameContext, raw_pos: Point) bool {
        const pos = Point{
            .x = types.sanitizeFloat(raw_pos.x, 0.0),
            .y = types.sanitizeFloat(raw_pos.y, 0.0),
        };
        self.mouse_position = pos;
        self.has_mouse_position = true;
        return self.syncHoverState(pos, true);
    }

    pub fn dispatchMouseDown(
        self: *FrameContext,
        raw_pos: Point,
        button: MouseButton,
        click_count: u8,
        modifiers: KeyModifiers,
    ) bool {
        const pos = Point{
            .x = types.sanitizeFloat(raw_pos.x, 0.0),
            .y = types.sanitizeFloat(raw_pos.y, 0.0),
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
                    self.markDirty();
                }
            }
            if (hb.on_mouse_down) |cb| {
                cb(hb.on_mouse_down_ctx, .{
                    .position = pos,
                    .button = button,
                    .click_count = click_count,
                    .modifiers = modifiers,
                    .hitbox_id = hb.id,
                    .element_id = hb.element_id,
                    .bounds = hb.bounds,
                }, self);
                handled = true;
                self.markDirty();
                break;
            }
            if (hb.opaque_hit) {
                handled = true;
                break;
            }
        }
        if (set_pressed) self.markDirty();
        return handled or focused_any;
    }

    pub fn dispatchMouseUp(
        self: *FrameContext,
        raw_pos: Point,
        button: MouseButton,
        modifiers: KeyModifiers,
    ) bool {
        const pos = Point{
            .x = types.sanitizeFloat(raw_pos.x, 0.0),
            .y = types.sanitizeFloat(raw_pos.y, 0.0),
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
                        .button = button,
                        .click_count = 1,
                        .modifiers = modifiers,
                        .hitbox_id = hb.id,
                        .element_id = hb.element_id,
                        .bounds = hb.bounds,
                    }, self);
                    handled = true;
                    self.markDirty();
                }
                break;
            }
            if (hb.opaque_hit) {
                handled = true;
                break;
            }
        }
        if (had_press) self.markDirty();
        return handled;
    }

    pub fn dispatchScrollWheel(self: *FrameContext, raw_pos: Point, raw_dx: f32, raw_dy: f32) !bool {
        const pos = Point{
            .x = types.sanitizeFloat(raw_pos.x, 0.0),
            .y = types.sanitizeFloat(raw_pos.y, 0.0),
        };
        self.mouse_position = pos;
        self.has_mouse_position = true;
        const dx = types.sanitizeFloat(raw_dx, 0.0);
        const dy = types.sanitizeFloat(raw_dy, 0.0);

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
                self.markDirty();
                return true;
            }
            if (hb.opaque_hit) return false;
        }
        return false;
    }
};

test "FrameContext chrome hit-testing, cursor handle dispatch, and type-erased overlays" {
    var entities = EntityStore.init(std.testing.allocator);
    defer entities.deinit();
    var focus = FocusTree.init(std.testing.allocator);
    defer focus.deinit();
    var ts = try TextSystem.init(std.testing.allocator);
    defer ts.deinit();

    var frame = try FrameContext.init(
        std.testing.allocator,
        .{ .width = 800, .height = 600 },
        1.0,
        &entities,
        &focus,
        &ts,
    );
    defer frame.deinit();

    const MockOs = struct {
        cursor_changes: u32 = 0,
        last_cursor: CursorStyle = .arrow,
        minimized: u32 = 0,

        fn minimize(ptr: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.minimized += 1;
        }
        fn toggleMax(_: *anyopaque) void {}
        fn close(_: *anyopaque) void {}
        fn setCursor(ptr: *anyopaque, style: CursorStyle) void {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.cursor_changes += 1;
            self.last_cursor = style;
        }
        fn handle(self: *@This()) WindowHandle {
            return .{
                .ptr = self,
                .vtable = &.{
                    .minimize = minimize,
                    .toggle_maximize = toggleMax,
                    .close = close,
                    .set_cursor = setCursor,
                },
            };
        }
    };

    var mock_os = MockOs{};
    frame.setWindowHandle(mock_os.handle());

    const Dummy = struct {
        fn onClick(_: ?*anyopaque, _: ClickEvent, f: *FrameContext) void {
            f.window_handle.minimize();
        }
    };

    // Titlebar drag region (z=0, order=1) + brand label (no handlers) + clickable button (order=3)
    _ = try frame.registerHitbox(.{
        .bounds = Bounds.init(0, 0, 800, 42),
        .clip_bounds = Bounds.init(0, 0, 800, 600),
        .z_index = 0,
        .chrome_hit = .caption,
    });
    _ = try frame.registerHitbox(.{
        .element_id = 1,
        .bounds = Bounds.init(10, 4, 120, 34),
        .clip_bounds = Bounds.init(0, 0, 800, 600),
        .z_index = 0,
    });
    _ = try frame.registerHitbox(.{
        .element_id = 2,
        .bounds = Bounds.init(700, 6, 30, 30),
        .clip_bounds = Bounds.init(0, 0, 800, 600),
        .z_index = 0,
        .cursor = .pointer,
        .on_click = Dummy.onClick,
    });
    frame.sortHitboxes();

    // Empty drag area and non-interactive brand area return .caption; clickable button returns .client.
    try std.testing.expectEqual(ChromeHit.caption, frame.hitTestChrome(.{ .x = 400, .y = 20 }));
    try std.testing.expectEqual(ChromeHit.caption, frame.hitTestChrome(.{ .x = 40, .y = 20 }));
    try std.testing.expectEqual(ChromeHit.client, frame.hitTestChrome(.{ .x = 715, .y = 20 }));
    try std.testing.expectEqual(ChromeHit.client, frame.hitTestChrome(.{ .x = 400, .y = 200 }));

    // Moving onto pointer button notifies WindowHandle.setCursorStyle automatically.
    _ = frame.dispatchMouseMove(.{ .x = 715, .y = 20 });
    try std.testing.expectEqual(CursorStyle.pointer, frame.currentCursorStyle());
    try std.testing.expectEqual(CursorStyle.pointer, mock_os.last_cursor);
    try std.testing.expectEqual(@as(u32, 1), mock_os.cursor_changes);

    // Clicking button triggers window_handle.minimize().
    _ = frame.dispatchMouseDown(.{ .x = 715, .y = 20 }, .left, 1, KeyModifiers.none);
    _ = frame.dispatchMouseUp(.{ .x = 715, .y = 20 }, .left, KeyModifiers.none);
    try std.testing.expectEqual(@as(u32, 1), mock_os.minimized);

    // Opaque modal backdrop above titlebar blocks dragging through the modal.
    _ = try frame.registerHitbox(.{
        .bounds = Bounds.init(0, 0, 800, 600),
        .clip_bounds = Bounds.init(0, 0, 800, 600),
        .z_index = 200,
        .opaque_hit = true,
    });
    frame.sortHitboxes();
    try std.testing.expectEqual(ChromeHit.client, frame.hitTestChrome(.{ .x = 400, .y = 20 }));
}
