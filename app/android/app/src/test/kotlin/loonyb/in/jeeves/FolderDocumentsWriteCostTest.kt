package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.IOException

/** What one page write costs the provider in folder listings. */
class FolderDocumentsWriteCostTest {

    private companion object {
        const val FOLDER = "Outcomes"
        const val PAGE = "$FOLDER/page.md"

        val refusesEveryRename: RenameRule = { _, _, _ -> RenameOutcome.Refused }

        val READY_MADE_RULES = mapOf(
            "replaces" to FakeDocumentTree.replaces,
            "collides" to FakeDocumentTree.collides,
            "refusesTaken" to FakeDocumentTree.refusesTaken,
        )
    }

    private fun treeWithPage(rule: RenameRule) = FakeDocumentTree().apply {
        put(PAGE, "A")
        renameRule = rule
    }

    private fun FolderDocuments.writePage(content: String) =
        writeAtomically(PAGE, content.toByteArray())

    /** How often the root and the page's folder were listed. */
    private fun assertListings(
        tree: FakeDocumentTree,
        root: Int,
        folder: Int,
        message: String = "",
    ) = assertEquals(
        message,
        mapOf(tree.idOf("") to root, tree.idOf(FOLDER) to folder),
        tree.listingCountByDirectoryId.toMap(),
    )

    private fun FolderDocuments.read(tree: FakeDocumentTree): String? =
        documentIdForRead(PAGE)?.let(tree::contentOf)

    @Test
    fun `replacing a page whose rename lands on its name lists its folder twice`() {
        val tree = treeWithPage(FakeDocumentTree.replaces)

        FolderDocuments(tree).writePage("B")

        assertListings(tree, root = 1, folder = 2)
        assertEquals("B", tree.read(PAGE))
    }

    @Test
    fun `replacing a page whose rename misses its name lists its folder again`() {
        for ((ruleName, rule) in READY_MADE_RULES - "replaces") {
            val tree = treeWithPage(rule)

            FolderDocuments(tree).writePage("B")

            assertListings(tree, root = 1, folder = 2, message = ruleName)
            assertEquals(ruleName, "B", tree.read(PAGE))
        }
    }

    @Test
    fun `writing a page back lists its folder once to check it and twice to replace it`() {
        val tree = treeWithPage(FakeDocumentTree.collides)
        val documents = FolderDocuments(tree)
        documents.children(FOLDER)
        tree.listingCountByDirectoryId.clear()

        // The vault's write-back: a read that may use what is remembered, a
        // read that may not, and the write.
        documents.documentIdForRead(PAGE)
        documents.documentIdOf(PAGE)
        documents.writePage("B")

        assertEquals(3, tree.listingCountByDirectoryId[tree.idOf(FOLDER)])
    }

    @Test
    fun `a new page that lands on its name lists each folder once`() {
        val tree = FakeDocumentTree().apply { put("$FOLDER/other.md", "x") }

        FolderDocuments(tree).writePage("B")

        assertListings(tree, root = 1, folder = 1)
    }

    @Test
    fun `a new page whose rename is refused lists its folder again and fails`() {
        val tree = FakeDocumentTree().apply {
            put("$FOLDER/other.md", "x")
            renameRule = refusesEveryRename
        }

        assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertListings(tree, root = 1, folder = 2)
        assertEquals(listOf("other.md"), tree.names(FOLDER))
    }

    @Test
    fun `a page that arrives during the write is kept, unless the provider writes over it`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val tree = FakeDocumentTree().apply {
                put("$FOLDER/other.md", "x")
                renameRule = rule
                beforeNextRename = { put(PAGE, "from a syncer") }
            }

            // A provider whose rename replaces the file cannot be stopped from
            // doing so; with any other, the write fails and is owed.
            if (ruleName == "replaces") {
                FolderDocuments(tree).writePage("B")
            } else {
                assertThrows(ruleName, IOException::class.java) {
                    FolderDocuments(tree).writePage("B")
                }
            }

