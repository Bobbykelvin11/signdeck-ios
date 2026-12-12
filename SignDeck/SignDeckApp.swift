import SwiftUI
import UniformTypeIdentifiers

@main
struct SignDeckApp: App {
    @StateObject private var certs = CertificateStore()
    @StateObject private var library = LibraryStore()
    @StateObject private var sources = SourcesStore()
    @StateObject private var settings = AppSettings()
    @StateObject private var router = AppRouter()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(certs)
                .environmentObject(library)
                .environmentObject(sources)
                .environmentObject(settings)
                .environmentObject(router)
        }
    }
}

final class AppSettings: ObservableObject {
    @AppStorage("install.relayTemplate") var relayTemplate: String = ""
    @AppStorage("sign.zipLevel") var zipLevel: Int = 6
}

enum Tab: Hashable { case library, sources, certificates, settings }

/// Lets any screen switch tabs (for example "Get apps from Sources" on the empty Library).
final class AppRouter: ObservableObject {
    @Published var tab: Tab = .library
}

struct RootView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var certs: CertificateStore
    @EnvironmentObject var sources: SourcesStore
    @EnvironmentObject var router: AppRouter
    @State private var openError: String?

    var body: some View {
        TabView(selection: $router.tab) {
            LibraryView().tabItem { Label("Library", systemImage: "square.stack.3d.up") }.tag(Tab.library)
            SourcesView().tabItem { Label("Sources", systemImage: "globe") }.tag(Tab.sources)
            CertificatesView().tabItem { Label("Certificates", systemImage: "checkmark.seal") }.tag(Tab.certificates)
            SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }.tag(Tab.settings)
        }
        .onOpenURL { url in handleOpen(url) }
        .alert("Couldn't open file", isPresented: Binding(get: { openError != nil }, set: { if !$0 { openError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(openError ?? "") }
    }

    /// "Open in SignDeck" from Files / Safari / source links.
    private func handleOpen(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "signdeck" || scheme == "altstore" || scheme == "sidestore" {
            router.tab = .sources
            Task {
                do { try await sources.add(url.absoluteString) } catch { openError = error.localizedDescription }
            }
            return
        }
        guard url.isFileURL else { return }
        let ext = url.pathExtension.lowercased()
        do {
            let local = try Storage.copyPicked(url)
            if ext == "ipa" {
                router.tab = .library
                Task {
                    do { try await library.importIPA(at: local, origin: "Files") } catch { openError = error.localizedDescription }
                    try? FileManager.default.removeItem(at: local)
                }
            } else if ext == "p12" || ext == "mobileprovision" {
                router.tab = .certificates
                CertificateInbox.shared.pending.append(local)
            }
        } catch {
            openError = error.localizedDescription
        }
    }
}

/// Files opened from outside before the import sheet is shown.
final class CertificateInbox: ObservableObject {
    static let shared = CertificateInbox()
    @Published var pending: [URL] = []
}

/// UIKit share sheet.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct AppIconView: View {
    let url: URL?
    var remote: URL? = nil
    var size: CGFloat = 52

    var body: some View {
        Group {
            if let url = url, let img = UIImage(contentsOfFile: url.path) {
                Image(uiImage: img).resizable()
            } else if let remote = remote {
                AsyncImage(url: remote) { phase in
                    if let image = phase.image { image.resizable() } else { placeholder }
                }
            } else {
                placeholder
            }
        }
        .aspectRatio(contentMode: .fill)
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).stroke(Color.primary.opacity(0.08)))
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "app.dashed").foregroundStyle(.white.opacity(0.8)).font(.system(size: size * 0.4))
        }
    }
}

extension Date {
    var shortText: String { formatted(date: .abbreviated, time: .omitted) }
}
