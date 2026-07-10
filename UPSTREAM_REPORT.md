# Dusklight on Mali / OpenGL ES — what we did, and what's worth upstreaming

Prepared for the Dusklight/Aurora author. Covers the work behind
`bmdhacks/dusklight@8a567bede0` (one commit on `TwilitRealm/dusklight@6849baac06`) and
`bmdhacks/aurora@de97011` (one commit on `encounter/aurora@0a5a5d90`), plus five Dawn patches.

**Target:** Mali-G31/G52 Linux handhelds (Anbernic RG35XX H / muOS; AISLPC RG43H Pro / RK3562).
The proprietary `libmali` blob exposes **only OpenGL ES — there is no Vulkan driver on these
devices at all.** Everything below is GLES-first by necessity, not preference.

**Provenance.** This work has three hands in it. The PortMaster portability layer (triangle-strip
batching, the borrowed-EGL present glue) was developed by **jckhng** with me; he's happy for it to
go upstream. The **SDL2 shim** those present paths borrow their EGL surface from is mine. The
native vertex-fetch path, the geometry cache, the render-thread split, and the Dawn perf patches
are new work from a clean-slate rebuild on upstream (2026-07-06). The `Portmaster*` symbol prefix
scattered through the present code is a naming leftover from that lineage and would obviously be
renamed for upstreaming.

**Epistemic note.** Numbers below are tagged *measured* (a real A/B on hardware), *asserted*
(claimed in our notes without an isolated before/after), or *synthesized* (a rounded figure that
entered our docs without a clean datapoint behind it). Several long-standing "facts" in our own
notes turned out to be the last category, and I've corrected them rather than repeat them.

---

## Part 1 — How rendering was made to work on GLES

### 1.1 The hard wall: storage-buffer vertex fetch cannot run on Mali

Upstream aurora's vertex shader software-pulls vertices out of an SSBO (`load_u16` / `load_word` in
`lib/gx/shader.cpp`). This is a reasonable answer to GX's awkward vertex model — indexed attributes
and matrix-palette skinning don't map onto fixed vertex attributes.

On Mali it is simply impossible: **`GL_MAX_VERTEX_SHADER_STORAGE_BLOCKS = 0`**. The shader fails to
link with *"number of vertex shader storage blocks (1) is greater than the maximum allowed (0)."*

Worth knowing: even an **unused** `var<storage,…>` binding declared in the vertex stage counts
against that limit. So it isn't enough to stop *using* the SSBO; the binding and the fetch prelude
must not be emitted at all. That's why `config.nativeVertexFetch` gates the whole storage prelude
and the `vbuf`/`abuf` bindings out of the generated WGSL (`lib/gx/shader.cpp:1604`, `:1917`) rather
than merely bypassing them.

### 1.2 The "porcupine": a driver miscompile, root-caused

Skinned characters exploded into jagged spikes. The diagnosis took two passes and the first one was
wrong — recorded here because the wrong turn is instructive.

**Final root cause:** the GPU driver miscompiles a *lone storage byte-load feeding a dynamic
uniform-array index*. The per-vertex matrix-palette index `in_pnmtxidx` reads as **0 for every
vertex**, so every vertex is transformed by palette slot 0.

It looks selective because it isn't. Rigid and single-bone geometry (Link's face and hands, most
world geometry) uploads *identical matrices into every palette slot it references* — "always slot 0"
is invisible there. Multi-bone body pieces have genuinely distinct bone matrices, and GX character
vertices are stored bone-local, so a vertex transformed by the wrong bone flies across the world.
Hence spikes on bodies, clean geometry everywhere else.

**Evidence chain** (RenderDoc capture `village.rdc`, draw 1060: 166 verts, non-degenerate 10-slot
palette):

1. **Inputs correct.** The 8-byte vertex records hold valid PNMTXIDX bytes (all ≡ 0 mod 3 → slots
   0–9); the UBO palette at its per-draw dynamic offset holds 10 distinct, sane bone matrices.
2. **The shader is correct.** RenderDoc's software SPIR-V interpreter (`DebugVertex`) executes the
   *bound* shader against the *captured* buffers and produces `raw=21 → in_pnmtxidx=7 → sane clip
   position`. A from-scratch CPU reimplementation of the vertex shader agrees exactly (err 0.0 on a
   clean control draw).
