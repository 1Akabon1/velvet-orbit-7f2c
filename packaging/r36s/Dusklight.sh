#!/bin/bash
# PORTMASTER: dusklight.zip, Dusklight.sh

XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}

if [ -d "/opt/system/Tools/PortMaster/" ]; then
  controlfolder="/opt/system/Tools/PortMaster"
elif [ -d "/opt/tools/PortMaster/" ]; then
  controlfolder="/opt/tools/PortMaster"
elif [ -d "$XDG_DATA_HOME/PortMaster/" ]; then
  controlfolder="$XDG_DATA_HOME/PortMaster"
else
  controlfolder="/roms/ports/PortMaster"
fi

source $controlfolder/control.txt
[ -f "${controlfolder}/mod_${CFW_NAME}.txt" ] && source "${controlfolder}/mod_${CFW_NAME}.txt"
get_controls

# Variables
GAMEDIR="/$directory/ports/dusklight"
cd "$GAMEDIR" || exit 1

# Keep the previous launch's log; warm-boot diagnostics are read from it.
cp -f "$GAMEDIR/log.txt" "$GAMEDIR/log.prev.txt" 2>/dev/null
> "$GAMEDIR/log.txt" && exec > >(tee "$GAMEDIR/log.txt") 2>&1

mkdir -p "$GAMEDIR/assets"

