#!/usr/bin/env python3
"""Points an Aroma-Link "diffuser.*" device at your Wi-Fi and your own MQTT broker, over Bluetooth.

Works on macOS, Linux and Windows (needs Python 3.9+ and `pip install bleak`). It does the same thing as tools/provision.swift, which needs a Mac.

Usage: provision.py <config.local.env> [--send | --check] [--address ADDRESS]
  (no flag)  validate the config and print a summary; nothing is sent
  --check    connect to the diffuser and read its info only: nothing is changed, but it proves Bluetooth works
  --send     write the Wi-Fi and MQTT settings to the diffuser
  --address  the diffuser's Bluetooth address, if there are several nearby (otherwise the first one found is used)

The config file is the same as for provision.swift (see config.example.env). The diffuser takes one Bluetooth connection at a time: close the vendor app
and anything else connected to it first. After --send it reconnects to your Wi-Fi and the broker address within a few minutes.
"""
import asyncio
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bridge"))
import aroma_ble                                   # the bridge's Bluetooth framing, so there is one copy of it

READ, WRITE_CMD = 0x52, 0x57
STATUS = 0x53
WIFI_PARAM = 0x0e
STEP_PAUSE = 0.5                                   # seconds between steps, as in provision.swift
REPLY_TIMEOUT = 8.0


def load_env(path):
    """KEY=VALUE lines; blank lines and # comments are skipped; the value is everything after the first '=' (so a password may contain '=')."""
    values = {}
    with open(path, encoding="utf-8") as f:
        for line in f.read().split("\n"):
            text = line.strip()
            if not text or text.startswith("#") or "=" not in text: continue
            key, value = text.split("=", 1)
            values[key] = value
    return values


def size(text): return len(text.encode("utf-8"))
def padded(text, n): raw = text.encode("utf-8"); return raw + b"\0" * (n - len(raw))
def length_prefixed(text): raw = text.encode("utf-8"); return bytes([len(raw)]) + raw
def hidden(text): return "(empty)" if not text else f"{size(text)} chars, hidden"


def check_config(cfg):
    """Returns (summary lines, problems). The same limits as provision.swift: the diffuser's own protocol sets them."""
    ssid, wifi_pw = cfg.get("WIFI_SSID", ""), cfg.get("WIFI_PASSWORD", "")
    host, port = cfg.get("MQTT_HOST", ""), cfg.get("MQTT_PORT", "1883") or "1883"
    user, mqtt_pw = cfg.get("MQTT_USER", ""), cfg.get("MQTT_PASSWORD", "")
    server = f"{host}:{port}"
    problems = []
    if not ssid: problems.append("WIFI_SSID is empty")
    if size(ssid) > 20: problems.append(f"WIFI_SSID is {size(ssid)} bytes; the device allows 20")
    if size(wifi_pw) > 20: problems.append(f"WIFI_PASSWORD is {size(wifi_pw)} bytes; the device allows 20")
    if not host: problems.append("MQTT_HOST is empty")
    if size(server) > 27: problems.append(f"MQTT_HOST:PORT is {size(server)} bytes; keep it to 27 or fewer (longest seen)")
    if not user or size(user) > 16: problems.append("MQTT_USER must be 1-16 bytes")
    if not mqtt_pw or size(mqtt_pw) > 16: problems.append("MQTT_PASSWORD must be 1-16 bytes")
    summary = [f"Wi-Fi network : {ssid}  (password: {hidden(wifi_pw)})", f"MQTT server   : {server}", f"MQTT user     : {user}  (password: {hidden(mqtt_pw)})"]
    return summary, problems


def info_steps():
    """Only reads: nothing here changes the diffuser."""
    return [("read info", aroma_ble.frame(READ, 0x01)), ("read model", aroma_ble.frame(READ, 0x0d)), ("read MAC", aroma_ble.frame(READ, 0x0c))]


def send_steps(cfg):
    host, port = cfg.get("MQTT_HOST", ""), cfg.get("MQTT_PORT", "1883") or "1883"
    return info_steps() + [
        ("wi-fi", aroma_ble.frame(WRITE_CMD, WIFI_PARAM, padded(cfg.get("WIFI_SSID", ""), 20) + padded(cfg.get("WIFI_PASSWORD", ""), 20))),
        ("mqtt server", aroma_ble.frame(WRITE_CMD, 0x1a, length_prefixed(f"{host}:{port}"))),
        ("mqtt user", aroma_ble.frame(WRITE_CMD, 0x1b, length_prefixed(cfg.get("MQTT_USER", "")))),
        ("mqtt pass", aroma_ble.frame(WRITE_CMD, 0x1c, length_prefixed(cfg.get("MQTT_PASSWORD", "")))),
    ]


class ProvisionError(Exception): pass


