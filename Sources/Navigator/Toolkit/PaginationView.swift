//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import ReadiumShared
import UIKit

enum PageLocation: Equatable {
    case start
    case end
    case locator(Locator)

    init(_ locator: Locator?) {
        self = locator.map { .locator($0) }
            ?? .start
    }

    var isStart: Bool {
        switch self {
        case .start:
            return true
        case let .locator(locator) where locator.locations.progression ?? 0 == 0:
            return true
        default:
            return false
        }
    }
}

@MainActor
protocol PageView {
    /// Moves the page to the given internal location.
    func go(to location: PageLocation, animated: Bool) async
}

@MainActor
protocol ContinuousPageView: AnyObject, PageView {
    var continuousScrollDelegate: ContinuousPageViewDelegate? { get set }

    func prepareForContinuousScroll() async -> CGFloat?
    func continuousScrollOffset(for location: PageLocation) async -> CGFloat?
}

@MainActor
protocol ContinuousPageViewDelegate: AnyObject {
    func continuousPageView(_ pageView: UIView & ContinuousPageView, didUpdateHeight height: CGFloat)
}

struct PaginationVisiblePage {
    let index: Int
    let view: UIView & PageView
    let progression: ClosedRange<Double>
    let visibleRect: CGRect
}

@MainActor
protocol PaginationViewDelegate: AnyObject {
    /// Creates the page view for the page at given index.
    func paginationView(_ paginationView: PaginationView, pageViewAtIndex index: Int) -> (UIView & PageView)?

    /// Called when the page views were updated.
    func paginationViewDidUpdateViews(_ paginationView: PaginationView)

    /// Called when the visible portion of the pagination changed.
    func paginationViewViewportDidChange(_ paginationView: PaginationView)

    /// Returns the number of positions (as in `Publication.positionList`) in the page view at given index.
    func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int
}

final class PaginationView: UIView, Loggable {
    weak var delegate: PaginationViewDelegate?

    /// Total number of page views to be paginated.
    private(set) var pageCount: Int = 0

    /// Index of the page currently being displayed.
    private(set) var currentIndex: Int = 0

    /// Direction for the reading progression.
    private(set) var readingProgression: ReadingProgression = .ltr

    private(set) var layoutMode: PaginationLayoutMode

    /// Pre-loaded page views, indexed by their position.
    private(set) var loadedViews: [Int: UIView & PageView] = [:]

    /// Number of positions (as in `Publication.positionList`) to preload before and after the
    /// current page.
    private let preloadPreviousPositionCount: Int
    private let preloadNextPositionCount: Int

    /// Queue of page index to be loaded next.
    private var loadingIndexQueue: [(index: Int, location: PageLocation)] = []

    /// Returns whether the page views are loaded.
    var isEmpty: Bool {
        loadedViews.isEmpty
    }

    /// Return the currently presented page view from the Views array.
    var currentView: (UIView & PageView)? {
        loadedViews[currentIndex]
    }

    private let scrollView = UIScrollView()

    var contentInset: UIEdgeInsets {
        get { scrollView.contentInset }
        set {
            guard scrollView.contentInset != newValue else { return }
            let anchor = continuousAnchor
            scrollView.contentInset = newValue
            layoutPages(preserving: anchor)
        }
    }

    var visiblePages: [PaginationVisiblePage] {
        guard layoutMode == .continuousVertical else {
            guard let currentView else { return [] }
            return [PaginationVisiblePage(
                index: currentIndex,
                view: currentView,
                progression: 0 ... 1,
                visibleRect: currentView.bounds
            )]
        }

        return paginationLayout.visiblePages(in: continuousViewport).compactMap { visiblePage in
            guard let view = loadedViews[visiblePage.index] else { return nil }
            return PaginationVisiblePage(
                index: visiblePage.index,
                view: view,
                progression: visiblePage.progression,
                visibleRect: visiblePage.visibleRect
            )
        }
    }

