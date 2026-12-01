#!/usr/bin/env python3
"""Aroma-Link diffuser <-> Home Assistant MQTT bridge.

The diffuser (after Wi-Fi setup) connects to THIS program as if it were the vendor's MQTT server. The bridge speaks the diffuser's
protocol (see PROTOCOL.md) and republishes it to your normal MQTT broker with Home Assistant MQTT discovery, so the diffuser shows
up as two switches (Diffuser, Fan). It never talks to the vendor's cloud.

Configuration (environment variables, a JSON file at /data/options.json when run as a Home Assistant add-on, or --env FILE):
  HA_MQTT_HOST / HA_MQTT_PORT / HA_MQTT_USER / HA_MQTT_PASSWORD    your broker (add-on: filled in automatically)
  HA_MQTT_TLS (true/false), HA_MQTT_CA_FILE                        encrypt the connection to the broker; the file is the CA or self-signed certificate to trust
  DEVICE_PORT       port the diffuser connects to (default 1890)
  ALLOWED_MACS      optional comma list of diffuser MAC addresses to accept (12 hex digits each); empty = accept any
  DISCOVERY_PREFIX  Home Assistant discovery prefix (default homeassistant)
  ACTIVATION_SYS_HEX  optional: the vendor server's opening 'sys' message, as hex (see PROTOCOL.md). The diffuser stays silent
                    after its server address changes until it receives it; the bridge sends it every time the diffuser connects.
  One-time alternative: publish the same hex to the topic aroma/<mac>/activate on your broker.
"""
import asyncio, json, os, re, socket, ssl, struct, sys, threading, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import aroma_ble
import aroma_bus
import paho.mqtt.client as mqtt

def load_config():
    cfg = {}
    if os.path.exists('/data/options.json'): cfg.update({k.upper(): str(v) for k, v in json.load(open('/data/options.json')).items()})
    if '--env' in sys.argv:
        for l in open(sys.argv[sys.argv.index('--env') + 1]):
            l = l.strip()
            if l and not l.startswith('#') and '=' in l: k, v = l.split('=', 1); cfg[k] = v
    for k in ('HA_MQTT_HOST','HA_MQTT_PORT','HA_MQTT_USER','HA_MQTT_PASSWORD','HA_MQTT_TLS','HA_MQTT_CA_FILE','BLUETOOTH_INFO','DEVICE_PORT','ALLOWED_MACS','DISCOVERY_PREFIX','ACTIVATION_SYS_HEX'):
        if k in os.environ: cfg[k] = os.environ[k]
    pick = lambda *ks: next((cfg[k] for k in ks if cfg.get(k)), '')
    return dict(host=pick('HA_MQTT_HOST', 'UPSTREAM_MQTT_HOST'), port=int(pick('HA_MQTT_PORT') or 1883),
                user=pick('HA_MQTT_USER', 'MQTT_USER'), password=pick('HA_MQTT_PASSWORD', 'MQTT_PASSWORD'),
                tls=pick('HA_MQTT_TLS').strip().lower() in ('1', 'true', 'yes', 'on'), ca_file=pick('HA_MQTT_CA_FILE').strip(),
                bluetooth_info=pick('BLUETOOTH_INFO').strip().lower() not in ('0', 'false', 'no', 'off'),
                device_port=int(pick('DEVICE_PORT') or 1890), prefix=pick('DISCOVERY_PREFIX') or 'homeassistant',
                allowed={m.strip().lower().replace(':', '') for m in pick('ALLOWED_MACS').split(',') if m.strip()},
                activation=pick('ACTIVATION_SYS_HEX').strip().lower())

