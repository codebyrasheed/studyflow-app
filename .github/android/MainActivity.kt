package com.studyflow.study_flow

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.database.ContentObserver
import android.net.Uri
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.ArrayDeque
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val METHOD_CHANNEL = "studyflow/pdf_storage"
        private const val EXCEL_METHOD_CHANNEL = "studyflow/excel_reader_storage"
        private const val EVENT_CHANNEL = "studyflow/pdf_storage_changes"
        private const val INCOMING_PDF_EVENT_CHANNEL = "studyflow/incoming_pdfs"
        private const val INCOMING_EXCEL_EVENT_CHANNEL = "studyflow/incoming_excel"
        private const val PICK_FOLDER_REQUEST = 7453
        private const val PICK_EXCEL_FOLDER_REQUEST = 7454
        private const val PICK_EXCEL_FILE_REQUEST = 7455
        private const val XLSX_MIME_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        private const val FOLDER_PREFS = "studyflow_pdf_storage"
        private const val FOLDER_URIS = "selected_folder_uris"
        private const val TAG = "StudyFlowPdfStorage"
        private const val MAX_DISCOVERED_PDFS = 50000
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val incomingPdfWorker = Executors.newSingleThreadExecutor()
    private val incomingExcelWorker = Executors.newSingleThreadExecutor()
    private var pendingFolderResult: MethodChannel.Result? = null
    private var pendingExcelFolderResult: MethodChannel.Result? = null
    private var pendingExcelFileResult: MethodChannel.Result? = null
    private var eventSink: EventChannel.EventSink? = null
    private val pdfObservers = mutableListOf<ContentObserver>()
    // Accessed only on the serialized storage worker.
    private val pdfCacheLeaseCounts = HashMap<String, Int>()
    private val incomingPdfLock = Any()
    private val incomingExcelLock = Any()
    private val pendingIncomingPdfs = ArrayList<Map<String, Any?>>()
    private var incomingPdfEventSink: EventChannel.EventSink? = null
    private var incomingPdfSequence = 0L
    private val pendingIncomingExcel = ArrayList<Map<String, Any?>>()
    private var incomingExcelEventSink: EventChannel.EventSink? = null
    private var incomingExcelSequence = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        queueIncomingPdf(intent)
        queueIncomingExcel(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        queueIncomingPdf(intent)
        queueIncomingExcel(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickPdfFolder" -> pickPdfFolder(result)
                    "listPdfFolders" -> runWorker(result) { listPdfFolders() }
                    "removePdfFolder" -> {
                        val uri = call.argument<String>("uri")
                        if (uri == null) {
                            result.error("invalid_uri", "Folder URI is missing.", null)
                        } else {
                            runWorker(result) { removePdfFolder(uri) }
                        }
                    }
                    "scanMediaStore" -> runWorker(result) { scanMediaStore() }
                    "scanSelectedFolders" -> runWorker(result) { scanSelectedFolders() }
                    "consumePendingIncomingPdfs" -> result.success(takePendingIncomingPdfs())
                    "retainPdfCache" -> {
                        val uri = call.argument<String>("uri")
                        val modified = call.argument<Number>("modified")?.toLong() ?: 0L
                        if (uri == null) result.error("invalid_uri", "PDF URI is missing.", null)
                        else runWorker(result) { retainPdfCache(uri, modified) }
                    }
                    "releasePdfCache" -> {
                        val uri = call.argument<String>("uri")
                        val modified = call.argument<Number>("modified")?.toLong() ?: 0L
                        if (uri == null) result.error("invalid_uri", "PDF URI is missing.", null)
                        else runWorker(result) { releasePdfCache(uri, modified) }
                    }
                    "readPdfRange" -> {
                        val uri = call.argument<String>("uri")
                        val position = call.argument<Number>("position")?.toLong()
                        val length = call.argument<Number>("length")?.toInt()
                        val expectedSize = call.argument<Number>("fileSize")?.toLong() ?: -1L
                        val modified = call.argument<Number>("modified")?.toLong() ?: 0L
                        if (uri == null || position == null || length == null || position < 0 || length < 0) {
                            result.error("invalid_range", "PDF byte range is invalid.", null)
                        } else {
                            runWorker(result) {
                                readPdfRange(uri, position, length, expectedSize, modified)
                            }
                        }
                    }
                    "getPdfSize" -> {
                        val uri = call.argument<String>("uri")
                        val modified = call.argument<Number>("modified")?.toLong() ?: 0L
                        if (uri == null) result.error("invalid_uri", "PDF URI is missing.", null)
                        else runWorker(result) { getPdfSize(uri, modified) }
                    }
                    "renamePdf" -> {
                        val uri = call.argument<String>("uri")
                        val name = call.argument<String>("name")
                        if (uri == null || name == null) {
                            result.error("invalid_arguments", "PDF URI or name is missing.", null)
                        } else {
                            runWorker(result) { renamePdf(uri, name) }
                        }
                    }
                    "deletePdf" -> {
                        val uri = call.argument<String>("uri")
                        if (uri == null) result.error("invalid_uri", "PDF URI is missing.", null)
                        else runWorker(result) { deletePdf(uri) }
                    }
                    "sharePdf" -> {
                        val uri = call.argument<String>("uri")
                        if (uri == null) result.error("invalid_uri", "PDF URI is missing.", null)
                        else sharePdf(uri, result)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, EXCEL_METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickExcelFolder" -> pickExcelFolder(result)
                    "pickExcelFile" -> pickExcelFile(result)
                    "readExcelDocument" -> {
                        val uri = call.argument<String>("uri")
                        if (uri == null) result.error("invalid_uri", "Document URI is missing.", null)
                        else runWorker(result) { readExcelDocument(uri) }
                    }
                    "renameExcelDocument" -> {
                        val uri = call.argument<String>("uri")
                        val name = call.argument<String>("name")
                        if (uri == null || name == null) {
                            result.error("invalid_arguments", "Workbook URI or name is missing.", null)
                        } else {
                            runWorker(result) { renameExcelDocument(uri, name) }
                        }
                    }
                    "deleteExcelDocument" -> {
                        val uri = call.argument<String>("uri")
                        if (uri == null) result.error("invalid_uri", "Workbook URI is missing.", null)
                        else runWorker(result) { deleteExcelDocument(uri) }
                    }
                    "shareExcelDocument" -> {
                        val uri = call.argument<String>("uri")
                        val name = call.argument<String>("name") ?: "Workbook.xlsx"
                        if (uri == null) result.error("invalid_uri", "Workbook URI is missing.", null)
                        else shareExcelDocument(uri, name, result)
                    }
                    "scanExcelMediaStore" -> runWorker(result) { scanExcelMediaStore() }
                    "scanExcelSelectedFolders" -> {
                        val uris = call.argument<List<String>>("uris") ?: emptyList()
                        runWorker(result) { scanExcelSelectedFolders(uris) }
                    }
                    "consumePendingIncomingExcel" -> result.success(takePendingIncomingExcel())
                    "hasExcelFolderAccess" -> {
                        val value = call.argument<String>("uri")
                        if (value == null) result.error("invalid_uri", "Folder URI is missing.", null)
                        else result.success(hasExcelFolderAccess(value))
                    }
                    "releaseExcelFolderAccess" -> {
                        val value = call.argument<String>("uri")
                        if (value == null) result.error("invalid_uri", "Folder URI is missing.", null)
                        else result.success(releaseExcelFolderAccess(value))
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    refreshPdfObservers()
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                    clearPdfObservers()
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, INCOMING_PDF_EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    synchronized(incomingPdfLock) { incomingPdfEventSink = events }
                }

                override fun onCancel(arguments: Any?) {
                    synchronized(incomingPdfLock) { incomingPdfEventSink = null }
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, INCOMING_EXCEL_EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    synchronized(incomingExcelLock) { incomingExcelEventSink = events }
                }

                override fun onCancel(arguments: Any?) {
                    synchronized(incomingExcelLock) { incomingExcelEventSink = null }
                }
            })
    }

    private fun queueIncomingPdf(intent: Intent?) {
        val incomingIntent = intent ?: return
        if (incomingIntent.action != Intent.ACTION_VIEW &&
            incomingIntent.action != Intent.ACTION_SEND
        ) return
        val incomingType = incomingIntent.type
        val uri = try {
            extractIncomingUri(incomingIntent)
        } catch (error: Exception) {
            Log.i(TAG, "Couldn't read incoming document URIs", error)
            null
        }
        val sequence = nextIncomingSequence()
        incomingPdfWorker.execute {
            val payload = try {
                if (uri == null) throw IOException("No document was provided.")
                inspectIncomingPdf(uri, incomingType, sequence)
            } catch (error: Exception) {
                Log.i(TAG, "Rejected an incoming PDF", error)
                incomingPdfError(sequence)
            }
            publishIncomingPdf(payload)
        }
    }

    private fun nextIncomingSequence(): Long =
        synchronized(incomingPdfLock) { ++incomingPdfSequence }

    private fun incomingPdfError(
        sequence: Long,
        message: String = "Couldn't open this PDF. Check that the file is valid and accessible.",
    ): Map<String, Any?> = mapOf(
        "requestId" to "incoming-$sequence",
        "sequence" to sequence,
        "error" to message,
    )

    private fun extractIncomingUri(intent: Intent): Uri? {
        if (intent.action == Intent.ACTION_VIEW) return intent.data
        val clipUri = intent.clipData?.let { clip ->
            if (clip.itemCount > 0) clip.getItemAt(0).uri else null
        }
        return sharedStreamUri(intent) ?: intent.data ?: clipUri
    }

    @Suppress("DEPRECATION")
    private fun sharedStreamUri(intent: Intent): Uri? =
        intent.getParcelableExtra<android.os.Parcelable>(Intent.EXTRA_STREAM) as? Uri

    private fun publishIncomingPdf(payload: Map<String, Any?>) {
        val sink = synchronized(incomingPdfLock) {
            val current = incomingPdfEventSink
            if (current == null) pendingIncomingPdfs.add(payload)
            current
        } ?: return

        runOnUiThread {
            val activeSink = synchronized(incomingPdfLock) {
                if (incomingPdfEventSink === sink) sink else {
                    pendingIncomingPdfs.add(payload)
                    null
                }
            }
            activeSink?.success(payload)
        }
    }

    private fun takePendingIncomingPdfs(): List<Map<String, Any?>> =
        synchronized(incomingPdfLock) {
            val pending = pendingIncomingPdfs.toList()
            pendingIncomingPdfs.clear()
            pending
        }

    private fun queueIncomingExcel(intent: Intent?) {
        val incomingIntent = intent ?: return
        if (incomingIntent.action != Intent.ACTION_VIEW) return
        val uri = try {
            incomingIntent.data ?: incomingIntent.clipData?.let { clip ->
                if (clip.itemCount > 0) clip.getItemAt(0).uri else null
            }
        } catch (error: Exception) {
            Log.i(TAG, "Couldn't read incoming Excel document URI", error)
            null
        }
        val sequence = synchronized(incomingExcelLock) { ++incomingExcelSequence }
        val flags = incomingIntent.flags
        val incomingType = incomingIntent.type
        incomingExcelWorker.execute {
            val payload = try {
                if (uri == null) throw IOException("No workbook document was provided.")
                if (!isPotentialExcelDocument(uri, incomingType)) return@execute
                inspectIncomingExcel(uri, incomingType, flags, sequence)
            } catch (error: Exception) {
                Log.i(TAG, "Rejected an incoming Excel document", error)
                incomingExcelError(sequence)
            }
            publishIncomingExcel(payload)
        }
    }

    private fun isPotentialExcelDocument(uri: Uri, incomingType: String?): Boolean {
        if (incomingType.equals(XLSX_MIME_TYPE, ignoreCase = true)) return true
        val name = try {
            queryIncomingMetadata(uri).first
        } catch (_: Exception) {
            null
        }
        // Some providers return application/octet-stream or no MIME type for
        // real .xlsx documents. Trust the display name only as a candidate;
        // Flutter still validates the actual workbook bytes before opening.
        return name?.endsWith(".xlsx", ignoreCase = true) == true
    }

    private fun incomingExcelError(
        sequence: Long,
        message: String = "Couldn't open this workbook. Check that it is valid and accessible.",
    ): Map<String, Any?> = mapOf(
        "requestId" to "incoming-excel-$sequence",
        "sequence" to sequence,
        "error" to message,
    )

    private fun inspectIncomingExcel(
        uri: Uri,
        incomingType: String?,
        intentFlags: Int,
        sequence: Long,
    ): Map<String, Any?> {
        val scheme = uri.scheme?.lowercase()
        if (scheme != "content" && scheme != "file") {
            throw IOException("The workbook URI uses an unsupported location.")
        }
        if (scheme == "content" && uri.authority.isNullOrBlank()) {
            throw IOException("The workbook URI is invalid.")
        }

        var persisted = false
        if (scheme == "content") {
            val readFlag = intentFlags and Intent.FLAG_GRANT_READ_URI_PERMISSION
            val persistableFlag = intentFlags and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
            if (readFlag != 0 && persistableFlag != 0) {
                try {
                    contentResolver.takePersistableUriPermission(uri, readFlag)
                } catch (error: Exception) {
                    Log.i(TAG, "The sender's workbook grant could not be persisted", error)
                }
            }
            persisted = contentResolver.persistedUriPermissions.any {
                it.uri == uri && it.isReadPermission
            }
        }

        val file = if (scheme == "file") {
            val canonical = File(uri.path ?: throw IOException("The workbook file URI is invalid.")).canonicalFile
            if (!canonical.isFile || !canonical.canRead()) {
                throw IOException("The workbook file is unavailable.")
            }
            canonical
        } else null

        if (file == null) {
            contentResolver.openInputStream(uri)?.use { input ->
                if (input.read() < 0) throw IOException("The workbook document is empty.")
            } ?: throw IOException("The document provider no longer grants access.")
        }

        val metadata = if (file == null) queryIncomingMetadata(uri) else file.name to file.length()
        val rawName = file?.name ?: metadata.first ?: uri.lastPathSegment
        val safeName = sanitizeIncomingExcelName(rawName)
        val canonicalPath = if (file != null) file.canonicalPath else {
            try {
                if (DocumentsContract.isDocumentUri(this, uri)) {
                    externalStoragePath(DocumentsContract.getDocumentId(uri))
                } else null
            } catch (_: Exception) {
                null
            }
        }
        return mapOf(
            "requestId" to "incoming-excel-$sequence",
            "sequence" to sequence,
            "uri" to uri.toString(),
            "name" to safeName,
            "size" to (metadata.second ?: 0L),
            "modified" to (file?.lastModified() ?: 0L),
            "mimeType" to (incomingType ?: try { contentResolver.getType(uri) } catch (_: Exception) { null }),
            "canonicalPath" to canonicalPath,
            "canReopen" to (persisted || file?.canRead() == true),
        )
    }

    private fun sanitizeIncomingExcelName(value: String?): String {
        var cleaned = value.orEmpty()
            .filter { it >= ' ' && it != '\u007f' && it != '/' && it != '\\' }
            .trim()
            .take(180)
        if (cleaned.isBlank()) cleaned = "Incoming workbook.xlsx"
        if (!cleaned.contains('.') && cleaned != "Incoming workbook.xlsx") cleaned += ".xlsx"
        return cleaned
    }

    private fun publishIncomingExcel(payload: Map<String, Any?>) {
        val sink = synchronized(incomingExcelLock) {
            val current = incomingExcelEventSink
            if (current == null) pendingIncomingExcel.add(payload)
            current
        } ?: return
        runOnUiThread {
            val activeSink = synchronized(incomingExcelLock) {
                if (incomingExcelEventSink === sink) sink else {
                    pendingIncomingExcel.add(payload)
                    null
                }
            }
            activeSink?.success(payload)
        }
    }

    private fun takePendingIncomingExcel(): List<Map<String, Any?>> =
        synchronized(incomingExcelLock) {
            val pending = pendingIncomingExcel.toList()
            pendingIncomingExcel.clear()
            pending
        }

    private fun inspectIncomingPdf(
        uri: Uri,
        incomingType: String?,
        sequence: Long,
    ): Map<String, Any?> {
        val scheme = uri.scheme?.lowercase()
        if (scheme != "content" && scheme != "file") {
            throw IOException("Unsupported document location.")
        }
        if (scheme == "content" && uri.authority.isNullOrBlank()) {
            throw IOException("The document URI is invalid.")
        }

        val file = if (scheme == "file") {
            val canonical = File(uri.path ?: throw IOException("The file URI is invalid.")).canonicalFile
            if (!canonical.isFile || !canonical.canRead()) {
                throw IOException("The file is unavailable.")
            }
            canonical
        } else null

        val header = if (file != null) {
            FileInputStream(file).use { readHeader(it.readBytesUpTo(1024)) }
        } else {
            contentResolver.openInputStream(uri)?.use { readHeader(it.readBytesUpTo(1024)) }
                ?: throw IOException("The document provider returned no readable stream.")
        }
        if (!header) throw IOException("The selected document is not a PDF.")

        val metadata = queryIncomingMetadata(uri)
        val name = sanitizeIncomingName(file?.name ?: metadata.first ?: uri.lastPathSegment)
        val descriptorSize = try {
            contentResolver.openFileDescriptor(uri, "r")?.use { it.statSize }
        } catch (_: Exception) {
            null
        }
        val size = file?.length() ?: metadata.second ?: descriptorSize ?: 0L
        val canonicalPath = if (file != null) file.canonicalPath else {
            try {
                if (DocumentsContract.isDocumentUri(this, uri)) {
                    externalStoragePath(DocumentsContract.getDocumentId(uri))
                } else null
            } catch (_: Exception) {
                null
            }
        }

        return mapOf(
            "requestId" to "incoming-$sequence",
            "sequence" to sequence,
            "uri" to uri.toString(),
            "path" to file?.canonicalPath,
            "canonicalPath" to canonicalPath,
            "name" to name,
            "size" to size,
            "modified" to (file?.lastModified() ?: 0L),
            "mimeType" to (incomingType ?: try {
                contentResolver.getType(uri)
            } catch (_: Exception) {
                null
            }),
        )
    }

    private fun queryIncomingMetadata(uri: Uri): Pair<String?, Long?> {
        return try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null to null
                val nameColumn = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeColumn = cursor.getColumnIndex(OpenableColumns.SIZE)
                val name = if (nameColumn >= 0 && !cursor.isNull(nameColumn)) {
                    cursor.getString(nameColumn)
                } else null
                val size = if (sizeColumn >= 0 && !cursor.isNull(sizeColumn)) {
                    cursor.getLong(sizeColumn)
                } else null
                name to size
            } ?: (null to null)
        } catch (_: Exception) {
            null to null
        }
    }

    private fun sanitizeIncomingName(value: String?): String {
        val cleaned = value.orEmpty()
            .filter { it >= ' ' && it != '\u007f' && it != '/' && it != '\\' }
            .trim()
            .take(180)
        return cleaned.ifBlank { "Opened PDF" }
    }

    private fun readHeader(bytes: ByteArray): Boolean {
        val signature = "%PDF-".toByteArray(Charsets.US_ASCII)
        if (bytes.size < signature.size) return false
        for (start in 0..bytes.size - signature.size) {
            if (signature.indices.all { bytes[start + it] == signature[it] }) return true
        }
        return false
    }

    private fun java.io.InputStream.readBytesUpTo(limit: Int): ByteArray {
        val output = java.io.ByteArrayOutputStream(limit)
        val buffer = ByteArray(512)
        while (output.size() < limit) {
            val count = read(buffer, 0, minOf(buffer.size, limit - output.size()))
            if (count <= 0) break
            output.write(buffer, 0, count)
        }
        return output.toByteArray()
    }

    private fun <T> runWorker(result: MethodChannel.Result, action: () -> T) {
        worker.execute {
            try {
                result.success(action())
            } catch (error: Exception) {
                Log.w(TAG, "PDF storage operation failed", error)
                result.error("pdf_storage_error", error.message ?: "Storage operation failed.", null)
            }
        }
    }

    private fun pickPdfFolder(result: MethodChannel.Result) {
        if (pendingFolderResult != null) {
            result.error("picker_busy", "The folder picker is already open.", null)
            return
        }
        pendingFolderResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
            }
            startActivityForResult(intent, PICK_FOLDER_REQUEST)
        } catch (error: Exception) {
            pendingFolderResult = null
            result.error("folder_picker_failed", error.message ?: "Couldn't open folder picker.", null)
        }
    }

    private fun pickExcelFolder(result: MethodChannel.Result) {
        if (pendingExcelFolderResult != null) {
            result.error("picker_busy", "The folder picker is already open.", null)
            return
        }
        pendingExcelFolderResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
            }
            startActivityForResult(intent, PICK_EXCEL_FOLDER_REQUEST)
        } catch (error: Exception) {
            pendingExcelFolderResult = null
            result.error("folder_picker_failed", error.message ?: "Couldn't open folder picker.", null)
        }
    }

    private fun pickExcelFile(result: MethodChannel.Result) {
        if (pendingExcelFileResult != null) {
            result.error("picker_busy", "The document picker is already open.", null)
            return
        }
        pendingExcelFileResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(
                    Intent.EXTRA_MIME_TYPES,
                    arrayOf(XLSX_MIME_TYPE, "application/octet-stream", "application/zip", "*/*"),
                )
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            }
            startActivityForResult(intent, PICK_EXCEL_FILE_REQUEST)
        } catch (error: Exception) {
            pendingExcelFileResult = null
            result.error("document_picker_failed", error.message ?: "Couldn't open document picker.", null)
        }
    }

    @Deprecated("Deprecated in Android, retained for the generated FlutterActivity contract")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PICK_EXCEL_FILE_REQUEST) {
            val excelResult = pendingExcelFileResult ?: return
            pendingExcelFileResult = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                excelResult.success(null)
                return
            }
            val uri = data.data!!
            val grantFlags = data.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION
            if (grantFlags != 0) {
                try {
                    contentResolver.takePersistableUriPermission(uri, grantFlags)
                } catch (error: Exception) {
                    Log.i(TAG, "The selected workbook provider did not retain a grant", error)
                }
            }
            try {
                val persisted = contentResolver.persistedUriPermissions.any {
                    it.uri == uri && it.isReadPermission
                }
                excelResult.success(excelDocumentMetadata(uri) + ("canReopen" to persisted))
            } catch (error: Exception) {
                excelResult.error("document_unavailable", error.message ?: "The selected workbook is unavailable.", null)
            }
            return
        }
        if (requestCode == PICK_EXCEL_FOLDER_REQUEST) {
            val excelResult = pendingExcelFolderResult ?: return
            pendingExcelFolderResult = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                excelResult.success(null)
                return
            }
            val uri = data.data!!
            val grantFlags = data.flags and
                (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            try {
                if ((grantFlags and Intent.FLAG_GRANT_READ_URI_PERMISSION) == 0) {
                    throw SecurityException("The folder provider did not grant read access.")
                }
                contentResolver.takePersistableUriPermission(uri, grantFlags)
                excelResult.success(mapOf("uri" to uri.toString(), "name" to folderName(uri)))
            } catch (error: Exception) {
                excelResult.error("folder_grant_failed", error.message ?: "Couldn't retain folder access.", null)
            }
            return
        }
        if (requestCode != PICK_FOLDER_REQUEST) return
        val result = pendingFolderResult ?: return
        pendingFolderResult = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            result.success(null)
            return
        }

        val uri = data.data!!
        val grantFlags = data.flags and
            (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        try {
            contentResolver.takePersistableUriPermission(uri, grantFlags)
            val preferences = getSharedPreferences(FOLDER_PREFS, MODE_PRIVATE)
            val saved = preferences.getStringSet(FOLDER_URIS, emptySet()).orEmpty().toMutableSet()
            saved.add(uri.toString())
            preferences.edit().putStringSet(FOLDER_URIS, saved).apply()
            result.success(mapOf("uri" to uri.toString(), "name" to folderName(uri)))
            refreshPdfObservers()
        } catch (error: Exception) {
            result.error("folder_grant_failed", error.message ?: "Couldn't retain folder access.", null)
        }
    }

    private fun hasExcelFolderAccess(value: String): Boolean {
        val uri = Uri.parse(value)
        return contentResolver.persistedUriPermissions.any {
            it.uri == uri && it.isReadPermission
        } && folderName(uri) != "Unavailable folder"
    }

    private fun releaseExcelFolderAccess(value: String): Boolean {
        val uri = Uri.parse(value)
        // A persisted grant is shared by the app for a given URI. Keep it if PDF
        // Reader also has this folder selected, so removing it from Excel cannot
        // revoke PDF Reader's configured access.
        val pdfFolders = getSharedPreferences(FOLDER_PREFS, MODE_PRIVATE)
            .getStringSet(FOLDER_URIS, emptySet()).orEmpty()
        if (value in pdfFolders) return true
        try {
            val permission = contentResolver.persistedUriPermissions.firstOrNull { it.uri == uri }
            if (permission != null) {
                var flags = 0
                if (permission.isReadPermission) flags = flags or Intent.FLAG_GRANT_READ_URI_PERMISSION
                if (permission.isWritePermission) flags = flags or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                contentResolver.releasePersistableUriPermission(uri, flags)
            }
        } catch (_: Exception) {
            // The local selection is removed even if Android already revoked access.
        }
        return true
    }

    private fun excelDocumentMetadata(uri: Uri): Map<String, Any?> {
        var name: String? = null
        var size: Long? = null
        var modified: Long? = null
        try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameColumn = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeColumn = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (nameColumn >= 0 && !cursor.isNull(nameColumn)) name = cursor.getString(nameColumn)
                    if (sizeColumn >= 0 && !cursor.isNull(sizeColumn)) size = cursor.getLong(sizeColumn)
                }
            }
        } catch (_: Exception) {
            // Some providers omit OpenableColumns; use the URI and descriptor below.
        }
        try {
            if (DocumentsContract.isDocumentUri(this, uri)) {
                contentResolver.query(
                    uri,
                    arrayOf(DocumentsContract.Document.COLUMN_LAST_MODIFIED),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    val modifiedColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                    if (cursor.moveToFirst() && modifiedColumn >= 0 && !cursor.isNull(modifiedColumn)) {
                        modified = cursor.getLong(modifiedColumn)
                    }
                }
            }
        } catch (_: Exception) {}
        if (size == null || size!! <= 0L) {
            try {
                contentResolver.openFileDescriptor(uri, "r")?.use { descriptor ->
                    if (descriptor.statSize > 0L) size = descriptor.statSize
                }
            } catch (_: Exception) {}
        }
        val resolvedName = name?.takeIf { it.isNotBlank() }
            ?: Uri.decode(uri.lastPathSegment).orEmpty().substringAfterLast('/')
        val canonicalPath = try {
            if (DocumentsContract.isDocumentUri(this, uri)) {
                externalStoragePath(DocumentsContract.getDocumentId(uri))
            } else null
        } catch (_: Exception) {
            null
        }
        return mapOf(
            "uri" to uri.toString(),
            "name" to resolvedName,
            "size" to (size ?: 0L),
            "modified" to (modified ?: 0L),
            "mimeType" to try { contentResolver.getType(uri) } catch (_: Exception) { null },
            "canonicalPath" to canonicalPath,
        )
    }

    private fun readExcelDocument(value: String): Map<String, Any?> {
        val uri = Uri.parse(value)
        if (uri.scheme != "content") throw IOException("The workbook URI is not a content document.")
        val metadata = excelDocumentMetadata(uri)
        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
            ?: throw IOException("The document provider no longer grants access.")
        return metadata + ("bytes" to bytes)
    }

    private fun renameExcelDocument(value: String, displayName: String): String {
        val uri = Uri.parse(value)
        val renamed = if (DocumentsContract.isDocumentUri(this, uri)) {
            ensureExcelRenameTargetIsAvailable(uri, displayName)
            DocumentsContract.renameDocument(contentResolver, uri, displayName)
        } else {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
            }
            if (contentResolver.update(uri, values, null, null) > 0) uri else null
        }
        return renamed?.toString()
            ?: throw IOException("The storage provider does not allow this workbook to be renamed.")
    }

    private fun ensureExcelRenameTargetIsAvailable(uri: Uri, displayName: String) {
        val documentId = DocumentsContract.getDocumentId(uri)
        val separator = documentId.lastIndexOf('/')
        if (separator < 0) return // Provider-specific IDs may not expose a parent.
        val parentId = documentId.substring(0, separator)
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(uri, parentId)
        contentResolver.query(
            childrenUri,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            ),
            null,
            null,
            null,
        )?.use { cursor ->
            val idColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            while (cursor.moveToNext()) {
                if (idColumn < 0 || nameColumn < 0) break
                val siblingId = cursor.getString(idColumn) ?: continue
                val siblingName = cursor.getString(nameColumn).orEmpty()
                if (siblingId != documentId && siblingName.equals(displayName, ignoreCase = true)) {
                    throw IOException("A workbook with that name already exists in this folder.")
                }
            }
        } ?: throw IOException("The storage provider could not verify the rename target.")
    }

    private fun deleteExcelDocument(value: String): Boolean {
        val uri = Uri.parse(value)
        val deleted = if (DocumentsContract.isDocumentUri(this, uri)) {
            DocumentsContract.deleteDocument(contentResolver, uri)
        } else {
            contentResolver.delete(uri, null, null) > 0
        }
        if (!deleted) throw IOException("The storage provider does not allow this workbook to be deleted.")
        return true
    }

    private fun shareExcelDocument(value: String, displayName: String, result: MethodChannel.Result) {
        runOnUiThread {
            try {
                val uri = Uri.parse(value)
                val send = Intent(Intent.ACTION_SEND).apply {
                    type = XLSX_MIME_TYPE
                    putExtra(Intent.EXTRA_STREAM, uri)
                    clipData = android.content.ClipData.newRawUri(displayName, uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                startActivity(Intent.createChooser(send, "Share workbook"))
                result.success(true)
            } catch (error: Exception) {
                result.error("share_failed", error.message ?: "Couldn't share this workbook.", null)
            }
        }
    }

    private fun scanExcelMediaStore(): List<Map<String, Any?>> {
        val collection = MediaStore.Files.getContentUri("external")
        val projection = arrayOf(
            MediaStore.Files.FileColumns._ID,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.MIME_TYPE,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_MODIFIED,
            MediaStore.MediaColumns.DATA,
        )
        val selection = "(${MediaStore.MediaColumns.MIME_TYPE} = ? OR LOWER(${MediaStore.MediaColumns.DISPLAY_NAME}) LIKE ?)"
        val output = LinkedHashMap<String, Map<String, Any?>>()
        contentResolver.query(
            collection,
            projection,
            selection,
            arrayOf(XLSX_MIME_TYPE, "%.xlsx"),
            "${MediaStore.MediaColumns.DATE_MODIFIED} DESC",
        )?.use { cursor ->
            val idColumn = cursor.getColumnIndex(MediaStore.Files.FileColumns._ID)
            val nameColumn = cursor.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
            val mimeColumn = cursor.getColumnIndex(MediaStore.MediaColumns.MIME_TYPE)
            val sizeColumn = cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
            val modifiedColumn = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_MODIFIED)
            val pathColumn = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
            while (cursor.moveToNext()) {
                if (idColumn < 0) continue
                val name = if (nameColumn >= 0) cursor.getString(nameColumn).orEmpty() else ""
                if (!name.endsWith(".xlsx", ignoreCase = true)) continue
                val id = cursor.getLong(idColumn)
                val uri = Uri.withAppendedPath(collection, id.toString())
                val canonicalPath = if (pathColumn >= 0 && !cursor.isNull(pathColumn)) {
                    canonicalSharedPath(cursor.getString(pathColumn))
                } else null
                val row = mapOf(
                    "uri" to uri.toString(),
                    "canonicalPath" to canonicalPath,
                    "name" to name,
                    "mimeType" to if (mimeColumn >= 0 && !cursor.isNull(mimeColumn)) cursor.getString(mimeColumn) else null,
                    "size" to if (sizeColumn >= 0 && !cursor.isNull(sizeColumn)) cursor.getLong(sizeColumn) else 0L,
                    "modified" to if (modifiedColumn >= 0 && !cursor.isNull(modifiedColumn)) cursor.getLong(modifiedColumn) * 1000L else 0L,
                )
                output.putIfAbsent(canonicalPath ?: uri.toString(), row)
            }
        }
        return output.values.toList()
    }

    private fun scanExcelSelectedFolders(values: List<String>): List<Map<String, Any?>> {
        val output = LinkedHashMap<String, Map<String, Any?>>()
        for (value in values.distinct()) {
            try {
                val treeUri = Uri.parse(value)
                val permissionPresent = contentResolver.persistedUriPermissions.any {
                    it.uri == treeUri && it.isReadPermission
                }
                if (!permissionPresent) continue
                walkExcelTree(treeUri, DocumentsContract.getTreeDocumentId(treeUri), output)
            } catch (error: Exception) {
                Log.i(TAG, "Skipping an unavailable Excel folder", error)
            }
        }
        return output.values.toList()
    }

    private fun walkExcelTree(
        treeUri: Uri,
        rootId: String,
        output: LinkedHashMap<String, Map<String, Any?>>,
    ) {
        val pending = ArrayDeque<String>()
        val visited = HashSet<String>()
        pending.addLast(rootId)
        while (pending.isNotEmpty()) {
            val parentId = pending.removeLast()
            if (!visited.add(parentId)) continue
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentId)
            try {
                contentResolver.query(
                    childrenUri,
                    arrayOf(
                        DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                        DocumentsContract.Document.COLUMN_MIME_TYPE,
                        DocumentsContract.Document.COLUMN_SIZE,
                        DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                    ),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    val idColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                    val nameColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                    val mimeColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                    val sizeColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                    val modifiedColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                    while (cursor.moveToNext()) {
                        if (idColumn < 0 || cursor.isNull(idColumn)) continue
                        val id = cursor.getString(idColumn)
                        val name = if (nameColumn >= 0 && !cursor.isNull(nameColumn)) cursor.getString(nameColumn).orEmpty() else ""
                        val mime = if (mimeColumn >= 0 && !cursor.isNull(mimeColumn)) cursor.getString(mimeColumn).orEmpty() else ""
                        if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                            pending.addLast(id)
                        } else if (name.endsWith(".xlsx", ignoreCase = true)) {
                            val uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, id)
                            val canonicalPath = externalStoragePath(id)
                            val row = mapOf(
                                "uri" to uri.toString(),
                                "canonicalPath" to canonicalPath,
                                "name" to name,
                                "mimeType" to mime,
                                "size" to if (sizeColumn >= 0 && !cursor.isNull(sizeColumn)) cursor.getLong(sizeColumn) else 0L,
                                "modified" to if (modifiedColumn >= 0 && !cursor.isNull(modifiedColumn)) cursor.getLong(modifiedColumn) else 0L,
                            )
                            output.putIfAbsent(canonicalPath ?: uri.toString(), row)
                        }
                    }
                }
            } catch (error: Exception) {
                Log.i(TAG, "Skipping an Excel folder the provider can't read", error)
            }
        }
    }

    private fun savedFolderUris(): Set<String> = getSharedPreferences(FOLDER_PREFS, MODE_PRIVATE)
        .getStringSet(FOLDER_URIS, emptySet()).orEmpty().toSet()

    private fun listPdfFolders(): List<Map<String, Any?>> = savedFolderUris().map { value ->
        val uri = Uri.parse(value)
        val granted = contentResolver.persistedUriPermissions.any {
            it.uri == uri && it.isReadPermission
        }
        val name = folderName(uri)
        mapOf("uri" to value, "name" to name, "available" to (granted && name != "Unavailable folder"))
    }

    private fun removePdfFolder(value: String): Boolean {
        val uri = Uri.parse(value)
        try {
            val permission = contentResolver.persistedUriPermissions.firstOrNull { it.uri == uri }
            if (permission != null) {
                var flags = 0
                if (permission.isReadPermission) flags = flags or Intent.FLAG_GRANT_READ_URI_PERMISSION
                if (permission.isWritePermission) flags = flags or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                contentResolver.releasePersistableUriPermission(uri, flags)
            }
        } catch (error: Exception) {
            Log.i(TAG, "Folder permission was already unavailable", error)
        }
        val preferences = getSharedPreferences(FOLDER_PREFS, MODE_PRIVATE)
        val saved = preferences.getStringSet(FOLDER_URIS, emptySet()).orEmpty().toMutableSet()
        saved.remove(value)
        preferences.edit().putStringSet(FOLDER_URIS, saved).apply()
        runOnUiThread { refreshPdfObservers() }
        return true
    }

    private fun folderName(treeUri: Uri): String {
        return try {
            val documentId = DocumentsContract.getTreeDocumentId(treeUri)
            val documentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId)
            contentResolver.query(
                documentUri,
                arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            } ?: documentId.substringAfter(':').substringAfterLast('/').ifBlank { "Selected folder" }
        } catch (_: Exception) {
            "Unavailable folder"
        }
    }

    private fun scanMediaStore(): List<Map<String, Any?>> {
        val collection = MediaStore.Files.getContentUri("external")
        val projection = arrayOf(
            MediaStore.Files.FileColumns._ID,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.MIME_TYPE,
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_MODIFIED,
            MediaStore.MediaColumns.DATA,
        )
        val selection = "(${MediaStore.MediaColumns.MIME_TYPE} = ? OR LOWER(${MediaStore.MediaColumns.DISPLAY_NAME}) LIKE ?)"
        val args = arrayOf("application/pdf", "%.pdf")
        val output = ArrayList<Map<String, Any?>>()
        contentResolver.query(collection, projection, selection, args, "${MediaStore.MediaColumns.DATE_MODIFIED} DESC")
            ?.use { cursor ->
                val idColumn = cursor.getColumnIndex(MediaStore.Files.FileColumns._ID)
                val nameColumn = cursor.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                val sizeColumn = cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
                val modifiedColumn = cursor.getColumnIndex(MediaStore.MediaColumns.DATE_MODIFIED)
                val pathColumn = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                while (cursor.moveToNext() && output.size < MAX_DISCOVERED_PDFS) {
                    val name = if (nameColumn >= 0) cursor.getString(nameColumn).orEmpty() else ""
                    if (!name.endsWith(".pdf", ignoreCase = true)) continue
                    val id = cursor.getLong(idColumn)
                    val uri = Uri.withAppendedPath(collection, id.toString())
                    val canonicalPath = if (pathColumn >= 0 && !cursor.isNull(pathColumn)) {
                        canonicalSharedPath(cursor.getString(pathColumn))
                    } else null
                    output.add(
                        mapOf(
                            "uri" to uri.toString(),
                            "canonicalPath" to canonicalPath,
                            "name" to name,
                            "size" to if (sizeColumn >= 0 && !cursor.isNull(sizeColumn)) cursor.getLong(sizeColumn) else 0L,
                                "modified" to if (modifiedColumn >= 0 && !cursor.isNull(modifiedColumn)) cursor.getLong(modifiedColumn) * 1000L else 0L,
                        ),
                    )
                }
            }
        return output
    }

    private fun canonicalSharedPath(value: String?): String? {
        if (value.isNullOrBlank()) return null
        return try {
            File(value).canonicalPath
        } catch (_: Exception) {
            value
        }
    }

    private fun scanSelectedFolders(): List<Map<String, Any?>> {
        val output = LinkedHashMap<String, Map<String, Any?>>()
        for (value in savedFolderUris()) {
            if (output.size >= MAX_DISCOVERED_PDFS) break
            try {
                val treeUri = Uri.parse(value)
                val permissionPresent = contentResolver.persistedUriPermissions.any {
                    it.uri == treeUri && it.isReadPermission
                }
                if (!permissionPresent) continue
                val rootId = DocumentsContract.getTreeDocumentId(treeUri)
                walkTree(treeUri, rootId, HashSet(), output)
            } catch (error: Exception) {
                Log.i(TAG, "Skipping an unavailable selected folder", error)
            }
        }
        return output.values.toList()
    }

    private fun walkTree(
        treeUri: Uri,
        parentId: String,
        visited: MutableSet<String>,
        output: LinkedHashMap<String, Map<String, Any?>>,
    ) {
        if (output.size >= MAX_DISCOVERED_PDFS || !visited.add(parentId)) return
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentId)
        try {
            contentResolver.query(
                childrenUri,
                arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE,
                    DocumentsContract.Document.COLUMN_SIZE,
                    DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                ),
                null,
                null,
                null,
            )?.use { cursor ->
                val idColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val sizeColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                val modifiedColumn = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                while (cursor.moveToNext() && output.size < MAX_DISCOVERED_PDFS) {
                    val id = cursor.getString(idColumn) ?: continue
                    val name = if (nameColumn >= 0) cursor.getString(nameColumn).orEmpty() else ""
                    val mime = if (mimeColumn >= 0) cursor.getString(mimeColumn).orEmpty() else ""
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        walkTree(treeUri, id, visited, output)
                    } else if (mime == "application/pdf" || name.endsWith(".pdf", ignoreCase = true)) {
                        val uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, id)
                        val path = externalStoragePath(id)
                        val key = path ?: uri.toString()
                        output.putIfAbsent(
                            key,
                            mapOf(
                                "uri" to uri.toString(),
                                "canonicalPath" to path,
                                "name" to name,
                                "size" to if (sizeColumn >= 0 && !cursor.isNull(sizeColumn)) cursor.getLong(sizeColumn) else 0L,
                                "modified" to if (modifiedColumn >= 0 && !cursor.isNull(modifiedColumn)) (cursor.getLong(modifiedColumn) / 1000L) * 1000L else 0L,
                            ),
                        )
                    }
                }
            }
        } catch (error: Exception) {
            Log.i(TAG, "Skipping a folder the document provider can't read", error)
        }
    }

    private fun externalStoragePath(documentId: String): String? {
        if (!documentId.contains(':')) return null
        val volumeId = documentId.substringBefore(':')
        val relative = documentId.substringAfter(':').trimStart('/')
        try {
            val primary = Environment.getExternalStorageDirectory().canonicalFile
            if (volumeId.equals("primary", ignoreCase = true)) {
                val candidate = File(primary, relative).canonicalPath
                return candidate.takeIf { it.startsWith(primary.path + File.separator) }
            }
            val roots = LinkedHashSet<File>()
            for (appDirectory in getExternalFilesDirs(null)) {
                if (appDirectory == null) continue
                val marker = "/Android/data/$packageName/"
                val fullPath = appDirectory.canonicalPath
                val markerIndex = fullPath.indexOf(marker)
                if (markerIndex <= 0) continue
                val root = File(fullPath.substring(0, markerIndex)).canonicalFile
                if (root.name.equals(volumeId, ignoreCase = true)) {
                    roots.add(root)
                }
            }
            for (root in roots) {
                val candidate = File(root, relative).canonicalPath
                if (candidate.startsWith(root.path + File.separator)) return candidate
            }
        } catch (_: Exception) {
            return null
        }
        return null
    }

    private fun getPdfSize(value: String, modified: Long): Long {
        val uri = Uri.parse(value)
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                val column = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (cursor.moveToFirst() && column >= 0 && !cursor.isNull(column)) {
                    val size = cursor.getLong(column)
                    if (size > 0) return size
                }
            }
        } catch (_: Exception) {
            // Fall back to the descriptor size below.
        }
        val descriptorSize = contentResolver.openFileDescriptor(uri, "r")?.use { it.statSize } ?: 0L
        if (descriptorSize > 0) return descriptorSize
        return cachePdfForRandomAccess(uri, -1L, modified).length()
    }

    private fun readPdfRange(
        value: String,
        position: Long,
        length: Int,
        expectedSize: Long,
        modified: Long,
    ): ByteArray {
        if (length > 4 * 1024 * 1024) throw IOException("PDF range is too large.")
        val uri = Uri.parse(value)
        try {
            contentResolver.openFileDescriptor(uri, "r")?.use { descriptor ->
                FileInputStream(descriptor.fileDescriptor).use { input ->
                    val channel = input.channel
                    channel.position(position)
                    val buffer = ByteBuffer.allocate(length)
                    while (buffer.hasRemaining()) {
                        val count = channel.read(buffer)
                        if (count <= 0) break
                    }
                    return buffer.array().copyOf(buffer.position())
                }
            } ?: throw IOException("The PDF provider returned no file descriptor.")
        } catch (error: Exception) {
            val cache = cachePdfForRandomAccess(uri, expectedSize, modified)
            java.io.RandomAccessFile(cache, "r").use { file ->
                if (position >= file.length()) return ByteArray(0)
                file.seek(position)
                val data = ByteArray(minOf(length.toLong(), file.length() - position).toInt())
                val count = file.read(data)
                return if (count < data.size) data.copyOf(maxOf(count, 0)) else data
            }
        }
    }

    private fun cachePdfForRandomAccess(uri: Uri, expectedSize: Long, modified: Long): File {
        val key = pdfCacheKey(uri.toString(), modified)
        val directory = File(cacheDir, "pdf-reader")
        if (!directory.exists() && !directory.mkdirs()) throw IOException("Couldn't create the PDF cache.")
        val destination = File(directory, "$key.pdf")
        if (destination.exists() && (expectedSize <= 0 || destination.length() == expectedSize)) return destination
        val temporary = File(directory, "$key.tmp")
        contentResolver.openInputStream(uri)?.use { input ->
            FileOutputStream(temporary).use { output -> input.copyTo(output) }
        } ?: throw IOException("The PDF provider no longer grants access.")
        if (destination.exists()) destination.delete()
        if (!temporary.renameTo(destination)) throw IOException("Couldn't prepare the PDF for reading.")
        return destination
    }

    private fun pdfCacheKey(value: String, modified: Long): String =
        sha256("$value:$modified")

    private fun retainPdfCache(value: String, modified: Long): Boolean {
        val key = pdfCacheKey(value, modified)
        pdfCacheLeaseCounts[key] = (pdfCacheLeaseCounts[key] ?: 0) + 1
        return true
    }

    private fun releasePdfCache(value: String, modified: Long): Boolean {
        val key = pdfCacheKey(value, modified)
        val count = pdfCacheLeaseCounts[key] ?: return false
        if (count > 1) {
            pdfCacheLeaseCounts[key] = count - 1
            return true
        }
        pdfCacheLeaseCounts.remove(key)
        val directory = File(cacheDir, "pdf-reader")
        for (file in listOf(File(directory, "$key.pdf"), File(directory, "$key.tmp"))) {
            try {
                if (file.exists() && !file.delete()) {
                    Log.i(TAG, "Couldn't remove a released temporary PDF cache file")
                }
            } catch (error: Exception) {
                Log.i(TAG, "Couldn't remove a released temporary PDF cache file", error)
            }
        }
        return true
    }

    private fun sha256(value: String): String = MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray())
        .joinToString("") { "%02x".format(it) }

    private fun renamePdf(value: String, displayName: String): String {
        val uri = Uri.parse(value)
        val renamed = if (DocumentsContract.isDocumentUri(this, uri)) {
            DocumentsContract.renameDocument(contentResolver, uri, displayName)
        } else {
            val values = ContentValues().apply { put(MediaStore.MediaColumns.DISPLAY_NAME, displayName) }
            if (contentResolver.update(uri, values, null, null) > 0) uri else null
        }
        return renamed?.toString() ?: throw IOException("The document provider couldn't rename this PDF.")
    }

    private fun deletePdf(value: String): Boolean {
        val uri = Uri.parse(value)
        val deleted = if (DocumentsContract.isDocumentUri(this, uri)) {
            DocumentsContract.deleteDocument(contentResolver, uri)
        } else {
            contentResolver.delete(uri, null, null) > 0
        }
        if (!deleted) throw IOException("The document provider couldn't delete this PDF.")
        return true
    }

    private fun sharePdf(value: String, result: MethodChannel.Result) {
        runOnUiThread {
            try {
                val uri = Uri.parse(value)
                val send = Intent(Intent.ACTION_SEND).apply {
                    type = "application/pdf"
                    putExtra(Intent.EXTRA_STREAM, uri)
                    clipData = android.content.ClipData.newRawUri("PDF", uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                startActivity(Intent.createChooser(send, "Share PDF"))
                result.success(true)
            } catch (error: Exception) {
                result.error("share_failed", error.message ?: "Couldn't share this PDF.", null)
            }
        }
    }

    private fun refreshPdfObservers() {
        if (eventSink == null) return
        clearPdfObservers()
        val watchedUris = LinkedHashSet<Uri>()
        watchedUris.add(MediaStore.Files.getContentUri("external"))
        for (value in savedFolderUris()) {
            try {
                watchedUris.add(Uri.parse(value))
            } catch (_: Exception) {
                // Ignore malformed persisted values.
            }
        }
        for (uri in watchedUris) {
            try {
                val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
                    override fun onChange(selfChange: Boolean, changedUri: Uri?) {
                        eventSink?.success(changedUri?.toString() ?: uri.toString())
                    }
                }
                contentResolver.registerContentObserver(uri, true, observer)
                pdfObservers.add(observer)
            } catch (error: Exception) {
                Log.i(TAG, "Storage provider doesn't support change notifications", error)
            }
        }
    }

    private fun clearPdfObservers() {
        for (observer in pdfObservers) {
            try {
                contentResolver.unregisterContentObserver(observer)
            } catch (_: Exception) {
                // It may already have been removed by Android.
            }
        }
        pdfObservers.clear()
    }

    override fun onDestroy() {
        clearPdfObservers()
        synchronized(incomingPdfLock) { incomingPdfEventSink = null }
        synchronized(incomingExcelLock) { incomingExcelEventSink = null }
        worker.shutdown()
        incomingPdfWorker.shutdown()
        incomingExcelWorker.shutdown()
        super.onDestroy()
    }
}
