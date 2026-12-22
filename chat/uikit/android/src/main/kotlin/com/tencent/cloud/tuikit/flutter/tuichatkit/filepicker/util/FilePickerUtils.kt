package com.tencent.cloud.tuikit.flutter.tuichatkit.filepicker.util
import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

object FilePickerUtils {
    
    fun getFileName(context: Context, uri: Uri): String? {
        var result: String? = null
        
        if (uri.scheme == ContentResolver.SCHEME_CONTENT) {
            context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex != -1) {
                        result = cursor.getString(nameIndex)
                    }
                }
            }
        }
        
        if (result == null) {
            result = uri.path
            val cut = result?.lastIndexOf('/')
            if (cut != -1 && cut != null) {
                result = result?.substring(cut + 1)
            }
        }
        
        return result
    }
    
    fun getFileSize(context: Context, uri: Uri): Long {
        var fileSize = -1L
        
        if (uri.scheme == ContentResolver.SCHEME_CONTENT) {
            context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIndex != -1) {
                        fileSize = cursor.getLong(sizeIndex)
                    }
                }
            }
        }
        
        if (fileSize == -1L) {
            try {
                context.contentResolver.openInputStream(uri)?.use { inputStream ->
                    fileSize = inputStream.available().toLong()
                }
            } catch (e: IOException) {
                e.printStackTrace()
            }
        }
        
        return fileSize
    }
    
    fun getMimeType(context: Context, uri: Uri): String? {
        var mimeType: String? = context.contentResolver.getType(uri)
        
        if (mimeType == null) {
            val extension = MimeTypeMap.getFileExtensionFromUrl(uri.toString())
            if (extension != null) {
                mimeType = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension.lowercase())
            }
        }
        
        return mimeType
    }
    
    /** 在调用方的 IO 协程中分块复制；读取失败或取消时只删除本次创建的副本。 */
    suspend fun copyFileToAppDir(context: Context, uri: Uri, fileName: String): File {
        require(fileName.isNotBlank() && '/' !in fileName)
        val targetDir = File(context.filesDir, "files")
        check(targetDir.mkdirs() || targetDir.isDirectory)
        val targetFile = File.createTempFile("oa_", "_$fileName", targetDir)
        var complete = false
        try {
            checkNotNull(context.contentResolver.openInputStream(uri)).use { inputStream ->
                FileOutputStream(targetFile).use { outputStream ->
                    // 限制单次读写为 64 KiB，使大文件复制也能及时响应返回操作。
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val read = inputStream.read(buffer)
                        if (read < 0) break
                        outputStream.write(buffer, 0, read)
                    }
                }
            }
            complete = true
            return targetFile
        } finally {
            if (!complete) targetFile.delete()
        }
    }
    
    fun formatFileSize(size: Long): String {
        if (size <= 0) return "0 B"
        val units = arrayOf("B", "KB", "MB", "GB", "TB")
        val digitGroups = (Math.log10(size.toDouble()) / Math.log10(1024.0)).toInt()
        return String.format("%.1f %s", size / Math.pow(1024.0, digitGroups.toDouble()), units[digitGroups])
    }
}
