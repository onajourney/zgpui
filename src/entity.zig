const std = @import("std");
const types = @import("types.zig");

pub const RawEntityId = types.RawEntityId;

/// Type-safe generational handle pointing into an `EntityStore`.
pub fn EntityId(comptime T: type) type {
    return struct {
        pub const Target = T;

        raw: RawEntityId,

        pub const invalid: @This() = .{
            .raw = .{ .index = std.math.maxInt(u32), .generation = 0 },
        };

        pub fn eql(a: @This(), b: @This()) bool {
            return a.raw.eql(b.raw);
        }

        pub fn isInvalid(self: @This()) bool {
            return self.raw.generation == 0;
        }
    };
}

pub const ObserverId = enum(u32) {
    none = 0,
    _,
};

pub const ObserverFn = *const fn (ctx: ?*anyopaque, entity: RawEntityId) void;

const DestroyFn = *const fn (allocator: std.mem.Allocator, ptr: ?*anyopaque) void;

const Slot = struct {
    generation: u32 = 1,
    alive: bool = false,
    type_id: usize = 0,
    ptr: ?*anyopaque = null,
    destroy_fn: ?DestroyFn = null,
};

const ObserverEntry = struct {
    id: ObserverId,
    /// When `null`, fires for every entity notification (global observer).
    target: ?RawEntityId,
    ctx: ?*anyopaque,
    callback: ObserverFn,
    active: bool = true,
};

fn typeTag(comptime T: type) usize {
    const Tag = struct {
        const BoundType = T;
        var marker: u8 = 0;
    };
    _ = Tag.BoundType;
    return @intFromPtr(&Tag.marker);
}

fn defaultDestroyFn(comptime T: type) DestroyFn {
    return struct {
        fn destroy(allocator: std.mem.Allocator, ptr: ?*anyopaque) void {
            if (@sizeOf(T) == 0) return;
            if (ptr) |p| {
                const typed: *T = @ptrCast(@alignCast(p));
                allocator.destroy(typed);
            }
        }
    }.destroy;
}

