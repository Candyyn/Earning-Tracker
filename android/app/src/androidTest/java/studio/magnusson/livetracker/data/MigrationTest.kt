package studio.magnusson.livetracker.data

import androidx.room.testing.MigrationTestHelper
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class MigrationTest {
    private val name = "migration-test"
    @get:Rule val helper = MigrationTestHelper(
        InstrumentationRegistry.getInstrumentation(),
        LiveTrackerDatabase::class.java,
    )

    @Test fun migrate3To4PreservesShiftAndAddsSyncIdentifier() {
        helper.createDatabase(name, 3).apply {
            execSQL("INSERT INTO shifts (id,startEpochMillis,endEpochMillis,breakPaid,dominantShiftType) VALUES ('shift',1000,2000,0,'DAY')")
            close()
        }
        helper.runMigrationsAndValidate(name, 4, true, LiveTrackerDatabase.MIGRATION_3_4).use { db ->
            db.query("SELECT id, calendarSyncIdentifier FROM shifts").use { cursor ->
                cursor.moveToFirst()
                assertEquals("shift", cursor.getString(0))
                assertEquals(null, cursor.getString(1))
            }
        }
    }

    @Test fun migrate2To4PreservesShiftAndAddsBothNewColumns() {
        helper.createDatabase(name, 2).apply {
            execSQL("INSERT INTO shifts (id,startEpochMillis,endEpochMillis,breakPaid) VALUES ('shift',1000,2000,0)")
            close()
        }
        helper.runMigrationsAndValidate(name, 4, true, LiveTrackerDatabase.MIGRATION_2_3, LiveTrackerDatabase.MIGRATION_3_4).use { db ->
            db.query("SELECT dominantShiftType, calendarSyncIdentifier FROM shifts").use { cursor ->
                cursor.moveToFirst()
                assertEquals("DAY", cursor.getString(0))
                assertEquals(null, cursor.getString(1))
            }
        }
    }

    @Test fun migrate4To5KeepsWageAndMovesToTaxTables() {
        helper.createDatabase(name, 4).apply {
            execSQL("INSERT INTO pay_periods (id,grossHourlyRate,effectiveStartEpochMillis,effectiveEndEpochMillis) VALUES ('p',150.0,0,1000)")
            close()
        }
        helper.runMigrationsAndValidate(name, 5, true, LiveTrackerDatabase.MIGRATION_4_5).use { db ->
            db.query("SELECT grossHourlyRate, vacationBonusRate, taxMode, municipalTaxRate, obProfile FROM pay_periods").use { cursor ->
                cursor.moveToFirst()
                assertEquals(150.0, cursor.getDouble(0), 0.0)
                assertEquals(0.125, cursor.getDouble(1), 0.0)
                assertEquals("TABLE", cursor.getString(2))
                assertEquals(0.3241, cursor.getDouble(3), 0.0)
                assertEquals("MONTHLY_SALARY_DIVISORS", cursor.getString(4))
            }
        }
    }

    @Test fun migrate4To6KeepsTheHoursUsedUntilNow() {
        helper.createDatabase(name, 4).apply {
            execSQL("INSERT INTO pay_periods (id,grossHourlyRate,effectiveStartEpochMillis,effectiveEndEpochMillis) VALUES ('p',150.0,0,1000)")
            close()
        }
        helper.runMigrationsAndValidate(name, 6, true, LiveTrackerDatabase.MIGRATION_4_5, LiveTrackerDatabase.MIGRATION_5_6).use { db ->
            db.query("SELECT obDayStart, obEveningStart, obNightStart, obWeekendStart, obWeekendEnd FROM pay_periods").use { cursor ->
                cursor.moveToFirst()
                val windows = OBWindows(cursor.getInt(0), cursor.getInt(1), cursor.getInt(2), cursor.getInt(3), cursor.getInt(4))
                assertEquals(OBWindows.STANDARD, windows)
            }
        }
    }
}
