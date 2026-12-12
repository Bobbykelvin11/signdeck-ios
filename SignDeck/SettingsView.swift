import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var sources: SourcesStore
    @AppStorage("install.relayTemplate") private var relayTemplate = ""
    @State private var cleared = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://your-relay.example/manifest?url={url}", text: $relayTemplate)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).font(.callout)
                    if !relayTemplate.isEmpty && InstallManifest.relayManifestURL(template: relayTemplate, localManifest: URL(string: "http://127.0.0.1/m.plist")!) == nil {
                        Text("Must start with https:// and contain {url}.").font(.caption).foregroundStyle(.red)
                    }
                } header: { Text("Install on Device") } footer: {
                    Text("iOS installs apps only from an HTTPS manifest. SignDeck serves the signed IPA and manifest from this iPhone, and your HTTPS relay must return that manifest (it receives the local manifest link as {url}). Without a relay, use Share → Files, Sideloadly, AltStore or SideStore. The certificate's profile must include this iPhone.")
                }

                Section("Sources") {
                    Button("Restore starter sources") { sources.restoreDefaults() }
                    Text("Starter sources are open-source and indie collections (AltGallery, Quantum Source, SideStore Team Picks, AltStore, SideStore, Feather, UTM, Provenance, stux). Modded or closed-app copies are hidden. Delete any you don't want.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("Storage") {
                    Button(cleared ? "Cleared" : "Clear temporary files") { library.clearWorkFiles(); cleared = true }
                    LabeledContent("Library apps", value: "\(library.items.count)")
                    LabeledContent("Signed IPAs", value: "\(library.signed.count)")
                }

                Section("About") {
                    LabeledContent("SignDeck", value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "")
                    LabeledContent("Signing engine", value: "zsign \(Native.zsignVersion) + OpenSSL")
                    Text("SignDeck signs apps on your iPhone with your own certificate. It doesn't include, and won't add, subscription unlockers, in-app purchase bypasses or cracked apps. Only sign and modify apps you own or that are open source.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("zsign © zhlynn (MIT). minizip © Gilles Vollant (zlib license). OpenSSL (Apache 2.0) via krzyzanowskim/OpenSSL.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
        }
    }
}
