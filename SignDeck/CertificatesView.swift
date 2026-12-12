import SwiftUI

struct CertificatesView: View {
    @EnvironmentObject var certs: CertificateStore
    @State private var showImport = false

    var body: some View {
        NavigationStack {
            List {
                if certs.records.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.seal").font(.largeTitle).foregroundStyle(.secondary)
                        Text("No certificates").font(.headline)
                        Text("Import your .p12 certificate, its password and a matching .mobileprovision profile.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Import Certificate") { showImport = true }.buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                }
                ForEach(certs.records) { r in
                    NavigationLink { CertificateDetailView(record: r) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: certs.activeID == r.id ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(certs.activeID == r.id ? .green : .secondary)
                                .font(.title3)
                                .onTapGesture { certs.activeID = r.id }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.commonName).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text("\(r.profileKind) · Team \(r.teamID)").font(.caption).foregroundStyle(.secondary)
                                HStack(spacing: 6) {
                                    Circle().fill(r.isExpired || !r.matchesProfile ? Color.red : Color.green).frame(width: 7, height: 7)
                                    Text(r.statusText).font(.caption2)
                                    if let e = r.expiresSoonest { Text("· expires \(e.shortText)").font(.caption2).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                }
                .onDelete { idx in idx.map { certs.records[$0] }.forEach(certs.remove) }
            }
            .navigationTitle("Certificates")
            .toolbar {
                ToolbarItem(placement: .primaryAction) { Button { showImport = true } label: { Image(systemName: "plus.circle.fill") } }
            }
            .sheet(isPresented: $showImport) { CertificateImportView() }
            .onReceive(CertificateInbox.shared.$pending) { list in if !list.isEmpty { showImport = true } }
        }
    }
}

struct CertificateImportView: View {
    @EnvironmentObject var certs: CertificateStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var inbox = CertificateInbox.shared

    @State private var pick: PickRequest?
    @State private var p12: URL?
    @State private var profile: URL?
    @State private var profilePreview: ProvisioningProfile?
    @State private var password = ""
    @State private var working = false
    @State private var errorText: String?
    @State private var done: CertificateRecord?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { pick = PickRequest(kind: .p12) } label: {
                        HStack { Label("Certificate (.p12)", systemImage: "key"); Spacer(); Text(p12?.lastPathComponent ?? "Choose").foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Button { pick = PickRequest(kind: .mobileprovision) } label: {
                        HStack { Label("Profile (.mobileprovision)", systemImage: "doc.badge.gearshape"); Spacer(); Text(profile?.lastPathComponent ?? "Choose").foregroundStyle(.secondary).lineLimit(1) }
                    }
                } header: { Text("Files") } footer: { Text("Every file in Files is selectable. SignDeck checks the type after you pick.") }

                Section {
                    SecureField("Password (leave empty if none)", text: $password).textContentType(.password)
                } header: { Text("p12 password") } footer: { Text("Saved in the iOS Keychain on this iPhone only.") }

                if let p = profilePreview {
                    Section("Profile preview") {
                        LabeledContent("Name", value: p.name)
                        LabeledContent("Type", value: p.kind.rawValue)
                        LabeledContent("Team", value: "\(p.teamName) (\(p.teamID))")
                        LabeledContent("App ID", value: p.applicationIdentifier)
                        if let e = p.expirationDate { LabeledContent("Expires", value: e.shortText).foregroundColor(p.isExpired() ? .red : .primary) }
                        LabeledContent("Devices", value: p.provisionsAllDevices ? "All" : "\(p.provisionedDevices.count)")
                    }
                }
                if let d = done {
                    Section {
                        Label("Imported \(d.commonName)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        Text("\(d.profileKind) · Team \(d.teamID) · \(d.statusText)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button { importNow() } label: {
                        HStack { Spacer(); if working { ProgressView() } else { Text(done == nil ? "Import" : "Done").font(.headline) }; Spacer() }
                    }
                    .disabled((done == nil && (p12 == nil || profile == nil)) || working)
                }
            }
            .navigationTitle("Import Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .sheet(item: $pick) { req in
                DocumentPicker(allowsMultiple: false) { urls in
                    pick = nil
                    if let u = urls.first { assign(u, as: req.kind) }
                } onCancel: { pick = nil }
                .ignoresSafeArea()
            }
            .alert("Couldn't import", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorText ?? "") }
            .onAppear {
                for url in inbox.pending {
                    let ext = url.pathExtension.lowercased()
                    assign(url, as: ext == "mobileprovision" ? .mobileprovision : .p12, alreadyPrivate: true)
                }
                inbox.pending.removeAll()
            }
        }
    }

    private func assign(_ picked: URL, as kind: PickKind, alreadyPrivate: Bool = false) {
        do {
            let local = alreadyPrivate ? picked : try PickedFile.accept(picked, as: kind)
            let data = try Data(contentsOf: local)
            if kind == .mobileprovision {
                profilePreview = try ProvisioningProfile(data: data)
                profile = local
            } else {
                // PKCS#12 files start with an ASN.1 SEQUENCE (0x30).
                guard data.first == 0x30 else { throw PickedFile.Rejected(message: "\"\(local.lastPathComponent)\" isn't a valid .p12 certificate file.") }
                p12 = local
            }
            done = nil
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func importNow() {
        if done != nil { dismiss(); return }
        guard let p12 = p12, let profile = profile else { return }
        working = true
        Task {
            do {
                done = try await certs.importCertificate(p12: p12, profile: profile, password: password)
            } catch {
                errorText = error.localizedDescription
            }
            working = false
        }
    }
}

struct CertificateDetailView: View {
    @EnvironmentObject var certs: CertificateStore
    let record: CertificateRecord

    var body: some View {
        List {
            Section("Certificate") {
                LabeledContent("Common name", value: record.commonName)
                LabeledContent("Team ID", value: record.teamID)
                if !record.teamName.isEmpty { LabeledContent("Team", value: record.teamName) }
                if let e = record.certExpiration { LabeledContent("Expires", value: e.formatted(date: .long, time: .shortened)) }
                LabeledContent("Serial", value: record.serial).font(.caption.monospaced())
                LabeledContent("Status", value: record.statusText).foregroundColor(record.isExpired || !record.matchesProfile ? .red : .green)
            }
            Section("Provisioning profile") {
                LabeledContent("Name", value: record.profileName)
                LabeledContent("Type", value: record.profileKind)
                LabeledContent("App ID", value: record.profileAppID)
                if let e = record.profileExpiration { LabeledContent("Expires", value: e.formatted(date: .long, time: .shortened)) }
                LabeledContent("Devices", value: "\(record.deviceCount)")
            }
            Section("Entitlements") {
                Text(record.entitlementsXML).font(.caption2.monospaced()).textSelection(.enabled)
            }
            Section {
                Button(certs.activeID == record.id ? "Active certificate" : "Use for signing") { certs.activeID = record.id }
                    .disabled(certs.activeID == record.id)
                Button("Delete", role: .destructive) { certs.remove(record) }
            }
        }
        .navigationTitle(record.commonName)
        .navigationBarTitleDisplayMode(.inline)
    }
}
