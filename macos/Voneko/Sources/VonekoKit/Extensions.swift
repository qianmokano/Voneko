import Foundation

// MARK: Plugins (`internal/extensions`; the daemon enables them only in
// developer mode and otherwise answers `extensions_unavailable`)

public struct PluginContribution: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var labelZh: String?
    /// `sidebar` (its own page) or `proxy` (a panel on the proxy page).
    public var location: String
    public var after: String?
    /// Relative path of the page inside the plugin package.
    public var entry: String

    public func title(chinese: Bool) -> String {
        if chinese, let labelZh, !labelZh.isEmpty { return labelZh }
        return label
    }
}

public struct InstalledPlugin: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var version: String
    public var description: String?
    public var author: String?
    public var homepage: String?
    public var permissions: [String]?
    public var contributions: [PluginContribution]?
    public var enabled: Bool
    public var backendAvailable: Bool?
    public var backendRunning: Bool?
    public var backendError: String?
    public var installedAt: String?
    public var sha256: String?
}

private struct PluginInstallURL: Codable, Sendable {
    var url: String
    var sha256: String
}

public extension VonekoClient {
    func plugins() async throws -> [InstalledPlugin] {
        try await get("/extensions")
    }

    func setPlugin(id: String, enabled: Bool) async throws -> InstalledPlugin {
        try await send("PUT", "/extensions/\(Self.escape(id))", body: EnabledRequest(enabled: enabled))
    }

    func uninstallPlugin(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/extensions/\(Self.escape(id))")
    }

    /// Downloads and installs a package from a public HTTPS URL. An empty
    /// checksum skips verification.
    func installPlugin(url: String, sha256: String = "") async throws -> InstalledPlugin {
        try await slowClient.send("POST", "/extensions/install-url", body: PluginInstallURL(url: url, sha256: sha256))
    }

    /// Installs a plugin `.zip` package.
    func installPlugin(package: Data, filename: String, sha256: String = "") async throws -> InstalledPlugin {
        let form = MultipartForm(fields: ["sha256": sha256], file: (name: "package", filename: filename, data: package))
        return try await slowClient.upload("/extensions/upload", body: form.body, contentType: form.contentType)
    }
}

/// A minimal `multipart/form-data` body.
public struct MultipartForm: Sendable {
    public let boundary: String
    public let body: [UInt8]

    public var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    public init(
        fields: [String: String],
        file: (name: String, filename: String, data: Data),
        boundary: String = "Voneko-" + UUID().uuidString
    ) {
        self.boundary = boundary
        var body: [UInt8] = []
        func line(_ text: String) { body += Array((text + "\r\n").utf8) }
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) where !value.isEmpty {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"\(Self.quoted(name))\"")
            line("")
            line(value)
        }
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"\(Self.quoted(file.name))\"; filename=\"\(Self.quoted(file.filename))\"")
        line("Content-Type: application/zip")
        line("")
        body += Array(file.data)
        line("")
        line("--\(boundary)--")
        self.body = body
    }

    private static func quoted(_ value: String) -> String {
        String(value.unicodeScalars.filter { $0 != "\"" && $0 != "\r" && $0 != "\n" })
    }
}

// MARK: Plugin page routing

/// Maps URLs of the `vocat-plugin://<plugin-id>/…` scheme that hosts plugin
/// pages onto daemon paths. A page sees its own package as the origin, the
/// same as the web UI's same-origin frame did:
///
/// - `/api/…` goes to the daemon's API (including its own
///   `/api/extensions/<id>/backend/…`);
/// - `/plugin-assets/<id>/…` and every other path are files in the package.
public enum PluginRoute {
    public static let scheme = "vocat-plugin"

    public static func pageURL(pluginID: String, entry: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = pluginID
        components.path = "/" + entry
        return components.url
    }

    /// The daemon path for a request from `pluginID`'s page, or nil when the
    /// URL belongs to another plugin or tries to leave the package.
    public static func daemonPath(for url: URL, pluginID: String, method: String = "GET") -> String? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == pluginID.lowercased() else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains(where: { $0 == ".." || $0 == "." || $0.removingPercentEncoding == ".." }) { return nil }
        let query = components.percentEncodedQuery.map { "?" + $0 } ?? ""

        if path == "/api" || path.hasPrefix("/api/") {
            return path + query
        }
        guard method == "GET" || method == "HEAD" else { return nil }
        let ownAssets = "/plugin-assets/\(pluginID)/"
        if path.hasPrefix("/plugin-assets/") {
            return path.hasPrefix(ownAssets) ? path + query : nil
        }
        guard path != "/" else { return nil }
        return "/plugin-assets/\(pluginID)" + path + query
    }
}

// MARK: Device configuration (`PUT /devices/{id}` with `{config}`)

/// The stored device configuration, kept as a document so that saving
/// writes back every field exactly as read except the ones edited.
public typealias DeviceConfigDocument = [String: JSONValue]

private struct DeviceConfigEnvelope: Codable, Sendable {
    var config: DeviceConfigDocument
}

public extension VonekoClient {
    func deviceConfig(id: String) async throws -> DeviceConfigDocument {
        let envelope: DeviceConfigEnvelope = try await document("GET", "/devices/\(Self.escape(id))/config")
        return envelope.config
    }

    /// Saves the configuration; the SIM PIN reads back masked and the mask
    /// keeps the stored PIN.
    func saveDeviceConfig(id: String, _ config: DeviceConfigDocument) async throws -> DeviceConfigDocument {
        let envelope: DeviceConfigEnvelope = try await document(
            "PUT", "/devices/\(Self.escape(id))", body: DeviceConfigEnvelope(config: config)
        )
        return envelope.config
    }

    /// Removes the device from Voneko. The hardware is not touched and is
    /// discovered again on the next rescan.
    func deleteDevice(id: String) async throws {
        let _: EmptyResponse = try await send("DELETE", "/devices/\(Self.escape(id))")
    }
}
