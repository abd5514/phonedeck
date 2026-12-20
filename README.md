# PhoneDeck

A personal Vysor-style macOS app: see and control Android phones and iPhones from the Mac, plus Android emulators and iOS Simulators.

- **Android:** scrcpy server v5.1 (bundled in `vendor/scrcpy`, Apache 2.0) over adb, by USB or Wi-Fi. Video, sound, typing, clipboard, recording.
- **iPhone:** WebDriverAgent signed with a free Apple ID (Personal Team), by USB or Wi-Fi. USB video and sound through the Mac's capture of the phone.
- **Test scripts:** a local API on `http://127.0.0.1:7777` (see `scripts/phonedeck.py` and `scripts/example_test.py`). Real phones are only scriptable after you turn on their Scripts switch.

## Build

Needs Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and the Android platform tools (`adb`).

```bash
cd PhoneDeck
xcodegen generate
xcodebuild -project PhoneDeck.xcodeproj -scheme PhoneDeck -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/PhoneDeck.app
```

For iPhones, clone [appium/WebDriverAgent](https://github.com/appium/WebDriverAgent) into `vendor/WebDriverAgent`, then copy `local-config.example.json` to `local-config.json` and fill in your own team ID and bundle ID. Details and the full history are in [PLAN.md](PLAN.md).
