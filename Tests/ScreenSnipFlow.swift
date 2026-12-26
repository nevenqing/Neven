import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import Vision

/// Synthetic fixtures only. Does not request screen or microphone access, register a
/// hotkey, change the user's clipboard or write to their application data.
@main
struct ScreenSnipFlow {
    static func expect(_ pass: Bool, _ message: String) throws {
        if !pass { throw SnipError(message) }
    }

    static func page(width: Int, height: Int, seed: Int = 0, repeating: Bool = false) throws -> CGImage {
        let c = try SnipImage.context(width: width, height: height)
        for i in 0..<height {
            for j in 0..<8 {
                let salt = repeating ? 0 : (i / 13) * 97
                let n = Double(((i+seed+1) * 179 + j * 63 + i * j * 91 + i * i * 7 + salt) % 251)/251
                c.setFillColor(red: n, green: 1-n, blue: n, alpha: 1)
                c.fill(CGRect(x: j*width/8, y: i, width: width/8, height: 1))
            }
        }
        return c.makeImage()!
    }

    static func testStitch() throws {
        let image = try page(width: 400, height: 1200)
        func slice(_ y: Int) -> CGImage {
            image.cropping(to: CGRect(x: 0, y: y, width: 400, height: 600))!
        }
        let s = try SnipStitch(first: slice(0))
        try expect(try s.append(slice(0)) == .stationary, "重复帧")
        for (y, step) in [(130,130),(310,180),(340,30),(600,260)] {
            let result = try s.append(slice(y))
            try expect(result == .added(step), "匹配 \(step) 失败 \(result)")
        }
        let result = try s.render()
        try expect(result.height == 1200 && s.frames == 5, "拼接高度")
        let before = try SnipImage.png(image), after = try SnipImage.png(result)
        try expect(before == after, "拼接像素不一致")
        func fixed(_ y: Int) throws -> CGImage {
            let c = try SnipImage.context(width: 400, height: 600)
            c.draw(slice(y), in: CGRect(x: 0, y: 0, width: 400, height: 600))
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            for edge in [0,570] { c.fill(CGRect(x: 0, y: edge, width: 400, height: 30)) }
            return c.makeImage()!
        }
        let fixedBars = try SnipStitch(first: fixed(0))
        try expect(try fixedBars.append(fixed(135)) == .added(135), "固定栏干扰匹配")
        try expect(try fixedBars.render().height == 735, "固定栏重复")
        let repeating = try page(width: 400, height: 900, repeating: true)
        let repeated = try SnipStitch(first: repeating.cropping(to: CGRect(x: 0, y: 0, width: 400, height: 600))!)
        let ambiguous = repeating.cropping(to: CGRect(x: 0, y: 260, width: 400, height: 600))!
        try expect(try repeated.append(ambiguous) == .noMatch && repeated.height == 600, "重复纹理不应丢失一段")
        let other = try page(width: 400, height: 600, seed: 90)
        try expect(try s.append(other) == .noMatch, "错误匹配")
        try expect(try s.render(maxWidth: 100).height == 300, "拼接预览")
        let clipped = CGRect(x: 20, y: 15, width: 50, height: 75).snipPixels(in: CGSize(width: 200,height: 600), image: image)
        try expect(clipped == CGRect(x: 40, y: 30, width: 100, height: 150), "Retina 坐标")
        print("PASS scroll, duplicate, mismatch, pixel equality, scale")
    }

    static func testClock() throws {
        var clock = SnipTimebase()
        func t(_ seconds: Int64) -> CMTime { CMTime(value: seconds, timescale: 1) }
        clock.start(t(80))
        clock.pause(t(83))
        try expect(clock.position(t(90)) == t(3), "暂停期间计时错误")
        clock.resume(t(92))
        try expect(clock.position(t(96)) == t(7), "继续后计时错误")
        clock.pause(t(97))
        clock.resume(t(100))
        try expect(clock.position(t(105)) == t(13), "多次暂停计时错误")
        var options = SnipMovieOptions(gif: true, systemAudio: true, microphone: true)
        try expect(!options.capturesSystem && !options.capturesMic, "GIF 不应采集音频")
        options.gif = false
        try expect(options.capturesSystem && options.capturesMic, "MP4 未恢复音频设置")
        print("PASS pause, resume, MP4/GIF audio isolation")
    }

