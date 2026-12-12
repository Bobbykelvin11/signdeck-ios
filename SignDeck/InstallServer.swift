import Foundation
import Network
import UIKit

/// A tiny local HTTP server that serves a signed IPA, its icon and an itms-services manifest.
/// iOS only accepts an HTTPS manifest URL, so the manifest is passed through an HTTPS relay
/// the user configures in Settings (the IPA itself is still served from this phone).
final class InstallServer {
    static let shared = InstallServer()

    private var listener: NWListener?
    private var routes: [String: (type: String, file: URL?, data: Data?)] = [:]
    private let queue = DispatchQueue(label: "signdeck.install-server")
    private(set) var port: UInt16 = 0
    private var bgTask: UIBackgroundTaskIdentifier = .invalid

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    /// Starts (or restarts) serving the given signed app. Returns the local manifest URL.
    func serve(item: SignedItem) throws -> URL {
        stop()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredInterfaceType = .loopback
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: 0) ?? .any)
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        l.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
        guard let p = l.port?.rawValue, p > 0 else { l.cancel(); throw AppError("Couldn't start the local install server.") }
        listener = l
        port = p

        let ipaURL = baseURL.appendingPathComponent("app.ipa")
        let iconURL = baseURL.appendingPathComponent("icon.png")
        let hasIcon = FileManager.default.fileExists(atPath: item.iconURL.path)
        let manifest = try InstallManifest.xml(ipaURL: ipaURL, bundleID: item.bundleID, version: item.version, title: item.name,
                                               displayImageURL: hasIcon ? iconURL : nil, fullSizeImageURL: hasIcon ? iconURL : nil)
        routes = [
            "/app.ipa": ("application/octet-stream", item.url, nil),
            "/manifest.plist": ("text/xml", nil, manifest),
        ]
        if hasIcon { routes["/icon.png"] = ("image/png", item.iconURL, nil) }

        bgTask = UIApplication.shared.beginBackgroundTask(withName: "SignDeckInstall") { [weak self] in self?.stop() }
        return baseURL.appendingPathComponent("manifest.plist")
    }

    func stop() {
        listener?.cancel()
        listener = nil
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }

    private func handle(_ c: NWConnection) {
        c.start(queue: queue)
        c.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self = self, let data = data, let req = String(data: data, encoding: .utf8) else { c.cancel(); return }
            let parts = req.split(separator: "\r\n").first?.split(separator: " ") ?? []
            guard parts.count >= 2 else { c.cancel(); return }
            let method = String(parts[0])
            let path = String(parts[1].split(separator: "?").first ?? "")
            guard let route = self.routes[path] else {
                self.sendHeader(c, status: "404 Not Found", type: "text/plain", length: 9) { c.send(content: Data("Not found".utf8), completion: .contentProcessed { _ in c.cancel() }) }
                return
            }
            if let body = route.data {
                self.sendHeader(c, status: "200 OK", type: route.type, length: body.count) {
                    if method == "HEAD" { c.cancel(); return }
                    c.send(content: body, completion: .contentProcessed { _ in c.cancel() })
                }
            } else if let file = route.file, let h = try? FileHandle(forReadingFrom: file) {
                let size = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
                self.sendHeader(c, status: "200 OK", type: route.type, length: size) {
                    if method == "HEAD" { try? h.close(); c.cancel(); return }
                    self.stream(h, to: c)
                }
            } else {
                c.cancel()
            }
        }
    }

    private func sendHeader(_ c: NWConnection, status: String, type: String, length: Int, then: @escaping () -> Void) {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\nConnection: close\r\n\r\n"
        c.send(content: Data(head.utf8), completion: .contentProcessed { error in
            if error != nil { c.cancel() } else { then() }
        })
    }

    private func stream(_ h: FileHandle, to c: NWConnection) {
        let chunk = h.readData(ofLength: 512 * 1024)
        if chunk.isEmpty {
            try? h.close()
            c.send(content: nil, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            return
        }
        c.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil { try? h.close(); c.cancel(); return }
            self?.stream(h, to: c)
        })
    }
}
