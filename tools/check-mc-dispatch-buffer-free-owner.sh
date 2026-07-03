#!/usr/bin/env sh
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SURFACE_C="$ROOT/libmc/src/surface.c"
INPUT_MC_C="$ROOT/deps_source/T507/awtk/awtk-linux-fb/awtk-port/input_thread/input_thread_mc.c"

fail() {
  echo "check-mc-dispatch-buffer-free-owner: $*" >&2
  exit 1
}

test -f "$SURFACE_C" || fail "missing $SURFACE_C"
test -f "$INPUT_MC_C" || fail "missing $INPUT_MC_C"

if ! grep -q "mc_dispatch(mc, &ev, 0)" "$INPUT_MC_C"; then
  fail "AWTK MC input thread no longer uses non-blocking mc_dispatch; re-check this regression"
fi

if ! grep -q "mc_ctx_t \\*mc = lcd_linux_mc_get_ctx()" "$INPUT_MC_C"; then
  fail "AWTK MC input thread no longer shares the render mc_ctx_t; re-check this regression"
fi

MC_DISPATCH_BODY="$(
  awk '
    /^int mc_dispatch\(mc_ctx_t \*c, mc_event_t \*out, int timeout_ms\)/ { in_body = 1 }
    in_body { print }
    in_body && /^}/ { exit }
  ' "$SURFACE_C"
)"

test -n "$MC_DISPATCH_BODY" || fail "could not locate mc_dispatch body"

printf '%s\n' "$MC_DISPATCH_BODY" | grep -q "drain_event_fd" &&
  fail "mc_dispatch must not drain surface buffer-free eventfd; render acquire/wait owns it"

printf '%s\n' "$MC_DISPATCH_BODY" | grep -iq "buffer-free eventfd" ||
  fail "mc_dispatch should document why it does not drain surface buffer-free eventfd"

echo "mc_dispatch leaves buffer-free eventfd ownership to render acquire/wait"
