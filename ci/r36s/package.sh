#!/usr/bin/env bash
# Host-side (arm64): assemble the PortMaster zip from the build tree and run release gates.
# Usage: package.sh <build-dir> [out-dir]     (build-dir contains dusklight.ship)
set -euo pipefail
BUILD="${1:?usage: package.sh <build-dir> [out-dir]}"
OUT="${2:-artifacts}"
TPL="$(cd "$(dirname "$0")/../.." && pwd)/packaging/r36s"
SRCROOT="$(cd "$(dirname "$0")/../.." && pwd)"
STAGE="$(mktemp -d)"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"

BIN="$BUILD/dusklight.ship"
[ -f "$BIN" ] || { echo "FAIL: $BIN missing (build target dusklight-ship)"; ls -la "$BUILD" | head -30; exit 1; }
RES="$SRCROOT/res"; [ -d "$RES" ] || RES="$BUILD/res"
[ -d "$RES" ] || { echo "FAIL: res/ not found"; exit 1; }

cp -a "$TPL/Dusklight.sh" "$STAGE/Dusklight.sh"
cp -a "$TPL/dusklight" "$STAGE/dusklight"
# dusklight.ship is already stripped AND carries the embedded symbol manifest. NEVER strip it again:
# that breaks PT_PHDR (p_vaddr == p_offset) and the binary fails to load on the vendor kernels.
cp "$BIN" "$STAGE/dusklight/dusklight.aarch64"
cp -a "$RES" "$STAGE/dusklight/res"
chmod +x "$STAGE/Dusklight.sh" "$STAGE/dusklight/dusklight.aarch64"
B="$STAGE/dusklight/dusklight.aarch64"; SHIM="$STAGE/dusklight/libs.aarch64/libSDL3.so.0"

echo "== gate 1: architecture"
file "$B" | tee /dev/stderr | grep -q "ARM aarch64" || { echo "FAIL: not aarch64"; exit 1; }

echo "== gate 2: glibc <= 2.31"
MAXG="$(readelf -V "$B" | grep -oE 'GLIBC_[0-9.]+' | sed 's/GLIBC_//' | sort -V | tail -1)"
echo "max GLIBC required: $MAXG"
[ "$(printf '%s\n2.31\n' "$MAXG" | sort -V | tail -1)" = "2.31" ] || { echo "FAIL: needs glibc $MAXG"; exit 1; }

echo "== gate 3: every SDL_* import exists in the bundled shim"
MISSING="$(comm -13 <(nm -D --defined-only "$SHIM" | awk '{print $3}' | sed 's/@.*//' | sort -u) \
                    <(nm -D --undefined-only "$B" | awk '{print $2}' | sed 's/@.*//' | grep '^SDL_' | sort -u))"
[ -z "$MISSING" ] || { echo "FAIL: shim lacks:"; echo "$MISSING"; exit 1; }

echo "== gate 4: PT_PHDR p_vaddr == p_offset (symbol-manifest embed intact, binary not re-stripped)"
read -r POFF PVADDR < <(readelf -lW "$B" | awk '$1=="PHDR"{print $2, $3; exit}')
echo "PHDR offset=$POFF vaddr=$PVADDR"
[ "$(printf '%d' "$POFF")" -eq "$(printf '%d' "$PVADDR")" ] || { echo "FAIL: PT_PHDR offset != vaddr"; exit 1; }

echo "== NEEDED libs (informational)"
readelf -d "$B" | grep NEEDED

( cd "$STAGE" && zip -qr9 "$OUT/dusklight.zip" Dusklight.sh dusklight )
( cd "$OUT" && sha256sum dusklight.zip | tee dusklight.zip.sha256 )
ls -la "$OUT"
