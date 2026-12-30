package com.carriez.flutter_hbb

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class UpdateApkValidationTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun communityOnlyOpensAnUpdateForItsOwnPackage() {
        val community = "com.desklink.app.community"
        assertTrue(acceptsUpdatePackage(community) { community })
        assertFalse(acceptsUpdatePackage(community) { "com.desklink.app" })
        assertFalse(acceptsUpdatePackage(community) { "$community.debug" })
        assertFalse(acceptsUpdatePackage(community) { null })
        assertTrue(acceptsUpdatePackage("com.desklink.app") { error("unexpected archive lookup") })
    }

    @Test
    fun allowsExistingApkInsideUpdatesDirectory() {
        val cacheDir = tempFolder.newFolder("cache")
        val updatesDir = File(cacheDir, "updates").apply { mkdirs() }
        val apkFile = File(updatesDir, "DeskLink-1.5.4-72-arm64-v8a.apk").apply {
            writeText("apk-bytes")
        }
        val uppercaseApk = File(updatesDir, "DeskLink-1.5.4-72-arm64-v8a.APK").apply {
            writeText("apk-bytes")
        }

        assertTrue(isAllowedUpdateApkFile(apkFile, updatesDir))
        assertTrue(isAllowedUpdateApkFile(uppercaseApk, updatesDir))
    }

    @Test
    fun rejectsParentDirectoryTraversal() {
        val cacheDir = tempFolder.newFolder("cache")
        val updatesDir = File(cacheDir, "updates").apply { mkdirs() }
        val escapedApk = File(cacheDir, "escaped.apk").apply {
            writeText("not-in-updates")
        }
        val traversalPath = File(updatesDir, "../escaped.apk")

        assertTrue(escapedApk.exists())
        assertFalse(isAllowedUpdateApkFile(traversalPath, updatesDir))
        assertFalse(isAllowedUpdateApkFile(escapedApk, updatesDir))
    }

    @Test
    fun rejectsSiblingPrefixAttackDirectory() {
        val cacheDir = tempFolder.newFolder("cache")
        val updatesDir = File(cacheDir, "updates").apply { mkdirs() }
        val siblingDir = File(cacheDir, "updates2").apply { mkdirs() }
        val siblingApk = File(siblingDir, "evil.apk").apply {
            writeText("prefix-attack")
        }

        assertFalse(isAllowedUpdateApkFile(siblingApk, updatesDir))
    }

    @Test
    fun rejectsNonApkExtensions() {
        val cacheDir = tempFolder.newFolder("cache")
        val updatesDir = File(cacheDir, "updates").apply { mkdirs() }
        val exeFile = File(updatesDir, "installer.exe").apply { writeText("exe") }
        val txtFile = File(updatesDir, "notes.txt").apply { writeText("txt") }
        val partFile = File(updatesDir, "update.apk.part").apply { writeText("part") }

        assertFalse(isAllowedUpdateApkFile(exeFile, updatesDir))
        assertFalse(isAllowedUpdateApkFile(txtFile, updatesDir))
        assertFalse(isAllowedUpdateApkFile(partFile, updatesDir))
    }

    @Test
    fun rejectsNonexistentFileAndDirectoryNamedApk() {
        val cacheDir = tempFolder.newFolder("cache")
        val updatesDir = File(cacheDir, "updates").apply { mkdirs() }
        val missingApk = File(updatesDir, "missing.apk")
        val dirNamedApk = File(updatesDir, "folder.apk").apply { mkdirs() }

        assertFalse(isAllowedUpdateApkFile(missingApk, updatesDir))
        assertFalse(isAllowedUpdateApkFile(dirNamedApk, updatesDir))
        assertFalse(isAllowedUpdateApkFile(updatesDir, updatesDir))
    }
}
