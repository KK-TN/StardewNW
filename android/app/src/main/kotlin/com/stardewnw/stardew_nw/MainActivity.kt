package com.stardewnw.stardew_nw

import android.app.Activity
import android.content.ComponentName
import android.content.ContentValues
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.IBinder
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.Settings
import android.webkit.CookieManager
import androidx.core.content.FileProvider
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import net.sf.sevenzipjbinding.ArchiveFormat
import net.sf.sevenzipjbinding.ExtractAskMode
import net.sf.sevenzipjbinding.ExtractOperationResult
import net.sf.sevenzipjbinding.IArchiveExtractCallback
import net.sf.sevenzipjbinding.IInArchive
import net.sf.sevenzipjbinding.ISequentialOutStream
import net.sf.sevenzipjbinding.PropID
import net.sf.sevenzipjbinding.SevenZip
import net.sf.sevenzipjbinding.SevenZipException
import net.sf.sevenzipjbinding.impl.RandomAccessFileInStream
import org.json.JSONObject
import rikka.shizuku.Shizuku
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.zip.ZipInputStream

class MainActivity : FlutterActivity() {
    private val storageChannel = "com.stardewnw/storage"
    private val safRequestCode = 9527
    private val shizukuPermReqCode = 9528

    private var pendingSafResult: MethodChannel.Result? = null
    private var pendingShizukuPermResult: MethodChannel.Result? = null
    private val ioExecutor = Executors.newSingleThreadExecutor()

    @Volatile
    private var smapiService: ISmapiFileService? = null
    private var bindLatch: CountDownLatch? = null

    private val shizukuPermListener =
        Shizuku.OnRequestPermissionResultListener { requestCode, grantResult ->
            if (requestCode == shizukuPermReqCode) {
                val cb = pendingShizukuPermResult
                pendingShizukuPermResult = null
                val granted = grantResult == PackageManager.PERMISSION_GRANTED
                runOnUiThread { cb?.success(granted) }
            }
        }