3. **The GPU execution is wrong.** Post-VS output fits "palette slot 0 applied to every vertex" with
   err < 1 for every vertex of every informative draw, across a ~50-draw census.
4. **Mechanism pinned by shader replacement.** Routing values to `pos.x` shows the raw `load_u8`
   byte reads 0 on the GPU, *before any arithmetic*. Yet the word load, the index division, and the
   dynamically-indexed UBO matrix fetch are each individually correct in isolation.

**A shipped fix at the shader level does not exist.** We implemented "make the loaders branchless"
and then falsified it in-capture with a proven-live harness (a hardcoded const-7 index override
renders slot 7, proving the replacement really applied):

| Replacement | Result |
|---|---|
| baseline | slot 0 (bug) |
| branchless `load_word`, both buffers | **slot 0** — the bounds-guard branch is *not* the trigger |
| branchless + const-7 index | slot 7 (harness proven live) |
| duplicate `load_u8` at the **same** offset | **healed** — but any CSE collapses the two loads |
| extra `load_u8` at **different** offsets | slot 0 (this is exactly the byte-composed `load_u16` shape) |
| second *use* of the byte, or of the divided index | slot 0 |
| clamp `min(idx, 9)` before ×48 | slot 0 |

Only literally duplicating that one load defeats the optimizer, which is not a shippable fix.

Two things follow that matter to you directly:

- **Your existing guard is aimed at this bug and is insufficient.** `lib/gx/shader.cpp:1582-91`
  says the `load_word` bounds-check *"appears to discourage some Adreno drivers/optimizers from
  storage buffer optimizations that can cause visual artifacts, including vertex explosions in
  Dusklight."* Same bug class — but on Asahi/Mesa the guard is neither necessary nor sufficient, and
  the branch is demonstrably not the trigger. Adreno's turnip is also Mesa/NIR.
- **It is backend-independent on Mesa.** Identical under Vulkan (Honeykrisp) and GLES (Asahi), which
  share the NIR/AGX compiler. Tint emits *different* frontends for the two (SPIR-V vs GLSL), so the
  shared broken layer is the driver's compiler stack, not Tint codegen.

A standalone Mesa repro and bug report was scoped but **never filed**. Still worth doing.

### 1.3 The fix: native vertex fetch (and it's also the biggest perf win)

The CPU expands GX vertices once into real hardware vertex attributes. **PNMTXIDX arrives as a plain
`u32` `@location` input** instead of a storage byte-load feeding a dynamic uniform index, so the
miscompiled pattern never forms. Skinning and projection stay on the GPU — the matrix palette is
still indexed per-vertex, just by an attribute.

`build_native_layout` (`lib/gx/command_processor.cpp:1937`) walks the `GXVtxFmt` attribute
descriptors in canonical `GXAttr` order and assigns hardware formats: matrix indices → `Uint32`,
POS/NRM → `Float32x3`, CLR0/CLR1 → packed `Unorm8x4`, TEX0-7 → `Float32x2`. It is a genuine format
decode — GX component types (`U8/S8/U16/S16/F32` with fixed-point `frac` shift) are converted to
real floats.

The `/3` convention is preserved faithfully: `expand_native_vertex` does `out.append<u32>(u32(*p) /
3u)` (`:2031`), which is exactly what storage mode's `attr_load` does at `shader.cpp:661`. Native
fetch is a re-expression of your existing semantics, not a new invention.

**This is the headline number.** Heavy village scene, native vs the texture-fetch fallback
(*measured*, on-device RG43H):

| | texture fetch | native fetch |
|---|---|---|
| fps | 14.12 | **26.48** |
| game-thread frame | 29.0 ms | 12.1 ms |
| render submit | 24.1 ms | 15.3 ms |
| libmali CPU | 53.2% | 38.2% |
| per-frame vertex upload | ~1.6 MB | **~31 KB** |

So one change both fixes the corruption and roughly doubles the frame rate, by deleting the
per-frame vertex upload and swizzle.

**Caveat for upstreaming:** `native_vertex_mode()` (`command_processor.cpp:1790`) currently defaults
native fetch on **every backend**, gated only by an env var. There is no capability query anywhere.
The correct gate is `wgpu::Limits::maxStorageBuffersInVertexStage == 0` (or below what the generated
shader needs) → force native; otherwise leave storage as the default where it works.

Two rough edges you'd want fixed first:

