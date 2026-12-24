package libri.core.sync.beads

import libri.core.sync.Features
import kotlin.math.ln

/**
 * The inner loops of [Hearing]: one implementation is plain Kotlin ([PlainHearing]), and the app may give a quicker one
 * that is checked against it.
 */
interface HearingLoops {
    /**
     * The bands of frames `a` until `b` of the sound `x`, before their logarithm, into `out` ([Hearing.SEEN] a frame): `weights` has a
     * row of bins for each, of which `from` until `to` are not nothing.
     */
    fun bands(x: ShortArray, a: Int, b: Int, weights: FloatArray, from: IntArray, to: IntArray, out: FloatArray)

    /** Number `band` of all `n` frames of `e` as a logarithm (of it and `floor`), less its mean over `round` frames each side. */
    fun even(e: FloatArray, n: Int, band: Int, floor: Double, round: Int)

    /**
     * The scores of frames `a` until `b` of the stretch that begins at frame `from` of the numbers `g` (`n` frames), into `out`.
     * `model`: its means and spreads, then each layer's weights by input and what it adds; `sizes`: its input and each layer.
     */
    fun model(g: FloatArray, n: Int, from: Int, a: Int, b: Int, model: FloatArray, sizes: IntArray, out: ByteArray)
}

object PlainHearing : HearingLoops {
    private const val SEEN = Hearing.SEEN

    override fun bands(x: ShortArray, a: Int, b: Int, weights: FloatArray, from: IntArray, to: IntArray, out: FloatArray) {
        // A frame more in front, so the sample before the first is known; it is not kept.
        val lead = if (a > 0) 1 else 0
        val s = Features.Stream(listOf(Features.bank(1.0), Hearing.LOUD))
        s.add(x, (a - lead) * Features.HOP, (b - 1) * Features.HOP + Features.WIN)
        val bands = s.result(0)
        val loud = s.result(1)
        for (f in a until b) {
            val i = f - a + lead
            System.arraycopy(bands.v, i * Features.NMEL, out, f * SEEN, Features.NMEL)
            System.arraycopy(loud.v, i * Features.NMEL, out, f * SEEN + Features.NMEL, SEEN - Features.NMEL)
        }
    }

    override fun even(e: FloatArray, n: Int, band: Int, floor: Double, round: Int) {
        val sum = DoubleArray(n + 1)
        for (f in 0 until n) { val v = ln(e[f * SEEN + band] + floor); e[f * SEEN + band] = v.toFloat(); sum[f + 1] = sum[f] + v }
        for (f in 0 until n) { val lo = maxOf(0, f - round); val hi = minOf(n, f + round); e[f * SEEN + band] -= ((sum[hi] - sum[lo]) / (hi - lo)).toFloat() }
    }

    override fun model(g: FloatArray, n: Int, from: Int, a: Int, b: Int, model: FloatArray, sizes: IntArray, out: ByteArray) {
        val ins = sizes[0]
        val x = FloatArray(ins)
        val rows = Array(sizes.size - 1) { FloatArray(sizes[it + 1]) }
        for (f in a until b) {
            for (k in 0 until 2 * Hearing.BESIDE + 1) {
                val at = (from + f + k - Hearing.BESIDE).coerceIn(0, n - 1) * SEEN
                val to = k * SEEN
                for (i in 0 until SEEN) x[to + i] = (g[at + i] - model[to + i]) / model[ins + to + i]
            }
            var last = x
            var w = 2 * ins
            for (l in rows.indices) {
                val y = rows[l]
                val outs = y.size
                System.arraycopy(model, w + sizes[l] * outs, y, 0, outs)
                for (i in 0 until sizes[l]) {
                    val v = last[i]
                    if (v == 0f) continue
                    val row = w + i * outs
                    for (o in 0 until outs) y[o] += v * model[row + o]
                }
                if (l < rows.size - 1) for (o in 0 until outs) if (y[o] < 0f) y[o] = 0f
                w += (sizes[l] + 1) * outs
                last = y
            }
            // The model has a sixth class, the hushed hiss, which its voices taught it as the sharp one.
            for (k in 0 until Beads.KINDS) out[f * Beads.KINDS + k] = Hearing.kept(last[if (k == Beads.PAUSE) 5 else k])
        }
    }
}
