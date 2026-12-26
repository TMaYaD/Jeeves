package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The page replacement and its recovery, against a provider in memory.
 *
 * The page holds `A` and the write brings `B`, unless a test says otherwise.
 */
class FolderDocumentsTest {

    private companion object {
        const val FOLDER = "Outcomes"
        const val PAGE = "$FOLDER/page.md"
        const val BACKUP = "$PAGE.jeeves-bak"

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

    private fun FakeDocumentTree.writePage(content: String) =
        FolderDocuments(this).writeAtomically(PAGE, content.toByteArray())

    /** The folder holds the page, with [content], and nothing else. */
    private fun assertClean(tree: FakeDocumentTree, content: String, message: String = "") {
        assertEquals(message, listOf("page.md"), tree.names(FOLDER))
        assertEquals(message, content, tree.read(PAGE))
    }

    @Test
    fun `a rename that lands on the name replaces the page`() {
        val tree = treeWithPage(FakeDocumentTree.replaces)

        tree.writePage("B")

        assertClean(tree, "B")
    }

    @Test
    fun `a rename that lands on another name still replaces the page`() {
        val tree = treeWithPage(FakeDocumentTree.collides)

        tree.writePage("B")

        assertClean(tree, "B")
    }

    @Test
    fun `a refused first rename still replaces the page`() {
        val tree = treeWithPage(FakeDocumentTree.refusesTaken)

        tree.writePage("B")

        assertClean(tree, "B")
    }

    @Test
    fun `a backup with no page is recovered before the write`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val tree = FakeDocumentTree().apply {
                put(BACKUP, "A")
                renameRule = rule
            }

            tree.writePage("B")

            assertClean(tree, "B", ruleName)
        }
    }
}
