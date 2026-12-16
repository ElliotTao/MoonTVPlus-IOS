import SwiftUI

struct FeaturedCarousel: View {
    let films: [Film]
    let active: Bool
    @EnvironmentObject private var api: MoonAPI
    @EnvironmentObject private var router: Router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    static func index(_ page: Int, count: Int) -> Int {
        guard count > 1 else { return 0 }
        return (page % count + count) % count
    }

    static func distance(_ position: CGFloat, count: Int) -> CGFloat {
        count > 1 ? position.remainder(dividingBy: CGFloat(count)) : 0
    }

    static func slots(around page: Int, count: Int) -> [Int] {
        guard count > 1 else { return count == 1 ? [0] : [] }
        return (-1...1).map { index(page + $0, count: count) }
    }

    static func horizontal(_ delta: CGPoint) -> Bool {
        abs(delta.x) > 1.2 * abs(delta.y)
    }

    var body: some View {
        Pager(films: films, api: api, active: active && phase == .active, reduceMotion: reduceMotion) {
            router.pages.append(.detail($0))
        }
        .frame(maxWidth: .infinity, minHeight: 248, maxHeight: 248)
    }
}

private struct FeaturedPoster: View {
    let film: Film
    let api: MoonAPI
    let active: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Artwork(path: film.poster, featured: true)
                .environmentObject(api)
                .environment(\.skeletonActive, active)
            LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 7) {
                Text(film.title).font(.title.bold()).lineLimit(2)
                Text([film.year, film.rate.isEmpty ? "" : "豆瓣 " + film.rate]
                    .filter { !$0.isEmpty }.joined(separator: "   ·   ")).font(.subheadline)
            }
            .foregroundStyle(.white).padding(20).padding(.bottom, 20)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 16)
    }
}

private final class PosterScrollView: UIScrollView {
    private weak var outer: UIScrollView?

    var visibleInList: Bool {
        guard let outer else { return true }
        return outer.bounds.intersects(convert(bounds, to: outer))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard outer == nil else { return }
        var ancestor = superview
        while let view = ancestor {
            if let parent = view as? UIScrollView {
                // Only pans starting inside this pager participate in the dependency.
                parent.panGestureRecognizer.require(toFail: panGestureRecognizer)
                outer = parent
                break
            }
            ancestor = view.superview
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            let translation = panGestureRecognizer.translation(in: self)
            let delta = translation == .zero ? panGestureRecognizer.velocity(in: self) : translation
            guard FeaturedCarousel.horizontal(delta) else { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

private struct Pager: UIViewControllerRepresentable {
    let films: [Film]
    let api: MoonAPI
    let active: Bool
    let reduceMotion: Bool
    let open: (Film) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(self)
    }

    final class Controller: UIViewController, UIScrollViewDelegate {
        private let scroll = PosterScrollView()
        private let dots = UIPageControl()
        private var hosts = [UIHostingController<FeaturedPoster>]()
        private var model: Pager?
        private var current = 0
        private var slots = [Int]()
        private var size = CGSize.zero
        private var timer: Task<Void, Never>?
        private var animating = false

        override func viewDidLoad() {
            super.viewDidLoad()
            scroll.isPagingEnabled = true
            scroll.bounces = false
            scroll.scrollsToTop = false
            scroll.showsHorizontalScrollIndicator = false
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.delegate = self
            scroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openPoster)))
            view.addSubview(scroll)
            dots.hidesForSinglePage = true
            dots.allowsContinuousInteraction = false
            dots.currentPageIndicatorTintColor = .white
            dots.pageIndicatorTintColor = .white.withAlphaComponent(0.4)
            dots.addTarget(self, action: #selector(selectPage), for: .valueChanged)
            view.addSubview(dots)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            schedule()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            timer?.cancel()
        }

        func update(_ pager: Pager) {
            loadViewIfNeeded()
            let old = model
            model = pager
            guard old?.films != pager.films || old?.active != pager.active else { return }
            // The parent keys the pager by film IDs, so a new set starts on page zero.
            slots = FeaturedCarousel.slots(around: current, count: pager.films.count)
            dots.numberOfPages = pager.films.count
            scroll.isScrollEnabled = slots.count > 1
            view.isUserInteractionEnabled = pager.active
            if !pager.active || animating { scroll.setContentOffset(scroll.contentOffset, animated: false) }
            animating = false
            layoutPages()
            view.setNeedsLayout()
            schedule()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let width = dots.size(forNumberOfPages: dots.numberOfPages).width
            dots.frame = CGRect(x: (view.bounds.width - width) / 2, y: view.bounds.height - 36,
                                width: width, height: 32)
            guard size != view.bounds.size else { return }
            size = view.bounds.size
            scroll.frame = view.bounds
            animating = false
            if let model { slots = FeaturedCarousel.slots(around: current, count: model.films.count) }
            layoutPages()
            schedule()
        }

        private func layoutPages() {
            guard let model else { return }
            scroll.contentSize = CGSize(width: size.width * CGFloat(slots.count), height: size.height)
            for i in slots.indices {
                let film = model.films[slots[i]]
                let page = FeaturedPoster(film: film, api: model.api, active: model.active)
                if i == hosts.count {
                    let host = UIHostingController(rootView: page)
                    addChild(host)
                    host.view.backgroundColor = .clear
                    scroll.addSubview(host.view)
                    host.didMove(toParent: self)
                    hosts.append(host)
                } else if hosts[i].rootView.film != film || hosts[i].rootView.active != model.active {
                    hosts[i].rootView = page
                }
                let card = hosts[i].view!
                card.frame = CGRect(origin: CGPoint(x: CGFloat(i) * size.width, y: 0), size: size)
                card.accessibilityElementsHidden = i != slots.count / 2
                card.isAccessibilityElement = true
                card.accessibilityLabel = film.title
                card.accessibilityTraits = .button
                card.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "打开影片") { [weak self] _ in
                    self?.openPoster()
                    return true
                }]
            }
            scroll.contentOffset = CGPoint(x: CGFloat(slots.count / 2) * size.width, y: 0)
            dots.currentPage = current
        }