async def run_steps(link, steps, say=print):
    """Send each step and wait for the right answer before the next, as provision.swift does: a read is answered by a read reply; a write by an ACK (and the
    Wi-Fi write also by a status byte, 00 meaning accepted in the original capture). A refusal or silence stops with a message instead of carrying on.
    `link` needs `await write(frame)` and `await next_frame(timeout)` -> (cmd, param, data) or None."""
    for name, frame in steps:
        say(f"-> {name}")
        await link.write(frame)
        command, parameter = frame[4], frame[5]                                      # a frame is: header (3 bytes), checksum, command, parameter, data...
        expect_read = command == READ
        wait_for_status = (not expect_read) and parameter == WIFI_PARAM
        deadline = asyncio.get_event_loop().time() + REPLY_TIMEOUT
        while True:
            left = deadline - asyncio.get_event_loop().time()
            reply = await link.next_frame(max(0.01, left)) if left > 0 else None
            if reply is None: raise ProvisionError(f"the diffuser did not answer '{name}' in {REPLY_TIMEOUT:.0f} s")
            cmd, param, data = reply
            if cmd == READ and expect_read: say("   ok"); break
            if cmd == WRITE_CMD and not expect_read:
                if data[:4] == b"NACK": raise ProvisionError(f"the diffuser refused '{name}'")
                say("   ack")
                if not wait_for_status: break
            elif cmd == STATUS and param == WIFI_PARAM and wait_for_status:
                say(f"   wi-fi status byte: {data[:1].hex() or '?'}  (00 = accepted in the capture)"); break
        await asyncio.sleep(STEP_PAUSE)
    say("all steps sent")


class BleLink:
    """The real Bluetooth connection (needs bleak). Not used by the tests, which give run_steps a fake."""
    def __init__(self, address=None, say=print): self.address, self.say, self.client, self.frames = address, say, None, None

    async def __aenter__(self):
        from bleak import BleakClient, BleakScanner                                  # imported here so the config checks work without bleak
        target = self.address
        if not target:
            seen = await BleakScanner.discover(timeout=12, return_adv=True)
            found = [(adv.rssi if adv.rssi is not None else -999, d, adv.local_name or d.name) for d, adv in seen.values() if (adv.local_name or d.name or "").startswith("diffuser.")]
            if not found: raise ProvisionError("no diffuser found over Bluetooth. Is it powered, close enough, and not connected to the vendor app or another phone?")
            found.sort(key=lambda item: item[0], reverse=True)
            if len(found) > 1: self.say(f"{len(found)} diffusers found; using the strongest (use --address to choose)")
            rssi, device, name = found[0]
            self.say(f"found {name}, rssi {rssi}")
            target = device
        last = None
        for attempt in range(3):                                                       # the diffuser sometimes needs a second try, with a pause
            try:
                self.client = BleakClient(target, timeout=20); await self.client.connect(); break
            except Exception as e:
                last = e; self.client = None; self.say(f"connect attempt {attempt + 1} failed ({type(e).__name__})"); await asyncio.sleep(3)
        if self.client is None: raise ProvisionError(f"could not connect to the diffuser ({type(last).__name__}). Move closer, and make sure nothing else is connected to it.")
        self.frames, assembler = asyncio.Queue(), aroma_ble.Assembler()
        await self.client.start_notify(aroma_ble.NOTIFY, lambda _, data: [self.frames.put_nowait(f) for f in assembler.feed(data)])
        return self

    async def __aexit__(self, *exc):
        if self.client is not None:
            try: await self.client.disconnect()
            except Exception: pass

    async def write(self, frame): await self.client.write_gatt_char(aroma_ble.WRITE, frame, response=True)

    async def next_frame(self, timeout):
        try: return await asyncio.wait_for(self.frames.get(), timeout)
        except asyncio.TimeoutError: return None


async def main(argv, say=print):
    args = [a for a in argv[1:] if not a.startswith("--")]
    flags = [a for a in argv[1:] if a.startswith("--")]
    address = None
    if "--address" in argv:
        i = argv.index("--address")
        if i + 1 >= len(argv): say("--address needs a value"); return 2
        address = argv[i + 1]; args = [a for a in args if a != address]
    if len(args) != 1 or any(f not in ("--send", "--check", "--address") for f in flags):
        say("usage: provision.py <config.local.env> [--send | --check] [--address ADDRESS]"); return 2
    if "--send" in flags and "--check" in flags: say("choose --send or --check, not both"); return 2
    try: cfg = load_env(args[0])
    except OSError: say(f"cannot read {args[0]}"); return 2
    summary, problems = check_config(cfg)
    for line in summary: say(line)
    if problems:
        say("\nProblems:"); [say(f" - {p}") for p in problems]; return 1
    if "--send" not in flags and "--check" not in flags:
        say("\nDry run OK. Nothing was sent. Re-run with --send to configure the device (or --check to test Bluetooth without changing anything).")
        return 0
    steps = send_steps(cfg) if "--send" in flags else info_steps()
    try:
        async with BleLink(address, say) as link: await run_steps(link, steps, say)
    except ImportError:
        say("This needs the bleak library: pip install bleak"); return 1
    except ProvisionError as e:
        say(f"\n{e}"); return 1
    if "--check" in flags: say("Check finished: nothing was changed on the diffuser.")
    return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main(sys.argv)))
