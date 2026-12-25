package com.whatmash.app

import android.content.Context

data class WidgetSnapshot(
    val hasData: Boolean = false,
    val locale: String = "ar",
    val periodLabel: String = "",
    val incomeTry: String = "₺0.00",
    val incomeUsd: String = "",
    val hasIncomeUsd: Boolean = false,
    val outcomeTry: String = "₺0.00",
    val outcomeUsd: String = "",
    val hasOutcomeUsd: Boolean = false,
    val subscriptionsTry: String = "₺0.00",
    val subscriptionsUsd: String = "",
    val hasSubscriptionsUsd: Boolean = false,
    val updatedAtLabel: String = ""
)

/**
 * Privacy-preserving app-private storage for minimal pre-formatted widget summaries.
 *
 * Strictly stores only aggregated display strings — never raw transactions,
 * account numbers, IBANs, or SMS content.
 */
object WidgetSnapshotStorage {
    private const val PREFS_NAME = "whatmash_widget_snapshot"

    private const val KEY_HAS_DATA = "has_data"
    private const val KEY_LOCALE = "locale"
    private const val KEY_PERIOD_LABEL = "period_label"
    private const val KEY_INCOME_TRY = "income_try"
    private const val KEY_INCOME_USD = "income_usd"
    private const val KEY_HAS_INCOME_USD = "has_income_usd"
    private const val KEY_OUTCOME_TRY = "outcome_try"
    private const val KEY_OUTCOME_USD = "outcome_usd"
    private const val KEY_HAS_OUTCOME_USD = "has_outcome_usd"
    private const val KEY_SUBSCRIPTIONS_TRY = "subscriptions_try"
    private const val KEY_SUBSCRIPTIONS_USD = "subscriptions_usd"
    private const val KEY_HAS_SUBSCRIPTIONS_USD = "has_subscriptions_usd"
    private const val KEY_UPDATED_AT_LABEL = "updated_at_label"

    private const val DEFAULT_AMOUNT_TRY = "₺0.00"
    private const val MAX_FIELD_LENGTH = 48

    private val lock = Any()

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun save(context: Context, map: Map<String, Any?>) {
        val hasData = map["hasData"] as? Boolean ?: false
        val locale = normalizeLocale(map["locale"] as? String)
        val periodLabel = sanitize(map["periodLabel"] as? String)
        val incomeTry = sanitize(map["incomeTry"] as? String).ifEmpty { DEFAULT_AMOUNT_TRY }
        val incomeUsd = sanitize(map["incomeUsd"] as? String)
        val hasIncomeUsd = (map["hasIncomeUsd"] as? Boolean ?: false) && incomeUsd.isNotEmpty()
        val outcomeTry = sanitize(map["outcomeTry"] as? String).ifEmpty { DEFAULT_AMOUNT_TRY }
        val outcomeUsd = sanitize(map["outcomeUsd"] as? String)
        val hasOutcomeUsd = (map["hasOutcomeUsd"] as? Boolean ?: false) && outcomeUsd.isNotEmpty()
        val subscriptionsTry =
            sanitize(map["subscriptionsTry"] as? String).ifEmpty { DEFAULT_AMOUNT_TRY }
        val subscriptionsUsd = sanitize(map["subscriptionsUsd"] as? String)
        val hasSubscriptionsUsd =
            (map["hasSubscriptionsUsd"] as? Boolean ?: false) && subscriptionsUsd.isNotEmpty()
        val updatedAtLabel = sanitize(map["updatedAtLabel"] as? String)

        synchronized(lock) {
            prefs(context).edit()
                .putBoolean(KEY_HAS_DATA, hasData)
                .putString(KEY_LOCALE, locale)
                .putString(KEY_PERIOD_LABEL, periodLabel)
                .putString(KEY_INCOME_TRY, incomeTry)
                .putString(KEY_INCOME_USD, incomeUsd)
                .putBoolean(KEY_HAS_INCOME_USD, hasIncomeUsd)
                .putString(KEY_OUTCOME_TRY, outcomeTry)
                .putString(KEY_OUTCOME_USD, outcomeUsd)
                .putBoolean(KEY_HAS_OUTCOME_USD, hasOutcomeUsd)
                .putString(KEY_SUBSCRIPTIONS_TRY, subscriptionsTry)
                .putString(KEY_SUBSCRIPTIONS_USD, subscriptionsUsd)
                .putBoolean(KEY_HAS_SUBSCRIPTIONS_USD, hasSubscriptionsUsd)
                .putString(KEY_UPDATED_AT_LABEL, updatedAtLabel)
                .apply()
        }
    }

    fun load(context: Context): WidgetSnapshot {
        synchronized(lock) {
            val sp = prefs(context)
            val incomeUsd = sp.getString(KEY_INCOME_USD, "").orEmpty()
            val outcomeUsd = sp.getString(KEY_OUTCOME_USD, "").orEmpty()
            val subscriptionsUsd = sp.getString(KEY_SUBSCRIPTIONS_USD, "").orEmpty()
            return WidgetSnapshot(
                hasData = sp.getBoolean(KEY_HAS_DATA, false),
                locale = normalizeLocale(sp.getString(KEY_LOCALE, "ar")),
                periodLabel = sp.getString(KEY_PERIOD_LABEL, "").orEmpty(),
                incomeTry = sp.getString(KEY_INCOME_TRY, DEFAULT_AMOUNT_TRY)
                    .orEmpty()
                    .ifEmpty { DEFAULT_AMOUNT_TRY },
                incomeUsd = incomeUsd,
                hasIncomeUsd = sp.getBoolean(KEY_HAS_INCOME_USD, false) && incomeUsd.isNotEmpty(),
                outcomeTry = sp.getString(KEY_OUTCOME_TRY, DEFAULT_AMOUNT_TRY)
                    .orEmpty()
                    .ifEmpty { DEFAULT_AMOUNT_TRY },
                outcomeUsd = outcomeUsd,
                hasOutcomeUsd = sp.getBoolean(KEY_HAS_OUTCOME_USD, false) && outcomeUsd.isNotEmpty(),
                subscriptionsTry = sp.getString(KEY_SUBSCRIPTIONS_TRY, DEFAULT_AMOUNT_TRY)
                    .orEmpty()
                    .ifEmpty { DEFAULT_AMOUNT_TRY },
                subscriptionsUsd = subscriptionsUsd,
                hasSubscriptionsUsd = sp.getBoolean(KEY_HAS_SUBSCRIPTIONS_USD, false) &&
                    subscriptionsUsd.isNotEmpty(),
                updatedAtLabel = sp.getString(KEY_UPDATED_AT_LABEL, "").orEmpty()
            )
        }
    }

    private fun normalizeLocale(raw: String?): String {
        val code = raw?.trim()?.lowercase()
        return if (code == "tr") "tr" else "ar"
    }

    private fun sanitize(raw: String?): String {
        if (raw.isNullOrBlank()) return ""
        val cleaned = raw.replace('\n', ' ').replace('\r', ' ').trim()
        if (cleaned.length <= MAX_FIELD_LENGTH) return cleaned
        val cutIndex = if (Character.isHighSurrogate(cleaned[MAX_FIELD_LENGTH - 1])) {
            MAX_FIELD_LENGTH - 1
        } else {
            MAX_FIELD_LENGTH
        }
        return cleaned.substring(0, cutIndex).trimEnd()
    }
}