/// Generational typed entity store with zero-allocation dirty notifications & observers.
pub const EntityStore = struct {
    allocator: std.mem.Allocator,
    slots: std.ArrayList(Slot) = .empty,
    free_indices: std.ArrayList(u32) = .empty,
    observers: std.ArrayList(ObserverEntry) = .empty,
    live_count: usize = 0,
    next_observer_id: u32 = 1,
    notify_depth: u32 = 0,
    needs_compact_observers: bool = false,

    /// Dirty flag set whenever any entity is created/notified/removed so idle loops sleep at 0% CPU.
    needs_render: bool = false,
    /// Optional external dirty flag pointer (e.g. `&window.dirty`) mirrored on every state mutation.
    dirty_flag: ?*bool = null,
    change_generation: u64 = 0,

    pub fn init(allocator: std.mem.Allocator) EntityStore {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *EntityStore) void {
        for (self.slots.items) |*slot| {
            if (slot.alive) {
                if (slot.destroy_fn) |destroy| {
                    destroy(self.allocator, slot.ptr);
                }
                slot.alive = false;
                slot.ptr = null;
            }
        }
        self.slots.deinit(self.allocator);
        self.free_indices.deinit(self.allocator);
        self.observers.deinit(self.allocator);
        self.live_count = 0;
    }

    pub fn bindDirtyFlag(self: *EntityStore, flag: ?*bool) void {
        self.dirty_flag = flag;
    }

    pub fn markDirty(self: *EntityStore) void {
        self.needs_render = true;
        self.change_generation +%= 1;
        if (self.dirty_flag) |flag| {
            flag.* = true;
        }
    }

    pub fn isDirty(self: *const EntityStore) bool {
        return self.needs_render;
    }

    pub fn clearDirty(self: *EntityStore) void {
        self.needs_render = false;
    }

    pub fn takeDirty(self: *EntityStore) bool {
        const was = self.needs_render;
        self.needs_render = false;
        return was;
    }

    pub fn count(self: *const EntityStore) usize {
        return self.live_count;
    }

    /// Create a typed entity stored by value in the store.
    pub fn create(self: *EntityStore, comptime T: type, value: T) !EntityId(T) {
        return self.createInternal(T, value, defaultDestroyFn(T));
    }

    /// Create a typed entity with a custom destructor invoked on `remove()` and `deinit()`.
    pub fn createWithDeinit(
        self: *EntityStore,
        comptime T: type,
        value: T,
        comptime deinit_fn: fn (*T, std.mem.Allocator) void,
    ) !EntityId(T) {
        const wrapper = struct {
            fn destroy(allocator: std.mem.Allocator, ptr: ?*anyopaque) void {
                if (@sizeOf(T) == 0) {
                    var dummy: T = undefined;
                    deinit_fn(&dummy, allocator);
                    return;
                }
                if (ptr) |p| {
                    const typed: *T = @ptrCast(@alignCast(p));
                    deinit_fn(typed, allocator);
                    allocator.destroy(typed);
                }
            }
        }.destroy;
        return self.createInternal(T, value, wrapper);
    }

    fn createInternal(self: *EntityStore, comptime T: type, value: T, destroy_fn: DestroyFn) !EntityId(T) {
        var ptr: ?*anyopaque = null;
        if (@sizeOf(T) > 0) {
            const box = try self.allocator.create(T);
            box.* = value;
            ptr = box;
        }
        errdefer {
            if (@sizeOf(T) > 0) {
                if (ptr) |p| {
                    const typed: *T = @ptrCast(@alignCast(p));
                    self.allocator.destroy(typed);
                }
            }
        }

        const idx: u32 = if (self.free_indices.items.len > 0)
            self.free_indices.pop().?
        else blk: {
            if (self.slots.items.len >= std.math.maxInt(u32)) return error.EntityTableFull;
            try self.slots.ensureUnusedCapacity(self.allocator, 1);
            try self.free_indices.ensureTotalCapacity(self.allocator, self.slots.items.len + 1);
            const new_idx: u32 = @intCast(self.slots.items.len);
            self.slots.appendAssumeCapacity(.{ .generation = 1 });
            break :blk new_idx;
        };

        var slot = &self.slots.items[idx];
        if (slot.generation == 0) slot.generation = 1;
        slot.alive = true;
        slot.type_id = typeTag(T);
        slot.ptr = ptr;
        slot.destroy_fn = destroy_fn;
        self.live_count += 1;
        self.markDirty();

        return .{ .raw = .{ .index = idx, .generation = slot.generation } };
    }

    fn resolveSlotConst(self: *const EntityStore, raw: RawEntityId) ?*const Slot {
        if (raw.generation == 0 or raw.index >= self.slots.items.len) return null;
        const slot = &self.slots.items[raw.index];
        if (!slot.alive or slot.generation != raw.generation) return null;
        return slot;
    }

    fn resolveSlotMut(self: *EntityStore, raw: RawEntityId) ?*Slot {
        if (raw.generation == 0 or raw.index >= self.slots.items.len) return null;
        const slot = &self.slots.items[raw.index];
        if (!slot.alive or slot.generation != raw.generation) return null;
        return slot;
    }

    /// Returns true if a raw entity handle refers to a live entity of the matching generation.
    pub fn isAliveRaw(self: *const EntityStore, raw: RawEntityId) bool {
        return self.resolveSlotConst(raw) != null;
    }

    /// Returns true if a typed `EntityId(T)` refers to a live entity of matching generation and type.
    pub fn isAlive(self: *const EntityStore, id: anytype) bool {
        const T = @TypeOf(id).Target;
        const slot = self.resolveSlotConst(id.raw) orelse return false;
        return slot.type_id == typeTag(T);
    }

    /// Read-only access to a live typed entity.
    pub fn get(self: *const EntityStore, id: anytype) ?*const @TypeOf(id).Target {
        const T = @TypeOf(id).Target;
        const slot = self.resolveSlotConst(id.raw) orelse return null;
        if (slot.type_id != typeTag(T)) return null;
        if (@sizeOf(T) == 0) {
            const Zst = struct {
                var storage: T = undefined;
            };
            return &Zst.storage;
        }
        return @ptrCast(@alignCast(slot.ptr.?));
    }

    /// Mutable access to a live typed entity.
    pub fn getMut(self: *EntityStore, id: anytype) ?*@TypeOf(id).Target {
        const T = @TypeOf(id).Target;
        const slot = self.resolveSlotMut(id.raw) orelse return null;
        if (slot.type_id != typeTag(T)) return null;
        if (@sizeOf(T) == 0) {
            const Zst = struct {
                var storage: T = undefined;
            };
            return &Zst.storage;
        }
        return @ptrCast(@alignCast(slot.ptr.?));
    }

    /// Remove a typed entity by handle, destroying its storage and bumping generation.
    pub fn remove(self: *EntityStore, id: anytype) bool {
        const T = @TypeOf(id).Target;
        const slot = self.resolveSlotMut(id.raw) orelse return false;
        if (slot.type_id != typeTag(T)) return false;
        return self.removeRawInternal(id.raw, slot);
    }

    /// Remove an entity by raw ID without static type information.
    pub fn removeRaw(self: *EntityStore, raw: RawEntityId) bool {
        const slot = self.resolveSlotMut(raw) orelse return false;
        return self.removeRawInternal(raw, slot);
    }

    fn removeRawInternal(self: *EntityStore, raw: RawEntityId, slot: *Slot) bool {
        if (slot.destroy_fn) |destroy| {
            destroy(self.allocator, slot.ptr);
        }
        slot.alive = false;
        slot.ptr = null;
        slot.destroy_fn = null;
        slot.type_id = 0;
        slot.generation +%= 1;
        if (slot.generation == 0) slot.generation = 1;
        self.live_count -= 1;

        self.free_indices.appendAssumeCapacity(raw.index);

        // Deactivate observers bound specifically to this entity so they do not leak.
        for (self.observers.items) |*obs| {
            if (obs.active) {
                if (obs.target) |t| {
                    if (t.eql(raw)) {
                        obs.active = false;
                        self.needs_compact_observers = true;
                    }
                }
            }
        }
        self.maybeCompactObservers();
        self.markDirty();
        return true;
    }

    /// Subscribe to notifications for a specific raw entity ID.
    pub fn observe(self: *EntityStore, raw_id: RawEntityId, ctx: ?*anyopaque, callback: ObserverFn) !ObserverId {
        if (!self.isAliveRaw(raw_id)) return error.DeadEntity;
        return self.addObserver(raw_id, ctx, callback);
    }

    /// Subscribe to notifications for a typed `EntityId(T)`.
    pub fn observeEntity(self: *EntityStore, id: anytype, ctx: ?*anyopaque, callback: ObserverFn) !ObserverId {
        if (!self.isAlive(id)) return error.DeadEntity;
        return self.addObserver(id.raw, ctx, callback);
    }

    /// Subscribe to notifications from any entity in this store.
    pub fn observeAny(self: *EntityStore, ctx: ?*anyopaque, callback: ObserverFn) !ObserverId {
        return self.addObserver(null, ctx, callback);
    }

    fn addObserver(self: *EntityStore, target: ?RawEntityId, ctx: ?*anyopaque, callback: ObserverFn) !ObserverId {
        const id_raw = self.next_observer_id;
        self.next_observer_id +%= 1;
        if (self.next_observer_id == 0) self.next_observer_id = 1;
        const obs_id: ObserverId = @enumFromInt(id_raw);
        try self.observers.append(self.allocator, .{
            .id = obs_id,
            .target = target,
            .ctx = ctx,
            .callback = callback,
            .active = true,
        });
        return obs_id;
    }

    /// Cancel an existing observer subscription.
    pub fn unobserve(self: *EntityStore, observer_id: ObserverId) bool {
        if (observer_id == .none) return false;
        for (self.observers.items) |*obs| {
            if (obs.active and obs.id == observer_id) {
                obs.active = false;
                self.needs_compact_observers = true;
                self.maybeCompactObservers();
                return true;
            }
        }
        return false;
    }

    fn maybeCompactObservers(self: *EntityStore) void {
        if (self.notify_depth > 0 or !self.needs_compact_observers) return;
        var write_idx: usize = 0;
        for (self.observers.items) |obs| {
            if (obs.active) {
                self.observers.items[write_idx] = obs;
                write_idx += 1;
            }
        }
        self.observers.shrinkRetainingCapacity(write_idx);
        self.needs_compact_observers = false;
    }

    /// Notify observers of an entity mutation and mark the store/window dirty (0 heap allocations).
    pub fn notify(self: *EntityStore, raw_id: RawEntityId) void {
        if (!self.isAliveRaw(raw_id)) return;
        self.markDirty();

        const initial_len = self.observers.items.len;
        self.notify_depth += 1;
        defer {
            self.notify_depth -= 1;
            self.maybeCompactObservers();
        }

        var i: usize = 0;
        while (i < initial_len and i < self.observers.items.len) : (i += 1) {
            const obs = self.observers.items[i];
            if (!obs.active) continue;
            const matches = if (obs.target) |t| t.eql(raw_id) else true;
            if (matches) {
                obs.callback(obs.ctx, raw_id);
            }
        }
    }

    /// Typed convenience wrapper for `notify(id.raw)`.
    pub fn notifyEntity(self: *EntityStore, id: anytype) void {
        if (!self.isAlive(id)) return;
        self.notify(id.raw);
    }
};