            assertEquals(ruleName, listOf("other.md", "page.md"), tree.names(FOLDER))
            val kept = if (ruleName == "replaces") "B" else "from a syncer"
            assertEquals(ruleName, kept, tree.read(PAGE))
        }
    }

    @Test
    fun `a page moved away during the write is left alone when the rename is refused once`() {
        var refusals = 1
        val tree = FakeDocumentTree().apply {
            put(PAGE, "A")
            put("Archive/other.md", "x")
            keepsIdOnRename = true
            renameRule = { current, new, isTaken ->
                if (refusals-- > 0) {
                    RenameOutcome.Refused
                } else {
                    FakeDocumentTree.collides(current, new, isTaken)
                }
            }
            beforeNextRename = { moveDirectly(PAGE, "Archive/page.md") }
        }
        val movedId = tree.idOf(PAGE)

        assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertEquals(movedId, tree.idOf("Archive/page.md"))
        assertEquals("A", tree.read("Archive/page.md"))
        assertEquals(emptyList<String>(), tree.names(FOLDER))
    }

    @Test
    fun `a page moved away and replaced is left alone where a taken name is refused`() {
        val tree = FakeDocumentTree().apply {
            put(PAGE, "A")
            put("Archive/other.md", "x")
            keepsIdOnRename = true
            renameRule = FakeDocumentTree.refusesTaken
            beforeNextRename = {
                moveDirectly(PAGE, "Archive/page.md")
                put(PAGE, "from a syncer")
            }
        }
        val movedId = tree.idOf(PAGE)

        assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertEquals(movedId, tree.idOf("Archive/page.md.jeeves-bak"))
        assertEquals("A", tree.read("Archive/page.md.jeeves-bak"))
        assertEquals("from a syncer", tree.read(PAGE))
        assertEquals(listOf("page.md"), tree.names(FOLDER))
    }

    @Test
    fun `a page moved away and replaced is left alone where a taken name is suffixed`() {
        val tree = FakeDocumentTree().apply {
            put(PAGE, "A")
            put("Archive/other.md", "x")
            keepsIdOnRename = true
            beforeNextRename = {
                moveDirectly(PAGE, "Archive/page.md")
                put(PAGE, "from a syncer")
            }
        }
        val movedId = tree.idOf(PAGE)

        assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertEquals(movedId, tree.idOf("Archive/page.md.jeeves-bak"))
        assertEquals("A", tree.read("Archive/page.md.jeeves-bak"))
        assertEquals("from a syncer", tree.read(PAGE))
        assertEquals(listOf("page.md"), tree.names(FOLDER))
    }

    @Test
    fun `a moved page survives when the file put on its name disappears mid-write`() {
        val tree = FakeDocumentTree().apply {
            put(PAGE, "A")
            put("Archive/other.md", "x")
            keepsIdOnRename = true
            beforeNextRename = {
                moveDirectly(PAGE, "Archive/page.md")
                put(PAGE, "from a syncer")
                beforeNextRename = { deleteDirectly(PAGE) }
            }
        }
        val movedId = tree.idOf(PAGE)

        FolderDocuments(tree).writePage("B")

        assertEquals(movedId, tree.idOf("Archive/page.md.jeeves-bak"))
        assertEquals("A", tree.read("Archive/page.md.jeeves-bak"))
        assertEquals(listOf("other.md", "page.md.jeeves-bak"), tree.names("Archive"))
        assertEquals("B", tree.read(PAGE))
    }

    /** A page about to be moved to another folder, just before it is set aside. */
    private fun treeWithPageAboutToMove(rule: RenameRule, replaced: Boolean) =
        treeWithPage(rule).apply {
            put("Archive/other.md", "x")
            keepsIdOnRename = true
            beforeNextRename = {
                moveDirectly(PAGE, "Archive/page.md")
                if (replaced) put(PAGE, "from a syncer")
            }
        }

    @Test
    fun `a page moved just before it is set aside is not deleted`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            for (replaced in listOf(false, true)) {
                val context = "$ruleName, a new page put on the name: $replaced"
                val tree = treeWithPageAboutToMove(rule, replaced)
                val movedId = tree.idOf(PAGE)

                // A page put on the name is kept, and fails the write, unless
                // the provider writes over it.
                val kept = replaced && ruleName != "replaces"
                if (kept) {
                    assertThrows(context, IOException::class.java) {
                        FolderDocuments(tree).writePage("B")
                    }
                } else {
                    FolderDocuments(tree).writePage("B")
                }

                val movedPath = "Archive/page.md.jeeves-bak"
                assertEquals(context, movedId, tree.idOf(movedPath))
                assertEquals(context, "A", tree.read(movedPath))
                assertEquals(
                    context,
                    listOf("other.md", "page.md.jeeves-bak"),
                    tree.names("Archive"),
                )
                assertEquals(context, listOf("page.md"), tree.names(FOLDER))
                assertEquals(context, if (kept) "from a syncer" else "B", tree.read(PAGE))
            }
        }
    }

    @Test
    fun `a page moved into a folder with a page of that name leaves both as they were`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val tree = treeWithPage(rule).apply {
                put("Archive/page.md", "another page")
                keepsIdOnRename = true
                beforeNextRename = { moveDirectly(PAGE, "Archive/moved.md") }
            }
            val movedId = tree.idOf(PAGE)

            FolderDocuments(tree).writePage("B")

            assertEquals(ruleName, "another page", tree.read("Archive/page.md"))
            assertEquals(ruleName, movedId, tree.idOf("Archive/page.md.jeeves-bak"))
            assertEquals(ruleName, "A", tree.read("Archive/page.md.jeeves-bak"))
            assertEquals(ruleName, "B", tree.read(PAGE))
        }
    }

    /** A page set aside, and then moved by [to] during the last rename. */
    private fun treeWithBackupAboutToMove(rule: RenameRule, to: String) =
        treeWithPage(rule).apply {
            put("Archive/other.md", "x")
            keepsIdOnRename = true
            beforeNextRename = {
                beforeNextRename = { moveDirectly("$PAGE.jeeves-bak", to) }
            }
        }

    @Test
    fun `a page moved during the last rename is not deleted`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val movedPath = "Archive/page.md.jeeves-bak"
            val tree = treeWithBackupAboutToMove(rule, movedPath)
            val movedId = tree.idOf(PAGE)

            FolderDocuments(tree).writePage("B")

            assertEquals(ruleName, movedId, tree.idOf(movedPath))
            assertEquals(ruleName, "A", tree.read(movedPath))
            assertEquals(ruleName, listOf("page.md"), tree.names(FOLDER))
            assertEquals(ruleName, "B", tree.read(PAGE))
        }
    }

    @Test
    fun `a backup renamed inside its folder during the last rename is kept`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val tree = treeWithBackupAboutToMove(rule, "$FOLDER/kept.md")

            FolderDocuments(tree).writePage("B")

            assertEquals(ruleName, listOf("kept.md", "page.md"), tree.names(FOLDER))
            assertEquals(ruleName, "A", tree.read("$FOLDER/kept.md"))
            assertEquals(ruleName, "B", tree.read(PAGE))
        }
    }

    @Test
    fun `a backup renamed inside its folder is not taken back by the undo`() {
        val lastRenames = mapOf(
            "took effect" to RenameOutcome::LandsThenThrows,
            "did nothing" to RenameOutcome::Throws,
        )
        for ((ruleName, rule) in READY_MADE_RULES) {
            for ((effect, outcome) in lastRenames) {
                val context = "$ruleName, the last rename $effect"
                val failure = IllegalStateException("the provider failed")
                val throwingLast: RenameRule = { current, new, isTaken ->
                    if (current == "page.md.jeeves-tmp") {
                        outcome(failure)
                    } else {
                        rule(current, new, isTaken)
                    }
                }
                val tree = treeWithBackupAboutToMove(throwingLast, "$FOLDER/kept.md")
                val oldId = tree.idOf(PAGE)

                val error = assertThrows(context, IllegalStateException::class.java) {
                    FolderDocuments(tree).writePage("B")
                }

                assertSame(context, failure, error)
                assertEquals(context, oldId, tree.idOf("$FOLDER/kept.md"))
                assertEquals(context, "A", tree.read("$FOLDER/kept.md"))
                val newPage = if (effect == "took effect") "B" else null
                assertEquals(context, newPage, tree.read(PAGE))
                val names = listOfNotNull("kept.md", newPage?.let { "page.md" })
                assertEquals(context, names, tree.names(FOLDER))
            }
        }
    }

    @Test
    fun `a listing that fails after the last rename fails the write and loses nothing`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val failure = IllegalStateException("no listing")
            val tree = treeWithPage(rule)
            tree.beforeNextRename = {
                tree.beforeNextRename = { tree.beforeNextListing = { throw failure } }
            }
            val documents = FolderDocuments(tree)

            val error = assertThrows(ruleName, IllegalStateException::class.java) {
                documents.writePage("B")
            }

            assertSame(ruleName, failure, error)
            assertEquals(ruleName, "B", tree.read(PAGE))
            assertEquals(ruleName, "A", tree.read("$PAGE.jeeves-bak"))

            documents.writePage("C")

            assertEquals(ruleName, listOf("page.md"), tree.names(FOLDER))
            assertEquals(ruleName, "C", tree.read(PAGE))
        }
    }

    @Test
    fun `a moved page survives an app that stops right after setting it aside`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val tree = treeWithPageAboutToMove(rule, replaced = false)
            val movedId = tree.idOf(PAGE)
            // Create, write and the set-aside rename are made; nothing after.
            tree.stopAtMutation = 4

            assertThrows(ruleName, IOException::class.java) { FolderDocuments(tree).writePage("B") }
            tree.stopAtMutation = null

            val movedPath = "Archive/page.md.jeeves-bak"
            assertEquals(ruleName, movedId, tree.idOf(movedPath))
            assertEquals(ruleName, "A", tree.read(movedPath))

            FolderDocuments(tree).writePage("C")

            assertEquals(ruleName, listOf("page.md"), tree.names(FOLDER))
            assertEquals(ruleName, "C", tree.read(PAGE))
            assertEquals(ruleName, "A", tree.read(movedPath))
        }
    }

    @Test
    fun `new bytes that miss the name a second time are deleted where they went`() {
        var renames = 0
        val tree = treeWithPage { current, new, isTaken ->
            // The first moves the old page aside, the second is the new bytes
            // going onto the freed name.
            if (++renames == 2) {
                RenameOutcome.LandsAs("page (2).md")
            } else {
                FakeDocumentTree.collides(current, new, isTaken)
            }
        }

        assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertEquals(listOf("page.md"), tree.names(FOLDER))
        assertEquals("A", tree.read(PAGE))
    }

    @Test
    fun `a rename that lands on the name but reports no name has replaced the page`() {
        lateinit var tree: FakeDocumentTree
        tree = treeWithPage { _, _, _ ->
            tree.displayNamesToWithhold = 1
            RenameOutcome.Lands
        }

        FolderDocuments(tree).writePage("B")

        assertEquals(listOf("page.md"), tree.names(FOLDER))
        assertEquals("B", tree.read(PAGE))
    }

    @Test
    fun `new bytes that miss the name and report no name are still deleted`() {
        var renames = 0
        lateinit var tree: FakeDocumentTree
        tree = treeWithPage { current, new, isTaken ->
            if (++renames == 2) {
                tree.displayNamesToWithhold = 1
                RenameOutcome.LandsAs("page (2).md")
            } else {
                FakeDocumentTree.collides(current, new, isTaken)
            }
        }

        assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertEquals(listOf("page.md"), tree.names(FOLDER))
        assertEquals("A", tree.read(PAGE))
    }

    @Test
    fun `a restore that takes another name says where the old page is`() {
        var renames = 0
        val tree = treeWithPage { current, new, isTaken ->
            when (++renames) {
                // The new bytes miss the freed name, and so does the old page.
                2 -> RenameOutcome.LandsAs("page (2).md")
                3 -> RenameOutcome.LandsAs("page (7).md")
                else -> FakeDocumentTree.collides(current, new, isTaken)
            }
        }

        val error = assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertEquals("could not replace page.md; the old page is at page (7).md", error.message)
        assertEquals("A", tree.read("$FOLDER/page (7).md"))
        assertEquals(listOf("page (7).md"), tree.names(FOLDER))
    }

    @Test
    fun `an interrupted page restored onto another name says where it is`() {
        val tree = FakeDocumentTree().apply {
            put("$PAGE.jeeves-bak", "A")
            renameRule = { _, _, _ -> RenameOutcome.LandsAs("page (7).md") }
        }

        val error = assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertEquals("the previous page.md could not be put back and is at page (7).md", error.message)
        assertEquals("A", tree.read("$FOLDER/page (7).md"))
    }

    @Test
    fun `a restored page whose name cannot be found is not reported as null`() {
        var renames = 0
        lateinit var tree: FakeDocumentTree
        tree = treeWithPage { current, new, isTaken ->
            when (++renames) {
                2 -> RenameOutcome.LandsAs("page (2).md")
                3 -> {
                    tree.loseTrackOfNextRename("$FOLDER/page (7).md", "Archive/page.md")
                    RenameOutcome.LandsAs("page (7).md")
                }
                else -> FakeDocumentTree.collides(current, new, isTaken)
            }
        }
        tree.put("Archive/other.md", "x")

        val error = assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertEquals("could not replace page.md; the old page is at an unknown name", error.message)
        assertEquals("A", tree.read("Archive/page.md"))
    }

    @Test
    fun `an interrupted page whose restored name cannot be found is not reported as null`() {
        lateinit var tree: FakeDocumentTree
        tree = FakeDocumentTree().apply {
            put("$PAGE.jeeves-bak", "A")
            put("Archive/other.md", "x")
            renameRule = { _, _, _ ->
                tree.loseTrackOfNextRename("$FOLDER/page (7).md", "Archive/page.md")
                RenameOutcome.LandsAs("page (7).md")
            }
        }

        val error = assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertEquals(
            "the previous page.md could not be put back and is at an unknown name",
            error.message,
        )
        assertEquals("A", tree.read("Archive/page.md"))
    }

    @Test
    fun `reading a page just written lists nothing`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val tree = treeWithPage(rule)
            val documents = FolderDocuments(tree)
            documents.writePage("B")
            tree.listingCountByDirectoryId.clear()

            assertEquals(ruleName, "B", documents.read(tree))

            assertEquals(ruleName, emptyMap<String, Int>(), tree.listingCountByDirectoryId.toMap())
            assertEquals(ruleName, listOf("page.md"), tree.names(FOLDER))
        }
    }

    @Test
    fun `after a write that throws, the next read and write list the folder again`() {
        val tree = treeWithPage(FakeDocumentTree.collides)
        val documents = FolderDocuments(tree)
        tree.failAtMutation = 3
        assertThrows(IOException::class.java) { documents.writePage("B") }
        tree.failAtMutation = null
        tree.listingCountByDirectoryId.clear()

        assertEquals("A", documents.read(tree))
        assertEquals(mapOf(tree.idOf(FOLDER) to 1), tree.listingCountByDirectoryId.toMap())

        tree.listingCountByDirectoryId.clear()
        documents.writePage("C")

        assertListings(tree, root = 1, folder = 2)
        assertEquals("C", tree.read(PAGE))
        assertEquals(listOf("page.md"), tree.names(FOLDER))
    }

    @Test
    fun `writing into a folder that does not exist creates it once`() {
        val tree = FakeDocumentTree()

        FolderDocuments(tree).writePage("B")

        assertListings(tree, root = 1, folder = 1)
        assertEquals(listOf(FOLDER), tree.names(""))
    }
}
