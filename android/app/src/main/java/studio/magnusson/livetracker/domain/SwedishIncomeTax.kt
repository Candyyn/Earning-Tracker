package studio.magnusson.livetracker.domain

import java.math.BigDecimal
import java.math.MathContext
import java.math.RoundingMode
import java.time.ZoneId

/** Pay rules (OB hours, holidays, months) follow Swedish local time on every device. */
object SwedishMarket {
    val zone: ZoneId = ZoneId.of("Europe/Stockholm")
}

/**
 * Swedish tax on employment income for someone under 66 with no other income,
 * which is what Skatteverket's withholding tables (column 1) assume.
 * Mirrors `SwedishIncomeTax` in the iOS app; amounts use BigDecimal so the
 * rounding steps match exactly.
 */
object SwedishIncomeTax {
    val supportedYears = 2025..2026

    fun hasRules(incomeYear: Int) = incomeYear in supportedYears

    /** Final annual tax. [municipalTaxRate] excludes burial and church fees. */
    fun annualTax(grossEmploymentIncome: BigDecimal, incomeYear: Int, municipalTaxRate: BigDecimal): BigDecimal {
        val rules = SwedishIncomeTaxRules.forYear(incomeYear)
        val annualIncome = grossEmploymentIncome.max(BigDecimal.ZERO).roundedDownToHundred()
        if (annualIncome.signum() <= 0) return BigDecimal.ZERO

        val generalDeduction = rules.generalDeduction(annualIncome)
        val taxableEarnedIncome = (annualIncome - generalDeduction).max(BigDecimal.ZERO).roundedDownToHundred()
        if (taxableEarnedIncome.signum() <= 0) return rules.generalPensionFee(annualIncome)

        val municipalRate = municipalTaxRate.max(BigDecimal.ZERO)
        val municipalTax = (taxableEarnedIncome * municipalRate).wholeKronaDown()
        val burialAndFaithFee = (taxableEarnedIncome * rules.burialAndFaithFeeRate).wholeKronaDown()
        val stateTax = rules.stateIncomeTax(taxableEarnedIncome)
        val pensionFee = rules.generalPensionFee(annualIncome)
        val publicServiceFee = rules.publicServiceFee(taxableEarnedIncome)

        val pensionReduction = pensionFee.min(stateTax + municipalTax)
        val municipalAfterPension = (municipalTax - pensionReduction).max(BigDecimal.ZERO)
        val workReduction = rules.workIncomeTaxReduction(annualIncome, generalDeduction, municipalRate).min(municipalAfterPension)
        val municipalAfterWork = (municipalAfterPension - workReduction).max(BigDecimal.ZERO)
        val earnedIncomeReduction = rules.earnedIncomeTaxReduction(taxableEarnedIncome).min(municipalAfterWork)

        val before = stateTax + municipalTax + burialAndFaithFee + pensionFee + publicServiceFee
        val reductions = pensionReduction + workReduction + earnedIncomeReduction
        return (before - reductions).max(BigDecimal.ZERO).wholeKronaDown()
    }

    /** Share of a monthly salary the tax tables withhold: the annual tax on twelve such months. */
    fun withholdingRate(monthlyTaxableIncome: BigDecimal, incomeYear: Int, municipalTaxRate: BigDecimal): BigDecimal {
        val annualIncome = monthlyTaxableIncome * BigDecimal(12)
        if (annualIncome.signum() <= 0) return BigDecimal.ZERO
        val tax = annualTax(annualIncome, incomeYear, municipalTaxRate)
        return tax.divide(annualIncome, MathContext.DECIMAL64).max(BigDecimal.ZERO).min(BigDecimal.ONE)
    }
}

