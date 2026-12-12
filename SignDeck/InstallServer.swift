import Foundation
import UIKit
import AVFoundation

/// On-device "Install on Device".
///
/// SignDeck creates a private local certificate authority on this iPhone (OpenSSL, Native/SDSign/sd_https.cpp)
/// and serves the manifest and the signed IPA over HTTPS from 127.0.0.1. The CA is trusted once through a
/// configuration profile. Safari then opens a plain-HTTP local page that jumps to itms-services://, and iOS
/// downloads the app from this same iPhone. A background task and a silent audio session keep SignDeck alive
/// while iOS downloads the files.
@MainActor
final class LocalInstaller: ObservableObject {
    static let shared = LocalInstaller()

    enum Phase: Equatable {
        case idle, preparing, needsTrust, ready, installing, finished
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double = 0
    @Published private(set) var detail = ""
    @Published private(set) var item: SignedItem?
    @Published private(set) var trustProfileFile: URL?
    @Published private(set) var leafDaysLeft = 0

    private var https: OpaquePointer?
    private var http: OpaquePointer?
    private var links: LocalInstallLinks?
    private var totalBytes: Int64 = 0
    private var timer: Timer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var player: AVAudioPlayer?
    private var startedAt = Date()
    private var viaRelay = false

    private var tlsDir: URL { Storage.dir("LocalTLS") }

    // MARK: - Prepare

