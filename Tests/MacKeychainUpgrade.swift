import Foundation
import Security

// Separate processes and different signed binaries. No actual service name,
// record, API key or network is used. All lookups prohibit password prompts.
@main enum MacKeychainUpgrade {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3, let id = UUID(uuidString: args[2]) else { exit(2) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.neven.tests.upgrade." + id.uuidString,
            kSecAttrAccount as String: "temporary"
        ]
        let result = CaptureModelService.withoutKeychainUI { () -> OSStatus in
            switch args[1] {
            case "create":
                var item = query
                item[kSecValueData as String] = Data(UUID().uuidString.utf8)
                return SecItemAdd(item as CFDictionary, nil)
            case "check":
                var search = query
                search[kSecReturnData as String] = true
                search[kSecMatchLimit as String] = kSecMatchLimitOne
                var data: CFTypeRef?
                let status = SecItemCopyMatching(search as CFDictionary, &data)
                if status == errSecSuccess && (data as? Data)?.count != 36 { return errSecDecode }
                return status
            case "clean": return SecItemDelete(query as CFDictionary)
            default: return errSecParam
            }
        }
        #if SECOND_BUILD
        let build = "second build"
        #else
        let build = "first build"
        #endif
        print(build, args[1], "OSStatus", result)
        if result != errSecSuccess { exit(1) }
    }
}
