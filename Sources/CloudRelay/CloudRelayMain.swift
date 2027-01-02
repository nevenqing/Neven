import Foundation
import CloudKit
import Darwin

/// The installed Mac app keeps its existing signing requirement, settings,
/// Keychain and automation permissions. Only this signed helper has CloudKit.
/// The pipe carries no user content or paths. Both sides use one fixed local
/// projection, never the live editor store or a shared iCloud Drive folder.
@main
struct CloudRelayMain {
    static func main() async {
        // Independent one-shot invocation. Never create a replica, open
        // CloudKit or put coordinates into arguments, files or logs.
        if CommandLine.arguments.dropFirst().elementsEqual(["--diary-weather"]) {
            do {
                guard let data = try FileHandle.standardInput.read(upToCount: 1024) else { return }
                let query = try JSONDecoder().decode(DiaryWeather.Query.self, from: data)
                let result = try await DiaryWeather.request(query)
                try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(result))
            } catch { exit(1) }
            return
        }
        guard CommandLine.arguments.count == 2,
              let writer = UUID(uuidString: CommandLine.arguments[1]) else { return }
        let directory = URL.applicationSupportDirectory.appendingPathComponent(NevenStorage.folder, isDirectory: true)
        let replica = CloudReplica.account(in: directory, writer: writer)
        let cloud = PrivateCloud()
        var fetched = false
        signal(SIGPIPE, SIG_IGN)
        while let command = await Task.detached(priority: .utility, operation: { readLine() }).value {
            let result: String
            do {
                switch command {
                case "pull":
                    fetched = false
                    try await cloud.pull(replica)
                    fetched = true
                case "push" where fetched:
                    fetched = false
                    try await cloud.push(replica)
                default: return
                }
                result = "ok"
            } catch let error as CloudIdentityError {
                result = error.rawValue
            } catch is CaptureFolderError {
                result = CloudIdentityError.damaged.rawValue
            } catch {
                result = CloudIdentityError.incomplete.rawValue
            }
            do { try FileHandle.standardOutput.write(contentsOf: Data((result + "\n").utf8)) }
            catch { return }
        }
    }
}
