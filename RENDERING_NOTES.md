# Dusklight Rendering / Performance Investigation

> Living log of the rendering-corruption + CPU-draw-cost work.
> Working notes (untracked — not intended for commit). Update as we iterate.
> Last updated: **2026-07-07 — PORCUPINE ROOT-CAUSED on clean upstream** (post-reset session).
> Everything below "Historical" describes the pre-reset jckhng-fork state; treat with care.

---

## TL;DR — the porcupine, root-caused (2026-07-07)

**The GPU driver miscompiles aurora's storage-mode vertex shader so that the per-vertex
matrix-palette index (`in_pnmtxidx`) evaluates to 0 for every vertex. Every draw is transformed
entirely by palette slot 0.** The WGSL/SPIR-V/GLSL is semantically correct, the buffers are correct —
the fault is in driver shader compilation (Mesa here; upstream aurora knows this bug class as
"vertex explosions in Dusklight" and guards **Adreno** only).

> **FIX STATUS (2026-07-07, verified):** the branchless-loader fix was implemented and **falsified
> in-capture** — it does *not* fix the porcupine (nor does byte-composition, second-uses, or index
> clamping; only literally duplicating the pnmtxidx load heals it, which CSE would undo). The real
> fix is the **native vertex-fetch path** (PNMTXIDX as a real vertex attribute, not a storage
> byte-load feeding a dynamic uniform index) — which is also the mandatory Mali path. See the
> "CORRECTION (2026-07-07, later)" section below for the full replacement-test table.

Why it *looks* like selective spikes:
- Rigid/single-bone pieces (Link's face, hands; most world geometry) upload **identical matrices to
  every palette slot they reference** → "always slot 0" is invisible → they render correctly.
- Multi-bone body pieces have **distinct** bone matrices per slot, and GX character vertices are
  stored **bone-local** — a vertex transformed by the wrong bone flies far away → stretched spike
  triangles (the porcupine).
- Backend-independent on this box (identical under Vulkan and GLES): Honeykrisp (VK) and Asahi GL(ES)
  are both Mesa, sharing the NIR/AGX compiler; Tint emits *different* frontends (SPIR-V vs GLSL) for
  the two, so the shared broken layer is the Mesa compiler stack, not Tint codegen. (Adreno turnip is
  also Mesa/NIR; upstream's Android reports could implicate the proprietary Adreno compiler too —
  either way, the *pattern* is what breaks.)

### Evidence chain (capture `village.rdc`, Vulkan, clean upstream 1.4.1 storage mode, 2026-07-07)

All scripts in the session scratchpad; capture frame map (user-verified): minimap ≤~368; light mask
~380–579 (391 ok, **398 insane**); background 615–911 clean; Link face/hands 924–1001 ok; body
**1004 / 1055 / 1060** porcupine; color pass ends ~1105.

1. **Inputs are correct** (draw 1060, 166 verts, slots 0–9 all used): the 8-byte vertex records in
   the SSBO hold valid PNMTXIDX bytes (all ≡0 mod 3, → slots 0–9); the UBO palette (at its per-draw
   dynamic offset) holds 10 *distinct, sane* bone matrices (row norms ≈1, plausible translations);
   positions are sane bone-local coords.
2. **The shader is correct**: RenderDoc's software SPIR-V **interpreter** (`DebugVertex`, exploded
   vert v121) executes the bound shader with the captured buffers and computes `raw=21 →
   in_pnmtxidx=7 → UBO byte 480 → clip (−24.09, 51.50, 1.00, 266.44)` — sane Link. A full CPU
   re-implementation of the VS from raw captured bytes agrees **exactly** (err 0.0 on clean draw 962).
3. **The GPU execution is wrong**: post-VS output (which matches the visible frame, live and replay)
   fits "**palette slot 0 applied to every vertex**" with err <1 for *every vertex of every
   informative draw* (census over ~50 skinned draws, `census2.py`). GPU for v121:
   (43.2, −89.3, 1.0, 158.6) = slot-0 transform = the visible spike.
