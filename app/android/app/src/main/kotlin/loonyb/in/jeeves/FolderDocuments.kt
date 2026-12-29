package loonyb.`in`.jeeves

/**
 * The folder plugins' work on documents, by `/`-separated path: finding them,
 * creating them and replacing one.
 *
 * Plain Kotlin over a [DocumentTree], with no Android types in it, so the order
 * of the steps and what each failure leaves behind are testable on the JVM.
 */
class FolderDocuments(private val tree: DocumentTree) {

    private companion object {
        /** What a page is renamed to while its replacement takes its name. */
        const val BACKUP_SUFFIX = ".jeeves-bak"
    }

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
     * It is never renamed onto a taken name. Providers answer that in different
     * ways: they replace the file, put the document on another name such as
     * "page (1).md", or throw. So an old page is first renamed to a backup name,
     * the temporary document is then renamed onto the free name, and only then
     * is the backup deleted. Both renames must land on exactly the name asked
     * for. While a page is being replaced its files are only ever called by the
     * page's name, the backup name or the temporary name, so nothing is found by
     * a similar name. A file already at the backup name is treated as a
     * leftover backup of the page.
     *
     * A rename that throws, is refused or lands on another name is undone and
     * fails the write, so a failed write leaves the page as it was rather than
     * leaving nothing there.
     *
     * A crash in the middle leaves a backup and no page, or a page and a
     * backup; the next write recovers from either before it starts. A vault
     * scan can also restore a lone backup, with [restoreBackup].
     *
     * The old page is found by the id its listing gave, and another program may
     * have moved it since: where ids survive a move, the rename follows it. So
     * the folder is listed again once the new page is in place, and the backup
     * is deleted only if that listing shows it, under both its id and the
     * backup name. A document that is not there is never renamed or deleted:
     * where it now is, the page's name may belong to an unrelated file. When
     * that listing fails, so does the write, and the next one cleans up. The
     * undo goes by the same rule once the set-aside rename has answered with
     * the backup name. A backup renamed since then stays where it was put, and
     * if the new page is not in place either, the page's name is left empty.
     * The undo looks for an old page only when this write tried to set one
     * aside and the page is no longer on its name, so a file that has since
     * taken the backup name is left to the next write.
     *
     * What this leaves open:
     *  - another program takes the page's name during the write and the write
     *    is undone: its file is kept and the old page is deleted, so that no
     *    second file stays. The new content is still owed to a later write;
     *  - another program takes the page's name during the write, the provider
     *    puts the new document on another name, and either the app stops before
     *    the undo, or the undo cannot run, or that rename also throws, so the
     *    document's id is not known. Nothing marks that file as ours, so it
     *    stays;
     *  - a page moved between that last listing and the delete is still
     *    deleted: a delete takes only an id;
     *  - a page moved by another program before that listing stays hidden under
     *    the backup name in its new folder. A later write of a page of the same
     *    name there takes it for its own backup: it deletes it, or puts it back
     *    as the page when there is none;
     *  - the rename to the backup name can follow a moved page into a folder
     *    that already has a backup of that name, left by an interrupted write,
     *    and a provider that replaces on rename then overwrites it;
     *  - a file another program puts at the backup name just before the old
     *    page is set aside is overwritten by such a provider too;
     *  - a page another program renames inside its folder just before it is set
     *    aside, where ids survive a rename, cannot be told from the page: the
     *    new page takes the name and the renamed file is deleted as the backup.
     *
     * The page's folder is resolved once. Every name is looked up in its
     * listing, which follows each create, rename and delete made here. It is
     * listed again before the old page is deleted, and to undo a failed
     * replacement.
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
        val backupName = "$name$BACKUP_SUFFIX"

        // A replacement that was interrupted leaves a backup and no page, or a
        // page and a backup. It is recovered before anything else is touched,
        // so the only copy of a page is never thrown away by accident.
        recover(parentId, name, backupName)

