#!/usr/bin/env python3
"""threads.py PID SECS: per-thread user/system CPU and the most common wait channels over SECS."""
import os, sys, time, collections
pid, secs = int(sys.argv[1]), float(sys.argv[2])
hz = os.sysconf('SC_CLK_TCK')
def snap():
    out = {}
    for tid in os.listdir(f'/proc/{pid}/task'):
        try:
            stat = open(f'/proc/{pid}/task/{tid}/stat').read()
            comm = stat[stat.index('(')+1:stat.rindex(')')]
            f = stat[stat.rindex(')')+2:].split()
            out[tid] = (comm, int(f[11]), int(f[12]))
        except OSError: pass
    return out
waits = collections.defaultdict(collections.Counter)
a = snap(); t0 = time.time(); n = 0
while time.time() - t0 < secs:
    for tid in list(a):
        try:
            st = open(f'/proc/{pid}/task/{tid}/stat').read().rsplit(')', 1)[1].split()[0]
            wc = open(f'/proc/{pid}/task/{tid}/wchan').read() or '-'
            waits[tid][st + ':' + wc] += 1
        except OSError: pass
    n += 1; time.sleep(0.05)
b = snap(); dt = time.time() - t0
rows = []
for tid, (comm, u, s) in b.items():
    if tid in a:
        du, ds = (u - a[tid][1]) / hz / dt, (s - a[tid][2]) / hz / dt
        rows.append((du + ds, tid, comm, du, ds))
rows.sort(reverse=True)
tu = sum(r[3] for r in rows); ts = sum(r[4] for r in rows)
print(f'{dt:.0f}s, all threads: user {tu*100:.0f}% sys {ts*100:.0f}% of one core')
for tot, tid, comm, du, ds in rows[:14]:
    top = ', '.join(f'{k} {v*100//n}%' for k, v in waits[tid].most_common(3))
    print(f'{tid:>8} {comm:16} user {du*100:5.1f}% sys {ds*100:5.1f}%  | {top}')
