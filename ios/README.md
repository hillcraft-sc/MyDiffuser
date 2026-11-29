# iPhone app

SwiftUI app that controls the diffuser over Bluetooth (turn the diffuser and fan on and off, show the spray/pause times).
It can also control the diffuser over Wi-Fi: it talks MQTT to your broker using the topics the Home Assistant bridge publishes (`bridge/`).
In Auto mode it uses Wi-Fi when that works and falls back to Bluetooth. Spray/pause times and the schedule need Bluetooth.

Generate the project with `xcodegen generate`, then open `AromaClone.xcodeproj`, set your own Team under Signing, and run on an iPhone
(Bluetooth does not work in the simulator). Run the tests with the `AromaClone` scheme.

- `Core/AromaFrame.swift`: message encoding/decoding (tested against real captured bytes)
- `Core/DiffuserController.swift`: CoreBluetooth connection and commands
- `Core/MQTT.swift`, `Core/MQTTClient.swift`, `Core/WiFiController.swift`: the Wi-Fi route (a small MQTT client, plain TCP, for a home-network broker)
- `Core/KeychainStore.swift`: the broker password lives in the iPhone's Keychain, never in the repository
- `App/`: the screen
- `Tests/`: unit tests

Live test of the Wi-Fi route (needs a real broker and diffuser; credentials come from the environment, never from files):
`TEST_RUNNER_AROMA_HOST=… TEST_RUNNER_AROMA_USER=… TEST_RUNNER_AROMA_PASSWORD=… xcodebuild test -only-testing:AromaCloneTests/WiFiIntegrationTests …`
The same client is also exercised from the Mac by `tools/mqtt_roundtrip`.

Not done yet: schedule editing over Wi-Fi, encrypted (TLS) broker connections, a second diffuser.
