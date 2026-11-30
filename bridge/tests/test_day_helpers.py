"""Tests for the bridge's day numbering and schedule validation (no network, no broker, no paho needed).
Run: python3 -m unittest discover -s bridge/tests"""
import os, sys, types, unittest

# aroma_bridge imports paho at module level; the helpers under test do not use it, so a stub is enough.
for name in ("paho", "paho.mqtt", "paho.mqtt.client"):
    sys.modules.setdefault(name, types.ModuleType(name))
sys.modules["paho.mqtt.client"].Client = object
sys.modules["paho.mqtt"].client = sys.modules["paho.mqtt.client"]
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import aroma_bridge as b
import aroma_ble

REAL_DAY = bytes.fromhex("0900130011000a003c" + "0000000011000a0078" + "0000000010000a0078" * 3)

class DayNumbering(unittest.TestCase):
    def test_monday_first_to_the_diffusers_wifi_bits(self):
        # Wi-Fi bit 0 = Sunday ... bit 6 = Saturday; our days: 0 = Monday ... 6 = Sunday
        self.assertEqual([b.wifi_bit(d) for d in range(7)], [1, 2, 3, 4, 5, 6, 0])

    def test_round_trip(self):
        for day in range(7):
            self.assertEqual(b.day_from_wifi_bit(b.wifi_bit(day)), day)

    def test_masks(self):
        self.assertEqual(b.wifi_mask_from_days(0b1000000), 0b0000001)   # Sunday only
        self.assertEqual(b.wifi_mask_from_days(0b0000010), 0b0000100)   # Tuesday only
        self.assertEqual(b.wifi_mask_from_days(0b0011111), 0b0111110)   # Monday..Friday
        self.assertEqual(b.wifi_mask_from_days(0b1100000), 0b1000001)   # Saturday + Sunday
        self.assertEqual(b.wifi_mask_from_days(0x7F), 0x7F)

class Validation(unittest.TestCase):
    def test_accepts_the_real_day(self):
        self.assertTrue(b.valid_day_block(REAL_DAY))

    def test_rejects_wrong_length_and_out_of_range_values(self):
        self.assertFalse(b.valid_day_block(REAL_DAY[:-1]))
        bad_hour = bytearray(REAL_DAY); bad_hour[0] = 24
        self.assertFalse(b.valid_day_block(bytes(bad_hour)))
        bad_minute = bytearray(REAL_DAY); bad_minute[3] = 60
        self.assertFalse(b.valid_day_block(bytes(bad_minute)))
        zero_spray = bytearray(REAL_DAY); zero_spray[5:7] = (0).to_bytes(2, "big")
        self.assertFalse(b.valid_day_block(bytes(zero_spray)))
        zero_pause = bytearray(REAL_DAY); zero_pause[7:9] = (0).to_bytes(2, "big")
        self.assertFalse(b.valid_day_block(bytes(zero_pause)))


class BrokerTlsOption(unittest.TestCase):
    def cfg(self, **env):
        import importlib
        old = {k: os.environ.get(k) for k in env}
        os.environ.update(env)
        try: return b.load_config()
        finally:
            for k, v in old.items():
                if v is None: os.environ.pop(k, None)
                else: os.environ[k] = v

    def test_off_by_default(self):
        c = self.cfg(HA_MQTT_HOST="broker")
        self.assertFalse(c['tls']); self.assertEqual(c['ca_file'], '')

    def test_on_with_a_certificate_file(self):
        for value in ('true', 'True', '1', 'yes'):
            c = self.cfg(HA_MQTT_HOST="broker", HA_MQTT_TLS=value, HA_MQTT_CA_FILE=" /ssl/broker.pem ")
            self.assertTrue(c['tls'], value); self.assertEqual(c['ca_file'], '/ssl/broker.pem')

    def test_false_means_off(self):
        self.assertFalse(self.cfg(HA_MQTT_HOST="broker", HA_MQTT_TLS="False")['tls'])

class StatusWatch(unittest.TestCase):
    def test_seconds_are_read_and_limited(self):
        self.assertEqual(b.parse_watch_seconds(b"45"), 45)
        self.assertEqual(b.parse_watch_seconds(b" 10 \n"), 10)
        self.assertEqual(b.parse_watch_seconds(b"99999"), 300, "a mistake cannot keep the diffuser polled for hours")
        self.assertEqual(b.parse_watch_seconds(b"0"), 1)
        self.assertEqual(b.parse_watch_seconds(b"-5"), 1)

    def test_empty_or_unreadable_uses_the_default(self):
        for payload in (b"", b"soon", b"\xff\xfe"): self.assertEqual(b.parse_watch_seconds(payload), 30)

