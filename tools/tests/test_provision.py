"""Tests for tools/provision.py: the config checks, the exact bytes it would send, and the step-by-step logic against a simulated diffuser (no Bluetooth needed).
Run: python3 -m unittest discover -s tools/tests"""
import asyncio, io, os, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
import provision as p
import aroma_ble

OK = {"WIFI_SSID": "ExampleNet", "WIFI_PASSWORD": "wifipass", "MQTT_HOST": "192.168.1.20", "MQTT_PORT": "1890", "MQTT_USER": "placeholder", "MQTT_PASSWORD": "placeholder"}


def reply(cmd, param, data=b""):
    return (cmd, param, data)


class FakeDiffuser:
    """Answers like the real one, as recorded by provision.swift: a read gets a read reply; a write gets an ACK, and the Wi-Fi write also a status byte."""
    def __init__(self, refuse=None, silent_on=None, wifi_status=b"\x00"):
        self.written, self.queue, self.refuse, self.silent_on, self.wifi_status = [], [], refuse, silent_on, wifi_status

    async def write(self, frame):
        self.written.append(frame)
        cmd, param = frame[4], frame[5]
        if self.silent_on == param: return
        if cmd == 0x52: self.queue.append(reply(0x52, param, b"x"))
        elif param == self.refuse: self.queue.append(reply(0x57, param, b"NACK"))
        else:
            self.queue.append(reply(0x57, param, b"ACK"))
            if param == 0x0e: self.queue.append(reply(0x53, 0x0e, self.wifi_status))

    async def next_frame(self, timeout):
        return self.queue.pop(0) if self.queue else None


def run(coro): return asyncio.run(coro)


class Config(unittest.TestCase):
    def test_a_good_config_has_no_problems_and_hides_passwords(self):
        summary, problems = p.check_config(OK)
        self.assertEqual(problems, [])
        text = "\n".join(summary)
        self.assertNotIn("wifipass", text)                                                    # the passwords are never printed
        self.assertIn("8 chars, hidden", text); self.assertIn("MQTT server   : 192.168.1.20:1890", text)

    def test_every_limit_the_diffuser_imposes_is_checked(self):
        bad = dict(OK, WIFI_SSID="x" * 21, WIFI_PASSWORD="y" * 21, MQTT_HOST="h" * 30, MQTT_USER="u" * 17, MQTT_PASSWORD="")
        _, problems = p.check_config(bad)
        joined = " | ".join(problems)
        for expected in ("WIFI_SSID is 21 bytes", "WIFI_PASSWORD is 21 bytes", "MQTT_HOST:PORT", "MQTT_USER must be", "MQTT_PASSWORD must be"):
            self.assertIn(expected, joined)

    def test_limits_count_bytes_not_characters(self):
        _, problems = p.check_config(dict(OK, WIFI_SSID="é" * 11))                           # 11 characters but 22 bytes
        self.assertTrue(any("22 bytes" in x for x in problems))

    def test_empty_values_are_problems(self):
        _, problems = p.check_config({})
        self.assertTrue(any("WIFI_SSID is empty" in x for x in problems)); self.assertTrue(any("MQTT_HOST is empty" in x for x in problems))

    def test_the_port_defaults_to_1883(self):
        self.assertEqual(p.check_config(dict(OK, MQTT_PORT=""))[0][1], "MQTT server   : 192.168.1.20:1883")

    def test_the_file_format_matches_the_swift_tool(self):
        with tempfile.NamedTemporaryFile("w", suffix=".env", delete=False) as f:
            f.write("# comment\n\n  WIFI_SSID=Net  \nWIFI_PASSWORD=a=b=c\nnot a setting\nMQTT_HOST=h\n")
        try: cfg = p.load_env(f.name)
        finally: os.unlink(f.name)
        self.assertEqual(cfg["WIFI_SSID"], "Net"); self.assertEqual(cfg["WIFI_PASSWORD"], "a=b=c", "a value may contain '='"); self.assertEqual(cfg["MQTT_HOST"], "h")
        self.assertNotIn("not a setting", cfg)


class Bytes(unittest.TestCase):
    """The exact frames. Expected values are written out by hand from the documented layout, and were also compared with the Swift tool's own functions."""
    def test_the_read_frames(self):
        steps = dict(p.send_steps(OK))
        self.assertEqual(steps["read info"], bytes.fromhex("a5aaac53520" + "1c5ccca"))
        self.assertEqual(steps["read model"], bytes.fromhex("a5aaac5f520dc5ccca"))
        self.assertEqual(steps["read MAC"], bytes.fromhex("a5aaac5e520cc5ccca"))

    def test_the_step_order(self):
        self.assertEqual([n for n, _ in p.send_steps(OK)], ["read info", "read model", "read MAC", "wi-fi", "mqtt server", "mqtt user", "mqtt pass"])
        self.assertEqual([n for n, _ in p.info_steps()], ["read info", "read model", "read MAC"], "--check never includes a write")
        self.assertTrue(all(f[4] == 0x52 for _, f in p.info_steps()), "every --check step is a read")

    def test_the_wifi_frame_is_two_zero_padded_20_byte_fields(self):
        frame = dict(p.send_steps(OK))["wi-fi"]
        body = frame[6:-3]                                                                  # after header, checksum, command, parameter (data only)
        self.assertEqual((frame[4], frame[5], len(body)), (0x57, 0x0e, 40))
        self.assertEqual(body[:20], b"ExampleNet".ljust(20, b"\0")); self.assertEqual(body[20:], b"wifipass".ljust(20, b"\0"))

    def test_the_mqtt_fields_are_length_prefixed(self):
        steps = dict(p.send_steps(OK))
        self.assertEqual(steps["mqtt server"][6:-3], bytes([len(b"192.168.1.20:1890")]) + b"192.168.1.20:1890")
        self.assertEqual(steps["mqtt user"][6:-3], bytes([11]) + b"placeholder")
        self.assertEqual((steps["mqtt server"][5], steps["mqtt user"][5], steps["mqtt pass"][5]), (0x1a, 0x1b, 0x1c))

    def test_every_frame_has_a_valid_checksum_and_framing(self):
        for name, frame in p.send_steps(OK):
            self.assertEqual(frame[:3], aroma_ble.HEADER, name); self.assertEqual(frame[-3:], aroma_ble.TRAILER, name)
            check = 0
            for byte in frame[4:-3]: check ^= byte
            self.assertEqual(frame[3], check, name)
        self.assertEqual(aroma_ble.Assembler().feed(dict(p.send_steps(OK))["wi-fi"])[0][1], 0x0e, "the bridge's own parser reads it back")


