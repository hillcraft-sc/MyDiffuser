#!/usr/bin/env python3
"""Aroma-Link diffuser <-> Home Assistant MQTT bridge.

The diffuser (after Wi-Fi setup) connects to THIS program as if it were the vendor's MQTT server. The bridge speaks the diffuser's
protocol (see PROTOCOL.md) and republishes it to your normal MQTT broker with Home Assistant MQTT discovery, so the diffuser shows
up as two switches (Diffuser, Fan). It never talks to the vendor's cloud.

Configuration (environment variables, a JSON file at /data/options.json when run as a Home Assistant add-on, or --env FILE):
  HA_MQTT_HOST / HA_MQTT_PORT / HA_MQTT_USER / HA_MQTT_PASSWORD    your broker (add-on: filled in automatically)
  DEVICE_PORT       port the diffuser connects to (default 1890)
  ALLOWED_MACS      optional comma list of diffuser MAC addresses to accept (12 hex digits each); empty = accept any
  DISCOVERY_PREFIX  Home Assistant discovery prefix (default homeassistant)
  ACTIVATION_SYS_HEX  optional: the vendor server's opening 'sys' message, as hex (see PROTOCOL.md). The diffuser stays silent
                    after its server address changes until it receives it; the bridge sends it every time the diffuser connects.
  One-time alternative: publish the same hex to the topic aroma/<mac>/activate on your broker.
"""
import json, os, socket, struct, sys, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aroma_bus
import paho.mqtt.client as mqtt

def load_config():
    cfg = {}
    if os.path.exists('/data/options.json'): cfg.update({k.upper(): str(v) for k, v in json.load(open('/data/options.json')).items()})
    if '--env' in sys.argv:
        for l in open(sys.argv[sys.argv.index('--env') + 1]):
            l = l.strip()
            if l and not l.startswith('#') and '=' in l: k, v = l.split('=', 1); cfg[k] = v
    for k in ('HA_MQTT_HOST','HA_MQTT_PORT','HA_MQTT_USER','HA_MQTT_PASSWORD','DEVICE_PORT','ALLOWED_MACS','DISCOVERY_PREFIX','ACTIVATION_SYS_HEX'):
        if k in os.environ: cfg[k] = os.environ[k]
    pick = lambda *ks: next((cfg[k] for k in ks if cfg.get(k)), '')
    return dict(host=pick('HA_MQTT_HOST', 'UPSTREAM_MQTT_HOST'), port=int(pick('HA_MQTT_PORT') or 1883),
                user=pick('HA_MQTT_USER', 'MQTT_USER'), password=pick('HA_MQTT_PASSWORD', 'MQTT_PASSWORD'),
                device_port=int(pick('DEVICE_PORT') or 1890), prefix=pick('DISCOVERY_PREFIX') or 'homeassistant',
                allowed={m.strip().lower().replace(':', '') for m in pick('ALLOWED_MACS').split(',') if m.strip()},
                activation=pick('ACTIVATION_SYS_HEX').strip().lower())

CFG = load_config()
BRIDGE_ID = socket.gethostname()[:20]
STATUS_TOPIC = f"aroma/bridge/{BRIDGE_ID}/status"      # one per bridge instance, so a second bridge cannot mark this one offline
POLL_SECONDS = float(os.environ.get('AROMA_POLL_SECONDS', 60))      # test hooks; defaults are the real values
SILENT_SECONDS = float(os.environ.get('AROMA_SILENT_SECONDS', 150))
def log(msg): print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)

# ---------- minimal MQTT 3.1.1 server side for the diffuser ----------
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

DEVICES = {}            # mac -> Device
CLIENT = None           # paho client to the HA broker
SWITCHES = {'diffuser': 0x10, 'fan': 0x11}