# Real status blocks from a diffuser set to 15 s spray / 2 min rest (8 bytes of clock + a 15-byte block), read once a second.
SPRAYING_6_LEFT = bytes.fromhex("07ea0b1e09222701000101000600780800130001000000")
SPRAY_1_LEFT = bytes.fromhex("07ea0b1e09222b01000101000100780800130001000000")
REST_STARTS = bytes.fromhex("07ea0b1e09222c01000102000f00780800130001000000")
RESTING_5_LEFT = bytes.fromhex("07ea0b1e09242801000102000f00050800130001000000")
SPRAY_STARTS = bytes.fromhex("07ea0b1e09242d01000101000f00780800130001000000")

class CycleDecoding(unittest.TestCase):
    def test_spraying_shows_the_seconds_left_in_the_spray(self):
        self.assertEqual(b.decode_cycle(SPRAYING_6_LEFT), {"phase": "spray", "left": 6})
        self.assertEqual(b.decode_cycle(SPRAY_STARTS), {"phase": "spray", "left": 15})
        self.assertEqual(b.decode_cycle(SPRAY_1_LEFT), {"phase": "spray", "left": 1})

    def test_resting_shows_the_seconds_left_in_the_rest(self):
        self.assertEqual(b.decode_cycle(REST_STARTS), {"phase": "rest", "left": 120})
        self.assertEqual(b.decode_cycle(RESTING_5_LEFT), {"phase": "rest", "left": 5})

    def test_a_diffuser_that_is_not_running_is_idle(self):
        off = bytearray(SPRAYING_6_LEFT); off[9] = 0
        self.assertEqual(b.decode_cycle(bytes(off)), {"phase": "idle"})
        unknown = bytearray(SPRAYING_6_LEFT); unknown[10] = 7
        self.assertEqual(b.decode_cycle(bytes(unknown)), {"phase": "idle"}, "an unknown phase value must not be guessed")

    def test_a_block_of_the_wrong_size_is_not_decoded(self):
        self.assertIsNone(b.decode_cycle(SPRAYING_6_LEFT[:-1]))
        self.assertIsNone(b.decode_cycle(b""))

class PhaseSensor(unittest.TestCase):
    def test_states_follow_the_decoded_phase(self):
        self.assertEqual(b.phase_state({"phase": "spray", "left": 6}), "spraying")
        self.assertEqual(b.phase_state({"phase": "rest", "left": 90}), "resting")
        self.assertEqual(b.phase_state({"phase": "idle"}), "off")
        self.assertIsNone(b.phase_state(None))

    def test_the_next_read_is_just_after_the_phase_ends_within_limits(self):
        self.assertEqual(b.next_read_delay({"phase": "spray", "left": 15}), 16)
        self.assertEqual(b.next_read_delay({"phase": "spray", "left": 1}), 2)
        self.assertEqual(b.next_read_delay({"phase": "spray", "left": 0}), 2, "never hammer the diffuser")
        self.assertEqual(b.next_read_delay({"phase": "rest", "left": 120}), b.CYCLE_CHECK_SECONDS, "a long rest is still checked every 30 s")
        self.assertEqual(b.next_read_delay({"phase": "idle"}), b.CYCLE_CHECK_SECONDS)
        self.assertEqual(b.next_read_delay(None), b.CYCLE_CHECK_SECONDS)

    def test_a_short_spray_is_not_missed(self):
        # a 5 s spray: the first read in the spray sees at most 5 s left, so the next read comes within 6 s, before the spray is long over
        self.assertLessEqual(b.next_read_delay({"phase": "spray", "left": 5}), 6)

    def test_the_home_assistant_sensor_is_a_valid_enum_sensor(self):
        import json
        class D: mac = "aabbccddeeff"
        cfg = b.phase_sensor_config(D, "aroma/aabbccddeeff", {"identifiers": ["x"]})
        self.assertEqual(cfg["device_class"], "enum")
        self.assertEqual(cfg["options"], ["spraying", "resting", "off"])
        self.assertEqual(cfg["state_topic"], "aroma/aabbccddeeff/phase/state")
        self.assertEqual(cfg["unique_id"], "aroma_aabbccddeeff_phase")
        self.assertIn({"topic": "aroma/aabbccddeeff/availability"}, cfg["availability"])
        json.dumps(cfg)                                                       # must be serializable as the discovery payload
        for state in ("spray", "rest", "idle"):                               # every state the bridge can publish is one of the options
            self.assertIn(b.phase_state({"phase": state}), cfg["options"])

