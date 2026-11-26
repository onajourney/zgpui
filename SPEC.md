# zgpui Architecture & Specification

`zgpui` (`v0.2.0`) is an experimental pure-Zig `0.17.0` UI framework modeled on Zed's GPUI architecture: a shared multi-window `App` root, strictly one-way `Window -> FrameContext -> Element` frame orchestration, per-frame arena-allocated Flexbox layout, a 3-phase element pipeline (`layout` -> `prepaint` -> `paint`), a 6-primitive SDF scene graph, zero-dependency stateless-DPI TrueType rasterization, and narrow instance-scoped GPU/platform backends.

## 1. Architecture Overview (`App -> Window -> FrameContext`)

```
            +-------------------------------------------------------+
            |                   App (src/app.zig)                   |
            |   Shared EntityStore<T> · Stateless-DPI TextSystem    |
            |   Dual GlyphAtlas (R8/RGBA8) · Multi-Window Fanout    |
            +-----------------+-------------------+-----------------+
                              |                   |
                 dirty fanout / shared atlas & scale_q64 LRU
                              v                   v
            +-------------------------+   +-------------------------+
            |   Window A (1.0x DPI)   |   |   Window B (2.0x DPI)   |
            | FocusTree · Keymap      |   | FocusTree · Keymap      |
            | WindowHandle (OS vtable)|   | WindowHandle (OS vtable)|
            | FrameContext (L5):      |   | FrameContext (L5):      |
            |   Double-Buffered Arena |   |   Double-Buffered Arena |
            |   1. Layout   (0 atlas) |   |   1. Layout   (0 atlas) |
            |   2. Prepaint (Hitbox)  |   |   2. Prepaint (Hitbox)  |
            |   3. Paint    (Scene)   |   |   3. Paint    (Scene)   |
            +------------+------------+   +------------+------------+
                         |                             |
                  Scene.finish() + syncAtlasToGpuTracked()
                         v                             v
         +---------------+---------------+-------------+---------------+
         |                               |                             |
         v                               v                             v
  +-------------+                +---------------+             +---------------+
  |   NullGpu   |                |    SoftGpu    |             |   D3D11Gpu    |
  |  Headless   |                | Reference SDF |             |  Native Win32 |
  | Multi-Win   |                | CPU Rasterizer|             | Direct3D 11   |
  | Golden Test |                +-------+-------+             | WM_NCHITTEST  |
  +-------------+                        |                     | (0 globals)   |
                         +---------------+---------------+     +---------------+
                         |                               |
                         v                               v
                  PNG Screenshot                  Native Wayland
                 (--screenshot)              (pure-Zig UNIX socket +
                                              double-buffered wl_shm)
```

## 2. MIT Axiomatic Design Matrix (100% Strictly Lower-Triangular)

Every module in `src/` obeys a strict acyclic dependency DAG verified automatically on every test run via Tarjan's Strongly Connected Components algorithm (`0` SCCs of size `> 1`) and Kahn's topological sort (`21/21` library modules ordered, **`0` upward `▲` dependencies**):

```
Layer  Modules (DP)                              L0  L1  L2  L3  L4  L5  L6  L7  L8  L9
─────  ────────────────────────────────────────  ──  ──  ──  ──  ──  ──  ──  ──  ──  ──
L0     types.zig, png.zig                         X   .   .   .   .   .   .   .   .   .
L1     scene, entity, focus, layout, ttf,         x   X   .   .   .   .   .   .   .   .
       editor, wayland
L2     gpu.zig, shaders.zig                       x   x   X   .   .   .   .   .   .   .
L3     atlas.zig, soft_gpu.zig, d3d11_win32.zig   x   x   x   X   .   .   .   .   .   .
L4     text.zig                                   x   x   x   x   X   .   .   .   .   .
L5     app.zig, frame.zig                         x   x   .   x   x   X   .   .   .   .
L6     element.zig                                x   x   .   .   x   x   X   .   .   .
L7     window.zig                                 x   x   x   .   x   x   x   X   .   .
L8     test_platform.zig                          x   x   x   .   x   x   x   x   X   .
L9     root.zig                                   x   x   x   x   x   x   x   x   x   X
```