class Device:
    def __init__(self, sock, cid):
        self.sock, self.cid, self.mac = sock, cid, cid[-12:].lower()
        self.lock = threading.Lock(); self.counter = 0; self.state = {}
        self.last_rx = time.time(); self.silent = False; self.retries = 0
    def send(self, cmd, param, data=b''):
        with self.lock:
            self.counter = (self.counter + 1) & 0xFFFF
            msg = aroma_bus.outer_message(aroma_bus.inner_frame(self.mac, cmd, param, data), self.counter)
            tb = f"q/1/d/{self.cid}/bus".encode()
            self.sock.sendall(bytes([0x30]) + varlen(2 + len(tb) + len(msg)) + struct.pack('>H', len(tb)) + tb + msg)
    def send_sys(self, payload):
        with self.lock:
            tb = f"q/1/d/{self.cid}/sys".encode()
            self.sock.sendall(bytes([0x30]) + varlen(2 + len(tb) + len(payload)) + struct.pack('>H', len(tb)) + tb + payload)
        log(f"{self.mac} -> activation message ({len(payload)} bytes)")
    def refresh(self):
        for p in SWITCHES.values():
            log(f"{self.mac} -> read {p:02x}"); self.send('R', p)

def publish(topic, payload, retain=True):
    if CLIENT: CLIENT.publish(topic, payload, qos=1, retain=retain)

def discovery(dev):
    base = f"aroma/{dev.mac}"
    device = {"identifiers": [f"aroma_{dev.mac}"], "name": "Aroma diffuser", "manufacturer": "Aroma-Link (unofficial bridge)",
              "model": dev.state.get('model', 'diffuser'), "connections": [["mac", ':'.join(dev.mac[i:i+2] for i in range(0, 12, 2))]]}
    for name, param in SWITCHES.items():
        cfg = {"name": name.capitalize(), "unique_id": f"aroma_{dev.mac}_{name}", "state_topic": f"{base}/{name}/state",
               "command_topic": f"{base}/{name}/set", "payload_on": "ON", "payload_off": "OFF", "state_on": "ON", "state_off": "OFF",
               "availability": [{"topic": f"{base}/availability"}, {"topic": STATUS_TOPIC}], "availability_mode": "all",
               "device": device, "icon": "mdi:air-filter" if name == 'diffuser' else "mdi:fan"}
        publish(f"{CFG['prefix']}/switch/aroma_{dev.mac}/{name}/config", json.dumps(cfg))

def on_bus(dev, m):
    if m['to_server'] is False: return
    if m['cmd'] in ('R', 'S') and m['param'] in (0x10, 0x11) and m['data']:
        name = 'diffuser' if m['param'] == 0x10 else 'fan'
        val = 'ON' if m['data'][0] else 'OFF'
        dev.state[name] = val; publish(f"aroma/{dev.mac}/{name}/state", val); log(f"{dev.mac} {name} = {val}")

def handle_device(sock, addr):
    dev = None
    try:
        while True:
            first, body = read_packet(sock); t = first >> 4
            if t == 1:
                name, off = pstr(body, 0); off += 4; cid, _ = pstr(body, off); cid = cid.decode(errors='replace')
                mac = cid[-12:].lower()
                if CFG['allowed'] and mac not in CFG['allowed']: log(f"{addr[0]} refused (MAC {mac} not allowed)"); break
                dev = Device(sock, cid); sock.sendall(b'\x20\x02\x00\x00'); log(f"{addr[0]} device {mac} connected")
            elif t == 8 and dev:
                pid = body[:2]; off = 2; granted = b''
                while off < len(body):
                    _, off = pstr(body, off); granted += bytes([min(body[off], 1)]); off += 1
                sock.sendall(bytes([0x90]) + varlen(2 + len(granted)) + pid + granted)
                DEVICES[dev.mac] = dev; publish(f"aroma/{dev.mac}/availability", "online"); discovery(dev)
                if CFG['activation']:
                    try: dev.send_sys(bytes.fromhex(CFG['activation']))
                    except ValueError: log("ACTIVATION_SYS_HEX is not valid hex; ignored")
                threading.Timer(2.0, dev.refresh).start()
            elif t == 3 and dev:
                q = (first >> 1) & 3; tl = struct.unpack('>H', body[:2])[0]; topic = body[2:2+tl].decode(errors='replace'); off = 2 + tl
                pid = body[off:off+2] if q else b''; off += 2 if q else 0
                if q == 1: sock.sendall(b'\x40\x02' + pid)
                dev.last_rx = time.time(); dev.retries = 0
                if dev.silent: dev.silent = False; publish(f"aroma/{dev.mac}/availability", "online"); log(f"{dev.mac} is answering again")
                raw = body[off:]
                m = aroma_bus.decode(raw) if topic.endswith('/bus') else None
                if m: log(f"{dev.mac} <- {m['cmd']}{m['param']:02x} data={m['data'].hex()[:40]} checksum_ok={m['ok']}")
                else: log(f"{dev.mac} <- {topic.rsplit('/', 1)[-1]} ({len(raw)} bytes, not a bus message)")
                if m and m['ok']: on_bus(dev, m)
            elif t == 12: sock.sendall(b'\xd0\x00')
            elif t == 14: break
            elif not dev: break
    except Exception as e:
        log(f"{addr[0]} connection ended ({type(e).__name__})")
    if dev:
        if DEVICES.get(dev.mac) is dev: del DEVICES[dev.mac]
        publish(f"aroma/{dev.mac}/availability", "offline"); log(f"device {dev.mac} offline")
    try: sock.close()
    except Exception: pass

