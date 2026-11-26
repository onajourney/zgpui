# zgpui Verification & Adversarial Testing Report

**Version:** `v0.1.1`  
**Toolchain:** Zig `0.17.0` (`x86_64-linux` host + `x86_64-windows-gnu` cross-target)  
**Gate Verdict:** **PASS (Host Headless + Cross-Compile)** — `84 / 84` headless unit, protocol, and adversarial fuzz/regression tests passing (`0` leaks under `std.testing.allocator`), verified steady-state 0-alloc and realistic scrolling benchmarks, and `3 / 3` refreshed workbench PNG screenshots visually verified with live measured telemetry. *(Windows Direct3D 11 binary is cross-compiled and semantically verified on Linux; live Windows hardware execution is not yet covered by CI.)*

---

## 1. Executive Scorecard

| Gate | Requirement | Measured Result | Verdict |
|------|-------------|-----------------|---------|
| Full Headless Unit + Fuzz Suite (`zig build test --summary all`) | All unit, protocol, and adversarial regression tests pass with 0 leaks | **`84 / 84` PASS** (`~1 s`, MaxRSS `18 MiB`, `0` leaked bytes under `std.testing.allocator`) | **PASS** |
| Adversarial Fuzz & Regression Suite (`src/fuzz_test.zig`) | Flexbox torture, 250 hostile TTFs, 600 Unicode editor ops, atlas growth/deferral, 50-frame 0-alloc, SDF scissor clip, v0.1.1 core/overlay/hitbox/editor/atlas regressions | **`21` dedicated fuzz & regression tests** passing with `0` leaks | **PASS** |
| Static Steady-State 0-Alloc Gate (`bench [1]` & `fuzz_test`) | 0 backing-heap allocs/frame once caches are warm | **`0` allocs, `0` resizes, `0` remaps, `0` frees, `0` bytes** across `100` consecutive dirty frames (`bench [1]`) and `50` theme/scroll/palette frames (`fuzz_test`) | **PASS** |
| Continuous Scrolling `O(1)` LRU Gate (`bench [2]`) | Honest warmup + post-warmup scrolling with unique row strings (`100k` rows, `NullGpu`) | Warmup (`150` frames): `91/150` alloc frames (`1,301 KiB`), **p50 = `178.48 µs`**; Saturated LRU (`500` frames, `22` misses/frame, `89.2%` hit rate): **mean = `227.63 µs`**, **p50 = `204.08 µs`**, **p99 = `605.07 µs`**, **`0/500` post-warmup alloc frames (`0` bytes)** | **PASS** |
| Shaped-Line Cache & `SoftGpu` CPU Floor (`bench [3]` & `[4]`) | Apples-to-apples cache latency + `200`-frame `SoftGpu` rasterization | Cache hit **`0.309 µs`** (`38.6 ns/line`) vs **`191.49 µs`** warm-atlas uncached (`620.5×`) & **`468.78 µs`** cold (`1,519.1×`); `SoftGpu` 1280×800 `BenchApp` (`200` frames): **mean = `4.895 ms`**, **p50 = `4.196 ms` (`238.3 FPS`)**, **p95 = `9.385 ms`**, **p99 = `12.984 ms`** | **PASS** |
| `TextEditor` Delta-Undo Memory Gate (`bench [5]`) | O(edit) memory for `1 MiB` buffer × `128` distinct edits | Retained **`28.72 KiB`** (`29,408 B`), total allocated **`56.25 KiB`** (`265` ops) vs **`128.0 MiB`** naive snapshots (**`2,330×` smaller**); exact 128× undo/redo round-trip verified | **PASS** |
| Native Linux Build (`zig build -Doptimize=ReleaseFast`) | Native Linux x86_64 ELF executable | **PASS** — `zgpui-workbench` (`ELF 64-bit LSB executable, x86-64, statically linked`): **`6.7 MiB`** (`6,953,080 B`) | **PASS** |
| Native Windows Cross-Compile (`zig build windows -Doptimize=ReleaseFast`) | PE32+ GUI x86_64 Win32 + D3D11 `.exe` + Windows-target sema | **BUILD PASS** — `zgpui-workbench-win64.exe` (`PE32+ executable (GUI) x86-64, for MS Windows, 7 sections`): **`1.4 MiB`** (`1,416,704 B`). *(Runtime execution on Windows GPU hardware not yet tested.)* | **BUILD PASS** |
| Wayland Protocol Suite (`src/wayland.zig`) | Wire framing, double-buffered SHM, mock compositor & key repeat | **`7 / 7` PASS** — wire encode/decode, malformed-header rejection, evdev keymap, `socketpair` mock compositor (`memfd_create` + `SCM_RIGHTS` + `wl_buffer.release` double buffering + `ping/pong` + pointer/keyboard + `repeat_info`). *(Live compositor probe gracefully skips when no compositor socket is present.)* | **PASS** |
| Visual Inspection (`screenshots/`) | Live measured telemetry (no hard-coded `"120fps"` badge), crisp TTF text, SDF corners, Gaussian shadow, wavy squiggles | **`3 / 3` CLEARED** (`workbench-dark.png`: `2,230p / 114 bat`, `workbench-light.png`: `2,236p / 114 bat`, `workbench-palette.png`: `2,585p / 152 bat`) | **PASS** |