    /// Creates or renews the local certificate (the CA stays the same, so trust is a one-time step),
    /// starts both local servers and checks whether iOS already trusts the CA.
    func prepare(_ signed: SignedItem) async {
        stopServers()
        item = signed
        progress = 0
        viaRelay = false
        phase = .preparing
        detail = "Creating a private secure connection on this iPhone…"
        let dir = tlsDir.path

        let ensured = await Task.detached { () -> Result<Int32, AppError> in
            var err = [CChar](repeating: 0, count: 512)
            let n = err.count
            var renewed: Int32 = 0
            let ok = sd_tls_ensure(dir, 30, &renewed, &err, n)
            return ok == 1 ? .success(renewed) : .failure(AppError(String(cString: err)))
        }.value
        if case .failure(let e) = ensured { phase = .failed("Couldn't create the local certificate: \(e.message)"); return }

        guard let caDER = try? Data(contentsOf: tlsDir.appendingPathComponent("ca.der")),
              let profile = try? LocalTrustProfile.mobileconfig(caDER: caDER, caName: "SignDeck Local CA") else {
            phase = .failed("Couldn't read the local certificate authority.")
            return
        }
        let profileURL = tlsDir.appendingPathComponent("SignDeck-Local-CA.mobileconfig")
        try? profile.write(to: profileURL, options: .atomic)
        trustProfileFile = profileURL
        leafDaysLeft = Int(sd_tls_leaf_days_left(dir))

        var err = [CChar](repeating: 0, count: 512)
        let errLen = err.count
        guard let hs = sd_http_start(dir + "/leaf.pem", dir + "/leaf.key", 0, &err, errLen) else {
            phase = .failed("Couldn't start the secure local server: \(String(cString: err))")
            return
        }
        guard let hp = sd_http_start(nil, nil, 0, &err, errLen) else {
            sd_http_stop(hs)
            phase = .failed("Couldn't start the local page server: \(String(cString: err))")
            return
        }
        https = hs
        http = hp
        let l = LocalInstallLinks(httpPort: Int(sd_http_port(hp)), httpsPort: Int(sd_http_port(hs)))
        links = l

        let hasIcon = FileManager.default.fileExists(atPath: signed.iconURL.path)
        do {
            let manifest = try InstallManifest.xml(ipaURL: l.ipaURL, bundleID: signed.bundleID, version: signed.version, title: signed.name,
                                                   displayImageURL: hasIcon ? l.iconURL : nil, fullSizeImageURL: hasIcon ? l.iconURL : nil)
            let relayManifest = try InstallManifest.xml(ipaURL: l.plainIPAURL, bundleID: signed.bundleID, version: signed.version, title: signed.name)
            totalBytes = ((try? FileManager.default.attributesOfItem(atPath: signed.url.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard totalBytes > 0 else { throw AppError("The signed IPA is missing. Sign the app again.") }

            let ping = Data("ok".utf8)
            add(hs, "/ping", ping, "text/plain")
            add(hs, "/manifest.plist", manifest, "text/xml")
            sd_http_add_file(hs, "/app.ipa", signed.url.path, "application/octet-stream")
            if hasIcon { sd_http_add_file(hs, "/icon.png", signed.iconURL.path, "image/png") }

            add(hp, "/ping", ping, "text/plain")
            add(hp, "/trust.mobileconfig", profile, "application/x-apple-aspen-config")
            add(hp, "/relay-manifest.plist", relayManifest, "text/xml")
            sd_http_add_file(hp, "/app.ipa", signed.url.path, "application/octet-stream")
            if let html = l.installPageHTML(appName: signed.name) { add(hp, "/install", Data(html.utf8), "text/html; charset=utf-8") }
        } catch {
            stopServers()
            phase = .failed(error.localizedDescription)
            return
        }

        if await checkTrust() {
            phase = .ready
            detail = "Ready. SignDeck will serve \(signed.name) from this iPhone."
        } else {
            phase = .needsTrust
            detail = "One-time setup: trust SignDeck's private local certificate."
        }
    }

    private func add(_ server: OpaquePointer, _ path: String, _ data: Data, _ type: String) {
        data.withUnsafeBytes { raw in
            _ = sd_http_add_data(server, path, raw.bindMemory(to: UInt8.self).baseAddress, raw.count, type)
        }
    }

    // MARK: - Trust

    /// True when iOS trusts the local CA: a normal HTTPS request to the local server succeeds.
    func checkTrust() async -> Bool {
        guard let l = links else { return false }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(from: l.pingURL)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    func recheckTrust() async {
        guard phase == .needsTrust else { return }
        if await checkTrust() {
            phase = .ready
            detail = "Trusted. You can install now."
        }
    }

    /// Opens Safari on the local profile download. SignDeck keeps serving it in the background.
    func openTrustProfile() {
        guard let l = links else { return }
        keepAlive()
        UIApplication.shared.open(l.trustProfileURL) { [weak self] ok in
            if !ok { Task { @MainActor in self?.detail = "Couldn't open Safari. Use Share profile instead, then open it from Files." } }
        }
    }

    // MARK: - Install

    func startInstall() {
        guard let l = links, let itms = l.itmsURL else { return }
        begin()
        UIApplication.shared.open(l.installPageURL) { [weak self] ok in
            Task { @MainActor in
                guard let self = self, !ok else { return }
                // Fall back to opening the itms-services link directly.
                UIApplication.shared.open(itms) { ok2 in
                    if !ok2 { Task { @MainActor in self.fail("iOS wouldn't open the install link.") } }
                }
            }
        }
    }

    /// Optional fallback: the user's own HTTPS relay (Settings) serves the manifest; the IPA still comes from this iPhone.
    func startInstallViaRelay(template: String) {
        guard let l = links,
              let manifest = InstallManifest.relayManifestURL(template: template, localManifest: l.plainManifestURL),
              let itms = InstallManifest.installURL(manifestURL: manifest) else {
            fail("The relay link in Settings must start with https:// and contain {url}.")
            return
        }
        viaRelay = true
        begin()
        UIApplication.shared.open(itms) { [weak self] ok in
            if !ok { Task { @MainActor in self?.fail("iOS wouldn't open the install link.") } }
        }
    }

    private func begin() {
        keepAlive()
        phase = .installing
        progress = 0
        startedAt = Date()
        detail = "Installing… keep SignDeck open for a few seconds until the icon appears."
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard phase == .installing, let hs = https, let hp = http else { return }
        let path = "/app.ipa"
        let sent = max(sd_http_bytes_sent(hs, path), sd_http_bytes_sent(hp, path))
        if totalBytes > 0 { progress = min(1, Double(sent) / Double(totalBytes)) }
        let manifestHits = sd_http_hits(hs, "/manifest.plist") + sd_http_hits(hp, "/relay-manifest.plist")
        let failedTLS = sd_http_failed_handshakes(hs)
        if totalBytes > 0 && sent >= totalBytes {
            phase = .finished
            detail = "Sent to iOS. The app icon should appear on your Home Screen in a moment."
            timer?.invalidate()
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self = self, self.phase == .finished else { return }
                self.stop()
            }
        } else if sent > 0 {
            detail = "iOS is downloading the app from this iPhone… keep SignDeck open."
        } else if manifestHits > 0 {
            detail = "iOS asked for the app. Tap Install if the prompt is waiting."
        } else if failedTLS > 0 && !viaRelay {
            detail = "iOS refused the secure connection. Trust \"SignDeck Local CA\" in Settings → General → About → Certificate Trust Settings."
        } else if Date().timeIntervalSince(startedAt) > 600 {
            fail("Timed out waiting for iOS. Try again.")
        }
    }

    private func fail(_ message: String) {
        timer?.invalidate()
        phase = .failed(message)
        releaseKeepAlive()
    }

    // MARK: - Stop

    func stop() {
        timer?.invalidate()
        timer = nil
        stopServers()
        releaseKeepAlive()
        phase = .idle
        progress = 0
    }

    private func stopServers() {
        if let h = https { sd_http_stop(h) }
        if let h = http { sd_http_stop(h) }
        https = nil
        http = nil
        links = nil
    }

    // MARK: - Keep alive

    private func keepAlive() {
        if bgTask == .invalid {
            bgTask = UIApplication.shared.beginBackgroundTask(withName: "SignDeckInstall") { [weak self] in
                Task { @MainActor in self?.endBackgroundTask() }
            }
        }
        if player == nil {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                let p = try AVAudioPlayer(data: LocalInstaller.silentWAV())
                p.numberOfLoops = -1
                p.prepareToPlay()
                p.play()
                player = p
            } catch {
                player = nil
            }
        }
    }

    private func endBackgroundTask() {
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }

    private func releaseKeepAlive() {
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        endBackgroundTask()
    }

    /// One second of silence, 8 kHz mono 16-bit PCM.
    static func silentWAV() -> Data {
        let dataSize = 16000
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append(Data("RIFF".utf8)); u32(UInt32(36 + dataSize)); d.append(Data("WAVE".utf8))
        d.append(Data("fmt ".utf8)); u32(16); u16(1); u16(1); u32(8000); u32(16000); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(UInt32(dataSize))
        d.append(Data(count: dataSize))
        return d
    }
}