4. **Mechanism PINNED via RenderDoc shader-replacement experiments** (BuildTargetShader/
   ReplaceResource + spirv-dis/as patching, exps 1–6, scripts `spirv_patch_test.py`,
   `experiment[3-6].py`):
   - Constant palette index (hardcode slot 7) → renders slot-7 exactly. ✓ UBO fetch machinery fine.
   - `out.pos.x = float(in_pnmtxidx)` → **0.0 for all 166 verts** — the index itself is 0 on GPU.
   - `out.pos.x = float(raw u8 byte)` → **0.0 for all** — the collapse is the **`load_u8` SSBO byte
     load**, before any arithmetic.
   - Sub-piece readouts all CORRECT in isolation: word-index math (÷4), the 32-bit word load (both
     via shift and via tint_div), `vertex_index % 10`, and the **dynamically-indexed UBO matrix
     fetch (feeding it vidx%10 gives exact vidx%10-matrix geometry — NOT a dynamic-UBO-index bug)**.
   - **Smoking gun: one live u8-load → 0; two live u8-loads → BOTH correct.** A duplicate
     `raw_fetch_u8_1` call feeding pos.x heals the original call's geometry (err 0.00); making the
     duplicate the only live call breaks it again. The shader's second u8 call (texmtxidx) is dead
     code, so the shipped shader always has exactly one live instance → porcupine everywhere.
   - Draws that fit "first vertex's slot" only did so where those slots' matrices ≡ pal[0]
     (degenerate palettes); draws with pal[slot]≠pal[0] decisively show s0.
   ⇒ **Mesa mid-end miscompile of a lone storage byte-load (`load_u8` of the pnmtxidx byte) that
   feeds a dynamic uniform-array index.** Originally framed as "Tint's guarded byte-load pattern"
   (the `if (word_idx < ArrayLength)` early-return in `load_word`), but **follow-up replacement tests
   (2026-07-07, see CORRECTION below) disprove that framing**: making `load_word` branchless does NOT
   fix it, and the "two live u8-loads heal" observation holds *only* when the second load is of the
   **same byte offset** (a duplicate of that exact load), not from the guard or from load count.
   Upstream aurora's `load_word` bounds-guard comment ("discourage Adreno optimizations… vertex
   explosions in Dusklight") is the same bug *class* on turnip (also Mesa/NIR), but the guard is not
   the trigger and removing/keeping it does not change the outcome on Asahi.
   - Note: `AGX_MESA_DEBUG=nopreamble` is unusable as an A/B (hangs Honeykrisp's own meta-shader
     compile at replay init). The final NIR + AGX assembly *look* structurally correct (div-magic,
     ×48, dynamic loads all present) — the mangle is subtle, likely in load merging/CFG
     flattening, not visible as a missing instruction.
5. **Old-fork observations now explained**: porcupine was "mode-independent" (storage/texture/native
   all *appeared* to share the dynamic palette indexing); our old fix (`wip/native-porcupine-fix`)
   worked because of its **native vertex attributes** — PNMTXIDX arrives as a real attribute rather
   than a storage byte-load feeding a dynamic uniform index, so the miscompiled pattern never forms.
   (Its branchless loaders were incidental — verified not to matter; see CORRECTION below.) The old
   "non-skinned sheets" bug (pre-reset village.rdc) is likely the same collapse: non-skinned draws
   index the palette with the uniform `current_pnmtx` (UBO word @4) — dynamic index → collapses to
   slot 0 → wrong matrix → near-plane sheets.

### CORRECTION (2026-07-07, later) — the branchless-loader fix does NOT work; native fetch is the real fix

