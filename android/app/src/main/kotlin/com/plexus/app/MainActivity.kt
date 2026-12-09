package com.plexus.app

import android.content.Intent
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // "Open with": Android's own app chooser for a link (lib/blockchain/v2/wallet_prompt.dart).
        // Used for WalletConnect links so every installed wallet is offered, even when one is set as the default.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "plexus/open_with").setMethodCallHandler { call, result ->
            if (call.method != "openWith") return@setMethodCallHandler result.notImplemented()
            val uri = call.argument<String>("uri")
            if (uri == null) return@setMethodCallHandler result.error("NO_URI", "uri is required", null)
            val view = Intent(Intent.ACTION_VIEW, Uri.parse(uri))
            // no app can open it (no wallet installed): tell the app, which shows a QR code instead
            if (packageManager.queryIntentActivities(view, 0).isEmpty()) return@setMethodCallHandler result.success(false)
            try {
                startActivity(Intent.createChooser(view, call.argument<String>("title") ?: "Open with"))
                result.success(true)
            } catch (e: Exception) {
                result.success(false)
            }
        }
    }
}
