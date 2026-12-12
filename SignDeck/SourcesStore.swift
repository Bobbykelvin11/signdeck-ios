import Foundation

@MainActor
final class SourcesStore: ObservableObject {
    @Published private(set) var urls: [String] = []
    @Published private(set) var sources: [String: AppSource] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var loading: Set<String> = []
    @Published private(set) var lastRefresh: Date?

    private let urlsKey = "sources.urls"
    private let seededKey = "sources.seeded.v2"
    /// Starter sources shipped in 1.0 that 1.1 replaces with larger, cleaner ones.
    private let retiredStarters: Set<String> = [
        "https://ish.app/altstore.json", "https://altstore.oatmealdome.me", "https://alt.crystall1ne.dev",
    ]

    init() {
        let d = UserDefaults.standard
        var list = d.stringArray(forKey: urlsKey) ?? []
        if !d.bool(forKey: seededKey) {
            list.removeAll { retiredStarters.contains($0) }
            for u in DefaultSources.urls where !list.contains(u) { list.append(u) }
            d.set(list, forKey: urlsKey)
            d.set(true, forKey: seededKey)
        }
        urls = list
        sources = Storage.load([String: AppSource].self, from: "sources-cache.json") ?? [:]
    }

    private func persist() {
        UserDefaults.standard.set(urls, forKey: urlsKey)
        Storage.save(sources, to: "sources-cache.json")
    }

    struct Entry: Identifiable { var url: String; var source: AppSource?; var id: String { url } }
    struct SearchHit: Identifiable { var source: String; var app: SourceApp; var id: String { source + "|" + app.id } }

    var orderedSources: [Entry] { urls.map { Entry(url: $0, source: sources[$0]) } }
    var totalApps: Int { urls.reduce(0) { $0 + (sources[$1]?.apps.count ?? 0) } }
    var isLoading: Bool { !loading.isEmpty }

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
        loading.insert(key)
        defer { loading.remove(key) }
        let src = try await SourcesStore.fetch(url)
        urls.append(key)
        sources[key] = src
        errors[key] = nil
        persist()
    }

    func remove(_ key: String) {
        urls.removeAll { $0 == key }
        sources[key] = nil
        errors[key] = nil
        loading.remove(key)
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

    /// Loads on tab appear: only what is missing or older than 15 minutes, unless forced.
    func refreshIfNeeded() async {
        let stale = lastRefresh.map { Date().timeIntervalSince($0) > 900 } ?? true
        let missing = urls.contains { sources[$0] == nil }
        if stale || missing { await refreshAll() }
    }

    /// Every source loads on its own, so the first ones show up as soon as they answer.
    func refreshAll() async {
        let list = urls.filter { !loading.contains($0) }
        guard !list.isEmpty else { return }
        for k in list { loading.insert(k) }
        await withTaskGroup(of: (String, Result<AppSource, Error>).self) { group in
            for key in list {
                guard let url = URL(string: key) else { loading.remove(key); continue }
                group.addTask {
                    do { return (key, .success(try await SourcesStore.fetch(url))) } catch { return (key, .failure(error)) }
                }
            }
            for await (key, result) in group {
                loading.remove(key)
                guard urls.contains(key) else { continue }
                switch result {
                case .success(let s): sources[key] = s; errors[key] = nil
                case .failure(let e): errors[key] = e.localizedDescription
                }
            }
        }
        lastRefresh = Date()
        persist()
    }

    nonisolated static func fetch(_ url: URL) async throws -> AppSource {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        req.setValue("SignDeck/1.1 (iOS)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: req) }
        catch let e as URLError {
            switch e.code {
            case .notConnectedToInternet: throw AppError("No internet connection.")
            case .timedOut: throw AppError("The source took too long to answer.")
            case .cannotFindHost, .dnsLookupFailed: throw AppError("Can't find that server. Check the link.")
            default: throw AppError(e.localizedDescription)
            }
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AppError("The source answered \(http.statusCode).")
        }
        do {
            // Parsing a large source (hundreds of apps) happens off the main thread.
            return try AppSource.parse(data, sourceURL: url)
        } catch {
            throw AppError("This link isn't an AltStore-format source.")
        }
    }
}
