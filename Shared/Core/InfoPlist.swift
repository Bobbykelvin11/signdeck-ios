import Foundation

/// A loaded Info.plist that remembers whether it was binary or XML.
public struct InfoPlist {
    public var values: [String: Any]
    public var format: PropertyListSerialization.PropertyListFormat

    public init(values: [String: Any], format: PropertyListSerialization.PropertyListFormat = .xml) {
        self.values = values
        self.format = format
    }

    public init(data: Data) throws {
        var fmt = PropertyListSerialization.PropertyListFormat.xml
        guard let dict = try PropertyListSerialization.propertyList(from: data, options: [], format: &fmt) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        values = dict
        format = fmt
    }

    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    public func data() throws -> Data {
        let out: PropertyListSerialization.PropertyListFormat = format == .openStep ? .xml : format
        return try PropertyListSerialization.data(fromPropertyList: values, format: out, options: 0)
    }

    public func write(to url: URL) throws {
        try data().write(to: url, options: .atomic)
    }

    public subscript(key: String) -> Any? {
        get { values[key] }
        set { values[key] = newValue }
    }

    public func string(_ key: String) -> String? { values[key] as? String }

    public var bundleIdentifier: String { string("CFBundleIdentifier") ?? "" }
    public var displayName: String {
        string("CFBundleDisplayName") ?? string("CFBundleName") ?? string("CFBundleExecutable") ?? "App"
    }
    public var shortVersion: String { string("CFBundleShortVersionString") ?? "" }
    public var buildVersion: String { string("CFBundleVersion") ?? "" }
    public var minimumOSVersion: String { string("MinimumOSVersion") ?? "" }
    public var executable: String { string("CFBundleExecutable") ?? "" }

    /// Primary icon file name prefixes from CFBundleIcons (+ ~ipad and legacy keys).
    public var iconFileNames: [String] {
        var names: [String] = []
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let icons = values[key] as? [String: Any],
               let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
               let files = primary["CFBundleIconFiles"] as? [String] {
                names.append(contentsOf: files)
            }
        }
        if let files = values["CFBundleIconFiles"] as? [String] { names.append(contentsOf: files) }
        if let file = values["CFBundleIconFile"] as? String { names.append(file) }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    // MARK: - Editable scalar keys

    public enum ScalarKind: String, CaseIterable, Codable { case string, bool, integer, real }

    public enum ScalarValue: Equatable, Codable {
        case string(String), bool(Bool), integer(Int), real(Double)

        public var kind: ScalarKind {
            switch self {
            case .string: return .string
            case .bool: return .bool
            case .integer: return .integer
            case .real: return .real
            }
        }

        public var any: Any {
            switch self {
            case .string(let s): return s
            case .bool(let b): return b
            case .integer(let i): return i
            case .real(let d): return d
            }
        }

        public var displayText: String {
            switch self {
            case .string(let s): return s
            case .bool(let b): return b ? "YES" : "NO"
            case .integer(let i): return String(i)
            case .real(let d): return String(d)
            }
        }

        /// Parses user text into the given kind.
        public static func parse(_ text: String, as kind: ScalarKind) -> ScalarValue? {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch kind {
            case .string: return .string(text)
            case .bool:
                switch t.lowercased() {
                case "yes", "true", "1", "on": return .bool(true)
                case "no", "false", "0", "off": return .bool(false)
                default: return nil
                }
            case .integer: return Int(t).map { .integer($0) }
            case .real: return Double(t).map { .real($0) }
            }
        }
    }

    /// Reads a top-level value as an editable scalar, or nil for arrays/dicts/dates/data.
    public func scalar(_ key: String) -> ScalarValue? {
        guard let v = values[key] else { return nil }
        if let s = v as? String { return .string(s) }
        if let n = v as? NSNumber {
            #if canImport(ObjectiveC)
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            #else
            if v is Bool { return .bool(n.boolValue) }
            #endif
            let d = n.doubleValue
            if d.rounded() == d, !String(describing: n).contains(".") { return .integer(n.intValue) }
            return .real(d)
        }
        if let b = v as? Bool { return .bool(b) }
        if let i = v as? Int { return .integer(i) }
        if let d = v as? Double { return .real(d) }
        return nil
    }

    public mutating func setScalar(_ key: String, _ value: ScalarValue) {
        values[key] = value.any
    }

    public mutating func removeKey(_ key: String) {
        values.removeValue(forKey: key)
    }

    public var sortedKeys: [String] { values.keys.sorted() }

    /// Short description of any value, for the key list.
    public func summary(_ key: String) -> String {
        if let s = scalar(key) { return s.displayText }
        switch values[key] {
        case let a as [Any]: return "Array (\(a.count))"
        case let d as [String: Any]: return "Dictionary (\(d.count))"
        case let d as Data: return "Data (\(d.count) bytes)"
        case let d as Date: return ISO8601DateFormatter().string(from: d)
        default: return "—"
        }
    }
}
