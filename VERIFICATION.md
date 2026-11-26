# zgpui Verification & Adversarial Testing Report

**Version:** `v0.2.0` (MIT Axiomatic Design Decoupling Pass)  
**Toolchain:** Zig `0.17.0` (`x86_64-linux` host + `x86_64-windows-gnu` cross-target)  
**Gate Verdict:** **PASS (Host Headless + DAG + Multi-Window + Cross-Compile)** — `95 / 95` headless unit, protocol, DAG, multi-window, and adversarial fuzz/regression tests passing (`0` leaks under `std.testing.allocator`), verified `21/21` zero-cycle strictly lower-triangular import DAG, verified `0` steady-state and `0/500` post-warmup scrolling allocations, and `3 / 3` refreshed `v0.2.0` workbench PNG screenshots visually verified. *(Windows Direct3D 11 binary is cross-compiled and semantically verified on Linux; live Windows hardware execution is not yet covered by CI.)*

---

## 1. Executive Scorecard (`v0.2.0`)

| Gate | Requirement | Measured Result | Verdict |
|------|-------------|-----------------|---------|
| Full Headless Unit + Fuzz + DAG Suite (`zig build test --summary all`) | All unit, protocol, DAG, multi-window, and adversarial regression tests pass with 0 leaks | **`95 / 95` PASS** (`5 s`, MaxRSS `23 MiB`, `0` leaked bytes under `std.testing.allocator`) | **PASS** |
| Strict Zero-Cycle Import DAG Gate (`src/fuzz_test.zig`) | Tarjan SCC + Kahn topological sort across all `src/*.zig` library modules; 0 upward `▲` imports | **`21 / 21` library modules**, **`0` SCCs of size `> 1`**, **`0` cycles**, strictly layered `L0`–`L9` (`element.zig` has 0 `@import("window.zig")`) | **PASS** |
| Adversarial Fuzz & Invariant Suite (`src/fuzz_test.zig`) | All 21 prior fuzz/regression tests + 4 new v0.2.0 Axiomatic-Design invariant tests | **`25` dedicated fuzz & invariant tests** passing with `0` leaks | **PASS** |
| Static Steady-State 0-Alloc Gate (`bench [1]` & `fuzz_test`) | 0 backing-heap allocs/frame once caches are warm | **`0` allocs, `0` resizes, `0` remaps, `0` frees, `0` bytes** across `100` consecutive dirty frames (`bench [1]`: **mean `244.95 µs`**, **p50 `236.85 µs`**, **p99 `357.45 µs`**) and `50` theme/scroll/palette frames (`fuzz_test`) | **PASS** |
| Continuous Scrolling `O(1)` LRU Gate (`bench [2]`) | Honest warmup + post-warmup scrolling with unique row strings (`100k` rows, `NullGpu`) | Warmup (`150` frames): `91/150` alloc frames (`6,003` allocs, `1,301 KiB`), **p50 = `264.74 µs`**; Saturated LRU (`500` frames, `22.0` misses/frame, `78.4%` paint-phase hit rate): **p50 = `304.33 µs`**, **mean = `762.93 µs`**, **`0/500` post-warmup alloc frames (`0` bytes)** | **PASS** |
| Shaped-Line Cache & `SoftGpu` CPU Floor (`bench [3]` & `[4]`) | Apples-to-apples cache latency + `200`-frame `SoftGpu` rasterization | Cache hit **`0.668 µs`** (`83.5 ns/line`) vs **`199.81 µs`** warm-atlas uncached (`299.0×`) & **`4,796.33 µs`** cold (`7,178.4×`); `SoftGpu` 1280×800 `BenchApp` (`200` frames, host loadavg ~12–16): **mean = `18.395 ms`**, **p50 = `17.632 ms` (`56.7 FPS`)**, **p95 = `34.846 ms`**, **p99 = `44.734 ms`** | **PASS** |
| `TextEditor` Delta-Undo Memory Gate (`bench [5]`) | O(edit) memory for `1 MiB` buffer × `128` distinct edits | Retained **`28.72 KiB`** (`29,408 B`), total allocated **`56.25 KiB`** (`57,600 B`, `265` ops) vs **`128.0 MiB`** naive snapshots (**`2,330×` smaller**); exact 128× undo/redo round-trip verified | **PASS** |
| Native Linux Build (`zig build -Doptimize=ReleaseFast`) | Native Linux x86_64 ELF executable | **PASS** — `zgpui-workbench` (`ELF 64-bit LSB executable, x86-64, statically linked`): **`6.6 MiB`** (`6,915,968 B`) | **PASS** |
| Native Windows Cross-Compile (`zig build windows -Doptimize=ReleaseFast`) | PE32+ GUI x86_64 Win32 + D3D11 `.exe` + Windows-target sema (0 process globals) | **BUILD PASS** — `zgpui-workbench-win64.exe` (`PE32+ executable (GUI) x86-64, for MS Windows, 7 sections`): **`1.34 MiB`** (`1,410,048 B`). *(Runtime execution on Windows GPU hardware not yet tested.)* | **BUILD PASS** |
| Wayland Protocol Suite (`src/wayland.zig`) | Wire framing, double-buffered SHM, mock compositor & key repeat | **`7 / 7` PASS** — wire encode/decode, malformed-header rejection, evdev keymap, `socketpair` mock compositor (`memfd_create` + `SCM_RIGHTS` + `wl_buffer.release` double buffering + `ping/pong` + pointer/keyboard + `repeat_info`). | **PASS** |
| Visual Inspection (`screenshots/`) | Fresh `v0.2.0` footer, live measured telemetry, crisp TTF text, SDF corners, Gaussian shadow, wavy squiggles, `0` steady-state allocs | **`3 / 3` CLEARED** (`workbench-dark.png`: `2,242p / 114 bat`, `workbench-light.png`: `2,248p / 114 bat`, `workbench-palette.png`: `2,596p / 152 bat`; all `steady_allocs = 0`) | **PASS** |

