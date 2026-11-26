#!/usr/bin/env python3
"""Exec a program with PR_SET_PTRACER_ANY so any same-user process may attach
gdb to it (Yama ptrace_scope=1 otherwise only allows ancestors). Debug aid for
hang analysis; not needed for normal play. Usage: ptrace-exec.py PROG [ARGS...]"""
import ctypes
import os
import sys

PR_SET_PTRACER = 0x59616D61
PR_SET_PTRACER_ANY = ctypes.c_ulong(-1).value

libc = ctypes.CDLL(None, use_errno=True)
if libc.prctl(PR_SET_PTRACER, PR_SET_PTRACER_ANY, 0, 0, 0) != 0:
    err = ctypes.get_errno()
    print(f"ptrace-exec: prctl(PR_SET_PTRACER_ANY) failed: errno {err}", file=sys.stderr)
os.execv(sys.argv[1], sys.argv[1:])