    static func testVideo(in folder: URL) async throws {
        let file = folder.appendingPathComponent("test.mp4")
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
        writer.add(input)
        try expect(writer.startWriting(), "创建测试片段失败")
        writer.startSession(atSourceTime: .zero)
        for i in 0..<60 {
            while !input.isReadyForMoreMediaData {
                try expect(writer.status == .writing, "测试编码失败")
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixel: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil,adapter.pixelBufferPool!, &pixel)
            let buffer = pixel!
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(i*3), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            try expect(adapter.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: 30)), "写入帧失败")
        }
        input.markAsFinished()
        await writer.finishWriting()
        try expect(writer.status == .completed, "未完成测试片段")
        let gif = folder.appendingPathComponent("test.gif"), mp4 = folder.appendingPathComponent("crop.mp4")
        let range = CMTimeRange(start: CMTime(value: 1, timescale: 2), duration: CMTime(value: 1, timescale: 1))
        var steps = [Double]()
        try SnipExport.gif(file, range: range, to: gif) { steps.append($0) }
        try expect(steps.first == 0 && steps.last == 1 && steps == steps.sorted(), "GIF 导出进度应单调递增")
        let source = CGImageSourceCreateWithURL(gif as CFURL, nil)!
        let props = CGImageSourceCopyProperties(source, nil) as? [String: Any]
        let settings = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
        try expect(CGImageSourceGetCount(source) == 15 && settings?[kCGImagePropertyGIFLoopCount as String] as? Int == 0, "GIF 帧数或循环错误")
        try await SnipExport.movie(file, range: range, to: mp4)
        let length = try await AVURLAsset(url: mp4).load(.duration).seconds
        try expect(abs(length - 1) < 0.05, "视频裁剪长度错误 \(length)")
        print("PASS H.264, GIF 15 frames loop, MP4 1-second trim")
    }

    @MainActor static func testCanvas(in folder: URL) throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -1440, y: -90, width: 1440, height: 880)
        let size = CGSize(width: 374, height: 110)
        for frame in [CGRect(x: -1300, y: 200, width: 590, height: 300),
                      CGRect(x: -1100, y: -80, width: 250, height: 840),
                      CGRect(x: -380, y: -80, width: 350, height: 840)] {
            let hud = SnipSession.controlFrame(size: size, selection: frame, in: screen)
            try expect(screen.contains(hud) && hud.intersection(frame).isEmpty, "多屏控制条遮挡选区")
        }
        let session = SnipSession {}
        let image = try page(width: 400, height: 600)
        let canvas = SnipCanvas(photo: image, size: CGSize(width: 200, height: 300), windows: [])
        canvas.session = session
        session.focus(canvas)
        canvas.selection = CGRect(x: 20, y: 30, width: 80, height: 70)
        let output = try canvas.output()
        try expect(output.width == 160 && output.height == 140, "选区导出错误")
        try expect(SnipMode.allCases.map(\.rawValue) == ["截图", "滚动截图", "录屏"], "顶部模式错误")
        for mode in SnipMode.allCases {
            session.change(mode)
            try expect(canvas.selection?.minX == 20, "切换丢失选区")
            let view = NSHostingView(rootView: SnipToolsBar(session: session))
            let size = view.fittingSize
            try expect(size.width > 100 && size.width < (mode == .still ? 710 : 600) && size.height > 30, "工具栏布局错误 \(size)")
            print(mode.rawValue, size)
        }
        session.change(.still)
        let window = SnipPanel(frame: canvas.bounds)
        window.contentView = canvas
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil),
                               modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        let original = try SnipImage.png(output)
        for item in SnipTool.allCases where item != .text {
            session.tool = item
            canvas.mouseDown(with: mouse(.leftMouseDown, 35, 45))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, 79, 84))
            canvas.mouseUp(with: mouse(.leftMouseUp, 79, 84))
            try expect(try SnipImage.png(canvas.output()) != original, "标注未导出 " + item.rawValue)
            canvas.undo()
            try expect(try SnipImage.png(canvas.output()) == original, "撤销失败")
        }
        for (key, mode) in [(UInt16(20),SnipMode.record), (UInt16(19),.scroll), (UInt16(18),.still)] {
            let keyEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                            keyCode: key)!
            canvas.keyDown(with: keyEvent)
            try expect(session.mode == mode && canvas.selection?.width == 80, "快捷切换模式丢失选区")
        }
        window.contentView = nil
        session.cancel()
        print("PASS selection, controls and mode switching")
    }

    @MainActor static func testRecognition() async throws {
        typealias Part = SnipImage.Fragment
        let parts = [
            Part(text: "第三行", box: CGRect(x: 10, y: 100, width: 65, height: 18)),
            Part(text: "2026", box: CGRect(x: 155, y: 48, width: 47, height: 20)),
            Part(text: "NowDot", box: CGRect(x: 56, y: 9, width: 72, height: 21)),
            Part(text: "测试", box: CGRect(x: 10, y: 12, width: 40, height: 18)),
            Part(text: "年份", box: CGRect(x: 10, y: 50, width: 40, height: 18))
        ]
        try expect(SnipImage.readingOrder(parts) == "测试 NowDot\n年份\t2026\n第三行", "文字行序或列间距错误")
        func fixture(height: Int, dark: Bool, lines: [(Int, String)]) throws -> CGImage {
            let c = try SnipImage.context(width: 820, height: height)
            c.setFillColor(CGColor(gray: dark ? 0.1 : 1, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: 820, height: height))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            for (y, line) in lines {
                (line as NSString).draw(at: CGPoint(x: 28, y: height - y - 18),
                    withAttributes: [.font: NSFont.systemFont(ofSize: height < 300 ? 16 : 29),
                                     .foregroundColor: dark ? NSColor.white : NSColor.black])
            }
            return c.makeImage()!
        }
        let small = try fixture(height: 124, dark: false, lines: [(20,"截图识别 2026"),(70,"Hello World 9825")])
        let normal = try fixture(height: 680, dark: false, lines: [(70, "日程 2026")])
        let line = SnipTextReader.Line(text: "日程", boundingBox: CGRect(x: 0.1, y: 0.45, width: 0.4, height: 0.1))
        var widths = [Int]()
        _ = try SnipImage.recognize(normal) { image in
            widths.append(image.width)
            return widths.count == 1 ? [] : [line]
        }
        try expect(widths == [820, 1640], "普通截图应先用原图，未检出才放大")
        let corrected = try SnipImage.recognize(normal) { image in
            if image.width == 820 { return [.init(text: "错", boundingBox: line.boundingBox, confidence: 0.4)] }
            return [line]
        }
        try expect(corrected == "日程", "低置信度识别应采用放大后更可靠的结果")
        _ = try SnipImage.recognize(small) { image in
            try expect(image.width == 1640, "短小文本仍需放大")
            return [line]
        }
        let session = SnipSession {}
        let canvas = SnipCanvas(photo: normal, size: CGSize(width: 820, height: 680), windows: [])
        canvas.session = session
        session.focus(canvas)
        canvas.selection = CGRect(x: 30, y: 40, width: 480, height: 120)
        try expect(canvas.recognitionCrop()?.width == 480, "预识别范围错误")
        session.prepareSelectionText()
        let first = session.selectionRead
        session.prepareSelectionText()
        try expect(session.selectionRead == first, "同一选区不应重复提取")
        canvas.selection?.origin.x += 1
        try expect(session.selectionRead == nil && first?.isCancelled != false, "移动选区应丢弃旧结果")
        session.prepareSelectionText()
        session.change(.record)
        try expect(session.selectionRead == nil, "录屏模式不能持有截图文字")
        session.change(.still)
        canvas.isLong = true
        try expect(canvas.recognitionCrop() == nil, "长截图不应自动识别")
        session.cancel()
        try expect(session.selectionRead == nil, "结束后未清除预识别结果")
        let tool = URL(fileURLWithPath: CommandLine.arguments[1])
        let reader = SnipTextReader(recoveryTool: tool)
        let warmStart = ContinuousClock.now
        let cold = await reader.prepare()
        let prepared = ContinuousClock.now
        let smallText = try await reader.recognize(small)
        print("OCR prepare", warmStart.duration(to: prepared), "maintenance", cold,
              "first user crop", prepared.duration(to: .now))
        print("OCR small", smallText.debugDescription)
        try expect(smallText.contains("截图") && smallText.contains("2026") && smallText.contains("9825"), "小字识别失败")
        let long = try fixture(height: 3200, dark: true, lines: [(70,"开始记录 1267"),(1600,"中间位置 3496"),(3150,"最后一行 7654")])
        let preview = AsyncStream<String>.makeStream()
        let synthetic = try SnipImage.recognize(long, firstPage: { preview.continuation.yield($0) }) { _ in [line] }
        preview.continuation.finish()
        var previews: [String] = []
        for await text in preview.stream { previews.append(text) }
        try expect(previews == ["日程"] && synthetic == "日程\n日程", "长图应只预览首段，最终结果保留全文")
        let longText = try await reader.recognize(long)
        print("OCR long", longText.debugDescription)
        let numbers = longText.components(separatedBy: .newlines).map { $0.filter { $0.isASCII && $0.isNumber } }
        try expect(numbers == ["1267", "3496", "7654"], "长图分段丢行或重复")
        print("PASS Vision, mixed text, reading order and long capture")

        let failedModel = NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
        // A background failure must not disable later requests. A real read
        // also replaces the next keep-warm check without retaining the crop.
        let alreadyWarm = try await reader.refreshIfIdle()
        try expect(!alreadyWarm, "刚识别完成不应重复刷新")
        let transient = SnipTextReader { _, _ in throw failedModel }
        let keepChecking = await transient.prepare()
        try expect(!keepChecking, "预热失败后不应循环重试")
        var firstAttempt = true
        let fallback = SnipTextReader(recoveryTool: tool) { bitmap, request in
            if firstAttempt { firstAttempt = false; throw failedModel }
            try VNImageRequestHandler(cgImage: bitmap).perform([request])
        }
        let retried = try await fallback.recognize(long)
        print("OCR compatibility", retried.debugDescription)
        try expect(retried.filter { $0.isASCII && $0.isNumber } == "126734967654", "备用识别重复或缺行")
        var attempts = 0
        let failedRuntime = SnipTextReader(recoveryTool: tool) { _, _ in attempts += 1; throw failedModel }
        let oldPicker = UUID(), newPicker = UUID()
        await failedRuntime.prepareForPicker(oldPicker)
        await failedRuntime.endPicker(oldPicker)
        await failedRuntime.prepareForPicker(newPicker)
        await failedRuntime.endPicker(oldPicker)
        try await Task.sleep(for: .milliseconds(600))
        let standbyStart = ContinuousClock.now
        let recovered = try await failedRuntime.recognize(small)
        print("OCR prepared recovery", standbyStart.duration(to: .now))
        await failedRuntime.endPicker(newPicker)
        try expect(recovered.contains("截图") && recovered.contains("9825"), "独立进程未恢复文字识别")
        let isolated = try await failedRuntime.recognize(long)
        try expect(attempts == 2, "短时间内不应反复调用已经失效的引擎")
        print("OCR isolated", isolated.debugDescription)
        try expect(isolated.filter { $0.isASCII && $0.isNumber } == "126734967654", "独立进程未保留长图行序")
        do {
            _ = try await SnipTextReader { _, _ in throw failedModel }.recognize(small)
            try expect(false, "引擎持续失败时不应返回成功")
        } catch let error as SnipError {
            try expect(error.localizedDescription.contains("已保留选区"), "引擎错误未转换为可操作提示")
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await failedRuntime.recognize(small)
        }
        do {
            _ = try await cancelled.value
            try expect(false, "取消识别后仍有迟到结果")
        } catch is CancellationError {}
        let retry = try await reader.recognize(small)
        try expect(retry.contains("9825"), "取消后无法重新识别")
        do {
            _ = try await SnipTextReader(recoveryTool: tool) { _, _ in }.recognize(small)
            try expect(false, "空识别不应触发备用识别")
        } catch let error as SnipError {
            try expect(error.localizedDescription.contains("没有识别到文字"), "空识别与系统故障未区分")
        }
        print("PASS model retry, isolated recovery, cancellation and empty text")
    }

    @MainActor static func inspectIcons() throws {
        let icons: [SnipIcon] = SnipTool.allCases.map(\.icon) + [
            .action(.undo), .recognize, .action(.pin), .module(.task), .module(.bookmark), .module(.note),
            .save, .action(.close), .action(.check), .action(.grip)
        ] + SnipMode.allCases.map(\.icon) + [
            .speaker, .speakerOff, .action(.microphone), .microphoneOff, .click, .pointer
        ]
        for icon in icons {
            let renderer = ImageRenderer(content: icon.glyph(16).foregroundStyle(.black))
            renderer.scale = 2
            guard let image = renderer.cgImage else { throw SnipError("截图图标无法渲染") }
            let bitmap = NSBitmapImageRep(cgImage: image)
            var pixels = 0
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide where bitmap.colorAt(x: x, y: y)!.alphaComponent > 0.15 { pixels += 1 }
            }
            try expect(pixels > 12, "空白截图图标 \(icon)")
        }
        print("PASS \(icons.count) capture toolbar icons")
        guard let output = ProcessInfo.processInfo.environment["SNIP_ICON_PREVIEW"] else { return }
        let renderer = ImageRenderer(content: VStack(spacing: 0) {
            ForEach([false, true], id: \.self) { dark in
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(0..<((icons.count + 8) / 9), id: \.self) { row in
                        GridRow {
                            ForEach(0..<9, id: \.self) { col in
                                let i = 9 * row + col
                                if i < icons.count { icons[i].glyph(24).frame(width: 54, height: 54) }
                            }
                        }
                    }
                }
                .foregroundStyle(dark ? Color.white : Color.black)
                .padding(9).background(dark ? Color(white: 0.12) : Color.white)
            }
        })
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw SnipError("无法生成截图图标对照图") }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: output))
    }

    @MainActor static func testBars() throws {
        try inspectIcons()
        let safe = CGRect(x: -1440, y: 40, width: 1440, height: 810)
        let panelSize = CGSize(width: 372, height: 397)
        for x in [-1400, -600] {
            let rect = CGRect(x: x, y: 50, width: 500, height: 470)
            let frame = SnipTextPanel.placement(size: panelSize, anchor: rect, safe: safe)
            try expect(safe.contains(frame) && !rect.intersects(frame), "文字面板遮挡选区或越界")
        }
        try expect(safe.contains(SnipTextPanel.placement(size: panelSize, anchor: safe, safe: safe)), "全屏选区面板越界")
        let session = SnipSession {}
        let size = CGSize(width: 1000, height: 640)
        let panel = SnipPanel(frame: CGRect(origin: .zero, size: size))
        let canvas = SnipCanvas(photo: try page(width: 1000, height: 640), size: size, windows: [])
        panel.contentView = canvas
        canvas.session = session
        session.focus(canvas)
        let selection = CGRect(x: 180, y: 60, width: 510, height: 200)
        canvas.selection = selection
        session.positionTools()
        canvas.layoutSubtreeIfNeeded()
        func descendants(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(descendants) }
        let all = descendants(canvas)
        let hints = all.compactMap { $0 as? SnipHint.Anchor }
        let labels = Set(hints.map(\.text))
        try expect(labels.count == SnipTool.allCases.count + 10 && labels.isSuperset(of: ["提取文字", "存入任务", "存入收藏", "存入笔记", "完成并复制 ↩"]), "图标提示不全")
        let buttons = hints.filter { $0.text != "拖动工具栏" }
        let frames = buttons.map { $0.convert($0.bounds, to: canvas) }.sorted { $0.midX < $1.midX }
        try expect(frames.allSatisfy { $0.width >= 36 && $0.height >= 32 }, "截图按钮点击区过小")
        let gaps = zip(frames, frames.dropFirst()).map { $1.midX - $0.midX }
        try expect(gaps.allSatisfy { $0 >= 36 } && gaps.filter { $0 >= 46 }.count == 3, "工具栏分组间距错误")
        for hint in hints {
            try expect(hint.bounds.width >= 16 && hint.bounds.height >= 20, "提示区域过小")
            panel.showHint(from: hint)
            let tip = canvas.subviews.last as? SnipHint.Bubble
            try expect(tip.map { canvas.bounds.contains($0.frame) } == true, "提示超出屏幕")
            panel.dismissHint()
        }
        guard let grip = all.compactMap({ $0 as? SnipGrip.Handle }).first,
              let bar = canvas.subviews.first else { throw SnipError("缺少拖动把手") }
        let start = grip.convert(CGPoint(x: grip.bounds.midX, y: grip.bounds.midY), to: nil)
        let before = bar.frame
        func mouse(_ type: NSEvent.EventType, _ dx: CGFloat, _ dy: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: start.x + dx, y: start.y + dy),
                modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        try expect(canvas.hitTest(start) === grip, "工具栏把手无法命中")
        grip.mouseDown(with: mouse(.leftMouseDown, 0, 0))
        grip.mouseDragged(with: mouse(.leftMouseDragged, 42, -75))
        grip.mouseUp(with: mouse(.leftMouseUp, 42, -75))
        session.positionTools()
        try expect(bar.frame == before.offsetBy(dx: 42, dy: 75) && canvas.selection == selection, "拖动工具栏改变了选区或位置回跳")
        grip.mouseDown(with: mouse(.leftMouseDown, 42, -75))
        grip.mouseDragged(with: mouse(.leftMouseDragged, 1400, -900))
        grip.mouseUp(with: mouse(.leftMouseUp, 1400, -900))
        try expect(canvas.bounds.contains(bar.frame), "拖动越界")
        for hint in hints {
            panel.showHint(from: hint)
            let tip = canvas.subviews.last as? SnipHint.Bubble
            try expect(tip.map { canvas.bounds.contains($0.frame) && $0.frame.maxY < bar.frame.minY } == true, "屏幕下缘提示未上移")
            panel.dismissHint()
        }
        session.cancel()
        panel.contentView = nil
        print("PASS toolbar drag, selection, \(hints.count) hover hints")
    }

    @MainActor static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try testStitch()
            try testClock()
            try testCanvas(in: folder)
            try testBars()
            try await testRecognition()
            try await testVideo(in: folder)
        } catch {
            print("FAILED", error.localizedDescription)
            exit(1)
        }
    }
}
