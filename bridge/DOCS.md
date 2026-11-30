# MyDiffuser bridge

Status: written for one diffuser (the Aromadd U5W, which reports model A6/Pro300_2_SEG, firmware V1.0.20250419) and tested on it end to end, running daily on Home Assistant OS with the Mosquitto add-on 7.1.3. Other models and firmware are untested. Setup is in SETUP.md at the top of the repository.

## How it works
The diffuser's Wi-Fi module is an MQTT client. After the vendor app sets it up, you point it at this add-on over Bluetooth instead of the
vendor's cloud. The add-on speaks the diffuser's protocol (see PROTOCOL.md in the repository) and republishes it to your broker
with Home Assistant discovery: a **Diffuser** switch, a **Fan** switch, a **Spray phase** sensor (spraying, resting, off), an availability status, the real model, firmware and serial number on the device page, and a diagnostic **Bluetooth signal** sensor (see *Bluetooth signal strength* below). The weekly schedule and the live spray phase are available over MQTT (topics below).

## Options
| Option | Meaning |
|---|---|
| `ha_mqtt_host`, `ha_mqtt_port`, `ha_mqtt_user`, `ha_mqtt_password` | Your broker. Leave the host empty to use the Home Assistant MQTT service (`core-mosquitto`) with the add-on's full-access service login. Fill all four in to use a restricted user (recommended, see Access control). |
| `device_port` | Port the diffuser connects to. The add-on uses the host network, so pick one that is free. **Not 1883 or 1884 (Mosquitto).** Default 1890. |
| `allowed_macs` | Diffuser MAC addresses (12 hex digits, comma separated). Empty accepts any device that connects. |
| `ha_mqtt_tls`, `ha_mqtt_ca_file` | Encrypt the connection to the broker. Off by default: the add-on and the Home Assistant Mosquitto add-on run on the same machine, so it matters mostly for a broker on **another machine**. Set `ha_mqtt_host` and `ha_mqtt_port` (usually 8883) yourself; the certificate must be for that host name. `ha_mqtt_ca_file` is the CA, or the self-signed certificate itself, to trust (a file in `/ssl`, for example `/ssl/mydiffuser-broker.pem`); leave it empty to use the normal public certificate authorities. The diffuser's own link to this add-on stays unencrypted (its firmware cannot do TLS). |
| `activation_sys_hex` | See Activation. |
| `bluetooth_info` | On by default. When the diffuser's model, firmware and serial are not known yet, the add-on tries to read them over Bluetooth from the machine it runs on: soon after the diffuser connects, then less and less often (after 30 s, 5 min, 15 min, 1 h, then every 6 h for as long as the diffuser stays connected), and stops as soon as they are known. It never gives up for good, so a Pi that cannot reach the diffuser today may tomorrow (a better antenna, a closer position). It needs the diffuser within Bluetooth range of the Home Assistant machine, and uses the host's Bluetooth adapter (the add-on asks for D-Bus access to the host for this). It connects only for a moment, so a phone's Bluetooth is not blocked. If Bluetooth is not available the add-on simply carries on, notes it in the `diag` message, and a phone can share the details instead. Turn it off if you do not want the add-on using Bluetooth. |

## Activation (important)
A diffuser that has not received the vendor server's long opening `sys` message obeys commands but stays silent: no state, no replies.
It appears to lose that state when its server address is changed. The add-on can send the message every time the diffuser connects, and resends
it automatically if the diffuser goes quiet (three tries, then it marks the diffuser unavailable).
The message is issued by the vendor for your device, so it is **not** in this repository. Capture yours once with `tools/mqtt_fixup_proxy.py`
in pass-through mode while the vendor app runs its Wi-Fi setup, then paste the hex into `activation_sys_hex`.
You can also send it once by publishing the hex to the topic `aroma/<mac>/activate`.

