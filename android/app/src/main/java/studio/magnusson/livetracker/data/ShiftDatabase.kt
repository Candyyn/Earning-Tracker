package studio.magnusson.livetracker.data

import android.content.Context
import androidx.room.*
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import kotlinx.coroutines.flow.Flow
import studio.magnusson.livetracker.domain.SwedishMarket

@Dao
interface ShiftDao {
    @Query("SELECT * FROM shifts ORDER BY startEpochMillis")
    fun observeAll(): Flow<List<ShiftEntity>>

    @Query("SELECT * FROM shifts WHERE endEpochMillis > :start AND startEpochMillis < :end ORDER BY startEpochMillis")
    suspend fun getBetween(start: Long, end: Long): List<ShiftEntity>

    @Query("UPDATE shifts SET calendarEventId = NULL, calendarSyncIdentifier = NULL")
    suspend fun clearCalendarLinks()

    @Upsert suspend fun upsert(shift: ShiftEntity)
    @Delete suspend fun delete(shift: ShiftEntity)
}

@Dao
interface PayPeriodDao {
    @Query("SELECT * FROM pay_periods ORDER BY effectiveStartEpochMillis")
    fun observeAll(): Flow<List<PayPeriodEntity>>

    @Query("SELECT * FROM pay_periods ORDER BY effectiveStartEpochMillis")
    suspend fun getAll(): List<PayPeriodEntity>

    @Upsert suspend fun upsert(period: PayPeriodEntity)
    @Delete suspend fun delete(period: PayPeriodEntity)
}

@Database(entities = [ShiftEntity::class, PayPeriodEntity::class], version = 6, exportSchema = true)
abstract class LiveTrackerDatabase : RoomDatabase() {
    abstract fun shiftDao(): ShiftDao
    abstract fun payPeriodDao(): PayPeriodDao

    companion object {
        internal val MIGRATION_1_2 = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("""
                    CREATE TABLE IF NOT EXISTS `pay_periods` (
                        `id` TEXT NOT NULL,
                        `grossHourlyRate` REAL NOT NULL,
                        `effectiveStartEpochMillis` INTEGER NOT NULL,
                        `effectiveEndEpochMillis` INTEGER NOT NULL,
                        PRIMARY KEY(`id`)
                    )
                """.trimIndent())
                db.execSQL("CREATE UNIQUE INDEX IF NOT EXISTS `index_pay_periods_effectiveStartEpochMillis` ON `pay_periods` (`effectiveStartEpochMillis`)")
                db.execSQL(
                    "INSERT INTO `pay_periods` VALUES (?, ?, ?, ?)",
                    arrayOf<Any>("initial-pay-period", 0.0, defaultStartEpochMillis(), defaultEndEpochMillis())
                )
            }
        }

        internal val MIGRATION_2_3 = object : Migration(2, 3) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `shifts` ADD COLUMN `dominantShiftType` TEXT NOT NULL DEFAULT 'DAY'")
            }
        }

        internal val MIGRATION_3_4 = object : Migration(3, 4) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `shifts` ADD COLUMN `calendarSyncIdentifier` TEXT")
            }
        }

        /**
         * Adds per-period vacation, tax and OB settings. Earlier versions used a
         * fixed 30 % that could not be changed, so existing periods move to the
         * tax tables like untouched iOS settings do.
         */
        internal val MIGRATION_4_5 = object : Migration(4, 5) {
            override fun migrate(db: SupportSQLiteDatabase) {
                listOf(
                    "`vacationBonusRate` REAL NOT NULL DEFAULT 0.125",
                    "`taxMode` TEXT NOT NULL DEFAULT 'TABLE'",
                    "`taxRate` REAL NOT NULL DEFAULT 0.3",
                    "`municipalTaxRate` REAL NOT NULL DEFAULT 0.3241",
                    "`expectedMonthlyHours` REAL NOT NULL DEFAULT 160.0",
                    "`obProfile` TEXT NOT NULL DEFAULT 'MONTHLY_SALARY_DIVISORS'",
                    "`customObEvening` REAL NOT NULL DEFAULT 0.0",
                    "`customObNight` REAL NOT NULL DEFAULT 0.0",
                    "`customObWeekend` REAL NOT NULL DEFAULT 0.0",
                    "`customObHoliday` REAL NOT NULL DEFAULT 0.0",
                    "`customObHolidayMajor` REAL NOT NULL DEFAULT 0.0",
                ).forEach { db.execSQL("ALTER TABLE `pay_periods` ADD COLUMN $it") }
            }
        }

        /** Makes the OB hours editable; existing periods keep the hours used until now. */
        internal val MIGRATION_5_6 = object : Migration(5, 6) {
            override fun migrate(db: SupportSQLiteDatabase) {
                listOf(
                    "`obDayStart` INTEGER NOT NULL DEFAULT 480",
                    "`obEveningStart` INTEGER NOT NULL DEFAULT 1080",
                    "`obNightStart` INTEGER NOT NULL DEFAULT 0",
                    "`obWeekendStart` INTEGER NOT NULL DEFAULT 7200",
                    "`obWeekendEnd` INTEGER NOT NULL DEFAULT 10080",
                ).forEach { db.execSQL("ALTER TABLE `pay_periods` ADD COLUMN $it") }
            }
        }

        fun create(context: Context): LiveTrackerDatabase = Room.databaseBuilder(
            context, LiveTrackerDatabase::class.java, "livetracker.db"
        ).addMigrations(MIGRATION_1_2, MIGRATION_2_3, MIGRATION_3_4, MIGRATION_4_5, MIGRATION_5_6).addCallback(object : Callback() {
            override fun onCreate(db: SupportSQLiteDatabase) {
                val initial = PayPeriodEntity(
                    id = "initial-pay-period",
                    grossHourlyRate = 0.0,
                    effectiveStartEpochMillis = defaultStartEpochMillis(),
                    effectiveEndEpochMillis = defaultEndEpochMillis(),
                )
                db.execSQL(
                    """INSERT INTO `pay_periods` (`id`, `grossHourlyRate`, `effectiveStartEpochMillis`, `effectiveEndEpochMillis`,
                        `vacationBonusRate`, `taxMode`, `taxRate`, `municipalTaxRate`, `expectedMonthlyHours`, `obProfile`,
                        `customObEvening`, `customObNight`, `customObWeekend`, `customObHoliday`, `customObHolidayMajor`,
                        `obDayStart`, `obEveningStart`, `obNightStart`, `obWeekendStart`, `obWeekendEnd`)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                    arrayOf<Any>(
                        initial.id, initial.grossHourlyRate, initial.effectiveStartEpochMillis, initial.effectiveEndEpochMillis,
                        initial.vacationBonusRate, initial.taxMode.name, initial.taxRate, initial.municipalTaxRate,
                        initial.expectedMonthlyHours, initial.obProfile.name, 0.0, 0.0, 0.0, 0.0, 0.0,
                        initial.obDayStart, initial.obEveningStart, initial.obNightStart, initial.obWeekendStart, initial.obWeekendEnd,
                    )
                )
            }
        }).build()

        private fun defaultStartEpochMillis() = java.time.LocalDate.of(1990, 1, 1)
            .atStartOfDay(SwedishMarket.zone).toInstant().toEpochMilli()
        private fun defaultEndEpochMillis() = java.time.LocalDate.of(2100, 1, 1)
            .atStartOfDay(SwedishMarket.zone).toInstant().toEpochMilli()
    }
}