test "entity store generational handles, slot reuse, and type safety" {
    const Counter = struct { value: i32 };
    const Label = struct { text: []const u8 };

    var store = EntityStore.init(std.testing.allocator);
    defer store.deinit();

    const c1 = try store.create(Counter, .{ .value = 42 });
    try std.testing.expect(store.isAlive(c1));
    try std.testing.expectEqual(@as(usize, 1), store.count());
    try std.testing.expectEqual(@as(i32, 42), store.get(c1).?.value);

    store.getMut(c1).?.value = 99;
    try std.testing.expectEqual(@as(i32, 99), store.get(c1).?.value);

    // Forged wrong-type handle with same raw ID must be rejected.
    const forged: EntityId(Label) = .{ .raw = c1.raw };
    try std.testing.expect(!store.isAlive(forged));
    try std.testing.expect(store.get(forged) == null);
    try std.testing.expect(!store.remove(forged));

    // Remove and verify stale handle stays dead even after slot index is reused.
    try std.testing.expect(store.remove(c1));
    try std.testing.expect(!store.isAlive(c1));
    try std.testing.expect(store.get(c1) == null);
    try std.testing.expectEqual(@as(usize, 0), store.count());

    const c2 = try store.create(Counter, .{ .value = 7 });
    try std.testing.expectEqual(c1.raw.index, c2.raw.index);
    try std.testing.expect(c1.raw.generation != c2.raw.generation);
    try std.testing.expect(!store.isAlive(c1));
    try std.testing.expect(store.isAlive(c2));
    try std.testing.expectEqual(@as(i32, 7), store.get(c2).?.value);
}

