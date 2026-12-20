import AppKit

extension NSView {
    /// A ring where you clicked, shown at once, so you can see the click landed
    /// before the phone's answer arrives.
    func showClickRing(at event: NSEvent) {
        guard let layer else { return }
        let ring = CAShapeLayer()
        let r: CGFloat = 14
        ring.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
        ring.position = convert(event.locationInWindow, from: nil)
        ring.fillColor = NSColor.white.withAlphaComponent(0.25).cgColor
        ring.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        ring.lineWidth = 2
        ring.zPosition = 100
        layer.addSublayer(ring)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 0
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.6; grow.toValue = 1.4
        let group = CAAnimationGroup()
        group.animations = [fade, grow]
        group.duration = 0.6
        ring.opacity = 0
        ring.add(group, forKey: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { ring.removeFromSuperlayer() }
    }
}

/// A line that follows the mouse while you drag, so a swipe shows at once
/// (the iPhone only gets it when you let go).
@MainActor
final class DragTrail {
    private let line = CAShapeLayer()
    private var path = CGMutablePath()

    init() {
        line.strokeColor = NSColor.white.withAlphaComponent(0.8).cgColor
        line.fillColor = nil
        line.lineWidth = 6
        line.lineCap = .round
        line.lineJoin = .round
        line.zPosition = 100
    }

    func begin(in view: NSView, at event: NSEvent) {
        path = CGMutablePath()
        path.move(to: view.convert(event.locationInWindow, from: nil))
        line.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.opacity = 1
        line.path = path
        CATransaction.commit()
        if line.superlayer !== view.layer { view.layer?.addSublayer(line) }
    }

    func extend(in view: NSView, to event: NSEvent) {
        path.addLine(to: view.convert(event.locationInWindow, from: nil))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.path = path
        CATransaction.commit()
    }

    /// Fades the trail out.
    func end() {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 0; fade.duration = 0.4
        line.opacity = 0
        line.add(fade, forKey: nil)
    }
}
