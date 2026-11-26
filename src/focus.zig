const std = @import("std");
const types = @import("types.zig");

pub const FocusId = types.FocusId;
pub const Key = types.Key;
pub const KeyModifiers = types.KeyModifiers;
pub const Keystroke = types.Keystroke;

/// Opaque action identifier resolved by `Keymap`.
pub const ActionId = enum(u32) {
    none = 0,
    _,

    /// Deterministic FNV-1a action ID from a human-readable action name (works at comptime or runtime).
    pub fn fromName(name: []const u8) ActionId {
        var h: u32 = 2166136261;
        for (name) |b| {
            h ^= b;
            h *%= 16777619;
        }
        if (h == 0) h = 1;
        return @enumFromInt(h);
    }
};

pub const FocusHandleOptions = struct {
    parent: FocusId = .none,
    context: ?[]const u8 = null,
    tab_stop: bool = true,
    tab_index: i32 = 0,
};

const FOCUS_INDEX_BITS: u5 = 22;
const FOCUS_GEN_BITS: u5 = 10;
const FOCUS_INDEX_MASK: u32 = (@as(u32, 1) << FOCUS_INDEX_BITS) - 1;
const FOCUS_MAX_GEN: u32 = (@as(u32, 1) << FOCUS_GEN_BITS) - 1;

const FocusNode = struct {
    id: FocusId,
    generation: u32 = 1,
    creation_order: u64 = 0,
    parent: FocusId = .none,
    context: ?[]u8 = null,
    tab_stop: bool = true,
    tab_index: i32 = 0,
    alive: bool = true,
};

