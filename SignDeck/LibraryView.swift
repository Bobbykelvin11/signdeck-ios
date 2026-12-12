import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var showImporter = false
    @State private var showURLPrompt = false
    @State private var urlText = ""
    @State private var importing = false
    @State private var shareItem: SignedItem?

    var body: some View {
        NavigationStack {
            List {
                if !library.downloads.isEmpty {
                    Section("Downloading") {
                        ForEach(Array(library.downloads.values).sorted { $0.name < $1.name }) { d in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(d.name).font(.subheadline.weight(.semibold))
                                ProgressView(value: d.progress)
                                Text(d.status).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    if library.items.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "shippingbox").font(.largeTitle).foregroundStyle(.secondary)
                            Text("No apps yet").font(.headline)
                            Text("Import an .ipa from Files, paste a direct link, or download one from the Sources tab.")
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 24)
                    }
                    ForEach(library.items) { item in
                        NavigationLink(value: item) {
                            HStack(spacing: 12) {
                                AppIconView(url: item.appURL.flatMap { app in (try? InfoPlist(contentsOf: app.appendingPathComponent("Info.plist"))).flatMap { IPAInspector.bestIcon(appURL: app, info: $0) } })
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(.headline)
                                    Text(item.bundleID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    Text("v\(item.version) (\(item.build)) · \(Storage.sizeString(item.sizeBytes))").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .onDelete { idx in idx.map { library.items[$0] }.forEach(library.remove) }
                } header: { Text("Apps") }

                if !library.signed.isEmpty {
                    Section("Signed") {
                        ForEach(library.signed) { s in
                            HStack(spacing: 12) {
                                AppIconView(url: s.iconURL, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.name).font(.subheadline.weight(.semibold))
                                    Text("\(s.bundleID) · v\(s.version)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    Text("\(s.certificateName) · \(s.signedAt.shortText)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button { shareItem = s } label: { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless)
                            }
                        }
                        .onDelete { idx in idx.map { library.signed[$0] }.forEach(library.remove) }
                    }
                }
            }
            .navigationTitle("SignDeck")
            .navigationDestination(for: LibraryItem.self) { IPADetailView(item: $0) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { showImporter = true } label: { Label("Import from Files", systemImage: "folder") }
                        Button { urlText = ""; showURLPrompt = true } label: { Label("Download from URL", systemImage: "link") }
                    } label: { Image(systemName: "plus.circle.fill") }
                }
            }
            .overlay { if importing { ProgressView("Unpacking…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.ipa, .zip], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                importing = true
                Task {
                    for u in urls {
                        do {
                            let local = try Storage.copyPicked(u)
                            try await library.importIPA(at: local, origin: "Files")
                            try? FileManager.default.removeItem(at: local)
                        } catch { library.lastError = error.localizedDescription }
                    }
                    importing = false
                }
            }
            .alert("Download IPA", isPresented: $showURLPrompt) {
                TextField("https://example.com/app.ipa", text: $urlText).textInputAutocapitalization(.never).keyboardType(.URL)
                Button("Download") {
                    let t = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let u = URL(string: t.hasPrefix("http") ? t : "https://" + t) { library.download(u, name: u.lastPathComponent) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Paste a direct HTTPS link to an .ipa file.") }
            .alert("Something went wrong", isPresented: Binding(get: { library.lastError != nil }, set: { if !$0 { library.lastError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(library.lastError ?? "") }
            .sheet(item: $shareItem) { s in ShareSheet(items: [s.url]) }
        }
    }
}

extension LibraryItem: Hashable {
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct IPADetailView: View {
    let item: LibraryItem
    @State private var summary: AppBundleSummary?
    @State private var error: String?

    var body: some View {
        List {
            if let s = summary {
                Section {
                    HStack(spacing: 14) {
                        AppIconView(url: s.iconURL, size: 72)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(s.displayName).font(.title3.bold())
                            Text(s.bundleID).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink { SignView(item: item, summary: s) } label: {
                        Label("Modify & Sign", systemImage: "signature").font(.headline)
                    }
                }
                Section("Info") {
                    row("Version", s.shortVersion)
                    row("Build", s.buildVersion)
                    row("Minimum iOS", s.minimumOSVersion.isEmpty ? "—" : s.minimumOSVersion)
                    row("Executable", s.executable)
                    row("Architectures", s.architectures.isEmpty ? "—" : s.architectures.joined(separator: ", "))
                    row("Devices", s.deviceFamily.map { $0 == 1 ? "iPhone" : ($0 == 2 ? "iPad" : "Other") }.joined(separator: ", "))
                    row("Size", Storage.sizeString(item.sizeBytes))
                    if s.isEncrypted {
                        Label("App Store encrypted. It can't be re-signed.", systemImage: "lock.fill").foregroundStyle(.orange).font(.footnote)
                    }
                }
                Section("Frameworks (\(s.frameworks.count))") {
                    if s.frameworks.isEmpty { Text("None").foregroundStyle(.secondary) }
                    ForEach(s.frameworks, id: \.self) { Text($0).font(.callout.monospaced()) }
                }
                Section("Extensions (\(s.plugIns.count + s.watchApps.count))") {
                    if s.plugIns.isEmpty && s.watchApps.isEmpty { Text("None").foregroundStyle(.secondary) }
                    ForEach(s.plugIns, id: \.self) { Label($0, systemImage: "puzzlepiece.extension") }
                    ForEach(s.watchApps, id: \.self) { Label($0, systemImage: "applewatch") }
                }
                Section("Linked libraries (\(s.linkedLibraries.count))") {
                    ForEach(s.linkedLibraries, id: \.self) { Text($0).font(.caption.monospaced()).lineLimit(2) }
                }
                Section {
                    NavigationLink("Browse Info.plist") { PlistBrowserView(appURL: s.appURL) }
                }
            } else if let e = error {
                Text(e).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard summary == nil else { return }
            guard let app = item.appURL else { error = "The unpacked app is missing. Import it again."; return }
            do { summary = try IPAInspector.inspect(appURL: app) } catch { self.error = error.localizedDescription }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k); Spacer(); Text(v).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
    }
}

struct PlistBrowserView: View {
    let appURL: URL
    @State private var info: InfoPlist?

    var body: some View {
        List {
            if let info = info {
                ForEach(info.sortedKeys, id: \.self) { k in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(k).font(.caption.monospaced().weight(.semibold))
                        Text(info.summary(k)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
            }
        }
        .navigationTitle("Info.plist")
        .task { info = try? InfoPlist(contentsOf: appURL.appendingPathComponent("Info.plist")) }
    }
}
