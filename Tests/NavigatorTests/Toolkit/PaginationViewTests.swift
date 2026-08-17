//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit

@Suite("PaginationView") @MainActor struct PaginationViewTests {
    @Test("continuous pagination loads the current and adjacent pages")
    func loadsCurrentAndAdjacentPages() async {
        let delegate = PaginationDelegate(heights: [1: 900, 2: 1200, 3: 800])
        let view = makePaginationView(delegate: delegate)

        view.reloadAtIndex(2, location: .start, pageCount: 5, readingProgression: .ltr)
        await waitUntil { view.loadedViews.keys.sorted() == [1, 2, 3] }

        #expect(delegate.createdIndices == [2, 3, 1])
        #expect(view.currentIndex == 2)
        #expect(view.visiblePages.map(\.index) == [2])
    }

    @Test("reloading before a cancelled load starts keeps the current page")
    func reloadDoesNotSkipCurrentPage() async {
        let delegate = PaginationDelegate(heights: [0: 900, 1: 1200])
        let view = makePaginationView(delegate: delegate)

        view.reloadAtIndex(0, location: .start, pageCount: 2, readingProgression: .ltr)
        view.reloadAtIndex(0, location: .start, pageCount: 2, readingProgression: .ltr)
        await waitUntil {
            view.loadedViews.keys.sorted() == [0, 1]
                && view.visiblePages.map(\.index) == [0]
        }

        #expect(delegate.createdIndices == [0, 1])
    }

    @Test("a page without a valid height is not added to continuous content")
    func excludesUnreadyPage() async {
        let delegate = PaginationDelegate(heights: [0: 1200])
        let view = makePaginationView(delegate: delegate)

        view.reloadAtIndex(0, location: .start, pageCount: 2, readingProgression: .ltr)
        await waitUntil { view.loadedViews.keys.sorted() == [0, 1] }

        #expect(view.visiblePages.map(\.index) == [0])
        #expect(view.loadedViews[1]?.isHidden == true)
    }

    @Test("a distant jump does not load intermediate pages")
    func jumpsDirectlyToDistantPage() async {
        let delegate = PaginationDelegate(
            heights: Dictionary(uniqueKeysWithValues: (0 ..< 8).map { ($0, 1000) })
        )
        let view = makePaginationView(delegate: delegate)
        view.reloadAtIndex(0, location: .start, pageCount: 8, readingProgression: .ltr)
        await waitUntil { view.loadedViews.keys.sorted() == [0, 1] }

        let moved = await view.goToIndex(6, location: .start, options: .none)
        await waitUntil { view.loadedViews.keys.sorted() == [5, 6, 7] }

        #expect(moved)
        #expect(view.currentIndex == 6)
        #expect(delegate.createdIndices.contains(6))
        #expect(!delegate.createdIndices.contains(2))
        #expect(!delegate.createdIndices.contains(3))
        #expect(!delegate.createdIndices.contains(4))
    }

    @Test("a jump fails when the target page has no valid height")
    func failsJumpToUnreadyPage() async {
        let delegate = PaginationDelegate(heights: [0: 1200])
        let view = makePaginationView(delegate: delegate)
        view.reloadAtIndex(0, location: .start, pageCount: 2, readingProgression: .ltr)
        await waitUntil { view.visiblePages.map(\.index) == [0] }

        let moved = await view.goToIndex(1, location: .start, options: .none)

        #expect(!moved)
        #expect(view.currentIndex == 0)
    }

    @Test("a jump fails when the target page cannot be created")
    func failsJumpToMissingPage() async {
        let delegate = PaginationDelegate(heights: [0: 1200], missingIndices: [1])
        let view = makePaginationView(delegate: delegate)
        view.reloadAtIndex(0, location: .start, pageCount: 2, readingProgression: .ltr)
        await waitUntil { delegate.createdIndices.contains(1) }

        let moved = await view.goToIndex(1, location: .start, options: .none)

        #expect(!moved)
        #expect(view.currentIndex == 0)
    }

