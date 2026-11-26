# zgpui Architecture & Specification

`zgpui` is a pure-Zig 0.17.0 GPU-accelerated UI framework modeled on Zed's GPUI architecture: retained generational entities, per-frame arena-allocated Flexbox layout, a 3-phase element pipeline (`layout` -> `prepaint` -> `paint`), a 6-primitive SDF scene graph, zero-dependency TrueType rasterization, and narrow GPU/platform backends with zero steady-state per-frame heap allocations.

## 1. Architecture Overview

```
                     +------------------------------------------+
                     |          Application State               |
                     |   EntityStore<T> · FocusTree · Keymap    |
                     +--------------------+---------------------+
                                          |
                              dirty flag / input events
                                          v
                     +------------------------------------------+
                     |             Window Frame                 |
                     |   Frame Arena (reset .retain_capacity)   |
                     |   1. Layout   -> Flexbox LayoutTree      |
                     |   2. Prepaint -> Hitboxes & ContentMasks |
                     |   3. Paint    -> Flat Scene Display List |
                     +--------------------+---------------------+
                                          |
                         Scene.finish() (order-sorted batches)
                                          v
          +-------------------------------+-------------------------------+
          |                               |                               |
          v                               v                               v
   +-------------+                +---------------+               +---------------+
   |   NullGpu   |                |    SoftGpu    |               |   D3D11Gpu    |
   |  Headless   |                | Reference SDF |               |  Native Win32 |
   | Golden Test |                | CPU Rasterizer|               | Direct3D 11   |
   +-------------+                +-------+-------+               +---------------+
                                          |
                          +---------------+---------------+
                          |                               |
                          v                               v
                   PNG Screenshot                  Native Wayland
                  (--screenshot)              (pure-Zig UNIX socket +
                                               memfd/SCM_RIGHTS SHM)
```

## 2. Core Invariants

1. **Retained state, immediate views:** Application models live in a generational `EntityStore` (`src/entity.zig`). Modifying an entity notifies observers and marks the window dirty. When clean, the event loop sleeps in `poll()` (Wayland) or `GetMessageW()` (Win32) at 0% idle CPU.
2. **Zero persistent DOM:** Every element tree (`Div`, `TextElement`, `VirtualList`, `AnchoredOverlay`) and `LayoutTree` node is constructed inside `Window.frame_arena`. Between frames, `frame_arena.reset(.retain_capacity)` reclaims memory in O(1) without releasing backing pages, and `Scene.clear()` clears primitive buffers with `clearRetainingCapacity()`. Steady-state dirty frames perform **0 backing-heap allocations**.
3. **O(visible) virtualization:** `VirtualList` computes `[first_visible .. last_visible + 1]` from `scroll_offset_y`, `viewport_height`, and `item_height`, laying out and painting only visible rows regardless of dataset size (tested and benchmarked at 100,000 rows).
4. **Strict painter-order batching:** Every inserted primitive receives a monotonically increasing `order: u32`. `Scene.finish()` merges the 6 typed primitive streams in strict order and coalesces adjacent runs of the same `BatchKind` into minimal instanced draw batches.
5. **Defensive bounds & clipping:** All layout floats pass through `sanitizeFloat` / `sanitizeNonNeg` (rejecting `NaN`, `±inf`, and negative lengths). Recursion depth is bounded. Every primitive carries an explicit `ContentMask` scissor rectangle enforced identically by `SoftGpu` and `D3D11Gpu`.

## 3. Six-Primitive SDF Scene Contract

Defined in `src/scene.zig` and executed identically by the HLSL shaders (`src/shaders.zig`) and CPU reference rasterizer (`src/soft_gpu.zig`):

| # | Primitive | Struct | GPU / Math Representation | Purpose |
|---|-----------|--------|---------------------------|---------|
| 1 | Rounded Quad | `scene.Quad` | Per-corner `sdRoundedBox` SDF, 1 px AA, optional vertical gradient, per-edge border SDF | Panels, tabs, buttons, cards, badges, dividers |
| 2 | Gaussian Shadow | `scene.Shadow` | Single-pass analytic `erf` rounded-box Gaussian blur | Floating modals, command palettes, popovers |
| 3 | Monochrome Sprite | `scene.MonochromeSprite` | R8 coverage atlas (`GlyphAtlas.mono`) sampled and tinted by `Rgba` | Anti-aliased TrueType glyphs |
| 4 | Polychrome Sprite | `scene.PolychromeSprite` | RGBA8 atlas (`GlyphAtlas.poly`) with optional rounded corner SDF & opacity | Full-color icons, badges, sprites |
| 5 | Underline | `scene.Underline` | Straight line or antialiased sine-wave SDF | Syntax diagnostics (error/warning squiggles), links |
| 6 | Vector Path | `scene.PathDraw` + `PathVertex` | Window-space triangle list clipped to `ContentMask` | Custom vector geometry, carets, indicators |

## 4. Text & Typography Pipeline

- **TrueType parser (`src/ttf.zig`):** Zero-dependency pure-Zig parser for `head`, `hhea`, `maxp`, `hmtx`, `loca`, `glyf` (simple + compound glyphs with cycle/depth protection), and `cmap` (Format 4 + Format 12). All table offsets and slice accesses are bounds-checked against malformed/hostile fonts.
- **Analytic scanline rasterizer:** Decomposes quadratic Bezier contours into monotone edge segments and computes exact signed area coverage per pixel into 8-bit alpha tiles.
- **Shelf-packed `GlyphAtlas` (`src/atlas.zig`):** Dual atlas (`R8` monochrome + `RGBA8` polychrome) with monotonic `generation` tracking. When full, the atlas resets cleanly, increments `generation`, and triggers fresh GPU texture upload via `Gpu.uploadAtlas`.
- **Shaped-line cache (`src/text.zig`):** `TextSystem` shapes UTF-8 text into positioned glyph runs using real font metrics (`FontId.sans`, `sans_bold`, `mono`, `mono_bold`) and caches shaped lines for high hit-rate steady-state frames.
- **Unicode text editor (`src/editor.zig`):** Multi-line UTF-8 buffer with valid scalar-boundary cursor/anchor movement, selection, undo/redo history, syntax token highlighting, and wavy/straight diagnostic spans.