The "make the loaders branchless" plan below was **implemented and then falsified in-capture**. I
rewrote `lib/gx/shader.cpp`'s `load_word` (branchless bounds-mask) and byte-composed
`load_u16`/`load_u24`/`load_u32_raw`/`raw_fetch_u8_2` through `load_u8`, built it, and tested the
*exact* transformation against `village.rdc` eid 1060 (166 verts, non-degenerate 10-slot palette) via
BuildTargetShader replacement — with a proven-live harness (const-7 override renders slot 7). Results
(all `verify_all.py` / `test_mech*.py`, spirv-val'd modules, x=debug readout / yzw=geometry):

| replacement | result |
|---|---|
| baseline (original shader) | slot0 (bug) |
| **F** branchless `load_word` (both buffers) | **slot0 — the early-return branch is NOT the trigger** |
| FC branchless + const-7 index | slot7 (proves F really applied, not a silent fallback) |
| **M1** duplicate `load_u8` at the SAME offset (rec+0) | **HEALED** — but any CSE collapses the two loads → regresses |
| **M2/M3** extra `load_u8` at DIFFERENT offsets (+2 / +2,+4,+6) | **slot0 — this is exactly my byte-composed `load_u16` shape → my source change does NOT fix it** |
| T1/T1b second *use* of the byte / of the div-result index | slot0 |
| T2 clamp `min(idx,9)` before ×48 | slot0 |

So the smoking gun was **mis-read**: "two live u8-loads heal" is true only when the second load is of
the **exact same byte offset** as the pnmtxidx load (M1); adding loads at other offsets (M2/M3), a
second *use* of the value (T1), branchlessness (F), or clamping (T2) all leave it broken. There is
**no robust WGSL-loader-level fix in storage mode** — the miscompile is a Mesa optimization on a lone
storage byte-load that feeds a dynamic uniform-array index, and only literally duplicating that one
load defeats it (fragile). The earlier attribution of `wip/native-porcupine-fix`'s success to its
"branchless loaders" was **wrong**: that fix worked because of its **native vertex attributes** (see
below), which change *how pnmtxidx reaches the shader*, not the loader internals.

**The real fix = native vertex fetch.** Feed PNMTXIDX (and the indices) as real hardware vertex
attributes (`@location`, a `u32`/`Uint8` attribute) instead of a storage byte-load. Then the palette
index is a normal attribute value, never a storage-load-feeding-dynamic-uniform-index, so the
miscompiled pattern never arises. This is *also* mandatory on Mali (`GL_MAX_VERTEX_SHADER_STORAGE_
BLOCKS=0` → storage mode can't run) and the perf win — so native fetch (task #16, the preserved
`wip/native-porcupine-fix`) is the single change that fixes the porcupine **and** unblocks Mali.
Remaining supporting work:
  - Reapply the native vertex-fetch path from `wip/native-porcupine-fix` / `aurora-native-porcupine-fix.patch`,
    keeping the matrix-palette index as an attribute. Verify on GLES village scene.
  - Optional: a minimal standalone Mesa repro (lone Tint-guarded storage byte-load used as a dynamic
    UBO index → reads 0) + bug report; upstream aurora's Adreno-only guard is aimed at this and is
    insufficient. But this is a compiler bug report, not our shipping fix.
- **Mali/texture-mode caveat**: unknown whether libmali's compiler miscompiles the *texture*-fetch
  byte reassembly the same way; must re-verify on-device after bringup. Native fetch sidesteps this
  entirely (attributes, no in-shader byte reassembly), which is another reason to prefer it.

### (superseded) Original "what this means for the fix" — kept for the reasoning trail
- ~~a. Make the WGSL loaders branchless~~ — **tried, does not fix (see correction above).**
- b. Minimal standalone Mesa repro + bug report — still valid as a *compiler* bug report, not our fix.
- c. Reapply the full native vertex-fetch path — **this is the actual fix; promoted above.**

### rdq techniques that cracked it (reusable)

- `post-vs-data` per draw + **pixel-history at a spike pixel** to find candidate draws — but beware:
  naive "outside clip volume" outlier sweeps massively over-flag (GX draws lots of off-screen geometry,
  skyboxes have big coords). The user's visual frame map was worth more than the sweep.
- **`cbuffer-contents` ignores dynamic UBO offsets** (passes offset 0) — for aurora's per-draw
  dynamic-offset UBO go raw: `state.GetConstantBlock(stage, idx, 0).descriptor` →
  `.resource/.byteOffset` → `GetBufferData`. Same for SSBOs via `GetReadWriteResources`.
- **CPU-recompute the whole VS from captured bytes** (layouts from the disassembly: record
  `[pnmtxidx u8][texmtxidx u8][posidx u16be][nrmidx u16be][uvidx u16be]` @ ubo[0].x + vidx·8;
  pos f32×3 LE @ ubo[2].x + posidx·12; proj mat4x4 @80; pos palette mat4x3 @144+slot·48, nrm @1104;
  `mv[i]=dot(row_i,(pos,1))`, `clip[j]=dot(projcol_j,(mv,1))`, `clip.z=−clip.z`), then diff vs
  post-VS per vertex. Clean draw 962 validates the model (err 0.0); divergence isolates the layer.
- **`ctrl.DebugVertex(ib_pos, 0, vidx, 0)`** (not wrapped by rdq): RenderDoc's SPIR-V interpreter —
  driver-independent ground truth for "what does this shader mean". Variable names match the
  pseudo-disassembly (`_308` etc.). Loop `ContinueDebug` until empty; read `.changes`.
- Scratchpad scripts: `porcupine_sweep.py`, `recompute_skin.py`, `solve_slot.py`, `census.py`,
  `census2.py`, `debug_vertex.py`, `vs1060.txt` (disassembly).
- GLES `.rdc` replay needs `MESA_SHADER_CACHE_DISABLE=1`; Vulkan captures replay fine and (for THIS
  bug) are representative since the bug is mode/backend-independent on Mesa.

---

## Field crash: fresh-install "auto" backend order breaks EFB init (2026-07-11)

**Report** (`~/Downloads/message(2).txt`): fresh install of dusklight.zip on a dArkOSRE R36-class
unit (Mali-G31 r13p0, 896 MiB, `/roms/ports`) aborts at startup. Chain: no `config.json` → backend
resolves `auto` → aurora attempts **Vulkan first** → shim bootstrap `SDL_GL_CreateContext` fails
("isn't an OpenGL window", window lacks the GL flag) → window destroyed/recreated for the GLES
attempt → adapter + device come up fine (Mali-G31 enumerated!) → but
`sdl2shim_present::initialize()` finds **no EGL context current on the main thread** → EFB-or-bust
gate fails GLES → Null → `FATAL Error creating window` → SIGABRT. Our devices never see this
because their saved config selects OpenGLES directly — the auto path was genuinely untested.

The EFB init captured "whatever context is current" as the main-thread present context — an
undeclared invariant Dawn doesn't guarantee (its `ScopedMakeCurrent` restores only what was
current at scope entry, and a dying `ContextEGL` that is still current unbinds to
`EGL_NO_CONTEXT`). The failed-Vulkan window cycle broke that ambient assumption; exact EGL-level
micro-mechanism still needs an on-device repro (move `config.json` aside on the G31).

