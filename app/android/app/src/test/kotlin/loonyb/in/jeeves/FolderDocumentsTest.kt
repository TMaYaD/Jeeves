package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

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
        const val TEMPORARY = "$PAGE.jeeves-tmp"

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

    private fun FakeDocumentTree.writeFails(content: String): IOException =
        assertThrows(IOException::class.java) { writePage(content) }

    @Test
    fun `a provider that refuses every rename keeps the old page`() {
        val tree = treeWithPage(refusesEveryRename)

        tree.writeFails("B")

        assertClean(tree, "A")
    }

    @Test
    fun `an old page set aside under a wrong name is put back`() {
        val tree = treeWithPage { current, new, taken ->
            if (new == "page.md.jeeves-bak") {
                RenameOutcome.LandsAs("$new (1)")
            } else {
                FakeDocumentTree.collides(current, new, taken)
            }
        }

        tree.writeFails("B")

        assertClean(tree, "A")
    }

    @Test
    fun `a refused last rename puts the old page back`() {
        // The first rename, from the temporary document, is refused in one run
        // and lands on another name in the other. Only the backup gets back.
        val firstRenames = mapOf(
            "refused" to RenameOutcome.Refused,
            "on another name" to RenameOutcome.LandsAs("page (1).md"),
        )
        for ((run, firstRename) in firstRenames) {
            val tree = treeWithPage { current, new, _ ->
                when {
                    new != "page.md" || current == "page.md.jeeves-bak" -> RenameOutcome.Lands
                    current == "page.md.jeeves-tmp" -> firstRename
                    else -> RenameOutcome.Refused
                }
            }

            tree.writeFails("B")

            assertClean(tree, "A", run)
        }
    }

    @Test
    fun `an old page that cannot go back is left as the backup, and the next write recovers`() {
        val tree = treeWithPage { _, new, _ ->
            if (new == "page.md") RenameOutcome.Refused else RenameOutcome.Lands
        }

        val failure = tree.writeFails("B")

        assertTrue(failure.message, failure.message!!.contains("page.md.jeeves-bak"))
        assertEquals(listOf("page.md.jeeves-bak"), tree.names(FOLDER))
        assertEquals("A", tree.read(BACKUP))

        tree.renameRule = FakeDocumentTree.collides
        tree.writePage("C")

        assertClean(tree, "C")
    }

    @Test
    fun `a new page is written into a folder that is made for it`() {
        val tree = FakeDocumentTree()

        tree.writePage("B")

        assertClean(tree, "B")
    }

    @Test
    fun `a new page that cannot be renamed leaves the new folder empty`() {
        val tree = FakeDocumentTree().apply { renameRule = refusesEveryRename }

        tree.writeFails("B")

        assertEquals(emptyList<String>(), tree.names(FOLDER))
    }

    @Test
    fun `a temporary document given another name fails the write`() {
        val tree = treeWithPage(FakeDocumentTree.collides).apply {
            createdNameOverride = { "$it (1)" }
        }

        tree.writeFails("B")

        assertClean(tree, "A")
    }

    @Test
    fun `a backup beside the page is removed by the next write`() {
        val tree = treeWithPage(FakeDocumentTree.collides).apply { put(BACKUP, "older") }

        tree.writePage("B")

        assertClean(tree, "B")
    }

    @Test
    fun `a temporary document left behind is removed by the next write`() {
        val tree = treeWithPage(FakeDocumentTree.collides).apply { put(TEMPORARY, "half") }

        tree.writePage("B")

        assertClean(tree, "B")
    }

    @Test
    fun `a backup that cannot be put back stops the write and is kept`() {
        val tree = FakeDocumentTree().apply {
            put(BACKUP, "A")
            renameRule = refusesEveryRename
        }

        tree.writeFails("B")

        assertEquals(listOf("page.md.jeeves-bak"), tree.names(FOLDER))
        assertEquals("A", tree.read(BACKUP))
    }

    @Test
    fun `a failure at any step loses nothing, and the next write works`() {
        // The number of calls that change the folder in a write that succeeds.
        val stepCounts = mapOf("replaces" to 3, "collides" to 6, "refusesTaken" to 6)
        for ((ruleName, rule) in READY_MADE_RULES) {
            val stepCount = stepCounts.getValue(ruleName)
            val unbroken = treeWithPage(rule).apply { failAtMutation = null }
            unbroken.writePage("B")
            assertEquals(ruleName, stepCount, unbroken.mutationCount)

            for (step in 1..stepCount) {
                assertFailureAtStep(ruleName, rule, step, stepCount)
            }
        }
    }

    private fun assertFailureAtStep(ruleName: String, rule: RenameRule, step: Int, stepCount: Int) {
        val context = "$ruleName, failure at step $step"
        val tree = treeWithPage(rule).apply { failAtMutation = step }

        tree.writeFails("B")

        // The last step of a write that set the old page aside deletes the
        // backup, so by then the new page is in place.
        if (step == stepCount && ruleName != "replaces") {
            assertEquals(context, "B", tree.read(PAGE))
            assertEquals(context, "A", tree.read(BACKUP))
        } else if (tree.read(PAGE) != null) {
            assertEquals(context, "A", tree.read(PAGE))
        } else {
            assertEquals(context, "A", tree.read(BACKUP))
        }

        tree.failAtMutation = null
        tree.writePage("C")

        if (ruleName == "collides" && step in 4..5) {
            // Known leftover: the new bytes stay under the suffixed name the
            // provider gave them. A later write does not clean it, because
            // recovery looks only for the `.jeeves-*` names; the vault's next
            // pass removes one of the two files.
            assertEquals(context, listOf("page (1).md", "page.md"), tree.names(FOLDER))
            assertEquals(context, "B", tree.read("$FOLDER/page (1).md"))
            assertEquals(context, "C", tree.read(PAGE))
        } else {
            assertClean(tree, "C", context)
        }
    }

    @Test
    fun `a first write that fails leaves nothing under the name`() {
        // The calls that change the folder, in order: the folder is made, the
        // file is created, and the bytes are written into it.
        val tree = FakeDocumentTree().apply { failAtMutation = 3 }
        val documents = FolderDocuments(tree)

        assertThrows(IOException::class.java) { documents.createIfAbsent(PAGE, "B".toByteArray()) }

        assertNull(tree.read(PAGE))
        assertEquals(emptyList<String>(), tree.names(FOLDER))

        // The next call finds the name free and creates the file again.
        tree.failAtMutation = null
        assertTrue(documents.createIfAbsent(PAGE, "B".toByteArray()))
        assertEquals("B", tree.read(PAGE))
    }

    @Test
    fun `a rename that throws reaches the caller, and the next write recovers`() {
        val failure = IOException("the provider failed")
        val tree = treeWithPage { _, _, _ -> RenameOutcome.Throws(failure) }

        assertSame(failure, tree.writeFails("B"))

        assertEquals("A", tree.read(PAGE))
        assertNull(tree.read(BACKUP))
        assertEquals(listOf("page.md", "page.md.jeeves-tmp"), tree.names(FOLDER))

        tree.renameRule = FakeDocumentTree.collides
        tree.writePage("C")

        assertClean(tree, "C")
    }
}
