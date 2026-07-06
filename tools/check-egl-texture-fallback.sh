#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EGL_BACKEND="$ROOT/compositor/backend_egl.c"

missing=0

if ! grep -q 'cpu_upload' "$EGL_BACKEND"; then
    echo "backend_egl.c does not mark textures that need CPU upload fallback" >&2
    missing=1
fi

if ! grep -q 'egl_create_cpu_upload_tex' "$EGL_BACKEND"; then
    echo "backend_egl.c does not create a GL texture fallback after EGLImage failure" >&2
    missing=1
fi

if ! grep -q 'egl_upload_cpu_texture' "$EGL_BACKEND"; then
    echo "backend_egl.c does not upload client pixels into fallback textures" >&2
    missing=1
fi

if ! grep -q 'glTexImage2D' "$EGL_BACKEND"; then
    echo "backend_egl.c does not allocate CPU upload textures" >&2
    missing=1
fi

if ! grep -q 'glTexSubImage2D' "$EGL_BACKEND"; then
    echo "backend_egl.c does not refresh CPU upload textures before drawing" >&2
    missing=1
fi

if ! grep -q 'content_gen' "$ROOT/compositor/surface.h" "$ROOT/compositor/surface.c" "$EGL_BACKEND"; then
    echo "backend_egl fallback upload is not keyed by committed buffer generation" >&2
    missing=1
fi

if ! grep -q 'uploaded_gen' "$EGL_BACKEND"; then
    echo "backend_egl fallback texture cache does not record uploaded generation" >&2
    missing=1
fi

if ! awk '
    /static int egl_upload_cpu_texture/ { in_upload = 1 }
    in_upload && /uploaded_gen == b->content_gen/ { found = 1 }
    in_upload && /^}/ { in_upload = 0 }
    END { exit found ? 0 : 1 }
' "$EGL_BACKEND"; then
    echo "egl_upload_cpu_texture() does not skip unchanged buffers" >&2
    missing=1
fi

if ! awk '
    /if \(img == EGL_NO_IMAGE_KHR\)/ { in_fail = 1 }
    in_fail && /egl_create_cpu_upload_tex/ { found = 1 }
    in_fail && /^    }/ { in_fail = 0 }
    END { exit found ? 0 : 1 }
' "$EGL_BACKEND"; then
    echo "eglCreateImage failure path does not fall back to a CPU upload texture" >&2
    missing=1
fi

if ! awk '
    /static void egl_draw_surface/ { in_draw = 1 }
    in_draw && /egl_upload_cpu_texture/ { found = 1 }
    in_draw && /^}/ { in_draw = 0 }
    END { exit found ? 0 : 1 }
' "$EGL_BACKEND"; then
    echo "egl_draw_surface() does not refresh fallback textures" >&2
    missing=1
fi

if [[ "$missing" -ne 0 ]]; then
    exit 1
fi

echo "backend_egl falls back to CPU texture upload when EGLImage import fails"
