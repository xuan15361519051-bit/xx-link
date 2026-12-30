package com.carriez.flutter_hbb

import java.nio.ByteBuffer
import java.security.MessageDigest

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.os.Parcel
import android.util.Log
import androidx.annotation.Keep

import hbb.MessageOuterClass.ClipboardFormat
import hbb.MessageOuterClass.Clipboard
import hbb.MessageOuterClass.MultiClipboards

import ffi.FFI

internal data class ClipboardItemSnapshot(
    val text: String?,
    val htmlText: String?,
)

internal data class ClipboardSnapshot(
    val mimeTypes: List<String>,
    val items: List<ClipboardItemSnapshot>,
)

internal data class ClipboardDigest(
    val mimeTypes: List<String>,
    val itemCount: Int,
    val contentSha256Hex: String,
)

internal const val MAX_CLIPBOARD_PARCEL_BYTES = 800 * 1024

internal val SUPPORTED_CLIPBOARD_MIME_TYPES = arrayOf(
    "text/plain",
    "text/html",
)

internal fun isSupportedClipboardMimeType(mimeType: String): Boolean {
    return SUPPORTED_CLIPBOARD_MIME_TYPES.contains(mimeType)
}

internal fun extractSupportedMimeFlags(mimeTypes: List<String>): Pair<Boolean, Boolean> {
    return Pair(
        mimeTypes.contains("text/plain"),
        mimeTypes.contains("text/html"),
    )
}

internal fun isClipboardSnapshotEqual(left: ClipboardSnapshot, right: ClipboardSnapshot): Boolean {
    if (left.mimeTypes != right.mimeTypes) {
        return false
    }
    if (left.items.size != right.items.size) {
        return false
    }
    val (hasPlain, hasHtml) = extractSupportedMimeFlags(left.mimeTypes)
    if (!hasPlain && !hasHtml) {
        return true
    }
    for (i in left.items.indices) {
        val leftItem = left.items[i]
        val rightItem = right.items[i]
        if (leftItem.text != rightItem.text || leftItem.htmlText != rightItem.htmlText) {
            return false
        }
    }
    return true
}

internal fun isWithinClipboardParcelLimit(text: String, maxBytes: Int = MAX_CLIPBOARD_PARCEL_BYTES): Boolean {
    return text.length.toLong() * 2L <= maxBytes.toLong()
}

internal fun isClipboardPayloadWithinLimit(
    text: CharSequence?,
    html: String?,
    maxBytes: Int = MAX_CLIPBOARD_PARCEL_BYTES,
): Boolean {
    var totalBytes = 0L
    if (text != null) {
        if (text.length.toLong() > maxBytes.toLong()) return false
        totalBytes += text.toString().toByteArray(Charsets.UTF_8).size.toLong()
        if (totalBytes > maxBytes.toLong()) return false
    }
    if (html != null) {
        if (html.length.toLong() > maxBytes.toLong()) return false
        totalBytes += html.toByteArray(Charsets.UTF_8).size.toLong()
        if (totalBytes > maxBytes.toLong()) return false
    }
    return true
}

internal fun isEncodedClipboardWithinLimit(
    encodedByteCount: Int,
    maxBytes: Int = MAX_CLIPBOARD_PARCEL_BYTES,
): Boolean {
    return encodedByteCount in 1..maxBytes
}

private fun updateDigestString(md: MessageDigest, value: String?) {
    if (value == null) {
        md.update(0.toByte())
        return
    }
    md.update(1.toByte())
    val bytes = value.toByteArray(Charsets.UTF_8)
    md.update((bytes.size ushr 24).toByte())
    md.update((bytes.size ushr 16).toByte())
    md.update((bytes.size ushr 8).toByte())
    md.update(bytes.size.toByte())
    md.update(bytes)
}

internal fun computeClipboardDigest(snapshot: ClipboardSnapshot): ClipboardDigest {
    val (hasPlain, hasHtml) = extractSupportedMimeFlags(snapshot.mimeTypes)
    val md = MessageDigest.getInstance("SHA-256")
    if (hasPlain || hasHtml) {
        for (item in snapshot.items) {
            updateDigestString(md, item.text)
            updateDigestString(md, item.htmlText)
        }
    }
    val digestBytes = md.digest()
    val hex = StringBuilder(digestBytes.size * 2)
    for (b in digestBytes) {
        val v = b.toInt() and 0xff
        hex.append("0123456789abcdef"[v ushr 4])
        hex.append("0123456789abcdef"[v and 0x0f])
    }
    return ClipboardDigest(
        mimeTypes = snapshot.mimeTypes,
        itemCount = snapshot.items.size,
        contentSha256Hex = hex.toString(),
    )
}

class RdClipboardManager(private val clipboardManager: ClipboardManager) {
    companion object {
        private const val MAX_CLIPBOARD_PARCEL_BYTES = com.carriez.flutter_hbb.MAX_CLIPBOARD_PARCEL_BYTES
    }

    private val logTag = "RdClipboardManager"

