# zgpui

**An experimental, zero-dependency GPUI-inspired UI framework in pure Zig (`0.17.0`).**

No C/C++ libraries. No FreeType or HarfBuzz headers. No vendor SDKs. No persistent DOM heap. Per-frame arena layout and display-list construction converge to **0 backing-heap allocations per frame** once glyph and shaped-line caches are warm.

![zgpui Workbench — Slate Dark](screenshots/workbench-dark.png)

| Porcelain Light | Command Palette (Single-Pass Analytic Gaussian Shadow) |
| :---: | :---: |
| ![zgpui Workbench — Porcelain Light](screenshots/workbench-light.png) | ![zgpui Workbench — Command Palette](screenshots/workbench-palette.png) |

---

## Architecture Highlights

`zgpui` explores Zed GPUI's core architectural model — **retained state**, an **immediate per-frame arena**, and **6 instanced SDF primitives** — implemented from scratch in ~24.5k lines of pure Zig:

- **Retained State + Immediate Views:** Generational `EntityStore`, observer-driven dirty rendering (`0%` CPU when idle in `poll()` / `GetMessageW()`), modal-aware `FocusTree`, and cascading contextual `Keymap`.
- **Per-Frame Arena Flexbox Layout:** Pure-Zig CSS Flexbox subset (`row`/`column`, `grow`/`shrink`/`basis`, §4.5 automatic min-size, §9.7 freeze handling, `justify`/`align`, `gap`, `padding`, `margin`, `border`, `absolute`, `overflow`) reset in `O(1)` via double-buffered frame arenas with `.retain_capacity`.
- **3-Phase Element Pipeline (`layout` → `prepaint` → `paint`):** Fluent `Div`, `TextElement`, `O(visible)` `VirtualList` (benchmarked at `100,000` rows), stable-ID hit testing, and nested/stacked `AnchoredOverlay` modals.
- **6-Primitive SDF Scene Graph:** Rounded quads with borders & gradients, single-pass Evan Wallace `erf` Gaussian shadows, `R8` monochrome glyph sprites, `RGBA8` polychrome icon sprites, straight/wavy diagnostic underlines, and clipped vector paths.
- **Zero-Dependency TrueType Typography:** Pure-Zig `.ttf` parser (`head`, `hhea`, `maxp`, `hmtx`, `loca`, `glyf` simple + compound, `cmap` 4/12, legacy format-0 `kern`), analytic signed-area scanline rasterizer, auto-growing dual shelf-packed `GlyphAtlas` (with frame-boundary deferred reset when capped), `O(1)` doubly-linked 2,048-slot LRU shaped-line cache, and delta-undo UTF-8 `TextEditor`.
- **Four Backends, Zero External Headers:**
  - `NullGpu` + `TestPlatform` — deterministic headless unit, golden, and fuzz testing.
  - `SoftGpu` + `png.zig` — single-threaded CPU SDF reference rasterizer + pure-Zig straight-RGBA8 PNG encoder.
  - `wayland.zig` — pure-Zig Linux Wayland wire-protocol client (`SoftGpu` over double-buffered `wl_shm` via `memfd_create` + `SCM_RIGHTS`, `xdg-shell`, `wl_pointer`, `wl_keyboard` with key repeat, dirty-aware `poll()`).
  - `d3d11_win32.zig` — native Windows x86_64 Win32 + Direct3D 11 GPU backend (`D3DCompile` HLSL SM 5.0, per-monitor HiDPI, IME, clipboard, cursor styles, device-lost recovery), cross-compiled from Linux into a `1.4 MiB` `ReleaseFast` PE32+ GUI `.exe`.

---

## Current Scope & Limitations (Implemented vs Planned)

`zgpui` is an active `v0.1.1` systems prototype, not yet a drop-in production desktop UI framework.

| Area | Implemented Today | Planned / Not Yet Implemented |
| :--- | :--- | :--- |
| **Linux Rendering** | CPU `SoftGpu` rasterization over double-buffered Wayland `wl_shm` (`XRGB8888`) | Native Linux GPU backend (Vulkan / WebGPU / OpenGL) and damage tracking |
| **Windows Rendering** | Native Win32 + Direct3D 11 (`d3d11_win32.zig`) cross-compiled & semantically checked from Linux | Live Windows CI runner verification and automated HLSL↔`SoftGpu` GPU pixel-parity tests |
| **WGSL Shaders** | Parity-authored WGSL source constants in `src/shaders.zig` aligned with HLSL & `SoftGpu` math | Live WebGPU/Vulkan backend compiling and validating WGSL at runtime |
| **Typography & Text** | Latin/UTF-8 `cmap` 4/12 + legacy format-0 `kern`; single-line `TextElement`; built-in 8×14 bitmap fallback; grapheme-aware `TextEditor` (combining marks, ZWJ, RI flags, atomic `\r\n`) | Multi-line text wrapping / ellipsis, HarfBuzz / GSUB / GPOS shaping & ligatures, BiDi, system font fallback chains, color emoji tables |
| **Linux Keyboard & DPI** | Wayland `wl_keyboard` US-ASCII evdev mapping + `repeat_info` key repeat; `1.0×` scale | `xkbcommon` layout parsing, non-ASCII Wayland IME, Wayland clipboard/cursor shapes, fractional Wayland scaling |
| **App / Event Model** | Single-window `Window`-owned `EntityStore`, flat z-ordered hitbox dispatch, strict painter-order batching, uniform-height `VirtualList` | Multi-window shared app store, async executors/timers, capture/bubble event propagation, view caching, overlap-aware batch reordering, variable-height lists, OS accessibility tree (UIA / AT-SPI) |

