const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");

pub const InputEvent = types.InputEvent;
pub const Key = types.Key;
pub const KeyModifiers = types.KeyModifiers;
pub const Keystroke = types.Keystroke;
pub const MouseButton = types.MouseButton;
pub const Point = types.Point;
pub const Size = types.Size;

/// Wayland fixed-point 24.8 signed coordinate conversion.
pub fn fixedToFloat(v: i32) f32 {
    return @as(f32, @floatFromInt(v)) / 256.0;
}

pub fn floatToFixed(v: f32) i32 {
    return @intFromFloat(v * 256.0);
}

/// Core Wayland protocol constants (wayland.xml & stable xdg-shell.xml).
pub const proto = struct {
    pub const display_id: u32 = 1;

    // wl_display requests & events
    pub const wl_display_sync: u16 = 0;
    pub const wl_display_get_registry: u16 = 1;
    pub const wl_display_ev_error: u16 = 0;
    pub const wl_display_ev_delete_id: u16 = 1;

    // wl_callback events
    pub const wl_callback_ev_done: u16 = 0;

    // wl_registry requests & events
    pub const wl_registry_bind: u16 = 0;
    pub const wl_registry_ev_global: u16 = 0;
    pub const wl_registry_ev_global_remove: u16 = 1;

    // wl_compositor requests
    pub const wl_compositor_create_surface: u16 = 0;

    // wl_shm requests, events & formats
    pub const wl_shm_create_pool: u16 = 0;
    pub const wl_shm_ev_format: u16 = 0;
    pub const wl_shm_format_argb8888: u32 = 0;
    pub const wl_shm_format_xrgb8888: u32 = 1;

    // wl_shm_pool requests
    pub const wl_shm_pool_create_buffer: u16 = 0;
    pub const wl_shm_pool_destroy: u16 = 1;
    pub const wl_shm_pool_resize: u16 = 2;

    // wl_buffer requests & events
    pub const wl_buffer_destroy: u16 = 0;
    pub const wl_buffer_ev_release: u16 = 0;

    // wl_surface requests
    pub const wl_surface_destroy: u16 = 0;
    pub const wl_surface_attach: u16 = 1;
    pub const wl_surface_damage: u16 = 2;
    pub const wl_surface_frame: u16 = 3;
    pub const wl_surface_commit: u16 = 6;

    // xdg_wm_base requests & events
    pub const xdg_wm_base_destroy: u16 = 0;
    pub const xdg_wm_base_get_xdg_surface: u16 = 2;
    pub const xdg_wm_base_pong: u16 = 3;
    pub const xdg_wm_base_ev_ping: u16 = 0;

    // xdg_surface requests & events
    pub const xdg_surface_destroy: u16 = 0;
    pub const xdg_surface_get_toplevel: u16 = 1;
    pub const xdg_surface_ack_configure: u16 = 4;
    pub const xdg_surface_ev_configure: u16 = 0;

    // xdg_toplevel requests & events
    pub const xdg_toplevel_destroy: u16 = 0;
    pub const xdg_toplevel_set_title: u16 = 2;
    pub const xdg_toplevel_set_app_id: u16 = 3;
    pub const xdg_toplevel_ev_configure: u16 = 0;
    pub const xdg_toplevel_ev_close: u16 = 1;

    // wl_seat requests & events
    pub const wl_seat_get_pointer: u16 = 0;
    pub const wl_seat_get_keyboard: u16 = 1;
    pub const wl_seat_ev_capabilities: u16 = 0;
    pub const wl_seat_cap_pointer: u32 = 1;
    pub const wl_seat_cap_keyboard: u32 = 2;

    // wl_pointer events & Linux button codes
    pub const wl_pointer_ev_enter: u16 = 0;
    pub const wl_pointer_ev_leave: u16 = 1;
    pub const wl_pointer_ev_motion: u16 = 2;
    pub const wl_pointer_ev_button: u16 = 3;
    pub const wl_pointer_ev_axis: u16 = 4;
    pub const wl_pointer_ev_frame: u16 = 5;
    pub const btn_left: u32 = 0x110;
    pub const btn_right: u32 = 0x111;
    pub const btn_middle: u32 = 0x112;

    // wl_keyboard events
    pub const wl_keyboard_ev_keymap: u16 = 0;
    pub const wl_keyboard_ev_enter: u16 = 1;
    pub const wl_keyboard_ev_leave: u16 = 2;
    pub const wl_keyboard_ev_key: u16 = 3;
    pub const wl_keyboard_ev_modifiers: u16 = 4;
    pub const wl_keyboard_ev_repeat_info: u16 = 5;
};

pub const WireError = error{
    BufferTooSmall,
    MalformedHeader,
    MessageTooLarge,
    TruncatedMessage,
    StringNotNulTerminated,
    InvalidSocketPath,
};

/// Decoded 8-byte Wayland wire message header.
pub const MessageHeader = struct {
    object_id: u32,
    opcode: u16,
    size: u16,

    pub fn payloadLen(self: MessageHeader) usize {
        return @as(usize, self.size) - 8;
    }
};

/// Zero-allocation Wayland wire-protocol message encoder into a caller-provided slice.
pub const WireEncoder = struct {
    buf: []u8,
    pos: usize = 0,

    pub fn init(buf: []u8) WireEncoder {
        return .{ .buf = buf, .pos = 0 };
    }

    pub fn begin(self: *WireEncoder, object_id: u32, opcode: u16) WireError!usize {
        if (self.pos + 8 > self.buf.len) return error.BufferTooSmall;
        const start = self.pos;
        std.mem.writeInt(u32, self.buf[start..][0..4], object_id, .little);
        std.mem.writeInt(u32, self.buf[start + 4 ..][0..4], @as(u32, opcode), .little);
        self.pos += 8;
        return start;
    }

    pub fn writeU32(self: *WireEncoder, v: u32) WireError!void {
        if (self.pos + 4 > self.buf.len) return error.BufferTooSmall;
        std.mem.writeInt(u32, self.buf[self.pos..][0..4], v, .little);
        self.pos += 4;
    }

    pub fn writeI32(self: *WireEncoder, v: i32) WireError!void {
        if (self.pos + 4 > self.buf.len) return error.BufferTooSmall;
        std.mem.writeInt(i32, self.buf[self.pos..][0..4], v, .little);
        self.pos += 4;
    }

    pub fn writeString(self: *WireEncoder, s: []const u8) WireError!void {
        const len_with_nul: usize = s.len + 1;
        const padded: usize = (len_with_nul + 3) & ~@as(usize, 3);
        if (self.pos + 4 + padded > self.buf.len) return error.BufferTooSmall;
        std.mem.writeInt(u32, self.buf[self.pos..][0..4], @intCast(len_with_nul), .little);
        self.pos += 4;
        @memcpy(self.buf[self.pos..][0..s.len], s);
        self.buf[self.pos + s.len] = 0;
        var pad_i: usize = len_with_nul;
        while (pad_i < padded) : (pad_i += 1) {
            self.buf[self.pos + pad_i] = 0;
        }
        self.pos += padded;
    }

    pub fn writeArray(self: *WireEncoder, data: []const u8) WireError!void {
        const padded: usize = (data.len + 3) & ~@as(usize, 3);
        if (self.pos + 4 + padded > self.buf.len) return error.BufferTooSmall;
        std.mem.writeInt(u32, self.buf[self.pos..][0..4], @intCast(data.len), .little);
        self.pos += 4;
        @memcpy(self.buf[self.pos..][0..data.len], data);
        var pad_i: usize = data.len;
        while (pad_i < padded) : (pad_i += 1) {
            self.buf[self.pos + pad_i] = 0;
        }
        self.pos += padded;
    }

    pub fn finish(self: *WireEncoder, start: usize) WireError![]const u8 {
        const msg_len = self.pos - start;
        if (msg_len < 8 or (msg_len & 3) != 0 or msg_len > std.math.maxInt(u16)) {
            return error.MessageTooLarge;
        }
        const word1 = std.mem.readInt(u32, self.buf[start + 4 ..][0..4], .little);
        const opcode: u16 = @truncate(word1);
        const packed_word: u32 = (@as(u32, @intCast(msg_len)) << 16) | @as(u32, opcode);
        std.mem.writeInt(u32, self.buf[start + 4 ..][0..4], packed_word, .little);
        return self.buf[start..self.pos];
    }

    pub fn written(self: *const WireEncoder) []const u8 {
        return self.buf[0..self.pos];
    }
};

/// Bounds-checked Wayland wire-protocol message decoder.
pub const WireDecoder = struct {
    data: []const u8,
    pos: usize = 0,

    pub fn init(data: []const u8) WireDecoder {
        return .{ .data = data, .pos = 0 };
    }

    pub fn remaining(self: *const WireDecoder) usize {
        return self.data.len - self.pos;
    }

    pub fn peekHeader(self: *const WireDecoder) WireError!?MessageHeader {
        if (self.remaining() < 8) return null;
        const object_id = std.mem.readInt(u32, self.data[self.pos..][0..4], .little);
        const word1 = std.mem.readInt(u32, self.data[self.pos + 4 ..][0..4], .little);
        const opcode: u16 = @truncate(word1);
        const size: u16 = @intCast(word1 >> 16);
        if (size < 8 or (size & 3) != 0) return error.MalformedHeader;
        if (self.remaining() < size) return null;
        return .{ .object_id = object_id, .opcode = opcode, .size = size };
    }

    pub fn readHeader(self: *WireDecoder) WireError!MessageHeader {
        const hdr = (try self.peekHeader()) orelse return error.TruncatedMessage;
        self.pos += 8;
        return hdr;
    }

    pub fn readU32(self: *WireDecoder) WireError!u32 {
        if (self.remaining() < 4) return error.TruncatedMessage;
        const v = std.mem.readInt(u32, self.data[self.pos..][0..4], .little);
        self.pos += 4;
        return v;
    }

    pub fn readI32(self: *WireDecoder) WireError!i32 {
        if (self.remaining() < 4) return error.TruncatedMessage;
        const v = std.mem.readInt(i32, self.data[self.pos..][0..4], .little);
        self.pos += 4;
        return v;
    }

    pub fn readString(self: *WireDecoder) WireError![]const u8 {
        const raw_len = try self.readU32();
        if (raw_len == 0) return "";
        const padded: usize = (@as(usize, raw_len) + 3) & ~@as(usize, 3);
        if (self.remaining() < padded) return error.TruncatedMessage;
        const slice = self.data[self.pos..][0..raw_len];
        if (slice[raw_len - 1] != 0) return error.StringNotNulTerminated;
        self.pos += padded;
        return slice[0 .. raw_len - 1];
    }

    pub fn readArray(self: *WireDecoder) WireError![]const u8 {
        const raw_len = try self.readU32();
        const padded: usize = (@as(usize, raw_len) + 3) & ~@as(usize, 3);
        if (self.remaining() < padded) return error.TruncatedMessage;
        const slice = self.data[self.pos..][0..raw_len];
        self.pos += padded;
        return slice;
    }
};

