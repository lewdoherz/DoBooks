package libri.app.audio

import libri.core.sync.beads.BeadRows
import libri.core.sync.beads.Beads
import libri.core.sync.beads.PlainRows
import java.util.Random

/** The search's inner loops in this project's own C, eight beads at a time (cpp/bead_rows.c): the numbers of [PlainRows], many times sooner. */
object FastRows : BeadRows {
    external override fun fits(cost: ShortArray, n: Int, kind: ByteArray, pass: ShortArray, half: Int, out: IntArray)
    external override fun lay(cost: ShortArray, n: Int, kind: ByteArray, pass: ShortArray, half: Int, pieces: IntArray, out: IntArray)

    /**
     * These where the library loads and gives the plain ones' numbers on a small clip, else the plain ones: a pairing then
     * only takes longer, and the Sync log says so.
     */
    val orPlain: BeadRows by lazy {
        try { System.loadLibrary("beads"); if (agrees()) this else PlainRows } catch (e: UnsatisfiedLinkError) { PlainRows }
    }

    /** Both on a made clip over a made text, its last piece a short one: a few milliseconds. */
    private fun agrees(): Boolean {
        val made = Random(1)
        val half = 61
        val n = 200
        val kind = ByteArray(5 * half + 13) { made.nextInt(Beads.KINDS).toByte() }
        val cost = ShortArray(n * Beads.KINDS) { made.nextInt(2000).toShort() }
        val pass = ShortArray(Beads.KINDS) { made.nextInt(800).toShort() }
        val pieces = IntArray(5) { it }
        fun of(rows: BeadRows) = listOf(
            IntArray(pieces.size).also { rows.fits(cost, n, kind, pass, half, it) },
            IntArray(4 * pieces.size).also { rows.lay(cost, n, kind, pass, half, pieces, it) },
        )
        return of(this).zip(of(PlainRows)).all { (a, b) -> a.contentEquals(b) }
    }
}
