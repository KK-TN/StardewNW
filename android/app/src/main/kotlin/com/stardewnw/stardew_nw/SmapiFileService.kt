package com.stardewnw.stardew_nw

import android.content.Context
import androidx.annotation.Keep
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.zip.ZipInputStream
import kotlin.system.exitProcess

/**
 * 运行在 Shizuku 特权进程（ADB Shell UID 2000）中的星露谷 Mods 文件服务。
 * 1. 完全对齐 SMAPI-Android-Launcher 官方 ModInstaller 逻辑（暂存区解包 -> 递归找 manifest.json -> 自动剥壳复制）；
 * 2. 写入后对 Mods 目录及全部子文件执行 chmod 777 与全局可读写赋权，解决 Android 14/15 FUSE 跨 UID 读不到的问题。
 */
@Keep
class SmapiFileService : ISmapiFileService.Stub {

    @Keep
    constructor() : super()

    @Keep
    constructor(@Suppress("UNUSED_PARAMETER") context: Context) : super()

    override fun destroy() {
        exitProcess(0)
    }

    override fun listModsJson(modsDirPath: String?): String {
        val dir = File(modsDirPath ?: return "[]")
        if (!dir.exists() || !dir.isDirectory) {
            return "[]"
        }
        val arr = JSONArray()
        val children = dir.listFiles() ?: return "[]"
        for (child in children) {
            if (!child.isDirectory) continue
            val folderName = child.name
            // 跳过内部回收隔离目录（SMAPI 同样忽略一切 "." 开头文件夹）
            if (folderName.startsWith(".stardewnw_deleted_") ||
                folderName.startsWith(".stardewnw_staging_") ||
                folderName == ".stardewnw_trash"
            ) {
                // 顺手尝试清理残余
                try { child.deleteRecursively() } catch (_: Exception) {}
                continue
            }
            val enabled = !folderName.startsWith(".")
            val manifest = findManifest(child, 0)
            val obj = JSONObject()
            obj.put("dirPath", child.absolutePath)
            obj.put("folderName", folderName)
            val mName = optManifestStringCi(manifest, "Name")
            val mVer = parseManifestVersionCi(manifest)
            val mAuthor = optManifestStringCi(manifest, "Author")
            val mDesc = optManifestStringCi(manifest, "Description")
            val mUid = optManifestStringCi(manifest, "UniqueID")
            obj.put(
                "name",
                mName.takeIf { it.isNotBlank() }
                    ?: if (enabled) folderName else folderName.removePrefix(".")
            )
            obj.put("version", mVer.takeIf { it.isNotBlank() } ?: "-")
            obj.put("author", mAuthor.takeIf { it.isNotBlank() } ?: "未知作者")
            obj.put("description", mDesc)
            obj.put("uniqueId", mUid)
            obj.put("nexusId", extractNexusId(manifest))
            obj.put("updateKeys", extractUpdateKeysJsonArray(manifest))
            obj.put("enabled", enabled)
            // 同步采集本地 i18n、多子 manifest UniqueID、HasMod 与 content.json 汉化特征
            attachLocalizationProbe(child, obj)
            arr.put(obj)
        }
        return arr.toString()
    }

    override fun toggleMod(modsDirPath: String?, folderName: String?): Boolean {
        if (modsDirPath.isNullOrBlank() || folderName.isNullOrBlank()) return false
        val src = File(modsDirPath, folderName)
        if (!src.exists() || !src.isDirectory) return false
        val newName = if (folderName.startsWith(".")) {
            folderName.trimStart('.')
        } else {
            ".$folderName"
        }
        val dst = File(modsDirPath, newName)
        val ok = src.renameTo(dst)
        if (ok) fixPermissionsRecursive(dst)
        return ok
    }

    override fun deleteMod(modsDirPath: String?, folderName: String?): Boolean {
        if (modsDirPath.isNullOrBlank() || folderName.isNullOrBlank()) return false
        if (folderName.contains("/") || folderName.contains("\\") || folderName == "." || folderName == "..") {
            return false
        }
        val baseDir = File(modsDirPath)
        val target = File(baseDir, folderName)
        if (!target.exists()) return true
        val canonicalBase = try { baseDir.canonicalPath } catch (_: Exception) { return false }
        val canonicalTarget = try { target.canonicalPath } catch (_: Exception) { return false }
        if (!canonicalTarget.startsWith(canonicalBase + File.separator)) return false

        // 1. 第一级：直接放开权限并用 Java + 原生 rm -rf（直接传参，不经 sh -c 避免 [FTM]/空格/$ 等元字符问题）物理删除
        fixPermissionsRecursive(target)
        try {
            Runtime.getRuntime().exec(arrayOf("chmod", "-R", "777", target.absolutePath)).waitFor()
        } catch (_: Exception) {}
        target.deleteRecursively()
        if (!target.exists()) return true

        try {
            Runtime.getRuntime().exec(arrayOf("rm", "-rf", target.absolutePath)).waitFor()
        } catch (_: Exception) {}
        if (!target.exists()) return true

        // 2. 第二级：Android 14/15 跨 UID 子目录锁死（例如 SMAPI 自建的 FTM/data、Smartphone 缓存目录，UID 2000 无子目录写权限）
        //    利用 POSIX rename 移出 Mods/ 目录至同卷回收区，再尽力清理（移出 Mods/ 后 SMAPI 与本软件均彻底不可见）
        val ts = System.currentTimeMillis()
        val safeLeaf = folderName.trimStart('.').replace(Regex("[<>:\"/\\\\|?*]"), "_").ifBlank { "mod" }
        val trashCandidates = listOfNotNull(
            baseDir.parentFile?.let { File(it, ".stardewnw_trash") },
            File("/storage/emulated/0/Android/data/com.stardewnw.stardew_nw/files/.stardewnw_trash")
        )
        for (trashDir in trashCandidates) {
            try {
                if (!trashDir.exists()) trashDir.mkdirs()
                if (trashDir.exists() && trashDir.isDirectory) {
                    val moved = File(trashDir, "${safeLeaf}_$ts")
                    if (target.renameTo(moved) || !target.exists()) {
                        try {
                            Runtime.getRuntime().exec(arrayOf("rm", "-rf", moved.absolutePath)).waitFor()
                        } catch (_: Exception) {}
                        return true
                    }
                    // 也尝试用 mv 命令做跨目录原子移动
                    try {
                        Runtime.getRuntime().exec(arrayOf("mv", "-f", target.absolutePath, moved.absolutePath)).waitFor()
                    } catch (_: Exception) {}
                    if (!target.exists()) {
                        try {
                            Runtime.getRuntime().exec(arrayOf("rm", "-rf", moved.absolutePath)).waitFor()
                        } catch (_: Exception) {}
                        return true
                    }
                }
            } catch (_: Exception) {}
        }

        // 3. 第三级（终极兜底）：若连顶层文件夹本身也是 SMAPI App 自建跨 UID 导致跨父目录 mv 被拒，
        //    则在同父目录 Mods/ 内原子改名为 ".stardewnw_deleted_<ts>_<name>"（仅需 Mods/ 父目录写权限，100% 成功；
        //    因为以 "." 开头 SMAPI 官方严格忽略不加载，且本软件自动隐藏不再显示！）
        val quarantined = File(baseDir, ".stardewnw_deleted_${ts}_$safeLeaf")
        if (target.renameTo(quarantined)) {
            return true
        }
        try {
            Runtime.getRuntime().exec(arrayOf("mv", "-f", target.absolutePath, quarantined.absolutePath)).waitFor()
        } catch (_: Exception) {}
        return !target.exists()
    }

