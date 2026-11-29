# gdb -p PID -batch -x allocsites.gdb.py   (env ALLOC_SECS, ALLOC_MIN)
# Counts bytes of fresh mimalloc pages for blocks >= ALLOC_MIN by the first libSceAgcDriver /
# recompiler frames of the caller, for ALLOC_SECS seconds, then detaches.
import gdb, os, time, collections, threading

secs = float(os.environ.get('ALLOC_SECS', '60'))
minimum = int(os.environ.get('ALLOC_MIN', str(256 * 1024)))
sites = collections.Counter(); counts = collections.Counter()
gdb.execute('set pagination off'); gdb.execute('set print thread-events off')
gdb.execute('set confirm off')

class Fresh(gdb.Breakpoint):
    def stop(self):
        try:
            size = int(gdb.parse_and_eval('$rdx'))
        except gdb.error:
            return False
        if size < minimum or size > (1 << 36):
            return False
        frame = gdb.newest_frame(); names = []
        depth = 0
        while frame is not None and depth < 24 and len(names) < 3:
            name = frame.name() or ''
            if name and not name.startswith(('mi_', '_mi_', 'operator new', 'std::', '__gnu_cxx', 'malloc', 'calloc', 'realloc')):
                names.append(name.split('(')[0][-90:])
            frame = frame.older(); depth += 1
        key = ' <- '.join(names) or '?'
        sites[key] += size; counts[key] += 1
        return False

Fresh('mi_page_fresh_alloc', internal=True)
start = time.time()
def stopper():
    time.sleep(secs)
    gdb.post_event(lambda: gdb.execute('interrupt'))
threading.Thread(target=stopper, daemon=True).start()
gdb.execute('continue')
print(f'fresh pages for blocks >= {minimum} bytes over {time.time()-start:.0f} s:')
for key, total in sites.most_common(30):
    print(f'{total/1048576:10.1f} MiB {counts[key]:7d}x  {key}')
gdb.execute('detach')
