import Foundation

@MainActor
final class SourcesStore: ObservableObject {
    @Published private(set) var urls: [String] = []
    @Published private(set) var sources: [String: AppSource] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var refreshing = false

    private let urlsKey = "sources.urls"
    private let seededKey = "sources.seeded.v1"

    init() {
        let d = UserDefaults.standard
        if !d.bool(forKey: seededKey) {
            d.set(DefaultSources.urls, forKey: urlsKey)
            d.set(true, forKey: seededKey)
        }
        urls = d.stringArray(forKey: urlsKey) ?? []
        sources = Storage.load([String: AppSource].self, from: "sources-cache.json") ?? [:]
    }

    private func persist() {
        UserDefaults.standard.set(urls, forKey: urlsKey)
        Storage.save(sources, to: "sources-cache.json")
    }

    struct Entry: Identifiable { var url: String; var source: AppSource?; var id: String { url } }
    struct SearchHit: Identifiable { var source: String; var app: SourceApp; var id: String { source + "|" + app.id } }

    var orderedSources: [Entry] { urls.map { Entry(url: $0, source: sources[$0]) } }

    func allApps(matching query: String) -> [SearchHit] {
        var out: [SearchHit] = []
        for u in urls {
            guard let s = sources[u] else { continue }
            for a in s.apps where a.matches(query) { out.append(SearchHit(source: s.name, app: a)) }
        }
        return out
    }

    /// Adds a source after checking that it's a valid AltStore-format JSON.
    func add(_ text: String) async throws {
        guard let url = SourceURLNormalizer.normalize(text) else { throw AppError("That doesn't look like a link.") }
        let key = url.absoluteString
        guard !urls.contains(key) else { throw AppError("This source is already added.") }
        let src = try await fetch(url)
        urls.append(key)
        sources[key] = src
        errors[key] = nil
        persist()
    }

    func remove(_ key: String) {
        urls.removeAll { $0 == key }
        sources[key] = nil
        errors[key] = nil
        persist()
    }

    func move(from: IndexSet, to: Int) {
        urls.move(fromOffsets: from, toOffset: to)
        persist()
    }

    func restoreDefaults() {
        for u in DefaultSources.urls where !urls.contains(u) { urls.append(u) }
        persist()
        Task { await refreshAll() }
    }

    func refreshAll() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let list = urls
        await withTaskGroup(of: (String, Result<AppSource, Error>).self) { group in
            for key in list {
                guard let url = URL(string: key) else { continue }
                group.addTask { [weak self] in
                    guard let self = self else { return (key, .failure(AppError("Cancelled"))) }
                    do { return (key, .success(try await self.fetch(url))) } catch { return (key, .failure(error)) }
                }
            }
            for await (key, result) in group {
                switch result {
                case .success(let s): sources[key] = s; errors[key] = nil
                case .failure(let e): errors[key] = e.localizedDescription
                }
            }
        }
        persist()
    }

    nonisolated func fetch(_ url: URL) async throws -> AppSource {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        req.setValue("SignDeck/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AppError("The source answered \(http.statusCode).")
        }
        do {
            return try AppSource.parse(data, sourceURL: url)
        } catch {
            throw AppError("This link isn't an AltStore-format source.")
        }
    }
}
