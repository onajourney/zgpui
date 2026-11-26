const std = @import("std");

/// Physical or logical 2D point in pixels.
pub const Point = struct {
    x: f32 = 0,
    y: f32 = 0,

    pub const zero: Point = .{ .x = 0, .y = 0 };

    pub fn add(self: Point, other: Point) Point {
        return .{ .x = self.x + other.x, .y = self.y + other.y };
    }

    pub fn sub(self: Point, other: Point) Point {
        return .{ .x = self.x - other.x, .y = self.y - other.y };
    }

    pub fn scale(self: Point, s: f32) Point {
        return .{ .x = self.x * s, .y = self.y * s };
    }
};

/// 2D extent in pixels.
pub const Size = struct {
    width: f32 = 0,
    height: f32 = 0,

    pub const zero: Size = .{ .width = 0, .height = 0 };

    pub fn scale(self: Size, s: f32) Size {
        return .{ .width = self.width * s, .height = self.height * s };
    }
};

/// Axis-aligned bounding rectangle.
pub const Bounds = struct {
    origin: Point = Point.zero,
    size: Size = Size.zero,

    pub const zero: Bounds = .{ .origin = Point.zero, .size = Size.zero };

    pub fn init(x: f32, y: f32, w: f32, h: f32) Bounds {
        return .{
            .origin = .{ .x = x, .y = y },
            .size = .{ .width = @max(0.0, w), .height = @max(0.0, h) },
        };
    }

    pub fn left(self: Bounds) f32 {
        return self.origin.x;
    }

    pub fn top(self: Bounds) f32 {
        return self.origin.y;
    }

    pub fn right(self: Bounds) f32 {
        return self.origin.x + self.size.width;
    }

    pub fn bottom(self: Bounds) f32 {
        return self.origin.y + self.size.height;
    }

    pub fn isEmpty(self: Bounds) bool {
        return self.size.width <= 0 or self.size.height <= 0;
    }

    pub fn contains(self: Bounds, pt: Point) bool {
        return pt.x >= self.left() and pt.x < self.right() and
            pt.y >= self.top() and pt.y < self.bottom();
    }

    pub fn intersect(self: Bounds, other: Bounds) Bounds {
        const l = @max(self.left(), other.left());
        const t = @max(self.top(), other.top());
        const r = @min(self.right(), other.right());
        const b = @min(self.bottom(), other.bottom());
        if (r <= l or b <= t) return Bounds.zero;
        return Bounds.init(l, t, r - l, b - t);
    }

    pub fn inset(self: Bounds, e: Edges) Bounds {
        const w = @max(0.0, self.size.width - e.left - e.right);
        const h = @max(0.0, self.size.height - e.top - e.bottom);
        return Bounds.init(self.origin.x + e.left, self.origin.y + e.top, w, h);
    }

    pub fn dilate(self: Bounds, amount: f32) Bounds {
        return Bounds.init(
            self.origin.x - amount,
            self.origin.y - amount,
            self.size.width + amount * 2.0,
            self.size.height + amount * 2.0,
        );
    }

    pub fn scale(self: Bounds, s: f32) Bounds {
        return .{ .origin = self.origin.scale(s), .size = self.size.scale(s) };
    }
};

/// Edge thicknesses (padding, margin, border).
pub const Edges = struct {
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    left: f32 = 0,

    pub const zero: Edges = .{};

    pub fn all(v: f32) Edges {
        return .{ .top = v, .right = v, .bottom = v, .left = v };
    }

    pub fn xy(horizontal: f32, vertical: f32) Edges {
        return .{ .top = vertical, .right = horizontal, .bottom = vertical, .left = horizontal };
    }

    pub fn horizontalTotal(self: Edges) f32 {
        return self.left + self.right;
    }

    pub fn verticalTotal(self: Edges) f32 {
        return self.top + self.bottom;
    }
};

