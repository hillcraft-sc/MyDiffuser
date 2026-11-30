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