test "entity observers, dirty flag propagation, and re-entrant unobserve" {
    const State = struct { n: u32 };
    const Ctx = struct {
        store: *EntityStore,
        hits: u32 = 0,
        last_raw: RawEntityId = .{ .index = 0, .generation = 0 },
        self_obs: ObserverId = .none,
        unobserve_on_fire: bool = false,

        fn onNotify(raw_ctx: ?*anyopaque, raw_id: RawEntityId) void {
            const self: *@This() = @ptrCast(@alignCast(raw_ctx.?));
            self.hits += 1;
            self.last_raw = raw_id;
            if (self.unobserve_on_fire) {
                _ = self.store.unobserve(self.self_obs);
            }
        }
    };

    var store = EntityStore.init(std.testing.allocator);
    defer store.deinit();

    var window_dirty = false;
    store.bindDirtyFlag(&window_dirty);

    const e = try store.create(State, .{ .n = 1 });
    try std.testing.expect(store.takeDirty());
    try std.testing.expect(window_dirty);
    window_dirty = false;
    try std.testing.expect(!store.isDirty());

    var ctx = Ctx{ .store = &store, .unobserve_on_fire = true };
    const obs_id = try store.observe(e.raw, &ctx, Ctx.onNotify);
    ctx.self_obs = obs_id;

    store.notify(e.raw);
    try std.testing.expectEqual(@as(u32, 1), ctx.hits);
    try std.testing.expect(ctx.last_raw.eql(e.raw));
    try std.testing.expect(store.isDirty());
    try std.testing.expect(window_dirty);

    // Unobserved during callback: second notify must not invoke callback again.
    store.clearDirty();
    window_dirty = false;
    store.notify(e.raw);
    try std.testing.expectEqual(@as(u32, 1), ctx.hits);
    try std.testing.expect(store.isDirty());
    try std.testing.expect(window_dirty);

    // Dead entity notify is a safe no-op.
    _ = store.remove(e);
    store.clearDirty();
    window_dirty = false;
    store.notify(e.raw);
    try std.testing.expect(!store.isDirty());
    try std.testing.expect(!window_dirty);
}

test "entity custom destructor runs on deinit without leaks" {
    const OwnedBuf = struct {
        bytes: []u8,
        fn destroy(self: *@This(), allocator: std.mem.Allocator) void {
            allocator.free(self.bytes);
        }
    };

    var store = EntityStore.init(std.testing.allocator);
    defer store.deinit();

    const buf = try std.testing.allocator.alloc(u8, 64);
    const id = try store.createWithDeinit(OwnedBuf, .{ .bytes = buf }, OwnedBuf.destroy);
    try std.testing.expectEqual(@as(usize, 64), store.get(id).?.bytes.len);
}