/// Hierarchical focus tree supporting Tab / Shift-Tab traversal and GPUI-style focus ancestry.
pub const FocusTree = struct {
    allocator: std.mem.Allocator,
    nodes: std.ArrayList(FocusNode) = .empty,
    free_indices: std.ArrayList(u32) = .empty,
    next_creation_order: u64 = 1,
    focused: FocusId = .none,

    pub fn init(allocator: std.mem.Allocator) FocusTree {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *FocusTree) void {
        for (self.nodes.items) |*node| {
            if (node.context) |ctx| {
                self.allocator.free(ctx);
                node.context = null;
            }
        }
        self.nodes.deinit(self.allocator);
        self.free_indices.deinit(self.allocator);
        self.focused = .none;
    }

    fn packId(idx: u32, generation: u32) FocusId {
        return @enumFromInt((generation << FOCUS_INDEX_BITS) | (idx & FOCUS_INDEX_MASK));
    }

    fn unpackIndex(id: FocusId) ?usize {
        const raw = @intFromEnum(id);
        if (raw == 0) return null;
        return raw & FOCUS_INDEX_MASK;
    }

    fn unpackGeneration(id: FocusId) u32 {
        return @intFromEnum(id) >> FOCUS_INDEX_BITS;
    }

    fn getNodeConst(self: *const FocusTree, id: FocusId) ?*const FocusNode {
        const idx = unpackIndex(id) orelse return null;
        if (idx >= self.nodes.items.len) return null;
        const node = &self.nodes.items[idx];
        if (!node.alive or node.generation != unpackGeneration(id)) return null;
        return node;
    }

    fn getNodeMut(self: *FocusTree, id: FocusId) ?*FocusNode {
        const idx = unpackIndex(id) orelse return null;
        if (idx >= self.nodes.items.len) return null;
        const node = &self.nodes.items[idx];
        if (!node.alive or node.generation != unpackGeneration(id)) return null;
        return node;
    }

    /// Create a new focusable handle (defaults to root-level tab stop).
    pub fn createHandle(self: *FocusTree) !FocusId {
        return self.createHandleWithOptions(.{});
    }

    /// Create a focus handle with optional parent, keymap context, and tab-order settings.
    pub fn createHandleWithOptions(self: *FocusTree, opts: FocusHandleOptions) !FocusId {
        const owned_ctx: ?[]u8 = if (opts.context) |c| try self.allocator.dupe(u8, c) else null;
        errdefer if (owned_ctx) |c| self.allocator.free(c);

        const order = self.next_creation_order;
        self.next_creation_order +%= 1;

        var id: FocusId = .none;
        if (self.free_indices.items.len > 0) {
            const idx = self.free_indices.pop().?;
            const node = &self.nodes.items[idx];
            if (node.generation == 0 or node.generation > FOCUS_MAX_GEN) node.generation = 1;
            id = packId(idx, node.generation);
            node.* = .{
                .id = id,
                .generation = node.generation,
                .creation_order = order,
                .parent = .none,
                .context = owned_ctx,
                .tab_stop = opts.tab_stop,
                .tab_index = opts.tab_index,
                .alive = true,
            };
        } else {
            if (self.nodes.items.len > FOCUS_INDEX_MASK) return error.FocusTreeFull;
            try self.nodes.ensureUnusedCapacity(self.allocator, 1);
            try self.free_indices.ensureTotalCapacity(self.allocator, self.nodes.items.len + 1);
            const idx: u32 = @intCast(self.nodes.items.len);
            id = packId(idx, 1);
            self.nodes.appendAssumeCapacity(.{
                .id = id,
                .generation = 1,
                .creation_order = order,
                .parent = .none,
                .context = owned_ctx,
                .tab_stop = opts.tab_stop,
                .tab_index = opts.tab_index,
                .alive = true,
            });
        }

        if (opts.parent != .none) {
            _ = self.setParent(id, opts.parent);
        }
        return id;
    }

    /// Destroy a focus handle, detaching its children, clearing focus if needed, and recycling its slot.
    pub fn destroyHandle(self: *FocusTree, id: FocusId) void {
        const idx = unpackIndex(id) orelse return;
        const node = self.getNodeMut(id) orelse return;
        if (self.isWithinFocused(id)) {
            self.focused = node.parent;
        }
        if (node.context) |ctx| {
            self.allocator.free(ctx);
            node.context = null;
        }
        node.alive = false;
        node.parent = .none;
        node.generation = if (node.generation >= FOCUS_MAX_GEN) 1 else node.generation + 1;
        self.free_indices.appendAssumeCapacity(@intCast(idx));

        for (self.nodes.items) |*other| {
            if (other.alive and other.parent == id) {
                other.parent = .none;
            }
        }
    }

    /// Set the parent of `child` in the focus ancestry chain, rejecting cycles safely.
    pub fn setParent(self: *FocusTree, child: FocusId, parent: FocusId) bool {
        if (child == .none) return false;
        if (child == parent) return false;
        if (self.getNodeConst(child) == null) return false;
        if (parent != .none and self.getNodeConst(parent) == null) return false;

        // Cycle check: walk from proposed parent up to root.
        var cur = parent;
        var steps: usize = 0;
        const limit = self.nodes.items.len + 1;
        while (cur != .none and steps < limit) : (steps += 1) {
            if (cur == child) return false;
            const n = self.getNodeConst(cur) orelse break;
            cur = n.parent;
        }

        self.getNodeMut(child).?.parent = parent;
        return true;
    }

    /// Assign or clear the keymap context name on a focus handle (0 allocs when unchanged).
    pub fn setContext(self: *FocusTree, id: FocusId, context: ?[]const u8) !void {
        const node = self.getNodeMut(id) orelse return error.InvalidFocusHandle;
        if (node.context) |existing| {
            if (context) |incoming| {
                if (std.mem.eql(u8, existing, incoming)) return;
            }
            self.allocator.free(existing);
            node.context = null;
        }
        if (context) |incoming| {
            node.context = try self.allocator.dupe(u8, incoming);
        }
    }

    pub fn getContext(self: *const FocusTree, id: FocusId) ?[]const u8 {
        const node = self.getNodeConst(id) orelse return null;
        return node.context;
    }

    pub fn getParent(self: *const FocusTree, id: FocusId) FocusId {
        const node = self.getNodeConst(id) orelse return .none;
        return node.parent;
    }

    pub fn setTabStop(self: *FocusTree, id: FocusId, enabled: bool, tab_index: i32) void {
        const node = self.getNodeMut(id) orelse return;
        node.tab_stop = enabled;
        node.tab_index = tab_index;
    }

    /// Move focus to `id` (or blur if `.none`). Returns false if `id` is invalid/dead.
    pub fn focus(self: *FocusTree, id: FocusId) bool {
        if (id == .none) {
            self.blur();
            return true;
        }
        if (self.getNodeConst(id) == null) return false;
        self.focused = id;
        return true;
    }

    pub fn blur(self: *FocusTree) void {
        self.focused = .none;
    }

    pub fn focusedId(self: *const FocusTree) FocusId {
        return self.focused;
    }

    /// True iff `id` is the exact currently focused node.
    pub fn isFocused(self: *const FocusTree, id: FocusId) bool {
        return id != .none and self.focused == id;
    }

    /// True iff the currently focused node is `id` itself or a descendant of `id`.
    pub fn isWithinFocused(self: *const FocusTree, id: FocusId) bool {
        if (id == .none or self.focused == .none) return false;
        var cur = self.focused;
        var steps: usize = 0;
        const limit = self.nodes.items.len + 1;
        while (cur != .none and steps < limit) : (steps += 1) {
            if (cur == id) return true;
            const node = self.getNodeConst(cur) orelse return false;
            cur = node.parent;
        }
        return false;
    }

    /// Fill `out_buf` with the focused ancestry chain, deepest-first (0 heap allocations).
    pub fn focusedAncestry(self: *const FocusTree, out_buf: []FocusId) []FocusId {
        var count: usize = 0;
        var cur = self.focused;
        var steps: usize = 0;
        const limit = self.nodes.items.len + 1;
        while (cur != .none and count < out_buf.len and steps < limit) : (steps += 1) {
            const node = self.getNodeConst(cur) orelse break;
            out_buf[count] = cur;
            count += 1;
            cur = node.parent;
        }
        return out_buf[0..count];
    }

    fn tabOrderLess(a: *const FocusNode, b: *const FocusNode) bool {
        if (a.tab_index != b.tab_index) return a.tab_index < b.tab_index;
        return a.creation_order < b.creation_order;
    }

    fn isInAllowed(allowed: []const FocusId, id: FocusId) bool {
        for (allowed) |a| {
            if (a == id) return true;
        }
        return false;
    }

    /// Advance focus to the next tab stop (wrapping to first). 0 heap allocations.
    pub fn focusNext(self: *FocusTree) FocusId {
        const cur_opt: ?*const FocusNode = if (self.getNodeConst(self.focused)) |n|
            (if (n.tab_stop) n else null)
        else
            null;

        var first_node: ?*const FocusNode = null;
        var next_node: ?*const FocusNode = null;

        for (self.nodes.items) |*node| {
            if (!node.alive or !node.tab_stop) continue;
            if (first_node == null or tabOrderLess(node, first_node.?)) {
                first_node = node;
            }
            if (cur_opt) |cur| {
                if (tabOrderLess(cur, node)) {
                    if (next_node == null or tabOrderLess(node, next_node.?)) {
                        next_node = node;
                    }
                }
            }
        }

        const chosen = next_node orelse first_node;
        self.focused = if (chosen) |c| c.id else .none;
        return self.focused;
    }

    /// Move focus to the previous tab stop (wrapping to last). 0 heap allocations.
    pub fn focusPrev(self: *FocusTree) FocusId {
        const cur_opt: ?*const FocusNode = if (self.getNodeConst(self.focused)) |n|
            (if (n.tab_stop) n else null)
        else
            null;

        var last_node: ?*const FocusNode = null;
        var prev_node: ?*const FocusNode = null;

        for (self.nodes.items) |*node| {
            if (!node.alive or !node.tab_stop) continue;
            if (last_node == null or tabOrderLess(last_node.?, node)) {
                last_node = node;
            }
            if (cur_opt) |cur| {
                if (tabOrderLess(node, cur)) {
                    if (prev_node == null or tabOrderLess(prev_node.?, node)) {
                        prev_node = node;
                    }
                }
            }
        }

        const chosen = prev_node orelse last_node;
        self.focused = if (chosen) |c| c.id else .none;
        return self.focused;
    }

    /// Advance focus to the next tab stop restricted to `allowed` handles (e.g. rendered / modal scope).
    /// Returns `.none` without disturbing current focus if no allowed live tab stops exist. 0 heap allocations.
    pub fn focusNextAmong(self: *FocusTree, allowed: []const FocusId) FocusId {
        if (allowed.len == 0) return .none;
        const cur_opt: ?*const FocusNode = if (self.getNodeConst(self.focused)) |n|
            (if (n.tab_stop and isInAllowed(allowed, n.id)) n else null)
        else
            null;

        var first_node: ?*const FocusNode = null;
        var next_node: ?*const FocusNode = null;

        for (self.nodes.items) |*node| {
            if (!node.alive or !node.tab_stop) continue;
            if (!isInAllowed(allowed, node.id)) continue;
            if (first_node == null or tabOrderLess(node, first_node.?)) {
                first_node = node;
            }
            if (cur_opt) |cur| {
                if (tabOrderLess(cur, node)) {
                    if (next_node == null or tabOrderLess(node, next_node.?)) {
                        next_node = node;
                    }
                }
            }
        }

        const chosen = next_node orelse first_node;
        if (chosen) |c| {
            self.focused = c.id;
            return c.id;
        }
        return .none;
    }

    /// Move focus to the previous tab stop restricted to `allowed` handles.
    /// Returns `.none` without disturbing current focus if no allowed live tab stops exist. 0 heap allocations.
    pub fn focusPrevAmong(self: *FocusTree, allowed: []const FocusId) FocusId {
        if (allowed.len == 0) return .none;
        const cur_opt: ?*const FocusNode = if (self.getNodeConst(self.focused)) |n|
            (if (n.tab_stop and isInAllowed(allowed, n.id)) n else null)
        else
            null;

        var last_node: ?*const FocusNode = null;
        var prev_node: ?*const FocusNode = null;

        for (self.nodes.items) |*node| {
            if (!node.alive or !node.tab_stop) continue;
            if (!isInAllowed(allowed, node.id)) continue;
            if (last_node == null or tabOrderLess(last_node.?, node)) {
                last_node = node;
            }
            if (cur_opt) |cur| {
                if (tabOrderLess(node, cur)) {
                    if (prev_node == null or tabOrderLess(prev_node.?, node)) {
                        prev_node = node;
                    }
                }
            }
        }

        const chosen = prev_node orelse last_node;
        if (chosen) |c| {
            self.focused = c.id;
            return c.id;
        }
        return .none;
    }
};

