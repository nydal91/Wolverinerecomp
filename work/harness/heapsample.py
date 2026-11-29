#!/usr/bin/env python3
"""heapsample.py PID [SAMPLES]: classify resident private anonymous pages of PID.

Reads /proc/PID/smaps for anonymous private mappings, picks random resident pages via
/proc/PID/pagemap (swapped pages are skipped, so sampling never swaps anything in) and
classifies their contents. Prints per-class estimates scaled to the resident total.
Needs ptrace access (run as the same user with ptrace_scope 0 or via PR_SET_PTRACER).
"""
import os, random, struct, sys, collections, math

PAGE = 4096
pid = int(sys.argv[1]); samples = int(sys.argv[2]) if len(sys.argv) > 2 else 20000

maps = []
cur = None
for line in open(f'/proc/{pid}/smaps'):
    parts = line.split()
    if '-' in parts[0] and len(parts) >= 5 and ':' not in parts[0]:
        lo, hi = (int(x, 16) for x in parts[0].split('-'))
        name = parts[5] if len(parts) > 5 else ''
        cur = {'lo': lo, 'hi': hi, 'perm': parts[1], 'name': name, 'anon': 0, 'swap': 0, 'rss': 0}
        maps.append(cur)
    elif cur is not None and parts[0] in ('Anonymous:', 'Swap:', 'Rss:'):
        cur[{'Anonymous:': 'anon', 'Swap:': 'swap', 'Rss:': 'rss'}[parts[0]]] = int(parts[1]) * 1024

kinds = collections.Counter()
for m in maps:
    key = m['name'] if m['name'] else '[anon]'
    if key.startswith('/'): key = os.path.basename(key)
    kinds[(key, 'rss')] += m['rss']; kinds[(key, 'anon')] += m['anon']; kinds[(key, 'swap')] += m['swap']
print('mappings by name (MiB rss / anon / swap), top 15:')
names = sorted({k for k, _ in kinds}, key=lambda k: -(kinds[(k, 'anon')] + kinds[(k, 'swap')]))
for n in names[:15]:
    print(f'  {n[:40]:40s} {kinds[(n,"rss")]>>20:7d} {kinds[(n,"anon")]>>20:7d} {kinds[(n,"swap")]>>20:7d}')

heap = [m for m in maps if m['anon'] > 0 and 'w' in m['perm'] and not m['name'].startswith('/dev')]
total_anon = sum(m['anon'] for m in heap)
weights = [m['hi'] - m['lo'] for m in heap]
pagemap = open(f'/proc/{pid}/pagemap', 'rb'); mem = open(f'/proc/{pid}/mem', 'rb')

def classify(b):
    if b.count(0) == PAGE: return 'zero'
    words = struct.unpack('<1024I', b)
    if len(set(words)) <= 4: return 'repeated word'
    zeros = b.count(0)
    floats = 0
    for w in words[::8]:
        e = (w >> 23) & 0xff
        if 100 < e < 150: floats += 1
    if floats >= 100: return 'float-like'
    hist = collections.Counter(b)
    ent = -sum(c / PAGE * math.log2(c / PAGE) for c in hist.values())
    if zeros > PAGE * 0.6: return 'mostly zero'
    if ent > 7.0: return 'high entropy (BC/compressed)'
    # pointers: 8-byte values in the user canonical range
    ptrs = sum(1 for q in struct.unpack('<512Q', b) if 0x10000 <= q < 0x7fffffffffff and (q >> 40) in (0x55, 0x56, 0x7f, 0x7e, 0x7d))
    if ptrs > 64: return 'pointer-rich (structs)'
    return 'other'

classes = collections.Counter(); hit = 0; tries = 0
while hit < samples and tries < samples * 20:
    tries += 1
    m = random.choices(heap, weights)[0]
    addr = random.randrange(m['lo'], m['hi'], PAGE)
    pagemap.seek(addr // PAGE * 8)
    entry = struct.unpack('<Q', pagemap.read(8))[0]
    if not (entry >> 63) & 1: continue  # not present in RAM (swapped or untouched)
    try:
        mem.seek(addr); b = mem.read(PAGE)
    except OSError:
        continue
    classes[classify(b)] += 1; hit += 1
resident = sum(m['rss'] for m in heap)
print(f'private writable anon: rss {resident>>20} MiB, anon {total_anon>>20} MiB, swap {sum(m["swap"] for m in heap)>>20} MiB; {hit} resident pages sampled')
for k, v in classes.most_common():
    print(f'  {k:32s} {100*v/hit:5.1f}%  ~{int(resident*v/hit)>>20} MiB of resident')
