package libri.core.sync

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/*
 * The sound's features as the reference measures them (docs/sync/reference/voice.py and phone_search.py): 16 kHz mono,
 * frames of 800 samples every 320 (20 ms), a Hamming window, 1,024 points, twenty mel bands from 100 Hz to 3,800 Hz,
 * then nine numbers a frame (loudness and eight of shape). Every number is the trial's.
 */

/** `n` frames of `d` numbers each, row after row in `v`. */
class Frames(@JvmField val n: Int, @JvmField val d: Int, @JvmField val v: FloatArray) {

    /** Frames `from` until `to`, as numpy's slice takes them: no more than there are. */
    fun part(from: Int, to: Int): Frames {
        val a = from.coerceIn(0, n)
        val b = to.coerceIn(a, n)
        return Frames(b - a, d, v.copyOfRange(a * d, b * d))
    }

    companion object {
        /** Frames one after another, as numpy's concatenate puts them. */
        fun join(parts: List<Frames>, d: Int): Frames {
            val n = parts.sumOf { it.n }
            val v = FloatArray(n * d)
            var at = 0
            for (p in parts) { p.v.copyInto(v, at); at += p.v.size }
            return Frames(n, d, v)
        }
    }
}

object Features {
    const val RATE = 16000
    const val HOP = 320
    const val WIN = 800
    const val NFFT = 1024
    const val FMAX = 3800.0
    const val NMEL = 20
    const val NCEP = 9
    const val FLOOR = 0.001
    /** Frames a second. */
    const val FPS = 50

    private const val BINS = NFFT / 2 + 1

    /** numpy's hamming(800), as float32. */
    private val WINDOW = FloatArray(WIN) { (0.54 - 0.46 * cos(2.0 * PI * it / (WIN - 1))).toFloat() }

    /** The cosines that turn twenty log energies into eight shape numbers, as float32 (voice.py _mel's dct). */
    private val DCT = Array(NCEP - 1) { i -> FloatArray(NMEL) { k -> cos(PI * ((i + 1) * (2 * k + 1)).toDouble() / (2 * NMEL)).toFloat() } }

    /** A mel bank: each band's triangle over the spectrum's bins, and where it is not zero. */
    class Bank(@JvmField val weights: Array<FloatArray>, @JvmField val from: IntArray, @JvmField val to: IntArray)

    private val banks = HashMap<Double, Bank>()

    /** The mel bands moved up by `alpha` (phone_search.py bank); 1 is the plain bank the audiobook always uses. */
    fun bank(alpha: Double): Bank = synchronized(banks) { banks.getOrPut(alpha) { makeBank(alpha) } }

    private fun makeBank(alpha: Double): Bank {
        fun hz(m: Double) = 700 * (10.0.pow(m / 2595) - 1)
        fun mel(f: Double) = 2595 * log10(1 + f / 700)
        val lo = mel(100 * alpha)
        val hi = mel(FMAX * alpha)
        val bins = IntArray(NMEL + 2) { i ->
            // numpy's linspace: lo + i * step, the last point exactly hi.
            val m = if (i == NMEL + 1) hi else lo + i * ((hi - lo) / (NMEL + 1))
            floor((NFFT + 1) * hz(m) / RATE).toInt()
        }
        val weights = Array(NMEL) { FloatArray(BINS) }
        val from = IntArray(NMEL)
        val to = IntArray(NMEL)
        for (i in 0 until NMEL) {
            val a = bins[i]
            val b = bins[i + 1]
            val c = bins[i + 2]
            for (k in a until b) if (k in 0 until BINS) weights[i][k] = ((k - a).toDouble() / maxOf(1, b - a)).toFloat()
            for (k in b until c) if (k in 0 until BINS) weights[i][k] = ((c - k).toDouble() / maxOf(1, c - b)).toFloat()
            from[i] = a.coerceIn(0, BINS)
            to[i] = c.coerceIn(0, BINS)
        }
        return Bank(weights, from, to)
    }

    /**
     * Twenty band energies every 20 ms (phone_search.py energies): the first sample kept, every later one with 0.97 of
     * the one before taken off, frames windowed and their power summed into the bands. Fewer than 800 samples give none.
     */
    fun energies(x: ShortArray, bank: Bank): Frames = energies(x, listOf(bank))[0]

    /** By several banks, each as [energies] gives it alone, every frame transformed once for them all. */
    fun energies(x: ShortArray, banks: List<Bank>): List<Frames> {
        val s = Stream(banks)
        s.add(x, 0, x.size)
        return banks.indices.map { s.result(it) }
    }

    /** The band energies of a long stretch given a piece at a time, the same as [energies] of it all at once. */
    class Stream(private val banks: List<Bank>) {
        constructor(bank: Bank) : this(listOf(bank))

        private var tail = FloatArray(WIN)
        /** Emphasized samples kept for the next frame: the last WIN - HOP at most. */
        private var kept = 0
        private var last = 0f
        private var first = true
        private val out = Array(banks.size) { FloatArray(1024 * NMEL) }
        private var frames = 0
        private val re = DoubleArray(NFFT)
        private val im = DoubleArray(NFFT)
        private val power = DoubleArray(BINS)

        fun add(x: ShortArray, from: Int, to: Int) {
            for (i in from until to) {
                val v = x[i].toFloat()
                val e = if (first) v else v - 0.97f * last
                first = false
                last = v
                tail[kept++] = e
                if (kept == WIN) {
                    frame()
                    tail.copyInto(tail, 0, HOP, WIN)
                    kept = WIN - HOP
                }
            }
        }

        fun result(k: Int = 0): Frames = Frames(frames, NMEL, out[k].copyOf(frames * NMEL))