    private var paginationLayout: PaginationLayout
    private var continuousPageHeights: [Int: CGFloat] = [:]
    private var continuousReadyIndices: Set<Int> = []
    private var continuousNavigation: ContinuousNavigationRequest?
    private weak var completingContinuousNavigation: ContinuousNavigationRequest?
    private var isLayingOutPages = false
    private lazy var notifyContinuousViewportChanged = throttle(duration: 0.1) { [weak self] in
        guard let self else { return }
        delegate?.paginationViewViewportDidChange(self)
    }

    private final class ContinuousNavigationRequest {
        let index: Int
        let location: PageLocation
        let animated: Bool
        private var completion: ((Bool) -> Void)?

        init(index: Int, location: PageLocation, animated: Bool, completion: ((Bool) -> Void)? = nil) {
            self.index = index
            self.location = location
            self.animated = animated
            self.completion = completion
        }

        func complete(success: Bool) {
            completion?(success)
            completion = nil
        }
    }

    /// Set while a transition animation is in progress to prevent
    /// `layoutSubviews` from resetting `contentOffset` and interrupting the
    /// animation.
    private var isAnimatingContentOffset = false

    /// Allows the scroll view to scroll.
    var isScrollEnabled: Bool {
        didSet { scrollView.isScrollEnabled = isScrollEnabled }
    }

    init(
        frame: CGRect,
        layoutMode: PaginationLayoutMode,
        preloadPreviousPositionCount: Int,
        preloadNextPositionCount: Int,
        isScrollEnabled: Bool
    ) {
        self.layoutMode = layoutMode
        self.preloadPreviousPositionCount = preloadPreviousPositionCount
        self.preloadNextPositionCount = preloadNextPositionCount
        self.isScrollEnabled = isScrollEnabled
        paginationLayout = PaginationLayout(
            mode: layoutMode,
            viewportSize: frame.size,
            pageCount: 0,
            currentIndex: 0,
            readingProgression: .ltr
        )

        super.init(frame: frame)

        scrollView.delegate = self
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.flexibleHeight, .flexibleWidth]
        scrollView.bounces = false
        scrollView.isScrollEnabled = isScrollEnabled
        addSubview(scrollView)

        updateScrollViewConfiguration()

