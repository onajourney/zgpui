const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const scene_mod = @import("scene.zig");
const gpu_mod = @import("gpu.zig");
const shaders = @import("shaders.zig");

/// Optional callback queried by `WM_NCHITTEST` for interior points (logical coordinates).
/// Return `.caption` to enable native Win32 drag, double-click maximize, and Windows 11 Snap;
/// `.client` (and control button hits) keeps hover/click handling inside zgpui.
pub const ChromeHitTestCallback = *const fn (userdata: *anyopaque, logical_pos: types.Point) types.ChromeHit;

pub const WindowConfig = struct {
    title: []const u8 = "zgpui",
    width: u32 = 1280,
    height: u32 = 800,
    dark_titlebar: bool = true,
    /// When true, removes the redundant Win32 caption bar via WM_NCCALCSIZE so the app's
    /// unified top bar serves as the titlebar while keeping Windows 11 rounded corners & Snap.
    custom_titlebar: bool = true,
    /// Dynamic chrome hit-test callback for `WM_NCHITTEST` interior points (logical coordinates).
    /// When null, all interior points default to `.client` (`HTCLIENT`).
    chrome_hit_test: ?ChromeHitTestCallback = null,
    /// Optional shutdown hook invoked right after the Win32 message loop exits and while
    /// the window's `WindowHandle` state is still alive on stack (join background threads here).
    on_shutdown: ?*const fn (userdata: *anyopaque) void = null,
};

/// Callback invoked by the Win32 `GetMessageW` loop on input/resize/paint events.
/// - `win_handle` is instance-bound to this HWND (multi-window safe, zero process globals).
/// - When `event` is non-null: dispatch the input event to the zgpui `Window`.
/// - When `event` is null (`WM_PAINT`): paint and present a frame into `backend_gpu`.
/// Return `true` if another immediate redraw is needed (triggers `InvalidateRect`),
/// or `false` to sleep in `GetMessageW` at **0% idle CPU**.
pub const FrameCallback = *const fn (
    userdata: *anyopaque,
    backend_gpu: gpu_mod.Gpu,
    win_handle: types.WindowHandle,
    event: ?types.InputEvent,
) anyerror!bool;

pub const is_supported: bool = (builtin.os.tag == .windows);

pub const D3D11Gpu = if (is_supported) Win32Impl.Backend else StubImpl.Backend;

pub fn run(
    allocator: std.mem.Allocator,
    config: WindowConfig,
    userdata: *anyopaque,
    callback: FrameCallback,
) !void {
    if (comptime is_supported) {
        return Win32Impl.run(allocator, config, userdata, callback);
    } else {
        return error.UnsupportedPlatform;
    }
}

pub fn getClipboardText(allocator: std.mem.Allocator) !?[]u8 {
    if (comptime is_supported) {
        return Win32Impl.getClipboardText(allocator);
    } else {
        return error.UnsupportedPlatform;
    }
}

pub fn setClipboardText(text: []const u8) !void {
    if (comptime is_supported) {
        return Win32Impl.setClipboardText(text);
    } else {
        return error.UnsupportedPlatform;
    }
}

const WIN32_HTCLIENT: isize = 1;
const WIN32_HTCAPTION: isize = 2;

/// Maps platform-agnostic `ChromeHit` classifications to Win32 `WM_NCHITTEST` results.
/// `.caption` yields `HTCAPTION` (native drag, double-click maximize, Windows 11 Snap), while
/// `.client`/`.minimize`/`.maximize`/`.close` yield `HTCLIENT` so zgpui renders hover/click states.
fn mapChromeHit(hit: types.ChromeHit) isize {
    return switch (hit) {
        .caption => WIN32_HTCAPTION,
        .client, .minimize, .maximize, .close => WIN32_HTCLIENT,
    };
}

/// Lossy UTF-16LE -> valid UTF-8 decoder replacing unpaired surrogates with U+FFFD.
fn utf16LeLossyToUtf8Alloc(allocator: std.mem.Allocator, wide: []const u16) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, wide.len);
    var i: usize = 0;
    while (i < wide.len) {
        const unit = wide[i];
        i += 1;
        var cp: u21 = unit;
        if (unit >= 0xD800 and unit <= 0xDBFF) {
            if (i < wide.len and wide[i] >= 0xDC00 and wide[i] <= 0xDFFF) {
                const hi: u21 = unit - 0xD800;
                const lo: u21 = wide[i] - 0xDC00;
                cp = 0x10000 + ((hi << 10) | lo);
                i += 1;
            } else {
                cp = 0xFFFD;
            }
        } else if (unit >= 0xDC00 and unit <= 0xDFFF) {
            cp = 0xFFFD;
        }
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &buf) catch continue;
        try out.appendSlice(allocator, buf[0..n]);
    }
    return out.toOwnedSlice(allocator);
}

// ============================================================================
// Non-Windows compile-clean stub (zero Win32 symbol references on Linux/macOS)
// ============================================================================

const StubImpl = struct {
    pub const Backend = struct {
        pub fn deinit(_: *Backend) void {}
        pub fn gpu(self: *Backend) gpu_mod.Gpu {
            return .{
                .ptr = self,
                .vtable = &.{
                    .resize = errResize,
                    .uploadAtlas = errUpload,
                    .drawScene = errDraw,
                    .present = errPresent,
                    .stats = zeroStats,
                },
            };
        }
        fn errResize(_: *anyopaque, _: u32, _: u32, _: f32) anyerror!void {
            return error.UnsupportedPlatform;
        }
        fn errUpload(_: *anyopaque, _: gpu_mod.AtlasUpload) anyerror!void {
            return error.UnsupportedPlatform;
        }
        fn errDraw(_: *anyopaque, _: *const scene_mod.Scene) anyerror!void {
            return error.UnsupportedPlatform;
        }
        fn errPresent(_: *anyopaque) anyerror!void {
            return error.UnsupportedPlatform;
        }
        fn zeroStats(_: *anyopaque) gpu_mod.FrameStats {
            return .{};
        }
    };
};

// ============================================================================
// Native Windows x86_64 Win32 + Direct3D 11 Backend (ZERO C SDK headers)
// ============================================================================

