import Foundation

/// Applies a ModificationPlan to an unpacked .app folder (before signing).
public struct BundleModifier {
    public let appURL: URL
    let fm = FileManager.default

    public init(appURL: URL) { self.appURL = appURL }

    public struct Result: Equatable {
        /// LC_LOAD_DYLIB paths to inject into the main executable.
        public var loadCommands: [String] = []
        public var finalBundleID = ""
        public var removedFolders: [String] = []
    }

    public var infoURL: URL { appURL.appendingPathComponent("Info.plist") }

    @discardableResult
    public func apply(_ plan: ModificationPlan, iconPNGs: [String: Data] = [:]) throws -> Result {
        var info = try InfoPlist(contentsOf: infoURL)
        var result = Result()
        let oldID = info.bundleIdentifier

        if let n = plan.displayName?.trimmed, !n.isEmpty {
            info["CFBundleDisplayName"] = n
            info["CFBundleName"] = n
        }
        if let v = plan.shortVersion?.trimmed, !v.isEmpty { info["CFBundleShortVersionString"] = v }
        if let b = plan.buildVersion?.trimmed, !b.isEmpty { info["CFBundleVersion"] = b }
        if let m = plan.minimumOSVersion?.trimmed, !m.isEmpty { info["MinimumOSVersion"] = m }

        if plan.enableFileSharing {
            info["UIFileSharingEnabled"] = true
            info["LSSupportsOpeningDocumentsInPlace"] = true
            info["UISupportsDocumentBrowser"] = true
        }
        if plan.removeSupportedDevices { info.removeKey("UISupportedDevices") }
        if plan.forceFullScreen { info["UIRequiresFullScreen"] = true }
        if plan.enableIPadSupport {
            var fam = (info["UIDeviceFamily"] as? [Int]) ?? [1]
            if !fam.contains(1) { fam.insert(1, at: 0) }
            if !fam.contains(2) { fam.append(2) }
            info["UIDeviceFamily"] = fam
        }

        for key in plan.plistRemovals { info.removeKey(key) }
        for (key, value) in plan.plistEdits.sorted(by: { $0.key < $1.key }) where !key.trimmed.isEmpty {
            info.setScalar(key.trimmed, value)
        }

        var newID = oldID
        if let id = plan.bundleID?.trimmed, !id.isEmpty, id != oldID {
            guard BundleModifier.isValidBundleID(id) else { throw ModError.invalidBundleID(id) }
            newID = id
            info["CFBundleIdentifier"] = id
        }
        result.finalBundleID = newID

        if !iconPNGs.isEmpty {
            try installIcons(iconPNGs, into: &info)
        }

        try info.write(to: infoURL)

        // Extensions
        if plan.stripPlugIns {
            for name in ["PlugIns", "Extensions"] where fm.fileExists(atPath: appURL.appendingPathComponent(name).path) {
                try fm.removeItem(at: appURL.appendingPathComponent(name))
                result.removedFolders.append(name)
            }
        }
        if plan.stripWatch {
            for name in ["Watch", "com.apple.WatchPlaceholder"] where fm.fileExists(atPath: appURL.appendingPathComponent(name).path) {
                try fm.removeItem(at: appURL.appendingPathComponent(name))
                result.removedFolders.append(name)
            }
        }
        if newID != oldID && plan.rewritePlugInBundleIDs {
            try rewriteNestedBundleIDs(old: oldID, new: newID)
        }

        // Injection: copy into Frameworks/ and return the load commands.
        if !plan.injections.isEmpty {
            let fw = appURL.appendingPathComponent("Frameworks")
            try fm.createDirectory(at: fw, withIntermediateDirectories: true)
            for item in plan.injections {
                let src = URL(fileURLWithPath: item.path)
                let dst = fw.appendingPathComponent(src.lastPathComponent)
                if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                try fm.copyItem(at: src, to: dst)
                if item.isFramework {
                    let exe = (try? InfoPlist(contentsOf: dst.appendingPathComponent("Info.plist")))?.executable
                    let binary = (exe?.isEmpty == false ? exe! : (src.lastPathComponent as NSString).deletingPathExtension)
                    guard fm.fileExists(atPath: dst.appendingPathComponent(binary).path) else {
                        throw ModError.frameworkBinaryMissing(src.lastPathComponent)
                    }
                    result.loadCommands.append("@executable_path/Frameworks/\(src.lastPathComponent)/\(binary)")
                } else {
                    result.loadCommands.append("@executable_path/Frameworks/\(src.lastPathComponent)")
                }
            }
        }
        return result
    }

