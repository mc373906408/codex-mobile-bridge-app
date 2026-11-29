package dev.waken.bridge_mobile

import android.app.Activity
import android.app.KeyguardManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import io.flutter.plugin.common.MethodChannel

class ArchiveDeviceAuthorization(private val activity: Activity) {
    private var signal: CancellationSignal? = null
    private var pending: MethodChannel.Result? = null

    fun available(): Boolean = Build.VERSION.SDK_INT >= 29 &&
        activity.getSystemService(KeyguardManager::class.java)?.isDeviceSecure == true

    @Suppress("DEPRECATION")
    fun authorize(reason: String, result: MethodChannel.Result) {
        cancel()
        if (!available()) {
            result.error("screen_lock_unavailable", "Set up a system screen lock first", null)
            return
        }
        val request = CancellationSignal()
        signal = request
        pending = result
        val prompt = BiometricPrompt.Builder(activity)
            .setTitle(reason)
            .setDeviceCredentialAllowed(true)
            .build()
        prompt.authenticate(request, activity.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(authentication: BiometricPrompt.AuthenticationResult) {
                if (signal !== request) return
                val reply = pending
                pending = null
                signal = null
                reply?.success("authorized")
            }
            override fun onAuthenticationError(errorCode: Int, message: CharSequence) {
                if (signal === request) cancel()
            }
        })
    }

    fun cancel() {
        val reply = pending
        pending = null
        val request = signal
        signal = null
        request?.cancel()
        reply?.success("cancelled")
    }
}