        private fun frame() {
            for (k in 0 until WIN) { re[k] = (tail[k] * WINDOW[k]).toDouble(); im[k] = 0.0 }
            for (k in WIN until NFFT) { re[k] = 0.0; im[k] = 0.0 }
            Fft.transform(re, im)
            for (k in 0 until BINS) power[k] = re[k] * re[k] + im[k] * im[k]
            val at = frames * NMEL
            for (i in banks.indices) {
                if (at + NMEL > out[i].size) out[i] = out[i].copyOf(out[i].size * 2)
                val bank = banks[i]
                val o = out[i]
                for (b in 0 until NMEL) {
                    val w = bank.weights[b]
                    var sum = 0.0
                    for (k in bank.from[b] until bank.to[b]) sum += power[k] * w[k]
                    o[at + b] = sum.toFloat()
                }
            }
            frames++
        }
    }

    /**
     * The nine numbers a frame for frames `from` until `to` of `e` (phone_search.py feats). The log floor is that
     * stretch's own mean energy, so it must be given one stretch, never a longer run cut afterwards.
     */
    fun feats(e: Frames, from: Int = 0, to: Int = e.n): Frames {
        val a = from.coerceIn(0, e.n)
        val b = to.coerceIn(a, e.n)
        val n = b - a
        val out = FloatArray(n * NCEP)
        if (n == 0) return Frames(0, NCEP, out)
        var total = 0.0
        for (i in a * NMEL until b * NMEL) total += e.v[i]
        val floorAdd = 1e-3 + FLOOR * (total / (n * NMEL))
        val lm = DoubleArray(NMEL)
        for (f in 0 until n) {
            val at = (a + f) * NMEL
            var mean = 0.0
            for (k in 0 until NMEL) { lm[k] = ln(e.v[at + k] + floorAdd); mean += lm[k] }
            out[f * NCEP] = (mean / NMEL).toFloat()
            for (i in 0 until NCEP - 1) {
                val c = DCT[i]
                var s = 0.0
                for (k in 0 until NMEL) s += lm[k] * c[k]
                out[f * NCEP + 1 + i] = s.toFloat()
            }
        }
        return Frames(n, NCEP, out)
    }

    /** Frames merged in threes, the mean of each three (phone_search.py thirds); a last one or two left over go. */
    fun thirds(f: Frames): Frames {
        val n = f.n / 3
        val out = FloatArray(n * f.d)
        for (i in 0 until n) for (k in 0 until f.d) {
            val s = f.v[(3 * i) * f.d + k] + f.v[(3 * i + 1) * f.d + k] + f.v[(3 * i + 2) * f.d + k]
            out[i * f.d + k] = s / 3f
        }
        return Frames(n, f.d, out)
    }

    /** Each column less its mean, over its spread (voice.py norm: the spread with no correction, and 1e-6 added). */
    fun norm(f: Frames): Frames {
        val out = FloatArray(f.v.size)
        if (f.n == 0) return Frames(0, f.d, out)
        for (k in 0 until f.d) {
            var sum = 0.0
            for (i in 0 until f.n) sum += f.v[i * f.d + k]
            val mean = sum / f.n
            var sq = 0.0
            for (i in 0 until f.n) { val x = f.v[i * f.d + k] - mean; sq += x * x }
            val sd = sqrt(sq / f.n)
            for (i in 0 until f.n) out[i * f.d + k] = ((f.v[i * f.d + k] - mean) / (sd + 1e-6)).toFloat()
        }
        return Frames(f.n, f.d, out)
    }

    /** The frames quieter than the stretch's 18th percentile of loudness (voice.py quiet; the percentile as numpy's). */
    fun quiet(f: Frames, share: Double = 18.0): BooleanArray {
        val loud = FloatArray(f.n) { f.v[it * f.d] }
        if (f.n == 0) return BooleanArray(0)
        val sorted = loud.copyOf()
        sorted.sort()
        val at = share / 100.0 * (f.n - 1)
        val lo = floor(at).toInt()
        val hi = minOf(lo + 1, f.n - 1)
        val p = sorted[lo] + (at - lo) * (sorted[hi] - sorted[lo])
        return BooleanArray(f.n) { loud[it] < p }
    }
}

/** A plain radix-2 FFT of 1,024 points, in place. */
internal object Fft {
    private const val N = Features.NFFT
    private val reverse = IntArray(N).also { r ->
        val bits = Integer.numberOfTrailingZeros(N)
        for (i in 0 until N) r[i] = Integer.reverse(i) ushr (32 - bits)
    }
    private val cosT = DoubleArray(N / 2) { cos(-2.0 * PI * it / N) }
    private val sinT = DoubleArray(N / 2) { sin(-2.0 * PI * it / N) }

    fun transform(re: DoubleArray, im: DoubleArray) {
        for (i in 0 until N) {
            val j = reverse[i]
            if (j > i) {
                val tr = re[i]; re[i] = re[j]; re[j] = tr
                val ti = im[i]; im[i] = im[j]; im[j] = ti
            }
        }
        var size = 2
        while (size <= N) {
            val half = size / 2
            val step = N / size
            var start = 0
            while (start < N) {
                var t = 0
                for (k in start until start + half) {
                    val wr = cosT[t]
                    val wi = sinT[t]
                    val l = k + half
                    val xr = re[l] * wr - im[l] * wi
                    val xi = re[l] * wi + im[l] * wr
                    re[l] = re[k] - xr
                    im[l] = im[k] - xi
                    re[k] += xr
                    im[k] += xi
                    t += step
                }
                start += size
            }
            size *= 2
        }
    }
}