        // Adds an empty view before the scroll view to have a consistent behavior on all iOS
        // versions, regarding to the content inset adjustements. Even if
        // `automaticallyAdjustsScrollViewInsets` is not set to false on the navigator's parent
        // view controller, the scroll view insets won't be adjusted if the scroll view is not the
        // first child in the subviews hierarchy.
        insertSubview(UIView(frame: .zero), at: 0)
        // Prevents the content from jumping down when the status bar is toggled
        scrollView.contentInsetAdjustmentBehavior = .never
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutPages(preserving: continuousAnchor)
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)

        if newSuperview == nil {
            removeAllLoadedViews()
            cancelContinuousNavigation()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()

        if window == nil {
            loadPagesTask.cancel()
        } else {
            loadPages()
        }
    }

    /// Returns the x offset to the page view with given index in the scroll view.
    private func xOffsetForIndex(_ index: Int) -> CGFloat {
        let contentWidth = scrollView.bounds.width * CGFloat(pageCount)
        return readingProgression == .rtl
            ? contentWidth - (CGFloat(index + 1) * scrollView.bounds.width)
            : scrollView.bounds.width * CGFloat(index)
    }

    func setLayoutMode(_ layoutMode: PaginationLayoutMode) {
        guard self.layoutMode != layoutMode else { return }

        self.layoutMode = layoutMode
        resetContinuousState()
        updateScrollViewConfiguration()
        setNeedsLayout()
    }

    private func updateScrollViewConfiguration() {
        let isHorizontal = layoutMode == .horizontal
        scrollView.isPagingEnabled = isHorizontal
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = !isHorizontal
    }

    private var continuousAnchor: PaginationLayout.Anchor? {
        guard layoutMode == .continuousVertical else { return nil }
        return paginationLayout.anchor(at: scrollView.contentOffset.y + scrollView.contentInset.top)
    }

    private var continuousViewport: CGRect {
        let inset = scrollView.contentInset
        return CGRect(
            x: 0,
            y: scrollView.contentOffset.y + inset.top,
            width: scrollView.bounds.width,
            height: max(0, scrollView.bounds.height - inset.top - inset.bottom)
        )
    }

    private func layoutPages(preserving anchor: PaginationLayout.Anchor?) {
        guard !isLayingOutPages else { return }
        isLayingOutPages = true
        defer { isLayingOutPages = false }

        paginationLayout = PaginationLayout(
            mode: layoutMode,
            viewportSize: scrollView.bounds.size,
            pageCount: pageCount,
            currentIndex: currentIndex,
            readingProgression: readingProgression,
            continuousPageHeights: continuousPageHeights,
            continuousReadyIndices: continuousReadyIndices
        )
        scrollView.contentSize = paginationLayout.contentSize

        for (index, view) in loadedViews {
            if let frame = paginationLayout.frame(at: index) {
                view.frame = frame
                view.isHidden = false
            } else {
                let height = continuousPageHeights[index] ?? scrollView.bounds.height
                view.frame = CGRect(x: 0, y: 0, width: scrollView.bounds.width, height: height)
                view.isHidden = true
            }
        }

        switch layoutMode {
        case .horizontal:
            if !isAnimatingContentOffset {
                scrollView.contentOffset.x = xOffsetForIndex(currentIndex)
            }

        case .continuousVertical:
            let targetY = anchor
                .flatMap { paginationLayout.offset(for: $0) }
                .map { $0 - scrollView.contentInset.top }
                ?? scrollView.contentOffset.y
            scrollView.contentOffset = CGPoint(
                x: 0,
                y: paginationLayout.clampedVerticalOffset(
                    targetY,
                    contentInset: scrollView.contentInset
                )
            )
        }
    }

    /// Reloads the pagination with the given total number of pages and current index.
    ///
    /// - Parameters:
    ///   - index: Index of the page to be displayed after reloading the pagination.
    ///   - location: Location to be displayed in the page.
    ///   - pageCount: Total number of pages in the pagination view.
    ///   - readingProgression: Direction of reading progression.
    func reloadAtIndex(_ index: Int, location: PageLocation, pageCount: Int, readingProgression: ReadingProgression) {
        precondition(pageCount >= 1)
        precondition(0 ..< pageCount ~= index)

        loadPagesTask.cancel()
        self.pageCount = pageCount
        self.readingProgression = readingProgression

        removeAllLoadedViews()
        loadingIndexQueue.removeAll()
        resetContinuousState()

        if layoutMode == .continuousVertical {
            continuousNavigation = ContinuousNavigationRequest(
                index: index,
                location: location,
                animated: false
            )
        }

        setCurrentIndex(index, location: location)
    }

    /// Updates the current and pre-loaded views.
    private func setCurrentIndex(_ index: Int, location: PageLocation? = nil) {
        guard isEmpty || index != currentIndex else {
            return
        }

        // If no explicit location is given, we'll load either the beginning or the end of the
        // resource depending on the last index. This allows to navigate backward across resources,
        // starting from the end of each previous resource.
        let movingBackward = (currentIndex - 1 == index)
        let location = location ?? (movingBackward ? .end : .start)

        currentIndex = index

        scheduleLoadPage(at: index, location: location)
        updatePreloadedPages(around: index)

        loadPages()
    }

    private func updatePreloadedPages(around index: Int, preservingContinuousAnchor: Bool = true) {
        var lastIndex = scheduleLoadPages(
            from: index,
            upToPositionCount: preloadNextPositionCount,
            direction: .forward,
            location: .start
        )
        if
            layoutMode == .continuousVertical,
            lastIndex == index,
            scheduleLoadPage(at: index + 1, location: .start)
        {
            lastIndex = index + 1
        }

        var firstIndex = scheduleLoadPages(
            from: index,
            upToPositionCount: preloadPreviousPositionCount,
            direction: .backward,
            location: .end
        )
        if
            layoutMode == .continuousVertical,
            firstIndex == index,
            scheduleLoadPage(at: index - 1, location: .end)
        {
            firstIndex = index - 1
        }

        let retainedIndices = firstIndex ... lastIndex
        loadingIndexQueue.removeAll { !retainedIndices.contains($0.index) }

        for index in Array(loadedViews.keys) where !retainedIndices.contains(index) {
            removeLoadedView(at: index)
        }

        if layoutMode == .continuousVertical {
            layoutPages(preserving: preservingContinuousAnchor ? continuousAnchor : nil)
        }
    }

    private func removeLoadedView(at index: Int) {
        guard let view = loadedViews.removeValue(forKey: index) else { return }
        (view as? (UIView & ContinuousPageView))?.continuousScrollDelegate = nil
        view.removeFromSuperview()
        continuousPageHeights.removeValue(forKey: index)
        continuousReadyIndices.remove(index)
    }

    private func removeAllLoadedViews() {
        for index in Array(loadedViews.keys) {
            removeLoadedView(at: index)
        }
    }

    private func resetContinuousState() {
        cancelContinuousNavigation()
        continuousPageHeights.removeAll()
        continuousReadyIndices.removeAll()
    }

    private func cancelContinuousNavigation() {
        guard let request = continuousNavigation else { return }
        finishContinuousNavigation(request, success: false)
    }

    private func failContinuousNavigation(at index: Int) {
        guard let request = continuousNavigation, request.index == index else { return }
        finishContinuousNavigation(request, success: false)
    }

    private func finishContinuousNavigation(_ request: ContinuousNavigationRequest, success: Bool) {
        guard continuousNavigation === request else { return }
        continuousNavigation = nil
        if completingContinuousNavigation === request {
            completingContinuousNavigation = nil
        }
        request.complete(success: success)
    }

    private func loadPages() {
        loadPagesTask.replace { @MainActor in
            await loadNextPage()
            guard !Task.isCancelled else { return }
            delegate?.paginationViewDidUpdateViews(self)
        }
    }

    private var loadPagesTask: Task<Void, Never>?

    private func loadNextPage() async {
        guard
            !Task.isCancelled,
            let (index, location) = loadingIndexQueue.popFirst()
        else {
            return
        }

        if
            loadedViews[index] == nil,
            let view = delegate?.paginationView(self, pageViewAtIndex: index)
        {
            loadedViews[index] = view
            if layoutMode == .continuousVertical {
                view.frame = CGRect(origin: .zero, size: scrollView.bounds.size)
                view.isHidden = true
            }
            scrollView.addSubview(view)
            setNeedsLayout()
        }

        guard let view = loadedViews[index] else {
            failContinuousNavigation(at: index)
            await loadNextPage()
            return
        }

        switch layoutMode {
        case .horizontal:
            await view.go(to: location, animated: false)

        case .continuousVertical:
            await loadContinuousPage(view, at: index)
        }

        guard !Task.isCancelled else { return }
        await loadNextPage()
    }

    private func loadContinuousPage(_ view: UIView & PageView, at index: Int) async {
        guard let pageView = view as? (UIView & ContinuousPageView) else {
            log(.error, "A continuous pagination page does not support continuous scrolling")
            failContinuousNavigation(at: index)
            return
        }

        pageView.continuousScrollDelegate = self
        await pageView.go(to: .start, animated: false)
        guard !Task.isCancelled, loadedViews[index] === view else { return }

        let measuredHeight = await pageView.prepareForContinuousScroll()
        let isReady: Bool
        if let measuredHeight {
            isReady = updateContinuousHeight(measuredHeight, for: pageView, at: index)
        } else {
            isReady = continuousReadyIndices.contains(index)
        }
        guard !Task.isCancelled else { return }
        guard isReady else {
            failContinuousNavigation(at: index)
            return
        }

        if let request = continuousNavigation, request.index == index {
            await completeContinuousNavigation(request, with: pageView)
        }
    }

    private func updateContinuousHeight(
        _ height: CGFloat,
        for pageView: UIView & ContinuousPageView,
        at index: Int
    ) -> Bool {
        guard
            loadedViews[index] === pageView,
            let height = PaginationLayout.validPageHeight(height)
        else {
            return false
        }
        guard continuousPageHeights[index] != height || !continuousReadyIndices.contains(index) else {
            return true
        }

        let anchor = continuousAnchor
        continuousPageHeights[index] = height
        continuousReadyIndices.insert(index)
        layoutPages(preserving: anchor)
        return true
    }

    private func completeContinuousNavigation(
        _ request: ContinuousNavigationRequest,
        with pageView: UIView & ContinuousPageView
    ) async {
        guard continuousNavigation === request, completingContinuousNavigation !== request else {
            return
        }
        guard
            continuousReadyIndices.contains(request.index),
            let height = continuousPageHeights[request.index]
        else {
            finishContinuousNavigation(request, success: false)
            return
        }

        completingContinuousNavigation = request
        defer {
            if completingContinuousNavigation === request {
                completingContinuousNavigation = nil
            }
        }

        let measuredOffset = await pageView.continuousScrollOffset(for: request.location)
        guard continuousNavigation === request else { return }

        let localOffset = measuredOffset ?? defaultContinuousOffset(
            for: request.location,
            pageHeight: height
        )
        guard localOffset.isFinite else {
            finishContinuousNavigation(request, success: false)
            return
        }
        currentIndex = request.index
        updatePreloadedPages(around: request.index, preservingContinuousAnchor: false)
        layoutPages(preserving: nil)

        guard let targetOffset = continuousTargetOffset(
            pageIndex: request.index,
            localOffset: localOffset
        ) else {
            finishContinuousNavigation(request, success: false)
            return
        }

        await animate(duration: request.animated ? 0.3 : 0) {
            self.scrollView.contentOffset = targetOffset
        }

        guard continuousNavigation === request else { return }
        finishContinuousNavigation(request, success: true)
        delegate?.paginationViewViewportDidChange(self)
    }

    private func defaultContinuousOffset(for location: PageLocation, pageHeight: CGFloat) -> CGFloat {
        switch location {
        case .start:
            return 0
        case .end:
            return pageHeight
        case let .locator(locator):
            return pageHeight * CGFloat(locator.locations.progression ?? 0)
        }
    }

    private func continuousTargetOffset(pageIndex: Int, localOffset: CGFloat) -> CGPoint? {
        guard let frame = paginationLayout.frame(at: pageIndex) else { return nil }

        let inset = scrollView.contentInset
        let pageStart = frame.minY - inset.top
        let pageEnd = max(pageStart, frame.maxY - scrollView.bounds.height + inset.bottom)
        let proposed = frame.minY + min(max(localOffset, 0), frame.height) - inset.top
        let targetY = paginationLayout.clampedVerticalOffset(
            min(max(proposed, pageStart), pageEnd),
            contentInset: inset
        )
        return CGPoint(x: 0, y: targetY)
    }

    /// Queue views to be loaded until reaching the given number of pre-loaded positions.
    ///
    /// - Parameters:
    ///   - positionCount: Number of positions to pre-load before stopping.
    ///   - sourceIndex: Starting page index from which to pre-load the views.
    ///   - direction: The direction in which to load the views from the sourceIndex.
    /// - Returns: The last page index to be loaded after reaching the requested number of positions.
    private func scheduleLoadPages(from sourceIndex: Int, upToPositionCount positionCount: Int, direction: PageIndexDirection, location: PageLocation) -> Int {
        let index = sourceIndex + direction.rawValue
        guard
            positionCount > 0,
            scheduleLoadPage(at: index, location: location),
            let indexPositionCount = delegate?.paginationView(self, positionCountAtIndex: index)
        else {
            return sourceIndex
        }

        return scheduleLoadPages(
            from: index,
            upToPositionCount: positionCount - indexPositionCount,
            direction: direction,
            location: location
        )
    }

    /// Queue a page to be loaded at the given index, if it's not already loaded.
    ///
    /// - Returns: Whether page is or will be loaded.
    @discardableResult
    private func scheduleLoadPage(at index: Int, location: PageLocation, priority: Bool = false) -> Bool {
        guard 0 ..< pageCount ~= index else {
            return false
        }

        loadingIndexQueue.removeAll { $0.index == index }
        if priority {
            loadingIndexQueue.insert((index: index, location: location), at: 0)
        } else {
            loadingIndexQueue.append((index: index, location: location))
        }
        return true
    }

    private enum PageIndexDirection: Int {
        case forward = 1
        case backward = -1
    }

    // MARK: - Navigation

    /// Go to the page view with given index.
    ///
    /// - Parameters:
    ///   - index: The index to move to.
    ///   - location: The location to move the future current page view to.
    /// - Returns: Whether the move is possible.
    func goToIndex(_ index: Int, location: PageLocation, options: NavigatorGoOptions) async -> Bool {
        guard 0 ..< pageCount ~= index else {
            return false
        }

        let shouldAnimate = options.animated && !UIAccessibility.isReduceMotionEnabled

        if layoutMode == .continuousVertical {
            return await withCheckedContinuation { continuation in
                cancelContinuousNavigation()
                continuousNavigation = ContinuousNavigationRequest(
                    index: index,
                    location: location,
                    animated: shouldAnimate,
                    completion: { continuation.resume(returning: $0) }
                )
                scheduleLoadPage(at: index, location: location, priority: true)
                loadPages()
            }
        }

        if currentIndex == index {
            await scrollToView(at: index, location: location, animated: shouldAnimate)
        } else if abs(currentIndex - index) == 1 {
            await slideToView(at: index, location: location, animated: shouldAnimate)
        } else {
            await fadeToView(at: index, location: location, animated: shouldAnimate)
        }
        return true
    }

    private func slideToView(at index: Int, location: PageLocation, animated: Bool) async {
        let fromOffset = scrollView.contentOffset
        let targetOffset = CGPoint(x: xOffsetForIndex(index), y: fromOffset.y)
        let translationX = fromOffset.x - targetOffset.x

        // We use a snapshot of the current view for two reasons:
        //
        // 1. The current view might get flushed when calling
        //    `setCurrentIndex()`, but we want to keep it on the screen during
        //    the animation.
        // 2. A workaround for visual glitches, see https://github.com/readium/swift-toolkit/issues/737#issuecomment-4090386881
        let snapshot = snapshotView(afterScreenUpdates: false)
        if let snapshot {
            snapshot.frame = bounds
            addSubview(snapshot)
        } else {
            log(.warning, "Could not take a snapshot before sliding to view at index \(index); page transition may flash")
        }

        isAnimatingContentOffset = true
        scrollView.isScrollEnabled = false

        defer {
            snapshot?.removeFromSuperview()
            isAnimatingContentOffset = false
            scrollView.isScrollEnabled = isScrollEnabled
        }

        setCurrentIndex(index, location: location)

        scrollView.contentOffset = fromOffset

        if animated {
            await animate(duration: 0.3) {
                snapshot?.transform = CGAffineTransform(translationX: translationX, y: 0)
                self.scrollView.contentOffset = targetOffset
            }
        } else {
            scrollView.contentOffset = targetOffset
        }

        // There are visual glitches when scrolling web views into view.
        // To prevent these, we wait a few ms before removing the snapshot.
        // See https://github.com/readium/swift-toolkit/issues/737#issuecomment-4090386881
        if !animated {
            try? await Task.sleep(seconds: 0.1)
        }
    }

    private func fadeToView(at index: Int, location: PageLocation, animated: Bool) async {
        func fade(to alpha: CGFloat) async {
            await animate(duration: animated ? 0.15 : 0) {
                self.alpha = alpha
            }
        }

        await fade(to: 0)
        await scrollToView(at: index, location: location, animated: false)
        await fade(to: 1)
    }

    private func scrollToView(at index: Int, location: PageLocation, animated: Bool) async {
        guard currentIndex != index else {
            if let view = currentView {
                await view.go(to: location, animated: animated)
            }
            return
        }

        scrollView.isScrollEnabled = isScrollEnabled
        setCurrentIndex(index, location: location)

        scrollView.scrollRectToVisible(CGRect(
            origin: CGPoint(
                x: xOffsetForIndex(index),
                y: scrollView.contentOffset.y
            ),
            size: scrollView.frame.size
        ), animated: animated)
    }

    private func animate(duration: TimeInterval, animations: @escaping () -> Void) async {
        if duration > 0 {
            await withCheckedContinuation { continuation in
                UIView.animate(
                    withDuration: duration,
                    animations: animations,
                    completion: { _ in
                        continuation.resume()
                    }
                )
            }
        } else {
            animations()
        }
    }
}

