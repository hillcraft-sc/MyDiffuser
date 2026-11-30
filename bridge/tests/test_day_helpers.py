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

if __name__ == "__main__":
    unittest.main()
