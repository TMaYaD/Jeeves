package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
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
    fun `replacing a page lists each folder on its path once`() {
        for ((ruleName, rule) in READY_MADE_RULES - "refusesTaken") {
            val tree = treeWithPage(rule)

            FolderDocuments(tree).writePage("B")

            assertListings(tree, root = 1, folder = 1, message = ruleName)
            assertEquals(ruleName, "B", tree.read(PAGE))
        }
    }

    @Test
    fun `replacing a page whose rename is refused lists its folder again`() {
        val tree = treeWithPage(FakeDocumentTree.refusesTaken)

        FolderDocuments(tree).writePage("B")

        assertListings(tree, root = 1, folder = 2)
        assertEquals("B", tree.read(PAGE))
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
    fun `a page that arrives during the write is replaced, with nothing left over`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val tree = FakeDocumentTree().apply {
                put("$FOLDER/other.md", "x")
                renameRule = rule
                beforeNextRename = { put(PAGE, "from a syncer") }
            }

            FolderDocuments(tree).writePage("B")

            assertEquals(ruleName, listOf("other.md", "page.md"), tree.names(FOLDER))
            assertEquals(ruleName, "B", tree.read(PAGE))
        }
    }

    @Test
    fun `a page moved away during the write is left alone when the rename is refused once`() {
        var refusals = 1
        val tree = FakeDocumentTree().apply {
            put(PAGE, "A")
            put("Archive/other.md", "x")
            renameRule = { current, new, isTaken ->
                if (refusals-- > 0) {
                    RenameOutcome.Refused
                } else {
                    FakeDocumentTree.collides(current, new, isTaken)
                }
            }
            beforeNextRename = { moveDirectly(PAGE, "Archive/page.md") }
        }

        FolderDocuments(tree).writePage("B")

        assertEquals("A", tree.read("Archive/page.md"))
        assertEquals("B", tree.read(PAGE))
        assertEquals(listOf("page.md"), tree.names(FOLDER))
    }

    @Test
    fun `a page moved away and replaced is left alone where a taken name is refused`() {
        val tree = FakeDocumentTree().apply {
            put(PAGE, "A")
            put("Archive/other.md", "x")
            renameRule = FakeDocumentTree.refusesTaken
            beforeNextRename = {
                moveDirectly(PAGE, "Archive/page.md")
                put(PAGE, "from a syncer")
            }
        }
        val movedId = tree.idOf(PAGE)

        FolderDocuments(tree).writePage("B")

        assertEquals(movedId, tree.idOf("Archive/page.md"))
        assertEquals("A", tree.read("Archive/page.md"))
        assertEquals("B", tree.read(PAGE))
        assertEquals(listOf("page.md"), tree.names(FOLDER))
    }

    // Where a taken name gets a suffix, the moved page is not left alone: it is
    // renamed aside where it now is and renamed back. See writeAtomically.
    @Test
    fun `a page moved away and replaced is put back where a taken name is suffixed`() {
        val tree = FakeDocumentTree().apply {
            put(PAGE, "A")
            put("Archive/other.md", "x")
            beforeNextRename = {
                moveDirectly(PAGE, "Archive/page.md")
                put(PAGE, "from a syncer")
            }
        }

        assertThrows(IOException::class.java) { FolderDocuments(tree).writePage("B") }

        assertEquals("A", tree.read("Archive/page.md"))
        assertEquals("from a syncer", tree.read(PAGE))
        assertEquals(listOf("page.md"), tree.names(FOLDER))
    }

    @Test
    fun `new bytes that miss the name a second time are deleted where they went`() {
        var renames = 0
        val tree = treeWithPage { current, new, isTaken ->
            // The first misses the taken name, the second moves the old page
            // aside, the third is the new bytes going onto the freed name.
            if (++renames == 3) {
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

        assertListings(tree, root = 1, folder = 1)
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
