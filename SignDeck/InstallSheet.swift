import SwiftUI

/// "Install on Device" screen: one-time trust setup, then a one-tap install served from this iPhone.
struct InstallSheet: View {
    let item: SignedItem
    @ObservedObject private var installer = LocalInstaller.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("install.relayTemplate") private var relayTemplate = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        AppIconView(url: item.iconURL, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.headline)
                            Text("\(item.bundleID) · v\(item.version)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                content
                Section {
                    ShareLink(item: item.url) { Label("Share signed IPA instead", systemImage: "square.and.arrow.up") }
                } footer: {
                    Text("The certificate's provisioning profile must include this iPhone's UDID, or iOS will refuse the install.")
                }
            }
            .navigationTitle("Install on Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task {
                if installer.item?.id != item.id || installer.phase == .idle { await installer.prepare(item) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                Task { await installer.recheckTrust() }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch installer.phase {
        case .idle, .preparing:
            Section { HStack(spacing: 10) { ProgressView(); Text(installer.detail.isEmpty ? "Preparing…" : installer.detail) } }
        case .needsTrust:
            Section {
                Text("One-time setup (about a minute)").font(.headline)
                Text("iOS only installs apps over a trusted HTTPS connection. SignDeck makes its own private certificate on this iPhone and serves your app from 127.0.0.1, which is this iPhone itself. Nothing leaves the phone. You trust the certificate once.")
                    .font(.footnote).foregroundStyle(.secondary)
                step(1, "Tap Install trust profile. In Safari tap Allow, then Close.")
                step(2, "Open Settings → Profile Downloaded (at the top) → Install.")
                step(3, "Open Settings → General → About → Certificate Trust Settings and switch on \"SignDeck Local CA\".")
                step(4, "Come back to SignDeck. It checks automatically.")
                Button { installer.openTrustProfile() } label: { Label("Install trust profile", systemImage: "checkmark.shield").font(.headline) }
                if let f = installer.trustProfileFile {
                    ShareLink(item: f) { Label("Share profile (open it from Files)", systemImage: "square.and.arrow.up") }
                }
                Button("I've done it. Check again") { Task { await installer.recheckTrust() } }
            } header: { Text("Trust SignDeck Local CA") } footer: {
                if !installer.detail.isEmpty { Text(installer.detail) }
            }
        case .ready:
            Section {
                Label("Trusted. Ready to install.", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                Button { installer.startInstall() } label: {
                    HStack { Spacer(); Label("Install \(item.name)", systemImage: "arrow.down.app.fill").font(.headline); Spacer() }
                }
                .buttonStyle(.borderedProminent)
                Text("SignDeck opens Safari, iOS asks \"Install \(item.name)?\", and you tap Install. Then keep SignDeck open for a few seconds until the icon appears on your Home Screen.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !relayTemplate.isEmpty {
                Section {
                    Button { installer.startInstallViaRelay(template: relayTemplate) } label: { Label("Install through my HTTPS relay", systemImage: "arrow.triangle.branch") }
                } footer: { Text("Uses the relay link from Settings.") }
            }
        case .installing:
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Installing…", systemImage: "arrow.down.circle.fill").font(.headline).foregroundStyle(.orange)
                    Text("Keep SignDeck open for a few seconds until the icon appears.").font(.subheadline)
                    ProgressView(value: installer.progress)
                    Text(installer.detail).font(.footnote).foregroundStyle(.secondary)
                }
                Button("Open the install prompt again") { installer.startInstall() }
                Button("Stop", role: .destructive) { installer.stop() }
            }
        case .finished:
            Section {
                Label("Sent to iOS", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.headline)
                Text(installer.detail).font(.footnote).foregroundStyle(.secondary)
                Button("Done") { installer.stop(); dismiss() }
            }
        case .failed(let message):
            Section {
                Label("Couldn't install", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                Text(message).font(.footnote)
                Button("Try again") { Task { await installer.prepare(item) } }
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.caption.bold()).frame(width: 22, height: 22).background(Circle().fill(Color.accentColor.opacity(0.2)))
            Text(text).font(.callout)
        }
    }
}
