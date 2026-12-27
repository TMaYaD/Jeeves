package loonyb.`in`.jeeves

import java.io.IOException

/** What the fake provider does with one rename. */
sealed class RenameOutcome {
    /** The document takes the name; a document already there is replaced. */
    object Lands : RenameOutcome()

    /** The document ends up on the next free suffixed name, "page (1).md". */
    object LandsSuffixed : RenameOutcome()

    /** The document ends up on another name. */
    class LandsAs(val otherName: String) : RenameOutcome()

    /** The provider answers "no" and changes nothing. */
    object Refused : RenameOutcome()

    class Throws(val exception: Exception) : RenameOutcome()

    /** The rename takes effect, as [Lands], and the call then throws. */
    class LandsThenThrows(val exception: Exception) : RenameOutcome()

    /** As [Lands], but the first [DocumentTree.displayName] of it answers null. */
    object LandsUnnamed : RenameOutcome()
}

typealias RenameRule = (currentName: String, newName: String, isTaken: Boolean) -> RenameOutcome

/**
 * A document tree in memory, standing in for a storage provider.
 *
 * A rename gives the document a new id, as a real provider may, and an old or
 * unknown id throws: code that keeps a stale id fails here. A test can also ask
 * for the other answer a provider may give about a missing document, with
 * [missingDocumentsAnswerNull].
 */
class FakeDocumentTree : DocumentTree {

    private class Node(
        var name: String,
        var parentId: String,
        val isDirectory: Boolean,
        var bytes: ByteArray = ByteArray(0),
    )

    private val nodes = linkedMapOf<String, Node>()
    private var nextId = 0

    var renameRule: RenameRule = collides

    /** The name `create` gives a document, even when the asked one is free. */
    var createdNameOverride: ((String) -> String)? = null

    /** The n-th mutating call from now on throws before it changes anything. */
    var failAtMutation: Int? = null
        set(value) {
            field = value
            mutationCount = 0
        }

    /**
     * The n-th mutating call from now on, and every later one, throws before it
     * changes anything, until this is cleared: the app stopped there.
     */
    var stopAtMutation: Int? = null
        set(value) {
            field = value
            mutationCount = 0
        }

    /** Whether a renamed document keeps its id, as some providers' do. */
    var keepsIdOnRename = false

    private var unnamedOnceId: String? = null

    /** Runs once, as another program would, just before the next rename. */
    var beforeNextRename: (() -> Unit)? = null

    /** How many `displayName` queries from now on answer null. */
    var displayNamesToWithhold = 0

    /** Runs once, as another program would, just before the next listing. */
    private var beforeNextListing: (() -> Unit)? = null

    /** The calls of `create`, `write`, `rename` and `delete`. */
    var mutationCount = 0
        private set

    /**
     * How a query about a missing document answers: by default it throws, as
     * Android's own provider does; when true it answers null, or no children.
     */
    var missingDocumentsAnswerNull = false

    /** How often each folder was listed, by its id. */
    val listingCountByDirectoryId = mutableMapOf<String, Int>()

    override val rootId = "root"

    override fun children(parentId: String): List<TreeDocument> {
        beforeNextListing?.also { beforeNextListing = null }?.invoke()
        listingCountByDirectoryId.merge(parentId, 1, Int::plus)
        if (missingDocumentsAnswerNull && !exists(parentId)) return emptyList()
        requireDirectory(parentId)
        return nodes.filter { it.value.parentId == parentId }
            .map { (id, node) -> TreeDocument(id, node.name, node.isDirectory) }
    }

    override fun create(parentId: String, name: String, isDirectory: Boolean): String {
        mutate()
        requireDirectory(parentId)
        val wanted = createdNameOverride?.invoke(name) ?: name
        val free = if (isTaken(parentId, wanted)) suffixed(parentId, wanted) else wanted
        return add(Node(free, parentId, isDirectory))
    }

    override fun write(documentId: String, bytes: ByteArray) {
        mutate()
        node(documentId).bytes = bytes.copyOf()
    }

    override fun rename(documentId: String, newName: String): String? {
        beforeNextRename?.also { beforeNextRename = null }?.invoke()
        mutate()
        val node = node(documentId)
        val taken = isTaken(node.parentId, newName)
        return when (val outcome = renameRule(node.name, newName, taken)) {
            RenameOutcome.Refused -> null
            is RenameOutcome.Throws -> throw outcome.exception
            RenameOutcome.Lands -> land(documentId, newName)
            is RenameOutcome.LandsThenThrows -> {
                land(documentId, newName)
                throw outcome.exception
            }
            RenameOutcome.LandsUnnamed -> land(documentId, newName).also { unnamedOnceId = it }
            RenameOutcome.LandsSuffixed -> move(documentId, suffixed(node.parentId, newName))
            is RenameOutcome.LandsAs -> {
                check(!isTaken(node.parentId, outcome.otherName)) { "${outcome.otherName} is taken" }
                move(documentId, outcome.otherName)
            }
        }
    }

    override fun displayName(documentId: String): String? {
        if (displayNamesToWithhold > 0) {
            displayNamesToWithhold--
            return null
        }
        if (missingDocumentsAnswerNull && !exists(documentId)) return null
        if (documentId == unnamedOnceId) {
            unnamedOnceId = null
            return null
        }
        return node(documentId).name
    }