Key architectural decouplings achieved in `v0.2.0`:

1. **Zero `element.zig <-> window.zig` cycle:** Per-frame arenas, `Scene`, `LayoutTree`, `Hitbox`, `hitTestChrome`, scroll/hover state, and type-erased `DeferredOverlay` live in `src/frame.zig` (`L5`). `src/element.zig` (`L6`) takes `*FrameContext` exclusively and has **zero `@import("window.zig")`**.
2. **Multi-window `App` hoisting (`src/app.zig`, `L5`):** `EntityStore`, `TextSystem`, and `DirtyBroadcaster` live in `App` rather than `Window`. Mutating any entity fans out dirty flags to all registered windows while letting each window clear its own dirty flag independently and sync atlas revisions to its own GPU (`syncAtlasToGpuTracked`).
3. **Stateless-DPI `TextSystem` + pure-metric `measureText` (`src/text.zig`, `L4`):** Removed mutable `TextSystem.scale_factor` / `setScaleFactor`. `CacheKey` includes `scale_q64: u16` so `1.0×` and `2.0×` windows coexist in the `O(1)` LRU with **0 evictions**. `measureText(*const TextSystem, ...) Size` computes exact metrics with **0 atlas writes and 0 heap allocations**.
4. **Zero OS globals & declarative chrome hit-testing (`src/types.zig`, `src/frame.zig`, `src/d3d11_win32.zig`):** Eliminated all process-global `HWND`/cursor singletons and hard-coded `titlebar_height`/`titlebar_drag_left` pixel constants. `Div.windowDragRegion()` stamps `chrome_hit = .caption` on hitboxes; `FrameContext.hitTestChrome(pt)` resolves `.caption` vs `.client` in strict `(z_index, order)` precedence (automatically blocking drag over buttons, tabs, and open modal backdrops); and `types.WindowHandle` dispatches `minimize` / `toggleMaximize` / `close` / `setCursorStyle` through an instance-bound `WindowControlVTable`.

## 3. Core Invariants

1. **Retained state, immediate views:** Application models live in `App.entities` (`src/entity.zig`). Modifying an entity notifies observers and marks all registered windows dirty. When idle, the event loop blocks in `poll()` (Wayland) or `GetMessageW()` (Win32) at 0% idle CPU. Wayland supports dirty-aware dispatch (`runEventLoopIfDirty`) so no-op pointer moves skip CPU re-rasterization.
2. **Zero persistent DOM & frame-arena lifetime safety:** Every element tree (`Div`, `TextElement`, `VirtualList`, `AnchoredOverlay`) and `LayoutTree` node is constructed inside `FrameContext`'s double-buffered frame arenas (`frame_arenas: [2]ArenaAllocator`). Arenas reset in `beginFrame()` (never in `endFrame()`) with `.retain_capacity`, keeping arena-allocated hitbox callback contexts alive across `dispatchInput()` while converging to **0 backing-heap allocations per frame** once text/glyph caches are warm.
3. **Stable interaction identity & modal isolation:** Click and hover state track stable `(element_id, ctx, cb)` identity rather than frame-local `HitboxId` ordinals, preventing cross-frame misfires on tree reorder. Stacked and nested `AnchoredOverlay` modals share a uniform `z_index` per overlay and stack strictly by monotonic painter order, preventing click-through, hover bleed, modal chrome drag-through, and `zIndex(maxInt)` overflow.
4. **O(visible) virtualization:** `VirtualList` computes `[first_visible .. end_visible)` from `scroll_offset_y`, `viewport_height`, and `item_height` (including partial bottom rows at `overscan = 0`), laying out and painting only visible rows regardless of dataset size (benchmarked at `100,000` rows).
5. **Strict painter-order batching:** Every inserted primitive receives a monotonically increasing `order: u32`. `Scene.finish()` merges the 6 typed primitive streams in strict order and coalesces adjacent runs of the same `BatchKind` into instanced draw batches (strict order without overlap-aware reordering yields `58` batches in `BenchApp` and `114–152` in Workbench).
6. **Defensive bounds & clipping:** All layout floats pass through `sanitizeFloat` / `sanitizeNonNeg` (rejecting `NaN`, `±inf`, and negative lengths). `LayoutTree` recursion depth (`MAX_LAYOUT_DEPTH = 512`) and deferred overlays (`MAX_DEFERRED_OVERLAYS = 128`) are bounded. Every primitive carries an explicit `ContentMask` scissor rectangle (pixel-verified on `SoftGpu`; implemented in HLSL for `D3D11Gpu`, pending live Windows CI).

