import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum FilingBoardLayoutTests {
    static func main() {
        let gap: CGFloat = 10, minimum: CGFloat = 160, header: CGFloat = 42, row: CGFloat = 44
        func layout(_ counts: [Int], _ width: CGFloat, footers: [CGFloat] = []) -> [CGRect] {
            let frames = FilingBoardLayout.frames(rowCounts: counts, width: width, gap: gap,
                                                 minimumColumnWidth: minimum, headerHeight: header, rowHeight: row,
                                                 footerHeights: footers)
            precondition(frames.count == counts.count)
            for (index, frame) in frames.enumerated() {
                let span = FilingBoardLayout.span(for: frame, width: width, gap: gap, minimumColumnWidth: minimum)
                precondition((1...3).contains(span))
                precondition(frame.minX >= 0 && frame.maxX <= width + 0.001 && frame.minY >= 0)
                precondition(frame.width + 0.001 >= min(width, minimum * CGFloat(span) + gap * CGFloat(span - 1)))
                let footer = footers.indices.contains(index) ? footers[index] : 0
                precondition(frame.height == header + row * ceil(CGFloat(counts[index]) / CGFloat(span)) + footer)
                for previous in frames.prefix(index) {
                    precondition(frame.minY >= previous.maxY + gap - 0.001 ||
                                 frame.minX >= previous.maxX + gap - 0.001 ||
                                 previous.minX >= frame.maxX + gap - 0.001)
                }
            }
            return frames
        }

        precondition(layout([], 390).isEmpty)
        let narrow = layout([5, 3, 2, 2], 329)
        precondition(narrow.allSatisfy { $0.width == 329 })
        let phone = layout([5, 3, 2, 2], 330)
        precondition(phone[0].width == 160 && phone[1].minY == 0)
        precondition(phone[2].minY == phone[1].maxY + gap)
        let dominant = layout([20, 3, 2], 365)
        precondition(dominant[0].width == 365 && dominant[0].height == header + row * 10)
        precondition(layout([18, 3, 3], 800)[0].width > 400)
        precondition(layout([7], 700)[0].height == header + row * 3)
        precondition(layout([2, 2], 800)[1].maxX == 800)
        let stable = layout([1, 15, 10, 6], 700)
        precondition(stable[0].origin == .zero && stable == layout([1, 15, 10, 6], 700))

        for width: CGFloat in [120, 329.5, 330, 350.3, 499.5, 500, 751.5, 1088, 1570] {
            // Both an expanded and a collapsed category reserve the toggle
            // height. Empty category headers remain usable drop targets.
            for visible in [5, 21] {
                let cards = layout([visible, 0, 5, 3, 0], width, footers: [row, 0, row])
                precondition(cards[1].height == header && cards[4].height == header)
            }
            for size in 1...40 {
                _ = layout((0..<size).map { (size * 17 + $0 * 11) % 31 }, width)
            }
        }
        print("Filing board layout passed")
    }
}