# An announcement shaped like the real one (S f1, 50 bytes): MAC (6), serial (15 characters), firmware, a separator byte, model. Made-up MAC and serial.
def announcement(mac=bytes([0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff]), serial=b"123456789012345", firmware=b"V1.0.20250419", model=b"A6/Pro300_2_SEG", sep=b"\x02"):
    return mac + serial + firmware + sep + model

class DeviceInfo(unittest.TestCase):
    def test_the_shape_matches_what_a_real_diffuser_sent(self):
        self.assertEqual(len(announcement()), 50)

    def test_identity_is_read_from_the_announcement(self):
        self.assertEqual(b.decode_announcement(announcement()),
                         {"wifiMac": "aa:bb:cc:dd:ee:ff", "serial": "123456789012345", "firmware": "V1.0.20250419", "model": "A6/Pro300_2_SEG"})

    def test_a_different_separator_or_more_than_one_still_works(self):
        got = b.decode_announcement(announcement(sep=b"\x00\x07\x01"))
        self.assertEqual((got["firmware"], got["model"]), ("V1.0.20250419", "A6/Pro300_2_SEG"))

    def test_a_single_text_field_is_not_guessed_to_be_both(self):
        got = b.decode_announcement(announcement(model=b""))
        self.assertNotIn("model", got); self.assertNotIn("firmware", got)
        self.assertEqual(got["wifiMac"], "aa:bb:cc:dd:ee:ff")

    def test_a_serial_that_is_not_text_is_dropped(self):
        got = b.decode_announcement(announcement(serial=b"\xff\xfe\x01" + b"5" * 12))
        self.assertNotIn("serial", got); self.assertEqual(got["model"], "A6/Pro300_2_SEG")

    def test_too_short_to_be_an_announcement_is_not_decoded(self):
        self.assertIsNone(b.decode_announcement(announcement()[:20]))
        self.assertIsNone(b.decode_announcement(b""))

    def test_the_home_assistant_device_page_gets_the_real_details_once_known(self):
        class D: mac = "aabbccddeeff"; info = {}
        before = b.ha_device(D)
        self.assertEqual(before["model"], "diffuser"); self.assertNotIn("sw_version", before); self.assertNotIn("serial_number", before)
        D.info = {"model": "A6/Pro300_2_SEG", "firmware": "V1.0.20250419", "serial": "123456789012345"}
        after = b.ha_device(D)
        self.assertEqual((after["model"], after["sw_version"], after["serial_number"]), ("A6/Pro300_2_SEG", "V1.0.20250419", "123456789012345"))
        self.assertEqual(after["identifiers"], before["identifiers"], "the device keeps its identity so Home Assistant updates it in place")

class Diagnostics(unittest.TestCase):
    def test_the_version_in_the_code_matches_the_add_on_config(self):
        import re
        with open(os.path.join(os.path.dirname(__file__), "..", "config.yaml")) as f: config = f.read()
        self.assertEqual(re.search(r'^version: "([^"]+)"', config, re.M).group(1), b.BRIDGE_VERSION)

    def test_the_diag_message_holds_only_kinds_and_lengths_never_contents(self):
        import json
        class D(b.Device):
            def __init__(self): self.mac = "aabbccddeeff"; self.diag = {"sys": [], "bus": [], "bluetooth": []}
        d = D(); published = []
        b.publish = lambda topic, payload, retain=True: published.append((topic, payload))
        d.note('sys', 77); d.note('sys', 109); d.note('bus', "Sf1:50"); d.note('bluetooth', "read ok")
        body = json.loads(published[-1][1])
        self.assertEqual(body, {"bridge": b.BRIDGE_VERSION, "sys": [77, 109], "bus": ["Sf1:50"], "bluetooth": ["read ok"]})
        self.assertTrue(all(isinstance(x, int) for x in body["sys"]) and all(isinstance(x, str) and len(x) < 12 for x in body["bus"]))

    def test_notes_are_not_repeated_and_are_capped(self):
        class D(b.Device):
            def __init__(self): self.mac = "aabbccddeeff"; self.diag = {"sys": [], "bus": [], "bluetooth": []}
        d = D(); published = []
        b.publish = lambda topic, payload, retain=True: published.append(payload)
        d.note('sys', 33); d.note('sys', 33)
        self.assertEqual((d.diag["sys"], len(published)), ([33], 1), "a repeat adds nothing and republishes nothing")
        for i in range(40): d.note('sys', 100 + i)
        self.assertEqual(len(d.diag["sys"]), 12)

