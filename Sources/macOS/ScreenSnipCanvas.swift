import AppKit

enum SnipTool: String, CaseIterable {
    case box = "矩形", oval = "椭圆", arrow = "箭头", pencil = "画笔", text = "文字"
    case number = "序号", mask = "马赛克", marker = "高亮"
    var icon: String {
        switch self {
        case .box: "rectangle"
        case .oval: "oval"
        case .arrow: "arrow.up.right"
        case .pencil: "pencil.tip"
        case .text: "t.square"
        case .number: "1.circle"
        case .mask: "checkerboard.rectangle"
        case .marker: "highlighter"
        }
    }
}

struct SnipMark {
    var tool: SnipTool
    var start: CGPoint
    var end: CGPoint
    var trace: [CGPoint] = []
    var text = ""

    var box: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(start.x-end.x), height: abs(start.y-end.y))
    }
    var bounds: CGRect {
        switch tool {
        case .text: return CGRect(origin: start, size: (text as NSString).size(withAttributes: attributes))
        case .number: return CGRect(x: start.x - 13, y: start.y - 13, width: 26, height: 26)
        case .pencil: return trace.reduce(box) { $0.union(CGRect(origin: $1, size: CGSize(width: 1, height: 1))) }
        default: return box
        }
    }
    var attributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: NSColor.white,
         .backgroundColor: NSColor.black.withAlphaComponent(0.72)]
    }
    mutating func move(x: CGFloat, y: CGFloat) {
        let transform = CGAffineTransform(translationX: x, y: y)
        start = start.applying(transform)
        end = end.applying(transform)
        trace = trace.map { $0.applying(transform) }
    }

    func draw(photo: CGImage, in area: CGRect) {
        let red = NSColor(srgbRed: 0.99, green: 0.2, blue: 0.21, alpha: 1)
        red.set()
        let path = NSBezierPath()
        path.lineWidth = 3
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        switch tool {
        case .box: path.appendRoundedRect(box, xRadius: 4, yRadius: 4)
        case .oval: path.appendOval(in: box)
        case .arrow:
            let angle = atan2(end.y - start.y, end.x - start.x)
            let size = min(17, hypot(end.x - start.x, end.y - start.y) * 0.5)
            path.move(to: start)
            path.line(to: CGPoint(x: end.x - cos(angle) * size * 0.6, y: end.y - sin(angle) * size * 0.6))
            let head = NSBezierPath()
            head.move(to: end)
            for delta in [-0.43, 0.43] {
                head.line(to: CGPoint(x: end.x - cos(angle + delta) * size, y: end.y - sin(angle + delta) * size))
            }
            head.close()
            head.fill()
        case .pencil:
            path.move(to: start)
            trace.forEach { path.line(to: $0) }
            path.line(to: end)
        case .text:
            (text as NSString).draw(at: start, withAttributes: attributes)
        case .number:
            NSBezierPath(ovalIn: bounds).fill()
            let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .bold),
                                                       .foregroundColor: NSColor.white]
            let size = (text as NSString).size(withAttributes: style)
            (text as NSString).draw(at: CGPoint(x: start.x - size.width/2, y: start.y - size.height/2), withAttributes: style)
        case .marker:
            NSColor.systemYellow.withAlphaComponent(0.42).setFill()
            box.fill()
        case .mask:
            guard !box.isEmpty else { return }
            let rect = box.snipPixels(in: area.size, image: photo)
            guard let clipped = photo.cropping(to: rect),
                  let tiny = try? SnipImage.context(width: max(1, Int(box.width / 10)), height: max(1, Int(box.height / 10)))
            else { NSColor.black.setFill(); box.fill(); return }
            tiny.interpolationQuality = .high
            tiny.draw(clipped, in: CGRect(x: 0, y: 0, width: tiny.width, height: tiny.height))
            if let mask = tiny.makeImage() { mask.snipDraw(box, interpolation: .none) }
            else { NSColor.black.setFill(); box.fill() }
        }
        path.stroke()
    }
}

extension CGImage {
    func snipDraw(_ rect: CGRect, interpolation: CGInterpolationQuality = .default) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.interpolationQuality = interpolation
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(self, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }
}

