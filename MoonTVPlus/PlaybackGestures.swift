import SwiftUI

struct PlaybackGestures: UIViewRepresentable {
    var pinch: (Bool) -> Void
    var tap: () -> Void
    var doubleTap: (CGFloat) -> Void
    var hold: (Bool) -> Void
    var drag: (Action, CGFloat, UIGestureRecognizer.State) -> Void
    enum Action { case seek, brightness, volume }

    static func classify(_ delta: CGPoint, left: Bool) -> Action? {
        let x = abs(delta.x), y = abs(delta.y)
        guard hypot(x, y) >= 12 else { return nil }
        if x > y * 1.2 { return .seek }
        if y > x * 1.5 { return left ? .brightness : .volume }
        return nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let c = context.coordinator
        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.single))
        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        let press = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.press(_:)))
        press.minimumPressDuration = 0.42
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.zoom(_:)))
        for gesture in [single, double, pan, press, pinch] as [UIGestureRecognizer] { view.addGestureRecognizer(gesture) }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor
    final class Coordinator: NSObject {
        var parent: PlaybackGestures
        var action: Action?
        init(_ parent: PlaybackGestures) { self.parent = parent }

        @objc func zoom(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .ended && abs(gesture.scale - 1) > 0.08 { parent.pinch(gesture.scale > 1) }
        }
        @objc func single() { parent.tap() }
        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let view = g.view else { return }
            parent.doubleTap(g.location(in: view).x / max(view.bounds.width, 1))
        }
        @objc func press(_ g: UILongPressGestureRecognizer) {
            if g.state == .began {
                parent.hold(true)
            } else if g.state != .changed { parent.hold(false) }
        }
        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let view = g.view else { return }
            let delta = g.translation(in: view)
            if g.state == .began { action = nil }
            if action == nil, g.state == .began || g.state == .changed || g.state == .ended {
                let left = g.location(in: view).x - delta.x < view.bounds.midX
                action = PlaybackGestures.classify(delta, left: left)
                if let action { parent.drag(action, 0, .began) }
            }
            guard let action else { return }
            let amount = action == .seek ? delta.x / max(1, view.bounds.width) : -delta.y / max(1, view.bounds.height)
            parent.drag(action, amount, g.state == .began ? .changed : g.state)
            if g.state != .began && g.state != .changed { self.action = nil }
        }
    }
}
