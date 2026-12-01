# Setup guide

This turns an Aroma-Link Wi-Fi/Bluetooth scent diffuser into a device you control yourself: from Home Assistant, and from an iPhone app,
over Wi-Fi with Bluetooth as a backup, without the vendor's cloud or apps.

**Read this first**
- This is an unofficial project, not affiliated with the vendor. It is for **your own device on your own network**.
- It was developed against **one diffuser, the Aromadd U5W**: it advertises as `diffuser.A5.WIFI`, reports model `A6/Pro300_2_SEG`, firmware `V1.0.20250419`.
  Other models or firmware may behave differently. `PROTOCOL.md` records exactly what was observed and what is still unknown.
- It was tested with Home Assistant OS and the Mosquitto broker app 7.1.3, an iPhone on iOS 17+, and a Mac with Xcode.
- The diffuser's own connection to the bridge is **not encrypted** (its firmware only speaks plain MQTT), and the app's connection to your broker is plain unless you switch on TLS (Step 5). Use it on a trusted home network and never expose the broker or the bridge to the internet.
- **The iPhone app is built by you, with Xcode on a Mac: there is no App Store version, and no Android app.** To my knowledge, an app installed from Xcode with a *free* Apple ID stops opening after about
  7 days and has to be reinstalled (a paid Apple Developer account lasts a year). Home Assistant works the same for everyone, whatever phone you have.
- **Activation needs the vendor's cloud once.** Route B captures an "activation" message that the vendor's server sends while the vendor app does the first setup. If the vendor's service ever stops working, a
  diffuser that has not been through it cannot be activated this way. I also do not know whether a message captured from one diffuser activates another (it was only ever replayed to the same one), so capture your own.
  Route A needs no capture if your diffuser is still activated from its setup with the vendor.
- Your capture files and the activation message (below) contain private material (your Wi-Fi password, a vendor-issued token). **Never commit or share them.**
  The repository's `.gitignore` already excludes the usual names.

## What you need