---

## 2. v0.2.0 MIT Axiomatic Design Decoupling Verification (4 New Automated Invariant Gates)

All four architectural decouplings landed cleanly and are locked by automated tests in `src/fuzz_test.zig` (and unit tests in `src/app.zig`, `src/text.zig`, `src/frame.zig`, `src/element.zig`, `src/window.zig`, `src/test_platform.zig`, `src/d3d11_win32.zig`):

| # | Decoupling & Invariant | Automated Verification (`src/fuzz_test.zig`) | Result |
|---|------------------------|----------------------------------------------|--------|
| 1 | **Strict Zero-Cycle Import DAG (`element.zig <-> window.zig` broken via `frame.zig`):** `src/frame.zig` (`L5`) holds per-frame state and type-erased `DeferredOverlay`; `src/element.zig` (`L6`) has zero `@import("window.zig")`. | Scans all `21` `src/*.zig` library modules, parses active `@import("*.zig")` edges, runs Tarjan's SCC (`0` SCCs of size `> 1`), Kahn's topological sort (`21/21` ordered), and asserts explicit absence of every upward edge (`element->window`, `frame->element/window`, `app->frame/element/window`, `text->window/frame/element`, `d3d11_win32->window/frame/element/app`). | **PASS** |
| 2 | **Pure-Metric `measureText` Zero-Atlas-Side-Effect & Zero-Allocation:** `TextSystem.measureText(*const TextSystem, ...) Size` computes exact layout dimensions purely from font metrics without touching `GlyphAtlas` or allocating memory. | Calls `measureText` across `100` varied ASCII/Unicode/kerning strings and 4 fonts on a fresh `TextSystem` wrapped in `CountingAllocator`; asserts `atlas.stats().mono_glyph_count == 0`, `atlas.pendingUpload(.monochrome) == null`, `totalAllocOps() == 0`, and `< 1e-3 px` width parity with `shapeLine`. | **PASS** |
| 3 | **Multi-Window Mixed-DPI (`1.0×` + `2.0×`) Shared-`App`:** One `App` (`EntityStore` + stateless-DPI `TextSystem`) shared by Window A (`1.0×`) and Window B (`2.0×`) on separate `SoftGpu` surfaces. | Mutates a shared entity -> asserts BOTH windows mark dirty and clear dirty independently; renders `20` alternating `1.0×`/`2.0×` frames -> asserts `0` cache evictions, `0` misses, distinct physical glyph heights (`max_h_b > max_h_a`) coexisting in the shared atlas, visible rasterized text on both independent GPUs (`syncAtlasToGpuTracked`), and `0` leaks. | **PASS** |
| 4 | **Declarative Chrome Drag Regions (`hitTestChrome`) & Instance-Bound `WindowHandle`:** `.windowDragRegion()` top bar drags natively on empty space/brand while interactive controls and open modals remain clickable and never drag through. | Renders a `.windowDragRegion()` top bar with brand badge, clickable tabs, action buttons, `WindowHandle` min/max/close controls, and toggleable modal backdrop -> asserts `hitTestChrome == .caption` on brand/empty middle stretch, `.client` on tabs/buttons/body, `.client` everywhere behind an open modal backdrop, and exact `WindowControlVTable` invocation on control clicks. | **PASS** |

