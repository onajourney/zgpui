const std = @import("std");
const types = @import("types.zig");

pub const Bounds = types.Bounds;
pub const Edges = types.Edges;
pub const Point = types.Point;
pub const Size = types.Size;
pub const FlexDirection = types.FlexDirection;
pub const JustifyContent = types.JustifyContent;
pub const AlignItems = types.AlignItems;
pub const Position = types.Position;
pub const Overflow = types.Overflow;
pub const Length = types.Length;

pub const Display = enum(u8) {
    flex,
    none,
};

pub const AlignSelf = enum(u8) {
    auto,
    stretch,
    flex_start,
    center,
    flex_end,
};

/// Upper bound on any sanitized layout coordinate or dimension to prevent float overflow/Inf.
pub const MAX_DIMENSION: f32 = 1.0e7;
/// Maximum recursion depth for safety against adversarial deeply nested trees.
pub const MAX_LAYOUT_DEPTH: u32 = 512;

pub const Style = struct {
    display: Display = .flex,
    position: Position = .relative,
    flex_direction: FlexDirection = .row,
    justify_content: JustifyContent = .flex_start,
    align_items: AlignItems = .stretch,
    align_self: AlignSelf = .auto,
    flex_grow: f32 = 0,
    flex_shrink: f32 = 1,
    flex_basis: Length = .auto,
    width: Length = .auto,
    height: Length = .auto,
    min_width: Length = .auto,
    min_height: Length = .auto,
    max_width: Length = .auto,
    max_height: Length = .auto,
    padding: Edges = Edges.zero,
    margin: Edges = Edges.zero,
    border_widths: Edges = Edges.zero,
    gap: f32 = 0,
    inset_top: ?f32 = null,
    inset_right: ?f32 = null,
    inset_bottom: ?f32 = null,
    inset_left: ?f32 = null,
    overflow: Overflow = .visible,
};

pub const NodeId = enum(u32) {
    none = std.math.maxInt(u32),
    _,
};

pub const MeasureFn = *const fn (
    ctx: ?*anyopaque,
    known_width: ?f32,
    known_height: ?f32,
    available_width: ?f32,
    available_height: ?f32,
) Size;

pub const Measure = union(enum) {
    none,
    intrinsic: Size,
    callback: struct {
        ctx: ?*anyopaque = null,
        func: MeasureFn,
    },
};

pub const ComputedLayout = struct {
    bounds: Bounds = Bounds.zero,
    /// Inner content area (bounds inset by border_widths + padding).
    content_bounds: Bounds = Bounds.zero,
    /// Measured inner extent of normal-flow children (used for scroll clamping).
    content_size: Size = Size.zero,
};

const MeasureCacheEntry = struct {
    valid: bool = false,
    known_w: f32 = -1,
    known_h: f32 = -1,
    avail_w: f32 = -1,
    avail_h: f32 = -1,
    result: Size = Size.zero,
};

const LayoutNode = struct {
    style: Style,
    measure: Measure = .none,

    parent: NodeId = .none,
    first_child: NodeId = .none,
    last_child: NodeId = .none,
    next_sibling: NodeId = .none,
    child_count: u32 = 0,

    // Per-pass flex scratch fields stored inline (0 allocations during `compute()`).
    flex_base: f32 = 0,
    hypothetical_main: f32 = 0,
    target_main: f32 = 0,
    min_main_bound: f32 = 0,
    max_main_bound: f32 = MAX_DIMENSION,
    flex_violation: f32 = 0,
    cross_size: f32 = 0,
    frozen: bool = false,

    // 2-slot intrinsic measure cache prevents exponential blowup on deeply nested trees.
    cache: [2]MeasureCacheEntry = .{ .{}, .{} },
    cache_next: u1 = 0,

    computed: ComputedLayout = .{},
};

fn sanitizeDim(v: f32) f32 {
    if (!std.math.isFinite(v) or v <= 0.0) return 0.0;
    return @min(v, MAX_DIMENSION);
}

fn sanitizeSigned(v: f32) f32 {
    if (!std.math.isFinite(v)) return 0.0;
    return std.math.clamp(v, -MAX_DIMENSION, MAX_DIMENSION);
}

fn sanitizeFlex(v: f32) f32 {
    if (!std.math.isFinite(v) or v <= 0.0) return 0.0;
    return @min(v, 1.0e6);
}

fn sanitizeEdgesNonNeg(e: Edges) Edges {
    return .{
        .top = sanitizeDim(e.top),
        .right = sanitizeDim(e.right),
        .bottom = sanitizeDim(e.bottom),
        .left = sanitizeDim(e.left),
    };
}

fn sanitizeMargins(e: Edges) Edges {
    return .{
        .top = sanitizeSigned(e.top),
        .right = sanitizeSigned(e.right),
        .bottom = sanitizeSigned(e.bottom),
        .left = sanitizeSigned(e.left),
    };
}

fn sanitizeSize(s: Size) Size {
    return .{
        .width = sanitizeDim(s.width),
        .height = sanitizeDim(s.height),
    };
}

fn sanitizeBounds(b: Bounds) Bounds {
    return .{
        .origin = .{
            .x = sanitizeSigned(b.origin.x),
            .y = sanitizeSigned(b.origin.y),
        },
        .size = sanitizeSize(b.size),
    };
}

fn resolveLength(len: Length, parent_dim: ?f32) ?f32 {
    return switch (len) {
        .auto => null,
        .px => |v| sanitizeDim(v),
        .percent => |p| blk: {
            const pd = parent_dim orelse break :blk null;
            if (!std.math.isFinite(p) or p <= 0.0) break :blk 0.0;
            const clamped_p = @min(p, 1.0e5);
            break :blk sanitizeDim(sanitizeDim(pd) * (clamped_p / 100.0));
        },
    };
}

fn resolveMinMax(min_len: Length, max_len: Length, parent_dim: ?f32, min_floor: f32) struct { min: f32, max: f32 } {
    const resolved_min = @max(min_floor, resolveLength(min_len, parent_dim) orelse 0.0);
    const raw_max = resolveLength(max_len, parent_dim) orelse MAX_DIMENSION;
    const resolved_max = @max(resolved_min, raw_max);
    return .{ .min = resolved_min, .max = resolved_max };
}

fn clampDim(v: f32, min_v: f32, max_v: f32) f32 {
    const s = sanitizeDim(v);
    if (s < min_v) return min_v;
    if (s > max_v) return max_v;
    return s;
}

