import SwiftUI

enum LibrarySheet: Identifiable {
    case picker(PickRequest)
    case urlPrompt
    case share(SignedItem)
    case export(SignedItem)
    case install(SignedItem)

    var id: String {
        switch self {
        case .picker(let r): return "picker-\(r.id)"
        case .urlPrompt: return "url"
        case .share(let s): return "share-\(s.id)"
        case .export(let s): return "export-\(s.id)"
        case .install(let s): return "install-\(s.id)"
        }
    }
}

/// Pushes the Modify & Sign screen for a library app.
struct SignRoute: Hashable { let item: LibraryItem }

struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var certs: CertificateStore
    @EnvironmentObject var router: AppRouter
    @State private var path = NavigationPath()
    @State private var sheet: LibrarySheet?
    @State private var urlText = ""
    @State private var importing = false
    @State private var alertText: String?
    /// After the picker returns, open the sign screen for the imported app.
    @State private var signAfterImport = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                signSection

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
                            Text("Pick an .ipa from Files, paste a direct link, or get one from the Sources tab. Each app you add gets its own Sign button.")
                                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button { router.tab = .sources } label: { Label("Get apps from Sources", systemImage: "globe") }
                                .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 18)
                    }
                    ForEach(library.items) { item in
                        HStack(spacing: 12) {
                            NavigationLink(value: item) {
                                HStack(spacing: 12) {
                                    AppIconView(url: icon(for: item))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).font(.headline)
                                        Text(item.bundleID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        Text("v\(item.version) (\(item.build)) · \(Storage.sizeString(item.sizeBytes))").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            Button { path.append(SignRoute(item: item)) } label: {
                                Text("Sign").font(.subheadline.weight(.bold))
                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                    .background(Capsule().fill(Color.accentColor))
                                    .foregroundColor(.white)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .onDelete { idx in idx.map { library.items[$0] }.forEach(library.remove) }
                } header: { Text("Apps (\(library.items.count))") }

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
                                Button("Install") { sheet = .install(s) }
                                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
                                Menu {
                                    Button { sheet = .share(s) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                                    Button { sheet = .export(s) } label: { Label("Save to Files", systemImage: "folder") }
                                } label: { Image(systemName: "square.and.arrow.up") }
                            }
                        }
                        .onDelete { idx in idx.map { library.signed[$0] }.forEach(library.remove) }
                    }
                }
            }
            .navigationTitle("SignDeck")
            .navigationDestination(for: LibraryItem.self) { IPADetailView(item: $0) }
            .navigationDestination(for: SignRoute.self) { SignLoaderView(item: $0.item) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { pickIPA(signAfter: false) } label: { Label("Import from Files", systemImage: "folder") }
                        Button { urlText = ""; sheet = .urlPrompt } label: { Label("Download from URL", systemImage: "link") }
                    } label: { Image(systemName: "plus.circle.fill") }
                }
            }
            .overlay { if importing { ProgressView("Unpacking…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .sheet(item: $sheet) { s in sheetContent(s) }
            .alert("Something went wrong", isPresented: Binding(get: { alertText != nil || library.lastError != nil }, set: { if !$0 { alertText = nil; library.lastError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(alertText ?? library.lastError ?? "") }
        }
    }

    // MARK: - Sign section

    private var signSection: some View {
        Section {
            Button { pickIPA(signAfter: true) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "signature").font(.title2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sign an IPA").font(.headline)
                        Text("Pick an .ipa from Files, change what you want, then sign it.").font(.caption).opacity(0.9)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold))
                }
                .foregroundColor(.white)
                .padding(.vertical, 6)
            }
            .listRowBackground(Color.accentColor)
            if certs.records.isEmpty {
                Button { router.tab = .certificates } label: {
                    Label("Step 1: add your certificate (.p12 + .mobileprovision)", systemImage: "exclamationmark.triangle.fill").font(.footnote)
                }
                .foregroundColor(.orange)
            }
        }
    }

    private func icon(for item: LibraryItem) -> URL? {
        guard let app = item.appURL, let info = try? InfoPlist(contentsOf: app.appendingPathComponent("Info.plist")) else { return nil }
        return IPAInspector.bestIcon(appURL: app, info: info)
    }

    // MARK: - Picking

    private func pickIPA(signAfter: Bool) {
        signAfterImport = signAfter
        sheet = .picker(PickRequest(kind: .ipa))
    }

    @ViewBuilder private func sheetContent(_ s: LibrarySheet) -> some View {
        switch s {
        case .picker:
            DocumentPicker(allowsMultiple: true) { urls in
                sheet = nil
                importPicked(urls)
            } onCancel: { sheet = nil }
            .ignoresSafeArea()
        case .urlPrompt:
            NavigationStack {
                Form {
                    Section {
                        TextField("https://example.com/app.ipa", text: $urlText)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    } footer: { Text("Paste a direct HTTPS link to an .ipa file.") }
                    Section {
                        Button("Download") {
                            let t = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let u = URL(string: t.lowercased().hasPrefix("http") ? t : "https://" + t), u.host != nil {
                                sheet = nil
                                library.download(u, name: u.lastPathComponent)
                            } else {
                                alertText = "That doesn't look like a link."
                            }
                        }
                        .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .navigationTitle("Download IPA")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil } } }
            }
            .presentationDetents([.medium])
        case .install(let item):
            InstallSheet(item: item)
        case .share(let item):
            ShareSheet(items: [item.url])
        case .export(let item):
            ExportPicker(url: item.url) { sheet = nil }.ignoresSafeArea()
        }
    }

    private func importPicked(_ urls: [URL]) {
        let wantSign = signAfterImport
        signAfterImport = false
        importing = true
        Task {
            var imported: [LibraryItem] = []
            var problems: [String] = []
            for u in urls {
                do {
                    let local = try PickedFile.accept(u, as: .ipa)
                    let item = try await library.importIPA(at: local, origin: "Files")
                    imported.append(item)
                    try? FileManager.default.removeItem(at: local.deletingLastPathComponent())
                } catch {
                    problems.append(error.localizedDescription)
                }
            }
            importing = false
            if !problems.isEmpty { alertText = problems.joined(separator: "\n\n") }
            if wantSign, imported.count == 1, let item = imported.first { path.append(SignRoute(item: item)) }
        }
    }
}

extension LibraryItem: Hashable {
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// Loads the app summary, then shows the sign screen.
struct SignLoaderView: View {
    let item: LibraryItem
    @State private var summary: AppBundleSummary?
    @State private var error: String?

    var body: some View {
        Group {
            if let s = summary { SignView(item: item, summary: s) }
            else if let e = error { Text(e).foregroundStyle(.red).padding() }
            else { ProgressView("Opening…") }
        }
        .task {
            guard summary == nil else { return }
            guard let app = item.appURL else { error = "The unpacked app is missing. Import it again."; return }
            do { summary = try IPAInspector.inspect(appURL: app) } catch { self.error = error.localizedDescription }
        }
    }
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
