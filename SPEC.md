# zgpui Architecture & Specification

`zgpui` (`v0.1.1`) is an experimental pure-Zig `0.17.0` UI framework modeled on Zed's GPUI architecture: retained generational entities, per-frame arena-allocated Flexbox layout, a 3-phase element pipeline (`layout` -> `prepaint` -> `paint`), a 6-primitive SDF scene graph, zero-dependency TrueType rasterization, and narrow GPU/platform backends.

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
                     | Double-Buffered Frame Arenas (.retain)   |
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
   +-------------+                +-------+-------+               | (cross-built) |
                                          |                       +---------------+
                          +---------------+---------------+
                          |                               |
                          v                               v
                   PNG Screenshot                  Native Wayland
                  (--screenshot)              (pure-Zig UNIX socket +
                                               double-buffered wl_shm)
```

## 2. Core Invariants

1. **Retained state, immediate views:** Application models live in a generational `EntityStore` (`src/entity.zig`). Modifying an entity notifies observers and marks the window dirty. When idle, the event loop blocks in `poll()` (Wayland) or `GetMessageW()` (Win32) at 0% idle CPU. Wayland supports dirty-aware dispatch (`runEventLoopIfDirty`) so no-op pointer moves skip CPU re-rasterization.
2. **Zero persistent DOM & frame-arena lifetime safety:** Every element tree (`Div`, `TextElement`, `VirtualList`, `AnchoredOverlay`) and `LayoutTree` node is constructed inside `Window`'s double-buffered frame arenas (`frame_arenas: [2]ArenaAllocator`). Arenas reset in `beginFrame()` (never in `endFrame()`) with `.retain_capacity`, keeping arena-allocated hitbox callback contexts alive across `dispatchInput()` while converging to **0 backing-heap allocations per frame** once text/glyph caches are warm.
3. **Stable interaction identity & modal isolation:** Click and hover state track stable `(element_id, ctx, cb)` identity rather than frame-local `HitboxId` ordinals, preventing cross-frame misfires on tree reorder. Stacked and nested `AnchoredOverlay` modals share a uniform `z_index` per overlay and stack strictly by monotonic painter order, preventing click-through, hover bleed, and `zIndex(maxInt)` overflow.
4. **O(visible) virtualization:** `VirtualList` computes `[first_visible .. end_visible)` from `scroll_offset_y`, `viewport_height`, and `item_height` (including partial bottom rows at `overscan = 0`), laying out and painting only visible rows regardless of dataset size (benchmarked at `100,000` rows).
5. **Strict painter-order batching:** Every inserted primitive receives a monotonically increasing `order: u32`. `Scene.finish()` merges the 6 typed primitive streams in strict order and coalesces adjacent runs of the same `BatchKind` into instanced draw batches (note: strict order without overlap-aware reordering yields `58` batches in `BenchApp` and `114–152` in Workbench).
6. **Defensive bounds & clipping:** All layout floats pass through `sanitizeFloat` / `sanitizeNonNeg` (rejecting `NaN`, `±inf`, and negative lengths). `LayoutTree` recursion depth (`MAX_LAYOUT_DEPTH = 512`) and deferred overlays (`MAX_DEFERRED_OVERLAYS = 128`) are bounded. Every primitive carries an explicit `ContentMask` scissor rectangle (pixel-verified on `SoftGpu`; implemented in HLSL for `D3D11Gpu`, pending live Windows CI).

## 3. Six-Primitive SDF Scene Contract

Defined in `src/scene.zig`, implemented in CPU reference form in `src/soft_gpu.zig`, and authored in HLSL (SM 5.0) and WGSL source constants in `src/shaders.zig`:

| # | Primitive | Struct | Math / Shader Representation | Purpose |
|---|-----------|--------|------------------------------|---------|
| 1 | Rounded Quad | `scene.Quad` | Clamped per-corner `sdRoundedBox` SDF, 1 px AA, optional vertical gradient, per-edge border SDF | Panels, tabs, buttons, cards, badges, dividers |
| 2 | Gaussian Shadow | `scene.Shadow` | Single-pass analytic `erf` rounded-box Gaussian blur | Floating modals, command palettes, popovers |
| 3 | Monochrome Sprite | `scene.MonochromeSprite` | R8 coverage atlas (`GlyphAtlas.mono`) sampled and tinted by `Rgba` | Anti-aliased TrueType glyphs |
| 4 | Polychrome Sprite | `scene.PolychromeSprite` | RGBA8 atlas (`GlyphAtlas.poly`) with optional rounded corner SDF & opacity | Full-color icons, badges, sprites |
| 5 | Underline | `scene.Underline` | Straight line or antialiased sine-wave SDF | Syntax diagnostics (error/warning squiggles), links |
| 6 | Vector Path | `scene.PathDraw` + `PathVertex` | Window-space triangle list clipped to `ContentMask` | Custom vector geometry, sparklines, indicators |

> **Shader Verification Status:** `SoftGpu` is verified pixel-by-pixel in headless tests. HLSL shaders compile on Windows via `D3DCompile` at runtime (cross-compiled binary only; not yet runtime-tested on Windows GPU hardware). WGSL sources are parity-authored for a future WebGPU/Vulkan backend and are not yet compiled or validated by a WebGPU runtime.

## 4. Text & Typography Pipeline

- **TrueType parser (`src/ttf.zig`):** Zero-dependency pure-Zig parser for `head`, `hhea`, `maxp`, `hmtx`, `loca`, `glyf` (simple + compound glyphs with cycle/depth protection, point-matching, and `SCALED_COMPONENT_OFFSET`), `cmap` (Format 4 + Format 12), and legacy format-0 `kern`. All table offsets and slice accesses are bounds-checked against malformed/hostile fonts.
- **Analytic scanline rasterizer:** Decomposes quadratic Bezier contours into monotone edge segments and computes signed-area coverage per pixel into 8-bit alpha tiles. Missing glyphs fall back to a built-in 8×14 bitmap font with DPI-consistent logical advances.
- **Auto-growing shelf-packed `GlyphAtlas` (`src/atlas.zig`):** Dual atlas (`R8` monochrome up to `4096×4096`, `RGBA8` polychrome up to `2048×2048`). Growing preserves existing tile `(x, y)` coordinates in-place with zero `Scene` sprite invalidation. When capped (`allow_grow = false` or at max dimensions), overflows never wipe live pixels mid-frame; resets are deferred to `TextSystem.beginFrame()` and trigger a clean redraw via `needsRedrawAfterOverflow()`.
- **O(1) LRU shaped-line cache (`src/text.zig`):** 2,048-slot cache backed by an intrusive doubly-linked LRU (`lru_head`/`lru_tail`/`free_head`) for `O(1)` hits and `O(1)` evictions with zero steady-state allocations once slots converge.
- **Delta-undo UTF-8 `TextEditor` (`src/editor.zig`):** Multi-line UTF-8 buffer with grapheme-aware cursor/anchor stepping (combining marks, ZWJ chains, regional-indicator flag pairs, atomic `\r\n`, sticky goal column), bounded delta `EditRecord` undo/redo with single-character typing coalescing, automatic diagnostic span remapping across edits and undo/redo, and IME preedit/commit support.

## 5. Platform & GPU Backends

| Target | Display / Input | Renderer / GPU Backend | Status & External Dependencies |
|--------|-----------------|------------------------|--------------------------------|
| Headless tests & CI | `TestPlatform` (`src/test_platform.zig`) | `NullGpu` / `SoftGpu` | **Verified (`84/84` PASS)** · Zero C headers |
| Offline PNG capture | CLI `--screenshot <path.png>` | `SoftGpu` + `src/png.zig` | **Verified (`3/3` PNGs)** · Zero C headers |
| Native Linux / WSLg | `src/wayland.zig` (UNIX socket, double-buffered `wl_shm` + `memfd_create` + `SCM_RIGHTS`, `xdg-shell`, key repeat, `poll()`) | `SoftGpu` (single-threaded CPU SDF -> `XRGB8888`) | **Protocol-tested (`7/7` mock/unit)** · US-ASCII evdev only, no Linux GPU backend yet |
| Native Windows x86_64 | `src/d3d11_win32.zig` (Win32 `GetMessageW`, PMv2 HiDPI, IME, `WM_SYSKEYDOWN` passthrough, cursor styles, clipboard) | `D3D11Gpu` (Direct3D 11 + `D3DCompile` HLSL, device-lost recovery) | **Cross-compile & sema verified (`1.4 MiB` PE32+ GUI)** · Runtime execution on Windows hardware not yet CI-verified |

## 6. Known Gaps & v0.2+ Roadmap

- **Multi-window & shared app state:** `Window` currently owns `EntityStore`, and `TextSystem.scale_factor` is shared per `TextSystem` rather than per-window.
- **Complex text & layout:** No multi-line `TextElement` wrapping/ellipsis, no GSUB/GPOS/HarfBuzz shaping or BiDi, no system font fallback chain or color emoji tables, and `VirtualList` uses uniform heights with `f32` scroll coordinates.
- **Event propagation & async:** Flat hitbox dispatch without capture/bubble phases or `stopPropagation`; no foreground/background executors or timers.
- **Rendering & platform:** No Linux Vulkan/WebGPU backend yet; no overlap-aware `BoundsTree` batching; no `xkbcommon` Wayland keymap parsing or Wayland fractional scale; no OS accessibility tree (UIA / AT-SPI / AccessKit).

## 7. Module Map

| File | Responsibility |
|------|----------------|
| `src/types.zig` | Geometry (`Point`, `Size`, `Bounds`, `Edges`, `Corners`), colors (`Rgba`, `Hsla`), IDs, input events, float sanitizers |
| `src/scene.zig` | 6-primitive flat display list, painter-order sort & batch coalescing, golden dump |
| `src/gpu.zig` | 5-method `Gpu` vtable (`resize`, `uploadAtlas`, `drawScene`, `present`, `stats`) + `NullGpu` |
| `src/entity.zig` | Generational `EntityStore`, typed `EntityId(T)`, dirty observer notifications |
| `src/focus.zig` | Generational `FocusTree` ancestry, modal-filtered Tab traversal, cascading contextual `Keymap` |
| `src/layout.zig` | Arena-backed CSS Flexbox subset solver (§4.5 auto min-size, §9.7 freeze, float sanitization, depth guard) |
| `src/element.zig` | 3-phase `Div`, `TextElement`, `VirtualList`, `IconElement`, `CustomElement`, and `AnchoredOverlay` builders |
| `src/window.zig` | `Window` frame orchestrator, double-buffered frame arenas, stable-ID hitboxes, occlusion-aware hover, chained scroll, event dispatch |
| `src/test_platform.zig` | Deterministic headless test harness and `CountingAllocator` |
| `src/ttf.zig` | Pure-Zig TrueType parser and analytic scanline glyph rasterizer |
| `src/atlas.zig` | Auto-growing dual shelf-packed R8/RGBA8 `GlyphAtlas` with frame-boundary deferred overflow reset |
| `src/text.zig` | Multi-font `TextSystem` with `O(1)` intrusive doubly-linked LRU shaped-line cache |
| `src/editor.zig` | UTF-8 `TextEditor` with delta-based undo/redo, grapheme stepping, IME, and diagnostic remapping |
| `src/shaders.zig` | HLSL (SM 5.0) and parity-authored WGSL shader sources + `extern struct` GPU instance layouts |
| `src/soft_gpu.zig` | Single-threaded CPU SDF reference rasterizer + BGRA export + PNG write |
| `src/png.zig` | Pure-Zig straight-RGBA8 PNG encoder (CRC-32 + Adler-32 zlib blocks, chunked IDAT) |
| `src/d3d11_win32.zig` | Native Win32 window + Direct3D 11 GPU backend (cross-compiles from Linux) |
| `src/wayland.zig` | Pure-Zig Linux Wayland wire-protocol client (double-buffered `wl_shm` + `xdg-shell` + key repeat + dirty-aware `poll`) |
| `src/root.zig` | Public library barrel re-exporting all modules |
| `examples/workbench.zig` | Flagship zgpui Workbench app (dark/light themes, editor, 100k virtual table, command palette, live telemetry, `--record-demo`) |
| `examples/bench.zig` | Floor benchmark: static 100k `VirtualList`, continuous scrolling `O(1)` LRU, shaped-line cache, `SoftGpu` raster, `TextEditor` delta-undo |

## 8. Measured Floor Numbers

Measured via `zig build bench` (`ReleaseFast`, 1280×800 viewport, real system DejaVu TrueType fonts on `x86_64-linux`):

| Metric | Measured Result |
|--------|-----------------|
| Static 100,000-row `VirtualList` CPU frame build (`NullGpu`, warm cache, 100 frames) | **mean = `161.01 µs`**, **p50 = `144.82 µs`**, **p99 = `581.20 µs`** (`22 / 100,000` visible rows, `2,009` primitives, `58` batches); **`0` allocs / `0` bytes** (`PASS`) |
| Continuous scrolling with unique per-row strings (`100k` rows, `NullGpu`, `O(1)` LRU) | Warmup (`150` frames): `91/150` alloc frames (`1,301 KiB`), **p50 = `178.48 µs`**; Saturated LRU (`500` frames, `22` misses/frame, `89.2%` hit rate): **mean = `227.63 µs`**, **p50 = `204.08 µs`**, **p99 = `605.07 µs`**, **`0` allocs / `0` bytes** |
| Shaped-line cache (`8` lines × `500` warm rounds) | Cold raster+shape `468.78 µs` · Warm-atlas uncached shape `191.49 µs` · Cache hit `0.309 µs` (`38.6 ns/line`; **`620.5×`** vs uncached shape, **`1,519.1×`** vs cold) |
| `SoftGpu` 1280×800 `BenchApp` CPU SDF rasterization (`200` frames, single-threaded) | **mean = `4.895 ms`**, **p50 = `4.196 ms` (`238.3 fps`)**, **p95 = `9.385 ms`**, **p99 = `12.984 ms`** (`2,009` prims, `58` batches) |
| `TextEditor` delta-undo memory (`1 MiB` buffer × `128` distinct edits) | Retained **`28.72 KiB`** (`29,408 B`), total allocated **`56.25 KiB`** (`265` ops) vs **`128.0 MiB`** naive snapshots (**`2,330×` smaller**); exact round-trip verified |
| Full zgpui Workbench steady-state screenshot frame (`dark` / `light` / `light + palette`) | `2,230` / `2,236` / `2,585` primitives (`114` / `114` / `152` batches, `9 / 100,000` rows rendered), `4.80 ms` / `4.81 ms` / `17.80 ms` CPU `SoftGpu`, **`0` steady-state backing-heap allocs** |
| Native Windows x86_64 Win32 + Direct3D 11 cross-compiled binary (`zgpui-workbench-win64.exe`) | `1.4 MiB` (`1,416,704 B`) `ReleaseFast` PE32+ GUI x86-64 executable (7 sections, zero external C SDK headers; cross-compiled, not yet run on Windows CI) |