## 5. Platform & GPU Backends

| Target | Display / Input | GPU Backend | External C Headers Required |
|--------|-----------------|-------------|-----------------------------|
| Headless tests & CI | `TestPlatform` (`src/test_platform.zig`) | `NullGpu` / `SoftGpu` | None |
| Offline PNG capture | CLI `--screenshot <path.png>` | `SoftGpu` + `src/png.zig` | None |
| Native Linux / WSLg | `src/wayland.zig` (UNIX socket, `wl_shm` + `memfd_create` + `SCM_RIGHTS`, `xdg-shell`, `poll()`) | `SoftGpu` (`copyToBgra` -> `XRGB8888`) | None |
| Native Windows x86_64 | `src/d3d11_win32.zig` (Win32 `GetMessageW`, HiDPI, IME, clipboard) | `D3D11Gpu` (Direct3D 11 + `D3DCompile` HLSL) | None (runtime system DLLs only) |

## 6. Module Map

| File | Responsibility |
|------|----------------|
| `src/types.zig` | Geometry (`Point`, `Size`, `Bounds`, `Edges`, `Corners`), colors (`Rgba`, `Hsla`), IDs, input events, float sanitizers |
| `src/scene.zig` | 6-primitive flat display list, painter-order sort & batch coalescing, golden dump |
| `src/gpu.zig` | 5-method `Gpu` vtable (`resize`, `uploadAtlas`, `drawScene`, `present`, `stats`) + `NullGpu` |
| `src/entity.zig` | Generational `EntityStore`, typed `EntityId(T)`, dirty observer notifications |
| `src/focus.zig` | `FocusTree` ancestry & Tab traversal, contextual `Keymap` action resolution |
| `src/layout.zig` | Arena-backed CSS Flexbox subset solver with float sanitization and depth guard |
| `src/element.zig` | 3-phase `Div`, `TextElement`, `VirtualList`, and `AnchoredOverlay` builders |
| `src/window.zig` | `Window` frame orchestrator, retained arena, spatial hitboxes, scroll map, event dispatch |
| `src/test_platform.zig` | Deterministic headless test harness for input replay and golden assertions |
| `src/ttf.zig` | Pure-Zig TrueType parser and analytic scanline glyph rasterizer |
| `src/atlas.zig` | Dual shelf-packed R8/RGBA8 `GlyphAtlas` with generation-based invalidation |
| `src/text.zig` | Multi-font `TextSystem` and shaped-line cache |
| `src/editor.zig` | UTF-8 `TextEditor` with selection, undo/redo, syntax coloring, and diagnostics |
| `src/shaders.zig` | HLSL shader sources and `extern struct` GPU instance layouts for all 6 primitives |
| `src/soft_gpu.zig` | Reference CPU SDF rasterizer matching HLSL math + BGRA export + PNG write |
| `src/png.zig` | Pure-Zig RGBA8 PNG encoder (CRC-32 + Adler-32 zlib blocks) |
| `src/d3d11_win32.zig` | Native Win32 window + Direct3D 11 GPU backend (cross-compiles from Linux) |
| `src/wayland.zig` | Pure-Zig Linux Wayland wire-protocol client (`wl_shm` + `xdg-shell` + `poll`) |
| `src/root.zig` | Public library barrel re-exporting all modules |
| `examples/workbench.zig` | Flagship zgpui Workbench app (dark/light themes, editor, 100k virtual table, command palette, `--record-demo`) |
| `examples/bench.zig` | Floor benchmark: 100k `VirtualList`, shaped-line cache, 0-alloc proof, `SoftGpu` raster timing |

## 7. Measured Floor Numbers

Measured via `zig build bench` (`ReleaseFast`, 1280×800 viewport, real system DejaVu TrueType fonts):

| Metric | Measured Result |
|--------|-----------------|
| 100,000-row `VirtualList` full frame (`layout` + `prepaint` + `paint` + `batch`) | **p50 = 145–178 µs**, **p99 = 202–267 µs** (`22 / 100,000` visible rows rendered, `2,021` primitives, `58` instanced batches) |
| Steady-state heap allocations across 100 consecutive dirty frames | **0 allocations, 0 resizes, 0 remaps, 0 frees, 0 bytes allocated** (`PASS`) |
| Shaped-line cache (`8` lines × `500` warm rounds) | Cold `293–710 µs` -> Warm `0.27–0.32 µs` (**1,090–2,243× speedup**, `99.80%` hit rate) |
| `SoftGpu` 1280×800 full workbench CPU SDF rasterization (`20` frames) | **p50 = 3.1–4.0 ms (250–323 fps)**, **p99 = 4.4–4.5 ms** |
| Full zgpui Workbench steady-state screenshot frame (`--theme dark` / `--theme light --palette`) | `2,243` / `2,597` primitives (`114` / `152` batches, `9 / 100,000` rows rendered), **0 steady-state backing-heap allocations** |
| Native Windows x86_64 Win32 + Direct3D 11 cross-compiled binary (`zgpui-workbench-win64.exe`) | `1.3 MiB` `ReleaseFast` / `3.8 MiB` `Debug` PE32+ x86-64 executable (7 sections, zero external C SDK headers) |