---

## 3. Prior v0.1.1 Hardening Pass (All 11 Fixes Retained & Passing)

Every v0.1.1 defect fix remains locked by tests in `src/fuzz_test.zig` and module suites:

1. `src/window.zig`, `src/frame.zig`, `src/element.zig`: Index-based deferred overlay loop (`MAX_DEFERRED_OVERLAYS = 128`) sorted by `(z_index, prepaint_order)` — verified with 20-deep nested overlays and 32-overlay growth stress.
2. `src/frame.zig`: Double-buffered `frame_arenas: [2]ArenaAllocator` reset only in `beginFrame()` — verified multi-chunk arena callback `ctx` survival across `endFrame()` → `dispatchInput()`.
3. `src/frame.zig`: Stable `(element_id, ctx, cb)` `HandlerIdentity` + direct hover-leave delivery — verified tree-reorder click survival, mismatched press/release rejection, and hover-leave isolation.
4. `src/element.zig`, `src/frame.zig`: Uniform `ov.z_index` per modal overlay + occlusion-aware `isHitboxHovered` — verified stacked `z=100`/`z=101` modal click-through blocking and `zIndex(maxInt(i32))` safety.
5. `src/atlas.zig`, `src/text.zig`, `src/frame.zig`: In-place `Plane.growFor()` and frame-boundary deferred overflow reset — verified pixel-for-pixel preservation on both growable and fixed-cap 64×64 atlases.
6. `src/editor.zig`: Bounded delta `EditRecord` undo/redo with coalescing, OOM pre-reservation, and inverse/forward `adjustDiagnosticsForEdit` — verified `28.72 KiB` retained for `1 MiB × 128` edits and exact diagnostic restoration.
7. `src/d3d11_win32.zig`: Clean `WM_IME_COMPOSITION` / `WM_IME_ENDCOMPOSITION` handling without duplicate `WM_CHAR`.
8. `src/d3d11_win32.zig`: `WM_SYSKEYDOWN` / `WM_SYSCHAR` forwarding preserving `Alt+F4`, `Alt+Space`, and `F10`.
9. `src/text.zig`: `O(1)` intrusive doubly-linked LRU (`lru_head`/`lru_tail`/`free_head`) + monochrome atlas reset on font reload.
10. `src/layout.zig`, `src/focus.zig`, `src/frame.zig`, `src/element.zig`: Inner `content_bounds` scroll clamping/chaining, `AUTO_SCROLL_ID_BIT`, CSS §4.5 auto min-size & §9.7 fractional grow/shrink, `Keymap.resolveCandidates`, and modal-scoped `frame_focusables` Tab trap.
11. `src/shaders.zig`, `src/wayland.zig`, `src/d3d11_win32.zig`, `src/editor.zig`, `src/ttf.zig`: Clamped shader inner border radii, double-buffered `wl_shm` + `repeat_info` + `runEventLoopIfDirty`, Win32 `WM_DPICHANGED` / `DeviceLost` / `WindowHandle.setCursorStyle`, atomic `\r\n` & grapheme stepping.

---

