import ImageIO
import Foundation

/// Single-use local recovery for a failed Vision runtime in the main app.
@main
struct SnipOCR {
    static func main() async {
        do {
            let reader = SnipTextReader()
            if CommandLine.arguments.dropFirst().first == "--prepare" {
                // Only a synthetic strip is processed before a real crop arrives.
                _ = try? await reader.readBand(SnipTextReader.sample())
            }
            guard let bytes = try FileHandle.standardInput.readToEnd(),
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { exit(1) }
            let lines = try await reader.readBand(image)
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(lines))
        } catch {
            exit(1)
        }
    }
}
