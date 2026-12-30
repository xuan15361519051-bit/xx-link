package com.carriez.flutter_hbb

/**
 * Handle events from flutter
 * Request MediaProjection permission
 *
 * Inspired by [droidVNC-NG] https://github.com/bk138/droidVNC-NG
 */

import ffi.FFI

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.ClipData
import android.content.ClipboardManager
import android.graphics.Rect
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Bundle
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.WindowManager
import android.media.MediaCodecInfo
import android.media.MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface
import android.media.MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420SemiPlanar
import android.media.MediaCodecList
import android.media.MediaFormat
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.provider.Settings
import android.webkit.MimeTypeMap
import android.util.DisplayMetrics
import androidx.annotation.RequiresApi
import androidx.core.content.FileProvider
import org.json.JSONArray
import org.json.JSONObject
import com.hjq.permissions.XXPermissions
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.Inet4Address
import java.security.GeneralSecurityException
import java.security.InvalidKeyException
import java.security.KeyStore
import java.security.ProviderException
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec


internal const val MOUSE_BACK_SUPPRESS_WINDOW_MS = 200L

internal sealed class KeystoreDecryptResult {
    data class Success(val plaintext: String) : KeystoreDecryptResult()
    object CorruptOrMissing : KeystoreDecryptResult()
    data class TransientError(val message: String) : KeystoreDecryptResult()
}

internal fun classifyKeystoreDecryptError(error: Throwable): KeystoreDecryptResult {
    return when (error) {
        is AEADBadTagException,
        is InvalidKeyException,
        is IllegalArgumentException -> KeystoreDecryptResult.CorruptOrMissing
        else -> KeystoreDecryptResult.TransientError(
            error.message ?: error.javaClass.simpleName
        )
    }
}

internal fun shouldNotifyTailscaleIpChange(previousIp: String?, currentIp: String?): Boolean {
    return !currentIp.isNullOrBlank() && currentIp != previousIp
}

internal fun <T> encryptWithKeystoreRetry(
    getOrCreateKey: () -> T?,
    deleteKey: () -> Unit,
    encryptWithKey: (T) -> String?,
    onRecoverableError: ((Exception) -> Unit)? = null,
    onRetryError: ((Exception) -> Unit)? = null,
): String? {
    try {
        val secretKey = getOrCreateKey() ?: return null
        return encryptWithKey(secretKey)
    } catch (e: GeneralSecurityException) {
        onRecoverableError?.invoke(e)
    } catch (e: ProviderException) {
        onRecoverableError?.invoke(e)
    }
    return try {
        deleteKey()
        val freshKey = getOrCreateKey() ?: return null
        encryptWithKey(freshKey)
    } catch (e: Exception) {
        onRetryError?.invoke(e)
        null
    }
}

internal fun shouldSuppressMouseBackKey(
    remoteSessionActive: Boolean,
    keyCode: Int,
    isMouseSource: Boolean,
    nowMs: Long,
    lastMouseSecondaryOrBackMs: Long,
): Boolean {
    if (!remoteSessionActive || keyCode != KeyEvent.KEYCODE_BACK) {
        return false
    }
    if (isMouseSource) {
        return true
    }
    return lastMouseSecondaryOrBackMs > 0L &&
        nowMs >= lastMouseSecondaryOrBackMs &&
        (nowMs - lastMouseSecondaryOrBackMs) <= MOUSE_BACK_SUPPRESS_WINDOW_MS
}

internal fun acceptsUpdatePackage(appId: String, archiveId: () -> String?): Boolean =
    !appId.startsWith("com.desklink.app.community") || archiveId() == appId

internal fun isAllowedUpdateApkFile(file: File, updatesDir: File): Boolean {
    val updatesDirCanonical = runCatching { updatesDir.canonicalFile }.getOrNull() ?: return false
    val fileCanonical = runCatching { file.canonicalFile }.getOrNull() ?: return false
    if (!updatesDirCanonical.isDirectory) {
        return false
    }
    var parent = fileCanonical.parentFile
    var insideUpdatesDir = false
    while (parent != null) {
        if (parent == updatesDirCanonical) {
            insideUpdatesDir = true
            break
        }
        parent = parent.parentFile
    }
    if (!insideUpdatesDir) {
        return false
    }
    val fileNameLower = file.name.lowercase(Locale.ROOT)
    val canonicalNameLower = fileCanonical.name.lowercase(Locale.ROOT)
    return file.exists() &&
        file.isFile &&
        fileCanonical.exists() &&
        fileCanonical.isFile &&
        fileNameLower.endsWith(".apk") &&
        canonicalNameLower.endsWith(".apk")
}

class MainActivity : FlutterActivity() {
    companion object {
        private const val KEYSTORE_SESSION_ALIAS = "desklink_session_aes_gcm_v1"
        private const val KEYSTORE_SESSION_PREFIX = "keystore:v1:"
        private const val GCM_IV_LENGTH_BYTES = 12
        private const val GCM_TAG_LENGTH_BITS = 128

        private val keystoreExecutor = Executors.newSingleThreadExecutor()
        private val keystoreLock = Any()

        var flutterMethodChannel: MethodChannel? = null
        private var _rdClipboardManager: RdClipboardManager? = null
        val rdClipboardManager: RdClipboardManager?
            get() = _rdClipboardManager;
    }

    private val channelTag = "mChannel"
    private val networkChannelTag = "com.desklink.app/network"
    private val logTag = "mMainActivity"
    @Volatile
    private var remoteSessionActive: Boolean = false
    @Volatile
    private var lastMouseSecondaryOrBackMs: Long = 0L
    private var activeFlutterChannel: MethodChannel? = null
    private var activeNetworkChannel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var defaultNetworkMonitor: DefaultNetworkMonitor? = null
    private val networkExecutor = Executors.newSingleThreadExecutor()
    private val trackedVpnNetworks = ConcurrentHashMap.newKeySet<Network>()
    private val trackedVpnCapabilities = ConcurrentHashMap<Network, NetworkCapabilities>()
    private val trackedVpnLinkProperties = ConcurrentHashMap<Network, LinkProperties>()
    private var vpnNetworkCallback: ConnectivityManager.NetworkCallback? = null
    private var vpnConnectivityManager: ConnectivityManager? = null
    private val lastNotifiedTailscaleIp = AtomicReference<String?>(null)
    private sealed class PendingPicker {
        data class ImportFiles(val result: MethodChannel.Result) : PendingPicker()
        data class ExportFile(val source: File, val result: MethodChannel.Result) : PendingPicker()
        data class ImportDirectory(val result: MethodChannel.Result) : PendingPicker()
        data class ExportFiles(
            val sources: List<File>,
            val rejected: Int,
            val result: MethodChannel.Result,
            val documentLogs: Boolean = false
        ) : PendingPicker()
    }

