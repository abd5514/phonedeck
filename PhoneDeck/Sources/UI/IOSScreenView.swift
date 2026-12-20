import AppKit
import SwiftUI

/// The live iPhone screen (MJPEG frames from WebDriverAgent) with mouse input:
///
/// | Mac                         | iPhone                                   |
/// |-----------------------------|------------------------------------------|
/// | click                       | tap                                      |
/// | click and hold (½ s)        | long press                               |
/// | drag                        | swipe / scroll (sent when you let go)    |
/// | scroll wheel / trackpad     | scroll (a short swipe after you stop)    |
/// | typing, ⌫, Return, Tab      | typed into the focused field             |
/// | ⌘V                          | paste the Mac clipboard                  |
/// | ⌘C / ⌘X                     | copy / cut on the iPhone (reaches the Mac by Universal Clipboard) |
/// | ⌘A ⌘Z ⇧⌘Z ⌘B …              | the iPhone's own keyboard shortcuts      |
/// | ⌘H / ⌘S                     | Home / app switcher                      |
/// | ⌘N / ⇧⌘N                    | Notification Center / Control Center     |
/// | ⌘P                          | lock / wake                              |
/// | ⌘↑ / ⌘↓                     | volume up / down                         |
///
/// Arrow keys can't be sent to an iPhone this way (iOS ignores them from WebDriverAgent).
///
/// WDA can't follow the mouse live, so a drag is replayed as one gesture on release,
/// with its real path and speed.
struct IOSScreenView: NSViewRepresentable {
    let session: IOSSession

    func makeNSView(context: Context) -> IOSInputView { IOSInputView(session: session) }
    func updateNSView(_ view: IOSInputView, context: Context) {}
}

final class IOSInputView: NSView {
    private weak var session: IOSSession?
    private let screenLayer: CALayer

    /// The current drag: points in iPhone points, with timestamps.
    private var path: [(point: CGPoint, time: TimeInterval)] = []

    init(session: IOSSession) {
        self.session = session
        self.screenLayer = session.screenLayer
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(screenLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screenLayer.frame = bounds
        CATransaction.commit()
    }

    // MARK: Coordinates

    /// Where the screen image is drawn (aspect fit, centred).
    private var screenRect: CGRect {
        guard let size = session?.screenSize, size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    /// Event location in iPhone points (clamped to the screen), or nil if it starts outside.
    private func devicePoint(_ event: NSEvent, clamp: Bool) -> CGPoint? {
        guard let size = session?.screenSize, size.width > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let r = screenRect
        var n = CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height)
        if clamp {
            n = CGPoint(x: min(max(n.x, 0), 1), y: min(max(n.y, 0), 1))
        } else if !(0...1).contains(n.x) || !(0...1).contains(n.y) {
            return nil
        }
        return CGPoint(x: (n.x * size.width).rounded(), y: (n.y * size.height).rounded())
    }

    // MARK: Keyboard

    /// Takes every key pressed while this iPhone window is the front window, before the
    /// Mac menu bar sees it (so ⌘H doesn't hide PhoneDeck) and wherever keyboard focus is
    /// (clicking the toolbar or window could otherwise move focus off the screen).
    private var keyMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard window != nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            if event.modifierFlags.contains(.command) {
                return self.handleCommand(event) ? nil : event
            }
            self.handleKey(event)
            return nil
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.window === window, event.modifierFlags.contains(.command),
              handleCommand(event) else { return super.performKeyEquivalent(with: event) }
        return true
    }

    /// Handles a ⌘ key for the iPhone; false leaves it to the Mac.
    private func handleCommand(_ event: NSEvent) -> Bool {
        guard let session else { return false }
        let shift = event.modifierFlags.contains(.shift)
        let key = event.shortcutKey

        switch event.keyCode {
        case 126: session.volume(up: true); return true      // ⌘↑
        case 125: session.volume(up: false); return true     // ⌘↓
        default: break
        }
        switch key {
        case "w", "q", "m", ",", "`":                       // stay with the Mac
            return false
        case "v": session.pasteMacClipboard()
        case "c": session.copy(cut: false)
        case "x": session.copy(cut: true)
        case "h": session.home()
        case "s": session.appSwitcher()
        case "p": session.toggleLock()
        case "n": session.pullDown(controlCenter: shift)
        case "r" where shift: session.toggleRecording()      // ⇧⌘R record
        default:
            // Other ⌘ shortcuts go to the iPhone as-is (⌘A select all, ⌘Z undo, ⌘B bold…).
            guard key.count == 1, let c = key.unicodeScalars.first,
                  CharacterSet.alphanumerics.contains(c) else { return false }
            var mods: KeyModifiers = .command
            if shift { mods.insert(.shift) }
            if event.modifierFlags.contains(.option) { mods.insert(.option) }
            session.shortcut(key, mods)
        }
        return true
    }

    private var warnedAboutArrows = false

    override func keyDown(with event: NSEvent) { handleKey(event) }