        @objc private func openPoster() {
            guard let model, model.active, model.films.indices.contains(current),
                  !animating, !scroll.isDecelerating else { return }
            model.open(model.films[current])
        }

        @objc private func selectPage() {
            guard let model else { return }
            let target = dots.currentPage
            dots.currentPage = current
            let distance = FeaturedCarousel.distance(CGFloat(target - current), count: model.films.count)
            advance(to: target, slot: distance > 0 ? 2 : 0)
        }

        private func schedule() {
            timer?.cancel()
            guard model?.active == true, slots.count == 3, view.window != nil else { return }
            timer = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 6_000_000_000) } catch { return }
                guard let self, !Task.isCancelled, self.slots.count == 3 else { return }
                if self.scroll.visibleInList { self.advance(to: self.slots[2], slot: 2) }
                else { self.schedule() }
            }
        }

        private func advance(to target: Int, slot: Int) {
            guard let model, model.active, slots.count == 3, !animating else { return }
            guard !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating,
                  target != current, size.width > 0 else { schedule(); return }
            timer?.cancel()
            // A distant dot can jump directly by reusing just the incoming page.
            if slots[slot] != target {
                slots[slot] = target
                layoutPages()
            }
            animating = true
            scroll.setContentOffset(CGPoint(x: CGFloat(slot) * size.width, y: 0), animated: !model.reduceMotion)
            if model.reduceMotion { settle(); return }
            // Touching an animated scroll can interrupt it without starting a drag
            // or delivering scrollViewDidEndScrollingAnimation.
            timer = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                if let self, self.animating { self.settle() }
            }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            timer?.cancel()
            animating = false
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { settle() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }
        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            if animating { settle() }
        }

        private func settle() {
            guard let model, slots.count == 3, size.width > 0 else { return }
            animating = false
            let slot = min(2, max(0, Int((scroll.contentOffset.x / size.width).rounded())))
            current = slots[slot]
            // Move the visible host to the middle without recreating its image or task.
            if slot == 2 {
                let previous = hosts.removeFirst()
                hosts.append(previous)
            } else if slot == 0 {
                let next = hosts.removeLast()
                hosts.insert(next, at: 0)
            }
            slots = FeaturedCarousel.slots(around: current, count: model.films.count)
            layoutPages()
            schedule()
        }
    }
}
