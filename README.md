<p align="center"><img src="docs/images/icon.png" width="128" alt="MyDiffuser app icon"></p>

<h1 align="center">MyDiffuser</h1>

<p align="center">Local control for Aromadd and Aroma-Link diffusers. No vendor cloud and no account needed.</p>

A local replacement for the Aroma-Link / Aromadd apps that come with Wi-Fi + Bluetooth scent diffusers. The vendor's apps often cannot get the
diffuser onto Wi-Fi at all, and depend on the vendor's cloud. This project talks to the diffuser directly, so it keeps working on your own network.

<p>
  <img src="docs/images/schedule.png" alt="Schedule tab: alarm-style cards with times, days and spray/rest cycle" width="260">
  <img src="docs/images/editor.png" alt="Schedule editor: time pickers, day circles, spray and rest sliders" width="260">
</p>

*Screenshots use the app's built-in demo data.*

## What you get

- **Home Assistant**: the diffuser and its fan appear as switches, a **Spray phase** sensor (spraying, resting or off) can drive your automations, and the schedule is available over MQTT. No vendor account, no cloud.
- **An iPhone app**: on/off controls and a schedule screen designed like an alarm clock app (cards with times, day circles, spray and rest). You build and install it yourself with Xcode on a Mac (no App Store version, and no Android app); a free Apple ID's installs stop opening after about 7 days. Home Assistant on its own works for everyone.
  Works over **Wi-Fi, with Bluetooth as the backup**, and picks the one that works.
- **About the diffuser**: the app's Settings show the model, firmware version, serial number and Wi-Fi address the diffuser reports (the serial and address stay hidden until tapped). The diffuser only gives these over Bluetooth, so the bridge reads them in the background if its machine is in Bluetooth range, and otherwise a phone that has read them over Bluetooth shares them with the bridge and the other phones. The model and firmware also show on Home Assistant's device page.
- **An offline alert**: a Home Assistant blueprint that notifies your phone when the diffuser has been unreachable for a while.

## How the pieces fit

| Folder | What it is |
| --- | --- |
| [`SETUP.md`](SETUP.md) | **Start here.** Step-by-step setup for your own diffuser. |
| [`bridge/`](bridge/DOCS.md) | The Home Assistant add-on. It pretends to be the vendor's server, so the diffuser connects to your Home Assistant instead. |
| [`ios/`](ios/README.md) | The iPhone app (SwiftUI), with unit and UI tests. |
| [`blueprints/`](blueprints/automation/aroma_link/) | Home Assistant automations: an offline alert, and an HVAC interlock that keeps the diffuser off while the HVAC is off. |
| [`PROTOCOL.md`](PROTOCOL.md) | What was decoded about the Bluetooth and Wi-Fi/MQTT protocols, and what is still unknown. |
| [`tools/`](tools/README.md) | Helper programs used to set the diffuser up (any computer with Bluetooth, or a Mac) and to investigate it. |

## Tested hardware

| | |
| --- | --- |
| Manufacturer / brand | Aromadd |
| Model | **U5W** (set name U5) |
| Amazon | [ASIN B0DCJPK87K](https://www.amazon.com/dp/B0DCJPK87K) |
| Bluetooth name | `diffuser.A5.WIFI` |
| Model string the device reports | `A6/Pro300_2_SEG`, firmware `V1.0.20250419` |

Match your own diffuser by the model on its box or label and by the Bluetooth name your phone sees.

## Status

Early, and tested on **this one diffuser model only**. Other Aromadd and Aroma-Link models are built on what looks like the same platform, so they
*might* work, but that is **not verified**. Models can differ in features (a fan, the number of schedule slots, several oil channels), in their Bluetooth
name, and in the activation message the diffuser expects, so expect some things to need changes.

**Firmware:** only `V1.0.20250419` has been tested. This project cannot update the diffuser's firmware, and an update made with the vendor app might break local control (and cannot be undone), so I recommend not updating. See "Firmware" in [`SETUP.md`](SETUP.md).

If you try it on a different model or firmware, please open an issue and say whether it worked, including the Bluetooth name your phone shows and the
model string the diffuser reports. See [`CONTRIBUTING.md`](CONTRIBUTING.md) for what to include, and what *not* to post.

Known limits: the diffuser's own link to the bridge is unencrypted (its firmware only speaks plain MQTT, so keep it on a separate network), the app-to-broker link can be encrypted with TLS (see `SETUP.md`), and only the Aromadd U5W has been tried.

## Help and privacy

Support and common questions: [mydiffuser.hillcraft-sc.com/support](https://mydiffuser.hillcraft-sc.com/support). Privacy policy (short version: the app collects nothing and makes no internet requests of its own): [mydiffuser.hillcraft-sc.com/privacy](https://mydiffuser.hillcraft-sc.com/privacy). No diffuser? The app has a "Try the demo" button on its first screen.

## Disclaimer

This is an unofficial, independent project. It is **not affiliated with, endorsed by, or supported by** the vendor of the Aroma-Link or Aromadd apps
or devices; those names belong to their owners. It was written by observing how the apps talk to a device the author owns. Use it at your own risk,
on your own device and network.

## License

[MIT](LICENSE).
