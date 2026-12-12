import Foundation
import UIKit

struct SignOutcome {
    var item: SignedItem
    var log: String
}

enum SigningService {
    /// Renders a square PNG for every icon size SignDeck writes.
    static func iconPNGs(from image: UIImage) -> [String: Data] {
        var out: [String: Data] = [:]
        for f in BundleModifier.iconFiles {
            let size = CGSize(width: f.pixels, height: f.pixels)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let png = UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
                UIColor.black.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                // Aspect-fill into the square.
                let s = max(size.width / max(image.size.width, 1), size.height / max(image.size.height, 1))
                let w = image.size.width * s, h = image.size.height * s
                image.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
            }
            out[f.name] = png
        }
        return out
    }

    /// Copies the library app, applies the plan, signs with zsign and packs a new .ipa.
    static func sign(item: LibraryItem, certificate: CertificateRecord, password: String,
                     plan: ModificationPlan, icon: UIImage?, progress: @escaping (String) -> Void) async throws -> SignOutcome {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let work = Storage.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: work) }

            progress("Copying app…")
            try fm.copyItem(at: item.folder.appendingPathComponent("Payload"), to: work.appendingPathComponent("Payload"))
            guard let app = IPAInspector.findApp(in: work) else { throw AppError("The library copy of this app is damaged. Import it again.") }

            progress("Applying changes…")
            let icons = icon.map { iconPNGs(from: $0) } ?? [:]
            let result = try BundleModifier(appURL: app).apply(plan, iconPNGs: icons)

            guard let profile = certificate.loadProfile() else { throw AppError("The provisioning profile is missing. Re-import the certificate.") }
            if profile.isExpired() { throw AppError("The provisioning profile expired. Import a fresh one.") }
            let entitlements = EntitlementsBuilder.build(profile: profile.entitlements, bundleID: result.finalBundleID, teamID: profile.teamID)
            let entURL = work.appendingPathComponent("entitlements.plist")
            try EntitlementsBuilder.xmlData(entitlements).write(to: entURL)

            let info = try InfoPlist(contentsOf: app.appendingPathComponent("Info.plist"))
            let exe = app.appendingPathComponent(info.executable)
            guard fm.fileExists(atPath: exe.path) else { throw AppError("The app's main executable is missing.") }
            if MachOInspector.inspect(url: exe)?.isEncrypted == true {
                throw AppError("This app is App Store encrypted (FairPlay). SignDeck can only sign decrypted builds you're allowed to use, such as open-source or your own apps.")
            }

            progress("Signing (zsign)…")
            let usesDER = certificate.keyMode == .extractedDER
            let req = Native.SignRequest(
                payloadParent: work,
                mainExecutable: exe,
                keyPath: usesDER ? certificate.keyDERURL : certificate.p12URL,
                certPath: usesDER ? certificate.certDERURL : nil,
                password: usesDER ? "" : password,
                provisionPath: certificate.profileURL,
                entitlementsPath: entURL,
                loadCommands: result.loadCommands,
                weakInject: plan.weakInject,
                injectExtensions: plan.injectIntoExtensions
            )
            let (ok, log) = Native.sign(req)
            guard ok else {
                let lastError = log.split(separator: "\n").last { $0.contains("Failed") || $0.contains("Can't") || $0.contains("failed") || $0.contains("OpenSSL") || $0.contains("Invalid") }
                throw AppError("Signing failed. \(lastError.map(String.init) ?? "See the log.")\n\n\(log.suffix(1500))")
            }

            progress("Packing IPA…")
            let safeName = info.displayName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let fileName = "\(safeName)_\(info.shortVersion.isEmpty ? "1.0" : info.shortVersion)_signed_\(Int(Date().timeIntervalSince1970)).ipa"
            let out = Storage.signed.appendingPathComponent(fileName)
            try IPAArchive.pack(root: work, to: out, level: 6)

            let id = UUID()
            let iconDir = Storage.signed.appendingPathComponent(".icons", isDirectory: true)
            try? fm.createDirectory(at: iconDir, withIntermediateDirectories: true)
            if let iconURL = IPAInspector.bestIcon(appURL: app, info: info), let img = UIImage(contentsOfFile: iconURL.path), let png = img.pngData() {
                try? png.write(to: iconDir.appendingPathComponent("\(id.uuidString).png"))
            }
            let size = ((try? fm.attributesOfItem(atPath: out.path))?[.size] as? NSNumber)?.int64Value ?? 0
            let signed = SignedItem(id: id, name: info.displayName, bundleID: info.bundleIdentifier, version: info.shortVersion,
                                    fileName: fileName, certificateName: certificate.commonName, signedAt: Date(), sizeBytes: size)
            return SignOutcome(item: signed, log: log)
        }.value
    }
}