## 4. Six-Primitive SDF Scene Contract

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

## 5. Text & Typography Pipeline

- **TrueType parser (`src/ttf.zig`):** Zero-dependency pure-Zig parser for `head`, `hhea`, `maxp`, `hmtx`, `loca`, `glyf` (simple + compound glyphs with cycle/depth protection, point-matching, and `SCALED_COMPONENT_OFFSET`), `cmap` (Format 4 + Format 12), and legacy format-0 `kern`. All table offsets and slice accesses are bounds-checked against malformed/hostile fonts.
- **Analytic scanline rasterizer:** Decomposes quadratic Bezier contours into monotone edge segments and computes signed-area coverage per pixel into 8-bit alpha tiles. Missing glyphs fall back to a built-in 8×14 bitmap font with DPI-consistent logical advances.
- **Auto-growing shelf-packed `GlyphAtlas` (`src/atlas.zig`):** Dual atlas (`R8` monochrome up to `4096×4096`, `RGBA8` polychrome up to `2048×2048`) with per-plane upload revision counters (`uploadRevision`, `uploadSnapshot`) so multiple windows with separate GPU surfaces stay cleanly synchronized. Growing preserves existing tile `(x, y)` coordinates in-place with zero `Scene` sprite invalidation. When capped (`allow_grow = false` or at max dimensions), overflows never wipe live pixels mid-frame; resets are deferred to `TextSystem.beginFrame()` and trigger a clean redraw via `needsRedrawAfterOverflow()`.
- **Pure-metric `measureText` + stateless-DPI `O(1)` LRU (`src/text.zig`):** `measureText(*const TextSystem, ...) Size` runs purely on font metrics with **0 atlas writes and 0 allocations**. Shaping/painting (`shapeLineScaled`, `paintLineScaled`, `paintRunsScaled`) uses a 2,048-slot intrusive doubly-linked LRU keyed by `(font_id, size, scale_q64)` for `O(1)` hits and `O(1)` evictions across mixed-DPI windows.
- **Delta-undo UTF-8 `TextEditor` (`src/editor.zig`):** Multi-line UTF-8 buffer with grapheme-aware cursor/anchor stepping (combining marks, ZWJ chains, regional-indicator flag pairs, atomic `\r\n`, sticky goal column), bounded delta `EditRecord` undo/redo with single-character typing coalescing, automatic diagnostic span remapping across edits and undo/redo, and IME preedit/commit support.

## 6. Platform & GPU Backends

| Target | Display / Input | Renderer / GPU Backend | Status & External Dependencies |
|--------|-----------------|------------------------|--------------------------------|
| Headless tests & CI | `TestPlatform` (`src/test_platform.zig`, single- and multi-window) | `NullGpu` / `SoftGpu` | **Verified (`95/95` PASS)** · Zero C headers |
| Offline PNG capture | CLI `--screenshot <path.png>` | `SoftGpu` + `src/png.zig` | **Verified (`3/3` PNGs)** · Zero C headers |
| Native Linux / WSLg | `src/wayland.zig` (UNIX socket, double-buffered `wl_shm` + `memfd_create` + `SCM_RIGHTS`, `xdg-shell`, key repeat, `poll()`) | `SoftGpu` (single-threaded CPU SDF -> `XRGB8888`) | **Protocol-tested (`7/7` mock/unit)** · US-ASCII evdev only, no Linux GPU backend yet |
| Native Windows x86_64 | `src/d3d11_win32.zig` (Win32 `GetMessageW`, dynamic `WM_NCHITTEST` chrome callback, instance-bound `WindowHandle`, PMv2 HiDPI, IME, `WM_SYSKEYDOWN` passthrough, cursor styles, clipboard; **0 process globals**) | `D3D11Gpu` (Direct3D 11 + `D3DCompile` HLSL, device-lost recovery) | **Cross-compile & sema verified (`1.34 MiB` PE32+ GUI)** · Runtime execution on Windows hardware not yet CI-verified |

