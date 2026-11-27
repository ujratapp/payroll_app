package com.example.payroll_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import java.io.File

/** Invisible: tapped from the "Pay staff" widget. Leaves a note for Ujrat, then opens it. */
class PayLaunch : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            File(filesDir, "open_pay.txt").writeText(System.currentTimeMillis().toString())
        } catch (e: Exception) {}
        val open = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            data = Uri.parse("ujrat://app/pay")
            putExtra("route", "/pay")
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            )
        }
        startActivity(open)
        finish()
        overridePendingTransition(0, 0)
    }
}
