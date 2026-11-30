# iPhone app

SwiftUI app that controls the diffuser over Bluetooth (turn the diffuser and fan on and off, show the spray/pause times).
It can also control the diffuser over Wi-Fi: it talks MQTT to your broker using the topics the Home Assistant bridge publishes (`bridge/`).
In Auto mode it uses Wi-Fi when that works and falls back to Bluetooth. The Schedule tab (alarm-style cards: times, days, spray and rest) works on either route. The Control tab shows the cycle in effect now (or the next one) from the schedule, and on Wi-Fi the live phase ("Spraying, 7 s left", "Resting, sprays again in 1:20") while the screen is open, which needs bridge 0.1.13 or newer. The Settings tab holds the broker login, **About this diffuser** (the model, firmware, serial number and Wi-Fi address the diffuser reports; the last two are hidden until tapped. The diffuser gives them only over Bluetooth: the bridge reads them in the background if it can, otherwise a phone that reads them over Bluetooth shares them through the broker, and every phone remembers them. A phone that already remembers them from an earlier read offers them to the broker if the broker has none, but never over a copy the broker already holds), **Set up another phone** (a QR code and `mydiffuser://setup?...` link; the password is included only if you switch that on, and a link is never applied without a confirmation screen), and an Appearance choice (System, Light or Dark; System follows the phone).

Generate the project with `./generate.sh` (a wrapper for `xcodegen generate`), then open `MyDiffuser.xcodeproj`, set your own Team under Signing, and run on an iPhone
(Bluetooth does not work in the simulator).

**Keeping your Team:** the Xcode project is generated, so a Team you pick in Xcode is lost the next time it is regenerated. Put your Team ID (exactly 10 capital letters and digits, an ID and not the team's name) in a one-line file `ios/team.local.txt` (git ignores it) or in the `DEVELOPMENT_TEAM` environment variable, and `./generate.sh` fills it in every time. `./generate.sh --list-teams` shows the teams Xcode knows with their IDs, and `ios/test-generate.sh` tests the script. Running `xcodegen generate` directly still works and leaves the Team blank. Run the tests with the `MyDiffuser` scheme.

- `Core/AromaFrame.swift`: message encoding/decoding (tested against real captured bytes)
- `Core/DiffuserController.swift`: CoreBluetooth connection and commands
- `Core/MQTT.swift`, `Core/MQTTClient.swift`, `Core/WiFiController.swift`: the Wi-Fi route (a small MQTT client, plain TCP, for a home-network broker)
- `Core/DayPlan.swift`, `Core/WeekPlan.swift`: turn the diffuser's five slots per day into schedule cards and back, touching only what changed (heavily tested)
- `Core/KeychainStore.swift`: the broker password lives in the iPhone's Keychain, never in the repository
- `App/`: the screen
- `Tests/`: unit tests

Live test of the Wi-Fi route (needs a real broker and diffuser; credentials come from the environment, never from files):
`TEST_RUNNER_AROMA_HOST=… TEST_RUNNER_AROMA_USER=… TEST_RUNNER_AROMA_PASSWORD=… xcodebuild test -only-testing:MyDiffuserTests/WiFiIntegrationTests …`
The same client is also exercised from the Mac by `tools/mqtt_roundtrip`.

UI tests (`UITests/`) tap through the screens in the simulator: demo mode needs nothing; the live variant needs `TEST_RUNNER_AROMA_DEBUG_FILE` (a private file with the broker details), and only looks and cancels.

Encrypted (TLS) broker connections are supported: a certificate the phone trusts connects as is, and a self-made one (see `tools/make-broker-cert.sh`) is pinned by its fingerprint after you confirm it. Not done yet: a second diffuser.

## Putting it on TestFlight (or the App Store)

**Status:** the app is *prepared* for this but has not been uploaded. It needs a paid Apple Developer Program account (a free Apple ID cannot do it).

**Already in place** (and checked by `Tests/AppStoreReadinessTests.swift`, which reads the built app): a privacy manifest (`App/PrivacyInfo.xcprivacy`: no tracking, no data collected, and the one
API it uses that Apple asks about, `UserDefaults`, with its reason), the encryption flag (`ITSAppUsesNonExemptEncryption` is false: only Apple's built-in TLS and hashing), the usage descriptions for
Bluetooth and the local network, the icon, and real version numbers (`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`). `./check-privacy-apis.sh` looks for other APIs that would
need a declared reason: run it after adding code that touches files, the disk or the clock hardware. The debug-only launch options (demo mode and the test shortcuts) are compiled out of Release builds.

**The steps you do, on your Apple account:**
1. In App Store Connect: My Apps > New App. Platform iOS, a name (it must not already be taken by another app), the bundle ID `com.hillcraft.MyDiffuser` (it appears in the list once Xcode has registered it), and a SKU of your choosing.
2. Raise `CURRENT_PROJECT_VERSION` in `project.yml` (every upload needs a higher build number than the last), run `./generate.sh`, open the project, choose **Any iOS Device (arm64)**, then Product > Archive,
   then Distribute App > App Store Connect > Upload. Xcode handles the distribution certificate.
3. In App Store Connect > TestFlight: answer the export-compliance question if it asks (the app uses only the encryption built into iOS, which Apple treats as exempt: confirm that yourself), fill in Test Information,
   create an external group and switch on a **Public Link**. External testers need a light "Beta App Review" first. TestFlight builds expire after 90 days, so upload a new build now and then.

**Not done yet, and likely to matter to App Review:**
- **A reviewer cannot try the app.** It needs a diffuser, a bridge and a broker. The demo mode is debug-only; a visible "Try the demo" mode with a pretend diffuser would be needed for a full App Store review,
  and explanatory review notes help for TestFlight but may not be enough.
- A privacy policy page and a support page (both are required for the App Store), screenshots (iPad ones too, because the app supports iPad), the App Privacy and age-rating answers, and a description that says plainly
  what the app needs.
- The vendor's names (Aromadd, Aroma-Link) are trademarks: keep them out of the app's name and be careful how the listing mentions them. This is not legal advice.

