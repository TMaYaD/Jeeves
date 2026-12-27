package loonyb.`in`.jeeves

/**
 * The folder plugins' work on documents, by `/`-separated path: finding them,
 * creating them and replacing one.
 *
 * Plain Kotlin over a [DocumentTree], with no Android types in it, so the order
 * of the steps and what each failure leaves behind are testable on the JVM.
 */
class FolderDocuments(private val tree: DocumentTree) {

    /**
     * The last listing of each folder: its id to its children by name.
     *
     * [documentIdForRead] answers from it between calls, and [writeAtomically]
     * works from the listing it has just made. Whatever changes the tree looks
     * at the provider first. It is held in memory and never saved.
     */
    private val childrenByDirectoryIdCache =
        mutableMapOf<String, MutableMap<String, TreeDocument>>()

    fun children(path: String): List<TreeDocument> {
        val parentId = documentIdOf(path) ?: return emptyList()
        return list(parentId)
    }

    /** The id at [path], from a fresh listing of each folder on the way. */
    fun documentIdOf(path: String): String? {
        var id = tree.rootId
        if (path.isEmpty()) return id
        for (part in path.split('/')) {
            id = list(id).firstOrNull { it.name == part }?.id ?: return null
        }
        return id
    }

    /**
     * The id at [path], for reading it, or null when there is nothing there.
     *
     * A folder listed before is not listed again, so a remembered id may be
     * stale. The document found that way is asked for its name, which is one
     * row. Anything short of a match walks again with [documentIdOf], so only a
     * fresh listing can say "not there".
     *
     * A match does not prove the document is still at [path]. A caller that
     * overwrites or removes on the strength of what it reads uses
     * [documentIdOf].
     */
    fun documentIdForRead(path: String): String? {
        if (path.isEmpty()) return tree.rootId
        var usedCache = false
        try {
            var id = tree.rootId
            var found: TreeDocument? = null
            for (part in path.split('/')) {
                val remembered = childrenByDirectoryIdCache[id]
                if (remembered != null) usedCache = true else list(id)
                found = childrenByDirectoryIdCache.getValue(id)[part]
                id = found?.id ?: break
            }
            if (!usedCache) return found?.id
            // Only the document itself is checked. Where ids survive a move, a
            // page or a folder above it that another app moved is still read at
            // its old path until its old parent is listed again. Android's own
            // provider is not affected: its ids are paths.
            if (found != null && tree.displayName(found.id) == found.name) return found.id
        } catch (error: RuntimeException) {
            // Android's own provider throws for a document that is gone.
            if (!usedCache) throw error
        }
        return documentIdOf(path)
    }

    /**
     * What [open] makes of the document at [path], or null when there is none.
     *
     * With [allowRememberedId] the document is found by [documentIdForRead].
     * One found that way can be gone by the time it is opened, so when [open]
     * answers null or fails, the path is looked up again with [documentIdOf].
     */
    fun <T : Any> openForRead(path: String, allowRememberedId: Boolean, open: (String) -> T?): T? {
        if (allowRememberedId) {
            val remembered = documentIdForRead(path) ?: return null
            try {
                open(remembered)?.let { return it }
            } catch (error: java.io.IOException) {
                // The fresh lookup below answers, or fails for itself.
            } catch (error: RuntimeException) {
                // As above.
            }
        }
        return documentIdOf(path)?.let(open)
    }

    /** List [directoryId] and remember it. The first of two equal names wins. */
    private fun list(directoryId: String): List<TreeDocument> {
        val children = tree.children(directoryId)
        val byName = mutableMapOf<String, TreeDocument>()
        for (child in children) byName.putIfAbsent(child.name, child)
        childrenByDirectoryIdCache[directoryId] = byName
        return children
    }

    /** Delete [document] from [parentId], and forget it. */
    private fun delete(parentId: String, document: TreeDocument) {
        tree.delete(document.id)
        // Some providers still answer for a document in their bin.
        childrenByDirectoryIdCache[parentId]?.remove(document.name)
    }

    /** The directory document for [path], creating each missing level. */
    private fun ensureDirectory(path: String): String {
        var id = tree.rootId
        if (path.isEmpty()) return id
        for (part in path.split('/')) {
            val existing = list(id).firstOrNull { it.name == part }
            id = existing?.id ?: tree.create(id, part, isDirectory = true)
        }
        return id
    }

    fun createFile(path: String): String {
        val slash = path.lastIndexOf('/')
        val directory = if (slash < 0) "" else path.substring(0, slash)
        return createFileIn(ensureDirectory(directory), path.substring(slash + 1))
    }

