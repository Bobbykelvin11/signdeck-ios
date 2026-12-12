import Foundation
import Security

struct CertificateRecord: Codable, Identifiable, Equatable {
    enum KeyMode: String, Codable { case p12, extractedDER }

    var id: UUID
    var commonName: String
    var teamID: String
    var teamName: String
    var serial: String
    var certExpiration: Date?
    var profileName: String
    var profileKind: String
    var profileExpiration: Date?
    var profileAppID: String
    var deviceCount: Int
    var matchesProfile: Bool
    var entitlementsXML: String
    var keyMode: KeyMode
    var importedAt: Date

    var folder: URL { Storage.certificates.appendingPathComponent(id.uuidString, isDirectory: true) }
    var p12URL: URL { folder.appendingPathComponent("certificate.p12") }
    var profileURL: URL { folder.appendingPathComponent("profile.mobileprovision") }
    var keyDERURL: URL { folder.appendingPathComponent("key.der") }
    var certDERURL: URL { folder.appendingPathComponent("cert.der") }

    var expiresSoonest: Date? {
        [certExpiration, profileExpiration].compactMap { $0 }.min()
    }

    var isExpired: Bool { (expiresSoonest ?? .distantFuture) <= Date() }

    var statusText: String {
        if isExpired { return "Expired" }
        if !matchesProfile { return "Profile doesn't include this certificate" }
        return "Valid"
    }

    func loadProfile() -> ProvisioningProfile? {
        guard let d = try? Data(contentsOf: profileURL) else { return nil }
        return try? ProvisioningProfile(data: d)
    }
}

@MainActor
final class CertificateStore: ObservableObject {
    @Published private(set) var records: [CertificateRecord] = []
    @Published var activeID: UUID? {
        didSet { UserDefaults.standard.set(activeID?.uuidString, forKey: "certs.active") }
    }

    private let file = "certificates.json"

    init() {
        records = Storage.load([CertificateRecord].self, from: file) ?? []
        if let s = UserDefaults.standard.string(forKey: "certs.active"), let id = UUID(uuidString: s), records.contains(where: { $0.id == id }) {
            activeID = id
        } else {
            activeID = records.first?.id
        }
    }

    var active: CertificateRecord? { records.first { $0.id == activeID } }

    private func persist() { Storage.save(records, to: file) }

    func remove(_ r: CertificateRecord) {
        try? FileManager.default.removeItem(at: r.folder)
        Keychain.delete(account: r.id.uuidString)
        records.removeAll { $0.id == r.id }
        if activeID == r.id { activeID = records.first?.id }
        persist()
    }

    func password(for r: CertificateRecord) -> String { Keychain.get(account: r.id.uuidString) ?? "" }

    /// Imports a .p12 + password + .mobileprovision (already copied out of Files).
    func importCertificate(p12: URL, profile: URL, password: String) async throws -> CertificateRecord {
        let record = try await Task.detached(priority: .userInitiated) {
            try CertificateStore.buildRecord(p12: p12, profile: profile, password: password)
        }.value
        Keychain.set(password, account: record.id.uuidString)
        records.append(record)
        if activeID == nil || records.count == 1 { activeID = record.id }
        persist()
        return record
    }

    nonisolated static func buildRecord(p12: URL, profile: URL, password: String) throws -> CertificateRecord {
        let fm = FileManager.default
        let profileData = try Data(contentsOf: profile)
        let prof = try ProvisioningProfile(data: profileData)

        let id = UUID()
        let folder = Storage.certificates.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? (folder as NSURL).setResourceValue(URLFileProtection.complete, forKey: .fileProtectionKey)
        do {
            try fm.copyItem(at: p12, to: folder.appendingPathComponent("certificate.p12"))
            try profileData.write(to: folder.appendingPathComponent("profile.mobileprovision"))

            var certDER: Data
            var mode = CertificateRecord.KeyMode.p12
            let scratch = Storage.tempFolder()
            defer { try? fm.removeItem(at: scratch) }
            switch Native.extractP12(folder.appendingPathComponent("certificate.p12"), password: password, into: scratch) {
            case .success(let (_, certURL)):
                certDER = try Data(contentsOf: certURL)
            case .failure(let opensslError):
                // Fallback: Apple's own PKCS#12 importer (handles legacy encodings), then hand zsign
                // the raw key + certificate.
                let pair = try appleImport(p12: p12, password: password, opensslError: opensslError.message)
                certDER = pair.cert
                try pair.key.write(to: folder.appendingPathComponent("key.der"), options: .completeFileProtection)
                guard Native.keyMatches(keyPath: folder.appendingPathComponent("key.der"), certDER: certDER) else {
                    throw AppError("The private key in this .p12 doesn't match its certificate.")
                }
                mode = .extractedDER
            }
            try certDER.write(to: folder.appendingPathComponent("cert.der"))

            let info = Native.certInfo(der: certDER)
            let matches = prof.developerCertificates.contains(certDER)
            return CertificateRecord(
                id: id,
                commonName: info?.cn ?? "Certificate",
                teamID: info?.ou.isEmpty == false ? info!.ou : prof.teamID,
                teamName: prof.teamName.isEmpty ? (info?.o ?? "") : prof.teamName,
                serial: info?.serial ?? "",
                certExpiration: info.map { Date(timeIntervalSince1970: $0.notAfter) },
                profileName: prof.name,
                profileKind: prof.kind.rawValue,
                profileExpiration: prof.expirationDate,
                profileAppID: prof.applicationIdentifier,
                deviceCount: prof.provisionedDevices.count,
                matchesProfile: matches,
                entitlementsXML: prof.entitlementsXML,
                keyMode: mode,
                importedAt: Date()
            )
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    nonisolated static func appleImport(p12: URL, password: String, opensslError: String) throws -> (key: Data, cert: Data) {
        let data = try Data(contentsOf: p12)
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &items)
        if status == errSecAuthFailed { throw AppError("Wrong password for this .p12.") }
        guard status == errSecSuccess, let arr = items as? [[String: Any]], let first = arr.first,
              let idRef = first[kSecImportItemIdentity as String] else {
            throw AppError("Couldn't read this .p12 (\(opensslError)).")
        }
        let identity = idRef as! SecIdentity
        var cert: SecCertificate?
        var key: SecKey?
        SecIdentityCopyCertificate(identity, &cert)
        SecIdentityCopyPrivateKey(identity, &key)
        guard let c = cert, let k = key else { throw AppError("The .p12 has no certificate or private key.") }
        var err: Unmanaged<CFError>?
        guard let keyData = SecKeyCopyExternalRepresentation(k, &err) as Data? else {
            throw AppError("iOS wouldn't export the private key from this .p12.")
        }
        return (keyData, SecCertificateCopyData(c) as Data)
    }
}