/// Per-corner border radii.
pub const Corners = struct {
    top_left: f32 = 0,
    top_right: f32 = 0,
    bottom_right: f32 = 0,
    bottom_left: f32 = 0,

    pub const zero: Corners = .{};

    pub fn all(r: f32) Corners {
        const v = @max(0.0, r);
        return .{ .top_left = v, .top_right = v, .bottom_right = v, .bottom_left = v };
    }

    pub fn maxRadius(self: Corners) f32 {
        return @max(@max(self.top_left, self.top_right), @max(self.bottom_right, self.bottom_left));
    }

    pub fn clampedTo(self: Corners, size: Size) Corners {
        const limit = 0.5 * @min(size.width, size.height);
        return .{
            .top_left = std.math.clamp(self.top_left, 0.0, limit),
            .top_right = std.math.clamp(self.top_right, 0.0, limit),
            .bottom_right = std.math.clamp(self.bottom_right, 0.0, limit),
            .bottom_left = std.math.clamp(self.bottom_left, 0.0, limit),
        };
    }
};

/// Straight sRGB RGBA color in [0, 1].
pub const Rgba = extern struct {
    r: f32 = 0,
    g: f32 = 0,
    b: f32 = 0,
    a: f32 = 1,

    pub const transparent: Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
    pub const black: Rgba = .{ .r = 0, .g = 0, .b = 0, .a = 1 };
    pub const white: Rgba = .{ .r = 1, .g = 1, .b = 1, .a = 1 };

    pub fn fromHex(hex: u32) Rgba {
        return .{
            .r = @as(f32, @floatFromInt((hex >> 16) & 0xFF)) / 255.0,
            .g = @as(f32, @floatFromInt((hex >> 8) & 0xFF)) / 255.0,
            .b = @as(f32, @floatFromInt(hex & 0xFF)) / 255.0,
            .a = 1.0,
        };
    }

    pub fn fromHexAlpha(hex: u32, alpha: f32) Rgba {
        var c = fromHex(hex);
        c.a = std.math.clamp(alpha, 0.0, 1.0);
        return c;
    }

    pub fn withAlpha(self: Rgba, alpha: f32) Rgba {
        return .{ .r = self.r, .g = self.g, .b = self.b, .a = std.math.clamp(alpha, 0.0, 1.0) };
    }

    pub fn toU8(self: Rgba) [4]u8 {
        return .{
            @intFromFloat(std.math.clamp(self.r, 0.0, 1.0) * 255.0 + 0.5),
            @intFromFloat(std.math.clamp(self.g, 0.0, 1.0) * 255.0 + 0.5),
            @intFromFloat(std.math.clamp(self.b, 0.0, 1.0) * 255.0 + 0.5),
            @intFromFloat(std.math.clamp(self.a, 0.0, 1.0) * 255.0 + 0.5),
        };
    }

    pub fn isVisible(self: Rgba) bool {
        return self.a > 0.0001;
    }
};

/// HSLA color helper (GPUI-style ergonomics).
pub const Hsla = struct {
    h: f32 = 0, // [0, 1)
    s: f32 = 0, // [0, 1]
    l: f32 = 0, // [0, 1]
    a: f32 = 1, // [0, 1]

    pub fn toRgba(self: Hsla) Rgba {
        const h = @mod(self.h, 1.0);
        const s = std.math.clamp(self.s, 0.0, 1.0);
        const l = std.math.clamp(self.l, 0.0, 1.0);
        const a = std.math.clamp(self.a, 0.0, 1.0);
        if (s <= 0.0001) return .{ .r = l, .g = l, .b = l, .a = a };
        const q = if (l < 0.5) l * (1.0 + s) else l + s - l * s;
        const p = 2.0 * l - q;
        return .{
            .r = hueToRgb(p, q, h + 1.0 / 3.0),
            .g = hueToRgb(p, q, h),
            .b = hueToRgb(p, q, h - 1.0 / 3.0),
            .a = a,
        };
    }

    fn hueToRgb(p: f32, q: f32, t_in: f32) f32 {
        var t = t_in;
        if (t < 0.0) t += 1.0;
        if (t > 1.0) t -= 1.0;
        if (t < 1.0 / 6.0) return p + (q - p) * 6.0 * t;
        if (t < 1.0 / 2.0) return q;
        if (t < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - t) * 6.0;
        return p;
    }
};

/// Opaque type-safe handle IDs.
pub const RawEntityId = struct {
    index: u32,
    generation: u32,

    pub fn eql(a: RawEntityId, b: RawEntityId) bool {
        return a.index == b.index and a.generation == b.generation;
    }
};

pub const FocusId = enum(u32) {
    none = 0,
    _,
};

