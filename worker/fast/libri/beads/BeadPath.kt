package libri.core.sync.beads

/**
 * Where a reading stands in its text at every moment: the bead under each half frame (40 ms), and whether that moment
 * lies inside an island, where it is believed. `frames` and `beads`: how much sound and text it was made from. Kept in
 * pieces of eleven minutes that never change, so one made from another ([Next]) shares what is the same.
 */
class BeadPath private constructor(private val pieces: Array<IntArray>, val size: Int, val frames: Int, val beads: Int) {
    constructor(path: IntArray, inside: BooleanArray, frames: Int, beads: Int) : this(
        Array((path.size + PIECE - 1) / PIECE) { p -> IntArray(minOf(PIECE, path.size - p * PIECE)) { path[p * PIECE + it].let { b -> if (inside[p * PIECE + it]) b or INSIDE else b } } },
        path.size, frames, beads,
    )

    private fun of(i: Int): Int = pieces[i shr SHIFT][i and PIECE - 1]
    internal fun bead(i: Int): Int = of(i) and INSIDE.inv()
    internal fun inside(i: Int): Boolean = of(i) < 0

    private fun at(second: Double): Int = (second * STEPS).toInt().coerceIn(0, maxOf(0, size - 1))

    /** The bead read at `second`, and whether that is believed. */
    fun beadAt(second: Double): Int = if (size == 0) 0 else bead(at(second))
    fun believedAt(second: Double): Boolean = size > 0 && inside(at(second))

    /** How much of the sound is believed, 0 to 1. */
    val share: Double by lazy { if (size == 0) 0.0 else pieces.sumOf { p -> p.count { it < 0 } }.toDouble() / size }

    /** How many pieces it holds that `other` does not. */
    internal fun apart(other: BeadPath): Int = pieces.count { p -> other.pieces.none { it === p } }

    /** Another path of so many half frames, from `last` on: a piece is copied when something in it changes. */
    internal class Next(last: BeadPath?, private val size: Int, private val frames: Int, private val beads: Int) {
        private val pieces = Array((size + PIECE - 1) / PIECE) { last?.pieces?.get(it) ?: IntArray(minOf(PIECE, size - it * PIECE)) }
        private val own = BooleanArray(pieces.size) { last == null }

        fun bead(i: Int): Int = pieces[i shr SHIFT][i and PIECE - 1] and INSIDE.inv()

        fun set(i: Int, bead: Int, inside: Boolean) {
            val p = i shr SHIFT
            val to = if (inside) bead or INSIDE else bead
            if (pieces[p][i and PIECE - 1] == to) return
            if (!own[p]) { pieces[p] = pieces[p].copyOf(); own[p] = true }
            pieces[p][i and PIECE - 1] = to
        }

        /** The path; this is not used after. */
        fun done() = BeadPath(pieces, size, frames, beads)
    }

    /**
     * When each sentence is read: the second its first bead is reached, or -1 where the reading never comes by; and
     * whether that is believed. A sentence read twice has its first believed reading. `starts`: each one's first bead,
     * rising, with one more at the end.
     */
    fun moments(starts: IntArray): Moments {
        val n = starts.size - 1
        val at = IntArray(n) { -1 }
        val sure = BooleanArray(n)
        fun note(k: Int, i: Int) { if (at[k] < 0 || !sure[k] && inside(i)) { at[k] = i; sure[k] = inside(i) } }
        for (i in 1 until size) {
            val a = bead(i - 1)
            val b = bead(i)
            // On to the bead or just past it: a leap, where one island ends and another begins, reads nothing of what it passes.
            if (b <= a || b - a > LEAP) continue
            var k = lastAtOrBefore(starts, n, b)
            while (k >= 0 && starts[k] > a) { if (starts[k] <= b) note(k, i); k-- }
        }
        // A sentence the sound stands on without having come to it: the very first, or the first of an island.
        for (i in 0 until size) if (i == 0 || bead(i) - bead(i - 1) !in 0..LEAP) {
            val k = lastAtOrBefore(starts, n, bead(i))
            if (n > 0 && starts[k] == bead(i)) note(k, i)
        }
        return Moments(at, sure)
    }

    class Moments(private val at: IntArray, private val sure: BooleanArray) {
        fun second(sentence: Int): Double = if (at[sentence] < 0) -1.0 else at[sentence] / STEPS
        fun believed(sentence: Int): Boolean = at[sentence] >= 0 && sure[sentence]
    }

    companion object {
        /** Half frames a second. */
        const val STEPS = 25.0
        private const val LEAP = 3
        private const val SHIFT = 14
        private const val PIECE = 1 shl SHIFT
        /** Beside the bead: the moment is believed. */
        private const val INSIDE = 1 shl 31
    }
}
