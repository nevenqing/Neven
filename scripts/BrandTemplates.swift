import SwiftUI

/// Render named watch assets from the same paths as the app and menu bar.
@main
struct BrandTemplates {
    @MainActor static func main() throws {
        let root = URL(fileURLWithPath: "iOS/NevenSymbols.xcassets")
        let write = CommandLine.arguments.contains("--write")
        let names = ["BracketMonogram", "BracketSignature"] + WatchFaceMask.allCases.map(\.rawValue)
        for name in names {
            let mask = WatchFaceMask(rawValue: name)
            let folder = root.appendingPathComponent(name + ".imageset")
            for scale in 1...3 {
                let side = (name == "BracketMonogram" ? 20 : 42) * scale
                let rect = CGRect(x: 0, y: 0, width: side, height: side)
                let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.translateBy(x: 0, y: CGFloat(side))
                ctx.scaleBy(x: 1, y: -1)
                if let mask {
                    let unit = CGFloat(side) / 24
                    ctx.scaleBy(x: unit, y: unit)
                    mask.source.draw(in: ctx, ink: CGColor(gray: 1, alpha: 1))
                } else {
                    BrandMarkArt.draw(in: ctx, rect: rect, dark: true, template: name == "BracketMonogram")
                }
                let image = NSBitmapImageRep(cgImage: ctx.makeImage()!)
                let file = folder.appendingPathComponent("mark\(scale).png")
                if write {
                    try image.representation(using: .png, properties: [:])!.write(to: file, options: .atomic)
                } else {
                    let existing = NSBitmapImageRep(data: try Data(contentsOf: file))!
                    precondition(existing.pixelsWide == side && existing.pixelsHigh == side)
                    for y in 0..<side {
                        for x in 0..<side {
                            let a = existing.colorAt(x: x, y: y)!
                            let b = image.colorAt(x: x, y: y)!
                            precondition(abs(a.alphaComponent - b.alphaComponent) < 0.02 &&
                                         abs(a.redComponent * a.alphaComponent - b.redComponent * b.alphaComponent) < 0.02 &&
                                         abs(a.greenComponent * a.alphaComponent - b.greenComponent * b.alphaComponent) < 0.02 &&
                                         abs(a.blueComponent * a.alphaComponent - b.blueComponent * b.alphaComponent) < 0.02,
                                         "Regenerate \(name) with scripts/test-icons.zsh --write")
                        }
                    }
                }
            }
        }
        print("PASS watch brand, day, pause and microphone at 1x, 2x and 3x")
        try gallery()
    }

    @MainActor static func gallery() throws {
        let icons = NevenActionIcon.allCases
        let columns = 12
        let rows = (icons.count + columns - 1) / columns
        let modules = ["Note", "Task", "Bookmark", "Diary"].flatMap { ["Neven" + $0, "Neven" + $0 + "Selected"] }
        let art = modules.map { NSImage(contentsOfFile: "macOS/Brand/" + $0 + ".png")! }
        for image in art { image.isTemplate = true }
        func sheet(_ dark: Bool) -> some View {
            VStack(spacing: 6) {
                HStack(spacing: 12) {
                    BrandMark().frame(width: 36, height: 36)
                    AIEyeGlyph(size: 24)
                    ForEach(art.indices, id: \.self) { index in
                        Image(nsImage: art[index]).renderingMode(.template).resizable().frame(width: 22, height: 22)
                            .foregroundStyle(index.isMultiple(of: 2) ? Color.primary : Color.accentColor)
                    }
                }.frame(height: 44)
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<columns, id: \.self) { column in
                            let i = row * columns + column
                            if i < icons.count {
                                icons[i].image(dark ? 18 : 22).frame(width: 36, height: 30)
                            } else { Color.clear.frame(width: 36, height: 30) }
                        }
                    }
                }
            }
            .foregroundStyle(Color.primary).padding(12)
            .background(dark ? Color(white: 0.12) : Color.white)
            .environment(\.colorScheme, dark ? .dark : .light)
        }
        let renderer = ImageRenderer(content: VStack(spacing: 0) { sheet(false); sheet(true) })
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        if let destination = ProcessInfo.processInfo.environment["ICON_PREVIEW"] {
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            try data.write(to: URL(fileURLWithPath: destination))
        }
        for icon in icons {
            for size in [14, 16, 18, 22, 28] {
                let template = icon.template(size)
                precondition(template.isTemplate && template === icon.template(size))
                let bitmap = NSBitmapImageRep(cgImage: template.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
                var pixels = 0
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide where bitmap.colorAt(x: x, y: y)!.alphaComponent > 0.15 {
                        precondition(min(x,y) > 0 && x + 1 < bitmap.pixelsWide && y + 1 < bitmap.pixelsHigh,
                                     "Clipped: " + icon.rawValue)
                        pixels += 1
                    }
                }
                precondition(pixels > size, "Empty: " + icon.rawValue)
            }
        }
        print("PASS \(icons.count) actions × 5 sizes, 4 module pairs, light and dark")
    }
}
