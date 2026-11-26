const std = @import("std");

comptime {
    _ = @import("types.zig");
    _ = @import("scene.zig");
    _ = @import("gpu.zig");
    _ = @import("entity.zig");
    _ = @import("focus.zig");
    _ = @import("layout.zig");
    _ = @import("app.zig");
    _ = @import("frame.zig");
    _ = @import("element.zig");
    _ = @import("window.zig");
    _ = @import("test_platform.zig");
    _ = @import("ttf.zig");
    _ = @import("atlas.zig");
    _ = @import("text.zig");
    _ = @import("editor.zig");
    _ = @import("shaders.zig");
    _ = @import("png.zig");
    _ = @import("soft_gpu.zig");
    _ = @import("d3d11_win32.zig");
    _ = @import("wayland.zig");
    _ = @import("fuzz_test.zig");
}

test "all_test harness runs" {
    try std.testing.expect(true);
}