## 7. Known Gaps & v0.3+ Roadmap

- **Complex text & layout:** No multi-line `TextElement` wrapping/ellipsis, no GSUB/GPOS/HarfBuzz shaping or BiDi, no system font fallback chain or color emoji tables, and `VirtualList` uses uniform heights with `f32` scroll coordinates.
- **Event propagation & async:** Flat hitbox dispatch without capture/bubble phases or `stopPropagation`; no foreground/background executors or timers.
- **Rendering & platform:** No Linux Vulkan/WebGPU backend yet; no overlap-aware `BoundsTree` batching; no `xkbcommon` Wayland keymap parsing or Wayland fractional scale; no OS accessibility tree (UIA / AT-SPI / AccessKit).

## 8. Module Map (21 Library Modules, `L0`–`L9`)

| Layer | File | Responsibility |
|-------|------|----------------|
| `L0` | `src/types.zig` | Geometry (`Point`, `Size`, `Bounds`, `Edges`, `Corners`), colors (`Rgba`, `Hsla`), IDs, `ChromeHit`, `WindowControlVTable`, `WindowHandle`, input events, float sanitizers |
| `L0` | `src/png.zig` | Pure-Zig straight-RGBA8 PNG encoder (CRC-32 + Adler-32 zlib blocks, chunked IDAT) |
| `L1` | `src/scene.zig` | 6-primitive flat display list, painter-order sort & batch coalescing, golden dump |
| `L1` | `src/entity.zig` | Generational `EntityStore`, typed `EntityId(T)`, dirty observer notifications |
| `L1` | `src/focus.zig` | Generational `FocusTree` ancestry, modal-filtered Tab traversal, cascading contextual `Keymap` |
| `L1` | `src/layout.zig` | Arena-backed CSS Flexbox subset solver (§4.5 auto min-size, §9.7 freeze, float sanitization, depth guard) |
| `L1` | `src/ttf.zig` | Pure-Zig TrueType parser and analytic scanline glyph rasterizer |
| `L1` | `src/editor.zig` | UTF-8 `TextEditor` with delta-based undo/redo, grapheme stepping, IME, and diagnostic remapping |
| `L1` | `src/wayland.zig` | Pure-Zig Linux Wayland wire-protocol client (double-buffered `wl_shm` + `xdg-shell` + key repeat + dirty-aware `poll`) |
| `L2` | `src/gpu.zig` | 5-method `Gpu` vtable (`resize`, `uploadAtlas`, `drawScene`, `present`, `stats`) + `NullGpu` |
| `L2` | `src/shaders.zig` | HLSL (SM 5.0) and parity-authored WGSL shader sources + `extern struct` GPU instance layouts |
| `L3` | `src/atlas.zig` | Auto-growing dual shelf-packed R8/RGBA8 `GlyphAtlas` with upload revisions & frame-boundary deferred overflow reset |
| `L3` | `src/soft_gpu.zig` | Single-threaded CPU SDF reference rasterizer + BGRA export + PNG write |
| `L3` | `src/d3d11_win32.zig` | Native Win32 window + Direct3D 11 GPU backend (`WindowHandle` vtable, `ChromeHitTestCallback`, zero globals; cross-compiles from Linux) |
| `L4` | `src/text.zig` | Stateless-DPI multi-font `TextSystem`, pure-metric 0-alloc `measureText`, `scale_q64` `O(1)` doubly-linked LRU cache, `syncAtlasToGpuTracked` |
| `L5` | `src/app.zig` | Shared multi-window `App` root owning `EntityStore`, `TextSystem`, and `DirtyBroadcaster` fanout |
| `L5` | `src/frame.zig` | Strictly one-way `FrameContext`: double-buffered frame arenas, `Scene`, `LayoutTree`, `Hitbox`, `hitTestChrome`, type-erased `DeferredOverlay`, scroll/hover/IME state |
| `L6` | `src/element.zig` | 3-phase `Div` (`.windowDragRegion()`), `TextElement`, `VirtualList`, `IconElement`, `CustomElement`, `AnchoredOverlay`, and `ui(frame)` builders (**zero `@import("window.zig")`**) |
| `L7` | `src/window.zig` | Multi-window `Window` binding an OS/test GPU surface, window-local `FocusTree` + `Keymap`, and `FrameContext` onto a shared `*App` |
| `L8` | `src/test_platform.zig` | Deterministic single-window and shared-`App` multi-window headless test harness (`TestWindow`) and `CountingAllocator` |
| `L9` | `src/root.zig` | Public library barrel re-exporting all 20 library modules + ergonomic aliases |
| App | `examples/workbench.zig` | Flagship zgpui Workbench (`App` + `Window` + `*FrameContext`, `.windowDragRegion()` top bar, `WindowHandle` controls, dark/light themes, editor, 100k virtual table, command palette, `--record-demo`) |
| App | `examples/bench.zig` | Floor benchmark: static 100k `VirtualList`, continuous scrolling `O(1)` LRU, shaped-line cache, `SoftGpu` raster, `TextEditor` delta-undo |

