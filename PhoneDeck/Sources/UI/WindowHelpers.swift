import AppKit
import ObjectiveC
import SwiftUI

/// Gives SwiftUI access to the hosting NSWindow.
struct WindowAccessor: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { window = view.window }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if window == nil { DispatchQueue.main.async { window = view.window } }
    }
}

private var phoneShapeKey: UInt8 = 0

/// Remembers a window's phone shape and snaps back to it after the user resizes.
private final class PhoneShape: NSObject {
    var size: CGSize
    /// Width of the button bar beside the phone (not part of the phone's shape).
    var side: CGFloat
    var observer: NSObjectProtocol?
    init(size: CGSize, side: CGFloat) { self.size = size; self.side = side }
    deinit { observer.map(NotificationCenter.default.removeObserver) }
}

extension NSWindow {
    /// Height of the title bar + toolbar that sits over the content area.
    private var chromeHeight: CGFloat { frame.height - contentLayoutRect.height }

    /// Keeps the area under the toolbar in the phone's shape. Called when the shape
    /// changes (first frame, rotation); also snaps back after every manual resize,
    /// keeping the height the user chose.
    /// `keepHeight`: keep the window's height and fix the width (used when the side bar
    /// changes width), instead of keeping the longest side.
    func fitContent(to size: CGSize, side: CGFloat = 0, keepHeight: Bool = false) {
        guard size.width > 0, size.height > 0 else { return }
        if let shape = objc_getAssociatedObject(self, &phoneShapeKey) as? PhoneShape {
            shape.size = size
            shape.side = side
        } else {
            let shape = PhoneShape(size: size, side: side)
            shape.observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didEndLiveResizeNotification, object: self, queue: .main
            ) { [weak self, weak shape] _ in
                guard let self, let shape else { return }
                MainActor.assumeIsolated { self.applyShape(shape.size, side: shape.side, keepHeight: true) }
            }
            objc_setAssociatedObject(self, &phoneShapeKey, shape, .OBJC_ASSOCIATION_RETAIN)
        }
        applyShape(size, side: side, keepHeight: keepHeight)
    }

    private func applyShape(_ size: CGSize, side: CGFloat, keepHeight: Bool) {
        let content = contentLayoutRect.size
        let current = CGSize(width: max(content.width - side, 1), height: content.height)   // the phone's part
        var target: CGSize
        if keepHeight {
            target = CGSize(width: (current.height * size.width / size.height).rounded(), height: current.height)
        } else {
            // Keep the longest side (so rotating swaps the window's shape).
            let scale = max(current.width, current.height) / max(size.width, size.height)
            target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        }
        guard abs(target.width - current.width) > 2 || abs(target.height - current.height) > 2 else { return }
        let phoneWidth = target.width
        target.width += side
        var newFrame = CGRect(x: 0, y: 0, width: target.width, height: target.height + chromeHeight)
        newFrame.origin = CGPoint(x: frame.midX - newFrame.width / 2,
                                  y: frame.maxY - newFrame.height)   // keep the title bar in place
        if let visible = screen?.visibleFrame {
            if newFrame.height > visible.height {   // too tall for the screen: shrink to fit
                let s = (visible.height - chromeHeight) / target.height
                newFrame.size = CGSize(width: (phoneWidth * s).rounded() + side, height: visible.height)
                newFrame.origin.y = visible.minY
            }
            newFrame.origin.x = min(max(newFrame.origin.x, visible.minX), visible.maxX - newFrame.width)
            newFrame.origin.y = max(newFrame.origin.y, visible.minY)
        }
        setFrame(newFrame, display: true, animate: !keepHeight)
    }
}

// MARK: Per-phone window memory

private var placementKey: UInt8 = 0

/// Saves a window's frame under a key whenever it moves or is resized.
private final class Placement: NSObject {
    var observers: [NSObjectProtocol] = []
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}

extension NSWindow {
    private static func frameKey(_ id: String) -> String { "window.\(id).frame" }
    static func pinnedKey(_ id: String) -> String { "window.\(id).pinned" }

    /// Puts the window back where this phone's window was last time (if that spot is
    /// still on a screen), applies its "always on top" setting, and keeps saving its frame.
    /// Safe to call more than once; only the first call does anything.
    func rememberPlacement(id: String) {
        guard objc_getAssociatedObject(self, &placementKey) == nil else { return }
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: Self.frameKey(id)) {
            let rect = NSRectFromString(saved)
            if rect.width > 100, rect.height > 100,
               NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }) {
                setFrame(rect, display: true)
            }
        }
        setPinned(defaults.bool(forKey: Self.pinnedKey(id)))

        let placement = Placement()
        let save: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                UserDefaults.standard.set(NSStringFromRect(self.frame), forKey: Self.frameKey(id))
            }
        }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            placement.observers.append(NotificationCenter.default.addObserver(
                forName: name, object: self, queue: .main, using: save))
        }
        objc_setAssociatedObject(self, &placementKey, placement, .OBJC_ASSOCIATION_RETAIN)
    }

    /// "Always on top": floats above other apps' windows (and stays on every Space).
    func setPinned(_ pinned: Bool) {
        level = pinned ? .floating : .normal
        if pinned { collectionBehavior.insert(.canJoinAllSpaces) }
        else { collectionBehavior.remove(.canJoinAllSpaces) }
    }
}

/// Side-bar toggle for "always on top", remembered per phone.
struct PinRailButton: View {
    let id: String
    let window: NSWindow?
    @AppStorage private var pinned: Bool

    init(id: String, window: NSWindow?) {
        self.id = id
        self.window = window
        _pinned = AppStorage(wrappedValue: false, NSWindow.pinnedKey(id))
    }

    var body: some View {
        RailButton(title: pinned ? "Always on top: on (click to turn off)" : "Keep this window above other windows",
                   label: "On top", symbol: pinned ? "pin.fill" : "pin", isOn: pinned) {
            pinned.toggle()
            window?.setPinned(pinned)
        }
    }
}
