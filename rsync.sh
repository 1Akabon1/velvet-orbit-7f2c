#!/bin/bash
#
# Sync Dusklight build SOURCES into the openmw chroot, whose older glibc lets us
# produce handheld-compatible binaries (lower libc than this Asahi host). The
# chroot mirrors this tree at /home/bmd/dusklight and rebuilds there:
#   cd ~/dusklight && cmake --preset linux-clang-relwithdebinfo \
#       && cmake --build build/linux-clang-relwithdebinfo
# The chroot IS the low-libc environment, so the same preset yields lower-libc
# binaries — no preset change needed on that side (which is why CMakePresets.json
# is treated as config and left alone; see below).
#
# extern/aurora rides along as plain source (its submodule .git pointer is excluded);
# the chroot fetches its own build deps under build/_deps at configure time.
# The SDL3 shim (~/sdl3forsdl2) is pushed into this same chroot by the darling
# rsync.sh, not here — this script is Dusklight-only.
#
# Push-only, one direction: host source -> chroot. --delete keeps the chroot in
# step with the host, but excluded paths (build outputs, the disc image, config)
# are protected from deletion by rsync's default exclude-protect semantics.
#
# SOURCE gets pushed; CONFIG does not. "Config" here = environment-specific build
# and run configuration the chroot owns its own copy of: CMakePresets.json, IDE
# dirs, and the host launcher scripts. Build *logic* (CMakeLists.txt, files.cmake,
# cmake/) is source and IS pushed. Adjust CONFIG_EXCLUDES if that split changes.
#
# Usage:
#   ./rsync.sh           # push sources into the chroot
#   ./rsync.sh -n        # dry run (recommended before the first real run)

set -e

CHROOT="/home/bmd/chroots/openmw"
DUSK_DST="$CHROOT/home/bmd/dusklight"

DRY=""
if [ "$1" = "-n" ] || [ "$1" = "--dry-run" ]; then
    DRY="-n"
fi

# Build outputs (wrong arch / chroot-authoritative), VCS metadata, the user's
# personal disc image (939 MB — the chroot already has its own copy), RenderDoc
# captures, and scattered profiling/crash cruft. NONE of these should ever be
# pushed, and --delete must never remove the chroot's own copies.
BUILD_AND_CRUFT_EXCLUDES=(
    --exclude='build/'
    --exclude='build-*/'
    --exclude='extern/*/build/'
    # No trailing slash: matches both the top-level .git directory AND the
    # submodule's .git *file* (a "gitdir:" pointer into the host's
    # .git/modules, which does not exist in the chroot).
    --exclude='.git'
    --exclude='*.rvz'
    --exclude='*.rdc'
    --exclude='*.cap'
    --exclude='*.o'
    --exclude='*.zip'
    --exclude='core.*'
    --exclude='*.heaptrack' --exclude='*.heaptrack.zst'
    --exclude='perf*.data' --exclude='perf-*.map'
    --exclude='massif.out*'
)

# Environment-specific configuration the chroot owns — never clobber it with the
# host's. The chroot keeps its own CMakePresets.json, IDE settings, and launcher.
CONFIG_EXCLUDES=(
    --exclude='CMakePresets.json'
    --exclude='CMakeUserPresets.json'
    --exclude='.vscode/'
    --exclude='.idea/'
    --exclude='.vs/'
    --exclude='run-dusklight.sh'
    --exclude='rsync.sh'
)

sync_tree() {
    local name="$1" src="$2" dst="$3"
    if [ ! -e "$src" ]; then
        echo "=== skip $name: $src not present ==="
        return
    fi
    echo "=== push $name: $src -> $dst ==="
    mkdir -p "$(dirname "$dst")"
    rsync -avP $DRY --delete \
        "${BUILD_AND_CRUFT_EXCLUDES[@]}" \
        "${CONFIG_EXCLUDES[@]}" \
        "$src" "$dst"
}

# The whole Dusklight tree (game + aurora submodule sources) as one push.
sync_tree "dusklight" "/home/bmd/dusklight/" "$DUSK_DST/"
