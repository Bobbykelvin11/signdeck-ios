import Foundation

/// What a file picker is being used for. The picker itself accepts every file
/// (so nothing is grayed out in Files); this decides afterwards whether the pick is usable.
public enum PickKind: String, Identifiable, CaseIterable {
    case ipa, p12, mobileprovision, dylib

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .ipa: return "an .ipa app"
        case .p12: return "a .p12 certificate"
        case .mobileprovision: return "a .mobileprovision profile"
        case .dylib: return "a .dylib or .framework"
        }
    }

    public var acceptedExtensions: [String] {
        switch self {
        case .ipa: return ["ipa", "zip"]
        case .p12: return ["p12", "pfx"]
        case .mobileprovision: return ["mobileprovision"]
        case .dylib: return ["dylib", "framework", "zip"]
        }
    }

    /// nil when the file name fits; otherwise a message that says what is wrong.
    public func validationError(forFileName name: String) -> String? {
        let ext = (name as NSString).pathExtension.lowercased()
        if acceptedExtensions.contains(ext) { return nil }
        let wanted = acceptedExtensions.map { ".\($0)" }.joined(separator: " or ")
        let got = ext.isEmpty ? "no file type" : ".\(ext)"
        return "\"\(name)\" has \(got). Pick \(title) (\(wanted))."
    }
}