/// Resolve the Wayland UNIX domain socket path per the Wayland client spec.
pub fn resolveSocketPath(buf: []u8, xdg_runtime_dir: ?[]const u8, wayland_display: ?[]const u8) WireError![]const u8 {
    const display_raw = wayland_display orelse "wayland-0";
    const display = if (display_raw.len == 0) "wayland-0" else display_raw;

    if (display[0] == '/') {
        if (display.len + 1 > buf.len) return error.BufferTooSmall;
        @memcpy(buf[0..display.len], display);
        buf[display.len] = 0;
        return buf[0..display.len];
    }

    const runtime_raw = xdg_runtime_dir orelse return error.InvalidSocketPath;
    if (runtime_raw.len == 0) return error.InvalidSocketPath;
    var runtime = runtime_raw;
    while (runtime.len > 1 and runtime[runtime.len - 1] == '/') {
        runtime = runtime[0 .. runtime.len - 1];
    }

    const total = runtime.len + 1 + display.len;
    if (total + 1 > buf.len) return error.BufferTooSmall;
    @memcpy(buf[0..runtime.len], runtime);
    buf[runtime.len] = '/';
    @memcpy(buf[runtime.len + 1 ..][0..display.len], display);
    buf[total] = 0;
    return buf[0..total];
}

/// Translated evdev key result containing both the structured Keystroke and optional UTF-8 text byte.
pub const MappedKey = struct {
    keystroke: Keystroke,
    text_byte: ?u8 = null,
};

/// Map Linux evdev scancode (`KEY_*`) + active modifiers into `types.Keystroke` and optional ASCII char.
pub fn mapEvdevKeycode(evdev_code: u32, modifiers: KeyModifiers) MappedKey {
    return mapEvdevKeycodeWithCaps(evdev_code, modifiers, false);
}

/// Map Linux evdev scancode (`KEY_*`) + active modifiers + CapsLock state.
pub fn mapEvdevKeycodeWithCaps(evdev_code: u32, modifiers: KeyModifiers, caps_lock: bool) MappedKey {
    const shift = modifiers.shift;
    const ctrl_or_alt = modifiers.ctrl or modifiers.alt or modifiers.meta;

    const char_pair: ?struct { normal: u8, shifted: u8 } = switch (evdev_code) {
        2 => .{ .normal = '1', .shifted = '!' },
        3 => .{ .normal = '2', .shifted = '@' },
        4 => .{ .normal = '3', .shifted = '#' },
        5 => .{ .normal = '4', .shifted = '$' },
        6 => .{ .normal = '5', .shifted = '%' },
        7 => .{ .normal = '6', .shifted = '^' },
        8 => .{ .normal = '7', .shifted = '&' },
        9 => .{ .normal = '8', .shifted = '*' },
        10 => .{ .normal = '9', .shifted = '(' },
        11 => .{ .normal = '0', .shifted = ')' },
        12 => .{ .normal = '-', .shifted = '_' },
        13 => .{ .normal = '=', .shifted = '+' },
        16 => .{ .normal = 'q', .shifted = 'Q' },
        17 => .{ .normal = 'w', .shifted = 'W' },
        18 => .{ .normal = 'e', .shifted = 'E' },
        19 => .{ .normal = 'r', .shifted = 'R' },
        20 => .{ .normal = 't', .shifted = 'T' },
        21 => .{ .normal = 'y', .shifted = 'Y' },
        22 => .{ .normal = 'u', .shifted = 'U' },
        23 => .{ .normal = 'i', .shifted = 'I' },
        24 => .{ .normal = 'o', .shifted = 'O' },
        25 => .{ .normal = 'p', .shifted = 'P' },
        26 => .{ .normal = '[', .shifted = '{' },
        27 => .{ .normal = ']', .shifted = '}' },
        30 => .{ .normal = 'a', .shifted = 'A' },
        31 => .{ .normal = 's', .shifted = 'S' },
        32 => .{ .normal = 'd', .shifted = 'D' },
        33 => .{ .normal = 'f', .shifted = 'F' },
        34 => .{ .normal = 'g', .shifted = 'G' },
        35 => .{ .normal = 'h', .shifted = 'H' },
        36 => .{ .normal = 'j', .shifted = 'J' },
        37 => .{ .normal = 'k', .shifted = 'K' },
        38 => .{ .normal = 'l', .shifted = 'L' },
        39 => .{ .normal = ';', .shifted = ':' },
        40 => .{ .normal = '\'', .shifted = '"' },
        41 => .{ .normal = '`', .shifted = '~' },
        43 => .{ .normal = '\\', .shifted = '|' },
        44 => .{ .normal = 'z', .shifted = 'Z' },
        45 => .{ .normal = 'x', .shifted = 'X' },
        46 => .{ .normal = 'c', .shifted = 'C' },
        47 => .{ .normal = 'v', .shifted = 'V' },
        48 => .{ .normal = 'b', .shifted = 'B' },
        49 => .{ .normal = 'n', .shifted = 'N' },
        50 => .{ .normal = 'm', .shifted = 'M' },
        51 => .{ .normal = ',', .shifted = '<' },
        52 => .{ .normal = '.', .shifted = '>' },
        53 => .{ .normal = '/', .shifted = '?' },
        else => null,
    };

    if (char_pair) |pair| {
        const is_letter = (pair.normal >= 'a' and pair.normal <= 'z');
        const use_shifted = if (is_letter) (shift != caps_lock) else shift;
        const ch = if (use_shifted) pair.shifted else pair.normal;
        return .{
            .keystroke = .{
                .key = .char,
                .codepoint = pair.normal,
                .modifiers = modifiers,
            },
            .text_byte = if (!ctrl_or_alt) ch else null,
        };
    }

    const special: Key = switch (evdev_code) {
        1 => .escape,
        14 => .backspace,
        15 => .tab,
        28 => .enter,
        57 => .space,
        59 => .f1,
        60 => .f2,
        61 => .f3,
        62 => .f4,
        63 => .f5,
        64 => .f6,
        65 => .f7,
        66 => .f8,
        67 => .f9,
        68 => .f10,
        87 => .f11,
        88 => .f12,
        102 => .home,
        103 => .up,
        104 => .page_up,
        105 => .left,
        106 => .right,
        107 => .end,
        108 => .down,
        109 => .page_down,
        111 => .delete,
        else => .unknown,
    };

    return .{
        .keystroke = .{
            .key = special,
            .codepoint = if (special == .space) ' ' else 0,
            .modifiers = modifiers,
        },
        .text_byte = if (special == .space and !ctrl_or_alt) ' ' else null,
    };
}

/// Summary returned by a live Wayland compositor registry probe.
pub const ProbeInfo = struct {
    connected: bool = false,
    has_compositor: bool = false,
    has_shm: bool = false,
    has_xdg_wm_base: bool = false,
    has_seat: bool = false,
    globals_seen: u32 = 0,
};

/// Returns true if a Linux Wayland display socket is configured and reachable.
pub fn probeWaylandAvailable() bool {
    if (builtin.os.tag != .linux) return false;
    var path_buf: [256]u8 = undefined;
    const sock_path = linux_impl.resolveEnvSocketPath(&path_buf) catch return false;
    const fd = linux_impl.connectUnixSocket(sock_path) catch return false;
    _ = std.os.linux.close(fd);
    return true;
}

/// Performs a bounded, non-hanging live Wayland `wl_display.get_registry` + `sync` handshake.
pub fn probeLiveHandshake(allocator: std.mem.Allocator, timeout_ms: i32) ProbeInfo {
    if (builtin.os.tag != .linux) return .{};
    return linux_impl.probeLiveHandshake(allocator, timeout_ms);
}

pub const WaylandError = error{
    UnsupportedPlatform,
    SocketPathMissing,
    SocketCreateFailed,
    SocketConnectFailed,
    SocketSendFailed,
    SocketRecvFailed,
    PollFailed,
    MemfdFailed,
    TruncateFailed,
    MmapFailed,
    BufferBusy,
    MissingRequiredGlobals,
    ProtocolError,
    OutOfMemory,
} || WireError;

pub const EventHandler = *const fn (ctx: *anyopaque, event: InputEvent) anyerror!void;
/// Dirty-aware event handler returning `true` when the event requires a redraw, `false` to skip repainting.
pub const DirtyEventHandler = *const fn (ctx: *anyopaque, event: InputEvent) anyerror!bool;
pub const RenderHandler = *const fn (ctx: *anyopaque, win: *WaylandWindow) anyerror!void;

pub const WaylandWindow = if (builtin.os.tag == .linux) linux_impl.LinuxWaylandWindow else StubWaylandWindow;

/// Cross-platform stub so Windows/non-Linux targets compile cleanly without Linux syscalls.
pub const StubWaylandWindow = struct {
    width: u32 = 1280,
    height: u32 = 800,
    closed: bool = true,

    pub fn connect(_: std.mem.Allocator, _: u32, _: u32, _: []const u8, _: ?[]const u8) WaylandError!StubWaylandWindow {
        return error.UnsupportedPlatform;
    }

    pub fn deinit(_: *StubWaylandWindow) void {}

    pub fn presentBgra(_: *StubWaylandWindow, _: []const u8) WaylandError!void {
        return error.UnsupportedPlatform;
    }

    pub fn shmPixelsMut(_: *StubWaylandWindow) WaylandError![]u8 {
        return error.UnsupportedPlatform;
    }

    pub fn commitShm(_: *StubWaylandWindow) WaylandError!void {
        return error.UnsupportedPlatform;
    }

    pub fn hasIdleBuffer(_: *const StubWaylandWindow) bool {
        return false;
    }

    pub fn requestRedraw(_: *StubWaylandWindow) void {}

    pub fn clearRedraw(_: *StubWaylandWindow) void {}

    pub fn runEventLoop(_: *StubWaylandWindow, _: *anyopaque, _: EventHandler, _: RenderHandler) WaylandError!void {
        return error.UnsupportedPlatform;
    }

    pub fn runEventLoopIfDirty(_: *StubWaylandWindow, _: *anyopaque, _: DirtyEventHandler, _: RenderHandler) WaylandError!void {
        return error.UnsupportedPlatform;
    }
};