@MainActor
final class SnipCanvas: NSView, NSTextFieldDelegate {
    weak var session: SnipSession?
    let photo: CGImage
    let windows: [CGRect]
    var selection: CGRect? {
        didSet { if oldValue != selection { session?.invalidateSelectionText() } }
    }
    var isLong = false
    private var hover: CGRect?
    private var point: CGPoint?
    private var oldRect: CGRect?
    private var resizing: Int?
    private var selected: Int?
    private var moving: SnipMark?
    private var marks = [SnipMark]() {
        didSet { session?.invalidateSelectionText() }
    }
    private var drawing: SnipMark?
    private var history = [[SnipMark]]()
    private var editing: NSTextField?
    private var editingIndex: Int?
    private var cursorPoint: CGPoint?
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(photo: CGImage, size: CGSize, windows: [CGRect]) {
        self.photo = photo
        self.windows = windows
        super.init(frame: CGRect(origin: .zero, size: size))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    func reset() {
        editing?.removeFromSuperview()
        editing = nil
        editingIndex = nil
        selection = nil
        selected = nil
        hover = nil
        drawing = nil
        history.removeAll()
        marks.removeAll()
        needsDisplay = true
    }

    func undo() {
        commitText()
        if let snapshot = history.popLast() { marks = snapshot }
        selected = nil
        needsDisplay = true
    }

    private func snapshot() {
        history.append(marks)
        if history.count > 80 { history.removeFirst() }
    }

    func commitText() {
        guard let field = editing else { return }
        editing = nil
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty {
            snapshot()
            if let i = editingIndex { marks[i].text = value }
            else { marks.append(SnipMark(tool: .text, start: field.frame.origin, end: field.frame.origin, text: value)) }
        }
        editingIndex = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ obj: Notification) { commitText() }

    private func startText(at location: CGPoint, index: Int? = nil) {
        session?.invalidateSelectionText()
        let field = NSTextField(string: index.map { marks[$0].text } ?? "")
        field.frame = CGRect(origin: location, size: CGSize(width: min(420, max(90, (selection ?? bounds).maxX-location.x)), height: 28))
        field.font = NSFont.systemFont(ofSize: 18, weight: .semibold)
        field.focusRingType = .none
        field.placeholderString = "输入文字"
        editing = field
        editingIndex = index
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
    }

    private func handles(_ rect: CGRect) -> [CGPoint] {
        let x = rect.minX, y = rect.minY, a = rect.maxX, b = rect.maxY
        return [CGPoint(x:x,y:y), CGPoint(x:rect.midX,y:y), CGPoint(x:a,y:y), CGPoint(x:a,y:rect.midY),
                CGPoint(x:a,y:b), CGPoint(x:rect.midX,y:b), CGPoint(x:x,y:b), CGPoint(x:x,y:rect.midY)]
    }

    private func handle(at point: CGPoint) -> Int? {
        guard let selection else { return nil }
        return handles(selection).firstIndex { hypot($0.x-point.x, $0.y-point.y) < 7 }
    }

    private func hitMark(_ point: CGPoint) -> Int? {
        marks.indices.reversed().first { i in
            let m = marks[i]
            if [.box, .oval].contains(m.tool) && m.box.insetBy(dx: 6, dy: 6).contains(point) { return false }
            return m.bounds.insetBy(dx: -4, dy: -4).contains(point)
        }
    }

    private func local(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(bounds.width, max(0,p.x.rounded())), y: min(bounds.height, max(0,p.y.rounded())))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = local(event)
        // The canvas tracking area also receives movement above the hosted bars.
        // Avoid painting the magnifier or setting a crosshair over their controls.
        if subviews.contains(where: { !$0.isHidden && $0 !== editing && !($0 is SnipHint.Bubble) && $0.frame.contains(p) }) {
            if cursorPoint != nil || hover != nil {
                cursorPoint = nil
                hover = nil
                needsDisplay = true
            }
            if let container = superview {
                let hit = hitTest(container.convert(event.locationInWindow, from: nil))
                (hit is SnipGrip.Handle ? NSCursor.openHand : NSCursor.arrow).set()
            } else { NSCursor.arrow.set() }
            return
        }
        if selection == nil {
            let next = windows.first { $0.contains(p) } ?? bounds
            if next != hover {
                hover = next
                needsDisplay = true
            } else {
                // Repaint the moving loupe, not a full Retina screen for each mouse move.
                if let previous = cursorPoint { setNeedsDisplay(loupeRect(previous).insetBy(dx: -2, dy: -2)) }
                setNeedsDisplay(loupeRect(p).insetBy(dx: -2, dy: -2))
            }
            cursorPoint = p
        }
        if let i = handle(at: p) {
            (i == 1 || i == 5 ? NSCursor.resizeUpDown : i == 3 || i == 7 ? .resizeLeftRight : .crosshair).set()
        } else if selection?.contains(p) == true && session?.tool == nil { NSCursor.openHand.set() }
        else { NSCursor.crosshair.set() }
    }