| You need | Why |
|---|---|
| The diffuser and the vendor's **Aroma-Link** app | for the first Wi-Fi setup |
| An MQTT broker (Home Assistant's **Mosquitto broker** app is fine) | the bridge and the iPhone app talk to it |
| Home Assistant with the **MQTT integration** (optional but the point of the bridge) | the Diffuser and Fan switches and a **Spray phase** sensor (`spraying`, `resting` or `off`) appear automatically |
| A machine that stays on, to run the **bridge** | as a Home Assistant add-on, or any machine with Python 3 |
| A **DNS server you control** (AdGuard Home, Pi-hole, a router with custom DNS) | to point the diffuser's server name at the bridge |
| A **Mac with Xcode** | to build the iPhone app (skip it if you only want Home Assistant) |
| A computer with **Bluetooth** (macOS, Linux or Windows) | for Route B, to point the diffuser at your bridge: `tools/provision.py` works on any of them, `tools/provision.swift` only on a Mac |

## How it works

After the vendor app sets it up, the diffuser's Wi-Fi module is an MQTT client that connects to the vendor's server (for the author's diffuser:
`iot-south.landecia.com`, port 1883). The **bridge** pretends to be that server: it speaks the diffuser's protocol and republishes everything to your
own broker, with Home Assistant discovery. Nothing goes to the vendor.

One quirk shapes the whole setup: the diffuser stays **silent** until it has received a long "activation" message that the vendor's server sends, and it seems
to forget that when its server address is changed. So there are two ways in:

- **Route A: keep the vendor's server name** and just redirect it, with your DNS, to the bridge. The diffuser stays activated, so nothing needs capturing.
  The catch: the bridge must listen on port **1883**, so it cannot run on the same machine as your broker.
- **Route B: give the diffuser a new address** (over Bluetooth) so the bridge can run next to Mosquitto, for example as a Home Assistant add-on on its own
  port. The diffuser loses its activation, so you capture the activation message once and give it to the bridge.

Route B is what the author runs every day. Route A was tested briefly with the bridge on a Mac. Pick A if you have a spare machine; B if your Home Assistant
box is the only thing you have.

## Step 0: a broker, and a login for the bridge (skip if you already have these)

The steps below assume Home Assistant OS. Any MQTT broker that accepts a username and password will do, but these are the names in Home Assistant (newer versions call add-ons "Apps").

1. **Install the broker:** Settings > Add-ons (or Apps) > the add-on store > **Mosquitto broker** > Install, then Start, and turn on *Start on boot*.
2. **Add the MQTT integration:** Settings > Devices & Services. Home Assistant normally offers to set up **MQTT** by itself once Mosquitto runs; accept it.
3. **Make a login for the bridge and the phone app:** Settings > People > the **Users** tab (turn on *Advanced mode* in your own profile if you do not see it) > Add user, for example `diffuser`, with its own password, and consider *Can only log in from the local network*.
   Mosquitto accepts Home Assistant users. You will use this login as `ha_mqtt_user` / `ha_mqtt_password` for the bridge and in the phone app. To limit what it can reach, read *Access control* in `bridge/DOCS.md` later.

## Step 1: set the diffuser up with the vendor app (both routes)

1. Use a **2.4 GHz** Wi-Fi network. The Wi-Fi name and password are each limited to **20 bytes** by the diffuser's protocol: a longer name is refused.
   A separate guest network with a short name works well, and is good practice for a gadget like this.
2. Put your phone on that same network, open the vendor app, and run its **Wi-Fi setup**. If the app says it found no devices, force-quit it and start
   the Wi-Fi setup first, without connecting over Bluetooth (the diffuser accepts only one Bluetooth connection at a time and stops advertising while connected).
3. Wait until the app shows the diffuser online. This registers it with the vendor's cloud, which is what makes the vendor's server send the activation message.
4. **If the vendor app offers a firmware update, do not install it** (see *Firmware* below). This project has only been tested on firmware `V1.0.20250419`.

Note the diffuser's address on your network and its MAC address (shown later in the bridge log). The MAC is also the suffix of its MQTT client name.

## Route A: redirect the vendor's server name to the bridge

1. **Find the server name your diffuser uses.** Power the diffuser off and on, then look at your DNS server's query log for lookups from the diffuser's address.
   The name is likely `iot-south.landecia.com`; yours may differ by region.
2. **Run the bridge on a machine where port 1883 is free** (not the machine running your broker). Needs Python 3 and `pip install paho-mqtt==2.1.0`.
   Create `bridge.local.env` (any `*.local.*` file name is ignored by git):
   ```
   HA_MQTT_HOST=<your broker's address>
   HA_MQTT_USER=<a login for the broker>
   HA_MQTT_PASSWORD=<its password>
   DEVICE_PORT=1883
   ALLOWED_MACS=
   ```
   then `python3 bridge/aroma_bridge.py --env bridge.local.env`. Keep it running with whatever you use for that (systemd, Docker, launchd).
3. **Add the DNS rewrite:** the server name → the bridge machine's IP address (give that machine a fixed address). While it is in place the vendor app can no
   longer control the diffuser, which is the point.
4. **Wait for the diffuser to reconnect.** After a lost connection it can wait ten minutes or more; powering it off and on is quicker.
5. The bridge log should show `device <mac> connected`, then `diffuser = ON` and `fan = ON`. Put that MAC (12 hex digits, no colons) in `ALLOWED_MACS` and restart.
   If the log shows the diffuser connecting but never answering, it has lost its activation: do the capture in Route B step B1, then set `ACTIVATION_SYS_HEX`.

## Route B: a new address, bridge as a Home Assistant add-on

**B1. Capture the activation message (once).**
1. Make a file `proxy.local.env`:
   ```
   PASSTHROUGH=1
   UPSTREAM_MQTT_HOST=<the vendor server's IP address>
   UPSTREAM_MQTT_PORT=1883
   ```
   Look up the vendor server's address with a resolver that does **not** use your own rewrite, for example `dig +short @1.1.1.1 <server name>`.
2. On a Mac (or any machine) with port 1883 free: `python3 tools/mqtt_fixup_proxy.py proxy.local.env 1883 > proxy.local.log`
3. In your DNS server, rewrite the **server name to that machine's IP address**.
4. Run the vendor app's **Wi-Fi setup again** (Step 1). The diffuser now connects through the proxy to the real vendor server, so everything works as normal while
   the proxy records the conversation.
5. `python3 tools/extract_activation.py proxy.local.log` saves the activation message to `activation.local.hex` (readable only by you) without printing it.
   If it says only a short 18-byte message was seen, the vendor's server did not recognise the diffuser: repeat the vendor setup while the proxy runs.
6. **Remove the DNS rewrite, stop the proxy, and delete `proxy.local.log`** (it contains private material).

**B2. Install the add-on.**
1. Copy the `bridge/` folder to the `addons` share of your Home Assistant as `aroma_link_bridge` (the Samba share app is the easiest way; over SSH you
   need `sudo` to write there). Files must sit directly inside that folder, with `config.yaml` at its top.
2. In Home Assistant open the app store, use the menu to **Check for updates**, find **MyDiffuser bridge** under *Local add-ons*, and install it.
3. Options: leave `ha_mqtt_*` empty to use Home Assistant's MQTT service, or fill them in with a restricted user (see `bridge/DOCS.md`). Keep
   `device_port` at **1890**: **1883 and 1884 belong to Mosquitto** and the add-on will not start on them. Put the diffuser's MAC in `allowed_macs` (after the first
   connection shows it in the log) and paste the contents of `activation.local.hex` into `activation_sys_hex`.
   *When the add-on is updated, Home Assistant keeps your old option values: re-check `device_port` after an update.*