    override fun delete(documentId: String) {
        mutate()
        node(documentId)
        nodes.remove(documentId)
    }

    // ---- Helpers for the tests --------------------------------------------

    /** Put a file at [path], making the folders above it. */
    fun put(path: String, content: String) {
        val parts = path.split('/')
        var parentId = rootId
        for (part in parts.dropLast(1)) {
            parentId = childId(parentId, part) ?: add(Node(part, parentId, true))
        }
        add(Node(parts.last(), parentId, false, content.toByteArray()))
    }

    /** The id of the document at [path] ("" is the root), which must be there. */
    fun idOf(path: String): String =
        if (path.isEmpty()) rootId else requireNotNull(idAt(path)) { "nothing at $path" }

    /** Another program deletes the document at [path], and all it holds. */
    fun deleteDirectly(path: String) = removeTree(idOf(path))

    /** Another program renames or moves the document at [from]; its id stays. */
    fun moveDirectly(from: String, to: String) {
        val node = node(idOf(from))
        node.parentId = idOf(to.substringBeforeLast('/', ""))
        node.name = to.substringAfterLast('/')
    }

    /**
     * The provider will not name the document the current rename leaves at
     * [from], and another program moves it to [to] before the next listing.
     */
    fun loseTrackOfNextRename(from: String, to: String) {
        displayNamesToWithhold = 1
        beforeNextListing = { moveDirectly(from, to) }
    }

    /** The content of the document with [documentId]. */
    fun contentOf(documentId: String): String = String(node(documentId).bytes)

    /** The content of the file at [path], or null when there is none. */
    fun read(path: String): String? = idAt(path)?.let { String(node(it).bytes) }

    /** The names in the folder at [path], sorted, or null when there is no folder. */
    fun names(path: String): List<String>? {
        val id = if (path.isEmpty()) rootId else idAt(path) ?: return null
        return nodes.values.filter { it.parentId == id }.map { it.name }.sorted()
    }

    // ---- Inside -----------------------------------------------------------

    private fun exists(documentId: String) = documentId == rootId || documentId in nodes

    private fun removeTree(documentId: String) {
        nodes.filter { it.value.parentId == documentId }.keys.toList().forEach(::removeTree)
        nodes.remove(documentId)
    }

    private fun idAt(path: String): String? =
        path.split('/').fold(rootId as String?) { id, part -> id?.let { childId(it, part) } }

    private fun childId(parentId: String, name: String): String? =
        nodes.entries.firstOrNull { it.value.parentId == parentId && it.value.name == name }?.key

    private fun isTaken(parentId: String, name: String) = childId(parentId, name) != null

    /** "page.md" becomes "page (1).md": the number goes before the last extension. */
    private fun suffixed(parentId: String, name: String): String {
        val dot = name.lastIndexOf('.')
        val stem = if (dot < 0) name else name.substring(0, dot)
        val extension = if (dot < 0) "" else name.substring(dot)
        return generateSequence(1) { it + 1 }
            .map { "$stem ($it)$extension" }
            .first { !isTaken(parentId, it) }
    }

    private fun add(node: Node): String {
        val id = "doc-${nextId++}"
        nodes[id] = node
        return id
    }

    /** Rename onto [newName], replacing whatever else is there. */
    private fun land(documentId: String, newName: String): String {
        childId(node(documentId).parentId, newName)
            ?.let { if (it != documentId) nodes.remove(it) }
        return move(documentId, newName)
    }

    private fun move(documentId: String, newName: String): String {
        if (keepsIdOnRename) {
            node(documentId).name = newName
            return documentId
        }
        val node = nodes.remove(documentId)!!
        node.name = newName
        return add(node)
    }

    private fun node(documentId: String): Node =
        requireNotNull(nodes[documentId]) { "no document with id $documentId" }

    private fun requireDirectory(documentId: String) {
        if (documentId == rootId) return
        require(node(documentId).isDirectory) { "$documentId is not a folder" }
    }

    private fun mutate() {
        mutationCount++
        val stopped = stopAtMutation?.let { mutationCount >= it } ?: false
        if (stopped || mutationCount == failAtMutation) {
            throw IOException("failure injected at $mutationCount")
        }
    }

    companion object {
        /** A taken name is replaced. */
        val replaces: RenameRule = { _, _, _ -> RenameOutcome.Lands }

        /** A taken name gets a suffix, as Android's own provider does. */
        val collides: RenameRule = { _, newName, isTaken ->
            if (isTaken) RenameOutcome.LandsSuffixed else RenameOutcome.Lands
        }

        /** A free name is taken on; renaming onto a taken one throws [exception]. */
        fun throwsTaken(exception: Exception): RenameRule = { _, _, isTaken ->
            if (isTaken) RenameOutcome.Throws(exception) else RenameOutcome.Lands
        }

        /** A taken name is refused. */
        val refusesTaken: RenameRule = { _, _, isTaken ->
            if (isTaken) RenameOutcome.Refused else RenameOutcome.Lands
        }
    }
}