- **A three-way ordering invariant with nothing enforcing it.** `command_processor.cpp:1937` (CPU
  expansion offsets), `pipeline.cpp:18` (`wgpu::VertexAttribute` list), and `shader.cpp:963` (WGSL
  `@location` inputs) each hand-walk the `GXAttr` enum in the same order. They agree today. Nothing
  makes them agree tomorrow. This wants a shared table.
- **Declined layouts are silently dropped, not degraded.** `kSkipStorageVertexFetch = true`
  (`:1601`) makes `push_gx_draw` drop any draw `build_native_layout` refuses — NBT normals, exotic
  component types, non-resident indexed arrays, >16 attributes (native fetch consumes one
  `@location` per attribute; default `maxVertexAttributes` is 16, which is also Mali's
  `GL_MAX_VERTEX_ATTRIBS`), or missing POS. It's rate-limit-logged. Instanced `GX_LINESTRIP` minimap
  draws are among the casualties: geometry using an unsupported layout is *missing* on Mali today,
  not degraded. A storage-mode fallback would fix this on capable backends.

### 1.4 Content-hash geometry cache

A `NativeGeomKey{fifoHash, metaHash, srcBytes}` over the raw FIFO vertex bytes plus a hash of the
decode layout (including indexed-array content hashes). A key seen on two *different* frames is
promoted into a persistent GPU buffer, so steady-state geometry costs one hash lookup per frame with
zero re-expansion and zero re-upload. `GX_CMD_INVAL_VTX` bumps a generation counter so in-place
attribute rewrites (CPU envelope skinning) don't hit stale entries.

*Measured:* `hit=12165 miss=24206` (~33% hit rate, warmed, `cache_up=0` confirming steady state).

This works **only because skinning stays on the GPU** — the expanded bytes are genuinely
frame-invariant. It is entirely backend-independent; nothing about it is GLES-specific.

Soft spot: on promotion failure (cache exhausted) it triggers a full generation-bump reset rather
than evicting.

### 1.5 Triangle-strip batching (jckhng)

Compatible adjacent strips are batched and separated by a `0xffff` primitive-restart marker, keeping
`GX_TRIANGLESTRIP` topology instead of unrolling to triangle lists
(`build_triangle_strip_batch_topology_indices`). Strips dominate heavy scenes; quad batching exists
but matters less.

*Asserted, not isolated:* our notes call this "the biggest playability gain so far," but I could find
**no clean before/after fps for strip-batching alone** — it's only ever measured inside the aggregate
result. Treat the ranking as informed opinion, not data.

Related: `dl::optimize` is where world geometry actually flows. It rewrites display lists into
`GX_AURORA_DRAW_INDEXED` batches, and in one capture *all 369* draws came through it. We initially
wrote it off as dead code and were wrong.

### 1.6 Presentation — the genuinely hard part

Getting *any* pixel onto a Mali handheld's screen took weeks. **Confirmed dead ends, please don't
repeat them:**

| Approach | Outcome |
|---|---|
| Dawn GLES swapchain → Wayland surface | Impossible by design. Dawn says so explicitly: *"cannot be supported on EGL"* (`SwapChainEGL.cpp`). |
| X11 / Xwayland | Dawn accepts the Xlib surface; the **Mali driver segfaults inside `SwapChainEGL::Initialize`**. Xwayland also has no GBM/glamor (software fallback), so it was never the perf path anyway. |
| Android native-window SType | Dawn rejects `SType::SurfaceSourceAndroidNativeWindow` outright. |
| Weston / crusty_x11egl | Dawn never enumerates a usable GLES adapter through it. |
| CPU fbdev presenter (readback → `/dev/fb0`) | Proved first pixels. Far too slow — *"hundreds of milliseconds"* per present at 640×480. (Our docs quote "~380 ms"; that specific figure is **synthesized**, not a clean datapoint. The qualitative finding stands.) |

**What worked: borrowing the EGL surface the firmware's SDL2 already owns.** The device firmware
ships a Mali **fbdev** SDL2 build (`SDL_malivideo.c`, video driver `mali`). My SDL2 shim publishes
that SDL2-owned EGL display/surface/context as window properties; aurora hands them to Dawn, and
presentation goes through SDL's swap hook. This reaches the physical display.

Also required: **Dawn adapter creation on Mali only succeeds in Compatibility mode.** Source-built
Dawn with `DAWN_ENABLE_OPENGLES=ON` enumerates the Mali adapter only under
`WGPUFeatureLevel_Compatibility`; prebuilt Dawn failed adapter creation outright.

