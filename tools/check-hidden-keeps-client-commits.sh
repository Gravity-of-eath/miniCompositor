#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
AWTK_MC="$ROOT/deps_source/T507/awtk/awtk-linux-fb/awtk-port/egl_devices/mc/egl_devices.c"
AWTK_INPUT="$ROOT/deps_source/T507/awtk/awtk-linux-fb/awtk-port/input_thread/input_thread_mc.c"
LVGL_FS="$ROOT/examples/demo-fullscreen/main.c"
LVGL_POPUP="$ROOT/examples/demo-popup/main.c"
COMPOSE="$ROOT/compositor/compose.c"
TRANSPORT="$ROOT/compositor/transport.c"
SURFACE_H="$ROOT/compositor/surface.h"
LIBMC_H="$ROOT/libmc/include/mc.h"

missing=0

fail() {
    echo "check-hidden-keeps-client-commits: $*" >&2
    missing=1
}

test -f "$AWTK_MC" || fail "missing $AWTK_MC"
test -f "$AWTK_INPUT" || fail "missing $AWTK_INPUT"
test -f "$LVGL_FS" || fail "missing $LVGL_FS"
test -f "$LVGL_POPUP" || fail "missing $LVGL_POPUP"
test -f "$COMPOSE" || fail "missing $COMPOSE"
test -f "$TRANSPORT" || fail "missing $TRANSPORT"
test -f "$SURFACE_H" || fail "missing $SURFACE_H"
test -f "$LIBMC_H" || fail "missing $LIBMC_H"

AWTK_SWAP="$(
    awk '
        /ret_t egl_devices_swap_buffers\(void \*opaque\)/ { in_body = 1 }
        in_body { print }
        in_body && /^}/ { exit }
    ' "$AWTK_MC"
)"

if printf '%s\n' "$AWTK_SWAP" | grep -q 'g_hidden && !g_pending_show'; then
    fail "AWTK mc swap still has a hidden-only fast return that skips commit"
fi

if printf '%s\n' "$AWTK_SWAP" | grep -q '200 \* 1000 \* 1000'; then
    fail "AWTK mc swap still throttles hidden rendering to 5Hz"
fi

if ! printf '%s\n' "$AWTK_SWAP" | grep -q 'mc_surface_commit_idx'; then
    fail "AWTK mc swap no longer commits rendered frames"
fi

AWTK_SHOW="$(
    awk '
        /^void lcd_linux_mc_show\(void\)/ { in_body = 1 }
        in_body { print }
        in_body && /^}/ { exit }
    ' "$AWTK_MC"
)"

if ! printf '%s\n' "$AWTK_SHOW" | grep -q 'g_has_committed'; then
    fail "AWTK mc show must distinguish first-frame show from already-committed hidden show"
fi

if ! printf '%s\n' "$AWTK_SHOW" | grep -q 'mc_surface_show'; then
    fail "AWTK mc show should reveal immediately once a committed frame exists"
fi

if ! printf '%s\n' "$AWTK_SHOW" | grep -q 'g_pending_show = 1'; then
    fail "AWTK mc show should still defer before the first committed frame to avoid white startup"
fi

if grep -q 'HIDDEN (paused)' "$AWTK_INPUT"; then
    fail "AWTK lifecycle log still says hidden pauses rendering"
fi

check_lvgl_demo_loop() {
    local file="$1"
    local label="$2"
    local loop
    loop="$(
        awk '
            /while \(s_running\)/ { in_loop = 1 }
            in_loop { print }
            in_loop && /^    }$/ { exit }
        ' "$file"
    )"

    if printf '%s\n' "$loop" | grep -q 'if (!g_hidden)'; then
        fail "$label still branches around its render/tick loop when hidden"
    fi

    if printf '%s\n' "$loop" | grep -q '200 \* 1000 \* 1000'; then
        fail "$label still throttles hidden rendering to 5Hz"
    fi

    if ! printf '%s\n' "$loop" | grep -q 'lv_timer_handler()'; then
        fail "$label loop no longer pumps LVGL"
    fi
}

check_lvgl_demo_loop "$LVGL_FS" "demo-fullscreen"
check_lvgl_demo_loop "$LVGL_POPUP" "demo-popup"

if ! grep -q 'mc_surface_latch_pending' "$SURFACE_H"; then
    fail "compositor surface API does not expose a pending-buffer latch helper"
fi

if grep -q '停止渲染和输入分发' "$LIBMC_H"; then
    fail "libmc public hide API comment still documents the old stop-rendering semantics"
fi

if ! grep -q 'mc_surface_latch_pending' "$COMPOSE"; then
    fail "compose paths do not use the shared pending-buffer latch helper"
fi

if ! awk '
    /static int handle_commit/ { in_commit = 1 }
    in_commit && /client_hidden|occluded/ { saw_hidden_check = 1 }
    in_commit && /mc_surface_latch_pending/ { saw_latch = 1 }
    in_commit && /s->compose_needed = 1/ { saw_compose_needed = 1 }
    in_commit && /^}/ { in_commit = 0 }
    END { exit (saw_hidden_check && saw_latch && saw_compose_needed) ? 0 : 1 }
' "$TRANSPORT"; then
    fail "handle_commit must latch hidden/occluded commits without requiring FB compose"
fi

if [[ "$missing" -ne 0 ]]; then
    exit 1
fi

echo "hidden surfaces keep client commit cadence while MC skips FB composition"
