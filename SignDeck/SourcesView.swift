import SwiftUI

struct SourcesView: View {
    @EnvironmentObject var sources: SourcesStore
    @EnvironmentObject var library: LibraryStore
    @State private var search = ""
    @State private var showAdd = false
    @State private var newURL = ""
    @State private var adding = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            List {
                if search.isEmpty {
                    Section {
                        Button { newURL = ""; showAdd = true } label: { Label("Add Source URL", systemImage: "plus.circle.fill").font(.headline) }
                        if sources.urls.isEmpty {
                            Text("No sources yet. Add any AltStore, SideStore or Feather source link.").font(.footnote).foregroundStyle(.secondary)
                            Button("Restore starter sources") { sources.restoreDefaults() }
                        }
                    }
                    Section("Sources") {
                        ForEach(sources.orderedSources) { entry in
                            NavigationLink { SourceDetailView(url: entry.url) } label: {
                                HStack(spacing: 12) {
                                    AppIconView(url: nil, remote: entry.source?.iconURL ?? entry.source?.apps.first?.iconURL, size: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.source?.name ?? URL(string: entry.url)?.host ?? entry.url).font(.subheadline.weight(.semibold))
                                        if let err = sources.errors[entry.url] {
                                            Text(err).font(.caption).foregroundStyle(.red).lineLimit(2)
                                        } else {
                                            Text("\(entry.source?.apps.count ?? 0) apps · \(URL(string: entry.url)?.host ?? "")").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                        .onDelete { idx in idx.map { sources.urls[$0] }.forEach(sources.remove) }
                        .onMove { sources.move(from: $0, to: $1) }
                    }
                } else {
                    let results = sources.allApps(matching: search)
                    Section("\(results.count) results") {
                        ForEach(results) { r in SourceAppRow(app: r.app, sourceName: r.source) }
                    }
                }
            }
            .navigationTitle("Sources")
            .searchable(text: $search, prompt: "Search all sources")
            .refreshable { await sources.refreshAll() }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { EditButton() }
                ToolbarItem(placement: .primaryAction) {
                    if sources.refreshing { ProgressView() } else {
                        Button { Task { await sources.refreshAll() } } label: { Image(systemName: "arrow.clockwise") }
                    }
                }
            }
            .task { if sources.sources.isEmpty || sources.sources.count < sources.urls.count { await sources.refreshAll() } }
            .alert("Add Source", isPresented: $showAdd) {
                TextField("https://example.com/apps.json", text: $newURL).textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                Button("Add") {
                    let text = newURL
                    Task {
                        adding = true
                        do { try await sources.add(text) } catch { errorText = error.localizedDescription }
                        adding = false
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Paste an AltStore-format source link.") }
            .alert("Couldn't add source", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorText ?? "") }
            .overlay { if adding { ProgressView("Checking source…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        }
    }
}

struct SourceDetailView: View {
    @EnvironmentObject var sources: SourcesStore
    let url: String

    var body: some View {
        let src = sources.sources[url]
        List {
            if let s = src {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.name).font(.title3.bold())
                        if let sub = s.subtitle { Text(sub).font(.footnote).foregroundStyle(.secondary) }
                        Text(url).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                Section("Apps (\(s.apps.count))") {
                    ForEach(s.apps) { SourceAppRow(app: $0, sourceName: nil) }
                }
            } else if let e = sources.errors[url] {
                Text(e).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(src?.name ?? "Source")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await sources.refreshAll() }
    }
}

struct SourceAppRow: View {
    @EnvironmentObject var library: LibraryStore
    let app: SourceApp
    let sourceName: String?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                AppIconView(url: nil, remote: app.iconURL, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.subheadline.weight(.semibold))
                    Text([app.developerName, app.resolvedVersion.map { "v\($0)" }, sourceName].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if let sub = app.subtitle { Text(sub).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                downloadButton
            }
            if let d = app.resolvedDescription, !d.isEmpty {
                Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(expanded ? nil : 2)
                    .onTapGesture { expanded.toggle() }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var downloadButton: some View {
        if let url = app.resolvedDownloadURL {
            if let d = library.downloads[url.absoluteString] {
                ProgressView(value: d.progress).frame(width: 54)
            } else {
                Button("GET") { library.download(url, name: app.name) }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
            }
        } else {
            Text("No IPA").font(.caption2).foregroundStyle(.secondary)
        }
    }
}
