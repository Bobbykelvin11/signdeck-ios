import Foundation
import Security

/// Folder layout inside the app container.
enum Storage {
    static let fm = FileManager.default

    static var support: URL {
        let u = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SignDeck", isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func dir(_ name: String, in base: URL = support) -> URL {
        let u = base.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static var certificates: URL { dir("Certificates") }
    static var library: URL { dir("Library") }
    static var injections: URL { dir("Injections") }
    static var work: URL { dir("Work") }
    static var downloads: URL { dir("Downloads") }

    /// Signed IPAs live in Documents so they show up in the Files app.
    static var signed: URL {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir("Signed", in: docs)
    }

    static func tempFolder() -> URL {
        let u = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Copies a picked file (security-scoped) to a private temp location.
    static func copyPicked(_ url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dst = tempFolder().appendingPathComponent(url.lastPathComponent)
        var coordError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
            do { try fm.copyItem(at: readURL, to: dst) } catch { copyError = error }
        }
        if let e = copyError ?? coordError { throw e }
        return dst
    }

    /// Moves a file the picker already copied into our inbox to a private temp folder (copies if it can't move).
    static func adopt(_ url: URL) throws -> URL {
        let dst = tempFolder().appendingPathComponent(url.lastPathComponent)
        do { try fm.moveItem(at: url, to: dst) } catch {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try fm.copyItem(at: url, to: dst)
        }
        return dst
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        let url = support.appendingPathComponent(name)
        if let d = try? JSONEncoder().encode(value) { try? d.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let url = support.appendingPathComponent(name)
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    static func sizeString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func folderSize(_ url: URL) -> Int64 {
        guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in en { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }
}

/// Stores .p12 passwords in the iOS Keychain (this device only).
enum Keychain {
    static let service = "com.bobbymedia.signdeck.p12"

    @discardableResult
    static func set(_ password: String, account: String) -> Bool {
        delete(account: account)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(password.utf8),
        ]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func get(account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(account: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }
}

struct AppError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
