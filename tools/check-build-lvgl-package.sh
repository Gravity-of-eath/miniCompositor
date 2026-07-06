#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/mc-build-lvgl-package.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

PROJECT="$TMP/project"
mkdir -p "$PROJECT"
cp "$ROOT/build.sh" "$PROJECT/build.sh"
chmod +x "$PROJECT/build.sh"

mkdir -p "$PROJECT/deps_libs/T507/lvgl"
mkdir -p "$PROJECT/deps_source/T507/lvgl-release-v8.1.0/src"
mkdir -p "$PROJECT/libmc/include"
mkdir -p "$PROJECT/common"
mkdir -p "$PROJECT/ports/lvgl"

: > "$PROJECT/deps_libs/T507/lvgl/liblvgl8.a"
: > "$PROJECT/deps_libs/T507/lvgl/lv_conf.h"
: > "$PROJECT/deps_source/T507/lvgl-release-v8.1.0/lvgl.h"
: > "$PROJECT/libmc/include/mc.h"
: > "$PROJECT/common/proto.h"
: > "$PROJECT/ports/lvgl/lv_port_mc.h"

FAKE_ENV="$TMP/t5sdk-env.sh"
cat > "$FAKE_ENV" <<'EOF'
export CC=cc
export AR=ar
EOF

FAKE_BIN="$TMP/bin"
mkdir -p "$FAKE_BIN"

cat > "$FAKE_BIN/make" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'make %s\n' "$*" >> "$MAKE_LOG"

if [[ "${1:-}" == "-C" ]]; then
    mkdir -p "$2"
    if [[ "$*" == *"clean"* ]]; then
        rm -f "$2/liblvgl8.a"
        exit 0
    fi
    : > "$2/liblvgl8.a"
    exit 0
fi

if [[ "$*" == *"clean"* ]]; then
    rm -rf build
    exit 0
fi

mkdir -p build

if [[ "$*" == *"demos"* ]]; then
    : > build/demo-fullscreen
    : > build/demo-popup
    : > build/toast-daemon
    exit 0
fi

: > build/mc-compositor
: > build/mc-fill-client
: > build/mc-bus-tool
: > build/mc-launcher
: > build/libmc.a
exit 0
EOF
chmod +x "$FAKE_BIN/make"

cat > "$FAKE_BIN/rsync" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$FAKE_BIN/rsync"

BUILD_LOG="$TMP/build.log"
MAKE_LOG="$TMP/make.log"
export MAKE_LOG

if ! PATH="$FAKE_BIN:$PATH" \
     SKIP_AWTK=1 \
     T5SDK_ENV="$FAKE_ENV" \
     "$PROJECT/build.sh" T507 >"$BUILD_LOG" 2>&1; then
    echo "build.sh failed" >&2
    echo "--- build log ---" >&2
    cat "$BUILD_LOG" >&2
    echo "--- make log ---" >&2
    cat "$MAKE_LOG" >&2
    exit 1
fi

missing=0
for bin in demo-fullscreen demo-popup toast-daemon; do
    if [[ ! -f "$PROJECT/output/T507/staging/bin/$bin" ]]; then
        echo "missing staged LVGL binary: $bin" >&2
        missing=1
    fi
done

if ! grep -q ' demos ' "$MAKE_LOG"; then
    echo "make demos was not invoked" >&2
    missing=1
fi

if ! grep -q -- '-C deps_libs/T507/lvgl' "$MAKE_LOG"; then
    echo "LVGL static library was not rebuilt from LVGL8 source" >&2
    missing=1
fi

if [[ "$missing" -ne 0 ]]; then
    echo "--- build log ---" >&2
    cat "$BUILD_LOG" >&2
    echo "--- make log ---" >&2
    cat "$MAKE_LOG" >&2
    echo "--- staged bin ---" >&2
    find "$PROJECT/output/T507/staging/bin" -maxdepth 1 -type f -printf '%f\n' 2>/dev/null | sort >&2
    exit 1
fi

echo "build.sh rebuilds LVGL8 and stages LVGL demos"