pub const HitboxId = enum(u32) {
    none = 0,
    _,
};

pub const FontId = enum(u16) {
    sans = 0,
    sans_bold = 1,
    mono = 2,
    mono_bold = 3,
    _,
};

pub const AtlasKind = enum(u8) {
    monochrome = 0, // R8 coverage alpha (text glyphs)
    polychrome = 1, // RGBA8 (icons, emoji, raster sprites)
};

pub const AtlasTile = struct {
    atlas: AtlasKind = .monochrome,
    generation: u32 = 0,
    /// Pixel coordinates inside the atlas texture.
    x: u16 = 0,
    y: u16 = 0,
    width: u16 = 0,
    height: u16 = 0,
    /// Bearing from glyph baseline/pen origin to top-left of bitmap.
    bearing_x: i16 = 0,
    bearing_y: i16 = 0,
};

pub const GlyphKey = struct {
    font_id: FontId,
    codepoint: u21,
    /// Font size in 1/4-pixel units (e.g. 14.0px -> 56) for crisp sub-size caching.
    size_quarter_px: u16,
};

/// Layout primitives shared between layout engine and elements.
pub const FlexDirection = enum(u8) { row, column };
pub const JustifyContent = enum(u8) { flex_start, center, flex_end, space_between, space_around };
pub const AlignItems = enum(u8) { stretch, flex_start, center, flex_end };
pub const Position = enum(u8) { relative, absolute };
pub const Overflow = enum(u8) { visible, hidden, scroll };

pub const Length = union(enum) {
    auto,
    px: f32,
    percent: f32, // 0..100
};

pub const BoxShadow = struct {
    offset: Point = .{ .x = 0, .y = 6 },
    blur_radius: f32 = 16,
    spread_radius: f32 = 0,
    color: Rgba = Rgba.fromHexAlpha(0x000000, 0.35),
};

/// Input event model shared across TestPlatform, Wayland, and Win32.
pub const KeyModifiers = packed struct(u8) {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    meta: bool = false,
    _pad: u4 = 0,

    pub const none: KeyModifiers = .{};

    pub fn eql(a: KeyModifiers, b: KeyModifiers) bool {
        return @as(u8, @bitCast(a)) == @as(u8, @bitCast(b));
    }
};

pub const Key = enum(u16) {
    unknown = 0,
    char,
    enter,
    tab,
    backspace,
    delete,
    escape,
    left,
    right,
    up,
    down,
    home,
    end,
    page_up,
    page_down,
    space,
    f1,
    f2,
    f3,
    f4,
    f5,
    f6,
    f7,
    f8,
    f9,
    f10,
    f11,
    f12,
};

pub const Keystroke = struct {
    key: Key = .unknown,
    /// ASCII / Unicode scalar when `key == .char` (lowercased for shortcut matching).
    codepoint: u21 = 0,
    modifiers: KeyModifiers = KeyModifiers.none,

    pub fn eql(a: Keystroke, b: Keystroke) bool {
        return a.key == b.key and a.codepoint == b.codepoint and a.modifiers.eql(b.modifiers);
    }
};

pub const MouseButton = enum(u8) { left, right, middle };

pub const InputEvent = union(enum) {
    mouse_move: struct { pos: Point, modifiers: KeyModifiers = KeyModifiers.none },
    mouse_down: struct { pos: Point, button: MouseButton, click_count: u8 = 1, modifiers: KeyModifiers = KeyModifiers.none },
    mouse_up: struct { pos: Point, button: MouseButton, modifiers: KeyModifiers = KeyModifiers.none },
    scroll_wheel: struct { pos: Point, delta_x: f32 = 0, delta_y: f32 = 0, modifiers: KeyModifiers = KeyModifiers.none },
    key_down: Keystroke,
    text_input: []const u8,
    ime_preedit: []const u8,
    ime_commit: []const u8,
    resize: struct { size: Size, scale_factor: f32 = 1.0 },
    focus_changed: bool,
};

pub const CursorStyle = enum(u8) {
    arrow,
    pointer,
    ibeam,
    resize_ew,
    resize_ns,
};

/// Window chrome hit-test classification returned to OS backends (e.g. Win32 WM_NCHITTEST).
/// Decouples OS titlebar drag zones from hard-coded pixel constants.
pub const ChromeHit = enum(u8) {
    client,
    caption,
    minimize,
    maximize,
    close,
};