def ble_info_block(model=b"A6/Pro300_2_SEG", firmware=b"V1.0.20250419", unknown=b"\x01\x02", serial=b"123456789012345"):
    return model.ljust(20, b"\0") + firmware.ljust(20, b"\0") + unknown + serial          # the Bluetooth layout (made-up serial)

class BluetoothFraming(unittest.TestCase):
    def test_a_request_matches_a_frame_the_vendor_app_really_sends(self):
        self.assertEqual(aroma_ble.frame(0x57, 0x03, b"\x00"), bytes.fromhex("a5aaac54570300c5ccca"))      # fan off, captured from the vendor app
        self.assertEqual(aroma_ble.frame(0x52, 0x0d), bytes.fromhex("a5aaac5f520dc5ccca"))

    def test_notifications_are_joined_into_whole_frames(self):
        reply = aroma_ble.HEADER + bytes([0x5f ^ 0]) + b"" + aroma_ble.TRAILER                 # placeholder, replaced below
        body = bytes([0x52, 0x0c, 1, 2, 3, 4, 5, 6]); check = 0
        for byte in body: check ^= byte
        whole = aroma_ble.HEADER + bytes([check]) + body + aroma_ble.TRAILER
        asm = aroma_ble.Assembler(); got = []
        for i in range(0, len(whole), 5): got += asm.feed(whole[i:i + 5])                       # arrives in small pieces, like Bluetooth notifications
        self.assertEqual(got, [(0x52, 0x0c, bytes([1, 2, 3, 4, 5, 6]))])

    def test_two_frames_in_one_chunk_and_junk_before_are_handled(self):
        def make(param, data):
            body = bytes([0x52, param]) + data; check = 0
            for byte in body: check ^= byte
            return aroma_ble.HEADER + bytes([check]) + body + aroma_ble.TRAILER
        got = aroma_ble.Assembler().feed(b"\x00\x01junk" + make(0x03, b"\x10") + make(0x08, b"\x01"))
        self.assertEqual(got, [(0x52, 0x03, b"\x10"), (0x52, 0x08, b"\x01")])

    def test_a_frame_with_a_wrong_checksum_is_dropped(self):
        good = aroma_ble.frame(0x52, 0x03, b"\x10"); bad = good[:3] + bytes([good[3] ^ 0xff]) + good[4:]
        self.assertEqual(aroma_ble.Assembler().feed(bad), [])
        self.assertEqual(aroma_ble.Assembler().feed(bad + good), [(0x52, 0x03, b"\x10")], "and the next good frame still comes through")

class BluetoothIdentity(unittest.TestCase):
    def test_model_firmware_and_serial(self):
        self.assertEqual(aroma_ble.decode_identity(0x0d, ble_info_block()),
                         {"model": "A6/Pro300_2_SEG", "firmware": "V1.0.20250419", "serial": "123456789012345"})

    def test_the_wifi_address(self):
        self.assertEqual(aroma_ble.decode_identity(0x0c, bytes([0xaa, 0xbb, 0xcc, 0x0d, 0xee, 0xff])), {"wifiMac": "aa:bb:cc:0d:ee:ff"})
        self.assertIsNone(aroma_ble.decode_identity(0x0c, b"\x01\x02"))

    def test_shorter_or_odd_replies_give_only_what_fits(self):
        self.assertEqual(aroma_ble.decode_identity(0x0d, ble_info_block()[:40]), {"model": "A6/Pro300_2_SEG", "firmware": "V1.0.20250419"})
        self.assertNotIn("serial", aroma_ble.decode_identity(0x0d, ble_info_block(serial=b"\xff\xfe" + b"5" * 13)))
        self.assertIsNone(aroma_ble.decode_identity(0x0d, b"\0" * 57))
        self.assertIsNone(aroma_ble.decode_identity(0x25, ble_info_block()))

