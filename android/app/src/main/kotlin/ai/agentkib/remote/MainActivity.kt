package ai.agentkib.remote

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper

class MainActivity : FlutterActivity() {
    private var buildInfoChannel: MethodChannel? = null
    private var networkChannel: EventChannel? = null
    private var monitor: RemoteNetworkMonitor? = null
    private var diagnosticsStorageChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        buildInfoChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "ai.agentkib.remote/build-info"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "read") result.success(installedBuildInfo())
                else result.notImplemented()
            }
        }
        val handler = RemoteNetworkMonitor(applicationContext)
        monitor = handler
        networkChannel = EventChannel(
            flutterEngine.dartExecutor.binaryMessenger, "ai.agentkib.remote/network"
        ).also { it.setStreamHandler(handler) }
        diagnosticsStorageChannel = registerDiagnosticSecretStorage(
            applicationContext, flutterEngine.dartExecutor.binaryMessenger
        )
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        buildInfoChannel?.setMethodCallHandler(null)
        buildInfoChannel = null
        monitor?.stop()
        networkChannel?.setStreamHandler(null)
        networkChannel = null
        monitor = null
        diagnosticsStorageChannel?.setMethodCallHandler(null)
        diagnosticsStorageChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Suppress("DEPRECATION")
    private fun installedBuildInfo(): Map<String, String?> {
        val info = packageManager.getPackageInfo(packageName, 0)
        val number = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            info.versionCode.toLong()
        }
        return mapOf("appVersion" to info.versionName, "buildNumber" to number.toString())
    }
}

private class RemoteNetworkMonitor(context: Context) : EventChannel.StreamHandler {
    private val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val main = Handler(Looper.getMainLooper())
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var generation = 0

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        stop()
        val epoch = generation
        fun changed() {
            main.post {
                if (generation == epoch && callback != null) {
                    // Deliberately omit network identifiers and addresses.
                    events.success(mapOf("changed" to true))
                }
            }
        }
        val next = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = changed()
            override fun onLost(network: Network) = changed()
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = changed()
            override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) = changed()
        }
        callback = next
        try {
            connectivity.registerDefaultNetworkCallback(next)
        } catch (_: SecurityException) {
            stop()
            events.error("network_monitor_unavailable", "Network monitoring unavailable", null)
        }
    }

    override fun onCancel(arguments: Any?) = stop()

    fun stop() {
        generation += 1
        val previous = callback
        callback = null
        if (previous != null) {
            try {
                connectivity.unregisterNetworkCallback(previous)
            } catch (_: IllegalArgumentException) {
                // A failed registration has no callback to unregister.
            }
        }
    }
}