fn effectiveAlign(parent_align: AlignItems, child_self: AlignSelf) AlignItems {
    return switch (child_self) {
        .auto => parent_align,
        .stretch => .stretch,
        .flex_start => .flex_start,
        .center => .center,
        .flex_end => .flex_end,
    };
}

fn optToKey(v: ?f32) f32 {
    return if (v) |x| sanitizeDim(x) else -1.0;
}

/// Pure-Zig per-frame arena-backed CSS Flexbox layout solver.
/// Uses flat intrusive node storage so `compute()` performs 0 heap allocations.
pub const LayoutTree = struct {
    allocator: std.mem.Allocator,
    nodes: std.ArrayList(LayoutNode) = .empty,

    pub fn init(allocator: std.mem.Allocator) LayoutTree {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *LayoutTree) void {
        self.nodes.deinit(self.allocator);
    }

    pub fn clearRetainingCapacity(self: *LayoutTree) void {
        self.nodes.clearRetainingCapacity();
    }

    pub fn nodeCount(self: *const LayoutTree) usize {
        return self.nodes.items.len;
    }

    /// Add a layout node with an optional intrinsic size or measure callback.
    pub fn addNode(self: *LayoutTree, style: Style, measure: Measure) !NodeId {
        if (self.nodes.items.len >= std.math.maxInt(u32) - 1) return error.LayoutTreeFull;
        const id: NodeId = @enumFromInt(@as(u32, @intCast(self.nodes.items.len)));
        try self.nodes.append(self.allocator, .{
            .style = style,
            .measure = measure,
        });
        return id;
    }

    /// Shorthand for adding a container flex node with no intrinsic measure.
    pub fn addContainer(self: *LayoutTree, style: Style) !NodeId {
        return self.addNode(style, .none);
    }

    /// Shorthand for adding a leaf node with a fixed intrinsic size.
    pub fn addLeaf(self: *LayoutTree, style: Style, intrinsic_size: Size) !NodeId {
        return self.addNode(style, .{ .intrinsic = intrinsic_size });
    }

    /// Append `child` as the last child of `parent`. Rejects invalid IDs, reparenting, and cycles.
    pub fn appendChild(self: *LayoutTree, parent: NodeId, child: NodeId) !void {
        if (parent == .none or child == .none or parent == child) return error.InvalidLayoutNode;
        const p_idx = @intFromEnum(parent);
        const c_idx = @intFromEnum(child);
        if (p_idx >= self.nodes.items.len or c_idx >= self.nodes.items.len) return error.InvalidLayoutNode;

        // Prevent duplicate attachment or cycles.
        if (self.nodes.items[c_idx].parent != .none) return error.NodeAlreadyHasParent;
        var walk = parent;
        var steps: usize = 0;
        while (walk != .none and steps < self.nodes.items.len) : (steps += 1) {
            if (walk == child) return error.LayoutCycle;
            walk = self.nodes.items[@intFromEnum(walk)].parent;
        }

        self.nodes.items[c_idx].parent = parent;
        self.nodes.items[c_idx].next_sibling = .none;

        const p = &self.nodes.items[p_idx];
        if (p.last_child == .none) {
            p.first_child = child;
            p.last_child = child;
        } else {
            self.nodes.items[@intFromEnum(p.last_child)].next_sibling = child;
            p.last_child = child;
        }
        p.child_count += 1;
    }

    pub fn layout(self: *const LayoutTree, id: NodeId) ComputedLayout {
        if (id == .none) return .{};
        const idx = @intFromEnum(id);
        if (idx >= self.nodes.items.len) return .{};
        return self.nodes.items[idx].computed;
    }

    pub fn bounds(self: *const LayoutTree, id: NodeId) Bounds {
        return self.layout(id).bounds;
    }

    /// Solve flexbox layout for the tree rooted at `root` within `available_size`.
    /// Defensive against NaN/Inf/negative inputs and deep trees (never panics or blows stack).
    pub fn compute(self: *LayoutTree, root: NodeId, available_size: Size) void {
        if (root == .none) return;
        const root_idx = @intFromEnum(root);
        if (root_idx >= self.nodes.items.len) return;

        // Reset measure caches for a fresh solve.
        for (self.nodes.items) |*n| {
            n.cache[0].valid = false;
            n.cache[1].valid = false;
            n.cache_next = 0;
            n.computed = .{};
        }

        const avail = sanitizeSize(available_size);
        const root_node = &self.nodes.items[root_idx];
        if (root_node.style.display == .none) {
            self.zeroSubtree(root, 0);
            return;
        }

        const root_pad = sanitizeEdgesNonNeg(root_node.style.padding);
        const root_border = sanitizeEdgesNonNeg(root_node.style.border_widths);
        const min_w_floor = sanitizeDim(root_pad.horizontalTotal() + root_border.horizontalTotal());
        const min_h_floor = sanitizeDim(root_pad.verticalTotal() + root_border.verticalTotal());

        const w_mm = resolveMinMax(root_node.style.min_width, root_node.style.max_width, avail.width, min_w_floor);
        const h_mm = resolveMinMax(root_node.style.min_height, root_node.style.max_height, avail.height, min_h_floor);

        const root_margin = sanitizeMargins(root_node.style.margin);
        const avail_w_after_margin = sanitizeDim(avail.width - root_margin.horizontalTotal());
        const avail_h_after_margin = sanitizeDim(avail.height - root_margin.verticalTotal());

        const root_w_opt = resolveLength(root_node.style.width, avail.width);
        const root_h_opt = resolveLength(root_node.style.height, avail.height);

        const measured = if (root_w_opt == null or root_h_opt == null)
            self.measureNode(
                root,
                if (root_w_opt) |w| clampDim(w, w_mm.min, w_mm.max) else null,
                if (root_h_opt) |h| clampDim(h, h_mm.min, h_mm.max) else null,
                avail_w_after_margin,
                avail_h_after_margin,
                0,
            )
        else
            Size.zero;

        const final_w = clampDim(root_w_opt orelse measured.width, w_mm.min, w_mm.max);
        const final_h = clampDim(root_h_opt orelse measured.height, h_mm.min, h_mm.max);

        const root_origin = Point{
            .x = sanitizeSigned(root_margin.left),
            .y = sanitizeSigned(root_margin.top),
        };

        self.layoutNode(root, root_origin, .{ .width = final_w, .height = final_h }, 0);
    }

    /// Solve layout for a detached subtree rooted at `root` with an exact origin and size.
    /// Used by `VirtualList` and `AnchoredOverlay` to lay out visible rows/modals in O(visible) time
    /// without disturbing already-computed sibling subtrees in the same `LayoutTree`.
    pub fn computeAt(self: *LayoutTree, root: NodeId, origin: Point, fixed_size: Size) void {
        if (root == .none) return;
        const root_idx = @intFromEnum(root);
        if (root_idx >= self.nodes.items.len) return;
        const safe_origin = Point{
            .x = sanitizeSigned(origin.x),
            .y = sanitizeSigned(origin.y),
        };
        const safe_size = sanitizeSize(fixed_size);
        self.layoutNode(root, safe_origin, safe_size, 0);
    }

    /// Measure intrinsic size of a subtree within optional available dimensions.
    pub fn measureSubtree(self: *LayoutTree, root: NodeId, avail_w: ?f32, avail_h: ?f32) Size {
        return self.measureNode(root, null, null, avail_w, avail_h, 0);
    }

    fn zeroSubtree(self: *LayoutTree, id: NodeId, depth: u32) void {
        if (id == .none or depth > MAX_LAYOUT_DEPTH) return;
        const idx = @intFromEnum(id);
        if (idx >= self.nodes.items.len) return;
        self.nodes.items[idx].computed = .{};
        var child = self.nodes.items[idx].first_child;
        while (child != .none) {
            const next = self.nodes.items[@intFromEnum(child)].next_sibling;
            self.zeroSubtree(child, depth + 1);
            child = next;
        }
    }

    fn measureNode(
        self: *LayoutTree,
        id: NodeId,
        known_w: ?f32,
        known_h: ?f32,
        avail_w: ?f32,
        avail_h: ?f32,
        depth: u32,
    ) Size {
        if (id == .none or depth >= MAX_LAYOUT_DEPTH) return Size.zero;
        const idx = @intFromEnum(id);
        if (idx >= self.nodes.items.len) return Size.zero;

        const kw_key = optToKey(known_w);
        const kh_key = optToKey(known_h);
        const aw_key = optToKey(avail_w);
        const ah_key = optToKey(avail_h);

        // Check 2-slot cache first.
        {
            const n = &self.nodes.items[idx];
            if (n.style.display == .none) return Size.zero;
            for (n.cache) |entry| {
                if (entry.valid and
                    entry.known_w == kw_key and
                    entry.known_h == kh_key and
                    entry.avail_w == aw_key and
                    entry.avail_h == ah_key)
                {
                    return entry.result;
                }
            }
        }

        const style = self.nodes.items[idx].style;
        const measure = self.nodes.items[idx].measure;
        const pad = sanitizeEdgesNonNeg(style.padding);
        const border = sanitizeEdgesNonNeg(style.border_widths);
        const pb_h = sanitizeDim(pad.horizontalTotal() + border.horizontalTotal());
        const pb_v = sanitizeDim(pad.verticalTotal() + border.verticalTotal());

        const w_mm = resolveMinMax(style.min_width, style.max_width, avail_w, pb_h);
        const h_mm = resolveMinMax(style.min_height, style.max_height, avail_h, pb_v);

        const resolved_w: ?f32 = if (known_w) |w|
            clampDim(w, w_mm.min, w_mm.max)
        else if (resolveLength(style.width, avail_w)) |w|
            clampDim(w, w_mm.min, w_mm.max)
        else
            null;

        const resolved_h: ?f32 = if (known_h) |h|
            clampDim(h, h_mm.min, h_mm.max)
        else if (resolveLength(style.height, avail_h)) |h|
            clampDim(h, h_mm.min, h_mm.max)
        else
            null;

        var result: Size = undefined;

        if (resolved_w != null and resolved_h != null) {
            result = .{ .width = resolved_w.?, .height = resolved_h.? };
        } else if (self.nodes.items[idx].first_child == .none) {
            // Leaf node.
            const intrinsic = switch (measure) {
                .none => Size.zero,
                .intrinsic => |s| sanitizeSize(s),
                .callback => |cb| blk: {
                    const inner_kw = if (resolved_w) |w| sanitizeDim(w - pb_h) else null;
                    const inner_kh = if (resolved_h) |h| sanitizeDim(h - pb_v) else null;
                    const inner_aw = if (resolved_w) |w| sanitizeDim(w - pb_h) else if (avail_w) |w| sanitizeDim(w - pb_h) else null;
                    const inner_ah = if (resolved_h) |h| sanitizeDim(h - pb_v) else if (avail_h) |h| sanitizeDim(h - pb_v) else null;
                    break :blk sanitizeSize(cb.func(cb.ctx, inner_kw, inner_kh, inner_aw, inner_ah));
                },
            };
            result = .{
                .width = resolved_w orelse clampDim(intrinsic.width + pb_h, w_mm.min, w_mm.max),
                .height = resolved_h orelse clampDim(intrinsic.height + pb_v, h_mm.min, h_mm.max),
            };
        } else {
            // Flex container intrinsic measurement.
            const is_row = (style.flex_direction == .row);
            const gap = sanitizeDim(style.gap);
            const inner_avail_w: ?f32 = if (resolved_w) |w|
                sanitizeDim(w - pb_h)
            else if (avail_w) |w|
                sanitizeDim(w - pb_h)
            else
                null;
            const inner_avail_h: ?f32 = if (resolved_h) |h|
                sanitizeDim(h - pb_v)
            else if (avail_h) |h|
                sanitizeDim(h - pb_v)
            else
                null;

            var main_sum: f32 = 0;
            var cross_max: f32 = 0;
            var flow_count: u32 = 0;

            var child = self.nodes.items[idx].first_child;
            while (child != .none) {
                const c_idx = @intFromEnum(child);
                const c_style = self.nodes.items[c_idx].style;
                const next = self.nodes.items[c_idx].next_sibling;
                if (c_style.display == .flex and c_style.position == .relative) {
                    const cm = sanitizeMargins(c_style.margin);
                    const c_avail_w: ?f32 = if (inner_avail_w) |w| sanitizeDim(w - cm.horizontalTotal()) else null;
                    const c_avail_h: ?f32 = if (inner_avail_h) |h| sanitizeDim(h - cm.verticalTotal()) else null;
                    const c_size = self.measureNode(child, null, null, c_avail_w, c_avail_h, depth + 1);
                    if (is_row) {
                        main_sum = sanitizeDim(main_sum + c_size.width + cm.horizontalTotal());
                        cross_max = @max(cross_max, sanitizeDim(c_size.height + cm.verticalTotal()));
                    } else {
                        main_sum = sanitizeDim(main_sum + c_size.height + cm.verticalTotal());
                        cross_max = @max(cross_max, sanitizeDim(c_size.width + cm.horizontalTotal()));
                    }
                    flow_count += 1;
                }
                child = next;
            }
            if (flow_count > 1) {
                main_sum = sanitizeDim(main_sum + gap * @as(f32, @floatFromInt(flow_count - 1)));
            }

            const intrinsic_w = if (is_row) main_sum else cross_max;
            const intrinsic_h = if (is_row) cross_max else main_sum;
            result = .{
                .width = resolved_w orelse clampDim(intrinsic_w + pb_h, w_mm.min, w_mm.max),
                .height = resolved_h orelse clampDim(intrinsic_h + pb_v, h_mm.min, h_mm.max),
            };
        }

        result = sanitizeSize(result);
        const slot = self.nodes.items[idx].cache_next;
        self.nodes.items[idx].cache[slot] = .{
            .valid = true,
            .known_w = kw_key,
            .known_h = kh_key,
            .avail_w = aw_key,
            .avail_h = ah_key,
            .result = result,
        };
        self.nodes.items[idx].cache_next = slot ^ 1;
        return result;
    }

    /// Measure a flex item's CSS Flexbox §4.5 content size suggestion along the parent's main axis,
    /// ignoring the item's own specified `width` (for row) or `height` (for column).
    fn measureContentMain(
        self: *LayoutTree,
        id: NodeId,
        is_row: bool,
        avail_w: ?f32,
        avail_h: ?f32,
        depth: u32,
    ) f32 {
        if (id == .none or depth >= MAX_LAYOUT_DEPTH) return 0.0;
        const idx = @intFromEnum(id);
        if (idx >= self.nodes.items.len) return 0.0;

        const style = self.nodes.items[idx].style;
        if (style.display == .none) return 0.0;
        const measure = self.nodes.items[idx].measure;
        const pad = sanitizeEdgesNonNeg(style.padding);
        const border = sanitizeEdgesNonNeg(style.border_widths);
        const pb_h = sanitizeDim(pad.horizontalTotal() + border.horizontalTotal());
        const pb_v = sanitizeDim(pad.verticalTotal() + border.verticalTotal());
        const pb_main = if (is_row) pb_h else pb_v;

        if (self.nodes.items[idx].first_child == .none) {
            const intrinsic = switch (measure) {
                .none => Size.zero,
                .intrinsic => |s| sanitizeSize(s),
                .callback => |cb| blk: {
                    const inner_aw = if (avail_w) |w| sanitizeDim(w - pb_h) else null;
                    const inner_ah = if (avail_h) |h| sanitizeDim(h - pb_v) else null;
                    break :blk sanitizeSize(cb.func(cb.ctx, null, null, inner_aw, inner_ah));
                },
            };
            return sanitizeDim((if (is_row) intrinsic.width else intrinsic.height) + pb_main);
        }

        const c_is_row = (style.flex_direction == .row);
        const gap = sanitizeDim(style.gap);
        const inner_avail_w: ?f32 = if (avail_w) |w| sanitizeDim(w - pb_h) else null;
        const inner_avail_h: ?f32 = if (avail_h) |h| sanitizeDim(h - pb_v) else null;

        var main_sum: f32 = 0.0;
        var cross_max: f32 = 0.0;
        var flow_count: u32 = 0;

        var child = self.nodes.items[idx].first_child;
        while (child != .none) {
            const c_idx = @intFromEnum(child);
            const c_style = self.nodes.items[c_idx].style;
            const next = self.nodes.items[c_idx].next_sibling;
            if (c_style.display == .flex and c_style.position == .relative) {
                const cm = sanitizeMargins(c_style.margin);
                const gc_avail_w: ?f32 = if (inner_avail_w) |w| sanitizeDim(w - cm.horizontalTotal()) else null;
                const gc_avail_h: ?f32 = if (inner_avail_h) |h| sanitizeDim(h - cm.verticalTotal()) else null;
                const gc_size = self.measureNode(child, null, null, gc_avail_w, gc_avail_h, depth + 1);
                if (c_is_row) {
                    main_sum = sanitizeDim(main_sum + gc_size.width + cm.horizontalTotal());
                    cross_max = @max(cross_max, sanitizeDim(gc_size.height + cm.verticalTotal()));
                } else {
                    main_sum = sanitizeDim(main_sum + gc_size.height + cm.verticalTotal());
                    cross_max = @max(cross_max, sanitizeDim(gc_size.width + cm.horizontalTotal()));
                }
                flow_count += 1;
            }
            child = next;
        }
        if (flow_count > 1) {
            main_sum = sanitizeDim(main_sum + gap * @as(f32, @floatFromInt(flow_count - 1)));
        }

        const content_extent = if (c_is_row == is_row) main_sum else cross_max;
        return sanitizeDim(content_extent + pb_main);
    }

    fn layoutNode(self: *LayoutTree, id: NodeId, origin: Point, final_size: Size, depth: u32) void {
        if (id == .none or depth >= MAX_LAYOUT_DEPTH) return;
        const idx = @intFromEnum(id);
        if (idx >= self.nodes.items.len) return;

        const style = self.nodes.items[idx].style;
        if (style.display == .none) {
            self.zeroSubtree(id, depth);
            return;
        }

        const safe_bounds = sanitizeBounds(.{ .origin = origin, .size = final_size });
        const pad = sanitizeEdgesNonNeg(style.padding);
        const border = sanitizeEdgesNonNeg(style.border_widths);
        const pb_edges = Edges{
            .top = sanitizeDim(pad.top + border.top),
            .right = sanitizeDim(pad.right + border.right),
            .bottom = sanitizeDim(pad.bottom + border.bottom),
            .left = sanitizeDim(pad.left + border.left),
        };
        const content_bounds = sanitizeBounds(safe_bounds.inset(pb_edges));

        self.nodes.items[idx].computed = .{
            .bounds = safe_bounds,
            .content_bounds = content_bounds,
            .content_size = Size.zero,
        };

        if (self.nodes.items[idx].first_child == .none) return;

        const is_row = (style.flex_direction == .row);
        const inner_main = if (is_row) content_bounds.size.width else content_bounds.size.height;
        const inner_cross = if (is_row) content_bounds.size.height else content_bounds.size.width;
        const gap = sanitizeDim(style.gap);

        // Pass 1: Compute flex base & hypothetical main sizes for all normal-flow children.
        var flow_count: u32 = 0;
        var initial_main_sum: f32 = 0;
        {
            var child = self.nodes.items[idx].first_child;
            while (child != .none) {
                const c_idx = @intFromEnum(child);
                const next = self.nodes.items[c_idx].next_sibling;
                const c_style = self.nodes.items[c_idx].style;

                if (c_style.display == .none) {
                    self.zeroSubtree(child, depth + 1);
                    child = next;
                    continue;
                }
                if (c_style.position == .absolute) {
                    child = next;
                    continue;
                }

                const c_pad = sanitizeEdgesNonNeg(c_style.padding);
                const c_border = sanitizeEdgesNonNeg(c_style.border_widths);
                const c_margin = sanitizeMargins(c_style.margin);
                const c_pb_main = if (is_row)
                    sanitizeDim(c_pad.horizontalTotal() + c_border.horizontalTotal())
                else
                    sanitizeDim(c_pad.verticalTotal() + c_border.verticalTotal());

                const main_mm = if (is_row)
                    resolveMinMax(c_style.min_width, c_style.max_width, inner_main, c_pb_main)
                else
                    resolveMinMax(c_style.min_height, c_style.max_height, inner_main, c_pb_main);

                const basis_opt = resolveLength(c_style.flex_basis, inner_main);
                const style_main_opt = resolveLength(if (is_row) c_style.width else c_style.height, inner_main);
                const c_avail_w = sanitizeDim(content_bounds.size.width - c_margin.horizontalTotal());
                const c_avail_h = sanitizeDim(content_bounds.size.height - c_margin.verticalTotal());
                const base_main: f32 = if (basis_opt) |b|
                    b
                else if (style_main_opt) |m|
                    m
                else blk: {
                    const measured = self.measureNode(child, null, null, c_avail_w, c_avail_h, depth + 1);
                    break :blk if (is_row) measured.width else measured.height;
                };

                // CSS Flexbox §4.5: Automatic minimum size for flex items with `min-main: auto`
                // and `overflow: visible`, so content isn't crushed and `overflow: scroll` containers
                // measure real child overflow cleanly.
                var min_main = main_mm.min;
                const min_len = if (is_row) c_style.min_width else c_style.min_height;
                if (min_len == .auto and c_style.overflow == .visible) {
                    const content_min = if (style_main_opt == null) blk: {
                        const m = self.measureNode(child, null, null, c_avail_w, c_avail_h, depth + 1);
                        break :blk if (is_row) m.width else m.height;
                    } else self.measureContentMain(child, is_row, c_avail_w, c_avail_h, depth + 1);
                    const auto_min = if (style_main_opt) |s| @min(s, content_min) else content_min;
                    min_main = @max(min_main, @min(auto_min, main_mm.max));
                }

                const hyp = clampDim(base_main, min_main, main_mm.max);
                const c_margin_main = if (is_row) c_margin.horizontalTotal() else c_margin.verticalTotal();

                self.nodes.items[c_idx].flex_base = sanitizeDim(base_main);
                self.nodes.items[c_idx].hypothetical_main = hyp;
                self.nodes.items[c_idx].target_main = hyp;
                self.nodes.items[c_idx].min_main_bound = min_main;
                self.nodes.items[c_idx].max_main_bound = main_mm.max;
                self.nodes.items[c_idx].frozen = false;

                initial_main_sum += hyp + c_margin_main;
                flow_count += 1;
                child = next;
            }
            initial_main_sum = sanitizeSigned(initial_main_sum);
        }

        // Pass 2: Resolve flexible lengths (CSS Flexbox grow/shrink with min/max freezing).
        const total_gaps: f32 = if (flow_count > 1)
            sanitizeDim(gap * @as(f32, @floatFromInt(flow_count - 1)))
        else
            0.0;

        if (flow_count > 0) {
            const initial_free = inner_main - (initial_main_sum + total_gaps);
            const growing = initial_free > 0.0;

            // CSS Flexbox §9.7 Step 3: Freeze inflexible items and items whose flex_base
            // already violates min/max bounds in the flex direction.
            {
                var child = self.nodes.items[idx].first_child;
                while (child != .none) {
                    const c_idx = @intFromEnum(child);
                    const next = self.nodes.items[c_idx].next_sibling;
                    const cn = &self.nodes.items[c_idx];
                    if (cn.style.display == .flex and cn.style.position == .relative) {
                        const factor = if (growing) sanitizeFlex(cn.style.flex_grow) else sanitizeFlex(cn.style.flex_shrink);
                        const violates_in_dir = (growing and cn.flex_base > cn.hypothetical_main + 1e-4) or
                            (!growing and cn.flex_base + 1e-4 < cn.hypothetical_main);
                        if (factor <= 0.0 or @abs(initial_free) < 1e-4 or violates_in_dir) {
                            cn.target_main = cn.hypothetical_main;
                            cn.frozen = true;
                        }
                    }
                    child = next;
                }
            }

            var iter: u32 = 0;
            while (iter <= flow_count) : (iter += 1) {
                var used_frozen: f32 = total_gaps;
                var used_unfrozen_base: f32 = 0;
                var sum_weights: f32 = 0;
                var sum_raw_shrink: f32 = 0;
                var unfrozen_count: u32 = 0;

                var child = self.nodes.items[idx].first_child;
                while (child != .none) {
                    const c_idx = @intFromEnum(child);
                    const next = self.nodes.items[c_idx].next_sibling;
                    const cn = &self.nodes.items[c_idx];
                    if (cn.style.display == .flex and cn.style.position == .relative) {
                        const cm = sanitizeMargins(cn.style.margin);
                        const cm_main = if (is_row) cm.horizontalTotal() else cm.verticalTotal();
                        if (cn.frozen) {
                            used_frozen += cn.target_main + cm_main;
                        } else {
                            unfrozen_count += 1;
                            used_unfrozen_base += cn.flex_base + cm_main;
                            if (growing) {
                                sum_weights += sanitizeFlex(cn.style.flex_grow);
                            } else {
                                const sh = sanitizeFlex(cn.style.flex_shrink);
                                sum_raw_shrink += sh;
                                sum_weights += sh * cn.flex_base;
                            }
                        }
                    }
                    child = next;
                }

                if (unfrozen_count == 0) break;

                var rem_free = inner_main - used_frozen - used_unfrozen_base;
                // CSS Flexbox §9.7 Step 4c: Scale free space when sum of unfrozen flex factors < 1.
                const sum_flex_factors = if (growing) sum_weights else sum_raw_shrink;
                if (sum_flex_factors > 0.0 and sum_flex_factors < 1.0) {
                    const scaled = initial_free * sum_flex_factors;
                    if (@abs(scaled) < @abs(rem_free)) {
                        rem_free = scaled;
                    }
                }
                const use_raw_shrink = (!growing and sum_weights <= 1e-6);
                const effective_weights = if (use_raw_shrink) sum_raw_shrink else sum_weights;
                if (effective_weights <= 1e-6) {
                    var c2 = self.nodes.items[idx].first_child;
                    while (c2 != .none) {
                        const c_idx = @intFromEnum(c2);
                        const next = self.nodes.items[c_idx].next_sibling;
                        if (self.nodes.items[c_idx].style.display == .flex and self.nodes.items[c_idx].style.position == .relative and !self.nodes.items[c_idx].frozen) {
                            self.nodes.items[c_idx].target_main = self.nodes.items[c_idx].hypothetical_main;
                            self.nodes.items[c_idx].frozen = true;
                        }
                        c2 = next;
                    }
                    break;
                }

                // CSS Flexbox §9.7 Step 4d: Distribute free space, clamp, and compute total violation.
                var total_violation: f32 = 0.0;
                var c2 = self.nodes.items[idx].first_child;
                while (c2 != .none) {
                    const c_idx = @intFromEnum(c2);
                    const next = self.nodes.items[c_idx].next_sibling;
                    const cn = &self.nodes.items[c_idx];
                    if (cn.style.display == .flex and cn.style.position == .relative and !cn.frozen) {
                        const w = if (growing)
                            sanitizeFlex(cn.style.flex_grow)
                        else if (use_raw_shrink)
                            sanitizeFlex(cn.style.flex_shrink)
                        else
                            sanitizeFlex(cn.style.flex_shrink) * cn.flex_base;

                        const raw_target = cn.flex_base + rem_free * (w / effective_weights);
                        const clamped = clampDim(raw_target, cn.min_main_bound, cn.max_main_bound);
                        cn.target_main = clamped;
                        cn.flex_violation = clamped - raw_target;
                        total_violation += cn.flex_violation;
                    }
                    c2 = next;
                }

                if (@abs(total_violation) < 1e-3) {
                    var c3 = self.nodes.items[idx].first_child;
                    while (c3 != .none) {
                        const c_idx = @intFromEnum(c3);
                        const next = self.nodes.items[c_idx].next_sibling;
                        const cn = &self.nodes.items[c_idx];
                        if (cn.style.display == .flex and cn.style.position == .relative and !cn.frozen) {
                            cn.frozen = true;
                        }
                        c3 = next;
                    }
                    break;
                }

                var froze_any = false;
                var c3 = self.nodes.items[idx].first_child;
                while (c3 != .none) {
                    const c_idx = @intFromEnum(c3);
                    const next = self.nodes.items[c_idx].next_sibling;
                    const cn = &self.nodes.items[c_idx];
                    if (cn.style.display == .flex and cn.style.position == .relative and !cn.frozen) {
                        if (total_violation > 0.0 and cn.flex_violation > 1e-3) {
                            cn.frozen = true;
                            froze_any = true;
                        } else if (total_violation < 0.0 and cn.flex_violation < -1e-3) {
                            cn.frozen = true;
                            froze_any = true;
                        }
                    }
                    c3 = next;
                }
                if (!froze_any) break;
            }
        }

        // Pass 3: Resolve cross sizes of normal-flow children and accumulate final used main size.
        var used_main_total: f32 = total_gaps;
        var max_cross_extent: f32 = 0;
        {
            var child = self.nodes.items[idx].first_child;
            while (child != .none) {
                const c_idx = @intFromEnum(child);
                const next = self.nodes.items[c_idx].next_sibling;
                const c_style = self.nodes.items[c_idx].style;
                if (c_style.display == .flex and c_style.position == .relative) {
                    const c_pad = sanitizeEdgesNonNeg(c_style.padding);
                    const c_border = sanitizeEdgesNonNeg(c_style.border_widths);
                    const c_margin = sanitizeMargins(c_style.margin);
                    const c_pb_cross = if (is_row)
                        sanitizeDim(c_pad.verticalTotal() + c_border.verticalTotal())
                    else
                        sanitizeDim(c_pad.horizontalTotal() + c_border.horizontalTotal());

                    const cross_mm = if (is_row)
                        resolveMinMax(c_style.min_height, c_style.max_height, inner_cross, c_pb_cross)
                    else
                        resolveMinMax(c_style.min_width, c_style.max_width, inner_cross, c_pb_cross);

                    const style_cross_opt = resolveLength(if (is_row) c_style.height else c_style.width, inner_cross);
                    const eff_align = effectiveAlign(style.align_items, c_style.align_self);
                    const cm_cross = if (is_row) c_margin.verticalTotal() else c_margin.horizontalTotal();
                    const cm_main = if (is_row) c_margin.horizontalTotal() else c_margin.verticalTotal();
                    const t_main = self.nodes.items[c_idx].target_main;

                    const resolved_cross: f32 = if (style_cross_opt) |sc|
                        clampDim(sc, cross_mm.min, cross_mm.max)
                    else if (eff_align == .stretch)
                        clampDim(sanitizeDim(inner_cross - cm_cross), cross_mm.min, cross_mm.max)
                    else blk: {
                        const c_avail_w = sanitizeDim(content_bounds.size.width - c_margin.horizontalTotal());
                        const c_avail_h = sanitizeDim(content_bounds.size.height - c_margin.verticalTotal());
                        const m = if (is_row)
                            self.measureNode(child, t_main, null, c_avail_w, c_avail_h, depth + 1)
                        else
                            self.measureNode(child, null, t_main, c_avail_w, c_avail_h, depth + 1);
                        break :blk clampDim(if (is_row) m.height else m.width, cross_mm.min, cross_mm.max);
                    };

                    self.nodes.items[c_idx].cross_size = resolved_cross;
                    used_main_total += t_main + cm_main;
                    max_cross_extent = @max(max_cross_extent, sanitizeDim(resolved_cross + cm_cross));
                }
                child = next;
            }
            used_main_total = sanitizeSigned(used_main_total);
        }

        const content_main = sanitizeDim(used_main_total);
        self.nodes.items[idx].computed.content_size = if (is_row)
            .{ .width = content_main, .height = max_cross_extent }
        else
            .{ .width = max_cross_extent, .height = content_main };

        // Pass 4: Position normal-flow children along main & cross axes and recurse.
        const leftover_main = @max(0.0, inner_main - used_main_total);
        var main_cursor: f32 = 0.0;
        var step_gap: f32 = gap;
        switch (style.justify_content) {
            .flex_start => {},
            .flex_end => main_cursor = leftover_main,
            .center => main_cursor = leftover_main * 0.5,
            .space_between => {
                if (flow_count > 1) {
                    step_gap = gap + leftover_main / @as(f32, @floatFromInt(flow_count - 1));
                }
            },
            .space_around => {
                if (flow_count > 0) {
                    const extra = leftover_main / @as(f32, @floatFromInt(flow_count));
                    main_cursor = extra * 0.5;
                    step_gap = gap + extra;
                }
            },
        }

        {
            var placed: u32 = 0;
            var child = self.nodes.items[idx].first_child;
            while (child != .none) {
                const c_idx = @intFromEnum(child);
                const next = self.nodes.items[c_idx].next_sibling;
                const c_style = self.nodes.items[c_idx].style;
                if (c_style.display == .flex and c_style.position == .relative) {
                    const cm = sanitizeMargins(c_style.margin);
                    const t_main = self.nodes.items[c_idx].target_main;
                    const t_cross = self.nodes.items[c_idx].cross_size;
                    const eff_align = effectiveAlign(style.align_items, c_style.align_self);

                    const cm_main_start = if (is_row) cm.left else cm.top;
                    const cm_main_end = if (is_row) cm.right else cm.bottom;
                    const cm_cross_start = if (is_row) cm.top else cm.left;
                    const cm_cross_total = if (is_row) cm.verticalTotal() else cm.horizontalTotal();

                    const free_cross = @max(0.0, inner_cross - (t_cross + cm_cross_total));
                    const cross_offset: f32 = switch (eff_align) {
                        .stretch, .flex_start => cm_cross_start,
                        .center => cm_cross_start + free_cross * 0.5,
                        .flex_end => cm_cross_start + free_cross,
                    };

                    const main_pos = main_cursor + cm_main_start;
                    const child_origin = if (is_row)
                        Point{ .x = content_bounds.origin.x + main_pos, .y = content_bounds.origin.y + cross_offset }
                    else
                        Point{ .x = content_bounds.origin.x + cross_offset, .y = content_bounds.origin.y + main_pos };

                    const child_size = if (is_row)
                        Size{ .width = t_main, .height = t_cross }
                    else
                        Size{ .width = t_cross, .height = t_main };

                    self.layoutNode(child, child_origin, child_size, depth + 1);

                    placed += 1;
                    main_cursor += cm_main_start + t_main + cm_main_end;
                    if (placed < flow_count) {
                        main_cursor += step_gap;
                    }
                }
                child = next;
            }
        }

        // Pass 5: Position `position: .absolute` children against parent's padding box.
        const padding_box = sanitizeBounds(safe_bounds.inset(border));
        {
            var child = self.nodes.items[idx].first_child;
            while (child != .none) {
                const c_idx = @intFromEnum(child);
                const next = self.nodes.items[c_idx].next_sibling;
                const c_style = self.nodes.items[c_idx].style;
                if (c_style.display == .flex and c_style.position == .absolute) {
                    const c_pad = sanitizeEdgesNonNeg(c_style.padding);
                    const c_border = sanitizeEdgesNonNeg(c_style.border_widths);
                    const c_margin = sanitizeMargins(c_style.margin);

                    const w_mm = resolveMinMax(
                        c_style.min_width,
                        c_style.max_width,
                        padding_box.size.width,
                        sanitizeDim(c_pad.horizontalTotal() + c_border.horizontalTotal()),
                    );
                    const h_mm = resolveMinMax(
                        c_style.min_height,
                        c_style.max_height,
                        padding_box.size.height,
                        sanitizeDim(c_pad.verticalTotal() + c_border.verticalTotal()),
                    );

                    const in_l = if (c_style.inset_left) |v| sanitizeSigned(v) else null;
                    const in_r = if (c_style.inset_right) |v| sanitizeSigned(v) else null;
                    const in_t = if (c_style.inset_top) |v| sanitizeSigned(v) else null;
                    const in_b = if (c_style.inset_bottom) |v| sanitizeSigned(v) else null;

                    var known_w: ?f32 = resolveLength(c_style.width, padding_box.size.width);
                    if (known_w == null and in_l != null and in_r != null) {
                        known_w = sanitizeDim(padding_box.size.width - in_l.? - in_r.? - c_margin.horizontalTotal());
                    }
                    var known_h: ?f32 = resolveLength(c_style.height, padding_box.size.height);
                    if (known_h == null and in_t != null and in_b != null) {
                        known_h = sanitizeDim(padding_box.size.height - in_t.? - in_b.? - c_margin.verticalTotal());
                    }

                    const measured = if (known_w == null or known_h == null)
                        self.measureNode(
                            child,
                            if (known_w) |w| clampDim(w, w_mm.min, w_mm.max) else null,
                            if (known_h) |h| clampDim(h, h_mm.min, h_mm.max) else null,
                            padding_box.size.width,
                            padding_box.size.height,
                            depth + 1,
                        )
                    else
                        Size.zero;

                    const abs_w = clampDim(known_w orelse measured.width, w_mm.min, w_mm.max);
                    const abs_h = clampDim(known_h orelse measured.height, h_mm.min, h_mm.max);

                    const abs_x: f32 = if (in_l) |l|
                        padding_box.origin.x + l + c_margin.left
                    else if (in_r) |r|
                        padding_box.right() - r - c_margin.right - abs_w
                    else
                        content_bounds.origin.x + c_margin.left;

                    const abs_y: f32 = if (in_t) |t|
                        padding_box.origin.y + t + c_margin.top
                    else if (in_b) |b|
                        padding_box.bottom() - b - c_margin.bottom - abs_h
                    else
                        content_bounds.origin.y + c_margin.top;

                    self.layoutNode(child, .{ .x = abs_x, .y = abs_y }, .{ .width = abs_w, .height = abs_h }, depth + 1);
                }
                child = next;
            }
        }
    }
};

