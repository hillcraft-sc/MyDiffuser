# Contributing

Thanks for trying this. The most useful thing you can do is report whether it works on **your** diffuser.

## Reporting a problem or a result

Please include:
- the diffuser's Bluetooth name (for example `diffuser.A5.WIFI`), model and firmware version if you can see them
- whether you used Route A or Route B in `SETUP.md`
- what you expected and what happened, and the bridge add-on log lines around it

**Do not post** packet captures (`.pklg`, `.btsnoop`), your `config.local.env`, the activation message, or any password. Captures contain your
Wi-Fi password. Hide your Wi-Fi name, broker address and MAC address too if you would rather not share them.

## Running the tests

- Bridge: `python3 -m unittest discover bridge/tests`
- Provisioning tool: `python3 -m unittest discover -s tools/tests`
- iPhone app: `cd ios && ./generate.sh`, then run the `MyDiffuser` scheme's tests in Xcode (or `xcodebuild test`). Demo-mode UI tests need
  nothing else; the live ones are skipped unless you provide your own broker details through environment variables (see `ios/README.md`).

## Changing code

Keep the tests passing, and add a test for a bug you fix. The schedule logic in `ios/Core/DayPlan.swift` and `WeekPlan.swift` is the
most delicate part; it has many tests for a reason.