const Win32Impl = struct {
    // ------------------------------------------------------------------------
    // Primitive Win32 & COM types
    // ------------------------------------------------------------------------
    const BOOL = i32;
    const UINT = u32;
    const INT = i32;
    const ULONG = u32;
    const DWORD = u32;
    const WORD = u16;
    const BYTE = u8;
    const ATOM = u16;
    const HRESULT = i32;
    const WPARAM = usize;
    const LPARAM = isize;
    const LRESULT = isize;
    const HWND = *opaque {};
    const HINSTANCE = *opaque {};
    const HMODULE = *opaque {};
    const HICON = *opaque {};
    const HCURSOR = *opaque {};
    const HBRUSH = *opaque {};
    const HMENU = *opaque {};
    const HDC = *opaque {};
    const HIMC = *opaque {};
    const HANDLE = *opaque {};
    const HGLOBAL = *opaque {};

    const GUID = extern struct {
        Data1: u32,
        Data2: u16,
        Data3: u16,
        Data4: [8]u8,
    };

    const IID_ID3D11Texture2D = GUID{
        .Data1 = 0x6f15aaf2,
        .Data2 = 0xd208,
        .Data3 = 0x4e89,
        .Data4 = .{ 0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c },
    };

    const IID_IDXGIFactory = GUID{
        .Data1 = 0x7b7166ec,
        .Data2 = 0x21c7,
        .Data3 = 0x44ae,
        .Data4 = .{ 0xb2, 0x1a, 0xc9, 0xae, 0x32, 0x1a, 0xe3, 0x69 },
    };

    const POINT = extern struct { x: i32, y: i32 };
    const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };

    const TRACKMOUSEEVENT = extern struct {
        cbSize: DWORD = @sizeOf(TRACKMOUSEEVENT),
        dwFlags: DWORD = 0,
        hwndTrack: HWND,
        dwHoverTime: DWORD = 0,
    };

    const MSG = extern struct {
        hwnd: ?HWND,
        message: UINT,
        wParam: WPARAM,
        lParam: LPARAM,
        time: DWORD,
        pt: POINT,
    };

    const PAINTSTRUCT = extern struct {
        hdc: ?HDC,
        fErase: BOOL,
        rcPaint: RECT,
        fRestore: BOOL,
        fIncUpdate: BOOL,
        rgbReserved: [32]BYTE,
    };

    const WNDPROC = *const fn (?HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;

    const WNDCLASSEXW = extern struct {
        cbSize: UINT = @sizeOf(WNDCLASSEXW),
        style: UINT = 0,
        lpfnWndProc: WNDPROC,
        cbClsExtra: INT = 0,
        cbWndExtra: INT = 0,
        hInstance: ?HINSTANCE = null,
        hIcon: ?HICON = null,
        hCursor: ?HCURSOR = null,
        hbrBackground: ?HBRUSH = null,
        lpszMenuName: ?[*:0]const u16 = null,
        lpszClassName: [*:0]const u16,
        hIconSm: ?HICON = null,
    };

    // Win32 message constants
    const WM_DESTROY: UINT = 0x0002;
    const WM_SIZE: UINT = 0x0005;
    const WM_SETFOCUS: UINT = 0x0007;
    const WM_KILLFOCUS: UINT = 0x0008;
    const WM_PAINT: UINT = 0x000F;
    const WM_CLOSE: UINT = 0x0010;
    const WM_ERASEBKGND: UINT = 0x0014;
    const WM_SETCURSOR: UINT = 0x0020;
    const WM_NCCALCSIZE: UINT = 0x0083;
    const WM_NCHITTEST: UINT = 0x0084;
    const WM_KEYDOWN: UINT = 0x0100;
    const WM_CHAR: UINT = 0x0102;
    const WM_SYSKEYDOWN: UINT = 0x0104;
    const WM_SYSCHAR: UINT = 0x0106;
    const WM_IME_ENDCOMPOSITION: UINT = 0x010E;
    const WM_IME_COMPOSITION: UINT = 0x010F;
    const WM_MOUSEMOVE: UINT = 0x0200;
    const WM_LBUTTONDOWN: UINT = 0x0201;
    const WM_LBUTTONUP: UINT = 0x0202;
    const WM_LBUTTONDBLCLK: UINT = 0x0203;
    const WM_RBUTTONDOWN: UINT = 0x0204;
    const WM_RBUTTONUP: UINT = 0x0205;
    const WM_MBUTTONDOWN: UINT = 0x0207;
    const WM_MBUTTONUP: UINT = 0x0208;
    const WM_MOUSEWHEEL: UINT = 0x020A;
    const WM_MOUSEHWHEEL: UINT = 0x020E;
    const WM_CAPTURECHANGED: UINT = 0x0215;
    const WM_MOUSELEAVE: UINT = 0x02A3;
    const WM_DPICHANGED: UINT = 0x02E0;
    const WM_APP_WAKE: UINT = 0x8001;

    const CS_VREDRAW: UINT = 0x0001;
    const CS_HREDRAW: UINT = 0x0002;
    const CS_DBLCLKS: UINT = 0x0008;
    const WS_OVERLAPPEDWINDOW: DWORD = 0x00CF0000;
    const CW_USEDEFAULT: INT = @bitCast(@as(u32, 0x80000000));
    const SW_MAXIMIZE: INT = 3;
    const SW_SHOW: INT = 5;
    const SW_MINIMIZE: INT = 6;
    const SW_RESTORE: INT = 9;
    const GWLP_USERDATA: INT = -21;
    const HTCLIENT: LRESULT = WIN32_HTCLIENT;
    const HTCAPTION: LRESULT = WIN32_HTCAPTION;
    const HTLEFT: LRESULT = 10;
    const HTRIGHT: LRESULT = 11;
    const HTTOP: LRESULT = 12;
    const HTTOPLEFT: LRESULT = 13;
    const HTTOPRIGHT: LRESULT = 14;
    const HTBOTTOM: LRESULT = 15;
    const HTBOTTOMLEFT: LRESULT = 16;
    const HTBOTTOMRIGHT: LRESULT = 17;
    const SWP_NOMOVE: UINT = 0x0002;
    const SWP_NOZORDER: UINT = 0x0004;
    const SWP_NOACTIVATE: UINT = 0x0010;
    const SWP_FRAMECHANGED: UINT = 0x0020;
    const SM_CXSCREEN: INT = 0;
    const SM_CYSCREEN: INT = 1;
    const SM_CXFRAME: INT = 32;
    const SM_CYFRAME: INT = 33;
    const SM_CXPADDEDBORDER: INT = 92;
    const LOGPIXELSX: INT = 88;
    const CF_UNICODETEXT: UINT = 13;
    const GMEM_MOVEABLE: UINT = 0x0002;
    const GCS_COMPSTR: DWORD = 0x0008;
    const GCS_RESULTSTR: DWORD = 0x0800;
    const TME_LEAVE: DWORD = 0x00000002;
    const ERROR_CLASS_ALREADY_EXISTS: DWORD = 1410;
    const DXGI_MWA_NO_ALT_ENTER: UINT = 0x2;
    const DXGI_ERROR_DEVICE_REMOVED: HRESULT = @bitCast(@as(u32, 0x887A0005));
    const DXGI_ERROR_DEVICE_RESET: HRESULT = @bitCast(@as(u32, 0x887A0007));

    // Virtual-Key codes
    const VK_BACK: u32 = 0x08;
    const VK_TAB: u32 = 0x09;
    const VK_RETURN: u32 = 0x0D;
    const VK_SHIFT: INT = 0x10;
    const VK_CONTROL: INT = 0x11;
    const VK_MENU: INT = 0x12;
    const VK_ESCAPE: u32 = 0x1B;
    const VK_SPACE: u32 = 0x20;
    const VK_PRIOR: u32 = 0x21;
    const VK_NEXT: u32 = 0x22;
    const VK_END: u32 = 0x23;
    const VK_HOME: u32 = 0x24;
    const VK_LEFT: u32 = 0x25;
    const VK_UP: u32 = 0x26;
    const VK_RIGHT: u32 = 0x27;
    const VK_DOWN: u32 = 0x28;
    const VK_DELETE: u32 = 0x2E;
    const VK_LWIN: INT = 0x5B;
    const VK_RWIN: INT = 0x5C;
    const VK_F1: u32 = 0x70;
    const VK_F12: u32 = 0x7B;

    const IDC_ARROW: usize = 32512;
    const IDC_IBEAM: usize = 32513;
    const IDC_SIZENS: usize = 32645;
    const IDC_SIZEWE: usize = 32644;
    const IDC_HAND: usize = 32649;

    // Direct3D 11 & DXGI constants (ABI-verified against mingw-w64 d3d11.h / dxgi.h / dxgiformat.h)
    const D3D11_SDK_VERSION: UINT = 7;
    const D3D_DRIVER_TYPE_HARDWARE: UINT = 1;
    const D3D_DRIVER_TYPE_WARP: UINT = 5;
    const D3D_FEATURE_LEVEL_11_0: UINT = 0xb000;
    const DXGI_FORMAT_UNKNOWN: UINT = 0;
    const DXGI_FORMAT_R32G32_FLOAT: UINT = 16;
    const DXGI_FORMAT_R8G8B8A8_UNORM: UINT = 28;
    const DXGI_FORMAT_R8_UNORM: UINT = 61;
    const DXGI_USAGE_RENDER_TARGET_OUTPUT: UINT = 0x20;
    const DXGI_SWAP_EFFECT_DISCARD: UINT = 0;
    const D3D11_USAGE_DEFAULT: UINT = 0;
    const D3D11_USAGE_DYNAMIC: UINT = 2;
    const D3D11_BIND_VERTEX_BUFFER: UINT = 0x1;
    const D3D11_BIND_CONSTANT_BUFFER: UINT = 0x4;
    const D3D11_BIND_SHADER_RESOURCE: UINT = 0x8;
    const D3D11_CPU_ACCESS_WRITE: UINT = 0x10000;
    const D3D11_RESOURCE_MISC_BUFFER_STRUCTURED: UINT = 0x40;
    const D3D11_MAP_WRITE_DISCARD: UINT = 4;
    const D3D11_BLEND_ONE: UINT = 2;
    const D3D11_BLEND_INV_SRC_ALPHA: UINT = 6;
    const D3D11_BLEND_OP_ADD: UINT = 1;
    const D3D11_COLOR_WRITE_ENABLE_ALL: u8 = 0x0F;
    const D3D11_FILL_SOLID: UINT = 3;
    const D3D11_CULL_NONE: UINT = 1;
    const D3D11_FILTER_MIN_MAG_MIP_LINEAR: UINT = 0x15;
    const D3D11_TEXTURE_ADDRESS_CLAMP: UINT = 3;
    const D3D11_COMPARISON_NEVER: UINT = 1;
    const D3D11_SRV_DIMENSION_BUFFER: UINT = 1;
    const D3D11_SRV_DIMENSION_TEXTURE2D: UINT = 4;
    const D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST: UINT = 4;
    const D3D11_INPUT_PER_VERTEX_DATA: UINT = 0;

    // ------------------------------------------------------------------------
    // Direct3D 11 / DXGI descriptor structs (exact C ABI layouts)
    // ------------------------------------------------------------------------
    const DXGI_RATIONAL = extern struct { Numerator: UINT = 60, Denominator: UINT = 1 };
    const DXGI_MODE_DESC = extern struct {
        Width: UINT = 0,
        Height: UINT = 0,
        RefreshRate: DXGI_RATIONAL = .{},
        Format: UINT = DXGI_FORMAT_R8G8B8A8_UNORM,
        ScanlineOrdering: UINT = 0,
        Scaling: UINT = 0,
    };
    const DXGI_SAMPLE_DESC = extern struct { Count: UINT = 1, Quality: UINT = 0 };
    const DXGI_SWAP_CHAIN_DESC = extern struct {
        BufferDesc: DXGI_MODE_DESC = .{},
        SampleDesc: DXGI_SAMPLE_DESC = .{},
        BufferUsage: UINT = DXGI_USAGE_RENDER_TARGET_OUTPUT,
        BufferCount: UINT = 2,
        OutputWindow: HWND,
        Windowed: BOOL = 1,
        SwapEffect: UINT = DXGI_SWAP_EFFECT_DISCARD,
        Flags: UINT = 0,
    };

    const D3D11_BUFFER_DESC = extern struct {
        ByteWidth: UINT,
        Usage: UINT,
        BindFlags: UINT,
        CPUAccessFlags: UINT = 0,
        MiscFlags: UINT = 0,
        StructureByteStride: UINT = 0,
    };

    const D3D11_TEXTURE2D_DESC = extern struct {
        Width: UINT,
        Height: UINT,
        MipLevels: UINT = 1,
        ArraySize: UINT = 1,
        Format: UINT,
        SampleDesc: DXGI_SAMPLE_DESC = .{},
        Usage: UINT = D3D11_USAGE_DEFAULT,
        BindFlags: UINT = D3D11_BIND_SHADER_RESOURCE,
        CPUAccessFlags: UINT = 0,
        MiscFlags: UINT = 0,
    };

    const D3D11_SUBRESOURCE_DATA = extern struct {
        pSysMem: *const anyopaque,
        SysMemPitch: UINT = 0,
        SysMemSlicePitch: UINT = 0,
    };

    const D3D11_MAPPED_SUBRESOURCE = extern struct {
        pData: ?*anyopaque = null,
        RowPitch: UINT = 0,
        DepthPitch: UINT = 0,
    };

    const D3D11_SHADER_RESOURCE_VIEW_DESC = extern struct {
        Format: UINT,
        ViewDimension: UINT,
        u: extern union {
            Buffer: extern struct { FirstElement: UINT, NumElements: UINT },
            Texture2D: extern struct { MostDetailedMip: UINT, MipLevels: UINT },
            _pad: [4]UINT,
        },
    };

    const D3D11_INPUT_ELEMENT_DESC = extern struct {
        SemanticName: [*:0]const u8,
        SemanticIndex: UINT,
        Format: UINT,
        InputSlot: UINT,
        AlignedByteOffset: UINT,
        InputSlotClass: UINT,
        InstanceDataStepRate: UINT,
    };

    const D3D11_RENDER_TARGET_BLEND_DESC = extern struct {
        BlendEnable: BOOL = 0,
        SrcBlend: UINT = D3D11_BLEND_ONE,
        DestBlend: UINT = D3D11_BLEND_INV_SRC_ALPHA,
        BlendOp: UINT = D3D11_BLEND_OP_ADD,
        SrcBlendAlpha: UINT = D3D11_BLEND_ONE,
        DestBlendAlpha: UINT = D3D11_BLEND_INV_SRC_ALPHA,
        BlendOpAlpha: UINT = D3D11_BLEND_OP_ADD,
        RenderTargetWriteMask: u8 = D3D11_COLOR_WRITE_ENABLE_ALL,
    };

    const D3D11_BLEND_DESC = extern struct {
        AlphaToCoverageEnable: BOOL = 0,
        IndependentBlendEnable: BOOL = 0,
        RenderTarget: [8]D3D11_RENDER_TARGET_BLEND_DESC = @splat(D3D11_RENDER_TARGET_BLEND_DESC{}),
    };

    const D3D11_RASTERIZER_DESC = extern struct {
        FillMode: UINT = D3D11_FILL_SOLID,
        CullMode: UINT = D3D11_CULL_NONE,
        FrontCounterClockwise: BOOL = 0,
        DepthBias: INT = 0,
        DepthBiasClamp: f32 = 0.0,
        SlopeScaledDepthBias: f32 = 0.0,
        DepthClipEnable: BOOL = 0,
        ScissorEnable: BOOL = 1,
        MultisampleEnable: BOOL = 0,
        AntialiasedLineEnable: BOOL = 0,
    };

    const D3D11_SAMPLER_DESC = extern struct {
        Filter: UINT = D3D11_FILTER_MIN_MAG_MIP_LINEAR,
        AddressU: UINT = D3D11_TEXTURE_ADDRESS_CLAMP,
        AddressV: UINT = D3D11_TEXTURE_ADDRESS_CLAMP,
        AddressW: UINT = D3D11_TEXTURE_ADDRESS_CLAMP,
        MipLODBias: f32 = 0.0,
        MaxAnisotropy: UINT = 1,
        ComparisonFunc: UINT = D3D11_COMPARISON_NEVER,
        BorderColor: [4]f32 = .{ 0, 0, 0, 0 },
        MinLOD: f32 = 0.0,
        MaxLOD: f32 = 3.402823466e+38,
    };

    const D3D11_VIEWPORT = extern struct {
        TopLeftX: f32 = 0.0,
        TopLeftY: f32 = 0.0,
        Width: f32,
        Height: f32,
        MinDepth: f32 = 0.0,
        MaxDepth: f32 = 1.0,
    };

    // ------------------------------------------------------------------------
    // Minimal COM Interface VTables (slot-verified against mingw-w64 SDK)
    // ------------------------------------------------------------------------
    const OpaqueFn = *const fn () callconv(.winapi) void;

    const IUnknownVtbl = extern struct {
        QueryInterface: *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        AddRef: *const fn (*anyopaque) callconv(.winapi) ULONG,
        Release: *const fn (*anyopaque) callconv(.winapi) ULONG,
    };

    fn ComObject(comptime Vtbl: type) type {
        return extern struct {
            lpVtbl: *const Vtbl,
            pub inline fn release(self: *@This()) void {
                _ = self.lpVtbl.Release(@ptrCast(self));
            }
        };
    }

    const ID3DBlob = ComObject(extern struct {
        QueryInterface: OpaqueFn,
        AddRef: OpaqueFn,
        Release: *const fn (*anyopaque) callconv(.winapi) ULONG,
        GetBufferPointer: *const fn (*anyopaque) callconv(.winapi) *const anyopaque,
        GetBufferSize: *const fn (*anyopaque) callconv(.winapi) usize,
    });

    const ID3D11Resource = ComObject(IUnknownVtbl);
    const ID3D11Buffer = ComObject(IUnknownVtbl);
    const ID3D11Texture2D = ComObject(IUnknownVtbl);
    const ID3D11RenderTargetView = ComObject(IUnknownVtbl);
    const ID3D11ShaderResourceView = ComObject(IUnknownVtbl);
    const ID3D11VertexShader = ComObject(IUnknownVtbl);
    const ID3D11PixelShader = ComObject(IUnknownVtbl);
    const ID3D11InputLayout = ComObject(IUnknownVtbl);
    const ID3D11BlendState = ComObject(IUnknownVtbl);
    const ID3D11RasterizerState = ComObject(IUnknownVtbl);
    const ID3D11SamplerState = ComObject(IUnknownVtbl);

    const IDXGIFactory = ComObject(extern struct {
        // 0..2 IUnknown
        QueryInterface: OpaqueFn,
        AddRef: OpaqueFn,
        Release: *const fn (*anyopaque) callconv(.winapi) ULONG,
        // 3..6 IDXGIObject
        SetPrivateData: OpaqueFn,
        SetPrivateDataInterface: OpaqueFn,
        GetPrivateData: OpaqueFn,
        GetParent: *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        // 7..8 IDXGIFactory
        EnumAdapters: OpaqueFn,
        MakeWindowAssociation: *const fn (*anyopaque, HWND, UINT) callconv(.winapi) HRESULT,
    });

    const IDXGISwapChain = ComObject(extern struct {
        // 0..2 IUnknown
        QueryInterface: OpaqueFn,
        AddRef: OpaqueFn,
        Release: *const fn (*anyopaque) callconv(.winapi) ULONG,
        // 3..6 IDXGIObject
        SetPrivateData: OpaqueFn,
        SetPrivateDataInterface: OpaqueFn,
        GetPrivateData: OpaqueFn,
        GetParent: *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        // 7 IDXGIDeviceSubObject
        GetDevice: OpaqueFn,
        // 8..13 IDXGISwapChain
        Present: *const fn (*anyopaque, UINT, UINT) callconv(.winapi) HRESULT,
        GetBuffer: *const fn (*anyopaque, UINT, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        SetFullscreenState: OpaqueFn,
        GetFullscreenState: OpaqueFn,
        GetDesc: OpaqueFn,
        ResizeBuffers: *const fn (*anyopaque, UINT, UINT, UINT, UINT, UINT) callconv(.winapi) HRESULT,
    });

    const ID3D11Device = ComObject(extern struct {
        // 0..2 IUnknown
        QueryInterface: OpaqueFn,
        AddRef: OpaqueFn,
        Release: *const fn (*anyopaque) callconv(.winapi) ULONG,
        // 3..23
        CreateBuffer: *const fn (*anyopaque, *const D3D11_BUFFER_DESC, ?*const D3D11_SUBRESOURCE_DATA, *?*ID3D11Buffer) callconv(.winapi) HRESULT,
        CreateTexture1D: OpaqueFn,
        CreateTexture2D: *const fn (*anyopaque, *const D3D11_TEXTURE2D_DESC, ?*const D3D11_SUBRESOURCE_DATA, *?*ID3D11Texture2D) callconv(.winapi) HRESULT,
        CreateTexture3D: OpaqueFn,
        CreateShaderResourceView: *const fn (*anyopaque, *ID3D11Resource, ?*const D3D11_SHADER_RESOURCE_VIEW_DESC, *?*ID3D11ShaderResourceView) callconv(.winapi) HRESULT,
        CreateUnorderedAccessView: OpaqueFn,
        CreateRenderTargetView: *const fn (*anyopaque, *ID3D11Resource, ?*const anyopaque, *?*ID3D11RenderTargetView) callconv(.winapi) HRESULT,
        CreateDepthStencilView: OpaqueFn,
        CreateInputLayout: *const fn (*anyopaque, [*]const D3D11_INPUT_ELEMENT_DESC, UINT, *const anyopaque, usize, *?*ID3D11InputLayout) callconv(.winapi) HRESULT,
        CreateVertexShader: *const fn (*anyopaque, *const anyopaque, usize, ?*anyopaque, *?*ID3D11VertexShader) callconv(.winapi) HRESULT,
        CreateGeometryShader: OpaqueFn,
        CreateGeometryShaderWithStreamOutput: OpaqueFn,
        CreatePixelShader: *const fn (*anyopaque, *const anyopaque, usize, ?*anyopaque, *?*ID3D11PixelShader) callconv(.winapi) HRESULT,
        CreateHullShader: OpaqueFn,
        CreateDomainShader: OpaqueFn,
        CreateComputeShader: OpaqueFn,
        CreateClassLinkage: OpaqueFn,
        CreateBlendState: *const fn (*anyopaque, *const D3D11_BLEND_DESC, *?*ID3D11BlendState) callconv(.winapi) HRESULT,
        CreateDepthStencilState: OpaqueFn,
        CreateRasterizerState: *const fn (*anyopaque, *const D3D11_RASTERIZER_DESC, *?*ID3D11RasterizerState) callconv(.winapi) HRESULT,
        CreateSamplerState: *const fn (*anyopaque, *const D3D11_SAMPLER_DESC, *?*ID3D11SamplerState) callconv(.winapi) HRESULT,
    });

    const ID3D11DeviceContext = ComObject(extern struct {
        // 0..2 IUnknown
        QueryInterface: OpaqueFn,
        AddRef: OpaqueFn,
        Release: *const fn (*anyopaque) callconv(.winapi) ULONG,
        // 3..6 ID3D11DeviceChild
        GetDevice: OpaqueFn,
        GetPrivateData: OpaqueFn,
        SetPrivateData: OpaqueFn,
        SetPrivateDataInterface: OpaqueFn,
        // 7..50
        VSSetConstantBuffers: *const fn (*anyopaque, UINT, UINT, [*]const ?*ID3D11Buffer) callconv(.winapi) void,
        PSSetShaderResources: *const fn (*anyopaque, UINT, UINT, [*]const ?*ID3D11ShaderResourceView) callconv(.winapi) void,
        PSSetShader: *const fn (*anyopaque, ?*ID3D11PixelShader, ?*const anyopaque, UINT) callconv(.winapi) void,
        PSSetSamplers: *const fn (*anyopaque, UINT, UINT, [*]const ?*ID3D11SamplerState) callconv(.winapi) void,
        VSSetShader: *const fn (*anyopaque, ?*ID3D11VertexShader, ?*const anyopaque, UINT) callconv(.winapi) void,
        DrawIndexed: OpaqueFn,
        Draw: *const fn (*anyopaque, UINT, UINT) callconv(.winapi) void,
        Map: *const fn (*anyopaque, *ID3D11Resource, UINT, UINT, UINT, *D3D11_MAPPED_SUBRESOURCE) callconv(.winapi) HRESULT,
        Unmap: *const fn (*anyopaque, *ID3D11Resource, UINT) callconv(.winapi) void,
        PSSetConstantBuffers: *const fn (*anyopaque, UINT, UINT, [*]const ?*ID3D11Buffer) callconv(.winapi) void,
        IASetInputLayout: *const fn (*anyopaque, ?*ID3D11InputLayout) callconv(.winapi) void,
        IASetVertexBuffers: *const fn (*anyopaque, UINT, UINT, [*]const ?*ID3D11Buffer, [*]const UINT, [*]const UINT) callconv(.winapi) void,
        IASetIndexBuffer: OpaqueFn,
        DrawIndexedInstanced: OpaqueFn,
        DrawInstanced: *const fn (*anyopaque, UINT, UINT, UINT, UINT) callconv(.winapi) void,
        GSSetConstantBuffers: OpaqueFn,
        GSSetShader: OpaqueFn,
        IASetPrimitiveTopology: *const fn (*anyopaque, UINT) callconv(.winapi) void,
        VSSetShaderResources: *const fn (*anyopaque, UINT, UINT, [*]const ?*ID3D11ShaderResourceView) callconv(.winapi) void,
        VSSetSamplers: OpaqueFn,
        Begin: OpaqueFn,
        End: OpaqueFn,
        GetData: OpaqueFn,
        SetPredication: OpaqueFn,
        GSSetShaderResources: OpaqueFn,
        GSSetSamplers: OpaqueFn,
        OMSetRenderTargets: *const fn (*anyopaque, UINT, [*]const ?*ID3D11RenderTargetView, ?*anyopaque) callconv(.winapi) void,
        OMSetRenderTargetsAndUnorderedAccessViews: OpaqueFn,
        OMSetBlendState: *const fn (*anyopaque, ?*ID3D11BlendState, ?*const [4]f32, UINT) callconv(.winapi) void,
        OMSetDepthStencilState: OpaqueFn,
        SOSetTargets: OpaqueFn,
        DrawAuto: OpaqueFn,
        DrawIndexedInstancedIndirect: OpaqueFn,
        DrawInstancedIndirect: OpaqueFn,
        Dispatch: OpaqueFn,
        DispatchIndirect: OpaqueFn,
        RSSetState: *const fn (*anyopaque, ?*ID3D11RasterizerState) callconv(.winapi) void,
        RSSetViewports: *const fn (*anyopaque, UINT, [*]const D3D11_VIEWPORT) callconv(.winapi) void,
        RSSetScissorRects: *const fn (*anyopaque, UINT, [*]const RECT) callconv(.winapi) void,
        CopySubresourceRegion: OpaqueFn,
        CopyResource: OpaqueFn,
        UpdateSubresource: *const fn (*anyopaque, *ID3D11Resource, UINT, ?*const anyopaque, *const anyopaque, UINT, UINT) callconv(.winapi) void,
        CopyStructureCount: OpaqueFn,
        ClearRenderTargetView: *const fn (*anyopaque, *ID3D11RenderTargetView, *const [4]f32) callconv(.winapi) void,
    });

    // ------------------------------------------------------------------------
    // Explicit Win32 / D3D11 / D3DCompiler / IMM32 extern imports
    // ------------------------------------------------------------------------
    extern "kernel32" fn GetModuleHandleW(lpModuleName: ?[*:0]const u16) callconv(.winapi) ?HMODULE;
    extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const u16) callconv(.winapi) ?HMODULE;
    extern "kernel32" fn GetProcAddress(hModule: HMODULE, lpProcName: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
    extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
    extern "kernel32" fn GlobalAlloc(uFlags: UINT, dwBytes: usize) callconv(.winapi) ?HGLOBAL;
    extern "kernel32" fn GlobalLock(hMem: HGLOBAL) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GlobalUnlock(hMem: HGLOBAL) callconv(.winapi) BOOL;
    extern "kernel32" fn GlobalFree(hMem: HGLOBAL) callconv(.winapi) ?HGLOBAL;
    extern "kernel32" fn GlobalSize(hMem: HGLOBAL) callconv(.winapi) usize;

    extern "user32" fn RegisterClassExW(lpwcx: *const WNDCLASSEXW) callconv(.winapi) ATOM;
    extern "user32" fn CreateWindowExW(
        dwExStyle: DWORD,
        lpClassName: [*:0]const u16,
        lpWindowName: [*:0]const u16,
        dwStyle: DWORD,
        X: INT,
        Y: INT,
        nWidth: INT,
        nHeight: INT,
        hWndParent: ?HWND,
        hMenu: ?HMENU,
        hInstance: ?HINSTANCE,
        lpParam: ?*anyopaque,
    ) callconv(.winapi) ?HWND;
    extern "user32" fn DefWindowProcW(hWnd: ?HWND, Msg: UINT, wParam: WPARAM, lParam: LPARAM) callconv(.winapi) LRESULT;
    extern "user32" fn DestroyWindow(hWnd: HWND) callconv(.winapi) BOOL;
    extern "user32" fn ShowWindow(hWnd: HWND, nCmdShow: INT) callconv(.winapi) BOOL;
    extern "user32" fn UpdateWindow(hWnd: HWND) callconv(.winapi) BOOL;
    extern "user32" fn GetMessageW(lpMsg: *MSG, hWnd: ?HWND, wMsgFilterMin: UINT, wMsgFilterMax: UINT) callconv(.winapi) BOOL;
    extern "user32" fn TranslateMessage(lpMsg: *const MSG) callconv(.winapi) BOOL;
    extern "user32" fn DispatchMessageW(lpMsg: *const MSG) callconv(.winapi) LRESULT;
    extern "user32" fn PostQuitMessage(nExitCode: INT) callconv(.winapi) void;
    extern "user32" fn InvalidateRect(hWnd: HWND, lpRect: ?*const RECT, bErase: BOOL) callconv(.winapi) BOOL;
    extern "user32" fn BeginPaint(hWnd: HWND, lpPaint: *PAINTSTRUCT) callconv(.winapi) ?HDC;
    extern "user32" fn EndPaint(hWnd: HWND, lpPaint: *const PAINTSTRUCT) callconv(.winapi) BOOL;
    extern "user32" fn GetClientRect(hWnd: HWND, lpRect: *RECT) callconv(.winapi) BOOL;
    extern "user32" fn GetWindowRect(hWnd: HWND, lpRect: *RECT) callconv(.winapi) BOOL;
    extern "user32" fn SetWindowPos(hWnd: HWND, hWndInsertAfter: ?HWND, X: INT, Y: INT, cx: INT, cy: INT, uFlags: UINT) callconv(.winapi) BOOL;
    extern "user32" fn IsZoomed(hWnd: HWND) callconv(.winapi) BOOL;
    extern "user32" fn GetSystemMetrics(nIndex: INT) callconv(.winapi) INT;
    extern "user32" fn PostMessageW(hWnd: HWND, Msg: UINT, wParam: WPARAM, lParam: LPARAM) callconv(.winapi) BOOL;
    extern "user32" fn AdjustWindowRectEx(lpRect: *RECT, dwStyle: DWORD, bMenu: BOOL, dwExStyle: DWORD) callconv(.winapi) BOOL;
    extern "user32" fn SetWindowLongPtrW(hWnd: HWND, nIndex: INT, dwNewLong: isize) callconv(.winapi) isize;
    extern "user32" fn GetWindowLongPtrW(hWnd: HWND, nIndex: INT) callconv(.winapi) isize;
    extern "user32" fn LoadCursorW(hInstance: ?HINSTANCE, lpCursorName: usize) callconv(.winapi) ?HCURSOR;
    extern "user32" fn SetCursor(hCursor: ?HCURSOR) callconv(.winapi) ?HCURSOR;
    extern "user32" fn GetKeyState(nVirtKey: INT) callconv(.winapi) i16;
    extern "user32" fn ScreenToClient(hWnd: HWND, lpPoint: *POINT) callconv(.winapi) BOOL;
    extern "user32" fn SetCapture(hWnd: HWND) callconv(.winapi) ?HWND;
    extern "user32" fn ReleaseCapture() callconv(.winapi) BOOL;
    extern "user32" fn TrackMouseEvent(lpEventTrack: *TRACKMOUSEEVENT) callconv(.winapi) BOOL;
    extern "user32" fn GetDC(hWnd: ?HWND) callconv(.winapi) ?HDC;
    extern "user32" fn ReleaseDC(hWnd: ?HWND, hDC: HDC) callconv(.winapi) INT;
    extern "user32" fn SetProcessDPIAware() callconv(.winapi) BOOL;
    extern "user32" fn GetActiveWindow() callconv(.winapi) ?HWND;
    extern "user32" fn OpenClipboard(hWndNewOwner: ?HWND) callconv(.winapi) BOOL;
    extern "user32" fn CloseClipboard() callconv(.winapi) BOOL;
    extern "user32" fn EmptyClipboard() callconv(.winapi) BOOL;
    extern "user32" fn GetClipboardData(uFormat: UINT) callconv(.winapi) ?HANDLE;
    extern "user32" fn SetClipboardData(uFormat: UINT, hMem: HANDLE) callconv(.winapi) ?HANDLE;

    extern "gdi32" fn GetDeviceCaps(hdc: HDC, index: INT) callconv(.winapi) INT;

    extern "imm32" fn ImmGetContext(hWnd: HWND) callconv(.winapi) ?HIMC;
    extern "imm32" fn ImmReleaseContext(hWnd: HWND, hIMC: HIMC) callconv(.winapi) BOOL;
    extern "imm32" fn ImmGetCompositionStringW(hIMC: HIMC, dwIndex: DWORD, lpBuf: ?*anyopaque, dwBufLen: DWORD) callconv(.winapi) i32;

    extern "d3d11" fn D3D11CreateDeviceAndSwapChain(
        pAdapter: ?*anyopaque,
        DriverType: UINT,
        Software: ?HMODULE,
        Flags: UINT,
        pFeatureLevels: ?[*]const UINT,
        FeatureLevels: UINT,
        SDKVersion: UINT,
        pSwapChainDesc: *const DXGI_SWAP_CHAIN_DESC,
        ppSwapChain: *?*IDXGISwapChain,
        ppDevice: *?*ID3D11Device,
        pFeatureLevel: ?*UINT,
        ppImmediateContext: *?*ID3D11DeviceContext,
    ) callconv(.winapi) HRESULT;

    extern "d3dcompiler_47" fn D3DCompile(
        pSrcData: *const anyopaque,
        SrcDataSize: usize,
        pSourceName: ?[*:0]const u8,
        pDefines: ?*const anyopaque,
        pInclude: ?*anyopaque,
        pEntrypoint: [*:0]const u8,
        pTarget: [*:0]const u8,
        Flags1: UINT,
        Flags2: UINT,
        ppCode: *?*ID3DBlob,
        ppErrorMsgs: ?*?*ID3DBlob,
    ) callconv(.winapi) HRESULT;

    // ------------------------------------------------------------------------
    // Direct3D 11 GPU Backend Implementation (`D3D11Gpu`)
    // ------------------------------------------------------------------------

    const ShaderPair = struct {
        vs: ?*ID3D11VertexShader = null,
        ps: ?*ID3D11PixelShader = null,

        fn release(self: *ShaderPair) void {
            if (self.vs) |v| v.release();
            if (self.ps) |p| p.release();
            self.vs = null;
            self.ps = null;
        }
    };

    const DynamicStructuredBuffer = struct {
        buffer: ?*ID3D11Buffer = null,
        srv: ?*ID3D11ShaderResourceView = null,
        capacity: usize = 0,
        stride: u32,

        fn release(self: *DynamicStructuredBuffer) void {
            if (self.srv) |s| s.release();
            if (self.buffer) |b| b.release();
            self.srv = null;
            self.buffer = null;
            self.capacity = 0;
        }

        fn upload(self: *DynamicStructuredBuffer, device: *ID3D11Device, ctx: *ID3D11DeviceContext, bytes: []const u8, count: usize) !void {
            if (count == 0) return;
            if (count > self.capacity or self.buffer == null) {
                const prev_cap = self.capacity;
                self.release();
                const new_cap = @max(count, @max(@as(usize, 64), prev_cap *| 2));
                const byte_width_usize = std.math.mul(usize, new_cap, self.stride) catch return error.OutOfMemory;
                if (byte_width_usize > std.math.maxInt(UINT)) return error.OutOfMemory;
                const desc = D3D11_BUFFER_DESC{
                    .ByteWidth = @intCast(byte_width_usize),
                    .Usage = D3D11_USAGE_DYNAMIC,
                    .BindFlags = D3D11_BIND_SHADER_RESOURCE,
                    .CPUAccessFlags = D3D11_CPU_ACCESS_WRITE,
                    .MiscFlags = D3D11_RESOURCE_MISC_BUFFER_STRUCTURED,
                    .StructureByteStride = self.stride,
                };
                var buf: ?*ID3D11Buffer = null;
                if (device.lpVtbl.CreateBuffer(@ptrCast(device), &desc, null, &buf) < 0 or buf == null) {
                    return error.D3D11CreateBufferFailed;
                }
                const srv_desc = D3D11_SHADER_RESOURCE_VIEW_DESC{
                    .Format = DXGI_FORMAT_UNKNOWN,
                    .ViewDimension = D3D11_SRV_DIMENSION_BUFFER,
                    .u = .{ .Buffer = .{ .FirstElement = 0, .NumElements = @intCast(new_cap) } },
                };
                var srv: ?*ID3D11ShaderResourceView = null;
                if (device.lpVtbl.CreateShaderResourceView(@ptrCast(device), @ptrCast(buf.?), &srv_desc, &srv) < 0 or srv == null) {
                    buf.?.release();
                    return error.D3D11CreateSrvFailed;
                }
                self.buffer = buf;
                self.srv = srv;
                self.capacity = new_cap;
            }
            var mapped = D3D11_MAPPED_SUBRESOURCE{};
            if (ctx.lpVtbl.Map(@ptrCast(ctx), @ptrCast(self.buffer.?), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped) < 0 or mapped.pData == null) {
                return error.D3D11MapFailed;
            }
            const dst: [*]u8 = @ptrCast(mapped.pData.?);
            @memcpy(dst[0..bytes.len], bytes);
            ctx.lpVtbl.Unmap(@ptrCast(ctx), @ptrCast(self.buffer.?), 0);
        }
    };

    const AtlasTexture = struct {
        tex: ?*ID3D11Texture2D = null,
        srv: ?*ID3D11ShaderResourceView = null,
        width: u32 = 0,
        height: u32 = 0,

        fn release(self: *AtlasTexture) void {
            if (self.srv) |s| s.release();
            if (self.tex) |t| t.release();
            self.srv = null;
            self.tex = null;
            self.width = 0;
            self.height = 0;
        }

        fn upload(self: *AtlasTexture, device: *ID3D11Device, ctx: *ID3D11DeviceContext, width: u32, height: u32, format: UINT, bpp: u32, pixels: []const u8) !void {
            if (width == 0 or height == 0) return;
            const row_pitch = width * bpp;
            if (pixels.len < @as(usize, row_pitch) * @as(usize, height)) return error.InvalidAtlasBuffer;

            if (self.tex == null or self.width != width or self.height != height) {
                self.release();
                const desc = D3D11_TEXTURE2D_DESC{
                    .Width = width,
                    .Height = height,
                    .Format = format,
                    .Usage = D3D11_USAGE_DEFAULT,
                    .BindFlags = D3D11_BIND_SHADER_RESOURCE,
                };
                const init_data = D3D11_SUBRESOURCE_DATA{
                    .pSysMem = pixels.ptr,
                    .SysMemPitch = row_pitch,
                };
                var tex: ?*ID3D11Texture2D = null;
                if (device.lpVtbl.CreateTexture2D(@ptrCast(device), &desc, &init_data, &tex) < 0 or tex == null) {
                    return error.D3D11CreateTextureFailed;
                }
                const srv_desc = D3D11_SHADER_RESOURCE_VIEW_DESC{
                    .Format = format,
                    .ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D,
                    .u = .{ .Texture2D = .{ .MostDetailedMip = 0, .MipLevels = 1 } },
                };
                var srv: ?*ID3D11ShaderResourceView = null;
                if (device.lpVtbl.CreateShaderResourceView(@ptrCast(device), @ptrCast(tex.?), &srv_desc, &srv) < 0 or srv == null) {
                    tex.?.release();
                    return error.D3D11CreateSrvFailed;
                }
                self.tex = tex;
                self.srv = srv;
                self.width = width;
                self.height = height;
            } else {
                ctx.lpVtbl.UpdateSubresource(@ptrCast(ctx), @ptrCast(self.tex.?), 0, null, pixels.ptr, row_pitch, 0);
            }
        }
    };

    pub const Backend = struct {
        allocator: std.mem.Allocator,
        width: u32,
        height: u32,
        scale_factor: f32,

        device: *ID3D11Device,
        ctx: *ID3D11DeviceContext,
        swap_chain: *IDXGISwapChain,
        rtv: ?*ID3D11RenderTargetView = null,
        blend_state: *ID3D11BlendState,
        raster_state: *ID3D11RasterizerState,
        sampler_state: *ID3D11SamplerState,

        view_cb: *ID3D11Buffer,
        path_cb: *ID3D11Buffer,
        path_layout: *ID3D11InputLayout,
        path_vb: ?*ID3D11Buffer = null,
        path_vb_cap: usize = 0,

        quad_shader: ShaderPair = .{},
        shadow_shader: ShaderPair = .{},
        mono_shader: ShaderPair = .{},
        poly_shader: ShaderPair = .{},
        underline_shader: ShaderPair = .{},
        path_shader: ShaderPair = .{},

        quad_buf: DynamicStructuredBuffer = .{ .stride = @sizeOf(shaders.QuadInstance) },
        shadow_buf: DynamicStructuredBuffer = .{ .stride = @sizeOf(shaders.ShadowInstance) },
        mono_buf: DynamicStructuredBuffer = .{ .stride = @sizeOf(shaders.MonoSpriteInstance) },
        poly_buf: DynamicStructuredBuffer = .{ .stride = @sizeOf(shaders.PolySpriteInstance) },
        underline_buf: DynamicStructuredBuffer = .{ .stride = @sizeOf(shaders.UnderlineInstance) },

        mono_atlas: AtlasTexture = .{},
        poly_atlas: AtlasTexture = .{},
        // CPU shadow copies of latest atlases so device-lost recovery restores text/icons immediately.
        mono_shadow: std.ArrayList(u8) = .empty,
        mono_shadow_w: u32 = 0,
        mono_shadow_h: u32 = 0,
        poly_shadow: std.ArrayList(u8) = .empty,
        poly_shadow_w: u32 = 0,
        poly_shadow_h: u32 = 0,

        // Reusable CPU staging arrays (0 steady-state heap allocations per frame!)
        stage_quads: std.ArrayList(shaders.QuadInstance) = .empty,
        stage_shadows: std.ArrayList(shaders.ShadowInstance) = .empty,
        stage_mono: std.ArrayList(shaders.MonoSpriteInstance) = .empty,
        stage_poly: std.ArrayList(shaders.PolySpriteInstance) = .empty,
        stage_underlines: std.ArrayList(shaders.UnderlineInstance) = .empty,

        frames_presented: u64 = 0,
        atlas_uploads: usize = 0,
        last_scene_stats: scene_mod.SceneStats = .{},
        last_draw_calls: usize = 0,

        pub fn init(allocator: std.mem.Allocator, hwnd: HWND, width: u32, height: u32, scale_factor: f32) !Backend {
            const w = @max(1, width);
            const h = @max(1, height);
            const sc_desc = DXGI_SWAP_CHAIN_DESC{
                .BufferDesc = .{ .Width = w, .Height = h, .Format = DXGI_FORMAT_R8G8B8A8_UNORM },
                .OutputWindow = hwnd,
            };
            const feature_levels = [_]UINT{D3D_FEATURE_LEVEL_11_0};
            var swap_chain: ?*IDXGISwapChain = null;
            var device: ?*ID3D11Device = null;
            var ctx: ?*ID3D11DeviceContext = null;

            var hr = D3D11CreateDeviceAndSwapChain(
                null,
                D3D_DRIVER_TYPE_HARDWARE,
                null,
                0,
                &feature_levels,
                feature_levels.len,
                D3D11_SDK_VERSION,
                &sc_desc,
                &swap_chain,
                &device,
                null,
                &ctx,
            );
            if (hr < 0 or device == null or ctx == null or swap_chain == null) {
                hr = D3D11CreateDeviceAndSwapChain(
                    null,
                    D3D_DRIVER_TYPE_WARP,
                    null,
                    0,
                    &feature_levels,
                    feature_levels.len,
                    D3D11_SDK_VERSION,
                    &sc_desc,
                    &swap_chain,
                    &device,
                    null,
                    &ctx,
                );
            }
            if (hr < 0 or device == null or ctx == null or swap_chain == null) {
                return error.D3D11InitFailed;
            }
            const dev = device.?;
            const dc = ctx.?;
            const sc = swap_chain.?;

            // Release partially initialized COM objects if any setup step fails before `self` takes ownership.
            var handed_off = false;
            errdefer if (!handed_off) {
                sc.release();
                dc.release();
                dev.release();
            };

            // Disable DXGI's implicit Alt+Enter exclusive-fullscreen hook on borderless custom-chrome windows.
            var fac_raw: ?*anyopaque = null;
            if (sc.lpVtbl.GetParent(@ptrCast(sc), &IID_IDXGIFactory, &fac_raw) >= 0) {
                if (fac_raw) |raw| {
                    const factory: *IDXGIFactory = @ptrCast(@alignCast(raw));
                    defer factory.release();
                    _ = factory.lpVtbl.MakeWindowAssociation(@ptrCast(factory), hwnd, DXGI_MWA_NO_ALT_ENTER);
                }
            }

            // Premultiplied alpha blend state (ONE, INV_SRC_ALPHA, ADD)
            var blend_desc = D3D11_BLEND_DESC{};
            blend_desc.RenderTarget[0].BlendEnable = 1;
            var blend_state: ?*ID3D11BlendState = null;
            if (dev.lpVtbl.CreateBlendState(@ptrCast(dev), &blend_desc, &blend_state) < 0 or blend_state == null) {
                return error.D3D11BlendStateFailed;
            }
            errdefer if (!handed_off) blend_state.?.release();

            const raster_desc = D3D11_RASTERIZER_DESC{};
            var raster_state: ?*ID3D11RasterizerState = null;
            if (dev.lpVtbl.CreateRasterizerState(@ptrCast(dev), &raster_desc, &raster_state) < 0 or raster_state == null) {
                return error.D3D11RasterizerStateFailed;
            }
            errdefer if (!handed_off) raster_state.?.release();

            const samp_desc = D3D11_SAMPLER_DESC{};
            var sampler_state: ?*ID3D11SamplerState = null;
            if (dev.lpVtbl.CreateSamplerState(@ptrCast(dev), &samp_desc, &sampler_state) < 0 or sampler_state == null) {
                return error.D3D11SamplerStateFailed;
            }
            errdefer if (!handed_off) sampler_state.?.release();

            const view_cb = try createConstantBuffer(dev, @sizeOf(shaders.ViewportUniforms));
            errdefer if (!handed_off) view_cb.release();
            const path_cb = try createConstantBuffer(dev, @sizeOf(shaders.PathUniforms));
            errdefer if (!handed_off) path_cb.release();

            var self = Backend{
                .allocator = allocator,
                .width = w,
                .height = h,
                .scale_factor = if (std.math.isFinite(scale_factor) and scale_factor > 0) scale_factor else 1.0,
                .device = dev,
                .ctx = dc,
                .swap_chain = sc,
                .blend_state = blend_state.?,
                .raster_state = raster_state.?,
                .sampler_state = sampler_state.?,
                .view_cb = view_cb,
                .path_cb = path_cb,
                .path_layout = undefined,
            };
            handed_off = true;
            errdefer self.deinitPartial();

            try self.createRenderTarget();
            self.quad_shader = try compileShaderPair(dev, shaders.QUAD_HLSL, "quad.hlsl");
            self.shadow_shader = try compileShaderPair(dev, shaders.SHADOW_HLSL, "shadow.hlsl");
            self.mono_shader = try compileShaderPair(dev, shaders.MONO_SPRITE_HLSL, "mono_sprite.hlsl");
            self.poly_shader = try compileShaderPair(dev, shaders.POLY_SPRITE_HLSL, "poly_sprite.hlsl");
            self.underline_shader = try compileShaderPair(dev, shaders.UNDERLINE_HLSL, "underline.hlsl");

            const path_compiled = try compileShaderPairWithVsBlob(dev, shaders.PATH_HLSL, "path.hlsl");
            defer path_compiled.vs_blob.release();
            self.path_shader = path_compiled.pair;

            const elem = [_]D3D11_INPUT_ELEMENT_DESC{.{
                .SemanticName = "POSITION",
                .SemanticIndex = 0,
                .Format = DXGI_FORMAT_R32G32_FLOAT,
                .InputSlot = 0,
                .AlignedByteOffset = 0,
                .InputSlotClass = D3D11_INPUT_PER_VERTEX_DATA,
                .InstanceDataStepRate = 0,
            }};
            var layout: ?*ID3D11InputLayout = null;
            if (dev.lpVtbl.CreateInputLayout(
                @ptrCast(dev),
                &elem,
                elem.len,
                path_compiled.vs_blob.lpVtbl.GetBufferPointer(@ptrCast(path_compiled.vs_blob)),
                path_compiled.vs_blob.lpVtbl.GetBufferSize(@ptrCast(path_compiled.vs_blob)),
                &layout,
            ) < 0 or layout == null) {
                return error.D3D11InputLayoutFailed;
            }
            self.path_layout = layout.?;
            return self;
        }

        fn deinitPartial(self: *Backend) void {
            self.quad_shader.release();
            self.shadow_shader.release();
            self.mono_shader.release();
            self.poly_shader.release();
            self.underline_shader.release();
            self.path_shader.release();
            self.quad_buf.release();
            self.shadow_buf.release();
            self.mono_buf.release();
            self.poly_buf.release();
            self.underline_buf.release();
            self.mono_atlas.release();
            self.poly_atlas.release();
            if (self.path_vb) |vb| vb.release();
            if (self.rtv) |r| r.release();
            self.view_cb.release();
            self.path_cb.release();
            self.sampler_state.release();
            self.raster_state.release();
            self.blend_state.release();
            self.swap_chain.release();
            self.ctx.release();
            self.device.release();
        }

        pub fn deinit(self: *Backend) void {
            self.stage_quads.deinit(self.allocator);
            self.stage_shadows.deinit(self.allocator);
            self.stage_mono.deinit(self.allocator);
            self.stage_poly.deinit(self.allocator);
            self.stage_underlines.deinit(self.allocator);
            self.mono_shadow.deinit(self.allocator);
            self.poly_shadow.deinit(self.allocator);
            self.path_layout.release();
            self.deinitPartial();
        }

        pub fn gpu(self: *Backend) gpu_mod.Gpu {
            return .{
                .ptr = self,
                .vtable = &.{
                    .resize = resizeVTable,
                    .uploadAtlas = uploadAtlasVTable,
                    .drawScene = drawSceneVTable,
                    .present = presentVTable,
                    .stats = statsVTable,
                },
            };
        }

        fn createRenderTarget(self: *Backend) !void {
            if (self.rtv) |r| {
                r.release();
                self.rtv = null;
            }
            var back_buf: ?*anyopaque = null;
            if (self.swap_chain.lpVtbl.GetBuffer(@ptrCast(self.swap_chain), 0, &IID_ID3D11Texture2D, &back_buf) < 0 or back_buf == null) {
                return error.D3D11GetBackBufferFailed;
            }
            const tex: *ID3D11Texture2D = @ptrCast(@alignCast(back_buf.?));
            defer tex.release();
            var rtv: ?*ID3D11RenderTargetView = null;
            if (self.device.lpVtbl.CreateRenderTargetView(@ptrCast(self.device), @ptrCast(tex), null, &rtv) < 0 or rtv == null) {
                return error.D3D11CreateRtvFailed;
            }
            self.rtv = rtv;
        }

        pub fn resize(self: *Backend, width: u32, height: u32, scale_factor: f32) !void {
            const w = @max(1, width);
            const h = @max(1, height);
            self.scale_factor = if (std.math.isFinite(scale_factor) and scale_factor > 0) scale_factor else 1.0;
            if (w == self.width and h == self.height) return;

            const null_rtvs = [_]?*ID3D11RenderTargetView{null};
            self.ctx.lpVtbl.OMSetRenderTargets(@ptrCast(self.ctx), 1, &null_rtvs, null);
            if (self.rtv) |r| {
                r.release();
                self.rtv = null;
            }
            const hr = self.swap_chain.lpVtbl.ResizeBuffers(@ptrCast(self.swap_chain), 0, w, h, DXGI_FORMAT_UNKNOWN, 0);
            if (hr == DXGI_ERROR_DEVICE_REMOVED or hr == DXGI_ERROR_DEVICE_RESET) {
                return error.DeviceLost;
            }
            if (hr < 0) {
                return error.D3D11ResizeBuffersFailed;
            }
            self.width = w;
            self.height = h;
            try self.createRenderTarget();
        }

        pub fn uploadAtlas(self: *Backend, upload: gpu_mod.AtlasUpload) !void {
            switch (upload.kind) {
                .monochrome => {
                    try self.mono_atlas.upload(self.device, self.ctx, upload.width, upload.height, DXGI_FORMAT_R8_UNORM, 1, upload.pixels);
                    const n = @as(usize, upload.width) * @as(usize, upload.height);
                    if (n > 0 and upload.pixels.len >= n) {
                        self.mono_shadow.clearRetainingCapacity();
                        self.mono_shadow.appendSlice(self.allocator, upload.pixels[0..n]) catch {};
                        self.mono_shadow_w = upload.width;
                        self.mono_shadow_h = upload.height;
                    }
                },
                .polychrome => {
                    try self.poly_atlas.upload(self.device, self.ctx, upload.width, upload.height, DXGI_FORMAT_R8G8B8A8_UNORM, 4, upload.pixels);
                    const n = @as(usize, upload.width) * @as(usize, upload.height) * 4;
                    if (n > 0 and upload.pixels.len >= n) {
                        self.poly_shadow.clearRetainingCapacity();
                        self.poly_shadow.appendSlice(self.allocator, upload.pixels[0..n]) catch {};
                        self.poly_shadow_w = upload.width;
                        self.poly_shadow_h = upload.height;
                    }
                },
            }
            self.atlas_uploads += 1;
        }

        fn updateConstantBuffer(self: *Backend, cb: *ID3D11Buffer, data: []const u8) !void {
            var mapped = D3D11_MAPPED_SUBRESOURCE{};
            if (self.ctx.lpVtbl.Map(@ptrCast(self.ctx), @ptrCast(cb), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped) < 0 or mapped.pData == null) {
                return error.D3D11MapFailed;
            }
            const dst: [*]u8 = @ptrCast(mapped.pData.?);
            @memcpy(dst[0..data.len], data);
            self.ctx.lpVtbl.Unmap(@ptrCast(self.ctx), @ptrCast(cb), 0);
        }

        fn uploadPathVertices(self: *Backend, verts: []const scene_mod.PathVertex) !void {
            if (verts.len == 0) return;
            if (verts.len > self.path_vb_cap or self.path_vb == null) {
                const prev_cap = self.path_vb_cap;
                if (self.path_vb) |vb| vb.release();
                self.path_vb = null;
                self.path_vb_cap = 0;
                const new_cap = @max(verts.len, @max(@as(usize, 256), prev_cap *| 2));
                const byte_width_usize = std.math.mul(usize, new_cap, @sizeOf(scene_mod.PathVertex)) catch return error.OutOfMemory;
                if (byte_width_usize > std.math.maxInt(UINT)) return error.OutOfMemory;
                const desc = D3D11_BUFFER_DESC{
                    .ByteWidth = @intCast(byte_width_usize),
                    .Usage = D3D11_USAGE_DYNAMIC,
                    .BindFlags = D3D11_BIND_VERTEX_BUFFER,
                    .CPUAccessFlags = D3D11_CPU_ACCESS_WRITE,
                };
                var vb: ?*ID3D11Buffer = null;
                if (self.device.lpVtbl.CreateBuffer(@ptrCast(self.device), &desc, null, &vb) < 0 or vb == null) {
                    return error.D3D11CreateBufferFailed;
                }
                self.path_vb = vb;
                self.path_vb_cap = new_cap;
            }
            var mapped = D3D11_MAPPED_SUBRESOURCE{};
            if (self.ctx.lpVtbl.Map(@ptrCast(self.ctx), @ptrCast(self.path_vb.?), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped) < 0 or mapped.pData == null) {
                return error.D3D11MapFailed;
            }
            const bytes = std.mem.sliceAsBytes(verts);
            const dst: [*]u8 = @ptrCast(mapped.pData.?);
            @memcpy(dst[0..bytes.len], bytes);
            self.ctx.lpVtbl.Unmap(@ptrCast(self.ctx), @ptrCast(self.path_vb.?), 0);
        }

        pub fn drawScene(self: *Backend, scene: *const scene_mod.Scene) !void {
            self.last_scene_stats = scene.stats();
            self.last_draw_calls = scene.batches.items.len;

            const rtv = self.rtv orelse return;
            const dc = self.ctx;
            const cc = scene.clear_color;
            const ca = std.math.clamp(types.sanitizeFloat(cc.a, 1.0), 0.0, 1.0);
            const cr = std.math.clamp(types.sanitizeFloat(cc.r, 0.0), 0.0, 1.0);
            const cg = std.math.clamp(types.sanitizeFloat(cc.g, 0.0), 0.0, 1.0);
            const cb = std.math.clamp(types.sanitizeFloat(cc.b, 0.0), 0.0, 1.0);
            const clear_rgba = [4]f32{ cr * ca, cg * ca, cb * ca, ca };

            const rtvs = [_]?*ID3D11RenderTargetView{rtv};
            dc.lpVtbl.OMSetRenderTargets(@ptrCast(dc), 1, &rtvs, null);
            dc.lpVtbl.ClearRenderTargetView(@ptrCast(dc), rtv, &clear_rgba);

            const vp = [_]D3D11_VIEWPORT{.{
                .Width = @floatFromInt(self.width),
                .Height = @floatFromInt(self.height),
            }};
            const scissor = [_]RECT{.{ .left = 0, .top = 0, .right = @intCast(self.width), .bottom = @intCast(self.height) }};
            dc.lpVtbl.RSSetState(@ptrCast(dc), self.raster_state);
            dc.lpVtbl.RSSetViewports(@ptrCast(dc), 1, &vp);
            dc.lpVtbl.RSSetScissorRects(@ptrCast(dc), 1, &scissor);
            dc.lpVtbl.OMSetBlendState(@ptrCast(dc), self.blend_state, null, 0xFFFFFFFF);
            dc.lpVtbl.IASetPrimitiveTopology(@ptrCast(dc), D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);

            const samplers = [_]?*ID3D11SamplerState{self.sampler_state};
            dc.lpVtbl.PSSetSamplers(@ptrCast(dc), 0, 1, &samplers);

            // Stage and upload all active primitive streams once per frame.
            self.stage_quads.clearRetainingCapacity();
            for (scene.quads.items) |q| try self.stage_quads.append(self.allocator, shaders.QuadInstance.fromScene(q));
            try self.quad_buf.upload(self.device, dc, std.mem.sliceAsBytes(self.stage_quads.items), self.stage_quads.items.len);

            self.stage_shadows.clearRetainingCapacity();
            for (scene.shadows.items) |s| try self.stage_shadows.append(self.allocator, shaders.ShadowInstance.fromScene(s));
            try self.shadow_buf.upload(self.device, dc, std.mem.sliceAsBytes(self.stage_shadows.items), self.stage_shadows.items.len);

            self.stage_mono.clearRetainingCapacity();
            for (scene.monochrome_sprites.items) |m| try self.stage_mono.append(self.allocator, shaders.MonoSpriteInstance.fromScene(m));
            try self.mono_buf.upload(self.device, dc, std.mem.sliceAsBytes(self.stage_mono.items), self.stage_mono.items.len);

            self.stage_poly.clearRetainingCapacity();
            for (scene.polychrome_sprites.items) |p| try self.stage_poly.append(self.allocator, shaders.PolySpriteInstance.fromScene(p));
            try self.poly_buf.upload(self.device, dc, std.mem.sliceAsBytes(self.stage_poly.items), self.stage_poly.items.len);

            self.stage_underlines.clearRetainingCapacity();
            for (scene.underlines.items) |u| try self.stage_underlines.append(self.allocator, shaders.UnderlineInstance.fromScene(u));
            try self.underline_buf.upload(self.device, dc, std.mem.sliceAsBytes(self.stage_underlines.items), self.stage_underlines.items.len);

            try self.uploadPathVertices(scene.path_vertices.items);

            // Execute painter-order batches (pass batch.start via cbuffer base_instance because D3D11 SV_InstanceID always starts at 0).
            for (scene.batches.items) |batch| {
                if (batch.len == 0) continue;
                switch (batch.kind) {
                    .quads => {
                        try self.bindViewportCB(1, 1, batch.start);
                        self.bindInstanced(self.quad_shader, self.quad_buf.srv, null);
                        dc.lpVtbl.DrawInstanced(@ptrCast(dc), 6, batch.len, 0, 0);
                    },
                    .shadows => {
                        try self.bindViewportCB(1, 1, batch.start);
                        self.bindInstanced(self.shadow_shader, self.shadow_buf.srv, null);
                        dc.lpVtbl.DrawInstanced(@ptrCast(dc), 6, batch.len, 0, 0);
                    },
                    .monochrome_sprites => {
                        if (self.mono_atlas.srv == null) continue;
                        try self.bindViewportCB(self.mono_atlas.width, self.mono_atlas.height, batch.start);
                        self.bindInstanced(self.mono_shader, self.mono_buf.srv, self.mono_atlas.srv);
                        dc.lpVtbl.DrawInstanced(@ptrCast(dc), 6, batch.len, 0, 0);
                    },
                    .polychrome_sprites => {
                        if (self.poly_atlas.srv == null) continue;
                        try self.bindViewportCB(self.poly_atlas.width, self.poly_atlas.height, batch.start);
                        self.bindInstanced(self.poly_shader, self.poly_buf.srv, self.poly_atlas.srv);
                        dc.lpVtbl.DrawInstanced(@ptrCast(dc), 6, batch.len, 0, 0);
                    },
                    .underlines => {
                        try self.bindViewportCB(1, 1, batch.start);
                        self.bindInstanced(self.underline_shader, self.underline_buf.srv, null);
                        dc.lpVtbl.DrawInstanced(@ptrCast(dc), 6, batch.len, 0, 0);
                    },
                    .paths => {
                        if (self.path_vb == null) continue;
                        const p_start: usize = batch.start;
                        const p_end: usize = @min(scene.paths.items.len, p_start + batch.len);
                        dc.lpVtbl.IASetInputLayout(@ptrCast(dc), self.path_layout);
                        const vbs = [_]?*ID3D11Buffer{self.path_vb};
                        const strides = [_]UINT{@sizeOf(scene_mod.PathVertex)};
                        const offsets = [_]UINT{0};
                        dc.lpVtbl.IASetVertexBuffers(@ptrCast(dc), 0, 1, &vbs, &strides, &offsets);
                        dc.lpVtbl.VSSetShader(@ptrCast(dc), self.path_shader.vs, null, 0);
                        dc.lpVtbl.PSSetShader(@ptrCast(dc), self.path_shader.ps, null, 0);
                        const cbs = [_]?*ID3D11Buffer{self.path_cb};
                        dc.lpVtbl.VSSetConstantBuffers(@ptrCast(dc), 0, 1, &cbs);
                        dc.lpVtbl.PSSetConstantBuffers(@ptrCast(dc), 0, 1, &cbs);
                        const total_verts: u32 = @intCast(@min(scene.path_vertices.items.len, std.math.maxInt(u32)));
                        for (scene.paths.items[p_start..p_end]) |p| {
                            if (p.vertex_start >= total_verts) continue;
                            const draw_count = @min(p.vertex_count, total_verts - p.vertex_start);
                            if (draw_count < 3) continue;
                            const pu = shaders.PathUniforms{
                                .viewport_size = .{ @floatFromInt(self.width), @floatFromInt(self.height) },
                                .scale_factor = self.scale_factor,
                                .content_mask = .{
                                    types.sanitizeFloat(p.content_mask.bounds.origin.x, 0.0),
                                    types.sanitizeFloat(p.content_mask.bounds.origin.y, 0.0),
                                    types.sanitizeNonNeg(p.content_mask.bounds.size.width),
                                    types.sanitizeNonNeg(p.content_mask.bounds.size.height),
                                },
                                .color = .{
                                    std.math.clamp(types.sanitizeFloat(p.color.r, 0.0), 0.0, 1.0),
                                    std.math.clamp(types.sanitizeFloat(p.color.g, 0.0), 0.0, 1.0),
                                    std.math.clamp(types.sanitizeFloat(p.color.b, 0.0), 0.0, 1.0),
                                    std.math.clamp(types.sanitizeFloat(p.color.a, 0.0), 0.0, 1.0),
                                },
                            };
                            try self.updateConstantBuffer(self.path_cb, std.mem.asBytes(&pu));
                            dc.lpVtbl.Draw(@ptrCast(dc), draw_count, p.vertex_start);
                        }
                    },
                }
            }
        }

        fn bindViewportCB(self: *Backend, atlas_w: u32, atlas_h: u32, base_instance: u32) !void {
            const vu = shaders.ViewportUniforms{
                .viewport_size = .{ @floatFromInt(self.width), @floatFromInt(self.height) },
                .scale_factor = self.scale_factor,
                .atlas_size = .{ @floatFromInt(@max(1, atlas_w)), @floatFromInt(@max(1, atlas_h)) },
                .base_instance = base_instance,
            };
            try self.updateConstantBuffer(self.view_cb, std.mem.asBytes(&vu));
            const cbs = [_]?*ID3D11Buffer{self.view_cb};
            self.ctx.lpVtbl.VSSetConstantBuffers(@ptrCast(self.ctx), 0, 1, &cbs);
            self.ctx.lpVtbl.PSSetConstantBuffers(@ptrCast(self.ctx), 0, 1, &cbs);
        }

        fn bindInstanced(self: *Backend, pair: ShaderPair, inst_srv: ?*ID3D11ShaderResourceView, atlas_srv: ?*ID3D11ShaderResourceView) void {
            const dc = self.ctx;
            dc.lpVtbl.IASetInputLayout(@ptrCast(dc), null);
            dc.lpVtbl.VSSetShader(@ptrCast(dc), pair.vs, null, 0);
            dc.lpVtbl.PSSetShader(@ptrCast(dc), pair.ps, null, 0);
            const vs_srvs = [_]?*ID3D11ShaderResourceView{inst_srv};
            const ps_srvs = [_]?*ID3D11ShaderResourceView{ inst_srv, atlas_srv };
            dc.lpVtbl.VSSetShaderResources(@ptrCast(dc), 0, 1, &vs_srvs);
            dc.lpVtbl.PSSetShaderResources(@ptrCast(dc), 0, 2, &ps_srvs);
        }

        pub fn present(self: *Backend) !void {
            const hr = self.swap_chain.lpVtbl.Present(@ptrCast(self.swap_chain), 1, 0);
            if (hr == DXGI_ERROR_DEVICE_REMOVED or hr == DXGI_ERROR_DEVICE_RESET) {
                return error.DeviceLost;
            }
            if (hr < 0) return error.D3D11PresentFailed;
            self.frames_presented += 1;
        }

        pub fn stats(self: *const Backend) gpu_mod.FrameStats {
            return .{
                .frame_index = self.frames_presented,
                .draw_calls = self.last_draw_calls,
                .primitives = self.last_scene_stats.totalPrimitives(),
                .atlas_uploads = self.atlas_uploads,
            };
        }

        fn resizeVTable(ptr: *anyopaque, width: u32, height: u32, scale_factor: f32) !void {
            const self: *Backend = @ptrCast(@alignCast(ptr));
            return self.resize(width, height, scale_factor);
        }
        fn uploadAtlasVTable(ptr: *anyopaque, upload: gpu_mod.AtlasUpload) !void {
            const self: *Backend = @ptrCast(@alignCast(ptr));
            return self.uploadAtlas(upload);
        }
        fn drawSceneVTable(ptr: *anyopaque, scene: *const scene_mod.Scene) !void {
            const self: *Backend = @ptrCast(@alignCast(ptr));
            return self.drawScene(scene);
        }
        fn presentVTable(ptr: *anyopaque) !void {
            const self: *Backend = @ptrCast(@alignCast(ptr));
            return self.present();
        }
        fn statsVTable(ptr: *anyopaque) gpu_mod.FrameStats {
            const self: *Backend = @ptrCast(@alignCast(ptr));
            return self.stats();
        }
    };

    fn createConstantBuffer(device: *ID3D11Device, byte_width: u32) !*ID3D11Buffer {
        const desc = D3D11_BUFFER_DESC{
            .ByteWidth = byte_width,
            .Usage = D3D11_USAGE_DYNAMIC,
            .BindFlags = D3D11_BIND_CONSTANT_BUFFER,
            .CPUAccessFlags = D3D11_CPU_ACCESS_WRITE,
        };
        var buf: ?*ID3D11Buffer = null;
        if (device.lpVtbl.CreateBuffer(@ptrCast(device), &desc, null, &buf) < 0 or buf == null) {
            return error.D3D11CreateBufferFailed;
        }
        return buf.?;
    }

    fn compileHlsl(src: []const u8, name: [*:0]const u8, entry: [*:0]const u8, target: [*:0]const u8) !*ID3DBlob {
        var blob: ?*ID3DBlob = null;
        var err_blob: ?*ID3DBlob = null;
        const hr = D3DCompile(src.ptr, src.len, name, null, null, entry, target, 0, 0, &blob, &err_blob);
        if (err_blob) |eb| eb.release();
        if (hr < 0 or blob == null) return error.D3D11ShaderCompileFailed;
        return blob.?;
    }

    fn compileShaderPairWithVsBlob(device: *ID3D11Device, src: []const u8, name: [*:0]const u8) !struct { pair: ShaderPair, vs_blob: *ID3DBlob } {
        const vs_blob = try compileHlsl(src, name, "vs_main", "vs_5_0");
        errdefer vs_blob.release();
        const ps_blob = try compileHlsl(src, name, "ps_main", "ps_5_0");
        defer ps_blob.release();

        var vs: ?*ID3D11VertexShader = null;
        if (device.lpVtbl.CreateVertexShader(
            @ptrCast(device),
            vs_blob.lpVtbl.GetBufferPointer(@ptrCast(vs_blob)),
            vs_blob.lpVtbl.GetBufferSize(@ptrCast(vs_blob)),
            null,
            &vs,
        ) < 0 or vs == null) return error.D3D11CreateShaderFailed;

        var ps: ?*ID3D11PixelShader = null;
        if (device.lpVtbl.CreatePixelShader(
            @ptrCast(device),
            ps_blob.lpVtbl.GetBufferPointer(@ptrCast(ps_blob)),
            ps_blob.lpVtbl.GetBufferSize(@ptrCast(ps_blob)),
            null,
            &ps,
        ) < 0 or ps == null) {
            vs.?.release();
            return error.D3D11CreateShaderFailed;
        }
        return .{ .pair = .{ .vs = vs, .ps = ps }, .vs_blob = vs_blob };
    }

    fn compileShaderPair(device: *ID3D11Device, src: []const u8, name: [*:0]const u8) !ShaderPair {
        const res = try compileShaderPairWithVsBlob(device, src, name);
        res.vs_blob.release();
        return res.pair;
    }

    // ------------------------------------------------------------------------
    // Win32 Window, 0%-Idle-CPU GetMessageW Loop, Input & IME Translation
    // ------------------------------------------------------------------------

    fn cursorResourceId(style: types.CursorStyle) usize {
        return switch (style) {
            .arrow => IDC_ARROW,
            .pointer => IDC_HAND,
            .ibeam => IDC_IBEAM,
            .resize_ew => IDC_SIZEWE,
            .resize_ns => IDC_SIZENS,
        };
    }

    const WindowState = struct {
        allocator: std.mem.Allocator,
        hwnd: HWND,
        d3d: ?Backend,
        scale_factor: f32,
        custom_titlebar: bool,
        chrome_hit_test: ?ChromeHitTestCallback,
        userdata: *anyopaque,
        callback: FrameCallback,
        high_surrogate: u16 = 0,
        cursor_style: types.CursorStyle = .arrow,
        captured_buttons: u8 = 0,
        tracking_mouse_leave: bool = false,
        closed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

        const control_vtable = types.WindowControlVTable{
            .minimize = minimizeVTable,
            .toggle_maximize = toggleMaximizeVTable,
            .close = closeVTable,
            .set_cursor = setCursorVTable,
            .request_redraw = requestRedrawVTable,
        };

        pub fn windowHandle(self: *WindowState) types.WindowHandle {
            return .{
                .ptr = self,
                .vtable = &control_vtable,
            };
        }

        fn minimizeVTable(ptr: *anyopaque) void {
            const self: *WindowState = @ptrCast(@alignCast(ptr));
            _ = ShowWindow(self.hwnd, SW_MINIMIZE);
        }

        fn toggleMaximizeVTable(ptr: *anyopaque) void {
            const self: *WindowState = @ptrCast(@alignCast(ptr));
            _ = ShowWindow(self.hwnd, if (IsZoomed(self.hwnd) != 0) SW_RESTORE else SW_MAXIMIZE);
        }

        fn closeVTable(ptr: *anyopaque) void {
            const self: *WindowState = @ptrCast(@alignCast(ptr));
            _ = PostMessageW(self.hwnd, WM_CLOSE, 0, 0);
        }

        fn setCursorVTable(ptr: *anyopaque, style: types.CursorStyle) void {
            const self: *WindowState = @ptrCast(@alignCast(ptr));
            const changed = (self.cursor_style != style);
            self.cursor_style = style;
            if (changed) {
                _ = SetCursor(LoadCursorW(null, cursorResourceId(style)));
            }
        }

        fn requestRedrawVTable(ptr: *anyopaque) void {
            const self: *WindowState = @ptrCast(@alignCast(ptr));
            if (self.closed.load(.acquire)) return;
            // PostMessageW is thread-safe per Win32 spec and wakes GetMessageW from 0% idle sleep.
            _ = PostMessageW(self.hwnd, WM_APP_WAKE, 0, 0);
        }

        fn recoverDevice(self: *WindowState) void {
            var mono_buf: std.ArrayList(u8) = .empty;
            var mono_w: u32 = 0;
            var mono_h: u32 = 0;
            var poly_buf: std.ArrayList(u8) = .empty;
            var poly_w: u32 = 0;
            var poly_h: u32 = 0;
            defer mono_buf.deinit(self.allocator);
            defer poly_buf.deinit(self.allocator);

            if (self.d3d) |*old| {
                mono_buf = old.mono_shadow;
                mono_w = old.mono_shadow_w;
                mono_h = old.mono_shadow_h;
                old.mono_shadow = .empty;
                poly_buf = old.poly_shadow;
                poly_w = old.poly_shadow_w;
                poly_h = old.poly_shadow_h;
                old.poly_shadow = .empty;
                old.deinit();
                self.d3d = null;
            }

            var rc: RECT = .{ .left = 0, .top = 0, .right = 1, .bottom = 1 };
            _ = GetClientRect(self.hwnd, &rc);
            const pw: u32 = @max(1, @as(u32, @intCast(@max(1, rc.right - rc.left))));
            const ph: u32 = @max(1, @as(u32, @intCast(@max(1, rc.bottom - rc.top))));
            var fresh = Backend.init(self.allocator, self.hwnd, pw, ph, self.scale_factor) catch return;
            if (mono_buf.items.len > 0 and mono_w > 0 and mono_h > 0) {
                fresh.uploadAtlas(.{
                    .kind = .monochrome,
                    .generation = 0,
                    .width = mono_w,
                    .height = mono_h,
                    .pixels = mono_buf.items,
                }) catch {};
            }
            if (poly_buf.items.len > 0 and poly_w > 0 and poly_h > 0) {
                fresh.uploadAtlas(.{
                    .kind = .polychrome,
                    .generation = 0,
                    .width = poly_w,
                    .height = poly_h,
                    .pixels = poly_buf.items,
                }) catch {};
            }
            self.d3d = fresh;
            _ = InvalidateRect(self.hwnd, null, 0);
        }

        fn dispatch(self: *WindowState, event: ?types.InputEvent) void {
            if (self.d3d == null) self.recoverDevice();
            const d3d_ptr = &(self.d3d orelse return);
            const needs_repaint = self.callback(self.userdata, d3d_ptr.gpu(), self.windowHandle(), event) catch |err| {
                if (err == error.DeviceLost or err == error.D3D11MapFailed) {
                    self.recoverDevice();
                }
                return;
            };
            if (needs_repaint) {
                _ = InvalidateRect(self.hwnd, null, 0);
            }
        }

        fn beginButtonCapture(self: *WindowState, bit: u8) void {
            if (self.captured_buttons == 0) _ = SetCapture(self.hwnd);
            self.captured_buttons |= bit;
        }

        fn endButtonCapture(self: *WindowState, bit: u8) void {
            self.captured_buttons &= ~bit;
            if (self.captured_buttons == 0) _ = ReleaseCapture();
        }
    };

    fn enableDpiAwareness() void {
        // Prefer Per-Monitor v2 if available on Win10+, fallback to Vista SetProcessDPIAware().
        if (GetModuleHandleW(std.unicode.utf8ToUtf16LeStringLiteral("user32.dll"))) |u32_mod| {
            const FnType = *const fn (isize) callconv(.winapi) BOOL;
            if (GetProcAddress(u32_mod, "SetProcessDpiAwarenessContext")) |raw| {
                const set_ctx: FnType = @ptrCast(@alignCast(raw));
                if (set_ctx(-4) != 0) return; // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2
            }
        }
        _ = SetProcessDPIAware();
    }

    fn enableDarkTitlebar(hwnd: HWND) void {
        const dwm = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("dwmapi.dll")) orelse return;
        const FnType = *const fn (HWND, DWORD, *const anyopaque, DWORD) callconv(.winapi) HRESULT;
        const raw = GetProcAddress(dwm, "DwmSetWindowAttribute") orelse return;
        const set_attr: FnType = @ptrCast(@alignCast(raw));
        const enabled: BOOL = 1;
        _ = set_attr(hwnd, 20, &enabled, @sizeOf(BOOL)); // DWMWA_USE_IMMERSIVE_DARK_MODE
    }

    fn enableCustomTitlebarFrame(hwnd: HWND) void {
        const dwm = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("dwmapi.dll")) orelse return;
        const MARGINS = extern struct { cxLeftWidth: INT, cxRightWidth: INT, cyTopHeight: INT, cyBottomHeight: INT };
        const FnType = *const fn (HWND, *const MARGINS) callconv(.winapi) HRESULT;
        const raw = GetProcAddress(dwm, "DwmExtendFrameIntoClientArea") orelse return;
        const extend_fn: FnType = @ptrCast(@alignCast(raw));
        // 1px top glass extension preserves native Windows 11 rounded corners and drop shadow
        // while WM_NCCALCSIZE removes the redundant system caption bar.
        const margins = MARGINS{ .cxLeftWidth = 0, .cxRightWidth = 0, .cyTopHeight = 1, .cyBottomHeight = 0 };
        _ = extend_fn(hwnd, &margins);
    }

    fn queryWindowDpi(hwnd: HWND) UINT {
        // Prefer Win10+ per-monitor GetDpiForWindow for accurate multi-monitor HiDPI scaling.
        if (GetModuleHandleW(std.unicode.utf8ToUtf16LeStringLiteral("user32.dll"))) |u32_mod| {
            const FnType = *const fn (HWND) callconv(.winapi) UINT;
            if (GetProcAddress(u32_mod, "GetDpiForWindow")) |raw| {
                const get_dpi: FnType = @ptrCast(@alignCast(raw));
                const dpi = get_dpi(hwnd);
                if (dpi >= 48 and dpi <= 960) return dpi;
            }
        }
        const hdc = GetDC(hwnd) orelse return 96;
        defer _ = ReleaseDC(hwnd, hdc);
        const dpi = GetDeviceCaps(hdc, LOGPIXELSX);
        if (dpi <= 0) return 96;
        return @intCast(dpi);
    }

    fn getSystemMetricsForDpi(nIndex: INT, dpi: UINT) INT {
        if (GetModuleHandleW(std.unicode.utf8ToUtf16LeStringLiteral("user32.dll"))) |u32_mod| {
            const FnType = *const fn (INT, UINT) callconv(.winapi) INT;
            if (GetProcAddress(u32_mod, "GetSystemMetricsForDpi")) |raw| {
                const get_metrics_dpi: FnType = @ptrCast(@alignCast(raw));
                return get_metrics_dpi(nIndex, dpi);
            }
        }
        return GetSystemMetrics(nIndex);
    }

    fn queryScaleFactor(hwnd: HWND) f32 {
        return @as(f32, @floatFromInt(queryWindowDpi(hwnd))) / 96.0;
    }

    fn queryModifiers() types.KeyModifiers {
        return .{
            .shift = (GetKeyState(VK_SHIFT) & @as(i16, -32768)) != 0,
            .ctrl = (GetKeyState(VK_CONTROL) & @as(i16, -32768)) != 0,
            .alt = (GetKeyState(VK_MENU) & @as(i16, -32768)) != 0,
            .meta = ((GetKeyState(VK_LWIN) | GetKeyState(VK_RWIN)) & @as(i16, -32768)) != 0,
        };
    }

    inline fn lparamPoint(lp: LPARAM, scale: f32) types.Point {
        const raw: usize = @bitCast(lp);
        const sx: i16 = @bitCast(@as(u16, @truncate(raw & 0xFFFF)));
        const sy: i16 = @bitCast(@as(u16, @truncate((raw >> 16) & 0xFFFF)));
        const inv = if (scale > 0.0) (1.0 / scale) else 1.0;
        return .{
            .x = @as(f32, @floatFromInt(sx)) * inv,
            .y = @as(f32, @floatFromInt(sy)) * inv,
        };
    }

    fn mapVirtualKey(vk: u32) struct { key: types.Key, cp: u21 } {
        return switch (vk) {
            VK_RETURN => .{ .key = .enter, .cp = 0 },
            VK_TAB => .{ .key = .tab, .cp = 0 },
            VK_BACK => .{ .key = .backspace, .cp = 0 },
            VK_DELETE => .{ .key = .delete, .cp = 0 },
            VK_ESCAPE => .{ .key = .escape, .cp = 0 },
            VK_LEFT => .{ .key = .left, .cp = 0 },
            VK_RIGHT => .{ .key = .right, .cp = 0 },
            VK_UP => .{ .key = .up, .cp = 0 },
            VK_DOWN => .{ .key = .down, .cp = 0 },
            VK_HOME => .{ .key = .home, .cp = 0 },
            VK_END => .{ .key = .end, .cp = 0 },
            VK_PRIOR => .{ .key = .page_up, .cp = 0 },
            VK_NEXT => .{ .key = .page_down, .cp = 0 },
            VK_SPACE => .{ .key = .space, .cp = ' ' },
            VK_F1...VK_F12 => .{ .key = @enumFromInt(@intFromEnum(types.Key.f1) + @as(u16, @intCast(vk - VK_F1))), .cp = 0 },
            'A'...'Z' => .{ .key = .char, .cp = @intCast(vk + ('a' - 'A')) },
            '0'...'9' => .{ .key = .char, .cp = @intCast(vk) },
            else => .{ .key = .unknown, .cp = 0 },
        };
    }

    fn dispatchImeString(st: *WindowState, hwnd: HWND, flag: DWORD, is_commit: bool) void {
        const himc = ImmGetContext(hwnd) orelse return;
        defer _ = ImmReleaseContext(hwnd, himc);
        const byte_len = ImmGetCompositionStringW(himc, flag, null, 0);
        if (byte_len <= 0) {
            if (!is_commit) st.dispatch(.{ .ime_preedit = "" });
            return;
        }
        const u16_count: usize = @intCast(@divTrunc(byte_len, 2));
        if (u16_count == 0) {
            if (!is_commit) st.dispatch(.{ .ime_preedit = "" });
            return;
        }
        const wide = st.allocator.alloc(u16, u16_count) catch return;
        defer st.allocator.free(wide);
        const got = ImmGetCompositionStringW(himc, flag, wide.ptr, @intCast(byte_len));
        if (got <= 0) {
            if (!is_commit) st.dispatch(.{ .ime_preedit = "" });
            return;
        }
        const actual_u16: usize = @min(u16_count, @as(usize, @intCast(@divTrunc(got, 2))));
        const utf8 = utf16LeLossyToUtf8Alloc(st.allocator, wide[0..actual_u16]) catch return;
        defer st.allocator.free(utf8);
        if (is_commit) {
            st.dispatch(.{ .ime_commit = utf8 });
        } else {
            st.dispatch(.{ .ime_preedit = utf8 });
        }
    }

    fn wndProc(hwnd_opt: ?HWND, msg: UINT, wp: WPARAM, lp: LPARAM) callconv(.winapi) LRESULT {
        const hwnd = hwnd_opt orelse return DefWindowProcW(hwnd_opt, msg, wp, lp);
        const raw_ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA);
        const st: ?*WindowState = if (raw_ptr != 0) @ptrFromInt(@as(usize, @bitCast(raw_ptr))) else null;

        if (st) |s| {
            switch (msg) {
                WM_ERASEBKGND => return 1,
                WM_NCCALCSIZE => {
                    if (s.custom_titlebar and wp != 0) {
                        if (IsZoomed(hwnd) != 0) {
                            const rect_ptr: *RECT = @ptrFromInt(@as(usize, @bitCast(lp)));
                            const dpi = queryWindowDpi(hwnd);
                            const pad_border = getSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
                            const pad_x = getSystemMetricsForDpi(SM_CXFRAME, dpi) + pad_border;
                            const pad_y = getSystemMetricsForDpi(SM_CYFRAME, dpi) + pad_border;
                            rect_ptr.left += pad_x;
                            rect_ptr.top += pad_y;
                            rect_ptr.right -= pad_x;
                            rect_ptr.bottom -= pad_y;
                        }
                        return 0;
                    }
                },
                WM_NCHITTEST => {
                    if (s.custom_titlebar) {
                        var wr: RECT = undefined;
                        if (GetWindowRect(hwnd, &wr) != 0) {
                            const raw_lp: usize = @bitCast(lp);
                            const sx: i32 = @as(i16, @bitCast(@as(u16, @truncate(raw_lp & 0xFFFF))));
                            const sy: i32 = @as(i16, @bitCast(@as(u16, @truncate((raw_lp >> 16) & 0xFFFF))));
                            const rx = sx - wr.left;
                            const ry = sy - wr.top;
                            const w = wr.right - wr.left;
                            const h = wr.bottom - wr.top;
                            const border: i32 = @max(5, @as(i32, @intFromFloat(@ceil(6.0 * s.scale_factor))));

                            if (IsZoomed(hwnd) == 0) {
                                const on_left = rx < border;
                                const on_right = rx >= w - border;
                                const on_top = ry < border;
                                const on_bottom = ry >= h - border;
                                if (on_top and on_left) return HTTOPLEFT;
                                if (on_top and on_right) return HTTOPRIGHT;
                                if (on_bottom and on_left) return HTBOTTOMLEFT;
                                if (on_bottom and on_right) return HTBOTTOMRIGHT;
                                if (on_left) return HTLEFT;
                                if (on_right) return HTRIGHT;
                                if (on_top) return HTTOP;
                                if (on_bottom) return HTBOTTOM;
                            }

                            var pt = POINT{ .x = sx, .y = sy };
                            if (ScreenToClient(hwnd, &pt) != 0) {
                                const inv = if (std.math.isFinite(s.scale_factor) and s.scale_factor > 0.0) (1.0 / s.scale_factor) else 1.0;
                                const logical_pos = types.Point{
                                    .x = @as(f32, @floatFromInt(pt.x)) * inv,
                                    .y = @as(f32, @floatFromInt(pt.y)) * inv,
                                };
                                const hit: types.ChromeHit = if (s.chrome_hit_test) |hit_fn|
                                    hit_fn(s.userdata, logical_pos)
                                else
                                    .client;
                                return mapChromeHit(hit);
                            }
                            return HTCLIENT;
                        }
                    }
                },
                WM_PAINT => {
                    var ps: PAINTSTRUCT = undefined;
                    _ = BeginPaint(hwnd, &ps);
                    s.dispatch(null);
                    _ = EndPaint(hwnd, &ps);
                    return 0;
                },
                WM_SIZE => {
                    if (wp == 1) return 0; // SIZE_MINIMIZED
                    const phys_w: u32 = @max(1, @as(u32, @truncate(@as(usize, @bitCast(lp)) & 0xFFFF)));
                    const phys_h: u32 = @max(1, @as(u32, @truncate((@as(usize, @bitCast(lp)) >> 16) & 0xFFFF)));
                    if (s.d3d) |*d3d| {
                        d3d.resize(phys_w, phys_h, s.scale_factor) catch |err| {
                            if (err == error.DeviceLost) s.recoverDevice();
                        };
                    }
                    s.dispatch(.{ .resize = .{
                        .size = .{
                            .width = @as(f32, @floatFromInt(phys_w)) / s.scale_factor,
                            .height = @as(f32, @floatFromInt(phys_h)) / s.scale_factor,
                        },
                        .scale_factor = s.scale_factor,
                    } });
                    _ = InvalidateRect(hwnd, null, 0);
                    return 0;
                },
                WM_DPICHANGED => {
                    const new_dpi: u32 = @truncate(wp & 0xFFFF);
                    if (new_dpi > 0) s.scale_factor = @as(f32, @floatFromInt(new_dpi)) / 96.0;
                    if (lp != 0) {
                        const sug: *const RECT = @ptrFromInt(@as(usize, @bitCast(lp)));
                        _ = SetWindowPos(
                            hwnd,
                            null,
                            sug.left,
                            sug.top,
                            @max(1, sug.right - sug.left),
                            @max(1, sug.bottom - sug.top),
                            SWP_NOZORDER | SWP_NOACTIVATE,
                        );
                    }
                    const needs_manual_sync = if (s.d3d) |d3d| (d3d.scale_factor != s.scale_factor) else true;
                    if (needs_manual_sync) {
                        var rc: RECT = undefined;
                        if (GetClientRect(hwnd, &rc) != 0) {
                            const pw: u32 = @max(1, @as(u32, @intCast(@max(1, rc.right - rc.left))));
                            const ph: u32 = @max(1, @as(u32, @intCast(@max(1, rc.bottom - rc.top))));
                            if (s.d3d) |*d3d| {
                                d3d.resize(pw, ph, s.scale_factor) catch |err| {
                                    if (err == error.DeviceLost) s.recoverDevice();
                                };
                            }
                            s.dispatch(.{ .resize = .{
                                .size = .{
                                    .width = @as(f32, @floatFromInt(pw)) / s.scale_factor,
                                    .height = @as(f32, @floatFromInt(ph)) / s.scale_factor,
                                },
                                .scale_factor = s.scale_factor,
                            } });
                        }
                        _ = InvalidateRect(hwnd, null, 0);
                    }
                    return 0;
                },
                WM_MOUSEMOVE => {
                    if (!s.tracking_mouse_leave) {
                        var tme = TRACKMOUSEEVENT{ .dwFlags = TME_LEAVE, .hwndTrack = hwnd };
                        if (TrackMouseEvent(&tme) != 0) s.tracking_mouse_leave = true;
                    }
                    s.dispatch(.{ .mouse_move = .{ .pos = lparamPoint(lp, s.scale_factor), .modifiers = queryModifiers() } });
                    return 0;
                },
                WM_MOUSELEAVE => {
                    s.tracking_mouse_leave = false;
                    s.dispatch(.{ .mouse_move = .{ .pos = .{ .x = -1.0, .y = -1.0 }, .modifiers = queryModifiers() } });
                    return 0;
                },
                WM_LBUTTONDOWN => {
                    s.beginButtonCapture(1);
                    s.dispatch(.{ .mouse_down = .{ .pos = lparamPoint(lp, s.scale_factor), .button = .left, .click_count = 1, .modifiers = queryModifiers() } });
                    return 0;
                },
                WM_LBUTTONDBLCLK => {
                    s.beginButtonCapture(1);
                    s.dispatch(.{ .mouse_down = .{ .pos = lparamPoint(lp, s.scale_factor), .button = .left, .click_count = 2, .modifiers = queryModifiers() } });
                    return 0;
                },
                WM_LBUTTONUP => {
                    s.endButtonCapture(1);
                    s.dispatch(.{ .mouse_up = .{ .pos = lparamPoint(lp, s.scale_factor), .button = .left, .modifiers = queryModifiers() } });
                    return 0;
                },
                WM_RBUTTONDOWN => {
                    s.beginButtonCapture(2);
                    s.dispatch(.{ .mouse_down = .{ .pos = lparamPoint(lp, s.scale_factor), .button = .right, .click_count = 1, .modifiers = queryModifiers() } });
                    return 0;
                },
                WM_RBUTTONUP => {
                    s.endButtonCapture(2);
                    s.dispatch(.{ .mouse_up = .{ .pos = lparamPoint(lp, s.scale_factor), .button = .right, .modifiers = queryModifiers() } });
                    return 0;
                },
                WM_MBUTTONDOWN => {
                    s.beginButtonCapture(4);
                    s.dispatch(.{ .mouse_down = .{ .pos = lparamPoint(lp, s.scale_factor), .button = .middle, .click_count = 1, .modifiers = queryModifiers() } });
                    return 0;
                },
                WM_MBUTTONUP => {
                    s.endButtonCapture(4);
                    s.dispatch(.{ .mouse_up = .{ .pos = lparamPoint(lp, s.scale_factor), .button = .middle, .modifiers = queryModifiers() } });
                    return 0;
                },
                WM_CAPTURECHANGED => {
                    s.captured_buttons = 0;
                    return 0;
                },
                WM_MOUSEWHEEL, WM_MOUSEHWHEEL => {
                    const delta_raw: i16 = @bitCast(@as(u16, @truncate((wp >> 16) & 0xFFFF)));
                    const delta_px = (@as(f32, @floatFromInt(delta_raw)) / 120.0) * 48.0;
                    const raw_lp: usize = @bitCast(lp);
                    var pt = POINT{
                        .x = @as(i16, @bitCast(@as(u16, @truncate(raw_lp & 0xFFFF)))),
                        .y = @as(i16, @bitCast(@as(u16, @truncate((raw_lp >> 16) & 0xFFFF)))),
                    };
                    _ = ScreenToClient(hwnd, &pt);
                    const inv = if (s.scale_factor > 0.0) 1.0 / s.scale_factor else 1.0;
                    s.dispatch(.{ .scroll_wheel = .{
                        .pos = .{ .x = @as(f32, @floatFromInt(pt.x)) * inv, .y = @as(f32, @floatFromInt(pt.y)) * inv },
                        .delta_x = if (msg == WM_MOUSEHWHEEL) delta_px else 0.0,
                        .delta_y = if (msg == WM_MOUSEWHEEL) -delta_px else 0.0,
                        .modifiers = queryModifiers(),
                    } });
                    return 0;
                },
                WM_KEYDOWN => {
                    const mapped = mapVirtualKey(@truncate(wp));
                    if (mapped.key != .unknown) {
                        s.dispatch(.{ .key_down = .{
                            .key = mapped.key,
                            .codepoint = mapped.cp,
                            .modifiers = queryModifiers(),
                        } });
                    }
                    return 0;
                },
                WM_SYSKEYDOWN => {
                    // Forward all system keys to DefWindowProcW so Alt+F4, Alt+Space, and F10 work natively.
                    const mapped = mapVirtualKey(@truncate(wp));
                    if (mapped.key != .unknown) {
                        s.dispatch(.{ .key_down = .{
                            .key = mapped.key,
                            .codepoint = mapped.cp,
                            .modifiers = queryModifiers(),
                        } });
                    }
                    return DefWindowProcW(hwnd_opt, msg, wp, lp);
                },
                WM_SYSCHAR => {
                    // Keep Alt+Space opening the Win32 system menu; suppress default beep on other Alt+keys.
                    if (wp == VK_SPACE) return DefWindowProcW(hwnd_opt, msg, wp, lp);
                    return 0;
                },
                WM_CHAR => {
                    const unit: u16 = @truncate(wp & 0xFFFF);
                    if (unit >= 0xD800 and unit <= 0xDBFF) {
                        s.high_surrogate = unit;
                        return 0;
                    }
                    var cp: u21 = 0;
                    if (unit >= 0xDC00 and unit <= 0xDFFF) {
                        if (s.high_surrogate != 0) {
                            const hi: u21 = s.high_surrogate - 0xD800;
                            const lo: u21 = unit - 0xDC00;
                            cp = 0x10000 + ((hi << 10) | lo);
                            s.high_surrogate = 0;
                        }
                    } else {
                        s.high_surrogate = 0;
                        if (unit >= 0x20 and unit != 0x7F) cp = unit;
                    }
                    if (cp != 0) {
                        var utf8_buf: [4]u8 = undefined;
                        if (std.unicode.utf8Encode(cp, &utf8_buf)) |n| {
                            s.dispatch(.{ .text_input = utf8_buf[0..n] });
                        } else |_| {}
                    }
                    return 0;
                },
                WM_IME_COMPOSITION => {
                    const raw_lp: usize = @bitCast(lp);
                    const flags: DWORD = @truncate(raw_lp);
                    if (flags == 0) {
                        s.dispatch(.{ .ime_preedit = "" });
                        return 0;
                    }
                    if ((flags & GCS_COMPSTR) != 0) dispatchImeString(s, hwnd, GCS_COMPSTR, false);
                    if ((flags & GCS_RESULTSTR) != 0) {
                        dispatchImeString(s, hwnd, GCS_RESULTSTR, true);
                        // Do NOT forward GCS_RESULTSTR to DefWindowProcW, which would synthesize
                        // duplicate WM_IME_CHAR -> WM_CHAR events for the already-committed string.
                        return 0;
                    }
                    // Strip GCS_COMPSTR so the default IME window does not draw a duplicate floating preedit.
                    return DefWindowProcW(hwnd_opt, msg, wp, @bitCast(raw_lp & ~@as(usize, GCS_COMPSTR)));
                },
                WM_IME_ENDCOMPOSITION => {
                    s.dispatch(.{ .ime_preedit = "" });
                    return DefWindowProcW(hwnd_opt, msg, wp, lp);
                },
                WM_SETFOCUS => {
                    s.dispatch(.{ .focus_changed = true });
                    return 0;
                },
                WM_KILLFOCUS => {
                    s.dispatch(.{ .focus_changed = false });
                    return 0;
                },
                WM_SETCURSOR => {
                    if ((lp & 0xFFFF) == HTCLIENT) {
                        _ = SetCursor(LoadCursorW(null, cursorResourceId(s.cursor_style)));
                        return 1;
                    }
                },
                WM_APP_WAKE => {
                    _ = InvalidateRect(hwnd, null, 0);
                    return 0;
                },
                WM_CLOSE => {
                    _ = DestroyWindow(hwnd);
                    return 0;
                },
                WM_DESTROY => {
                    s.closed.store(true, .release);
                    PostQuitMessage(0);
                    return 0;
                },
                else => {},
            }
        }
        return DefWindowProcW(hwnd_opt, msg, wp, lp);
    }

    pub fn run(
        allocator: std.mem.Allocator,
        config: WindowConfig,
        userdata: *anyopaque,
        callback: FrameCallback,
    ) !void {
        enableDpiAwareness();

        const hinst: ?HINSTANCE = @ptrCast(GetModuleHandleW(null));
        const class_name = std.unicode.utf8ToUtf16LeStringLiteral("ZgpuiWin32WindowClass");
        const wc = WNDCLASSEXW{
            .style = CS_HREDRAW | CS_VREDRAW | CS_DBLCLKS,
            .lpfnWndProc = wndProc,
            .hInstance = hinst,
            .hCursor = LoadCursorW(null, IDC_ARROW),
            .lpszClassName = class_name,
        };
        if (RegisterClassExW(&wc) == 0 and GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
            return error.Win32RegisterClassFailed;
        }

        const title_w = try std.unicode.utf8ToUtf16LeAllocZ(allocator, config.title);
        defer allocator.free(title_w);

        var rect = RECT{ .left = 0, .top = 0, .right = @intCast(@max(1, config.width)), .bottom = @intCast(@max(1, config.height)) };
        _ = AdjustWindowRectEx(&rect, WS_OVERLAPPEDWINDOW, 0, 0);

        const hwnd = CreateWindowExW(
            0,
            class_name,
            title_w.ptr,
            WS_OVERLAPPEDWINDOW,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            rect.right - rect.left,
            rect.bottom - rect.top,
            null,
            null,
            hinst,
            null,
        ) orelse return error.Win32CreateWindowFailed;
        errdefer _ = DestroyWindow(hwnd);

        if (config.dark_titlebar) enableDarkTitlebar(hwnd);
        if (config.custom_titlebar) enableCustomTitlebarFrame(hwnd);

        const scale = queryScaleFactor(hwnd);
        const scr_w = GetSystemMetrics(SM_CXSCREEN);
        const scr_h = GetSystemMetrics(SM_CYSCREEN);
        const target_phys_w: INT = @intFromFloat(@round(@as(f32, @floatFromInt(@max(1, config.width))) * scale));
        const target_phys_h: INT = @intFromFloat(@round(@as(f32, @floatFromInt(@max(1, config.height))) * scale));
        const clamped_w = if (scr_w > 640) @min(target_phys_w, scr_w - 64) else target_phys_w;
        const clamped_h = if (scr_h > 480) @min(target_phys_h, scr_h - 80) else target_phys_h;

        var state = WindowState{
            .allocator = allocator,
            .hwnd = hwnd,
            .d3d = try Backend.init(allocator, hwnd, @max(1, @as(u32, @intCast(clamped_w))), @max(1, @as(u32, @intCast(clamped_h))), scale),
            .scale_factor = scale,
            .custom_titlebar = config.custom_titlebar,
            .chrome_hit_test = config.chrome_hit_test,
            .userdata = userdata,
            .callback = callback,
            .cursor_style = .arrow,
        };
        defer if (state.d3d) |*d3d| d3d.deinit();
        _ = SetWindowLongPtrW(hwnd, GWLP_USERDATA, @bitCast(@intFromPtr(&state)));
        defer _ = SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);

        // Apply HiDPI physical dimensions and trigger WM_NCCALCSIZE so custom_titlebar takes effect cleanly.
        _ = SetWindowPos(hwnd, null, 0, 0, clamped_w, clamped_h, SWP_NOMOVE | SWP_NOZORDER | SWP_FRAMECHANGED);

        var client: RECT = .{ .left = 0, .top = 0, .right = clamped_w, .bottom = clamped_h };
        _ = GetClientRect(hwnd, &client);
        const phys_w: u32 = @max(1, @as(u32, @intCast(@max(1, client.right - client.left))));
        const phys_h: u32 = @max(1, @as(u32, @intCast(@max(1, client.bottom - client.top))));
        if (state.d3d) |*d3d| try d3d.resize(phys_w, phys_h, scale);

        // Initial resize notification + first paint.
        state.dispatch(.{ .resize = .{
            .size = .{
                .width = @as(f32, @floatFromInt(phys_w)) / scale,
                .height = @as(f32, @floatFromInt(phys_h)) / scale,
            },
            .scale_factor = scale,
        } });

        _ = ShowWindow(hwnd, SW_SHOW);
        _ = UpdateWindow(hwnd);

        // Event-driven 0%-idle-CPU message pump: blocks in kernel until an input/paint message arrives.
        var msg: MSG = undefined;
        while (GetMessageW(&msg, null, 0, 0) > 0) {
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        }
        state.closed.store(true, .release);
        if (config.on_shutdown) |cb| cb(userdata);
    }

    pub fn getClipboardText(allocator: std.mem.Allocator) !?[]u8 {
        if (OpenClipboard(GetActiveWindow()) == 0) return null;
        defer _ = CloseClipboard();
        const handle = GetClipboardData(CF_UNICODETEXT) orelse return null;
        const max_units = GlobalSize(@ptrCast(handle)) / @sizeOf(u16);
        if (max_units == 0) return null;
        const raw = GlobalLock(@ptrCast(handle)) orelse return null;
        defer _ = GlobalUnlock(@ptrCast(handle));
        const wide_all: [*]const u16 = @ptrCast(@alignCast(raw));
        var len: usize = 0;
        while (len < max_units and wide_all[len] != 0) : (len += 1) {}
        return try utf16LeLossyToUtf8Alloc(allocator, wide_all[0..len]);
    }

    pub fn setClipboardText(text: []const u8) !void {
        const view = std.unicode.Utf8View.init(text) catch return error.InvalidUtf8;
        // Pass 1: compute exact UTF-16LE code unit count (+ NUL terminator).
        var utf16_len: usize = 1;
        var count_it = view.iterator();
        while (count_it.nextCodepoint()) |cp| {
            utf16_len += if (cp < 0x10000) 1 else 2;
        }

        if (OpenClipboard(GetActiveWindow()) == 0) return error.ClipboardOpenFailed;
        defer _ = CloseClipboard();
        _ = EmptyClipboard();

        const byte_len = std.math.mul(usize, utf16_len, @sizeOf(u16)) catch return error.OutOfMemory;
        const hmem = GlobalAlloc(GMEM_MOVEABLE, byte_len) orelse return error.OutOfMemory;
        const locked = GlobalLock(hmem) orelse {
            _ = GlobalFree(hmem);
            return error.OutOfMemory;
        };
        const dst: [*]u16 = @ptrCast(@alignCast(locked));
        var pos: usize = 0;
        var enc_it = view.iterator();
        while (enc_it.nextCodepoint()) |cp| {
            if (cp < 0x10000) {
                dst[pos] = @intCast(cp);
                pos += 1;
            } else {
                const v = cp - 0x10000;
                dst[pos] = @intCast(0xD800 + (v >> 10));
                dst[pos + 1] = @intCast(0xDC00 + (v & 0x3FF));
                pos += 2;
            }
        }
        dst[pos] = 0;
        _ = GlobalUnlock(hmem);

        if (SetClipboardData(CF_UNICODETEXT, @ptrCast(hmem)) == null) {
            _ = GlobalFree(hmem);
            return error.ClipboardSetFailed;
        }
    }
};

