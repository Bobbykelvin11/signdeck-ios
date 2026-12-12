import Foundation
#if canImport(CMiniZip)
import CMiniZip
#endif

/// Unzips and zips IPAs with minizip.
public enum IPAArchive {
    public struct ArchiveError: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    @discardableResult
    public static func extract(ipa: URL, to folder: URL) throws -> Int {
        var err = [CChar](repeating: 0, count: 1024)
        let n = sd_unzip(ipa.path, folder.path, &err, err.count)
        if n < 0 { throw ArchiveError(message: String(cString: err)) }
        return Int(n)
    }

    /// Zips <root>/Payload into an .ipa.
    @discardableResult
    public static func pack(root: URL, to ipa: URL, level: Int = 6) throws -> Int {
        var err = [CChar](repeating: 0, count: 1024)
        let n = sd_zip_dir(root.path, "Payload", ipa.path, Int32(level), &err, err.count)
        if n < 0 { throw ArchiveError(message: String(cString: err)) }
        return Int(n)
    }

    /// Reads a single entry without extracting everything.
    public static func readEntry(ipa: URL, name: String) -> Data? {
        var ptr: UnsafeMutablePointer<UInt8>? = nil
        let n = sd_unzip_read_entry(ipa.path, name, &ptr)
        guard n >= 0, let p = ptr else { return nil }
        defer { free(p) }
        return Data(bytes: p, count: Int(n))
    }
}