Two things about this path you should know before anyone proposes upstreaming it:

- **It smuggles a struct through an unrelated SType.** `BackendBinding.cpp:264-268` packs the shim's
  EGL handles into a struct and passes a pointer to it through `wgpu::SurfaceSourceXlibWindow` with
  `display = nullptr` and the struct pointer cast into the `window` field. Dawn's patched
  `SwapChainEGL.cpp` unpacks it. This works only because Dawn never validates that a null display is
  illegal for a real Xlib surface, and because `GetXWindow()` is a plain `uint64_t` passthrough.
  It is a hijack, and it is fragile by construction.
- **The real upstream ask underneath it:** Dawn has no opaque/pluggable platform-surface SType for
  surfaces that aren't Wayland/X11/Win32/Metal. Every embedder in this position has to lie about
  being something it isn't. That's a legitimate, narrow feature request — and since both sides of
  this particular ABI (the shim and the aurora glue) are ours, we can redesign it freely to match
  whatever shape Dawn would accept.

Also worth flagging honestly: jckhng's own docs labeled the borrowed-EGL path *"too brittle; not a
release path"* — and it's the path that shipped.

### 1.7 The render-thread split, and why its design was forced

`Queue::Submit` in Dawn's GL backend executes the **entire command buffer on the CPU**, holding the
EGL context's exclusive make-current mutex for the whole ~24 ms (`QueueGL.cpp` `SubmitImpl` →
`DeviceGL.h` `ExecuteGL` → one `ScopedMakeCurrent`). Critically, `ScopedMakeCurrent::End()` does
**not** release `mExclusiveMakeCurrentMutex` — the lock is held until the object is *destroyed*.

**Therefore no single-context design can overlap the two threads.** Presenting from the main thread
*through Dawn* — a second encoder + Submit, or `Surface::Present` — simply blocks on that mutex
until the worker's Submit finishes, giving back the entire win. Two EGL contexts are mandatory. We
sketched a "deferred one-frame present on main" design before understanding this; it was wrong.

The shape that works:

| thread | context | does |
|---|---|---|
| render worker | Dawn's own EGL ctx | game render + `Submit`; never touches the window surface |
| main | the borrowed shim ctx, permanently current | blit finished EFB texture → FBO 0, swap; never enters Dawn's mutex |

Different share groups, so frames cross as **EGLImages**, and the two GPU timelines are ordered by
**EGL fences** — forward (Dawn→main) after Submit, reverse (main→Dawn) after the blit. Both are
*server* waits; neither CPU stalls on the GPU. Because presentation never goes through Dawn, the
surface is created (for adapter compat) but **never `Configure`d**, so `SwapChainEGL` and its
thread-affine `eglSwapBuffers` leave the device path entirely.

*Measured:* **23.2 fps / 43 ms → 30.0 fps / 33.3 ms** on device, with a correct picture. But 30.0 is
the `SAFE_PACING_FPS=30` cap — it *hits* the cap, so the true post-split ceiling is higher and the
"23→30" framing understates the gain.

**Two device-only bugs, and the first diagnosis was wrong:**

1. **`EGL_BAD_ACCESS` on launch.** Not "Dawn's context is main-thread-owned," which was our
   hypothesis and cost real time. The actual cause: the bootstrap `SDL_GL_CreateContext` binds the
   borrowed context *and surface* on main and never releases it, so every Dawn scoped make-current
   on main restores it as `mPrevState`, and the worker's present couldn't bind that same surface.
2. **Blank display, silently.** Mali kmsdrm/gbm page-flip is **display-thread-bound**: swapping from
   the worker posts a buffer that is never scanned out, with no error returned. Desktop only worked
   because X11 tolerates cross-thread `eglSwapBuffers`.

Load-bearing detail that is easy to regress: `flush_present()` belongs at the **top of
`gfx::end_frame`** — i.e. *after* this frame's decode. By then the worker has had the whole decode
to run Submit, so the wait is ~0. Presenting at frame *start* makes main block on Submit before
decoding and serializes the pipeline.