class Steps(unittest.TestCase):
    def test_a_normal_send_goes_through_in_order(self):
        diffuser, said = FakeDiffuser(), []
        orig = p.STEP_PAUSE; p.STEP_PAUSE = 0
        try: run(p.run_steps(diffuser, p.send_steps(OK), said.append))
        finally: p.STEP_PAUSE = orig
        self.assertEqual([f[5] for f in diffuser.written], [0x01, 0x0d, 0x0c, 0x0e, 0x1a, 0x1b, 0x1c])
        self.assertEqual(said[-1], "all steps sent"); self.assertIn("   wi-fi status byte: 00  (00 = accepted in the capture)", said)

    def test_check_mode_writes_nothing(self):
        diffuser = FakeDiffuser(); orig = p.STEP_PAUSE; p.STEP_PAUSE = 0
        try: run(p.run_steps(diffuser, p.info_steps(), lambda m: None))
        finally: p.STEP_PAUSE = orig
        self.assertTrue(all(f[4] == 0x52 for f in diffuser.written), "only reads were sent")

    def test_a_refusal_stops_the_send(self):
        diffuser = FakeDiffuser(refuse=0x1a); orig = p.STEP_PAUSE; p.STEP_PAUSE = 0
        try:
            with self.assertRaises(p.ProvisionError) as ctx: run(p.run_steps(diffuser, p.send_steps(OK), lambda m: None))
        finally: p.STEP_PAUSE = orig
        self.assertIn("refused 'mqtt server'", str(ctx.exception))
        self.assertEqual([f[5] for f in diffuser.written][-1], 0x1a, "nothing after the refused step was sent")

    def test_silence_stops_the_send_with_a_clear_message(self):
        diffuser = FakeDiffuser(silent_on=0x0e); orig = (p.STEP_PAUSE, p.REPLY_TIMEOUT); p.STEP_PAUSE, p.REPLY_TIMEOUT = 0, 0.05
        try:
            with self.assertRaises(p.ProvisionError) as ctx: run(p.run_steps(diffuser, p.send_steps(OK), lambda m: None))
        finally: p.STEP_PAUSE, p.REPLY_TIMEOUT = orig
        self.assertIn("did not answer 'wi-fi'", str(ctx.exception))

    def test_the_wifi_step_waits_for_its_status_before_the_next(self):
        class StatusFirst(FakeDiffuser):                                                    # the status byte can arrive before the ACK
            async def write(self, frame):
                await super().write(frame)
                if frame[5] == 0x0e and len(self.queue) > 1: self.queue.reverse()
        diffuser = StatusFirst(); orig = p.STEP_PAUSE; p.STEP_PAUSE = 0
        try: run(p.run_steps(diffuser, p.send_steps(OK), lambda m: None))
        finally: p.STEP_PAUSE = orig
        self.assertEqual(len(diffuser.written), 7)


class Command(unittest.TestCase):
    def go(self, argv):
        out = []
        code = run(p.main(["provision.py"] + argv, out.append))
        return code, "\n".join(out)

    def write_cfg(self, cfg):
        f = tempfile.NamedTemporaryFile("w", suffix=".env", delete=False); f.write("\n".join(f"{k}={v}" for k, v in cfg.items())); f.close()
        self.addCleanup(os.unlink, f.name); return f.name

    def test_a_dry_run_succeeds_and_sends_nothing(self):
        code, text = self.go([self.write_cfg(OK)])
        self.assertEqual(code, 0); self.assertIn("Dry run OK. Nothing was sent.", text); self.assertNotIn("wifipass", text)

    def test_a_bad_config_stops_before_any_bluetooth(self):
        code, text = self.go([self.write_cfg(dict(OK, WIFI_SSID="x" * 30))])
        self.assertEqual(code, 1); self.assertIn("Problems:", text)

    def test_usage_mistakes_are_refused(self):
        self.assertEqual(self.go([])[0], 2)
        self.assertEqual(self.go([self.write_cfg(OK), "--send", "--check"])[0], 2)
        self.assertEqual(self.go([self.write_cfg(OK), "--bogus"])[0], 2)
        self.assertEqual(self.go(["/no/such/file.env"])[0], 2)


if __name__ == "__main__":
    unittest.main()