4. Start it. The log should show `bridge listening for diffusers on :1890` and `HA broker connected`.

**B3. Point the diffuser at the add-on, over Bluetooth.** This needs a computer with Bluetooth close to the diffuser: a Mac (either tool below), or Linux or Windows (the Python tool).
1. Quit the vendor app and anything else using Bluetooth with the diffuser (it takes one connection at a time).
2. `cp config.example.env config.local.env` and fill in `WIFI_SSID`, `WIFI_PASSWORD` (the same network as Step 1), `MQTT_HOST` (your Home Assistant's address) and `MQTT_PORT=1890`.
   `MQTT_USER` and `MQTT_PASSWORD` are not checked by the bridge: use placeholders of 16 bytes or fewer, and **do not put your real broker password in this file**.
3. Run one of these (they do the same thing, with the same config file):
   - **Any computer:** `pip install bleak`, then `python3 tools/provision.py config.local.env` (a dry run that only validates the file), then `python3 tools/provision.py config.local.env --check` (connects and **only reads**: it proves Bluetooth works without changing anything), then `python3 tools/provision.py config.local.env --send`.
   - **A Mac:** `swiftc tools/provision.swift -o provision`, then `./provision config.local.env` (dry run), then `./provision config.local.env --send`.

   If it says `timed out`, wait ten seconds and try again. *Honest status:* the Python tool's frames are byte-for-byte identical to the Swift tool's and its read-only check has been run against a real diffuser, but the Swift tool is the one that has been used to send settings to a real diffuser.
4. The diffuser connects within a few minutes. The add-on log shows `device <mac> connected`, then the activation message being sent, then the diffuser's states.

To undo any of this, run the vendor app's Wi-Fi setup again: it points the diffuser back at the vendor's server.

## Step 2: Home Assistant

With the MQTT integration set up, **Settings → Devices → MQTT** shows an **Aroma diffuser** with a **Diffuser** switch, a **Fan** switch and an availability status.
Changes made from Bluetooth or the diffuser's own schedule appear within about 20 seconds. The weekly schedule is available over MQTT topics (see `bridge/DOCS.md`).

To keep the bridge's login out of reach of the rest of your broker, give it its own user and read the access-control notes in `bridge/DOCS.md`. Be aware of the
limit documented there: on the tested Mosquitto app version, an access list stopped the user *reading* other topics but not *publishing* to them.

## Step 3: the iPhone app

1. Install Xcode (iOS 17 or newer on the phone) and `brew install xcodegen`.
2. `cd ios && ./generate.sh`, open `MyDiffuser.xcodeproj`, choose **your own team** under Signing & Capabilities, and run it on your iPhone.
   The Xcode project is generated, so a Team chosen in Xcode is lost each time it is regenerated. To keep yours, put your Team ID (exactly 10 capital letters and digits: **an ID, not the team's name**) in a one-line file `ios/team.local.txt` (git ignores it), or set `DEVELOPMENT_TEAM` in your environment; `generate.sh` then fills it in every time. Not sure what it is? Run `./generate.sh --list-teams` to list the teams Xcode knows, with their IDs.
   Allow **Bluetooth** and **Local Network** when asked. (The simulator has no Bluetooth.)
3. Open the **Settings** tab: enter your broker's address, port 1883, and a login (ideally the restricted one). The password is stored in the iPhone's Keychain.
   **More phones in the house:** once one phone works, open its **Settings** and find **Set up another phone**. It shows a QR code and a link with the broker address, port, encryption setting
   and username (and the trusted certificate, if you made one yourself). On the other iPhone, point the Camera at the code and tap the banner; the app opens a screen listing exactly what it would set, and you
   confirm. By default the password is **not** included, so the other person types it. A switch, **Include the password**, adds it for convenience: then anyone who scans the code or gets the link has the
   password, so use it only for people in your home and never post a screenshot. The app has to be installed on that phone first.
   On the Control screen, over Wi-Fi, a line shows where the diffuser is in its cycle ("Spraying, 7 s left" or "Resting, sprays again in 1:20"). Over Bluetooth it shows the cycle the schedule has in effect instead, because the diffuser does not give out its live phase over Bluetooth. The live line needs the bridge add-on at version 0.1.13 or newer.
4. Leave the mode on **Auto**: it uses Wi-Fi when the diffuser is reachable through your broker and falls back to Bluetooth. Switches work in both.
5. The **Schedule** tab shows your schedules as cards, like alarms: a time range, the days it runs on, and how it sprays (spray for, then rest for). Tap a card
   to change it, tap **+** to add one, swipe to delete. If several days have the same times, they appear as one card with those days filled in. It works over
   Wi-Fi or Bluetooth, shows the last schedule it saw when the diffuser cannot be reached, and after every save it reads the diffuser's answer back to confirm.
   (The diffuser itself stores up to five time slots per day; the app hides that and refuses a day that would need more.)

Wi-Fi control works while the phone is on your home network. It does not reach your broker from outside, and you should not open your broker to the internet to change that.

## Step 4 (optional): get a notification when the diffuser goes offline

The diffuser shows as **unavailable** in Home Assistant when it loses Wi-Fi, stops answering for 90 seconds, or the bridge or broker is down.
A blueprint in this repo turns that into a phone notification through the Home Assistant app (no extra server; works even when the iPhone app is closed).

1. Install the Home Assistant app on your phone and sign in, so Home Assistant has a notification target for it.
2. In Home Assistant: **Settings > Automations & Scenes > Blueprints > Import Blueprint**, and paste the raw address of
   `blueprints/automation/aroma_link/diffuser_offline.yaml` in this repo
   (`https://raw.githubusercontent.com/hillcraft-sc/mydiffuser/main/blueprints/automation/aroma_link/diffuser_offline.yaml`).
   Or copy the file into `/config/blueprints/automation/aroma_link/` and reload.
3. **Create automation** from it and choose the Diffuser switch, your phone's notification action (for example `notify.mobile_app_your_iphone`),
   and how many minutes it must be offline before you hear about it (default 15, so brief blips and Home Assistant restarts stay quiet).

You get one notification when it has been offline that long, and, if you leave the option on, one when it is back.

### Also optional: keep the diffuser off while the HVAC is off

If the diffuser feeds your HVAC ducts, it should only spray while air is moving. A second blueprint,
`blueprints/automation/aroma_link/diffuser_hvac_interlock.yaml` (import it the same way as above), switches the Diffuser switch off when your HVAC has
stopped and back on when it runs again.

1. Optional but recommended: create a **Toggle** helper (Settings > Devices & services > Helpers) to let the automation remember that it was the one that
   switched the diffuser off. Without it, the diffuser is switched on every time the HVAC starts, even if you had turned it off yourself.
2. **Create automation** from the blueprint, and choose the Diffuser switch, your thermostat (it counts as running while its action is heating, cooling or
   fan) or any on/off entity that follows the blower, the helper, and the delays (default: off after 5 minutes stopped, on at once).

It only works while Home Assistant, your broker and the bridge are up; otherwise the diffuser keeps to its own schedule.

## Step 5 (optional): encrypt the connection between the app and your broker

By default the app talks to your broker over plain MQTT, so the broker password and your commands cross your Wi-Fi unencrypted. This turns on TLS for
that link. **It does not encrypt the diffuser's own connection to the bridge**: the diffuser's firmware only speaks plain MQTT, so that link stays as it is
(another reason it belongs on a separate network such as a guest Wi-Fi). The bridge add-on and Mosquitto run on the same machine, so that link needs no encryption.

Pick one certificate route:

- **Option A: a real certificate from Let's Encrypt, using Cloudflare DNS (recommended when several people use the app).** Every phone trusts it with no prompt, so nobody has to
  compare fingerprints. It needs a domain on Cloudflare and a few Home Assistant settings, and it must be renewed (below).
- **Option B: a certificate you make yourself (simplest for one person, or no domain).** No domain, token or renewal (it lasts 10 years), but **each phone** has to be shown
  the certificate's fingerprint once and you confirm it.

Either way, Mosquitto then offers the encrypted port 8883 **in addition to** 1883, so your other devices keep working.

### Option A: Let's Encrypt with Cloudflare DNS

Let's Encrypt checks that you own a name by having a tool add a temporary DNS record through Cloudflare's API. **Nothing at home is opened to the internet.** The examples use
`mqtt.example.com` and `192.168.1.20`: use your own domain and your Home Assistant's address.

1. **Pick a name for the broker**, such as `mqtt.example.com`, under a domain whose DNS is on Cloudflare. You do **not** need a public DNS record for it.
2. **Make that name point to Home Assistant on your home network only.** In your router, or your local DNS (for example an AdGuard Home *DNS rewrite*), map `mqtt.example.com`
   to `192.168.1.20`. Avoid a public Cloudflare record pointing at a private address: many routers block that ("DNS rebinding protection").
3. **Make a Cloudflare API token:** in Cloudflare, My Profile, API Tokens, create one with only **Zone: DNS: Edit**, limited to that one zone. Treat it as a password: it lives in the
   add-on's settings.
4. In Home Assistant, **Settings, Apps**, install **Let's Encrypt** and set its Configuration (the app's Documentation tab is the authority if your version differs):
   ```yaml
   email: you@example.com
   domains:
     - mqtt.example.com
   certfile: fullchain.pem
   keyfile: privkey.pem
   challenge: dns
   dns:
     provider: dns-cloudflare
     cloudflare_api_token: <your token>
   ```
   Start it and read its log. After about a minute (it waits 60 seconds for the DNS record to propagate) it should say **Successfully received certificate** and then stop by itself: that is
   normal, it only runs when started. It makes `fullchain.pem` and `privkey.pem` in Home Assistant's `ssl` folder, which are the names Mosquitto looks for by default. (A
   wildcard certificate such as `*.example.com` is possible with the DNS challenge. It keeps the specific name out of the public certificate log, where
   every Let's Encrypt certificate is recorded.)
5. In the **Mosquitto broker** app's Configuration, leave `certfile: fullchain.pem` and `keyfile: privkey.pem`, then **restart Mosquitto**. When both files exist it offers the
   encrypted ports (8883, and 8884 for websockets) as well as 1883. Its documentation does not say what the log shows when this works, so test it from a computer on your network:
   `echo | openssl s_client -connect mqtt.example.com:8883 -servername mqtt.example.com -verify_hostname mqtt.example.com 2>/dev/null | grep 'Verify return code'`
   should print `Verify return code: 0 (ok)`.
6. **Renew automatically.** A Let's Encrypt certificate lasts 90 days, and the Let's Encrypt app does **not** renew by itself: it only checks (and renews about 30 days before expiry) when it is *started*.
   Make two Home Assistant automations (Settings, Automations & Scenes, Create, three-dot menu, *Edit in YAML*). The first starts the app every night; it renews only when a renewal is due and otherwise just exits.
   The second restarts Mosquitto once a week, because its documentation does not say whether it notices a renewed certificate on its own. Restarting Mosquitto briefly disconnects your MQTT devices, which is why
   it is weekly and not nightly. (Check the app IDs: in *Developer tools, Actions*, search for `hassio.addon_start` and pick each app from the list. They are normally `core_letsencrypt` and `core_mosquitto`.)
   ```yaml
   alias: Check Let's Encrypt certificate
   triggers:
     - trigger: time
       at: "03:30:00"
   actions:
     - action: hassio.addon_start
       data:
         addon: core_letsencrypt
   ```
   ```yaml
   alias: Restart Mosquitto weekly so it picks up a renewed certificate
   triggers:
     - trigger: time
       at: "03:45:00"
   conditions:
     - condition: time
       weekday: [sun]
   actions:
     - action: hassio.addon_restart
       data:
         addon: core_mosquitto
   ```
   Home Assistant's trace for the second one will say "Condition did not pass" on any day but Sunday: that is correct, not an error.
7. **On every phone**, open the app's **Settings** (or use **Set up another phone** from a phone that already works, see Step 3): broker address `mqtt.example.com` (the name, not the IP address), switch on **Encrypt the connection (TLS)**, enter the broker login, and tap
   **Save and connect**. It should connect with no fingerprint prompt. If a phone says it cannot reach the broker, that phone is probably not using your home DNS (check Private Relay,
   a custom DNS setting or a VPN), so the name does not resolve.

Every phone and person needs the broker login. The simplest way is to share the one restricted `diffuser` login. To see or revoke access per person, make a Home Assistant user for each and add them to
the Mosquitto ACL (`bridge/acl/`).

### Option B: a certificate you make yourself

1. **Make a certificate**, on your Mac, for the address you type into the app (and any name you also use):
   `tools/make-broker-cert.sh 192.168.1.20 homeassistant.local`. It writes `broker-cert/mydiffuser-broker.pem` and `.key` (git ignores the folder; keep the
   key private) and prints the certificate's **fingerprint**.
2. **Copy the two files** into Home Assistant's `ssl` folder (with the Samba share add-on's `ssl` share, or `scp` through the SSH add-on).
3. In the **Mosquitto broker** app's Configuration, set `certfile` to `mydiffuser-broker.pem` and `keyfile` to `mydiffuser-broker.key`, then restart it. Port 1883 keeps working for everything
   else you have. Its Documentation tab lists the options for your version.
