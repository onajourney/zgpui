const std = @import("std");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");

pub const AtlasKind = types.AtlasKind;
pub const Size = types.Size;
pub const Scene = scene_mod.Scene;
pub const SceneStats = scene_mod.SceneStats;

/// Texture data view uploaded into a GPU backend's monochrome (R8) or polychrome (RGBA8) atlas.
pub const AtlasUpload = struct {
    kind: AtlasKind,
    generation: u32,
    width: u32,
    height: u32,
    /// Full atlas pixel buffer (`width * height` for monochrome, `width * height * 4` for polychrome).
    pixels: []const u8,
};

pub const FrameStats = struct {
    frame_index: u64 = 0,
    draw_calls: usize = 0,
    primitives: usize = 0,
    atlas_uploads: usize = 0,
};

/// Narrow GPU backend interface (~5 methods) implemented by NullGpu, SoftGpu, and D3D11Gpu.
pub const Gpu = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        resize: *const fn (ptr: *anyopaque, width: u32, height: u32, scale_factor: f32) anyerror!void,
        uploadAtlas: *const fn (ptr: *anyopaque, upload: AtlasUpload) anyerror!void,
        drawScene: *const fn (ptr: *anyopaque, scene: *const Scene) anyerror!void,
        present: *const fn (ptr: *anyopaque) anyerror!void,
        stats: *const fn (ptr: *anyopaque) FrameStats,
    };

    pub fn resize(self: Gpu, width: u32, height: u32, scale_factor: f32) !void {
        return self.vtable.resize(self.ptr, width, height, scale_factor);
    }

    pub fn uploadAtlas(self: Gpu, upload: AtlasUpload) !void {
        return self.vtable.uploadAtlas(self.ptr, upload);
    }

    pub fn drawScene(self: Gpu, scene: *const Scene) !void {
        return self.vtable.drawScene(self.ptr, scene);
    }

    pub fn present(self: Gpu) !void {
        return self.vtable.present(self.ptr);
    }

    pub fn stats(self: Gpu) FrameStats {
        return self.vtable.stats(self.ptr);
    }
};

/// Deterministic headless GPU backend for `zig build test` and golden verification.
pub const NullGpu = struct {
    width: u32 = 1280,
    height: u32 = 800,
    scale_factor: f32 = 1.0,
    frames_presented: u64 = 0,
    atlas_uploads: usize = 0,
    last_scene_stats: SceneStats = .{},
    last_draw_calls: usize = 0,

    pub fn init(width: u32, height: u32) NullGpu {
        return .{ .width = width, .height = height };
    }

    pub fn gpu(self: *NullGpu) Gpu {
        return .{
            .ptr = self,
            .vtable = &.{
                .resize = resizeImpl,
                .uploadAtlas = uploadAtlasImpl,
                .drawScene = drawSceneImpl,
                .present = presentImpl,
                .stats = statsImpl,
            },
        };
    }

    fn resizeImpl(ptr: *anyopaque, width: u32, height: u32, scale_factor: f32) !void {
        const self: *NullGpu = @ptrCast(@alignCast(ptr));
        self.width = @max(1, width);
        self.height = @max(1, height);
        self.scale_factor = if (std.math.isFinite(scale_factor) and scale_factor > 0) scale_factor else 1.0;
    }

    fn uploadAtlasImpl(ptr: *anyopaque, _: AtlasUpload) !void {
        const self: *NullGpu = @ptrCast(@alignCast(ptr));
        self.atlas_uploads += 1;
    }

    fn drawSceneImpl(ptr: *anyopaque, scene: *const Scene) !void {
        const self: *NullGpu = @ptrCast(@alignCast(ptr));
        self.last_scene_stats = scene.stats();
        self.last_draw_calls = scene.batches.items.len;
    }

    fn presentImpl(ptr: *anyopaque) !void {
        const self: *NullGpu = @ptrCast(@alignCast(ptr));
        self.frames_presented += 1;
    }

    fn statsImpl(ptr: *anyopaque) FrameStats {
        const self: *NullGpu = @ptrCast(@alignCast(ptr));
        return .{
            .frame_index = self.frames_presented,
            .draw_calls = self.last_draw_calls,
            .primitives = self.last_scene_stats.totalPrimitives(),
            .atlas_uploads = self.atlas_uploads,
        };
    }
};

test "NullGpu implements Gpu vtable cleanly" {
    var null_gpu = NullGpu.init(1024, 768);
    const g = null_gpu.gpu();
    try g.resize(1280, 800, 2.0);
    var sc = Scene.init(std.testing.allocator);
    defer sc.deinit();
    try sc.insertQuad(.{
        .bounds = types.Bounds.init(0, 0, 100, 100),
        .content_mask = .{ .bounds = types.Bounds.init(0, 0, 1280, 800) },
        .background = types.Rgba.white,
    });
    try sc.finish();
    try g.drawScene(&sc);
    try g.present();
    const st = g.stats();
    try std.testing.expectEqual(@as(u64, 1), st.frame_index);
    try std.testing.expectEqual(@as(usize, 1), st.draw_calls);
    try std.testing.expectEqual(@as(usize, 1), st.primitives);
}