CFG = load_config()
BRIDGE_ID = socket.gethostname()[:20]
STATUS_TOPIC = f"aroma/bridge/{BRIDGE_ID}/status"      # one per bridge instance, so a second bridge cannot mark this one offline
POLL_SECONDS = float(os.environ.get('AROMA_POLL_SECONDS', 20))      # test hooks; defaults are the real values
SILENT_SECONDS = float(os.environ.get('AROMA_SILENT_SECONDS', 90))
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
        self.last_rx = time.time(); self.silent = False; self.retries = 0; self.schedule = {}
        self.watch_until = 0.0
        self.info = dict(KNOWN_INFO.get(self.mac, {}))      # model, firmware, serial, wifiMac: from the diffuser, or shared earlier by a phone
        self.ble_lock = threading.Lock()                   # one Bluetooth session at a time
        self.diag = {"sys": [], "bus": [], "bluetooth": []}                  # which unsolicited announcements the diffuser sent: kinds and lengths only, never contents
        self.next_cycle_read = 0.0; self.phase = None       # follow_cycle: when to read the status block next; the last phase published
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
    def read_schedule(self, days=range(7)):
        """Ask for each day's schedule (Monday=0 ... Sunday=6), one at a time; the replies are published by on_bus."""
        def run():
            for d in days:
                try: self.send('R', 0x15, bytes([1 << wifi_bit(d), 0x1F]))   # the diffuser's day bit, then 0x1F exactly as the vendor app sends it
                except OSError: return
                time.sleep(0.8)
        threading.Thread(target=run, daemon=True).start()
    def watch_status(self, seconds):
        """Read the status block (R 25) once a second for `seconds` seconds; on_bus publishes each reply. Asking again extends the time.
        Only on request, so the diffuser is not polled all day."""
        running = time.time() < self.watch_until
        self.watch_until = time.time() + seconds
        if running: return
        def run():
            while time.time() < self.watch_until:
                try: self.send('R', 0x25)
                except OSError: return
                time.sleep(1.0)
        threading.Thread(target=run, daemon=True).start()
    def note_signal(self, dbm):
        """Record how strongly the diffuser's Bluetooth was heard from this machine (the best and the latest reading), with a plain rating and roughly how many
        dB stronger it should be for a reliable connection. Published in the diag message, so someone can see whether a better antenna or a booster would help."""
        best = max(dbm, (self.diag.get('signal') or {}).get('bestDbm', dbm))
        summary = {"bestDbm": best, "lastDbm": dbm, "quality": aroma_ble.signal_quality(best), "extraDbWanted": aroma_ble.extra_db_wanted(best)}
        if self.diag.get('signal') == summary: return
        first = 'signal' not in self.diag
        self.diag['signal'] = summary
        if first: discovery(self)                                  # the Home Assistant sensor appears only once there is a reading to show
        publish(f"aroma/{self.mac}/bluetooth/signal", json.dumps(summary, sort_keys=True))
        publish(f"aroma/{self.mac}/diag", json.dumps({"bridge": BRIDGE_VERSION, **self.diag}, sort_keys=True))
    def note(self, kind, item, keep=12):
        """Record that the diffuser announced something (its kind and length, never its contents) and publish the summary, retained. Useful when
        trying another diffuser model: it shows which announcements arrive. The first few of each kind are kept."""
        items = self.diag[kind]
        if item in items or len(items) >= keep: return
        items.append(item)
        publish(f"aroma/{self.mac}/diag", json.dumps({"bridge": BRIDGE_VERSION, **self.diag}, sort_keys=True))
    def follow_cycle(self):
        """Keep the 'Spray phase' sensor right without polling hard: read the status block, then read again just after the phase should end
        (or after 30 s at most). Runs for as long as this device stays connected."""
        def run():
            while DEVICES.get(self.mac) is self:
                if time.time() >= self.next_cycle_read:
                    self.next_cycle_read = time.time() + CYCLE_CHECK_SECONDS          # if no answer comes, try again later
                    try: self.send('R', 0x25)
                    except OSError: return
                time.sleep(0.5)
        threading.Thread(target=run, daemon=True).start()
    def refresh(self):
        for p in SWITCHES.values():
            log(f"{self.mac} -> read {p:02x}"); self.send('R', p)

