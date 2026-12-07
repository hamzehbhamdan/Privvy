import Foundation
import SwiftData

public enum MoneySchemaV1: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    public static var models: [any PersistentModel.Type] {
        [ItemModel.self, AccountModel.self, TxnModel.self, CategoryModel.self, MerchantMapModel.self,
         RuleModel.self, RecurringStreamModel.self, LiabilityModel.self, SecurityModel.self, HoldingModel.self,
         InvTxnModel.self, BalanceSnapshotModel.self, NetWorthDayModel.self, ManualAssetModel.self,
         BudgetMonthModel.self, HistoryCheckModel.self]
    }
}

public enum MoneyMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] { [MoneySchemaV1.self] }
    public static var stages: [MigrationStage] { [] }
}

public enum MoneyContainer {
    /// Default on-disk location: Application Support/Money/Money.store
    public static func defaultStoreURL() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return base.appendingPathComponent("Money", isDirectory: true).appendingPathComponent("Money.store")
    }

    public static func make(inMemory: Bool = false, url: URL? = nil) throws -> ModelContainer {
        let schema = Schema(versionedSchema: MoneySchemaV1.self)
        if inMemory {
            let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            return try ModelContainer(for: schema, migrationPlan: MoneyMigrationPlan.self, configurations: [config])
        }
        let storeURL = try url ?? defaultStoreURL()
        let dir = storeURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, migrationPlan: MoneyMigrationPlan.self, configurations: [config])
        applyFileProtection(directory: dir)
        return container
    }

    /// completeUntilFirstUserAuthentication on the directory and every store file (iOS only).
    /// Not excluded from backup (decision D2).
    public static func applyFileProtection(directory: URL) {
        #if os(iOS)
        let attrs: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        let fm = FileManager.default
        try? fm.setAttributes(attrs, ofItemAtPath: directory.path)
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] {
            try? fm.setAttributes(attrs, ofItemAtPath: directory.appendingPathComponent(name).path)
        }
        #endif
    }
}