class SharedInfo(unittest.TestCase):
    def setUp(self):
        self._saved = (b.publish, b.CFG, b.log, aroma_ble.read_identity)
        self.addCleanup(lambda: (setattr(b, "publish", self._saved[0]), setattr(b, "CFG", self._saved[1]), setattr(b, "log", self._saved[2]),
                                 setattr(aroma_ble, "read_identity", self._saved[3]), b.KNOWN_INFO.clear(), b.DEVICES.clear()))
        b.KNOWN_INFO.clear(); b.DEVICES.clear(); self.published = []
        b.publish = lambda topic, payload, retain=True: self.published.append((topic, payload))
        b.CFG = dict(b.CFG, prefix="homeassistant", bluetooth_info=True)
        b.log = lambda *a, **k: None                                          # keep the test output quiet
        class D(b.Device):
            def __init__(inner, mac="aabbccddeeff"):
                inner.mac = mac; inner.info = dict(b.KNOWN_INFO.get(mac, {})); inner.diag = {"sys": [], "bus": [], "bluetooth": []}; inner.state = {}; inner.ble_lock = __import__("threading").Lock()
        self.D = D

    def test_only_known_fields_of_the_right_kind_are_kept(self):
        got = b.clean_info({"model": "X1", "firmware": 5, "serial": "bad\x00text", "wifiMac": "aa:bb", "extra": "ignored", "junk": [1]})
        self.assertEqual(got, {"model": "X1", "wifiMac": "aa:bb"})
        self.assertEqual(b.clean_info({"model": "x" * 65}), {})
        self.assertEqual(b.clean_info("not a dict"), {})

    def test_new_details_are_stored_published_and_put_on_the_device_page(self):
        dev = self.D()
        self.assertTrue(b.apply_info(dev, {"model": "M", "firmware": "F", "serial": "S"}))
        self.assertEqual(dev.info, {"model": "M", "firmware": "F", "serial": "S"})
        topics = [t for t, _ in self.published]
        self.assertIn("aroma/aabbccddeeff/info", topics)
        self.assertTrue(any(t.endswith("/diffuser/config") for t in topics), "Home Assistant's device record is refreshed")
        self.assertEqual(b.KNOWN_INFO["aabbccddeeff"]["model"], "M")

    def test_details_that_add_nothing_publish_nothing_so_our_own_message_cannot_echo(self):
        dev = self.D(); b.apply_info(dev, {"model": "M", "firmware": "F", "serial": "S"})
        before = len(self.published)
        self.assertFalse(b.apply_info(dev, {"model": "M", "firmware": "F", "serial": "S"}))
        self.assertFalse(b.apply_info(dev, {"model": "M"}))
        self.assertEqual(len(self.published), before)

    def test_a_partial_update_never_erases_what_is_known(self):
        dev = self.D(); b.apply_info(dev, {"model": "M", "firmware": "F", "serial": "S"})
        b.apply_info(dev, {"wifiMac": "aa:bb:cc:dd:ee:ff"})
        self.assertEqual(dev.info, {"model": "M", "firmware": "F", "serial": "S", "wifiMac": "aa:bb:cc:dd:ee:ff"})

    def test_a_phone_sharing_details_reaches_a_connected_diffuser(self):
        dev = self.D(); b.DEVICES["aabbccddeeff"] = dev
        class M: topic = "aroma/aabbccddeeff/info"; payload = b'{"model":"M","firmware":"F","serial":"S","wifiMac":"aa:bb:cc:dd:ee:ff"}'
        b.on_message(None, None, M)
        self.assertEqual(dev.info["model"], "M")
        self.assertTrue(any(t.endswith("/diffuser/config") for t, _ in self.published))

    def test_details_stored_before_the_diffuser_connects_are_waiting_for_it(self):
        class M: topic = "aroma/aabbccddeeff/info"; payload = b'{"model":"M","firmware":"F","serial":"S"}'
        b.on_message(None, None, M)                                         # the retained message arrives first, at startup
        self.assertEqual(self.D().info, {"model": "M", "firmware": "F", "serial": "S"})

    def test_garbage_in_the_info_topic_is_ignored(self):
        for payload in (b"not json", b"[1,2]", b"\xff\xfe", b"{}", b'{"model": 5}'):
            class M: topic = "aroma/aabbccddeeff/info"
            M.payload = payload
            b.on_message(None, None, M)
        self.assertEqual(b.KNOWN_INFO, {})