**Fixes (3 layers):**
1. **aurora `05bbee9` / parent `1cce7864ab`** — window.cpp refuses non-GLES backends on the shim
   driver (auto loop falls straight to OpenGLES; NULL kept for the loud fatal); gpu.cpp keys the
   bootstrap context to its window (no reuse across a destroyed window) and force-rebinds it
   right before `sdl2shim_present::initialize()`. Desktop GLES smoked; **device test pending**
   (both handhelds offline) — do NOT ship this binary until verified.
2. **Launcher** (mirror sha `12c0d581d5c02ac9`, zip rebuilt): `--backend opengles` on the exec
   line — fixes fresh installs with the ALREADY-shipped binary; this alone unblocks the reporter.
3. Diagnosis artifact: crash report has full backtrace; binary rev 804d466398 (= deployed pair).

---

## P4 — game/render-thread split, landed on device (2026-07-09)

**Result: 23.2 fps / 43 ms → locked 30.0 fps** (hits the `SAFE_PACING_FPS=30` cap) in the heavy
village, with a correct picture. Commits: aurora `3e9686a`, parent `57da580850` (+
`patches/dawn/0005-p4-egl-interop-fences.patch`). Changes `libwebgpu_dawn.so` → **deploy the .so with
the binary**.

### The finding that dictated the design

Dawn's GL backend executes the **entire command buffer on the CPU inside `Queue::Submit`**, holding
the EGL context's exclusive make-current mutex for the whole ~24 ms
(`QueueGL.cpp:82 SubmitImpl` → `DeviceGL.h:220 ExecuteGL` → one `ScopedMakeCurrent`;
`ContextEGL.cpp:341` holds `mExclusiveMakeCurrentMutex` until the object's dtor — `End()` does *not*
unlock it).

