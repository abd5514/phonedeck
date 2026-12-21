# PhoneDeck — build plan

A personal macOS app (Swift + SwiftUI) that shows and controls an **Android phone** and an **iPhone** at the same time, each in its own window.

| | Android | iPhone |
|---|---|---|
| Link | ADB (USB, later Wi-Fi) | WebDriverAgent (USB, later Wi-Fi) |
| Screen | scrcpy server → H.264 → VideoToolbox, ~60 fps | USB screen video via AVFoundation (~60 fps, Phase 5); WDA MJPEG stream (~19 fps) as fallback |
| Input | scrcpy control socket (touch, keys, scroll, clipboard) | WDA HTTP API (tap, swipe, type, Home, buttons) |
| One-time setup | USB debugging on | Developer Mode on + build WDA with free Apple ID (re-run every 7 days) |

**Also works with virtual devices:** Android **emulators** (Android Studio) and iOS **Simulators** (Xcode), next to the real phones. Test scripts can drive any of them through PhoneDeck's local API (Phase 7).

Your Mac already has: Xcode 27, Homebrew, `adb`.

---

## Architecture

```
PhoneDeck.app (SwiftUI, App Sandbox OFF — it runs adb/xcodebuild/go-ios)
├── DeviceManager          finds devices: `adb devices -l` (phones + emulators),
│                          `ios list` (iPhones), `xcrun simctl list devices booted` (Simulators)
├── Android/
│   ├── ADB.swift          thin wrapper around the adb binary (Process)
│   ├── ScrcpySession      push server, start it, open video + control sockets
│   ├── VideoDecoder       H.264/H.265 packets → CMSampleBuffer → AVSampleBufferDisplayLayer
│   └── ControlEncoder     mouse/keyboard → scrcpy binary control messages
├── iOS/
│   ├── WDARunner          runs `xcodebuild test` for WebDriverAgentRunner, keeps it alive
│   ├── PortForwarder      `ios forward 8100` / `9100` (go-ios) over USB
│   ├── WDAClient          HTTP client: /session, /actions, /wda/keys, /wda/homescreen …
│   └── MJPEGView          reads multipart MJPEG from :9100, draws frames
├── API/
│   └── AutomationServer   local HTTP API on 127.0.0.1 for test scripts (Phase 7)
└── UI/
    ├── DeviceListView     main window: phones, emulators, Simulators, Connect buttons
    ├── PhoneWindow        one window per phone: video + toolbar (Home, Back, Rotate, Screenshot)
    └── InputMapper        view coordinates → device coordinates (pixels for Android, points for iOS)
```

Key design rule: **both phones share one protocol**:
`protocol PhoneSession { var frames; func tap(at:), drag(from:to:), type(_:), press(_ button:) }`.
The UI never knows which platform it is talking to.

---

## Phase 0 — Setup (½ day)

1. `npm install -g go-ios` (not in Homebrew; npm package from the go-ios author). USB port forwarding + iOS 17+ tunnel. Check with `ios list`. ✅ v1.3.2 installed.
2. Download the **scrcpy server** file matching one pinned scrcpy version (from the scrcpy GitHub release, Apache 2.0) and bundle it in the app's Resources. The client protocol must match that exact version. ✅ `vendor/scrcpy/scrcpy-server-v5.1`, SHA-256 checked against the release's `SHA256SUMS.txt`.
3. Clone `appium/WebDriverAgent`. Open it in Xcode, set **Signing → Team = your Personal Team (free Apple ID)** for `WebDriverAgentLib` and `WebDriverAgentRunner`, and change the bundle ID to something unique (e.g. `com.<you>.WebDriverAgentRunner`).
4. iPhone: Settings → Privacy & Security → **Developer Mode** → on (restarts). After the first install, trust the developer profile: Settings → General → VPN & Device Management.
5. Android: Developer options → **USB debugging** → on. Check with `adb devices`.
6. Create the Xcode project `PhoneDeck` (macOS App, SwiftUI). Turn **App Sandbox off** in Signing & Capabilities.

**Done when:** `adb devices` and `ios list` both show your phones, and WDA runs once from Xcode (`Product → Test` on WebDriverAgentRunner) and answers `curl http://localhost:8100/status` after `ios forward 8100 8100`.