test "flexbox row grow, gap, padding, and alignment" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var tree = LayoutTree.init(arena.allocator());
    const root = try tree.addContainer(.{
        .flex_direction = .row,
        .width = .{ .px = 1000 },
        .height = .{ .px = 600 },
        .padding = Edges.all(10),
        .gap = 20,
        .align_items = .stretch,
    });
    const sidebar = try tree.addContainer(.{
        .width = .{ .px = 240 },
        .flex_shrink = 0,
    });
    const main = try tree.addContainer(.{
        .flex_grow = 1,
    });
    try tree.appendChild(root, sidebar);
    try tree.appendChild(root, main);

    tree.compute(root, .{ .width = 1000, .height = 600 });

    const sb = tree.bounds(sidebar);
    const mb = tree.bounds(main);
    try std.testing.expectApproxEqAbs(@as(f32, 10), sb.origin.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 10), sb.origin.y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 240), sb.size.width, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 580), sb.size.height, 0.01);

    // Remaining width: 1000 - 20 (pad) - 240 (sidebar) - 20 (gap) = 720.
    try std.testing.expectApproxEqAbs(@as(f32, 270), mb.origin.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 720), mb.size.width, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 580), mb.size.height, 0.01);
}

test "flexbox justify_content, absolute inset overlay, and display none" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var tree = LayoutTree.init(arena.allocator());
    const root = try tree.addContainer(.{
        .flex_direction = .row,
        .justify_content = .space_between,
        .align_items = .center,
        .width = .{ .px = 400 },
        .height = .{ .px = 100 },
    });
    const a = try tree.addLeaf(.{ .width = .{ .px = 50 }, .height = .{ .px = 20 } }, Size.zero);
    const hidden = try tree.addLeaf(.{ .display = .none, .width = .{ .px = 100 }, .height = .{ .px = 100 } }, Size.zero);
    const b = try tree.addLeaf(.{ .width = .{ .px = 50 }, .height = .{ .px = 40 } }, Size.zero);
    const overlay = try tree.addContainer(.{
        .position = .absolute,
        .inset_top = 12,
        .inset_left = 20,
        .inset_right = 20,
        .height = .{ .px = 60 },
    });

    try tree.appendChild(root, a);
    try tree.appendChild(root, hidden);
    try tree.appendChild(root, b);
    try tree.appendChild(root, overlay);

    tree.compute(root, .{ .width = 400, .height = 100 });

    try std.testing.expectApproxEqAbs(@as(f32, 0), tree.bounds(a).origin.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 40), tree.bounds(a).origin.y, 0.01);
    try std.testing.expectEqual(@as(f32, 0), tree.bounds(hidden).size.width);
    try std.testing.expectApproxEqAbs(@as(f32, 350), tree.bounds(b).origin.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 30), tree.bounds(b).origin.y, 0.01);

    const ob = tree.bounds(overlay);
    try std.testing.expectApproxEqAbs(@as(f32, 20), ob.origin.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 12), ob.origin.y, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 360), ob.size.width, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 60), ob.size.height, 0.01);
}

