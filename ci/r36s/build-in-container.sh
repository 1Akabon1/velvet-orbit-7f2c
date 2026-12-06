#!/usr/bin/env bash
# Runs INSIDE debian:bullseye (arm64, native) -- the maintainers' own shipping recipe (see build.sh and
# CLAUDE.md in bmdhacks/dusklight): glibc 2.31 floor, clang-19 from apt.llvm.org, libstdc++ 10 (the# tree force-includes cmake/std20_compat.hpp), vendor SDL3, Rust via rustup for nod, target
# `dusklight-ship` (stripped AND symbol-manifest-embedded; do NOT strip it again).
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive
SRC=/work
BUILD="$SRC/build/r36s"


find /etc/apt -type f \( -name '*.list' -o -name '*.sources' \) -exec sed -i \
  -e 's|deb.debian.org/debian-security|archive.debian.org/debian-security|g' \
  -e 's|deb.debian.org/debian|archive.debian.org/debian|g' \
  -e 's|security.debian.org/debian-security|archive.debian.org/debian-security|g' \
  -e 's|security.debian.org|archive.debian.org/debian-security|g' {} +

printf 'Acquire::Check-Valid-Until "false";\n' > /etc/apt/apt.conf.d/99archive
apt-get update
apt-get install -y --no-install-recommends ca-certificates curl git gnupg make ninja-build pkg-config \
  python3 python3-pip patch file xz-utils unzip ccache build-essential \
  libcurl4-openssl-dev libpng-dev libsqlite3-dev libfreetype6-dev zlib1g-dev libzstd-dev libssl-dev \
  libasound2-dev libudev-dev libdbus-1-dev libdrm-dev libgbm-dev libegl1-mesa-dev libgles2-mesa-dev \
  libx11-dev libxext-dev libxrandr-dev libxcursor-dev libxfixes-dev libxi-dev libxss-dev libxtst-dev

# clang-19 (apt.llvm.org publishes bullseye arm64)
curl -fsSL https://apt.llvm.org/llvm-snapshot.gpg.key | gpg --dearmor -o /usr/share/keyrings/llvm.gpg
echo "deb [signed-by=/usr/share/keyrings/llvm.gpg] http://apt.llvm.org/bullseye/ llvm-toolchain-bullseye-19 main" \
  > /etc/apt/sources.list.d/llvm19.list
apt-get update
apt-get install -y --no-install-recommends clang-19 lld-19

python3 -m pip install --no-cache-dir "cmake>=3.25,<3.31"
curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable
export PATH="/root/.cargo/bin:$PATH"
sed -i 's/sqlite3_filename name/const char* name/' "$SRC/extern/aurora/lib/gfx/pipeline_cache.cpp"
export CCACHE_DIR=/ccache CCACHE_MAXSIZE=3G
cmake -S "$SRC" -B "$BUILD" -G Ninja \
  -DCMAKE_C_COMPILER=clang-19 -DCMAKE_CXX_COMPILER=clang++-19 \
  -DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  -DDUSK_ENABLE_CODE_MODS=ON \
  -DAURORA_SDL3_PROVIDER=vendor \
  -DAURORA_SDL3_LINKAGE=shared

cmake --build "$BUILD" --target dusklight-ship -j"$(nproc)"
ls -la "$BUILD"/dusklight.ship
ccache --show-stats || true
