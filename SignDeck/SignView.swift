import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct SignView: View {
    let item: LibraryItem
    let summary: AppBundleSummary

    @EnvironmentObject var certs: CertificateStore
    @EnvironmentObject var library: LibraryStore
    @AppStorage("install.relayTemplate") private var relayTemplate = ""

    @State private var plan = ModificationPlan()
    @State private var displayName = ""
    @State private var bundleID = ""
    @State private var version = ""
    @State private var build = ""
    @State private var minOS = ""
    @State private var cloneIndex = 2
    @State private var photo: PhotosPickerItem?
    @State private var icon: UIImage?
    @State private var showInjectImporter = false
    @State private var showPlistEditor = false

    @State private var signing = false
    @State private var status = ""
    @State private var errorText: String?
    @State private var result: SignOutcome?
    @State private var showShare = false
    @State private var showExporter = false
    @State private var showInstallHelp = false
    @State private var showLog = false

    var body: some View {
        Form {
            certificateSection
            Section {
                Button {
                    var p = plan
                    p.applyClonePreset(original: InfoPlist(values: ["CFBundleIdentifier": summary.bundleID, "CFBundleDisplayName": summary.displayName]), index: cloneIndex)
                    bundleID = p.bundleID ?? bundleID
                    displayName = p.displayName ?? displayName
                    cloneIndex += 1
                } label: { Label("Clone App", systemImage: "plus.square.on.square") }
                Text("Adds a suffix to the bundle ID and name, so the copy installs next to the original. Tap again for a third copy.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Presets") }

            Section("Metadata") {
                field("Display name", $displayName, placeholder: summary.displayName)
                field("Bundle ID", $bundleID, placeholder: summary.bundleID).textInputAutocapitalization(.never).autocorrectionDisabled()
                field("Version", $version, placeholder: summary.shortVersion).keyboardType(.numbersAndPunctuation)
                field("Build", $build, placeholder: summary.buildVersion).keyboardType(.numbersAndPunctuation)
                if !bundleID.isEmpty && !BundleModifier.isValidBundleID(bundleID) {
                    Text("Bundle IDs can only use letters, numbers, dots and hyphens.").font(.caption).foregroundStyle(.red)
                }
                Toggle("Update extension bundle IDs too", isOn: $plan.rewritePlugInBundleIDs)
            }

            Section("App icon") {
                HStack(spacing: 14) {
                    AppIconView(url: icon == nil ? summary.iconURL : nil, size: 60)
                        .overlay { if let icon = icon { Image(uiImage: icon).resizable().scaledToFill().frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 13.5, style: .continuous)) } }
                    PhotosPicker(selection: $photo, matching: .images) { Label(icon == nil ? "Choose from Photos" : "Change icon", systemImage: "photo") }
                    if icon != nil { Spacer(); Button("Reset", role: .destructive) { icon = nil; photo = nil } }
                }
            }

            Section {
                Toggle("Enable Files app sharing", isOn: $plan.enableFileSharing)
                Toggle("Remove UISupportedDevices", isOn: $plan.removeSupportedDevices)
                HStack {
                    Toggle("Lower minimum iOS", isOn: Binding(get: { !minOS.isEmpty }, set: { minOS = $0 ? "15.0" : "" }))
                }
                if !minOS.isEmpty { field("Minimum iOS", $minOS, placeholder: "15.0").keyboardType(.decimalPad) }
                Toggle("Force full screen", isOn: $plan.forceFullScreen)
                Toggle("Add iPad support", isOn: $plan.enableIPadSupport)
                Toggle("Remove extensions (PlugIns)", isOn: $plan.stripPlugIns)
                Toggle("Remove Watch app", isOn: $plan.stripWatch)
            } header: { Text("Quick toggles") } footer: {
                Text("Removing extensions helps free Apple IDs, which allow only a few App IDs.")
            }

            Section {
                ForEach(plan.injections, id: \.self) { inj in
                    Label(inj.fileName, systemImage: inj.isFramework ? "shippingbox" : "puzzlepiece")
                }
                .onDelete { plan.injections.remove(atOffsets: $0) }
                Button { showInjectImporter = true } label: { Label("Add .dylib or .framework", systemImage: "plus") }
                if !plan.injections.isEmpty {
                    Toggle("Weak link (LC_LOAD_WEAK_DYLIB)", isOn: $plan.weakInject)
                    Toggle("Also inject into extensions", isOn: $plan.injectIntoExtensions)
                }
            } header: { Text("Inject your own libraries") } footer: {
                Text("Files are embedded in Frameworks/ and loaded at launch. Only inject code you wrote or are allowed to use.")
            }

            Section {
                Button { showPlistEditor = true } label: {
                    HStack {
                        Label("Info.plist editor", systemImage: "list.bullet.rectangle")
                        Spacer()
                        let n = plan.plistEdits.count + plan.plistRemovals.count
                        if n > 0 { Text("\(n) change\(n == 1 ? "" : "s")").foregroundStyle(.secondary) }
                    }
                }
            }

            Section {
                Button(action: startSigning) {
                    HStack {
                        Spacer()
                        if signing { ProgressView().padding(.trailing, 6) }
                        Text(signing ? status : "Sign App").font(.headline)
                        Spacer()
                    }
                }
                .disabled(signing || certs.active == nil || (!bundleID.isEmpty && !BundleModifier.isValidBundleID(bundleID)))
            }

            if let r = result { resultSection(r) }
        }
        .navigationTitle("Modify & Sign")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: photo) { newItem in
            guard let newItem = newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self), let img = UIImage(data: data) { icon = img }
            }
        }
        .fileImporter(isPresented: $showInjectImporter, allowedContentTypes: [.dylib, .framework, .folder, .zip, .data], allowsMultipleSelection: true) { res in
            guard case .success(let urls) = res else { return }
            for u in urls {
                do { plan.injections.append(try InjectionLibrary.store(u)) } catch { errorText = error.localizedDescription }
            }
        }
        .sheet(isPresented: $showPlistEditor) {
            NavigationStack { PlistEditorView(appURL: summary.appURL, edits: $plan.plistEdits, removals: $plan.plistRemovals) }
        }
        .sheet(isPresented: $showShare) { if let r = result { ShareSheet(items: [r.item.url]) } }
        .sheet(isPresented: $showLog) { NavigationStack { ScrollView { Text(result?.log ?? "").font(.caption2.monospaced()).padding() }.navigationTitle("zsign log") } }
        .fileExporter(isPresented: $showExporter, document: result.map { IPADocument(url: $0.item.url) }, contentType: .ipa, defaultFilename: result?.item.fileName ?? "Signed.ipa") { _ in }
        .alert("Install on this iPhone", isPresented: $showInstallHelp) {
            Button("Share / Open in…") { showShare = true }
            Button("Try direct install") { if let r = result { install(r.item, forceLocal: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("iOS only installs from an HTTPS manifest. Add an HTTPS relay link in Settings → Install to use one-tap install. Until then, share the signed IPA to Files, Sideloadly, AltStore or SideStore.")
        }
        .alert("Signing failed", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
    }

    @ViewBuilder private var certificateSection: some View {
        Section("Certificate") {
            if certs.records.isEmpty {
                Label("Import a certificate in the Certificates tab first.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else {
                Picker("Sign with", selection: $certs.activeID) {
                    ForEach(certs.records) { r in Text(r.commonName).tag(Optional(r.id)) }
                }
                if let a = certs.active {
                    HStack {
                        Text(a.profileName).font(.caption)
                        Spacer()
                        Text(a.statusText).font(.caption).foregroundColor(a.isExpired || !a.matchesProfile ? .red : .green)
                    }
                }
            }
        }
    }

    @ViewBuilder private func resultSection(_ r: SignOutcome) -> some View {
        Section {
            Label("Signed \(r.item.name)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            Text("\(r.item.fileName) · \(Storage.sizeString(r.item.sizeBytes))").font(.caption).foregroundStyle(.secondary)
            Button { install(r.item, forceLocal: false) } label: { Label("Install on Device", systemImage: "arrow.down.app") }
            Button { showShare = true } label: { Label("Share Signed IPA", systemImage: "square.and.arrow.up") }
            Button { showExporter = true } label: { Label("Save to Files", systemImage: "folder") }
            Button { showLog = true } label: { Label("View signing log", systemImage: "doc.text.magnifyingglass") }
        } header: { Text("Done") } footer: {
            Text("Signed IPAs are also kept in Files → On My iPhone → SignDeck → Signed.")
        }
    }

    private func field(_ title: String, _ text: Binding<String>, placeholder: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(placeholder, text: text).multilineTextAlignment(.trailing).foregroundStyle(.primary)
        }
    }

    private func buildPlan() -> ModificationPlan {
        var p = plan
        p.displayName = displayName.isEmpty ? nil : displayName
        p.bundleID = bundleID.isEmpty ? nil : bundleID
        p.shortVersion = version.isEmpty ? nil : version
        p.buildVersion = build.isEmpty ? nil : build
        p.minimumOSVersion = minOS.isEmpty ? nil : minOS
        return p
    }

    private func startSigning() {
        guard let cert = certs.active else { return }
        signing = true
        result = nil
        status = "Preparing…"
        let password = certs.password(for: cert)
        let p = buildPlan()
        let img = icon
        Task {
            do {
                let r = try await SigningService.sign(item: item, certificate: cert, password: password, plan: p, icon: img) { s in
                    Task { @MainActor in status = s }
                }
                library.addSigned(r.item)
                result = r
            } catch {
                errorText = error.localizedDescription
            }
            signing = false
        }
    }

    private func install(_ s: SignedItem, forceLocal: Bool) {
        do {
            let local = try InstallServer.shared.serve(item: s)
            var manifest: URL? = InstallManifest.relayManifestURL(template: relayTemplate, localManifest: local)
            if manifest == nil && forceLocal { manifest = local }
            guard let m = manifest, let itms = InstallManifest.installURL(manifestURL: m) else {
                showInstallHelp = true
                return
            }
            UIApplication.shared.open(itms) { ok in if !ok { showInstallHelp = true } }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// Exports an existing file with .fileExporter.
struct IPADocument: FileDocument {
    static var readableContentTypes: [UTType] { [.ipa] }
    let url: URL
    init(url: URL) { self.url = url }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url, options: .immediate)
    }
}

/// Keeps the user's own .dylib / .framework files inside the app container.
enum InjectionLibrary {
    static func store(_ picked: URL) throws -> ModificationPlan.Injection {
        let local = try Storage.copyPicked(picked)
        let fm = FileManager.default
        var candidate = local
        if local.pathExtension.lowercased() == "zip" {
            let out = Storage.tempFolder()
            try IPAArchive.extract(ipa: local, to: out)
            let items = (fm.enumerator(at: out, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
            guard let fw = items.first(where: { $0.pathExtension == "framework" || $0.pathExtension == "dylib" }) else {
                throw AppError("No .framework or .dylib inside that zip.")
            }
            candidate = fw
        }
        let ext = candidate.pathExtension.lowercased()
        if ext == "dylib" {
            guard let d = try? Data(contentsOf: candidate, options: .alwaysMapped), MachOInspector.isMachO(d) else {
                throw AppError("\(candidate.lastPathComponent) isn't a Mach-O library.")
            }
        } else if ext != "framework" {
            throw AppError("Pick a .dylib or .framework (zipped frameworks work too).")
        }
        let dst = Storage.injections.appendingPathComponent(candidate.lastPathComponent)
        if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
        try fm.copyItem(at: candidate, to: dst)
        return .init(path: dst.path)
    }
}
