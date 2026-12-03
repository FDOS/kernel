#!/usr/bin/env python3
"""Take QEMU screendumps when tests/compat/vga.c or ega.c say their picture
is up ("VGA: showing <tag>" on the debug port).

Usage: vgawatch.py debug.log monitor.sock prefix [tag...]   ->  prefix<tag>.ppm
(without tags: 16 and 32)"""
import socket
import sys
import time


def main():
    log, sock, prefix = sys.argv[1:4]
    tags = sys.argv[4:] or ["16", "32"]
    done = set()
    end = time.time() + 600
    while time.time() < end and len(done) < len(tags):
        try:
            text = open(log, "rb").read()
        except OSError:
            text = b""
        for bits in tags:
            if bits not in done and ("VGA: showing %s\r" % bits).encode() in text:
                time.sleep(1)           # the monitor draws about 30 times a second
                try:
                    s = socket.socket(socket.AF_UNIX)
                    s.connect(sock)
                    s.sendall(("screendump %s%s.ppm\n" % (prefix, bits)).encode())
                    time.sleep(0.8)
                    s.close()
                except OSError:
                    pass
                done.add(bits)
        time.sleep(0.2)
    return 0


if __name__ == "__main__":
    sys.exit(main())
