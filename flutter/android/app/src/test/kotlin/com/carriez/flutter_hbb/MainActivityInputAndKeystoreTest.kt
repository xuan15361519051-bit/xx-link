package com.carriez.flutter_hbb

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.GeneralSecurityException
import java.security.InvalidKeyException
import java.security.KeyStoreException
import java.security.ProviderException
import java.security.UnrecoverableKeyException
import javax.crypto.AEADBadTagException

class MainActivityInputAndKeystoreTest {

    @Test
    fun encryptWithKeystoreRetryReturnsOnFirstSuccessWithoutDeletingKey() {
        var getCalls = 0
        var deleteCalls = 0
        var encryptCalls = 0

        val encoded = encryptWithKeystoreRetry(
            getOrCreateKey = {
                getCalls++
                "key-v1"
            },
            deleteKey = {
                deleteCalls++
            },
            encryptWithKey = { key ->
                encryptCalls++
                "keystore:v1:$key"
            },
        )

        assertEquals("keystore:v1:key-v1", encoded)
        assertEquals(1, getCalls)
        assertEquals(0, deleteCalls)
        assertEquals(1, encryptCalls)
    }

    @Test
    fun encryptWithKeystoreRetryDeletesRecreatesAndRetriesOnInvalidatedKey() {
        val exceptions = listOf(
            InvalidKeyException("key permanently invalidated"),
            KeyStoreException("keystore error"),
            UnrecoverableKeyException("unrecoverable key"),
            GeneralSecurityException("general failure"),
        )

        for (failure in exceptions) {
            var getCalls = 0
            var deleteCalls = 0
            var encryptCalls = 0
            var currentKey = "stale-key"

            val encoded = encryptWithKeystoreRetry(
                getOrCreateKey = {
                    getCalls++
                    currentKey
                },
                deleteKey = {
                    deleteCalls++
                    currentKey = "fresh-key"
                },
                encryptWithKey = { key ->
                    encryptCalls++
                    if (key == "stale-key") {
                        throw failure
                    }
                    "keystore:v1:$key"
                },
            )

            assertEquals("keystore:v1:fresh-key", encoded)
            assertEquals(2, getCalls)
            assertEquals(1, deleteCalls)
            assertEquals(2, encryptCalls)
        }
    }

    @Test
    fun encryptWithKeystoreRetryReturnsNullOnDoubleFailure() {
        var deleteCalls = 0
        var encryptCalls = 0

        val encoded = encryptWithKeystoreRetry(
            getOrCreateKey = { "key" },
            deleteKey = { deleteCalls++ },
            encryptWithKey = {
                encryptCalls++
                if (encryptCalls == 1) {
                    throw InvalidKeyException("invalidated")
                }
                throw KeyStoreException("still broken")
            },
        )

        assertNull(encoded)
        assertEquals(1, deleteCalls)
        assertEquals(2, encryptCalls)
    }

    @Test
    fun encryptWithKeystoreRetryReturnsNullWhenKeyUnavailable() {
        var deleteCalls = 0

        val encoded = encryptWithKeystoreRetry<String>(
            getOrCreateKey = { null },
            deleteKey = { deleteCalls++ },
            encryptWithKey = { "keystore:v1:$it" },
        )

        assertNull(encoded)
        assertEquals(0, deleteCalls)
    }

    @Test
    fun shouldSuppressMouseBackKeyRespectsSessionStateAndMouseSource() {
        assertTrue(
            shouldSuppressMouseBackKey(
                remoteSessionActive = true,
                keyCode = KeyEvent.KEYCODE_BACK,
                isMouseSource = true,
                nowMs = 5000L,
                lastMouseSecondaryOrBackMs = 0L,
            )
        )

        assertFalse(
            shouldSuppressMouseBackKey(
                remoteSessionActive = false,
                keyCode = KeyEvent.KEYCODE_BACK,
                isMouseSource = true,
                nowMs = 5000L,
                lastMouseSecondaryOrBackMs = 4950L,
            )
        )
    }