    private func handleKey(_ event: NSEvent) {
        guard let session else { return }
        if event.modifierFlags.contains(.control) { return }   // no Ctrl shortcuts on iPhone
        switch event.keyCode {
        case 51: session.type("\u{8}")                         // Delete
        case 36, 76: session.type("\n")                        // Return, Enter
        case 48: session.type("\t")                            // Tab
        case 123, 124, 125, 126:                                // arrows
            if !warnedAboutArrows {
                warnedAboutArrows = true
                session.show("Arrow keys don't work on iPhone. Click where the cursor should go.", seconds: 4)
            }
        case 53, 117, 115, 119, 116, 121: break                 // Esc, ⌦, Home, End, PgUp, PgDn
        default:
            guard let text = event.characters, !text.isEmpty,
                  !text.unicodeScalars.contains(where: { $0.value < 32 || (0xF700...0xF8FF).contains($0.value) })
            else { return }
            session.type(text)
        }
    }

    // MARK: Scroll → swipe

    private var scrollTotal = CGVector.zero
    private var scrollStart: CGPoint?
    private var scrollFlush: DispatchWorkItem?

    override func scrollWheel(with event: NSEvent) {
        guard let size = session?.screenSize, size.width > 0 else { return }
        if event.momentumPhase != [] { return }   // ignore trackpad momentum; iOS adds its own
        if scrollStart == nil { scrollStart = devicePoint(event, clamp: true) }
        // View pixels → iPhone points; mouse wheels report lines, so make each one ~40 pt.
        let perPixel = size.height / max(screenRect.height, 1)
        let k = event.hasPreciseScrollingDeltas ? perPixel : 40
        scrollTotal.dx += event.scrollingDeltaX * k
        scrollTotal.dy += event.scrollingDeltaY * k

        scrollFlush?.cancel()
        let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        let work = DispatchWorkItem { [weak self] in self?.sendScroll() }
        scrollFlush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (ended ? 0 : 0.15), execute: work)
    }

    private func sendScroll() {
        defer { scrollTotal = .zero; scrollStart = nil }
        guard let session, let start = scrollStart else { return }
        session.scroll(at: start, by: scrollTotal)
    }

    // MARK: Mouse → touch

    /// How far `p` lies from the straight line a→b, in points.
    private static func bend(_ a: CGPoint, _ p: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 1)
        return abs(dy * (p.x - a.x) - dx * (p.y - a.y)) / len
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        showClickRing(at: event)
        trail.begin(in: self, at: event)
        flickSent = false
        askedApp = false
        guard let p = devicePoint(event, clamp: false) else { path = []; return }
        path = [(p, event.timestamp)]
    }

    private let trail = DragTrail()
    /// A quick sideways drag was already sent as a flick; releasing the mouse sends nothing.
    private var flickSent = false
    private var askedApp = false

    override func mouseDragged(with event: NSEvent) {
        trail.extend(in: self, to: event)
        guard !flickSent, !path.isEmpty, let p = devicePoint(event, clamp: true), let last = path.last else { return }
        // A quick, clearly sideways drag (30 pt within 0.3 s) is sent at once instead of
        // when you let go. Slower or other drags are replayed exactly on release.
        let start = path[0], dx = p.x - start.point.x, dy = p.y - start.point.y
        // Not on mouse-down: WDA answers one request at a time, so a plain tap would wait.
        if !askedApp, hypot(dx, dy) >= 8 { askedApp = true; session?.dragBegan() }
        let h = session?.screenSize.height ?? 0
        if abs(dx) >= 30, abs(dx) > 2 * abs(dy), event.timestamp - start.time <= 0.3,
           start.point.y > 50, start.point.y < h - 50 {
            flickSent = true
            path = []
            session?.flick(from: start.point, toLeft: dx < 0)
            return
        }
        // Keep a point every ~3 pt of movement; enough to replay the shape and speed.
        if hypot(p.x - last.point.x, p.y - last.point.y) >= 3 { path.append((p, event.timestamp)) }
    }

    override func mouseUp(with event: NSEvent) {
        trail.end()
        if flickSent { flickSent = false; return }
        guard let session, let start = path.first,
              let end = devicePoint(event, clamp: true) else { path = []; return }
        path.append((end, event.timestamp))
        defer { path = [] }

        let moved = path.map { hypot($0.point.x - start.point.x, $0.point.y - start.point.y) }.max() ?? 0
        let heldMs = Int((event.timestamp - start.time) * 1000)

        if moved < 8 {
            if heldMs >= 500 { session.longPress(at: start.point, ms: heldMs) }
            else { session.tap(at: start.point) }
            return
        }
        // Swipe: start, end, and at most 2 bends between. WDA slows down a lot with each
        // extra point (a 12-point swipe took 3-5 s on the home screen, a straight one 1.3 s).
        var picked = [path[0]]
        let mids = path.count > 2 ? [path.count / 3, 2 * path.count / 3] : []
        for i in mids where Self.bend(path[0].point, path[i].point, end) > 20 { picked.append(path[i]) }
        picked.append((end, event.timestamp))
        var durations = zip(picked, picked.dropFirst()).map { a, b in
            max(10, Int((b.time - a.time) * 1000))
        }
        // iOS reads a gesture much faster than ~150 ms as a tap: stretch it. A slow drag
        // is shortened to 300 ms so it starts and ends sooner (holds use long press).
        let total = durations.reduce(0, +)
        let target = min(max(total, 150), 300)
        if target != total {
            let factor = Double(target) / Double(max(total, 1))
            durations = durations.map { max(10, Int(Double($0) * factor)) }
        }
        session.swipe(picked.map(\.point), durations: durations)
    }
}