---

## 2. v0.1.1 Hardening Pass (All High-Severity & Major Correctness Fixes)

Every defect below was identified during systematic audit, reproduced, fixed in place, and locked behind automated tests in `src/fuzz_test.zig` and module test suites:

| # | Module | Defect & Trigger | Fix & Verification |
|---|--------|------------------|--------------------|
| 1 | `src/window.zig`, `src/element.zig` | **Nested `AnchoredOverlay` UAF & missing layout:** Slice `for` iteration over `deferred_overlays.items` skipped overlays appended during `prepaintOverlayDeferred` and risked use-after-free on `ArrayList` reallocation. | Replaced with index-based loop capped at `MAX_DEFERRED_OVERLAYS = 128` and re-sorted by `(z_index, prepaint_order)`. Verified with 20-deep nested overlays and 32-overlay growth stress in `fuzz_test.zig`. |
| 2 | `src/window.zig` | **Dangling frame-arena hitbox `ctx` UAF:** Resetting `frame_arena` inside `endFrame()` freed arena chunks before `dispatchInput()` invoked hitbox callbacks. | Switched to double-buffered `frame_arenas: [2]ArenaAllocator` reset only in `beginFrame()`, preserving arena contexts across `dispatchInput()` with 0 steady-state allocs. Verified in `fuzz_test.zig`. |
| 3 | `src/window.zig` | **Cross-frame `HitboxId` click misfire & hover-leave misrouting:** Frame-local `HitboxId` ordinals restarted at `1` each frame, so re-rendering between `mouse_down` and `mouse_up` could fire the wrong element or send hover-leave to a never-hovered element. | Keyed press/click and hover state on stable `(element_id, ctx, cb)` identity with direct stored hover-leave delivery. Verified tree-reorder click survival, mismatched press/release rejection, and hover-leave isolation in `fuzz_test.zig`. |
| 4 | `src/element.zig`, `src/window.zig` | **Stacked modal z-band click-through, `zIndex(maxInt)` overflow & hover bleed:** Per-overlay `z` / `z+1` / `z+2` bands let modal `z=100` content sit above modal `z=101` backdrop and panicked on `zIndex(maxInt(i32))`; hover ignored occlusion. | Assigned every hitbox of an overlay the same `ov.z_index` stacked strictly by monotonic painter `order`, and added occlusion-aware `Window.isHitboxHovered`. Verified in `fuzz_test.zig`. |
| 5 | `src/atlas.zig`, `src/text.zig`, `src/window.zig` | **Mid-frame `GlyphAtlas` overflow pixel corruption:** Resetting an atlas mid-frame wiped pixels referenced by earlier sprites already emitted into the same `Scene`. | Added in-place `Plane.growFor()` (preserving tile `(x, y)` coordinates with zero generation bump up to cap) and deferred fixed-cap resets to `TextSystem.beginFrame()` with `needsRedrawAfterOverflow()`. Verified both paths pixel-for-pixel in `fuzz_test.zig`. |
| 6 | `src/editor.zig` | **Full-buffer undo copy (`O(N)` per keystroke) & diagnostic undo drift:** Every edit duped the entire buffer (up to `128×N` retained) and `undo()`/`redo()` did not restore diagnostic offsets. | Replaced full-buffer snapshots with bounded delta `EditRecord`s (with typing coalescing and OOM pre-reservation) and inverse/forward `adjustDiagnosticsForEdit` remapping. Verified `28.72 KiB` retained for `1 MiB × 128` edits and exact diagnostic restoration. |
| 7 | `src/d3d11_win32.zig` | **Windows IME double-commit & stuck preedit on cancel:** `WM_IME_COMPOSITION` dispatched `ime_commit` and still forwarded `GCS_RESULTSTR` to `DefWindowProcW` (emitting duplicate `WM_CHAR`), and lacked `WM_IME_ENDCOMPOSITION` handling. | Returned `0` after handling `GCS_RESULTSTR`, stripped `GCS_COMPSTR`, cleared preedit on empty/0 flags, and handled `WM_IME_ENDCOMPOSITION` (`0x010E`). |
| 8 | `src/d3d11_win32.zig` | **`WM_SYSKEYDOWN` swallowed Alt+F4 / Alt+Space / F10:** Shared handler with `WM_KEYDOWN` returned `0`, blocking system accelerators. | Separated `WM_SYSKEYDOWN` and forwarded to `DefWindowProcW`; handled `WM_SYSCHAR` cleanly preserving `Alt+Space`. |
| 9 | `src/text.zig` | **`O(2048)` linear LRU eviction bottleneck & font-reload stale bitmaps:** Evicting from the 2,048-slot line cache scanned all slots by value (~`492 µs` realistic scrolling frames); `loadFontFromMemory` retained old atlas bitmaps. | Replaced with `O(1)` intrusive doubly-linked LRU (`lru_head`/`lru_tail`/`free_head`), cutting saturated scrolling frames to `227.6 µs` mean (`204.1 µs` p50), and reset monochrome atlas on font reload. |
| 10 | `src/layout.zig`, `src/focus.zig`, `src/window.zig`, `src/element.zig` | **Scroll clamping, chaining, auto min-size, keymap cascade & modal Tab trap:** Wheel clamped to outer box, did not chain at boundaries, and auto scroll IDs collided with `element_id`; `overflow: scroll` lacked §4.5 auto min-size; declined deeper keymap actions stopped bubbling; Tab reached unrendered/occluded handles. | Clamped to `content_bounds`, chained scroll without no-op dirtying, namespaced auto scroll IDs with high bit, implemented §4.5 auto min-size & §9.7 fractional grow/shrink, added `Keymap.resolveCandidates`, and added modal-scoped `frame_focusables` Tab filtering. |
| 11 | `src/shaders.zig`, `src/wayland.zig`, `src/d3d11_win32.zig`, `src/editor.zig`, `src/ttf.zig` | **Shader border-radius parity, Wayland single-buffer tearing & key repeat, Win32 HiDPI/cursor/device-lost, CRLF & grapheme clusters:** Unclamped inner radii in HLSL/WGSL diverged from `SoftGpu`; Wayland reused busy SHM buffer and redrew on every mouse move; Win32 ignored `WM_DPICHANGED` rect, `Present` device-lost, and `cursor_style`; editor split `\r\n` and grapheme clusters on Up/Down. | Clamped outer radii before inner-radius subtraction in HLSL & WGSL; upgraded Wayland to double-buffered `wl_shm` + `repeat_info` + `runEventLoopIfDirty`; fixed Win32 `WM_DPICHANGED`, `GetSystemMetricsForDpi`, `DeviceLost` recovery, and `setCursorStyle`; made `\r\n` and grapheme clusters atomic with sticky `goal_col`. |