    private val userServiceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            if (service != null && service.isBinderAlive) {
                smapiService = ISmapiFileService.Stub.asInterface(service)
            }
            bindLatch?.countDown()
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            smapiService = null
        }
    }

    private fun buildUserServiceArgs(): Shizuku.UserServiceArgs {
        return Shizuku.UserServiceArgs(
            ComponentName(packageName, "com.stardewnw.stardew_nw.SmapiFileService")
        )
            .daemon(false)
            .processNameSuffix("smapi_file_service")
            .debuggable(false)
            .version(18)
    }

    private fun ensureShizukuService(): ISmapiFileService {
        smapiService?.let {
            if (it.asBinder().isBinderAlive) return it
        }
        if (!Shizuku.pingBinder()) {
            throw IllegalStateException("Shizuku 服务未运行，请先打开 Shizuku 点击启动")
        }
        if (Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED) {
            throw IllegalStateException("尚未获得 Shizuku 授权，请先点击授权按钮")
        }
        val latch = CountDownLatch(1)
        var bindErr: String? = null
        bindLatch = latch
        runOnUiThread {
            try {
                Shizuku.bindUserService(buildUserServiceArgs(), userServiceConnection)
            } catch (e: Throwable) {
                bindErr = e.message ?: e.toString()
                latch.countDown()
            }
        }
        latch.await(10, TimeUnit.SECONDS)
        if (bindErr != null) {
            throw IllegalStateException("Shizuku 绑定异常：$bindErr")
        }
        return smapiService ?: throw IllegalStateException("Shizuku 后台文件服务连接超时，请检查 Shizuku 是否处于运行状态")
    }

    private fun isPackageInstalled(pkg: String): Boolean {
        return try {
            packageManager.getPackageInfo(pkg, 0)
            true
        } catch (_: Exception) {
            false
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        try {
            Shizuku.addRequestPermissionResultListener(shizukuPermListener)
        } catch (_: Exception) {
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, storageChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // ==================== Shizuku 通道 ====================
                    "getShizukuStatus" -> {
                        val status = try {
                            if (!isPackageInstalled("moe.shizuku.privileged.api")) {
                                "not_installed"
                            } else if (!Shizuku.pingBinder()) {
                                "not_running"
                            } else if (Shizuku.isPreV11()) {
                                "not_running"
                            } else if (Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED) {
                                "permission_needed"
                            } else {
                                "ready"
                            }
                        } catch (_: Exception) {
                            "not_running"
                        }
                        result.success(status)
                    }

                    "requestShizukuPermission" -> {
                        try {
                            if (!Shizuku.pingBinder()) {
                                result.success(false)
                            } else if (Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) {
                                result.success(true)
                            } else {
                                pendingShizukuPermResult = result
                                Shizuku.requestPermission(shizukuPermReqCode)
                            }
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }

                    "openShizukuApp" -> {
                        val intent = packageManager.getLaunchIntentForPackage("moe.shizuku.privileged.api")
                        if (intent != null) {
                            startActivity(intent)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    }

                    "shizukuListMods" -> {
                        val modsDir = call.argument<String>("modsDir")
                            ?: "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods"
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val json = svc.listModsJson(modsDir)
                                runOnUiThread { result.success(json) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_LIST_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuToggleMod" -> {
                        val modsDir = call.argument<String>("modsDir") ?: ""
                        val folderName = call.argument<String>("folderName") ?: ""
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val ok = svc.toggleMod(modsDir, folderName)
                                runOnUiThread { result.success(ok) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_TOGGLE_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuDeleteMod" -> {
                        val modsDir = call.argument<String>("modsDir") ?: ""
                        val folderName = call.argument<String>("folderName") ?: ""
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val ok = svc.deleteMod(modsDir, folderName)
                                runOnUiThread { result.success(ok) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_DEL_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuClearMods" -> {
                        val modsDir = call.argument<String>("modsDir") ?: ""
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val count = svc.clearAllMods(modsDir)
                                runOnUiThread { result.success(count) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_CLEAR_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuExtractZip" -> {
                        val modsDir = call.argument<String>("modsDir")
                            ?: "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods"
                        val zipPath = call.argument<String>("zipPath") ?: ""
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val count = svc.extractZipToMods(modsDir, zipPath)
                                runOnUiThread { result.success(count) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_EXTRACT_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuFindPatchMatches" -> {
                        val modsDir = call.argument<String>("modsDir")
                            ?: "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods"
                        val fileNamesJson = call.argument<String>("fileNamesJson") ?: "[]"
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val json = svc.findPatchMatchesJson(modsDir, fileNamesJson)
                                runOnUiThread { result.success(json) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_PATCH_FIND_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuApplyPatchZip" -> {
                        val modsDir = call.argument<String>("modsDir")
                            ?: "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods"
                        val zipPath = call.argument<String>("zipPath") ?: ""
                        val targetModFolder = call.argument<String>("targetModFolder") ?: ""
                        val mappingsJson = call.argument<String>("mappingsJson") ?: "[]"
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val count = svc.applyPatchZipToMod(
                                    modsDir,
                                    zipPath,
                                    targetModFolder,
                                    mappingsJson
                                )
                                runOnUiThread { result.success(count) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_PATCH_APPLY_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuInstallFromStagingDir" -> {
                        val modsDir = call.argument<String>("modsDir")
                            ?: "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods"
                        val stagingDir = call.argument<String>("stagingDir") ?: ""
                        val fallbackFolderName = call.argument<String>("fallbackFolderName") ?: "InstalledMod"
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val count = svc.installFromStagingDir(modsDir, stagingDir, fallbackFolderName)
                                runOnUiThread { result.success(count) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_STAGE_INSTALL_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuApplyPatchFromStagingDir" -> {
                        val modsDir = call.argument<String>("modsDir")
                            ?: "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods"
                        val stagingDir = call.argument<String>("stagingDir") ?: ""
                        val targetModFolder = call.argument<String>("targetModFolder") ?: ""
                        val mappingsJson = call.argument<String>("mappingsJson") ?: "[]"
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val count = svc.applyPatchFromStagingDir(
                                    modsDir,
                                    stagingDir,
                                    targetModFolder,
                                    mappingsJson
                                )
                                runOnUiThread { result.success(count) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_STAGE_PATCH_ERR", e.message, null) }
                            }
                        }
                    }

                    "extractArchiveToDir" -> {
                        val archivePath = call.argument<String>("archivePath") ?: ""
                        val outputDir = call.argument<String>("outputDir") ?: ""
                        ioExecutor.execute {
                            try {
                                val count = extractAnyArchiveWith7Zip(archivePath, outputDir)
                                runOnUiThread { result.success(count) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("EXTRACT_7Z_ERR", e.message ?: e.toString(), null) }
                            }
                        }
                    }

                    "shizukuReadModTextFile" -> {
                        val modsDir = call.argument<String>("modsDir")
                            ?: "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods"
                        val folderName = call.argument<String>("folderName") ?: ""
                        val relPath = call.argument<String>("relPath") ?: ""
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val text = svc.readModTextFile(modsDir, folderName, relPath)
                                runOnUiThread { result.success(text) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_READ_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuWriteModTextFile" -> {
                        val modsDir = call.argument<String>("modsDir")
                            ?: "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods"
                        val folderName = call.argument<String>("folderName") ?: ""
                        val relPath = call.argument<String>("relPath") ?: ""
                        val content = call.argument<String>("content") ?: ""
                        val backupIfAbsent = call.argument<Boolean>("backupIfAbsent") ?: false
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val ok = svc.writeModTextFile(modsDir, folderName, relPath, content, backupIfAbsent)
                                runOnUiThread { result.success(ok) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_WRITE_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuRestoreOrDeleteModFile" -> {
                        val modsDir = call.argument<String>("modsDir")
                            ?: "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods"
                        val folderName = call.argument<String>("folderName") ?: ""
                        val relPath = call.argument<String>("relPath") ?: ""
                        val restoreFromBackup = call.argument<Boolean>("restoreFromBackup") ?: false
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val ok = svc.restoreOrDeleteModFile(modsDir, folderName, relPath, restoreFromBackup)
                                runOnUiThread { result.success(ok) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_RESTORE_ERR", e.message, null) }
                            }
                        }
                    }

                    "shizukuReadSmapiErrorLog" -> {
                        val modsDir = call.argument<String>("modsDir")
                            ?: "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/Mods"
                        ioExecutor.execute {
                            try {
                                val svc = ensureShizukuService()
                                val json = svc.readSmapiErrorLog(modsDir)
                                runOnUiThread { result.success(json) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SHIZUKU_LOG_ERR", e.message, null) }
                            }
                        }
                    }

                    // ==================== 基础存储 & Cookie & SAF 通道 ====================
                    "hasAllFilesAccess" -> {
                        val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            Environment.isExternalStorageManager()
                        } else {
                            true
                        }
                        result.success(granted)
                    }

                    "requestAllFilesAccess" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            try {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                    Uri.parse("package:$packageName")
                                )
                                startActivity(intent)
                                result.success(true)
                            } catch (e: Exception) {
                                try {
                                    startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
                                    result.success(true)
                                } catch (e2: Exception) {
                                    result.success(false)
                                }
                            }
                        } else {
                            result.success(true)
                        }
                    }

                    "getNexusCookies" -> {
                        try {
                            val cm = CookieManager.getInstance()
                            result.success(cm.getCookie("https://www.nexusmods.com") ?: "")
                        } catch (_: Exception) {
                            result.success("")
                        }
                    }

                    "installApk" -> {
                        val apkPath = call.argument<String>("apkPath") ?: ""
                        try {
                            val apkFile = File(apkPath)
                            if (!apkFile.exists()) {
                                result.error("APK_NOT_FOUND", "找不到安装包文件", null)
                            } else {
                                val apkUri = FileProvider.getUriForFile(
                                    this,
                                    "$packageName.fileprovider",
                                    apkFile
                                )
                                val intent = Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(apkUri, "application/vnd.android.package-archive")
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                }
                                startActivity(intent)
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            result.error("INSTALL_APK_ERR", e.message, null)
                        }
                    }

                    "requestSmapiSafAccess" -> {
                        val subPath = call.argument<String>("subPath")
                            ?: "Android/data/abc.smapi.gameloader/files/mods"
                        pendingSafResult = result
                        try {
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                                addFlags(
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                                        Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
                                )
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                    val encoded = Uri.encode("primary:$subPath")
                                    val initialUri = Uri.parse(
                                        "content://com.android.externalstorage.documents/document/$encoded"
                                    )
                                    putExtra(DocumentsContract.EXTRA_INITIAL_URI, initialUri)
                                }
                            }
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, safRequestCode)
                        } catch (e: Exception) {
                            pendingSafResult = null
                            result.error("SAF_LAUNCH_FAILED", e.message, null)
                        }
                    }

                    "listSafMods" -> {
                        val uriStr = call.argument<String>("treeUri") ?: ""
                        ioExecutor.execute {
                            try {
                                val list = readSafMods(uriStr)
                                runOnUiThread { result.success(list) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SAF_LIST_ERR", e.message, null) }
                            }
                        }
                    }

                    "toggleSafMod" -> {
                        val uriStr = call.argument<String>("treeUri") ?: ""
                        val folderName = call.argument<String>("folderName") ?: ""
                        ioExecutor.execute {
                            try {
                                val ok = toggleSafModFolder(uriStr, folderName)
                                runOnUiThread { result.success(ok) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SAF_TOGGLE_ERR", e.message, null) }
                            }
                        }
                    }

                    "deleteSafMod" -> {
                        val uriStr = call.argument<String>("treeUri") ?: ""
                        val folderName = call.argument<String>("folderName") ?: ""
                        ioExecutor.execute {
                            try {
                                val ok = deleteSafModFolder(uriStr, folderName)
                                runOnUiThread { result.success(ok) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SAF_DEL_ERR", e.message, null) }
                            }
                        }
                    }

                    "clearSafMods" -> {
                        val uriStr = call.argument<String>("treeUri") ?: ""
                        ioExecutor.execute {
                            try {
                                val count = clearAllSafMods(uriStr)
                                runOnUiThread { result.success(count) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SAF_CLEAR_ERR", e.message, null) }
                            }
                        }
                    }

                    "extractZipToSafMods" -> {
                        val uriStr = call.argument<String>("treeUri") ?: ""
                        val zipPath = call.argument<String>("zipPath") ?: ""
                        ioExecutor.execute {
                            try {
                                val count = extractZipIntoSaf(uriStr, zipPath)
                                runOnUiThread { result.success(count) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("SAF_EXTRACT_ERR", e.message, null) }
                            }
                        }
                    }

                    "exportFileToDownloads" -> {
                        val sourcePath = call.argument<String>("sourcePath") ?: ""
                        val displayName = call.argument<String>("displayName") ?: ""
                        ioExecutor.execute {
                            try {
                                val savedDesc = exportFileToPublicDownloads(sourcePath, displayName)
                                runOnUiThread { result.success(savedDesc) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("EXPORT_DOWNLOADS_ERR", e.message ?: e.toString(), null) }
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        try {
            Shizuku.removeRequestPermissionResultListener(shizukuPermListener)
            if (smapiService != null) {
                Shizuku.unbindUserService(buildUserServiceArgs(), userServiceConnection, true)
            }
        } catch (_: Exception) {
        }
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == safRequestCode) {
            val cb = pendingSafResult
            pendingSafResult = null
            if (resultCode == Activity.RESULT_OK && data?.data != null) {
                val treeUri = data.data!!
                try {
                    val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    contentResolver.takePersistableUriPermission(treeUri, flags)
                } catch (_: Exception) {
                }
                cb?.success(treeUri.toString())
            } else {
                cb?.success(null)
            }
        }
    }

    private fun readSafMods(treeUriStr: String): List<Map<String, Any>> {
        val root = DocumentFile.fromTreeUri(this, Uri.parse(treeUriStr))
            ?: throw IllegalStateException("无法访问已授权的 SAF 目录")
        if (!root.exists() || !root.canRead()) {
            throw IllegalStateException("SAF 目录授权已失效，请重新授权")
        }
        val items = mutableListOf<Map<String, Any>>()
        for (child in root.listFiles()) {
            if (!child.isDirectory) continue
            val folderName = child.name ?: continue
            val enabled = !folderName.startsWith(".")
            val manifest = findManifestInDoc(child, 0)
            items.add(
                mapOf(
                    "dirPath" to child.uri.toString(),
                    "folderName" to folderName,
                    "name" to (manifest?.optString("Name")?.takeIf { it.isNotBlank() }
                        ?: if (enabled) folderName else folderName.removePrefix(".")),
                    "version" to (manifest?.optString("Version")?.takeIf { it.isNotBlank() } ?: "-"),
                    "author" to (manifest?.optString("Author")?.takeIf { it.isNotBlank() } ?: "未知作者"),
                    "description" to (manifest?.optString("Description") ?: ""),
                    "uniqueId" to (manifest?.optString("UniqueID") ?: ""),
                    "enabled" to enabled
                )
            )
        }
        return items
    }

    private fun findManifestInDoc(dir: DocumentFile, depth: Int): JSONObject? {
        val direct = dir.findFile("manifest.json")
        if (direct != null && direct.isFile) {
            return parseManifestDoc(direct)
        }
        if (depth >= 1) return null
        for (sub in dir.listFiles()) {
            if (sub.isDirectory) {
                val nested = findManifestInDoc(sub, depth + 1)
                if (nested != null) return nested
            }
        }
        return null
    }

    private fun parseManifestDoc(file: DocumentFile): JSONObject? {
        return try {
            val text = contentResolver.openInputStream(file.uri)?.bufferedReader()?.use { it.readText() }
                ?: return null
            val cleaned = text.removePrefix("\uFEFF")
                .replace(Regex(",(\\s*[}\\]])"), "$1")
            JSONObject(cleaned)
        } catch (_: Exception) {
            null
        }
    }

    private fun toggleSafModFolder(treeUriStr: String, folderName: String): Boolean {
        val root = DocumentFile.fromTreeUri(this, Uri.parse(treeUriStr)) ?: return false
        val target = root.findFile(folderName) ?: return false
        val newName = if (folderName.startsWith(".")) folderName.trimStart('.') else ".$folderName"
        return target.renameTo(newName)
    }

    private fun deleteSafModFolder(treeUriStr: String, folderName: String): Boolean {
        val root = DocumentFile.fromTreeUri(this, Uri.parse(treeUriStr)) ?: return false
        val target = root.findFile(folderName) ?: return false
        return target.delete()
    }

    private fun clearAllSafMods(treeUriStr: String): Int {
        val root = DocumentFile.fromTreeUri(this, Uri.parse(treeUriStr)) ?: return 0
        var count = 0
        for (child in root.listFiles()) {
            if (child.isDirectory && child.delete()) count++
        }
        return count
    }

    private fun extractZipIntoSaf(treeUriStr: String, zipPath: String): Int {
        val root = DocumentFile.fromTreeUri(this, Uri.parse(treeUriStr))
            ?: throw IllegalStateException("未授权 SMAPI Mods 目录")
        val zipFile = File(zipPath)
        if (!zipFile.exists()) throw IllegalStateException("找不到压缩包文件：$zipPath")

        val dirCache = HashMap<String, DocumentFile>()
        dirCache[""] = root
        var extractedFiles = 0

        fun ensureDir(relDir: String): DocumentFile {
            val clean = relDir.trim('/').replace("\\", "/")
            dirCache[clean]?.let { return it }
            val parts = clean.split("/").filter { it.isNotEmpty() && it != "." && it != ".." }
            var current = root
            var acc = ""
            for (part in parts) {
                acc = if (acc.isEmpty()) part else "$acc/$part"
                val cached = dirCache[acc]
                if (cached != null) {
                    current = cached
                } else {
                    val existing = current.findFile(part)
                    val next = if (existing != null && existing.isDirectory) {
                        existing
                    } else {
                        current.createDirectory(part)
                            ?: throw IllegalStateException("无法创建目录：$acc")
                    }
                    dirCache[acc] = next
                    current = next
                }
            }
            return current
        }

        ZipInputStream(BufferedInputStream(FileInputStream(zipFile))).use { zis ->
            val buffer = ByteArray(16384)
            while (true) {
                val entry = zis.nextEntry ?: break
                val rawName = entry.name.replace("\\", "/").trimStart('/')
                if (rawName.isEmpty() || rawName.contains("..")) {
                    zis.closeEntry()
                    continue
                }
                if (entry.isDirectory) {
                    ensureDir(rawName)
                } else {
                    val lastSlash = rawName.lastIndexOf('/')
                    val parentPath = if (lastSlash >= 0) rawName.substring(0, lastSlash) else ""
                    val fileName = if (lastSlash >= 0) rawName.substring(lastSlash + 1) else rawName
                    if (fileName.isNotEmpty()) {
                        val parentDir = ensureDir(parentPath)
                        parentDir.findFile(fileName)?.delete()
                        val outDoc = parentDir.createFile("application/octet-stream", fileName)
                            ?: throw IllegalStateException("无法创建文件：$rawName")
                        contentResolver.openOutputStream(outDoc.uri)?.use { out ->
                            while (true) {
                                val read = zis.read(buffer)
                                if (read <= 0) break
                                out.write(buffer, 0, read)
                            }
                        }
                        extractedFiles++
                    }
                }
                zis.closeEntry()
            }
        }
        return extractedFiles
    }

    /**
     * 使用 7-Zip-JBinding-4Android 原生引擎在 App 主进程顺序流式解包任意格式压缩包
     * （完整支持 .rar [含 RAR4 & RAR5]、.7z、.zip、.tar），并严格防 Zip Slip 路径穿越。
     */
    private fun extractAnyArchiveWith7Zip(archivePath: String, outputDirPath: String): Int {
        val archiveFile = File(archivePath)
        if (!archiveFile.exists()) {
            throw IllegalStateException("找不到压缩包文件：$archivePath")
        }
        val outDir = File(outputDirPath)
        if (!outDir.exists()) outDir.mkdirs()
        outDir.setReadable(true, false)
        outDir.setExecutable(true, false)
        val canonicalOutDir = outDir.canonicalPath

        var extractedCount = 0
        var raf: RandomAccessFile? = null
        var inArchive: IInArchive? = null
        try {
            // 先读文件头魔数判断准确格式，防止无扩展名 UUID 文件自动探测失准
            val magic = ByteArray(8)
            val magicRead = FileInputStream(archiveFile).use { it.read(magic) }
            val detectedFormat: ArchiveFormat? = when {
                magicRead >= 4 &&
                    magic[0] == 0x50.toByte() && magic[1] == 0x4B.toByte() &&
                    (magic[2] == 0x03.toByte() || magic[2] == 0x05.toByte() || magic[2] == 0x07.toByte()) ->
                    ArchiveFormat.ZIP
                magicRead >= 7 &&
                    magic[0] == 0x52.toByte() && magic[1] == 0x61.toByte() &&
                    magic[2] == 0x72.toByte() && magic[3] == 0x21.toByte() &&
                    magic[4] == 0x1A.toByte() && magic[5] == 0x07.toByte() &&
                    magic[6] == 0x01.toByte() ->
                    ArchiveFormat.RAR5
                magicRead >= 6 &&
                    magic[0] == 0x52.toByte() && magic[1] == 0x61.toByte() &&
                    magic[2] == 0x72.toByte() && magic[3] == 0x21.toByte() &&
                    magic[4] == 0x1A.toByte() && magic[5] == 0x07.toByte() ->
                    ArchiveFormat.RAR
                magicRead >= 6 &&
                    magic[0] == 0x37.toByte() && magic[1] == 0x7A.toByte() &&
                    magic[2] == 0xBC.toByte() && magic[3] == 0xAF.toByte() &&
                    magic[4] == 0x27.toByte() && magic[5] == 0x1C.toByte() ->
                    ArchiveFormat.SEVEN_ZIP
                else -> null
            }

            raf = RandomAccessFile(archiveFile, "r")
            inArchive = try {
                SevenZip.openInArchive(detectedFormat, RandomAccessFileInStream(raf))
            } catch (_: Exception) {
                if (detectedFormat != null) {
                    raf.seek(0)
                    SevenZip.openInArchive(null, RandomAccessFileInStream(raf))
                } else {
                    throw IllegalStateException("无法识别该压缩包格式，可能文件已损坏或带密码")
                }
            }
            val archive = inArchive
                ?: throw IllegalStateException("无法解析该压缩包，可能文件已损坏或带加密密码")

            val callback = object : IArchiveExtractCallback {
                private var currentStream: OutputStream? = null
                private var currentFile: File? = null
                private var failedMsg: String? = null

                override fun setTotal(total: Long) {}
                override fun setCompleted(complete: Long) {}
                override fun prepareOperation(extractAskMode: ExtractAskMode?) {}

                override fun getStream(index: Int, extractAskMode: ExtractAskMode?): ISequentialOutStream? {
                    if (extractAskMode != ExtractAskMode.EXTRACT) return null
                    val isFolder = archive.getProperty(index, PropID.IS_FOLDER) as? Boolean ?: false
                    val rawPath = (archive.getProperty(index, PropID.PATH) as? String ?: "")
                        .replace("\\", "/")
                        .trimStart('/')
                    if (rawPath.isEmpty() || rawPath.contains("..")) return null

                    val dst = File(outDir, rawPath)
                    val canonicalDst = dst.canonicalPath
                    if (!canonicalDst.startsWith(canonicalOutDir)) return null

                    if (isFolder) {
                        dst.mkdirs()
                        dst.setReadable(true, false)
                        dst.setExecutable(true, false)
                        return null
                    }
                    dst.parentFile?.let { p ->
                        p.mkdirs()
                        p.setReadable(true, false)
                        p.setExecutable(true, false)
                    }
                    currentFile = dst
                    return try {
                        val fos = FileOutputStream(dst)
                        currentStream = fos
                        ISequentialOutStream { data ->
                            fos.write(data)
                            data.size
                        }
                    } catch (e: Exception) {
                        throw SevenZipException("创建解压文件失败：${dst.name}", e)
                    }
                }

                override fun setOperationResult(extractOperationResult: ExtractOperationResult?) {
                    try {
                        currentStream?.close()
                    } catch (_: Exception) {
                    } finally {
                        currentStream = null
                    }
                    if (extractOperationResult == ExtractOperationResult.OK) {
                        currentFile?.setReadable(true, false)
                        if (currentFile != null) extractedCount++
                    } else if (extractOperationResult != null && failedMsg == null) {
                        failedMsg = extractOperationResult.name
                    }
                    currentFile = null
                }

                fun checkErrors() {
                    if (extractedCount == 0 && failedMsg != null) {
                        throw IllegalStateException("解压失败（$failedMsg），该压缩包可能已损坏或需要密码")
                    }
                }
            }

            archive.extract(null, false, callback)
            callback.checkErrors()
            // 递归放开 outDir 及所有中间多层新建子目录的全局可读/可执行权限，确保 Shizuku UID 2000 100% 可遍历
            fun chmodTreeWorldReadable(f: File) {
                f.setReadable(true, false)
                if (f.isDirectory) {
                    f.setExecutable(true, false)
                    for (c in f.listFiles() ?: emptyArray()) {
                        chmodTreeWorldReadable(c)
                    }
                }
            }
            chmodTreeWorldReadable(outDir)
        } finally {
            try {
                inArchive?.close()
            } catch (_: Exception) {
            }
            try {
                raf?.close()
            } catch (_: Exception) {
            }
        }
        return extractedCount
    }

    /**
     * 将本机已下载的 MOD 压缩包导出至手机公共下载目录 Download/StardewNW：
     * - Android 10+ (API 29+)：通过官方 MediaStore.Downloads 写入，零额外存储权限、系统文件管理器立即可见；
     * - Android 9 及以下：直接写入公共 Download/StardewNW 目录并自动防重名覆盖。
     */
    private fun exportFileToPublicDownloads(sourcePath: String, rawDisplayName: String): String {
        val srcFile = File(sourcePath)
        if (!srcFile.exists() || !srcFile.isFile) {
            throw IllegalStateException("找不到待导出的本地压缩包文件")
        }
        val safeName = rawDisplayName
            .replace(Regex("[\\\\/:*?\"<>|\\x00-\\x1F]"), "_")
            .trim()
            .ifEmpty { srcFile.name }

        val lower = safeName.lowercase()
        val mimeType = when {
            lower.endsWith(".zip") -> "application/zip"
            lower.endsWith(".rar") -> "application/vnd.rar"
            lower.endsWith(".7z") -> "application/x-7z-compressed"
            else -> "application/octet-stream"
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                put(MediaStore.Downloads.MIME_TYPE, mimeType)
                put(
                    MediaStore.Downloads.RELATIVE_PATH,
                    "${Environment.DIRECTORY_DOWNLOADS}/StardewNW"
                )
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("无法在系统 Download 目录创建导出文件")
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(srcFile).use { input ->
                        input.copyTo(out, bufferSize = 32768)
                    }
                    out.flush()
                } ?: throw IllegalStateException("无法打开目标文件写入流")

                val doneValues = ContentValues().apply {
                    put(MediaStore.Downloads.IS_PENDING, 0)
                }
                resolver.update(uri, doneValues, null, null)

                var actualName = safeName
                try {
                    resolver.query(
                        uri,
                        arrayOf(MediaStore.Downloads.DISPLAY_NAME),
                        null,
                        null,
                        null
                    )?.use { cursor ->
                        if (cursor.moveToFirst()) {
                            val idx = cursor.getColumnIndex(MediaStore.Downloads.DISPLAY_NAME)
                            if (idx >= 0) {
                                val queried = cursor.getString(idx)
                                if (!queried.isNullOrBlank()) actualName = queried
                            }
                        }
                    }
                } catch (_: Exception) {
                }
                return "Download/StardewNW/$actualName"
            } catch (e: Exception) {
                try {
                    resolver.delete(uri, null, null)
                } catch (_: Exception) {
                }
                throw e
            }
        } else {
            @Suppress("DEPRECATION")
            val pubDownloads = Environment.getExternalStoragePublicDirectory(
                Environment.DIRECTORY_DOWNLOADS
            )
            val targetDir = File(pubDownloads, "StardewNW")
            if (!targetDir.exists()) targetDir.mkdirs()

            val dotIdx = safeName.lastIndexOf('.')
            val base = if (dotIdx > 0) safeName.substring(0, dotIdx) else safeName
            val ext = if (dotIdx > 0) safeName.substring(dotIdx) else ""
            var targetFile = File(targetDir, safeName)
            var counter = 1
            while (targetFile.exists()) {
                targetFile = File(targetDir, "$base ($counter)$ext")
                counter++
            }
            FileInputStream(srcFile).use { input ->
                FileOutputStream(targetFile).use { out ->
                    input.copyTo(out, bufferSize = 32768)
                    out.flush()
                }
            }
            return "Download/StardewNW/${targetFile.name}"
        }
    }
}
