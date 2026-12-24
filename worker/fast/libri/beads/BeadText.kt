package libri.core.sync.beads

import kotlin.math.max
import kotlin.math.sqrt

/**
 * A text as beads on a string (docs/sync/BEADS.md): one for each sound of its letters, of five kinds. The rules stand on
 * letters alone (the reference's letters.py); nothing is looked up. They are English spelling's; a text in another
 * language is first spelled for them ([Letters]).
 */
object Beads {
    const val VOWEL = 0
    const val SOFT = 1
    const val STOP = 2
    const val HISS = 3
    const val PAUSE = 4
    const val KINDS = 5

    /** What passing over a bead costs, a pause's bead less; at half detail no more than [LIGHT]. */
    const val PASS = 3f
    const val PASS_PAUSE = 0.5f
    const val LIGHT = 1.5f

    /**
     * Tells `each` the kind of every bead of `given`, in order, with the index of the letter it stands for. The pause that
     * ends the text has the text's length for its index, and is left out where the text's last mark is itself a pause.
     */
    inline fun of(given: String, letters: Letters, each: (kind: Int, at: Int) -> Unit) {
        val spelled = if (letters == Letters.ENGLISH) null else Spelled(given, letters)
        val text = spelled?.text ?: given
        var last = -1
        var i = 0
        while (i < text.length) {
            val c = low(text[i])
            if (c == '\'' || c == '’') { i++; continue }
            val after = next(text, i + 1)
            val a = if (after < text.length) low(text[after]) else ' '
            if (c in 'a'..'z') {
                if ((c == 't' || c == 's' || c == 'c') && a == 'h') {
                    last = if (c == 't') STOP else HISS
                    each(last, spelled?.at(i) ?: i)
                    i = after + 1
                    continue
                }
                last = when (c) {
                    'a', 'e', 'i', 'o', 'u', 'y' -> VOWEL
                    'l', 'm', 'n', 'r', 'w' -> SOFT
                    's', 'z', 'x', 'j' -> HISS
                    'c' -> if (a == 'e' || a == 'i' || a == 'y') HISS else STOP
                    else -> STOP
                }
                each(last, spelled?.at(i) ?: i)
            } else if (c == ',' || c == ';' || c == ':' || c == '—' || c == '.' || c == '?' || c == '!') {
                last = PAUSE
                each(PAUSE, spelled?.at(i) ?: i)
            }
            i++
        }
        if (last != PAUSE) each(PAUSE, given.length)
    }

    /** How many beads `text` has. */
    fun sizeOf(text: String, letters: Letters): Int { var n = 0; of(text, letters) { _, _ -> n++ }; return n }

    /** Capitals to small letters, one for one, so every letter keeps its index. */
    fun low(c: Char): Char = if (c in 'A'..'Z') c + 32 else if (c.code < 128) c else c.lowercaseChar()

    /** The index of the next character that is no apostrophe. */
    fun next(text: String, from: Int): Int { var i = from; while (i < text.length && (text[i] == '\'' || text[i] == '’')) i++; return i }

    /** The bead each word of `text` begins on, counted from the text's first; a word is what stands between two spaces. */
    fun words(text: String, letters: Letters): List<Word> {
        val out = ArrayList<Word>()
        var i = 0
        while (i < text.length) {
            while (i < text.length && text[i].isWhitespace()) i++
            if (i >= text.length) break
            var e = i
            while (e < text.length && !text[e].isWhitespace()) e++
            out += Word(i, e, -1)
            i = e
        }
        var n = 0
        var w = 0
        val first = IntArray(out.size) { -1 }
        of(text, letters) { _, at -> while (w < out.size && at >= out[w].end) w++; if (w < out.size && first[w] < 0) first[w] = n; n++ }
        // A word with no letter (a dash, a number) has no bead: it goes with the word before it.
        return out.mapIndexedNotNull { k, x -> if (first[k] < 0) null else Word(x.start, x.end, first[k], k) }
    }

    /** A word: its first character, just past its last, its first bead, and its number among the text's words. */
    class Word(val start: Int, val end: Int, val bead: Int, val nth: Int = 0)
}

/** The beads of a book's sentences one after another. */
class BeadText(sentences: List<String>, letters: Letters) {
    /** The bead each sentence begins on; one more at the end, the count of them all. */
    val starts = IntArray(sentences.size + 1)
    val kind: ByteArray
    val size: Int get() = kind.size

    /** Each kind's pattern: a 1 in its own place, 0 elsewhere, each column rescaled by how often the kind occurs. */
    internal val rows = Array(Beads.KINDS) { FloatArray(Beads.KINDS) }

    /** Whether the rules could read the text at all: one in another alphabet gives next to no beads but its pauses. */
    val readable: Boolean

    init {
        var all = ByteArray(1 shl 16)
        var n = 0
        for ((k, s) in sentences.withIndex()) {
            starts[k] = n
            Beads.of(s, letters) { kind, _ -> if (n == all.size) all = all.copyOf(2 * n); all[n++] = kind.toByte() }
        }
        starts[sentences.size] = n
        kind = all.copyOf(n)
        val share = DoubleArray(Beads.KINDS)
        for (b in kind) share[b.toInt()]++
        readable = n - share[Beads.PAUSE] >= LEAST_READ * sentences.sumOf { it.length.toLong() }
        for (c in 0 until Beads.KINDS) {
            val p = share[c] / max(1, n)
            val sd = sqrt(p * (1 - p)) + 1e-6
            for (r in 0 until Beads.KINDS) rows[r][c] = (((if (r == c) 1.0 else 0.0) - p) / sd).toFloat()
        }
    }
}

/** The sounds a text must have for each of its characters: English has about 0.75. */
private const val LEAST_READ = 0.4

/** The last of the first `n` of a rising row that is `v` or less; 0 when none is. Of equal ones, the last. */
internal fun lastAtOrBefore(row: IntArray, n: Int, v: Int): Int {
    var lo = 0
    var hi = n - 1
    while (lo < hi) { val mid = (lo + hi + 1) ushr 1; if (row[mid] <= v) lo = mid else hi = mid - 1 }
    return lo
}