    private fun createFileIn(parentId: String, name: String): String {
        val created = tree.create(parentId, name, isDirectory = false)
        // Providers rename on a collision ("name (1)"); a file the other devices
        // cannot find by name is worse than a failed write.
        val actual = tree.displayName(created)
        if (actual != name) {
            tree.delete(created)
            throw java.io.IOException("the storage provider renamed $name to $actual")
        }
        childrenByDirectoryIdCache[parentId]?.put(name, TreeDocument(created, name, false))
        return created
    }

    /**
     * Create the file at [path] with [bytes], unless it is already there.
     *
     * When the write fails, the document is removed before the failure is
     * reported, so the next setup normally finds the name free and creates
     * the file again. The removal is best-effort: a provider that refuses it
     * keeps the document, and the next setup then reads the empty or
     * half-written file as whole and refuses the folder.
     */
    fun createIfAbsent(path: String, bytes: ByteArray): Boolean {
        if (documentIdOf(path) != null) return false
        createFilled(
            create = { createFile(path) },
            fill = { document -> tree.write(document, bytes) },
            discard = { document -> tree.delete(document) },
        )
        return true
    }

    /**
     * Replace the file at [path] with [bytes], through a temporary document and
     * a rename.
     *
     * The document tree has no atomic replace: a document is written by opening
     * it, and a rename is the only way one document takes another's place. So
     * the bytes go to a sibling temporary document and that document is renamed
     * onto the page's name.
     *
     * How that rename behaves is the provider's business, and the three
     * behaviours are handled:
     *
     *  - it lands on the name: the page is replaced, and the old page is gone
     *    with it;
     *  - it lands on another name (a provider that renames on a collision):
     *    the old page is moved aside to a backup name first, so the name is
     *    free and the rename lands on it exactly;
     *  - it fails: the same fallback runs.
     *
     * The fallback keeps the old page until the new one is in place. The old
     * page is renamed to a backup name, the document holding the new bytes is
     * renamed onto the name, and only then is the backup deleted. If any of
     * those steps fails, the backup is renamed back onto the name, so a failed
     * write leaves the page as it was rather than leaving nothing there. An old
     * page that cannot be put back is left under the backup name when that
     * rename is refused, or under the other name the provider gives it.
     *
     * A crash in the middle leaves a backup and no page, or a page and a
     * backup; the next write recovers from either before it starts.
     *
     * The page's folder is resolved once. Every name is looked up in its
     * listing, which follows each create, rename and delete made here. It is
     * listed again when the first rename does not land on the page's name, so
     * the fallback takes for the old page only what is there now: another
     * program may have moved the page away, or put one there, since.
     *
     * The temporary and backup names do not end in `.md`, so a leftover of
     * either is never listed as a page.
     */
    fun writeAtomically(path: String, bytes: ByteArray) {
        val slash = path.lastIndexOf('/')
        val directory = if (slash < 0) "" else path.substring(0, slash)
        val name = path.substring(slash + 1)
        val parentId = ensureDirectory(directory)
        try {
            list(parentId)
            replace(parentId, name, bytes)
        } catch (error: Exception) {
            // What the folder holds now is not known.
            childrenByDirectoryIdCache.remove(parentId)
            throw error
        }
    }

    /** The replacement of [name] in [parentId], which has just been listed. */
    private fun replace(parentId: String, name: String, bytes: ByteArray) {
        val temporaryName = "$name.jeeves-tmp"
        val backupName = "$name.jeeves-bak"

        // A replacement that was interrupted leaves a backup and no page, or a
        // page and a backup. It is recovered before anything else is touched,
        // so the only copy of a page is never thrown away by accident.
        recover(parentId, name, backupName)

        val temporary = freshTemporary(parentId, temporaryName, bytes)
        val renamed = rename(parentId, temporary, name)
        if (renamed != null && renamed.name == name) {
            // The provider put the document on the name: the page is replaced.
            return
        }

        // The provider either renamed the document onto another name (a
        // collision) or refused the rename. Either way the document holding the
        // new bytes is under a name of its own, and the old page is moved aside
        // so that the name is free for the rename that follows.
        val candidate = renamed?.id ?: temporary
        val candidateName = if (renamed == null) tree.displayName(temporary) else renamed.name
        list(parentId)
        val old = inListing(parentId, name)
        var backup: String? = null
        if (old != null) {
            val moved = rename(parentId, old.id, backupName)
            if (moved == null || moved.name != backupName) {
                // The old page could not be moved aside: it stays where it is,
                // and the write fails rather than losing it.
                if (moved != null) rename(parentId, moved.id, name)
                discard(parentId, candidateName, name)
                throw java.io.IOException("could not set the old $name aside")
            }
            backup = moved.id
        }

        val replaced = rename(parentId, candidate, name)
        if (replaced != null && replaced.name == name) {
            // The new page is in place: the backup is not needed any more.
            deleteChild(parentId, backupName)
            return
        }
        // The replacement failed: the old page goes back where it was. A rename
        // that missed again has moved the new bytes to yet another name.
        val leftoverName = if (replaced == null) candidateName else replaced.name
        if (backup != null) {
            val restored = rename(parentId, backup, name)
            if (restored == null || restored.name != name) {
                discard(parentId, leftoverName, name)
                val oldPageName = oldPageName(restored, backupName)
                throw java.io.IOException("could not replace $name; the old page is at $oldPageName")
            }
        }
        discard(parentId, leftoverName, name)
        throw java.io.IOException("could not replace $name")
    }

