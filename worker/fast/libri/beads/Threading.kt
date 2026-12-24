package libri.core.sync.beads

/**
 * Sound threaded on beads (the reference's beads.c, checked against its numbers in BeadsPortTest). From one frame to the
 * next the thread stays on its bead, steps to the next, or passes one over at a price. `cost` holds [Beads.KINDS] numbers a
 * frame: what a bead of each kind costs there. `light`: half detail, where passing a bead costs less.
 */
internal object Threading {
    private const val K = Beads.KINDS
    private const val FAR = 1e30f

    /** What passing over a bead of each kind costs. */
    private fun passes(light: Boolean) = FloatArray(K) { if (it == Beads.PAUSE) Beads.PASS_PAUSE else if (light) Beads.LIGHT else Beads.PASS }

    /** How many pieces of 2 * half beads, half apart, a text of `m` beads has. */
    fun pieces(m: Int, half: Int): Int = (maxOf(1, m - half) + half - 1) / half

    /**
     * A clip's costs as the search's rows take them: whole numbers, [UNIT] to one, all moved up by one amount so none is
     * under zero. A thread has one of them for every frame, so the move comes off its sum again.
     */
    private class Whole(cost: FloatArray, val n: Int, light: Boolean) {
        private val up = -minOf(0f, cost.min())
        val cost = ShortArray(cost.size) { short(cost[it] + up) }
        val pass = passes(light).let { p -> ShortArray(K) { short(p[it]) } }
        private fun short(v: Float): Short = Math.round(v * UNIT).coerceIn(0, BeadRows.MOST).toShort()
        /** A thread's sum as its cost a frame. */
        fun each(sum: Int): Float = sum / UNIT / n - up
    }

    /** Every piece's cost of the clip, a frame's: the least of any thread on it. */
    fun fits(rows: BeadRows, cost: FloatArray, n: Int, kind: ByteArray, light: Boolean, half: Int): FloatArray {
        val c = Whole(cost, n, light)
        val out = IntArray(pieces(kind.size, half))
        rows.fits(c.cost, n, kind, c.pass, half, out)
        return FloatArray(out.size) { c.each(out[it]) }
    }

    /** A clip laid on some pieces: each one's cost a frame, and the beads under the clip's quarter, middle and three quarters. */
    class Laid(val which: IntArray, val fits: FloatArray, val quarter: IntArray, val middle: IntArray, val three: IntArray)

    /** As [fits] on the pieces `which`, and the beads crossed on the way. */
    fun lay(rows: BeadRows, cost: FloatArray, n: Int, kind: ByteArray, light: Boolean, half: Int, which: IntArray): Laid {
        val c = Whole(cost, n, light)
        val out = IntArray(4 * which.size)
        rows.lay(c.cost, n, kind, c.pass, half, which, out)
        fun under(mark: Int) = IntArray(which.size) { which[it] * half + out[4 * it + mark] }
        return Laid(which, FloatArray(which.size) { c.each(out[4 * it]) }, under(1), under(2), under(3))
    }

    /**
     * Nailed at both ends: frame `f` on bead `b`, frame `g` on bead `d`, those between threaded into `path`. No table over
     * [MOST] is held: a longer hole is halved at its middle frame, where the least of the ways in and the ways out meet.
     * False when the ends cannot be joined. `cost` is at half detail, from frame 0 of the whole sound.
     */
    fun nail(cost: Costs, f: Int, b: Int, g: Int, d: Int, kind: ByteArray, path: IntArray): Boolean {
        val n = g - f + 1
        val m = d - b + 1
        if (n < 1 || m < 1 || m - 1 > 2L * (n - 1)) return false
        if (m == 1) { java.util.Arrays.fill(path, f, g + 1, b); return true }
        if (n.toLong() * m <= MOST || n < 4) return table(cost, f, b, n, m, kind, path)
        val h = n / 2
        val into = ways(cost, f, b, h, m, kind, back = false)
        val out = ways(cost, f + h, b, n - h, m, kind, back = true)
        val pass = passes(true)
        var best = FAR
        var at = -1
        var on = -1
        for (j in 0 until m) if (into[j] < NEVER) for (s in 0..2) {
            if (j + s >= m || out[j + s] >= NEVER) continue
            val sum = into[j] + out[j + s] + if (s == 2) pass[kind[b + j + 1].toInt()] else 0f
            if (sum < best) { best = sum; at = j; on = j + s }
        }
        return at >= 0 && nail(cost, f, b, f + h - 1, b + at, kind, path) && nail(cost, f + h, b + on, g, d, kind, path)
    }

    private fun table(cost: Costs, f: Int, b: Int, n: Int, m: Int, kind: ByteArray, path: IntArray): Boolean {
        val pass = passes(true)
        val how = ByteArray(n * m)
        val row = FloatArray(m) { FAR }
        val c = FloatArray(K)
        cost.at(f, c)
        row[0] = c[kind[b].toInt()]
        for (i in 1 until n) {
            cost.at(f + i, c)
            var one = FAR; var two = FAR; var over = 0f; var least = FAR
            for (j in 0 until m) {
                val k = kind[b + j].toInt()
                val up = row[j]
                var best = up; var s = 0
                if (one < best) { best = one; s = 1 }
                if (two + over < best) { best = two + over; s = 2 }
                val v = if (best < NEVER) best + c[k] else FAR
                row[j] = v; how[i * m + j] = s.toByte(); if (v < least) least = v
                two = one; one = up; over = pass[k]
            }
            if (i % LEVEL == 0) for (j in 0 until m) if (row[j] < NEVER) row[j] -= least
        }
        if (row[m - 1] >= NEVER) return false
        var j = m - 1
        for (i in n - 1 downTo 0) { path[f + i] = b + j; if (i > 0) j -= how[i * m + j].toInt() }
        return true
    }

