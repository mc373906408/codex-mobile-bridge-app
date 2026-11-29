package dev.waken.bridge_mobile

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Bundle
import android.os.StatFs
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val bridge get() = application as BridgeApplication
    private var workspaceFiles: WorkspaceFileExport? = null
    private var historyTransferChannel: MethodChannel? = null
    private var linkChannel: MethodChannel? = null
    private val archiveAuthorization by lazy { ArchiveDeviceAuthorization(this) }

    override fun provideFlutterEngine(context: Context): FlutterEngine = bridge.engine()
    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        workspaceFiles = WorkspaceFileExport(this, bridge.engine().dartExecutor.binaryMessenger)
        linkChannel = MethodChannel(bridge.engine().dartExecutor.binaryMessenger, "dev.waken.bridge_mobile/links")
        linkChannel?.setMethodCallHandler { call, result ->
            if (call.method != "open") {
                result.notImplemented()
            } else {
                val uri = call.argument<String>("url")?.let(Uri::parse)
                if (uri == null || uri.scheme?.lowercase() !in setOf("https", "http") || uri.host.isNullOrEmpty()) {
                    result.success(false)
                } else {
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE))
                        result.success(true)
                    } catch (_: android.content.ActivityNotFoundException) { result.success(false)
                    } catch (_: SecurityException) { result.success(false) }
                }
            }
        }
        historyTransferChannel = MethodChannel(bridge.engine().dartExecutor.binaryMessenger, "dev.waken.bridge_mobile/history_transfer")
        historyTransferChannel?.setMethodCallHandler { call, result ->
            if (call.method == "authorizeArchive") {
                archiveAuthorization.authorize(call.argument<String>("reason") ?: "Verify with your device screen lock", result)
            } else if (call.method == "cancelArchiveAuthorization") {
                archiveAuthorization.cancel()
                result.success(null)
            } else if (call.method == "archiveAuthenticationAvailable") {
                result.success(archiveAuthorization.available())
            } else if (call.method != "conditions") {
                result.notImplemented()
            } else {
                val connectivity = getSystemService(ConnectivityManager::class.java)
                val network = connectivity?.activeNetwork
                val available = network != null && connectivity?.getNetworkCapabilities(network) != null
                val unmetered = available && connectivity?.isActiveNetworkMetered == false
                result.success(mapOf(
                    "available" to available,
                    "unmetered" to unmetered,
                    "epoch" to "${network?.networkHandle}:$unmetered",
                    "freeBytes" to StatFs(applicationInfo.dataDir).availableBytes,
                ))
            }
        }
        bridge.notifications.attach(this)
        bridge.umengTestConsent.attach(this)
        bridge.notifications.captureTap(intent)
    }

    override fun onResume() {
        super.onResume()
        bridge.notifications.resumed(this)
        bridge.umengTestConsent.resumed(this)
    }

    override fun onPause() {
        bridge.umengTestConsent.paused(this)
        bridge.notifications.paused(this)
        super.onPause()
    }

    override fun onDestroy() {
        archiveAuthorization.cancel()
        workspaceFiles?.detach()
        historyTransferChannel?.setMethodCallHandler(null)
        linkChannel?.setMethodCallHandler(null)
        bridge.umengTestConsent.detach(this)
        bridge.notifications.detach(this)
        super.onDestroy()
    }

    override fun onStop() {
        archiveAuthorization.cancel()
        super.onStop()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (workspaceFiles?.result(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        bridge.notifications.captureTap(intent)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        bridge.notifications.permissionResult(requestCode)
        bridge.umengTestConsent.changed()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        bridge.umengTestConsent.changed()
        bridge.cloudPreview.changed()
    }
}