def publish(topic, payload, retain=True):
    if CLIENT: CLIENT.publish(topic, payload, qos=1, retain=retain)

def phase_sensor_config(dev, base, device):
    return {"name": "Spray phase", "unique_id": f"aroma_{dev.mac}_phase", "state_topic": f"{base}/phase/state",
            "device_class": "enum", "options": list(PHASE_STATES), "icon": "mdi:spray",
            "availability": [{"topic": f"{base}/availability"}, {"topic": STATUS_TOPIC}], "availability_mode": "all", "device": device}

BRIDGE_VERSION = "0.1.22"          # keep in step with config.yaml (a test checks it); shown in the diag message so you can tell which version is running
INFO_KEYS = ("model", "firmware", "serial", "wifiMac")
KNOWN_INFO = {}                    # per diffuser (12 hex digits): what we know about it, including what a phone shared before the diffuser connected
BLE_RETRY_DELAYS = (30, 300, 900, 3600, 21600)   # seconds before each Bluetooth attempt: soon, then ever less often; the last gap then repeats for as long as the details are unknown

def ble_delay(attempt):
    """Seconds to wait before Bluetooth attempt number `attempt` (0 is the first): the schedule, then the last gap again and again."""
    return BLE_RETRY_DELAYS[min(attempt, len(BLE_RETRY_DELAYS) - 1)]

def clean_info(obj):
    """Only the known fields, each plain printable ASCII of 1 to 64 characters; anything else (another type, control characters, huge values) is dropped."""
    if not isinstance(obj, dict): return {}
    out = {}
    for key in INFO_KEYS:
        value = obj.get(key)
        if isinstance(value, str):
            value = value.strip()
            if 0 < len(value) <= 64 and all(32 <= ord(c) < 127 for c in value): out[key] = value
    return out

def info_complete(info):
    return all(info.get(k) for k in ("model", "firmware", "serial"))

def apply_info(dev, found):
    """Fold newly learned details into the device: remember them, publish them (retained) and refresh the Home Assistant device page.
    Does nothing, and publishes nothing, when they add nothing: that is what stops a message we published ourselves from echoing back round and round."""
    changed = {k: v for k, v in clean_info(found).items() if dev.info.get(k) != v}
    if not changed: return False
    dev.info.update(changed)
    KNOWN_INFO.setdefault(dev.mac, {}).update(changed)
    publish(f"aroma/{dev.mac}/info", json.dumps(dev.info, sort_keys=True))
    discovery(dev); log(f"{dev.mac} info: {', '.join(sorted(dev.info))}")          # logs which fields, never their values
    return True

ANNOUNCE_PARAM = 0xf1              # the diffuser's own announcement of itself (bus message "S f1"), sent when it connects

def decode_announcement(data):
    """The diffuser's identity from its own announcement (S f1). Observed 50 bytes: the Wi-Fi MAC (6), the serial (15 ASCII characters), then printable
    fields separated by a control byte: the firmware, then the model. Returns {wifiMac, serial, firmware, model} for whatever fits, or None.
    Anything that is not plain printable text is left out rather than guessed at (a different model may lay it out differently)."""
    data = bytes(data)
    if len(data) < 21: return None
    found = {"wifiMac": ':'.join(f"{b:02x}" for b in data[0:6])}
    serial = data[6:21]
    if all(32 <= c < 127 for c in serial): found["serial"] = serial.decode('ascii')
    runs = [r.decode('ascii') for r in re.findall(rb'[\x20-\x7e]+', data[21:])]
    if len(runs) >= 2: found["firmware"], found["model"] = runs[0], runs[1]
    return found

def ha_device(dev):
    """The device record Home Assistant shows: the real model, firmware and serial once the diffuser has told us."""
    device = {"identifiers": [f"aroma_{dev.mac}"], "name": "Aroma diffuser", "manufacturer": "Aroma-Link (unofficial bridge)",
              "model": dev.info.get('model') or 'diffuser', "connections": [["mac", ':'.join(dev.mac[i:i+2] for i in range(0, 12, 2))]]}
    if dev.info.get('firmware'): device["sw_version"] = dev.info['firmware']
    if dev.info.get('serial'): device["serial_number"] = dev.info['serial']
    return device

