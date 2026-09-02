# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this project is

Dusklight is a native port of the **Twilight Princess** decompilation (GameCube GZ2E01, based on
zeldaret/tp). Upstream renders through Aurora → WebGPU/Dawn; **this fork deleted Dawn** and Aurora
emits **GLES 3.0 directly** (`extern/aurora/lib/gl/`). Our fork targets **PortMaster / Mali-GPU Linux
handhelds**. The port **works and is in players' hands**: full game speed (sim locked 30 Hz, renderer
frameskips) on RK3326/Mali-G31 class hardware, correct picture (porcupine fixed), packaged as a
PortMaster zip.

## Current state — Borealis-era rebase ready to ship (2026-09-02)

- **Code tips:** parent `2b180c96f9` on TwilitRealm `main` `a775418c66`; aurora submodule `3fbacee`
  = the squashed GLES carry plus Bullseye compatibility on encounter `main` `f8573d3`
  **(aurora history deliberately collapsed — per-commit replay of the Dawn-era squashes was
  unresolvable; old history preserved in `backup/pre-rebase-*` branches locally).**
- **Upstream brought the Borealis UI migration** (game UI + sentry + logging now via borealis),
  UiService v2, symgen v1.3.3, Wii-disc-image support, plus ~43 aurora commits (FIFO/command-processor
  refactor, gfx/common module split, texture-replacement streaming, RenderTargetLayout).
- **Desktop-verified: configure → full build → GLES boot → render → sim locked 30 Hz wall-clock →
  graceful SIGTERM → mods load/unload → [gl-census] on shutdown.** The dArkOS cinematic crash was
  reproduced in gdb and fixed by terminating finite NPC animation lists; all 698 active lists were
  audited. The latest five-list defensive build is packaged but not separately device-verified.
- **What the aurora carry keeps vs drops** (documented in the submodule commit message): keeps
  lib/gl device + native vertex fetch + EFB present + our gx/command_processor decode engine (with
  the LOAD_INDX fixes); does NOT carry upstream's span-Reader FIFO refactor, texture-replacement
  streaming, or RenderTargetLayout/external-render-targets. Depth copies still gated off.
- **Integration fixes in the parent** (commit `388bc3cc22`): decoupled clock folded into upstream's
  rewritten `game_clock::advance()`/`FrameTiming` (`separatePresentation = interp || timescale ≠ 1 ||
  decoupled`; debt-drop + force-one-tick kept); painter skip keys off `separatePresentation`;
  crash_handler survives upstream's deletion of crash_reporting (`borealis::log::file_descriptor()`
  replaces `dusk::GetLogFileDescriptor()`); float `internalResolutionScale` re-seeded before
  `aurora_initialize` in the restructured `game_main`; WebGPU gfx service still disabled fork-side
  (`window_demo` joined the skipped-mods list); `files.cmake` re-lists `crash_handler.cpp` (upstream
  deleted it) and drops `http/http.hpp`.
