# zgpui

**An experimental, zero-dependency GPUI-inspired UI framework in pure Zig (`0.17.0`).**

No C/C++ libraries. No FreeType or HarfBuzz headers. No vendor SDKs. No persistent DOM heap. No circular imports. Per-frame arena layout and display-list construction converge to **0 backing-heap allocations per frame** once glyph and shaped-line caches are warm.

![zgpui Workbench — Slate Dark](screenshots/workbench-dark.png)

| Porcelain Light | Command Palette (Single-Pass Analytic Gaussian Shadow) |
| :---: | :---: |
| ![zgpui Workbench — Porcelain Light](screenshots/workbench-light.png) | ![zgpui Workbench — Command Palette](screenshots/workbench-palette.png) |

---

## Architecture Highlights (`v0.2.0` — Strictly Lower-Triangular DAG)

`zgpui` implements Zed GPUI's core architectural model — **shared multi-window `App` state**, **per-window `Window -> FrameContext` double-buffered arenas**, and **6 instanced SDF primitives** — from scratch in ~26.8k lines of pure Zig with a **100% strictly lower-triangular MIT Axiomatic Design module hierarchy (`21/21` library modules, `0` circular `@import`s, `0` upward `▲` couplings)**:

- **Multi-Window `App -> Window -> FrameContext` Hierarchy:** One shared `App` (`src/app.zig`) owns the generational `EntityStore`, stateless-DPI `TextSystem`, and multi-window dirty fanout. Multiple `Window`s (`src/window.zig`) at mixed DPI scales (`1.0×`, `1.5×`, `2.0×`) share one `App` with independent GPU backends (`syncAtlasToGpuTracked`), `FocusTree`, `Keymap`, and double-buffered `FrameContext` (`src/frame.zig`).
- **Zero-Cycle Element Pipeline (`layout` → `prepaint` → `paint`):** `src/element.zig` depends strictly one-way on `src/frame.zig` (**zero `@import("window.zig")`**) using type-erased `DeferredOverlay` entries. Fluent `Div`, `TextElement`, `O(visible)` `VirtualList` (benchmarked at `100,000` rows), stable-ID hit testing, and nested/stacked `AnchoredOverlay` modals.
- **Declarative Window Chrome & Zero OS Globals:** Mark any top bar `Div` with `.windowDragRegion()` (`chrome_hit = .caption`) and pass `Window.hitTestChrome` into `d3d11_win32.WindowConfig.chrome_hit_test` — empty chrome drags natively (`HTCAPTION`) while interactive tabs, buttons, and open modal backdrops automatically resolve to `.client`. Window controls route through instance-bound `types.WindowHandle` (`frame.window_handle.minimize()` / `.toggleMaximize()` / `.close()`) with **zero process-global `HWND` singletons**.
- **Pure-Metric Typography & Stateless-DPI Cache:** `TextSystem.measureText` (`*const TextSystem -> Size`) measures text purely from font metrics during layout with **0 atlas mutations and 0 heap allocations**. `O(1)` doubly-linked 2,048-slot LRU shaped-line cache keys on `(font, size, scale_q64)` so `1.0×` and `2.0×` windows coexist with **0 cache thrashing or evictions**.
- **6-Primitive SDF Scene Graph:** Rounded quads with borders & gradients, single-pass Evan Wallace `erf` Gaussian shadows, `R8` monochrome glyph sprites, `RGBA8` polychrome icon sprites, straight/wavy diagnostic underlines, and clipped vector paths.
- **Four Backends, Zero External Headers:**
  - `NullGpu` + `TestPlatform` — deterministic headless single-window & multi-window mixed-DPI testing.
  - `SoftGpu` + `png.zig` — single-threaded CPU SDF reference rasterizer + pure-Zig straight-RGBA8 PNG encoder.
  - `wayland.zig` — pure-Zig Linux Wayland wire-protocol client (`SoftGpu` over double-buffered `wl_shm` via `memfd_create` + `SCM_RIGHTS`, `xdg-shell`, `wl_pointer`, `wl_keyboard` with key repeat, dirty-aware `poll()`).
  - `d3d11_win32.zig` — native Windows x86_64 Win32 + Direct3D 11 GPU backend (`D3DCompile` HLSL SM 5.0, dynamic `WM_NCHITTEST` chrome callback, instance-bound `WindowHandle`, per-monitor HiDPI, IME, clipboard, cursor styles, device-lost recovery), cross-compiled from Linux into a `1.34 MiB` `ReleaseFast` PE32+ GUI `.exe`.