test "d3d11_win32 compiles cleanly on host and exposes stable cross-platform surface" {
    try std.testing.expectEqual(builtin.os.tag == .windows, is_supported);

    // Zero hard-coded chrome geometry fields on WindowConfig; dynamic chrome_hit_test only.
    comptime {
        std.debug.assert(!@hasField(WindowConfig, "titlebar_height"));
        std.debug.assert(!@hasField(WindowConfig, "titlebar_drag_left"));
        std.debug.assert(@hasField(WindowConfig, "chrome_hit_test"));
        std.debug.assert(!@hasDecl(@This(), "minimizeActiveWindow"));
        std.debug.assert(!@hasDecl(@This(), "toggleMaximizeActiveWindow"));
        std.debug.assert(!@hasDecl(@This(), "closeActiveWindow"));
        std.debug.assert(!@hasDecl(@This(), "setCursorStyle"));
    }

    const cfg = WindowConfig{};
    try std.testing.expect(cfg.chrome_hit_test == null);
    try std.testing.expectEqual(WIN32_HTCAPTION, mapChromeHit(.caption));
    try std.testing.expectEqual(WIN32_HTCLIENT, mapChromeHit(.client));
    try std.testing.expectEqual(WIN32_HTCLIENT, mapChromeHit(.minimize));
    try std.testing.expectEqual(WIN32_HTCLIENT, mapChromeHit(.maximize));
    try std.testing.expectEqual(WIN32_HTCLIENT, mapChromeHit(.close));

    // Instance-bound WindowHandle noop is safe on all platforms.
    types.WindowHandle.noop.minimize();
    types.WindowHandle.noop.toggleMaximize();
    types.WindowHandle.noop.close();
    types.WindowHandle.noop.setCursorStyle(.pointer);

    // Lossy UTF-16LE decoder tolerates valid surrogates (U+1F600) and unpaired high/low surrogates (-> U+FFFD).
    const sample = [_]u16{ 'A', 0x65E5, 0xD83D, 0xDE00, 0xD800, '!', 0xDC00, 'Z' };
    const decoded = try utf16LeLossyToUtf8Alloc(std.testing.allocator, &sample);
    defer std.testing.allocator.free(decoded);
    try std.testing.expectEqualStrings("A\xE6\x97\xA5\xF0\x9F\x98\x80\xEF\xBF\xBD!\xEF\xBF\xBDZ", decoded);

    if (!is_supported) {
        var stub = D3D11Gpu{};
        const g = stub.gpu();
        try std.testing.expectError(error.UnsupportedPlatform, g.present());
        try std.testing.expectError(error.UnsupportedPlatform, getClipboardText(std.testing.allocator));
    } else {
        // Force full semantic analysis of all Win32/D3D11 codepaths during Windows cross-compile checks.
        _ = &D3D11Gpu.init;
        _ = &D3D11Gpu.deinit;
        _ = &D3D11Gpu.gpu;
        _ = &D3D11Gpu.resize;
        _ = &D3D11Gpu.uploadAtlas;
        _ = &D3D11Gpu.drawScene;
        _ = &D3D11Gpu.present;
        _ = &D3D11Gpu.stats;
        _ = &Win32Impl.WindowState.windowHandle;
        _ = &Win32Impl.wndProc;
        _ = &run;
        _ = &getClipboardText;
        _ = &setClipboardText;
    }
}
