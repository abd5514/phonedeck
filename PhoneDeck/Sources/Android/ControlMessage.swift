import Foundation

/// Builds scrcpy v5.1 control messages (client → device), big-endian.
/// Layouts follow scrcpy `app/src/control_msg.c` (`sc_control_msg_serialize`) at tag v5.1.
enum ControlMessage {
    // Message types (enum sc_control_msg_type).
    private static let injectKeycode: UInt8 = 0
    private static let injectText: UInt8 = 1
    private static let injectTouch: UInt8 = 2
    private static let injectScroll: UInt8 = 3
    private static let backOrScreenOn: UInt8 = 4
    private static let expandNotificationPanel: UInt8 = 5
    private static let collapsePanels: UInt8 = 7
    private static let getClipboard: UInt8 = 8
    private static let setClipboard: UInt8 = 9
    private static let rotateDevice: UInt8 = 11
    private static let resetVideoType: UInt8 = 17

    /// Pointer ids (SC_POINTER_ID_*): a finger, and a second finger for pinch.
    static let fingerPointer: UInt64 = UInt64(bitPattern: -2)
    static let virtualFingerPointer: UInt64 = UInt64(bitPattern: -3)

    /// Android MotionEvent actions.
    enum TouchAction: UInt8 { case down = 0, up = 1, move = 2 }
    /// Android KeyEvent actions.
    enum KeyAction: UInt8 { case down = 0, up = 1 }
    /// sc_copy_key
    enum CopyKey: UInt8 { case none = 0, copy = 1, cut = 2 }

    /// Longest text for inject-text (SC_CONTROL_MSG_INJECT_TEXT_MAX_LENGTH).
    static let injectTextMaxBytes = 300

    /// A point in device-video pixels plus the video size it refers to.
    /// The server drops events whose size differs from the current video size.
    struct Position {
        var x: Int32, y: Int32
        var width: UInt16, height: UInt16
    }

    static func touch(_ action: TouchAction, pointer: UInt64 = fingerPointer,
                      at p: Position, pressure: Float) -> Data {
        var d = Data([injectTouch, action.rawValue])
        d.appendBE(pointer)
        d.append(p)
        d.appendBE(u16FixedPoint(pressure))
        d.appendBE(UInt32(0))   // action button
        d.appendBE(UInt32(0))   // buttons (none: it is a finger, not a mouse)
        return d                // 32 bytes
    }

    /// Scroll amounts are in "wheel notches", range -16…16. Positive v = up, positive h = right.
    static func scroll(at p: Position, horizontal h: Float, vertical v: Float) -> Data {
        var d = Data([injectScroll])
        d.append(p)
        d.appendBE(UInt16(bitPattern: i16FixedPoint(h / 16)))
        d.appendBE(UInt16(bitPattern: i16FixedPoint(v / 16)))
        d.appendBE(UInt32(0))   // buttons
        return d                // 21 bytes
    }

    static func key(_ action: KeyAction, keycode: Int32, metaState: Int32 = 0, repeatCount: Int32 = 0) -> Data {
        var d = Data([injectKeycode, action.rawValue])
        d.appendBE(UInt32(bitPattern: keycode))
        d.appendBE(UInt32(bitPattern: repeatCount))
        d.appendBE(UInt32(bitPattern: metaState))
        return d                // 14 bytes
    }

    /// Types plain text. Only reliable for ASCII; use `setClipboard(…, paste: true)` for other scripts.
    static func text(_ s: String) -> Data {
        var d = Data([injectText])
        d.appendString(s, maxBytes: injectTextMaxBytes)
        return d
    }

    /// Right-click behaviour: BACK, or wakes the screen if it is off.
    static func backOrScreenOn(_ action: KeyAction) -> Data { Data([backOrScreenOn, action.rawValue]) }

    static func expandNotifications() -> Data { Data([expandNotificationPanel]) }
    static func collapse() -> Data { Data([collapsePanels]) }
    static func rotate() -> Data { Data([rotateDevice]) }

    /// Asks the device for its clipboard (after pressing Copy/Cut there if `key` says so).
    /// Restarts the video encoder, so the next frame is a keyframe (used to start a recording).
    static func resetVideo() -> Data { Data([resetVideoType]) }

    static func requestClipboard(_ key: CopyKey) -> Data { Data([getClipboard, key.rawValue]) }

    /// Sets the device clipboard; with `paste` the device also pastes it into the focused field.
    static func setClipboard(_ text: String, paste: Bool, sequence: UInt64 = 0) -> Data {
        var d = Data([setClipboard])
        d.appendBE(sequence)
        d.append(paste ? 1 : 0)
        d.appendString(text, maxBytes: (1 << 18) - 14)
        return d
    }

    // MARK: Fixed point (sc_float_to_u16fp / sc_float_to_i16fp)

    static func u16FixedPoint(_ f: Float) -> UInt16 {
        let c = min(max(f, 0), 1)
        return c >= 1 ? 0xFFFF : UInt16(c * 65536)
    }

    static func i16FixedPoint(_ f: Float) -> Int16 {
        let c = min(max(f, -1), 1)
        let v = Int32(c * 32768)
        return Int16(min(max(v, -0x8000), 0x7FFF))
    }
}

/// Android key codes used by the window (android.view.KeyEvent).
enum AndroidKey {
    static let home: Int32 = 3, back: Int32 = 4
    static let dpadUp: Int32 = 19, dpadDown: Int32 = 20, dpadLeft: Int32 = 21, dpadRight: Int32 = 22
    static let volumeUp: Int32 = 24, volumeDown: Int32 = 25, power: Int32 = 26
    static let a: Int32 = 29, zero: Int32 = 7
    static let tab: Int32 = 61, space: Int32 = 62, enter: Int32 = 66, del: Int32 = 67
    static let pageUp: Int32 = 92, pageDown: Int32 = 93
    static let escape: Int32 = 111, forwardDel: Int32 = 112
    static let moveHome: Int32 = 122, moveEnd: Int32 = 123
    static let appSwitch: Int32 = 187

    // Meta state flags (KeyEvent.META_*_ON | META_*_LEFT_ON, as a real left modifier key sets them).
    static let metaShift: Int32 = 0x1 | 0x40, metaAlt: Int32 = 0x2 | 0x10, metaCtrl: Int32 = 0x1000 | 0x2000
}

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ v: T) {
        var be = v.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    fileprivate mutating func append(_ p: ControlMessage.Position) {
        appendBE(UInt32(bitPattern: p.x))
        appendBE(UInt32(bitPattern: p.y))
        appendBE(p.width)
        appendBE(p.height)
    }

    /// u32 length + UTF-8 bytes, cut at a character boundary to fit `maxBytes`.
    fileprivate mutating func appendString(_ s: String, maxBytes: Int) {
        var utf8 = Array(s.utf8)
        if utf8.count > maxBytes {
            var end = maxBytes
            while end > 0, utf8[end] & 0xC0 == 0x80 { end -= 1 }   // don't split a character
            utf8 = Array(utf8[..<end])
        }
        appendBE(UInt32(utf8.count))
        append(contentsOf: utf8)
    }
}