# Look for a user-supplied disc image (GameCube/Wii .iso, or Dolphin/nodtool .rvz)
shopt -s nullglob nocaseglob
discs=("$GAMEDIR"/assets/*.iso "$GAMEDIR"/assets/*.rvz)
shopt -u nocaseglob
if [ ${#discs[@]} -eq 0 ]; then
    pm_message "No Twilight Princess disc image found in dusklight/assets. See README.md for dumping instructions."
    sleep 15
    exit 1
fi

# Keep config/saves/shader caches inside the port directory instead of $HOME
export XDG_DATA_HOME="$GAMEDIR/runtime"
mkdir -p "$XDG_DATA_HOME"

# Config, saves and shader caches (SDL pref path TwilitRealm/Dusklight).
DUSK_USER_DIR="$XDG_DATA_HOME/TwilitRealm/Dusklight"
mkdir -p "$DUSK_USER_DIR"

# Seed the live config from the shipped defaults only when absent, so in-game
# and hand edits survive. Restore with `cp config.json.default config.json`.
if [ ! -f "$DUSK_USER_DIR/config.json" ] && [ -f "$DUSK_USER_DIR/config.json.default" ]; then
  echo "Seeding config.json from config.json.default (first run)."
  cp -f "$DUSK_USER_DIR/config.json.default" "$DUSK_USER_DIR/config.json"
fi

# Wipe the shader caches only when a newer binary is installed; normal launches
# keep them so warm boots skip the cold compile storm.
CACHE_DIR="$DUSK_USER_DIR"
if [ "$GAMEDIR/dusklight.aarch64" -nt "$CACHE_DIR/pipeline_cache.db" ]; then
  # Plain echo, not pm_message: its GUI helper grabs the display and breaks rendering.
  echo "New Dusklight build detected - clearing stale shader caches."
  rm -f "$CACHE_DIR"/pipeline_cache.db* "$CACHE_DIR"/program_binary_cache.db* \
        "$CACHE_DIR"/program_binary_cache.loading
fi

export LD_LIBRARY_PATH="$GAMEDIR/libs.${DEVICE_ARCH}:$LD_LIBRARY_PATH"
export SDL_GAMECONTROLLERCONFIG="$sdl_controllerconfig"

# Pin SDL3 to the bundled shim's "sdl2" driver: aurora only takes the borrowed-EGL
# + EFB present path under that driver, and it's the only path that reaches the
# panel. On a real Mesa stack SDL3 would otherwise grab native wayland and skip the
# shim -> black screen. The shim clears SDL_VIDEODRIVER before initializing the
# inner firmware SDL2, so the inner layer still auto-picks.
export SDL_VIDEODRIVER=sdl2

# ROCKNIX's inner SDL2 doesn't reliably auto-pick wayland (lands on x11/kmsdrm
# and fails), so pin it there only.
if [ "$CFW_NAME" = "ROCKNIX" ]; then
  export SDL3SHIM_SDL2_VIDEODRIVER=wayland
fi

# Mali-G31 can falsely trigger Aurora's draw-barrier probe in busy scenes,
# stalling rendering. Keep the workaround enabled unless explicitly overridden.
export AURORA_GLES_DRAW_BARRIER="${AURORA_GLES_DRAW_BARRIER:-0}"

# >>> R36S-DIAG (v2) -- memory sampler + OOM evidence. Disable with DUSK_MEMLOG=0 in tuning.conf.
[ -f "$GAMEDIR/tuning.conf" ] && source "$GAMEDIR/tuning.conf"
DIAG_PIDFILE="$GAMEDIR/.game.pid"
MEMLOG="$GAMEDIR/memlog.txt"
DIAG_PID=""

# Deep snapshot of the game process (kernel 4.4: smaps, task/, zram, debugfs). Sections:
#  A  top mappings by Rss+Swap (KiB): rss+swap rss swap vsize name
#  B  top mappings by virtual size
#  C  "special" VMAs (io/pf/mm flags = device or driver memory such as Mali/DRM), size by name
#  T  threads grouped by comm and state     Z  zram stats     G  debugfs (best effort, needs root)
# VmRSS can exceed the sum of smaps Rss: the difference is driver-mapped memory smaps cannot walk.
diag_smaps_snapshot() {
  local pid="$1" out="$2" src="${3:-/proc/$1/smaps}" tmp="$2.tmp" t c st x
  [ -r "$src" ] || return 0
  {
    echo "# $(date +%T) pid=$pid"
    grep -E "^(VmRSS|VmSwap|VmData|VmSize)" "/proc/$pid/status" 2>/dev/null
    awk '/^[0-9a-f]+-[0-9a-f]+ /{cur=$6; if(cur=="")cur="[anon]"}
         /^Size:/{sz[cur]+=$2; v=$2} /^Rss:/{rs[cur]+=$2} /^Swap:/{sw[cur]+=$2}
         /^VmFlags:/{ if (($0 " ") ~ / (io|pf|mm) /) {sp[cur]+=v; ns[cur]++} }
         END{for(k in sz){ printf "A %d %d %d %d %s\n", rs[k]+sw[k], rs[k], sw[k], sz[k], k;
                           printf "B %d %d %s\n", sz[k], rs[k]+sw[k], k;
                           if (sp[k]>0) printf "C %d %d %s\n", sp[k], ns[k], k } }' "$src" > "$tmp"
    echo "## A: rss+swap  rss  swap  vsize  name";  grep '^A ' "$tmp" | cut -c3- | sort -rn | head -25
    echo "## B: vsize  rss+swap  name";            grep '^B ' "$tmp" | cut -c3- | sort -rn | head -12
    echo "## C: special(io/pf/mm) vsize  n_vmas  name"; grep '^C ' "$tmp" | cut -c3- | sort -rn | head -20
    rm -f "$tmp"
    echo "## T: threads (count comm state)"
    for t in /proc/$pid/task/*; do
      read -r c < "$t/comm" 2>/dev/null || continue
      read -r _ _ st _ < "$t/stat" 2>/dev/null
      echo "$c $st"
    done | sort | uniq -c | sort -rn | head -30
    echo "## Z: zram"; cat /proc/swaps 2>/dev/null; cat /sys/block/zram0/mm_stat 2>/dev/null
    echo "## G: debugfs (best effort)"
    for x in /sys/kernel/debug/mali0/gpu_memory /sys/kernel/debug/dma_buf/bufinfo; do
      if [ -r "$x" ] || [ -n "$ESUDO" ]; then echo "-- $x"; $ESUDO head -60 "$x" 2>&1; fi
    done
    echo "-- ls /sys/kernel/debug"; $ESUDO ls /sys/kernel/debug 2>&1 | head -40
    echo "-- ls /sys/kernel/debug/mali0"; $ESUDO ls /sys/kernel/debug/mali0 2>&1 | head -40
    echo "## X: mali ctx (debugfs)"; $ESUDO sh "$GAMEDIR/.mali_ctx.sh" "$pid" 2>&1 | head -80
    echo "## M: meminfo"; cat /proc/meminfo
  } > "$out" 2>&1
  sync 2>/dev/null
}


# Root-side helpers (debugfs is root-only). Written once per run; best effort, harmless if absent.
diag_write_helpers() {
  cat > "$GAMEDIR/.gpu_sampler.sh" <<'EOS'
#!/bin/sh
# usage: .gpu_sampler.sh <pidfile>   -- 1 line/s: uptime + total Mali pages (4 KiB) + game-context pages
echo $$ > "$1"
mountpoint -q /sys/kernel/debug 2>/dev/null || mount -t debugfs none /sys/kernel/debug 2>/dev/null
while :; do
  read -r up _ < /proc/uptime
  g=$(awk '/^mali0/{t=$2} /kctx-/{c[++n]=$2} END{printf "%s", t; for(i=1;i<=n;i++) printf " ctx%d=%s", i, c[i]}' /sys/kernel/debug/mali0/gpu_memory 2>/dev/null)
  echo "up=$up gpu_pages=${g:-na}"
  sleep 1
done
EOS
  cat > "$GAMEDIR/.mali_ctx.sh" <<'EOS'
#!/bin/sh
# usage: .mali_ctx.sh <game-pid>  -- per-context Mali debugfs files (mem_profile etc.), best effort
for d in /sys/kernel/debug/mali0/ctx/"$1"_*; do
  [ -d "$d" ] || { echo "(no ctx dir for pid $1)"; ls /sys/kernel/debug/mali0/ctx 2>&1 | head; break; }
  echo "-- $d"; ls "$d"
  for f in mem_profile mem_pool_size mem_pool_max_size lp_mem_pool_size lp_mem_pool_max_size; do
    [ -r "$d/$f" ] && { echo "- $f"; head -c 4000 "$d/$f"; echo; }
  done
done
EOS
}

# Fork-free sampler (bash builtins only), 1 sample/s, fsync-ish every 5 s. The game's PID comes
# from DIAG_PIDFILE (written by the launch wrapper), never from pidof/pgrep: the kernel truncates
# comm to 15 chars ("dusklight.aarch"), so name lookups are fragile across CFW builds.
diag_sample_loop() {
  local up _ pid k v n=0 zr zo zc zm t0= el s1= s2= s3= s4=
  local SwapTotal hot=0 lasthot=0 MemFree MemAvailable Cached AnonPages Shmem Slab SUnreclaim KernelStack PageTables SwapFree CmaFree
  local VmRSS RssAnon RssFile RssShmem VmSwap
  while :; do
    read -r up _ < /proc/uptime
    MemFree= MemAvailable= Cached= AnonPages= Shmem= Slab= SUnreclaim= KernelStack= PageTables= SwapFree= CmaFree=
    while IFS=': ' read -r k v _; do
      case "$k" in
        MemFree) MemFree=$v;; MemAvailable) MemAvailable=$v;; Cached) Cached=$v;; AnonPages) AnonPages=$v;;
        Shmem) Shmem=$v;; Slab) Slab=$v;; SUnreclaim) SUnreclaim=$v;; KernelStack) KernelStack=$v;;
        PageTables) PageTables=$v;; SwapFree) SwapFree=$v;; SwapTotal) SwapTotal=$v;; CmaFree) CmaFree=$v;;
      esac
    done < "${DIAG_MEMINFO:-/proc/meminfo}"
    VmRSS= RssAnon= RssFile= RssShmem= VmSwap=
    pid=
    [ -r "$DIAG_PIDFILE" ] && read -r pid < "$DIAG_PIDFILE"
    if [ -n "$pid" ] && [ -d "/proc/$pid" ]; then
      [ -z "$t0" ] && t0=${up%.*}
      el=$(( ${up%.*} - t0 ))
      # deep snapshots at +6/+14/+22/+30 s after the game appears (it died ~30-40 s in on the R36S)
      if [ "$el" -ge 6 ] && [ -z "$s1" ]; then s1=1; diag_smaps_snapshot "$pid" "$GAMEDIR/smaps-1.txt"; fi
      if [ "$el" -ge 14 ] && [ -z "$s2" ]; then s2=1; diag_smaps_snapshot "$pid" "$GAMEDIR/smaps-2.txt"; fi
      if [ "$el" -ge 22 ] && [ -z "$s3" ]; then s3=1; diag_smaps_snapshot "$pid" "$GAMEDIR/smaps-3.txt"; fi
      if [ "$el" -ge 30 ] && [ -z "$s4" ]; then s4=1; diag_smaps_snapshot "$pid" "$GAMEDIR/smaps-4.txt"; fi
      # "hot" snapshots when swap is nearly gone (<100 MB free): catches the late spike. Max 5, >=3 s apart.
      if [ "${SwapTotal:-0}" -gt 0 ] && [ "${SwapFree:-999999}" -lt 100000 ] && [ "$hot" -lt 5 ] && [ $(( ${up%.*} - lasthot )) -ge 3 ]; then
        hot=$((hot + 1)); lasthot=${up%.*}; diag_smaps_snapshot "$pid" "$GAMEDIR/smaps-hot-$hot.txt"
      fi
    fi
    if [ -n "$pid" ] && [ -r "/proc/$pid/status" ]; then
      while IFS=$': \t' read -r k v _; do
        case "$k" in
          VmRSS) VmRSS=$v;; RssAnon) RssAnon=$v;; RssFile) RssFile=$v;; RssShmem) RssShmem=$v;; VmSwap) VmSwap=$v;;
        esac
      done < "/proc/$pid/status"
    fi
    zr=; [ -r /sys/block/zram0/mm_stat ] && read -r zo zc zm _ < /sys/block/zram0/mm_stat && zr="${zo}/${zc}/${zm}"
    echo "zram=${zr} up=${up} availKB=${MemAvailable} freeKB=${MemFree} cachedKB=${Cached} anonKB=${AnonPages} shmemKB=${Shmem} slabKB=${Slab} sunreclKB=${SUnreclaim} kstackKB=${KernelStack} ptKB=${PageTables} swapfreeKB=${SwapFree} cmafreeKB=${CmaFree} | game pid=${pid} rssKB=${VmRSS} anonKB=${RssAnon} fileKB=${RssFile} shmKB=${RssShmem} swapKB=${VmSwap}" >> "$MEMLOG"
    n=$((n + 1))
    [ $((n % 5)) -eq 0 ] && sync 2>/dev/null
    sleep 1
  done
}

diag_oom_count() { awk '/^oom_kill /{print $2}' /proc/vmstat 2>/dev/null; }

diag_start() {
  rm -f "$DIAG_PIDFILE"
  DIAG_OOM0="$(diag_oom_count)"
  [ "${DUSK_MEMLOG:-1}" = "1" ] || return 0
  { echo "== boot $(date) oom_kill_counter=${DIAG_OOM0:-n/a}"; grep -E "MemTotal|SwapTotal|CmaTotal" /proc/meminfo; } > "$MEMLOG"
  diag_write_helpers
  : > "$GAMEDIR/gpumem.txt"
  $ESUDO sh "$GAMEDIR/.gpu_sampler.sh" "$GAMEDIR/.gpu.pid" >> "$GAMEDIR/gpumem.txt" 2>/dev/null &
  diag_sample_loop &
  DIAG_PID=$!
}

diag_finish() {
  local rc="$1" oom1
  [ -n "$DIAG_PID" ] && { kill "$DIAG_PID" 2>/dev/null; wait "$DIAG_PID" 2>/dev/null; }
  [ -r "$GAMEDIR/.gpu.pid" ] && $ESUDO kill "$(cat "$GAMEDIR/.gpu.pid")" 2>/dev/null
  oom1="$(diag_oom_count)"
  if [ "${DUSK_MEMLOG:-1}" = "1" ]; then
    echo "== game exit rc=${rc} oom_kill_counter=${oom1:-n/a} (at boot: ${DIAG_OOM0:-n/a})" >> "$MEMLOG"
  fi
  if [ "$rc" -ne 0 ]; then
    # 137 = SIGKILL: the OOM killer, but ALSO the PortMaster hotkey-exit (gptokeyb). dmesg tells which.
    { echo "# game rc=${rc} oom_kill ${DIAG_OOM0:-n/a} -> ${oom1:-n/a}"; echo "# ---- dmesg (last 300 lines) ----"
      $ESUDO dmesg 2>&1 | tail -300; } > "$GAMEDIR/oom-dmesg.txt"
    sync 2>/dev/null
  fi
}
# <<< R36S-DIAG

# Pin CPU/GPU/DMC governors to performance for the session, restore on exit.
# Ondemand costs ~3 fps on RK3326 under this game's bursty load. Generic sysfs
# globs rather than the CFW's perfmax (which hardcodes RK3326 paths and grabs
# the tty); nodes without a "performance" governor are left alone.
GOV_NODES=()
GOV_PREV=()
for g in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor \
         /sys/class/devfreq/*/governor; do
  [ -f "$g" ] || continue
  case "$g" in
    */cpufreq/*) avail="${g%/*}/scaling_available_governors" ;;
    *)           avail="${g%/*}/available_governors" ;;
  esac
  if [ -r "$avail" ] && ! grep -qw performance "$avail"; then
    continue
  fi
  prev="$(cat "$g" 2>/dev/null)"
  [ "$prev" = "performance" ] && continue
  GOV_NODES+=("$g")
  GOV_PREV+=("$prev")
  $ESUDO sh -c "echo performance > '$g'" 2>/dev/null
done

restore_governors() {
  local i
  for i in "${!GOV_NODES[@]}"; do
    [ -n "${GOV_PREV[$i]}" ] && \
      $ESUDO sh -c "echo '${GOV_PREV[$i]}' > '${GOV_NODES[$i]}'" 2>/dev/null
  done
}

$GPTOKEYB "dusklight.aarch64" >/dev/null 2>&1 &

pm_platform_helper "$GAMEDIR/dusklight.aarch64" > /dev/null
# --dvd: without it a fresh install drops into the prelaunch disc-picker.
# --backend opengles stays on the CLI, not in config: a missing or corrupted
#   config.json resolves backend "auto", and the failed Vulkan attempt breaks the
#   following EFB present init -> startup abort. This keeps a bad config bootable.
# --log-level info: borealis log levels are words; drops the per-resource flood.
diag_start
# The wrapper records the game's PID, then exec()s it: same PID, same stdio, exit status preserved.
sh -c 'echo $$ > "$1"; shift; exec "$@"' sh "$DIAG_PIDFILE" \
  ./dusklight.aarch64 --backend opengles --log-level info --dvd "${discs[0]}"
GAME_RC=$?
diag_finish "$GAME_RC"

$ESUDO kill -9 $(pidof gptokeyb2) 2>/dev/null
restore_governors
pm_finish