class SignalStrength(unittest.TestCase):
    def test_a_plain_word_for_each_range(self):
        for dbm, word in [(-40, "strong"), (-60, "strong"), (-61, "good"), (-70, "good"), (-71, "fair"), (-80, "fair"), (-81, "weak"), (-90, "weak"), (-91, "very weak"), (-100, "very weak")]:
            self.assertEqual(aroma_ble.signal_quality(dbm), word, dbm)

    def test_how_much_stronger_it_should_be(self):
        self.assertEqual(aroma_ble.extra_db_wanted(-88), 13)
        self.assertEqual(aroma_ble.extra_db_wanted(-75), 0)
        self.assertEqual(aroma_ble.extra_db_wanted(-60), 0, "a signal that is already strong needs nothing")

    def test_the_diag_message_records_the_best_and_latest_readings(self):
        import json
        class D(b.Device):
            def __init__(self): self.mac = "aabbccddeeff"; self.diag = {"sys": [], "bus": [], "bluetooth": []}; self.info = {}
        d = D(); published = []
        saved = b.publish; saved_cfg = b.CFG; b.CFG = dict(b.CFG, prefix="homeassistant"); b.publish = lambda topic, payload, retain=True: published.append((topic, payload))
        try:
            d.note_signal(-88)
            self.assertEqual(json.loads(published[-1][1])["signal"], {"bestDbm": -88, "lastDbm": -88, "quality": "weak", "extraDbWanted": 13})
            d.note_signal(-95)                                                         # a worse moment: the best stays, the latest moves
            self.assertEqual(json.loads(published[-1][1])["signal"], {"bestDbm": -88, "lastDbm": -95, "quality": "weak", "extraDbWanted": 13})
            d.note_signal(-70)
            self.assertEqual(json.loads(published[-1][1])["signal"], {"bestDbm": -70, "lastDbm": -70, "quality": "good", "extraDbWanted": 0})
            count = len(published); d.note_signal(-70)
            self.assertEqual(len(published), count, "a repeat of the same reading publishes nothing")
            self.assertEqual(json.loads(published[-1][1])["bridge"], b.BRIDGE_VERSION)
        finally: b.publish = saved; b.CFG = saved_cfg


class SignalSensor(unittest.TestCase):
    def setUp(self): SharedInfo.setUp(self)

    def configs(self, suffix):
        import json
        return [json.loads(p) for topic, p in self.published if topic.endswith(suffix)]

    def test_the_sensor_is_a_read_only_diagnostic_in_dbm(self):
        dev = self.D()
        cfg = b.signal_sensor_config(dev, "aroma/aabbccddeeff", b.ha_device(dev))
        self.assertEqual((cfg["device_class"], cfg["unit_of_measurement"], cfg["entity_category"], cfg["state_class"]), ("signal_strength", "dBm", "diagnostic", "measurement"))
        self.assertEqual(cfg["state_topic"], "aroma/aabbccddeeff/bluetooth/signal")
        self.assertEqual(cfg["json_attributes_topic"], cfg["state_topic"], "the quality word and the dB wanted ride along as attributes")
        self.assertEqual(cfg["value_template"], "{{ value_json.bestDbm }}")
        self.assertNotIn("command_topic", cfg, "it can only be read")
        self.assertEqual(cfg["unique_id"], "aroma_aabbccddeeff_bt_signal")
        self.assertIn({"topic": "aroma/aabbccddeeff/availability"}, cfg["availability"])
        self.assertEqual(cfg["device"]["identifiers"], b.ha_device(dev)["identifiers"], "it belongs to the diffuser's own device page")

    def test_there_is_no_sensor_until_the_bridge_has_heard_the_diffuser(self):
        dev = self.D()
        b.discovery(dev)
        self.assertEqual(self.configs("/bt_signal/config"), [], "no permanently empty sensor for someone whose Bluetooth does not work")
        self.assertEqual(len(self.configs("/phase/config")), 1, "the other entities are unaffected")

    def test_the_first_reading_creates_the_sensor_and_publishes_its_value(self):
        import json
        dev = self.D()
        dev.note_signal(-86)
        self.assertEqual(len(self.configs("/bt_signal/config")), 1)
        state = [json.loads(p) for topic, p in self.published if topic == "aroma/aabbccddeeff/bluetooth/signal"]
        self.assertEqual(state, [{"bestDbm": -86, "lastDbm": -86, "quality": "weak", "extraDbWanted": 11}])

    def test_later_readings_update_the_value_without_recreating_the_sensor(self):
        dev = self.D()
        dev.note_signal(-86); dev.note_signal(-90); dev.note_signal(-80)
        self.assertEqual(len(self.configs("/bt_signal/config")), 1, "created once")
        values = [p for topic, p in self.published if topic == "aroma/aabbccddeeff/bluetooth/signal"]
        self.assertEqual(len(values), 3)
        self.assertEqual(__import__("json").loads(values[-1])["bestDbm"], -80)

    def test_the_sensor_comes_back_with_every_later_discovery_so_a_home_assistant_restart_keeps_it(self):
        dev = self.D(); dev.note_signal(-86); self.published.clear()
        b.discovery(dev)
        self.assertEqual(len(self.configs("/bt_signal/config")), 1)

