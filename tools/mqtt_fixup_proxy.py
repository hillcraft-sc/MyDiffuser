#!/usr/bin/env python3
"""MQTT fix-up proxy for Aroma-Link diffusers (standard library only).

The diffuser's CONNECT packet sets the password flag but not the username flag. That violates MQTT 3.1.1
and Mosquitto closes the connection ("password without username"). This proxy accepts the device,
sets the username flag and inserts a configured username, then relays everything to a real broker.

Usage: mqtt_fixup_proxy.py <config.local.env> [listen_port]
Config keys: DROP_PUBLISH_SUFFIXES=sys (comma list; swallow matching server->device messages), PASSTHROUGH=1 (relay untouched, no fixing), UPSTREAM_MQTT_HOST, UPSTREAM_MQTT_PORT (default 1883), MQTT_USER (username injected upstream),
             The proxy never supplies a password: the device's own password is passed through, so
             clients without the right one are still refused by the broker.
Logs the diffuser's CONNECT shape (never credentials), SUBSCRIBE topics and PUBLISH topics/payloads."""
import socket, struct, sys, threading, time

def env(path):
    d = {}
    for l in open(path):
        l = l.strip()
        if l and not l.startswith('#') and '=' in l:
            k, v = l.split('=', 1); d[k] = v
    return d

def varlen(n):
    out = b''
    while True:
        b = n % 128; n //= 128
        out += bytes([b | (128 if n else 0)])
        if not n: return out

def read_exact(sock, n):
    buf = b''
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk: raise EOFError
        buf += chunk
    return buf

def read_packet(sock):
    first = read_exact(sock, 1)[0]
    mult, n = 1, 0
    while True:
        b = read_exact(sock, 1)[0]; n += (b & 127) * mult
        if not b & 128: break
        mult *= 128
    return first, read_exact(sock, n)

def pstr(b, off):
    l = struct.unpack('>H', b[off:off+2])[0]
    return b[off+2:off+2+l], off + 2 + l

def fix_connect(body, user, expect_pw=''):
    """Return (new_body, info). Sets the username flag and inserts `user` if the password flag is set without it."""
    name, off = pstr(body, 0); level = body[off]; flags = body[off+1]; off += 2 + 2   # skip level, flags, keepalive
    if level == 5: raise ValueError("MQTT 5 not handled")
    cid, off = pstr(body, off)
    if flags & 0x04: _, off = pstr(body, off); _, off = pstr(body, off)  # will topic + message
    info = dict(level=level, flags=hex(flags), client_id=cid.decode(errors='replace'),
                has_user=bool(flags & 0x80), has_pass=bool(flags & 0x40))
    head = body[:off]
    if flags & 0x80:
        u, off2 = pstr(body, off); rest = body[off:]      # already has a username: pass through
        return body, info
    pw = b''
    if flags & 0x40:
        pw, off = pstr(body, off); info['pw_len'] = len(pw); info['pw_matches_config'] = (pw.decode(errors='replace') == expect_pw)
    else: raise ValueError('client sent no password; refusing (the proxy never supplies one)')
    new_flags = flags | 0x80 | 0x40
    head = bytearray(head); fo = 2 + len(name) + 1; head[fo] = new_flags
    nb = bytes(head) + struct.pack('>H', len(user)) + user + struct.pack('>H', len(pw)) + pw
    info['fixed'] = True
    return nb, info

def describe(first, body):
    t = first >> 4
    if t == 3:   # PUBLISH
        tl = struct.unpack('>H', body[:2])[0]; topic = body[2:2+tl].decode(errors='replace'); off = 2 + tl
        if (first >> 1) & 3: off += 2
        p = body[off:]
        try: txt = p.decode(); txt = txt if txt.isprintable() else None
        except UnicodeDecodeError: txt = None
        return f"PUBLISH {topic} ({len(p)}B) {txt if txt is not None else p.hex()}"
    if t == 2:   # CONNACK
        rc = body[1] if len(body) > 1 else None
        return f"CONNACK return_code={rc} " + {0:'(accepted)',4:'(bad username or password)',5:'(not authorized)'}.get(rc, '')
    if t == 8:   # SUBSCRIBE
        off, topics = 2, []
        while off < len(body):
            tp, off = pstr(body, off); topics.append(tp.decode(errors='replace') + f"(qos{body[off]})"); off += 1
        return "SUBSCRIBE " + ", ".join(topics)
    return {1:'CONNECT',4:'CONNACK',9:'SUBACK',12:'PINGREQ',13:'PINGRESP',14:'DISCONNECT',5:'PUBREC',6:'PUBREL',7:'PUBCOMP',2:'(connack?)'}.get(t, f"type{t}")

