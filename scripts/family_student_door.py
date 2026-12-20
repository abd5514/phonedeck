"""Three Family app checks on a real iPhone, from the school project's Maestro flow
schoolbus/tests/t847/app/maestro/family-student/00-student-door.yaml (S-133, S-137).

Unlike the Maestro flow, this never wipes the app (no clearState / clearKeychain), so it
is safe on a phone that is in use, and it never sends anything to muhjati.com: Continue
is pressed only with an empty code, which the app refuses before asking the server.

    python3 scripts/family_student_door.py [device-id] [bundle-id]

Prints PASS / FAIL / NOT RUN per check. Exit 0 all pass, 1 any FAIL, 3 only NOT RUN left.
"""

import os
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(__file__))
from phonedeck import PhoneDeck, PhoneDeckError  # noqa: E402

DEVICE = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("PHONEDECK_DEVICE", "")
if not DEVICE:
    sys.exit("usage: family_student_door.py <device-id> [bundle-id]  (or set PHONEDECK_DEVICE)")
APP = sys.argv[2] if len(sys.argv) > 2 else "com.muhjati.family.dev"
SHOTS = os.path.join(tempfile.gettempdir(), "family-checks")


def shot(d, name):
    os.makedirs(SHOTS, exist_ok=True)
    path = os.path.join(SHOTS, name + ".png")
    d.screenshot(path)
    return path


def visible(d, text):
    return bool(d.find(text))


def main():
    d = PhoneDeck().device(DEVICE)
    results = []

    def record(check, status, why=""):
        results.append(status)
        print(f"{status:7} {check}{'  - ' + why if why else ''}")

    d.terminate(APP)
    d.launch(APP)

    # 1. Welcome screen: the question and the student door (S-133 first step).
    try:
        d.wait_for("Where is my child now?", timeout=20)
        door = d.find("student")
        if not door:
            raise PhoneDeckError("no student button on the welcome screen")
        record("1 welcome screen shows the question and the student door", "PASS", shot(d, "1-welcome"))
    except PhoneDeckError as e:
        if visible(d, "Messages from the school") or visible(d, "Today"):
            record("1 welcome screen", "NOT RUN", "the app is already signed in on this phone (the check never signs out)")
            for n in (2, 3):
                record(f"{n} set-up screen", "NOT RUN", "needs the welcome screen")
            return finish(results, d)
        record("1 welcome screen shows the question and the student door", "FAIL", f"{e}; {shot(d, '1-welcome-fail')}")
        for n in (2, 3):
            record(f"{n} set-up screen", "NOT RUN", "check 1 failed")
        return finish(results, d)

    # 2. The student door opens "Set up this phone" with its help text and field (S-137 set-up).
    try:
        d.tap(door[0]["x"], door[0]["y"])
        d.wait_for("Set up this phone", timeout=30)
        for text in ("Type the set-up code from your parent or the school office.", "Set-up code"):
            d.wait_for(text, timeout=5)
        record("2 student door opens the set-up screen with its help text and code field", "PASS", shot(d, "2-setup"))
    except PhoneDeckError as e:
        record("2 student door opens the set-up screen", "FAIL", f"{e}; {shot(d, '2-setup-fail')}")
        record("3 empty code", "NOT RUN", "check 2 failed")
        return finish(results, d)

    # 3. Continue with no code stays on the set-up screen (nothing is sent).
    try:
        d.tap_text("Continue", timeout=5)
        time.sleep(1.5)
        if not visible(d, "Set up this phone"):
            raise PhoneDeckError("left the set-up screen")
        if visible(d, "Messages from the school"):
            raise PhoneDeckError("reached the signed-in screen without a code")
        record("3 Continue with an empty code stays on the set-up screen", "PASS", shot(d, "3-empty-code"))
    except PhoneDeckError as e:
        record("3 Continue with an empty code stays on the set-up screen", "FAIL", f"{e}; {shot(d, '3-empty-fail')}")
    return finish(results, d)


def finish(results, d):
    try:
        d.terminate(APP)
        d.press("home")
    except PhoneDeckError:
        pass
    if "FAIL" in results:
        return 1
    return 3 if "NOT RUN" in results else 0


if __name__ == "__main__":
    sys.exit(main())