    /**
     * Put a page back after a replacement that was interrupted.
     *
     * A crash between moving the old page aside and putting the new one in
     * place leaves a backup and no page: the backup is renamed back onto the
     * name. A crash after the new page is in place leaves a page and a backup:
     * the backup is a leftover, and it is deleted.
     */
    private fun recover(parentId: String, name: String, backupName: String) {
        val backup = inListing(parentId, backupName) ?: return
        if (inListing(parentId, name) != null) {
            deleteChild(parentId, backupName)
            return
        }
        val restored = rename(parentId, backup.id, name)
        if (restored == null || restored.name != name) {
            val oldPageName = oldPageName(restored, backupName)
            throw java.io.IOException("the previous $name could not be put back and is at $oldPageName")
        }
    }

    /**
     * Where the old page is after a restore that did not put it on its name:
     * still at the backup when the rename was refused, and otherwise wherever
     * the provider put it.
     */
    private fun oldPageName(restored: Renamed?, backupName: String): String =
        if (restored == null) backupName else restored.name ?: "an unknown name"

    /**
     * A temporary document holding [bytes], beside the page.
     *
     * A temporary document left behind by an earlier crash is deleted first: it
     * would collide with the one written here. It holds the bytes of a write
     * that did not finish, and the page itself is either there or in the
     * backup, so it is never the only copy of anything.
     */
    private fun freshTemporary(
        parentId: String,
        temporaryName: String,
        bytes: ByteArray,
    ): String {
        deleteChild(parentId, temporaryName)
        val document = createFileIn(parentId, temporaryName)
        tree.write(document, bytes)
        return document
    }

    /** Delete the file at [path]. A file that is not there is not an error. */
    fun remove(path: String) {
        val slash = path.lastIndexOf('/')
        val directory = if (slash < 0) "" else path.substring(0, slash)
        val parentId = documentIdOf(directory) ?: return
        list(parentId)
        deleteChild(parentId, path.substring(slash + 1))
    }

    /** The child of [parentId] called [name], as of its last listing. */
    private fun inListing(parentId: String, name: String): TreeDocument? =
        childrenByDirectoryIdCache.getValue(parentId)[name]

    /** Delete the child of [parentId] called [name], if its listing has one. */
    private fun deleteChild(parentId: String, name: String) {
        val child = inListing(parentId, name) ?: return
        delete(parentId, child)
    }

    /** A document after a rename: its new id, and the name it ended up with. */
    private class Renamed(val id: String, val name: String?)

    /** Rename a child of [parentId], and follow it in the folder's listing. */
    private fun rename(parentId: String, documentId: String, newName: String): Renamed? {
        val newId = tree.rename(documentId, newName) ?: return null
        val actual = tree.displayName(newId)
        if (actual == null) {
            // The provider will not say where the document went: look.
            list(parentId)
            val listed = childrenByDirectoryIdCache.getValue(parentId).values
            return Renamed(newId, listed.firstOrNull { it.id == newId }?.name)
        }
        val listing = childrenByDirectoryIdCache.getValue(parentId)
        listing.values.removeAll { it.id == documentId }
        listing[actual] = TreeDocument(newId, actual, false)
        return Renamed(newId, actual)
    }

    /**
     * Delete the document called [candidateName], unless it is the page itself.
     *
     * A document that was renamed onto another name — a provider that renames
     * on a collision — is left in the folder otherwise, and a leftover that
     * ends in `.md` would be listed as a page of its own.
     */
    private fun discard(parentId: String, candidateName: String?, name: String) {
        if (candidateName == null || candidateName == name) return
        deleteChild(parentId, candidateName)
    }
}
