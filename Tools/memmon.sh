#!/usr/bin/env bash
set -u
R=/run/media/eirik/1300gb/recomps/wolverine
STAMP="$1"
CSV="$R/Logs/memmon-$STAMP.csv"
echo "t_s,mem_avail_mib,rss_anon_mib,rss_shmem_mib,swap_mib,gtt_used_mib" > "$CSV"
start=$(date +%s)
while :; do
  P=$(pgrep -x wolverine.elf | head -1)
  now=$(date +%s); t=$((now-start))
  avail=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)
  gtt=$(awk '{print int($1/1048576)}' /sys/class/drm/card1/device/mem_info_gtt_used 2>/dev/null)
  if [ -n "$P" ] && [ -r "/proc/$P/status" ]; then
    read anon shmem swap < <(awk '/RssAnon/ {a=int($2/1024)} /RssShmem/ {s=int($2/1024)} /VmSwap/ {v=int($2/1024)} END {print a, s, v}' /proc/$P/status)
    echo "$t,$avail,$anon,$shmem,$swap,$gtt" >> "$CSV"
    if [ $((t % 20)) -lt 3 ]; then
      python3 "$R/Tools/smaps-sample.py" "$P" > "$R/Logs/smaps-$STAMP-$t.txt" 2>/dev/null
    fi
  else
    echo "$t,$avail,,,,${gtt:-}" >> "$CSV"
    [ $t -gt 30 ] && break
  fi
  sleep 3
done
