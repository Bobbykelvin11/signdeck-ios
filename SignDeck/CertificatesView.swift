import SwiftUI
import UniformTypeIdentifiers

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

    enum Picking { case p12, profile }
    @State private var picking: Picking = .p12
    @State private var showPicker = false
    @State private var p12: URL?
    @State private var profile: URL?
    @State private var profilePreview: ProvisioningProfile?
    @State private var password = ""
    @State private var working = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Files") {
                    Button { picking = .p12; showPicker = true } label: {
                        HStack { Label("Certificate (.p12)", systemImage: "key"); Spacer(); Text(p12?.lastPathComponent ?? "Choose").foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Button { picking = .profile; showPicker = true } label: {
                        HStack { Label("Profile (.mobileprovision)", systemImage: "doc.badge.gearshape"); Spacer(); Text(profile?.lastPathComponent ?? "Choose").foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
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
                Section {
                    Button {
                        importNow()
                    } label: {
                        HStack { Spacer(); if working { ProgressView() } else { Text("Import").font(.headline) }; Spacer() }
                    }
                    .disabled(p12 == nil || profile == nil || working)
                }
            }
            .navigationTitle("Import Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .fileImporter(isPresented: $showPicker, allowedContentTypes: picking == .p12 ? [.p12File, .pkcs12, .data] : [.mobileProvision, .data]) { res in
                guard case .success(let url) = res else { return }
                do { assign(try Storage.copyPicked(url)) } catch { errorText = error.localizedDescription }
            }
            .alert("Import failed", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorText ?? "") }
            .onAppear {
                inbox.pending.forEach(assign)
                inbox.pending.removeAll()
            }
        }
    }

    private func assign(_ url: URL) {
        if url.pathExtension.lowercased() == "mobileprovision" || (picking == .profile && url.pathExtension.lowercased() != "p12") {
            profile = url
            profilePreview = (try? Data(contentsOf: url)).flatMap { try? ProvisioningProfile(data: $0) }
            if profilePreview == nil { errorText = "That file isn't a valid provisioning profile."; profile = nil }
        } else {
            p12 = url
        }
    }

    private func importNow() {
        guard let p12 = p12, let profile = profile else { return }
        working = true
        Task {
            do {
                _ = try await certs.importCertificate(p12: p12, profile: profile, password: password)
                dismiss()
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
