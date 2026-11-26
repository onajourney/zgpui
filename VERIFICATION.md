# zgpui Verification & Adversarial Testing Report

**Toolchain:** Zig `0.17.0` (`x86_64-linux` host + `x86_64-windows-gnu` cross-target)  
**Gate Verdict:** **PASS** — `60 / 60` headless tests & fuzz suites passing (`0` leaks under `std.testing.allocator`), `0` steady-state heap allocations per frame, `11 / 11` adversarial audit findings fixed and regression-tested, and `3 / 3` rendered PNG screenshots visually verified.

---

## 1. Executive Scorecard

| Gate | Requirement | Measured Result | Verdict |
|------|-------------|-----------------|---------|
| Full Headless Unit + Fuzz Suite (`zig build test`) | All unit & adversarial fuzz tests pass, 0 leaks | **60 / 60 PASS** (`~540 ms`, MaxRSS `18 MiB`, `0` leaked bytes under `std.testing.allocator`) | **PASS** |
| Adversarial Fuzz Suite (`src/fuzz_test.zig`) | Flexbox torture, 200+ hostile TTFs, 500+ Unicode editor ops, 64×64 atlas chaos, 50-frame 0-alloc gate, SDF scissor clip | **13 dedicated fuzz/invariant tests**: 500 random flex trees + 250/600-level deep trees, 250 hostile TTF buffers + crafted exploits, 600 Unicode/ZWJ/invalid-UTF-8 editor ops, 300 glyphs on 64×64 atlas, 50-frame 100k-row `VirtualList` steady-state gate, 6-primitive SDF scissor clip (1x/fractional/2x HiDPI) | **PASS** |
| Zero Steady-State Heap Allocation Gate | 0 backing-heap allocs/frame in steady state | **0 allocs, 0 resizes, 0 remaps, 0 frees, 0 bytes** across **100** consecutive dirty frames (`bench`) and **50** theme/scroll/palette frames (`fuzz_test`) | **PASS** |
| ReleaseFast Performance Floor (`zig build bench`) | 100k-row `VirtualList` latency, cache hit rate, CPU SDF FPS | 100k `VirtualList`: **p50 = 145–178 µs**, **p99 = 202–267 µs** (`22 / 100,000` visible rows, `2,021` primitives, `58` batches); Shaped-line cache **99.80%** hit rate (**1,090–2,243×** speedup); `SoftGpu` 1280×800 **p50 = 3.1–4.0 ms (250–323 FPS)** | **PASS** |
| Native Windows Cross-Compile (`zig build windows`) | Real PE32+ x86_64 Win32 + D3D11 `.exe`, 0 errors | **PASS** — `zgpui-workbench-win64.exe` (`PE32+ executable (console) x86-64, for MS Windows, 7 sections`): **1.3 MiB** `ReleaseFast` / **3.8 MiB** `Debug` | **PASS** |
| Native Linux Build (`zig build`) | Native Linux x86_64 ELF executable | **PASS** — `zgpui-workbench` (`ELF 64-bit LSB executable, x86-64, statically linked`): **6.4 MiB** `ReleaseFast` / **26 MiB** `Debug` | **PASS** |
| Wayland Protocol Suite (`src/wayland.zig`) | Wire marshaling + compositor protocol tests | **7 / 7 PASS** — wire encode/decode, malformed-header rejection, evdev keymap, `socketpair` mock compositor (`memfd_create` + `SCM_RIGHTS` + `ping/pong` + pointer/keyboard), and live Wayland registry handshake | **PASS** |
| Visual Inspection (`screenshots/`) | Crisp TrueType text, Flexbox alignment, rounded SDF corners, Gaussian shadow, wavy squiggles | **3 / 3 CLEARED** (`workbench-dark.png`, `workbench-light.png`, `workbench-palette.png` — 0 visual defects) | **PASS** |

---

## 2. Adversarial Audit Hardening Fixes (11 / 11 Resolved & Regression-Tested)

Every defect below was discovered during independent adversarial code review and fuzzing, fixed, and locked behind automated regression tests in `src/fuzz_test.zig` and module unit tests:

