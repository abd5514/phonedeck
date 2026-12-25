<p align="center"><img src="docs/logo.png" width="160" alt="PhoneDeck logo"></p>

<h1 align="center">PhoneDeck</h1>

A personal Vysor-style app for the Mac: see and control your Android phones and iPhones from the Mac, by cable or Wi-Fi, plus Android emulators and iOS Simulators. Click and type on the phone's screen as if you were holding it.

| | Android | iPhone |
|---|---|---|
| Live screen, tap, swipe, type | ✅ USB and Wi-Fi | ✅ USB and Wi-Fi |
| Sound on the Mac | ✅ Android 11+ | ❌ not working yet (the cable delivers silence) |
| Copy and paste between Mac and phone | ✅ | ✅ Mac → phone |
| Record the screen to a movie | ✅ | ✅ |
| Emulators / Simulators | ✅ | ✅ |
| Test scripts (local API) | ✅ | ✅ |

It uses two open-source pieces: the [scrcpy](https://github.com/Genymobile/scrcpy) server for Android (bundled) and [WebDriverAgent](https://github.com/appium/WebDriverAgent) for iPhone (you clone it).

**Accounts:** Android needs no account at all. iPhones need an Apple ID signed in to Xcode: a **free** one works, and a paid **Apple Developer Program** membership also works with fewer limits. See [Apple account: free or paid](#apple-account-free-or-paid).

---

## Contents

1. [What you need](#1-what-you-need)
2. [Install the tools](#2-install-the-tools)
3. [Get the code and build the app](#3-get-the-code-and-build-the-app)
4. [Set up an Android phone](#4-set-up-an-android-phone)
5. [Set up an iPhone](#5-set-up-an-iphone) (and [Apple account: free or paid](#apple-account-free-or-paid))
6. [Emulators and Simulators](#6-emulators-and-simulators)
7. [Using PhoneDeck](#7-using-phonedeck)
8. [Test scripts](#8-test-scripts)
9. [Troubleshooting](#9-troubleshooting)

---

## 1. What you need

- A **Mac** with **macOS 15** (Sequoia) or newer, Apple silicon or Intel.
- **Xcode** 16 or newer (free, from the App Store), about 15 GB of space.
- For iPhones: an **Apple ID**, either free or with a paid Apple Developer Program membership. An iPhone with **iOS 16** or newer (Developer Mode). Android needs no account.
- For Android: any phone or tablet with **Android 5** or newer and a way to turn on USB debugging. Tested on Honor, Pixel emulators and Android 15.
- A **USB cable** for each phone. Wi-Fi is optional, and the first connection is always by cable.
- For Android sound on the Mac: **Android 11** or newer. Control works on Android 5+.

## 2. Install the tools

Open **Terminal** and run these one by one.

**Xcode.** Install Xcode from the App Store and open it once, so it finishes installing its parts. Then:

```bash
sudo xcode-select -s /Applications/Xcode.app
```

```bash
xcodebuild -runFirstLaunch
```

**Homebrew.** Skip this if `brew --version` already works. Otherwise follow the one-line install at [brew.sh](https://brew.sh).

**XcodeGen and adb.** XcodeGen builds the Xcode project from `project.yml`, and adb talks to Android phones:

```bash
brew install xcodegen
```

```bash
brew install --cask android-platform-tools
```

If you already have Android Studio, its adb (in `~/Library/Android/sdk/platform-tools`) works too.

**go-ios** (only for iPhones). It links the Mac to the iPhone over USB. It comes from npm, so you need Node.js first:

```bash
brew install node
```

```bash
npm install -g go-ios
```

**Check everything.** Each of these should print a version:

```bash
xcodebuild -version; xcodegen --version; adb version; ios version
```

## 3. Get the code and build the app

> PhoneDeck finds WebDriverAgent and your `local-config.json` **next to the folder it was built from**. Build it from your own copy of this repo, and keep that folder where it is afterwards. If you move it, build again.

**Clone this repo:**

```bash
git clone https://github.com/abd5514/phonedeck.git
```

```bash
cd phonedeck
```

**Clone WebDriverAgent** into `vendor/` (only needed for iPhones and Simulators). Version 16.15.3 is the one PhoneDeck was tested with:

```bash
git clone --depth 1 --branch v16.15.3 https://github.com/appium/WebDriverAgent.git vendor/WebDriverAgent
```

**Build PhoneDeck:**

```bash
cd PhoneDeck && xcodegen generate
```

```bash
xcodebuild -project PhoneDeck.xcodeproj -scheme PhoneDeck -configuration Release -derivedDataPath build build
```

**Open it:**

```bash
open build/Build/Products/Release/PhoneDeck.app
```

You can drag `PhoneDeck.app` to your Applications folder or the Dock. It still finds the repo folder, because it remembers where it was built.

**Optional:** to use your own app id instead of `com.abd5514.PhoneDeck`, change `bundleIdPrefix` and `PRODUCT_BUNDLE_IDENTIFIER` in `PhoneDeck/project.yml` before running `xcodegen generate`.

## 4. Set up an Android phone

1. **Turn on Developer options:** Settings → About phone → tap **Build number** 7 times. On some phones it is under Software information.
2. **Turn on USB debugging:** Settings → System → Developer options → **USB debugging**.
3. Plug the phone into the Mac. On the phone, tap **Allow** on "Allow USB debugging?". Tick "Always allow from this computer" so it doesn't ask again.
4. Check that it shows up as `device`:

   ```bash
   adb devices
   ```

   If it says `unauthorized`, look for the Allow prompt on the phone again.
5. In PhoneDeck the phone appears under **Phones**. Click **View**.

**Brand notes** (all of these switches are in Developer options):

| Brand | Extra step |
|---|---|
| Xiaomi / Redmi / POCO | Turn on **USB debugging (Security settings)**, or taps and typing are ignored. It needs a Xiaomi account signed in and a SIM card. Also turn on **Install via USB** to install apps by drag and drop. |
| Oppo / Realme / OnePlus | Turn on **Disable permission monitoring**. |
| Honor / Huawei | Turn on **Allow ADB debugging in charge only mode**, or pick **File transfer** in the USB notification. Otherwise the phone may not show up. |
| Samsung | Nothing extra. If it doesn't show, pick **Transferring files** in the USB notification. |
| Phones with a work profile or company management | The admin may block USB debugging. |

**Tips:**
- Keep the screen unlocked the first time, so you can tap **Allow** on the debugging prompt.
- If Vysor or scrcpy is also showing the phone, close them first, so they don't fight over its screen.
- ⌘P (or the power button on the side bar) presses the phone's power button, to wake it or turn its screen off.
- To stop using the phone with this Mac, turn off USB debugging, or tap **Revoke USB debugging authorizations** in Developer options.

**Using it over Wi-Fi:** with the phone plugged in, click **Wi-Fi** on its card. When it appears a second time marked "Wi-Fi", you can unplug the cable. The phone and the Mac must be on the same network. Until the phone restarts, adb keeps listening on the network. Click **Unlink** to turn that off.

## 5. Set up an iPhone

You do this once, then every 7 days PhoneDeck re-signs by itself, because that's how long a free Apple ID's signature lasts.

1. **Sign in to Xcode:** Xcode → Settings → **Accounts** → **+** → Apple ID. Xcode makes a free "Personal Team" for you.
2. **Find your team ID:** first make sure you have a signing certificate: in the same Accounts screen, select your team → **Manage Certificates** → if no **Apple Development** certificate is listed, click **+** → **Apple Development**. Then run:

   ```bash
   security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
   ```

   Your team ID is the 10-character code after `OU=`. Don't use the code in brackets after your name or email: it looks the same but isn't the team ID, and signing fails with it. If you have certificates from more than one team, the command shows only one of them; `O=` is the team's name, so check it's the team you want.
3. **Make your config file:**

   ```bash
   cp local-config.example.json local-config.json
   ```

   Edit `local-config.json`. Put your team ID in `wdaTeamID`, and in `wdaBundleID` a unique id with your own name, such as `com.yourname.WebDriverAgentRunner`. Apple refuses ids that someone else already used. This file stays on your Mac (it's in `.gitignore`).
4. **On the iPhone, turn on Developer Mode:** plug it into the Mac first, then Settings → Privacy & Security → **Developer Mode** → on. The phone restarts and asks you to confirm. If you don't see the switch, open Xcode with the phone plugged in, and it appears.
5. **Trust the Mac:** when the iPhone asks "Trust This Computer?", tap **Trust** and enter its passcode. Check with:

   ```bash
   ios list
   ```

6. **First start:** in PhoneDeck, click **View** on the iPhone. The first time, it builds and installs WebDriverAgent, which takes a few minutes. It shows on the iPhone's home screen as **PhoneDeck**; leave it installed. macOS may ask for your login password to use the signing key; click **Always Allow**.
7. **Trust your developer profile on the iPhone:** the first start fails with an "untrusted developer" message. On the iPhone go to Settings → General → **VPN & Device Management** → your Apple ID → **Trust**. Then click **Try Again** in PhoneDeck.
8. **Allow the camera and microphone** when macOS asks. The iPhone's screen reaches the Mac over USB as a video source, like a camera. Its sound is meant to come the same way, but that doesn't work yet: the Mac receives silence, and the phone keeps playing on its own speaker.
9. **Let PhoneDeck read the iPhone clipboard:** on the iPhone open Settings → Apps → **PhoneDeck** → **Paste from Other Apps** → **Allow**. Without it, iOS answers "Operation not authorized" and copying from the iPhone to the Mac stays empty. (The setting appears once PhoneDeck has tried to read the clipboard; press ⌘C in the iPhone window once if it isn't listed yet.)

Now the screen appears, and you can click and type on it.

**Using it over Wi-Fi:** once the iPhone has been opened by cable, you can unplug it. PhoneDeck switches to Wi-Fi by itself, and a "Wi-Fi" badge shows. The picture is less smooth over Wi-Fi. Plug back in and it switches back to USB.

**Every 7 days:** the free signature runs out. PhoneDeck notices and re-signs by itself. You can also click the **Re-sign** button (the last one on the side bar).

### Apple account: free or paid

Both work the same way in PhoneDeck. The only difference is how you get the team ID for `local-config.json`, and how long the signature lasts.

| | Free Apple ID (Personal Team) | Paid Apple Developer Program ($99/year) |
|---|---|---|
| Signature lasts | **7 days** (PhoneDeck re-signs by itself) | **1 year** |
| Devices | Up to 3 iPhones of your own | Up to 100 iPhones per device type, per year |
| Bundle ids | Up to 10 new app ids per 7 days | No practical limit |
| Team ID | The `OU=` code from step 2 | [developer.apple.com/account](https://developer.apple.com/account) → **Membership details** → Team ID |
| Setup | Sign in to Xcode | Sign in to Xcode with the Apple ID that is in the program |

**Using a paid developer account:**

1. Sign in to Xcode (Settings → Accounts) with the Apple ID that belongs to the program. If you are in more than one team, all of them are listed there.
2. Copy the **Team ID** from developer.apple.com → Account → Membership details.
3. Put it in `wdaTeamID` in `local-config.json`, with a `wdaBundleID` under your own domain, such as `com.yourcompany.WebDriverAgentRunner`.
4. Click **View** on the iPhone. Xcode registers the iPhone with your team and makes the profile by itself (`-allowProvisioningUpdates`), so there's nothing to set up on the website.

**Company team:** if the team belongs to your employer, ask before using it. The iPhone is then registered in the company's account and counts toward its 100-device limit. For a personal setup, a free Apple ID is enough.

**Switching teams:** change `wdaTeamID` in `local-config.json`, then click **Re-sign** on the iPhone's side bar.

## 6. Emulators and Simulators

- **Android emulator:** create and start one in Android Studio (Device Manager). It appears under **Emulators & Simulators** by itself.
- **iOS Simulator:** start one from Xcode (Xcode → Open Developer Tool → Simulator) or with `xcrun simctl boot "iPhone 16"`. It appears by itself. The first View builds WebDriverAgent for Simulators, which takes a few minutes once. No Apple ID or config file is needed.

## 7. Using PhoneDeck

The main window lists every device as a card. **View** opens a phone in its own window: the screen on the left, buttons on the right. Hover over a button to see what it does, or click **Labels** at the bottom of the bar (or right-click the bar) to show a name under every button. The choice applies to all phone windows.

- **Mouse:** click to tap, drag to swipe, scroll to scroll. On Android, a right-click is Back.
- **Keyboard:** typing goes to the phone. ⌘V in the phone window pastes the Mac clipboard straight into the focused field.
- **Copy from the Mac:** on an iPhone, text you copy on the Mac goes onto the iPhone clipboard by itself when you come back to the phone window, so long-press → **Paste** on the phone works. Like copying the other way, the phone shows the PhoneDeck helper app for about a second, and only text copied on the Mac *since you opened the window* is sent. Images and files stay on the Mac.
- **Copy from the phone:** text you copy on the phone goes to the Mac clipboard by itself when you leave the phone window (switch to another Mac app, then paste). ⌘C / ⌘X in the phone window, or the **Copy** button in the iPhone side bar, send it straight away. On an iPhone, PhoneDeck has to show its helper app for about a second each time it reads the clipboard (iOS only lets the app in front read it), and it needs the one-time **Paste from Other Apps** setting from step 9 of the iPhone setup. Only text copied on the phone *since you opened the window* is sent, so whatever you copied on the Mac stays until you copy something new on the phone.
- **Drop files** on an Android window: an `.apk` installs, other files go to the phone's Download folder.

| Shortcut | Android | iPhone |
|---|---|---|
| ⌘H | Home | Home |
| ⌘S | Recent apps | App switcher |
| ⌘B | Back | — |
| ⌘N / ⇧⌘N | Notifications / close panels | Notification Center / Control Center |
| ⌘P | Screen on/off | Lock / wake |
| ⌘R | Rotate | — |
| ⇧⌘R | Record to the Desktop | Record to the Desktop |

Screenshots and recordings are saved on your Desktop. Each window remembers its position, and the pin button keeps it above other windows.

## 8. Test scripts

While PhoneDeck is running, it answers on `http://127.0.0.1:7777`. Only this Mac can reach it. Scripts can tap, swipe, type, find text on screen, take screenshots, and install, launch and stop apps.

- Emulators and Simulators can always be driven by scripts.
- A **real phone** must be allowed first: turn on its **Scripts** switch in the device list.

A small Python helper with no dependencies is in [`scripts/phonedeck.py`](scripts/phonedeck.py):

```python
from phonedeck import PhoneDeck

pd = PhoneDeck()
sim = pd.first(kind="simulator")
sim.launch("com.apple.Preferences")
sim.tap_text("General")
sim.screenshot("general.png")
```

There is a full example in [`scripts/example_test.py`](scripts/example_test.py):

```bash
python3 scripts/example_test.py
```

## 9. Troubleshooting

| Problem | What to do |
|---|---|
| Android phone missing, or `unauthorized` | Unplug and replug it, then tap **Allow** on the phone. Try another cable: some only charge. Run `adb kill-server` and refresh. |
| Android screen shows but taps do nothing | Xiaomi / Oppo / Realme: see the extra switch in [step 4](#4-set-up-an-android-phone). |
| No Android sound | Sound on the Mac needs Android 11+. Check the speaker button on the side bar is on (highlighted). |
| iPhone not listed | Run `ios list`. If it's empty, replug the phone and tap **Trust**, and check that Developer Mode is on. |
| "Missing or invalid local-config.json" | Do [step 5.3](#5-set-up-an-iphone). The file must sit next to this README. |
| "WebDriverAgent is missing" | Clone it into `vendor/WebDriverAgent` ([step 3](#3-get-the-code-and-build-the-app)), then build PhoneDeck again from this folder. |
| Signing fails ("No profiles", "bundle identifier is not available") | Use a more unique `wdaBundleID`, and check that Xcode → Settings → Accounts shows your Apple ID. |
| iPhone app worked last week, fails now | With a free Apple ID the signature lasts 7 days. Click **Re-sign** on the side bar. |
| "Maximum number of apps" / "device limit" when signing | That's a free Apple ID limit: wait 7 days or reuse the same `wdaBundleID`, or use a paid developer account. |
| Phone shows in `adb devices` twice | One entry is USB and one is Wi-Fi. Click **Unlink** on the Wi-Fi one, or run `adb disconnect`. |
| Black iPhone screen over USB | Allow the camera for PhoneDeck: System Settings → Privacy & Security → **Camera**. |
| Anything else | Read the log at `~/Library/Logs/PhoneDeck/PhoneDeck.log`. |

---

The design notes and the full build history are in [PLAN.md](PLAN.md).

The app icon is drawn in code by `PhoneDeck/Tools/make_icon.swift` (run `swift Tools/make_icon.swift` in `PhoneDeck/` to redraw it). It also draws the iPhone version that `PhoneDeck/Tools/brand_wda.sh` puts on WebDriverAgent, so the helper app shows on the iPhone's home screen as **PhoneDeck** with the same logo.

## License

PhoneDeck is released under the [MIT License](LICENSE).

It includes or uses other projects under their own licenses:
- The scrcpy server (`vendor/scrcpy/`) is from [Genymobile/scrcpy](https://github.com/Genymobile/scrcpy), Apache License 2.0. Its license is in [vendor/scrcpy/LICENSE](vendor/scrcpy/LICENSE).
- WebDriverAgent is from [appium/WebDriverAgent](https://github.com/appium/WebDriverAgent), BSD license. It isn't in this repo; you clone it during setup.