---

## 3. Prior v0.1.0 Adversarial Hardening Fixes (11 / 11 Retained)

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

## 4. Adversarial Fuzz & Regression Suite Details (`src/fuzz_test.zig`, 21 Tests)

Run with:

```bash
zig build test --summary all
```

- **Memory & steady-state proofs:** `CountingAllocator`, 50-frame `Scene.clear()` 0-alloc proof, 50-frame 100k-row `VirtualList` + theme/scroll/palette 0-alloc & resize leak gate.
- **Core engine & layout torture:** `EntityStore` 400-op churn & re-entrant observer removal; `FocusTree` cycle rejection & 0-alloc Tab/Keymap resolution; Flexbox `NaN`/`±inf`/`1e30`/250-level/600-level deep trees, §9.7 pre-freeze invariant, and 500 seeded random flex trees.
- **v0.1.1 core & overlay regressions:** 20-level nested `AnchoredOverlay` + 32-overlay growth stress; multi-chunk frame-arena hitbox `ctx` survival across `endFrame()` → `dispatchInput()`; stable `element_id` click survival across tree reorders, mismatched press/release rejection, and hover-leave isolation; stacked `z=100`/`z=101` modal click-through blocking and `zIndex(maxInt(i32))` safety.
- **Typography, editor & atlas hardening:** Crafted cyclic & 8-level 2×2 compound `.ttf` exploits + 250 mutated/truncated/zeroed `DejaVuSans.ttf` buffers; 600 random Unicode/ZWJ/invalid-UTF-8 `TextEditor` ops + `FailingAllocator` undo/redo OOM safety; delta undo/redo diagnostic offset restoration & `O(edit)` memory proof; 64×64 `GlyphAtlas` fixed-cap exhaustion chaos + mid-frame growth and deferred-reset pixel-preservation verification.
- **Rasterizer & HiDPI invariants:** `SoftGpu` 6-primitive SDF strict `ContentMask` scissor clip (1×, fractional, and 2× HiDPI) + 2× / 1.5× physical viewport sizing gate.
