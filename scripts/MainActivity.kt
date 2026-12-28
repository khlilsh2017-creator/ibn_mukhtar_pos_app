__PACKAGE_LINE__

import android.content.ContentValues
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.ibnalmukhtar.pos/gallery"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "saveImage" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name") ?: ("invoice_" + System.currentTimeMillis() + ".png")
                    val album = call.argument<String>("album") ?: "LamasatInvoices"
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("INVALID_BYTES", "Empty image bytes", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val savedPath = savePngToGallery(bytes, name, album)
                        result.success(savedPath)
                    } catch (e: Exception) {
                        result.error("SAVE_FAILED", e.message ?: "Failed to save image", null)
                    }
                }
                "savePdf" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name") ?: ("invoice_" + System.currentTimeMillis() + ".pdf")
                    val folder = call.argument<String>("folder") ?: "LamasatInvoices"
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("INVALID_BYTES", "Empty PDF bytes", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val savedPath = savePdfToDownloads(bytes, name, folder)
                        result.success(savedPath)
                    } catch (e: Exception) {
                        result.error("SAVE_PDF_FAILED", e.message ?: "Failed to save PDF", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun savePngToGallery(bytes: ByteArray, fileName: String, album: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = applicationContext.contentResolver
            val contentValues = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, fileName)
                put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/" + album)
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, contentValues)
                ?: throw IllegalStateException("MediaStore insert returned null")
            resolver.openOutputStream(uri)?.use { out ->
                out.write(bytes)
                out.flush()
            } ?: throw IllegalStateException("Unable to open MediaStore output stream")
            contentValues.clear()
            contentValues.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(uri, contentValues, null, null)
            return "Pictures/$album/$fileName"
        } else {
            val picturesDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
            val albumDir = File(picturesDir, album)
            if (!albumDir.exists()) albumDir.mkdirs()
            val outFile = File(albumDir, fileName)
            FileOutputStream(outFile).use { out ->
                out.write(bytes)
                out.flush()
            }
            MediaScannerConnection.scanFile(applicationContext, arrayOf(outFile.absolutePath), arrayOf("image/png"), null)
            return outFile.absolutePath
        }
    }

    private fun savePdfToDownloads(bytes: ByteArray, fileName: String, folder: String): String {
        val safeName = if (fileName.lowercase().endsWith(".pdf")) fileName else "$fileName.pdf"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = applicationContext.contentResolver
            val contentValues = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                put(MediaStore.Downloads.MIME_TYPE, "application/pdf")
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/" + folder)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, contentValues)
                ?: throw IllegalStateException("MediaStore Downloads insert returned null")
            resolver.openOutputStream(uri)?.use { out ->
                out.write(bytes)
                out.flush()
            } ?: throw IllegalStateException("Unable to open MediaStore Downloads output stream")
            contentValues.clear()
            contentValues.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, contentValues, null, null)
            return "Download/$folder/$safeName"
        } else {
            val downloadsDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            val targetDir = File(downloadsDir, folder)
            if (!targetDir.exists()) targetDir.mkdirs()
            val outFile = File(targetDir, safeName)
            FileOutputStream(outFile).use { out ->
                out.write(bytes)
                out.flush()
            }
            MediaScannerConnection.scanFile(applicationContext, arrayOf(outFile.absolutePath), arrayOf("application/pdf"), null)
            return outFile.absolutePath
        }
    }
}