    /** The least cost from the first frame on the first bead to the last frame on every bead; back: from every bead at the first frame to the last corner. */
    private fun ways(cost: Costs, f: Int, b: Int, n: Int, m: Int, kind: ByteArray, back: Boolean): FloatArray {
        val pass = passes(true)
        val row = FloatArray(m) { FAR }
        val c = FloatArray(K)
        cost.at(if (back) f + n - 1 else f, c)
        // Walked back, the beads are counted from the last one, and turned round at the end.
        fun bead(j: Int) = kind[if (back) b + m - 1 - j else b + j].toInt()
        row[0] = c[bead(0)]
        for (i in 1 until n) {
            cost.at(if (back) f + n - 1 - i else f + i, c)
            var one = FAR; var two = FAR; var over = 0f; var least = FAR
            val hi = minOf(m.toLong(), 2L * i + 1).toInt()
            for (j in 0 until hi) {
                val k = bead(j)
                val up = row[j]
                val best = Math.min(Math.min(up, one), two + over)
                val v = if (best < NEVER) best + c[k] else FAR
                row[j] = v; if (v < least) least = v
                two = one; one = up; over = pass[k]
            }
            if (i % LEVEL == 0 && least < NEVER) for (j in 0 until hi) if (row[j] < NEVER) row[j] -= least
        }
        if (back) row.reverse()
        return row
    }

    /**
     * Followed for as long as the sound lasts, from frame `f` on bead `start`: forward to frame `g`, or `back` to it. Only
     * the beads within [REACH] of where it stands are looked at, and what it settles is read back from ten seconds on.
     */
    fun walk(cost: Costs, f: Int, g: Int, start: Int, back: Boolean, kind: ByteArray, out: IntArray) {
        val n = Math.abs(g - f) + 1
        val m = kind.size
        val pass = passes(true)
        val wide = 2 * REACH + 1
        val rows = AHEAD + STEP
        fun bead(j: Int) = kind[if (back) m - 1 - j else j].toInt()
        // Only what is near is ever looked at, so the rows are rings, by a bead's number less its high bits.
        var was = FloatArray(RING) { FAR }
        var now = FloatArray(RING) { FAR }
        val how = ByteArray(rows * wide)
        val from = IntArray(rows)
        val c = FloatArray(K)
        var at = if (back) m - 1 - start else start
        var lo0 = at
        var hi0 = at + 1
        var done = 0
        cost.at(f, c)
        was[at and RING - 1] = c[bead(at)]
        from[0] = at
        for (i in 0 until n) {
            if (i > 0) {
                cost.at(if (back) f - i else f + i, c)
                val lo = maxOf(0, at - REACH)
                val hi = minOf(m, at + REACH + 1)
                val h = (i % rows) * wide
                from[i % rows] = lo
                var best = lo
                for (j in lo until hi) {
                    var v = was[j and RING - 1]
                    var s = 0
                    if (j >= 1 && was[j - 1 and RING - 1] < v) { v = was[j - 1 and RING - 1]; s = 1 }
                    if (j >= 2) { val o = was[j - 2 and RING - 1] + pass[bead(j - 1)]; if (o < v) { v = o; s = 2 } }
                    now[j and RING - 1] = if (v < NEVER) v + c[bead(j)] else FAR
                    how[h + j - lo] = s.toByte()
                    if (now[j and RING - 1] < now[best and RING - 1]) best = j
                }
                for (j in lo0 until hi0) was[j and RING - 1] = FAR
                lo0 = lo; hi0 = hi; at = best
                val t = was; was = now; now = t
                if (i % STEP == 0) { val least = was[at and RING - 1]; for (j in lo until hi) if (was[j and RING - 1] < NEVER) was[j and RING - 1] -= least }
            }
            if (i == n - 1 || i + 1 == done + rows) {
                val settled = if (i == n - 1) n else done + STEP
                var j = at
                for (q in i downTo done) {
                    if (q < settled) out[if (back) f - q else f + q] = if (back) m - 1 - j else j
                    if (q > done) j -= how[(q % rows) * wide + (j - from[q % rows])].toInt()
                }
                done = settled
            }
        }
    }

    /** A long sound's costs, asked a frame at a time (half detail) so no table of the whole is held. */
    fun interface Costs { fun at(frame: Int, into: FloatArray) }

    private const val NEVER = 1e29f
    /** The search's whole numbers: a cost of one. */
    private const val UNIT = 256f
    private const val LEVEL = 64
    private const val MOST = 4L shl 20
    /** Beads looked at each side, and frames looked ahead and settled at a time, as the reference walks at half detail. */
    private const val REACH = 400
    /** Two rows' reach and a step besides, rounded up to a power of two: no two beads looked at share a place in it. */
    private const val RING = 2048
    private const val AHEAD = 500
    private const val STEP = 50
}