- **aurora compat shims added**: `ASSERT` → `AURORA_ASSERT` define in `lib/internal.hpp`
  (upstream renamed; CHECK is NDEBUG-gated, ASSERT must not be); `aurora_set_timescale`/
  `aurora_get_timescale` implemented in fork `lib/aurora.cpp` over upstream's `aurora::time`;
  ByteBuffer lives in `lib/internal.hpp` now (fork's `clear()`/`reserve_extra()` survived there);
  `AURORA_BUILD_TESTS` defaults OFF — the gx test stubs still target the Dawn-era C API.
- **Local scratch:** aurora standalone build at `~/opencode-scratch/aurora-build`
  (`-DAURORA_ENABLE_RMLUI=ON` — use it to test rmlui without a full game build).
- Prior rebase lessons still apply: after any upstream rebase, **boot it**. This session's
  compile-only-misses included the missing crash_handler include, the `android::` helper that no
  longer exists upstream, and the reverted include/dolphin (OSGetNativeTime link errors).
- Previous state (shipped 2026-07-23 payload, device-verified) — see git history of this file; the
  `dusklight-ship` target, ELF-layout gate and the 2026-07-23 broken-zip forensics below still hold.

Both bmdhacks `main`s carry our work rebased onto current upstream. The rebase is desktop-verified;
the latest defensive NPC-list build still needs a device recheck before distribution.

## Historical — pre-Borealis tips (2026-07-23, device-verified)

- **Tips:** parent `cba8f403bc` on TwilitRealm `main`; aurora `0218f1d` on encounter `main`
  (`81f12f3`). Force-pushed after the rebase (history rewritten); everything since has been normal
  fast-forwards.
- **2026-07-23 — a broken zip went to the field and was fixed.** The 2026-07-22 payload was
  stripped *after* the mod-SDK manifest embed, so it aborted in ld.so before `main()` on every
  vendor-kernel (pre-5.19) handheld while working fine on desktop and ROCKNIX/Adreno. Fixed by the
  `dusklight-ship` target (strip → embed, parent `cba8f403bc`); rebuilt and **user-confirmed
  running**. Two blind alleys cost real time and are written up under Devices / Gotchas so they are
  not repeated: it was **not** a glibc mismatch (the first diagnosis, wrong) and **not** a symgen
  bug (v1.3.1 is correct). Also landed: aurora `c64ee8d` (sticky GL errors were blamed on the EFB
  alias → black screen on a Mali-G52 box) and `0218f1d` (fresh installs booted to "No Device
  Assigned" with a pad connected). Neither is device-verified yet.
- **What came in:** 45 upstream parent commits — the **Game ABI / headers refactor** (`gx_helper.h`
  → `helpers/`, `include/dusk/crash_handler.h` → `src/dusk/`), the `dusk::mods` → `mods` rename, the
  **mod SDK** (symbol manifest now *embedded* in the executable — not a file to ship), and JP
  support. Plus 4 aurora commits: GX_TF_Z8 copies, frsqrte UB fix, `IndexBufferSize` 1→2 MB, a
  Windows zlib-ng patch.
- **Aurora identity verified:** post-rebase tree differs from the pre-rebase tip by *exactly* those
  4 upstream commits — our contribution replayed byte-identical.
- **GX_TF_Z8 was deliberately NOT taken**: it extends the WGSL depth-copy machinery this fork
  deleted, and depth copies are gated off (`kEnableDepthCopies`). Port it to GLES if ever needed.
- **Fork-only divergence added:** the mod **WebGPU gfx service is disabled** (`src/dusk/gfx.hpp` is
  a stub keeping the `GfxStage` enum + a no-op `gfx_run_stage`, so the five call sites in
  `m_Do_graphic.cpp` stay byte-identical to upstream; `src/dusk/mods/svc/gfx.cpp` is out of the
  build and unregistered but kept on disk). `ao_mod`/`shadow_mod` are skipped in `CMakeLists.txt` —
  both are `add_mod(FEATURES webgpu)` demos needing `AuroraDawnProvider.cmake` and a wgpu device,
  neither of which exists here. `template_mod` still builds and loads.
- **Two rebase-resolution bugs found by running it** (compile alone missed both): a duplicate
  `registerSettings()` → `Tried to register CVar video.enableFullscreen twice!` abort at boot; and a
  kept-by-mistake `dusk::MoviePlayerShutdown()` call, which upstream's `daMP_c_Finish` supersedes.
  Both fixed. Lesson: after any upstream rebase, **boot it** — `files.cmake` and call-site
  resolutions typecheck fine while being wrong.
- **Telemetry logs removed** (2026-07-22): the periodic `[fps]` and `[clock]` lines are gone (the
  in-game overlay covers both), and `[gl-census]` now logs **once at `gl::shutdown()`**. NOTE: it
  logs *after* `destroy_contexts()`, which frees GL objects without running the counter-decrementing
  destructors — so the nonzero residual it prints (`tex 412 … prog 298 …`) is EXPECTED and is *not*
  a leak. The counters themselves are free (one relaxed atomic per GL object create/destroy).
- **`game.internalResolutionScale` CHANGED MEANING** (2026-07-22): it is now a fraction of the
  **physical drawable**, not of the GameCube framebuffer, and the tuner is a fixed ladder
  (1/3, 1/2, 2/3, 3/4, Auto) with Auto = full panel. The same config value therefore renders more
  pixels than it used to. Code default is `0.f` = **Auto/native**; the shipped
  `config.json.default` pins `0.5`, so seeded installs are unaffected.
- Backup tags from the rebase were deliberately **not** kept (user's call); upstream + our pushed
  mains are the only recovery points.

## Historical — `handoff` series pushed to both bmdhacks mains (2026-07-12)

**Phases 4–6 are DONE.** Both bmdhacks GitHub `main`s now carry the re-chunked, cherry-pickable,
no-Claude-trailer series (force-pushed over the old squashes encounter had been reading). Built in
dedicated worktrees (**`/home/bmd/dusklight-handoff`** + **`/home/bmd/aurora-handoff`**);
`handoff-wip` remains the content-truth reference (tagged `backup/handoff-wip-final` in both repos).

- **REBASED onto latest upstream 2026-07-12 (same day, after the first push)**: aurora onto
  encounter `1dde08f` (depth correction moved from per-vertex shader code into the proj matrix —
  one small conflict vs our usesNormals gating), parent onto TwilitRealm `8cc4ce94b8` (21 commits,
  mostly the new **mod SDK**: demo mods auto-load at boot; `shadow_mod`'s funchook fails on this
  Asahi box's 16 K pages — harmless, upstream, not ours). Net-delta identity verified on both repos
  (our contribution byte-identical pre/post rebase); gate 18/18 re-PASS; desktop GLES smoke
  boot→render (sim/paint 28.8/s)→graceful SIGTERM, visuals user-confirmed. Pre-rebase tips tagged
  `backup/handoff-pre-rebase-1dde08f` / `backup/handoff-pre-rebase-8cc4ce94`.
- **Aurora `main` = `handoff` @ `acf483f`** — 18 commits on encounter/aurora `main` `1dde08f`,
  most-upstreamable first: storage-limits fix (the likely #1600 fix) → LOAD_INDX decode fix (NEW:
  4 bugs incl. a 1-byte FIFO desync; verified vs the GD writer, not game content) → texture clamps,
  BackendBinding errors, usesNormals gating → native vertex fetch → prelude skip → declined-draw
  drop [fork-only] → geometry cache → strip batching (jckhng co-author) → adapter-via-external-EGL →
  window GL flags → **cmake Dawn-patch pipeline (deliberately BEFORE the EFB commit — EFB code needs
  the patched fence API)** → EFB present (fence/begin_frame/EGL-bind fixes folded in) → backend
  refusal → bounded pipeline wait → Mesa blob-cache gate. The periodic-[fps]-log commit was DROPPED
  pre-push (in-game overlay covers it); future on-device perf reads use the overlay or [clock] lines.
  Tree == `handoff-wip` tree + LOAD_INDX fix − fps log + upstream `1dde08f`.
- **Parent `main` = `handoff` @ `3f7c54560f`** — 7 commits on TwilitRealm `main` `8cc4ce94b8`:
  decoupled sim clock (first; pure game-side) → SIGTERM/watchdog → float `internalResolutionScale` →
  `showPipelineProgress` → A53 tuning → d_stage `<format>` drop → submodule repoint [fork-only].
  The legacy parent `patches/dawn/` is **deleted** (superseded by the aurora-side pipeline).
- **Phase 5 results**: per-commit build gate 19/19 PASS; fresh worktree build + TRUE fresh-clone
  `--recurse-submodules` build (patch pipeline + stamp confirmed on virgin trees); desktop GLES
  boot→render→graceful SIGTERM; desktop Vulkan one-boot; **G52 on-device PASS** (sim 30/s, ~21 fps,
  EFB present up, user-confirmed; that run included the since-dropped fps commit — log-only delta).
  **G31 not yet run on this series** (HELD for the armed #78 `keep-pipeline-cache-once` warm-boot
  marker); its binary still runs the pre-series content. G52 device state: handoff binary sha
  `1848c568…` at `/roms/ports/dusklight`, rollback `dusklight.aarch64.prev-1cce786`,
  `libturbojpeg.so.0` added to `libs.aarch64/` (dev builds link it dynamically). The G52 binary
  predates the fps-commit drop (log-only) and the rebase (delta = upstream commits only) —
  functionally the verified series; redeploy optional.
- **Dawn**: pinned to **encounter/dawn `266c1cf8`** via `AURORA_DAWN_REF` in
  `extern/aurora/cmake/AuroraDependencyVersions.cmake`. Our three GL patches live in
  **`extern/aurora/cmake/patches/dawn/`** (persistent-mapped buffers, draw/state/FBO caches,
  EGLImage interop fences) and are applied **at configure time** by `apply-dawn-patches.cmake`
  (idempotent, stale-tree guard).
- **Device-verified pair:** binary sha `7ed27175…` + `libwebgpu_dawn.so` sha `69276cf5…` (content =
  parent `d4c0138432` tree) — this is what runs on the G31/G52. **The zip payload was swapped
  2026-07-12 to a STATIC build of parent `1cce7864ab`** (Build-ID `e0eea5d7…`, statically links
  Dawn + turbojpeg, no `libwebgpu_dawn.so` pairing hazard) — it is **NOT yet device-verified on
  G31/G52** (only exercised on the Batocera fbdev box, where it aborts pre-GPU, #80). Verify on both
  Mali devices before distributing this zip to the field.
- Both bmdhacks GitHub `main`s match the local `handoff` branches (ls-remote verified post-push).
- **2026-07-12: both bmdhacks repos were deleted and re-forked from the OFFICIAL repos** (parents now
  TwilitRealm/dusklight and encounter/aurora — no more jckhng lineage; direct PRs to upstream work).
  Consequence: any pre-existing deep link into the old bmdhacks repos 404s — including the
  `bmdhacks/aurora@de97011` link in the TwilitRealm#1600 thread; the follow-up comment should carry
  fresh links. Local remotes: `origin` = bmdhacks in both repos, upstreams = `twilitrealm` /
  `encounter` (jckhng remotes removed).
- Local scratch files at repo root include `RENDERING_NOTES.md` (living investigation log — read it),
  `UPSTREAM_REPORT.md`, preserved `aurora-*.patch` files, RenderDoc captures, and the disc image.

## Directory map (outside this repo)

- **TWO port mirrors exist — check which one you are asked to touch:**
  - **`~/dev/ports/PortMaster-New/ports/dusklight/`** — refreshed 2026-09-02 on the repo's
    `dusklight` branch (ports/dusklight is untracked content; the dir was recreated from the
    2026-07-21 zip and updated in place): ship binary `472b7d37…` + Borealis-era `res/`
    synced, `dusklight.zip` rebuilt from the tree (40 files; only `runtime/` file shipped is
    `config.json.default`; rollback binaries stay on disk and out of the zip). The latest
    five-list defensive build is not yet device-verified. Also carries `cover.png`; the obsolete
    payload-local `res/gamecontrollerdb.txt` was removed because PortMaster owns controller data.
  - **`~/dev/ports/PortMaster-MV-New/ports/dusklight/`** — older working mirror (unzipped,
    no zip). Stale unless told otherwise.
  Shared layout: `Dusklight.sh` (launcher), `gameinfo.xml`, `port.json`, `README.md`, and payload
  `dusklight/`:
  `dusklight.aarch64` (stripped game binary; statically links aurora + turbojpeg — Dawn is gone),
  `libs.aarch64/libSDL3.so.0` (the shim — the only shipped lib), `res/`
  (rcss/fonts — boot-loaded, MUST stay in sync with the binary),
  `runtime/TwilitRealm/Dusklight/config.json.default` (the port's tuned defaults, shipped
  **directly beside the live config** so first-boot seeding is a same-directory copy — earlier
  placements at the port root and payload root both failed on-device), plus on-disk-only `assets/`
  (user's `.rvz` — NEVER in the zip) and the rest of `runtime/` (saves/caches — never in the zip).
  If working in the zipped mirror, rebuild the zip after any payload/launcher change (blanket
  runtime exclusion, then re-add the one shipped file):
  `cd ~/dev/ports/PortMaster-New/ports/dusklight && rm -f dusklight.zip && zip -qr dusklight.zip
  Dusklight.sh gameinfo.xml port.json README.md cover.png dusklight -x 'dusklight/assets/*'
  'dusklight/runtime/*' 'dusklight/*.prev-*' && zip -q dusklight.zip
  dusklight/runtime/TwilitRealm/Dusklight/config.json.default`
  What ships is **distributed in the field** (a stranger's crash report has already come in) — treat
  it as a release artifact: only device-verified binaries go in.
  Quick check that a payload binary came from the current tree, without needing a build ID match:
  `grep -c -a -F -- '[clock] sim' <binary>` must be **0** and `grep -c -a -F gl-census <binary>`
  must be **1** (the periodic logs were removed 2026-07-22). Then run BOTH shipping gates from
  Devices (`PHDR` p_vaddr == p_offset, and a dynamic `libSDL3.so.0`) — the 2026-07-22 zip failed
  the first and the old static payload fails the second.
- **`~/sdl3forsdl2/`** — source of the **SDL3 shim** (`libSDL3.so.0`): an SDL3 with a custom `sdl2`
  video driver (`extern/SDL3/src/video/sdl2/`) that wraps the device's *firmware* SDL2 (kmsdrm/gbm via
  libMali on the ArkOS-family devices) and publishes its EGL display/surface/context/getProc as
  `SDL.window.sdl2_backend.*` window properties at GL-context creation time. Aurora consumes those
  props. The inner SDL2's video driver comes from `SDL3SHIM_SDL2_VIDEODRIVER`; since 2026-07-12 an
  unset/empty hint makes the shim **unset** `SDL_VIDEODRIVER` before initializing the inner SDL2
  (auto-pick) — previously the outer `SDL_VIDEODRIVER=sdl2` selector leaked through and inner SDL2
  died with "sdl2 not available". EGL display/surface/context props resolve through three fallbacks:
  SDL2's exported EGL helpers (mainline `SDL_EGL_GetCurrentEGLDisplay` names tried first), inner
  `SDL_GL_GetProcAddress`, then a direct `dlopen(libEGL)`+`dlsym` (needed on PowerVR, whose
  `eglGetProcAddress` refuses core EGL symbols). Rebuild: `~/sdl3forsdl2/build.sh` (output
  `build-sdl3/libSDL3.so.0.5.0`, Cortex-A35 tuned); payload carries a stripped copy (sha `5c1c8fe6…`).
- **`~/claude-renderdoc/CLAUDE.md`** — docs for `rdq` (RenderDoc CLI/Python analysis).

## Launcher contract (`Dusklight.sh`)

Key decisions encoded in the launcher (mirror sha `28383325…` as of 2026-07-13 — devices lag:
NEITHER Mali device has this launcher or `config.json.default` yet (G31 runs `c03712db…`); sha-check
before debugging launcher behavior):
- **`--backend opengles` stays on the CLI (NOT in config)**: a fresh *or corrupted* config resolves
  backend "auto" and tries Vulkan first; on the shim that failed attempt poisons the GLES attempt's
  EFB present init → startup abort (2026-07-11 field crash). Forcing it on the CLI guarantees boot
  even when `config.json` is broken — the exact case a player hits after mis-editing it. Aurora
  `05bbee9` also hardens this in code; `config.json` sets it too, for clarity.
- **Config is now a shipped `config.json.default`, not `--cvar` flags** (2026-07-11): the zip
  places `config.json.default` directly at `runtime/TwilitRealm/Dusklight/` (the ONE runtime/ file
  it ships — added back explicitly after the blanket runtime exclusion, see zip command), and the
  launcher seeds `config.json` from it in that same directory when absent (fresh install / config
  wipe). The live config is left alone once it exists, so in-game and hand edits persist; a zip
  re-install refreshes only the `.default`.
  Defaults shipped: skipPreLaunchUI, wasPresetChosen, checkForUpdates=false, toasts off,
  `game.showPipelineProgress=false`, `video.decoupleSimFromRender=true`,
  `game.enableFrameInterpolation=0` (Off; decouple requires interp off),
  `game.internalResolutionScale=0.5`, `backend.graphicsBackend=opengles`. Players edit `config.json`
  (or the in-game menu); restore = copy `config.json.default` over it, or delete it to re-seed.
- **Outer `SDL_VIDEODRIVER=sdl2` is pinned; the inner layer stays auto-pick** (2026-07-13, REVERSES
  the 2026-07-12 "force nothing at either layer" decision for the OUTER layer only). Why: aurora only
  takes the borrowed-EGL + EFB present path when `SDL_GetCurrentVideoDriver()=="sdl2"`; otherwise it
  hands Dawn a `wgpu::Surface`, and Dawn's GLES `SwapChainEGL` has **no Wayland/kmsdrm case** — the
  `WaylandSurface` switch arm falls through to `"…cannot be supported on EGL"` → device lost at boot,
  black screen. On Mali/PowerVR SDL3 had no native driver to grab so it fell through to the shim on
  its own; a real Mesa stack (ROCKNIX/sway on Adreno/freedreno, #81) DOES provide native
  wayland/kmsdrm, so SDL3 grabbed that and skipped the shim → the swapchain dead-end. Pinning the
  outer selector forces the shim's `sdl2` driver everywhere. Safe: the shim `unsetenv`s
  `SDL_VIDEODRIVER` before initializing the inner firmware SDL2 (verified in
  `sdl2forsdl2 …/SDL_sdl2video.c` — the earlier "sdl2 not available" inner-death is handled), so the
  inner layer still auto-picks (wayland on ROCKNIX, kmsdrm on ArkOS, fbdev `mali` on Knulli). Inner
  override still available via `SDL3SHIM_SDL2_VIDEODRIVER`; the shim still honors `SDL3SHIM_SDL2_LIB`.
  All `DUSKLIGHT_*` exports deleted (zero readers). `XDG_DATA_HOME=$GAMEDIR/runtime` as before.
- Governor pinning to `performance` with restore on exit (generic sysfs, not perfmax).
- Cache hygiene (rewritten for the GLES backend): the two caches — `pipeline_cache.db` (warm
  precompile list) and `program_binary_cache.db` — are wiped **only when the binary is newer** than
  them, so warm boots keep them. The every-launch wipe and the `keep-pipeline-cache-once` marker
  from #78 are gone. `log.txt` is snapshotted to `log.prev.txt` each launch.
- Quit combo: `$GPTOKEYB "dusklight.aarch64"` (original gptokeyb) — user-verified working
  (2026-07-12). This replaced the earlier `$GPTOKEYB2 "./dusklight.aarch64" -x -X` form; PortMaster's
  own exit cleanup pkills gptokeyb/gptokeyb2 regardless.
- In-game Dusklight menu: **Select** alone, or hold **R + Start** (default unbound
  `openDusklightMenu` falls back to KI_F1 mappings).

## Devices

| | G31 (playability baseline) | G52 |
|---|---|---|
| ssh | `ark@192.168.7.117` (darkosre-r36) | `ark@192.168.4.48` (rg43h) |
| HW | R36-class, RK3326, Mali-G31, 720×720 panel, 1 GB | RG43H Pro, RK3562, Mali-G52 |
| OS | dArkOSRE (Debian trixie, glibc 2.41) | Debian trixie (glibc 2.41) |
| port dir | `/roms2/ports/dusklight` | `/roms/ports/dusklight` |

Other targets seen in the field (no ssh, user-driven testing): **muOS** (`MustardOS 2606`,
`/mnt/sdcard/ports/dusklight`, launcher at `/mnt/sdcard/ROMS/Ports/`), Knulli/PowerVR (#80),
ROCKNIX/Adreno (#81).

- glibc matches this Asahi build box → native builds run on-device directly.
- **NEVER `llvm-strip` a built binary — build the `dusklight-ship` target instead** (2026-07-23).
  Stripping after `symgen manifest --embed` yields an image that aborts in ld.so before `main()`
  on every pre-5.19 kernel (`rtld_setup_main_map: Assertion 'GL(dl_rtld_map).l_libname' failed!`).
  The embed relocates the ELF program header table into a PT_LOAD at EOF keeping
  `PT_PHDR.p_vaddr == p_offset`; strip moves offsets but not vaddrs, so old kernels (which compute
  `AT_PHDR = load_addr + e_phoff`) hand ld.so a mismatched value and it derives a garbage load bias.
  Linux 5.19 fixed the kernel side, which is why desktop and ROCKNIX/Adreno boot fine and every
  vendor-kernel handheld (RK3326/RK3562/A133P, all 4.x) dies. `dusklight-ship` strips *first*, then
  embeds. **This shipped broken once** — the 2026-07-22 zip. symgen is NOT at fault (v1.3.1 is
  correct); neither is glibc.
- **Deploy recipe:** build `dusklight-ship` → verify layout → scp as `.new` → verify sha256 →
  `mv`-swap (rename is safe while running; scp/cp over a running binary = ETXTBSY). The old
  binary-plus-`libwebgpu_dawn.so` pairing hazard is **gone** (Dawn deleted) — the binary ships
  alone. **Sync `res/` whenever any rcss changed** (boot-loaded; must match the binary). Keep device
  rollback copies (`.prev-*` files).
- **Gate every shipping binary on both checks:**
  `readelf -lW <bin> | awk '/PHDR/{print ($2==$3) ? "OK" : "BROKEN"}'` must print **OK**, and
  `readelf -dW <bin> | grep -c libSDL3.so.0` must be **1** — a statically-linked SDL3 silently
  bypasses the shim, so `libSDL3.so.0` is never loaded, there is no `sdl2` video driver, and boot
  dies with `Error initializing SDL: sdl2 not available` (what the old static `1cce7864ab` payload
  does on muOS and on the Knulli box, #80).
- **Headless launch is impossible** (needs DRM master) — the user launches from the device UI; we
  read `log.txt` / `log.prev.txt` over ssh afterwards.
- G31 result: sim locked 30/s, render 15–25 fps, stable. Do not regress this — it backs the
  playability claim (game was 4× slow motion before the decoupled clock, NOT "4× framerate").

## Rendering architecture (as it works today)

Aurora translates the game's GX command stream into **GLES 3.0 draws directly** (`lib/gl/`).
Dawn is deleted on this fork: no `lib/dawn/`, no `lib/webgpu/gpu.cpp`, no `AuroraDawnProvider.cmake`,
no `AURORA_DAWN_REF`. `lib/gl/device.cpp` implements the historical `aurora::webgpu` interface, so
some `webgpu`-named files and symbols survive as the GL device layer — the names are historical.

- **Vertex fetch = native, unconditionally.** CPU expands GX vertices once into real hardware vertex
  attributes with a content-hash cache (steady-state geometry = hash + lookup); PNMTXIDX is a real
  Uint32 attribute; skinning/projection stay on the GPU. This is both the porcupine fix (the storage
  path's byte-loads miscompile on AGX **and cannot link on Mali** —
  `GL_MAX_VERTEX_SHADER_STORAGE_BLOCKS=0`) and the fast path. Declined layouts (lines/points/NBT)
  are dropped per-draw (`kSkipStorageVertexFetch`); widen native coverage if content needs them.
  Texture-vertex fetch is a DEAD END (unusably slow) — off the roadmap. Porcupine forensics live in
  `RENDERING_NOTES.md`.
- **Display path (device):** SDL3 `sdl2` shim driver → firmware SDL2 kmsdrm/gbm (libMali provides
  GBM). The GL backend never gets a surface; it borrows the shim's **EGLDisplay/context** and
  renders offscreen. Presentation is the
  **EFB path** (`lib/webgpu/sdl2shim_present.cpp`): finished frames shared as GL_RGBA8 textures via
  EGLImage (two slots — deliberate; a third only lets the worker run ahead of the display, adding
  latency not fps, and neither `acquire()` wait blocks in steady state), blitted + swapped by the
  **main thread** on the borrowed surface (Mali's
  kmsdrm page flip is display-thread-bound — presenting from a worker silently shows nothing).
  EFB-or-bust: if it can't initialize we fail loudly, no swapchain fallback.
- **Threading:** upstream's render worker is ON (GL command submission happens on the CPU inside
  Submit — the split overlaps that with game CPU). The worker must NEVER block while holding the EGL
  context: EFB slot acquire uses a bounded client-side `eglClientWaitSyncKHR` (no context needed).
  Main-thread calls that touch GL (e.g. vertex-cache buffer writes) are marshaled to the worker.
- **Clock:** `video.decoupleSimFromRender` runs sim at 30 Hz wall-clock with render frameskip.
- **Pipeline cache:** blocking pipeline waits are bounded (2×5 s, then skip draws) with stall
  diagnostics. The GLES backend keeps two persistent caches — `pipeline_cache.db` (warm list of what
  to precompile) and `program_binary_cache.db` — with a fingerprint + crash sentinel; the launcher
  wipes both only when the binary is newer. Warm boots deliberately KEEP them now: the old #78
  black screen was Dawn-era, and the Mesa `glProgramBinary` segfault is gone by construction (the
  backend emits its own `#version 300 es` GLSL). Our binary cache stays off on Mesa (it has its own).
- Perf history (copy-elimination, strip batching, draw-merge disproven, uniform-dedup disproven) is
  in `RENDERING_NOTES.md` and memory notes; bottleneck remains CPU-side submission, GPU ~half idle.

## Build & run

- **Native dev build:** `cmake --preset linux-clang-relwithdebinfo && cmake --build
  build/linux-clang-relwithdebinfo` → `build/linux-clang-relwithdebinfo/dusklight`.
  **Always run GLES, even on desktop** — Vulkan exists only for RenderDoc captures.
- **Run:** `./run-dusklight.sh` (untracked; GLES default; `BACKEND=vulkan`, `CAPTURE=1`, `RES=WxH`).
  Ctrl-C shuts down cleanly (binary handles SIGINT/SIGTERM + 5 s watchdog).
- Mesa's on-disk shader cache is left **ON** for desktop runs now (the backend emits its own
  `#version 300 es` GLSL, so the Mesa relink segfault that forced the old gate is gone) — warm
  desktop boots are fast; `run-dusklight.sh` disables it only under `CAPTURE=1`.
- **`run-dusklight.sh` execs `gdb --args`** — it drops to an interactive prompt, so it is useless
  for scripted/non-interactive runs. To boot headlessly, run the binary directly with
  `SDL_VIDEODRIVER=x11 ./build/linux-clang-relwithdebinfo/dusklight --backend opengles -l 1 <disc.rvz>`.
- **RenderDoc:** `rdq` (docs `~/claude-renderdoc/CLAUDE.md`); GLES captures are authoritative;
  replay needs `MESA_SHADER_CACHE_DISABLE=1`.
- **Shipping binaries are built in the `openmw` chroot** (`/home/bmd/chroots/openmw`, glibc 2.31)
  for a lower libc floor than this Asahi host. `./rsync.sh` pushes sources there (push-only; the
  chroot owns its own `CMakePresets.json`, launcher scripts and `build/`). Build with
  `cmake --build build/linux-clang-relwithdebinfo --target dusklight-ship -j`.
- **The chroot needs an explicit toolchain: `clang++` there is clang-11.** It also has clang-16 and
  clang-19, and only libstdc++ 10 (no libc++, no newer GCC) — libstdc++ 10 lacks `std::bit_cast`
  plus a few other C++20 pieces, so `cmake/std20_compat.hpp` is force-included game-wide by the root
  CMakeLists (no-ops on newer toolchains). String `starts_with` must be `rfind(x, 0)` and std
  containers need `count()` instead of `contains()` — absl/nlohmann/cxxopts `contains` are fine.
  The working configure line (build.sh does this; recorded here so a cache wipe can't lose it):
  `cmake -B build/linux-clang-relwithdebinfo -G Ninja -DCMAKE_C_COMPILER=clang-19
  -DCMAKE_CXX_COMPILER=clang++-19 -DCMAKE_BUILD_TYPE=RelWithDebInfo -DDUSK_ENABLE_CODE_MODS=ON
  -DAURORA_SDL3_PROVIDER=vendor` (no system SDL3 on Bullseye — vendor provider builds the
  `~/SDL` SDL 3.5.0 tree; borealis::update needs `apt install libcurl4-openssl-dev`; nod needs
  rustup — already installed, `rustup default stable` if the proxy complains).
- `rsync -a` preserves host mtimes, so a synced file can look *older* than the chroot's
  `build.ninja` and ninja will silently skip reconfiguring (a new target then reads as
  `ninja: error: unknown target`). Run `cmake --preset …` explicitly, or `touch` the file, after
  syncing build-logic changes.

## Open work

- **muOS bringup (new target, no ssh).** `MustardOS 2606 (ANDROMEDA)`, 1979 MiB,
  `/mnt/sdcard/ports/dusklight` with the launcher at `/mnt/sdcard/ROMS/Ports/Dusklight.sh`. A field
  log showed `Error initializing SDL: sdl2 not available` → abort in `aurora_initialize`, but that
  was the **old static `1cce7864ab` payload**, which links SDL3 statically and so never loads the
  shim (see the shipping gates under Devices). Not reproduced on a current build; the user needs
  the new zip. A `DEVICE_ARCH`/`LD_LIBRARY_PATH` theory was tested on-device and **disproven**
  (the launcher resolved `libs.aarch64` and the shim was present) — don't re-run that experiment.
- **Device-verify the two new aurora fixes**: `c64ee8d` (EFB sticky-error drain — the `.23`
  Mali-G52 black screen) and `0218f1d` (fresh-install controller ports). Desktop-verified only.
  Still unexplained: what latched the `GL_INVALID_ENUM` in the worker context in the first place —
  the drain makes it harmless but does not identify the source.
- **#78 — G31 warm-boot black screen: CLOSED.** It was Dawn-era; the GLES backend never calls
  `glProgramBinary`, so the failure mode is gone by construction. The every-launch
  `pipeline_cache.db` wipe and the `keep-pipeline-cache-once` marker are both **removed** from the
  launcher — warm boots now keep their caches and are fast.
- **#79 — fresh-install crash (field report)**: the EGL-bind root cause (SDL's `SDL_GL_MakeCurrent`
  early-out desyncing from raw `eglMakeCurrent`) was fixed and is long since committed; the
  `AuroraDawnProvider.cmake` half is moot (Dawn deleted). The constraint it taught survives in
  Gotchas — never bind an EGL context through SDL on the shim path. Reopen only if the field
  reporter comes back.
- **Handoff plan — COMPLETE**, and superseded by the GLES backend + the 2026-07-22 rebase (see
  Current state). Only remaining follow-up: the public reply for encounter (retract/replace the
  draw-merge claim in the TwilitRealm#1600 thread). Context: encounter (Luke Street, the upstream
  author) is reading our fork re issue #1600. Note the old `bmdhacks/aurora@de97011` link in that
  thread 404s — the repos were re-forked, and the rebase rewrote every sha again, so any new
  comment needs fresh links.
- **#80 — Knulli/A133P (PowerVR) bringup** (new target, user-driven testing): three layers fixed in
  one day — (1) kmsdrm pin can't work there (fbdev; launcher forces no INNER driver); (2) shim leaked the
  outer `sdl2` selector into the inner SDL2 when unpinned (fixed: unsetenv → true auto-pick; inner
  SDL2 picks Knulli's `mali` fbdev-EGL driver); (3) EGL display/surface props NULL because
  PowerVR's `eglGetProcAddress` refuses core EGL symbols (fixed: direct libEGL dlsym fallback +
  correct mainline SDL2 helper names). **Shim sha `5c1c8fe6…` user-confirmed working on the box
  (2026-07-12).** Static binary `1cce7864ab` is what runs there — and the "aborts pre-GPU" symptom
  is now **explained**: that payload links SDL3 statically, so the shim is never loaded and boot
  dies at `sdl2 not available` (same as the muOS report, see the shipping gates under Devices).
  Retest with a current dynamically-linked build before investigating anything else there.
  Remaining: how far the game gets (EFB present, perf, panel orientation), and re-verify the Mali
  devices on the current launcher (now outer-pinned `SDL_VIDEODRIVER=sdl2`, inner auto-pick — #81).
- **#81 — ROCKNIX/sway (Adreno 610 / freedreno / Mesa): WORKING** (2026-07-13 fix, device-confirmed
  2026-07-22): boot
  black-screened with `[Surface] cannot be supported on EGL` + `Device lost`. Root cause: unlike
  Mali/PowerVR this is a real Mesa stack, so SDL3 auto-picked its native `wayland` driver instead of
  falling through to the shim's `sdl2` driver; aurora (Dawn-era at the time) then took the swapchain
  path, and Dawn's GLES `SwapChainEGL` had no Wayland case → the exact error.
  Fix: launcher now pins outer `SDL_VIDEODRIVER=sdl2` (shim → EFB path; inner SDL2 auto-picks
  wayland). **CONFIRMED WORKING on device (user-verified 2026-07-22)** on the current tree — the
  outer pin is what makes a real Mesa stack fall through to the shim instead of grabbing its own
  native wayland driver. Adreno/ROCKNIX now joins Mali (G31, G52) and PowerVR/Knulli as a working
  target.
- Smaller: aspect-correct 4:3 on the 720×720 panel (currently square 320×320); Mali slow-pipeline
  stutter (0.7–2.4 s outliers — candidate lever: async program compile via
  `GL_KHR_parallel_shader_compile` or a compile-only share-group context; check the extension
  on-device first); RG35XX H repackage untested (#18).

## Gotchas & constraints

- **Mali has NO Vulkan driver — ships GLES-only.** Vulkan is desktop-capture-only and can mislead:
  Tint emits different code per backend. GLES captures are authoritative.
- **`extern/aurora` is a git submodule.** Edit in place, commit *inside* it, bump the parent pointer
  separately. Never blind-checkout over uncommitted submodule work.
- **Never commit or redistribute the game disc image** (`.rvz` = user's personal copy; excluded via
  `.git/info/exclude` and the zip build; device `assets/` is user data — don't touch).
- **Mesa relink segfault:** `MESA_SHADER_CACHE_DISABLE=1` (run scripts set it).
- **Upstream's mod SDK assumes a Dawn-backed Aurora.** `add_mod(FEATURES webgpu)` pulls headers
  through `extern/aurora/cmake/AuroraDawnProvider.cmake`, and `mods/svc/gfx.h` includes
  `<webgpu/webgpu.h>` to hand mods raw `wgpu*` handles. Neither exists here — that service is
  disabled fork-side (see Current state). Expect this to re-conflict on every upstream merge.
- **`DUSK_ENABLE_CODE_MODS` must stay ON in shipping builds** — mods-off is not acceptable to
  players. It gates the whole mod SDK block, including the manifest embed and `dusklight-ship`;
  with it OFF that target does not exist (`ninja: error: unknown target 'dusklight-ship'`). The
  presets set it `true`, but a stale `CMakeCache.txt` can hold `OFF` and win — check the cache, not
  the preset. The manifest itself only backs *by-name* symbol resolution; hooks by address and all
  mod loading work without it (`ResolveStatus::Unavailable` is a normal branch).
- **symgen is pinned by version but cached by path** (`build/_deps/symgen/symgen-linux-aarch64`, no
  version in the name), so a build dir that has not been reconfigured keeps whatever it first
  fetched — one tree here was still on v1.1.0 while the pin said v1.3.1. Check
  `symgen-linux-aarch64 --version` before blaming symgen for a bad image.
- Confirmed display dead ends (don't repeat): Dawn-era GLES swapchain on Wayland (**was not
  tunable** — Dawn's `opengl/SwapChainEGL.cpp` had no `WaylandSurface` case, TODO(344814083); kmsdrm
  equally absent — moot now that Dawn is gone); X11/Xwayland (libmali segfault); CPU fbdev
  readback (~380 ms/frame); Android native-window struct; Weston. The borrowed EGL + EFB present path
  is the only one that reaches the panel — which is why every device must take the shim's `sdl2`
  driver (outer `SDL_VIDEODRIVER=sdl2`), never SDL3's native wayland/kmsdrm driver.
- The firmware SDL2 is **kmsdrm/gbm on the ArkOS-family devices** (verified on RG43H). **The shim
  contract's kmsdrm pin is NOT universal**: the Knulli test box (reports "Batocera.linux 42";
  fbdev, Allwinner A133P, **PowerVR GE8300** — not Mali; #80) has no kmsdrm. Knulli's SDL2 uses its
  CFW-lineage fbdev-EGL driver literally named `mali` (`MALI_CreateWindow:` log lines — historical
  name from the 351ELEC era, hardware-agnostic; it drives PowerVR EGL there). shotgunking works on
  that box with the same SDL3 shim because it pins nothing: SDL3 auto-pick falls through to the
  `sdl2` driver and the inner SDL2 auto-picks `mali`. The Dusklight launcher pins ONLY the outer
  selector (`SDL_VIDEODRIVER=sdl2`, since #81 — a real Mesa stack would otherwise let SDL3 grab a
  native driver and skip the shim); the inner layer still auto-picks everywhere.
- **`eglGetProcAddress` does NOT resolve core EGL entry points pre-EGL 1.5.** libmali happens to be
  permissive; PowerVR's blob is not — that's why the shim's EGL display/surface props came back
  NULL on the A133P. The shim (2026-07-12) now falls back to a direct `dlopen("libEGL.so.1")` +
  `dlsym` for core EGL symbols, and also tries SDL2's mainline EGL-infixed helper exports
  (`SDL_EGL_GetCurrentEGLDisplay` etc.) which the old code misnamed.
- **Never use SDL to (re)bind an EGL context on the shim path.** `SDL_GL_MakeCurrent` early-outs
  ("already current") off SDL's own TLS bookkeeping (`SDL_video.c:5454`), and Dawn rebinds/unbinds
  EGL on the main thread with raw `eglMakeCurrent` calls SDL never sees — so SDL can report success
  while the thread really holds `EGL_NO_CONTEXT`. This is what the G31 fresh-boot EFB abort really
  was (#79). Bind via EGL directly using the shim's published handles.

## Note on memories

Auto-memories under `~/.claude/projects/-home-bmd-dusklight/memory/` are largely current
(post-reset). `MEMORY.md` is the index; the deep-dive notes (deadlock forensics, cache poison,
device recipes, baseline configs) are accurate as of 2026-07-10/11. A few early ones
(`project-portmaster-fork`, `aurora-fork-topology`, `rendering-investigation`) still describe the
pre-reset jckhng era — treat those as historical.
