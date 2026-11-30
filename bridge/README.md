# MyDiffuser bridge (Home Assistant add-on)

Runs a small server that your Aroma-Link / Aromadd Wi-Fi diffuser connects to *instead of* the vendor's cloud, and republishes the diffuser to your MQTT
broker with Home Assistant discovery. On one device page in Home Assistant you get:

- **Diffuser** and **Fan** switches
- a **Spray phase** sensor (`spraying`, `resting` or `off`), kept right without polling the diffuser hard
- the diffuser's real **model, firmware and serial number** on the device page
- a diagnostic **Bluetooth signal** sensor, once the add-on has heard the diffuser by Bluetooth
- the weekly schedule and the live spray phase over MQTT, which the iPhone app uses

**Status:** running day to day on Home Assistant OS (a Raspberry Pi) with the Mosquitto broker app 7.1.3 and one diffuser (the Aromadd U5W, firmware
`V1.0.20250419`). It has not been tried on other diffuser models, other firmware, or other Home Assistant installation types (the add-on form needs
Home Assistant OS or Supervised; elsewhere you can run `aroma_bridge.py` directly, see Route A in the setup guide).

**Setup starts in [`SETUP.md`](../SETUP.md)** at the top of the repository: it covers installing the broker, the vendor app's first Wi-Fi setup, the one-time
capture of the activation message, installing this add-on, and pointing the diffuser at it. Every option and MQTT topic is in [`DOCS.md`](DOCS.md) next to this file.

The short version: set the diffuser up with the vendor app, capture its activation message once, install this add-on with `device_port` 1890 (not 1883 or
1884, which Mosquitto uses), then point the diffuser at the add-on over Bluetooth with `tools/provision.py` (any computer) or `tools/provision.swift` (Mac).
