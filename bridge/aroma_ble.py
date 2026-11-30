"""Reads the diffuser's identity (model, firmware, serial, Wi-Fi address) over Bluetooth, for the bridge.

Optional: it needs the `bleak` library and a Bluetooth adapter. Everything that does not touch Bluetooth (framing, decoding) is plain code with tests.
The diffuser answers these reads over Bluetooth but not over Wi-Fi (see PROTOCOL.md). It accepts one Bluetooth connection at a time, so a read connects,
asks for two things and lets go again.
"""
import asyncio

SERVICE = "0000fff0-0000-1000-8000-00805f9b34fb"
WRITE = "0000fff2-0000-1000-8000-00805f9b34fb"
NOTIFY = "0000fff1-0000-1000-8000-00805f9b34fb"
HEADER, TRAILER = b"\xa5\xaa\xac", b"\xc5\xcc\xca"
READ, PARAM_MAC, PARAM_INFO = 0x52, 0x0c, 0x0d


# Signal strength (RSSI, in dBm: closer to zero is stronger). Rough guide for a connection that has to stay up, not a promise:
# about -60 or better is strong, down to -80 usually still connects, and below about -85 connections often time out.
RELIABLE_DBM = -75

def signal_quality(dbm):
    """A plain word for a signal strength in dBm."""
    if dbm >= -60: return "strong"
    if dbm >= -70: return "good"
    if dbm >= -80: return "fair"
    if dbm >= -90: return "weak"
    return "very weak"

def extra_db_wanted(dbm):
    """Roughly how many dB stronger the signal should be to connect reliably (0 if it already is)."""
    return max(0, RELIABLE_DBM - int(dbm))


def frame(cmd, param, data=b""):
    """A request: header, XOR checksum of the body, the body (command, parameter, data), trailer."""
    body = bytes([cmd, param]) + bytes(data)
    check = 0
    for byte in body: check ^= byte
    return HEADER + bytes([check]) + body + TRAILER


class Assembler:
    """Joins the 20-byte notifications into whole frames and checks each one's checksum. Anything that is not a valid frame is dropped."""
    def __init__(self): self.buffer = b""

    def feed(self, chunk):
        self.buffer += bytes(chunk)
        frames = []
        while True:
            start = self.buffer.find(HEADER)
            if start < 0: self.buffer = self.buffer[-2:]; break                  # keep a possible partial header
            end = self.buffer.find(TRAILER, start + len(HEADER) + 3)
            if end < 0: self.buffer = self.buffer[start:]; break                 # not complete yet
            body = self.buffer[start + len(HEADER): end]                          # checksum, command, parameter, data...
            self.buffer = self.buffer[end + len(TRAILER):]
            if len(body) < 3: continue
            check = 0
            for byte in body[1:]: check ^= byte
            if check == body[0]: frames.append((body[1], body[2], body[3:]))
        return frames


def _text(block):
    text = bytes(block).split(b"\0", 1)[0]
    return text.decode("ascii") if text and all(32 <= c < 127 for c in text) else None


def decode_identity(param, data):
    """The reply to R 0c (6-byte Wi-Fi address) or R 0d (observed 57 bytes: 20-byte model, 20-byte firmware, 2 bytes not understood, 15-character serial).
    Returns {wifiMac} or {model, firmware, serial} for whatever fits, never a guess; None if nothing is understood."""
    data = bytes(data)
    if param == PARAM_MAC and len(data) == 6: return {"wifiMac": ":".join(f"{b:02x}" for b in data)}
    if param == PARAM_INFO and len(data) >= 40:
        found = {"model": _text(data[0:20]), "firmware": _text(data[20:40]), "serial": _text(data[42:57]) if len(data) >= 57 else None}
        found = {k: v for k, v in found.items() if v}
        return found or None
    return None


async def read_identity(want_mac=None, scan_seconds=15, log=print, max_candidates=3):
    """Find diffusers by their Bluetooth name, connect to each in turn, read the Wi-Fi address and then the identity. If `want_mac` (12 hex digits) is given,
    only the diffuser whose Wi-Fi address matches is read (there may be more than one nearby).
    Returns (info, reason, rssi): the details and "read ok", or None and a short reason saying why not (no secrets in it); and the strongest signal (dBm) heard
    from a diffuser during the scan, or None if none was heard. Raises ImportError without bleak."""
    from bleak import BleakClient, BleakScanner                                     # imported here so the bridge runs without bleak
    try: seen = await BleakScanner.discover(timeout=scan_seconds, return_adv=True)
    except Exception as e: log(f"bluetooth: scan failed ({type(e).__name__})"); return None, f"scan failed: {type(e).__name__}", None
    heard = [(d, adv) for d, adv in seen.values() if (adv.local_name or d.name or "").startswith("diffuser.")]
    candidates = [d for d, _ in heard]
    rssi = max((adv.rssi for _, adv in heard if adv.rssi is not None), default=None)
    if not candidates:
        log("bluetooth: no diffuser found nearby")
        return None, f"no diffuser advertising (saw {len(seen)} other Bluetooth devices)", None
    reason = "no diffuser answered"
    for device in candidates[:max_candidates]:
        try:
            async with BleakClient(device, timeout=20) as client:
                answers, assembler = {}, Assembler()
                def on_notify(_, data):
                    for cmd, param, payload in assembler.feed(data): answers[param] = payload
                await client.start_notify(NOTIFY, on_notify)
                info = {}
                for param in (PARAM_MAC, PARAM_INFO):                                  # one at a time, waiting for each answer
                    await client.write_gatt_char(WRITE, frame(READ, param), response=True)
                    for _ in range(40):
                        if param in answers: break
                        await asyncio.sleep(0.1)
                    info.update(decode_identity(param, answers.get(param, b"")) or {})
                    await asyncio.sleep(0.3)
                if want_mac and info.get("wifiMac", "").replace(":", "") != want_mac.lower():
                    log("bluetooth: a diffuser nearby is not this one; trying the next"); reason = "found a diffuser, but not this one"; continue
                return ((info, "read ok", rssi) if info else (None, "connected but it sent nothing readable", rssi))
        except Exception as e:
            log(f"bluetooth: could not read from a diffuser ({type(e).__name__})")
            reason = f"found a diffuser but could not connect: {type(e).__name__}"
    return None, reason, rssi