## 9. Measured Floor Numbers (`v0.2.0`)

Measured verbatim via `zig build bench` (`ReleaseFast`, 1280×800 viewport, real system DejaVu TrueType fonts on `x86_64-linux`, host loadavg ~`12–16`):

| Metric | Measured Result (`v0.2.0`) |
|--------|----------------------------|
| Static 100,000-row `VirtualList` CPU frame build (`NullGpu`, warm cache, 100 frames) | **mean = `244.95 µs`**, **p50 = `236.85 µs`**, **p99 = `357.45 µs`** (`22 / 100,000` visible rows, `2,009` primitives, `58` batches); **`0` allocs / `0` bytes** (`PASS`) |
| Continuous scrolling with unique per-row strings (`100k` rows, `NullGpu`, `O(1)` LRU) | Warmup (`150` frames): `91/150` alloc frames (`6,003` allocs, `1,301 KiB`), **p50 = `264.74 µs`**; Saturated LRU (`500` frames, `22.0` misses/frame, `78.4%` paint-phase hit rate): **p50 = `304.33 µs`**, **mean = `762.93 µs`**, **`0/500` alloc frames (`0` allocs / `0` bytes)** |
| Shaped-line cache (`8` lines × `500` warm rounds) | Cold raster+shape `4,796.33 µs` · Warm-atlas uncached shape `199.81 µs` · Cache hit `0.668 µs` (`83.5 ns/line`; **`299.0×`** vs uncached shape, **`7,178.4×`** vs cold) |
| `SoftGpu` 1280×800 `BenchApp` CPU SDF rasterization (`200` frames, single-threaded) | **mean = `18.395 ms`**, **p50 = `17.632 ms` (`56.7 fps`)**, **p95 = `34.846 ms`**, **p99 = `44.734 ms`** (`2,009` prims, `58` batches; under host CPU contention) |
| `TextEditor` delta-undo memory (`1 MiB` buffer × `128` distinct edits) | Retained **`28.72 KiB`** (`29,408 B`), total allocated **`56.25 KiB`** (`57,600 B`, `265` ops) vs **`128.0 MiB`** naive snapshots (**`2,330×` smaller**); exact round-trip verified |
| Full zgpui Workbench steady-state screenshot frame (`dark` / `light` / `light + palette`) | `2,242` / `2,248` / `2,596` primitives (`114` / `114` / `152` batches, `9 / 100,000` rows rendered), **`0` steady-state backing-heap allocs** |
| Native Linux `ReleaseFast` binary (`zgpui-workbench`) | `6.6 MiB` (`6,915,968 B`) `ELF 64-bit LSB executable, x86-64, statically linked` |
| Native Windows x86_64 Win32 + Direct3D 11 cross-compiled binary (`zgpui-workbench-win64.exe`) | `1.34 MiB` (`1,410,048 B`) `ReleaseFast` PE32+ GUI x86-64 executable (7 sections, zero external C SDK headers, zero process globals; cross-compiled, not yet run on Windows CI) |