### Strictly Lower-Triangular MIT Axiomatic Design Matrix (`0` Cycles, `0` `▲` Violations)

```
Layer / Functional Requirement              DP0 DP1 DP2 DP3 DP4 DP5 DP6 DP7 DP8 DP9
─────────────────────────────────────────── ─── ─── ─── ─── ─── ─── ─── ─── ─── ───
L0  types, png (geometry, handles, PNG)      X   .   .   .   .   .   .   .   .   .
L1  scene, entity, focus, layout, ttf,       x   X   .   .   .   .   .   .   .   .
    editor, wayland (core data & wire)
L2  gpu, shaders (GPU vtable & HLSL/WGSL)    x   x   X   .   .   .   .   .   .   .
L3  atlas, soft_gpu, d3d11_win32 (backends)  x   x   x   X   .   .   .   .   .   .
L4  text (pure-metric + scale_q64 LRU)       x   x   x   x   X   .   .   .   .   .
L5  app (shared App), frame (FrameContext)   x   x   .   x   x   X   .   .   .   .
L6  element (Div, Text, VirtualList, Modal)  x   x   .   .   x   x   X   .   .   .
L7  window (multi-window App->Window bind)   x   x   x   .   x   x   x   X   .   .
L8  test_platform (headless / multi-window)  x   x   x   .   x   x   x   x   X   .
L9  root (public library re-export barrel)   x   x   x   x   x   x   x   x   x   X
```

> Verified automatically on every `zig build test` run via Tarjan SCC + Kahn topological sort over all `21` `src/*.zig` library modules (`0` strongly connected components of size `> 1`).

```mermaid
flowchart BT
    L0["L0: types, png"]
    L1["L1: scene, entity, focus, layout, ttf, editor, wayland"]
    L2["L2: gpu, shaders"]
    L3["L3: atlas, soft_gpu, d3d11_win32"]
    L4["L4: text (pure-metric + scale_q64 LRU)"]
    L5a["L5: app (shared EntityStore + TextSystem)"]
    L5b["L5: frame (FrameContext)"]
    L6["L6: element (Div, Text, VirtualList, Overlay)"]
    L7["L7: window (App -> Window bind, hitTestChrome)"]
    L8["L8: test_platform"]
    L9["L9: root (public barrel)"]

    L1 --> L0
    L2 --> L1
    L3 --> L2
    L4 --> L3
    L5a --> L4
    L5b --> L4
    L6 --> L5b
    L7 --> L5a
    L7 --> L5b
    L7 --> L6
    L8 --> L7
    L9 --> L8
```

---

## Current Scope & Limitations (Implemented vs Planned)

`zgpui` is an active `v0.2.0` systems prototype, not yet a drop-in production desktop UI framework.

