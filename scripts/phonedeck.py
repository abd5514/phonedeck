"""Drive phones, emulators and Simulators through PhoneDeck's local API.

PhoneDeck must be running. It listens on http://127.0.0.1:7777 (this Mac only).
Standard library only; copy this file next to your test scripts.

    from phonedeck import PhoneDeck
    pd = PhoneDeck()
    sim = pd.first(kind="simulator")
    sim.launch("com.apple.Preferences")
    sim.tap_text("General")
    sim.screenshot("general.png")

Coordinates are the device's own: pixels on Android, points on iOS (`device.size()`).
Real phones answer 403 until you tick "Scripts" for them in PhoneDeck's device list.
"""

import json
import time
import urllib.error
import urllib.parse
import urllib.request

BASE = "http://127.0.0.1:7777"


class PhoneDeckError(RuntimeError):
    pass


def _call(method, path, body=None, raw=False, timeout=120):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(BASE + path, data=data, method=method)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            out = r.read()
    except urllib.error.HTTPError as e:
        try:
            msg = json.loads(e.read()).get("error", "")
        except Exception:
            msg = ""
        raise PhoneDeckError(f"{method} {path} -> {e.code}: {msg}") from None
    except urllib.error.URLError as e:
        raise PhoneDeckError(f"PhoneDeck is not running ({e.reason})") from None
    return out if raw else json.loads(out or b"{}")


class Device:
    def __init__(self, info):
        self.info = info
        self.id = info["id"]
        self.name = info["name"]
        self.platform = info["platform"]   # "android" or "ios"
        self.kind = info["kind"]           # "phone", "emulator" or "simulator"
        self._p = "/devices/" + urllib.parse.quote(self.id, safe="")

    def __repr__(self):
        return f"<{self.kind} {self.name} ({self.id})>"

    def size(self):
        """(width, height) in tap coordinates."""
        i = _call("GET", self._p)
        return i["width"], i["height"]

    def tap(self, x, y):
        _call("POST", self._p + "/tap", {"x": x, "y": y})

    def swipe(self, x1, y1, x2, y2, ms=300):
        _call("POST", self._p + "/swipe", {"x1": x1, "y1": y1, "x2": x2, "y2": y2, "ms": ms})

    def type(self, text):
        """Types into the focused field. Android: ASCII only."""
        _call("POST", self._p + "/type", {"text": text})

    def press(self, button):
        """home, back (Android), recents (Android), volumeUp, volumeDown, lock, unlock, enter."""
        _call("POST", self._p + "/press", {"button": button})

    def launch(self, app):
        """Bundle id (iOS) or package name (Android)."""
        key = "bundleId" if self.platform == "ios" else "package"
        _call("POST", self._p + "/app/launch", {key: app})

    def terminate(self, app):
        key = "bundleId" if self.platform == "ios" else "package"
        _call("POST", self._p + "/app/terminate", {key: app})

    def install(self, path):
        _call("POST", self._p + "/install", {"path": path}, timeout=600)

    def screenshot(self, path=None):
        """PNG bytes; also saved to `path` if given."""
        png = _call("GET", self._p + "/screenshot", raw=True)
        if path:
            with open(path, "wb") as f:
                f.write(png)
        return png

    def find(self, text):
        """Elements whose text or label contains `text` (case-insensitive), each with center x, y."""
        return _call("GET", self._p + "/find?text=" + urllib.parse.quote(text))["matches"]

    def wait_for(self, text, timeout=10):
        """Waits until something with `text` is on screen; returns the first match."""
        end = time.time() + timeout
        while True:
            found = self.find(text)
            if found:
                return found[0]
            if time.time() > end:
                raise PhoneDeckError(f'"{text}" did not appear on {self.name} within {timeout}s')
            time.sleep(0.5)

    def tap_text(self, text, timeout=10):
        """Waits for `text`, then taps its center."""
        m = self.wait_for(text, timeout)
        self.tap(m["x"], m["y"])
        return m


class PhoneDeck:
    def devices(self, **match):
        """All devices; filter with e.g. kind="emulator", platform="ios"."""
        out = [Device(d) for d in _call("GET", "/devices")["devices"]]
        return [d for d in out if all(getattr(d, k) == v for k, v in match.items())]

    def device(self, id):
        for d in self.devices():
            if d.id == id:
                return d
        raise PhoneDeckError(f"No device {id}")

    def first(self, **match):
        found = self.devices(**match)
        if not found:
            raise PhoneDeckError(f"No device matching {match}")
        return found[0]