# ---------- Home Assistant side ----------
def on_connect(client, userdata, flags, rc, props=None):
    log(f"HA broker connected (rc={rc})"); client.subscribe([("aroma/+/+/set", 1), ("aroma/+/activate", 1)])
    client.publish(STATUS_TOPIC, "online", qos=1, retain=True)
    for d in DEVICES.values(): discovery(d)

def on_message(client, userdata, msg):
    parts = msg.topic.split('/')
    if len(parts) == 3 and parts[2] == 'activate':
        dev = DEVICES.get(parts[1])
        try:
            if dev: dev.send_sys(bytes.fromhex(msg.payload.decode().strip()))
            else: log(f"activate ignored: {parts[1]} is not connected")
        except ValueError: log("activate ignored: payload is not valid hex")
        return
    try: _, mac, name, _ = msg.topic.split('/')
    except ValueError: return
    dev = DEVICES.get(mac); param = SWITCHES.get(name); val = msg.payload.decode().strip().upper()
    if not dev or param is None or val not in ('ON', 'OFF'): log(f"ignored {msg.topic} {msg.payload!r}"); return
    log(f"command {mac} {name} {val}"); dev.send('W', param, b'\x01' if val == 'ON' else b'\x00')

def poller():
    while True:
        time.sleep(POLL_SECONDS)
        for d in list(DEVICES.values()):
            try:
                d.refresh()
                if time.time() - d.last_rx > SILENT_SECONDS:          # two polls in a row went unanswered
                    d.retries += 1
                    if CFG['activation'] and d.retries <= 3:
                        log(f"{d.mac} is silent; resending the activation message (try {d.retries})"); d.send_sys(bytes.fromhex(CFG['activation']))
                    elif not d.silent:
                        d.silent = True; publish(f"aroma/{d.mac}/availability", "offline")
                        log(f"{d.mac} is silent" + ("" if CFG['activation'] else " and no activation message is configured (see PROTOCOL.md)"))
            except Exception as e: log(f"poll error: {type(e).__name__}")

def main():
    global CLIENT
    if not CFG['host']: sys.exit("no broker configured (HA_MQTT_HOST)")
    CLIENT = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id='aroma-bridge-' + BRIDGE_ID)
    CLIENT.username_pw_set(CFG['user'], CFG['password']); CLIENT.will_set(STATUS_TOPIC, "offline", qos=1, retain=True)
    CLIENT.on_connect, CLIENT.on_message = on_connect, on_message
    CLIENT.connect(CFG['host'], CFG['port'], 60); CLIENT.loop_start()
    threading.Thread(target=poller, daemon=True).start()
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); srv.bind(('0.0.0.0', CFG['device_port'])); srv.listen(8)
    log(f"bridge listening for diffusers on :{CFG['device_port']} -> broker {CFG['host']}:{CFG['port']}")
    while True:
        s, a = srv.accept(); threading.Thread(target=handle_device, args=(s, a), daemon=True).start()

if __name__ == '__main__':
    main()
