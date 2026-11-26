#!/usr/bin/env python3
import sys
pid = sys.argv[1]
big = []
memfd_rss = 0
memfd_n = 0
region = None
anon = 0
flags = ""
rss = 0
path = ""
def flush():
    global region, anon, flags, rss, path
    if region and anon > 51200:
        big.append((anon/1024.0, region, flags))
    if region and "memfd:" in path:
        pass
    region = None; anon = 0; flags = ""; rss = 0; path = ""
try:
    for line in open(f"/proc/{pid}/smaps"):
        if line[:1].isdigit() or (line[:1] in "abcdef" and "-" in line.split()[0]):
            flush()
            region = line.strip()
            parts = region.split()
            path = parts[-1] if len(parts) >= 6 else ""
            if "memfd:" in region:
                memfd_n += 1
        elif line.startswith("Anonymous:"):
            anon = int(line.split()[1])
        elif line.startswith("VmFlags:"):
            flags = line.split(":",1)[1].strip()
        elif line.startswith("Rss:"):
            rss = int(line.split()[1])
            if "memfd:" in region:
                memfd_rss += rss
    flush()
except (FileNotFoundError, ProcessLookupError, PermissionError):
    sys.exit(0)
for size, reg, fl in sorted(big, reverse=True):
    print(f"{size:8.1f} MiB  flags[{fl}]  {reg}")
print(f"MEMFD direct mappings: n={memfd_n} (RSS double-counts guest+host maps; use CSV shmem)")
