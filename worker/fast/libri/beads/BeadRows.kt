package libri.core.sync.beads

/**
 * The search's two inner loops, nearly all of its work: a clip threaded on pieces of the text, each of 2 * `half` beads and
 * begun `half` after the one before. From one frame to the next the thread stays on its bead, steps to the next, or passes
 * one over at a price; it begins and ends on any bead of the piece.
 *
 * `cost` holds [Beads.KINDS] numbers a frame, `pass` one a kind, all 0 to [MOST] (a Short read without its sign). A row's
 * numbers stop at [MOST], and every [LEVEL] frames its least is taken off it, so sixteen bits hold them. The phone has these
 * loops in C as well (app: FastRows), which must give the same numbers as [PlainRows].
 */
interface BeadRows {
    /** What the clip's `n` frames cost on each piece, from the first on, as many as `out` holds. */
    fun fits(cost: ShortArray, n: Int, kind: ByteArray, pass: ShortArray, half: Int, out: IntArray)

    /**
     * The same for the pieces given, and the beads crossed on the way: four numbers a piece, its cost and the beads,
     * counted in the piece, under the clip's quarter, middle and three quarters. Of equal ways staying is taken before a
     * step, a step before passing one over.
     */
    fun lay(cost: ShortArray, n: Int, kind: ByteArray, pass: ShortArray, half: Int, pieces: IntArray, out: IntArray)

    companion object {
        const val MOST = 65535
        const val LEVEL = 16
    }
}

/** [BeadRows] in plain Kotlin: what the numbers are, and what is used where the phone's own does not load. */
object PlainRows : BeadRows {
    private const val K = Beads.KINDS
    private const val MOST = BeadRows.MOST

    /** One piece's row, two beads of none before it, and what passing the bead before each costs. */
    private class Room(half: Int) {
        val row = IntArray(2 * half + 2)
        val over = IntArray(2 * half)
        val frame = IntArray(K)
        var from = 0
        var m = 0

        fun enter(cost: ShortArray, kind: ByteArray, pass: ShortArray, from: Int, m: Int) {
            this.from = from
            this.m = m
            row[0] = MOST
            row[1] = MOST
            for (j in 0 until m) {
                row[j + 2] = cost[kind[from + j].toInt()].toInt() and MOST
                over[j] = if (j > 1) pass[kind[from + j - 1].toInt()].toInt() and MOST else MOST
            }
        }

        fun at(cost: ShortArray, i: Int) { for (k in 0 until K) frame[k] = cost[i * K + k].toInt() and MOST }

        fun level(): Int {
            var least = MOST
            for (j in 2 until m + 2) if (row[j] < least) least = row[j]
            if (least > 0) for (j in 2 until m + 2) if (row[j] < MOST) row[j] -= least
            return least
        }
    }

    private fun size(kind: ByteArray, from: Int, half: Int) = minOf(kind.size - from, 2 * half)

    override fun fits(cost: ShortArray, n: Int, kind: ByteArray, pass: ShortArray, half: Int, out: IntArray) {
        val r = Room(half)
        val row = r.row
        val over = r.over
        val frame = r.frame
        for (w in out.indices) {
            r.enter(cost, kind, pass, w * half, size(kind, w * half, half))
            val from = r.from
            var sum = 0
            for (i in 1 until n) {
                if (i % BeadRows.LEVEL == 0) sum += r.level()
                r.at(cost, i)
                // From the last bead to the first, so the beads before each are still the frame before's.
                for (j in r.m - 1 downTo 0)
                    row[j + 2] = Math.min(Math.min(Math.min(row[j + 2], row[j + 1]), row[j] + over[j]) + frame[kind[from + j].toInt()], MOST)
            }
            out[w] = sum + r.level()
        }
    }

    override fun lay(cost: ShortArray, n: Int, kind: ByteArray, pass: ShortArray, half: Int, pieces: IntArray, out: IntArray) {
        val r = Room(half)
        val row = r.row
        val marks = intArrayOf(n / 4, n / 2, n / 2 + n / 4)
        val under = Array(marks.size) { IntArray(2 * half) }
        for ((q, w) in pieces.withIndex()) {
            r.enter(cost, kind, pass, w * half, size(kind, w * half, half))
            var sum = 0
            var set = 0
            for (i in 1 until n) {
                if (i % BeadRows.LEVEL == 0) sum += r.level()
                r.at(cost, i)
                for (j in r.m - 1 downTo 0) {
                    var best = row[j + 2]
                    var back = 0
                    if (row[j + 1] < best) { best = row[j + 1]; back = 1 }
                    val passed = row[j] + r.over[j]
                    if (passed < best) { best = passed; back = 2 }
                    if (back > 0) for (t in 0 until set) under[t][j] = if (j >= back) under[t][j - back] else 0
                    row[j + 2] = Math.min(best + r.frame[kind[r.from + j].toInt()], MOST)
                }
                if (set < marks.size && i == marks[set]) { for (j in 0 until r.m) under[set][j] = j; set++ }
            }
            sum += r.level()
            var best = 0
            for (j in 1 until r.m) if (row[j + 2] < row[best + 2]) best = j
            out[4 * q] = sum + row[best + 2]
            for (t in marks.indices) out[4 * q + 1 + t] = under[t][best]
        }
    }
}
