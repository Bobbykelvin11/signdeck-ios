import Foundation

/// Summary of an unpacked app bundle.
public struct AppBundleSummary: Equatable {
    public var appURL: URL
    public var displayName: String
    public var bundleID: String
    public var shortVersion: String
    public var buildVersion: String
    public var minimumOSVersion: String
    public var executable: String
    public var frameworks: [String]
    public var plugIns: [String]
    public var watchApps: [String]
    public var architectures: [String]
    public var linkedLibraries: [String]
    public var isEncrypted: Bool
    public var iconURL: URL?
    public var deviceFamily: [Int]
}

public enum IPAInspector {
    /// Finds Payload/<name>.app inside an unpacked IPA folder.
    public static func findApp(in root: URL) -> URL? {
        let payload = root.appendingPathComponent("Payload")
        guard let items = try? FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil) else { return nil }
        return items.filter { $0.pathExtension == "app" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.first
    }

    public static func inspect(appURL: URL) throws -> AppBundleSummary {
        let fm = FileManager.default
        let info = try InfoPlist(contentsOf: appURL.appendingPathComponent("Info.plist"))
        func list(_ sub: String, ext: Set<String>) -> [String] {
            let dir = appURL.appendingPathComponent(sub)
            guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
            return items.filter { ext.contains(($0 as NSString).pathExtension) }.sorted()
        }
        let macho = info.executable.isEmpty ? nil : MachOInspector.inspect(url: appURL.appendingPathComponent(info.executable))
        return AppBundleSummary(
            appURL: appURL,
            displayName: info.displayName,
            bundleID: info.bundleIdentifier,
            shortVersion: info.shortVersion,
            buildVersion: info.buildVersion,
            minimumOSVersion: info.minimumOSVersion,
            executable: info.executable,
            frameworks: list("Frameworks", ext: ["framework", "dylib"]),
            plugIns: list("PlugIns", ext: ["appex"]) + list("Extensions", ext: ["appex"]),
            watchApps: list("Watch", ext: ["app"]),
            architectures: macho?.architectures ?? [],
            linkedLibraries: macho?.linkedLibraries ?? [],
            isEncrypted: macho?.isEncrypted ?? false,
            iconURL: bestIcon(appURL: appURL, info: info),
            deviceFamily: info["UIDeviceFamily"] as? [Int] ?? [1]
        )
    }

    /// Picks the largest PNG matching the icon names in Info.plist (falls back to AppIcon*).
    public static func bestIcon(appURL: URL, info: InfoPlist) -> URL? {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: appURL.path) else { return nil }
        var prefixes = info.iconFileNames.map { ($0 as NSString).deletingPathExtension }
        if prefixes.isEmpty { prefixes = ["AppIcon", "Icon"] }
        let candidates = files.filter { f in f.lowercased().hasSuffix(".png") && prefixes.contains { f.hasPrefix($0) } }
        func size(_ name: String) -> Int {
            ((try? fm.attributesOfItem(atPath: appURL.appendingPathComponent(name).path))?[.size] as? NSNumber)?.intValue ?? 0
        }
        return candidates.max { size($0) < size($1) }.map { appURL.appendingPathComponent($0) }
    }
}
