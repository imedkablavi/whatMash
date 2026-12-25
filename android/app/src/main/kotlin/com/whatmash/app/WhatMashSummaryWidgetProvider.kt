package com.whatmash.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews

class WhatMashSummaryWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        val snapshot = WidgetSnapshotStorage.load(context)
        for (appWidgetId in appWidgetIds) {
            updateWidget(context, appWidgetManager, appWidgetId, snapshot)
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        val snapshot = WidgetSnapshotStorage.load(context)
        updateWidget(context, appWidgetManager, appWidgetId, snapshot, newOptions)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        when (intent.action) {
            ACTION_WIDGET_REFRESH,
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED -> updateAllWidgets(context)
        }
    }

    companion object {
        const val ACTION_WIDGET_REFRESH = "com.whatmash.app.ACTION_WIDGET_REFRESH"
        const val ACTION_WIDGET_NAVIGATE = "com.whatmash.app.WIDGET_NAVIGATE"
        const val EXTRA_ROUTE = "route"

        private const val COMPACT_BREAKPOINT_DP = 220

        private const val REQ_OPEN_HOME = 7001
        private const val REQ_OPEN_INCOME = 7002
        private const val REQ_OPEN_EXPENSES = 7003
        private const val REQ_OPEN_SUBSCRIPTIONS = 7004
        private const val REQ_REFRESH = 7005

        private const val ROUTE_HOME = "/"
        private const val ROUTE_INCOME = "/income"
        private const val ROUTE_EXPENSES = "/expenses"
        private const val ROUTE_SUBSCRIPTIONS = "/subscriptions"

        private const val DEFAULT_AMOUNT_TRY = "₺0.00"

        fun updateAllWidgets(context: Context) {
            val appContext = context.applicationContext
            val appWidgetManager = AppWidgetManager.getInstance(appContext)
            val componentName = ComponentName(appContext, WhatMashSummaryWidgetProvider::class.java)
            val appWidgetIds = appWidgetManager.getAppWidgetIds(componentName)
            if (appWidgetIds.isEmpty()) return

            val snapshot = WidgetSnapshotStorage.load(appContext)
            for (appWidgetId in appWidgetIds) {
                updateWidget(appContext, appWidgetManager, appWidgetId, snapshot)
            }
        }

        private fun updateWidget(
            context: Context,
            appWidgetManager: AppWidgetManager,
            appWidgetId: Int,
            snapshot: WidgetSnapshot,
            optionsOverride: Bundle? = null
        ) {
            val options = optionsOverride ?: appWidgetManager.getAppWidgetOptions(appWidgetId)
            val minWidthDp = options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0) ?: 0
            val layoutId = if (minWidthDp in 1 until COMPACT_BREAKPOINT_DP) {
                R.layout.widget_whatmash_summary_compact
            } else {
                R.layout.widget_whatmash_summary
            }

            val isTurkish = snapshot.locale == "tr"
            val labels = if (isTurkish) WidgetLabels.TR else WidgetLabels.AR

            val views = RemoteViews(context.packageName, layoutId).apply {
                // Header & Period chip
                val periodText = if (snapshot.hasData && snapshot.periodLabel.isNotBlank()) {
                    snapshot.periodLabel
                } else {
                    labels.emptyPeriod
                }
                setTextViewText(R.id.widget_period_chip, periodText)

                // Localized section labels
                setTextViewText(R.id.widget_label_income, labels.income)
                setTextViewText(R.id.widget_label_outcome, labels.outcome)
                setTextViewText(R.id.widget_label_subscriptions, labels.subscriptions)

                if (snapshot.hasData) {
                    setTextViewText(
                        R.id.widget_value_income_try,
                        snapshot.incomeTry.ifBlank { DEFAULT_AMOUNT_TRY }
                    )
                    bindOptionalUsd(
                        views = this,
                        viewId = R.id.widget_value_income_usd,
                        visible = snapshot.hasIncomeUsd && snapshot.incomeUsd.isNotBlank(),
                        text = snapshot.incomeUsd
                    )

                    setTextViewText(
                        R.id.widget_value_outcome_try,
                        snapshot.outcomeTry.ifBlank { DEFAULT_AMOUNT_TRY }
                    )
                    bindOptionalUsd(
                        views = this,
                        viewId = R.id.widget_value_outcome_usd,
                        visible = snapshot.hasOutcomeUsd && snapshot.outcomeUsd.isNotBlank(),
                        text = snapshot.outcomeUsd
                    )

                    setTextViewText(
                        R.id.widget_value_subscriptions_try,
                        snapshot.subscriptionsTry.ifBlank { DEFAULT_AMOUNT_TRY }
                    )
                    bindOptionalUsd(
                        views = this,
                        viewId = R.id.widget_value_subscriptions_usd,
                        visible = snapshot.hasSubscriptionsUsd &&
                            snapshot.subscriptionsUsd.isNotBlank(),
                        text = snapshot.subscriptionsUsd
                    )

                    if (snapshot.updatedAtLabel.isNotBlank()) {
                        setTextViewText(R.id.widget_footer_updated, snapshot.updatedAtLabel)
                        setViewVisibility(R.id.widget_footer_updated, View.VISIBLE)
                    } else {
                        setTextViewText(R.id.widget_footer_updated, "")
                        setViewVisibility(R.id.widget_footer_updated, View.GONE)
                    }
                } else {
                    setTextViewText(R.id.widget_value_income_try, DEFAULT_AMOUNT_TRY)
                    setViewVisibility(R.id.widget_value_income_usd, View.GONE)

                    setTextViewText(R.id.widget_value_outcome_try, DEFAULT_AMOUNT_TRY)
                    setViewVisibility(R.id.widget_value_outcome_usd, View.GONE)

                    setTextViewText(R.id.widget_value_subscriptions_try, DEFAULT_AMOUNT_TRY)
                    setViewVisibility(R.id.widget_value_subscriptions_usd, View.GONE)

                    setTextViewText(R.id.widget_footer_updated, labels.offlineHint)
                    setViewVisibility(R.id.widget_footer_updated, View.VISIBLE)
                }

                // Independent PendingIntents with unique request codes & FLAG_IMMUTABLE
                setOnClickPendingIntent(
                    R.id.widget_header,
                    buildNavigatePendingIntent(context, REQ_OPEN_HOME, ROUTE_HOME)
                )
                setOnClickPendingIntent(
                    R.id.widget_section_income,
                    buildNavigatePendingIntent(context, REQ_OPEN_INCOME, ROUTE_INCOME)
                )
                setOnClickPendingIntent(
                    R.id.widget_section_outcome,
                    buildNavigatePendingIntent(context, REQ_OPEN_EXPENSES, ROUTE_EXPENSES)
                )
                setOnClickPendingIntent(
                    R.id.widget_section_subscriptions,
                    buildNavigatePendingIntent(
                        context,
                        REQ_OPEN_SUBSCRIPTIONS,
                        ROUTE_SUBSCRIPTIONS
                    )
                )
                setOnClickPendingIntent(
                    R.id.widget_btn_refresh,
                    buildRefreshPendingIntent(context)
                )
            }

            appWidgetManager.updateAppWidget(appWidgetId, views)
        }

        private fun bindOptionalUsd(
            views: RemoteViews,
            viewId: Int,
            visible: Boolean,
            text: String
        ) {
            if (visible) {
                views.setTextViewText(viewId, text)
                views.setViewVisibility(viewId, View.VISIBLE)
            } else {
                views.setTextViewText(viewId, "")
                views.setViewVisibility(viewId, View.GONE)
            }
        }

        private fun buildNavigatePendingIntent(
            context: Context,
            requestCode: Int,
            route: String
        ): PendingIntent {
            val intent = Intent(ACTION_WIDGET_NAVIGATE).apply {
                component = ComponentName(context, MainActivity::class.java)
                putExtra(EXTRA_ROUTE, route)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            return PendingIntent.getActivity(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        private fun buildRefreshPendingIntent(context: Context): PendingIntent {
            val intent = Intent(context, WhatMashSummaryWidgetProvider::class.java).apply {
                action = ACTION_WIDGET_REFRESH
            }
            return PendingIntent.getBroadcast(
                context,
                REQ_REFRESH,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }
    }

    private data class WidgetLabels(
        val income: String,
        val outcome: String,
        val subscriptions: String,
        val offlineHint: String,
        val emptyPeriod: String
    ) {
        companion object {
            val AR = WidgetLabels(
                income = "الدخل",
                outcome = "المصروفات",
                subscriptions = "الاشتراكات",
                offlineHint = "افتح التطبيق للمزامنة",
                emptyPeriod = "—"
            )

            val TR = WidgetLabels(
                income = "Gelir",
                outcome = "Gider",
                subscriptions = "Abonelikler",
                offlineHint = "Senkronize etmek için uygulamayı açın",
                emptyPeriod = "—"
            )
        }
    }
}
