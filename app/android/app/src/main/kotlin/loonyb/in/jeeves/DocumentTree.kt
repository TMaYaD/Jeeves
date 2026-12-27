package loonyb.`in`.jeeves

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract

class TreeDocument(val id: String, val name: String, val isDirectory: Boolean)

/** The operations the page replacement needs, by document id. */
interface DocumentTree {
    val rootId: String

    fun children(parentId: String): List<TreeDocument>

    /** The new document's id. Throws IOException if none was created. */
    fun create(parentId: String, name: String, isDirectory: Boolean): String

    /** Replaces the content. Throws IOException if it cannot be opened. */
    fun write(documentId: String, bytes: ByteArray)

    /** The id after the rename, or null when the provider refused. */
    fun rename(documentId: String, newName: String): String?

    /** The name a document is known by, or null when it cannot be read. */
    fun displayName(documentId: String): String?

    fun delete(documentId: String)
}

/** The documents under the picked [tree], over the system's DocumentsContract. */
class ContentResolverDocumentTree(
    private val resolver: ContentResolver,
    private val tree: Uri,
) : DocumentTree {

    private companion object {
        const val BINARY_MIME = "application/octet-stream"
    }

    /** The document URI of a child of the tree. */
    fun uriOf(id: String): Uri = DocumentsContract.buildDocumentUriUsingTree(tree, id)

    override val rootId: String get() = DocumentsContract.getTreeDocumentId(tree)

    override fun children(parentId: String): List<TreeDocument> {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId)
        val out = mutableListOf<TreeDocument>()
        resolver.query(
            uri,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
            ),
            null,
            null,
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                out.add(
                    TreeDocument(
                        cursor.getString(0),
                        cursor.getString(1),
                        cursor.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR,
                    ),
                )
            }
        }
        return out
    }

    override fun create(parentId: String, name: String, isDirectory: Boolean): String {
        val mimeType = if (isDirectory) DocumentsContract.Document.MIME_TYPE_DIR else BINARY_MIME
        val created = DocumentsContract.createDocument(resolver, uriOf(parentId), mimeType, name)
            ?: throw java.io.IOException("could not create $name")
        return DocumentsContract.getDocumentId(created)
    }

    override fun write(documentId: String, bytes: ByteArray) {
        resolver.openOutputStream(uriOf(documentId), "w")?.use {
            it.write(bytes)
            it.flush()
        } ?: throw java.io.IOException("could not open the document for writing")
    }

    override fun rename(documentId: String, newName: String): String? = try {
        DocumentsContract.renameDocument(resolver, uriOf(documentId), newName)
            ?.let { DocumentsContract.getDocumentId(it) }
    } catch (error: UnsupportedOperationException) {
        // The provider does not rename at all.
        null
    }

    override fun displayName(documentId: String): String? =
        resolver.query(
            uriOf(documentId),
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { if (it.moveToFirst()) it.getString(0) else null }

    override fun delete(documentId: String) {
        DocumentsContract.deleteDocument(resolver, uriOf(documentId))
    }
}
