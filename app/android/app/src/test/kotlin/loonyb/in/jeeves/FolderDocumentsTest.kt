package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.FileNotFoundException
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

        /** A file the user made, named as a provider would name a copy. */
        const val USERS = "$FOLDER/page (1).md"

        /** The calls that change the folder in a replacement that succeeds. */
        const val REPLACEMENT_STEPS = 5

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
        val tree = treeWithPage { current, new, _ ->
            if (current == "page.md.jeeves-tmp" && new == "page.md") {
                RenameOutcome.Refused
            } else {
                RenameOutcome.Lands
            }
        }

        tree.writeFails("B")

        assertClean(tree, "A")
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

    /**
     * A page `A` beside a file of the user's, under one of the ready-made rules.
     */
    private fun treeWithUsersFile(rule: RenameRule) =
        treeWithPage(rule).apply { put(USERS, "mine") }

    /** The folder holds the page, with [content], and the user's file. */
    private fun assertCleanBesideUsersFile(
        tree: FakeDocumentTree,
        content: String,
        message: String,
    ) {
        assertEquals(message, listOf("page (1).md", "page.md"), tree.names(FOLDER))
        assertEquals(message, content, tree.read(PAGE))
        assertEquals(message, "mine", tree.read(USERS))
    }

    /**
     * Nothing is lost by a write of `B` that got no further than [step]: the page
     * holds `A`, or only the backup does, or both are there.
     */
    private fun assertNothingLost(tree: FakeDocumentTree, step: Int, message: String) {
        assertEquals(message, if (step == 4) null else if (step == 5) "B" else "A", tree.read(PAGE))
        assertEquals(message, if (step >= 4) "A" else null, tree.read(BACKUP))
    }

    @Test
    fun `a write that stops at any step loses nothing, and the next one leaves no copy`() {
        // What the next write costs, by the step the first one stopped at.
        val nextStepCounts = listOf(5, 6, 6, 7, 6)
        for ((ruleName, rule) in READY_MADE_RULES) {
            for (step in 1..REPLACEMENT_STEPS) {
                val context = "$ruleName, stopped at step $step"
                fun stoppedTree() = treeWithUsersFile(rule).also { tree ->
                    tree.stopAtMutation = step
                    tree.writeFails("B")
                    tree.stopAtMutation = null
                }

                val tree = stoppedTree()
                assertNothingLost(tree, step, context)
                tree.writePage("C")
                assertEquals(context, nextStepCounts[step - 1], tree.mutationCount)
                assertCleanBesideUsersFile(tree, "C", context)

                // The next write stops too, at each of its own steps.
                for (nextStep in 1..nextStepCounts[step - 1]) {
                    val again = "$context, then at step $nextStep"
                    val twice = stoppedTree()
                    twice.stopAtMutation = nextStep
                    twice.writeFails("C")
                    twice.stopAtMutation = null

                    twice.writePage("D")

                    assertCleanBesideUsersFile(twice, "D", again)
                }
            }
        }
    }

    @Test
    fun `one failure at any step loses nothing, and the next write works`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val unbroken = treeWithUsersFile(rule).apply { failAtMutation = null }
            unbroken.writePage("B")
            assertEquals(ruleName, REPLACEMENT_STEPS, unbroken.mutationCount)

            for (step in 1..REPLACEMENT_STEPS) {
                val context = "$ruleName, failure at step $step"
                val tree = treeWithUsersFile(rule).apply { failAtMutation = step }

                tree.writeFails("B")

                // The last step deletes the backup, so the new page is in place.
                // Before that, the undo puts the old one back.
                val isLast = step == REPLACEMENT_STEPS
                assertEquals(context, if (isLast) "B" else "A", tree.read(PAGE))
                assertEquals(context, if (isLast) "A" else null, tree.read(BACKUP))

                tree.failAtMutation = null
                tree.writePage("C")
                assertCleanBesideUsersFile(tree, "C", context)
            }
        }
    }

    @Test
    fun `a new page stopped at any step is written cleanly by the next write`() {
        // Create, write and rename.
        val newPageSteps = 3
        for ((ruleName, rule) in READY_MADE_RULES) {
            fun treeWithoutPage() = FakeDocumentTree().apply {
                put(USERS, "mine")
                renameRule = rule
            }
            val unbroken = treeWithoutPage().apply { failAtMutation = null }
            unbroken.writePage("B")
            assertEquals(ruleName, newPageSteps, unbroken.mutationCount)

            for (step in 1..newPageSteps) {
                val context = "$ruleName, stopped at step $step"
                val tree = treeWithoutPage().apply { stopAtMutation = step }
                tree.writeFails("B")
                tree.stopAtMutation = null

                tree.writePage("C")

                assertCleanBesideUsersFile(tree, "C", context)
            }
        }
    }

    /**
     * The two renames of a replacement, with the content the page keeps when the
     * write fails at that rename.
     */
    private val replacementRenames = listOf(
        Triple("page.md" to "page.md.jeeves-bak", "setting aside", "A"),
        Triple("page.md.jeeves-tmp" to "page.md", "the last one", "B"),
    )

    /**
     * [test] on a page whose [rename] answers [outcome], with a provider that
     * gives a renamed document a new id and with one that keeps it.
     */
    private fun forEitherId(
        rename: Pair<String, String>,
        outcome: RenameOutcome,
        test: (FakeDocumentTree, String) -> Unit,
    ) {
        for (keepsId in listOf(false, true)) {
            val tree = treeWithPage { current, new, _ ->
                if (current to new == rename) outcome else RenameOutcome.Lands
            }.apply { keepsIdOnRename = keepsId }

            test(tree, "keeps the id: $keepsId")
        }
    }

    @Test
    fun `a rename that takes effect and then throws is undone`() {
        val outcome = RenameOutcome.LandsThenThrows(IOException("the provider failed"))
        for ((rename, run, kept) in replacementRenames) {
            forEitherId(rename, outcome) { tree, ids ->
                assertThrows("$run, $ids", IOException::class.java) { tree.writePage("B") }

                assertClean(tree, kept, "$run, $ids")
            }
        }
    }

    @Test
    fun `a rename that takes effect but gives no name has saved the page`() {
        for ((rename, run, _) in replacementRenames) {
            forEitherId(rename, RenameOutcome.LandsUnnamed) { tree, ids ->
                tree.writePage("B")

                assertClean(tree, "B", "$run, $ids")
            }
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

        assertClean(tree, "A")

        tree.renameRule = FakeDocumentTree.collides
        tree.writePage("C")

        assertClean(tree, "C")
    }

    @Test
    fun `a provider that throws for a taken name still saves the page`() {
        val refusals = listOf(
            FileNotFoundException("no free name"),
            IllegalStateException("Failed to rename"),
            IllegalArgumentException("bad name"),
            UnsupportedOperationException("no rename"),
        )
        for (refusal in refusals) {
            val tree = treeWithPage(FakeDocumentTree.throwsTaken(refusal))

            tree.writePage("B")

            assertClean(tree, "B", refusal.javaClass.simpleName)
        }
    }

    @Test
    fun `a security exception from either rename reaches the caller and keeps the page`() {
        val denied = SecurityException("no access")
        val throwingRenames = mapOf(
            "setting aside" to ("page.md" to "page.md.jeeves-bak"),
            "the last one" to ("page.md.jeeves-tmp" to "page.md"),
        )
        for ((run, throwingRename) in throwingRenames) {
            val tree = treeWithPage { current, new, _ ->
                if (current to new == throwingRename) {
                    RenameOutcome.Throws(denied)
                } else {
                    RenameOutcome.Lands
                }
            }

            assertSame(run, denied, assertThrows(SecurityException::class.java) { tree.writePage("B") })

            assertClean(tree, "A", run)
        }
    }

    @Test
    fun `a file of the user's with a similar name is never touched`() {
        val rules = mapOf("saved" to FakeDocumentTree.collides, "failed" to refusesEveryRename)
        for ((run, rule) in rules) {
            val tree = treeWithPage(rule).apply { put("$FOLDER/page (1).md", "mine") }

            if (run == "saved") tree.writePage("B") else tree.writeFails("B")

            assertEquals(run, listOf("page (1).md", "page.md"), tree.names(FOLDER))
            assertEquals(run, "mine", tree.read("$FOLDER/page (1).md"))
        }
    }

    @Test
    fun `a page that appears before the last rename is kept and the write fails`() {
        for (hasOldPage in listOf(true, false)) {
            val context = "old page: $hasOldPage"
            val tree = FakeDocumentTree().apply {
                put("$FOLDER/other.md", "x")
                if (hasOldPage) put(PAGE, "A")
                renameRule = FakeDocumentTree.collides
            }
            val appear = { tree.put(PAGE, "from a syncer") }
            // With an old page, the last rename is the second one.
            tree.beforeNextRename =
                if (hasOldPage) ({ tree.beforeNextRename = appear }) else appear

            tree.writeFails("B")

            assertEquals(context, listOf("other.md", "page.md"), tree.names(FOLDER))
            assertEquals(context, "from a syncer", tree.read(PAGE))
        }
    }

    @Test
    fun `a file that takes the backup name while a page is created is left alone`() {
        for (keepsId in listOf(false, true)) {
            val context = "keeps the id: $keepsId"
            val failure = IOException("the provider failed")
            val tree = FakeDocumentTree().apply {
                put("$FOLDER/other.md", "x")
                keepsIdOnRename = keepsId
                renameRule = { _, _, _ -> RenameOutcome.LandsThenThrows(failure) }
            }
            lateinit var arrivedId: String
            tree.beforeNextRename = {
                tree.put(BACKUP, "from a syncer")
                arrivedId = tree.idOf(BACKUP)
            }

            assertSame(context, failure, tree.writeFails("B"))

            assertEquals(
                context,
                listOf("other.md", "page.md", "page.md.jeeves-bak"),
                tree.names(FOLDER),
            )
            assertEquals(context, "B", tree.read(PAGE))
            assertEquals(context, arrivedId, tree.idOf(BACKUP))
            assertEquals(context, "from a syncer", tree.contentOf(arrivedId))
        }
    }

    @Test
    fun `a file that takes the backup name before the page is set aside is left alone`() {
        val rules = mapOf(
            "collides" to FakeDocumentTree.collides,
            "refusesTaken" to FakeDocumentTree.refusesTaken,
            "throwsTaken" to FakeDocumentTree.throwsTaken(IOException("the name is taken")),
        )
        for ((run, rule) in rules) {
            for (keepsId in listOf(false, true)) {
                val context = "$run, keeps the id: $keepsId"
                val tree = treeWithPage(rule).apply { keepsIdOnRename = keepsId }
                lateinit var arrivedId: String
                tree.beforeNextRename = {
                    tree.put(BACKUP, "from a syncer")
                    arrivedId = tree.idOf(BACKUP)
                }

                tree.writeFails("B")

                assertEquals(context, listOf("page.md", "page.md.jeeves-bak"), tree.names(FOLDER))
                assertEquals(context, "A", tree.read(PAGE))
                assertEquals(context, arrivedId, tree.idOf(BACKUP))
                assertEquals(context, "from a syncer", tree.contentOf(arrivedId))
            }
        }
    }

    /**
     * A page whose last rename throws [failure], and whose restore then takes
     * effect and throws too, after running [onRestore].
     */
    private fun treeWithThrowingRestore(
        failure: IOException,
        onRestore: (FakeDocumentTree) -> Unit = {},
    ): FakeDocumentTree {
        val tree = treeWithPage(FakeDocumentTree.replaces)
        tree.renameRule = { current, new, _ ->
            when (current to new) {
                "page.md.jeeves-tmp" to "page.md" -> RenameOutcome.Throws(failure)
                "page.md.jeeves-bak" to "page.md" -> {
                    onRestore(tree)
                    RenameOutcome.LandsThenThrows(IOException("the restore failed"))
                }
                else -> RenameOutcome.Lands
            }
        }
        return tree
    }

    @Test
    fun `a restore that takes effect and then throws passes the first failure on`() {
        for (keepsId in listOf(false, true)) {
            val context = "keeps the id: $keepsId"
            val failure = IOException("the provider failed")
            val tree = treeWithThrowingRestore(failure).apply { keepsIdOnRename = keepsId }

            assertSame(context, failure, tree.writeFails("B"))

            assertClean(tree, "A", context)
        }
    }

    @Test
    fun `a restore that throws where the folder cannot be listed reports an unknown location`() {
        val failure = IOException("the provider failed")
        val tree = treeWithThrowingRestore(failure) {
            it.beforeNextListing = { throw IOException("the listing failed") }
        }

        val reported = tree.writeFails("B")

        assertEquals(
            "could not replace page.md; the old page is at an unknown name",
            reported.message,
        )
        assertSame(failure, reported.cause)
        assertClean(tree, "A")
    }

    // ---- Restoring a page from its backup ----------------------------------

    private fun FakeDocumentTree.restorePage() = FolderDocuments(this).restoreBackup(PAGE)

    private fun treeWithBackupOnly(rule: RenameRule = FakeDocumentTree.collides) =
        FakeDocumentTree().apply {
            put(BACKUP, "A")
            renameRule = rule
        }

    /** The folder holds only the backup, with its content. */
    private fun assertBackupKept(tree: FakeDocumentTree) {
        assertEquals(listOf("page.md.jeeves-bak"), tree.names(FOLDER))
        assertEquals("A", tree.read(BACKUP))
    }

    @Test
    fun `a backup with no page is put back on request`() {
        for ((ruleName, rule) in READY_MADE_RULES) {
            val tree = treeWithBackupOnly(rule)

            assertTrue(ruleName, tree.restorePage())

            assertClean(tree, "A", ruleName)
            assertEquals(ruleName, 1, tree.mutationCount)
        }
    }

    @Test
    fun `a backup beside its page is not put back and nothing changes`() {
        val tree = treeWithPage(FakeDocumentTree.replaces).apply { put(BACKUP, "old") }

        assertFalse(tree.restorePage())

        assertEquals("A", tree.read(PAGE))
        assertEquals("old", tree.read(BACKUP))
        assertEquals(0, tree.mutationCount)
    }

    @Test
    fun `there is nothing to put back without a backup`() {
        val tree = FakeDocumentTree().apply { put("$FOLDER/other.md", "x") }

        assertFalse(tree.restorePage())

        assertEquals(0, tree.mutationCount)
    }

    @Test
    fun `a restore in a folder that is not there creates none`() {
        val tree = FakeDocumentTree()

        assertFalse(tree.restorePage())

        assertEquals(emptyList<String>(), tree.names(""))
        assertEquals(0, tree.mutationCount)
    }

    @Test
    fun `a folder with the backup's name is left alone`() {
        val tree = FakeDocumentTree().apply { put("$BACKUP/inside.md", "x") }

        assertFalse(tree.restorePage())

        assertEquals("x", tree.read("$BACKUP/inside.md"))
        assertEquals(0, tree.mutationCount)
    }

    @Test
    fun `a refused restore throws and keeps the backup`() {
        val tree = treeWithBackupOnly(refusesEveryRename)

        val failure = assertThrows(IOException::class.java) { tree.restorePage() }

        assertEquals(
            "the previous page.md could not be put back and is at page.md.jeeves-bak",
            failure.message,
        )
        assertBackupKept(tree)
    }

    @Test
    fun `a security exception from a restore reaches the caller and keeps the backup`() {
        val refused = SecurityException("no permission")
        val tree = treeWithBackupOnly { _, _, _ -> RenameOutcome.Throws(refused) }

        assertSame(refused, assertThrows(SecurityException::class.java) { tree.restorePage() })

        assertBackupKept(tree)
    }

    @Test
    fun `a restore that lands on another name throws and names it`() {
        val tree = treeWithBackupOnly { _, _, _ -> RenameOutcome.LandsAs("page (1).md") }

        val failure = assertThrows(IOException::class.java) { tree.restorePage() }

        assertEquals(
            "the previous page.md could not be put back and is at page (1).md",
            failure.message,
        )
        assertEquals("A", tree.read(USERS))
    }

    @Test
    fun `a restore can be tried again after it failed`() {
        val tree = treeWithBackupOnly(refusesEveryRename)
        val documents = FolderDocuments(tree)
        assertThrows(IOException::class.java) { documents.restoreBackup(PAGE) }

        tree.renameRule = FakeDocumentTree.collides

        assertTrue(documents.restoreBackup(PAGE))
        assertClean(tree, "A")
    }
}
