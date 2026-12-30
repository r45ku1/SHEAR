#!/usr/bin/env python3
"""slow.py <times slower> <program> <arguments>...: runs a program as on a slower machine.

The program, which this script starts itself, is stopped and let on again in turns: 8 ms on, then off for as long
as the factor asks. The clock goes on, so its timers and the blocks do not slow down with it."""
import signal, subprocess, sys, time

factor, on = float(sys.argv[1]), 0.008
child = subprocess.Popen(sys.argv[2:])
off = on * (factor - 1)
while child.poll() is None:
    time.sleep(on)
    if child.poll() is None:
        child.send_signal(signal.SIGSTOP)
        time.sleep(off)
        child.send_signal(signal.SIGCONT)
sys.exit(child.returncode)
