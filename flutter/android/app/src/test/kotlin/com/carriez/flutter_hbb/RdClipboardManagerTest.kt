package com.carriez.flutter_hbb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class RdClipboardManagerTest {

    @Test
    fun multiItemClipWithFewerMimeTypesDoesNotThrowAndChecksEquality() {
        val left = ClipboardSnapshot(
            mimeTypes = listOf("text/plain"),
            items = listOf(
                ClipboardItemSnapshot(text = "first", htmlText = null),
                ClipboardItemSnapshot(text = "second", htmlText = null),
                ClipboardItemSnapshot(text = "third", htmlText = null),
            ),
        )
        val same = ClipboardSnapshot(
            mimeTypes = listOf("text/plain"),
            items = listOf(
                ClipboardItemSnapshot(text = "first", htmlText = null),
                ClipboardItemSnapshot(text = "second", htmlText = null),
                ClipboardItemSnapshot(text = "third", htmlText = null),
            ),
        )
        val differentThirdItem = ClipboardSnapshot(
            mimeTypes = listOf("text/plain"),
            items = listOf(
                ClipboardItemSnapshot(text = "first", htmlText = null),
                ClipboardItemSnapshot(text = "second", htmlText = null),
                ClipboardItemSnapshot(text = "changed", htmlText = null),
            ),
        )

        assertTrue(isClipboardSnapshotEqual(left, same))
        assertFalse(isClipboardSnapshotEqual(left, differentThirdItem))
    }

    @Test
    fun snapshotEqualityDetectsMismatchedMimeTypesOrItemCounts() {
        val plain = ClipboardSnapshot(
            mimeTypes = listOf("text/plain"),
            items = listOf(ClipboardItemSnapshot(text = "hello", htmlText = null)),
        )
        val html = ClipboardSnapshot(
            mimeTypes = listOf("text/plain", "text/html"),
            items = listOf(ClipboardItemSnapshot(text = "hello", htmlText = null)),
        )
        val twoItems = ClipboardSnapshot(
            mimeTypes = listOf("text/plain"),
            items = listOf(
                ClipboardItemSnapshot(text = "hello", htmlText = null),
                ClipboardItemSnapshot(text = "world", htmlText = null),
            ),
        )

        assertFalse(isClipboardSnapshotEqual(plain, html))
        assertFalse(isClipboardSnapshotEqual(plain, twoItems))
    }

    @Test
    fun mimeFilterRespectsActualClipMimeTypes() {
        assertEquals(Pair(false, false), extractSupportedMimeFlags(listOf("image/png")))
        assertEquals(Pair(false, false), extractSupportedMimeFlags(emptyList()))
        assertEquals(Pair(true, false), extractSupportedMimeFlags(listOf("text/plain")))
        assertEquals(Pair(false, true), extractSupportedMimeFlags(listOf("text/html")))
        assertEquals(
            Pair(true, true),
            extractSupportedMimeFlags(listOf("text/plain", "text/html")),
        )
        assertTrue(isSupportedClipboardMimeType("text/plain"))
        assertTrue(isSupportedClipboardMimeType("text/html"))
        assertFalse(isSupportedClipboardMimeType("image/png"))
    }

    @Test
    fun parcelByteLimitChecksUtf16SizeAt800KbBoundary() {
        val maxUtf16Chars = MAX_CLIPBOARD_PARCEL_BYTES / 2
        val exactAsciiLimit = "a".repeat(maxUtf16Chars)
        val overAsciiLimit = "a".repeat(maxUtf16Chars + 1)
        val exactCjkLimit = "中".repeat(maxUtf16Chars)
        val overCjkLimit = "中".repeat(maxUtf16Chars + 1)

        assertTrue(isWithinClipboardParcelLimit(exactAsciiLimit))
        assertFalse(isWithinClipboardParcelLimit(overAsciiLimit))
        assertTrue(isWithinClipboardParcelLimit(exactCjkLimit))
        assertFalse(isWithinClipboardParcelLimit(overCjkLimit))
    }

    @Test
    fun outgoingPayloadAndEncodedLimitsEnforce800KbCap() {
        assertTrue(isClipboardPayloadWithinLimit("a".repeat(MAX_CLIPBOARD_PARCEL_BYTES), null))
        assertFalse(isClipboardPayloadWithinLimit("a".repeat(MAX_CLIPBOARD_PARCEL_BYTES + 1), null))

        val halfPlusOne = "a".repeat(MAX_CLIPBOARD_PARCEL_BYTES / 2 + 1)
        assertFalse(isClipboardPayloadWithinLimit(halfPlusOne, halfPlusOne))

        val cjk300k = "中".repeat(300 * 1024) // 900 KB UTF-8 > 800 KB limit
        assertFalse(isClipboardPayloadWithinLimit(cjk300k, null))

        assertTrue(isEncodedClipboardWithinLimit(MAX_CLIPBOARD_PARCEL_BYTES))
        assertFalse(isEncodedClipboardWithinLimit(MAX_CLIPBOARD_PARCEL_BYTES + 1))
        assertFalse(isEncodedClipboardWithinLimit(0))
    }

    @Test
    fun computeClipboardDigestDeduplicatesMatchingSnapshotsAndSeparatesNullFromEmpty() {
        val base = ClipboardSnapshot(
            mimeTypes = listOf("text/plain", "text/html"),
            items = listOf(ClipboardItemSnapshot(text = "hello", htmlText = "")),
        )
        val same = ClipboardSnapshot(
            mimeTypes = listOf("text/plain", "text/html"),
            items = listOf(ClipboardItemSnapshot(text = "hello", htmlText = "")),
        )
        val nullHtml = ClipboardSnapshot(
            mimeTypes = listOf("text/plain", "text/html"),
            items = listOf(ClipboardItemSnapshot(text = "hello", htmlText = null)),
        )
        val extraItem = ClipboardSnapshot(
            mimeTypes = listOf("text/plain", "text/html"),
            items = listOf(
                ClipboardItemSnapshot(text = "hello", htmlText = ""),
                ClipboardItemSnapshot(text = "world", htmlText = null),
            ),
        )
        val plainOnly = ClipboardSnapshot(
            mimeTypes = listOf("text/plain"),
            items = listOf(ClipboardItemSnapshot(text = "hello", htmlText = "")),
        )

        assertEquals(computeClipboardDigest(base), computeClipboardDigest(same))
        assertNotEquals(computeClipboardDigest(base), computeClipboardDigest(nullHtml))
        assertNotEquals(computeClipboardDigest(base), computeClipboardDigest(extraItem))
        assertNotEquals(computeClipboardDigest(base), computeClipboardDigest(plainOnly))
    }
}
