#!/usr/bin/env bash
# Run Dusklight natively on this Asahi box (GLES by default).
#
# Usage:
#   ./run-dusklight.sh                 # GLES (the path every device ships)
#   BACKEND=vulkan ./run-dusklight.sh  # Vulkan (RenderDoc captures only)
#   CAPTURE=1 ./run-dusklight.sh       # run under RenderDoc (press F12 in-game
#                                      # to capture; .rdc lands in captures/)
#   BIN=path/to/dusklight ./run-dusklight.sh  # alternate binary (e.g. a worktree build)
#   MASSIF=1 ./run-dusklight.sh        # wrap in valgrind massif (heap profiling; ~15x
#                                      # slower — leak hunts only; massif.out.<pid>)
#
# Render scale is a config setting now, not an env var: edit
# game.internalResolutionScale in ~/.local/share/TwilitRealm/Dusklight/config.json.
#
# Ctrl-C shuts the game down cleanly: the binary handles SIGINT/SIGTERM itself
# (graceful aurora teardown), with a 5 s watchdog that forces exit if a wedged
# frame can't unwind in time.

set -u
cd "$(dirname "$0")"

BIN=${BIN:-build/linux-clang-relwithdebinfo/dusklight}
DISC=$(ls ./*.rvz 2>/dev/null | head -1)
CAPTURE=${CAPTURE:-0}
# RenderDoc's Vulkan layer is its most reliable hook, but remember: GLES captures
# are authoritative for device bugs (Tint emits different code per backend).
if [[ $CAPTURE == 1 ]]; then
  BACKEND=${BACKEND:-vulkan}
fi
BACKEND=${BACKEND:-opengles}
LOGLEVEL=${LOGLEVEL:-1}
MASSIF=${MASSIF:-0}

[[ -x $BIN ]] || { echo "missing $BIN — build first"; exit 1; }
[[ -n $DISC ]] || { echo "no .rvz disc image found in $(pwd)"; exit 1; }

# Mesa's on-disk shader cache gives warm desktop boots (skips the ~60 s cold-compile
# storm). It is left ON for normal runs now that the backend emits its own #version 300
# es GLSL -- no Dawn/Tint explicit-location uniform arrays, the construct that tripped the
# Mesa 25.3.6 relink segfault. Our own program-binary cache stays disabled on Mesa (it has
# its own), so Mesa's cache is what makes desktop warm boots fast. RenderDoc replay still
# needs it disabled, so turn it off only under CAPTURE.
if [[ $CAPTURE == 1 ]]; then
  export MESA_SHADER_CACHE_DISABLE=1
fi

# X11 window: the borrowed-EGL present path runs there (Wayland EGL present is a
# documented dead end in this fork).
export SDL_VIDEODRIVER=x11
export DISPLAY=${DISPLAY:-:0}

if [[ $BACKEND == vulkan ]]; then
  # Asahi WSI explicit-sync deadlock workaround
  export MESA_VK_WSI_PRESENT_MODE=immediate
fi

echo "backend=$BACKEND capture=$CAPTURE bin=$BIN disc=$DISC"

if [[ $CAPTURE == 1 ]]; then
  mkdir -p captures
  echo ">>> Press F12 in the game window to capture a frame <<<"
  renderdoccmd capture -w -c "$PWD/captures/dusklight" \
    "$BIN" --backend "$BACKEND" -l "$LOGLEVEL" "$DISC" &
  GAME_PID=$!
elif [[ $MASSIF == 1 ]]; then
  # DEBUGINFOD_URLS= : Fedora valgrind otherwise stalls for minutes in
  # debuginfod-find network fetches at startup.
  DEBUGINFOD_URLS= valgrind --tool=massif \
    --massif-out-file=massif.out.%p \
    --time-unit=ms --depth=30 --max-snapshots=200 \
    "$BIN" --backend "$BACKEND" -l "$LOGLEVEL" "$DISC" &
  GAME_PID=$!
else
  exec gdb --args "$BIN" --backend "$BACKEND" -l "$LOGLEVEL" "$DISC"
  GAME_PID=$!
fi
trap 'kill -TERM $GAME_PID 2>/dev/null' INT TERM

wait $GAME_PID
