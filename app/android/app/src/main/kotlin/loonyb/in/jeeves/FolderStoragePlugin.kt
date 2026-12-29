package loonyb.`in`.jeeves

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.ByteArrayOutputStream
import java.io.FileNotFoundException
import java.io.InputStream
import java.util.concurrent.Executors

/**
 * File access for the folder plugins, over the system folder picker.
 *
 * Channel: "jeeves/folder". `tree` is the persisted tree URI the picker returned;
 * `path` is a `/`-separated path relative to it ("" is the folder itself).
 *
 *   pickFolder() -> String?                         tree URI, null if cancelled
 *   listDirectories({tree, path}) -> List<String>
 *   listFiles({tree, path}) -> List<String>
 *   length({tree, path}) -> Long?                   null if it does not exist;
 *                                                   error "size_unknown" if it exists
 *                                                   but the provider reports no size
 *   read({tree, path, offset, maxBytes}) -> ByteArray
 *   readAll({tree, path, allowRememberedId?}) -> ByteArray?
 *                                                   null if it does not exist
 *   append({tree, path, bytes}) -> null             creates the file if needed
 *   createIfAbsent({tree, path, bytes}) -> Boolean  false if it exists; a failed write is cleaned up best-effort
 *   writeAtomically({tree, path, bytes}) -> null    replaces the file
 *   remove({tree, path}) -> null                    deletes the file, if it is there
 *   restoreBackup({tree, path}) -> Boolean          puts the page at `path` back from its
 *                                                   backup; false if there is nothing to do
 *
 * The vault's own are `readAll`, `writeAtomically`, `remove` and `restoreBackup`. It reads a page
 * whole, because a provider may answer a question about a document's size with
 * nothing — so the size is not asked for, and only the absence of the document
 * answers "there is no page here". It rewrites a whole page and must not leave a
 * half-written one behind, and it removes a page file that has no page in it
 * any more. A replacement that was interrupted can leave only the backup of a
 * page, which the vault asks to have put back.
 *
 * Only `readAll` may answer from a document id found earlier, and only when the
 * caller sends `allowRememberedId`. Where ids survive a move, such an id can
 * name a document that is no longer at the path.
 *
 * No new dependency: the framework's DocumentsContract is enough. All work runs on
 * one background thread, in call order, so an append never overtakes a read.
 */
