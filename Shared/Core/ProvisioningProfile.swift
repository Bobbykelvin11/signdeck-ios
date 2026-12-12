import Foundation

/// A parsed .mobileprovision (a CMS-signed XML plist).
public struct ProvisioningProfile: Equatable {
    public enum Kind: String, Codable, CaseIterable {
        case development = "Development"
        case adHoc = "Ad-Hoc"
        case distribution = "Distribution"
        case enterprise = "Enterprise"
    }

    public var name: String
    public var uuid: String
    public var appIDName: String
    public var teamIdentifiers: [String]
    public var teamName: String
    public var creationDate: Date?
    public var expirationDate: Date?
    public var provisionedDevices: [String]
    public var provisionsAllDevices: Bool
    public var developerCertificates: [Data]
    public var entitlements: [String: Any]

    public var teamID: String { teamIdentifiers.first ?? "" }

    public var applicationIdentifier: String {
        entitlements["application-identifier"] as? String ?? ""
    }

    public var isWildcard: Bool { applicationIdentifier.hasSuffix("*") }

    public var getTaskAllow: Bool { entitlements["get-task-allow"] as? Bool ?? false }

    public var kind: Kind {
        if provisionsAllDevices { return .enterprise }
        if !provisionedDevices.isEmpty { return getTaskAllow ? .development : .adHoc }
        return .distribution
    }

    public func isExpired(now: Date = Date()) -> Bool {
        guard let e = expirationDate else { return false }
        return e <= now
    }

    public func contains(device udid: String) -> Bool {
        provisionsAllDevices || provisionedDevices.contains { $0.caseInsensitiveCompare(udid) == .orderedSame }
    }

    /// Entitlements rendered as an XML plist, for previews.
    public var entitlementsXML: String {
        guard let d = try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    public static func == (a: ProvisioningProfile, b: ProvisioningProfile) -> Bool {
        a.uuid == b.uuid && a.name == b.name && a.teamIdentifiers == b.teamIdentifiers
            && a.expirationDate == b.expirationDate && a.developerCertificates == b.developerCertificates
    }

    public enum ParseError: Error, LocalizedError {
        case noPlist, invalidPlist
        public var errorDescription: String? {
            switch self {
            case .noPlist: return "This file doesn't contain a provisioning profile."
            case .invalidPlist: return "The provisioning profile is damaged."
            }
        }
    }

    /// Finds the embedded plist between "<?xml" and "</plist>" in the CMS envelope.
    public static func extractPlistData(from data: Data) -> Data? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), options: [], in: start.lowerBound..<data.endIndex)
        else { return nil }
        return data.subdata(in: start.lowerBound..<end.upperBound)
    }

    public init(data: Data) throws {
        guard let xml = ProvisioningProfile.extractPlistData(from: data) else { throw ParseError.noPlist }
        guard let obj = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil),
              let dict = obj as? [String: Any] else { throw ParseError.invalidPlist }
        try self.init(plist: dict)
    }

    public init(plist dict: [String: Any]) throws {
        guard dict["Entitlements"] != nil || dict["TeamIdentifier"] != nil else { throw ParseError.invalidPlist }
        name = dict["Name"] as? String ?? "Unnamed profile"
        uuid = dict["UUID"] as? String ?? ""
        appIDName = dict["AppIDName"] as? String ?? ""
        teamIdentifiers = dict["TeamIdentifier"] as? [String] ?? []
        teamName = dict["TeamName"] as? String ?? ""
        creationDate = dict["CreationDate"] as? Date
        expirationDate = dict["ExpirationDate"] as? Date
        provisionedDevices = dict["ProvisionedDevices"] as? [String] ?? []
        provisionsAllDevices = dict["ProvisionsAllDevices"] as? Bool ?? false
        developerCertificates = dict["DeveloperCertificates"] as? [Data] ?? []
        entitlements = dict["Entitlements"] as? [String: Any] ?? [:]
    }
}

/// Builds the entitlements to sign with: the profile's entitlements with wildcards resolved
/// to the real bundle ID (so keychain and app-identifier match what iOS expects).
public enum EntitlementsBuilder {
    public static func build(profile: [String: Any], bundleID: String, teamID: String) -> [String: Any] {
        var e = profile
        let full = teamID.isEmpty ? bundleID : "\(teamID).\(bundleID)"
        if let appID = e["application-identifier"] as? String, appID.hasSuffix("*") {
            e["application-identifier"] = full
        }
        if let groups = e["keychain-access-groups"] as? [String] {
            e["keychain-access-groups"] = groups.map { $0.hasSuffix(".*") || $0 == "*" ? full : $0 }
        }
        if let ubiq = e["com.apple.developer.ubiquity-kvstore-identifier"] as? String, ubiq.hasSuffix("*") {
            e["com.apple.developer.ubiquity-kvstore-identifier"] = full
        }
        // Wildcard associated domains / app groups can't be honoured by a re-signed app.
        if let groups = e["com.apple.security.application-groups"] as? [String] {
            let concrete = groups.filter { !$0.contains("*") }
            if concrete.isEmpty { e.removeValue(forKey: "com.apple.security.application-groups") } else { e["com.apple.security.application-groups"] = concrete }
        }
        return e
    }

    public static func xmlData(_ e: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: e, format: .xml, options: 0)
    }
}
