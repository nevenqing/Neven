import AppKit
import CoreML
import CoreText
import ScreenCaptureKit
import Vision

struct SnipError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension CGRect {
    /// Selection and ScreenCaptureKit coordinates are display-local, in points, top left first.
    func snipPixels(in size: CGSize, image: CGImage) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        return applying(CGAffineTransform(scaleX: CGFloat(image.width) / size.width,
                                         y: CGFloat(image.height) / size.height))
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    func snipClamped(to area: CGRect) -> CGRect {
        let w = min(width, area.width), h = min(height, area.height)
        return CGRect(x: max(area.minX, min(minX, area.maxX - w)),
                      y: max(area.minY, min(minY, area.maxY - h)), width: w, height: h)
    }
}

struct SnipSource {
    let display: SCDisplay
    let area: CGRect
    let scale: CGFloat
    let filter: SCContentFilter

    init(display: SCDisplay, area: CGRect, scale: CGFloat, filter override: SCContentFilter? = nil) {
        self.display = display
        self.area = area
        self.scale = scale
        filter = override ?? SCContentFilter(display: display, excludingWindows: [])
        if #available(macOS 14.2, *) { filter.includeMenuBar = true }
    }

    func configuration() -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.sourceRect = area
        config.width = max(2, Int((area.width * scale).rounded()))
        config.height = max(2, Int((area.height * scale).rounded()))
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        return config
    }

    func image() async throws -> CGImage {
        try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration())
    }
}

enum SnipImage {
    static func context(width: Int, height: Int) throws -> CGContext {
        guard width > 0, height > 0, width * height <= 85_000_000,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw SnipError("图片尺寸过大，请缩小选区。") }
        return context
    }

    static func png(_ image: CGImage) throws -> Data {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw SnipError("无法生成 PNG 图片。") }
        return data
    }

    struct Fragment {
        let text: String
        let box: CGRect  // Pixel coordinates in the original crop, top left first.
    }

    static func readingOrder(_ fragments: [Fragment]) -> String {
        let sorted = fragments.sorted { $0.box.midY < $1.box.midY }
        var rows = [[Fragment]]()
        for fragment in sorted {
            if let anchor = rows.last?.first?.box,
               abs(anchor.midY - fragment.box.midY) <= max(anchor.height, fragment.box.height) * 0.45 {
                rows[rows.count - 1].append(fragment)
            } else {
                rows.append([fragment])
            }
        }
        return rows.map { row in
            var line = ""
            var previous: CGRect?
            for item in row.sorted(by: { $0.box.minX < $1.box.minX }) {
                if let previous {
                    let gap = item.box.minX - previous.maxX
                    let height = max(item.box.height, previous.height)
                    if gap > height * 1.6 { line += "\t" }
                    else if gap > height * 0.14 { line += " " }
                }
                line += item.text
                previous = item.box
            }
            return line
        }.joined(separator: "\n")
    }

    static func recognize(_ image: CGImage, firstPage: (@Sendable (String) -> Void)? = nil,
                          read: (CGImage) throws -> [SnipTextReader.Line]) throws -> String {
        // Give Vision extra context around each seam. Keep a narrow overlap
        // because the box of the same word can shift between two passes.
        let count = (image.height + 1799) / 1800
        var fragments = [Fragment]()
        var preview = firstPage
        for i in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                let start = i * image.height / count, end = (i + 1) * image.height / count
                let top = max(0, start - 96), bottom = min(image.height, end + 96)
                let seam = fragments.reversed().prefix { $0.box.midY >= CGFloat(start - 80) }
                let region = CGRect(x: 0, y: top, width: image.width, height: bottom - top)
                guard let crop = image.cropping(to: region) else { throw SnipError("无法读取截图选区。") }
                // Short snippets benefit from magnification. For normal Retina
                // captures avoid quadrupling the pixel count on the common path.
                func magnified() throws -> CGImage {
                    let c = try context(width: crop.width * 2, height: crop.height * 2)
                    c.interpolationQuality = .high
                    c.draw(crop, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
                    return c.makeImage() ?? crop
                }
                let side = max(crop.width, crop.height)
                let tiny = side <= 480 || (side <= 1100 && crop.height <= 160)
                var observations = try read(tiny ? magnified() : crop)
                let uncertain = observations.contains { $0.confidence <= 0.5 }
                if !tiny && ((observations.isEmpty && side <= 1100) ||
                             (uncertain && crop.width * crop.height <= 1_600_000)) {
                    try Task.checkCancellation()
                    // Don't discard usable text if the second pass fails or
                    // misses lines, especially near the bottom of a dark page.
                    func quality(_ lines: [SnipTextReader.Line]) -> Float {
                        lines.reduce(0) { $0 + $1.confidence } / Float(max(1, lines.count))
                    }
                    if let retry = try? read(magnified()), retry.count >= observations.count,
                       quality(retry) > quality(observations) {
                        observations = retry
                    }
                }
                try Task.checkCancellation()
                var band = [Fragment]()
                for item in observations {
                    let b = item.boundingBox
                    let box = CGRect(x: b.minX * region.width, y: region.minY + (1 - b.maxY) * region.height,
                                     width: b.width * region.width, height: b.height * region.height)
                    guard box.midY >= CGFloat(start - 24), box.midY < CGFloat(end + 24) else { continue }
                    if box.midY < CGFloat(start + 48), seam.contains(where: { prior in
                        let overlap = prior.box.intersection(box)
                        return !overlap.isNull && overlap.height > min(prior.box.height, box.height) * 0.55
                            && overlap.width > min(prior.box.width, box.width) * 0.55
                    }) { continue }
                    band.append(Fragment(text: item.text, box: box))
                }
                fragments.append(contentsOf: band.sorted { $0.box.midY < $1.box.midY })
                if let publish = preview, i + 1 < count, !fragments.isEmpty {
                    publish(readingOrder(fragments))
                    preview = nil
                }
            }
        }
        guard !fragments.isEmpty else { throw SnipError("选区内没有识别到文字，可以重新框选。") }
        return readingOrder(fragments)
    }
}

