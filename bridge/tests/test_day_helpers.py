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

if __name__ == "__main__":
    unittest.main()
