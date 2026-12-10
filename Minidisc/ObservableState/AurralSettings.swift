import Foundation
import Observation
import SwiftSonic

@MainActor @Observable
final class AurralSettings {
    nonisolated struct ExternalAccount: Codable, Sendable {
        let url: URL
        let key: String
        let headers: [String: String]?
    }

    private let keychain: any KeychainServiceProtocol
    private let key = "aurral.externalAccount"
    private(set) var externalURL: URL?
    private var externalClient: AurralClient?
    private var detected: (ServerConnection.Version, AurralClient)?
    private var probedVersion: ServerConnection.Version?
    private var configurationRevision = 0

    init(keychain: any KeychainServiceProtocol) { self.keychain = keychain }

    func client(for version: ServerConnection.Version?) -> AurralClient? {
        if let externalClient { return externalClient }
        guard let detected, detected.0 == version else { return nil }
        return detected.1
    }

    func detect(_ service: any ServerServiceProtocol, access: ServerAccessSnapshot) async {
        if detected?.0 != access.connectionVersion { detected = nil }
        guard access.isOnline, let version = access.connectionVersion, version != probedVersion,
              let connection = try? await service.activeConnection(), connection.version == version else { return }
        let client = connection.makeSwiftSonicClient(requestTimeout: 5, retryPolicy: .none)
        guard let capabilities = try? await client.loadCapabilities(), !Task.isCancelled else { return }
        probedVersion = version
        if capabilities.serverType?.lowercased() == "aurral" {
            detected = (version, AurralClient(baseURL: connection.baseURL,
                credential: .account(username: connection.server.username, password: connection.credentials.password),
                headers: connection.credentials.customHeaders))
        }
    }

    func loadPersistedState() async {
        let revision = configurationRevision
        guard let account = try? await keychain.retrieve(ExternalAccount.self, forKey: key),
              revision == configurationRevision else { return }
        externalURL = account.url
        externalClient = AurralClient(baseURL: account.url, credential: .apiKey(account.key), headers: account.headers ?? [:])
    }

    func savedAccount() async throws -> ExternalAccount? {
        try await keychain.retrieve(ExternalAccount.self, forKey: key)
    }

    func connect(url: String, apiKey: String, headers: [String: String] = [:]) async throws {
        guard let address = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(address.scheme?.lowercased() ?? ""), address.host?.isEmpty == false,
              address.user == nil, address.password == nil, address.query == nil, address.fragment == nil else {
            throw URLError(.badURL)
        }
        let apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { throw URLError(.userAuthenticationRequired) }
        for (name, value) in headers {
            guard HeaderValidator.isValidName(name) else { throw MinidiscError.invalidHeaderName(key: name) }
            guard HeaderValidator.isValidValue(value) else { throw MinidiscError.invalidHeaderValue(key: name) }
        }
        let client = AurralClient(baseURL: address, credential: .apiKey(apiKey), headers: headers)
        _ = try await client.user()
        try await keychain.store(ExternalAccount(url: address, key: apiKey, headers: headers), forKey: key)
        configurationRevision += 1
        externalURL = address
        externalClient = client
    }

    func disconnect() async throws {
        try await keychain.delete(forKey: key)
        configurationRevision += 1
        externalURL = nil
        externalClient = nil
    }
}