test "flexbox defensive NaN/Inf/negative sanitization and deep 300-level nesting" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var tree = LayoutTree.init(arena.allocator());
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);

    const root = try tree.addContainer(.{
        .width = .{ .px = inf },
        .height = .{ .px = nan },
        .padding = .{ .top = nan, .right = -50, .bottom = inf, .left = -10 },
        .gap = nan,
        .flex_grow = inf,
    });
    var parent = root;
    var last = root;
    var i: usize = 0;
    while (i < 300) : (i += 1) {
        const child = try tree.addContainer(.{
            .flex_direction = if (i % 2 == 0) .column else .row,
            .flex_grow = if (i % 3 == 0) 1.0 else 0.0,
            .padding = Edges.all(if (i % 5 == 0) -3.0 else 0.5),
            .width = if (i % 7 == 0) .{ .px = -20 } else .auto,
            .height = if (i % 11 == 0) .{ .px = 1e30 } else .auto,
        });
        try tree.appendChild(parent, child);
        parent = child;
        last = child;
    }

    tree.compute(root, .{ .width = 1280, .height = 800 });

    for (0..tree.nodeCount()) |idx| {
        const b = tree.bounds(@enumFromInt(@as(u32, @intCast(idx))));
        try std.testing.expect(std.math.isFinite(b.origin.x));
        try std.testing.expect(std.math.isFinite(b.origin.y));
        try std.testing.expect(std.math.isFinite(b.size.width) and b.size.width >= 0);
        try std.testing.expect(std.math.isFinite(b.size.height) and b.size.height >= 0);
    }
    const lb = tree.bounds(last);
    try std.testing.expect(std.math.isFinite(lb.size.width) and std.math.isFinite(lb.size.height));
}