fn normalizeKeystroke(ks: Keystroke) Keystroke {
    var out = ks;
    if (out.key == .char and out.codepoint >= 'A' and out.codepoint <= 'Z') {
        out.codepoint = out.codepoint + ('a' - 'A');
    }
    return out;
}

const KeyBinding = struct {
    context: ?[]u8,
    keystroke: Keystroke,
    action: ActionId,
};

/// GPUI-style contextual keymap resolving the deepest matching context along the focus chain.
pub const Keymap = struct {
    allocator: std.mem.Allocator,
    bindings: std.ArrayList(KeyBinding) = .empty,

    pub fn init(allocator: std.mem.Allocator) Keymap {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Keymap) void {
        for (self.bindings.items) |b| {
            if (b.context) |ctx| self.allocator.free(ctx);
        }
        self.bindings.deinit(self.allocator);
    }

    /// Bind `(context_name, Keystroke) -> ActionId`. Pass `null` context for global fallback bindings.
    /// Later bindings in the same context override earlier ones.
    pub fn bind(self: *Keymap, context_name: ?[]const u8, keystroke: Keystroke, action: ActionId) !void {
        const owned_ctx: ?[]u8 = if (context_name) |c| try self.allocator.dupe(u8, c) else null;
        errdefer if (owned_ctx) |c| self.allocator.free(c);
        try self.bindings.append(self.allocator, .{
            .context = owned_ctx,
            .keystroke = normalizeKeystroke(keystroke),
            .action = action,
        });
    }

    /// Remove all matching bindings for `(context_name, keystroke)`.
    pub fn unbind(self: *Keymap, context_name: ?[]const u8, keystroke: Keystroke) bool {
        const norm = normalizeKeystroke(keystroke);
        var removed = false;
        var i: usize = 0;
        while (i < self.bindings.items.len) {
            const b = self.bindings.items[i];
            const ctx_match = if (b.context) |bc|
                (if (context_name) |nc| std.mem.eql(u8, bc, nc) else false)
            else
                context_name == null;

            if (ctx_match and b.keystroke.eql(norm)) {
                if (b.context) |bc| self.allocator.free(bc);
                _ = self.bindings.orderedRemove(i);
                removed = true;
            } else {
                i += 1;
            }
        }
        return removed;
    }

    fn findInContext(self: *const Keymap, context_name: ?[]const u8, norm: Keystroke) ?ActionId {
        var i: usize = self.bindings.items.len;
        while (i > 0) {
            i -= 1;
            const b = self.bindings.items[i];
            const ctx_match = if (b.context) |bc|
                (if (context_name) |nc| std.mem.eql(u8, bc, nc) else false)
            else
                context_name == null;

            if (ctx_match and b.keystroke.eql(norm)) {
                return b.action;
            }
        }
        return null;
    }

    /// Resolve a keystroke against the deepest matching focus context, falling back to global bindings.
    /// Zero heap allocations.
    pub fn resolve(self: *const Keymap, tree: *const FocusTree, keystroke: Keystroke) ?ActionId {
        var one: [1]ActionId = undefined;
        const found = self.resolveCandidates(tree, keystroke, &one);
        return if (found.len > 0) found[0] else null;
    }

    /// Resolve all matching candidate actions along the focus ancestry chain (deepest-first),
    /// followed by any global fallback binding. Allows callers to bubble to parent/global actions
    /// when a deeper context declines to handle an action. Zero heap allocations.
    pub fn resolveCandidates(
        self: *const Keymap,
        tree: *const FocusTree,
        keystroke: Keystroke,
        out_buf: []ActionId,
    ) []ActionId {
        if (out_buf.len == 0) return out_buf[0..0];
        const norm = normalizeKeystroke(keystroke);
        var count: usize = 0;

        var cur = tree.focusedId();
        var steps: usize = 0;
        const limit = tree.nodes.items.len + 1;
        while (cur != .none and steps < limit and count < out_buf.len) : (steps += 1) {
            if (tree.getContext(cur)) |ctx_name| {
                if (self.findInContext(ctx_name, norm)) |action| {
                    if (count == 0 or out_buf[count - 1] != action) {
                        out_buf[count] = action;
                        count += 1;
                    }
                }
            }
            cur = tree.getParent(cur);
        }

        if (count < out_buf.len) {
            if (self.findInContext(null, norm)) |global_action| {
                if (count == 0 or out_buf[count - 1] != global_action) {
                    out_buf[count] = global_action;
                    count += 1;
                }
            }
        }
        return out_buf[0..count];
    }

    /// Resolve a keystroke against an explicit list of contexts ordered deepest-first.
    pub fn resolveInContexts(self: *const Keymap, contexts_deepest_first: []const []const u8, keystroke: Keystroke) ?ActionId {
        const norm = normalizeKeystroke(keystroke);
        for (contexts_deepest_first) |ctx_name| {
            if (self.findInContext(ctx_name, norm)) |action| {
                return action;
            }
        }
        return self.findInContext(null, norm);
    }
};

