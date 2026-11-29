#!/usr/bin/env python3
"""Stand-in MQTT 3.1.1 broker for discovering what an Aroma-Link diffuser says (standard library only).
Accepts any CONNECT, acknowledges SUBSCRIBE/PUBLISH, and logs everything the device sends.
It is NOT connected to any real broker and holds no credentials. Run it only on a trusted LAN while testing.
Usage: mqtt_standin.py [port]        (default 1883)
Optional: put lines "<topic> <payload>" into the file named by the STANDIN_SEND file argument to push a message
to the connected device (payload 'hex:a5aa...' sends raw bytes): mqtt_standin.py 1883 /path/to/outbox.txt"""
import os, socket, struct, sys, threading, time
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'bridge'))
import aroma_bus
STATE = {'cid': None, 'counter': 0}

def varlen(n):
    out = b''
    while True:
        b = n % 128; n //= 128
        out += bytes([b | (128 if n else 0)])
        if not n: return out
def read_exact(sock, n):
    buf = b''
    while len(buf) < n:
        c = sock.recv(n - len(buf))
        if not c: raise EOFError
        buf += c
    return buf
def read_packet(sock):
    first = read_exact(sock, 1)[0]; mult, n = 1, 0
    while True:
        b = read_exact(sock, 1)[0]; n += (b & 127) * mult
        if not b & 128: break
        mult *= 128
    return first, read_exact(sock, n)
def pstr(b, off):
    l = struct.unpack('>H', b[off:off+2])[0]
    return b[off+2:off+2+l], off + 2 + l
def log(msg): print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)
def show(p):
    try:
        t = p.decode()
        if t.isprintable(): return t
    except UnicodeDecodeError: pass
    return p.hex()

conns = []
def handle(sock, addr):
    conns.append(sock)
    try:
        while True:
            first, body = read_packet(sock); t = first >> 4
            if t == 1:
                name, off = pstr(body, 0); level, flags = body[off], body[off+1]; keep = struct.unpack('>H', body[off+2:off+4])[0]
                cid, _ = pstr(body, off + 4)
                STATE['cid'] = cid.decode(errors='replace')
                log(f"{addr[0]} CONNECT client_id={cid.decode(errors='replace')} level={level} flags={hex(flags)} keepalive={keep}s")
                sock.sendall(b'\x20\x02\x00\x00')
            elif t == 8:
                pid = body[:2]; off = 2; topics = []; granted = b''
                while off < len(body):
                    tp, off = pstr(body, off); q = body[off]; off += 1
                    topics.append(f"{tp.decode(errors='replace')} (qos{q})"); granted += bytes([min(q, 1)])
                log(f"{addr[0]} SUBSCRIBE " + ", ".join(topics))
                sock.sendall(bytes([0x90]) + varlen(2 + len(granted)) + pid + granted)
                after = os.environ.get('STANDIN_AFTER_SUBSCRIBE')   # "suffix=hexpayload": publish to <subscribed topic with + replaced by suffix>
                if after and topics:
                    suffix, _, hx = after.partition('=')
                    tb = topics[0].split(' (')[0].replace('+', suffix).encode(); pb = bytes.fromhex(hx)
                    sock.sendall(bytes([0x30]) + varlen(2 + len(tb) + len(pb)) + struct.pack('>H', len(tb)) + tb + pb)
                    log(f"SENT to device: {tb.decode()} {pb.hex()}")
            elif t == 3:
                q = (first >> 1) & 3; tl = struct.unpack('>H', body[:2])[0]; topic = body[2:2+tl].decode(errors='replace'); off = 2 + tl
                pid = body[off:off+2] if q else b''; off += 2 if q else 0
                dec = aroma_bus.decode(body[off:]) if topic.endswith('/bus') else None
                shown = (f"BUS {dec['cmd']}{dec['param']:02x} data={dec['data'].hex()} ok={dec['ok']}" if dec else show(body[off:])[:160])
                log(f"{addr[0]} PUBLISH {topic} (qos{q}) {shown}")
                if q == 1: sock.sendall(b'\x40\x02' + pid)
                elif q == 2: sock.sendall(b'\x50\x02' + pid)
            elif t == 6: sock.sendall(b'\x70\x02' + body[:2])
            elif t == 12: sock.sendall(b'\xd0\x00'); log(f"{addr[0]} PINGREQ")
            elif t == 14: log(f"{addr[0]} DISCONNECT"); break
            elif t == 10:
                log(f"{addr[0]} UNSUBSCRIBE"); sock.sendall(b'\xb0\x02' + body[:2])
            else: log(f"{addr[0]} packet type {t} {body.hex()[:80]}")
    except Exception as e:
        log(f"{addr[0]} connection ended ({type(e).__name__})")
    conns.remove(sock)
    try: sock.close()
    except Exception: pass

def outbox_watcher(path):
    pos = 0
    while True:
        time.sleep(1)
        if not os.path.exists(path): continue
        with open(path) as f:
            f.seek(pos); lines = f.readlines(); pos = f.tell()
        for l in lines:
            l = l.rstrip('\n')
            if not l.strip(): continue
            if l.startswith('@bus '):   # "@bus W 11 01"  /  "@bus R 25"  /  "@bus R 15 011f"
                f = l.split(); cid = STATE['cid']
                if not cid: log("no device connected yet"); continue
                STATE['counter'] += 1
                inner = aroma_bus.inner_frame(cid[-12:], f[1], int(f[2], 16), bytes.fromhex(f[3]) if len(f) > 3 else b'')
                topic = f"q/1/d/{cid}/bus"; l = topic + ' hex:' + aroma_bus.outer_message(inner, STATE['counter']).hex()
            topic, _, payload = l.partition(' ')
            tb = topic.encode(); pb = bytes.fromhex(payload[4:]) if payload.startswith('hex:') else payload.encode()
            pkt = bytes([0x30]) + varlen(2 + len(tb) + len(pb)) + struct.pack('>H', len(tb)) + tb + pb
            for c in list(conns):
                try: c.sendall(pkt); log(f"SENT to device: {topic} {payload}")
                except Exception: pass

if __name__ == '__main__':
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 1883
    if len(sys.argv) > 2: threading.Thread(target=outbox_watcher, args=(sys.argv[2],), daemon=True).start()
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); srv.bind(('0.0.0.0', port)); srv.listen(8)
    log(f"stand-in broker listening on :{port} (no upstream, no credentials)")
    while True:
        s, a = srv.accept(); threading.Thread(target=handle, args=(s, a), daemon=True).start()