    override fun clearAllMods(modsDirPath: String?): Int {
        if (modsDirPath.isNullOrBlank()) return 0
        val dir = File(modsDirPath)
        if (!dir.exists() || !dir.isDirectory) return 0
        var count = 0
        for (child in dir.listFiles() ?: emptyArray()) {
            if (!child.isDirectory) continue
            val n = child.name
            if (n.startsWith(".stardewnw_deleted_") ||
                n.startsWith(".stardewnw_staging_") ||
                n == ".stardewnw_trash"
            ) {
                try {
                    Runtime.getRuntime().exec(arrayOf("rm", "-rf", child.absolutePath)).waitFor()
                } catch (_: Exception) {}
                continue
            }
            if (deleteMod(modsDirPath, n)) {
                count++
            }
        }
        return count
    }

    override fun extractZipToMods(modsDirPath: String?, zipPath: String?): Int {
        if (modsDirPath.isNullOrBlank() || zipPath.isNullOrBlank()) return -1
        val baseModsDir = File(modsDirPath)
        if (!baseModsDir.exists()) baseModsDir.mkdirs()
        val zipFile = File(zipPath)
        if (!zipFile.exists()) return -2

        // 1. 先解压到同级临时目录（对齐 SMAPI 官方 ModInstaller 的 staging 机制，自动剥壳并兼容多 MOD 合集）
        val stagingDir = File(baseModsDir.parentFile ?: baseModsDir, ".stardewnw_staging_${System.currentTimeMillis()}")
        if (stagingDir.exists()) stagingDir.deleteRecursively()
        stagingDir.mkdirs()

        var copiedFileCount = 0
        try {
            val canonicalStaging = stagingDir.canonicalPath
            ZipInputStream(BufferedInputStream(FileInputStream(zipFile))).use { zis ->
                val buffer = ByteArray(16384)
                while (true) {
                    val entry = zis.nextEntry ?: break
                    val rawName = entry.name.replace("\\", "/").trimStart('/')
                    if (rawName.isEmpty() || rawName.contains("..")) {
                        zis.closeEntry()
                        continue
                    }
                    val outFile = File(stagingDir, rawName)
                    val canonicalOut = outFile.canonicalPath
                    if (!canonicalOut.startsWith(canonicalStaging)) {
                        zis.closeEntry()
                        continue
                    }
                    if (entry.isDirectory) {
                        outFile.mkdirs()
                    } else {
                        outFile.parentFile?.mkdirs()
                        FileOutputStream(outFile).use { fos ->
                            while (true) {
                                val read = zis.read(buffer)
                                if (read <= 0) break
                                fos.write(buffer, 0, read)
                            }
                        }
                    }
                    zis.closeEntry()
                }
            }

            // 2. 递归定位所有包含 manifest.json 的真正 MOD 文件夹
            val modRoots = mutableListOf<File>()
            collectModRoots(stagingDir, modRoots)

            val fallbackFolderName = zipFile.nameWithoutExtension
                .replace(Regex("[<>:\"/\\\\|?*]"), "_")
                .ifBlank { "InstalledMod" }

            if (modRoots.isNotEmpty()) {
                for (modDir in modRoots) {
                    val destFolderName = if (modDir.canonicalPath == canonicalStaging) {
                        fallbackFolderName
                    } else {
                        modDir.name
                    }
                    val destDir = File(baseModsDir, destFolderName)
                    copiedFileCount += copyDirRecursive(modDir, destDir)
                }
            } else {
                // 非 SMAPI 标准包兜底：直接复制顶层内容
                val topEntries = stagingDir.listFiles() ?: emptyArray()
                if (topEntries.size == 1 && topEntries[0].isDirectory) {
                    copiedFileCount += copyDirRecursive(
                        topEntries[0],
                        File(baseModsDir, topEntries[0].name)
                    )
                } else {
                    copiedFileCount += copyDirRecursive(
                        stagingDir,
                        File(baseModsDir, fallbackFolderName)
                    )
                }
            }

            // 3. 彻底放开 Mods 目录及全部子目录/文件的跨进程读写权限（解决 Android 14/15 FUSE 跨 UID 读不到的问题）
            fixPermissionsRecursive(baseModsDir)
            try {
                val safePath = baseModsDir.absolutePath.replace("\"", "\\\"")
                val proc = Runtime.getRuntime().exec(arrayOf("sh", "-c", "chmod -R 777 \"$safePath\""))
                proc.waitFor()
            } catch (_: Exception) {
            }
        } finally {
            stagingDir.deleteRecursively()
        }
        return copiedFileCount
    }

