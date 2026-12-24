package libri.core.sync

/**
 * A book's text as the search is given it: sentences in reading order, split exactly as the reference does
 * (docs/sync/reference/real.py, sentences_of). The text comes a block a line; each line's white space is folded and a
 * line with no letter dropped; a sentence ends after . ! ? ; : or … followed by any closing quotes or brackets and a
 * space; a piece with no letter is dropped. A sentence's place in characters is the sum of the lengths of those before
 * it, each plus one (Search.c).
 */
object SyncText {
    /** A sentence, and where its first character and just past its last stand in the text. */
    class Piece(val text: String, val start: Int, val end: Int)

    private const val ENDS = ".!?;:…"
    private const val CLOSERS = "\"'”’)]"

    /** Note words in epub:type or role. */
    private val NOTES = setOf(
        "footnote", "footnotes", "endnote", "endnotes", "rearnote", "rearnotes", "note", "notes", "noteref",
        "doc-footnote", "doc-endnote", "doc-endnotes", "doc-noteref",
    )

    /**
     * Whether an element (by its epub:type and role words) is a note or a note's mark. A narrator reads neither, and
     * notes can hold a large share of a book's text, which would throw every place's guess.
     */
    fun isNote(types: String?, role: String?): Boolean =
        listOf(types, role).any { words -> words != null && words.split(' ', '\t', '\n').any { it in NOTES } }

    /**
     * The words of a sentence as `text` holds them, in order: each one's first character and just past its last, two
     * numbers a word. What stands between two white spaces is a word, so they are as many as the sentence's own.
     */
    fun words(text: CharSequence, piece: Piece): IntArray {
        val out = ArrayList<Int>()
        var i = piece.start
        while (i < piece.end) {
            while (i < piece.end && text[i].isWhitespace()) i++
            if (i >= piece.end) break
            out += i
            while (i < piece.end && !text[i].isWhitespace()) i++
            out += i
        }
        return out.toIntArray()
    }

    fun sentences(text: CharSequence): List<Piece> {
        val out = ArrayList<Piece>()
        var lineStart = 0
        while (lineStart <= text.length) {
            var lineEnd = lineStart
            while (lineEnd < text.length && text[lineEnd] != '\n') lineEnd++
            line(text, lineStart, lineEnd, out)
            lineStart = lineEnd + 1
        }
        return out
    }

    private fun line(text: CharSequence, from: Int, to: Int, out: MutableList<Piece>) {
        val folded = StringBuilder()
        val at = ArrayList<Int>()
        var i = from
        while (i < to) {
            while (i < to && text[i].isWhitespace()) i++
            if (i >= to) break
            if (folded.isNotEmpty()) { folded.append(' '); at += i }
            while (i < to && !text[i].isWhitespace()) { folded.append(text[i]); at += i; i++ }
        }
        if (folded.none { it.isLetter() }) return
        var start = 0
        var k = 0
        while (k < folded.length) {
            if (folded[k] in ENDS) {
                var j = k + 1
                while (j < folded.length && folded[j] in CLOSERS) j++
                if (j < folded.length && folded[j] == ' ') {
                    take(folded, start, k + 1, at, out)
                    start = j + 1
                    k = start
                    continue
                }
            }
            k++
        }
        take(folded, start, folded.length, at, out)
    }

    private fun take(folded: CharSequence, a: Int, b: Int, at: List<Int>, out: MutableList<Piece>) {
        if (a >= b) return
        val s = folded.subSequence(a, b).toString()
        if (s.any { it.isLetter() }) out += Piece(s, at[a], at[b - 1] + 1)
    }
}
