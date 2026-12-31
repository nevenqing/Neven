import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Keep the caller's category order stable. Only the leading (usually largest)
/// category can span columns, so all remaining drop targets pack without holes.
enum FilingBoardLayout {
    static let cardRadius: CGFloat = 15
    // Reserve identical breathing room below the last row in both boards.
    static let bottomInset: CGFloat = 4

    static func frames(rowCounts: [Int], width: CGFloat, gap: CGFloat, minimumColumnWidth: CGFloat,
                       headerHeight: CGFloat, rowHeight: CGFloat, footerHeights: [CGFloat] = []) -> [CGRect] {
        guard let first = rowCounts.first else { return [] }
        guard width.isFinite, width > 0 else { return Array(repeating: .zero, count: rowCounts.count) }
        let capacity = columns(width: width, gap: gap, minimumColumnWidth: minimumColumnWidth)

        func pack(leadingSpan: Int) -> (frames: [CGRect], height: CGFloat) {
            let count = min(capacity, rowCounts.count - 1 + leadingSpan)
            let stride = (width + gap) / CGFloat(count)
            var nextY = Array(repeating: CGFloat.zero, count: count)
            var frames = [CGRect]()
            frames.reserveCapacity(rowCounts.count)
            for (index, records) in rowCounts.enumerated() {
                let span = index == 0 ? leadingSpan : 1
                let column = nextY.indices.min { nextY[$0] < nextY[$1] } ?? 0
                let rows = ceil(CGFloat(max(0, records)) / CGFloat(span))
                let footer = footerHeights.indices.contains(index) ? footerHeights[index] : 0
                let frame = CGRect(x: CGFloat(column) * stride, y: nextY[column],
                                   width: CGFloat(span) * stride - gap, height: headerHeight + rows * rowHeight + footer)
                frames.append(frame)
                for lane in column..<(column + span) { nextY[lane] = frame.maxY + gap }
            }
            return (frames, (nextY.max() ?? gap) - gap)
        }

        if rowCounts.count == 1 { return pack(leadingSpan: capacity).frames }
        var best = pack(leadingSpan: 1)
        // Try at most two wider arrangements. Don't widen when the extra
        // header or the odd final row would push more cards below the fold.
        if first >= 4, capacity > 1 {
            for span in 2...capacity {
                let candidate = pack(leadingSpan: span)
                if candidate.height < best.height { best = candidate }
            }
        }
        return best.frames
    }

    /// Use the same board width and spacing as frames(), before card insets.
    static func span(for frame: CGRect, width: CGFloat, gap: CGFloat, minimumColumnWidth: CGFloat) -> Int {
        guard width.isFinite, width > 0 else { return 1 }
        let capacity = columns(width: width, gap: gap, minimumColumnWidth: minimumColumnWidth)
        // Two equal cards can each occupy 1.5 tracks on a three-column board.
        let tracks = (frame.width + gap) * CGFloat(capacity) / (width + gap)
        return max(1, Int(tracks + 0.0001))
    }

    private static func columns(width: CGFloat, gap: CGFloat, minimumColumnWidth: CGFloat) -> Int {
        if width >= 3 * minimumColumnWidth + 2 * gap { return 3 }
        if width >= 2 * minimumColumnWidth + gap { return 2 }
        return 1
    }
}