test "focus tree hierarchy, ancestry, cycle rejection, and tab order" {
    var tree = FocusTree.init(std.testing.allocator);
    defer tree.deinit();

    const workspace = try tree.createHandleWithOptions(.{ .context = "Workspace", .tab_stop = false });
    const sidebar = try tree.createHandleWithOptions(.{ .parent = workspace, .context = "Sidebar", .tab_index = 1 });
    const editor = try tree.createHandleWithOptions(.{ .parent = workspace, .context = "Editor", .tab_index = 2 });
    const palette = try tree.createHandleWithOptions(.{ .parent = workspace, .context = "CommandPalette", .tab_index = 0 });

    // Reject self-parent and ancestry cycles.
    try std.testing.expect(!tree.setParent(workspace, workspace));
    try std.testing.expect(!tree.setParent(workspace, editor));

    try std.testing.expect(tree.focus(editor));
    try std.testing.expect(tree.isFocused(editor));
    try std.testing.expect(!tree.isFocused(workspace));
    try std.testing.expect(tree.isWithinFocused(editor));
    try std.testing.expect(tree.isWithinFocused(workspace));
    try std.testing.expect(!tree.isWithinFocused(sidebar));

    // Tab order respects tab_index: palette (0) -> sidebar (1) -> editor (2) -> palette (0).
    try std.testing.expectEqual(palette, tree.focusNext());
    try std.testing.expectEqual(sidebar, tree.focusNext());
    try std.testing.expectEqual(editor, tree.focusNext());
    try std.testing.expectEqual(sidebar, tree.focusPrev());
    try std.testing.expectEqual(palette, tree.focusPrev());
    try std.testing.expectEqual(editor, tree.focusPrev());

    tree.blur();
    try std.testing.expectEqual(FocusId.none, tree.focusedId());
    try std.testing.expect(!tree.isWithinFocused(workspace));
}