    @Test("a superseded jump reports cancellation")
    func cancelsSupersededJump() async throws {
        let delegate = PaginationDelegate(heights: [0: 1000, 1: 1000, 2: 1000])
        let view = makePaginationView(delegate: delegate)
        view.reloadAtIndex(0, location: .start, pageCount: 3, readingProgression: .ltr)
        await waitUntil { view.loadedViews.keys.sorted() == [0, 1] }

        let firstTarget = try #require(delegate.pages[1])
        firstTarget.blocksPreparation = true
        let firstJump = Task {
            await view.goToIndex(1, location: .start, options: .none)
        }
        await waitUntil { firstTarget.isWaitingForPreparation }

        let secondJump = Task {
            await view.goToIndex(2, location: .start, options: .none)
        }
        let firstMoved = await firstJump.value
        firstTarget.blocksPreparation = false
        let secondMoved = await secondJump.value

        #expect(!firstMoved)
        #expect(secondMoved)
        #expect(view.currentIndex == 2)
    }

    @Test("a locator offset positions the continuous viewport inside the page")
    func positionsLocatorInsidePage() async throws {
        let delegate = PaginationDelegate(heights: [0: 2000])
        let view = makePaginationView(delegate: delegate)
        view.reloadAtIndex(0, location: .start, pageCount: 1, readingProgression: .ltr)
        await waitUntil { view.visiblePages.first?.progression.lowerBound == 0 }

        let locator = Locator(
            href: AnyURL(string: "chapter.html")!,
            mediaType: .html,
            locations: .init(progression: 0.5)
        )
        _ = await view.goToIndex(0, location: .locator(locator), options: .none)

        let visiblePage = try #require(view.visiblePages.first)
        #expect(abs(visiblePage.progression.lowerBound - 0.5) < 0.0001)
        #expect(abs(visiblePage.progression.upperBound - 0.82) < 0.0001)
        #expect(visiblePage.visibleRect == CGRect(x: 0, y: 1000, width: 320, height: 640))
    }

    private func makePaginationView(delegate: PaginationDelegate) -> PaginationView {
        let view = PaginationView(
            frame: CGRect(x: 0, y: 0, width: 320, height: 640),
            layoutMode: .continuousVertical,
            preloadPreviousPositionCount: 0,
            preloadNextPositionCount: 0,
            isScrollEnabled: true
        )
        view.delegate = delegate
        view.layoutIfNeeded()
        return view
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0 ..< 200 {
            if condition() {
                return
            }
            await Task.yield()
        }
        #expect(condition())
    }
}

@MainActor
private final class PaginationDelegate: PaginationViewDelegate {
    let heights: [Int: CGFloat]
    let missingIndices: Set<Int>
    private(set) var createdIndices: [Int] = []
    private(set) var pages: [Int: PaginationPageView] = [:]

    init(heights: [Int: CGFloat], missingIndices: Set<Int> = []) {
        self.heights = heights
        self.missingIndices = missingIndices
    }

    func paginationView(_ paginationView: PaginationView, pageViewAtIndex index: Int) -> (UIView & PageView)? {
        createdIndices.append(index)
        guard !missingIndices.contains(index) else { return nil }
        let page = PaginationPageView(height: heights[index])
        pages[index] = page
        return page
    }

    func paginationViewDidUpdateViews(_ paginationView: PaginationView) {}

    func paginationViewViewportDidChange(_ paginationView: PaginationView) {}

    func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int {
        0
    }
}

@MainActor
private final class PaginationPageView: UIView, ContinuousPageView {
    weak var continuousScrollDelegate: ContinuousPageViewDelegate?
    var blocksPreparation = false
    private(set) var isWaitingForPreparation = false
    private let pageHeight: CGFloat?

    init(height: CGFloat?) {
        pageHeight = height
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func go(to location: PageLocation, animated: Bool) async {}

    func prepareForContinuousScroll() async -> CGFloat? {
        isWaitingForPreparation = blocksPreparation
        while blocksPreparation, !Task.isCancelled {
            await Task.yield()
        }
        isWaitingForPreparation = false
        guard !Task.isCancelled else { return nil }
        return pageHeight
    }

    func continuousScrollOffset(for location: PageLocation) async -> CGFloat? {
        guard let pageHeight else { return nil }
        switch location {
        case .start:
            return 0
        case .end:
            return pageHeight
        case let .locator(locator):
            return pageHeight * CGFloat(locator.locations.progression ?? 0)
        }
    }
}