**Device EGL capability probe** (Mali-G52, RK3562): EGL 1.5, Bifrost `g29p1`, GL ES 3.2. Present:
`EGL_KHR_fence_sync`, `EGL_KHR_wait_sync`, `EGL_KHR_image_base`, `EGL_KHR_gl_texture_2D_image`,
`EGL_ANDROID_native_fence_sync`, `GL_OES_EGL_image`. So ES3 `glBlitFramebuffer` is fine and the
planned ES2 textured-quad fallback was unnecessary. `WrapExternalEGLImage` was **already exported**
from Dawn — EGLImage import needed zero Dawn changes; only the three fence hooks did.

---

## Part 2 — The Dawn patch stack

Five patches against `google/dawn@13abc3bc`. We pin `google/dawn` explicitly, overriding aurora's
newer `encounter/dawn@266c1cf8` default, because these patches were written and device-verified
against that exact tree.

They are applied **by hand**. `AuroraDawnProvider.cmake:138` fetches Dawn as a tarball via
`FetchContent_Declare` with **no `PATCH_COMMAND`** — so `patches/dawn/*` is documentation, not build
input. (Your `AuroraSDL3Provider.cmake:145` and the capstone/funchook path in the top-level
`CMakeLists.txt:235` both *do* wire one, so the precedent exists.) You solved this same problem the
other way, by forking Dawn. In hindsight that's clearly the better answer.

I checked `encounter/dawn`'s actual source rather than assuming: it's a rebased mirror of
`google/dawn` with a small constant set of your commits at HEAD (CI workflow, GL program-binary
caching, `GL_KHR_parallel_shader_compile`, the `SwapChainEGL` scoped-context fix, and a Vulkan
`debug_utils` guard for Adreno).

**0001 — sdl2shim/fbdev present.** The Dawn half of §1.6: borrow an externally-owned EGL surface,
present through the shim's swap hook, don't destroy a surface you don't own. *Niche embedded hook.*
Not upstreamable as written (private ABI, magic number, `Portmaster*` naming, the XlibWindow
hijack). The generalizable core is a first-class "externally-owned EGL surface" surface type.

**0002 — persistent buffer mapping / copy elimination.** Back-fills `gl.BufferStorage` from
`glBufferStorageEXT` (`EXT_buffer_storage`; the ES loader leaves it null since it's desktop-GL-4.4
in the autogen). Classifies buffers (`MapWrite` → cached staging; `CopyDst` without `MapRead` →
write-combine destination), allocates them immutable + persistently mapped + coherent, and keeps the
pointer for the buffer's life. `CopyBufferToBuffer` and `WriteBuffer` then become a plain `memcpy`
into the mapped pointer instead of `glCopyBufferSubData` / `glBufferSubData`.

*Asserted, not cleanly measured:* our notes credit this with ~6 fps → ~20-30 fps on device. The
mechanism is real (it deletes a libmali copy worker thread) but I could not find an isolated
before/after run behind that specific number.

**Strongest upstream candidate of the five.** The mechanism isn't Mali-specific —
`EXT_buffer_storage` persistent-coherent mapping is standard GLES, and the code degrades cleanly
when `BufferStorage` is null. Two honest reservations for review: the `PersistentKind` classification
is coarse (*every* `CopyDst`-without-`MapRead` buffer gets a permanent mapping and immutable storage,
trading reallocation flexibility and address-space pressure for the copy elimination), and the
coherent-mapping `memcpy` is correct by spec but wants CTS validation on Adreno/PowerVR/desktop Mesa.
It should probably land as a toggle, not as unconditional behavior in `Buffer::Initialize`.

**0003 — GL draw/state/FBO optimizations.** This is a *bundle of three independent changes* and
should be split before submission. None of the three exist in `encounter/dawn` today (checked
directly against source).

- **(a) FBO cache.** Keys an `absl::flat_hash_map` on per-slot `{handle, target, level, layer}` +
  depth flag; on hit, bind the existing FBO and skip `glGenFramebuffers` / per-attachment
  `glFramebufferTexture*` / `glDrawBuffers` entirely, and stop deleting it at pass end. Invalidated
  in `Texture::DestroyImpl`. Aurora runs ~21 render passes/frame, each previously a full
  gen/attach/destroy cycle — a real cost on a tile-based GPU. *General perf win.* The correctness
  argument rests on the single-serialized-GL-work-list invariant, which deserves an explicit assert
  if upstreamed.
- **(b) Single-instance draw fast path.** When `instanceCount == 1 && firstInstance == 0`, emit
  `glDrawArrays`/`glDrawElements` instead of the `*Instanced` variants. GX draws are overwhelmingly
  single-instance. Mechanically safe, tiny, and **verified still missing upstream**. *The cheapest
  standalone commit in the entire stack — I'd send this one first.*
