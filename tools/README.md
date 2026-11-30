# Tools

Helper programs for setting the diffuser up and for investigating how it talks. They run on a Mac (the Swift ones use CoreBluetooth;
the Python ones use only the standard library unless noted). You do not need any of them to *use* the project once it is set up.

## You may need these during setup (see `../SETUP.md`)

| File | What it does |
| --- | --- |
| `make-broker-cert.sh` | Makes a self-signed certificate for your broker (for the optional encrypted connection, Step 5 in `SETUP.md`) and prints its fingerprint. Writes to `broker-cert/`, which git ignores. |
| `provision.py` | The same as `provision.swift` for **any computer with Bluetooth** (macOS, Linux, Windows; `pip install bleak`). `--check` only reads from the diffuser, so you can prove Bluetooth works before changing anything. |
| `provision.swift` | Points the diffuser at your Wi-Fi and your own MQTT broker over Bluetooth. Run it without `--send` first: it only checks your config. |
| `mqtt_fixup_proxy.py` | The diffuser's login packet breaks the MQTT rules (it sends a password but no user name), which many brokers refuse. This proxy repairs it and forwards to your real broker. |
| `extract_activation.py` | Pulls the vendor server's "activation" message out of a log written by `mqtt_fixup_proxy.py` in pass-through mode. The diffuser needs it once before it talks. |

## For debugging

| File | What it does |
| --- | --- |
| `blecmd.swift` | Sends raw read/write frames over Bluetooth and prints every reply. |
| `fanctl.swift` | Reads or sets the fan over Bluetooth (`read`, `on`, `off`). |
| `bletrace.swift` | A timing trace: sends a command and prints every frame with milliseconds since the write. |
| `mqtt_listen.py` | Subscribes to your broker and reports what is being published. |
| `mqtt_roundtrip/` | Exercises the app's MQTT client against a real broker from the Mac (toggles the fan and waits for the bridge to report it). |

## For investigating the protocol

| File | What it does |
| --- | --- |
| `decode_pklg.py`, `verify_frames.py` | Read Bluetooth captures (PacketLogger `.pklg`) and check frames. |
| `mqtt_tls_standin.py` | A tiny broker over TLS, used by the app's encryption tests. Accepts any login; for your own machine only. |
| `mqtt_standin.py` | A stand-in MQTT broker that accepts anything and logs what the diffuser says. Not connected to any real broker; use it on a trusted network only. |

**Captures contain your Wi-Fi password.** Keep `.pklg` files out of git (they are ignored) and never post them in an issue.
