import Foundation

/// Builds the itms-services manifest that iOS reads for OTA installs.
public enum InstallManifest {
    public static func plist(ipaURL: URL, bundleID: String, version: String, title: String,
                             displayImageURL: URL? = nil, fullSizeImageURL: URL? = nil) -> [String: Any] {
        var assets: [[String: Any]] = [["kind": "software-package", "url": ipaURL.absoluteString]]
        if let d = displayImageURL { assets.append(["kind": "display-image", "url": d.absoluteString]) }
        if let f = fullSizeImageURL { assets.append(["kind": "full-size-image", "url": f.absoluteString]) }
        return ["items": [[
            "assets": assets,
            "metadata": [
                "bundle-identifier": bundleID,
                "bundle-version": version.isEmpty ? "1.0" : version,
                "kind": "software",
                "title": title,
            ] as [String: Any],
        ] as [String: Any]]]
    }

    public static func xml(ipaURL: URL, bundleID: String, version: String, title: String,
                           displayImageURL: URL? = nil, fullSizeImageURL: URL? = nil) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: plist(ipaURL: ipaURL, bundleID: bundleID, version: version, title: title,
                                    displayImageURL: displayImageURL, fullSizeImageURL: fullSizeImageURL),
            format: .xml, options: 0)
    }

    static var strictAllowed: CharacterSet {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }

    /// itms-services://?action=download-manifest&url=<encoded https URL>
    public static func installURL(manifestURL: URL) -> URL? {
        guard let enc = manifestURL.absoluteString.addingPercentEncoding(withAllowedCharacters: strictAllowed) else { return nil }
        return URL(string: "itms-services://?action=download-manifest&url=\(enc)")
    }

    /// Fills a relay template: "{url}" becomes the percent-encoded local manifest URL.
    /// Example: https://my-relay.example/manifest?url={url}
    public static func relayManifestURL(template: String, localManifest: URL) -> URL? {
        let t = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.lowercased().hasPrefix("https://"), t.contains("{url}") else { return nil }
        guard let enc = localManifest.absoluteString.addingPercentEncoding(withAllowedCharacters: strictAllowed) else { return nil }
        return URL(string: t.replacingOccurrences(of: "{url}", with: enc))
    }
}
