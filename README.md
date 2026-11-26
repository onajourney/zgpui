# zgpui

**A zero-dependency, floor-engineered GPU UI framework in pure Zig (`0.17.0`), modeled on Zed's GPUI.**

No C/C++ libraries. No FreeType or HarfBuzz headers. No vendor SDKs. No persistent DOM heap. **Zero steady-state per-frame heap allocations.**

![zgpui Workbench — Slate Dark](screenshots/workbench-dark.png)

| Porcelain Light | Command Palette (Single-Pass Analytic Gaussian Shadow) |
| :---: | :---: |
| ![zgpui Workbench — Porcelain Light](screenshots/workbench-light.png) | ![zgpui Workbench — Command Palette](screenshots/workbench-palette.png) |

---

## Why zgpui?

Most desktop UI frameworks pull in a browser engine, a multi-megabyte C dependency tree, or a retained DOM that allocates on every frame. `zgpui` follows GPUI's core architectural insight — almost every modern desktop app reduces to **retained state**, an **immediate per-frame arena**, and **6 instanced GPU primitives** — implemented from scratch in ~20k lines of pure Zig:

- **Retained State + Immediate Views:** Generational `EntityStore`, observer-driven dirty rendering (`0%` idle CPU in `poll()` / `GetMessageW()`), `FocusTree`, and contextual `Keymap`.
- **Per-Frame Arena Flexbox Layout:** Pure-Zig CSS Flexbox subset (`row`/`column`, `grow`/`shrink`/`basis`, `justify`/`align`, `gap`, `padding`, `margin`, `border`, `absolute`, `overflow`) reset in `O(1)` with `.retain_capacity`.
- **3-Phase Element Pipeline (`layout` → `prepaint` → `paint`):** Fluent `Div`, `TextElement`, `O(visible)` `VirtualList` (benchmarked at `100,000` rows), and z-ordered `AnchoredOverlay`.
- **6-Primitive SDF Renderer:** Rounded quads with borders & gradients, single-pass Evan Wallace `erf` Gaussian shadows, `R8` monochrome glyph sprites, `RGBA8` polychrome icon sprites, straight/wavy diagnostic underlines, and clipped vector paths — matching HLSL (SM 5.0), WGSL, and CPU reference SDF math identically.
- **Zero-Dependency TrueType Typography:** Pure-Zig `.ttf` parser (`head`, `hhea`, `maxp`, `hmtx`, `loca`, `glyf` simple + compound, `cmap` 4/12, `kern`), analytic signed-area scanline rasterizer, dual shelf-packed `GlyphAtlas`, bounded LRU shaped-line cache, and UTF-8/ZWJ-safe `TextEditor`.
- **Four Backends, Zero External Headers:**
  - `NullGpu` + `TestPlatform` — deterministic headless unit, golden, and fuzz testing.
  - `SoftGpu` + `png.zig` — exact CPU SDF reference rasterizer (~250–320 FPS at 1280×800) + pure-Zig PNG encoder.
  - `wayland.zig` — pure-Zig Linux Wayland wire-protocol client (`wl_shm` via `memfd_create` + `SCM_RIGHTS`, `xdg-shell`, `wl_pointer`, `wl_keyboard`, event-driven `poll()`).
  - `d3d11_win32.zig` — native Windows x86_64 Win32 + Direct3D 11 GPU backend (`D3DCompile` HLSL, HiDPI, IME, clipboard) cross-compiled directly from Linux into a `1.3 MiB` `ReleaseFast` PE32+ `.exe`.

---

## Measured Floor (`zig build bench`, ReleaseFast, 1280×800)

Measured with real system DejaVu TrueType fonts on `x86_64-linux`:

| Benchmark | Measured Result |
| :--- | :--- |
| **100,000-row `VirtualList` full frame** (`layout` + `prepaint` + `paint` + `batch`) | **p50 = `145–178 µs`**, **p99 = `202–267 µs`** (`22 / 100,000` rows materialized, `2,021` primitives, `58` batches) |
| **Steady-state heap allocations (100 dirty frames)** | **`0` allocs, `0` resizes, `0` remaps, `0` frees, `0` bytes** |
| **Shaped-line cache** (`8` lines × `500` warm rounds) | **`99.80%` hit rate** (`293–710 µs` cold → `0.27–0.32 µs` warm, **1,090–2,243× speedup**) |
| **`SoftGpu` 1280×800 CPU SDF rasterization** | **p50 = `3.1–4.0 ms`** (**250–323 FPS** on CPU alone) |
| **Headless unit + fuzz test suite (`zig build test`)** | **60 / 60 PASS** (`542 ms`, `18 MiB` MaxRSS, **0 leaks**) |
| **Native Windows Win32 + D3D11 binary (`ReleaseFast`)** | **`1.3 MiB`** PE32+ x86-64 executable (zero SDK headers) |

---

## Quickstart

Requires **Zig `0.17.0`**.

```bash
# Run full headless unit + adversarial fuzz suite (60/60 tests, leak-checked)
zig build test

# Run ReleaseFast performance & zero-steady-state-allocation benchmark
zig build bench

# Render crisp 1280x800 PNG screenshots via SoftGpu + pure-Zig TTF
zig build workbench -- --screenshot workbench-dark.png --theme dark
zig build workbench -- --screenshot workbench-palette.png --theme light --palette

# Launch live interactive Linux / WSLg Wayland window
zig build workbench -- --wayland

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
| Mouse Wheel | Smooth virtual scroll on 100,000-row table or editor |
| Click / Type | Focus editor, switch tabs, filter commands, type UTF-8 |

---

## Documentation

- [SPEC.md](SPEC.md) — Architecture diagram, invariants, 6-primitive SDF contract, and module map.
- [VERIFICATION.md](VERIFICATION.md) — Adversarial fuzzing methodology, 11 hardening fixes caught and regression-tested, and multi-target verification scorecard.

## License

[MIT](LICENSE)