---

## Measured Floor (`zig build bench`, ReleaseFast, 1280×800)

Measured with real system DejaVu TrueType fonts on `x86_64-linux`:

| Benchmark | Measured Result | Notes |
| :--- | :--- | :--- |
| **100k-row `VirtualList` CPU frame build** (`NullGpu`, static viewport, warm cache) | **mean = `161.01 µs`**, **p50 = `144.82 µs`**, **p99 = `581.20 µs`** (`22 / 100,000` rows, `2,009` prims, `58` batches) | CPU layout + prepaint + paint + batch only (no raster/present). **`0` allocs / `0` bytes** across `100` consecutive dirty frames |
| **Continuous scrolling with unique row strings** (`100k` rows, `NullGpu`, `O(1)` LRU) | Warmup (`150` frames): `91/150` alloc frames (`1,301 KiB`), **p50 = `178.48 µs`**<br>Post-warmup saturated LRU (`500` frames, `22` misses/frame, `89.2%` hit rate): **mean = `227.63 µs`**, **p50 = `204.08 µs`**, **p99 = `605.07 µs`** | **`0` post-warmup allocs (`0/500` frames, `0` bytes)** once all `2,048` LRU slots converge; `>2.1×` faster than prior `O(2,048)` scan (~`492 µs`) |
| **Shaped-line cache latency** (`8` lines × `500` warm rounds) | Cold raster+shape: **`468.78 µs`** · Warm-atlas uncached shape: **`191.49 µs`** · Cache hit: **`0.309 µs`** (`38.6 ns/line`) | **`620.5×`** faster than warm-atlas uncached shaping (**`1,519.1×`** vs cold raster+shape); live scrolling hit rate is `89.2%` above |
| **`SoftGpu` 1280×800 `BenchApp` CPU SDF rasterization** (`200` frames, single-threaded) | **mean = `4.895 ms`**, **p50 = `4.196 ms`** (**`238.3 FPS`**), **p95 = `9.385 ms`**, **p99 = `12.984 ms`** | Full-frame CPU software raster (`2,009` prims, `58` batches, no damage tracking). Full Workbench screenshots: `4.80–4.81 ms` (`2,230–2,236` prims, `114` batches) / `17.80 ms` with modal Gaussian shadow (`2,585` prims, `152` batches) |
| **`TextEditor` delta-undo memory** (`1 MiB` buffer × `128` distinct edits) | Retained history: **`28.72 KiB`** (`29,408 B`) · Total allocated: **`56.25 KiB`** (`265` ops) | **`2,330×` smaller** than naive `128.0 MiB` full-buffer snapshots (`4,565×` smaller retained); exact `128`-step undo/redo round-trip verified |
| **Headless unit + fuzz test suite (`zig build test`)** | **`84 / 84 PASS`** (`~1 s`, `18 MiB` MaxRSS, **`0` leaks**) | Includes `21` adversarial fuzz & hardening regression tests under `std.testing.allocator` |
| **Native Windows Win32 + D3D11 binary (`ReleaseFast`)** | **`1.4 MiB`** (`1,416,704 B`) PE32+ GUI x86-64 executable | Cross-compiled from Linux with zero SDK headers (not yet runtime-verified on Windows hardware) |

---

## Quickstart

Requires **Zig `0.17.0`**.

```bash
# Run full headless unit + adversarial fuzz suite (84/84 tests, leak-checked)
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
| `Ctrl+K` | Toggle floating Command Palette overlay |
| `Ctrl+T` | Toggle Slate Dark / Porcelain Light theme |
| `Ctrl+G` | Jump 100,000-row Event Stream to row `#50,000` |
| `Esc` | Dismiss Command Palette |
| Mouse Wheel | Smooth virtual scroll on 100,000-row table |
| Click / Type | Focus editor, switch tabs, filter commands, type UTF-8, `Ctrl+Z` / `Ctrl+Y` undo/redo |

---

## Documentation

- [SPEC.md](SPEC.md) — Architecture diagram, invariants, 6-primitive SDF contract, module map, and honest implemented-vs-planned scope.
- [VERIFICATION.md](VERIFICATION.md) — Adversarial testing methodology, hardening regression catalog, and multi-target verification scorecard.

## License

[MIT](LICENSE)
