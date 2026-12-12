import Foundation
import UIKit

struct LibraryItem: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var bundleID: String
    var version: String
    var build: String
    var origin: String
    var sizeBytes: Int64
    var importedAt: Date

    var folder: URL { Storage.library.appendingPathComponent(id.uuidString, isDirectory: true) }
    var appURL: URL? { IPAInspector.findApp(in: folder) }
}

struct SignedItem: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var bundleID: String
    var version: String
    var fileName: String
    var certificateName: String
    var signedAt: Date
    var sizeBytes: Int64

    var url: URL { Storage.signed.appendingPathComponent(fileName) }
    var iconURL: URL { Storage.signed.appendingPathComponent(".icons/\(id.uuidString).png") }
}

struct DownloadState: Identifiable, Equatable {
    var id: String
    var name: String
    var progress: Double
    var status: String
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var items: [LibraryItem] = []
    @Published private(set) var signed: [SignedItem] = []
    @Published var downloads: [String: DownloadState] = [:]
    @Published var lastError: String?

    private var observers: [String: NSKeyValueObservation] = [:]

    init() {
        items = Storage.load([LibraryItem].self, from: "library.json") ?? []
        signed = (Storage.load([SignedItem].self, from: "signed.json") ?? []).filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    private func persist() {
        Storage.save(items, to: "library.json")
        Storage.save(signed, to: "signed.json")
    }

    func remove(_ item: LibraryItem) {
        try? FileManager.default.removeItem(at: item.folder)
        items.removeAll { $0.id == item.id }
        persist()
    }

    func remove(_ item: SignedItem) {
        try? FileManager.default.removeItem(at: item.url)
        try? FileManager.default.removeItem(at: item.iconURL)
        signed.removeAll { $0.id == item.id }
        persist()
    }

    func addSigned(_ s: SignedItem) {
        signed.insert(s, at: 0)
        persist()
    }

    /// Unpacks an .ipa file into the library.
    @discardableResult
    func importIPA(at file: URL, origin: String) async throws -> LibraryItem {
        let item = try await Task.detached(priority: .userInitiated) { () throws -> LibraryItem in
            let id = UUID()
            let folder = Storage.library.appendingPathComponent(id.uuidString, isDirectory: true)
            do {
                try IPAArchive.extract(ipa: file, to: folder)
                guard let app = IPAInspector.findApp(in: folder) else {
                    throw AppError("This file isn't an iOS app (no Payload/*.app inside).")
                }
                let s = try IPAInspector.inspect(appURL: app)
                return LibraryItem(id: id, name: s.displayName, bundleID: s.bundleID, version: s.shortVersion,
                                   build: s.buildVersion, origin: origin, sizeBytes: Storage.folderSize(folder), importedAt: Date())
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }.value
        items.insert(item, at: 0)
        persist()
        return item
    }

    /// Downloads an .ipa over HTTPS and imports it.
    func download(_ url: URL, name: String) {
        let key = url.absoluteString
        guard downloads[key] == nil else { return }
        guard url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" else {
            lastError = "Only http(s) links can be downloaded."
            return
        }
        downloads[key] = DownloadState(id: key, name: name, progress: 0, status: "Downloading…")
        let task = URLSession.shared.downloadTask(with: url) { [weak self] tmp, response, error in
            var kept: URL?
            var failure: String?
            if let error = error {
                failure = error.localizedDescription
            } else if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                failure = "The server answered \(http.statusCode)."
            } else if let tmp = tmp {
                let dst = Storage.downloads.appendingPathComponent(UUID().uuidString + ".ipa")
                do { try FileManager.default.moveItem(at: tmp, to: dst); kept = dst } catch { failure = error.localizedDescription }
            }
            Task { @MainActor in
                guard let self = self else { return }
                self.observers[key] = nil
                if let failure = failure {
                    self.downloads[key] = nil
                    self.lastError = "\(name): \(failure)"
                    return
                }
                guard let file = kept else { self.downloads[key] = nil; return }
                self.downloads[key]?.status = "Unpacking…"
                self.downloads[key]?.progress = 1
                do {
                    try await self.importIPA(at: file, origin: url.host ?? "Download")
                } catch {
                    self.lastError = "\(name): \(error.localizedDescription)"
                }
                try? FileManager.default.removeItem(at: file)
                self.downloads[key] = nil
            }
        }
        observers[key] = task.progress.observe(\.fractionCompleted) { [weak self] p, _ in
            let value = p.fractionCompleted
            Task { @MainActor in self?.downloads[key]?.progress = value }
        }
        task.resume()
    }

    func clearWorkFiles() {
        for dir in [Storage.work, Storage.downloads] {
            if let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                items.forEach { try? FileManager.default.removeItem(at: $0) }
            }
        }
        let tmp = FileManager.default.temporaryDirectory
        (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil))?.forEach { try? FileManager.default.removeItem(at: $0) }
    }
}
