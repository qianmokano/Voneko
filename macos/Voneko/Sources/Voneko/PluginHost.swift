import AppKit
import SwiftUI
import VonekoKit
import WebKit

/// A plugin's page, shown in its own sidebar entry or as a sheet.
struct PluginPageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    let pluginID: String
    let contributionID: String

    var body: some View {
        if let plugin = model.plugins.first(where: { $0.id == pluginID && $0.enabled }),
           let contribution = plugin.contributions?.first(where: { $0.id == contributionID }),
           let url = PluginRoute.pageURL(pluginID: plugin.id, entry: contribution.entry) {
            PluginWebView(pluginID: plugin.id, url: url, client: model.client)
                .navigationTitle(contribution.title(chinese: locale.language.languageCode?.identifier == "zh"))
                .navigationSubtitle(subtitle(plugin))
        } else {
            ContentUnavailableView(
                "插件不可用",
                systemImage: "puzzlepiece",
                description: Text("插件可能已被停用、卸载，或没有注册此页面。")
            )
        }
    }

    private func subtitle(_ plugin: InstalledPlugin) -> String {
        var parts = ["\(plugin.name) \(plugin.version)"]
        if plugin.backendAvailable == true && plugin.backendRunning != true {
            parts.append(String(localized: "后台未运行"))
        }
        return parts.joined(separator: " · ")
    }
}

struct PluginWebView: NSViewRepresentable {
    let pluginID: String
    let url: URL
    let client: VonekoClient

    func makeCoordinator() -> PluginWebCoordinator {
        PluginWebCoordinator(pluginID: pluginID)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(PluginSchemeHandler(pluginID: pluginID, client: client), forURLScheme: PluginRoute.scheme)
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.underPageBackgroundColor = .windowBackgroundColor
        view.load(URLRequest(url: url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}
}

/// Keeps the page inside its package; web links open in the browser.
@MainActor
final class PluginWebCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    let pluginID: String

    init(pluginID: String) {
        self.pluginID = pluginID
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if url.scheme == PluginRoute.scheme, url.host?.lowercased() == pluginID.lowercased() {
            return decisionHandler(.allow)
        }
        if url.scheme == "about" {
            return decisionHandler(.allow)
        }
        openExternally(url, userInitiated: action.navigationType == .linkActivated)
        decisionHandler(.cancel)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = action.request.url { openExternally(url, userInitiated: true) }
        return nil
    }

    /// The web UI let plugin frames use the microphone; macOS still asks.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone && origin.protocol == PluginRoute.scheme ? .prompt : .deny)
    }

    private func openExternally(_ url: URL, userInitiated: Bool) {
        guard userInitiated, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Serves `vocat-plugin://<id>/…` from the daemon socket.
@MainActor
final class PluginSchemeHandler: NSObject, WKURLSchemeHandler {
    let pluginID: String
    let client: VonekoClient
    private var active: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// Response headers passed back to the page. Cookies never are.
    private static let forwardedHeaders = ["content-type", "cache-control", "content-security-policy", "last-modified", "etag"]

    init(pluginID: String, client: VonekoClient) {
        self.pluginID = pluginID
        self.client = client
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let key = ObjectIdentifier(task)
        let request = task.request
        let method = request.httpMethod ?? "GET"
        guard let url = request.url,
              let path = PluginRoute.daemonPath(for: url, pluginID: pluginID, method: method) else {
            task.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        let body = request.httpBody.map(Array.init)
        let contentType = request.value(forHTTPHeaderField: "Content-Type") ?? "application/json"
        let accept = request.value(forHTTPHeaderField: "Accept") ?? "*/*"
        let client = client
        active[key] = Task { [weak self] in
            let result: Result<(head: HTTPResponseHead, body: [UInt8]), Error>
            do {
                result = .success(try await client.raw(method, path, body: body, contentType: contentType, accept: accept))
            } catch {
                result = .failure(error)
            }
            guard let self, self.active.removeValue(forKey: key) != nil else { return }
            switch result {
            case .success(let response):
                var headers: [String: String] = [:]
                for (name, value) in response.head.headers where Self.forwardedHeaders.contains(name.lowercased()) {
                    headers[name] = value
                }
                guard let reply = HTTPURLResponse(url: url, statusCode: response.head.status, httpVersion: "HTTP/1.1", headerFields: headers) else {
                    task.didFailWithError(URLError(.badServerResponse))
                    return
                }
                task.didReceive(reply)
                task.didReceive(Data(response.body))
                task.didFinish()
            case .failure(let error):
                task.didFailWithError(error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        // WebKit forbids touching a task after stop; dropping the entry makes
        // the request's completion a no-op.
        active.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}