const linux_impl = if (builtin.os.tag == .linux) struct {
    const linux = std.os.linux;

    const cmsg_align: usize = linux.cmsg_align;

    fn cmsgAlign(len: usize) usize {
        return (len + cmsg_align - 1) & ~(cmsg_align - 1);
    }

    fn cmsgLen(data_len: usize) usize {
        return cmsgAlign(@sizeOf(linux.cmsghdr)) + data_len;
    }

    fn cmsgSpace(data_len: usize) usize {
        return cmsgAlign(@sizeOf(linux.cmsghdr)) + cmsgAlign(data_len);
    }

    fn monotonicNowMs() i64 {
        var ts: linux.timespec = undefined;
        _ = linux.clock_gettime(.MONOTONIC, &ts);
        return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
    }

    /// Streams `/proc/self/environ` (zero libc, zero heap, handles arbitrarily large environments > 16 KiB).
    pub fn resolveEnvSocketPath(out_buf: []u8) WireError![]const u8 {
        const fd_rc = linux.open("/proc/self/environ", .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
        if (linux.errno(fd_rc) != .SUCCESS) return error.InvalidSocketPath;
        const fd: linux.fd_t = @intCast(fd_rc);
        defer _ = linux.close(fd);

        var runtime_buf: [256]u8 = undefined;
        var runtime_len: ?usize = null;
        var display_buf: [256]u8 = undefined;
        var display_len: ?usize = null;

        var chunk: [4096]u8 = undefined;
        var filled: usize = 0;
        var skip_until_nul = false;

        while (true) {
            const n_rc = linux.read(fd, chunk[filled..].ptr, chunk.len - filled);
            const err = linux.errno(n_rc);
            if (err == .INTR) continue;
            if (err != .SUCCESS) break;
            const n: usize = n_rc;
            filled += n;

            var start: usize = 0;
            while (std.mem.indexOfScalarPos(u8, chunk[0..filled], start, 0)) |nul_pos| {
                if (!skip_until_nul) {
                    const entry = chunk[start..nul_pos];
                    if (runtime_len == null and std.mem.startsWith(u8, entry, "XDG_RUNTIME_DIR=")) {
                        const val = entry["XDG_RUNTIME_DIR=".len..];
                        if (val.len <= runtime_buf.len) {
                            @memcpy(runtime_buf[0..val.len], val);
                            runtime_len = val.len;
                        }
                    } else if (display_len == null and std.mem.startsWith(u8, entry, "WAYLAND_DISPLAY=")) {
                        const val = entry["WAYLAND_DISPLAY=".len..];
                        if (val.len <= display_buf.len) {
                            @memcpy(display_buf[0..val.len], val);
                            display_len = val.len;
                        }
                    }
                }
                skip_until_nul = false;
                start = nul_pos + 1;
            }

            if (n == 0) {
                if (!skip_until_nul and start < filled) {
                    const entry = chunk[start..filled];
                    if (runtime_len == null and std.mem.startsWith(u8, entry, "XDG_RUNTIME_DIR=")) {
                        const val = entry["XDG_RUNTIME_DIR=".len..];
                        if (val.len <= runtime_buf.len) {
                            @memcpy(runtime_buf[0..val.len], val);
                            runtime_len = val.len;
                        }
                    } else if (display_len == null and std.mem.startsWith(u8, entry, "WAYLAND_DISPLAY=")) {
                        const val = entry["WAYLAND_DISPLAY=".len..];
                        if (val.len <= display_buf.len) {
                            @memcpy(display_buf[0..val.len], val);
                            display_len = val.len;
                        }
                    }
                }
                break;
            }

            if (runtime_len != null and display_len != null) break;

            const rem = filled - start;
            if (rem == chunk.len) {
                skip_until_nul = true;
                filled = 0;
            } else {
                if (rem > 0 and start > 0) std.mem.copyForwards(u8, chunk[0..rem], chunk[start..filled]);
                filled = rem;
            }
        }

        const runtime: ?[]const u8 = if (runtime_len) |l| runtime_buf[0..l] else null;
        const display: ?[]const u8 = if (display_len) |l| display_buf[0..l] else null;
        return resolveSocketPath(out_buf, runtime, display);
    }

    pub fn connectUnixSocket(path: []const u8) WaylandError!linux.fd_t {
        var addr: linux.sockaddr.un = .{
            .family = linux.AF.UNIX,
            .path = @splat(0),
        };
        if (path.len == 0 or path.len >= addr.path.len) return error.InvalidSocketPath;
        @memcpy(addr.path[0..path.len], path);
        addr.path[path.len] = 0;

        const sock_rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
        if (linux.errno(sock_rc) != .SUCCESS) return error.SocketCreateFailed;
        const fd: linux.fd_t = @intCast(sock_rc);
        errdefer _ = linux.close(fd);

        const addr_len: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + path.len + 1);
        const conn_rc = linux.connect(fd, @ptrCast(&addr), addr_len);
        if (linux.errno(conn_rc) != .SUCCESS) return error.SocketConnectFailed;
        return fd;
    }

    fn sendBytesWithOptionalFd(fd: linux.fd_t, bytes: []const u8, attach_fd: ?linux.fd_t) WaylandError!void {
        var offset: usize = 0;
        var pending_fd = attach_fd;

        while (offset < bytes.len) {
            const slice = bytes[offset..];
            var iov = [_]std.posix.iovec_const{.{
                .base = slice.ptr,
                .len = slice.len,
            }};

            var ctrl_buf: [64]u8 align(@alignOf(linux.cmsghdr)) = @splat(0);
            var msg: linux.msghdr_const = .{
                .name = null,
                .namelen = 0,
                .iov = &iov,
                .iovlen = 1,
                .control = null,
                .controllen = 0,
                .flags = 0,
            };

            if (pending_fd) |pass_fd| {
                const hdr_ptr: *linux.cmsghdr = @ptrCast(@alignCast(&ctrl_buf[0]));
                hdr_ptr.* = .{
                    .len = cmsgLen(@sizeOf(linux.fd_t)),
                    .level = linux.SOL.SOCKET,
                    .type = linux.SCM.RIGHTS,
                };
                const data_off = cmsgAlign(@sizeOf(linux.cmsghdr));
                const fd_ptr: *linux.fd_t = @ptrCast(@alignCast(&ctrl_buf[data_off]));
                fd_ptr.* = pass_fd;
                msg.control = &ctrl_buf[0];
                msg.controllen = cmsgSpace(@sizeOf(linux.fd_t));
            }

            const rc = linux.sendmsg(fd, &msg, linux.MSG.NOSIGNAL);
            const err = linux.errno(rc);
            if (err == .INTR) continue;
            if (err != .SUCCESS) return error.SocketSendFailed;
            if (rc == 0) return error.SocketSendFailed;
            offset += rc;
            pending_fd = null;
        }
    }

    /// Maximum clamped Wayland surface dimension per axis (8192 * 8192 * 4 = 256 MiB <= i32 max).
    pub const max_surface_dim: u32 = 8192;

    /// Reads available bytes from socket and closes any received `SCM_RIGHTS` fds to prevent leaks.
    /// Returns `null` on `EAGAIN` (would block), `0` on peer EOF, or `>0` byte count.
    fn recvBytesAndDrainFds(fd: linux.fd_t, dst: []u8, nonblocking: bool) WaylandError!?usize {
        var iov = [_]std.posix.iovec{.{
            .base = dst.ptr,
            .len = dst.len,
        }};
        var ctrl_buf: [256]u8 align(@alignOf(linux.cmsghdr)) = undefined;
        var msg: linux.msghdr = .{
            .name = null,
            .namelen = 0,
            .iov = &iov,
            .iovlen = 1,
            .control = &ctrl_buf[0],
            .controllen = ctrl_buf.len,
            .flags = 0,
        };

        const flags: u32 = linux.MSG.CMSG_CLOEXEC | (if (nonblocking) @as(u32, linux.MSG.DONTWAIT) else 0);
        while (true) {
            const rc = linux.recvmsg(fd, &msg, flags);
            const err = linux.errno(rc);
            if (err == .INTR) continue;
            if (err == .AGAIN) return null;
            if (err != .SUCCESS) return error.SocketRecvFailed;

            // Close any received ancillary fds (e.g. wl_keyboard.keymap) so kernel fds never leak.
            if (msg.controllen >= @sizeOf(linux.cmsghdr)) {
                var off: usize = 0;
                while (off + @sizeOf(linux.cmsghdr) <= msg.controllen) {
                    const hdr: *const linux.cmsghdr = @ptrCast(@alignCast(&ctrl_buf[off]));
                    if (hdr.len < @sizeOf(linux.cmsghdr) or off + hdr.len > msg.controllen) break;
                    if (hdr.level == linux.SOL.SOCKET and hdr.type == linux.SCM.RIGHTS) {
                        const data_off = off + cmsgAlign(@sizeOf(linux.cmsghdr));
                        const data_end = off + hdr.len;
                        var fd_off = data_off;
                        while (fd_off + @sizeOf(linux.fd_t) <= data_end) : (fd_off += @sizeOf(linux.fd_t)) {
                            const rfd: *const linux.fd_t = @ptrCast(@alignCast(&ctrl_buf[fd_off]));
                            if (rfd.* >= 0) _ = linux.close(rfd.*);
                        }
                    }
                    const step = cmsgAlign(hdr.len);
                    if (step == 0) break;
                    off += step;
                }
            }
            return rc;
        }
    }

    pub fn probeLiveHandshake(allocator: std.mem.Allocator, timeout_ms: i32) ProbeInfo {
        var info: ProbeInfo = .{};
        var path_buf: [256]u8 = undefined;
        const sock_path = resolveEnvSocketPath(&path_buf) catch return info;
        const fd = connectUnixSocket(sock_path) catch return info;
        defer _ = linux.close(fd);
        info.connected = true;

        var out: [128]u8 = undefined;
        var enc = WireEncoder.init(&out);
        const reg_id: u32 = 2;
        const sync_cb_id: u32 = 3;

        const m1 = enc.begin(proto.display_id, proto.wl_display_get_registry) catch return info;
        enc.writeU32(reg_id) catch return info;
        _ = enc.finish(m1) catch return info;

        const m2 = enc.begin(proto.display_id, proto.wl_display_sync) catch return info;
        enc.writeU32(sync_cb_id) catch return info;
        _ = enc.finish(m2) catch return info;

        sendBytesWithOptionalFd(fd, enc.written(), null) catch return info;

        var rx_buf: std.ArrayList(u8) = .empty;
        defer rx_buf.deinit(allocator);
        var tmp: [4096]u8 = undefined;

        var sync_done = false;
        var attempts: usize = 0;
        while (!sync_done and attempts < 32) : (attempts += 1) {
            var pfd = [_]linux.pollfd{.{
                .fd = fd,
                .events = linux.POLL.IN,
                .revents = 0,
            }};
            const prc = linux.poll(&pfd, 1, timeout_ms);
            if (linux.errno(prc) != .SUCCESS or prc == 0) break;

            const n_opt = recvBytesAndDrainFds(fd, &tmp, true) catch break;
            const n = n_opt orelse continue;
            if (n == 0) break;
            rx_buf.appendSlice(allocator, tmp[0..n]) catch break;

            var dec = WireDecoder.init(rx_buf.items);
            while (dec.peekHeader() catch null) |hdr| {
                const start_pos = dec.pos;
                var msg_dec = WireDecoder.init(rx_buf.items[start_pos + 8 .. start_pos + hdr.size]);
                if (hdr.object_id == reg_id and hdr.opcode == proto.wl_registry_ev_global) {
                    _ = msg_dec.readU32() catch break;
                    const iface = msg_dec.readString() catch break;
                    _ = msg_dec.readU32() catch break;
                    info.globals_seen += 1;
                    if (std.mem.eql(u8, iface, "wl_compositor")) info.has_compositor = true;
                    if (std.mem.eql(u8, iface, "wl_shm")) info.has_shm = true;
                    if (std.mem.eql(u8, iface, "xdg_wm_base")) info.has_xdg_wm_base = true;
                    if (std.mem.eql(u8, iface, "wl_seat")) info.has_seat = true;
                } else if (hdr.object_id == sync_cb_id and hdr.opcode == proto.wl_callback_ev_done) {
                    sync_done = true;
                }
                dec.pos = start_pos + hdr.size;
            }
            if (dec.pos > 0) {
                const rem = rx_buf.items.len - dec.pos;
                if (rem > 0) std.mem.copyForwards(u8, rx_buf.items[0..rem], rx_buf.items[dec.pos..]);
                rx_buf.shrinkRetainingCapacity(rem);
            }
        }
        return info;
    }

    const ShmBuffer = struct {
        memfd: linux.fd_t = -1,
        pool_id: u32 = 0,
        buffer_id: u32 = 0,
        mapping: ?[]align(4096) u8 = null,
        width: u32 = 0,
        height: u32 = 0,
        stride: u32 = 0,
        busy: bool = false,

        fn destroy(self: *ShmBuffer, sock_fd: linux.fd_t) void {
            var buf: [64]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            if (self.buffer_id != 0) {
                if (enc.begin(self.buffer_id, proto.wl_buffer_destroy)) |s| {
                    _ = enc.finish(s) catch {};
                } else |_| {}
                self.buffer_id = 0;
            }
            if (self.pool_id != 0) {
                if (enc.begin(self.pool_id, proto.wl_shm_pool_destroy)) |s| {
                    _ = enc.finish(s) catch {};
                } else |_| {}
                self.pool_id = 0;
            }
            if (enc.written().len > 0 and sock_fd >= 0) {
                sendBytesWithOptionalFd(sock_fd, enc.written(), null) catch {};
            }
            if (self.mapping) |m| {
                _ = linux.munmap(m.ptr, m.len);
                self.mapping = null;
            }
            if (self.memfd >= 0) {
                _ = linux.close(self.memfd);
                self.memfd = -1;
            }
            self.width = 0;
            self.height = 0;
            self.stride = 0;
            self.busy = false;
        }
    };

    pub const LinuxWaylandWindow = struct {
        allocator: std.mem.Allocator,
        sock_fd: linux.fd_t = -1,
        wake_fd: linux.fd_t = -1,
        next_id: u32 = 2,

        // Bound globals
        registry_id: u32 = 0,
        compositor_id: u32 = 0,
        shm_id: u32 = 0,
        xdg_wm_base_id: u32 = 0,
        seat_id: u32 = 0,
        pointer_id: u32 = 0,
        keyboard_id: u32 = 0,

        // Window objects
        surface_id: u32 = 0,
        xdg_surface_id: u32 = 0,
        xdg_toplevel_id: u32 = 0,
        sync_cb_id: u32 = 0,

        // Dimensions & state
        width: u32 = 1280,
        height: u32 = 800,
        pending_width: u32 = 0,
        pending_height: u32 = 0,
        configured: bool = false,
        closed: bool = false,
        needs_render: bool = true,
        sync_done: bool = false,

        // Input tracking & key repeat
        pointer_pos: Point = Point.zero,
        modifiers: KeyModifiers = KeyModifiers.none,
        caps_lock: bool = false,
        seat_caps: u32 = 0,
        repeat_rate: i32 = 25,
        repeat_delay_ms: i32 = 400,
        repeat_keycode: ?u32 = null,
        repeat_next_ms: i64 = 0,

        // Double-buffered shared memory slots so redraws never overwrite a buffer held by the compositor.
        shm_slots: [2]?ShmBuffer = .{ null, null },
        active_shm_slot: ?usize = null,
        rx_buf: std.ArrayList(u8) = .empty,

        // Callback hooks active during dispatch
        active_ctx: ?*anyopaque = null,
        active_on_event: ?EventHandler = null,
        active_on_dirty_event: ?DirtyEventHandler = null,

        fn allocId(self: *WaylandWindow) u32 {
            const id = self.next_id;
            self.next_id += 1;
            return id;
        }

        pub fn connect(
            allocator: std.mem.Allocator,
            width: u32,
            height: u32,
            title: []const u8,
            explicit_socket_path: ?[]const u8,
        ) WaylandError!WaylandWindow {
            var path_buf: [256]u8 = undefined;
            const sock_path = if (explicit_socket_path) |p|
                p
            else
                resolveEnvSocketPath(&path_buf) catch return error.SocketPathMissing;

            const fd = try connectUnixSocket(sock_path);
            var wake_fd: linux.fd_t = -1;
            const efd_rc = linux.eventfd(0, linux.EFD.NONBLOCK | linux.EFD.CLOEXEC);
            if (linux.errno(efd_rc) == .SUCCESS) {
                wake_fd = @intCast(efd_rc);
            }
            var self: WaylandWindow = .{
                .allocator = allocator,
                .sock_fd = fd,
                .wake_fd = wake_fd,
                .width = @max(1, width),
                .height = @max(1, height),
            };
            errdefer self.deinit();

            // 1. Fetch global registry and roundtrip via wl_display.sync
            self.registry_id = self.allocId();
            self.sync_cb_id = self.allocId();
            try self.sendGetRegistry(self.registry_id);
            try self.sendSync(self.sync_cb_id);
            try self.roundtripSync(2000);

            if (self.compositor_id == 0 or self.shm_id == 0 or self.xdg_wm_base_id == 0) {
                return error.MissingRequiredGlobals;
            }

            // 2. Create wl_surface + xdg_surface + xdg_toplevel
            self.surface_id = self.allocId();
            self.xdg_surface_id = self.allocId();
            self.xdg_toplevel_id = self.allocId();

            try self.sendCreateSurface(self.surface_id);
            try self.sendGetXdgSurface(self.xdg_surface_id, self.surface_id);
            try self.sendGetToplevel(self.xdg_toplevel_id, self.xdg_surface_id);
            try self.sendSetTitle(self.xdg_toplevel_id, title);
            try self.sendSetAppId(self.xdg_toplevel_id, "zgpui.workbench");
            try self.sendSurfaceCommit(self.surface_id);

            // 3. Allocate initial shared-memory buffer slot 0 and wait for initial configure (bounded timeout)
            self.shm_slots[0] = try self.createShmBuffer(self.width, self.height);

            var wait_rounds: usize = 0;
            while (!self.configured and !self.closed and wait_rounds < 20) : (wait_rounds += 1) {
                _ = try self.pollAndDispatch(100);
            }

            return self;
        }

        pub fn deinit(self: *WaylandWindow) void {
            for (&self.shm_slots) |*slot| {
                if (slot.*) |*buf| {
                    buf.destroy(self.sock_fd);
                    slot.* = null;
                }
            }
            self.active_shm_slot = null;
            const wfd = @atomicRmw(linux.fd_t, &self.wake_fd, .Xchg, -1, .acq_rel);
            if (wfd >= 0) {
                _ = linux.close(wfd);
            }
            if (self.sock_fd >= 0) {
                _ = linux.close(self.sock_fd);
                self.sock_fd = -1;
            }
            self.rx_buf.deinit(self.allocator);
        }

        const control_vtable = types.WindowControlVTable{
            .minimize = noopControl,
            .toggle_maximize = noopControl,
            .close = closeVTable,
            .set_cursor = noopCursor,
            .request_redraw = requestRedrawVTable,
        };

        fn noopControl(_: *anyopaque) void {}
        fn noopCursor(_: *anyopaque, _: types.CursorStyle) void {}
        fn closeVTable(ptr: *anyopaque) void {
            const self: *WaylandWindow = @ptrCast(@alignCast(ptr));
            self.closed = true;
            self.requestRedraw();
        }
        fn requestRedrawVTable(ptr: *anyopaque) void {
            const self: *WaylandWindow = @ptrCast(@alignCast(ptr));
            self.requestRedraw();
        }

        pub fn windowHandle(self: *WaylandWindow) types.WindowHandle {
            return .{
                .ptr = self,
                .vtable = &control_vtable,
            };
        }

        fn sendGetRegistry(self: *WaylandWindow, reg_id: u32) WaylandError!void {
            var buf: [32]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(proto.display_id, proto.wl_display_get_registry);
            try enc.writeU32(reg_id);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendSync(self: *WaylandWindow, cb_id: u32) WaylandError!void {
            var buf: [32]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(proto.display_id, proto.wl_display_sync);
            try enc.writeU32(cb_id);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendRegistryBind(self: *WaylandWindow, name: u32, iface: []const u8, version: u32, new_id: u32) WaylandError!void {
            var buf: [256]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(self.registry_id, proto.wl_registry_bind);
            try enc.writeU32(name);
            try enc.writeString(iface);
            try enc.writeU32(version);
            try enc.writeU32(new_id);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendCreateSurface(self: *WaylandWindow, surface_id: u32) WaylandError!void {
            var buf: [32]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(self.compositor_id, proto.wl_compositor_create_surface);
            try enc.writeU32(surface_id);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendGetXdgSurface(self: *WaylandWindow, xdg_surface_id: u32, surface_id: u32) WaylandError!void {
            var buf: [32]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(self.xdg_wm_base_id, proto.xdg_wm_base_get_xdg_surface);
            try enc.writeU32(xdg_surface_id);
            try enc.writeU32(surface_id);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendGetToplevel(self: *WaylandWindow, toplevel_id: u32, xdg_surface_id: u32) WaylandError!void {
            var buf: [32]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(xdg_surface_id, proto.xdg_surface_get_toplevel);
            try enc.writeU32(toplevel_id);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendSetTitle(self: *WaylandWindow, toplevel_id: u32, title: []const u8) WaylandError!void {
            var buf: [512]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(toplevel_id, proto.xdg_toplevel_set_title);
            try enc.writeString(title);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendSetAppId(self: *WaylandWindow, toplevel_id: u32, app_id: []const u8) WaylandError!void {
            var buf: [256]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(toplevel_id, proto.xdg_toplevel_set_app_id);
            try enc.writeString(app_id);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendPong(self: *WaylandWindow, serial: u32) WaylandError!void {
            var buf: [32]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(self.xdg_wm_base_id, proto.xdg_wm_base_pong);
            try enc.writeU32(serial);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendAckConfigure(self: *WaylandWindow, serial: u32) WaylandError!void {
            var buf: [32]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(self.xdg_surface_id, proto.xdg_surface_ack_configure);
            try enc.writeU32(serial);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendSurfaceCommit(self: *WaylandWindow, surface_id: u32) WaylandError!void {
            var buf: [16]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(surface_id, proto.wl_surface_commit);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendGetPointer(self: *WaylandWindow, ptr_id: u32) WaylandError!void {
            var buf: [32]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(self.seat_id, proto.wl_seat_get_pointer);
            try enc.writeU32(ptr_id);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn sendGetKeyboard(self: *WaylandWindow, kb_id: u32) WaylandError!void {
            var buf: [32]u8 = undefined;
            var enc = WireEncoder.init(&buf);
            const s = try enc.begin(self.seat_id, proto.wl_seat_get_keyboard);
            try enc.writeU32(kb_id);
            _ = try enc.finish(s);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
        }

        fn createShmBuffer(self: *WaylandWindow, w: u32, h: u32) WaylandError!ShmBuffer {
            const safe_w: u32 = std.math.clamp(w, 1, max_surface_dim);
            const safe_h: u32 = std.math.clamp(h, 1, max_surface_dim);
            const stride: u32 = std.math.mul(u32, safe_w, 4) catch return error.MessageTooLarge;
            const byte_size: usize = std.math.mul(usize, @as(usize, stride), @as(usize, safe_h)) catch return error.MessageTooLarge;
            if (byte_size == 0 or byte_size > std.math.maxInt(i32)) return error.MessageTooLarge;

            const mfd_rc = linux.memfd_create("zgpui-wl-shm", linux.MFD.CLOEXEC);
            if (linux.errno(mfd_rc) != .SUCCESS) return error.MemfdFailed;
            const mfd: linux.fd_t = @intCast(mfd_rc);
            errdefer _ = linux.close(mfd);

            const trunc_rc = linux.ftruncate(mfd, @intCast(byte_size));
            if (linux.errno(trunc_rc) != .SUCCESS) return error.TruncateFailed;

            const map_rc = linux.mmap(
                null,
                byte_size,
                .{ .READ = true, .WRITE = true },
                .{ .TYPE = .SHARED },
                mfd,
                0,
            );
            if (linux.errno(map_rc) != .SUCCESS) return error.MmapFailed;
            const ptr: [*]align(4096) u8 = @ptrFromInt(map_rc);
            errdefer _ = linux.munmap(ptr, byte_size);

            const pool_id = self.allocId();
            const buffer_id = self.allocId();

            // wl_shm.create_pool(pool_id, fd [SCM_RIGHTS], size)
            var pool_msg: [32]u8 = undefined;
            var enc = WireEncoder.init(&pool_msg);
            const s1 = try enc.begin(self.shm_id, proto.wl_shm_create_pool);
            try enc.writeU32(pool_id);
            try enc.writeI32(@intCast(byte_size));
            _ = try enc.finish(s1);
            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), mfd);

            // wl_shm_pool.create_buffer(buffer_id, 0, w, h, stride, XRGB8888)
            var buf_msg: [64]u8 = undefined;
            var enc2 = WireEncoder.init(&buf_msg);
            const s2 = try enc2.begin(pool_id, proto.wl_shm_pool_create_buffer);
            try enc2.writeU32(buffer_id);
            try enc2.writeI32(0);
            try enc2.writeI32(@intCast(safe_w));
            try enc2.writeI32(@intCast(safe_h));
            try enc2.writeI32(@intCast(stride));
            try enc2.writeU32(proto.wl_shm_format_xrgb8888);
            _ = try enc2.finish(s2);
            try sendBytesWithOptionalFd(self.sock_fd, enc2.written(), null);

            return .{
                .memfd = mfd,
                .pool_id = pool_id,
                .buffer_id = buffer_id,
                .mapping = ptr[0..byte_size],
                .width = safe_w,
                .height = safe_h,
                .stride = stride,
                .busy = false,
            };
        }

        /// Returns true if at least one SHM buffer slot is free (idle or unallocated).
        pub fn hasIdleBuffer(self: *const WaylandWindow) bool {
            for (self.shm_slots) |slot| {
                if (slot) |buf| {
                    if (!buf.busy) return true;
                } else {
                    return true;
                }
            }
            return false;
        }

        /// Thread-safe wakeup requesting a fresh frame (sets `needs_render` and signals `eventfd`).
        pub fn requestRedraw(self: *WaylandWindow) void {
            self.needs_render = true;
            const fd = @atomicLoad(linux.fd_t, &self.wake_fd, .acquire);
            if (fd < 0) return;
            var one: u64 = 1;
            _ = linux.write(fd, std.mem.asBytes(&one), @sizeOf(u64));
        }

        pub fn clearRedraw(self: *WaylandWindow) void {
            self.needs_render = false;
        }

        /// Pick an idle SHM slot matching `(self.width, self.height)`, allocating/recreating a non-busy
        /// slot as needed. Returns `error.BufferBusy` if both slots are still held by the compositor.
        fn acquireIdleShmSlot(self: *WaylandWindow) WaylandError!usize {
            // Pass 1: reuse an already-allocated idle slot of the exact current dimensions.
            for (self.shm_slots, 0..) |slot, i| {
                if (slot) |buf| {
                    if (!buf.busy and buf.width == self.width and buf.height == self.height and buf.mapping != null) {
                        return i;
                    }
                }
            }
            // Pass 2: allocate into an empty slot, or replace an idle stale-sized slot.
            for (&self.shm_slots, 0..) |*slot, i| {
                if (slot.*) |*buf| {
                    if (buf.busy) continue;
                    buf.destroy(self.sock_fd);
                    slot.* = null;
                }
                slot.* = try self.createShmBuffer(self.width, self.height);
                return i;
            }
            return error.BufferBusy;
        }

        fn attachDamageCommit(self: *WaylandWindow, buf: *ShmBuffer) WaylandError!void {
            var out: [96]u8 = undefined;
            var enc = WireEncoder.init(&out);

            const s1 = try enc.begin(self.surface_id, proto.wl_surface_attach);
            try enc.writeU32(buf.buffer_id);
            try enc.writeI32(0);
            try enc.writeI32(0);
            _ = try enc.finish(s1);

            const s2 = try enc.begin(self.surface_id, proto.wl_surface_damage);
            try enc.writeI32(0);
            try enc.writeI32(0);
            try enc.writeI32(@intCast(buf.width));
            try enc.writeI32(@intCast(buf.height));
            _ = try enc.finish(s2);

            const s3 = try enc.begin(self.surface_id, proto.wl_surface_commit);
            _ = try enc.finish(s3);

            try sendBytesWithOptionalFd(self.sock_fd, enc.written(), null);
            buf.busy = true;
            self.needs_render = false;
        }

        /// Copy a BGRA8 / XRGB8888 pixel buffer into an idle Wayland SHM slot and commit to the surface.
        pub fn presentBgra(self: *WaylandWindow, bgra_pixels: []const u8) WaylandError!void {
            const dst = try self.shmPixelsMut();
            const copy_len = @min(dst.len, bgra_pixels.len);
            @memcpy(dst[0..copy_len], bgra_pixels[0..copy_len]);
            try self.commitShm();
        }

        /// Acquire an idle mapped SHM pixel buffer directly so `SoftGpu.copyToBgra(dst)` writes zero-copy
        /// without overwriting any buffer currently held by the compositor.
        pub fn shmPixelsMut(self: *WaylandWindow) WaylandError![]u8 {
            if (self.active_shm_slot) |idx| {
                if (self.shm_slots[idx]) |*buf| {
                    if (!buf.busy and buf.width == self.width and buf.height == self.height) {
                        if (buf.mapping) |m| return m;
                    }
                }
                self.active_shm_slot = null;
            }
            const idx = try self.acquireIdleShmSlot();
            self.active_shm_slot = idx;
            return self.shm_slots[idx].?.mapping orelse return error.MmapFailed;
        }

        /// Commit the acquired idle SHM buffer to the Wayland surface and mark it busy until `wl_buffer.release`.
        pub fn commitShm(self: *WaylandWindow) WaylandError!void {
            const idx = self.active_shm_slot orelse try self.acquireIdleShmSlot();
            const buf = &(self.shm_slots[idx] orelse return error.MmapFailed);
            if (buf.busy) return error.BufferBusy;
            try self.attachDamageCommit(buf);
            self.active_shm_slot = null;
        }

        fn emitEvent(self: *WaylandWindow, ev: InputEvent) void {
            if (self.active_on_dirty_event) |cb| {
                if (self.active_ctx) |ctx| {
                    const dirty = cb(ctx, ev) catch false;
                    if (dirty) self.needs_render = true;
                }
                return;
            }
            self.needs_render = true;
            if (self.active_on_event) |cb| {
                if (self.active_ctx) |ctx| {
                    cb(ctx, ev) catch {};
                }
            }
        }

        fn emitEvdevKey(self: *WaylandWindow, keycode: u32) void {
            const mapped = mapEvdevKeycodeWithCaps(keycode, self.modifiers, self.caps_lock);
            if (mapped.keystroke.key != .unknown) {
                self.emitEvent(.{ .key_down = mapped.keystroke });
            }
            if (mapped.text_byte) |ch| {
                const text_slice = [_]u8{ch};
                self.emitEvent(.{ .text_input = &text_slice });
            }
        }

        fn roundtripSync(self: *WaylandWindow, timeout_ms: i32) WaylandError!void {
            self.sync_done = false;
            var guard: usize = 0;
            while (!self.sync_done and !self.closed and guard < 64) : (guard += 1) {
                const got = try self.pollAndDispatch(timeout_ms);
                if (!got) break;
            }
        }

        /// Event-driven poll + Wayland wire message dispatch (`timeout_ms = -1` blocks at 0% idle CPU).
        pub fn pollAndDispatch(self: *WaylandWindow, timeout_ms: i32) WaylandError!bool {
            var pfd = [_]linux.pollfd{
                .{
                    .fd = self.sock_fd,
                    .events = linux.POLL.IN,
                    .revents = 0,
                },
                .{
                    .fd = self.wake_fd,
                    .events = linux.POLL.IN,
                    .revents = 0,
                },
            };
            const nfds: usize = if (self.wake_fd >= 0) 2 else 1;
            while (true) {
                const prc = linux.poll(&pfd, nfds, timeout_ms);
                const err = linux.errno(prc);
                if (err == .INTR) continue;
                if (err != .SUCCESS) return error.PollFailed;
                if (prc == 0) return false;
                break;
            }

            var woke = false;
            if (nfds == 2 and (pfd[1].revents & linux.POLL.IN) != 0) {
                var val: u64 = 0;
                _ = linux.read(self.wake_fd, std.mem.asBytes(&val), @sizeOf(u64));
                self.needs_render = true;
                woke = true;
            }

            // Check POLL.IN before POLL.HUP so final buffered events are drained before closing.
            if ((pfd[0].revents & linux.POLL.IN) != 0) {
                var tmp: [4096]u8 = undefined;
                const n_opt = try recvBytesAndDrainFds(self.sock_fd, &tmp, true);
                const n = n_opt orelse return woke; // Spurious EAGAIN: do not close window.
                if (n == 0) {
                    self.closed = true;
                    return woke;
                }
                try self.rx_buf.appendSlice(self.allocator, tmp[0..n]);
                try self.processRxBuffer();
                return true;
            }

            if ((pfd[0].revents & (linux.POLL.ERR | linux.POLL.HUP | linux.POLL.NVAL)) != 0) {
                self.closed = true;
                return woke;
            }
            return woke;
        }

        fn processRxBuffer(self: *WaylandWindow) WaylandError!void {
            var dec = WireDecoder.init(self.rx_buf.items);
            while (try dec.peekHeader()) |hdr| {
                const msg_start = dec.pos;
                var msg_dec = WireDecoder.init(self.rx_buf.items[msg_start + 8 .. msg_start + hdr.size]);
                try self.handleMessage(hdr, &msg_dec);
                dec.pos = msg_start + hdr.size;
            }
            if (dec.pos > 0) {
                const rem = self.rx_buf.items.len - dec.pos;
                if (rem > 0) std.mem.copyForwards(u8, self.rx_buf.items[0..rem], self.rx_buf.items[dec.pos..]);
                self.rx_buf.shrinkRetainingCapacity(rem);
            }
        }

        fn handleMessage(self: *WaylandWindow, hdr: MessageHeader, dec: *WireDecoder) WaylandError!void {
            if (hdr.object_id == proto.display_id) {
                if (hdr.opcode == proto.wl_display_ev_error) {
                    _ = try dec.readU32(); // target object
                    _ = try dec.readU32(); // error code
                    _ = try dec.readString(); // message
                    self.closed = true;
                    return error.ProtocolError;
                }
                return;
            }

            if (hdr.object_id == self.sync_cb_id and hdr.opcode == proto.wl_callback_ev_done) {
                self.sync_done = true;
                return;
            }

            if (hdr.object_id == self.registry_id and hdr.opcode == proto.wl_registry_ev_global) {
                const name = try dec.readU32();
                const iface = try dec.readString();
                const version = try dec.readU32();

                if (std.mem.eql(u8, iface, "wl_compositor") and self.compositor_id == 0) {
                    self.compositor_id = self.allocId();
                    try self.sendRegistryBind(name, iface, @min(version, 4), self.compositor_id);
                } else if (std.mem.eql(u8, iface, "wl_shm") and self.shm_id == 0) {
                    self.shm_id = self.allocId();
                    try self.sendRegistryBind(name, iface, @min(version, 1), self.shm_id);
                } else if (std.mem.eql(u8, iface, "xdg_wm_base") and self.xdg_wm_base_id == 0) {
                    self.xdg_wm_base_id = self.allocId();
                    try self.sendRegistryBind(name, iface, @min(version, 2), self.xdg_wm_base_id);
                } else if (std.mem.eql(u8, iface, "wl_seat") and self.seat_id == 0) {
                    self.seat_id = self.allocId();
                    try self.sendRegistryBind(name, iface, @min(version, 5), self.seat_id);
                }
                return;
            }

            if (hdr.object_id == self.xdg_wm_base_id and hdr.opcode == proto.xdg_wm_base_ev_ping) {
                const serial = try dec.readU32();
                try self.sendPong(serial);
                return;
            }

            if (hdr.object_id == self.xdg_toplevel_id) {
                if (hdr.opcode == proto.xdg_toplevel_ev_configure) {
                    const w = try dec.readI32();
                    const h = try dec.readI32();
                    _ = try dec.readArray(); // states
                    if (w > 0 and h > 0) {
                        self.pending_width = std.math.clamp(@as(u32, @intCast(w)), 1, max_surface_dim);
                        self.pending_height = std.math.clamp(@as(u32, @intCast(h)), 1, max_surface_dim);
                    }
                } else if (hdr.opcode == proto.xdg_toplevel_ev_close) {
                    self.closed = true;
                }
                return;
            }

            if (hdr.object_id == self.xdg_surface_id and hdr.opcode == proto.xdg_surface_ev_configure) {
                const serial = try dec.readU32();
                try self.sendAckConfigure(serial);
                self.configured = true;
                if (self.pending_width > 0 and self.pending_height > 0 and
                    (self.pending_width != self.width or self.pending_height != self.height))
                {
                    self.width = self.pending_width;
                    self.height = self.pending_height;
                    // Destroy only idle stale-sized slots; busy slots stay intact until wl_buffer.release.
                    self.active_shm_slot = null;
                    for (&self.shm_slots) |*slot| {
                        if (slot.*) |*buf| {
                            if (!buf.busy and (buf.width != self.width or buf.height != self.height)) {
                                buf.destroy(self.sock_fd);
                                slot.* = null;
                            }
                        }
                    }
                    self.emitEvent(.{ .resize = .{
                        .size = .{
                            .width = @floatFromInt(self.width),
                            .height = @floatFromInt(self.height),
                        },
                        .scale_factor = 1.0,
                    } });
                }
                self.needs_render = true;
                return;
            }

            if (hdr.opcode == proto.wl_buffer_ev_release) {
                for (&self.shm_slots) |*slot| {
                    if (slot.*) |*buf| {
                        if (buf.buffer_id != 0 and hdr.object_id == buf.buffer_id) {
                            buf.busy = false;
                            if (buf.width != self.width or buf.height != self.height) {
                                buf.destroy(self.sock_fd);
                                slot.* = null;
                            }
                            return;
                        }
                    }
                }
            }

            if (hdr.object_id == self.seat_id and hdr.opcode == proto.wl_seat_ev_capabilities) {
                const caps = try dec.readU32();
                self.seat_caps = caps;
                if ((caps & proto.wl_seat_cap_pointer) != 0 and self.pointer_id == 0) {
                    self.pointer_id = self.allocId();
                    try self.sendGetPointer(self.pointer_id);
                }
                if ((caps & proto.wl_seat_cap_keyboard) != 0 and self.keyboard_id == 0) {
                    self.keyboard_id = self.allocId();
                    try self.sendGetKeyboard(self.keyboard_id);
                }
                return;
            }

            if (self.pointer_id != 0 and hdr.object_id == self.pointer_id) {
                switch (hdr.opcode) {
                    proto.wl_pointer_ev_enter => {
                        _ = try dec.readU32(); // serial
                        _ = try dec.readU32(); // surface
                        const sx = fixedToFloat(try dec.readI32());
                        const sy = fixedToFloat(try dec.readI32());
                        self.pointer_pos = .{ .x = sx, .y = sy };
                        self.emitEvent(.{ .mouse_move = .{ .pos = self.pointer_pos, .modifiers = self.modifiers } });
                    },
                    proto.wl_pointer_ev_leave => {
                        _ = try dec.readU32(); // serial
                        _ = try dec.readU32(); // surface
                        self.pointer_pos = .{ .x = -1.0, .y = -1.0 };
                        self.emitEvent(.{ .mouse_move = .{ .pos = self.pointer_pos, .modifiers = self.modifiers } });
                    },
                    proto.wl_pointer_ev_motion => {
                        _ = try dec.readU32(); // time
                        const sx = fixedToFloat(try dec.readI32());
                        const sy = fixedToFloat(try dec.readI32());
                        self.pointer_pos = .{ .x = sx, .y = sy };
                        self.emitEvent(.{ .mouse_move = .{ .pos = self.pointer_pos, .modifiers = self.modifiers } });
                    },
                    proto.wl_pointer_ev_button => {
                        _ = try dec.readU32(); // serial
                        _ = try dec.readU32(); // time
                        const btn_code = try dec.readU32();
                        const state = try dec.readU32();
                        const btn: MouseButton = switch (btn_code) {
                            proto.btn_left => .left,
                            proto.btn_right => .right,
                            proto.btn_middle => .middle,
                            else => return,
                        };
                        if (state == 1) {
                            self.emitEvent(.{ .mouse_down = .{
                                .pos = self.pointer_pos,
                                .button = btn,
                                .click_count = 1,
                                .modifiers = self.modifiers,
                            } });
                        } else {
                            self.emitEvent(.{ .mouse_up = .{
                                .pos = self.pointer_pos,
                                .button = btn,
                                .modifiers = self.modifiers,
                            } });
                        }
                    },
                    proto.wl_pointer_ev_axis => {
                        _ = try dec.readU32(); // time
                        const axis = try dec.readU32();
                        const val = fixedToFloat(try dec.readI32());
                        if (axis == 0) {
                            self.emitEvent(.{ .scroll_wheel = .{
                                .pos = self.pointer_pos,
                                .delta_x = 0,
                                .delta_y = val * 3.0,
                                .modifiers = self.modifiers,
                            } });
                        } else {
                            self.emitEvent(.{ .scroll_wheel = .{
                                .pos = self.pointer_pos,
                                .delta_x = val * 3.0,
                                .delta_y = 0,
                                .modifiers = self.modifiers,
                            } });
                        }
                    },
                    else => {},
                }
                return;
            }

            if (self.keyboard_id != 0 and hdr.object_id == self.keyboard_id) {
                switch (hdr.opcode) {
                    proto.wl_keyboard_ev_enter => {
                        self.emitEvent(.{ .focus_changed = true });
                    },
                    proto.wl_keyboard_ev_leave => {
                        self.modifiers = KeyModifiers.none;
                        self.caps_lock = false;
                        self.repeat_keycode = null;
                        self.emitEvent(.{ .focus_changed = false });
                    },
                    proto.wl_keyboard_ev_modifiers => {
                        _ = try dec.readU32(); // serial
                        const depressed = try dec.readU32();
                        const latched = try dec.readU32();
                        const locked = try dec.readU32();
                        _ = try dec.readU32(); // group
                        const effective = depressed | latched;
                        // Standard XKB mod bits: Shift=1<<0, Lock=1<<1, Control=1<<2, Mod1/Alt=1<<3, Mod4/Super=1<<6
                        self.modifiers.shift = (effective & (1 << 0)) != 0;
                        self.caps_lock = (locked & (1 << 1)) != 0;
                        self.modifiers.ctrl = (effective & (1 << 2)) != 0;
                        self.modifiers.alt = (effective & (1 << 3)) != 0;
                        self.modifiers.meta = (effective & (1 << 6)) != 0;
                    },
                    proto.wl_keyboard_ev_repeat_info => {
                        self.repeat_rate = try dec.readI32();
                        self.repeat_delay_ms = try dec.readI32();
                        if (self.repeat_rate <= 0) self.repeat_keycode = null;
                    },
                    proto.wl_keyboard_ev_key => {
                        _ = try dec.readU32(); // serial
                        _ = try dec.readU32(); // time
                        const keycode = try dec.readU32();
                        const state = try dec.readU32();
                        const pressed = (state == 1);

                        // Also track direct modifier scancodes in case compositor sends key before modifiers event.
                        const is_modifier_key = switch (keycode) {
                            42, 54 => blk: {
                                self.modifiers.shift = pressed;
                                break :blk true;
                            },
                            29, 97 => blk: {
                                self.modifiers.ctrl = pressed;
                                break :blk true;
                            },
                            56, 100 => blk: {
                                self.modifiers.alt = pressed;
                                break :blk true;
                            },
                            125, 126 => blk: {
                                self.modifiers.meta = pressed;
                                break :blk true;
                            },
                            else => false,
                        };

                        if (pressed) {
                            self.emitEvdevKey(keycode);
                            if (!is_modifier_key and self.repeat_rate > 0 and self.repeat_delay_ms >= 0) {
                                self.repeat_keycode = keycode;
                                self.repeat_next_ms = monotonicNowMs() + @as(i64, self.repeat_delay_ms);
                            }
                        } else if (self.repeat_keycode == keycode) {
                            self.repeat_keycode = null;
                        }
                    },
                    else => {},
                }
                return;
            }
        }

        /// Event-driven main loop: sleeps indefinitely in `poll()` when idle (0% idle CPU).
        /// Backwards-compatible `EventHandler` marks dirty on every input event; prefer
        /// `runEventLoopIfDirty` to avoid unnecessary full-frame redraws on pure mouse-move.
        pub fn runEventLoop(
            self: *WaylandWindow,
            ctx: *anyopaque,
            on_event: EventHandler,
            on_render: RenderHandler,
        ) WaylandError!void {
            self.active_ctx = ctx;
            self.active_on_event = on_event;
            self.active_on_dirty_event = null;
            defer {
                self.active_ctx = null;
                self.active_on_event = null;
            }
            return self.runEventLoopInternal(ctx, on_render);
        }

        /// Dirty-aware event-driven main loop: only triggers `on_render` when `on_event` returns `true`
        /// (or after configure/resize), skipping full-frame redraws on no-op mouse motion while keeping
        /// 0% idle CPU when no events or key repeats are pending.
        pub fn runEventLoopIfDirty(
            self: *WaylandWindow,
            ctx: *anyopaque,
            on_event: DirtyEventHandler,
            on_render: RenderHandler,
        ) WaylandError!void {
            self.active_ctx = ctx;
            self.active_on_event = null;
            self.active_on_dirty_event = on_event;
            defer {
                self.active_ctx = null;
                self.active_on_dirty_event = null;
            }
            return self.runEventLoopInternal(ctx, on_render);
        }

        fn runEventLoopInternal(self: *WaylandWindow, ctx: *anyopaque, on_render: RenderHandler) WaylandError!void {
            while (!self.closed) {
                if (self.needs_render and self.configured and self.hasIdleBuffer()) {
                    on_render(ctx, self) catch |err| {
                        if (err == error.BufferBusy) {
                            self.needs_render = true;
                        } else {
                            return error.ProtocolError;
                        }
                    };
                }

                var poll_timeout_ms: i32 = -1;
                if (self.repeat_keycode) |kc| {
                    if (self.repeat_rate > 0) {
                        const now = monotonicNowMs();
                        const interval_ms: i64 = @max(@as(i64, 1), @divTrunc(@as(i64, 1000), @as(i64, self.repeat_rate)));
                        if (now >= self.repeat_next_ms) {
                            self.repeat_next_ms = now + interval_ms;
                            self.emitEvdevKey(kc);
                            continue;
                        }
                        const rem = self.repeat_next_ms - now;
                        poll_timeout_ms = @intCast(@min(rem, @as(i64, std.math.maxInt(i32))));
                    }
                }

                // Block until the Wayland compositor sends an event or the key-repeat deadline fires.
                const got_msg = try self.pollAndDispatch(poll_timeout_ms);
                if (!got_msg) {
                    if (self.repeat_keycode) |kc| {
                        if (self.repeat_rate > 0) {
                            const now = monotonicNowMs();
                            if (now >= self.repeat_next_ms) {
                                const interval_ms: i64 = @max(@as(i64, 1), @divTrunc(@as(i64, 1000), @as(i64, self.repeat_rate)));
                                self.repeat_next_ms = now + interval_ms;
                                self.emitEvdevKey(kc);
                            }
                        }
                    }
                }
            }
        }
    };
} else struct {};

test "wayland wire encoder and decoder roundtrip" {
    var buf: [256]u8 = undefined;
    var enc = WireEncoder.init(&buf);

    // Encode wl_registry.bind(name=7, interface="wl_compositor", version=4, id=10)
    const s1 = try enc.begin(2, proto.wl_registry_bind);
    try enc.writeU32(7);
    try enc.writeString("wl_compositor");
    try enc.writeU32(4);
    try enc.writeU32(10);
    const m1 = try enc.finish(s1);
    try std.testing.expectEqual(@as(usize, 0), m1.len % 4);

    // Encode xdg_toplevel.configure-like payload with array
    const s2 = try enc.begin(11, proto.xdg_toplevel_ev_configure);
    try enc.writeI32(1280);
    try enc.writeI32(800);
    try enc.writeArray(&[_]u8{ 1, 0, 0, 0, 4, 0, 0, 0 });
    _ = try enc.finish(s2);

    var dec = WireDecoder.init(enc.written());

    const h1 = try dec.readHeader();
    try std.testing.expectEqual(@as(u32, 2), h1.object_id);
    try std.testing.expectEqual(proto.wl_registry_bind, h1.opcode);
    try std.testing.expectEqual(@as(u32, 7), try dec.readU32());
    try std.testing.expectEqualStrings("wl_compositor", try dec.readString());
    try std.testing.expectEqual(@as(u32, 4), try dec.readU32());
    try std.testing.expectEqual(@as(u32, 10), try dec.readU32());

    const h2 = try dec.readHeader();
    try std.testing.expectEqual(@as(u32, 11), h2.object_id);
    try std.testing.expectEqual(proto.xdg_toplevel_ev_configure, h2.opcode);
    try std.testing.expectEqual(@as(i32, 1280), try dec.readI32());
    try std.testing.expectEqual(@as(i32, 800), try dec.readI32());
    const arr = try dec.readArray();
    try std.testing.expectEqual(@as(usize, 8), arr.len);
    try std.testing.expectEqual(@as(usize, 0), dec.remaining());
}

test "wayland wire decoder rejects malformed headers and truncated strings" {
    // Size < 8
    const bad_hdr = [_]u8{ 1, 0, 0, 0, 0, 0, 4, 0 };
    var dec1 = WireDecoder.init(&bad_hdr);
    try std.testing.expectError(error.MalformedHeader, dec1.peekHeader());

    // Unaligned size (10)
    const unaligned_hdr = [_]u8{ 1, 0, 0, 0, 0, 0, 10, 0, 0, 0 };
    var dec2 = WireDecoder.init(&unaligned_hdr);
    try std.testing.expectError(error.MalformedHeader, dec2.peekHeader());

    // Missing NUL terminator on string
    const bad_str = [_]u8{ 3, 0, 0, 0, 'a', 'b', 'c', 0 };
    var dec3 = WireDecoder.init(&bad_str);
    try std.testing.expectError(error.StringNotNulTerminated, dec3.readString());
}

test "wayland socket path resolution and evdev key mapping" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings(
        "/run/user/1002/wayland-0",
        try resolveSocketPath(&buf, "/run/user/1002/", "wayland-0"),
    );
    try std.testing.expectEqualStrings(
        "/tmp/custom-wl",
        try resolveSocketPath(&buf, "/run/user/1002", "/tmp/custom-wl"),
    );
    try std.testing.expectError(error.InvalidSocketPath, resolveSocketPath(&buf, null, "wayland-0"));

    // Fixed-point 24.8 conversion
    try std.testing.expectApproxEqAbs(@as(f32, 123.5), fixedToFloat(floatToFixed(123.5)), 0.01);

    // Ctrl+K shortcut emits keystroke but no text_input byte
    const ctrl_k = mapEvdevKeycode(37, .{ .ctrl = true });
    try std.testing.expectEqual(Key.char, ctrl_k.keystroke.key);
    try std.testing.expectEqual(@as(u21, 'k'), ctrl_k.keystroke.codepoint);
    try std.testing.expect(ctrl_k.keystroke.modifiers.ctrl);
    try std.testing.expectEqual(@as(?u8, null), ctrl_k.text_byte);

    // Shift+A emits uppercase text byte
    const shift_a = mapEvdevKeycode(30, .{ .shift = true });
    try std.testing.expectEqual(@as(?u8, 'A'), shift_a.text_byte);

    // Escape & Enter
    try std.testing.expectEqual(Key.escape, mapEvdevKeycode(1, KeyModifiers.none).keystroke.key);
    try std.testing.expectEqual(Key.enter, mapEvdevKeycode(28, KeyModifiers.none).keystroke.key);
}

test "wayland live availability probe is safe and non-blocking" {
    const avail = probeWaylandAvailable();
    if (builtin.os.tag == .linux and avail) {
        const info = probeLiveHandshake(std.testing.allocator, 250);
        try std.testing.expect(info.connected);
        try std.testing.expect(info.has_compositor);
        try std.testing.expect(info.has_shm);
    }
}

test "wayland mock compositor socketpair: SCM_RIGHTS, ping/pong, pointer, keyboard, SHM present" {
    if (builtin.os.tag != .linux) return;
    const linux = std.os.linux;

    var sv: [2]linux.fd_t = .{ -1, -1 };
    const sp_rc = linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(sp_rc));
    const client_fd = sv[0];
    const server_fd = sv[1];
    defer _ = linux.close(server_fd);

    var win: WaylandWindow = .{
        .allocator = std.testing.allocator,
        .sock_fd = client_fd,
        .width = 4,
        .height = 4,
        .compositor_id = 2,
        .shm_id = 3,
        .xdg_wm_base_id = 4,
        .seat_id = 5,
        .surface_id = 6,
        .xdg_surface_id = 7,
        .xdg_toplevel_id = 8,
        .pointer_id = 9,
        .keyboard_id = 10,
        .next_id = 11,
    };
    defer win.deinit();

    // 1. Test presentBgra -> allocates memfd, passes fd via SCM_RIGHTS, writes pixels, sends attach+damage+commit
    var pixels: [4 * 4 * 4]u8 = undefined;
    @memset(&pixels, 0xAB);
    try win.presentBgra(&pixels);

    // Server reads the create_pool + SCM_RIGHTS fd + create_buffer + attach/damage/commit bytes
    var srv_buf: [512]u8 = undefined;
    var iov = [_]std.posix.iovec{.{ .base = &srv_buf, .len = srv_buf.len }};
    var ctrl: [128]u8 align(@alignOf(linux.cmsghdr)) = undefined;
    var msg: linux.msghdr = .{
        .name = null,
        .namelen = 0,
        .iov = &iov,
        .iovlen = 1,
        .control = &ctrl[0],
        .controllen = ctrl.len,
        .flags = 0,
    };
    const rrc = linux.recvmsg(server_fd, &msg, linux.MSG.CMSG_CLOEXEC | linux.MSG.DONTWAIT);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(rrc));
    try std.testing.expect(rrc > 0);

    // Verify server received the shared memfd via SCM_RIGHTS and can read 0xAB from it!
    var received_fd: linux.fd_t = -1;
    if (msg.controllen >= @sizeOf(linux.cmsghdr)) {
        const hdr: *const linux.cmsghdr = @ptrCast(@alignCast(&ctrl[0]));
        if (hdr.level == linux.SOL.SOCKET and hdr.type == linux.SCM.RIGHTS) {
            const data_off = (@sizeOf(linux.cmsghdr) + @as(usize, linux.cmsg_align) - 1) & ~(@as(usize, linux.cmsg_align) - 1);
            const fd_ptr: *const linux.fd_t = @ptrCast(@alignCast(&ctrl[data_off]));
            received_fd = fd_ptr.*;
        }
    }
    try std.testing.expect(received_fd >= 0);
    defer _ = linux.close(received_fd);

    var shm_sample: [4]u8 = undefined;
    const rd = linux.read(received_fd, &shm_sample, shm_sample.len);
    try std.testing.expectEqual(@as(usize, 4), rd);
    try std.testing.expectEqual([4]u8{ 0xAB, 0xAB, 0xAB, 0xAB }, shm_sample);

    // Drain any remaining client messages on server_fd
    while (true) {
        const drain = linux.recvmsg(server_fd, &msg, linux.MSG.CMSG_CLOEXEC | linux.MSG.DONTWAIT);
        if (linux.errno(drain) != .SUCCESS or drain == 0) break;
    }

    // 2. Server sends xdg_wm_base.ping(42) + wl_pointer.motion + wl_keyboard.key(Ctrl+K)
    var s_out: [256]u8 = undefined;
    var enc = WireEncoder.init(&s_out);

    const p1 = try enc.begin(4, proto.xdg_wm_base_ev_ping);
    try enc.writeU32(42);
    _ = try enc.finish(p1);

    const p2 = try enc.begin(9, proto.wl_pointer_ev_motion);
    try enc.writeU32(100);
    try enc.writeI32(floatToFixed(320.5));
    try enc.writeI32(floatToFixed(240.25));
    _ = try enc.finish(p2);

    const p3 = try enc.begin(10, proto.wl_keyboard_ev_modifiers);
    try enc.writeU32(1);
    try enc.writeU32(1 << 2); // Control depressed
    try enc.writeU32(0);
    try enc.writeU32(0);
    try enc.writeU32(0);
    _ = try enc.finish(p3);

    const p4 = try enc.begin(10, proto.wl_keyboard_ev_key);
    try enc.writeU32(2);
    try enc.writeU32(101);
    try enc.writeU32(37); // KEY_K
    try enc.writeU32(1); // pressed
    _ = try enc.finish(p4);

    const wrc = linux.write(server_fd, enc.written().ptr, enc.written().len);
    try std.testing.expectEqual(enc.written().len, wrc);

    const Capture = struct {
        saw_motion: bool = false,
        saw_ctrl_k: bool = false,
        fn onEvent(ctx_ptr: *anyopaque, ev: InputEvent) !void {
            const c: *@This() = @ptrCast(@alignCast(ctx_ptr));
            switch (ev) {
                .mouse_move => |m| {
                    if (@abs(m.pos.x - 320.5) < 0.05 and @abs(m.pos.y - 240.25) < 0.05) {
                        c.saw_motion = true;
                    }
                },
                .key_down => |ks| {
                    if (ks.key == .char and ks.codepoint == 'k' and ks.modifiers.ctrl) {
                        c.saw_ctrl_k = true;
                    }
                },
                else => {},
            }
        }
    };
    var cap: Capture = .{};
    win.active_ctx = &cap;
    win.active_on_event = Capture.onEvent;
    defer {
        win.active_ctx = null;
        win.active_on_event = null;
    }

    const got = try win.pollAndDispatch(100);
    try std.testing.expect(got);
    try std.testing.expect(cap.saw_motion);
    try std.testing.expect(cap.saw_ctrl_k);

    // Verify client replied with xdg_wm_base.pong(42)
    var pong_buf: [64]u8 = undefined;
    const pong_n = linux.read(server_fd, &pong_buf, pong_buf.len);
    try std.testing.expectEqual(@as(usize, 12), pong_n);
    var pdec = WireDecoder.init(pong_buf[0..pong_n]);
    const phdr = try pdec.readHeader();
    try std.testing.expectEqual(@as(u32, 4), phdr.object_id);
    try std.testing.expectEqual(proto.xdg_wm_base_pong, phdr.opcode);
    try std.testing.expectEqual(@as(u32, 42), try pdec.readU32());
}

test "wayland hardening: framed message isolation, hostile configure clamping, POLLIN+POLLHUP drain, EAGAIN" {
    if (builtin.os.tag != .linux) return;
    const linux = std.os.linux;

    var sv: [2]linux.fd_t = .{ -1, -1 };
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv)));
    const client_fd = sv[0];
    var server_fd = sv[1];
    defer if (server_fd >= 0) {
        _ = linux.close(server_fd);
    };

    var win: WaylandWindow = .{
        .allocator = std.testing.allocator,
        .sock_fd = client_fd,
        .width = 100,
        .height = 100,
        .xdg_wm_base_id = 4,
        .xdg_toplevel_id = 8,
    };
    defer win.deinit();

    // 1. EAGAIN on empty socket must NOT close the window.
    var dummy: [16]u8 = undefined;
    const eagain_res = try linux_impl.recvBytesAndDrainFds(client_fd, &dummy, true);
    try std.testing.expectEqual(@as(?usize, null), eagain_res);
    try std.testing.expect(!win.closed);

    // 2. Truncated event payload (size=8 ping missing 4-byte serial) followed by another message
    //    must fail with TruncatedMessage instead of bleeding into message #2.
    var bad_stream: [24]u8 = undefined;
    var enc = WireEncoder.init(&bad_stream);
    const s1 = try enc.begin(4, proto.xdg_wm_base_ev_ping);
    _ = try enc.finish(s1); // 8 bytes (no serial!)
    const s2 = try enc.begin(8, proto.xdg_toplevel_ev_close);
    _ = try enc.finish(s2);
    try win.rx_buf.appendSlice(std.testing.allocator, enc.written());
    try std.testing.expectError(error.TruncatedMessage, win.processRxBuffer());
    win.rx_buf.clearRetainingCapacity();

    // 3. Hostile configure dimensions (i32 max x i32 max) clamp safely to max_surface_dim.
    var cfg_buf: [64]u8 = undefined;
    var enc2 = WireEncoder.init(&cfg_buf);
    const s3 = try enc2.begin(8, proto.xdg_toplevel_ev_configure);
    try enc2.writeI32(std.math.maxInt(i32));
    try enc2.writeI32(std.math.maxInt(i32));
    try enc2.writeArray(&.{});
    _ = try enc2.finish(s3);
    try win.rx_buf.appendSlice(std.testing.allocator, enc2.written());
    try win.processRxBuffer();
    try std.testing.expectEqual(linux_impl.max_surface_dim, win.pending_width);
    try std.testing.expectEqual(linux_impl.max_surface_dim, win.pending_height);

    // 4. Write final close event and immediately close peer -> POLL.IN must drain event before HUP!
    var close_buf: [16]u8 = undefined;
    var enc3 = WireEncoder.init(&close_buf);
    const s4 = try enc3.begin(8, proto.xdg_toplevel_ev_close);
    _ = try enc3.finish(s4);
    try std.testing.expectEqual(enc3.written().len, linux.write(server_fd, enc3.written().ptr, enc3.written().len));
    _ = linux.close(server_fd);
    server_fd = -1;

    try std.testing.expect(!win.closed);
    const drained = try win.pollAndDispatch(100);
    try std.testing.expect(drained);
    try std.testing.expect(win.closed);
}

test "wayland double-buffered SHM tracks busy/release and render-if-dirty skips no-op mouse moves" {
    if (builtin.os.tag != .linux) return;
    const linux = std.os.linux;

    var sv: [2]linux.fd_t = .{ -1, -1 };
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv)));
    const client_fd = sv[0];
    const server_fd = sv[1];
    defer _ = linux.close(server_fd);

    var win: WaylandWindow = .{
        .allocator = std.testing.allocator,
        .sock_fd = client_fd,
        .width = 4,
        .height = 4,
        .compositor_id = 2,
        .shm_id = 3,
        .xdg_wm_base_id = 4,
        .seat_id = 5,
        .surface_id = 6,
        .xdg_surface_id = 7,
        .xdg_toplevel_id = 8,
        .pointer_id = 9,
        .keyboard_id = 10,
        .next_id = 11,
        .configured = true,
    };
    defer win.deinit();

    // Frame 1: acquires slot 0, writes 0x11, commits -> slot 0 becomes busy, slot 1 is still free.
    const dst0 = try win.shmPixelsMut();
    @memset(dst0, 0x11);
    try win.commitShm();
    try std.testing.expect(win.shm_slots[0] != null);
    try std.testing.expect(win.shm_slots[0].?.busy);
    try std.testing.expect(win.shm_slots[1] == null);
    try std.testing.expect(win.hasIdleBuffer());
    const buf0_id = win.shm_slots[0].?.buffer_id;

    // Frame 2 while slot 0 is still busy: acquires slot 1 with a distinct mapping & buffer_id; slot 0 bytes stay intact!
    const dst1 = try win.shmPixelsMut();
    try std.testing.expect(dst1.ptr != dst0.ptr);
    @memset(dst1, 0x22);
    try win.commitShm();
    try std.testing.expect(win.shm_slots[1] != null);
    try std.testing.expect(win.shm_slots[1].?.busy);
    try std.testing.expect(win.shm_slots[1].?.buffer_id != buf0_id);
    try std.testing.expectEqual(@as(u8, 0x11), win.shm_slots[0].?.mapping.?[0]);
    try std.testing.expectEqual(@as(u8, 0x22), win.shm_slots[1].?.mapping.?[0]);
    try std.testing.expect(!win.hasIdleBuffer());

    // Frame 3 while BOTH slots are busy: must fail with error.BufferBusy rather than overwriting either slot!
    try std.testing.expectError(error.BufferBusy, win.shmPixelsMut());

    // Drain server socket (including passed memfds) so socket buffers don't fill.
    var drain_buf: [512]u8 = undefined;
    while (try linux_impl.recvBytesAndDrainFds(server_fd, &drain_buf, true)) |n| {
        if (n == 0) break;
    }

    // Compositor releases slot 0 -> hasIdleBuffer becomes true and next draw reuses slot 0!
    var rel_buf: [32]u8 = undefined;
    var enc = WireEncoder.init(&rel_buf);
    const s_rel = try enc.begin(buf0_id, proto.wl_buffer_ev_release);
    _ = try enc.finish(s_rel);
    try std.testing.expectEqual(enc.written().len, linux.write(server_fd, enc.written().ptr, enc.written().len));
    _ = try win.pollAndDispatch(100);
    try std.testing.expect(!win.shm_slots[0].?.busy);
    try std.testing.expect(win.shm_slots[1].?.busy);
    try std.testing.expect(win.hasIdleBuffer());

    const dst0_reused = try win.shmPixelsMut();
    try std.testing.expectEqual(dst0.ptr, dst0_reused.ptr);
    @memset(dst0_reused, 0x33);
    try win.commitShm();
    try std.testing.expectEqual(@as(u8, 0x22), win.shm_slots[1].?.mapping.?[0]);

    // Test dirty-aware dispatch: pure mouse motion returning false must NOT set needs_render!
    const DirtyCap = struct {
        motion_count: usize = 0,
        button_count: usize = 0,
        saw_leave: bool = false,
        saw_caps_a: bool = false,
        fn onDirtyEvent(ctx_ptr: *anyopaque, ev: InputEvent) anyerror!bool {
            const c: *@This() = @ptrCast(@alignCast(ctx_ptr));
            switch (ev) {
                .mouse_move => |m| {
                    c.motion_count += 1;
                    if (m.pos.x < 0.0 and m.pos.y < 0.0) {
                        c.saw_leave = true;
                        return true;
                    }
                    return false; // pure hoverless mouse-move -> skip repaint!
                },
                .mouse_down => {
                    c.button_count += 1;
                    return true;
                },
                .text_input => |txt| {
                    if (std.mem.eql(u8, txt, "A")) c.saw_caps_a = true;
                    return true;
                },
                else => return false,
            }
        }
    };
    var cap: DirtyCap = .{};
    win.active_ctx = &cap;
    win.active_on_dirty_event = DirtyCap.onDirtyEvent;
    defer {
        win.active_ctx = null;
        win.active_on_dirty_event = null;
    }

    // 1. Send mouse motion + unknown BTN_SIDE (0x113) -> needs_render must remain false and button ignored!
    win.needs_render = false;
    var ev_buf: [256]u8 = undefined;
    var enc2 = WireEncoder.init(&ev_buf);
    const m1 = try enc2.begin(9, proto.wl_pointer_ev_motion);
    try enc2.writeU32(1);
    try enc2.writeI32(floatToFixed(50.0));
    try enc2.writeI32(floatToFixed(60.0));
    _ = try enc2.finish(m1);

    const m2 = try enc2.begin(9, proto.wl_pointer_ev_button);
    try enc2.writeU32(2);
    try enc2.writeU32(2);
    try enc2.writeU32(0x113); // BTN_SIDE (unknown, must be ignored!)
    try enc2.writeU32(1);
    _ = try enc2.finish(m2);

    try std.testing.expectEqual(enc2.written().len, linux.write(server_fd, enc2.written().ptr, enc2.written().len));
    _ = try win.pollAndDispatch(100);
    try std.testing.expectEqual(@as(usize, 1), cap.motion_count);
    try std.testing.expectEqual(@as(usize, 0), cap.button_count);
    try std.testing.expect(!win.needs_render);

    // 2. Send wl_pointer.leave + wl_keyboard.repeat_info + CapsLock + KEY_A -> marks dirty & emits 'A'!
    var ev_buf2: [256]u8 = undefined;
    var enc3 = WireEncoder.init(&ev_buf2);
    const l1 = try enc3.begin(9, proto.wl_pointer_ev_leave);
    try enc3.writeU32(3);
    try enc3.writeU32(6);
    _ = try enc3.finish(l1);

    const r1 = try enc3.begin(10, proto.wl_keyboard_ev_repeat_info);
    try enc3.writeI32(30);
    try enc3.writeI32(250);
    _ = try enc3.finish(r1);

    const mod1 = try enc3.begin(10, proto.wl_keyboard_ev_modifiers);
    try enc3.writeU32(4);
    try enc3.writeU32(0); // depressed
    try enc3.writeU32(0); // latched
    try enc3.writeU32(1 << 1); // locked = CapsLock
    try enc3.writeU32(0);
    _ = try enc3.finish(mod1);

    const k1 = try enc3.begin(10, proto.wl_keyboard_ev_key);
    try enc3.writeU32(5);
    try enc3.writeU32(10);
    try enc3.writeU32(30); // KEY_A
    try enc3.writeU32(1); // pressed
    _ = try enc3.finish(k1);

    try std.testing.expectEqual(enc3.written().len, linux.write(server_fd, enc3.written().ptr, enc3.written().len));
    _ = try win.pollAndDispatch(100);
    try std.testing.expect(cap.saw_leave);
    try std.testing.expect(cap.saw_caps_a);
    try std.testing.expectEqual(@as(i32, 30), win.repeat_rate);
    try std.testing.expectEqual(@as(i32, 250), win.repeat_delay_ms);
    try std.testing.expectEqual(@as(?u32, 30), win.repeat_keycode);
    try std.testing.expect(win.needs_render);
}