⇒ **No single-context design can overlap the two threads.** Presenting from main *through Dawn* (a
second encoder+Submit, or `Surface::Present`) just blocks on that mutex until the worker's Submit
finishes, giving back the entire win. The earlier "deferred one-frame present on main" sketch is
therefore wrong. Two EGL contexts are mandatory.

### Shape that works

| thread | context | does |
|---|---|---|
| render worker | Dawn's own EGL ctx | game render + `Submit`; never touches the window surface |
| main | firmware's borrowed shim ctx, permanently current | blit finished EFB texture → FBO 0, swap; never enters Dawn's mutex |

Different share groups ⇒ frames cross as **EGLImages**; the two GPU timelines are ordered by **EGL
fences** (forward: Dawn→main after Submit; reverse: main→Dawn after the blit). Both are *server*
waits — neither CPU stalls on the GPU.

Because presentation never goes through Dawn, the surface is created (adapter compat) but **never
`Configure`d**, so `SwapChainEGL` and its thread-affine `eglSwapBuffers` are gone from the device
path entirely. `release_sdl2shim_bootstrap_current()` survives only for the fallback path.

### Two device-only bugs, in order

1. **`EGL_BAD_ACCESS` on launch.** `SDL_GL_CreateContext` (in `ensure_sdl2shim_egl_properties`) binds
   the borrowed ctx+**surface** on main and never releases it, so every Dawn scoped make-current on
   main restores it as `mPrevState`. The worker's present then couldn't bind that same surface.
   *Not* Dawn's context being main-thread-owned — that hypothesis was wrong.
2. **Blank display (silent).** Mali kmsdrm/gbm page-flip is **display-thread-bound**: swapping from
   the worker posts a buffer that is never scanned out, with no error. Desktop only worked because
   X11 tolerates cross-thread `eglSwapBuffers`.

### Load-bearing details (easy to regress)

- `flush_present()` goes at the **top of `gfx::end_frame`** — i.e. *after* this frame's decode. By
  then the worker has had the whole decode to run Submit, so the wait is ~0. Presenting at frame
  *start* makes main block on Submit before decoding and serializes the pipeline (wall 24+18.6 ms
  instead of ~24 ms).
- The worker parks in `acquire()` waiting for main to free a slot ⇒ `gfx::gpu_synchronize()` and
  `gfx::shutdown()` must `recycle_pending()` **before** `render_worker::synchronize()`, else resize /
  shutdown deadlocks. `aurora::shutdown()` now routes through `gpu_synchronize()`.
- Swap uses the **firmware SDL2 `glSwapWindow` fn-ptr** from the window props (the proven path Dawn
  used), not SDL3's `SDL_GL_SwapWindow`.
- Slots are `GL_RGBA8` ⇒ surface format pinned to `RGBA8Unorm` on this path.
- `cpu` in the `[fps]` line is sampled *before* Submit+Present, so it ≈ decode time even
  single-threaded. **Low `cpu` is not evidence the worker is active.**

### Device EGL capability probe (ark@192.168.4.48, 2026-07-09)

EGL 1.5 ARM Bifrost `g29p1`, **GL_VERSION = OpenGL ES 3.2**, `GL_RENDERER = Mali-G52`. Present:
`EGL_KHR_image_base`, `EGL_KHR_image`, `EGL_KHR_gl_texture_2D_image`, `EGL_KHR_fence_sync`,
`EGL_KHR_wait_sync`, `EGL_ANDROID_native_fence_sync`, `EGL_KHR_surfaceless_context`,
`EGL_KHR_no_config_context`, `GL_OES_EGL_image`. Absent: `EGL_KHR_reusable_sync` (unused).
⇒ ES3 `glBlitFramebuffer` is fine; the planned ES2 textured-quad fallback was unnecessary.
`WrapExternalEGLImage` was **already exported** from `libwebgpu_dawn.so` — EGLImage import needed
zero Dawn changes; only the three fence hooks did.

---

## Hardware / targets

| | Dev box | Device (newer) | Device (original target) |
|---|---|---|---|
| Machine | Asahi aarch64 (M2 Max) | AISLPC RG43H Pro, host `rg43h` | Anbernic RG35XX H |
| SoC/GPU | Apple AGX via Mesa (GLES+VK) | RK3562, Mali-G52 (libmali, GLES only) | H700, Mali-G31 (libmali, GLES only) |
| OS | Fedora, glibc 2.41 | Debian Trixie, glibc 2.41 | muOS / Debian Trixie |
| Access | local | `ssh ark@192.168.4.48` | (see old handoff docs) |