**✅ Phase 0 done (2026-12-20):**
- Devices: Honor NIC-LX2 (Android, `<android-serial>`), iPhone 12 (iOS 27.0.1, `<iphone-udid>`, Developer Mode on), iPhone 17 Simulator (iOS 27.0).
- WDA v16.15.3 in `vendor/WebDriverAgent`, signed with team `<TEAM_ID>` (Personal Team of the Xcode account, not the company team), bundle id `com.abd5514.WebDriverAgentRunner`, build in `build/wda-device`. The certificate is trusted on the iPhone.
- Start WDA on the iPhone:
  `xcodebuild -project vendor/WebDriverAgent/WebDriverAgent.xcodeproj -scheme WebDriverAgentRunner -destination id=<iphone-udid> -derivedDataPath build/wda-device -allowProvisioningUpdates DEVELOPMENT_TEAM=<TEAM_ID> CODE_SIGN_STYLE=Automatic PRODUCT_BUNDLE_IDENTIFIER=com.abd5514.WebDriverAgentRunner test-without-building`
  (after 7 days: same command with `build-for-testing` first to re-sign).
- Reached over USB with `ios forward <mac port> 8100` (works on iOS 27 without `ios tunnel start`) and over Wi-Fi at the phone's IP. `/wda/homescreen` and `/wda/screen` tested (390×844 pt, scale 3).
- PhoneDeck app: `PhoneDeck/` (XcodeGen `project.yml`, `xcodegen generate`), ad-hoc signed, no sandbox; lists all devices, refreshing every 3 s.

---

## Phase 1 — Android screen (1–2 days)

1. `ADB.swift`: run adb with `Process`, capture output, list devices.
2. `ScrcpySession` start sequence:
   - `adb push scrcpy-server /data/local/tmp/scrcpy-server.jar`
   - `adb forward tcp:<port> localabstract:scrcpy_<scid>`
   - `adb shell CLASSPATH=/data/local/tmp/scrcpy-server.jar app_process / com.genymobile.scrcpy.Server <version> scid=<scid> tunnel_forward=true audio=false control=true …`
   - Connect the **video** socket first, then the **control** socket (in forward mode, the first socket also gets the dummy byte + device name).
3. Read the video stream: codec metadata (codec id, width, height), then packets with a 12-byte header (PTS + config/keyframe flags, packet size).
4. `VideoDecoder`: keep the SPS/PPS from config packets → `CMVideoFormatDescription`, wrap each packet in a `CMSampleBuffer`, enqueue it on `AVSampleBufferDisplayLayer` (it hardware-decodes for you).
5. `PhoneWindow`: show the layer, keep aspect ratio, resize on rotation (new config packet).

> Before coding the socket parsing, read the pinned version's `doc/develop.md` in the scrcpy repo: the exact header layout and server options change between versions.

**Done when:** the Android screen shows live in a Mac window, smoothly, and rotates correctly.

**✅ Phase 1 done (2026-12-20):** tested on the Honor NIC-LX2. Connect → server pushed and started → live home screen; notification shade shows up in about 1 s; closing the window stops the server and removes the adb forward.
Code: `Core/TCPConnection.swift` (blocking socket), `Android/ScrcpySession.swift` (start sequence, video loop), `Android/H264Decoder.swift` (Annex B → AVCC → `AVSampleBufferDisplayLayer`), `UI/AndroidWindowView.swift`, `UI/VideoLayerView.swift`. The control socket is already opened (the server requires it) but not used until Phase 2.
Not tested yet: rotation (landscape apps), and the window does not resize itself when the video size changes.

---

## Phase 2 — Android control (1–2 days)

1. `ControlEncoder`: encode scrcpy control messages (big-endian binary):
   - inject touch (mouse down/move/up → action, pointer id, x, y, screen w/h, pressure)
   - inject scroll (trackpad/wheel)
   - inject keycode (Back, Home, App switch, Power)
   - inject text (typing)
   - set clipboard / get clipboard
2. `InputMapper`: map the click point in the view → device pixels (handle letterboxing and rotation).
3. Keyboard: Mac key events → Android keycodes; plain text → inject-text.
4. Toolbar: Back, Home, Recents, Power, Screenshot (`adb exec-out screencap -p`).
5. Drag-and-drop onto the window: `.apk` → `adb install`, other files → `adb push /sdcard/Download/`.
6. **Clipboard, both ways:**
   - Mac → Android: Cmd+V in the Android window → scrcpy *set clipboard* message with the paste flag on (sets the phone clipboard and pastes into the focused field).
   - Android → Mac: read the *device clipboard* messages scrcpy sends on the control socket → write to `NSPasteboard`.
   - Images/files: drag and drop (step 5).

**Done when:** you can use the Android phone fully from the Mac with mouse + keyboard, and copy/paste works both ways.