def signal_sensor_config(dev, base, device):
    """A read-only diagnostic sensor: how strongly the Home Assistant machine hears the diffuser's Bluetooth (dBm), with the quality word and the dB still
    wanted as attributes. It sits in the device page's Diagnostic section."""
    return {"name": "Bluetooth signal", "unique_id": f"aroma_{dev.mac}_bt_signal", "state_topic": f"{base}/bluetooth/signal",
            "value_template": "{{ value_json.bestDbm }}", "json_attributes_topic": f"{base}/bluetooth/signal",
            "unit_of_measurement": "dBm", "device_class": "signal_strength", "state_class": "measurement", "entity_category": "diagnostic",
            "icon": "mdi:bluetooth", "availability": [{"topic": f"{base}/availability"}, {"topic": STATUS_TOPIC}], "availability_mode": "all", "device": device}

def discovery(dev):
    base = f"aroma/{dev.mac}"
    device = ha_device(dev)
    for name, param in SWITCHES.items():
        cfg = {"name": name.capitalize(), "unique_id": f"aroma_{dev.mac}_{name}", "state_topic": f"{base}/{name}/state",
               "command_topic": f"{base}/{name}/set", "payload_on": "ON", "payload_off": "OFF", "state_on": "ON", "state_off": "OFF",
               "availability": [{"topic": f"{base}/availability"}, {"topic": STATUS_TOPIC}], "availability_mode": "all",
               "device": device, "icon": "mdi:air-filter" if name == 'diffuser' else "mdi:fan"}
        publish(f"{CFG['prefix']}/switch/aroma_{dev.mac}/{name}/config", json.dumps(cfg))
    publish(f"{CFG['prefix']}/sensor/aroma_{dev.mac}/phase/config", json.dumps(phase_sensor_config(dev, base, device)))
    if dev.diag.get('signal'):                                  # only once the bridge has heard the diffuser by Bluetooth: no permanently empty sensor
        publish(f"{CFG['prefix']}/sensor/aroma_{dev.mac}/bt_signal/config", json.dumps(signal_sensor_config(dev, base, device)))

# Day numbering: everything the bridge publishes and accepts counts days from MONDAY (0 = Mon ... 6 = Sun), like the Bluetooth protocol
# and the iPhone app. The diffuser's Wi-Fi side counts from SUNDAY (bit 0 = Sun ... bit 6 = Sat), so the bridge translates.
def wifi_bit(day): return (day + 1) % 7              # Monday-first day number -> the diffuser's Wi-Fi day bit
def day_from_wifi_bit(bit): return (bit + 6) % 7      # the diffuser's Wi-Fi day bit -> Monday-first day number
def wifi_mask_from_days(mask):                        # a Monday-first day mask (bit 0 = Mon) -> the diffuser's Wi-Fi mask (bit 0 = Sun)
    return sum(1 << wifi_bit(d) for d in range(7) if mask & (1 << d))

def valid_day_block(block):
    """45 bytes = 5 slots x (start h, m, end h, m, flags, spray BE16, pause BE16); refuse values the diffuser could not sensibly hold."""
    if len(block) != 45: return False
    for i in range(5):
        h1, m1, h2, m2, _flags, sp, pa = block[i*9], block[i*9+1], block[i*9+2], block[i*9+3], block[i*9+4], int.from_bytes(block[i*9+5:i*9+7], 'big'), int.from_bytes(block[i*9+7:i*9+9], 'big')
        if h1 > 23 or h2 > 23 or m1 > 59 or m2 > 59 or not 1 <= sp <= 3600 or not 1 <= pa <= 65535: return False
    return True