def make_dropper(suffixes):
    """Returns a filter that swallows server->device PUBLISHes whose topic ends with one of `suffixes`
    (acknowledging QoS 1 to the server so it does not wait or resend)."""
    def drop(first, body, src):
        if first >> 4 != 3 or not suffixes: return False
        tl = struct.unpack('>H', body[:2])[0]; topic = body[2:2+tl].decode(errors='replace')
        if not any(topic.endswith(sf) for sf in suffixes): return False
        q = (first >> 1) & 3
        if q == 1: src.sendall(b'\x40\x02' + body[2+tl:4+tl])
        print(f"[{time.strftime('%H:%M:%S')}] DROPPED server->device PUBLISH {topic} ({len(body)}B, qos{q})", flush=True)
        return True
    return drop

def pipe(src, dst, label, quiet_types=(), filt=None):
    try:
        while True:
            first, body = read_packet(src)
            if filt and filt(first, body, src): continue
            if (first >> 4) not in quiet_types: print(f"[{time.strftime('%H:%M:%S')}] {label} {describe(first, body)}", flush=True)
            dst.sendall(bytes([first]) + varlen(len(body)) + body)
    except Exception as e:
        print(f"[{time.strftime('%H:%M:%S')}] {label} closed ({type(e).__name__})", flush=True)
    for s in (src, dst):
        try: s.close()
        except Exception: pass

def handle(dev, addr, cfg):
    try:
        first, body = read_packet(dev)
        if first >> 4 != 1: dev.close(); return
        if cfg.get('PASSTHROUGH') == '1':   # relay the device's CONNECT untouched (for observing the vendor's own broker)
            info = {'passthrough': True}
        else:
            body, info = fix_connect(body, cfg['MQTT_USER'].encode(), cfg.get('MQTT_PASSWORD', ''))
        print(f"[{time.strftime('%H:%M:%S')}] {addr[0]} CONNECT {info}", flush=True)
        up = socket.create_connection((cfg['UPSTREAM_MQTT_HOST'], int(cfg.get('UPSTREAM_MQTT_PORT', 1883))), timeout=10)
        up.settimeout(None); dev.settimeout(None)
        up.sendall(bytes([first]) + varlen(len(body)) + body)
        drop = make_dropper([x for x in cfg.get('DROP_PUBLISH_SUFFIXES', '').split(',') if x])
        threading.Thread(target=pipe, args=(up, dev, "broker->dev"), kwargs={'filt': drop}, daemon=True).start()
        pipe(dev, up, "dev->broker")
    except Exception as e:
        print(f"[{time.strftime('%H:%M:%S')}] {addr[0]} error: {type(e).__name__}", flush=True)
        try: dev.close()
        except Exception: pass

if __name__ == '__main__':
    cfg = env(sys.argv[1]); port = int(sys.argv[2]) if len(sys.argv) > 2 else 1883
    cfg.setdefault('UPSTREAM_MQTT_HOST', cfg.get('MQTT_HOST', ''))   # default: same broker the device was told about
    cfg.setdefault('UPSTREAM_MQTT_PORT', cfg.get('MQTT_PORT', '1883'))
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); srv.bind(('0.0.0.0', port)); srv.listen(8)
    print(f"proxy listening on :{port} -> {cfg['UPSTREAM_MQTT_HOST']}:{cfg.get('UPSTREAM_MQTT_PORT', '1883')}", flush=True)
    while True:
        d, a = srv.accept(); threading.Thread(target=handle, args=(d, a, cfg), daemon=True).start()
