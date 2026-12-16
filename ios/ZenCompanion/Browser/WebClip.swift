import Foundation
import Network
import UIKit
import WebKit

/// Add to Home Screen without Apple's web-browser entitlement: a Web Clip,
/// the configuration profile iOS installs as a Home Screen icon.
///
/// The icon opens the site as a fullscreen web app on Safari's engine. The
/// profile is handed to iOS through Safari: a one-off server on 127.0.0.1
/// serves it for a minute, and Safari offers to download it; Settings then
/// installs it. When Safari can't be opened, Apple's save screen keeps the
/// file for Files instead.
@MainActor
enum WebClip {
    /// Asks for the icon's name, then builds and hands over the profile.
    static func offer(for model: MiniBrowserModel) {
        guard let page = model.effectiveURL, ["http", "https"].contains(page.scheme?.lowercased() ?? ""),
              let presenter = BrowserDownloads.topViewController() else { return }
        let suggested = Self.suggestedName(title: model.pageTitle, url: page)
        let alert = UIAlertController(
            title: String(localized: "Add to Home Screen"),
            message: String(localized: "Safari opens next and asks to download a profile: tap Allow. Then open Settings, tap Profile Downloaded and Install. The icon appears on your Home Screen."),
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.text = suggested
            field.placeholder = String(localized: "Name")
            field.clearButtonMode = .whileEditing
        }
        let name: () -> String = {
            let typed = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return typed.isEmpty ? suggested : typed
        }
        alert.addAction(UIAlertAction(title: String(localized: "Add"), style: .default) { _ in
            Task { await make(page: page, name: name(), webView: model.webView, model: model) }
        })
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.preferredAction = alert.actions.first
        presenter.present(alert, animated: true)
    }

    private static func suggestedName(title: String, url: URL) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = url.host?.replacingOccurrences(of: "www.", with: "") ?? "Web"
        guard !trimmed.isEmpty else { return host }
        // A Home Screen label shows about a dozen characters: the part of the
        // title before " - " or " | " is usually the site's name.
        let first = trimmed.components(separatedBy: CharacterSet(charactersIn: "|–—")).first ?? trimmed
        let short = first.components(separatedBy: " - ").first?.trimmingCharacters(in: .whitespaces) ?? first
        return short.isEmpty ? host : String(short.prefix(30))
    }

    private static func make(page: URL, name: String, webView: WKWebView?, model: MiniBrowserModel) async {
        let icon = await siteIcon(page: page, webView: webView) ?? letterIcon(for: page, name: name)
        guard let profile = profile(page: page, name: name, icon: icon) else {
            model.showNotice(String(localized: "Couldn\u{2019}t make the Home Screen icon."))
            return
        }
        let fileName = safeFileName(name) + ".mobileconfig"
        if await ProfileServer.shared.serve(profile, named: fileName) {
            return
        }
        saveToFiles(profile, fileName: fileName, model: model)
    }

    // MARK: - The profile

    static func profile(page: URL, name: String, icon: UIImage) -> Data? {
        let target = page
        let clipID = UUID().uuidString
        var clip: [String: Any] = [
            "PayloadType": "com.apple.webClip.managed",
            "PayloadVersion": 1,
            "PayloadIdentifier": "io.github.leo9481.zenbrowser.webclip.\(clipID)",
            "PayloadUUID": clipID,
            "PayloadDisplayName": name,
            "Label": name,
            "URL": target.absoluteString,
            "IsRemovable": true,
            "Precomposed": true,
            "FullScreen": true,
        ]
        if let png = icon.pngData() { clip["Icon"] = png }
        let profileID = UUID().uuidString
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": "io.github.leo9481.zenbrowser.webclip.profile.\(profileID)",
            "PayloadUUID": profileID,
            "PayloadDisplayName": String(localized: "\(name) on the Home Screen"),
            "PayloadDescription": String(localized: "Adds \(name) to the Home Screen as a web app."),
            "PayloadOrganization": "Iris",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": [clip],
        ]
        return try? PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    private static func safeFileName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        return cleaned.isEmpty ? "Home-Screen-icon" : String(cleaned.prefix(40))
    }

    // MARK: - The icon

    /// The site's own icon, best first (touch icons near 180 px), as a
    /// 180 px square. With the VPN on, it is fetched through the tunnel, and
    /// not at all while the tunnel is down.
    private static func siteIcon(page: URL, webView: WKWebView?) async -> UIImage? {
        var html: String?
        if let webView {
            html = try? await webView.evaluateJavaScript("document.head ? document.head.outerHTML : ''") as? String
        }
        let candidates = FaviconDiscovery.candidates(html: html, finalURL: webView?.url ?? page, pageURL: page)
            .filter { !FaviconDiscovery.isSvgIcon($0) }
        guard let session = BrowserVPN.shared.iconSession() else { return nil }
        for url in candidates.prefix(4) {
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let image = FaviconDecoder.image(from: data),
                  image.size.width >= 32 else { continue }
            return square(image)
        }
        return nil
    }

    private static let side: CGFloat = 180

    /// The icon centred on a white square; a small one is not blown up past
    /// twice its size.
    private static func square(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let large = image.size.width >= side * 0.75
            let target = large ? side : min(side * 0.7, image.size.width * 2)
            let scale = target / max(image.size.width, image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
    }

    /// No icon to be had: the name's first letter on a colour of its own.
    private static func letterIcon(for page: URL, name: String) -> UIImage {
        let letter = String(name.first(where: { $0.isLetter || $0.isNumber }) ?? "W").uppercased()
        let hue = CGFloat(abs((page.host ?? name).hashValue % 360)) / 360
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            UIColor(hue: hue, saturation: 0.55, brightness: 0.75, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let font = UIFont.systemFont(ofSize: 96, weight: .semibold)
            let text = NSAttributedString(string: letter, attributes: [.font: font, .foregroundColor: UIColor.white])
            let size = text.size()
            text.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2))
        }
    }

    // MARK: - Fallback: Files

    private static func saveToFiles(_ profile: Data, fileName: String, model: MiniBrowserModel) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        guard (try? profile.write(to: file, options: .atomic)) != nil,
              let presenter = BrowserDownloads.topViewController() else { return }
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        presenter.present(picker, animated: true)
        model.showNotice(String(localized: "Saved for Files: open it there, then Settings \u{203A} Profile Downloaded \u{203A} Install."), symbol: "plus.app")
    }
}