    private data class ExportSource(
        val file: File,
        val children: List<ExportSource>?
    )

    private var pendingPicker: PendingPicker? = null
    private val documentPicker by lazy { DocumentPicker(this) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val flutterChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            channelTag
        )
        activeFlutterChannel = flutterChannel
        flutterMethodChannel = flutterChannel
        initFlutterChannel(flutterChannel)

        val networkChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            networkChannelTag
        )
        activeNetworkChannel = networkChannel
        initNetworkChannel(networkChannel)
        registerVpnNetworkCallback()
        if (defaultNetworkMonitor == null) {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm != null) {
                defaultNetworkMonitor = DefaultNetworkMonitor(cm, mainHandler).also { it.start() }
            }
        }
        thread {
            try {
                setCodecInfo()
            } catch (e: Exception) {
                Log.e("MainActivity", "Failed to setCodecInfo: ${e.message}", e)
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        unregisterVpnNetworkCallback()
        defaultNetworkMonitor?.stop()
        defaultNetworkMonitor = null
        activeFlutterChannel?.setMethodCallHandler(null)
        if (Companion.flutterMethodChannel === activeFlutterChannel) {
            Companion.flutterMethodChannel = null
        }
        activeFlutterChannel = null
        activeNetworkChannel?.setMethodCallHandler(null)
        activeNetworkChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        val inputPer = InputService.isOpen
        activity.runOnUiThread {
            flutterMethodChannel?.invokeMethod(
                "on_state_changed",
                mapOf("name" to "input", "value" to inputPer.toString())
            )
        }
    }

    override fun dispatchGenericMotionEvent(ev: MotionEvent): Boolean {
        recordMouseButtonIfNeeded(ev)
        return super.dispatchGenericMotionEvent(ev)
    }

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        recordMouseButtonIfNeeded(ev)
        return super.dispatchTouchEvent(ev)
    }

    private fun recordMouseButtonIfNeeded(ev: MotionEvent) {
        if (!remoteSessionActive) return
        val isMouse = ev.isFromSource(InputDevice.SOURCE_MOUSE) ||
            ev.isFromSource(InputDevice.SOURCE_MOUSE_RELATIVE) ||
            (0 until ev.pointerCount).any { ev.getToolType(it) == MotionEvent.TOOL_TYPE_MOUSE }
        if (!isMouse) return
        val hasSecondaryOrBackState =
            (ev.buttonState and (MotionEvent.BUTTON_SECONDARY or MotionEvent.BUTTON_BACK)) != 0
        val isSecondaryOrBackButtonAction =
            (ev.actionMasked == MotionEvent.ACTION_BUTTON_PRESS ||
                ev.actionMasked == MotionEvent.ACTION_BUTTON_RELEASE) &&
                (ev.actionButton == MotionEvent.BUTTON_SECONDARY ||
                    ev.actionButton == MotionEvent.BUTTON_BACK)
        if (hasSecondaryOrBackState || isSecondaryOrBackButtonAction) {
            lastMouseSecondaryOrBackMs = SystemClock.uptimeMillis()
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val isMouseSource = event.isFromSource(InputDevice.SOURCE_MOUSE) ||
            event.isFromSource(InputDevice.SOURCE_MOUSE_RELATIVE)
        if (shouldSuppressMouseBackKey(
                remoteSessionActive = remoteSessionActive,
                keyCode = event.keyCode,
                isMouseSource = isMouseSource,
                nowMs = SystemClock.uptimeMillis(),
                lastMouseSecondaryOrBackMs = lastMouseSecondaryOrBackMs,
            )
        ) {
            return true
        }
        if (event.action == KeyEvent.ACTION_DOWN &&
            KeyEvent.isModifierKey(event.keyCode) && currentFocus == null) {
            // Android can drop modifier-first input when the native view has no focus.
            findViewById<FlutterView>(FlutterActivity.FLUTTER_VIEW_ID)?.requestFocus()
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (documentPicker.onResult(requestCode, resultCode, data)) return
        if (requestCode == REQ_IMPORT_FILES) {
            val pending = pendingPicker as? PendingPicker.ImportFiles ?: return
            pendingPicker = null
            if (resultCode != Activity.RESULT_OK || data == null) {
                pending.result.success(emptyList<Map<String, String>>())
                return
            }

            val uris = linkedSetOf<Uri>()
            data.data?.let { uris.add(it) }
            data.clipData?.let { clipData ->
                for (index in 0 until clipData.itemCount) {
                    uris.add(clipData.getItemAt(index).uri)
                }
            }
            thread {
                val files = uris.map { uri ->
                    mapOf(
                        "uri" to uri.toString(),
                        "name" to (displayName(uri) ?: uri.lastPathSegment.orEmpty())
                    )
                }
                runOnUiThread { pending.result.success(files) }
            }
            return
        }
        if (requestCode == REQ_EXPORT_FILE) {
            val pending = pendingPicker as? PendingPicker.ExportFile ?: return
            pendingPicker = null
            val destination = data?.data

            if (resultCode != Activity.RESULT_OK || destination == null) {
                pending.result.success(false)
                return
            }

            thread {
                try {
                    FileInputStream(pending.source).use { input ->
                        contentResolver.openOutputStream(destination, "wt")?.use { output ->
                            input.copyTo(output)
                        } ?: throw IllegalStateException("Unable to open the selected destination")
                    }
                    runOnUiThread { pending.result.success(true) }
                } catch (e: Exception) {
                    Log.e(logTag, "Failed to export file", e)
                    runOnUiThread {
                        pending.result.error("export_failed", e.message, null)
                    }
                }
            }
            return
        }
        if (requestCode == REQ_IMPORT_DIRECTORY) {
            val pending = pendingPicker as? PendingPicker.ImportDirectory ?: return
            pendingPicker = null
            val treeUri = data?.data
            if (resultCode != Activity.RESULT_OK || treeUri == null) {
                pending.result.success(null)
                return
            }
            thread {
                val selected = mapOf(
                    "uri" to treeUri.toString(),
                    "name" to (treeDisplayName(treeUri) ?: "Imported")
                )
                runOnUiThread { pending.result.success(selected) }
            }
            return
        }
        if (requestCode == REQ_EXPORT_FILES) {
            val pending = pendingPicker as? PendingPicker.ExportFiles ?: return
            pendingPicker = null
            val treeUri = data?.data
            if (resultCode != Activity.RESULT_OK || treeUri == null) {
                pending.result.success(null)
                return
            }
            thread {
                var exported = 0
                var failed = pending.rejected
                var processed = 0
                try {
                    val sources = pending.sources.map { snapshotExportSource(it) }
                    val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
                    sources.forEach { source ->
                        val ok = source?.let {
                            copyExportSourceToTree(treeUri, rootDocId, it)
                        } ?: false
                        if (ok) exported++ else failed++
                        processed++
                    }
                } catch (e: Exception) {
                    Log.e(logTag, "Failed to export selected files", e)
                    failed += pending.sources.size - processed
                }
                if (pending.documentLogs) {
                    try {
                        exported += (application as MainApplication).documentStorage.logs.exportTo(treeUri)
                    } catch (error: Exception) {
                        Log.e(logTag, "Failed to export document logs", error)
                        failed++
                    }
                }
                runOnUiThread {
                    pending.result.success(mapOf("exported" to exported, "failed" to failed))
                }
            }
            return
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (_rdClipboardManager == null) {
            _rdClipboardManager = RdClipboardManager(
                applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            )
            FFI.setClipboardManager(_rdClipboardManager!!)
        }
    }

    override fun onDestroy() {
        documentPicker.close()
        pendingPicker?.let { pending ->
            pendingPicker = null
            val pendingResult = when (pending) {
                is PendingPicker.ImportFiles -> pending.result
                is PendingPicker.ExportFile -> pending.result
                is PendingPicker.ImportDirectory -> pending.result
                is PendingPicker.ExportFiles -> pending.result
            }
            runCatching {
                pendingResult.error("picker_closed", "Activity destroyed before picker completed", null)
            }
        }
        Log.e(logTag, "onDestroy")
        // The process can outlive the UI whenever something keeps it alive:
        // MainService, or the accessibility InputService on its own. Only the
        // former gets onTaskRemoved, so close outgoing sessions here too,
        // otherwise a session survives with no UI left to close it.
        // `isFinishing` distinguishes the user really leaving from a destroy
        // for recreation (configuration change, "don't keep activities"),
        // which must not tear down a live session.
        if (isFinishing) {
            FFI.closeAllSessions()
        }
        unregisterVpnNetworkCallback()
        defaultNetworkMonitor?.stop()
        defaultNetworkMonitor = null
        networkExecutor.shutdownNow()
        activeFlutterChannel?.setMethodCallHandler(null)
        if (Companion.flutterMethodChannel === activeFlutterChannel) {
            Companion.flutterMethodChannel = null
        }
        activeFlutterChannel = null
        activeNetworkChannel?.setMethodCallHandler(null)
        activeNetworkChannel = null
        super.onDestroy()
    }

    private fun initFlutterChannel(flutterMethodChannel: MethodChannel) {
        flutterMethodChannel.setMethodCallHandler { call, result ->
            if (documentPicker.handle(call, result)) return@setMethodCallHandler
            // make sure result will be invoked, otherwise flutter will await forever
            when (call.method) {
                "init_service" -> {
                    result.success(false)
                }
                "start_capture" -> {
                    result.success(false)
                }
                "stop_service" -> {
                    result.success(false)
                }
                "check_permission" -> {
                    if (call.arguments is String) {
                        result.success(XXPermissions.isGranted(context, call.arguments as String))
                    } else {
                        result.success(false)
                    }
                }
                "request_permission" -> {
                    if (call.arguments is String) {
                        requestPermission(context, call.arguments as String)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                START_ACTION -> {
                    if (call.arguments is String) {
                        startAction(context, call.arguments as String)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "check_video_permission" -> {
                    result.success(false)
                }
                "check_service" -> {
                    result.success(false)
                }
                "stop_input" -> {
                    result.success(false)
                }
                "cancel_notification" -> {
                    result.success(false)
                }
                "enable_soft_keyboard" -> {
                    val enabled = call.arguments as? Boolean ?: run {
                        result.error("invalid_args", "Expected Boolean for enable_soft_keyboard", null)
                        return@setMethodCallHandler
                    }
                    // https://blog.csdn.net/hanye2020/article/details/105553780
                    if (enabled) {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM)
                    } else {
                        window.addFlags(WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM)
                    }
                    result.success(true)

                }
                "try_sync_clipboard" -> {
                    val synced = rdClipboardManager?.syncClipboard(true) ?: false
                    result.success(synced)
                }
                GET_START_ON_BOOT_OPT -> {
                    val prefs = getSharedPreferences(KEY_SHARED_PREFERENCES, MODE_PRIVATE)
                    result.success(prefs.getBoolean(KEY_START_ON_BOOT_OPT, false))
                }
                SET_START_ON_BOOT_OPT -> {
                    if (call.arguments is Boolean) {
                        val prefs = getSharedPreferences(KEY_SHARED_PREFERENCES, MODE_PRIVATE)
                        val edit = prefs.edit()
                        edit.putBoolean(KEY_START_ON_BOOT_OPT, call.arguments as Boolean)
                        edit.apply()
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                SYNC_APP_DIR_CONFIG_PATH -> {
                    if (call.arguments is String) {
                        val prefs = getSharedPreferences(KEY_SHARED_PREFERENCES, MODE_PRIVATE)
                        val edit = prefs.edit()
                        edit.putString(KEY_APP_DIR_CONFIG_PATH, call.arguments as String)
                        edit.apply()
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                PICK_IMPORT_FILES -> {
                    if (pendingPicker != null) {
                        result.error("picker_in_progress", "Another document picker is already open", null)
                    } else {
                        pendingPicker = PendingPicker.ImportFiles(result)
                        try {
                            startActivityForResult(
                                Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                    addCategory(Intent.CATEGORY_OPENABLE)
                                    type = "*/*"
                                    putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                                },
                                REQ_IMPORT_FILES
                            )
                        } catch (e: Exception) {
                            pendingPicker = null
                            result.error("picker_unavailable", e.message, null)
                        }
                    }
                }
                IMPORT_FILE -> {
                    val arguments = call.arguments as? Map<*, *>
                    val uri = (arguments?.get("uri") as? String)?.let {
                        runCatching { Uri.parse(it) }.getOrNull()
                    }
                    val path = arguments?.get("path") as? String
                    val overwrite = arguments?.get("overwrite") as? Boolean ?: false
                    val destination = path?.let { canonicalAppScopedFile(it) }

                    if (uri?.scheme != "content") {
                        result.error("invalid_uri", "The selected document URI is invalid", null)
                    } else if (destination == null ||
                        destination.isDirectory ||
                        destination.parentFile?.isDirectory != true) {
                        result.error("invalid_destination", "The destination is outside app-scoped storage", null)
                    } else {
                        thread {
                            var temporary: File? = null
                            var reservedDestination = false
                            var errorCode = "import_failed"
                            try {
                                val temporaryFile = File.createTempFile(
                                    ".rustdesk-import-",
                                    ".tmp",
                                    destination.parentFile
                                )
                                temporary = temporaryFile
                                contentResolver.openInputStream(uri)?.use { input ->
                                    FileOutputStream(temporaryFile).use { output ->
                                        input.copyTo(output)
                                    }
                                } ?: throw IllegalStateException("Unable to open the selected document")
                                if (!overwrite) {
                                    reservedDestination = destination.createNewFile()
                                    if (!reservedDestination) {
                                        throw IllegalStateException("The destination already exists")
                                    }
                                }
                                if (!temporaryFile.renameTo(destination)) {
                                    if (reservedDestination) {
                                        destination.delete()
                                    }
                                    errorCode = "rename_failed"
                                    throw IllegalStateException("Unable to replace the destination")
                                }
                                runOnUiThread { result.success(true) }
                            } catch (e: Exception) {
                                Log.e(logTag, "Failed to import file", e)
                                runOnUiThread {
                                    result.error(errorCode, e.message, null)
                                }
                            } finally {
                                temporary?.delete()
                            }
                        }
                    }
                }
                EXPORT_FILE -> {
                    val path = (call.arguments as? Map<*, *>)?.get("path") as? String
                    val source = path?.let { canonicalExportSource(it) }

                    if (source?.isFile != true) {
                        result.error("invalid_source", "The file is outside app-scoped storage", null)
                    } else if (pendingPicker != null) {
                        result.error("picker_in_progress", "Another document picker is already open", null)
                    } else {
                        val mimeType = MimeTypeMap.getSingleton()
                            .getMimeTypeFromExtension(source.extension.lowercase())
                            ?: "application/octet-stream"
                        pendingPicker = PendingPicker.ExportFile(source, result)
                        try {
                            startActivityForResult(
                                Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                    addCategory(Intent.CATEGORY_OPENABLE)
                                    type = mimeType
                                    putExtra(Intent.EXTRA_TITLE, source.name)
                                },
                                REQ_EXPORT_FILE
                            )
                        } catch (e: Exception) {
                            pendingPicker = null
                            result.error("picker_unavailable", e.message, null)
                        }
                    }
                }
                PICK_IMPORT_DIRECTORY -> {
                    if (pendingPicker != null) {
                        result.error("picker_in_progress", "Another document picker is already open", null)
                    } else {
                        pendingPicker = PendingPicker.ImportDirectory(result)
                        try {
                            startActivityForResult(
                                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                                    putExtra(Intent.EXTRA_TITLE, "Select the folder to import")
                                },
                                REQ_IMPORT_DIRECTORY
                            )
                        } catch (e: Exception) {
                            pendingPicker = null
                            result.error("picker_unavailable", e.message, null)
                        }
                    }
                }
                IMPORT_DIRECTORY -> {
                    val arguments = call.arguments as? Map<*, *>
                    val uri = (arguments?.get("uri") as? String)?.let {
                        runCatching { Uri.parse(it) }.getOrNull()
                    }
                    val path = arguments?.get("path") as? String
                    val overwrite = arguments?.get("overwrite") as? Boolean ?: false
                    val destination = path?.let { canonicalAppScopedFile(it) }

                    if (uri?.scheme != "content") {
                        result.error("invalid_uri", "The selected document URI is invalid", null)
                    } else if (destination == null ||
                        destination.parentFile?.isDirectory != true ||
                        (destination.exists() && !destination.isDirectory)) {
                        result.error("invalid_destination", "The destination is outside app-scoped storage", null)
                    } else {
                        thread {
                            var temporary: File? = null
                            var backup: File? = null
                            val ok = try {
                                val parent = destination.parentFile
                                    ?: throw IllegalStateException("The destination has no parent")
                                temporary = File.createTempFile(
                                    ".rustdesk-import-dir-",
                                    ".tmp",
                                    parent
                                ).also {
                                    if (!it.delete() || !it.mkdir()) {
                                        throw IllegalStateException("Unable to create a temporary folder")
                                    }
                                }
                                if (!copyDocumentTreeToFile(uri, temporary!!)) {
                                    throw IllegalStateException("Unable to read all folder contents")
                                }
                                if (destination.exists()) {
                                    if (!overwrite) {
                                        throw IllegalStateException("The destination already exists")
                                    }
                                    val backupFile = File.createTempFile(
                                        ".rustdesk-import-backup-",
                                        ".tmp",
                                        parent
                                    )
                                    if (!backupFile.delete()) {
                                        throw IllegalStateException("Unable to prepare the destination backup")
                                    }
                                    backup = backupFile
                                    if (!destination.renameTo(backupFile)) {
                                        throw IllegalStateException("Unable to replace the destination")
                                    }
                                }
                                if (!temporary!!.renameTo(destination)) {
                                    val destinationBackup = backup
                                    if (destinationBackup != null &&
                                        !destinationBackup.renameTo(destination)
                                    ) {
                                        throw IllegalStateException(
                                            "Unable to move the imported folder and restore " +
                                                "the destination from $destinationBackup"
                                        )
                                    }
                                    throw IllegalStateException("Unable to move the imported folder")
                                }
                                temporary = null
                                val destinationBackup = backup
                                if (destinationBackup != null &&
                                    !destinationBackup.deleteRecursively()
                                ) {
                                    throw IllegalStateException(
                                        "Unable to remove the destination backup: $destinationBackup"
                                    )
                                }
                                backup = null
                                true
                            } catch (e: Exception) {
                                Log.e(logTag, "Failed to import directory", e)
                                false
                            } finally {
                                temporary?.deleteRecursively()
                            }
                            runOnUiThread { result.success(ok) }
                        }
                    }
                }
                EXPORT_FILES -> {
                    val paths = (call.arguments as? Map<*, *>)?.get("paths") as? List<*>
                    val documentLogs = (call.arguments as? Map<*, *>)?.get("documentLogs") == true
                    if (paths == null || (paths.isEmpty() && !documentLogs)) {
                        result.error("invalid_source", "The selected files are outside app-scoped storage", null)
                    } else {
                        val sources = paths.mapNotNull {
                            (it as? String)?.let(::canonicalExportSource)
                        }
                        val rejected = paths.size - sources.size
                        if (sources.isEmpty() && (!documentLogs ||
                            !(application as MainApplication).documentStorage.logs.hasPermission())) {
                            result.success(mapOf("exported" to 0, "failed" to rejected))
                        } else if (pendingPicker != null) {
                            result.error("picker_in_progress", "Another document picker is already open", null)
                        } else {
                            pendingPicker = PendingPicker.ExportFiles(
                                sources, rejected, result, documentLogs = documentLogs)
                            try {
                                startActivityForResult(
                                    Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                                        putExtra(Intent.EXTRA_TITLE, "Select the destination folder")
                                    },
                                    REQ_EXPORT_FILES
                                )
                            } catch (e: Exception) {
                                pendingPicker = null
                                result.error("picker_unavailable", e.message, null)
                            }
                        }
                    }
                }
                GET_VALUE -> {
                    if (call.arguments is String) {
                        if (call.arguments == KEY_IS_SUPPORT_VOICE_CALL) {
                            result.success(false)
                        } else {
                            result.error("-1", "No such key", null)
                        }
                    } else {
                        result.success(null)
                    }
                }
                "on_voice_call_started" -> {
                    result.success(false)
                }
                "on_voice_call_closed" -> {
                    result.success(null)
                }
                else -> {
                    result.error("-1", "No such method", null)
                }
            }
        }
    }

    private fun initNetworkChannel(networkChannel: MethodChannel) {
        networkChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getTailscaleIpv4" -> {
                    runNetworkTask(result) {
                        detectVpnTailscaleIpv4()
                    }
                }
                "forceSyncClipboard" -> {
                    try {
                        val args = call.arguments as? Map<*, *>
                        val text = args?.get("text") as? String
                        val manager = rdClipboardManager ?: RdClipboardManager(
                            applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                        ).also {
                            _rdClipboardManager = it
                            FFI.setClipboardManager(it)
                        }
                        val synced = if (!text.isNullOrEmpty()) {
                            manager.syncTextDirectly(text, force = true)
                        } else {
                            manager.syncClipboard(true, force = true)
                        }
                        result.success(synced)
                    } catch (e: Exception) {
                        Log.w(logTag, "forceSyncClipboard failed: ${e.message}", e)
                        result.success(false)
                    }
                }
                "encryptSession" -> {
                    val plaintext = (call.arguments as? Map<*, *>)?.get("plaintext") as? String
                    if (plaintext == null) {
                        result.success(null)
                    } else {
                        runKeystoreEncryptTask(plaintext, result)
                    }
                }
                "decryptSession" -> {
                    val encoded = (call.arguments as? Map<*, *>)?.get("encoded") as? String
                    if (encoded.isNullOrEmpty()) {
                        result.success(null)
                    } else {
                        runKeystoreDecryptTask(encoded, result)
                    }
                }
                "listDocumentDir" -> {
                    val path = (call.arguments as? Map<*, *>)?.get("path") as? String
                    if (path.isNullOrEmpty()) {
                        result.success(null)
                    } else {
                        runNetworkTask(result) {
                            val req = JSONObject()
                                .put("op", "list")
                                .put("path", path)
                                .toString()
                            (application as? MainApplication)?.documentStorage?.request(req)
                        }
                    }
                }
                "setGestureExclusionRects" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                        result.success(false)
                    } else {
                        val applied = try {
                            val rawRects = (call.arguments as? Map<*, *>)?.get("rects") as? List<*>
                            val exclusionRects = ArrayList<Rect>()
                            if (rawRects != null) {
                                for (entry in rawRects) {
                                    val rectMap = entry as? Map<*, *> ?: continue
                                    val left = (rectMap["left"] as? Number)?.toInt() ?: continue
                                    val top = (rectMap["top"] as? Number)?.toInt() ?: continue
                                    val right = (rectMap["right"] as? Number)?.toInt() ?: continue
                                    val bottom = (rectMap["bottom"] as? Number)?.toInt() ?: continue
                                    if (right > left && bottom > top) {
                                        exclusionRects.add(Rect(left, top, right, bottom))
                                    }
                                }
                            }
                            val decorView = window?.decorView
                            if (decorView != null) {
                                decorView.systemGestureExclusionRects = exclusionRects
                                true
                            } else {
                                false
                            }
                        } catch (e: Exception) {
                            Log.w(logTag, "setGestureExclusionRects failed: ${e.message}")
                            false
                        }
                        result.success(applied)
                    }
                }
                "setRemoteSessionActive" -> {
                    val active = ((call.arguments as? Map<*, *>)?.get("active") as? Boolean)
                        ?: (call.arguments as? Boolean)
                        ?: false
                    remoteSessionActive = active
                    if (!active) {
                        lastMouseSecondaryOrBackMs = 0L
                    }
                    result.success(true)
                }
                "canRequestPackageInstalls" -> {
                    val canInstall = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                        true
                    } else {
                        try {
                            packageManager.canRequestPackageInstalls()
                        } catch (e: Exception) {
                            Log.w(logTag, "canRequestPackageInstalls failed: ${e.message}")
                            false
                        }
                    }
                    result.success(canInstall)
                }
                "openUnknownSourcesSettings" -> {
                    val opened = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        try {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            true
                        } catch (e: Exception) {
                            Log.w(logTag, "openUnknownSourcesSettings failed: ${e.message}")
                            false
                        }
                    } else {
                        true
                    }
                    result.success(opened)
                }
                "installApk" -> {
                    val path = (call.arguments as? Map<*, *>)?.get("path") as? String
                    val started = if (path.isNullOrBlank()) {
                        false
                    } else {
                        try {
                            val updatesDir = File(cacheDir, "updates")
                            val apkFile = File(path)
                            if (!isAllowedUpdateApkFile(apkFile, updatesDir)) {
                                Log.w(logTag, "installApk rejected disallowed path")
                                false
                            } else if (!acceptsUpdatePackage(packageName) {
                                    packageManager.getPackageArchiveInfo(apkFile.canonicalPath, 0)?.packageName
                                }) {
                                Log.w(logTag, "installApk rejected a different application ID")
                                false
                            } else {
                                val uri = FileProvider.getUriForFile(
                                    this,
                                    "${packageName}.fileprovider",
                                    apkFile.canonicalFile
                                )
                                val intent = Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(uri, "application/vnd.android.package-archive")
                                    addFlags(
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                            Intent.FLAG_ACTIVITY_NEW_TASK
                                    )
                                }
                                startActivity(intent)
                                true
                            }
                        } catch (e: Exception) {
                            Log.w(logTag, "installApk failed: ${e.message}")
                            false
                        }
                    }
                    result.success(started)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun runKeystoreEncryptTask(plaintext: String, result: MethodChannel.Result) {
        try {
            keystoreExecutor.execute {
                val value = synchronized(keystoreLock) {
                    encryptSessionWithKeystore(plaintext)
                }
                mainHandler.post {
                    runCatching { result.success(value) }
                }
            }
        } catch (e: Exception) {
            Log.w(logTag, "Failed to schedule encryptSession task: ${e.javaClass.simpleName}")
            result.error("KEYSTORE_TRANSIENT", e.message ?: e.javaClass.simpleName, null)
        }
    }

    private fun runKeystoreDecryptTask(encoded: String, result: MethodChannel.Result) {
        try {
            keystoreExecutor.execute {
                val outcome = synchronized(keystoreLock) {
                    decryptSessionWithKeystore(encoded)
                }
                mainHandler.post {
                    runCatching {
                        when (outcome) {
                            is KeystoreDecryptResult.Success -> result.success(outcome.plaintext)
                            KeystoreDecryptResult.CorruptOrMissing -> result.success(null)
                            is KeystoreDecryptResult.TransientError ->
                                result.error("KEYSTORE_TRANSIENT", outcome.message, null)
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(logTag, "Failed to schedule decryptSession task: ${e.javaClass.simpleName}")
            result.error("KEYSTORE_TRANSIENT", e.message ?: e.javaClass.simpleName, null)
        }
    }

    private fun notifyTailscaleIpChangedIfNeeded() {
        val currentIp = detectVpnTailscaleIpv4()
        val previousIp = lastNotifiedTailscaleIp.getAndSet(currentIp)
        if (!shouldNotifyTailscaleIpChange(previousIp, currentIp)) {
            return
        }
        val ip = currentIp ?: return
        mainHandler.post {
            if (lastNotifiedTailscaleIp.get() != ip) return@post
            val channel = activeFlutterChannel ?: Companion.flutterMethodChannel ?: return@post
            runCatching {
                channel.invokeMethod("on_tailscale_ip_changed", ip)
            }.onFailure {
                Log.w(logTag, "Failed to dispatch on_tailscale_ip_changed: ${it.message}")
            }
        }
    }

    private fun <T> runNetworkTask(result: MethodChannel.Result, block: () -> T) {
        try {
            networkExecutor.execute {
                val value = try {
                    block()
                } catch (e: Exception) {
                    Log.w(logTag, "Network channel task failed: ${e.message}")
                    null
                }
                mainHandler.post {
                    runCatching { result.success(value) }
                }
            }
        } catch (e: Exception) {
            Log.w(logTag, "Failed to schedule network channel task: ${e.message}")
            result.success(null)
        }
    }

    private fun registerVpnNetworkCallback() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || vpnNetworkCallback != null) {
            return
        }
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                trackedVpnNetworks.add(network)
                notifyTailscaleIpChangedIfNeeded()
            }

            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                trackedVpnNetworks.add(network)
                trackedVpnCapabilities[network] = networkCapabilities
                notifyTailscaleIpChangedIfNeeded()
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                trackedVpnNetworks.add(network)
                trackedVpnLinkProperties[network] = linkProperties
                notifyTailscaleIpChangedIfNeeded()
            }

            override fun onLost(network: Network) {
                trackedVpnNetworks.remove(network)
                trackedVpnCapabilities.remove(network)
                trackedVpnLinkProperties.remove(network)
                notifyTailscaleIpChangedIfNeeded()
            }
        }
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_VPN)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .build()
        runCatching {
            cm.registerNetworkCallback(request, callback)
            vpnConnectivityManager = cm
            vpnNetworkCallback = callback
            runCatching {
                networkExecutor.execute { notifyTailscaleIpChangedIfNeeded() }
            }
        }.onFailure {
            Log.w(logTag, "registerVpnNetworkCallback failed: ${it.message}")
        }
    }

    private fun unregisterVpnNetworkCallback() {
        lastNotifiedTailscaleIp.set(null)
        val callback = vpnNetworkCallback ?: return
        vpnNetworkCallback = null
        val cm = vpnConnectivityManager
        vpnConnectivityManager = null
        trackedVpnNetworks.clear()
        trackedVpnCapabilities.clear()
        trackedVpnLinkProperties.clear()
        if (cm != null) {
            runCatching { cm.unregisterNetworkCallback(callback) }
        }
    }

    private fun detectVpnTailscaleIpv4(): String? {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return null
            val activeNet = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                cm.activeNetwork
            } else {
                null
            }
            val networks = LinkedHashSet<Network>()
            if (activeNet != null) {
                networks.add(activeNet)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && trackedVpnNetworks.isNotEmpty()) {
                networks.addAll(trackedVpnNetworks)
            } else {
                @Suppress("DEPRECATION")
                networks.addAll(cm.allNetworks)
            }
            val candidates = ArrayList<VpnNetworkCandidate>(networks.size)
            for (network in networks) {
                val caps = trackedVpnCapabilities[network] ?: cm.getNetworkCapabilities(network) ?: continue
                if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
                val linkProps = trackedVpnLinkProperties[network] ?: cm.getLinkProperties(network) ?: continue
                val ipv4Addresses = linkProps.linkAddresses.mapNotNull { linkAddr ->
                    (linkAddr.address as? Inet4Address)?.hostAddress
                }
                if (ipv4Addresses.isEmpty()) continue
                val dnsServers = linkProps.dnsServers.mapNotNull { it.hostAddress }
                candidates.add(
                    VpnNetworkCandidate(
                        interfaceName = linkProps.interfaceName,
                        dnsServers = dnsServers,
                        domains = linkProps.domains,
                        ipv4Addresses = ipv4Addresses,
                        isActiveNetwork = (network == activeNet),
                    )
                )
            }
            selectPreferredTailscaleIpv4(candidates)
        } catch (e: Exception) {
            Log.w(logTag, "detectVpnTailscaleIpv4 failed: ${e.message}")
            null
        }
    }

    private fun getOrCreateSessionSecretKey(): SecretKey? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return null
        }
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = (keyStore.getEntry(KEYSTORE_SESSION_ALIAS, null) as? KeyStore.SecretKeyEntry)?.secretKey
        if (existing != null) {
            return existing
        }
        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            KEYSTORE_SESSION_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    private fun deleteSessionSecretKey() {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (keyStore.containsAlias(KEYSTORE_SESSION_ALIAS)) {
            keyStore.deleteEntry(KEYSTORE_SESSION_ALIAS)
        }
    }

    private fun encryptWithSecretKey(secretKey: SecretKey, plaintext: String): String? {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secretKey)
        val iv = cipher.iv
        if (iv == null || iv.size != GCM_IV_LENGTH_BYTES) {
            return null
        }
        val ciphertext = cipher.doFinal(plaintext.toByteArray(Charsets.UTF_8))
        val combined = ByteArray(iv.size + ciphertext.size)
        System.arraycopy(iv, 0, combined, 0, iv.size)
        System.arraycopy(ciphertext, 0, combined, iv.size, ciphertext.size)
        return KEYSTORE_SESSION_PREFIX + Base64.encodeToString(combined, Base64.NO_WRAP)
    }

    private fun encryptSessionWithKeystore(plaintext: String): String? {
        return try {
            encryptWithKeystoreRetry(
                getOrCreateKey = ::getOrCreateSessionSecretKey,
                deleteKey = ::deleteSessionSecretKey,
                encryptWithKey = { secretKey -> encryptWithSecretKey(secretKey, plaintext) },
                onRecoverableError = { e ->
                    Log.w(logTag, "encryptSession failed (${e.javaClass.simpleName}), recreating keystore key")
                },
                onRetryError = { e ->
                    Log.w(logTag, "encryptSession retry failed: ${e.javaClass.simpleName}")
                },
            )
        } catch (e: Exception) {
            Log.w(logTag, "encryptSession failed: ${e.javaClass.simpleName}")
            null
        }
    }

    private fun decryptSessionWithKeystore(encoded: String): KeystoreDecryptResult {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || !encoded.startsWith(KEYSTORE_SESSION_PREFIX)) {
            return KeystoreDecryptResult.CorruptOrMissing
        }
        return try {
            val payload = encoded.substring(KEYSTORE_SESSION_PREFIX.length)
            val combined = Base64.decode(payload, Base64.DEFAULT)
            if (combined.size <= GCM_IV_LENGTH_BYTES) {
                return KeystoreDecryptResult.CorruptOrMissing
            }
            val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            val secretKey = (keyStore.getEntry(KEYSTORE_SESSION_ALIAS, null) as? KeyStore.SecretKeyEntry)?.secretKey
                ?: return KeystoreDecryptResult.CorruptOrMissing
            val iv = combined.copyOfRange(0, GCM_IV_LENGTH_BYTES)
            val ciphertext = combined.copyOfRange(GCM_IV_LENGTH_BYTES, combined.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(GCM_TAG_LENGTH_BITS, iv))
            KeystoreDecryptResult.Success(String(cipher.doFinal(ciphertext), Charsets.UTF_8))
        } catch (e: Exception) {
            if (e is InterruptedException) {
                Thread.currentThread().interrupt()
            }
            Log.w(logTag, "decryptSession failed: ${e.javaClass.simpleName}")
            classifyKeystoreDecryptError(e)
        }
    }

    private fun canonicalAppScopedFile(path: String): File? {
        val file = runCatching { File(path).canonicalFile }.getOrNull() ?: return null
        val allowedRoots = listOfNotNull(filesDir, getExternalFilesDir(null)).mapNotNull {
            runCatching { it.canonicalFile }.getOrNull()
        }
        return file.takeIf { candidate ->
            allowedRoots.any { root ->
                candidate == root || candidate.path.startsWith(root.path + File.separator)
            }
        }
    }

    private fun canonicalExportSource(path: String): File? {
        val original = File(path).absoluteFile
        val canonical = canonicalAppScopedFile(path) ?: return null
        return canonical.takeIf {
            original.path == canonical.path && (canonical.isFile || canonical.isDirectory)
        }
    }

    private fun snapshotExportSource(source: File): ExportSource? {
        val safeSource = canonicalExportSource(source.path) ?: return null
        if (safeSource.isFile) return ExportSource(safeSource, null)
        val sourceChildren = safeSource.listFiles() ?: return null
        val children = ArrayList<ExportSource>(sourceChildren.size)
        for (child in sourceChildren) {
            val snapshot = snapshotExportSource(child) ?: return null
            children.add(snapshot)
        }
        return ExportSource(safeSource, children)
    }

    private fun copyExportSourceToTree(
        treeUri: Uri,
        parentDocId: String,
        source: ExportSource
    ): Boolean {
        val children = source.children
        return if (children == null) {
            copyFileToTree(treeUri, parentDocId, source.file)
        } else {
            copyDirToTree(treeUri, parentDocId, source)
        }
    }

    private fun treeDisplayName(treeUri: Uri): String? {
        return try {
            val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
            val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, rootDocId)
            contentResolver.query(
                docUri,
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
        } catch (e: Exception) {
            Log.w(logTag, "Failed to read selected folder name", e)
            null
        }
    }

    private fun copyDocumentTreeToFile(treeUri: Uri, destinationDir: File): Boolean {
        val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
        return copyChildrenToFile(treeUri, rootDocId, destinationDir)
    }

    private fun copyChildrenToFile(
        treeUri: Uri,
        parentDocId: String,
        destinationDir: File
    ): Boolean {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        var ok = true
        val destinationNames = HashSet<String>()
        val cursor = contentResolver.query(childrenUri, childColumns, null, null, null)
            ?: return false
        cursor.use {
            while (cursor.moveToNext()) {
                val docId = cursor.getString(0)
                val name = cursor.getString(1)
                val mime = cursor.getString(2)
                val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                if (name != null && !destinationNames.add(name)) {
                    ok = false
                    continue
                }
                val destination = safeDestinationChild(destinationDir, name)
                if (destination == null || destination.exists()) {
                    ok = false
                    continue
                }
                if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                    if (!destination.mkdirs() && !destination.isDirectory) {
                        ok = false
                        continue
                    }
                    if (!copyChildrenToFile(treeUri, docId, destination)) {
                        ok = false
                    }
                } else if (!copyDocumentToFile(docUri, destination)) {
                    ok = false
                }
            }
        }
        return ok
    }

    private fun safeDestinationChild(destinationDir: File, name: String?): File? {
        if (name.isNullOrEmpty() || name == "." || name == ".." ||
            name.indexOf('\u0000') >= 0 || name.contains('/') || name.contains('\\')) {
            return null
        }
        val parent = runCatching { destinationDir.canonicalFile }.getOrNull() ?: return null
        val child = runCatching { File(parent, name).canonicalFile }.getOrNull() ?: return null
        return child.takeIf { it.path.startsWith(parent.path + File.separator) }
    }

    private fun copyDocumentToFile(uri: Uri, destination: File): Boolean {
        return try {
            destination.parentFile?.mkdirs()
            if (destination.exists() && !destination.delete()) {
                return false
            }
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(destination).use { output -> input.copyTo(output) }
            } != null
        } catch (e: Exception) {
            Log.e(logTag, "Failed to copy document to $destination", e)
            false
        }
    }

    private fun copyFileToTree(treeUri: Uri, parentDocId: String, source: File): Boolean {
        val safeSource = canonicalExportSource(source.path)?.takeIf { it.isFile } ?: return false
        return try {
            val mime = MimeTypeMap.getSingleton()
                .getMimeTypeFromExtension(safeSource.extension.lowercase())
                ?: "application/octet-stream"
            val parentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, parentDocId)
            val docUri = DocumentsContract.createDocument(
                contentResolver,
                parentUri,
                mime,
                safeSource.name
            ) ?: return false
            contentResolver.openOutputStream(docUri, "wt")?.use { output ->
                FileInputStream(safeSource).use { input -> input.copyTo(output) }
            } ?: return false
            true
        } catch (e: Exception) {
            Log.e(logTag, "Failed to export file $safeSource", e)
            false
        }
    }

    private fun copyDirToTree(
        treeUri: Uri,
        parentDocId: String,
        source: ExportSource
    ): Boolean {
        val children = source.children ?: return false
        val safeSource = canonicalExportSource(source.file.path)?.takeIf { it.isDirectory }
            ?: return false
        val parentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, parentDocId)
        var dirDocId = findChildDocId(treeUri, parentDocId, safeSource.name)
        if (dirDocId == null) {
            dirDocId = try {
                DocumentsContract.createDocument(
                    contentResolver,
                    parentUri,
                    DocumentsContract.Document.MIME_TYPE_DIR,
                    safeSource.name
                )?.let { DocumentsContract.getDocumentId(it) }
            } catch (e: Exception) {
                Log.e(logTag, "Failed to create folder ${safeSource.name}", e)
                null
            }
        }
        if (dirDocId == null) return false

        var ok = true
        children.forEach { child ->
            val childOk = copyExportSourceToTree(treeUri, dirDocId, child)
            if (!childOk) ok = false
        }
        return ok
    }

    private fun findChildDocId(treeUri: Uri, parentDocId: String, name: String): String? {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        val cursor = contentResolver.query(childrenUri, childColumns, null, null, null)
            ?: throw IllegalStateException("Unable to query destination folder")
        cursor.use {
            while (cursor.moveToNext()) {
                if (cursor.getString(1) == name &&
                    cursor.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR
                ) {
                    return cursor.getString(0)
                }
            }
        }
        return null
    }

    private val childColumns = arrayOf(
        DocumentsContract.Document.COLUMN_DOCUMENT_ID,
        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
        DocumentsContract.Document.COLUMN_MIME_TYPE
    )

    private fun displayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        } catch (e: Exception) {
            Log.w(logTag, "Failed to read selected document name", e)
            null
        }
    }

    private fun setCodecInfo() {
        val codecList = MediaCodecList(MediaCodecList.REGULAR_CODECS)
        val codecs = codecList.codecInfos
        val codecArray = JSONArray()

        val windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val wh = getScreenSize(windowManager)
        var w = wh.first
        var h = wh.second
        val align = 64
        w = (w + align - 1) / align * align
        h = (h + align - 1) / align * align
        codecs.forEach { codec ->
            var hw: Boolean? = null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                hw = codec.isHardwareAccelerated
            } else {
                // https://chromium.googlesource.com/external/webrtc/+/HEAD/sdk/android/src/java/org/webrtc/MediaCodecUtils.java#29
                // https://chromium.googlesource.com/external/webrtc/+/master/sdk/android/api/org/webrtc/HardwareVideoEncoderFactory.java#229
                if (listOf("OMX.google.", "OMX.SEC.", "c2.android").any { codec.name.startsWith(it, true) }) {
                    hw = false
                } else if (listOf("c2.qti", "OMX.qcom.video", "OMX.Exynos", "OMX.hisi", "OMX.MTK", "OMX.Intel", "OMX.Nvidia").any { codec.name.startsWith(it, true) }) {
                    hw = true
                }
            }
            if (hw != true) {
                return@forEach
            }
            for (type in codec.supportedTypes) {
                if (type != "video/avc" && type != "video/hevc") { // "video/x-vnd.on2.vp8", "video/x-vnd.on2.vp9", "video/av01"
                    continue
                }
                val caps = codec.getCapabilitiesForType(type)
                val videoCaps = caps.videoCapabilities ?: continue
                val surface = caps.colorFormats.contains(COLOR_FormatSurface)
                val nv12 = caps.colorFormats.contains(COLOR_FormatYUV420SemiPlanar)
                if (codec.isEncoder) {
                    if (!(nv12 || surface)) {
                        continue
                    }
                    // Encoder's max_height and max_width are interchangeable
                    if (!videoCaps.isSizeSupported(w, h) && !videoCaps.isSizeSupported(h, w)) {
                        continue
                    }
                }
                val codecObject = JSONObject()
                codecObject.put("name", codec.name)
                codecObject.put("is_encoder", codec.isEncoder)
                codecObject.put("hw", hw)
                codecObject.put("mime_type", type)
                codecObject.put("min_width", videoCaps.supportedWidths.lower)
                codecObject.put("max_width", videoCaps.supportedWidths.upper)
                codecObject.put("min_height", videoCaps.supportedHeights.lower)
                codecObject.put("max_height", videoCaps.supportedHeights.upper)
                codecObject.put("surface", surface)
                codecObject.put("nv12", nv12)
                if (!codec.isEncoder && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    codecObject.put(
                        "low_latency",
                        caps.isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency)
                    )
                }
                codecObject.put("min_bitrate", videoCaps.bitrateRange.lower / 1000)
                codecObject.put("max_bitrate", videoCaps.bitrateRange.upper / 1000)
                codecArray.put(codecObject)
            }
        }
        val result = JSONObject()
        result.put("version", Build.VERSION.SDK_INT)
        result.put("w", w)
        result.put("h", h)
        result.put("codecs", codecArray)
        FFI.setCodecInfo(result.toString())
    }
}
