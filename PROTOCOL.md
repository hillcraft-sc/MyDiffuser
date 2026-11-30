# Aroma-Link diffuser BLE protocol (observed, not vendor-documented)

Source: PacketLogger capture of AromaLink 3.0.9 (iOS) talking to a device advertising as `diffuser.A5.WIFI`
(retail model Aromadd U5W; model string `A6/Pro300_2_SEG`, fw `V1.0.20250419`). Checked on 26 frames: all checksums valid.

## GATT
Service FFF0. Write requests to FFF2 (handle 0x12). Replies as notifications on FFF1 (handle 0x17);
enable by writing 0100 to its CCCD first. FFF3 = indicate, FFF4 = write-no-response (not seen used).
Advertisement manufacturer data: 56 45 52 ("VER") 15 + ASCII "diffuser".
Replies arrive split across several 17-byte notifications; reassemble until the trailer c5 cc ca.

## Frame
A5 AA AC | CHK | CMD | PARAM | DATA... | C5 CC CA     CHK = XOR of every byte from CMD to end of DATA
CMD 0x57 'W' write -> device answers 57 PARAM 41 43 4B ("ACK"), then 53 PARAM <state> (status report)
CMD 0x52 'R' read  -> device answers 52 PARAM <data>

## Seen
- 57 08 00/01  DIFFUSER off/on (device answered 53 08 00/01)   [confirmed from user's action order]
- 57 03 00/10  FAN off/on (note: on = 0x10)  (device answered 53 03 00/10)
- 52 01  -> "1234" + "diffuser.A5.WIFI"   (1234 = the device password the app shows on first use)
- 52 03  -> 10          52 0d -> model "A6/Pro300_2_SEG", fw "V1.0.20250419", serial
- 52 0d reply, MAPPED (2026-11-30, read over Bluetooth): 57 bytes = model (20 bytes, ASCII, zero-padded) + firmware (20 bytes, ASCII, zero-padded)
  + 2 bytes not understood (01 02) + serial (15 ASCII digits). 52 0c = the Wi-Fi MAC (6 bytes), the same address the bridge sees in the client id.
  An early version of these notes said the model ended in "SE": the last letter was lost; the field is "A6/Pro300_2_SEG".
  The retail name (Aromadd U5W) is not in the reply: the model field is an internal code.
- Over Wi-Fi the diffuser does NOT answer R 0d or R 0c (checked 2026-11-30 on bridge 0.1.16: both were sent, nothing came back, not even a NACK). Instead it announces
  itself unprompted when it connects, with the bus message S f1 (observed 50 bytes): the Wi-Fi MAC (6), the serial (15 ASCII characters), then the firmware
  ("V1.0.20250419"), a separator byte (02), and the model ("A6/Pro300_2_SEG"). The same values as the Bluetooth reply. The bridge publishes them as aroma/<mac>/info.
  Seen only at the first activation (a vendor-server recording): on bridge 0.1.17, with an already-activated diffuser reconnecting, only the sys announcements
  arrived (33, 77 and 109 bytes), no S f1 and no S06. The bridge (0.1.18) therefore reads the identity over Bluetooth itself (bridge/aroma_ble.py), or adopts what a phone stored. The vendor server never requests f1 (it only sends W10, W11, R25, R15, W15), so there is no known way to ask for it.
- The diffuser also announces on the `sys` channel when it connects: 33-, 77- and 109-byte messages. The 109-byte one is a list of labeled text fields about the Wi-Fi
  module (readable pieces: "FC41D", "1.0.5app", "MCU:1", "2.10.3" and a capabilities string); not decoded further. The 77-byte one carries a long token
  and must never be logged or published.
- 57 17 07ea 0b 1d 07 37 15 07  time sync: year(BE16) month day hour min sec weekday
- 52 15  read schedule;  57 16 <0x40> <slots...>  write schedule. Slot fields seen: start h,m / end h,m /
  work seconds (BIG-endian 16-bit, 10 = 0x000a) / pause seconds (BIG-endian, 60 = 0x003c). Full slot layout still to confirm.
- Wi-Fi provisioning: never captured (app found no devices).

## Wi-Fi provisioning (captured 2026-11-29, 30 frames, all checksums valid)
Sent over the same FFF2 channel, in this order (the app sent the block twice; the device ACKed both):
- 52 01 / 52 0d / 52 0c        read name+pw, model/fw/serial, and the device's Wi-Fi MAC (6 bytes)
- 57 0e  <SSID, 20 bytes, NUL-padded> <Wi-Fi password, 20 bytes, NUL-padded>   -> ACK, then 53 0e 00 (00 = accepted)
         => SSID and password are each limited to 20 BYTES by the protocol. This is why a 21-character SSID is refused.
- 57 1a  <len byte> <"host:port">   MQTT broker. Observed: iot-south.landecia.com:1883 (plain MQTT, no TLS)
- 57 1b  <len byte> <string>        6 chars; probably the MQTT username  (value not recorded here)
- 57 1c  <len byte> <string>        16 chars; probably the MQTT password (value not recorded here)
- 57 02  time sync (year BE16, month, day, hour, min, sec, weekday)
=> The diffuser's "WiFi" is an MQTT client. The phone app tells it which Wi-Fi to join and which broker to use.
   The MQTT topic/payload format is NOT yet known.

## MQTT behaviour of the device (observed 2026-11-29)
- CONNECT: MQTT 3.1.1, flags 0x42 (clean session + PASSWORD flag, but NO username flag) -> a strict broker (Mosquitto 2.x)
  rejects it with "password without username". tools/mqtt_fixup_proxy.py sets the username flag and relays.
- Client ID = "qd" + <string sent in 57 1b> + <device Wi-Fi MAC, lowercase hex, no separators>.
- The device does NOT send the string given in 57 1c as its password. It sends a 121-byte printable value shaped like
  "<digit>;<4 digits>;<57 1b string><base64-looking blob ~108 chars>". The vendor broker evidently verifies it;
  a standard broker refuses it (CONNACK 5, not authorized). Algorithm unknown.
- After provisioning it connects about 1 minute later, then backs off for a long time (minutes) after a refusal.

## MQTT topics (observed with tools/mqtt_standin.py, a no-credentials stand-in broker)
- Client ID: qd<57 1b string><MAC>, keepalive 120 s, MQTT 3.1.1.
- After connecting it subscribes (QoS 1) to:   q/1/d/<client id>/+      (commands arrive one level below)
- It publishes nothing by itself while idle (no status heartbeat seen in ~1 minute).
- Probing read-only BLE-style frames (a5aaac515203c5ccca) at topic suffixes c, cmd, ctrl, set, w, r got NO reply, and
  the device dropped the connection after the sixth probe. The real suffix and payload format are still unknown.
- The vendor app contains no topic names: commands are sent by the vendor cloud (REST v1/app/data/switch etc.), not by the phone.
- The device may take several minutes to retry after a failed connection; re-sending the provisioning frames makes it
  reconnect within seconds to a minute.

## Talking to the vendor's own broker (pass-through capture, 2026-11-29)
Tool: tools/mqtt_fixup_proxy.py with PASSTHROUGH=1 (relays the device's own CONNECT untouched).
- The vendor broker (iot-south.landecia.com:1883) ACCEPTS the device's token (CONNACK 0) and the device subscribes to
  q/1/d/<client id>/+ , client id = "qd" + <57 1b string> + MAC.
- Immediately after the subscription the vendor pushes ONE message on  q/1/d/<client id>/sys  (18 bytes, framing "aa aa", then a
  16-bit big-endian length (0x000e), then 14 body bytes). Identical bytes in all three sessions:
      aaaa 000e a0 00 01 00 a3 00 0a 01 28 b6 00 12 00 01
- The device then CLOSES the connection within the same second, every time. With the stand-in broker (which sends no such message)
  the device stays connected and pings normally, so the 'sys' message (or its absence of a reply) is what ends the session.
- After that the device waits roughly 10-11 minutes before trying again (09:42:38 -> 09:53:24 in this capture).
  A device that is connected for well under a second every ~11 minutes cannot be controlled from the cloud app, which would
  explain "Wi-Fi never works". NOT yet confirmed to be the same on the vendor's own network path.
- Command payload format (BLE-style a5aaac... frames vs "aaaa" frames) is still unknown: no command has been seen yet.

### Result of the replay test (2026-11-29, tools/mqtt_standin.py with STANDIN_AFTER_SUBSCRIBE)
Replaying the vendor's 18-byte `sys` message from our own stand-in broker right after SUBACK makes the device close the
connection within one second (10:02:57 -> 10:02:58). Without that message the same stand-in keeps it connected (pings every ~60 s).
=> The vendor's `sys` message is what ends every session. A broker that does not send it keeps the device online.
Open question: the message meaning and the command payload/topic format for fan, diffuser and schedule.

### More Wi-Fi experiments (2026-11-29, later)
- With the stand-in broker (no sys message) the device stayed connected for 3+ minutes and accepted 15 PUBLISHes of the BLE-format
  "fan off" frame (a5aaac54570300c5ccca) on q/1/d/<cid>/{c,cmd,ctrl,set,w,d,data,req,down,command,control,write,ctl,cfg,sys}.
  None changed the fan (checked over BLE) and the device published no replies. BLE-format frames on those topics are NOT the command path.
- With the vendor broker and the proxy swallowing the `sys` message (DROP_PUBLISH_SUFFIXES=/sys), the VENDOR server closed the
  connection about 10 s after the subscription (10:11:53 -> 10:12:03). So the server expects the device to react to `sys`
  (likely a handshake/ack) and the device in turn hangs up when it gets it. The handshake is not understood.
- No cloud-originated command has been observed yet.

## Wi-Fi / MQTT message format (decoded from a genuine vendor session, 2026-11-29)
Captured with the AdGuard DNS rewrite iot-south.landecia.com -> proxy -> real vendor broker, while the vendor app ran its
normal Wi-Fi setup. All 54 inner and 43 outer checksums verified.

Topics (same pattern as before):  server -> device  q/1/d/<cid>/{sys,bus}    device -> server  q/2/d/<cid>/{sys,bus}
Commands and status travel on `bus`. `sys` carries the connection handshake (see below).

OUTER envelope (MQTT payload), all multi-byte numbers big-endian:
    AA AA | LEN(2) | CHK | CNT(2) | 00 | MARKER | TEXT
    LEN    = number of bytes after the LEN field
    CHK    = (sum of every byte after CHK) mod 256            [43/43 messages]
    CNT    = message counter (the two directions count separately)
    MARKER = '#' (0x23) server->device, '$' (0x24) device->server
    TEXT   = the INNER frame written as UPPERCASE ASCII hex

INNER frame (bytes before hex-encoding):
    AA AC (server->device)  or  AA CA (device->server) | DIR(1: 00 s->d, 01 d->s) | MAC(6) | 00 | CMD | PARAM | DLEN(2, little-endian) | DATA | CHK | EE
    CHK = XOR of every byte from the first AA through the last DATA byte      [54/54 frames]
CMD uses the same letters as Bluetooth: 0x57 write (device ACKs with the same CMD/PARAM, then reports 0x53 status),
0x52 read, 0x53 status. Examples seen:
    write  57 11  DLEN=1  data 00/01      (device ACK 57 11, then status 53 11 with the new value)
    read   52 25  DLEN=0                   -> status block incl. the device clock (year BE16, month, day, h, m, s, weekday)
    read   52 15  DLEN=2 data 01 1F        -> schedule block, same layout as the BLE 52 15 read (work/pause LE16)
Which of the 57 11 switches is the diffuser and which is the fan is NOT yet mapped (the app's actions weren't labelled).

Handshake / the "hang up" mystery:
- For a device the vendor cloud has registered (after the app's own Wi-Fi setup, which also calls REST configDeviceWifi), the server's
  first `sys` message is long (77 bytes, contains a base64-looking blob) and the device answers on sys/bus; the session then stays up.
- The 18-byte `sys` message seen earlier (device hangs up at once) is what the server sent after I re-provisioned over Bluetooth only,
  without the app's REST registration. So the earlier "device never stays online" result was caused by my own provisioning, not
  necessarily by the vendor. This corrects the earlier note in this file.

## Wi-Fi control from our own broker: CONFIRMED (2026-11-29)
- After the vendor app's own Wi-Fi setup, the diffuser connects to whatever iot-south.landecia.com resolves to (we used an AdGuard DNS
  rewrite to this Mac) and needs NO vendor handshake: tools/mqtt_standin.py accepted it, and the device answered a status read
  (R 25) and a fan write (W 11) immediately. tools/aroma_bus.py builds/decodes the messages (matches the captured bytes exactly).
- W 11 = FAN (data 01 on / 00 off). Verified: after "@bus W 11 00" the Bluetooth read (52 03) reported OFF; "W 11 01" restored ON.
- W 10 = diffuser main switch (data 01 on / 00 off): INFERRED from the status block going to zeros; not yet tested directly.
- R 25 status (23 bytes) = clock (year BE16, month, day, hour, min, sec, weekday) + a 15-byte block. MAPPED (2026-11-30, 240 readings at 1 Hz over
  two spray/rest cycles of a 15 s / 120 s schedule, over Wi-Fi; over Bluetooth the diffuser answers this read with NACK):
  block[1] = running (1), block[2] = phase (1 = spraying, 2 = resting), block[4] = seconds left in the spray (counts 15..1; shows the full spray time
  while resting), block[6] = seconds left in the rest (counts 120..1; shows the full rest time while spraying), block[7..11] = the window in effect
  (start h, m, end h, m, flag). With the diffuser switched off (observed): block[1] = 0 and block[2] = 0, the counters rest at the schedule's full times (15 and 120 here), the window bytes stay.
  Not yet observed: what the block holds with the diffuser on but outside the window.
- Schedule: R 15 data <daymask> 1F  /  W 15 data <daymask> + 5 slots x 9 bytes. daymask bits 0x01..0x40 = one weekday each, 0x7F = all.
  Slot = start hh, mm | end hh, mm | flags (0x11 = enabled, 0x10 = disabled) | work seconds BE16 | pause seconds BE16.
- The device announces itself on q/2/d/<cid>/sys right after connecting (firmware strings, model).
- IMPORTANT: the vendor's cloud is bypassed only while the DNS rewrite points at our broker. Remove the rewrite and the device
  returns to the vendor (which must have it registered via the vendor app's Wi-Fi setup).

## Activation ("wake-up") message — found 2026-11-29, hypothesis consistent with all observations
- After the vendor app's Wi-Fi setup the vendor server sends a long (77-byte) `sys` message, and the device then announces itself
  (sys + bus S f1/S 06 messages, a status block) and answers reads. A device that has NOT had it still obeys writes (the fan toggled)
  but is silent: no announcements, no replies to R 10 / R 11 / R 25.
- Replaying a previously captured copy of that message (on `q/1/d/<cid>/sys`) activates the device, even with a different client id.
  A copy with the encoded block replaced by junk does NOT; the device validates the block, so it cannot be invented from here.
- Activation survives TCP reconnects and a re-send of the same server address.
- Hypothesis: CHANGING the server address (57 1a) clears activation (silent after every change to a new address; chatty again
  after replaying the message; chatty after re-sending the same address).
- The captured message is account/device material issued by the vendor: keep it OUT of the public repo. The bridge takes it as an
  optional setting (ACTIVATION_SYS_HEX) or one time on the MQTT topic aroma/<mac>/activate (payload = the hex).
- A new user can capture their own with the pass-through proxy (tools/mqtt_fixup_proxy.py, PASSTHROUGH=1) while running the vendor app's
  Wi-Fi setup; it is the first long `sys` message from the server.
- Also: the bridge's broker client id must be unique per instance (two bridges with 'aroma-bridge' kicked each other off).

## Bluetooth reads (verified 2026-11-29 with tools/blecmd.swift)
- R 03 -> fan state (0x10 on, 0x00 off).   R 08 -> diffuser switch (0x01 on); the device also pushes an S 09 status block:
  [on/off] [work seconds BE16] [pause seconds BE16] [schedule start h, m] [end h, m] [flag]   (e.g. 01 000a 003c 0900 1300 01)
- R 10, R 11, R 25 return "NACK" over Bluetooth: those parameters exist only on the Wi-Fi/MQTT side (10 = diffuser switch, 11 = fan there).
  So BLE parameters: 08 = diffuser, 03 = fan; MQTT parameters: 10 = diffuser, 11 = fan.

## Timing of a Bluetooth command (tools/bletrace.swift, 2026-11-29)
Write -> ACK after ~130 ms -> status push (S 03 / S 08) carrying the NEW value ~30 ms later. Every read after that returns the new value.
The device never reports a stale value after a write, so a UI that shows a brief flicker is reacting to its own cached copy or to a read
reply that was requested before the command (ignore plain read replies for ~1.5 s after a write; always trust the S push).

## Schedule over Bluetooth (verified on the device, 2026-11-29)
- `R 15` (no data) returns ALL SEVEN days at once: 7 x 45 bytes. Extra data on the read is ignored.
- One day = 5 slots x 9 bytes: start hour, start minute, end hour, end minute, flags, spray seconds (BE16), pause seconds (BE16).
  Flags: 0x11 = enabled, 0x10 = disabled (bit 0 = enabled; the other bits are kept as read).
- `W 16` with data = [day mask] + 45 bytes (one day) writes that day's slots to every day in the mask; the device answers ACK and pushes S 09.
  NOTE the write parameter is 0x16 while the read is 0x15 (Wi-Fi uses 0x15 for both).
- Day mask: Sunday = 0x40 and is the 7th block (verified by changing Sunday's slot 1 spray 10 -> 12 s and back: only block 7 changed).
  Tuesday = 0x02 = block 2 (verified the same way: saving Tuesday only changed block 2). Monday, Wednesday..Saturday follow the pattern
  (bits 0x01..0x20 in order, Monday first); 0x7F = all days.
- The S 09 status block reports the spray/pause of the slot currently in effect (it showed 12 s right after the test write).

## Bluetooth connection notes (2026-11-29)
- The diffuser takes ONE Bluetooth connection at a time. After a client disconnects it can take a minute or more before a new client can connect,
  even though it is already advertising again; retrying with pauses works.
- The app must not send requests back-to-back: the schedule read is ~19 notifications, and asking for more while it streams made the link drop
  on a weak signal. The app now waits for each reply (or a timeout) before the next request.

## Schedule over Wi-Fi, and the day-numbering difference (found 2026-11-29)
- Wi-Fi/MQTT: `R 15` with data [day mask, 0x1F] returns [mask] + that day's 45 bytes (46 bytes); `W 15` with [mask] + 45 bytes writes it
  (the device ACKs with a single 0x00 byte, then pushes `S 15` with the new [mask] + block). The block format is the same as over Bluetooth.
- **The two sides number the days differently.** Bluetooth masks count from MONDAY (bit 0 = Mon ... bit 6 = Sun; the 7th block is Sunday).
  The Wi-Fi mask counts from SUNDAY (bit 0 = Sun, bit 1 = Mon ... bit 6 = Sat). Evidence: the week read over Wi-Fi was the Bluetooth week rotated
  by one day, and the Bluetooth write for "Sunday" (mask 0x40) moved the device's status block (S 09) immediately, on a Sunday.
- The bridge translates, so everything it publishes (`aroma/<mac>/schedule/day/<n>`, n = 0 for Monday) and accepts (`schedule/set`, payload
  `<Monday-first day mask, 2 hex digits>:<90 hex digits>`) is Monday-first, like Bluetooth and the iPhone app.
- Lesson: a test that makes both sides share one assumption cannot find a wrong assumption. The simulated diffuser in the bridge test now uses the
  Sunday-first numbering and the real values, and asserts the Monday-first result that Bluetooth showed.

## Firmware updates (from the vendor app's code; never observed on the wire)

- The Aroma-Link app (Flutter) contains `pages/bluetooth/OtaUpdatePageAromaLink` and the functions `getOtaList`, `downLoadOtaFile`, `getOtaUpdateStartPacket`, `getOtaUpdateSendPacket`,
  `getOtaUpdateEndPacket` and `showOtaUpdateProgress`, a data model `OtaDto` (with `firmwareVersion` and `hasOta`), and a REST path `v1/app/version/ota`. The labels include "A new firmware version is available for your device",
  "Downloading firmware" and "Firmware upgrade".
- Reading that together: the phone asks the vendor's cloud for the firmware list, downloads the file, then writes it to the diffuser over Bluetooth in a start packet, many data packets and an end packet.
  The packet formats were NOT decoded and no update was ever captured. In every recording the vendor server sent the diffuser only W10, W11, R25, R15 and W15 (plus the activation `sys` message), nothing update-related.
- So there is no known Wi-Fi or MQTT update path, and this project deliberately does not implement one: it would mean reproducing the vendor's cloud API and an undocumented, unrecoverable Bluetooth transfer.