extension PaginationView: UIScrollViewDelegate {
    // We disable the scroll once the user releases the drag to prevent scrolling through more than 1 resource at a
    // time. Otherwise, because the pagination view's scroll view would have the focus during the scroll gesture, the
    // scrollable content of the resources would be skipped.
    // Note: using this approach might provide a better experience:
    // https://oleb.net/blog/2014/05/scrollviews-inside-scrollviews/

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard layoutMode == .horizontal else { return }
        scrollView.isScrollEnabled = false
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard layoutMode == .horizontal else { return }
        scrollView.isScrollEnabled = isScrollEnabled
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard layoutMode == .horizontal else { return }
        if !decelerate {
            scrollView.isScrollEnabled = isScrollEnabled
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard layoutMode == .horizontal else {
            delegate?.paginationViewViewportDidChange(self)
            return
        }

        // A programmatic slide animation sets isScrollEnabled = false and drives the
        // content offset directly. If a delegate callback fires during or just after
        // that window it could call setCurrentIndex with a stale offset, so we bail out.
        guard !isAnimatingContentOffset else { return }

        scrollView.isScrollEnabled = isScrollEnabled

        let currentOffset = (readingProgression == .rtl)
            ? scrollView.contentSize.width - (scrollView.contentOffset.x + scrollView.frame.width)
            : scrollView.contentOffset.x

        let newIndex = Int(round(currentOffset / scrollView.frame.width))
        setCurrentIndex(newIndex)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard
            layoutMode == .continuousVertical,
            !isLayingOutPages,
            continuousNavigation == nil
        else {
            return
        }

        if
            let newIndex = paginationLayout.pageIndex(at: continuousViewport.minY),
            newIndex != currentIndex
        {
            currentIndex = newIndex
            updatePreloadedPages(around: newIndex)
            loadPages()
        }

        notifyContinuousViewportChanged()
    }
}

extension PaginationView: ContinuousPageViewDelegate {
    func continuousPageView(_ pageView: UIView & ContinuousPageView, didUpdateHeight height: CGFloat) {
        guard
            layoutMode == .continuousVertical,
            let index = loadedViews.first(where: { $0.value === pageView })?.key
        else {
            return
        }

        let isReady = updateContinuousHeight(height, for: pageView, at: index)

        if isReady, let request = continuousNavigation, request.index == index {
            Task { @MainActor in
                await completeContinuousNavigation(request, with: pageView)
            }
        }
    }
}
