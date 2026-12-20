import AppKit
import SwiftUI

/// The live Android screen. Draws the video and turns Mac input into phone input:
///
/// | Mac                        | Phone                                  |
/// |----------------------------|----------------------------------------|
/// | click / drag               | tap / swipe (one finger)               |
/// | ⌥ + drag                   | pinch / rotate (two fingers)           |
/// | right-click                | Back                                   |
/// | middle-click               | Home                                   |
/// | scroll wheel / trackpad    | scroll                                 |
/// | typing                     | text into the focused field            |
/// | ⌘V / ⌘C / ⌘X               | paste Mac clipboard / copy / cut       |
/// | ⌘H ⌘B ⌘S                   | Home, Back, recent apps                |
/// | ⌘↑ ⌘↓ ⌘P                   | volume up/down, power                  |
/// | ⌘N / ⇧⌘N                   | open / close notifications             |
/// | ⌘R                         | rotate                                 |
/// | ⌘A ⌘Z ⇧⌘Z ⌘F … (any other) | Ctrl+key: select all, undo, redo, find |
/// | ⌘← ⌘→ (+⇧ selects)         | start / end of line                    |
/// | ⌥← ⌥→ (+⇧ selects)         | previous / next word                   |
/// | ⌥⌫ / ⌘⌫                    | delete word / delete to line start     |
/// | ⌘W ⌘Q ⌘M                   | stay with the Mac window               |
struct AndroidScreenView: NSViewRepresentable {
    let session: ScrcpySession

    func makeNSView(context: Context) -> ScreenInputView {
        ScreenInputView(session: session)
    }

    func updateNSView(_ view: ScreenInputView, context: Context) {}
}

final class ScreenInputView: NSView {
    private weak var session: ScrcpySession?
    private let videoLayer: CALayer
    private var pinching = false

    init(session: ScrcpySession) {
        self.session = session
        self.videoLayer = session.displayLayer
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(videoLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }          // y grows downwards, like the phone
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        window?.acceptsMouseMovedEvents = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        CATransaction.commit()
    }

    // MARK: Coordinates

    /// Where the video is drawn inside the view (aspect fit, centred).
    private var videoRect: CGRect {
        guard let size = session?.videoSize, size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    /// Event location as 0…1 inside the video, or nil if outside it.
    private func normalized(_ event: NSEvent, clamp: Bool = false) -> CGPoint? {
        let p = convert(event.locationInWindow, from: nil)
        let r = videoRect
        guard r.width > 0, r.height > 0 else { return nil }
        let n = CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height)
        if clamp { return CGPoint(x: min(max(n.x, 0), 1), y: min(max(n.y, 0), 1)) }
        return (0...1).contains(n.x) && (0...1).contains(n.y) ? n : nil
    }

    // MARK: Mouse → touch

    private var touching = false

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        showClickRing(at: event)
        guard let session, let n = normalized(event), let pos = session.position(normalized: n) else { return }
        touching = true
        pinching = event.modifierFlags.contains(.option)
        session.send(ControlMessage.touch(.down, at: pos, pressure: 1))
        if pinching, let mirror = session.position(normalized: mirrored(n)) {
            session.send(ControlMessage.touch(.down, pointer: ControlMessage.virtualFingerPointer, at: mirror, pressure: 1))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard touching, let session, let n = normalized(event, clamp: true),
              let pos = session.position(normalized: n) else { return }
        session.send(ControlMessage.touch(.move, at: pos, pressure: 1))
        if pinching, let mirror = session.position(normalized: mirrored(n)) {
            session.send(ControlMessage.touch(.move, pointer: ControlMessage.virtualFingerPointer, at: mirror, pressure: 1))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard touching, let session, let n = normalized(event, clamp: true),
              let pos = session.position(normalized: n) else { return }
        touching = false
        if pinching, let mirror = session.position(normalized: mirrored(n)) {
            session.send(ControlMessage.touch(.up, pointer: ControlMessage.virtualFingerPointer, at: mirror, pressure: 0))
        }
        pinching = false
        session.send(ControlMessage.touch(.up, at: pos, pressure: 0))
    }

    /// The second pinch finger sits opposite the first, around the screen centre.
    private func mirrored(_ n: CGPoint) -> CGPoint { CGPoint(x: 1 - n.x, y: 1 - n.y) }

    override func rightMouseDown(with event: NSEvent) { session?.pressBack() }

    override func otherMouseDown(with event: NSEvent) { session?.pressKey(AndroidKey.home) }

    override func scrollWheel(with event: NSEvent) {
        guard let session, let n = normalized(event), let pos = session.position(normalized: n) else { return }
        // Trackpads report pixels; wheels report notches. Bring both to "notches".
        let divisor: CGFloat = event.hasPreciseScrollingDeltas ? 12 : 1
        let v = Float(event.scrollingDeltaY / divisor)
        let h = Float(-event.scrollingDeltaX / divisor)
        guard v != 0 || h != 0 else { return }
        session.send(ControlMessage.scroll(at: pos, horizontal: h, vertical: v))
    }


    // MARK: Keyboard

    /// ⌘ shortcuts PhoneDeck keeps for itself (phone buttons and clipboard).
    /// Window shortcuts (⌘W, ⌘Q, ⌘M, ⌘,) go to the Mac. Any other ⌘+key is sent to
    /// the phone as Ctrl+key, so Mac habits work in phone apps: ⌘A select all,
    /// ⌘Z undo, ⇧⌘Z redo, ⌘F find, ⌘T new tab, ⌘L address bar …
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let session,
              event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        let shift = event.modifierFlags.contains(.shift)
        let shiftMeta = shift ? AndroidKey.metaShift : 0
        let key = event.shortcutKey

        switch (key, event.keyCode) {
        // Clipboard
        case ("v", _): session.pasteMacClipboard()
        case ("c", _): session.send(ControlMessage.requestClipboard(.copy))
        case ("x", _): session.send(ControlMessage.requestClipboard(.cut))
        // Phone buttons
        case ("h", _): session.pressKey(AndroidKey.home)
        case ("b", _): session.pressBack()
        case ("s", _): session.pressKey(AndroidKey.appSwitch)
        case ("p", _): session.pressPower()
        case ("r", _) where shift: session.toggleRecording()                 // ⇧⌘R record
        case ("r", _): session.send(ControlMessage.rotate())
        case ("n", _): session.send(shift ? ControlMessage.collapse() : ControlMessage.expandNotifications())
        case (_, 126): session.pressKey(AndroidKey.volumeUp)     // ⌘↑
        case (_, 125): session.pressKey(AndroidKey.volumeDown)   // ⌘↓
        // Text navigation like on the Mac
        case (_, 123): session.pressKey(AndroidKey.moveHome, metaState: shiftMeta)   // ⌘← line start (⇧ selects)
        case (_, 124): session.pressKey(AndroidKey.moveEnd, metaState: shiftMeta)    // ⌘→ line end (⇧ selects)
        case (_, 51):                                                                // ⌘⌫ delete to line start
            session.pressKey(AndroidKey.moveHome, metaState: AndroidKey.metaShift)
            session.pressKey(AndroidKey.del)
        // Keep for the Mac: close / quit / minimise / settings / switch window
        case ("w", _), ("q", _), ("m", _), (",", _), ("`", _):
            return super.performKeyEquivalent(with: event)
        default:
            // Everything else: ⌘+letter/digit → Ctrl+letter/digit on the phone.
            guard let keycode = Self.letterOrDigitKeycode(key) else {
                return super.performKeyEquivalent(with: event)
            }
            session.pressKey(keycode, metaState: AndroidKey.metaCtrl | shiftMeta)
        }
        return true
    }

