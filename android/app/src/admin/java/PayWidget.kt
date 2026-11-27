package com.example.payroll_app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.RemoteViews

/** Home-screen widget "Pay staff": one tap opens UJRAT at Payments -> add payment. */
class PayWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        // goes through PayLaunch, which leaves a note for Ujrat and brings it to the front
        val open = Intent(context, PayLaunch::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION
        }
        val tap = PendingIntent.getActivity(
            context, 7, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        for (id in ids) {
            val views = RemoteViews(context.packageName, R.layout.pay_widget)
            views.setOnClickPendingIntent(R.id.pay_widget_root, tap)
            manager.updateAppWidget(id, views)
        }
    }
}