// A cancelled picker can be reopened while Vision is still loading a model.
// Keep this actor method synchronous so two initializations never overlap.
actor SnipTextReader {
    struct Line: Codable {
        let text: String
        let boundingBox: CGRect  // Normalized Vision coordinates within a single band.
        var confidence: Float = 1
    }

    static let shared = SnipTextReader(recoveryTool: Bundle.main.bundleURL
        .appendingPathComponent("Contents/Helpers/snip-ocr"))
    typealias Perform = (CGImage, VNRecognizeTextRequest) throws -> Void
    private let perform: Perform
    private let recoveryTool: URL?
    private var lastRead: ContinuousClock.Instant?
    private var compatibilityUntil: ContinuousClock.Instant?
    private var isolationUntil: ContinuousClock.Instant?
    private var standby: (id: UUID, worker: Worker)?
    private var preparationInFlight = false
    private var slowStart = false

    init(recoveryTool: URL? = nil, perform: @escaping Perform = { image, request in
        try VNImageRequestHandler(cgImage: image).perform([request])
    }) {
        self.recoveryTool = recoveryTool
        self.perform = perform
    }

    func recognize(_ image: CGImage, firstPage: (@Sendable (String) -> Void)? = nil) throws -> String {
        let start = ContinuousClock.now
        let text = try SnipImage.recognize(image, firstPage: firstPage, read: readBand)
        lastRead = .now
        if start.duration(to: .now) >= .seconds(2) { slowStart = true }
        return text
    }

    // Exercise text detection and both language models without reading the
    // screen, asking for capture access or keeping any user text alive.
    static func sample() throws -> CGImage {
        let bitmap = try SnipImage.context(width: 464, height: 78)
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 32, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: "截图识别 NowDot 2096", attributes: [.font: font]))
        bitmap.textPosition = CGPoint(x: 24, y: 28)
        CTLineDraw(line, bitmap)
        guard let image = bitmap.makeImage() else { throw SnipError("无法准备文字识别。") }
        return image
    }

    // Use the exact same serialized path as a screenshot. Loading Vision in
    // parallel processes can stall both. Give foreground work priority between
    // passes and stop probing as soon as a real request has taken over.
    func prepare() async -> Bool {
        guard !preparationInFlight, !Task.isCancelled, let sample = try? Self.sample() else { return false }
        if let lastRead, lastRead.duration(to: .now) < .seconds(25) { return slowStart }
        preparationInFlight = true
        defer { preparationInFlight = false }
        let started = ContinuousClock.now
        let previousRead = lastRead
        // A successful first pass can still leave E5 unavailable for the
        // second one. Check the recovery path only when this actually happens.
        for pass in 0..<3 {
            if pass > 0 { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled, lastRead == previousRead else { break }
            let t = ContinuousClock.now
            guard let text = try? SnipImage.recognize(sample, read: readBand), !text.isEmpty else { return false }
            if pass > 0, t.duration(to: .now) < .seconds(1) { break }
        }
        if started.duration(to: .now) >= .seconds(2) { slowStart = true }
        return slowStart
    }

    @discardableResult
    func refreshIfIdle() throws -> Bool {
        try Task.checkCancellation()
        if let lastRead, lastRead.duration(to: .now) < .seconds(25) { return false }
        _ = try SnipImage.recognize(Self.sample(), read: readBand)
        return true
    }

    // On the first picker or after a failed in-process read, overlap the helper's
    // startup with the user's selection. It gets no screen data at this stage.
    func prepareForPicker(_ id: UUID) {
        guard !Task.isCancelled, let recoveryTool, !preparationInFlight,
              lastRead == nil || isolationUntil != nil,
              let worker = try? Worker(tool: recoveryTool, prepare: true) else { return }
        standby = (id, worker)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            await self?.endPicker(id)
        }
    }

    func endPicker(_ id: UUID) {
        if standby?.id == id { standby = nil }
    }

    func readBand(_ input: CGImage) throws -> [Line] {
        try Task.checkCancellation()
        // A failed Vision runtime can keep failing for the life of the process.
        // Reuse a successful fallback briefly, then probe the default again.
        let now = ContinuousClock.now
        if let recoveryTool, let until = isolationUntil, now < until {
            if let lines = try? isolatedRead(input, tool: recoveryTool) { return lines }
            isolationUntil = nil
        }
        let preferCompatibility = compatibilityUntil.map { now < $0 } ?? false
        for compatible in [preferCompatibility, !preferCompatibility] {
            try Task.checkCancellation()
            do {
                let request = try Self.makeRequest(compatible: compatible)
                let bitmap = compatible ? try Self.redraw(input) : input
                try Task.checkCancellation()
                try perform(bitmap, request)
                isolationUntil = nil
                standby = nil
                if !compatible { compatibilityUntil = nil }
                else if !preferCompatibility { compatibilityUntil = ContinuousClock.now.advanced(by: .seconds(120)) }
                return (request.results ?? []).compactMap { item in
                    guard let candidate = item.topCandidates(1).first else { return nil }
                    let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    return Line(text: text, boundingBox: item.boundingBox, confidence: candidate.confidence)
                }
            } catch {
                try Task.checkCancellation()
            }
        }
        // Both revisions can share a failed runtime. A single-use child only
        // reads this band. Earlier bands are kept, including their geometry.
        if let recoveryTool, let lines = try? isolatedRead(input, tool: recoveryTool) {
            isolationUntil = ContinuousClock.now.advanced(by: .seconds(120))
            return lines
        }
        try Task.checkCancellation()
        throw SnipError("暂时无法识别文字。已保留选区和标注，请调整选区或稍后重试。")
    }

    // No screenshot files, clipboard changes, command-line data or network.
    private func isolatedRead(_ image: CGImage, tool: URL) throws -> [Line] {
        let data = try SnipImage.png(image)
        try Task.checkCancellation()
        if let ready = standby?.worker {
            standby = nil
            if let result = try? ready.read(data) { return result }
            try Task.checkCancellation()
        }
        return try Worker(tool: tool, prepare: false).read(data)
    }

    private final class Worker {
        private let process = Process()
        private let input = Pipe(), output = Pipe()

        init(tool: URL, prepare: Bool) throws {
            process.executableURL = tool
            if prepare { process.arguments = ["--prepare"] }
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                throw SnipError("无法连接文字识别服务。")
            }
            try process.run()
        }

        deinit {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }

        func read(_ data: Data) throws -> [Line] {
            let timeout = DispatchWorkItem { [weak process] in
                if let process, process.isRunning { process.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: timeout)
            defer { timeout.cancel() }
            try input.fileHandleForWriting.write(contentsOf: data)
            try input.fileHandleForWriting.close()
            let bytes = try output.fileHandleForReading.readToEnd()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let bytes else { throw SnipError("未能提取文字。") }
            return try JSONDecoder().decode([Line].self, from: bytes)
        }
    }

    private static func makeRequest(compatible: Bool) throws -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        // The default model can spend seconds compiling and then repeatedly
        // fail with CRImageReaderError. Revision 2 supports our Chinese/English
        // screenshots and avoids that startup path on affected Macs.
        let stable = VNRecognizeTextRequestRevision2
        let alternate = VNRecognizeTextRequest.supportedRevisions.contains(stable) && request.revision != stable
        if !compatible && alternate {
            request.revision = stable
        } else if compatible && !alternate {
            request.usesLanguageCorrection = false
        }
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US", "zh-Hant"]
        request.minimumTextHeight = 0.003
        // Let Vision schedule the normal path. Only pin the recovery pass.
        guard compatible else { return request }
        for (stage, devices) in try request.supportedComputeStageDevices {
            for case .cpu(let cpu) in devices {
                request.setComputeDevice(.cpu(cpu), for: stage)
                break
            }
        }
        return request
    }

    private static func redraw(_ image: CGImage) throws -> CGImage {
        // Detach from the display buffer and preserve normalized coordinates.
        let scale = min(1, 2048 / CGFloat(max(image.width, image.height)))
        let bitmap = try SnipImage.context(width: max(1, Int(CGFloat(image.width) * scale)),
                                           height: max(1, Int(CGFloat(image.height) * scale)))
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        guard let result = bitmap.makeImage() else { throw SnipError("无法读取截图选区。") }
        return result
    }
}

