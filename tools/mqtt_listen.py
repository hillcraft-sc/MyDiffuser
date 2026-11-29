#!/usr/bin/env python3
"""Minimal MQTT 3.1.1 listener (standard library only).
Usage: mqtt_listen.py <config.local.env> [baseline_seconds] [total_seconds]
Subscribes to '#'. Topics seen during the baseline period (retained messages and existing devices) are only counted;
afterwards, only NEW topics are printed with their payloads. Credentials are never printed."""
import socket, struct, sys, time

def env(path):
    d = {}
    for l in open(path):
        l = l.strip()
        if l and not l.startswith('#') and '=' in l:
            k, v = l.split('=', 1); d[k] = v
    return d

def s(b): return struct.pack('>H', len(b)) + b
def varlen(n):
    out = b''
    while True:
        b = n % 128; n //= 128
        out += bytes([b | (128 if n else 0)])
        if not n: return out
def pkt(t, body): return bytes([t]) + varlen(len(body)) + body

def read_packet(sock):
    h = sock.recv(1)
    if not h: raise EOFError
    mult, n = 1, 0
    while True:
        b = sock.recv(1)[0]; n += (b & 127) * mult
        if not b & 128: break
        mult *= 128
    body = b''
    while len(body) < n: body += sock.recv(n - len(body))
    return h[0], body

c = env(sys.argv[1]); base = int(sys.argv[2]) if len(sys.argv) > 2 else 10; total = int(sys.argv[3]) if len(sys.argv) > 3 else 120
sock = socket.create_connection((c['MQTT_HOST'], int(c.get('MQTT_PORT', 1883))), timeout=5)
body = s(b'MQTT') + bytes([4, 0xC2, 0, 60]) + s(b'aroma-listener') + s(c['MQTT_USER'].encode()) + s(c['MQTT_PASSWORD'].encode())
sock.sendall(pkt(0x10, body))
t, b = read_packet(sock)
if t != 0x20 or b[1] != 0: print("broker refused connection, code", b[1] if len(b) > 1 else '?'); sys.exit(1)
sock.sendall(pkt(0x82, struct.pack('>H', 1) + s(b'#') + b'\x00'))
print(f"connected; baseline for {base}s, then showing only new topics for {total - base}s")
start = time.time(); seen = set(); last_ping = start
sock.settimeout(1)
while time.time() - start < total:
    if time.time() - last_ping > 30: sock.sendall(b'\xc0\x00'); last_ping = time.time()
    try: t, b = read_packet(sock)
    except socket.timeout: continue
    if t >> 4 != 3: continue
    tl = struct.unpack('>H', b[:2])[0]; topic = b[2:2+tl].decode(errors='replace'); off = 2 + tl
    if (t >> 1) & 3: off += 2
    payload = b[off:]
    el = time.time() - start
    if topic in seen and el < base: continue
    if el < base: seen.add(topic); continue
    if topic in seen: continue
    seen.add(topic)
    try: text = payload.decode('utf-8')
    except UnicodeDecodeError: text = None
    if text is not None and len(payload) <= 300 and text.isprintable(): show = text
    else: show = f"<binary or large payload, not shown>"
    if topic.startswith('ring/'): continue   # another system's topics: skip entirely
    print(f"[{el:5.1f}s] NEW {topic}  ({len(payload)}B) {show}")
print("baseline topics:", len([x for x in seen]), "done")