def on_schedule(dev, data):
    mask, block = data[0], bytes(data[1:])
    days = []
    for bit in range(7):
        if mask & (1 << bit):
            d = day_from_wifi_bit(bit); days.append(d)
            dev.schedule[d] = block
            publish(f"aroma/{dev.mac}/schedule/day/{d}", block.hex())
    log(f"{dev.mac} schedule updated for days {days} (Mon=0)")

def parse_watch_seconds(payload, default=30, limit=300):
    """The payload of aroma/<mac>/status/watch: how many seconds to watch (empty or unreadable: the default; never more than `limit`)."""
    try: seconds = int(payload.decode().strip())
    except (ValueError, UnicodeDecodeError): return default
    return max(1, min(limit, seconds))

CYCLE_CHECK_SECONDS = 30      # at most this long between status reads, to notice a change made by hand (the switch, the schedule)
PHASE_STATES = ("spraying", "resting", "off")

def phase_state(cycle):
    """The sensor state for a decoded cycle: spraying, resting, or off (the diffuser reports it is not running)."""
    return {"spray": "spraying", "rest": "resting"}.get(cycle.get("phase"), "off") if cycle else None

def next_read_delay(cycle, limit=CYCLE_CHECK_SECONDS):
    """Seconds until the status block is worth reading again: just after the current phase ends, but never sooner than 2 s or later than `limit`."""
    if not cycle or cycle.get("phase") not in ("spray", "rest"): return limit
    return max(2, min(limit, int(cycle.get("left", 0)) + 1))

def decode_cycle(data):
    """The spray/rest phase from a status block (R 25): 8 bytes of clock, then a 15-byte block. Observed on a real diffuser over 240 readings:
    block[1] = running, block[2] = phase (1 spraying, 2 resting), block[4] = seconds left in the spray (the full spray time while resting),
    block[6] = seconds left in the rest (the full rest time while spraying). Returns None for a block of any other size."""
    if len(data) != 23: return None
    running, phase, spray_left, rest_left = data[9], data[10], data[12], data[14]
    if not running or phase not in (1, 2): return {"phase": "idle"}
    return {"phase": "spray" if phase == 1 else "rest", "left": spray_left if phase == 1 else rest_left}

def ble_attempt(dev):
    """One try at reading the diffuser's details over Bluetooth from this machine. Returns 'done' (read and applied), 'retry' (try again later) or 'unavailable'
    (no Bluetooth library here: pointless to retry). Never lets a failure escape. Only one Bluetooth session runs at a time per diffuser."""
    if not dev.ble_lock.acquire(blocking=False): return 'retry'
    try:
        try:
            import aroma_ble
            found, reason, rssi = asyncio.run(aroma_ble.read_identity(want_mac=dev.mac, log=log))
            if rssi is not None: dev.note_signal(rssi)
        except ImportError:
            dev.note('bluetooth', 'unavailable: the Bluetooth library is not installed')
            log("bluetooth: not available here; the iPhone app can share the diffuser's details instead")
            return 'unavailable'
        except Exception as e:
            dev.note('bluetooth', f"failed: {type(e).__name__}"); return 'retry'
        if found and apply_info(dev, found): dev.note('bluetooth', 'read ok'); return 'done'
        dev.note('bluetooth', reason if not found else 'read, but nothing new')
        return 'retry'
    finally:
        dev.ble_lock.release()

def ble_info_worker(dev):
    """While the diffuser's details are unknown, try to read them over Bluetooth: soon after it connects, then less and less often, and then every few hours for
    as long as it stays connected (a Pi that cannot reach the diffuser today may tomorrow, with a better antenna). Stops as soon as they are known, however they
    arrived (read here, announced by the diffuser, or shared by a phone)."""
    if not CFG['bluetooth_info']: return
    attempt = 0
    while True:
        time.sleep(ble_delay(attempt)); attempt += 1
        if DEVICES.get(dev.mac) is not dev or info_complete(dev.info): return
        if ble_attempt(dev) in ('done', 'unavailable'): return