    @Test
    fun shouldSuppressMouseBackKeyChecks200MsWindowAndIgnoresNonBackKeys() {
        assertTrue(
            shouldSuppressMouseBackKey(
                remoteSessionActive = true,
                keyCode = KeyEvent.KEYCODE_BACK,
                isMouseSource = false,
                nowMs = 1000L,
                lastMouseSecondaryOrBackMs = 1000L,
            )
        )
        assertTrue(
            shouldSuppressMouseBackKey(
                remoteSessionActive = true,
                keyCode = KeyEvent.KEYCODE_BACK,
                isMouseSource = false,
                nowMs = 1200L,
                lastMouseSecondaryOrBackMs = 1000L,
            )
        )
        assertFalse(
            shouldSuppressMouseBackKey(
                remoteSessionActive = true,
                keyCode = KeyEvent.KEYCODE_BACK,
                isMouseSource = false,
                nowMs = 1201L,
                lastMouseSecondaryOrBackMs = 1000L,
            )
        )
        assertFalse(
            shouldSuppressMouseBackKey(
                remoteSessionActive = true,
                keyCode = KeyEvent.KEYCODE_BACK,
                isMouseSource = false,
                nowMs = 100L,
                lastMouseSecondaryOrBackMs = 0L,
            )
        )
        assertFalse(
            shouldSuppressMouseBackKey(
                remoteSessionActive = true,
                keyCode = KeyEvent.KEYCODE_ENTER,
                isMouseSource = true,
                nowMs = 1000L,
                lastMouseSecondaryOrBackMs = 990L,
            )
        )
    }

    @Test
    fun encryptWithKeystoreRetryRetriesOnceOnProviderException() {
        var getCalls = 0
        var deleteCalls = 0
        var encryptCalls = 0
        var currentKey = "stale-key"

        val encoded = encryptWithKeystoreRetry(
            getOrCreateKey = {
                getCalls++
                currentKey
            },
            deleteKey = {
                deleteCalls++
                currentKey = "fresh-key"
            },
            encryptWithKey = { key ->
                encryptCalls++
                if (key == "stale-key") {
                    throw ProviderException("transient keymaster failure")
                }
                "keystore:v1:$key"
            },
        )

        assertEquals("keystore:v1:fresh-key", encoded)
        assertEquals(2, getCalls)
        assertEquals(1, deleteCalls)
        assertEquals(2, encryptCalls)
    }

    @Test
    fun classifyKeystoreDecryptErrorSeparatesCorruptionFromTransientFailures() {
        assertTrue(classifyKeystoreDecryptError(AEADBadTagException("bad tag")) is KeystoreDecryptResult.CorruptOrMissing)
        assertTrue(classifyKeystoreDecryptError(InvalidKeyException("invalid key")) is KeystoreDecryptResult.CorruptOrMissing)
        assertTrue(classifyKeystoreDecryptError(IllegalArgumentException("bad base64")) is KeystoreDecryptResult.CorruptOrMissing)

        val transientErrors = listOf(
            ProviderException("keystore busy"),
            InterruptedException("interrupted"),
            KeyStoreException("store locked"),
            IllegalStateException("unexpected runtime failure"),
        )
        for (error in transientErrors) {
            assertTrue(
                "Expected transient for ${error.javaClass.simpleName}",
                classifyKeystoreDecryptError(error) is KeystoreDecryptResult.TransientError,
            )
        }
    }

    @Test
    fun shouldNotifyTailscaleIpChangeFiresOnFirstValidIpAndChangesOnly() {
        assertTrue(shouldNotifyTailscaleIpChange(null, "100.64.1.2"))
        assertFalse(shouldNotifyTailscaleIpChange("100.64.1.2", "100.64.1.2"))
        assertTrue(shouldNotifyTailscaleIpChange("100.64.1.2", "100.64.1.3"))
        assertFalse(shouldNotifyTailscaleIpChange("100.64.1.3", null))
        assertFalse(shouldNotifyTailscaleIpChange(null, ""))
    }
}