class BluetoothWorker(unittest.TestCase):
    def setUp(self):
        SharedInfo.setUp(self)
        self.slept = []; b.time = type("T", (), {"sleep": staticmethod(lambda s: self.slept.append(s)), "time": staticmethod(__import__("time").time)})
        b.log = lambda *a, **k: None

    def tearDown(self): b.time = __import__("time")             # (the other replaced things are restored by SharedInfo's cleanup)

    def test_the_retries_start_soon_and_space_out(self):
        self.assertEqual(b.BLE_RETRY_DELAYS[0], 30)
        self.assertEqual(list(b.BLE_RETRY_DELAYS), sorted(b.BLE_RETRY_DELAYS))
        self.assertGreaterEqual(b.BLE_RETRY_DELAYS[-1], 3600)

    def test_a_successful_read_is_applied_and_stops_the_retries(self):
        dev = self.D(); b.DEVICES[dev.mac] = dev; calls = []
        async def fake(want_mac=None, log=None): calls.append(want_mac); return {"model": "M", "firmware": "F", "serial": "S", "wifiMac": "aa:bb:cc:dd:ee:ff"}, "read ok", -62
        aroma_ble.read_identity = fake
        b.ble_info_worker(dev)
        self.assertEqual(calls, ["aabbccddeeff"], "it asks for this diffuser by its Wi-Fi address, and only once")
        self.assertEqual(dev.info["model"], "M"); self.assertIn("read ok", dev.diag["bluetooth"])

    def test_details_already_known_mean_no_bluetooth_at_all(self):
        dev = self.D(); dev.info = {"model": "M", "firmware": "F", "serial": "S"}; b.DEVICES[dev.mac] = dev; calls = []
        async def fake(**k): calls.append(1)
        aroma_ble.read_identity = fake
        b.ble_info_worker(dev)
        self.assertEqual(calls, [])

    def test_the_signal_is_recorded_even_when_the_connection_fails(self):
        dev = self.D(); b.DEVICES[dev.mac] = dev
        async def fake(**k): return None, "found a diffuser but could not connect: TimeoutError", -88
        aroma_ble.read_identity = fake
        self.assertEqual(b.ble_attempt(dev), 'retry')
        self.assertEqual(dev.diag["signal"]["quality"], "weak"); self.assertEqual(dev.diag["signal"]["extraDbWanted"], 13)
        self.assertEqual(dev.diag["bluetooth"], ["found a diffuser but could not connect: TimeoutError"], "and the reason is still recorded")

    def test_no_signal_reading_leaves_the_message_without_one(self):
        dev = self.D(); b.DEVICES[dev.mac] = dev
        async def fake(**k): return None, "no diffuser advertising (saw 3 other Bluetooth devices)", None
        aroma_ble.read_identity = fake
        b.ble_attempt(dev)
        self.assertNotIn("signal", dev.diag)

    def test_the_schedule_repeats_its_last_gap_forever(self):
        self.assertEqual([b.ble_delay(i) for i in range(8)], [30, 300, 900, 3600, 21600, 21600, 21600, 21600])

    def test_no_diffuser_answering_keeps_trying_for_as_long_as_it_stays_connected(self):
        dev = self.D(); b.DEVICES[dev.mac] = dev; calls = []
        async def fake(**k):
            calls.append(1)
            if len(calls) == 7: del b.DEVICES[dev.mac]                     # the diffuser disconnects after the seventh try
            return None, "no diffuser advertising (saw 4 other Bluetooth devices)", None
        aroma_ble.read_identity = fake
        b.ble_info_worker(dev)
        self.assertEqual(len(calls), 7, "it did not give up after the first five")
        self.assertEqual(self.slept, [30, 300, 900, 3600, 21600, 21600, 21600, 21600], "the eighth wait is the one after which it notices the diffuser has gone")
        self.assertEqual(dev.diag["bluetooth"], ["no diffuser advertising (saw 4 other Bluetooth devices)"], "the reason is what is recorded, so the cause is visible")

    def test_asking_for_a_refresh_reads_now_even_when_the_details_are_known(self):
        dev = self.D(); dev.info = {"model": "M", "firmware": "F", "serial": "S"}; b.DEVICES[dev.mac] = dev; calls = []
        async def fake(**k): calls.append(1); return {"model": "M", "firmware": "F2", "serial": "S"}, "read ok", -70
        aroma_ble.read_identity = fake
        started = []
        class Sync:
            def __init__(inner, target, args=(), daemon=None): inner.target, inner.args = target, args
            def start(inner): started.append(1); inner.target(*inner.args)
        real = b.threading.Thread; b.threading.Thread = Sync
        try:
            class M: topic = "aroma/aabbccddeeff/info/refresh"; payload = b"1"
            b.on_message(None, None, M)
        finally: b.threading.Thread = real
        self.assertEqual((len(calls), len(started)), (1, 1))
        self.assertEqual(dev.info["firmware"], "F2", "a newer reading replaces the old one")

    def test_a_refresh_for_an_unknown_diffuser_or_with_bluetooth_off_does_nothing(self):
        calls = []
        async def fake(**k): calls.append(1); return None, "x", None
        aroma_ble.read_identity = fake
        class M: topic = "aroma/aabbccddeeff/info/refresh"; payload = b"1"
        b.on_message(None, None, M)                                         # not connected
        dev = self.D(); b.DEVICES[dev.mac] = dev; b.CFG = dict(b.CFG, bluetooth_info=False)
        b.on_message(None, None, M)                                         # connected, but switched off
        self.assertEqual(calls, [])

    def test_two_bluetooth_sessions_never_run_at_once(self):
        dev = self.D(); calls = []
        async def fake(**k): calls.append(1); return None, "x", None
        aroma_ble.read_identity = fake
        dev.ble_lock.acquire()                                              # a session is already running
        self.assertEqual(b.ble_attempt(dev), 'retry'); self.assertEqual(calls, [])
        dev.ble_lock.release()
        self.assertEqual(b.ble_attempt(dev), 'retry'); self.assertEqual(calls, [1])

    def test_a_missing_bluetooth_library_is_reported_once_and_does_not_retry(self):
        dev = self.D(); b.DEVICES[dev.mac] = dev; calls = []
        async def fake(**k): calls.append(1); raise ImportError("no bleak")
        aroma_ble.read_identity = fake
        b.ble_info_worker(dev)
        self.assertEqual(len(calls), 1); self.assertTrue(any(x.startswith("unavailable") for x in dev.diag["bluetooth"]))

    def test_any_other_failure_is_noted_and_never_escapes(self):
        dev = self.D(); b.DEVICES[dev.mac] = dev
        async def fake(**k): raise RuntimeError("adapter missing")
        aroma_ble.read_identity = fake
        self.assertEqual(b.ble_attempt(dev), 'retry')                       # must return normally, and say to try again later
        self.assertIn("failed: RuntimeError", dev.diag["bluetooth"])

    def test_it_can_be_switched_off_and_a_gone_diffuser_stops_it(self):
        dev = self.D(); b.DEVICES[dev.mac] = dev; calls = []
        async def fake(**k): calls.append(1)
        aroma_ble.read_identity = fake
        b.CFG = dict(b.CFG, bluetooth_info=False); b.ble_info_worker(dev)
        b.CFG = dict(b.CFG, bluetooth_info=True); del b.DEVICES[dev.mac]; b.ble_info_worker(dev)
        self.assertEqual(calls, [])

    def test_the_setting_defaults_to_on(self):
        old = {k: os.environ.pop(k, None) for k in ("BLUETOOTH_INFO",)}
        try:
            os.environ["HA_MQTT_HOST"] = "broker"
            self.assertTrue(b.load_config()["bluetooth_info"])
            for off in ("false", "False", "0", "no", "off"):
                os.environ["BLUETOOTH_INFO"] = off; self.assertFalse(b.load_config()["bluetooth_info"], off)
            os.environ["BLUETOOTH_INFO"] = "true"; self.assertTrue(b.load_config()["bluetooth_info"])
        finally:
            os.environ.pop("HA_MQTT_HOST", None); os.environ.pop("BLUETOOTH_INFO", None)
            for k, v in old.items():
                if v is not None: os.environ[k] = v


if __name__ == "__main__":
    unittest.main()
