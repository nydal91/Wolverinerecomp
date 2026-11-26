#!/usr/bin/env bash
# Timed boot test: run the port for TEST_SECONDS (default 180), grab F12
# screenshots along the way, optionally press Cross at PRESS_CROSS_AT seconds.
# Uses SDL_VIDEODRIVER=x11 so xdotool can drive the window under XWayland.
# Usage: Tools/boot-test.sh [seconds]
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
G="$ROOT/game"
SECS="${1:-${TEST_SECONDS:-180}}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="$ROOT/Logs/boot-$STAMP"
mkdir -p "$OUT"

export SDL_VIDEODRIVER=x11
export APS5_OUTPUT_RESOLUTION="${APS5_OUTPUT_RESOLUTION:-1920x1080}"
export APS5_GAME_MODE=auto
# Default pinned-import budget (3920 MiB here) is too small for this title;
# refused imports fall back to copies whose GPU write-back fails.
export APS5_HOST_IMPORT_MIB="${APS5_HOST_IMPORT_MIB:-6000}"
export APS5_PAD_INPUT_FILE="$ROOT/work/pad-input"
export ANYPS5_SCREENSHOTS="$OUT/shots"
mkdir -p "$ANYPS5_SCREENSHOTS" "$ROOT/work"
rm -f "$APS5_PAD_INPUT_FILE"

cd "$G"
./wolverine.elf ${WOLVERINE_ARGS:-} > "$OUT/stdout.log" 2>&1 &
PID=$!
echo "pid=$PID secs=$SECS out=$OUT"

shot() {
    local wid
    wid="$(xdotool search --name 'Wolverine' 2>/dev/null | head -1)"
    [ -n "$wid" ] || wid="$(xdotool search --name 'AnyPS5' 2>/dev/null | head -1)"
    if [ -n "$wid" ]; then
        xdotool windowactivate --sync "$wid" 2>/dev/null
        # XTEST (no --window): SDL ignores XSendEvent key presses.
        xdotool key F12 2>/dev/null
        sleep 2
    fi
}

CROSS_AT="${PRESS_CROSS_AT:-0}"
elapsed=0
while [ "$elapsed" -lt "$SECS" ]; do
    kill -0 "$PID" 2>/dev/null || { echo "process exited at ${elapsed}s"; break; }
    sleep 10
    elapsed=$((elapsed + 10))
    if [ "$CROSS_AT" -gt 0 ] && [ "$elapsed" -ge "$CROSS_AT" ]; then
        python3 "$ROOT/AnyPS5/tools/pad_input.py" "$APS5_PAD_INPUT_FILE" cross 2>/dev/null
        CROSS_AT=0
    fi
    if [ $((elapsed % 60)) -eq 0 ]; then shot; fi
done

if kill -0 "$PID" 2>/dev/null; then
    shot
    kill "$PID" 2>/dev/null
    sleep 3
    kill -9 "$PID" 2>/dev/null
fi
wait "$PID" 2>/dev/null
echo "exit=$?"
tail -5 "$OUT/stdout.log"
ls -la "$ANYPS5_SCREENSHOTS" 2>/dev/null
