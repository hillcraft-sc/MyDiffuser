# Aroma-Link diffuser bridge (Home Assistant add-on)

Runs a small server that your Aroma-Link diffuser connects to *instead of* the vendor's cloud. It republishes the diffuser to your
MQTT broker with Home Assistant discovery, so it appears as two switches: **Diffuser** and **Fan**.

Status: v0.1, tested only on a macOS development machine against Home Assistant OS's Mosquitto broker. The add-on packaging
(config.yaml, Dockerfile, run.sh) is not yet tested inside Home Assistant.

## Setup (once per diffuser)
1. Run the vendor app's Wi-Fi setup so the diffuser joins your 2.4 GHz network (SSID and password each at most 20 bytes).
2. Start this add-on. It uses the host's network and listens on port 1890 (the `device_port` option; keep it off 1883/1884, which Mosquitto uses).
3. Point the diffuser at it over Bluetooth with `tools/provision.swift` (macOS), using a local `config.local.env`
   (see `config.example.env`): `MQTT_HOST` = the machine running the add-on, `MQTT_PORT` = 1890.
   The username and password fields are not checked by the bridge (the diffuser sends its own token), so keep the real broker
   login out of that file. Keep the bridge on a trusted network and set `allowed_macs` to your diffuser's MAC.
4. The diffuser connects within a minute or two and appears in Home Assistant.

Not covered yet: schedule editing, status sensors, and multiple-diffuser testing.
