#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="$ROOT/ports/lvgl/lv_port_mc.c"

missing=0

if ! grep -q 'lvgl8_flush_ready_without_autoclear' "$PORT"; then
    echo "lv_port_mc.c does not bypass LVGL8 screen_transp auto-clear on flush_ready" >&2
    missing=1
fi

if ! awk '
    /static void lvgl8_flush_ready_without_autoclear/ { in_helper = 1 }
    in_helper && /screen_transp/ { saw_screen_transp = 1 }
    in_helper && /lv_disp_flush_ready/ { saw_ready = 1 }
    in_helper && /^}/ { in_helper = 0 }
    END { exit (saw_screen_transp && saw_ready) ? 0 : 1 }
' "$PORT"; then
    echo "lvgl8 flush_ready helper does not temporarily disable screen_transp" >&2
    missing=1
fi

if ! grep -q 'lvgl8_prepare_next_draw_buffer' "$PORT"; then
    echo "lv_port_mc.c does not prepare the next zero-copy draw buffer before LVGL reuses it" >&2
    missing=1
fi

if ! awk '
    /static void lvgl8_prepare_next_draw_buffer/ { in_helper = 1 }
    in_helper && /mc_surface_wait_buf_free/ { saw_wait = 1 }
    in_helper && /memset\(g_buf_addr\[next_idx\]/ { saw_clear = 1 }
    in_helper && /^}/ { in_helper = 0 }
    END { exit (saw_wait && saw_clear) ? 0 : 1 }
' "$PORT"; then
    echo "next draw buffer is not waited free and cleared before reuse" >&2
    missing=1
fi

if ! awk '
    /static void mc_flush_cb/ { in_flush = 1 }
    in_flush && /lvgl8_prepare_next_draw_buffer\(idx\)/ { saw_prepare = 1 }
    in_flush && /lvgl8_flush_ready_without_autoclear\(drv\)/ { saw_ready = 1 }
    in_flush && /lv_disp_flush_ready\(drv\)/ { saw_direct_ready = 1 }
    in_flush && /^}/ { in_flush = 0 }
    END { exit (saw_prepare && saw_ready && !saw_direct_ready) ? 0 : 1 }
' "$PORT"; then
    echo "mc_flush_cb does not use the LVGL8 zero-copy safe flush sequence" >&2
    missing=1
fi

if [[ "$missing" -ne 0 ]]; then
    exit 1
fi

echo "LVGL8 port keeps zero-copy MC buffers alive until the compositor releases them"