    override fun findPatchMatchesJson(modsDirPath: String?, fileNamesJson: String?): String {
        val dir = File(modsDirPath ?: return "[]")
        if (!dir.exists() || !dir.isDirectory) return "[]"

        val targetNames = mutableSetOf<String>()
        try {
            val arr = JSONArray(fileNamesJson ?: "[]")
            for (i in 0 until arr.length()) {
                val n = arr.optString(i).trim().lowercase()
                if (n.isNotEmpty()) targetNames.add(n)
            }
        } catch (_: Exception) {
            return "[]"
        }
        if (targetNames.isEmpty()) return "[]"

        val outArr = JSONArray()
        for (child in dir.listFiles() ?: emptyArray()) {
            if (!child.isDirectory) continue
            val folderName = child.name
            val enabled = !folderName.startsWith(".")
            val matchedPaths = mutableListOf<String>()
            collectMatchingRelPaths(child, child, 0, targetNames, matchedPaths)
            if (matchedPaths.isEmpty()) continue

            val manifest = findManifest(child, 0)
            val obj = JSONObject()
            obj.put("folderName", folderName)
            obj.put(
                "name",
                manifest?.optString("Name")?.takeIf { it.isNotBlank() }
                    ?: if (enabled) folderName else folderName.removePrefix(".")
            )
            obj.put("nexusId", extractNexusId(manifest))
            obj.put("enabled", enabled)
            val pathsJson = JSONArray()
            for (p in matchedPaths) pathsJson.put(p)
            obj.put("matchedPaths", pathsJson)
            outArr.put(obj)
        }
        return outArr.toString()
    }

    override fun applyPatchZipToMod(
        modsDirPath: String?,
        zipPath: String?,
        targetModFolder: String?,
        mappingsJson: String?
    ): Int {
        if (modsDirPath.isNullOrBlank() || zipPath.isNullOrBlank() || targetModFolder.isNullOrBlank()) {
            return -1
        }
        val baseModsDir = File(modsDirPath)
        val targetModDir = File(baseModsDir, targetModFolder)
        if (!targetModDir.exists() || !targetModDir.isDirectory) return -2
        val zipFile = File(zipPath)
        if (!zipFile.exists()) return -3

        val canonicalMods = baseModsDir.canonicalPath
        val canonicalTargetRoot = targetModDir.canonicalPath
        if (!canonicalTargetRoot.startsWith(canonicalMods)) return -4

        // 映射：标准化 zipEntry -> 需要覆写的一个或多个 targetRelPath
        val targetsByZipEntry = mutableMapOf<String, MutableList<String>>()
        try {
            val arr = JSONArray(mappingsJson ?: "[]")
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                val ze = item.optString("zipEntry").replace("\\", "/").trimStart('/')
                val rel = item.optString("targetRelPath").replace("\\", "/").trimStart('/')
                if (ze.isNotEmpty() && rel.isNotEmpty() && !rel.contains("..")) {
                    targetsByZipEntry.getOrPut(ze) { mutableListOf() }.add(rel)
                }
            }
        } catch (_: Exception) {
            return -5
        }
        if (targetsByZipEntry.isEmpty()) return 0

        var replacedCount = 0
        ZipInputStream(BufferedInputStream(FileInputStream(zipFile))).use { zis ->
            val buffer = ByteArray(16384)
            while (true) {
                val entry = zis.nextEntry ?: break
                val cleanEntry = entry.name.replace("\\", "/").trimStart('/')
                val destRels = if (!entry.isDirectory) targetsByZipEntry[cleanEntry] else null
                if (destRels != null && destRels.isNotEmpty()) {
                    val data = zis.readBytes()
                    for (rel in destRels) {
                        val outFile = File(targetModDir, rel)
                        val canonicalOut = outFile.canonicalPath
                        if (!canonicalOut.startsWith(canonicalTargetRoot)) continue
                        outFile.parentFile?.mkdirs()
                        FileOutputStream(outFile).use { fos -> fos.write(data) }
                        outFile.setReadable(true, false)
                        outFile.setWritable(true, false)
                        replacedCount++
                    }
                } else {
                    // 跳过无需写入的条目
                    while (zis.read(buffer) > 0) {
                        // consume
                    }
                }
                zis.closeEntry()
            }
        }

