import SwiftUI

struct PlaybackGestures: UIViewRepresentable {
    var tap: () -> Void
    var doubleTap: (CGFloat) -> Void
    var hold: (Int) -> Void
    var drag: (Action, CGFloat, UIGestureRecognizer.State) -> Void
    enum Action { case seek, brightness, volume }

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
        for gesture in [single, double, pan, press] as [UIGestureRecognizer] { view.addGestureRecognizer(gesture) }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor
    final class Coordinator: NSObject {
        var parent: PlaybackGestures
        var action: Action = .seek
        init(_ parent: PlaybackGestures) { self.parent = parent }

        @objc func single() { parent.tap() }
        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let view = g.view else { return }
            parent.doubleTap(g.location(in: view).x / max(view.bounds.width, 1))
        }
        @objc func press(_ g: UILongPressGestureRecognizer) {
            guard let view = g.view else { return }
            if g.state == .began {
                parent.hold(g.location(in: view).x < view.bounds.midX ? -1 : 1)
            } else if g.state != .changed { parent.hold(0) }
        }
        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let view = g.view else { return }
            let delta = g.translation(in: view)
            if g.state == .began {
                let left = g.location(in: view).x - delta.x < view.bounds.midX
                action = abs(delta.x) > abs(delta.y) ? .seek : (left ? .brightness : .volume)
            }
            let amount = action == .seek ? delta.x / max(1, view.bounds.width) : -delta.y / max(1, view.bounds.height)
            parent.drag(action, amount, g.state)
        }
    }
}