test "flexbox shrink with min_width clamping and column percent sizing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var tree = LayoutTree.init(arena.allocator());
    const root = try tree.addContainer(.{
        .flex_direction = .row,
        .width = .{ .px = 300 },
        .height = .{ .px = 200 },
    });
    const a = try tree.addLeaf(.{
        .width = .{ .px = 200 },
        .min_width = .{ .px = 150 },
        .flex_shrink = 1,
    }, Size.zero);
    const b = try tree.addLeaf(.{
        .width = .{ .px = 200 },
        .flex_shrink = 1,
    }, Size.zero);
    try tree.appendChild(root, a);
    try tree.appendChild(root, b);

    tree.compute(root, .{ .width = 300, .height = 200 });
    try std.testing.expectApproxEqAbs(@as(f32, 150), tree.bounds(a).size.width, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 150), tree.bounds(b).size.width, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 150), tree.bounds(b).origin.x, 0.01);

    // Column percent sizing
    tree.clearRetainingCapacity();
    const col = try tree.addContainer(.{
        .flex_direction = .column,
        .width = .{ .px = 400 },
        .height = .{ .px = 500 },
    });
    const top = try tree.addLeaf(.{ .width = .{ .percent = 100 }, .height = .{ .percent = 20 } }, Size.zero);
    const bot = try tree.addLeaf(.{ .width = .{ .percent = 50 }, .flex_grow = 1 }, Size.zero);
    try tree.appendChild(col, top);
    try tree.appendChild(col, bot);
    tree.compute(col, .{ .width = 400, .height = 500 });

    try std.testing.expectApproxEqAbs(@as(f32, 400), tree.bounds(top).size.width, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 100), tree.bounds(top).size.height, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 200), tree.bounds(bot).size.width, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 400), tree.bounds(bot).size.height, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 100), tree.bounds(bot).origin.y, 0.01);
}

test "flexbox section 9.7 pre-clamped max_width child does not starve growing sibling" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    var tree = LayoutTree.init(arena.allocator());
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
    }, Size.zero);
    const b = try tree.addLeaf(.{
        .width = .{ .px = 10 },
        .flex_grow = 1,
        .flex_shrink = 1,
    }, Size.zero);
    try tree.appendChild(root, a);
    try tree.appendChild(root, b);

    tree.compute(root, .{ .width = 100, .height = 40 });
    try std.testing.expectApproxEqAbs(@as(f32, 50), tree.bounds(a).size.width, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 50), tree.bounds(b).size.width, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 50), tree.bounds(b).origin.x, 0.01);
}