/// Serves one profile on 127.0.0.1 for a minute, so Safari can download it,
/// then stops. The address carries a random token; nothing else is served.
@MainActor
final class ProfileServer {
    static let shared = ProfileServer()

    private var listener: NWListener?
    private var stopTask: Task<Void, Never>?
    private var background: UIBackgroundTaskIdentifier = .invalid

    /// Starts serving and opens Safari at it; false when Safari can't be opened.
    func serve(_ profile: Data, named fileName: String) async -> Bool {
        stop()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let path = "/\(token)/\(fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "profile.mobileconfig")"
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        guard let listener = try? NWListener(using: parameters) else { return false }
        self.listener = listener
        listener.newConnectionHandler = { connection in
            Self.answer(connection, path: path, profile: profile)
        }
        let port: UInt16? = await withCheckedContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume(returning: listener.port?.rawValue)
                case .failed, .cancelled:
                    resumed = true
                    continuation.resume(returning: nil)
                default:
                    break
                }
            }
            // A serial queue: its updates come one at a time, so `resumed`
            // is never read and written at once.
            listener.start(queue: DispatchQueue(label: "io.github.leo9481.zenbrowser.webclip", qos: .userInitiated))
        }
        guard let port else {
            stop()
            return false
        }
        // The app goes to the background as Safari opens; it keeps serving
        // for the minute that takes.
        background = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.stop() }
        }
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            self?.stop()
        }
        // Safari through its own scheme first; failing that, the default
        // browser, which hands a profile to Settings when it is Safari.
        for scheme in ["x-safari-http", "http"] {
            guard let url = URL(string: "\(scheme)://127.0.0.1:\(port)\(path)") else { continue }
            if await UIApplication.shared.open(url) { return true }
        }
        stop()
        return false
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        listener?.cancel()
        listener = nil
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
    }

    /// One HTTP request: the profile for its own address, 404 for anything else.
    private nonisolated static func answer(_ connection: NWConnection, path: String, profile: Data) {
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = request.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let found = parts.count >= 2 && (parts[0] == "GET" || parts[0] == "HEAD") && String(parts[1]) == path
            var response: Data
            if found {
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/x-apple-aspen-config\r\nContent-Length: \(profile.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                response = Data(header.utf8)
                if parts[0] == "GET" { response.append(profile) }
            } else {
                response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
            }
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
