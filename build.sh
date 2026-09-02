#!/bin/bash
#
# Build Dusklight inside the Bullseye chroot (glibc 2.31 floor for the
# handhelds). Run from the chroot:  cd ~/dusklight && ./build.sh
#
# Toolchain notes (2026-08-28, post-Borealis rebase):
#  - clang++ defaults to 11 here; the tree needs clang-19 (apt.llvm.org).
#  - libstdc++ 10 lacks a few C++20 pieces; cmake/std20_compat.hpp (force-
#    included by the root CMakeLists) backfills them. Don't remove it.
#  - No system SDL3 on Bullseye: the vendor provider builds SDL 3.5.0 from
#    source (source tree at ~/SDL, fetched as a fallback).
#  - borealis::update needs libcurl dev headers: apt install libcurl4-openssl-dev
#  - nod (disc images) builds Rust via Corrosion: rustup default stable
#    (rustup is already installed; just select the toolchain once).
set -e

BUILD=build/linux-clang-relwithdebinfo

# The pre-rebase build dir's cache is stale (old compiler, old symgen); start clean.
if [ -f "$BUILD/CMakeCache.txt" ] && ! grep -q 'clang++-19' "$BUILD/CMakeCache.txt"; then
    echo "=== build.sh: stale pre-rebase cache found, wiping $BUILD"
    rm -rf "$BUILD"
fi

if [ ! -f "$BUILD/CMakeCache.txt" ]; then
    cmake -B "$BUILD" -G Ninja \
        -DCMAKE_C_COMPILER=clang-19 \
        -DCMAKE_CXX_COMPILER=clang++-19 \
        -DCMAKE_BUILD_TYPE=RelWithDebInfo \
        -DDUSK_ENABLE_CODE_MODS=ON \
        -DAURORA_SDL3_PROVIDER=vendor
fi

cmake --build "$BUILD" -j"$(nproc)"