    /// Mac virtual key codes → Android key codes for keys that are not plain text.
    private static let specialKeys: [UInt16: Int32] = [
        36: AndroidKey.enter, 76: AndroidKey.enter, 51: AndroidKey.del, 117: AndroidKey.forwardDel,
        53: AndroidKey.escape, 48: AndroidKey.tab,
        123: AndroidKey.dpadLeft, 124: AndroidKey.dpadRight, 125: AndroidKey.dpadDown, 126: AndroidKey.dpadUp,
        115: AndroidKey.moveHome, 119: AndroidKey.moveEnd, 116: AndroidKey.pageUp, 121: AndroidKey.pageDown,
    ]

    /// Keys where ⌥ means "by word" on the Mac: ⌥←/⌥→ jump a word, ⌥⌫/⌥⌦ delete a word.
    /// Android does the same with Ctrl.
    private static let wordKeys: Set<UInt16> = [123, 124, 51, 117]

    override func keyDown(with event: NSEvent) {
        guard let session else { return }
        let flags = event.modifierFlags
        var meta: Int32 = 0
        if flags.contains(.shift) { meta |= AndroidKey.metaShift }

        if let keycode = Self.specialKeys[event.keyCode] {
            if flags.contains(.option) {
                meta |= Self.wordKeys.contains(event.keyCode) ? AndroidKey.metaCtrl : AndroidKey.metaAlt
            }
            if flags.contains(.control) { meta |= AndroidKey.metaCtrl }
            session.send(ControlMessage.key(.down, keycode: keycode, metaState: meta,
                                            repeatCount: event.isARepeat ? 1 : 0))
            session.send(ControlMessage.key(.up, keycode: keycode, metaState: meta))
            return
        }
        // Ctrl+letter / Ctrl+digit → Ctrl+key on the phone too.
        if flags.contains(.control) {
            if let keycode = Self.letterOrDigitKeycode(event.shortcutKey) {
                session.pressKey(keycode, metaState: meta | AndroidKey.metaCtrl)
            }
            return
        }
        // Everything else is text (letters, digits, symbols, space, ⌥-characters, other scripts).
        if let chars = event.characters,
           !chars.unicodeScalars.contains(where: { $0.value < 0x20 || (0xF700...0xF8FF).contains($0.value) }) {
            session.type(chars)
        }
    }

    /// "a"…"z" → KEYCODE_A…Z, "0"…"9" → KEYCODE_0…9.
    private static func letterOrDigitKeycode(_ key: String) -> Int32? {
        guard key.count == 1, let c = key.unicodeScalars.first else { return nil }
        if ("a"..."z").contains(c) { return AndroidKey.a + Int32(c.value - 97) }
        if ("0"..."9").contains(c) { return AndroidKey.zero + Int32(c.value - 48) }
        return nil
    }
}
