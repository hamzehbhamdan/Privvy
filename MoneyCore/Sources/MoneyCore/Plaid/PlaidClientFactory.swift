import Foundation

/// Which Plaid the app talks to. Demo never touches the network.
public enum PlaidMode: String, Codable, Sendable, CaseIterable {
    case demo, sandbox, production

    public var environment: PlaidEnvironment? {
        switch self {
        case .demo: nil
        case .sandbox: .sandbox
        case .production: .production
        }
    }
}

public enum PlaidClientError: Error, Sendable, Equatable, LocalizedError {
    case missingCredentials(PlaidEnvironment)

    public var errorDescription: String? {
        switch self {
        case .missingCredentials(let env): "Add your Plaid \(env.rawValue) client ID and secret in Settings first."
        }
    }
}

/// Builds the right `PlaidAPI` and `SyncEngine` for a mode.
public enum PlaidClientFactory {
    /// `demoToday` pins the synthetic dataset's last day; it defaults to today by the injected clock.
    public static func makeAPI(mode: PlaidMode, vault: any SecretVault,
                               transport: any HTTPTransport = URLSessionTransport(),
                               now: @Sendable () -> Date = { Date() },
                               demoToday: DayKey? = nil) throws -> any PlaidAPI {
        switch mode {
        case .demo:
            return MockPlaidAPI(today: demoToday ?? DayKey.today(now: now()))
        case .sandbox, .production:
            let environment: PlaidEnvironment = mode == .sandbox ? .sandbox : .production
            guard let credentials = try vault.plaidCredentials(for: environment) else {
                throw PlaidClientError.missingCredentials(environment)
            }
            return LivePlaidAPI(credentials: credentials, transport: transport)
        }
    }

    public static func make(mode: PlaidMode, store: any SyncStore, vault: any SecretVault,
                            transport: any HTTPTransport = URLSessionTransport(),
                            now: @escaping @Sendable () -> Date = { Date() },
                            demoToday: DayKey? = nil, redirectURI: String? = nil) throws -> SyncEngine {
        let api = try makeAPI(mode: mode, vault: vault, transport: transport, now: now, demoToday: demoToday)
        return SyncEngine(api: api, store: store, vault: vault, now: now, redirectURI: redirectURI)
    }

    /// Demo mode: link every synthetic institution through the normal link flow (skipping ones already linked).
    /// Call `engine.syncAll(mode: .full)` afterwards to load the data.
    @discardableResult
    public static func linkDemoInstitutions(engine: SyncEngine) async throws -> [Item] {
        var linked: [Item] = []
        let names = ["ins_lakeshore": "Lakeshore Bank", "ins_granite": "Granite Card", "ins_harbor": "Harbor Rewards",
                     "ins_summit": "Summit 401(k)", "ins_northpoint": "Northpoint IRA"]
        for id in ["ins_lakeshore", "ins_granite", "ins_harbor", "ins_summit", "ins_northpoint"] {
            let name = names[id] ?? id
            let publicToken = try await engine.api.sandboxCreatePublicToken(institutionID: id, products: ["transactions"])
            do {
                linked.append(try await engine.completeLink(publicToken: publicToken, institutionID: id, institutionName: name))
            } catch SyncError.duplicateInstitution {
                continue
            }
        }
        return linked
    }
}
