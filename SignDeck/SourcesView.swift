import SwiftUI

struct SourcesView: View {
    @EnvironmentObject var sources: SourcesStore
    @State private var search = ""
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            List {
                if search.isEmpty {
                    Section {
                        Button { showAdd = true } label: { Label("Add Source URL", systemImage: "plus.circle.fill").font(.headline) }
                        if sources.urls.isEmpty {
                            Text("No sources yet. Add any AltStore, SideStore or Feather source link.").font(.footnote).foregroundStyle(.secondary)
                            Button("Restore starter sources") { sources.restoreDefaults() }
                        } else {
                            HStack(spacing: 8) {
                                if sources.isLoading { ProgressView().controlSize(.small) }
                                Text(sources.isLoading ? "Loading sources…" : "\(sources.totalApps) apps in \(sources.urls.count) sources")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section("Sources") {
                        ForEach(sources.orderedSources) { entry in
                            NavigationLink { SourceDetailView(url: entry.url) } label: { SourceRow(entry: entry) }
                        }
                        .onDelete { idx in idx.map { sources.urls[$0] }.forEach(sources.remove) }
                        .onMove { sources.move(from: $0, to: $1) }
                    }
                } else {
                    let results = sources.allApps(matching: search)
                    Section(sources.isLoading ? "\(results.count) results (still loading…)" : "\(results.count) results") {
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
                    if sources.isLoading { ProgressView() } else {
                        Button { Task { await sources.refreshAll() } } label: { Image(systemName: "arrow.clockwise") }
                    }
                }
            }
            .task { await sources.refreshIfNeeded() }
            .sheet(isPresented: $showAdd) { AddSourceSheet() }
        }
    }
}

struct SourceRow: View {
    @EnvironmentObject var sources: SourcesStore
    let entry: SourcesStore.Entry

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(url: nil, remote: entry.source?.iconURL ?? entry.source?.apps.first?.iconURL, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.source?.name ?? URL(string: entry.url)?.host ?? entry.url).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let err = sources.errors[entry.url] {
                    Text(err).font(.caption).foregroundStyle(.red).lineLimit(2)
                } else if sources.loading.contains(entry.url) && entry.source == nil {
                    Text("Loading…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(URL(string: entry.url)?.host ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if sources.loading.contains(entry.url) {
                ProgressView().controlSize(.small)
            } else if let s = entry.source {
                Text("\(s.apps.count)")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    .foregroundColor(.accentColor)
            } else if sources.errors[entry.url] != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
            }
        }
    }
}

struct AddSourceSheet: View {
    @EnvironmentObject var sources: SourcesStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var working = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/apps.json", text: $text)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Button("Paste from clipboard") { if let s = UIPasteboard.general.string { text = s } }
                } footer: { Text("Paste an AltStore, SideStore or Feather source link. altstore:// links work too.") }
                if let e = errorText {
                    Section { Label(e, systemImage: "xmark.octagon.fill").foregroundColor(.red).font(.callout) }
                }
                Section {
                    Button {
                        working = true
                        errorText = nil
                        Task {
                            do { try await sources.add(text); dismiss() } catch { errorText = error.localizedDescription }
                            working = false
                        }
                    } label: {
                        HStack { Spacer(); if working { ProgressView() } else { Text("Add Source").font(.headline) }; Spacer() }
                    }
                    .disabled(working || text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("Add Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

struct SourceDetailView: View {
    @EnvironmentObject var sources: SourcesStore
    let url: String
    @State private var search = ""

    var body: some View {
        let src = sources.sources[url]
        List {
            if let s = src {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.name).font(.title3.bold())
                        if let sub = s.subtitle { Text(sub).font(.footnote).foregroundStyle(.secondary) }
                        Text(url).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                        if s.hiddenCount > 0 {
                            Text("\(s.hiddenCount) modded or closed-app copies are hidden by SignDeck.").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                let apps = s.apps.filter { $0.matches(search) }
                Section("Apps (\(apps.count))") {
                    ForEach(apps) { SourceAppRow(app: $0, sourceName: nil) }
                }
            } else if let e = sources.errors[url] {
                VStack(alignment: .leading, spacing: 10) {
                    Label(e, systemImage: "exclamationmark.triangle.fill").foregroundColor(.red)
                    Button("Try again") { Task { await sources.refreshAll() } }
                }
            } else {
                HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            }
        }
        .searchable(text: $search, prompt: "Search this source")
        .navigationTitle(src?.name ?? "Source")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await sources.refreshAll() }
        .task { if sources.sources[url] == nil { await sources.refreshAll() } }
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