## Schedule topics (v0.1.9+)
The bridge reads the diffuser's weekly schedule when it connects and every 10 minutes, and keeps it current after each write.
Days are numbered from **Monday** (0 = Mon ... 6 = Sun); the bridge translates the diffuser's own Sunday-first numbering on Wi-Fi.
| Topic | Direction | Payload |
|---|---|---|
| `aroma/<mac>/schedule/day/<0-6>` | bridge publishes (retained) | the day's 5 slots, 45 bytes as 90 hex digits (per slot: start h, start m, end h, end m, flags, spray seconds BE16, pause seconds BE16) |
| `aroma/<mac>/schedule/set` | you publish | `<day mask, 2 hex digits, bit 0 = Mon>:<90 hex digits>`; applies those slots to every day in the mask. Out-of-range values are refused. |
| `aroma/<mac>/phase/state` | bridge publishes (retained, on change only) | `spraying`, `resting` or `off`: the state of the **Spray phase** sensor that Home Assistant discovers. The bridge follows the cycle by itself: it reads the status block, then again just after the phase should end (at least every 30 s), so a short spray is not missed. |
| `aroma/<mac>/info` | bridge publishes (retained); a phone may publish it too | JSON about the diffuser itself: `{"firmware":"V1.0.20250419","model":"A6/Pro300_2_SEG","serial":"...","wifiMac":"aa:bb:cc:dd:ee:ff"}`. The diffuser does not give these over Wi-Fi when asked, so they come from Bluetooth: the bridge reads them itself (see `bluetooth_info`), or a phone that has read them stores them here, and the bridge adopts them. In one real house (the Home Assistant machine about 10 feet from the diffuser, one floor below an attic) the machine's own Bluetooth saw the diffuser only intermittently and could not finish connecting, so do not count on the add-on's own read: the phone route is the dependable one. The same model, firmware and serial are put on the diffuser's Home Assistant device page. Fields the diffuser does not give are left out; the bridge ignores anything that is not plain short text. |
| `aroma/<mac>/bluetooth/signal` | bridge publishes (retained) | the Bluetooth signal summary as JSON (`bestDbm`, `lastDbm`, `quality`, `extraDbWanted`, see *Bluetooth signal strength* below). It feeds the read-only **Bluetooth signal** sensor (dBm) in the diffuser's Diagnostic section in Home Assistant; that sensor appears only after the add-on has heard the diffuser by Bluetooth at least once, and updates when the add-on scans. |
| `aroma/<mac>/diag` | bridge publishes (retained) | a short summary for diagnosing another diffuser model: the bridge version, the kinds and lengths (never the contents) of the announcements the diffuser sent, how strongly the diffuser's Bluetooth was heard from the Home Assistant machine (`signal`: `bestDbm`, `lastDbm`, a `quality` word and `extraDbWanted`, see *Bluetooth signal strength* below), and how the add-on's own Bluetooth read went, with the reason when it did not (`read ok`, `no diffuser advertising (saw N other Bluetooth devices)`, `found a diffuser, but not this one`, `found a diffuser but could not connect: ...`, `scan failed: ...`, `unavailable: ...`), for example `{"bluetooth":["read ok"],"bridge":"0.1.21","bus":[],"signal":{"bestDbm":-77,"extraDbWanted":2,"lastDbm":-77,"quality":"fair"},"sys":[33,109]}`. |
| `aroma/<mac>/info/refresh` | you publish | anything; the add-on tries the Bluetooth read **right now**, even if the details are already known. Use it after moving the Home Assistant machine or adding a better Bluetooth antenna, instead of waiting for the next scheduled try. |
| `aroma/<mac>/status/watch` | you publish | the number of seconds (default 30, at most 300) to read the diffuser's status block once a second. Only on request, so the diffuser is not polled all day. The app sends it every 20 s while its Control screen is open. |
| `aroma/<mac>/cycle` | bridge publishes (not retained) | during a watch, one a second: `{"phase":"spray","left":6}` or `{"phase":"rest","left":80}` (seconds left in that phase), or `{"phase":"idle"}` when the diffuser reports it is not running |
| `aroma/<mac>/status/raw` | bridge publishes (not retained) | during a watch, the status block as hex (8 bytes of clock, then 15), for diagnosing |
| `aroma/<mac>/schedule/refresh` | you publish | anything; re-reads all 7 days |

## Access control (recommended)
The Mosquitto add-on lets every logged-in user read and write every topic. To confine the bridge to its own topics, create a dedicated
non-admin Home Assistant user, set the four `ha_mqtt_*` options to it, and add an ACL to Mosquitto (template: `acl/`). Read the warning in the
template first: once an ACL is on, **only listed users have any access**.
1. Copy `acl/acl.conf` to `/share/mosquitto/acl.conf` and make `/share/mosquitto/accesscontrollist` from `acl/accesscontrollist.example`, with your own users filled in.
2. In the Mosquitto add-on set `customize: {active: true, folder: mosquitto}` and restart it.
3. Check in the Mosquitto log that nothing you rely on is refused.

**What this does and does not achieve (tested on the Mosquitto add-on 7.1.3, 2026-11-29):** the ACL stopped the restricted user from
*reading* anything outside its own topics (it could no longer see other devices' topics, including a camera feed). It did **not**
stop that user from *publishing* to other topics: MQTT 5 publishes to unrelated topics, and to another device's Home Assistant
discovery topic, were accepted. The ACL file was correct, so this appears to be how that add-on enforces write permissions; the cause was
not investigated. Treat the bridge's broker password as sensitive accordingly.

## Security notes
The device-facing port accepts any client that sends a CONNECT (the diffuser's own login is not checked, because only the vendor can verify it).
Keep it on a trusted network and set `allowed_macs`.

## Bluetooth signal strength

Every time the add-on scans for the diffuser (see `bluetooth_info`), it records how strongly it heard it. You will find it in two places: as the **Bluetooth signal** sensor in the Diagnostic section of the diffuser's device page in Home Assistant (the value is `bestDbm`; the rest are its attributes), and in the retained `aroma/<mac>/diag` message, as `signal`:

| Field | Meaning |
| --- | --- |
| `bestDbm` | the strongest reading since the add-on started |
| `lastDbm` | the most recent reading (it jumps around by 5 to 10 dB from one scan to the next) |
| `quality` | a word for `bestDbm`: strong (-60 or better), good (to -70), fair (to -80), weak (to -90), very weak (below -90) |
| `extraDbWanted` | roughly how many dB stronger the signal should be to connect reliably (the aim is about -75 dBm); 0 if it already is |

dBm is a negative number and closer to zero is stronger; every 3 dB is about a doubling or halving of power. **This is a rough guide, not a promise**: it came from one house, and walls, floors and the
Bluetooth adapter's antenna all matter. In that house the Home Assistant machine's own Bluetooth heard the diffuser through a floor and attic ceiling too weakly to hold a connection, while a laptop in the
same house heard it at -77 dBm and read it fine. A larger `extraDbWanted` means a better antenna or a booster might help; a diffuser that is simply not heard at all (`no diffuser advertising`) means it is
out of range, or something else is holding its single Bluetooth connection.

