#if os(macOS)
import Foundation
import Darwin

/// Serial, off-main-actor connection to the provisioned helper. Keep the
/// engine and its validated file cache warm between foreground refreshes.
actor MacRelayClient: CloudTransport {
    private final class Connection {
        let process = Process()
        let input = Pipe(), output = Pipe()
        let writer: UUID

        init(_ writer: UUID) throws {
            self.writer = writer
            process.executableURL = Bundle.main.bundleURL
                .appendingPathComponent("Contents/Helpers/CloudRelay.app/Contents/MacOS/CloudRelay")
            process.arguments = [writer.uuidString]
            process.standardInput = input
            process.standardOutput = output
            process.qualityOfService = .utility
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            do { try process.run() } catch { throw CloudIdentityError.invalidContainer }
        }

        deinit {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if process.isRunning { process.terminate() }
        }

        func send(_ command: String) throws -> String {
            guard process.isRunning else { throw CloudIdentityError.incomplete }
            try input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
            var fd = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            // Give initial asset transfers time, but never leave the UI stuck
            // behind an unresponsive child. Re-fetch before any subsequent write.
            guard poll(&fd, 1, 240_000) > 0, fd.revents & Int16(POLLIN) != 0 else {
                throw CloudIdentityError.incomplete
            }
            // The child keeps the pipe open for the next command. Read the
            // single short, atomic reply without waiting for the buffer to fill.
            var buffer = [UInt8](repeating: 0, count: 96)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd.fd, $0.baseAddress, $0.count) }
            guard count > 0, let reply = String(bytes: buffer.prefix(count), encoding: .utf8), reply.hasSuffix("\n") else {
                throw CloudIdentityError.incomplete
            }
            return String(reply.dropLast())
        }
    }

    private var connection: Connection?
    func pull(_ local: CloudReplica) throws { try request("pull", local) }
    func push(_ local: CloudReplica) throws { try request("push", local) }

    private func request(_ command: String, _ local: CloudReplica) throws {
        let support = URL.applicationSupportDirectory.appendingPathComponent(NevenStorage.folder, isDirectory: true)
        guard local.folder.standardizedFileURL.path == CloudReplica.account(in: support, writer: local.writer).folder.standardizedFileURL.path
        else { throw CloudIdentityError.invalidContainer }
        if command == "pull", connection?.process.isRunning != true { connection = try Connection(local.writer) }
        guard let channel = connection, channel.writer == local.writer else { throw CloudIdentityError.incomplete }
        let reply: String
        do { reply = try channel.send(command) }
        catch { connection = nil; throw CloudIdentityError.incomplete }
        guard reply == "ok" else { throw CloudIdentityError(rawValue: reply) ?? .incomplete }
    }
}
#endif
