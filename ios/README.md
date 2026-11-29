# iPhone app

SwiftUI app that controls the diffuser over Bluetooth (turn the diffuser and fan on and off, show the spray/pause times).
Wi-Fi control (through the Home Assistant bridge) is planned; today Wi-Fi works through Home Assistant itself.

Generate the project with `xcodegen generate`, then open `AromaClone.xcodeproj`, set your own Team under Signing, and run on an iPhone
(Bluetooth does not work in the simulator). Run the tests with the `AromaClone` scheme.

- `Core/AromaFrame.swift`: message encoding/decoding (tested against real captured bytes)
- `Core/DiffuserController.swift`: CoreBluetooth connection and commands
- `App/`: the screen
- `Tests/`: unit tests

Not done yet: editing the schedule, the Wi-Fi/MQTT transport, a second diffuser.
