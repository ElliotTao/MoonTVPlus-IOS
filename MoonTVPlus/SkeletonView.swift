import SwiftUI

// Home keeps its tabs mounted to preserve scroll positions.
private struct SkeletonActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var skeletonActive: Bool {
        get { self[SkeletonActiveKey.self] }
        set { self[SkeletonActiveKey.self] = newValue }
    }
}

struct SkeletonView: View {
    var radius: CGFloat = 6
    @Environment(\.skeletonActive) private var active
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.085))
            .overlay {
                if active && phase == .active && !reduceMotion {
                    Sweep(radius: radius, dark: scheme == .dark)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // Animate on the render server. All visible placeholders share a clock,
    // including cells entering a lazy grid halfway through a sweep.
    private struct Sweep: UIViewRepresentable {
        let radius: CGFloat
        let dark: Bool

        func makeUIView(context: Context) -> Stripe { Stripe() }
        func updateUIView(_ view: Stripe, context: Context) {
            view.layer.cornerRadius = radius
            view.layer.cornerCurve = .continuous
            view.layer.masksToBounds = true
            view.gradient.colors = [UIColor.clear.cgColor,
                                    UIColor.white.withAlphaComponent(dark ? 0.095 : 0.62).cgColor,
                                    UIColor.clear.cgColor]
        }

        final class Stripe: UIView {
            override class var layerClass: AnyClass { CAGradientLayer.self }
            var gradient: CAGradientLayer { layer as! CAGradientLayer }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                gradient.removeAnimation(forKey: "sweep")
                guard window != nil else { return }
                let group = CAAnimationGroup()
                group.duration = 1.5
                group.repeatCount = .infinity
                let now = layer.convertTime(CACurrentMediaTime(), from: nil)
                group.beginTime = now - now.truncatingRemainder(dividingBy: group.duration)
                group.animations = ["startPoint", "endPoint"].enumerated().map { index, key in
                    let animation = CABasicAnimation(keyPath: key)
                    let x = CGFloat(index)
                    animation.fromValue = NSValue(cgPoint: CGPoint(x: x - 1, y: 0.5))
                    animation.toValue = NSValue(cgPoint: CGPoint(x: x + 1, y: 0.5))
                    animation.duration = group.duration
                    return animation
                }
                gradient.add(group, forKey: "sweep")
            }
        }
    }
}

struct FilmSkeleton: View {
    var resume = false

    var body: some View {
        VStack(alignment: .leading, spacing: resume ? 6 : 5) {
            if resume {
                SkeletonView(radius: 14).frame(width: 178, height: 104)
                    .overlay(alignment: .bottom) { SkeletonView().frame(height: 4).padding(8) }
            } else {
                SkeletonView(radius: 12).aspectRatio(2 / 3, contentMode: .fit)
            }
            SkeletonView().frame(height: 15).padding(.trailing, 10).padding(.vertical, 2)
            SkeletonView().frame(height: 12).padding(.trailing, 36).padding(.vertical, 1)
        }
    }
}

struct FilmGridSkeleton: View {
    var count = 12

    var body: some View {
        LazyVGrid(columns: FilmGrid.columns, alignment: .leading, spacing: 18) {
            ForEach(0..<count, id: \.self) { _ in FilmSkeleton() }
        }
    }
}

struct FeaturedSkeleton: View {
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            SkeletonView(radius: 24)
            HStack {
                Spacer()
                SkeletonView(radius: 12).frame(width: 150, height: 225)
                    .rotationEffect(.degrees(7)).offset(x: -18, y: -12)
            }
            VStack(alignment: .leading, spacing: 10) {
                SkeletonView().frame(width: 164, height: 27)
                SkeletonView().frame(width: 104, height: 15)
            }.padding(20).padding(.bottom, 20)
        }
        .frame(height: 248)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal)
    }
}

struct HistorySkeleton: View {
    var body: some View {
        HStack(spacing: 14) {
            SkeletonView(radius: 12).frame(width: 74, height: 111)
            VStack(alignment: .leading, spacing: 9) {
                SkeletonView().frame(height: 19).padding(.trailing, 32)
                SkeletonView().frame(height: 14).padding(.trailing, 64)
                Spacer(minLength: 2)
                SkeletonView().frame(height: 12).padding(.trailing, 24)
                SkeletonView().frame(height: 4)
            }
        }
        .frame(height: 111).padding(12)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct CreditsSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SkeletonView().frame(height: 16).padding(.trailing, 100)
            SkeletonView().frame(height: 16).padding(.trailing, 40)
            SkeletonView().frame(width: 72, height: 18)
            ForEach(0..<3, id: \.self) { i in
                SkeletonView().frame(height: 14).padding(.trailing, i == 2 ? 70 : 0)
            }
        }
    }
}
