import CommonCrypto
import CryptoKit
import Foundation
import Security

/// A recurring stream plus the item that owns it (the domain type has no item id).
public struct BackupRecurring: Hashable, Codable, Sendable {
    public var itemID: String
    public var stream: RecurringStream
    public init(itemID: String, stream: RecurringStream) {
        self.itemID = itemID
        self.stream = stream
    }
}

/// Everything in the store. Contains no Plaid tokens or secrets (those live only in the Keychain).
public struct BackupPayload: Codable, Sendable {
    public var version: Int
    public var exportedAt: Date
    public var items: [Item]
    public var accounts: [Account]
    public var transactions: [Transaction]
    public var categories: [Category]
    public var rules: [Rule]
    public var merchantMap: [MerchantMapping]
    public var recurring: [BackupRecurring]
    public var liabilities: [Liability]
    public var securities: [Security]
    public var holdings: [Holding]
    public var investmentTxns: [InvestmentTxn]
    public var snapshots: [BalanceSnapshot]
    public var manualAssets: [ManualAsset]
    public var budgets: [BudgetPlan]
    public var historyChecks: [HistoryCheckResult]
    public var netWorthDays: [NetWorthDay]

    public static let currentVersion = 1

    public init(version: Int = BackupPayload.currentVersion, exportedAt: Date, items: [Item] = [], accounts: [Account] = [],
                transactions: [Transaction] = [], categories: [Category] = [], rules: [Rule] = [],
                merchantMap: [MerchantMapping] = [], recurring: [BackupRecurring] = [], liabilities: [Liability] = [],
                securities: [Security] = [], holdings: [Holding] = [], investmentTxns: [InvestmentTxn] = [],
                snapshots: [BalanceSnapshot] = [], manualAssets: [ManualAsset] = [], budgets: [BudgetPlan] = [],
                historyChecks: [HistoryCheckResult] = [], netWorthDays: [NetWorthDay] = []) {
        self.version = version
        self.exportedAt = exportedAt
        self.items = items
        self.accounts = accounts
        self.transactions = transactions
        self.categories = categories
        self.rules = rules
        self.merchantMap = merchantMap
        self.recurring = recurring
        self.liabilities = liabilities
        self.securities = securities
        self.holdings = holdings
        self.investmentTxns = investmentTxns
        self.snapshots = snapshots
        self.manualAssets = manualAssets
        self.budgets = budgets
        self.historyChecks = historyChecks
        self.netWorthDays = netWorthDays
    }
}

public enum BackupError: Error, Equatable, Sendable {
    case wrongPassword        // also reported for a tampered file (AES-GCM cannot tell them apart)
    case malformed
    case unsupportedVersion(Int)
    case randomFailed
    case keyDerivationFailed
}

/// Password-encrypted backup file (spec 11): PBKDF2-HMAC-SHA256 key, AES-256-GCM.
public enum BackupCodec {
    public static let defaultRounds = 600_000
    static let maxAcceptedRounds = 10_000_000
    static let formatName = "money-backup"
    static let kdfName = "pbkdf2-sha256"

    struct Envelope: Codable {
        var format: String
        var version: Int
        var kdf: String
        var rounds: Int
        var salt: String
        var nonce: String
        var ciphertext: String   // ciphertext || 16-byte tag
    }

    public static func encode(_ payload: BackupPayload, password: String, rounds: Int = defaultRounds) throws -> Data {
        let json = try payloadEncoder().encode(payload)
        let salt = try randomBytes(16)
        let key = try deriveKey(password: password, salt: salt, rounds: rounds)
        let nonce = AES.GCM.Nonce()
        let aad = header(rounds: rounds, salt: salt)
        let box = try AES.GCM.seal(json, using: key, nonce: nonce, authenticating: aad)
        let env = Envelope(format: formatName, version: 1, kdf: kdfName, rounds: rounds,
                           salt: salt.base64EncodedString(), nonce: Data(nonce).base64EncodedString(),
                           ciphertext: (box.ciphertext + box.tag).base64EncodedString())
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(env)
    }

    public static func decode(_ data: Data, password: String) throws -> BackupPayload {
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data),
              env.format == formatName, env.kdf == kdfName,
              env.rounds > 0, env.rounds <= maxAcceptedRounds,
              let salt = Data(base64Encoded: env.salt), let nonceData = Data(base64Encoded: env.nonce),
              let combined = Data(base64Encoded: env.ciphertext), combined.count >= 16,
              let nonce = try? AES.GCM.Nonce(data: nonceData)
        else { throw BackupError.malformed }
        guard env.version == 1 else { throw BackupError.unsupportedVersion(env.version) }

        let key = try deriveKey(password: password, salt: salt, rounds: env.rounds)
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: combined.dropLast(16), tag: combined.suffix(16))
        } catch { throw BackupError.malformed }
        let plain: Data
        do {
            plain = try AES.GCM.open(box, using: key, authenticating: header(rounds: env.rounds, salt: salt))
        } catch { throw BackupError.wrongPassword }
        guard let payload = try? payloadDecoder().decode(BackupPayload.self, from: plain) else { throw BackupError.malformed }
        guard payload.version <= BackupPayload.currentVersion else { throw BackupError.unsupportedVersion(payload.version) }
        return payload
    }

    // MARK: Internals

    static func payloadEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    static func payloadDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }

    /// Authenticated (not secret) header: binds the KDF parameters to the ciphertext.
    private static func header(rounds: Int, salt: Data) -> Data {
        Data("\(formatName)|1|\(kdfName)|\(rounds)|\(salt.base64EncodedString())".utf8)
    }

    static func randomBytes(_ n: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: n)
        guard SecRandomCopyBytes(kSecRandomDefault, n, &bytes) == errSecSuccess else { throw BackupError.randomFailed }
        return Data(bytes)
    }

    static func deriveKey(password: String, salt: Data, rounds: Int) throws -> SymmetricKey {
        let pw = Array(password.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = pw.withUnsafeBufferPointer { pwBuf in
            salt.withUnsafeBytes { saltBuf in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwBuf.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }, pw.count,
                    saltBuf.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds),
                    &derived, derived.count)
            }
        }
        guard status == kCCSuccess else { throw BackupError.keyDerivationFailed }
        defer { for i in derived.indices { derived[i] = 0 } }
        return SymmetricKey(data: derived)
    }
}