4. In each phone's **Settings**: switch on **Encrypt the connection (TLS)** (the port changes to 8883) and tap **Save and connect**. The app stops and shows the certificate's
   **fingerprint**. Check that it is exactly what the script printed, then tap **Trust this certificate and connect**. From then on the app accepts only that certificate;
   if it ever changes, the app refuses and tells you. (**Forget this certificate** in Settings clears it. A new broker address never inherits trust from the old one.)

### Both options

The restricted `diffuser` user and its password work the same way. If the bridge add-on talks to a broker on **another machine**, it can use TLS too: set
`ha_mqtt_host` and `ha_mqtt_port` (usually 8883) yourself and switch on `ha_mqtt_tls`. With a Let's Encrypt certificate leave `ha_mqtt_ca_file` empty. For a self-made certificate put the
file in the `ssl` folder and name it in `ha_mqtt_ca_file` (for example `/ssl/mydiffuser-broker.pem`). The certificate must be for the host name you set.

## Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| The vendor app finds no diffuser during Wi-Fi setup | Something is connected to it over Bluetooth. Force-quit the app, then start the Wi-Fi setup first. |
| The vendor app complains the Wi-Fi name is too long | The diffuser accepts 20 bytes for the name and for the password. Use a shorter network name (a guest network is fine). |
| The add-on will not start, "port already in use" | You chose a port Mosquitto owns (1883, 1884, 8883, 8884). Use 1890 and edit `device_port` after any update. |
| The bridge log shows `device … connected` but no states | The diffuser is not activated. Provide the activation message (`activation_sys_hex`), or send it once to `aroma/<mac>/activate`. |
| The diffuser connects and disconnects every few seconds | It was set up over Bluetooth only and the vendor's server rejected it, or the bridge is sending nothing it understands. Redo the vendor Wi-Fi setup (B1). |
| After reconfiguring, nothing connects for minutes | Normal: the diffuser retries slowly after a lost connection. Power-cycle it, or re-send the settings over Bluetooth. |
| The Mac cannot connect over Bluetooth right after the phone app closed | The diffuser takes one Bluetooth connection and may need a minute to accept a new one. Wait and retry. |
| Bluetooth drops when the app reads the schedule | A weak signal. The app already sends one request at a time and waits for each answer; move closer. |
| Home Assistant lags behind the phone | Bluetooth changes are not announced over Wi-Fi; the bridge re-checks every 20 s. |
| After changing the bridge user's password in Home Assistant, nothing connects | The Mosquitto app keeps accepting the old password until it is **restarted**. Change the password in Home Assistant first, restart Mosquitto, then update the bridge add-on's `ha_mqtt_password` and the phone app, and restart the bridge. A wrong order (or skipping the Home Assistant step) leaves the bridge and app offering a password the account does not have. |
| The iPhone app says the broker refused the login | Wrong username or password, or the user cannot connect. Check them in Home Assistant under *People → Users*. |
| The schedule editor says "Waiting for the schedule from the bridge" | The bridge is older than version 0.1.9, or it has not read the week yet (about 10 seconds after the diffuser connects). |
| Home Assistant's add-on log shows a Cloudflare "524" page | You are viewing the log through a Cloudflare tunnel, which cuts long requests. Open Home Assistant by its local address instead. |