| Area | Implemented Today (`v0.2.0`) | Planned / Not Yet Implemented |
| :--- | :--- | :--- |
| **Linux Rendering** | CPU `SoftGpu` rasterization over double-buffered Wayland `wl_shm` (`XRGB8888`) | Native Linux GPU backend (Vulkan / WebGPU / OpenGL) and damage tracking |
| **Windows Rendering** | Native Win32 + Direct3D 11 (`d3d11_win32.zig`) with instance-bound `WindowHandle` & dynamic `WM_NCHITTEST` (`chrome_hit_test`), cross-compiled & sema-verified from Linux | Live Windows CI runner verification and automated HLSL↔`SoftGpu` GPU pixel-parity tests |
| **WGSL Shaders** | Parity-authored WGSL source constants in `src/shaders.zig` aligned with HLSL & `SoftGpu` math | Live WebGPU/Vulkan backend compiling and validating WGSL at runtime |
| **Typography & Text** | Pure-metric 0-alloc `measureText`, stateless-DPI `scale_q64` LRU cache, Latin/UTF-8 `cmap` 4/12 + format-0 `kern`, single-line `TextElement`, 8×14 bitmap fallback, grapheme-aware delta-undo `TextEditor` | Multi-line text wrapping / ellipsis, HarfBuzz / GSUB / GPOS shaping & ligatures, BiDi, system font fallback chains, color emoji tables |
| **Linux Keyboard & DPI** | Wayland `wl_keyboard` US-ASCII evdev mapping + `repeat_info` key repeat; `1.0×` scale | `xkbcommon` layout parsing, non-ASCII Wayland IME, Wayland clipboard/cursor shapes, fractional Wayland scaling |
| **App / Event Model** | Multi-window shared `App` (`EntityStore` + `TextSystem` + dirty fanout), zero-cycle `FrameContext` + `Element`, `.windowDragRegion()` / `hitTestChrome`, flat z-ordered hitbox dispatch, uniform-height `VirtualList` | Async executors/timers, capture/bubble event propagation, view caching, overlap-aware batch reordering, variable-height lists, OS accessibility tree (UIA / AT-SPI) |

---

## Measured Floor (`zig build bench`, ReleaseFast, 1280×800)

Measured verbatim with real system DejaVu TrueType fonts on `x86_64-linux` (host load average ~`12–16` during measurement; allocation, hit-rate, and memory counts are load-independent):

| Benchmark | Measured Result (`v0.2.0`) | Notes |
| :--- | :--- | :--- |
| **100k-row `VirtualList` CPU frame build** (`NullGpu`, static viewport, warm cache) | **mean = `244.95 µs`**, **p50 = `236.85 µs`**, **p99 = `357.45 µs`** (`22 / 100,000` rows, `2,009` prims, `58` batches) | CPU layout + prepaint + paint + batch only (no raster/present). **`0` allocs / `0` resizes / `0` remaps / `0` frees / `0` bytes** across `100` consecutive dirty frames |
| **Continuous scrolling with unique row strings** (`100k` rows, `NullGpu`, `O(1)` LRU) | Warmup (`150` frames): `91/150` alloc frames (`6,003` allocs, `1,301 KiB`), **p50 = `264.74 µs`**<br>Post-warmup saturated LRU (`500` frames, `22.0` misses/frame, `78.4%` paint-phase hit rate): **p50 = `304.33 µs`**, **mean = `762.93 µs`** | **`0` post-warmup allocs (`0/500` frames, `0` bytes)** once all `2,048` LRU slots converge. *(Paint-phase hit rate is now `78.4%` because pure-metric `measureText` no longer inflates line-cache hits during layout.)* |
| **Shaped-line cache latency** (`8` lines × `500` warm rounds) | Cold raster+shape: **`4,796.33 µs`** · Warm-atlas uncached shape: **`199.81 µs`** · Cache hit: **`0.668 µs`** (`83.5 ns/line`) | **`299.0×`** faster than warm-atlas uncached shaping (**`7,178.4×`** vs cold raster+shape) |
| **`SoftGpu` 1280×800 `BenchApp` CPU SDF rasterization** (`200` frames, single-threaded) | **mean = `18.395 ms`**, **p50 = `17.632 ms`** (**`56.7 FPS`**), **p95 = `34.846 ms`**, **p99 = `44.734 ms`** | Full-frame CPU software raster (`2,009` prims, `58` batches, no damage tracking; measured under elevated host CPU load — ~`4.2 ms` p50 on an unloaded host). Workbench screenshots: `2,242`–`2,596` prims (`114`–`152` batches), **`0` steady-state allocs** |
| **`TextEditor` delta-undo memory** (`1 MiB` buffer × `128` distinct edits) | Retained history: **`28.72 KiB`** (`29,408 B`) · Total allocated: **`56.25 KiB`** (`57,600 B`, `265` ops) | **`2,330×` smaller** than naive `128.0 MiB` full-buffer snapshots (`4,565×` smaller retained); exact `128`-step undo/redo round-trip verified |
| **Headless unit + fuzz + DAG invariant suite (`zig build test`)** | **`95 / 95 PASS`** (`5 s`, `23 MiB` MaxRSS, **`0` leaks**) | Includes `25` fuzz & invariant tests under `std.testing.allocator` (zero-cycle 21-module DAG, pure-metric `measureText`, multi-window mixed-DPI `1.0×`+`2.0×`, `.windowDragRegion()` / `hitTestChrome`) |
| **Native Windows Win32 + D3D11 binary (`ReleaseFast`)** | **`1.34 MiB`** (`1,410,048 B`) PE32+ GUI x86-64 executable (7 sections) | Cross-compiled from Linux with zero SDK headers and zero Win32 process globals (not yet runtime-verified on Windows CI) |

