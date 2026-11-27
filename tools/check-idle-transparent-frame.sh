#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/test-idle-transparent-compose"

cc -std=gnu99 -Wall -Wextra -Wno-unused-parameter \
    -I"$ROOT/common" \
    -I"$ROOT/compositor" \
    -I"$ROOT/libmc/include" \
    "$ROOT/tools/test-idle-transparent-compose.c" \
    "$ROOT/compositor/compose.c" \
    "$ROOT/compositor/accel_select.c" \
    "$ROOT/compositor/accel_cpu.c" \
    -o "$OUT"

"$OUT"
