package com.funtastik.hotelpos

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.browser.customtabs.CustomTabsIntent

/**
 * Website-powered Hotel POS shell.
 *
 * Chrome Custom Tabs deliberately uses the user's real browser profile so
 * Supabase sessions and Google OAuth work without embedding Google sign-in
 * inside an Android WebView. All Hotel POS pages continue to run from the
 * existing production website and share its Supabase backend.
 */
class MainActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val hotelDashboard = Uri.parse("https://funtastikpos.co.in/hotel-dashboard.html")
        try {
            CustomTabsIntent.Builder()
                .setShowTitle(true)
                .build()
                .launchUrl(this, hotelDashboard)
        } catch (_: ActivityNotFoundException) {
            startActivity(Intent(Intent.ACTION_VIEW, hotelDashboard))
        }
        finish()
    }
}
