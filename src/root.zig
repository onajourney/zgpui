//! zgpui — Pure-Zig 0.17.0 GPU-accelerated UI framework modeled on Zed's GPUI.
//! Public library re-export barrel covering core engine, text pipeline, GPU renderers,
//! and native Linux Wayland / Windows Win32+Direct3D 11 platform backends.

pub const types = @import("types.zig");
pub const scene = @import("scene.zig");
pub const gpu = @import("gpu.zig");

pub const entity = @import("entity.zig");
pub const focus = @import("focus.zig");
pub const layout = @import("layout.zig");
pub const app = @import("app.zig");
pub const frame = @import("frame.zig");
pub const element = @import("element.zig");
pub const window = @import("window.zig");
pub const test_platform = @import("test_platform.zig");

pub const ttf = @import("ttf.zig");
pub const atlas = @import("atlas.zig");
pub const text = @import("text.zig");
pub const editor = @import("editor.zig");

pub const shaders = @import("shaders.zig");
pub const soft_gpu = @import("soft_gpu.zig");
pub const png = @import("png.zig");
pub const d3d11_win32 = @import("d3d11_win32.zig");
pub const wayland = @import("wayland.zig");

// Ergonomic top-level aliases for frequently used types.
pub const Point = types.Point;
pub const Size = types.Size;
pub const Bounds = types.Bounds;
pub const Edges = types.Edges;
pub const Corners = types.Corners;
pub const Rgba = types.Rgba;
pub const Hsla = types.Hsla;
pub const FontId = types.FontId;
pub const FocusId = types.FocusId;
pub const HitboxId = types.HitboxId;
pub const InputEvent = types.InputEvent;
pub const Key = types.Key;
pub const KeyModifiers = types.KeyModifiers;
pub const Keystroke = types.Keystroke;
pub const MouseButton = types.MouseButton;
pub const BoxShadow = types.BoxShadow;
pub const CursorStyle = types.CursorStyle;
pub const ChromeHit = types.ChromeHit;
pub const WindowControlVTable = types.WindowControlVTable;
pub const WindowHandle = types.WindowHandle;

pub const Scene = scene.Scene;
pub const ContentMask = scene.ContentMask;
pub const Gpu = gpu.Gpu;
pub const NullGpu = gpu.NullGpu;
pub const SoftGpu = soft_gpu.SoftGpu;
pub const EntityId = entity.EntityId;
pub const EntityStore = entity.EntityStore;
pub const FocusTree = focus.FocusTree;
pub const Keymap = focus.Keymap;
pub const ActionId = focus.ActionId;
pub const App = app.App;
pub const FrameContext = frame.FrameContext;
pub const Window = window.Window;
pub const TextSystem = text.TextSystem;
pub const TextEditor = editor.TextEditor;
pub const GlyphAtlas = atlas.GlyphAtlas;
pub const WaylandWindow = wayland.WaylandWindow;

test "root barrel exports" {
    const testing = @import("std").testing;
    testing.refAllDecls(@This());
}
