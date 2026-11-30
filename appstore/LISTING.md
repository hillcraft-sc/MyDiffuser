# App Store listing (copy and paste into App Store Connect)

The vendor's names (Aromadd, Aroma-Link) are trademarks, so they are kept out of the name, subtitle, keywords and promotional text. The description names Aromadd exactly once, to say which diffusers the app works with (Apple expects a listing to state the hardware it needs), next to a not-affiliated line. This is not legal advice.
Field limits are Apple's; the counts were checked when this was written.

| Field | Value |
|---|---|
| Name (max 30) | `MyDiffuser` |
| Subtitle (max 30) | `Local scent diffuser control` |
| Promotional text (max 170) | `Control your Wi-Fi scent diffuser from your iPhone through your own server. Schedules like alarms, a live spray phase, no vendor cloud, no account. Try the built-in demo.` |
| Keywords (max 100) | `diffuser,scent,aroma,fragrance,home assistant,mqtt,bluetooth,wifi,schedule,smart home,local,private` |
| Support URL | `https://mydiffuser.hillcraft-sc.com/support` |
| Privacy Policy URL | `https://mydiffuser.hillcraft-sc.com/privacy` |
| Marketing URL (optional) | `https://mydiffuser.hillcraft-sc.com` |
| Copyright | `2026 <the name you want shown on the App Store>` (the LICENSE in this repository says `hillcraft-sc`; choose whichever you want the store to show) |
| Category | Primary: **Utilities**. Secondary: Lifestyle (or none). |
| Price | Free |
| Age rating | 4+ (no objectionable content; answer "None" to every question) |
| App Privacy ("nutrition label") | **Data Not Collected** (the app collects nothing: see the Privacy page) |
| Export compliance | The build declares `ITSAppUsesNonExemptEncryption = NO` (only Apple's built-in TLS and hashing). Confirm that yourself if asked. |
| Sign-in required | **No** (there is no account) |
| Screenshots | iPhone 6.3" and 6.9" and iPad 13" in `screenshots/` (see below) |

## Description (max 4000)

MyDiffuser controls a Wi-Fi and Bluetooth scent diffuser from your iPhone, through a small server you run at home. There is no vendor cloud and no account: your phone, your server and your diffuser talk to each other, and nothing leaves your home.

IMPORTANT: MyDiffuser works only with Aromadd Wi-Fi scent diffusers, and is tested on one model (the U5W). It also needs a server at home: an MQTT broker, such as the one in Home Assistant, plus the free MyDiffuser bridge. If you only want to look around, tap "Try the demo" on the first screen: a pretend diffuser lets you try everything without any hardware.

WHAT YOU GET
- Switches for the diffuser and its fan.
- Schedules that work like alarms: start and end times, the days they run, and how long the diffuser sprays and rests. Every change is checked with the diffuser before the app says it is saved.
- A live view of what the diffuser is doing right now: spraying or resting, and how long until the next phase.
- Wi-Fi control from anywhere in the house, with Bluetooth as an automatic backup.
- Details about your diffuser: model, firmware and serial number.
- Light and dark appearance, following your iPhone or your choice.
- A QR code to set up other phones in your household. The password is left out unless you choose to include it.

PRIVATE BY DESIGN
No analytics, no ads, no tracking, no accounts and no third-party code. The app never contacts the developer, and makes no internet requests of its own. The connection to your broker can be encrypted (TLS), using a real certificate or one you choose to trust.

OPEN SOURCE
The app, the bridge and the setup guide are free and open source under the MIT license, so you can read them and check every claim above. Setup instructions, help and the source code are linked from the support page.

MyDiffuser is an independent project. It is not affiliated with or endorsed by the diffuser's maker.

## What's New (the first version)

First release.

## Screenshots

App Store Connect has a separate upload area for each screen size, and each area accepts only exact pixel sizes. Use the folder that matches the area you are in:

| Folder | Size | App Store Connect area |
|---|---|---|
| `screenshots/iphone-6.3/` | 1206 x 2622 | iPhone **6.1" or 6.3"** displays (it also accepts 1179 x 2556, 2622 x 1206 and 2556 x 1179) |
| `screenshots/iphone-6.9/` | 1320 x 2868 | iPhone **6.9"** displays |
| `screenshots/ipad-13/` | 2064 x 2752 | **iPad 13"** displays (only needed because the app supports iPad) |

- Upload each set in the numbered order. They have no transparency (App Store Connect can reject images with an alpha channel).
- They are made in the simulator with the built-in demo, with the status bar set to 9:41 and a full battery. Capture them again if the screens change: build for the simulator, boot the device (iPhone 17 is the 6.3" size, iPhone 17 Pro Max the 6.9" size, iPad Pro 13-inch the iPad size), install the app, then
  `xcrun simctl status_bar <device> override --time 9:41 --batteryState charged --batteryLevel 100`, launch with `-demo -tab control` (or `schedule`, or `-tab schedule -editFirst`), and `xcrun simctl io <device> screenshot file.png`. The `-demo` and `-tab` launch options exist only in debug builds.
  Simulator screenshots carry an alpha channel, so flatten them before uploading (for example by re-saving them through Core Graphics with no alpha).
  `xcrun simctl status_bar <device> override --time 9:41 --batteryState charged --batteryLevel 100`, launch with `-demo -tab control` (or `schedule`, or `-tab schedule -editFirst`), and `xcrun simctl io <device> screenshot file.png`. The `-demo` and `-tab` launch options exist only in debug builds.
