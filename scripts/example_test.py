"""Example: open Settings, tap a row by its text, check the next screen, go Home.

Runs on every emulator and Simulator PhoneDeck sees (real phones are skipped unless
you pass their id and have ticked "Scripts" for them in PhoneDeck).

    python3 scripts/example_test.py              # all emulators and Simulators
    python3 scripts/example_test.py emulator-5554
"""

import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(__file__))
from phonedeck import PhoneDeck, PhoneDeckError  # noqa: E402

STEPS = {
    # platform: (settings app, row to tap, text expected on the next screen)
    "android": ("com.android.settings", "Network", "Internet"),
    "ios": ("com.apple.Preferences", "General", "About"),
}


def check(device):
    app, row, expected = STEPS[device.platform]
    device.launch(app)
    device.tap_text(row)
    device.wait_for(expected)
    shot = os.path.join(tempfile.gettempdir(), f"phonedeck-{device.id}.png")
    device.screenshot(shot)
    device.terminate(app)
    device.press("home")
    return shot


def main():
    pd = PhoneDeck()
    if len(sys.argv) > 1:
        targets = [pd.device(i) for i in sys.argv[1:]]
    else:
        targets = [d for d in pd.devices() if d.kind in ("emulator", "simulator")]
    if not targets:
        print("No emulator or Simulator running.")
        return 3
    failed = 0
    for d in targets:
        try:
            shot = check(d)
            print(f"PASS {d}  screenshot: {shot}")
        except PhoneDeckError as e:
            failed += 1
            print(f"FAIL {d}: {e}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