        val temporary = freshTemporary(parentId, temporaryName, bytes)
        val old = inListing(parentId, name)
        // The latest ids known, for the undo: a rename may change an id.
        var setAsideId: String? = null
        // Whether the old page is known to have taken the backup name.
        var isSetAside = false
        var temporaryId = temporary
        try {
            if (old != null) {
                val moved = rename(parentId, old.id, backupName)
                setAsideId = moved?.id
                if (moved == null || moved.name != backupName) {
                    throw java.io.IOException("could not set the old $name aside")
                }
                isSetAside = true
            }
            val replaced = rename(parentId, temporary, name)
            temporaryId = replaced?.id ?: temporary
            if (replaced == null || replaced.name != name) {
                throw java.io.IOException("could not replace $name")
            }
        } catch (failure: Exception) {
            undo(parentId, name, backupName, old?.id, setAsideId, isSetAside, temporaryId, failure)
            throw failure
        }
        // The new page is in place: the backup is not needed any more.
        setAsideId?.let { deleteBackup(parentId, backupName, it) }
    }

    /**
     * Delete the old page, set aside as [backupName] with [setAsideId], if it
     * is still that in [parentId]. Another program may have moved or renamed it,
     * so it is looked for in a fresh listing and otherwise left alone.
     */
    private fun deleteBackup(parentId: String, backupName: String, setAsideId: String) {
        val backup = list(parentId)
            .firstOrNull { it.id == setAsideId && it.name == backupName } ?: return
        delete(parentId, backup)
    }

    /**
     * Take back a replacement that failed with [failure], as far as possible.
     *
     * It works from a fresh listing, not from what the renames answered: a
     * provider can throw after the rename took effect. What goes wrong here is
     * dropped, so that the caller sees [failure], except that an old page which
     * cannot be put back into this folder is reported with where it is.
     */
    private fun undo(
        parentId: String,
        name: String,
        backupName: String,
        oldId: String?,
        setAsideId: String?,
        isSetAside: Boolean,
        temporaryId: String,
        failure: Exception,
    ) {
        val children = try {
            list(parentId)
        } catch (error: Exception) {
            // Nothing is known, so nothing is touched: the next write recovers.
            return
        }

        // Only setting the old page aside can have moved it. Once it is known
        // to have taken the backup name, anything else is another program's
        // doing and is left alone. Before that, the rename may have taken
        // effect without saying so: unless the page is still on its name, look
        // for the id the rename answered, and then for the backup name.
        val old = when {
            oldId == null -> null
            isSetAside -> children.firstOrNull { it.id == setAsideId && it.name == backupName }
            children.any { it.id == oldId && it.name == name } -> null
            else -> children.firstOrNull { it.id == setAsideId && it.name != name }
                ?: children.firstOrNull { it.name == backupName }
        }
        val oldPageLeftAt = old?.let {
            try {
                putBack(parentId, name, it)
            } catch (error: Exception) {
                // The rename may have taken effect and then thrown: look again.
                try {
                    list(parentId)
                    if (inListing(parentId, name) != null) null else it.name
                } catch (unlisted: Exception) {
                    "an unknown name"
                }
            }
        }

        // Under the page's name it is the new page, from a rename that worked.
        val temporary = children.firstOrNull { it.id == temporaryId && it.name != name }
        if (temporary != null) {
            try {
                delete(parentId, temporary)
            } catch (error: Exception) {
                // The next write deletes it.
            }
        }

        if (oldPageLeftAt != null) {
            throw java.io.IOException(
                "could not replace $name; the old page is at $oldPageLeftAt",
                failure,
            )
        }
    }

    /**
     * Delete [backup] if the page is there, and otherwise rename it onto the
     * page's name. Null when that is done, and otherwise where the old page is.
     */
    private fun putBack(parentId: String, name: String, backup: TreeDocument): String? {
        if (inListing(parentId, name) != null) {
            delete(parentId, backup)
            return null
        }
        val restored = rename(parentId, backup.id, name)
        return if (restored?.name == name) null else oldPageName(restored, backup.name)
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
        val oldPageLeftAt = putBack(parentId, name, backup) ?: return
        throw notPutBack(name, oldPageLeftAt)
    }

    private fun notPutBack(name: String, oldPageLeftAt: String) =
        java.io.IOException("the previous $name could not be put back and is at $oldPageLeftAt")

    /**
     * Where the old page is after a restore that did not put it on its name:
     * still under [backupName] when the rename was refused, and otherwise
     * wherever the provider put it.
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

    /**
     * Put the page at [path] back from its backup, when only the backup is
     * there. True when the page was put back, and false, with nothing changed,
     * when there is no folder or no backup, or something has the page's name.
     * No folder is created.
     */
    fun restoreBackup(path: String): Boolean {
        val slash = path.lastIndexOf('/')
        val directory = if (slash < 0) "" else path.substring(0, slash)
        val name = path.substring(slash + 1)
        val parentId = documentIdOf(directory) ?: return false
        try {
            list(parentId)
            // Checked before [putBack], which deletes the backup of a page that
            // is there.
            if (inListing(parentId, name) != null) return false
            val backup = inListing(parentId, "$name$BACKUP_SUFFIX") ?: return false
            if (backup.isDirectory) return false
            val oldPageLeftAt = putBack(parentId, name, backup) ?: return true
            throw notPutBack(name, oldPageLeftAt)
        } catch (error: Exception) {
            // What the folder holds now is not known.
            childrenByDirectoryIdCache.remove(parentId)
            throw error
        }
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
}