## 4. Prior v0.1.0 Adversarial Hardening Fixes (11 / 11 Retained)

All 11 earlier hardening fixes remain locked by tests:

1. `src/layout.zig`: CSS Flexbox §9.7 pre-freeze violation and signed `total_violation` freeze direction.
2. `src/wayland.zig`: `EAGAIN` vs EOF distinction (`?usize`) and `POLL.IN` draining before `POLL.HUP`.
3. `src/wayland.zig`: `errdefer munmap` preventing SHM mapping leaks on `sendmsg` error.
4. `src/wayland.zig`: Per-message framed `WireDecoder` slices in `processRxBuffer` and `probeLiveHandshake`.
5. `src/wayland.zig`: Checked dimension clamping (`<= 8192`) on hostile `xdg_toplevel.configure`.
6. `src/ttf.zig`: Coordinate bounds (`[-32768, 32768]`) and `total_dy <= 1e-6` guards against 8-level 2×2 compound glyph blowups.
7. `src/editor.zig`: OOM-safe undo/redo pre-reservation (0 double-frees under `std.testing.FailingAllocator`).
8. `src/window.zig`: Physical pixel sizing (`ceil(logical * scale)`) on `Window.init` and resize at 1.5× / 2× HiDPI.
9. `src/d3d11_win32.zig`: Vertical `WM_MOUSEWHEEL` sign parity with Wayland and `Window.scrollBy`.
10. `src/d3d11_win32.zig`: Exponential `DynamicStructuredBuffer` growth preserving `prev_cap` with overflow check.
11. `src/d3d11_win32.zig`: Resetting `path_vb_cap = 0` alongside `path_vb = null` on `CreateBuffer` failure.

---

## 5. Adversarial Fuzz & Invariant Suite Details (`src/fuzz_test.zig`, 25 Tests)

Run with:

```bash
zig build test --summary all
```

- **v0.2.0 MIT Axiomatic-Design invariants (4 new tests):** Strict 21-module zero-cycle import DAG (Tarjan SCC + Kahn topological sort); pure-metric `measureText` zero-atlas-side-effect & zero-heap-allocation proof; multi-window mixed-DPI (`1.0×` + `2.0×`) shared-`App` dirty fanout & zero cache thrashing; declarative `.windowDragRegion()` / `hitTestChrome` (caption vs client vs modal backdrop) & `WindowHandle` control routing.
- **Memory & steady-state proofs:** `CountingAllocator`, 50-frame `Scene.clear()` 0-alloc proof, 50-frame 100k-row `VirtualList` + theme/scroll/palette 0-alloc & resize leak gate.
- **Core engine & layout torture:** `EntityStore` 400-op churn & re-entrant observer removal; `FocusTree` cycle rejection & 0-alloc Tab/Keymap resolution; Flexbox `NaN`/`±inf`/`1e30`/250-level/600-level deep trees, §9.7 pre-freeze invariant, and 500 seeded random flex trees.
- **v0.1.1 core & overlay regressions:** 20-level nested `AnchoredOverlay` + 32-overlay growth stress; multi-chunk frame-arena hitbox `ctx` survival across `endFrame()` → `dispatchInput()`; stable `element_id` click survival across tree reorders, mismatched press/release rejection, and hover-leave isolation; stacked `z=100`/`z=101` modal click-through blocking and `zIndex(maxInt(i32))` safety.
- **Typography, editor & atlas hardening:** Crafted cyclic & 8-level 2×2 compound `.ttf` exploits + 250 mutated/truncated/zeroed `DejaVuSans.ttf` buffers; 600 random Unicode/ZWJ/invalid-UTF-8 `TextEditor` ops + `FailingAllocator` undo/redo OOM safety; delta undo/redo diagnostic offset restoration & `O(edit)` memory proof; 64×64 `GlyphAtlas` fixed-cap exhaustion chaos + mid-frame growth and deferred-reset pixel-preservation verification.
- **Rasterizer & HiDPI invariants:** `SoftGpu` 6-primitive SDF strict `ContentMask` scissor clip (1×, fractional, and 2× HiDPI) + 2× / 1.5× physical viewport sizing gate.