    public enum ModError: Error, LocalizedError, Equatable {
        case invalidBundleID(String)
        case frameworkBinaryMissing(String)
        public var errorDescription: String? {
            switch self {
            case .invalidBundleID(let id): return "\"\(id)\" isn't a valid bundle ID. Use letters, numbers, dots and hyphens."
            case .frameworkBinaryMissing(let n): return "\(n) has no binary inside, so it can't be injected."
            }
        }
    }

    public static func isValidBundleID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 155, !id.hasPrefix("."), !id.hasSuffix("."), !id.contains("..") else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        return id.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Rewrites CFBundleIdentifier of every nested bundle that starts with the old prefix,
    /// plus WatchKit companion keys.
    func rewriteNestedBundleIDs(old: String, new: String) throws {
        guard let en = fm.enumerator(at: appURL, includingPropertiesForKeys: nil) else { return }
        var plists: [URL] = []
        let mainInfo = appURL.appendingPathComponent("Info.plist").standardizedFileURL.resolvingSymlinksInPath().path
        for case let url as URL in en where url.lastPathComponent == "Info.plist"
            && url.standardizedFileURL.resolvingSymlinksInPath().path != mainInfo {
            let parentExt = url.deletingLastPathComponent().pathExtension
            if ["appex", "app"].contains(parentExt) { plists.append(url) }
        }
        for url in plists {
            guard var p = try? InfoPlist(contentsOf: url) else { continue }
            var changed = false
            let id = p.bundleIdentifier
            if id == old || id.hasPrefix(old + ".") {
                p["CFBundleIdentifier"] = new + id.dropFirst(old.count)
                changed = true
            }
            if let c = p.string("WKCompanionAppBundleIdentifier"), c == old { p["WKCompanionAppBundleIdentifier"] = new; changed = true }
            if var ext = p["NSExtension"] as? [String: Any], var attrs = ext["NSExtensionAttributes"] as? [String: Any],
               let wk = attrs["WKAppBundleIdentifier"] as? String, wk.hasPrefix(old) {
                attrs["WKAppBundleIdentifier"] = new + wk.dropFirst(old.count)
                ext["NSExtensionAttributes"] = attrs
                p["NSExtension"] = ext
                changed = true
            }
            if changed { try p.write(to: url) }
        }
    }

    /// Icon sizes SignDeck writes (pixel size → file name).
    public static let iconFiles: [(name: String, pixels: Int)] = [
        ("SDIcon60x60@2x.png", 120),
        ("SDIcon60x60@3x.png", 180),
        ("SDIcon76x76@2x~ipad.png", 152),
        ("SDIcon83.5x83.5@2x~ipad.png", 167),
    ]

    func installIcons(_ pngs: [String: Data], into info: inout InfoPlist) throws {
        for (name, data) in pngs {
            try data.write(to: appURL.appendingPathComponent(name), options: .atomic)
        }
        func iconsDict(_ files: [String], existing: Any?) -> [String: Any] {
            var icons = existing as? [String: Any] ?? [:]
            var primary = icons["CFBundlePrimaryIcon"] as? [String: Any] ?? [:]
            primary["CFBundleIconFiles"] = files
            primary.removeValue(forKey: "CFBundleIconName")
            icons["CFBundlePrimaryIcon"] = primary
            icons.removeValue(forKey: "CFBundleAlternateIcons")
            return icons
        }
        info["CFBundleIcons"] = iconsDict(["SDIcon60x60"], existing: info["CFBundleIcons"])
        info["CFBundleIcons~ipad"] = iconsDict(["SDIcon60x60", "SDIcon76x76", "SDIcon83.5x83.5"], existing: info["CFBundleIcons~ipad"])
        info.removeKey("CFBundleIconName")
        info.removeKey("CFBundleIconFiles")
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