    // 1. Avoid listening to the same clipboard data updated by `rustUpdateClipboard`.
    // 2. Avoid sending the clipboard data before enabling client clipboard.
    //    1) Disable clipboard
    //    2) Copy text "a"
    //    3) Enable clipboard
    //    4) Switch to another app
    //    5) Switch back to the app
    //    6) "a" should not be sent to the client, because it's copied before enabling clipboard
    //
    // It's okay to that `rustEnableClientClipboard(false)` is called after `rustUpdateClipboard`,
    // though the `lastUpdatedClipData` will be set to null once.
    private val stateLock = Any()
    private var lastUpdatedClipDigest: ClipboardDigest? = null
    private var stateGeneration: Long = 0L
    @Volatile
    private var isClientEnabled = true
    @Volatile
    private var _isCaptureStarted = false

    val isCaptureStarted: Boolean
        get() = _isCaptureStarted

    fun checkPrimaryClip(isClient: Boolean, force: Boolean = false): Boolean {
        val clipData = try {
            clipboardManager.primaryClip
        } catch (e: Exception) {
            Log.w(logTag, "Failed to read primaryClip", e)
            return false
        }
        if (clipData == null || clipData.itemCount <= 0) {
            return false
        }
        // Only handle the first item in the clipboard for now.
        val clip = clipData.getItemAt(0)
        val mimeTypeCount = clipData.description.mimeTypeCount
        val mimeTypes = ArrayList<String>(mimeTypeCount)
        for (i in 0 until mimeTypeCount) {
            mimeTypes.add(clipData.description.getMimeType(i))
        }
        val (hasPlain, hasHtml) = extractSupportedMimeFlags(mimeTypes)
        var text: CharSequence? = null
        var html: String? = null
        if (hasPlain) {
            text = clip?.text
        }
        if (hasHtml) {
            text = clip?.text
            html = clip?.htmlText
        }
        if (!isClipboardPayloadWithinLimit(text, html)) {
            Log.w(logTag, "Outgoing clipboard payload exceeds $MAX_CLIPBOARD_PARCEL_BYTES bytes, skip")
            return false
        }
        val digest = computeClipboardDigest(toSnapshot(clipData))
        // Ignore the digest equality check if it's a host operation
        // or an explicit force sync triggered by the user.
        val generation = synchronized(stateLock) {
            if (isClient && !isClientEnabled) {
                return false
            }
            if (isClient && !force && lastUpdatedClipDigest == digest) {
                Log.d(logTag, "Clipboard data is the same as last update, ignore")
                return false
            }
            stateGeneration
        }
        if (!pushToNativeClipboard(text, html, isClient)) {
            return false
        }
        synchronized(stateLock) {
            if (stateGeneration == generation) {
                lastUpdatedClipDigest = digest
            }
        }
        return true
    }

    private fun pushToNativeClipboard(text: CharSequence?, html: String?, isClient: Boolean): Boolean {
        if (!isClipboardPayloadWithinLimit(text, html)) {
            Log.w(logTag, "Outgoing clipboard payload exceeds $MAX_CLIPBOARD_PARCEL_BYTES bytes, skip")
            return false
        }
        var count = 0
        val clips = MultiClipboards.newBuilder()
        if (text != null) {
            val content = com.google.protobuf.ByteString.copyFromUtf8(text.toString())
            clips.addClipboards(
                Clipboard.newBuilder()
                    .setFormat(ClipboardFormat.Text)
                    .setContent(content)
                    .build()
            )
            count++
        }
        if (html != null) {
            val content = com.google.protobuf.ByteString.copyFromUtf8(html)
            clips.addClipboards(
                Clipboard.newBuilder()
                    .setFormat(ClipboardFormat.Html)
                    .setContent(content)
                    .build()
            )
            count++
        }
        if (count == 0) {
            return false
        }
        val clipsBytes = clips.build().toByteArray()
        if (!isEncodedClipboardWithinLimit(clipsBytes.size)) {
            Log.w(logTag, "Encoded outgoing clipboard payload (${clipsBytes.size} bytes) exceeds limit, skip")
            return false
        }
        val isClientFlag = if (isClient) 1 else 0
        val clipsBuf = ByteBuffer.allocateDirect(clipsBytes.size + 1).apply {
            put(isClientFlag.toByte())
            put(clipsBytes)
        }
        clipsBuf.flip()
        Log.d(logTag, "${if (isClient) "client" else "host"}, send clipboard data to the remote")
        FFI.onClipboardUpdate(clipsBuf)
        return true
    }

    private fun toSnapshot(clipData: ClipData): ClipboardSnapshot {
        val mimeTypeCount = clipData.description.mimeTypeCount
        val mimeTypes = ArrayList<String>(mimeTypeCount)
        for (i in 0 until mimeTypeCount) {
            mimeTypes.add(clipData.description.getMimeType(i))
        }
        val items = ArrayList<ClipboardItemSnapshot>(clipData.itemCount)
        for (i in 0 until clipData.itemCount) {
            val item = clipData.getItemAt(i)
            items.add(ClipboardItemSnapshot(item?.text?.toString(), item?.htmlText))
        }
        return ClipboardSnapshot(mimeTypes, items)
    }

