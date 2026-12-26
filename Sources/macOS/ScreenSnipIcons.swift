import SwiftUI

/// Only capture-specific tools get local artwork. Shared actions and filing
/// destinations keep the same masks as the editor, shelf, and module rail.
enum SnipIcon: Equatable {
    case action(NevenActionIcon), module(NevenModule)
    case scroll, recognize, save
    case box, oval, pencil, text, number, mosaic, marker
    case speaker, speakerOff, microphoneOff, pointer, click

    @MainActor @ViewBuilder
    func glyph(_ points: Int = NevenActionIcon.side) -> some View {
        let side = CGFloat(points)
        switch self {
        case .action(let action): action.image(points).accessibilityHidden(true)
        case .module(let module): module.glyph(side)
        case .speakerOff, .microphoneOff:
            let slash = Path { path in
                path.move(to: .init(x: side / 8, y: side / 8))
                path.addLine(to: .init(x: side * 7 / 8, y: side * 7 / 8))
            }
            ZStack {
                if self == .microphoneOff { NevenActionIcon.microphone.image(points) } else { artwork }
                slash.stroke(style: .init(lineWidth: 5 * side / 24, lineCap: .round))
                    .blendMode(.destinationOut)
                slash.stroke(style: .init(lineWidth: 1.95 * side / 24, lineCap: .round))
            }
            .frame(width: side, height: side)
            .compositingGroup()
            .accessibilityHidden(true)
        default:
            artwork.frame(width: side, height: side).accessibilityHidden(true)
        }
    }

    @MainActor private var artwork: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 24, y: size.height / 24)
            draw(in: &context)
        }
    }

    private func draw(in context: inout GraphicsContext) {
        var shape = Path()
        func line(_ coordinates: (CGFloat, CGFloat)...) {
            guard let first = coordinates.first else { return }
            shape.move(to: CGPoint(x: first.0, y: first.1))
            for (x, y) in coordinates.dropFirst() { shape.addLine(to: CGPoint(x: x, y: y)) }
        }
        switch self {
        case .module, .action, .microphoneOff: return
        case .recognize:
            for dx: CGFloat in [-1, 1] {
                for dy: CGFloat in [-1, 1] {
                    shape.move(to: .init(x: 12 + dx * 4, y: 12 + dy * 9))
                    shape.addQuadCurve(to: .init(x: 12 + dx * 9, y: 12 + dy * 4),
                                       control: .init(x: 12 + dx * 9, y: 12 + dy * 9))
                }
            }
            for y: CGFloat in [8, 12, 16] { line((7.5, y), (y == 16 ? 13 : 16.5, y)) }
        case .scroll:
            line((3, 6), (6.5, 2.5), (10, 6))
            line((6.5, 3), (6.5, 21))
            line((3, 18), (6.5, 21.5), (10, 18))
            for y: CGFloat in [6, 12, 18] { line((13, y), (21, y)) }
        case .save:
            line((12, 3), (12, 16.5))
            line((6.5, 11.5), (12, 17), (17.5, 11.5))
            line((3, 21), (21, 21))
        case .box:
            shape.addRoundedRect(in: .init(x: 2.5, y: 4.5, width: 19, height: 15), cornerSize: .init(width: 3, height: 3))
        case .oval:
            shape.addEllipse(in: .init(x: 2.5, y: 4.5, width: 19, height: 15))
        case .pencil:
            line((3, 21), (4.5, 15), (16.5, 3))
            shape.addQuadCurve(to: .init(x: 21, y: 7.5), control: .init(x: 21.5, y: 2.5))
            line((21, 7.5), (9, 19.5), (3, 21))
            line((13.5, 6), (18, 10.5))
        case .text:
            line((4.5, 7), (4.5, 4), (19.5, 4), (19.5, 7))
            line((12, 4), (12, 20))
            line((8, 20), (16, 20))
        case .number:
            shape.addEllipse(in: .init(x: 2.8, y: 2.8, width: 18.4, height: 18.4))
            line((9.5, 10), (12.5, 7.5), (12.5, 16.5))
            line((10, 16.5), (15, 16.5))
        case .mosaic:
            for row in 0..<3 {
                for column in 0..<3 {
                    let tile = Path(roundedRect: .init(x: 3.5 + 6.25 * CGFloat(column), y: 3.5 + 6.25 * CGFloat(row),
                                                      width: 4.5, height: 4.5), cornerRadius: 0.9)
                    context.opacity = (row + column).isMultiple(of: 2) ? 1 : 0.4
                    context.fill(tile, with: .foreground)
                }
            }
            return
        case .marker:
            line((8, 11), (16, 3), (21, 8), (13, 16), (8, 11))
            line((9, 12), (5, 16), (11, 16), (12, 15))
            line((3, 21), (20, 21))
        case .speaker, .speakerOff:
            line((3, 9), (7, 9), (12, 5), (12, 19), (7, 15), (3, 15), (3, 9))
            if self == .speaker {
                shape.move(to: .init(x: 15.8, y: 8.6))
                shape.addQuadCurve(to: .init(x: 15.8, y: 15.4), control: .init(x: 18.3, y: 12))
                shape.move(to: .init(x: 19, y: 6))
                shape.addQuadCurve(to: .init(x: 19, y: 18), control: .init(x: 23.6, y: 12))
            }
        case .pointer, .click:
            line((7, 6), (12, 21), (14.5, 14.5), (21, 12), (7, 6))
            line((14.5, 14.5), (20, 20))
            if self == .click {
                line((2, 10), (4, 9))
                line((2, 3), (4, 4))
                line((11, 2), (10, 4))
            }
        }
        context.stroke(shape, with: .foreground, style: .init(lineWidth: 1.95, lineCap: .round, lineJoin: .round))
    }
}
