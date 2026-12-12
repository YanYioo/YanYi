package org.localsend.localsend_app

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

class ChatShareProvider : FileProvider()

object ChatShare {
    private val io = Executors.newSingleThreadExecutor()

    private fun fileUri(activity: Activity, path: String): Uri {
        if (path.startsWith("content://")) {
            val uri = Uri.parse(path)
            activity.contentResolver.openFileDescriptor(uri, "r")?.close() ?: error("未找到文件")
            return uri
        }
        val file = File(path)
        require(file.isAbsolute && file.isFile && file.canRead()) { "文件不可用" }
        // Only expose a copy of the selected attachment, never the whole downloads directory.
        val root = File(activity.cacheDir, "chat-share")
        val expiry = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
        root.listFiles()?.filter { it.lastModified() < expiry }?.forEach { it.deleteRecursively() }
        val folder = File(root, UUID.randomUUID().toString())
        check(folder.mkdirs())
        try {
            val copy = file.copyTo(File(folder, file.name))
            return FileProvider.getUriForFile(activity, activity.packageName + ".chatshare", copy)
        } catch (e: Exception) {
            folder.deleteRecursively()
            throw e
        }
    }

    fun send(activity: Activity, call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val text = call.argument<String>("text")
        io.execute {
            val intent = try {
                Intent(Intent.ACTION_SEND).apply {
                    if (path != null) {
                        val uri = fileUri(activity, path)
                        type = activity.contentResolver.getType(uri) ?: "*/*"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        clipData = ClipData.newRawUri("附件", uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    } else {
                        require(!text.isNullOrEmpty())
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TEXT, text)
                    }
                }
            } catch (e: Exception) {
                activity.runOnUiThread { result.error("SHARE", "请检查文件读取权限、剩余空间或消息内容", null) }
                return@execute
            }
            activity.runOnUiThread {
                try {
                    check(!activity.isFinishing && !activity.isDestroyed)
                    activity.startActivity(Intent.createChooser(intent, "转发到其他应用"))
                    result.success(null)
                } catch (e: Exception) {
                    result.error("SHARE", "无法打开分享面板，请检查内容大小和可用应用", null)
                }
            }
        }
    }
}
