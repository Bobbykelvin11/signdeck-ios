import Foundation

/// URLs and files for SignDeck's on-device install: a plain-HTTP page that Safari opens (it redirects to
/// itms-services://) and an HTTPS server (private local CA) that serves the manifest and the signed IPA.
public struct LocalInstallLinks: Equatable {
    public var host: String
    public var httpPort: Int
    public var httpsPort: Int

    public init(host: String = "127.0.0.1", httpPort: Int, httpsPort: Int) {
        self.host = host
        self.httpPort = httpPort
        self.httpsPort = httpsPort
    }

    private func url(_ scheme: String, _ port: Int, _ path: String) -> URL {
        URL(string: "\(scheme)://\(host):\(port)\(path)")!
    }

    public var manifestURL: URL { url("https", httpsPort, "/manifest.plist") }
    public var ipaURL: URL { url("https", httpsPort, "/app.ipa") }
    public var iconURL: URL { url("https", httpsPort, "/icon.png") }
    public var pingURL: URL { url("https", httpsPort, "/ping") }
    public var installPageURL: URL { url("http", httpPort, "/install") }
    public var trustProfileURL: URL { url("http", httpPort, "/trust.mobileconfig") }
    /// Same files over plain HTTP, for a user-provided HTTPS relay that fetches the manifest.
    public var plainManifestURL: URL { url("http", httpPort, "/relay-manifest.plist") }
    public var plainIPAURL: URL { url("http", httpPort, "/app.ipa") }

    /// itms-services://?action=download-manifest&url=https://127.0.0.1:<port>/manifest.plist
    public var itmsURL: URL? { InstallManifest.installURL(manifestURL: manifestURL) }

    /// The page Safari opens. It jumps straight to itms-services:// and also shows a tap target
    /// in case Safari needs a tap before it will open the install prompt.
    public func installPageHTML(appName: String) -> String? {
        guard let itms = itmsURL?.absoluteString else { return nil }
        let js = LocalInstallLinks.jsString(itms)
        let attr = LocalInstallLinks.htmlEscape(itms)
        let name = LocalInstallLinks.htmlEscape(appName)
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Install \(name)</title>
        <style>body{font-family:-apple-system,sans-serif;background:#0b0b0f;color:#fff;text-align:center;padding:48px 24px}
        a{display:inline-block;margin-top:24px;padding:14px 28px;border-radius:14px;background:#0a84ff;color:#fff;text-decoration:none;font-weight:600}</style>
        </head><body><h2>Installing \(name)…</h2>
        <p>Tap <b>Install</b> in the iOS prompt. Keep SignDeck running in the background until the icon appears on your Home Screen.</p>
        <a href="\(attr)">Tap here if no prompt appears</a>
        <script>setTimeout(function(){window.location=\(js)},150)</script></body></html>
        """
    }

    static func htmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func jsString(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "<": out += "\\u003c"
            case ">": out += "\\u003e"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }
}

/// The configuration profile that makes iOS trust SignDeck's private local CA.
public enum LocalTrustProfile {
    public static func mobileconfig(caDER: Data, caName: String) throws -> Data {
        let id = "com.bobbymedia.signdeck.localca"
        let root: [String: Any] = [
            "PayloadType": "com.apple.security.root",
            "PayloadVersion": 1,
            "PayloadIdentifier": "\(id).root",
            "PayloadUUID": stableUUID(for: caDER, salt: "root"),
            "PayloadDisplayName": caName,
            "PayloadDescription": "Lets SignDeck install apps from this iPhone over a private HTTPS connection.",
            "PayloadContent": caDER,
        ]
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": id,
            "PayloadUUID": stableUUID(for: caDER, salt: "profile"),
            "PayloadDisplayName": caName,
            "PayloadDescription": "Trusts the private certificate authority that SignDeck created on this iPhone. It only signs the address 127.0.0.1 (this iPhone itself).",
            "PayloadOrganization": "SignDeck",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": [root],
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    /// Same CA bytes always give the same UUIDs, so reinstalling updates the profile instead of duplicating it.
    static func stableUUID(for data: Data, salt: String) -> String {
        var h: [UInt8] = Array(repeating: 0, count: 16)
        var state: UInt64 = 1469598103934665603
        for b in Array(salt.utf8) + Array(data) {
            state = (state ^ UInt64(b)) &* 1099511628211
            h[Int(state % 16)] ^= UInt8(truncatingIfNeeded: state >> 24)
        }
        h[6] = (h[6] & 0x0F) | 0x40
        h[8] = (h[8] & 0x3F) | 0x80
        let hex = h.map { String(format: "%02X", $0) }.joined()
        let c = Array(hex)
        func part(_ a: Int, _ b: Int) -> String { String(c[a..<b]) }
        return "\(part(0, 8))-\(part(8, 12))-\(part(12, 16))-\(part(16, 20))-\(part(20, 32))"
    }
}