    fun setCaptureStarted(started: Boolean) {
        _isCaptureStarted = started
    }

    @Keep
    fun rustEnableClientClipboard(enable: Boolean) {
        Log.d(logTag, "rustEnableClientClipboard: enable: $enable")
        synchronized(stateLock) {
            isClientEnabled = enable
            lastUpdatedClipDigest = null
            stateGeneration++
        }
    }

    fun syncClipboard(isClient: Boolean, force: Boolean = false): Boolean {
        Log.d(logTag, "syncClipboard: isClient: $isClient, force: $force, isClientEnabled: $isClientEnabled")
        if (isClient && !isClientEnabled) {
            return false
        }
        return checkPrimaryClip(isClient, force)
    }

    fun syncTextDirectly(text: String, force: Boolean = true): Boolean {
        if (text.isEmpty() || !isClipboardPayloadWithinLimit(text, null)) {
            if (text.isNotEmpty()) {
                Log.w(logTag, "Direct clipboard text exceeds $MAX_CLIPBOARD_PARCEL_BYTES bytes, skip")
            }
            return false
        }
        val digest = computeClipboardDigest(
            ClipboardSnapshot(
                mimeTypes = listOf(ClipDescription.MIMETYPE_TEXT_PLAIN),
                items = listOf(ClipboardItemSnapshot(text = text, htmlText = null)),
            )
        )
        val generation = synchronized(stateLock) {
            if (!isClientEnabled) {
                return false
            }
            if (!force && lastUpdatedClipDigest == digest) {
                return false
            }
            stateGeneration
        }
        if (!pushToNativeClipboard(text, null, isClient = true)) {
            return false
        }
        if (isWithinClipboardParcelLimit(text)) {
            val previousDigest = synchronized(stateLock) {
                if (stateGeneration != generation) {
                    return true
                }
                lastUpdatedClipDigest.also { lastUpdatedClipDigest = digest }
            }
            try {
                val clipData = ClipData.newPlainText("XX Link", text)
                clipboardManager.setPrimaryClip(clipData)
            } catch (e: Exception) {
                synchronized(stateLock) {
                    if (stateGeneration == generation && lastUpdatedClipDigest == digest) {
                        lastUpdatedClipDigest = previousDigest
                    }
                }
                Log.w(logTag, "Best-effort setPrimaryClip failed", e)
            }
        }
        return true
    }

    @Keep
    fun rustUpdateClipboard(clips: ByteArray) {
        val parsedClips = try {
            MultiClipboards.parseFrom(clips)
        } catch (e: Exception) {
            Log.e(logTag, "Failed to parse MultiClipboards", e)
            return
        }
        val mimeTypes = mutableListOf<String>()
        var text: String? = null
        var html: String? = null
        for (clip in parsedClips.clipboardsList) {
            when (clip.format) {
                    ClipboardFormat.Text -> {
                        mimeTypes.add(ClipDescription.MIMETYPE_TEXT_PLAIN)
                    text = String(clip.content.toByteArray(), Charsets.UTF_8)
                }
                ClipboardFormat.Html -> {
                    mimeTypes.add(ClipDescription.MIMETYPE_TEXT_HTML)
                    html = String(clip.content.toByteArray(), Charsets.UTF_8)
                }
                ClipboardFormat.ImageRgba -> {
                }
                ClipboardFormat.ImagePng -> {
                }
                else -> {
                    Log.e(logTag, "Unsupported clipboard format: ${clip.format}")
                }
            }
        }

        val clipDescription = ClipDescription("clipboard", mimeTypes.toTypedArray())
        var item: ClipData.Item? = null
        if (text == null) {
            Log.e(logTag, "No text content in clipboard")
            return
        } else {
            if (html == null) {
                item = ClipData.Item(text)
            } else {
                item = ClipData.Item(text, html)
            }
        }
        if (item == null) {
            Log.e(logTag, "No item in clipboard")
            return
        }
        val clipData = ClipData(clipDescription, item)
        val parcel = Parcel.obtain()
        val isTooLarge = try {
            clipData.writeToParcel(parcel, 0)
            parcel.dataSize() > MAX_CLIPBOARD_PARCEL_BYTES
        } finally {
            parcel.recycle()
        }
        if (isTooLarge) {
            Log.w(logTag, "Remote clipboard text is too large for Android clipboard")
            return
        }

        val digest = computeClipboardDigest(toSnapshot(clipData))
        val (generation, previousDigest) = synchronized(stateLock) {
            val prev = lastUpdatedClipDigest
            lastUpdatedClipDigest = digest
            Pair(++stateGeneration, prev)
        }
        try {
            clipboardManager.setPrimaryClip(clipData)
        } catch (e: Exception) {
            synchronized(stateLock) {
                if (stateGeneration == generation && lastUpdatedClipDigest == digest) {
                    lastUpdatedClipDigest = previousDigest
                }
            }
            Log.e(logTag, "Failed to set primary clip", e)
        }
    }
}
