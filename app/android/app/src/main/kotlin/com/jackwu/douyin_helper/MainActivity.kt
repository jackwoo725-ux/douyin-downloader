package com.jackwu.douyin_helper

import android.Manifest
import android.content.ContentValues
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val permissionRequestCode = 4801
    private var pendingSave: (() -> Unit)? = null
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "douyin_helper/media_store")
            .setMethodCallHandler { call, result ->
                if (call.method == "saveFile") {
                    val path = call.argument<String>("path")
                    val name = call.argument<String>("name")
                    val mime = call.argument<String>("mime")
                    if (path == null || name == null || mime == null) {
                        result.error("BAD_ARGS", "缺少 path/name/mime 参数", null)
                    } else {
                        saveFile(path, name, mime, result)
                    }
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun saveFile(path: String, name: String, mime: String, result: MethodChannel.Result) {
        // Android 10（API 29）起 MediaStore 写公共媒体库不需要权限；更早版本需要 WRITE_EXTERNAL_STORAGE
        if (Build.VERSION.SDK_INT in Build.VERSION_CODES.M until Build.VERSION_CODES.Q &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED
        ) {
            pendingSave = { doSave(path, name, mime, result) }
            pendingResult = result
            requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), permissionRequestCode)
            return
        }
        doSave(path, name, mime, result)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != permissionRequestCode) return
        val save = pendingSave
        val result = pendingResult
        pendingSave = null
        pendingResult = null
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            save?.invoke()
        } else {
            result?.error("PERMISSION_DENIED", "需要存储权限才能保存到相册", null)
        }
    }

    private fun doSave(path: String, name: String, mime: String, result: MethodChannel.Result) {
        try {
            val src = File(path)
            val subDir = "抖音下载助手"
            val topDir = when {
                mime.startsWith("video/") -> Environment.DIRECTORY_MOVIES
                mime.startsWith("image/") -> Environment.DIRECTORY_PICTURES
                mime.startsWith("audio/") -> Environment.DIRECTORY_MUSIC
                else -> Environment.DIRECTORY_DOWNLOADS
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val collection: Uri = when {
                    mime.startsWith("video/") -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                    mime.startsWith("image/") -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                    mime.startsWith("audio/") -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
                    else -> MediaStore.Downloads.EXTERNAL_CONTENT_URI
                }
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                    put(MediaStore.MediaColumns.MIME_TYPE, mime)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, "$topDir/$subDir")
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
                val uri = contentResolver.insert(collection, values)
                    ?: throw IllegalStateException("系统媒体库拒绝写入")
                contentResolver.openOutputStream(uri).use { out ->
                    src.inputStream().use { it.copyTo(out!!) }
                }
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
            } else {
                @Suppress("DEPRECATION")
                val dir = File(Environment.getExternalStoragePublicDirectory(topDir), subDir)
                dir.mkdirs()
                val dest = File(dir, name)
                src.copyTo(dest, overwrite = true)
                MediaScannerConnection.scanFile(this, arrayOf(dest.absolutePath), arrayOf(mime), null)
            }
            result.success("$topDir/$subDir")
        } catch (e: Exception) {
            result.error("SAVE_FAILED", e.message ?: "保存失败", null)
        }
    }
}