def on_bus(dev, m):
    if m['to_server'] is False: return
    if m['cmd'] in ('R', 'S') and m['param'] == ANNOUNCE_PARAM and m['data']:
        found = decode_announcement(m['data'])
        if found: apply_info(dev, found)
        return
    if m['cmd'] in ('R', 'S') and m['param'] == 0x25 and m['data']:
        publish(f"aroma/{dev.mac}/status/raw", m['data'].hex(), retain=False)
        cycle = decode_cycle(m['data'])
        if cycle:
            publish(f"aroma/{dev.mac}/cycle", json.dumps(cycle), retain=False)
            dev.next_cycle_read = time.time() + next_read_delay(cycle)
            state = phase_state(cycle)
            if state != dev.phase:                                  # only real changes, so Home Assistant's history stays small
                dev.phase = state; publish(f"aroma/{dev.mac}/phase/state", state); log(f"{dev.mac} phase = {state}")
        return
    if m['cmd'] in ('R', 'S') and m['param'] == 0x15 and len(m['data']) == 46:
        on_schedule(dev, m['data']); return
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
                old = DEVICES.get(dev.mac)
                if old and old is not dev:                          # the diffuser came back on a new connection: drop the stale one now, so it cannot linger
                    try: old.sock.close()
                    except OSError: pass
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
                threading.Timer(4.0, dev.read_schedule).start()
                dev.follow_cycle()
                threading.Thread(target=ble_info_worker, args=(dev,), daemon=True).start()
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
                if m and m['cmd'] == 'S': dev.note('bus', f"S{m['param']:02x}:{len(m['data'])}")
                elif not m and topic.endswith('/sys'): dev.note('sys', len(raw))
                if m and m['ok']: on_bus(dev, m)
            elif t == 12: sock.sendall(b'\xd0\x00')
            elif t == 14: break
            elif not dev: break
    except Exception as e:
        log(f"{addr[0]} connection ended ({type(e).__name__})")
    if dev:
        if DEVICES.get(dev.mac) is dev:                             # only the current connection may mark the diffuser offline; a stale one dying must not
            del DEVICES[dev.mac]
            publish(f"aroma/{dev.mac}/availability", "offline"); log(f"device {dev.mac} offline")
        else: log(f"device {dev.mac}: an old connection ended; the diffuser is on a newer one")
    try: sock.close()
    except Exception: pass

# ---------- Home Assistant side ----------
def on_connect(client, userdata, flags, rc, props=None):
    log(f"HA broker connected (rc={rc})"); client.subscribe([("aroma/+/+/set", 1), ("aroma/+/activate", 1), ("aroma/+/schedule/refresh", 1), ("aroma/+/status/watch", 1), ("aroma/+/info", 1), ("aroma/+/info/refresh", 1)])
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
    if len(parts) == 4 and parts[2] == 'info' and parts[3] == 'refresh':
        dev = DEVICES.get(parts[1])
        if dev and CFG['bluetooth_info']: threading.Thread(target=ble_attempt, args=(dev,), daemon=True).start()       # try Bluetooth now, even if the details are known
        else: log(f"info refresh ignored: {parts[1]} is not connected, or Bluetooth reads are switched off")
        return
    if len(parts) == 3 and parts[2] == 'info':
        try: shared = clean_info(json.loads(msg.payload))                      # what a phone (or this bridge, earlier) stored for this diffuser
        except (ValueError, UnicodeDecodeError): return
        if shared:
            KNOWN_INFO.setdefault(parts[1], {}).update(shared)
            dev = DEVICES.get(parts[1])
            if dev: apply_info(dev, shared)
        return
    if len(parts) == 4 and parts[2] == 'status' and parts[3] == 'watch':
        dev = DEVICES.get(parts[1])
        if dev: dev.watch_status(parse_watch_seconds(msg.payload))
        else: log(f"status watch ignored: {parts[1]} is not connected")
        return
    if len(parts) == 4 and parts[2] == 'schedule' and parts[3] in ('set', 'refresh'):
        handle_schedule_command(parts[1], parts[3], msg.payload); return
    try: _, mac, name, _ = msg.topic.split('/')
    except ValueError: return
    dev = DEVICES.get(mac); param = SWITCHES.get(name); val = msg.payload.decode().strip().upper()
    if not dev or param is None or val not in ('ON', 'OFF'): log(f"ignored {msg.topic} {msg.payload!r}"); return
    log(f"command {mac} {name} {val}"); dev.send('W', param, b'\x01' if val == 'ON' else b'\x00')