/// A small grayscale signature for each scanline. Keep the full vertical resolution for
/// exact pixel offsets. Match several independent bands so fixed headers and footers
/// do not contribute to the seam.
private struct SnipRows {
    let width = 64
    let height: Int
    let bytes: [UInt8]

    init(_ image: CGImage) throws {
        height = image.height
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = c.data else { throw SnipError("无法分析滚动区域。") }
        c.interpolationQuality = .medium
        c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
    }

    func diff(_ a: Int, _ next: Self, _ b: Int, step: Int = 3) -> Int {
        var total = 0
        for x in stride(from: 3, to: width - 3, by: step) {
            total += abs(Int(bytes[a * width + x]) - Int(next.bytes[b * width + x]))
        }
        return total
    }

    func displacement(to next: Self) -> Int? {
        guard height == next.height, height >= 64 else { return nil }
        let n = height
        let changed = (0..<n).filter { diff($0, next, $0) > 42 }
        if changed.count < max(3, n / 120) { return 0 }
        // Probe informative scanlines only. Blank backgrounds alone cannot prove a match.
        let strideBy = max(1, changed.count / 72)
        let probes = stride(from: 0, to: changed.count, by: strideBy).map { changed[$0] }
        var candidates: [(offset: Int, quality: Int, score: Int)] = []
        for shift in 1...Int(Double(n) * 0.78) {
            var good = 0, count = 0, residual = 0
            for row in probes where row + shift < n {
                let delta = diff(row + shift, next, row)
                count += 1
                if delta < 40 { good += 1 }
                residual += min(120, delta)
            }
            guard count >= max(4, probes.count / 6), good * 10 >= count * 7 else { continue }
            let quality = 1600 * good / count - 6 * residual / count
            candidates.append((shift, quality, quality + good))
        }
        guard let best = candidates.max(by: { $0.score < $1.score }) else { return nil }
        // Repeated rows can match at two very different distances. Skipping an
        // ambiguous frame is preferable to silently dropping a whole page of text.
        if candidates.contains(where: { abs($0.offset - best.offset) > 5 && $0.quality >= best.quality - 8 }) {
            return nil
        }
        let shift = best.offset
        var exact = 0, tested = 0
        for row in stride(from: 0, to: n - shift, by: max(1, n / 420)) {
            tested += 1
            if diff(row + shift, next, row, step: 1) < 140 { exact += 1 }
        }
        return exact * 10 >= tested * 8 ? shift : nil
    }
}

