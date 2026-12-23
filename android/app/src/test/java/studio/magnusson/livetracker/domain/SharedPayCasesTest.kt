package studio.magnusson.livetracker.domain

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import studio.magnusson.livetracker.data.OBWindows
import studio.magnusson.livetracker.data.PayPeriodEntity
import studio.magnusson.livetracker.data.ShiftEntity
import studio.magnusson.livetracker.data.TaxMode
import java.io.File
import java.time.LocalDateTime
import java.time.ZoneId

/**
 * Runs the pay cases in `shared/pay-calculation-cases.json`. The iOS app runs
 * the same file, so both apps must produce the same amounts.
 */
class SharedPayCasesTest {
    private val zone = ZoneId.of("Europe/Stockholm")
    private val calculator = EarningsCalculator(zone)

    @Test
    fun sharedCasesMatch() {
        val root = Json.parseToJsonElement(fixtureFile().readText()).jsonObject
        val cases = root.getValue("cases").jsonArray
        val settings = root.getValue("settings").jsonObject
        val vacationRate = settings.string("vacationRate").toDouble()
        val flatTaxRate = settings.string("flatTaxRate").toDouble()
        assertTrue(cases.size >= 10)

        for (element in cases) {
            val case = element.jsonObject
            val name = case.string("name")
            val periods = case.getValue("payPeriods").jsonArray.map {
                val period = it.jsonObject
                PayPeriodEntity(
                    grossHourlyRate = period.string("hourlyRate").toDouble(),
                    effectiveStartEpochMillis = epochMillis(period.string("start")),
                    effectiveEndEpochMillis = epochMillis(period.string("end")),
                    vacationBonusRate = vacationRate,
                    taxMode = TaxMode.FLAT,
                    taxRate = flatTaxRate,
                ).withOBWindows(period["obWindows"]?.jsonObject?.let(::obWindows) ?: OBWindows.STANDARD)
            }
            val shiftData = case.getValue("shift").jsonObject
            val shift = ShiftEntity(
                startEpochMillis = epochMillis(shiftData.string("start")),
                endEpochMillis = epochMillis(shiftData.string("end")),
                breakStartEpochMillis = shiftData["breakStart"]?.jsonPrimitive?.content?.let(::epochMillis),
                breakEndEpochMillis = shiftData["breakEnd"]?.jsonPrimitive?.content?.let(::epochMillis),
                breakPaid = shiftData["breakPaid"]?.jsonPrimitive?.boolean ?: false,
            )
            val expected = case.getValue("expected").jsonObject
            val breakdown = calculator.breakdown(shift, periods)

            assertEquals("$name: gross", expected.string("grossPay").toDouble(), breakdown.grossPay, 0.01)
            assertEquals("$name: vacation", expected.string("vacationPay").toDouble(), breakdown.vacationPay, 0.01)
            assertEquals("$name: net", expected.string("netPay").toDouble(), breakdown.netPay, 0.01)
        }
    }

    /** Unit tests run from the module directory; walk up to the repository root. */
    private fun fixtureFile(): File {
        var directory: File? = File("").absoluteFile
        while (directory != null) {
            val candidate = File(directory, "shared/pay-calculation-cases.json")
            if (candidate.exists()) return candidate
            directory = directory.parentFile
        }
        error("shared/pay-calculation-cases.json not found above ${File("").absolutePath}")
    }

    private fun obWindows(json: JsonObject) = OBWindows(
        dayStart = json.getValue("dayStart").jsonPrimitive.int,
        eveningStart = json.getValue("eveningStart").jsonPrimitive.int,
        nightStart = json.getValue("nightStart").jsonPrimitive.int,
        weekendStart = json.getValue("weekendStart").jsonPrimitive.int,
        weekendEnd = json.getValue("weekendEnd").jsonPrimitive.int,
    )

    private fun epochMillis(value: String) =
        LocalDateTime.parse(value).atZone(zone).toInstant().toEpochMilli()

    private fun JsonObject.string(key: String) = getValue(key).jsonPrimitive.content
}