---

## Quickstart

Requires **Zig `0.17.0`**.

```bash
# Run full headless unit + adversarial fuzz + DAG invariant suite (95/95 tests, leak-checked)
zig build test

# Run ReleaseFast floor benchmark (static, continuous scrolling, line cache, SoftGpu, delta undo)
zig build bench

# Render 1280x800 PNG screenshots via SoftGpu + pure-Zig TTF
zig build workbench -Doptimize=ReleaseFast -- --screenshot workbench-dark.png --theme dark
zig build workbench -Doptimize=ReleaseFast -- --screenshot workbench-palette.png --theme light --palette

# Launch live interactive Linux / WSLg Wayland window (CPU SoftGpu over wl_shm)
zig build workbench -Doptimize=ReleaseFast -- --wayland

# Cross-compile native Windows x86_64 Win32 + Direct3D 11 GPU executable from Linux
zig build windows -Doptimize=ReleaseFast
# -> zig-out/bin/zgpui-workbench-win64.exe

# Record a 60fps showcase MP4 directly from zgpui's live workbench
zig build workbench -Doptimize=ReleaseFast -- --record-demo \
  | ffmpeg -y -f rawvideo -pix_fmt rgba -s 1280x800 -r 60 -i - \
    -c:v libx264 -preset slow -crf 17 -pix_fmt yuv420p -movflags +faststart zgpui-showcase.mp4
```

### Live Workbench Controls (Wayland & Windows D3D11)

| Shortcut / Input | Action |
| :--- | :--- |
| Drag empty top bar | Native OS window drag, double-click maximize, & Windows 11 Snap (`.windowDragRegion()` -> `HTCAPTION`) |
| `Ctrl+K` | Toggle floating Command Palette overlay |
| `Ctrl+T` | Toggle Slate Dark / Porcelain Light theme |
| `Ctrl+G` | Jump 100,000-row Event Stream to row `#50,000` |
| `Esc` | Dismiss Command Palette |
| Mouse Wheel | Smooth virtual scroll on 100,000-row table |
| Click / Type | Focus editor, switch tabs, filter commands, type UTF-8, `Ctrl+Z` / `Ctrl+Y` undo/redo |

---

## Documentation

- [SPEC.md](SPEC.md) — `v0.2.0` multi-window `App -> Window -> FrameContext` architecture, strictly lower-triangular MIT Axiomatic Design matrix, invariants, 6-primitive SDF contract, and module map.
- [VERIFICATION.md](VERIFICATION.md) — `v0.2.0` verification scorecard, automated DAG/multi-window/chrome/pure-metric invariant tests, hardening regression catalog, and multi-target build verification.

## License

[MIT](LICENSE)