final class SnipStitch {
    enum Result: Equatable { case added(Int), stationary, noMatch, limit }
    private var rows: SnipRows
    private var strips: [CGImage] = []
    private var last: CGImage
    private(set) var height: Int
    private(set) var frames = 1

    init(first: CGImage) throws {
        last = first
        height = first.height
        rows = try SnipRows(first)
    }

    func append(_ image: CGImage) throws -> Result {
        guard image.width == last.width, image.height == last.height else { return .noMatch }
        let next = try SnipRows(image)
        guard let shift = rows.displacement(to: next) else { return .noMatch }
        if shift == 0 { return .stationary }
        guard height + shift <= 32_000, (height + shift) * image.width <= 72_000_000 else { return .limit }
        // Split through the middle of the overlap, preserving the first header and last footer.
        let cut = (image.height + shift) / 2
        let previousCut = height - strips.reduce(0) { $0 + $1.height }
        let from = image.height - previousCut
        guard cut >= from,
              let segment = last.cropping(to: CGRect(x: 0, y: from, width: last.width, height: cut - from))
        else { return .noMatch }
        // A CGImage crop retains its parent. Flatten the strip before letting the frame go.
        let c = try SnipImage.context(width: segment.width, height: segment.height)
        c.draw(segment, in: CGRect(x: 0, y: 0, width: segment.width, height: segment.height))
        guard let flattened = c.makeImage() else { throw SnipError("无法拼接这一段。") }
        strips.append(flattened)
        last = image
        rows = next
        height += shift
        frames += 1
        return .added(shift)
    }

    func render(maxWidth: Int? = nil) throws -> CGImage {
        let width = min(last.width, maxWidth ?? last.width)
        let ratio = CGFloat(width) / CGFloat(last.width)
        let h = max(1, Int((CGFloat(height) * ratio).rounded()))
        let c = try SnipImage.context(width: width, height: h)
        c.scaleBy(x: ratio, y: ratio)
        c.draw(last, in: CGRect(x: 0, y: 0, width: last.width, height: last.height))
        var top = height
        for strip in strips {
            top -= strip.height
            c.draw(strip, in: CGRect(x: 0, y: top, width: strip.width, height: strip.height))
        }
        guard let image = c.makeImage() else { throw SnipError("无法生成长截图。") }
        return image
    }
}

