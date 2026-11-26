const std = @import("std");
const types = @import("types.zig");
const entity_mod = @import("entity.zig");
const atlas_mod = @import("atlas.zig");
const text_mod = @import("text.zig");

pub const RawEntityId = types.RawEntityId;
pub const EntityId = entity_mod.EntityId;
pub const EntityStore = entity_mod.EntityStore;
pub const ObserverId = entity_mod.ObserverId;
pub const GlyphAtlas = atlas_mod.GlyphAtlas;
pub const TextSystem = text_mod.TextSystem;

/// Heap-anchored dirty-flag fanout box so `App` can be returned/moved by value
/// without ever invalidating the `EntityStore` global observer context pointer.
const DirtyBroadcaster = struct {
    allocator: std.mem.Allocator,
    dirty_flags: std.ArrayList(*bool) = .empty,

    fn deinit(self: *DirtyBroadcaster) void {
        self.dirty_flags.deinit(self.allocator);
    }

    fn register(self: *DirtyBroadcaster, flag: *bool) !void {
        for (self.dirty_flags.items) |existing| {
            if (existing == flag) return;
        }
        try self.dirty_flags.append(self.allocator, flag);
    }

    fn unregister(self: *DirtyBroadcaster, flag: *bool) void {
        var i: usize = 0;
        while (i < self.dirty_flags.items.len) {
            if (self.dirty_flags.items[i] == flag) {
                _ = self.dirty_flags.swapRemove(i);
            } else {
                i += 1;
            }
        }
    }

    fn markAll(self: *DirtyBroadcaster) void {
        for (self.dirty_flags.items) |flag| {
            flag.* = true;
        }
    }

    fn isAnyDirty(self: *const DirtyBroadcaster) bool {
        for (self.dirty_flags.items) |flag| {
            if (flag.*) return true;
        }
        return false;
    }

    fn onEntityNotify(ctx: ?*anyopaque, _: RawEntityId) void {
        const self: *DirtyBroadcaster = @ptrCast(@alignCast(ctx.?));
        self.markAll();
    }
};

/// Layer 4 shared multi-window application root owning global `EntityStore`, stateless-DPI
/// `TextSystem` (fonts + shared glyph atlas + shaped-line cache), and multi-window dirty fanout.
///
/// Strictly lower-triangular: imports only `types`, `entity`, `atlas`, and `text`
/// (zero dependency on `frame`, `element`, or `window`).
pub const App = struct {
    allocator: std.mem.Allocator,
    entities: EntityStore,
    text_system: TextSystem,
    broadcaster: *DirtyBroadcaster,
    observer_id: ObserverId,

    pub fn init(allocator: std.mem.Allocator) !App {
        return initWithAtlasConfig(allocator, .{});
    }

    pub fn initWithAtlasConfig(allocator: std.mem.Allocator, cfg: atlas_mod.Config) !App {
        const broadcaster = try allocator.create(DirtyBroadcaster);
        broadcaster.* = .{ .allocator = allocator };
        errdefer {
            broadcaster.deinit();
            allocator.destroy(broadcaster);
        }

        var entities = EntityStore.init(allocator);
        errdefer entities.deinit();

        const observer_id = try entities.observeAny(broadcaster, DirtyBroadcaster.onEntityNotify);

        var text_system = try TextSystem.initWithAtlasConfig(allocator, cfg);
        errdefer text_system.deinit();

        return .{
            .allocator = allocator,
            .entities = entities,
            .text_system = text_system,
            .broadcaster = broadcaster,
            .observer_id = observer_id,
        };
    }

    pub fn deinit(self: *App) void {
        _ = self.entities.unobserve(self.observer_id);
        self.text_system.deinit();
        self.entities.deinit();
        self.broadcaster.deinit();
        self.allocator.destroy(self.broadcaster);
    }

    /// Best-effort loader for platform system TrueType fonts into the shared `TextSystem`.
    /// Marks any already-registered windows dirty so they repaint with loaded glyphs.
    pub fn loadDefaultSystemFonts(self: *App, io: std.Io) void {
        self.text_system.loadDefaultSystemFonts(io);
        self.markAllWindowsDirty();
    }

    /// Register a window's dirty flag pointer so entity notifications fan out to it automatically.
    /// Idempotent: registering the same pointer twice is a no-op.
    pub fn registerWindowDirtyFlag(self: *App, flag: *bool) !void {
        try self.broadcaster.register(flag);
    }

    /// Unregister a window's dirty flag pointer (safe no-op if not registered).
    pub fn unregisterWindowDirtyFlag(self: *App, flag: *bool) void {
        self.broadcaster.unregister(flag);
    }

    /// Mark every registered window dirty (0 heap allocations).
    pub fn markAllWindowsDirty(self: *App) void {
        self.broadcaster.markAll();
    }

    /// Returns true if at least one registered window currently has its dirty flag set.
    pub fn isAnyWindowDirty(self: *const App) bool {
        return self.broadcaster.isAnyDirty();
    }

    /// Number of currently registered window dirty flags.
    pub fn registeredWindowCount(self: *const App) usize {
        return self.broadcaster.dirty_flags.items.len;
    }

    /// Convenience helper creating a typed entity and marking all registered windows dirty.
    pub fn createEntity(self: *App, comptime T: type, value: T) !EntityId(T) {
        const id = try self.entities.create(T, value);
        self.markAllWindowsDirty();
        return id;
    }

    /// Convenience helper removing a typed entity and marking all registered windows dirty if alive.
    pub fn removeEntity(self: *App, id: anytype) bool {
        const removed = self.entities.remove(id);
        if (removed) self.markAllWindowsDirty();
        return removed;
    }

    /// Convenience helper notifying observers of an entity mutation (marks all registered windows dirty).
    pub fn notifyEntity(self: *App, id: anytype) void {
        self.entities.notifyEntity(id);
    }
};

