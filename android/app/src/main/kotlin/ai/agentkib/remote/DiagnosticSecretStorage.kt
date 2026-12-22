package ai.agentkib.remote

import android.content.Context
import android.os.Build
import android.system.Os
import android.system.OsConstants
import com.it_nomads.fluttersecurestorage.FlutterSecureStorageConfig
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File

internal fun registerDiagnosticSecretStorage(
    context: Context, messenger: BinaryMessenger
): MethodChannel {
    // Match the plugin's default namespace used by PlatformSecretStore.
    val storage = FlutterSecureStorageConfig(emptyMap())
    val storeName = storage.effectiveDataPrefsName
    val names = listOf(
        storage.effectiveKeyStoragePrefsName,
        "FlutterSecureStorageConfiguration:$storeName",
        storeName
    )
    return MethodChannel(
        messenger,
        "ai.agentkib.remote/diagnostics_secure_storage",
        StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue()
    ).also { channel ->
        channel.setMethodCallHandler { call, result ->
            if (call.method != "commit") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                result.success(commitAndSync(context, names))
            } catch (_: Exception) {
                result.error("secure_storage_commit_failed", null, null)
            }
        }
    }
}

private fun commitAndSync(context: Context, names: List<String>): Boolean {
    val directory = File(context.dataDir, "shared_prefs")
    for (name in names) {
        // A blocking commit on the same preferences flushes the plugin's prior
        // apply without modifying entries or handling any plaintext here.
        if (!context.getSharedPreferences(name, Context.MODE_PRIVATE).edit().commit()) {
            return false
        }
        // Verify the file sync ourselves because SharedPreferences does not
        // propagate the platform's fsync result. A leftover .bak could restore
        // the previous contents on cold start.
        if (File(directory, "$name.xml.bak").exists()) return false
        sync(File(directory, "$name.xml"))
    }
    sync(directory)
    return true
}

private fun sync(file: File) {
    val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
        OsConstants.O_RDONLY or OsConstants.O_CLOEXEC
    } else {
        OsConstants.O_RDONLY
    }
    val fd = Os.open(file.path, flags, 0)
    try {
        Os.fsync(fd)
    } finally {
        Os.close(fd)
    }
}
