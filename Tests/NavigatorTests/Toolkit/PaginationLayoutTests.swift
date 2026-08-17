//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import Testing
import UIKit

@Suite("PaginationLayout") struct PaginationLayoutTests {
    private let viewportSize = CGSize(width: 320, height: 640)

    @Test("horizontal pages follow the reading progression")
    func horizontalFrames() {
        let leftToRight = makeLayout(mode: .horizontal, readingProgression: .ltr)
        let rightToLeft = makeLayout(mode: .horizontal, readingProgression: .rtl)

        #expect(leftToRight.contentSize == CGSize(width: 1280, height: 640))
        #expect(leftToRight.frame(at: 0)?.minX == 0)
        #expect(leftToRight.frame(at: 3)?.minX == 960)
        #expect(rightToLeft.frame(at: 0)?.minX == 960)
        #expect(rightToLeft.frame(at: 3)?.minX == 0)
    }

    @Test("continuous pages stop at the first page that is not ready")
    func continuousReadyRange() {
        let layout = makeLayout(
            mode: .continuousVertical,
            currentIndex: 2,
            heights: [0: 400, 1: 500, 2: 600, 3: 700, 4: 800],
            readyIndices: [0, 1, 2, 4]
        )

        #expect(layout.readyRange == 0 ... 2)
        #expect(layout.contentSize == CGSize(width: 320, height: 1500))
        #expect(layout.frame(at: 0) == CGRect(x: 0, y: 0, width: 320, height: 400))
        #expect(layout.frame(at: 1) == CGRect(x: 0, y: 400, width: 320, height: 500))
        #expect(layout.frame(at: 2) == CGRect(x: 0, y: 900, width: 320, height: 600))
        #expect(layout.frame(at: 4) == nil)
    }

    @Test("visible pages report their visible progression")
    func visiblePages() {
        let layout = makeLayout(
            mode: .continuousVertical,
            currentIndex: 1,
            heights: [0: 400, 1: 600, 2: 800],
            readyIndices: [0, 1, 2]
        )

        let visible = layout.visiblePages(in: CGRect(x: 0, y: 300, width: 320, height: 640))

        #expect(visible.map(\.index) == [0, 1])
        #expect(visible[0].progression == 0.75 ... 1.0)
        #expect(visible[1].progression == 0.0 ... 0.9)
        #expect(visible[0].visibleRect == CGRect(x: 0, y: 300, width: 320, height: 100))
        #expect(visible[1].visibleRect == CGRect(x: 0, y: 0, width: 320, height: 540))
    }

    @Test("adding a previous page preserves the visible location")
    func preservesAnchorAfterPrepending() throws {
        let oldLayout = makeLayout(
            mode: .continuousVertical,
            currentIndex: 2,
            heights: [2: 600, 3: 800],
            readyIndices: [2, 3]
        )
        let anchor = try #require(oldLayout.anchor(at: 300))

        let newLayout = makeLayout(
            mode: .continuousVertical,
            currentIndex: 2,
            heights: [1: 400, 2: 600, 3: 800],
            readyIndices: [1, 2, 3]
        )

        #expect(anchor == .init(index: 2, progression: 0.5, overflow: 0))
        #expect(newLayout.offset(for: anchor) == 700)
    }

    @Test("changing a page height preserves the visible location")
    func preservesAnchorAfterHeightChange() throws {
        let oldLayout = makeLayout(
            mode: .continuousVertical,
            currentIndex: 1,
            heights: [0: 400, 1: 600, 2: 800],
            readyIndices: [0, 1, 2]
        )
        let anchor = try #require(oldLayout.anchor(at: 700))

        let newLayout = makeLayout(
            mode: .continuousVertical,
            currentIndex: 1,
            heights: [0: 500, 1: 900, 2: 800],
            readyIndices: [0, 1, 2]
        )

        #expect(anchor == .init(index: 1, progression: 0.5, overflow: 0))
        #expect(newLayout.offset(for: anchor) == 950)
    }

    @Test("vertical offset is clamped to ready content")
    func clampsVerticalOffset() {
        let layout = makeLayout(
            mode: .continuousVertical,
            currentIndex: 0,
            heights: [0: 700, 1: 800],
            readyIndices: [0, 1]
        )
        let inset = UIEdgeInsets(top: 20, left: 0, bottom: 30, right: 0)

        #expect(layout.clampedVerticalOffset(-100, contentInset: inset) == -20)
        #expect(layout.clampedVerticalOffset(400, contentInset: inset) == 400)
        #expect(layout.clampedVerticalOffset(2000, contentInset: inset) == 890)
    }

    @Test("invalid page heights are rejected")
    func validatesPageHeight() {
        #expect(PaginationLayout.validPageHeight(.nan) == nil)
        #expect(PaginationLayout.validPageHeight(.infinity) == nil)
        #expect(PaginationLayout.validPageHeight(0) == nil)
        #expect(PaginationLayout.validPageHeight(PaginationLayout.maximumPageHeight + 1) == nil)
        #expect(PaginationLayout.validPageHeight(10.1) == 11)
    }

    @Test("invalid page heights are excluded from continuous content")
    func excludesInvalidPageHeight() {
        let layout = makeLayout(
            mode: .continuousVertical,
            currentIndex: 1,
            heights: [0: 400, 1: .infinity, 2: 600],
            readyIndices: [0, 1, 2]
        )

        #expect(layout.readyRange == nil)
        #expect(layout.contentSize == viewportSize)
    }

    private func makeLayout(
        mode: PaginationLayoutMode,
        currentIndex: Int = 0,
        readingProgression: ReadiumNavigator.ReadingProgression = .ltr,
        heights: [Int: CGFloat] = [:],
        readyIndices: Set<Int> = []
    ) -> PaginationLayout {
        PaginationLayout(
            mode: mode,
            viewportSize: viewportSize,
            pageCount: 4,
            currentIndex: currentIndex,
            readingProgression: readingProgression,
            continuousPageHeights: heights,
            continuousReadyIndices: readyIndices
        )
    }
}