## Limits worth knowing

- Verified on one diffuser model (the Aromadd U5W). The day numbering, activation behaviour and message formats are recorded in `PROTOCOL.md`, with the evidence for each.
- The diffuser-to-bridge link is unencrypted MQTT (a firmware limit); the device-facing port accepts any client that connects (set `allowed_macs`); the restricted broker user can still publish elsewhere.
- Not covered yet: a second diffuser (untested).

### Firmware

- **MyDiffuser does not update the diffuser's firmware, and I recommend you do not update it either.** It shows the firmware version it reads (Settings > About this diffuser), and everything here
  was built and tested on `V1.0.20250419`.
- **Updates exist, but only in the vendor app.** From the vendor app's code (not from any traffic I recorded): it has a Bluetooth "Firmware upgrade" screen that asks the vendor's cloud for the
  available firmware, downloads the file, and sends it to the diffuser over Bluetooth in start, data and end packets. Nothing about updates travels over Wi-Fi or MQTT, so this bridge can neither
  start an update nor check for one.
- **The risk is real and one-way.** A new firmware might change the protocol, the activation message, how the diffuser behaves with your own broker, or stop it working altogether, and a failed update can
  leave the diffuser unusable. There is no way to go back. If you update anyway, expect to re-check everything (switches, schedule, the live phase, the details), and please open an issue with what changed.
- **Avoid an accidental update:** once the diffuser works with the bridge, you do not need the vendor app again. If you open it and it says a new firmware is available, close it.

## Working on it

- The iPhone app's tests run with `xcodebuild test` (see `ios/README.md`); two optional live tests use a real broker and diffuser and skip themselves otherwise.
- `tools/` has the programs used to investigate the protocol: a capture decoder, raw Bluetooth commands (`blecmd`), a stand-in broker, and the pass-through proxy.
- If you find that your diffuser behaves differently, a capture (with your Wi-Fi password removed) plus a note in `PROTOCOL.md` is the most useful contribution.