Native aarch64 builds run directly on the devices (same glibc).

## Current tree state (post-reset, 2026-07-06)

- Branch `mali-bringup` = clean upstream TwilitRealm 1.4.1 + encounter aurora, **plus 4 uncommitted
  desktop-GLES bringup patches in `extern/aurora`** (Compat-mode adapter request in
  `lib/webgpu/gpu.cpp`; SDL_WINDOW_OPENGL gate in `lib/window.cpp`; render-worker skip for GL/GLES in
  `lib/gfx/common.cpp`; `render_worker::is_running()` + relaxed assertions in gpu.cpp /
  depth_peek.cpp). These made clean upstream run under desktop GLES — commit them in the submodule.
- Our preserved porcupine fix: submodule branch `wip/native-porcupine-fix` (`aaddb23`) + portable
  `aurora-native-porcupine-fix.patch` at repo root.
- Captures: `village.rdc` (2026-07-07, Vulkan, clean upstream, THE diagnosis capture);
  `horse.rdc`/`village2.rdc`/`village3.rdc` are pre-reset (old fork binary) — historical only.

---

## Historical (pre-reset investigation, ≤2026-07-04 — old jckhng-fork binary)

Superseded by the root-cause above; kept for the device cheatsheets. Old claims that turned out
wrong/incomplete: "texture pack/unpack logic bug" (it was the shared palette-index collapse),
"Asahi-GLES ✅" (that was native mode = our fix), "non-skinned ≠ skinning bug" (same collapse via
uniform `current_pnmtx`, most likely).

- **Perf (still valid, measured on RG43H)**: not GPU-bound (Mali ~78% idle). Native vertex path ≈2×
  fps vs texture (14→26.5, village ~29fps) by killing the per-frame vertex-texture upload/swizzle.
- **Uniform layout** (`shader_info.cpp` `build_uniform`): vtx_start@0, current_pnmtx@4, viewports@8/16,
  array_start[12]@32 (4-byte stride), proj@80, postex_mtx `array<mat3x4f,20>`@144 (0-9 pos, 10-19 tex),
  nrm_mtx `array<mat3x4f,10>`@1104. Per-draw dynamic offset = `uniformRange.offset`.
- **Device deploy cheatsheet**: build `cmake --build build/linux-clang-relwithdebinfo --target
  dusklight`; `strip -o` → scp to `/roms/ports/dusklight/native/…`; kill first (`pkill -9 -f
  dusklight-native` + gptokeyb + launcher). scp breaks on paths with spaces (save "Card A") — use
  `ssh … "cat …" > local`. Launch as ark: `setsid /bin/bash /roms/ports/dusklight.sh </dev/null
  >/tmp/out 2>&1 &`.
- **Skindump diagnostic** (fork feature, on old refs): `DUSKLIGHT_GX_DUMP_SKIN=32` env + `kill -USR1`
  arms a per-draw census/offset-scan to log.txt.
- **⚠ Device wedge hazard**: cold-translating the full shader set while teeing MB of dump text to SD
  starves sshd on the 4×A53 (ping ok, ssh exit 255). Launch `setsid`-detached; recover with retried
  `pkill -9`; may need power-cycle. Don't dump the whole cache on-device.
- **Old-fork porcupine analysis** (pre-reset `village.rdc`, different capture!): non-skinned sheets at
  near plane, draws 884/890/925, depth 0.0, negative w; inputs sane. Reconciled above.

## Gotchas

- **NO VULKAN on Mali targets** — ship/diagnose GLES. (For this porcupine, Vulkan captures proved
  representative because the bug is in Mesa's shared stack — but always confirm findings on GLES.)
- `extern/aurora` is a git submodule — edit in place, commit inside, bump pointer separately.
- Never commit/redistribute the `.rvz`.
- `MESA_SHADER_CACHE_DISABLE=1` for GLES runs *and* GLES `.rdc` replay (Mesa relink segfault).
- zsh: `${var}:lib` — the `:l` modifier eats paths; quote/brace carefully.
