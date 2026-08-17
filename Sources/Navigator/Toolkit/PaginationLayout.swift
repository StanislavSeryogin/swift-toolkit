//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import ReadiumShared
import UIKit

enum PaginationLayoutMode: Equatable {
    case horizontal
    case continuousVertical
}

struct PaginationLayout {
    struct Anchor: Equatable {
        let index: Int
        let progression: CGFloat
        let overflow: CGFloat
    }

    struct VisiblePage: Equatable {
        let index: Int
        let progression: ClosedRange<Double>
        let visibleRect: CGRect
    }

    static let maximumPageHeight: CGFloat = 10_000_000

    let mode: PaginationLayoutMode
    let viewportSize: CGSize
    let pageCount: Int
    let currentIndex: Int
    let readingProgression: ReadingProgression
    let readyRange: ClosedRange<Int>?
    let contentSize: CGSize

    private let continuousPageFrames: [Int: CGRect]

    init(
        mode: PaginationLayoutMode,
        viewportSize: CGSize,
        pageCount: Int,
        currentIndex: Int,
        readingProgression: ReadingProgression,
        continuousPageHeights: [Int: CGFloat] = [:],
        continuousReadyIndices: Set<Int> = []
    ) {
        self.mode = mode
        self.viewportSize = viewportSize
        self.pageCount = pageCount
        self.currentIndex = currentIndex
        self.readingProgression = readingProgression

        switch mode {
        case .horizontal:
            readyRange = pageCount > 0 ? 0 ... (pageCount - 1) : nil
            contentSize = CGSize(
                width: viewportSize.width * CGFloat(pageCount),
                height: viewportSize.height
            )
            continuousPageFrames = [:]

        case .continuousVertical:
            guard
                continuousReadyIndices.contains(currentIndex),
                continuousPageHeights[currentIndex].flatMap(Self.validPageHeight) != nil
            else {
                readyRange = nil
                contentSize = viewportSize
                continuousPageFrames = [:]
                return
            }

            var lowerBound = currentIndex
            while
                lowerBound > 0,
                continuousReadyIndices.contains(lowerBound - 1),
                continuousPageHeights[lowerBound - 1].flatMap(Self.validPageHeight) != nil
            {
                lowerBound -= 1
            }

            var upperBound = currentIndex
            while
                upperBound + 1 < pageCount,
                continuousReadyIndices.contains(upperBound + 1),
                continuousPageHeights[upperBound + 1].flatMap(Self.validPageHeight) != nil
            {
                upperBound += 1
            }

            let range = lowerBound ... upperBound
            var frames: [Int: CGRect] = [:]
            var y: CGFloat = 0
            for index in range {
                guard let height = continuousPageHeights[index].flatMap(Self.validPageHeight) else { continue }
                frames[index] = CGRect(
                    x: 0,
                    y: y,
                    width: viewportSize.width,
                    height: height
                )
                y += height
            }

            readyRange = range
            contentSize = CGSize(width: viewportSize.width, height: max(y, viewportSize.height))
            continuousPageFrames = frames
        }
    }

    static func validPageHeight(_ height: CGFloat) -> CGFloat? {
        guard height.isFinite, height >= 1, height <= maximumPageHeight else {
            return nil
        }
        return height.rounded(.up)
    }

    func frame(at index: Int) -> CGRect? {
        guard 0 ..< pageCount ~= index else { return nil }

        switch mode {
        case .horizontal:
            let x = readingProgression == .rtl
                ? contentSize.width - (CGFloat(index + 1) * viewportSize.width)
                : viewportSize.width * CGFloat(index)
            return CGRect(origin: CGPoint(x: x, y: 0), size: viewportSize)

        case .continuousVertical:
            return continuousPageFrames[index]
        }
    }

    func anchor(at offsetY: CGFloat) -> Anchor? {
        guard
            mode == .continuousVertical,
            let range = readyRange,
            let firstFrame = frame(at: range.lowerBound),
            let lastFrame = frame(at: range.upperBound)
        else {
            return nil
        }

        if offsetY < firstFrame.minY {
            return Anchor(index: range.lowerBound, progression: 0, overflow: offsetY - firstFrame.minY)
        }
        if offsetY > lastFrame.maxY {
            return Anchor(index: range.upperBound, progression: 1, overflow: offsetY - lastFrame.maxY)
        }

        for index in range {
            guard let pageFrame = frame(at: index), pageFrame.maxY >= offsetY else { continue }
            let progression = min(max((offsetY - pageFrame.minY) / pageFrame.height, 0), 1)
            return Anchor(index: index, progression: progression, overflow: 0)
        }
        return nil
    }

    func offset(for anchor: Anchor) -> CGFloat? {
        guard
            mode == .continuousVertical,
            let pageFrame = frame(at: anchor.index)
        else {
            return nil
        }
        return pageFrame.minY
            + pageFrame.height * min(max(anchor.progression, 0), 1)
            + anchor.overflow
    }

    func visiblePages(in viewport: CGRect) -> [VisiblePage] {
        guard mode == .continuousVertical, let range = readyRange else {
            return []
        }

        return range.compactMap { index in
            guard let pageFrame = frame(at: index) else { return nil }
            let intersection = pageFrame.intersection(viewport)
            guard !intersection.isNull, intersection.height > 0 else { return nil }

            let first = Double(min(max((intersection.minY - pageFrame.minY) / pageFrame.height, 0), 1))
            let last = Double(min(max((intersection.maxY - pageFrame.minY) / pageFrame.height, 0), 1))
            let visibleRect = CGRect(
                x: intersection.minX - pageFrame.minX,
                y: intersection.minY - pageFrame.minY,
                width: intersection.width,
                height: intersection.height
            )
            return VisiblePage(
                index: index,
                progression: first ... last,
                visibleRect: visibleRect
            )
        }
    }

    func pageIndex(at offsetY: CGFloat) -> Int? {
        guard mode == .continuousVertical, let range = readyRange else {
            return nil
        }

        if let firstFrame = frame(at: range.lowerBound), offsetY <= firstFrame.minY {
            return range.lowerBound
        }
        if let lastFrame = frame(at: range.upperBound), offsetY >= lastFrame.maxY {
            return range.upperBound
        }

        return range.first { index in
            frame(at: index)?.contains(CGPoint(x: 0, y: offsetY)) == true
        }
    }

    func clampedVerticalOffset(_ offsetY: CGFloat, contentInset: UIEdgeInsets) -> CGFloat {
        let minimum = -contentInset.top
        let maximum = max(minimum, contentSize.height - viewportSize.height + contentInset.bottom)
        return min(max(offsetY, minimum), maximum)
    }
}