- **(c) Fixed-function state dedup.** A pass-scoped shadow of cull/front-face, depth test/mask/func,
  stencil enable, sample mask, alpha-to-coverage, polygon offset, and per-target blend/color-mask,
  so pipeline switches only emit the `gl*` calls whose values actually changed. *General perf win*,
  but a reviewer would likely want it restructured to diff against the previously-bound pipeline's
  descriptor rather than a hand-rolled shadow struct bolted onto `PersistentPipelineState`.

**0004 — scoped make-current in `PresentImpl`.** **You already fixed this independently** —
`encounter/dawn@018b8a6543` ("SwapChainEGL: Use scoped context in PresentImpl") is essentially the
same change. One real divergence worth reconciling: you call `scopedCurrentContext.End()` *before*
`mTexture->APIDestroy()`; we deliberately keep the destroy *inside* the scope so the deferred GL
delete doesn't re-acquire the make-current mutex. Nothing to send; possibly something to compare.

**0005 — EGL interop fences.** Exports `CreateFrameEGLSync` / `ServerWaitEGLSync` / `DestroyEGLSync`
(currently `Portmaster*`-prefixed) from `OpenGLBackend.cpp`. Each runs its EGL call inside
`device->EnqueueAndFlushGL(SubmitMode::Passive, …)` — under Dawn's own make-current mutex, because a
caller outside Dawn has no other hook into its context. `Passive` matters: the fence tracks work the
caller already submitted, and bumping the queue's command serial would make Dawn wait on a
submission that never happens.

*Niche as named, generalizable as a concept.* "Give me a cross-context fence on Dawn's GL context"
is a real need for anyone sharing a context with a native UI toolkit. Renamed and generalized, this
is a plausible Dawn API.

---

## Part 3 — Ranked list of candidate commits

Cleanest and most obviously-correct first. The top three are independent of the Mali port entirely.

