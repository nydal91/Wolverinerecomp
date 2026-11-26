#!/usr/bin/env bash
# gdbsample.sh PID N OUT: N stacks of draw-commit + qworker threads
P=$1; N=$2; OUT=$3; : > $OUT
gdb -q -p $P -batch -ex 'set pagination off' -ex 'set print frame-arguments none' -ex "python
import gdb,time
for i in range($N):
  for t in gdb.selected_inferior().threads():
    if t.name and (t.name.startswith('draw-commit') or t.name.startswith('qworker')):
      t.switch(); print('@@ %d %s'%(i,t.name))
      try:
        f=gdb.newest_frame(); n=0
        while f and n<22: print('  ',(f.name() or hex(f.pc()))[:110]); f=f.older(); n+=1
      except gdb.error as e: print('  err',e)
  gdb.execute('set scheduler-locking off')
  if i+1<$N:
    import threading,os,signal
    threading.Timer(0.25,lambda: os.kill($P,signal.SIGSTOP)).start()
    gdb.execute('handle SIGSTOP stop nopass',to_string=True)
    gdb.execute('continue',to_string=True)
" > $OUT 2>&1
