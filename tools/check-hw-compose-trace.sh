#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
COMPOSE="$ROOT/compositor/compose.c"

missing=0

if ! awk '
    /if \(be->hw_compose\)/ { in_hw = 1 }
    in_hw && /getenv\("MC_COMPOSE_TRACE"\)/ { found = 1 }
    in_hw && /^        return;/ { in_hw = 0 }
    END { exit found ? 0 : 1 }
' "$COMPOSE"; then
    echo "hw compose path does not honor MC_COMPOSE_TRACE" >&2
    missing=1
fi

if ! awk '
    /if \(be->hw_compose\)/ { in_hw = 1 }
    in_hw && /compose\(hw\):/ { found = 1 }
    in_hw && /^        return;/ { in_hw = 0 }
    END { exit found ? 0 : 1 }
' "$COMPOSE"; then
    echo "hw compose path does not emit compose(hw) trace lines" >&2
    missing=1
fi

if [[ "$missing" -ne 0 ]]; then
    exit 1
fi

echo "hw compose path emits MC_COMPOSE_TRACE diagnostics"
