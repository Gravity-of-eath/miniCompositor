#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EGL_BACKEND="$ROOT/compositor/backend_egl.c"

missing=0

if ! grep -q 'DMA_BUF_IOCTL_SYNC' "$EGL_BACKEND"; then
    echo "backend_egl.c does not define/use DMA_BUF_IOCTL_SYNC" >&2
    missing=1
fi

if ! grep -q 'egl_cache_flush' "$EGL_BACKEND"; then
    echo "backend_egl.c does not provide an EGL cache flush helper" >&2
    missing=1
fi

if ! awk '
    /static int egl_upload_cpu_texture/ { in_upload = 1 }
    in_upload && /egl_cache_flush/ { found = 1 }
    in_upload && /^}/ { in_upload = 0 }
    END { exit found ? 0 : 1 }
' "$EGL_BACKEND"; then
    echo "EGL texture prepare path does not flush client dma-buf before GL sampling" >&2
    missing=1
fi

if ! awk '
    /static void egl_draw_surface/ { in_draw = 1 }
    in_draw && /egl_upload_cpu_texture/ { found = 1 }
    in_draw && /^}/ { in_draw = 0 }
    END { exit found ? 0 : 1 }
' "$EGL_BACKEND"; then
    echo "egl_draw_surface() does not prepare textures before GL sampling" >&2
    missing=1
fi

if [[ "$missing" -ne 0 ]]; then
    exit 1
fi

echo "backend_egl flushes client dma-buf before GL sampling"