    override func mouseExited(with event: NSEvent) {
        cursorPoint = nil
        hover = nil
        needsDisplay = true
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let session, !session.busy else { return }
        commitText()
        window?.makeFirstResponder(self)
        let p = local(event)
        if event.clickCount == 2, selection?.contains(p) == true, session.mode == .still, session.tool == nil {
            if let i = hitMark(p), marks[i].tool == .text { startText(at: marks[i].start, index: i) }
            else { session.copy() }
            return
        }
        session.focus(self)
        selected = nil
        point = p
        resizing = handle(at: p)
        oldRect = selection
        moving = nil
        if resizing != nil { return }
        if selection?.contains(p) == true {
            if let tool = session.tool, session.mode == .still {
                if tool == .text { point = nil; startText(at: p); return }
                drawing = SnipMark(tool: tool, start: p, end: p)
                if tool == .number { drawing?.text = "\(1 + marks.filter { $0.tool == .number }.count)" }
            } else if let i = hitMark(p), session.mode == .still {
                selected = i
                snapshot()
                moving = marks[i]
            }
        } else {
            oldRect = nil
            selection = nil
            hover = windows.first { $0.contains(p) } ?? bounds
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = point else { return }
        let p = local(event)
        let dx = p.x - start.x, dy = p.y - start.y
        if let selected, var mark = moving {
            mark.move(x: dx, y: dy)
            marks[selected] = mark
        } else if drawing != nil {
            drawing?.end = p
            if drawing?.tool == .pencil { drawing?.trace.append(p) }
        } else if let rect = oldRect {
            if let i = resizing {
                var x = rect.minX, y = rect.minY, a = rect.maxX, b = rect.maxY
                if [0,6,7].contains(i) { x = min(p.x, a-4) }
                if [2,3,4].contains(i) { a = max(p.x, x+4) }
                if [0,1,2].contains(i) { y = min(p.y, b-4) }
                if [4,5,6].contains(i) { b = max(p.y, y+4) }
                selection = CGRect(x:x,y:y,width:a-x,height:b-y).intersection(bounds)
            } else { selection = rect.offsetBy(dx: dx, dy: dy).snipClamped(to: bounds) }
        } else {
            selection = CGRect(x: min(start.x,p.x), y: min(start.y,p.y), width: abs(dx), height: abs(dy))
            cursorPoint = p
        }
        needsDisplay = true
        if drawing == nil && moving == nil { session?.positionTools(dragging: true) }
    }

    override func mouseUp(with event: NSEvent) {
        guard point != nil else { return }
        if let drawing, drawing.tool == .number || max(drawing.box.width,drawing.box.height) > 1 || drawing.trace.count > 1 {
            snapshot()
            marks.append(drawing)
        }
        if (selection?.width ?? 0) < 3 || (selection?.height ?? 0) < 3 {
            selection = hover ?? bounds
        }
        point = nil
        drawing = nil
        moving = nil
        cursorPoint = nil
        resizing = nil
        needsDisplay = true
        session?.positionTools()
        session?.prepareSelectionText()
    }

    override func scrollWheel(with event: NSEvent) {
        if !isLong, let session, session.mode == .scroll, !session.busy, selection?.contains(local(event)) == true,
           abs(event.scrollingDeltaY) > 0 {
            session.startScroll(automatic: false)
        } else { super.scrollWheel(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if session?.recognizing == true { session?.cancelRecognition(); return }
        commitText()
        if session?.tool != nil { session?.tool = nil }
        else if selection != nil && !isLong { reset(); session?.positionTools() }
        else { session?.cancel() }
    }

    override func keyDown(with event: NSEvent) {
        guard let session else { return }
        if session.recognizing {
            if event.keyCode == 53 { session.cancelRecognition() }
            return
        }
        let command = event.modifierFlags.contains(.command)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if command {
            switch key {
            case "a":
                session.focus(self)
                selection = bounds
                needsDisplay = true
                session.positionTools()
                session.prepareSelectionText()
            case "c": session.copy()
            case "s": session.save()
            case "z": undo()
            default: super.keyDown(with: event)
            }
            return
        }
        switch event.keyCode {
        case 53:
            if editing != nil { editing?.stringValue = ""; commitText() }
            else if session.tool != nil { session.tool = nil; selected = nil; needsDisplay = true }
            else { session.cancel() }
        case 36, 76: session.confirm()
        case 18, 19, 20:
            if !isLong { session.change(event.keyCode == 18 ? .still : event.keyCode == 19 ? .scroll : .record) }
        case 51, 117:
            if let selected { snapshot(); marks.remove(at: selected); self.selected = nil; needsDisplay = true }
            else { undo() }
        case 123...126:
            guard let rect = selection else { return }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let delta = [(-step,0.0),(step,0.0),(0.0,step),(0.0,-step)][Int(event.keyCode)-123]
            selection = rect.offsetBy(dx: delta.0, dy: delta.1).snipClamped(to: bounds)
            needsDisplay = true
            session.positionTools()
            session.prepareSelectionText()
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if editing == nil, event.modifierFlags.contains(.command),
           ["a","s","z","c"].contains(event.charactersIgnoringModifiers?.lowercased() ?? "") {
            keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func artwork() {
        guard let selection else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: selection).addClip()
        for (i, mark) in marks.enumerated() where i != editingIndex { mark.draw(photo: photo, in: bounds) }
        drawing?.draw(photo: photo, in: bounds)
        NSGraphicsContext.restoreGraphicsState()
    }

    // Only speculate on an unmodified, bounded crop of the frozen frame.
    // Never commit a text field, flatten marks, or read the live screen here.
    func recognitionCrop() -> CGImage? {
        guard let selection, !isLong, marks.isEmpty, drawing == nil, editing == nil, point == nil else { return nil }
        let pixels = selection.snipPixels(in: bounds.size, image: photo)
        guard pixels.width >= 32, pixels.height >= 12, pixels.height <= 1800,
              pixels.width * pixels.height <= 4_000_000 else { return nil }
        return photo.cropping(to: pixels)
    }

    func output() throws -> CGImage {
        commitText()
        guard let selection else { throw SnipError("请先框选要截取的区域。") }
        let pixels = selection.snipPixels(in: bounds.size, image: photo)
        guard let crop = photo.cropping(to: pixels) else { throw SnipError("选区无效。") }
        if marks.isEmpty { return crop }
        let c = try SnipImage.context(width: crop.width, height: crop.height)
        c.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        c.translateBy(x: -pixels.minX, y: pixels.maxY)
        c.scaleBy(x: CGFloat(photo.width) / bounds.width, y: -CGFloat(photo.height) / bounds.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        artwork()
        guard let image = c.makeImage() else { throw SnipError("无法渲染标注。") }
        return image
    }

    private func loupeRect(_ p: CGPoint) -> CGRect {
        CGRect(x: p.x + (p.x+133 < bounds.width ? 18 : -126),
               y: p.y + (p.y+112 < bounds.height ? 18 : -103), width: 108, height: 84)
    }

    override func draw(_ dirtyRect: NSRect) {
        photo.snipDraw(bounds)
        let rect = selection ?? hover
        NSGraphicsContext.saveGraphicsState()
        let shade = NSBezierPath(rect: bounds)
        if let rect { shade.appendRect(rect) }
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.42).setFill()
        shade.fill()
        NSGraphicsContext.restoreGraphicsState()
        if session?.mode == .still { artwork() }
        guard let rect else { return }
        NSColor.systemBlue.setStroke()
        let outline = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        outline.lineWidth = 1.5
        outline.stroke()
        if let selected, marks.indices.contains(selected), session?.tool == nil {
            NSBezierPath(rect: marks[selected].bounds.insetBy(dx: -3, dy: -3)).stroke()
        }
        if selection != nil {
            for p in handles(rect) {
                let dot = NSBezierPath(ovalIn: CGRect(x: p.x-3.5, y: p.y-3.5, width: 7, height: 7))
                NSColor.white.setFill()
                dot.fill()
                dot.stroke()
            }
        }
        let pixels = rect.snipPixels(in: bounds.size, image: photo)
        let label = "\(Int(pixels.width)) × \(Int(pixels.height))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                                                        .foregroundColor: NSColor.white]
        let size = label.size(withAttributes: attributes)
        let tag = CGRect(x: rect.minX, y: rect.minY > 28 ? rect.minY - 26 : rect.minY + 7,
                         width: size.width + 14, height: 21).snipClamped(to: bounds)
        NSColor.black.withAlphaComponent(0.74).setFill()
        NSBezierPath(roundedRect: tag, xRadius: 5, yRadius: 5).fill()
        label.draw(at: CGPoint(x: tag.minX+7, y: tag.minY+3), withAttributes: attributes)
        if let p = cursorPoint, selection == nil || (point != nil && oldRect == nil) {
            let focus = CGRect(x: p.x-9, y: p.y-7, width: 18, height: 14).snipClamped(to: bounds)
            let loupe = loupeRect(p)
            photo.cropping(to: focus.snipPixels(in: bounds.size, image: photo))?.snipDraw(loupe, interpolation: .none)
            NSColor.white.setStroke()
            NSBezierPath(rect: loupe).stroke()
            NSColor.systemBlue.setStroke()
            NSBezierPath(rect: CGRect(x: loupe.midX-3, y: loupe.midY-3, width: 6, height: 6)).stroke()
        }
    }
}