/// Instance-bound OS window control vtable (eliminates process-global HWND singletons).
pub const WindowControlVTable = struct {
    minimize: *const fn (ptr: *anyopaque) void,
    toggle_maximize: *const fn (ptr: *anyopaque) void,
    close: *const fn (ptr: *anyopaque) void,
    set_cursor: *const fn (ptr: *anyopaque, style: CursorStyle) void,
    /// Optional thread-safe async wakeup requesting the host OS event loop to paint a fresh frame.
    request_redraw: ?*const fn (ptr: *anyopaque) void = null,
};

pub const WindowHandle = struct {
    ptr: ?*anyopaque = null,
    vtable: ?*const WindowControlVTable = null,

    pub const noop: WindowHandle = .{};

    pub fn minimize(self: WindowHandle) void {
        if (self.ptr) |p| if (self.vtable) |v| v.minimize(p);
    }

    pub fn toggleMaximize(self: WindowHandle) void {
        if (self.ptr) |p| if (self.vtable) |v| v.toggle_maximize(p);
    }

    pub fn close(self: WindowHandle) void {
        if (self.ptr) |p| if (self.vtable) |v| v.close(p);
    }

    pub fn setCursorStyle(self: WindowHandle, style: CursorStyle) void {
        if (self.ptr) |p| if (self.vtable) |v| v.set_cursor(p, style);
    }

    /// Thread-safe wakeup requesting the host OS event loop to schedule a repaint
    /// (e.g. from background I/O, network, or timer threads while idle at 0% CPU).
    pub fn requestRedraw(self: WindowHandle) void {
        if (self.ptr) |p| if (self.vtable) |v| if (v.request_redraw) |f| f(p);
    }
};

/// Sanitize an untrusted/caller float: replace NaN/inf with fallback.
pub fn sanitizeFloat(v: f32, fallback: f32) f32 {
    if (!std.math.isFinite(v)) return fallback;
    return v;
}

pub fn sanitizeNonNeg(v: f32) f32 {
    if (!std.math.isFinite(v) or v < 0.0) return 0.0;
    return v;
}

test "types geometry and color helpers" {
    const a = Bounds.init(10, 20, 100, 50);
    const b = Bounds.init(50, 40, 100, 50);
    const inter = a.intersect(b);
    try std.testing.expectEqual(@as(f32, 50), inter.origin.x);
    try std.testing.expectEqual(@as(f32, 40), inter.origin.y);
    try std.testing.expectEqual(@as(f32, 60), inter.size.width);
    try std.testing.expectEqual(@as(f32, 30), inter.size.height);
    try std.testing.expect(a.contains(.{ .x = 10, .y = 20 }));
    try std.testing.expect(!a.contains(.{ .x = 110, .y = 20 }));

    const c = Rgba.fromHex(0x1E222A);
    const u = c.toU8();
    try std.testing.expectEqual([4]u8{ 0x1E, 0x22, 0x2A, 0xFF }, u);
    try std.testing.expectEqual(@as(f32, 0.0), sanitizeNonNeg(std.math.nan(f32)));
    try std.testing.expectEqual(@as(f32, 0.0), sanitizeNonNeg(std.math.inf(f32)));

    // WindowHandle.requestRedraw() noop and vtable dispatch.
    WindowHandle.noop.requestRedraw();
    const FakeState = struct {
        wakes: u32 = 0,
        fn noopFn(_: *anyopaque) void {}
        fn noopCursor(_: *anyopaque, _: CursorStyle) void {}
        fn onWake(ptr: *anyopaque) void {
            const st: *@This() = @ptrCast(@alignCast(ptr));
            st.wakes += 1;
        }
    };
    var fake = FakeState{};
    const vt = WindowControlVTable{
        .minimize = FakeState.noopFn,
        .toggle_maximize = FakeState.noopFn,
        .close = FakeState.noopFn,
        .set_cursor = FakeState.noopCursor,
        .request_redraw = FakeState.onWake,
    };
    const handle = WindowHandle{ .ptr = &fake, .vtable = &vt };
    handle.requestRedraw();
    handle.requestRedraw();
    try std.testing.expectEqual(@as(u32, 2), fake.wakes);
}