| # | Module | Defect & Trigger | Fix & Verification |
|---|--------|------------------|--------------------|
| 1 | `src/layout.zig` | **CSS Flexbox §9.7 pre-freeze violation:** When Child A's `flex_base` exceeded `max_width` under positive free space, leaving A unfrozen collapsed sibling B to `0 px`. | Added §9.7 Step 3 pre-loop clamp freeze and Step 4d signed `total_violation` freeze direction. Verified in `fuzz_test.zig`. |
| 2 | `src/wayland.zig` | **Spurious `EAGAIN` closed the window:** `recvBytesAndDrainFds` returned `0` for both `EAGAIN` and EOF, and checked `POLL.HUP` before draining `POLL.IN`. | Changed `recvBytesAndDrainFds` to return `?usize` (`null` on `EAGAIN`, `0` on EOF) and drained `POLL.IN` first. |
| 3 | `src/wayland.zig` | **`mmap` leak on `sendmsg` error:** `recreateShmBuffer` closed `mfd` via `errdefer` without unmapping the SHM buffer. | Added `errdefer _ = linux.munmap(ptr, byte_size)`. |
| 4 | `src/wayland.zig` | **Unframed wire payload decode:** `processRxBuffer` passed the full `rx_buf` decoder instead of slicing per-message payload bounds. | Framed per-message `WireDecoder` slices in both `processRxBuffer` and `probeLiveHandshake`. |
| 5 | `src/wayland.zig` | **Overflow on hostile `xdg_toplevel.configure`:** Large dimensions could overflow `w * 4` or panic on `i32` cast. | Clamped dimensions to `max_surface_dim = 8192` with checked multiplication and `i32` bounds check. |
| 6 | `src/ttf.zig` | **Panic on hostile nested compound `.ttf` scale blowup:** 8-level nested `WE_HAVE_A_TWO_BY_TWO` compound glyph pushed finite coordinates past `i32` bounds before `@intFromFloat`, plus subnormal `1.0 / (y1 - y0)` hazard in analytic rasterizer. | Added coordinate range (`[-32768, 32768]`) and span (`<= MAX_GLYPH_DIM`) validation returning `error.InvalidGlyph`, plus `total_dy <= 1e-6` / `isFinite(dx_dy)` guards. |
| 7 | `src/editor.zig` | **OOM double-free in `undo()` / `redo()`:** `errdefer` freed snapshot text even after ownership transferred to the undo/redo stack if buffer re-allocation failed. | Pre-reserved `self.buf.ensureTotalCapacity` before stack transfer and used `appendSliceAssumeCapacity`; verified with `std.testing.FailingAllocator`. |
| 8 | `src/window.zig` | **HiDPI 75% viewport crop:** `Window.init` and `dispatchInput(.resize)` passed logical dimensions instead of physical pixels (`ceil(logical * scale)`) to `gpu.resize`. | Passed clamped physical pixel dimensions to `gpu.resize` in both paths; verified at 1.5x and 2.0x HiDPI. |
| 9 | `src/d3d11_win32.zig` | **Inverted vertical wheel on Windows:** `WM_MOUSEWHEEL` sends `+120` for scroll up, opposite `Window.scrollBy` and `wayland.zig`. | Negated vertical `WM_MOUSEWHEEL` delta while preserving positive-right `WM_MOUSEHWHEEL`. |
| 10 | `src/d3d11_win32.zig` | **Broken exponential buffer growth:** `DynamicStructuredBuffer.upload` reset `capacity = 0` via `release()` before computing `capacity * 2`. | Saved `prev_cap` prior to `release()` with checked `ByteWidth` overflow guard. |
| 11 | `src/d3d11_win32.zig` | **Null-deref hazard on `CreateBuffer` failure:** `uploadPathVertices` cleared `path_vb` without resetting `path_vb_cap = 0`. | Reset `path_vb_cap = 0` alongside `path_vb = null` and guarded null buffer dereference. |

---

## 3. Adversarial & Fuzz Suite Details (`src/fuzz_test.zig`)

Run with:

```bash
zig build test --summary all
```

1. **`CountingAllocator` & `Scene.clear()` 50-frame 0-alloc proof:** Verified 0 heap allocations across 50 scene rebuilds.
2. **`EntityStore` churn (400 random ops):** Generational rejection, cross-type handle rejection, re-entrant observer removal, and 0 allocations on `notifyEntity`.
3. **`FocusTree` + `Keymap`:** Ancestor cycle rejection, focus promotion on ancestor removal, and 0 allocations across 100 `resolve` + tab-order traversals.
4. **Flexbox torture:** `NaN`, `+inf`, `-inf`, negative dimensions/margins/gaps, `1e30` sizes, zero-size containers, hostile `MeasureFn`, and **250-level / 600-level deep trees** (exceeding `MAX_LAYOUT_DEPTH = 512`).
5. **Flexbox CSS §9.7 pre-freeze invariant** and **500 seeded random flex trees** verifying finite, non-negative bounds and containment.
6. **TTF crafted exploits + 250 hostile-bytes fuzz cases:** Cyclic compound glyphs, 8-level 2×2 compound blowup, zeroed/random headers, 120 mutated `DejaVuSans.ttf` buffers, and 100 truncated prefixes — **0 panics, 0 OOMs, 0 leaks**.
7. **Unicode `TextEditor` torture (600 random ops) + OOM undo/redo:** Invalid UTF-8 bytes, truncated sequences, illegal surrogates, overlong encodings, 4-byte + ZWJ compound emoji, combining marks, and IME preedit/commit — valid UTF-8 and cursor boundaries asserted after every op.
8. **`GlyphAtlas` `64×64` exhaustion chaos:** 300 distinct glyphs + 30 polychrome icons verifying clean generation rollover and valid re-rasterization.
9. **50-frame steady-state 0-alloc & leak gate:** Full `TestWindow` + 100k-row `VirtualList` scrolling + theme switches + Command Palette toggles + resizes.
10. **`SoftGpu` 6-primitive SDF & strict `ContentMask` scissor clip invariant + HiDPI 2x gate:** Verified 0 pixels bleed outside integer, fractional, and 2x HiDPI scissor rects.
