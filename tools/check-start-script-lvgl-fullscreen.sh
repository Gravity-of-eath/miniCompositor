#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_SH="$ROOT/build.sh"

missing=0

if grep -q 'elif \[ -x "\\$HERE/bin/demo-fullscreen" \]; then' "$BUILD_SH"; then
    echo "start.sh launches demo-fullscreen only as an awtk-demo fallback" >&2
    missing=1
fi

full_line="$(grep -n 'launch /tmp/mc-dashboard.log' "$BUILD_SH" | head -n1 | cut -d: -f1 || true)"
awtk_line="$(grep -n 'launch /tmp/mc-awtk.log' "$BUILD_SH" | head -n1 | cut -d: -f1 || true)"

if [[ -z "$full_line" ]]; then
    echo "start.sh does not launch LVGL demo-fullscreen" >&2
    missing=1
fi

if [[ -n "$full_line" && -n "$awtk_line" && "$full_line" -gt "$awtk_line" ]]; then
    echo "start.sh starts awtk-demo before LVGL demo-fullscreen" >&2
    missing=1
fi

if ! grep -q 'MC_START_AWTK' "$BUILD_SH"; then
    echo "start.sh does not gate optional awtk-demo autostart with MC_START_AWTK" >&2
    missing=1
fi

if ! grep -q 'SCRIPT_DIR=' "$BUILD_SH" || \
   ! grep -q '\[ -d "\\$SCRIPT_DIR/bin" \]' "$BUILD_SH"; then
    echo "start.sh does not resolve HERE correctly when deployed as /data/mc_stack/start.sh" >&2
    missing=1
fi

if grep -q 'demo-popup .*--w 360' "$BUILD_SH"; then
    echo "start.sh launches demo-popup with a non-64-byte-aligned BGRA stride" >&2
    missing=1
fi

if ! grep -q 'demo-popup .*--w 384' "$BUILD_SH"; then
    echo "start.sh does not use the T507 EGL-safe popup width" >&2
    missing=1
fi

if [[ "$missing" -ne 0 ]]; then
    exit 1
fi

echo "start.sh defaults to LVGL fullscreen before optional AWTK"