// ============================================================================
// Unit Tests
// ============================================================================

test "App multi-window dirty fanout, independent clearing, unregister isolation, and 0 leaks" {
    const alloc = std.testing.allocator;
    const DocState = struct { rev: u32 };

    var app = try App.init(alloc);
    defer app.deinit();

    var win1_dirty = false;
    var win2_dirty = false;

    try app.registerWindowDirtyFlag(&win1_dirty);
    try app.registerWindowDirtyFlag(&win2_dirty);
    // Duplicate registration is idempotent.
    try app.registerWindowDirtyFlag(&win1_dirty);
    try std.testing.expectEqual(@as(usize, 2), app.registeredWindowCount());
    try std.testing.expect(!app.isAnyWindowDirty());

    // Create entity & notify via `app.entities.notifyEntity(...)` -> BOTH windows become dirty!
    const doc = try app.entities.create(DocState, .{ .rev = 1 });
    win1_dirty = false;
    win2_dirty = false;
    try std.testing.expect(!app.isAnyWindowDirty());

    app.entities.getMut(doc).?.rev = 2;
    app.entities.notifyEntity(doc);
    try std.testing.expect(win1_dirty);
    try std.testing.expect(win2_dirty);
    try std.testing.expect(app.isAnyWindowDirty());

    // Window 1 finishes rendering & clears its flag -> Window 2 MUST stay dirty!
    win1_dirty = false;
    try std.testing.expect(win2_dirty);
    try std.testing.expect(app.isAnyWindowDirty());

    // Window 2 finishes rendering -> no windows dirty (0% idle CPU sleep).
    win2_dirty = false;
    try std.testing.expect(!app.isAnyWindowDirty());

    // Raw `app.entities.notify(doc.raw)` also fans out to BOTH windows.
    app.entities.notify(doc.raw);
    try std.testing.expect(win1_dirty);
    try std.testing.expect(win2_dirty);

    // Unregister window 1 -> subsequent mutations ONLY dirty window 2!
    win1_dirty = false;
    win2_dirty = false;
    app.unregisterWindowDirtyFlag(&win1_dirty);
    // Unregistering twice is a safe no-op.
    app.unregisterWindowDirtyFlag(&win1_dirty);
    try std.testing.expectEqual(@as(usize, 1), app.registeredWindowCount());

    app.entities.notifyEntity(doc);
    try std.testing.expect(!win1_dirty);
    try std.testing.expect(win2_dirty);
    try std.testing.expect(app.isAnyWindowDirty());

    // markAllWindowsDirty only affects remaining registered window 2.
    win2_dirty = false;
    app.markAllWindowsDirty();
    try std.testing.expect(!win1_dirty);
    try std.testing.expect(win2_dirty);

    // Unregister window 2 -> 0 windows dirty.
    app.unregisterWindowDirtyFlag(&win2_dirty);
    try std.testing.expectEqual(@as(usize, 0), app.registeredWindowCount());
    try std.testing.expect(!app.isAnyWindowDirty());
}

test "App survives by-value move without dangling observer pointer and handles init OOM cleanly" {
    const Wrapper = struct {
        app: App,
    };

    const alloc = std.testing.allocator;
    const raw_app = try App.initWithAtlasConfig(alloc, .{
        .mono_width = 128,
        .mono_height = 128,
        .poly_width = 64,
        .poly_height = 64,
    });
    // Move `raw_app` by value into `Wrapper` on stack.
    var wrapped = Wrapper{ .app = raw_app };
    defer wrapped.app.deinit();

    var flag = false;
    try wrapped.app.registerWindowDirtyFlag(&flag);
    const Counter = struct { n: u32 };
    const id = try wrapped.app.entities.create(Counter, .{ .n = 7 });
    flag = false;
    wrapped.app.entities.notify(id.raw);
    try std.testing.expect(flag);

    // Exhaustive OOM injection across every init allocation -> 0 leaks!
    var fail_idx: usize = 0;
    while (fail_idx < 12) : (fail_idx += 1) {
        var fa = std.testing.FailingAllocator.init(alloc, .{ .fail_index = fail_idx });
        var maybe_app = App.initWithAtlasConfig(fa.allocator(), .{
            .mono_width = 64,
            .mono_height = 64,
            .poly_width = 64,
            .poly_height = 64,
        }) catch continue;
        maybe_app.deinit();
        break;
    }
}
