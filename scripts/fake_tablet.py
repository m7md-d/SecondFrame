#!/usr/bin/env python3
"""Fake tablet: sends HELLO, prints CONFIGURE, counts VIDEO packets for a few seconds."""
import json, socket, struct, sys, time

host = sys.argv[1] if len(sys.argv) > 1 else "127.0.0.1"
s = socket.create_connection((host, 38400), timeout=10)
hello = json.dumps({"version": 1, "name": "Test Tablet", "deviceId": "test", "width": 2560, "height": 1600,
                    "refreshRate": 120.0, "xdpi": 274, "ydpi": 274, "codecs": ["hevc", "avc"], "transport": "usb"}).encode()
s.sendall(struct.pack(">BI", 1, len(hello)) + hello)

def recv(n):
    b = b""
    while len(b) < n:
        c = s.recv(n - len(b))
        if not c: raise EOFError
        b += c
    return b

t_end = time.time() + float(sys.argv[2] if len(sys.argv) > 2 else 6)
frames = keys = configs = total = 0
while time.time() < t_end:
    try:
        t, n = struct.unpack(">BI", recv(5))
    except socket.timeout:
        break
    p = recv(n)
    if t == 2:
        print("CONFIGURE", p.decode())
    elif t == 3:
        flags = p[0]
        if flags & 1: configs += 1
        else:
            frames += 1
            keys += bool(flags & 2)
        total += n
print(f"video frames={frames} keyframes={keys} configs={configs} bytes={total}")