class FolderStoragePlugin :
    FlutterPlugin,
    ActivityAware,
    MethodChannel.MethodCallHandler,
    PluginRegistry.ActivityResultListener {

    private lateinit var channel: MethodChannel
    private lateinit var appContext: Context
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingPick: MethodChannel.Result? = null
    private val worker = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    /**
     * One [FolderDocuments] per picked tree, so what it remembers of the folders
     * lasts from one call to the next. Only the [worker] thread touches it.
     */
    private val documentsByTree = mutableMapOf<Uri, FolderDocuments>()

    private companion object {
        const val CHANNEL = "jeeves/folder"
        const val PICK_REQUEST_CODE = 0x4A46
    }

    // ---- FlutterPlugin ----------------------------------------------------

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    // ---- ActivityAware ----------------------------------------------------

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
    }

    // ---- Picker -----------------------------------------------------------

    private fun pickFolder(result: MethodChannel.Result) {
        val binding = activityBinding
        if (binding == null || pendingPick != null) {
            result.error("unavailable", "No activity to show the folder picker", null)
            return
        }
        pendingPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
        )
        binding.activity.startActivityForResult(intent, PICK_REQUEST_CODE)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_REQUEST_CODE) return false
        val result = pendingPick ?: return true
        pendingPick = null
        val tree = data?.data
        if (resultCode != Activity.RESULT_OK || tree == null) {
            result.success(null)
            return true
        }
        appContext.contentResolver.takePersistableUriPermission(
            tree,
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
        )
        result.success(tree.toString())
        return true
    }

    // ---- MethodCallHandler ------------------------------------------------

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "pickFolder") {
            pickFolder(result)
            return
        }
        val tree = call.argument<String>("tree")
        val path = call.argument<String>("path") ?: ""
        if (tree == null) {
            result.error("bad_arguments", "tree is required", null)
            return
        }
        worker.execute {
            try {
                val value: Any? = handle(call, Uri.parse(tree), path)
                mainHandler.post { result.success(value) }
            } catch (error: SizeUnknownException) {
                mainHandler.post { result.error("size_unknown", error.message, null) }
            } catch (error: Exception) {
                mainHandler.post { result.error("io_error", error.message, null) }
            }
        }
    }

    private fun handle(call: MethodCall, tree: Uri, path: String): Any? {
        val adapter = ContentResolverDocumentTree(resolver, tree)
        val documents = documentsByTree.getOrPut(tree) { FolderDocuments(adapter) }
        return when (call.method) {
            "listDirectories" -> documents.children(path).filter { it.isDirectory }.map { it.name }
            "listFiles" -> documents.children(path).filter { !it.isDirectory }.map { it.name }
            "length" -> documents.documentIdOf(path)?.let { sizeOf(adapter.uriOf(it)) }
            "read" -> read(
                documents.documentIdOf(path)?.let(adapter::uriOf),
                (call.argument<Number>("offset") ?: 0).toLong(),
                (call.argument<Number>("maxBytes") ?: 0).toInt(),
            )
            "readAll" -> documents.openForRead(
                path,
                call.argument<Boolean>("allowRememberedId") == true,
            ) { readAll(adapter.uriOf(it), path) }
            "append" -> {
                append(adapter, documents, path, call.argument<ByteArray>("bytes") ?: ByteArray(0))
                null
            }
            "createIfAbsent" ->
                documents.createIfAbsent(path, call.argument<ByteArray>("bytes") ?: ByteArray(0))
            "writeAtomically" -> {
                documents.writeAtomically(path, call.argument<ByteArray>("bytes") ?: ByteArray(0))
                null
            }
            "remove" -> {
                documents.remove(path)
                null
            }
            "restoreBackup" -> documents.restoreBackup(path)
            else -> throw IllegalArgumentException("unknown method ${call.method}")
        }
    }

    // ---- Documents --------------------------------------------------------

    private val resolver: ContentResolver get() = appContext.contentResolver

    /**
     * The size of [document]; null if it is gone (no row). A row whose size is
     * null exists but its provider does not report a size: that is not "missing"
     * and not 0, so it is an error the caller can tell apart.
     */
    private fun sizeOf(document: Uri): Long? =
        resolver.query(document, arrayOf(DocumentsContract.Document.COLUMN_SIZE), null, null, null)
            ?.use { cursor ->
                if (!cursor.moveToFirst()) {
                    null
                } else if (cursor.isNull(0)) {
                    throw SizeUnknownException("the storage provider does not report a size")
                } else {
                    cursor.getLong(0)
                }
            }

    private class SizeUnknownException(message: String) : java.io.IOException(message)

    /**
     * The bytes of [document], from [offset] and at most [maxBytes].
     *
     * The descriptor behind a document need not be seekable: Android lets a
     * provider hand back a pipe, and a pipe has no size and no position. So the
     * bytes are read in sequence and the offset is skipped, rather than sought
     * to, which reads the same bytes from a file and from a pipe.
     */
    private fun read(document: Uri?, offset: Long, maxBytes: Int): ByteArray {
        if (document == null) return ByteArray(0)
        if (maxBytes <= 0) return ByteArray(0)
        val stream = resolver.openInputStream(document) ?: return ByteArray(0)
        return stream.use {
            skip(it, offset)
            readUpTo(it, maxBytes.toLong())
        }
    }

    /**
     * The whole document at [path], or null when there is no document there.
     *
     * A document that is there and a document whose size is unknown are
     * different things, so the size is not consulted at all: the bytes are read
     * to the end, and only a document that is not there answers null.
     */
    private fun readAll(document: Uri, path: String): ByteArray? {
        val stream = try {
            resolver.openInputStream(document)
        } catch (error: FileNotFoundException) {
            // It was there a moment ago and is not now: it is gone.
            return null
        }
        if (stream == null) throw java.io.IOException("could not open $path")
        return stream.use { readUpTo(it, Long.MAX_VALUE) }
    }

    /** Read up to [limit] bytes from [stream], to the end of it. */
    private fun readUpTo(stream: InputStream, limit: Long): ByteArray {
        val out = ByteArrayOutputStream()
        val chunk = ByteArray(8192)
        var remaining = limit
        while (remaining > 0) {
            val wanted = minOf(chunk.size.toLong(), remaining).toInt()
            val read = stream.read(chunk, 0, wanted)
            if (read < 0) break
            out.write(chunk, 0, read)
            remaining -= read
        }
        return out.toByteArray()
    }

    /** Skip [count] bytes of [stream], reading them if it cannot seek. */
    private fun skip(stream: InputStream, count: Long) {
        var remaining = count
        val scratch = ByteArray(8192)
        while (remaining > 0) {
            val wanted = minOf(scratch.size.toLong(), remaining).toInt()
            val read = stream.read(scratch, 0, wanted)
            if (read < 0) return
            remaining -= read
        }
    }

    private fun append(
        adapter: ContentResolverDocumentTree,
        documents: FolderDocuments,
        path: String,
        bytes: ByteArray,
    ) {
        val id = documents.documentIdOf(path) ?: documents.createFile(path)
        resolver.openOutputStream(adapter.uriOf(id), "wa")?.use {
            it.write(bytes)
            it.flush()
        } ?: throw java.io.IOException("could not open $path for append")
    }
}
