import Foundation

/// Minimal Mach-O reader: architectures and linked dylibs.
public struct MachOInfo: Equatable {
    public var architectures: [String]
    public var linkedLibraries: [String]
    public var isEncrypted: Bool
}

public enum MachOInspector {
    static let FAT_MAGIC: UInt32 = 0xCAFEBABE
    static let FAT_MAGIC_64: UInt32 = 0xCAFEBABF
    static let MH_MAGIC: UInt32 = 0xFEEDFACE
    static let MH_MAGIC_64: UInt32 = 0xFEEDFACF

    public static func isMachO(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let be = data.readUInt32BE(0), le = data.readUInt32LE(0)
        return be == FAT_MAGIC || be == FAT_MAGIC_64 || le == MH_MAGIC || le == MH_MAGIC_64
    }

    public static func inspect(url: URL) -> MachOInfo? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        // Headers + load commands live at the start of each slice; read the first 4 MB.
        let data = h.readData(ofLength: 4 << 20)
        return inspect(data: data)
    }

    public static func inspect(data: Data) -> MachOInfo? {
        guard data.count >= 8 else { return nil }
        let be = data.readUInt32BE(0)
        if be == FAT_MAGIC || be == FAT_MAGIC_64 {
            let n = Int(data.readUInt32BE(4))
            guard n > 0, n < 32 else { return nil }
            var archs: [String] = []
            var libs: [String] = []
            var enc = false
            let entry = be == FAT_MAGIC_64 ? 32 : 20
            for i in 0..<n {
                let o = 8 + i * entry
                guard o + entry <= data.count else { break }
                let cpu = data.readUInt32BE(o), sub = data.readUInt32BE(o + 4)
                archs.append(archName(cpu: cpu, sub: sub))
                let off = be == FAT_MAGIC_64 ? Int(data.readUInt64BE(o + 8)) : Int(data.readUInt32BE(o + 8))
                if libs.isEmpty, off < data.count, let thin = parseThin(data, at: off) {
                    libs = thin.libs
                    enc = enc || thin.encrypted
                }
            }
            return MachOInfo(architectures: archs, linkedLibraries: libs, isEncrypted: enc)
        }
        guard let thin = parseThin(data, at: 0) else { return nil }
        return MachOInfo(architectures: [thin.arch], linkedLibraries: thin.libs, isEncrypted: thin.encrypted)
    }

    static func parseThin(_ d: Data, at base: Int) -> (arch: String, libs: [String], encrypted: Bool)? {
        guard base + 28 <= d.count else { return nil }
        let magic = d.readUInt32LE(base)
        guard magic == MH_MAGIC || magic == MH_MAGIC_64 else { return nil }
        let cpu = d.readUInt32LE(base + 4), sub = d.readUInt32LE(base + 8)
        let ncmds = Int(d.readUInt32LE(base + 16))
        var off = base + (magic == MH_MAGIC_64 ? 32 : 28)
        var libs: [String] = []
        var encrypted = false
        for _ in 0..<min(ncmds, 4096) {
            guard off + 8 <= d.count else { break }
            let cmd = d.readUInt32LE(off), size = Int(d.readUInt32LE(off + 4))
            guard size >= 8 else { break }
            // LC_LOAD_DYLIB 0xC, LC_LOAD_WEAK_DYLIB 0x80000018, LC_REEXPORT_DYLIB 0x8000001F, LC_LAZY_LOAD 0x20
            if [0xC, 0x80000018, 0x8000001F, 0x20].contains(cmd), off + 12 <= d.count {
                let nameOff = Int(d.readUInt32LE(off + 8))
                let s = off + nameOff, e = min(off + size, d.count)
                if s < e {
                    let bytes = d.subdata(in: s..<e).prefix { $0 != 0 }
                    libs.append(String(decoding: bytes, as: UTF8.self))
                }
            }
            // LC_ENCRYPTION_INFO 0x21 / _64 0x2C: cryptid at +16
            if cmd == 0x21 || cmd == 0x2C, off + 20 <= d.count, d.readUInt32LE(off + 16) != 0 { encrypted = true }
            off += size
        }
        return (archName(cpu: cpu, sub: sub), libs, encrypted)
    }

    public static func archName(cpu: UInt32, sub: UInt32) -> String {
        let s = sub & 0x00FFFFFF
        switch cpu {
        case 0x0100000C: return s == 2 ? "arm64e" : "arm64"
        case 0x0200000C: return "arm64_32"
        case 12: return s == 11 ? "armv7s" : (s == 9 ? "armv7" : "arm")
        case 0x01000007: return "x86_64"
        case 7: return "i386"
        default: return String(format: "cpu(0x%X)", cpu)
        }
    }
}

extension Data {
    func readUInt32LE(_ o: Int) -> UInt32 {
        guard o + 4 <= count else { return 0 }
        let b = startIndex + o
        return UInt32(self[b]) | UInt32(self[b + 1]) << 8 | UInt32(self[b + 2]) << 16 | UInt32(self[b + 3]) << 24
    }
    func readUInt32BE(_ o: Int) -> UInt32 {
        guard o + 4 <= count else { return 0 }
        let b = startIndex + o
        return UInt32(self[b]) << 24 | UInt32(self[b + 1]) << 16 | UInt32(self[b + 2]) << 8 | UInt32(self[b + 3])
    }
    func readUInt64BE(_ o: Int) -> UInt64 {
        UInt64(readUInt32BE(o)) << 32 | UInt64(readUInt32BE(o + 4))
    }
}
