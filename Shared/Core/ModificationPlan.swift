import Foundation

/// Everything the user chose to change before signing. All fields are optional:
/// an empty plan signs the app unchanged.
public struct ModificationPlan: Codable, Equatable {
    public var displayName: String?
    public var bundleID: String?
    public var shortVersion: String?
    public var buildVersion: String?
    public var minimumOSVersion: String?

    public var enableFileSharing = false
    public var removeSupportedDevices = false
    public var forceFullScreen = false
    public var enableIPadSupport = false
    public var stripPlugIns = false
    public var stripWatch = false
    /// Keep PlugIns bundle IDs prefixed with the new main bundle ID.
    public var rewritePlugInBundleIDs = true

    public var plistEdits: [String: InfoPlist.ScalarValue] = [:]
    public var plistRemovals: [String] = []

    /// Embedded injection items (paths to the user's own .dylib / .framework).
    public var injections: [Injection] = []
    public var weakInject = false
    public var injectIntoExtensions = false

    public init() {}

    public struct Injection: Codable, Equatable, Hashable {
        public var path: String
        public init(path: String) { self.path = path }
        public var fileName: String { (path as NSString).lastPathComponent }
        public var isFramework: Bool { fileName.lowercased().hasSuffix(".framework") }
    }

    /// The clone preset: suffixes the bundle ID and display name so two copies install side by side.
    public static func cloneSuffixes(index: Int) -> (bundle: String, name: String) {
        let n = max(2, index)
        return (".clone\(n == 2 ? "" : String(n))", " \(n)")
    }

    public mutating func applyClonePreset(original: InfoPlist, index: Int = 2) {
        let s = ModificationPlan.cloneSuffixes(index: index)
        bundleID = original.bundleIdentifier + s.bundle
        displayName = original.displayName + s.name
    }

    public var isEmpty: Bool { self == ModificationPlan() }
}