        if (replacedCount > 0) {
            fixPermissionsRecursive(targetModDir)
            try {
                val safePath = targetModDir.absolutePath.replace("\"", "\\\"")
                val proc = Runtime.getRuntime().exec(arrayOf("sh", "-c", "chmod -R 777 \"$safePath\""))
                proc.waitFor()
            } catch (_: Exception) {
            }
        }
        return replacedCount
    }

    override fun installFromStagingDir(
        modsDirPath: String?,
        stagingDirPath: String?,
        fallbackFolderName: String?
    ): Int {
        if (modsDirPath.isNullOrBlank() || stagingDirPath.isNullOrBlank()) return -1
        val baseModsDir = File(modsDirPath)
        if (!baseModsDir.exists()) baseModsDir.mkdirs()
        val stagingDir = File(stagingDirPath)
        if (!stagingDir.exists() || !stagingDir.isDirectory) return -2
        val rootChildren = stagingDir.listFiles() ?: return -3
        if (rootChildren.isEmpty()) return -4

        val canonicalStaging = stagingDir.canonicalPath
        val modRoots = mutableListOf<File>()
        collectModRoots(stagingDir, modRoots)

        val safeFallback = (fallbackFolderName ?: "InstalledMod")
            .replace(Regex("[<>:\"/\\\\|?*]"), "_")
            .ifBlank { "InstalledMod" }

        var copiedFileCount = 0
        if (modRoots.isNotEmpty()) {
            for (modDir in modRoots) {
                val destFolderName = if (modDir.canonicalPath == canonicalStaging) {
                    safeFallback
                } else {
                    modDir.name
                }
                copiedFileCount += copyDirRecursive(modDir, File(baseModsDir, destFolderName))
            }
        }
        if (copiedFileCount == 0) {
            val topEntries = rootChildren
                .filter { !it.name.equals("__MACOSX", ignoreCase = true) }
            if (topEntries.size == 1 && topEntries[0].isDirectory) {
                copiedFileCount += copyDirRecursive(
                    topEntries[0],
                    File(baseModsDir, topEntries[0].name)
                )
            } else {
                copiedFileCount += copyDirRecursive(
                    stagingDir,
                    File(baseModsDir, safeFallback)
                )
            }
        }

        if (copiedFileCount > 0) {
            fixPermissionsRecursive(baseModsDir)
            try {
                val safePath = baseModsDir.absolutePath.replace("\"", "\\\"")
                val proc = Runtime.getRuntime().exec(arrayOf("sh", "-c", "chmod -R 777 \"$safePath\""))
                proc.waitFor()
            } catch (_: Exception) {
            }
        }
        return copiedFileCount
    }

    override fun applyPatchFromStagingDir(
        modsDirPath: String?,
        stagingDirPath: String?,
        targetModFolder: String?,
        mappingsJson: String?
    ): Int {
        if (modsDirPath.isNullOrBlank() || stagingDirPath.isNullOrBlank() || targetModFolder.isNullOrBlank()) {
            return -1
        }
        val baseModsDir = File(modsDirPath)
        val targetModDir = File(baseModsDir, targetModFolder)
        if (!targetModDir.exists() || !targetModDir.isDirectory) return -2
        val stagingDir = File(stagingDirPath)
        if (!stagingDir.exists() || !stagingDir.isDirectory) return -3

        val canonicalMods = baseModsDir.canonicalPath
        val canonicalTargetRoot = targetModDir.canonicalPath
        val canonicalStaging = stagingDir.canonicalPath
        if (!canonicalTargetRoot.startsWith(canonicalMods)) return -4

        var replacedCount = 0
        try {
            val arr = JSONArray(mappingsJson ?: "[]")
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                val srcRel = item.optString("zipEntry").replace("\\", "/").trimStart('/')
                val dstRel = item.optString("targetRelPath").replace("\\", "/").trimStart('/')
                if (srcRel.isEmpty() || dstRel.isEmpty() || srcRel.contains("..") || dstRel.contains("..")) {
                    continue
                }
                val srcFile = File(stagingDir, srcRel)
                val dstFile = File(targetModDir, dstRel)
                if (!srcFile.exists() || !srcFile.isFile) continue
                if (!srcFile.canonicalPath.startsWith(canonicalStaging)) continue
                if (!dstFile.canonicalPath.startsWith(canonicalTargetRoot)) continue
                dstFile.parentFile?.mkdirs()
                srcFile.copyTo(dstFile, overwrite = true)
                dstFile.setReadable(true, false)
                dstFile.setWritable(true, false)
                replacedCount++
            }
        } catch (_: Exception) {
            return -5
        }

        if (replacedCount > 0) {
            fixPermissionsRecursive(targetModDir)
            try {
                val safePath = targetModDir.absolutePath.replace("\"", "\\\"")
                val proc = Runtime.getRuntime().exec(arrayOf("sh", "-c", "chmod -R 777 \"$safePath\""))
                proc.waitFor()
            } catch (_: Exception) {
            }
        }
        return replacedCount
    }

    override fun readModTextFile(
        modsDirPath: String?,
        folderName: String?,
        relPath: String?
    ): String {
        if (modsDirPath.isNullOrBlank() || folderName.isNullOrBlank() || relPath.isNullOrBlank()) {
            return ""
        }
        val cleanRel = relPath.replace("\\", "/").trimStart('/')
        if (cleanRel.isEmpty() || cleanRel.contains("..")) return ""
        val modRoot = File(modsDirPath, folderName)
        val target = File(modRoot, cleanRel)
        if (!target.exists() || !target.isFile) return ""
        if (!target.canonicalPath.startsWith(modRoot.canonicalPath)) return ""
        return try {
            val maxBytes = 450 * 1024L
            if (target.length() <= maxBytes) {
                target.readText(Charsets.UTF_8)
            } else if (target.name.equals("content.json", ignoreCase = true)) {
                // 超大 content.json（如 SVE）只精准提取 ConfigSchema 区块，避免超出 Android Binder 1MB 限制
                extractConfigSchemaJsonSnippet(target)
            } else {
                java.io.RandomAccessFile(target, "r").use { raf ->
                    val buf = ByteArray(maxBytes.toInt())
                    raf.readFully(buf)
                    String(buf, Charsets.UTF_8)
                }
            }
        } catch (_: Exception) {
            ""
        }
    }

    /**
     * 从超大 content.json 中按字符串/大括号状态机精准提取顶层 "ConfigSchema": { ... } 区块并包装为合法 JSON 返回。
     */
    private fun extractConfigSchemaJsonSnippet(file: File): String {
        return try {
            val text = file.readText(Charsets.UTF_8)
            val keyRegex = Regex("\"ConfigSchema\"\\s*:\\s*\\{", RegexOption.IGNORE_CASE)
            val match = keyRegex.find(text) ?: return "{}"
            val openBraceIdx = text.indexOf('{', match.range.first)
            if (openBraceIdx < 0) return "{}"
            var depth = 0
            var inStr = false
            var escaped = false
            var endIdx = -1
            for (i in openBraceIdx until text.length) {
                val c = text[i]
                if (inStr) {
                    if (escaped) {
                        escaped = false
                    } else if (c == '\\') {
                        escaped = true
                    } else if (c == '"') {
                        inStr = false
                    }
                } else {
                    when (c) {
                        '"' -> inStr = true
                        '{' -> depth++
                        '}' -> {
                            depth--
                            if (depth == 0) {
                                endIdx = i
                                break
                            }
                        }
                    }
                }
            }
            if (endIdx <= openBraceIdx) return "{}"
            val snippet = text.substring(openBraceIdx, endIdx + 1)
            "{\"ConfigSchema\":$snippet}"
        } catch (_: Exception) {
            "{}"
        }
    }

    override fun writeModTextFile(
        modsDirPath: String?,
        folderName: String?,
        relPath: String?,
        content: String?,
        backupIfAbsent: Boolean
    ): Boolean {
        if (modsDirPath.isNullOrBlank() || folderName.isNullOrBlank() || relPath.isNullOrBlank() || content == null) {
            return false
        }
        val cleanRel = relPath.replace("\\", "/").trimStart('/')
        if (cleanRel.isEmpty() || cleanRel.contains("..")) return false
        val baseMods = File(modsDirPath)
        val modRoot = File(baseMods, folderName)
        if (!modRoot.exists() || !modRoot.isDirectory) return false
        if (!modRoot.canonicalPath.startsWith(baseMods.canonicalPath)) return false

        val target = File(modRoot, cleanRel)
        if (!target.canonicalPath.startsWith(modRoot.canonicalPath)) return false

        return try {
            target.parentFile?.let { pDir ->
                if (!pDir.exists()) pDir.mkdirs()
                pDir.setReadable(true, false)
                pDir.setWritable(true, false)
                pDir.setExecutable(true, false)
            }
            if (backupIfAbsent && target.exists() && target.isFile) {
                val backup = File(target.absolutePath + ".stardewnw_orig")
                if (!backup.exists()) {
                    target.copyTo(backup, overwrite = false)
                    backup.setReadable(true, false)
                    backup.setWritable(true, false)
                }
            }
            target.writeText(content, Charsets.UTF_8)
            target.setReadable(true, false)
            target.setWritable(true, false)
            try {
                val safePath = target.parentFile?.absolutePath?.replace("\"", "\\\"") ?: return true
                val proc = Runtime.getRuntime().exec(arrayOf("sh", "-c", "chmod -R 777 \"$safePath\""))
                proc.waitFor()
            } catch (_: Exception) {
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    override fun restoreOrDeleteModFile(
        modsDirPath: String?,
        folderName: String?,
        relPath: String?,
        restoreFromBackup: Boolean
    ): Boolean {
        if (modsDirPath.isNullOrBlank() || folderName.isNullOrBlank() || relPath.isNullOrBlank()) {
            return false
        }
        val cleanRel = relPath.replace("\\", "/").trimStart('/')
        if (cleanRel.isEmpty() || cleanRel.contains("..")) return false
        val baseMods = File(modsDirPath)
        val modRoot = File(baseMods, folderName)
        if (!modRoot.exists() || !modRoot.isDirectory) return false
        if (!modRoot.canonicalPath.startsWith(baseMods.canonicalPath)) return false

        val target = File(modRoot, cleanRel)
        if (!target.canonicalPath.startsWith(modRoot.canonicalPath)) return false

        return try {
            if (restoreFromBackup) {
                val backup = File(target.absolutePath + ".stardewnw_orig")
                if (!backup.exists() || !backup.isFile) return false
                backup.copyTo(target, overwrite = true)
                target.setReadable(true, false)
                target.setWritable(true, false)
                backup.delete()
                try {
                    val safePath = target.parentFile?.absolutePath?.replace("\"", "\\\"")
                    if (safePath != null) {
                        val proc = Runtime.getRuntime().exec(arrayOf("sh", "-c", "chmod -R 777 \"$safePath\""))
                        proc.waitFor()
                    }
                } catch (_: Exception) {
                }
                true
            } else {
                if (target.exists()) target.delete() else true
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun collectMatchingRelPaths(
        modRoot: File,
        current: File,
        depth: Int,
        targetNames: Set<String>,
        out: MutableList<String>
    ) {
        if (depth > 8) return
        val rootPath = modRoot.absolutePath.trimEnd(File.separatorChar) + File.separator
        for (item in current.listFiles() ?: emptyArray()) {
            if (item.isDirectory) {
                collectMatchingRelPaths(modRoot, item, depth + 1, targetNames, out)
            } else if (item.isFile) {
                if (targetNames.contains(item.name.lowercase())) {
                    val rel = item.absolutePath
                        .removePrefix(rootPath)
                        .replace("\\", "/")
                    out.add(rel)
                }
            }
        }
    }

    private fun collectModRoots(dir: File, out: MutableList<File>) {
        val children = dir.listFiles() ?: return
        val hasManifest = children.any {
            it.isFile && it.name.equals("manifest.json", ignoreCase = true)
        }
        if (hasManifest) {
            out.add(dir)
            return
        }
        for (child in children) {
            if (child.isDirectory && !child.name.equals("__MACOSX", ignoreCase = true)) {
                collectModRoots(child, out)
            }
        }
    }

    private fun copyDirRecursive(src: File, dst: File): Int {
        if (!dst.exists()) dst.mkdirs()
        var count = 0
        for (item in src.listFiles() ?: emptyArray()) {
            val target = File(dst, item.name)
            if (item.isDirectory) {
                count += copyDirRecursive(item, target)
            } else {
                item.copyTo(target, overwrite = true)
                target.setReadable(true, false)
                target.setWritable(true, false)
                count++
            }
        }
        return count
    }

    private fun fixPermissionsRecursive(file: File) {
        try {
            file.setReadable(true, false)
            file.setWritable(true, false)
            if (file.isDirectory) {
                file.setExecutable(true, false)
                for (child in file.listFiles() ?: emptyArray()) {
                    fixPermissionsRecursive(child)
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun optManifestStringCi(obj: JSONObject?, key: String): String {
        if (obj == null) return ""
        if (obj.has(key)) return obj.optString(key, "").trim()
        val it = obj.keys()
        while (it.hasNext()) {
            val k = it.next()
            if (k.equals(key, ignoreCase = true)) return obj.optString(k, "").trim()
        }
        return ""
    }

    /**
     * 规范解析 SMAPI manifest.json 的 Version 字段：
     * 兼容标准字符串 `"1.2.3"` 以及旧式对象结构 `{"MajorVersion":1,"MinorVersion":2,"PatchVersion":3,"PrereleaseTag":"beta.1"}`。
     */
    private fun parseManifestVersionCi(manifest: JSONObject?): String {
        if (manifest == null) return ""
        var raw: Any? = null
        if (manifest.has("Version")) {
            raw = manifest.opt("Version")
        } else {
            val it = manifest.keys()
            while (it.hasNext()) {
                val k = it.next()
                if (k.equals("Version", ignoreCase = true)) {
                    raw = manifest.opt(k)
                    break
                }
            }
        }
        if (raw == null || raw == JSONObject.NULL) return ""
        if (raw is JSONObject) {
            fun readIntCi(k: String): Int {
                if (raw.has(k)) return raw.optInt(k, 0)
                val it = raw.keys()
                while (it.hasNext()) {
                    val key = it.next()
                    if (key.equals(k, ignoreCase = true)) return raw.optInt(key, 0)
                }
                return 0
            }
            val major = readIntCi("MajorVersion")
            val minor = readIntCi("MinorVersion")
            val patch = readIntCi("PatchVersion")
            val pre = optManifestStringCi(raw, "PrereleaseTag")
            val core = "$major.$minor.$patch"
            return if (pre.isNotEmpty()) "$core-$pre" else core
        }
        return raw.toString().trim()
    }

    private fun extractUpdateKeysJsonArray(manifest: JSONObject?): JSONArray {
        val out = JSONArray()
        if (manifest == null) return out
        var keys = manifest.optJSONArray("UpdateKeys")
        if (keys == null) {
            val it = manifest.keys()
            while (it.hasNext()) {
                val k = it.next()
                if (k.equals("UpdateKeys", ignoreCase = true)) {
                    keys = manifest.optJSONArray(k)
                    break
                }
            }
        }
        if (keys == null) return out
        for (i in 0 until keys.length()) {
            val s = keys.optString(i, "").trim()
            if (s.isNotEmpty()) out.put(s)
        }
        return out
    }

    private fun findManifest(dir: File, depth: Int): JSONObject? {
        val direct = File(dir, "manifest.json")
        if (direct.exists() && direct.isFile) {
            return parseManifest(direct)
        }
        for (item in dir.listFiles() ?: emptyArray()) {
            if (item.isFile && item.name.equals("manifest.json", ignoreCase = true)) {
                return parseManifest(item)
            }
        }
        if (depth >= 1) return null
        for (sub in dir.listFiles() ?: emptyArray()) {
            if (sub.isDirectory) {
                val nested = findManifest(sub, depth + 1)
                if (nested != null) return nested
            }
        }
        return null
    }

    private fun extractNexusId(manifest: JSONObject?): Int {
        if (manifest == null) return 0
        var keys = manifest.optJSONArray("UpdateKeys")
        if (keys == null) {
            val it = manifest.keys()
            while (it.hasNext()) {
                val k = it.next()
                if (k.equals("UpdateKeys", ignoreCase = true)) {
                    keys = manifest.optJSONArray(k)
                    break
                }
            }
        }
        if (keys == null) return 0
        val reg = Regex("nexus\\s*:\\s*(\\d+)", RegexOption.IGNORE_CASE)
        for (i in 0 until keys.length()) {
            val item = keys.optString(i)
            val m = reg.find(item)
            if (m != null) {
                return m.groupValues[1].toIntOrNull() ?: 0
            }
        }
        return 0
    }

    private fun parseManifest(file: File): JSONObject? {
        return try {
            val raw = file.readText(Charsets.UTF_8)
                .removePrefix("\uFEFF")
                .replace(Regex("^\\s*//.*$", RegexOption.MULTILINE), "")
                .replace(Regex(",(\\s*[}\\]])"), "$1")
            JSONObject(raw)
        } catch (_: Exception) {
            null
        }
    }

    /**
     * 轻量探测单个本地 MOD 目录的语言文件与中文汉化特征：
     * 1. 检查多层 i18n/ 目录及 zh*.json / cn.json / chs.json，以及被覆盖为中文的 default.json；
     * 2. 收录全部子 manifest.json 的 UniqueID / Dependencies / ContentPackFor；
     * 3. 对全部 content.json 与最多 32 个子 JSON 做首尾双头抽样，同时提取 "HasMod" 目标 UniqueID。
     */
    private fun attachLocalizationProbe(modDir: File, outObj: JSONObject) {
        var hasI18n = false
        var hasZhI18n = false
        var defaultI18nHasZh = false
        var hasGeneratedZhI18n = false
        var i18nDefaultRelPath = ""
        var manifestRelPath = ""
        var hasManifestBackup = false
        val i18nLangs = linkedSetOf<String>()
        val depUids = linkedSetOf<String>()
        val depSeenLower = hashSetOf<String>()
        val reqDepUids = linkedSetOf<String>()
        val reqDepSeenLower = hashSetOf<String>()
        val allUids = linkedSetOf<String>()
        val uidSeenLower = hashSetOf<String>()
        val uniqueIdSubdirs = linkedMapOf<String, String>()
        var hasContentJson = false
        var contentHasZh = false
        var contentHasTextKeys = false
        var hasDll = false
        var configRelPath = ""
        var contentJsonRelPath = ""
        var hasConfigSchema = false
        var hasConfigBackup = false
        var extraJsonChecked = 0

        val modRootPrefix = modDir.absolutePath.trimEnd(File.separatorChar) + File.separator
        val zhCodeSet = setOf(
            "zh", "zh-cn", "zh_cn", "zh-tw", "zh_tw", "zh-hk", "zh_hk",
            "zh-hans", "zh_hans", "zh-hant", "zh_hant", "cn", "chs", "cht", "chinese"
        )
        val textKeyRegex = Regex(
            "(Characters/Dialogue|Data/Events|Strings/|Data/mail|Data/Quests|" +
                "Data/ObjectInformation|Data/Objects|Data/Festivals|Data/EngagementDialogue|" +
                "\"DisplayName\"|\"Description\")",
            RegexOption.IGNORE_CASE
        )
        val cnCharRegex = Regex("[\\u4e00-\\u9fa5]")
        val zhLangCondRegex = Regex("\"Language\"\\s*:\\s*\"zh\"", RegexOption.IGNORE_CASE)
        val hasModRegex = Regex("\"HasMod\"\\s*:\\s*\"([^\"]+)\"", RegexOption.IGNORE_CASE)
        val configSchemaRegex = Regex("\"ConfigSchema\"\\s*:\\s*\\{[^}]*\"", RegexOption.IGNORE_CASE)

        fun relOf(f: File): String = f.absolutePath.removePrefix(modRootPrefix).replace("\\", "/")

        fun addDepUid(raw: String?, required: Boolean = false) {
            if (raw.isNullOrBlank()) return
            for (part in raw.split(",")) {
                val u = part.trim()
                if (u.isNotEmpty() && !u.contains(" ") && u.contains(".")) {
                    val lower = u.lowercase()
                    if (depSeenLower.add(lower)) {
                        depUids.add(u)
                    }
                    if (required && reqDepSeenLower.add(lower)) {
                        reqDepUids.add(u)
                    }
                }
            }
        }

        fun addSelfUid(raw: String?, subdirRel: String = "") {
            val u = raw?.trim() ?: return
            if (u.isEmpty()) return
            val lower = u.lowercase()
            if (uidSeenLower.add(lower)) {
                allUids.add(u)
            }
            if (!uniqueIdSubdirs.containsKey(lower)) {
                uniqueIdSubdirs[lower] = subdirRel
            }
        }

        fun readHeadAndTailText(file: File, chunkBytes: Int): String {
            return try {
                java.io.RandomAccessFile(file, "r").use { raf ->
                    val len = raf.length()
                    if (len <= 0L) return ""
                    val headLen = minOf(len, chunkBytes.toLong()).toInt()
                    val headBuf = ByteArray(headLen)
                    raf.readFully(headBuf)
                    val head = String(headBuf, Charsets.UTF_8)
                    if (len <= chunkBytes.toLong()) return head
                    val tailOffset = if (len > chunkBytes.toLong() * 2L) len - chunkBytes.toLong() else chunkBytes.toLong()
                    val tailLen = minOf(len - tailOffset, chunkBytes.toLong()).toInt()
                    if (tailLen <= 0) return head
                    raf.seek(tailOffset)
                    val tailBuf = ByteArray(tailLen)
                    raf.readFully(tailBuf)
                    head + "\n" + String(tailBuf, Charsets.UTF_8)
                }
            } catch (_: Exception) {
                ""
            }
        }

        fun sampleContainsChinese(file: File, chunkBytes: Int, minChars: Int): Boolean {
            val sample = readHeadAndTailText(file, chunkBytes)
            if (sample.isEmpty()) return false
            val cnCount = cnCharRegex.findAll(sample).take(minChars).count()
            return cnCount >= minChars || zhLangCondRegex.containsMatchIn(sample)
        }

        fun walk(dir: File, depth: Int) {
            if (depth > 5) return
            for (item in dir.listFiles() ?: emptyArray()) {
                val lower = item.name.lowercase()
                if (item.isDirectory) {
                    if (lower == "i18n") {
                        hasI18n = true
                        for (f in item.listFiles() ?: emptyArray()) {
                            if (f.isFile) {
                                val fLower = f.name.lowercase()
                                if (fLower == ".stardewnw_zh_gen") {
                                    hasGeneratedZhI18n = true
                                } else if (fLower.endsWith(".json")) {
                                    val code = f.nameWithoutExtension.lowercase()
                                    i18nLangs.add(code)
                                    if (zhCodeSet.contains(code)) hasZhI18n = true
                                    if (code == "default" ||
                                        code == "en" ||
                                        code == "en-us" ||
                                        code == "en_us" ||
                                        code == "en-gb" ||
                                        code == "english") {
                                        if (code == "default" || i18nDefaultRelPath.isEmpty()) {
                                            i18nDefaultRelPath = relOf(f)
                                        }
                                        // 兼容直接覆盖 i18n/default.json 的社区汉化补丁：首尾双头抽样检查是否已变中文
                                        if (!defaultI18nHasZh && sampleContainsChinese(f, 32768, 4)) {
                                            defaultI18nHasZh = true
                                        }
                                    }
                                }
                            }
                        }
                    } else if (depth < 4 && !lower.startsWith(".")) {
                        walk(item, depth + 1)
                    }
                } else if (item.isFile) {
                    if (lower == "manifest.json" && depth <= 4) {
                        if (depth <= 1 && manifestRelPath.isEmpty()) {
                            manifestRelPath = relOf(item)
                            if (File(item.absolutePath + ".stardewnw_orig").exists()) {
                                hasManifestBackup = true
                            }
                        }
                        val mObj = parseManifest(item)
                        if (mObj != null) {
                            fun optStringCi(o: JSONObject, key: String): String {
                                if (o.has(key)) return o.optString(key, "")
                                val it = o.keys()
                                while (it.hasNext()) {
                                    val k = it.next()
                                    if (k.equals(key, ignoreCase = true)) return o.optString(k, "")
                                }
                                return ""
                            }

                            fun optObjCi(o: JSONObject, key: String): JSONObject? {
                                if (o.has(key)) return o.optJSONObject(key)
                                val it = o.keys()
                                while (it.hasNext()) {
                                    val k = it.next()
                                    if (k.equals(key, ignoreCase = true)) return o.optJSONObject(k)
                                }
                                return null
                            }

                            fun optArrCi(o: JSONObject, key: String): JSONArray? {
                                if (o.has(key)) return o.optJSONArray(key)
                                val it = o.keys()
                                while (it.hasNext()) {
                                    val k = it.next()
                                    if (k.equals(key, ignoreCase = true)) return o.optJSONArray(k)
                                }
                                return null
                            }

                            fun isRequiredDep(d: JSONObject): Boolean {
                                val it = d.keys()
                                while (it.hasNext()) {
                                    val k = it.next()
                                    if (k.equals("IsRequired", ignoreCase = true)) {
                                        val v = d.opt(k)
                                        return when (v) {
                                            is Boolean -> v
                                            is String -> !v.trim().equals("false", ignoreCase = true)
                                            else -> true
                                        }
                                    }
                                }
                                return true
                            }

                            val manifestRel = relOf(item)
                            val slashIdx = manifestRel.lastIndexOf('/')
                            val subdirRel = if (slashIdx > 0) manifestRel.substring(0, slashIdx) else ""
                            addSelfUid(optStringCi(mObj, "UniqueID"), subdirRel)
                            optObjCi(mObj, "ContentPackFor")?.let {
                                addDepUid(optStringCi(it, "UniqueID"), required = true)
                            }
                            val deps = optArrCi(mObj, "Dependencies")
                            if (deps != null) {
                                for (i in 0 until deps.length()) {
                                    deps.optJSONObject(i)?.let { d ->
                                        addDepUid(optStringCi(d, "UniqueID"), required = isRequiredDep(d))
                                    }
                                }
                            }
                        }
                    } else if (lower.endsWith(".dll")) {
                        hasDll = true
                    } else if (lower == "config.json" && depth <= 2) {
                        if (configRelPath.isEmpty() || depth == 0) {
                            configRelPath = relOf(item)
                            if (File(item.absolutePath + ".stardewnw_orig").exists()) {
                                hasConfigBackup = true
                            }
                        }
                    } else if (lower == "content.json") {
                        hasContentJson = true
                        if (depth <= 2 && (contentJsonRelPath.isEmpty() || depth == 0)) {
                            contentJsonRelPath = relOf(item)
                        }
                        val sample = readHeadAndTailText(item, 65536)
                        if (sample.isNotEmpty()) {
                            val cnCount = cnCharRegex.findAll(sample).take(4).count()
                            if (cnCount >= 4 || zhLangCondRegex.containsMatchIn(sample)) {
                                contentHasZh = true
                            }
                            if (textKeyRegex.containsMatchIn(sample)) {
                                contentHasTextKeys = true
                            }
                            if (!hasConfigSchema && depth <= 2 && configSchemaRegex.containsMatchIn(sample)) {
                                hasConfigSchema = true
                            }
                            for (m in hasModRegex.findAll(sample)) {
                                addDepUid(m.groupValues[1])
                            }
                        }
                    } else if (lower.endsWith(".json") &&
                        lower != "manifest.json" &&
                        lower != "config.json" &&
                        !contentHasZh &&
                        extraJsonChecked < 32
                    ) {
                        // 兼容覆盖式汉化直接改了 assets/*.json 或 data/*.json 的场景
                        extraJsonChecked++
                        if (sampleContainsChinese(item, 16384, 4)) {
                            contentHasZh = true
                        }
                    }
                }
            }
        }

        walk(modDir, 0)
        outObj.put("hasI18nFolder", hasI18n)
        outObj.put("hasChineseI18n", hasZhI18n)
        outObj.put("defaultI18nHasChinese", defaultI18nHasZh)
        outObj.put("hasGeneratedZhI18n", hasGeneratedZhI18n)
        outObj.put("i18nDefaultRelPath", i18nDefaultRelPath)
        outObj.put("manifestRelPath", manifestRelPath)
        outObj.put("hasManifestBackup", hasManifestBackup)
        val langArr = JSONArray()
        for (l in i18nLangs) langArr.put(l)
        outObj.put("i18nLanguages", langArr)
        val depArr = JSONArray()
        for (u in depUids) depArr.put(u)
        outObj.put("dependencyUniqueIds", depArr)
        val reqDepArr = JSONArray()
        for (u in reqDepUids) reqDepArr.put(u)
        outObj.put("requiredDependencyUniqueIds", reqDepArr)
        val allUidArr = JSONArray()
        for (u in allUids) allUidArr.put(u)
        outObj.put("allUniqueIds", allUidArr)
        val uidSubdirsObj = JSONObject()
        for ((k, v) in uniqueIdSubdirs) uidSubdirsObj.put(k, v)
        outObj.put("uniqueIdSubdirs", uidSubdirsObj)
        outObj.put("hasContentJson", hasContentJson)
        outObj.put("contentHasChinese", contentHasZh)
        outObj.put("contentHasTextKeys", contentHasTextKeys)
        outObj.put("hasDll", hasDll)
        outObj.put("configRelPath", configRelPath)
        outObj.put("contentJsonRelPath", contentJsonRelPath)
        outObj.put("hasConfigSchema", hasConfigSchema)
        outObj.put("hasConfigBackup", hasConfigBackup)
    }

    /**
     * 通过 Shizuku 特权通道读取手机端 SMAPI 最新运行/崩溃日志（SMAPI-latest.txt / SMAPI-crash.txt）。
     * 对超大日志自动截断保留头 160KB + 尾 320KB，确保绝不超出 Android Binder IPC 事务大小限制。
     */
    override fun readSmapiErrorLog(modsDirPath: String?): String {
        val candidates = linkedSetOf<File>()
        if (!modsDirPath.isNullOrBlank()) {
            val modsDir = File(modsDirPath)
            val parent = modsDir.parentFile
            if (parent != null) {
                candidates.add(File(parent, "ErrorLogs/SMAPI-latest.txt"))
                candidates.add(File(parent, "ErrorLogs/SMAPI-crash.txt"))
                candidates.add(File(parent, "SMAPI-latest.txt"))
            }
        }
        val commonDirs = listOf(
            "/storage/emulated/0/Android/data/abc.smapi.gameloader/files/ErrorLogs",
            "/storage/emulated/0/Android/data/com.zane.stardewvalley/files/ErrorLogs",
            "/storage/emulated/0/StardewValley/ErrorLogs",
            "/storage/emulated/0/SMAPI Installer/ErrorLogs"
        )
        for (d in commonDirs) {
            candidates.add(File(d, "SMAPI-latest.txt"))
            candidates.add(File(d, "SMAPI-crash.txt"))
        }

        val existing = candidates.filter { it.exists() && it.isFile && it.length() > 0L }
        val target = existing.maxByOrNull { it.lastModified() }
        val out = JSONObject()
        if (target == null) {
            out.put("found", false)
            out.put("path", "")
            out.put("content", "")
            return out.toString()
        }

        val content = try {
            val maxHead = 160 * 1024
            val maxTail = 320 * 1024
            val len = target.length()
            if (len <= (maxHead + maxTail).toLong()) {
                target.readText(Charsets.UTF_8)
            } else {
                java.io.RandomAccessFile(target, "r").use { raf ->
                    val headBuf = ByteArray(maxHead)
                    raf.readFully(headBuf)
                    raf.seek(len - maxTail.toLong())
                    val tailBuf = ByteArray(maxTail)
                    raf.readFully(tailBuf)
                    String(headBuf, Charsets.UTF_8) +
                        "\n... [日志过长，已自动保留开头模组清单与末尾崩溃红字] ...\n" +
                        String(tailBuf, Charsets.UTF_8)
                }
            }
        } catch (e: Exception) {
            out.put("found", false)
            out.put("error", e.message ?: e.toString())
            out.put("path", target.absolutePath)
            out.put("content", "")
            return out.toString()
        }

        out.put("found", true)
        out.put("path", target.absolutePath)
        out.put("lastModifiedMs", target.lastModified())
        out.put("content", content)
        return out.toString()
    }
}
