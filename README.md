# aroma-link-clone

An unofficial, local replacement for the Aroma-Link / Aromadd apps for Wi-Fi + Bluetooth scent diffusers, based on observing how the apps talk
to the device. It is a personal project and is not affiliated with the vendor.

- **`SETUP.md`: start here to set it up for your own diffuser.**
- `PROTOCOL.md` — what has been decoded so far (Bluetooth and Wi-Fi/MQTT), including what is still unknown.
- `bridge/` — a Home Assistant add-on that connects the diffuser to your own MQTT broker (no vendor cloud).
- `tools/` — the helper programs used to investigate and set the device up (macOS Swift/Python).
- `config.example.env` — copy to `config.local.env` (git-ignored) for your own Wi-Fi and broker settings.

Status: early. Verified on one diffuser model. Start with `SETUP.md`; `bridge/DOCS.md` covers the Home Assistant add-on. Use at your own risk, on your own device and network.
