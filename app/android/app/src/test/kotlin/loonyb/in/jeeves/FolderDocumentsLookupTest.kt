package loonyb.`in`.jeeves

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Looking a page up to read it, and what the lookup costs the provider in
 * folder listings, against a provider in memory.
 */
class FolderDocumentsLookupTest {

    private companion object {
        const val FOLDER = "Outcomes"
        const val PAGE = "$FOLDER/page.md"
    }

    private val tree = FakeDocumentTree()
    private val documents = FolderDocuments(tree)

    /** The content found at [path] by a read lookup, or null when it is absent. */
    private fun read(path: String): String? =
        documents.documentIdForRead(path)?.let(tree::contentOf)

    private fun listedOnce(vararg directories: String) =
        directories.associate { tree.idOf(it) to 1 }

    private fun assertListings(expected: Map<String, Int>) =
        assertEquals(expected, tree.listingCountByDirectoryId.toMap())

    /** [test] for both answers a provider may give about a missing document. */
    private fun forBothProviders(test: FolderDocumentsLookupTest.() -> Unit) {
        for (answersNull in listOf(false, true)) {
            FolderDocumentsLookupTest().apply {
                tree.missingDocumentsAnswerNull = answersNull
                test()
            }
        }
    }

    @Test
    fun `pages of a listed folder are found without listing it again`() {
        val names = (1..50).map { "page-$it.md" }
        names.forEach { tree.put("$FOLDER/$it", it) }
        documents.children("")
        documents.children(FOLDER)
        tree.listingCountByDirectoryId.clear()

        names.forEach { assertEquals(it, read("$FOLDER/$it")) }

        assertListings(emptyMap())
    }

    @Test
    fun `a cold lookup lists each folder on the path once, and the next page none`() {
        tree.put("a/b/one.md", "1")
        tree.put("a/b/two.md", "2")

        assertEquals("1", read("a/b/one.md"))
        assertListings(listedOnce("", "a", "a/b"))

        tree.listingCountByDirectoryId.clear()
        assertEquals("2", read("a/b/two.md"))
        assertListings(emptyMap())
    }

    @Test
    fun `an absent page is confirmed by one listing of each folder on its path`() {
        tree.put(PAGE, "A")

        assertNull(read("$FOLDER/other.md"))
        assertListings(listedOnce("", FOLDER))

        tree.listingCountByDirectoryId.clear()
        assertNull(read("$FOLDER/other.md"))
        assertListings(listedOnce("", FOLDER))
    }

    @Test
    fun `a remembered page that cannot be opened is looked up again`() {
        val failures = listOf<() -> String?>(
            { null },
            { throw java.io.IOException("gone") },
            { throw IllegalArgumentException("gone") },
        )
        for (failure in failures) {
            tree.put(PAGE, "old")
            read(PAGE)
            var replaced = false

            val content = documents.openForRead(PAGE, allowRememberedId = true) { id ->
                if (replaced) {
                    tree.contentOf(id)
                } else {
                    // Another program replaces the page between lookup and open.
                    tree.deleteDirectly(PAGE)
                    tree.put(PAGE, "new")
                    replaced = true
                    failure()
                }
            }

            assertEquals("new", content)
            tree.deleteDirectly(PAGE)
        }
    }

    @Test
    fun `a page deleted by another program is absent`() = forBothProviders {
        tree.put(PAGE, "A")
        assertEquals("A", read(PAGE))

        tree.deleteDirectly(PAGE)

        assertNull(read(PAGE))
    }

    @Test
    fun `a page renamed or added by another program is seen`() {
        tree.put(PAGE, "A")
        assertEquals("A", read(PAGE))

        tree.moveDirectly(PAGE, "$FOLDER/renamed.md")
        tree.put("$FOLDER/added.md", "new")

        assertNull(read(PAGE))
        assertEquals("A", read("$FOLDER/renamed.md"))
        assertEquals("new", read("$FOLDER/added.md"))
    }

    @Test
    fun `a page in a folder made again is found`() = forBothProviders {
        tree.put(PAGE, "A")
        assertEquals("A", read(PAGE))

        tree.deleteDirectly(FOLDER)
        tree.put(PAGE, "B")

        assertEquals("B", read(PAGE))
    }

    @Test
    fun `a folder known only by its id and made again is found`() = forBothProviders {
        tree.put(PAGE, "A")
        documents.children("")

        tree.deleteDirectly(FOLDER)
        tree.put(PAGE, "B")

        assertEquals("B", read(PAGE))
    }

    @Test
    fun `a removed page is absent`() {
        tree.put(PAGE, "A")
        assertNotNull(read(PAGE))

        documents.remove(PAGE)

        assertNull(read(PAGE))
    }

    @Test
    fun `removing a page another program moved away deletes nothing`() {
        tree.put(PAGE, "A")
        tree.put("Archive/other.md", "x")
        assertEquals("A", read(PAGE))

        tree.moveDirectly(PAGE, "Archive/page.md")
        documents.remove(PAGE)

        assertEquals("A", tree.read("Archive/page.md"))
    }
}