1. **`LOAD_INDX` out-of-bounds read — a one-line memory-safety fix in *your* code.**
   `lib/gx/command_processor.cpp:455`, unchanged in `encounter/aurora` main today:
   ```cpp
   u32 arrayType = GX_POS_MTX_ARRAY + (opcode - (CP_CMD_LOAD_INDX_A / 0x08));
   ```
   The parenthesis is misplaced. `GX_LOAD_INDX_A` is `0x20`, so `CP_CMD_LOAD_INDX_A / 0x08` is `4`,
   and opcode `0x20` yields `21 + 28 = 49`. But `g_gxState.arrays` is
   `std::array<AttrArray, MaxVtxAttr>` with `MaxVtxAttr == 26` (`gx.hpp:345`). Indices 49/57/65/73
   for LOAD_INDX_A/B/C/D are all out of bounds, `operator[]` is unchecked, and the garbage
   `AttrArray`'s `.data` pointer is then dereferenced. Intended:
   ```cpp
   u32 arrayType = GX_POS_MTX_ARRAY + (opcode - CP_CMD_LOAD_INDX_A) / 0x08;   // → 21..24
   ```
   Backend-independent. I verified the arithmetic; I have **not** verified that TP exercises this
   path (the game runs, so it's likely cold), so treat it as a latent OOB rather than an active
   crash. Blame points at Jasper St. Pierre, 2026-03-07. **Not in our tree either** — we carry the
   same bug.

2. **Mip-upload out-of-bounds write.** `lib/gfx/texture.cpp:79-81` — the upload loop iterates the
   raw `mips` argument rather than `ref.mipCount` (the clamped value actually allocated), so it can
   write mip levels past the texture's allocation. Backend-independent. Standalone.

3. **`usesNormals` uniform gating.** `lib/gx/shader_info.cpp:285` — gate the 480-byte `nrm_mtx`
   palette on `lightingEnabled || EnableNormalVisualization`, consistently across uniform-size
   accounting, the WGSL struct/load, and the per-draw byte upload. Shrinks every unlit draw
   (skybox, particles, UI/HUD) by 480 bytes and removes a dynamic-index UBO load. Purely general,
   no backend dependency, clean standalone PR.

4. **Dawn: single-instance draw fast path** (0003b). Small, safe, verified missing upstream.

5. **Zero-size render-target clamp.** `lib/gfx/common.cpp:1015-1020` — `glTexStorage2D(0, 0, …)`
   *loses the GL context* on Mali. GX can request 0-dimension shadow/copy targets when
   `shadowResolutionMultiplier = 0`; desktop Mesa tolerates it, Mali does not. Any GLES/ANGLE-class
   driver could hit this.

6. **Per-backend `FeatureLevel::Compatibility` gating.** `lib/webgpu/gpu.cpp:1008-1032` — request
   Compatibility only for OpenGL/OpenGLES rather than unconditionally. Strictly better than the
   current unconditional request.

7. **Dawn: persistent-buffer copy elimination** (0002), as an opt-in toggle with cross-vendor
   profiling. Highest ceiling, needs the most review.

8. **Dawn: FBO cache** (0003a) and **fixed-function state dedup** (0003c), as two separate commits.

9. **Content-hash geometry cache.** Backend-independent perf win; depends on native fetch landing
   first, since it relies on expanded vertices being frame-invariant.

10. **Native vertex fetch, behind `maxStorageBuffersInVertexStage == 0`.** The big one. Fixes the
    porcupine on every affected driver *and* unblocks Mali *and* roughly doubles fps. Wants the
    shared attribute-order table and a storage-mode fallback for declined layouts before it's fit to
    merge.

11. **Dawn: generalized cross-context EGL fence API** (0005, renamed). Concept-level proposal.

12. **Dawn: opaque platform-surface SType** (the honest form of 0001). Feature request, not a patch.

Separately, and not a commit: **Dawn's GL program-binary cache crashes hard on Mesa 25.3.6.**
Restoring any cached program binary segfaults inside `_mesa_program_get_resource_name`, and Dawn has
no toggle to disable program-binary use (`SupportsProgramBinaries()` is a runtime GL capability
check). Any successful run repopulates the cache, so the *next* launch dies — "works once, then
never." Since you maintain a GL program-binary caching commit in `encounter/dawn`, you may hit this;
I don't know whether your version shares the code path. Worth a Mesa bug either way.

---

## Part 4 — Things we tried that didn't pay

Recording these so nobody re-runs them.

- **TEV / K-color BP register write deferral.** Cut merge-block counters; no large FPS gain.
- **XF scalar duplicate-write skip.** Removed real false dirties, but the remaining XF blockers
  (position matrices, material colors, texture matrices) are genuine writes.
- **Lower internal render resolution.** Helps *less* than expected in heavy scenes — CPU-side
  submission, upload, and state churn dominate pixel fill.
- **Uniform-block content dedup.** ~1.7% hit rate; matrices genuinely vary per draw.
- **Eager-expand draw merging.** Implemented, A/B'd on device, **measured −2.4 fps / +6 ms per
  frame**, reverted. (Our published aurora commit message still lists "draw merging" among shipped
  work; that's an error in the message, not in the code — the code is correctly absent.)
- **Branchless SSBO loaders.** See the falsification table in §1.2.
- **GLES RenderDoc captures.** Crash the tool. We used Vulkan captures for the porcupine, valid only
  because that particular bug lives in Mesa's shared stack. In general, GLES captures are the
  authoritative ones for this port and Vulkan can mislead — Tint emits different code per backend.

## Part 5 — Corrections to figures that circulate in our own notes

- "**~380 ms/present** on the CPU fbdev path" — *synthesized*. The documented finding is "hundreds of
  milliseconds at 640×480."
- "**GPU 49% idle**" vs "**Mali ~78% idle**" — both real, different eras. 78% is device-measured
  pre-reset; 49% is a post-reset planning figure.
- "**copy-elimination: 6 → 20-30 fps**" — *asserted*, carried forward; no isolated A/B in the record.
- "**P4: 23 → 30 fps**" — *measured*, but 30 is a pacing cap, so it understates the real gain.
- "**Strip batching is the biggest win**" — *asserted*; never isolated. The **measured** biggest win
  is native vertex fetch (14.12 → 26.48 fps).

## Part 6 — Open questions

- Does libmali's shader compiler miscompile the texture-fetch byte reassembly the same way Mesa
  miscompiles the storage byte-load? Native fetch sidesteps the question entirely; it was never
  tested on-device.
- The standalone Mesa repro (lone Tint-guarded storage byte-load used as a dynamic UBO index → reads
  0) was scoped and never filed.
- Whether the `LOAD_INDX` path is actually reachable in Twilight Princess, or purely latent.
