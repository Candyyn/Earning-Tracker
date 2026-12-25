import Foundation
import SwiftData

/// The database as it looks in this version of the app.
///
/// Adding a model, or a property with a default value, needs nothing here.
/// Anything SwiftData cannot work out by itself (renames, new meanings, merged
/// data) needs a `LiveTrackerSchemaV2`: move copies of the current models into
/// V1, list both versions in the plan and add a stage between them.
nonisolated enum LiveTrackerSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

    static var models: [any PersistentModel.Type] {
        [Shift.self, PayPeriodRecord.self, MonthHoursRecord.self, TaxAdjustmentRecord.self]
    }
}

nonisolated enum LiveTrackerMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [LiveTrackerSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

enum LiveTrackerDatabase {
    static func makeContainer(_ configuration: ModelConfiguration) throws -> ModelContainer {
        let schema = Schema(versionedSchema: LiveTrackerSchemaV1.self)
        do {
            return try ModelContainer(for: schema, migrationPlan: LiveTrackerMigrationPlan.self, configurations: configuration)
        } catch {
            // A database from before versions were introduced can match none of
            // the plan's. Without a plan SwiftData brings it up to date, as it
            // did in those versions, and from then on it is version 1.
            return try ModelContainer(for: schema, configurations: configuration)
        }
    }
}