class SwedishIncomeTaxRules private constructor(
    private val priceBaseAmount: BigDecimal,
    private val incomeBaseAmount: BigDecimal,
    private val stateTaxThreshold: BigDecimal,
    private val workReductionUpperSlope: BigDecimal,
    private val workReductionCapMultiplier: BigDecimal,
    private val publicServiceFeeCapMultiplier: BigDecimal,
) {
    val burialAndFaithFeeRate = d("0.0116")

    fun generalDeduction(annualIncome: BigDecimal): BigDecimal {
        val pba = priceBaseAmount
        val raw = when {
            annualIncome <= pba * d("0.99") -> pba * d("0.423")
            annualIncome <= pba * d("2.72") -> pba * d("0.423") + (annualIncome - pba * d("0.99")) * d("0.20")
            annualIncome <= pba * d("3.11") -> pba * d("0.77")
            annualIncome <= pba * d("7.88") -> pba * d("0.77") - (annualIncome - pba * d("3.11")) * d("0.10")
            else -> pba * d("0.293")
        }
        return annualIncome.min(raw.roundedUpToHundred())
    }

    fun stateIncomeTax(taxableEarnedIncome: BigDecimal): BigDecimal {
        if (taxableEarnedIncome <= stateTaxThreshold) return BigDecimal.ZERO
        return ((taxableEarnedIncome - stateTaxThreshold) * d("0.20")).wholeKronaDown()
    }

    fun generalPensionFee(annualIncome: BigDecimal): BigDecimal {
        if (annualIncome < priceBaseAmount * d("0.423")) return BigDecimal.ZERO
        val capped = annualIncome.min(incomeBaseAmount * d("8.07"))
        return (capped * d("0.07")).roundedToNearestHundredHalfDown()
    }

    fun workIncomeTaxReduction(annualIncome: BigDecimal, generalDeduction: BigDecimal, municipalTaxRate: BigDecimal): BigDecimal {
        val pba = priceBaseAmount
        val workIncome = annualIncome.roundedDownToHundred()
        val base = when {
            workIncome <= pba * d("0.91") -> workIncome - generalDeduction
            workIncome <= pba * d("3.24") -> pba * d("0.91") + (workIncome - pba * d("0.91")) * d("0.3874") - generalDeduction
            workIncome <= pba * d("8.08") -> pba * d("1.813") + (workIncome - pba * d("3.24")) * workReductionUpperSlope - generalDeduction
            else -> pba * workReductionCapMultiplier - generalDeduction
        }
        return (base * municipalTaxRate).max(BigDecimal.ZERO).wholeKronaDown()
    }

    fun earnedIncomeTaxReduction(taxableEarnedIncome: BigDecimal): BigDecimal = when {
        taxableEarnedIncome <= BigDecimal(40_000) -> BigDecimal.ZERO
        taxableEarnedIncome <= BigDecimal(240_000) -> ((taxableEarnedIncome - BigDecimal(40_000)) * d("0.0075")).wholeKronaDown()
        else -> BigDecimal(1_500)
    }

    fun publicServiceFee(taxableEarnedIncome: BigDecimal): BigDecimal =
        (taxableEarnedIncome * d("0.01")).min(incomeBaseAmount * publicServiceFeeCapMultiplier * d("0.01")).wholeKronaDown()

    companion object {
        /** Years without published figures reuse the nearest known year; callers warn through [SwedishIncomeTax.hasRules]. */
        fun forYear(incomeYear: Int): SwedishIncomeTaxRules = if (incomeYear >= 2026) {
            SwedishIncomeTaxRules(d("59200"), d("83400"), d("643000"), d("0.251"), d("3.027"), d("1.42"))
        } else {
            SwedishIncomeTaxRules(d("58800"), d("80600"), d("625800"), d("0.199"), d("2.776"), d("1.55"))
        }
    }
}

internal fun d(literal: String) = BigDecimal(literal)
private fun BigDecimal.roundedUpToHundred() = divide(BigDecimal(100)).setScale(0, RoundingMode.UP) * BigDecimal(100)
private fun BigDecimal.roundedDownToHundred() = divide(BigDecimal(100)).setScale(0, RoundingMode.DOWN) * BigDecimal(100)
private fun BigDecimal.wholeKronaDown() = setScale(0, RoundingMode.DOWN)
private fun BigDecimal.roundedToNearestHundredHalfDown(): BigDecimal {
    val lower = roundedDownToHundred()
    return if (this - lower > BigDecimal(50)) lower + BigDecimal(100) else lower
}
