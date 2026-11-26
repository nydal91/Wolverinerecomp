#!/usr/bin/env bash
# usage: long-run.sh SECS OUTDIR ; memory guard, screenshots, cross presses, perf in gameplay
SECS=${1:-1800}; OUT=$(realpath -m "$2"); PRESS_FROM=${PRESS_FROM:-420}; PRESS_TO=${PRESS_TO:-1100}
R=/run/media/eirik/1300gb/recomps/wolverine
mkdir -p $OUT/telemetry /tmp/opencode
export APS5_VIDEOOUT_TELEMETRY_DIR=$OUT/telemetry
rm -f $R/work/pad-input
bash $R/work/harness/run-ptrace.sh > $OUT/run.out 2>&1 &
sleep 5
P=$(pgrep -x wolverine.elf | head -1); echo "pid $P" > $OUT/info
t0=$(date +%s); low=0; last=0
while kill -0 $P 2>/dev/null; do
  read anon swap < <(awk '/RssAnon/ {a=int($2/1024)} /VmSwap/ {v=int($2/1024)} END {print a, v}' /proc/$P/status)
  avail=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)
  t=$(($(date +%s)-t0)); echo "$t $anon $swap $avail" >> $OUT/mem
  [ $((t % 60)) -lt 2 ] && touch /tmp/opencode/shot-trigger
  if [ $avail -lt 150 ]; then low=$((low+2)); else low=0; fi
  [ $low -ge 30 ] && { echo "guard: low avail at $t" >> $OUT/info; kill -9 $P; }
  [ $((anon+swap)) -gt 14000 ] && { echo "guard: game mem at $t" >> $OUT/info; kill -9 $P; }
  if [ $t -ge $PRESS_FROM ] && [ $t -le $PRESS_TO ] && [ $((t-last)) -ge 8 ]; then
    python3 -I $R/AnyPS5/tools/pad_input.py $R/work/pad-input cross --hold-ms 5000 >/dev/null 2>&1; last=$t
  fi
  if [ $((t % 300)) -lt 2 ] && [ $t -ge 600 ]; then
    perf record -o $OUT/perf-$t.data -F 499 -e cycles:u -p $P -- sleep 20 >/dev/null 2>&1 &
  fi
  [ $t -ge $SECS ] && { echo timeout >> $OUT/info; kill -9 $P; }
  sleep 2
done
echo ended $t >> $OUT/info