**✅ Phase 2 built (2026-12-20).** Code: `Android/ControlMessage.swift` (v5.1 binary messages), `UI/AndroidScreenView.swift` (mouse/keyboard → phone), session `send`/clipboard reader/screenshot/drop in `Android/ScrcpySession.swift`, toolbar + drop + rotation resize in `UI/AndroidWindowView.swift`.
Tested on the Honor phone: drag (opened notifications), tap (search bar, Settings search box), toolbar Back, ⌘S recent apps, ⌘H Home, typing text ("wifi"), Backspace, window snaps to the phone's shape, cleanup on close.
Not tested by me (the test tool can't send these, or they would change things on the phone/Mac): right-click Back, middle-click Home, scroll wheel/trackpad, ⌥-drag pinch, ⌘V/⌘C clipboard both ways, drag-and-drop install/copy, screenshot to Desktop, ⌘R rotation + window resize.

**Phase 3 — built and tested (2026-12-20):**
- Connect on the iPhone row opens an iPhone window. PhoneDeck forwards WDA (8100) and MJPEG (9100) over USB with `ios forward`. If WDA isn't answering, it starts it itself (`xcodebuild … test`; ready in ~20 s), and stops it again on close/quit.
- Signing settings come from `local-config.json` (gitignored; template in `local-config.example.json`), so no team ID ends up in the code.
- Screen: MJPEG at 30 fps, half size, quality 60. Window takes the phone's shape.
- Input: click = tap, hold ½ s = long press, drag = swipe (replayed on release with its real path and speed, at least 150 ms). Toolbar Home.
- Device list shows the phone's own name (via `ios info`) instead of "iPhone13,2".
- Tested: live screen, tap opened an app, Home, swipe left to App Library, quit cleans up WDA and forwards.
- Known limits: drags are sent when you let go (WDA can't follow the mouse live); each tap takes a round trip to WDA.

**Phase 3 fixes after user testing (2026-12-20):**
- Drops: swiping WebDriverAgent away in the iPhone app switcher kills it (killing other apps is fine, tested with Settings). Before, a drop shut WDA down and Try Again rebuilt and reinstalled it. Now WDA runs from `WDARunner` until PhoneDeck quits; a dropped stream reconnects by itself (up to 5 tries); if WDA died it restarts with `test-without-building` (no rebuild). Tested: killed WDA on the phone → back in ~7 s. Closing/reopening the window → 1.5 s, same WDA run.
- If another client replaces WDA's session, PhoneDeck opens a new one and retries the touch.
- Speed (measured): tap via `/actions` ~0.47 s vs `/wda/tap` ~0.74 s (USB round trip is 3 ms; the rest is iOS's test system). At most 2 touches wait in line, so clicks don't pile up into seconds of lag. Screen stream ~19 fps at any size (the phone's screenshot speed); now 40% size, quality 50. A real fix for video lag is Phase 5 (USB screen capture).
- Log file: `~/Library/Logs/PhoneDeck/PhoneDeck.log` (connects, drops, reconnects, WDA exits, dropped touches).
- Windows: no longer shrink each time they open (toolbar height was lost when fitting); snap back to the phone's shape after a manual resize; title moved out of the toolbar so the buttons fit.

**Fixes after user testing (2026-12-20):**
- ⌘P did nothing: the Honor ignores POWER from the scrcpy server, and toggles it inconsistently even via adb. Now ⌘P reads `dumpsys power` and sends SLEEP (223) or WAKEUP (224) via adb. Tested: off and on; confirmed by the user.
- Mac text shortcuts: any ⌘+letter/digit that PhoneDeck doesn't use goes to the phone as Ctrl+key (⌘A select all, ⌘Z undo, ⌘F find …); ⌘←/⌘→ line start/end; ⌥←/⌥→ word jump; ⌥⌫ delete word; ⌘⌫ delete to line start; ⇧ adds selection. Tested on the phone: ⌘A, ⌥⌫, ⌘←.
- Quitting with ⌘Q now stops the server and removes the adb forward (tested).

---

## Phase 3 — iPhone screen + taps via WDA (2–3 days)

1. `WDARunner`: start in the background
   `xcodebuild -project WebDriverAgent.xcodeproj -scheme WebDriverAgentRunner -destination id=<UDID> -allowProvisioningUpdates test`
   Watch its output for `ServerURLHere`; restart it if it dies.
2. `PortForwarder`: `ios forward 8100 8100` (API) and `ios forward 9100 9100` (MJPEG). On iOS 17+, go-ios may first need `sudo ios tunnel start` (run once per boot; the app can tell you when).
3. `WDAClient`:
   - `POST /session` → session id
   - `GET /window/size` → screen size in **points** (taps use points, not pixels)
   - `POST /session/{id}/appium/settings` → `mjpegServerFramerate: 30`, `mjpegScalingFactor: 50–100`, `mjpegServerScreenshotQuality: 50–80`
4. `MJPEGView`: open `http://localhost:9100`, split the multipart stream on boundaries, decode each JPEG (`NSImage`/`CGImageSource`), draw it.
5. Click → `POST /session/{id}/actions` (W3C pointer: move → down → pause → up) at the mapped point.

**Done when:** the iPhone screen shows in a Mac window and clicking taps the right spot.

---

## Phase 4 — iPhone full control (1–2 days)

1. Drag → W3C actions with moves (swipe, scroll lists, pull-down Control Center/Notifications from the edges).
2. Long press → down + pause 600 ms + up.
3. Typing → `POST /session/{id}/wda/keys` (`value: [chars]`); Return/Backspace via special keys.
4. Buttons → `POST /wda/homescreen`, lock/unlock (`/wda/lock`, `/wda/unlock`).
5. App switcher → slow swipe up from the bottom edge.
6. Scroll wheel/trackpad → short drags in that direction.
7. "Re-sign" button in the app: re-runs the xcodebuild step when the 7-day profile expires (detect the launch failure message).
8. **Clipboard:**
   - Mac → iPhone: Cmd+V in the iPhone window → type the Mac clipboard text with `/wda/keys` (no Paste menu, no "Allow Paste" popup). For long text (> ~500 chars) → `POST /wda/setPasteboard` (base64) and show a hint to long-press → Paste.
   - iPhone → Mac: first relied on **Universal Clipboard**; replaced on 2026-12-21 by reading the clipboard through WDA (see "More polish").
   - Images: Universal Clipboard, or `/wda/setPasteboard` with content type `image`.

**Done when:** you can navigate, type in apps, switch apps, and paste Mac text into the iPhone.

**Phase 4 — built and tested (2026-12-20):**
- Measured first (Settings search box): `/wda/keys` types text in ~0.3 s and handles Delete (`\b`) and Return. The hardware-key route (`/wda/element/0/keyboardInput`) does ⌘ shortcuts (⌘A, ⌘C, ⌘V, ⌘Z) but not arrows or Delete. Arrow keys can't be sent to an iPhone at all this way (shows a hint).
- Clipboard: iOS ignores WDA's clipboard while WDA is in the background. Mac → iPhone (⌘V): text up to 200 characters is typed; longer text briefly brings WDA to the front, sets the clipboard, switches back and sends ⌘V (~3 s, tested). iPhone → Mac: ⌘C/⌘X copy on the iPhone (tested), but iOS won't let WDA read what other apps copied, so it reaches the Mac only through Universal Clipboard.
- Keys: typing is batched while a send is in flight. ⌘ shortcuts are caught before the Mac menu bar (⌘H was hiding PhoneDeck). ⌘H Home, ⌘S app switcher, ⌘N Notification Center, ⇧⌘N Control Center, ⌘P lock/wake; other ⌘+letter goes to the iPhone. ⌘W/Q/M/,/` stay with the Mac.
- Scroll wheel/trackpad → one swipe after you stop scrolling. Toolbar: Home, App Switcher, More (Notification/Control Center, lock, paste, Re-sign).
- Re-sign: More → "Re-sign WebDriverAgent…" rebuilds and signs. Also automatic: if the quick start fails without a known reason (e.g. the free 7-day signature expired), PhoneDeck re-signs once by itself.
- Tested on the iPhone through PhoneDeck: typing "wifi", Delete, ⌘A + type (replaced), ⌘Z, ⌘S app switcher (needed a stepwise swipe from the very bottom edge), ⌘N, ⇧⌘N, scroll in Settings, ⌘↑/⌘↓ accepted (no error; not checked on screen).
- Not tested by me: ⌘H by key (the toolbar Home works; my test tool doesn't send ⌘H), ⌘V/⌘C from the Mac keyboard (the tool won't touch the Mac clipboard; the underlying calls were tested directly), ⌘P lock (would leave the phone at its passcode), Re-sign (the tool can't open the More menu), Universal Clipboard.

**Phase 4 fixes after user testing (2026-12-20):**
- "No ⌘ shortcut worked": the Mac keyboard was set to Arabic, so ⌘A arrived as ⌘ش, ⌘V as ⌘ب, ⌘H as ⌘ا, and nothing matched. Shortcuts now use the physical key (like the Mac menu bar), in both the iPhone and Android windows. Typing still sends the characters of the active layout (Arabic typing works).
- Keys are caught whenever the iPhone window is in front, not only when its screen has keyboard focus.
- Slowness: one scroll waited the full 15 s for WDA and everything queued behind it. Touches now give up after their own length + 4 s; scrolls made while one is waiting merge into it. Measured in Settings: tap 0.43 s, scroll swipe 0.8 s, typing 0.31 s, shortcut 0.3–0.4 s (WDA's idle settings made no difference). A ring shows at once where you clicked.
- The log records every touch/key with its time (and time waited in line); WDA's own chatter no longer floods it.
- Home-screen swipes took 3-5 s: each extra point in a replayed drag costs WDA time there, and WDA waited up to 2 s for the page animation. Drags are now sent as start + end (plus up to 2 bends), at most 600 ms long, and `animationCoolOffTimeout`/`waitForIdleTimeout` are 0. Home-screen page swipe: ~1.1-1.2 s.
- The click ring also shows in the Android window (shared `showClickRing`).

- Replayed drags are at most 300 ms long. Measured on the home screen: the page starts moving ~0.45 s after the request (iOS's test system preparing the touch, which can't be removed without hardware) plus the picture's own delay. A white trail follows the mouse while dragging; the iPhone gets the swipe when you let go (WDA takes a gesture only in one piece).

---

## Phase 5 — smooth iPhone video over USB

**Built and tested (2026-12-20).**
- `iOS/USBScreenCapture.swift`: sets CoreMediaIO's `kCMIOHardwarePropertyAllowScreenCaptureDevices`, then the iPhone appears ~1–2 s later as an `AVCaptureDevice` (`.external`, muxed, model "iOS Device", named like the phone). An `AVCaptureSession` feeds an `AVCaptureVideoPreviewLayer` inside the iPhone window's screen layer.
- Needs Camera permission for PhoneDeck (asked once; `NSCameraUsageDescription` in project.yml). PhoneDeck is ad-hoc signed, so macOS may ask again after a rebuild.
- `IOSSession`: tries USB video first; if it's not allowed or not found within 6 s, falls back to the WDA MJPEG stream. If the video stops (unplugged, error), it switches to MJPEG. With USB video, a lost WDA connection is noticed from failed touches and reconnects.
- Tested: video on in ~1 s after WDA is ready, sharp full-resolution picture. Taps take the same time with and without the video (0.65 s in Settings both ways), so the video doesn't slow WebDriverAgent.
- Not tested yet: unplug/replug while open, rotation, two iPhones, whether the phone's sound moves to the Mac while capturing.

**Phase 5 fixes after user testing (2026-12-20):**
- Sideways swipes felt like 2 s: ~1.2–1.4 s on the phone after release, plus the drag itself. Now a quick, clearly sideways drag (30 pt within 0.3 s, not at the top/bottom edge) is sent while the mouse is still moving. On the home screen it uses WDA's `/wda/swipe` (iOS's own swipe across the middle, ~0.55 s total vs ~1.1 s for a W3C swipe); in other apps a short 120 ms swipe from where the drag started (so swipe-to-delete on a row still works). The app in front is looked up (~0.2 s) once the mouse has moved 8 pt, not on mouse-down, so plain taps don't wait for it. Slow drags still replay exactly on release.
- The first touch after connecting failed ("network connection was lost") and caused a reconnect: kept-alive HTTP connections through the USB forward go stale. Every WDA request now uses a fresh connection (`Connection: close`, ~3 ms over USB), plus one retry.
- Not reachable: ~0.45 s of iOS's test system preparing each touch.
- Not yet tested through the window (my drag tool was blocked); the quick swipe itself was tested directly (pages turn, 0.53–0.58 s).

---

## Phase 5b — Emulators and Simulators (1 day)

**Android emulator:** nothing special. It appears in `adb devices` as `emulator-5554` and the same scrcpy session (Phases 1–2) works on it.

**iOS Simulator:** easier than a real iPhone:
1. Find booted Simulators: `xcrun simctl list devices booted -j`.
2. Run WDA on it: `xcodebuild … -scheme WebDriverAgentRunner -destination 'platform=iOS Simulator,id=<SIM_UDID>' test`. **No signing, no Developer Mode, no 7-day expiry.**
3. No port forwarding: WDA listens on the Mac itself (`localhost:8100`, MJPEG `localhost:9100`). Give each Simulator its own ports if you run several (`USE_PORT` / `MJPEG_SERVER_PORT` environment variables for WDA).
4. Screen: WDA MJPEG stream (Phase 3), or skip mirroring and just use the Simulator's own window. USB capture (Phase 5) does not apply.
5. Extras from `simctl`: install your app (`xcrun simctl install`), launch it, open URLs, set location, and copy Mac text into the Simulator (`xcrun simctl pbcopy`).

**Done when:** the device list shows the emulator and a booted Simulator next to the real phones, and both can be controlled.

**Built and tested (2026-12-20).**
- Android emulator: works as it was (same scrcpy session). Tested with `Pixel_8_API_35_family` (listed as "sdk gphone64 arm64"): screen, tap (opened Photos), Home.
- iOS Simulator: Connect now shows for Simulators. `IOSSession` sees a Simulator by its UUID-style id and skips USB tunnels, signing and USB video. `WDARunner.startSimulator` runs WDA with `test-without-building` from `build/wda-sim` (unsigned build, `CODE_SIGNING_ALLOWED=NO`; built once with `build-for-testing`, or by the first `test` run), on its own Mac ports per Simulator passed as `TEST_RUNNER_USE_PORT` / `TEST_RUNNER_MJPEG_SERVER_PORT`. Screen: WDA MJPEG straight from the Mac port.
- Paste of long Mac text into a Simulator uses `xcrun simctl pbcopy <udid>` then ⌘V. Re-sign says it isn't needed.
- Tested on the iPhone 17 Simulator (iOS 27.0): connected in 17 s, tap 0.40 s (opened Contacts), Home.
- Not tested: paste into a Simulator, two Simulators at once, the first-ever run without a prebuilt `build/wda-sim`.

---

## Phase 7 — Local API for test scripts (2–3 days)

PhoneDeck runs a small HTTP server on `127.0.0.1:7777` (local only) so any script (Python, JS, shell) can drive **any connected device** by id. Every call goes through the same `PhoneSession` used by the UI, so it works the same on phones, emulators and Simulators.

| Endpoint | What it does |
|---|---|
| `GET /devices` | list devices (id, name, platform, real/virtual, screen size) |
| `POST /devices/{id}/tap` `{x, y}` | tap |
| `POST /devices/{id}/swipe` `{x1, y1, x2, y2, ms}` | swipe |
| `POST /devices/{id}/type` `{text}` | type text in the focused field |
| `POST /devices/{id}/press` `{button}` | home / back / lock … |
| `GET /devices/{id}/screenshot` | PNG |
| `POST /devices/{id}/app/launch` `{bundleId or package}` | open an app |
| `POST /devices/{id}/install` `{path}` | install `.apk` / `.app` |
| `GET /devices/{id}/find?text=Login` | find an element by visible text and return its position |

`find` uses `adb shell uiautomator dump` on Android and WDA `/source` or `/elements` on iOS, so scripts can tap "the Login button" instead of fixed coordinates.

Include a tiny Python helper (`phonedeck.py`) and one example test, for example: open the app, log in, check that the home screen shows.

> For large, serious test suites, **Maestro** (YAML flows, runs on emulators and Simulators) or **Appium** are the standard tools. PhoneDeck's API is for quick scripts and for watching the run live in its windows. Both can be used together.

**Done when:** one script logs into your school-project app on the Android emulator and the iOS Simulator, and you can watch it happen in PhoneDeck.

**Built and tested (2026-12-20).**
- `Sources/API/LocalAPIServer.swift`: HTTP/1.1 + JSON on 127.0.0.1:7777 (Network.framework, local only). `GET /` lists the endpoints. Refuses requests with an `Origin` header (web pages), a Host other than 127.0.0.1/localhost:7777 (DNS rebinding), and POSTs without `Content-Type: application/json`. Every call is logged as `[api]`.
- `Sources/API/DeviceAPI.swift`: Android phones/emulators through `adb` (`input tap/swipe/text/keyevent`, `screencap`, `uiautomator dump`, launcher screen via `cmd package resolve-activity` + `am start`, `install -r`). iPhones/Simulators through WDA: joins the session a PhoneDeck window already has (`/status` sessionId) instead of making a new one; starts WDA itself if needed (own USB forward for a real iPhone). `find` = uiautomator nodes (Android) / WDA predicate on label, name, value (iOS), centers returned in tap units (Android pixels, iOS points).
- **Real phones are off for scripts** until "Scripts" is ticked for that phone in the device list (`ScriptAccess`, stored in PhoneDeck's defaults, checked on every call, never settable through the API). Emulators and Simulators: always. This matches the school project's own rule (t847 refuses the Honor phone unless `ALLOW_HONOR=1`, and test-school-4 never runs on a real phone).
- `scripts/phonedeck.py` (standard library only: devices, tap, swipe, type, press, launch, terminate, install, screenshot, find, wait_for, tap_text) and `scripts/example_test.py` (Settings → tap a row by text → check the next screen → screenshot → Home).
- Tested: example test PASS on emulator-5554 and the iPhone 17 Simulator (34 s for both). Refusals: Origin 403, foreign Host 403, form POST 400, unknown device 404, bound to 127.0.0.1 only.
- Not tested: the 403 for a real phone with "Scripts" off (both phones were switched on in the app during testing), install, typing through the API, a real iPhone through the API with no window open.
- Fixed on the way: finding tools (`adb`, `ios`) ran a login shell that could hang for minutes (it stalled behind a macOS permission prompt; `adb` lives under ~/Documents). It now checks common folders first, gives the shell 10 s, and no longer blocks other lookups while waiting.
- School project (Muhjati `schoolbus/tests/t847`): its loops use Maestro, not PhoneDeck. Running PhoneDeck's WDA and Maestro's iOS driver on the same Simulator at once may clash (both are XCUITest runners); use different Simulators or one at a time.

---

## Phase 6 — Polish (ongoing)

- Wi-Fi mode: Android `adb tcpip` / wireless debugging; iPhone WDA via the device's IP (same network).
- Auto-reconnect when a cable is unplugged/replugged.
- Android audio (scrcpy `audio=true`, Android 11+) → decode + play with AVAudioEngine.
- Clipboard sync both ways (Android via scrcpy; iPhone via WDA `/wda/setPasteboard`, `/wda/getPasteboard`).
- Screen recording to file (AVAssetWriter).
- Window per phone remembers its size/position; "always on top" toggle.

**Built (2026-12-20).**
- **Window memory + always on top** (`WindowHelpers.swift`: `rememberPlacement`, `PinButton`): each phone's window reopens where it was; the pin button floats it above other apps (window level 3), saved per phone. Tested on the emulator: closed and reopened at the same place, still pinned.
- **Auto-reconnect.** Android: when a streaming phone drops, the window waits up to 10 minutes for `adb get-state` = device and connects again (Wi-Fi devices are re-dialled with `adb connect`). A connection counter makes events from the old connection harmless. Tested with `adb reconnect` on the emulator: back in 1.8 s. iPhone: after the 5 quick retries it waits up to 10 minutes for the phone to show up on USB again (`ios list`), then reconnects; if the cable is pulled and the phone's Wi-Fi address is known, it first tries Wi-Fi (below). Not tested with a real unplug.
- **Screen recording** (record button, ⇧⌘R) to a .mov on the Desktop. iPhone: one `AVCaptureMovieFileOutput` stays attached for the whole USB video run (adding one per recording failed the second time with "Cannot Record"; fixed and tested: two recordings back to back both saved). Android: the scrcpy H.264 stream is written as is (`VideoFileRecorder`, AVAssetWriter passthrough), starting at a fresh keyframe (control message RESET_VIDEO = 17); a rotation ends the file. iPhone: `AVCaptureMovieFileOutput` on the USB video session, with the phone's sound. Simulator: `simctl io recordVideo`. iPhone without USB video: refused with a message. Tested on all three (emulator 864×1920, iPhone 1170×2532 ~58 fps + AAC, Simulator 1206×2622).
- **Sound on the Mac.** Android 11+: scrcpy `audio=true audio_codec=raw` (third socket, order video → audio → control), PCM played with AVAudioEngine, capped at 0.25 s queued so it never lags. While on, the phone's own speaker is silent; "Sound on Mac" in the More menu turns it off (reconnects). Tested on the emulator (heard on the Mac). iPhone: `AVCaptureAudioPreviewOutput` on the USB video source, same switch (instant), **but it doesn't work (tested 2026-12-20)**: the source delivers 48 kHz stereo 16-bit buffers that are all zero, and the phone keeps playing on its own speaker. Tested with a ringtone preview; the Phase 6 iPhone recording's AAC track was silent too. Microphone permission is allowed (now requested and logged at start), so that isn't the cause. Not yet tested with media sound (Music/video), which may be the only kind the cable carries. A `SoundMeter` in `USBScreenCapture` logs the first non-silent buffer (`[usb-video] first sound from the phone`). Parked at the user's request. Simulators play on the Mac by themselves.
- **Wi-Fi.** Android: a "Wi-Fi" button next to a USB phone runs `adb tcpip 5555` + `adb connect <ip>:5555`; the phone then appears a second time with a Wi-Fi icon ("Unlink" removes it). adb keeps listening on the network until the phone restarts (key-authorized). Tested on the Honor phone (2026-12-20): connected in ~4 s, streamed with sound, Recent apps / Home worked over Wi-Fi. The Wi-Fi entry is a separate device for scripts (its own "Scripts" box). iPhone: while on USB, the phone's Wi-Fi address is read from WDA `/status`; if the cable is pulled, the window talks to WDA at `<ip>:8100` and MJPEG at `<ip>:9100` (verified reachable: /status 0.08 s), and switches back to USB video when the cable returns. Whether WDA survives the unplug (xcodebuild runs it over USB) is not tested yet.
- Clipboard: already done in Phases 3–4 (Android both ways; iPhone Mac → phone, phone → Mac via WDA `/wda/getPasteboard` since 2026-12-21).

---

**Look (2026-12-20):** the school console's "sea and sand" look (school_bus_BE `public/console/css/look-sea.css`), always in its light version (`Sources/UI/Theme.swift` keeps the dark colours too; `.preferredColorScheme(.light)` in PhoneDeckApp picks light). The device list is Vysor-style cards in two groups (Phones; Emulators & Simulators) under a sky-tinted header with the sun-yellow logo; each card has its status pill, Scripts switch, Wi-Fi pill and a sea-blue "View" pill. Phone windows have their controls in a 52-pt teal side bar on the right (like the console's side menu) instead of a top toolbar (`SideRail`, `RailButton`); the window keeps the phone's shape with the bar beside it (`fitContent(to:side:)`). "On" buttons (sound, pin) show the console's active-menu pill; recording shows alarm red.

**More polish (2026-12-21).**
- **Phone-side icon.** WebDriverAgent shows on the iPhone's home screen as **PhoneDeck** with the PhoneDeck logo. `Tools/make_icon.swift` also draws a full-bleed iPhone icon (`Tools/iPhoneIcon.xcassets`); `Tools/brand_wda.sh` compiles it with `actool`, puts it and `CFBundleDisplayName` into the built `WebDriverAgentRunner-Runner.app`, and signs it again with the same certificate (by SHA-1) and entitlements. It works on a copy and does nothing when the stamp in Info.plist is current. `WDARunner` runs one zsh process per start: `build-for-testing` when needed, the branding, then `exec xcodebuild test-without-building`, so `isRunning` stays true throughout. Tested on the iPhone with the saved build and after a fresh build. Android installs no app (the scrcpy server is a temporary file), so there's no icon there.
- **Side bar labels.** A Labels button at the bottom of the side bar (or right-click on the bar) shows a short name under every button; one setting (`railShowsLabels`) for all windows, and the window widens (52 → 74 pt bar) keeping the phone's shape.
- **Volume removed.** On this iPhone the volume didn't move from WDA's `pressButton`, a raw HID consumer key, or even the phone's own buttons (sound routed to a device the phone can't set), so the volume buttons, ⌘↑/⌘↓ shortcuts and the API's `volumeUp`/`volumeDown` were removed on both platforms.
- **Red touch animation.** The tap ring (iPhone and Android) and the iPhone swipe trail are red (#E53935, a lighter shade of the alarm red) instead of white, so they show on light and dark phone screens (`UI/ClickRing.swift`, one `touchColor`).
- **iPhone → Mac copy over USB.** Universal Clipboard didn't deliver (and stops passing text while the Mac clipboard holds an image). PhoneDeck reads the iPhone clipboard itself with `POST /wda/getPasteboard`, which iOS only allows while WDA's app is in front *and* with Settings → Apps → PhoneDeck → **Paste from Other Apps → Allow** (otherwise `PBErrorDomain 13 "Operation not authorized"`; a background read returns nothing even with Allow). So each read brings WDA's app to the front for about a second, reads, and switches back. Triggers: ⌘C/⌘X (copy on the phone, then read), the **Copy** side bar button, and **leaving the iPhone window** (`NSWindow.didResignKeyNotification`): the text goes to `NSPasteboard` only if it changed since the last look. The first look happens when the stream starts, so an old phone clipboard never replaces what was copied on the Mac; a failed look records nothing (a failed first look once made old phone text look new and replaced the Mac clipboard; fixed). Simulator: `simctl pbpaste`. Tested on the iPhone: copy by long-press then leaving the window put the text on the Mac.
- **Mac → iPhone copy, automatic.** When the iPhone window becomes the front window (`NSWindow.didBecomeKeyNotification`), new text on the Mac clipboard (`NSPasteboard.changeCount` differs from the last look, taken when the stream starts) goes onto the iPhone clipboard with `/wda/setPasteboard`, WDA's app in front for about a second. Each direction records what the other sent (`lastPhoneClipboard`, `lastMacChangeCount`) so nothing bounces back. Text only. Simulator: `simctl pbcopy`. Tested by the user: copy on the Mac, back to the window, long-press → Paste on the iPhone.
- **Licence.** MIT for PhoneDeck (`LICENSE`); scrcpy's Apache 2.0 licence sits next to its server in `vendor/scrcpy/LICENSE`. The repo is public.

---

## Risks to know up front

| Risk | Mitigation |
|---|---|
| scrcpy protocol changes per version | Pin one server version; only upgrade on purpose. |
| Free-account WDA expires every 7 days | One-click re-sign button (Phase 4.7). |
| iOS updates break go-ios / WDA (iOS 17 already changed the USB tunnel) | Keep go-ios and WDA updated; Wi-Fi to the device IP is a fallback. |
| iOS screen capture over USB depends on private-ish CoreMediaIO behaviour | Phase 5 is optional; the WDA stream still works. |
| WDA taps use points, video is pixels | Always map through `/window/size`. |

## Order of work

Phase 0 → 1 → 2 (Android fully working, the easy win) → 3 → 4 (iPhone working) → 5 → 6.
Rough total: **~2 weeks of evenings** for Phases 0–5.