test "contextual keymap resolves deepest context and falls back to global" {
    var tree = FocusTree.init(std.testing.allocator);
    defer tree.deinit();

    var km = Keymap.init(std.testing.allocator);
    defer km.deinit();

    const workspace = try tree.createHandleWithOptions(.{ .context = "Workspace" });
    const editor = try tree.createHandleWithOptions(.{ .parent = workspace, .context = "Editor" });
    const modal = try tree.createHandleWithOptions(.{ .parent = editor, .context = "CommandPalette" });

    const act_global_esc = ActionId.fromName("global::cancel");
    const act_ws_palette = ActionId.fromName("workspace::toggle_palette");
    const act_editor_esc = ActionId.fromName("editor::clear_selection");
    const act_modal_esc = ActionId.fromName("palette::dismiss");
    const act_modal_esc_v2 = ActionId.fromName("palette::dismiss_v2");

    const esc: Keystroke = .{ .key = .escape };
    const ctrl_k_upper: Keystroke = .{ .key = .char, .codepoint = 'K', .modifiers = .{ .ctrl = true } };
    const ctrl_k_lower: Keystroke = .{ .key = .char, .codepoint = 'k', .modifiers = .{ .ctrl = true } };

    try km.bind(null, esc, act_global_esc);
    try km.bind("Workspace", ctrl_k_lower, act_ws_palette);
    try km.bind("Editor", esc, act_editor_esc);
    try km.bind("CommandPalette", esc, act_modal_esc);
    try km.bind("CommandPalette", esc, act_modal_esc_v2); // later binding overrides

    // Deepest context wins on Esc when modal is focused.
    _ = tree.focus(modal);
    try std.testing.expectEqual(@as(?ActionId, act_modal_esc_v2), km.resolve(&tree, esc));
    // Ctrl+K bubbles up from CommandPalette -> Editor -> Workspace and normalizes case.
    try std.testing.expectEqual(@as(?ActionId, act_ws_palette), km.resolve(&tree, ctrl_k_upper));

    // Editor focus resolves Editor's Esc.
    _ = tree.focus(editor);
    try std.testing.expectEqual(@as(?ActionId, act_editor_esc), km.resolve(&tree, esc));

    // Workspace focus falls back to global Esc.
    _ = tree.focus(workspace);
    try std.testing.expectEqual(@as(?ActionId, act_global_esc), km.resolve(&tree, esc));

    // Unbind global Esc -> returns null at Workspace.
    try std.testing.expect(km.unbind(null, esc));
    try std.testing.expectEqual(@as(?ActionId, null), km.resolve(&tree, esc));
}