def handle_schedule_command(mac, what, payload):
    dev = DEVICES.get(mac)
    if not dev: log(f"schedule {what} ignored: {mac} is not connected"); return
    if what == 'refresh': log(f"{mac} schedule refresh requested"); dev.read_schedule(); return
    try:                                           # payload: "<day mask, 2 hex digits>:<45 bytes as 90 hex digits>"
        mask_text, block_text = payload.decode().strip().split(':')
        mask, block = int(mask_text, 16), bytes.fromhex(block_text)
    except (ValueError, UnicodeDecodeError): log("schedule set ignored: payload is not <mask>:<hex>"); return
    if not 1 <= mask <= 0x7F or not valid_day_block(block): log("schedule set ignored: mask or slot values out of range"); return
    days = [d for d in range(7) if mask & (1 << d)]
    log(f"{mac} schedule write for days {days} (Mon=0)")
    dev.send('W', 0x15, bytes([wifi_mask_from_days(mask)]) + block)
    threading.Timer(2.0, dev.read_schedule, args=(days,)).start()      # read it back so what is published is what the diffuser holds

def poller():
    ticks = 0
    while True:
        time.sleep(POLL_SECONDS)
        ticks += 1
        if ticks % max(1, int(60 / POLL_SECONDS)) == 0:             # heartbeat: a retained 'offline' that is wrong (broker restart, stale connection) corrects itself within a minute
            publish(STATUS_TOPIC, "online")
            for d in list(DEVICES.values()):
                if not d.silent: publish(f"aroma/{d.mac}/availability", "online")
        if ticks % max(1, int(600 / POLL_SECONDS)) == 0:
            for d in list(DEVICES.values()): d.read_schedule()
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
    if CFG['tls']:                                   # encrypted connection to the broker; ca_file = the CA (or the self-signed certificate) to trust
        if CFG['ca_file'] and not os.path.exists(CFG['ca_file']): sys.exit(f"ha_mqtt_ca_file not found: {CFG['ca_file']}")
        CLIENT.tls_set(ca_certs=CFG['ca_file'] or None, tls_version=ssl.PROTOCOL_TLS_CLIENT)   # explicit: older paho defaults name a constant newer Pythons removed
    CLIENT.username_pw_set(CFG['user'], CFG['password']); CLIENT.will_set(STATUS_TOPIC, "offline", qos=1, retain=True)
    CLIENT.on_connect, CLIENT.on_message = on_connect, on_message
    CLIENT.on_disconnect = lambda c, u, f, rc, props=None: log(f"HA broker disconnected (rc={rc}); reconnecting")
    CLIENT.connect(CFG['host'], CFG['port'], 60); CLIENT.loop_start()
    threading.Thread(target=poller, daemon=True).start()
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); srv.bind(('0.0.0.0', CFG['device_port'])); srv.listen(8)
    log(f"bridge listening for diffusers on :{CFG['device_port']} -> broker {CFG['host']}:{CFG['port']}")
    while True:
        s, a = srv.accept()
        s.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)    # find half-open connections (diffuser gone without a goodbye) instead of waiting forever
        for opt, val in (('TCP_KEEPIDLE', 60), ('TCP_KEEPINTVL', 20), ('TCP_KEEPCNT', 4)):
            if hasattr(socket, opt): s.setsockopt(socket.IPPROTO_TCP, getattr(socket, opt), val)
        threading.Thread(target=handle_device, args=(s, a), daemon=True).start()

if __name__ == '__main__':
    main()
