package libri.core.sync.beads

import libri.core.sync.Features
import libri.core.sync.SyncParallel
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.FutureTask

/**
 * What the sound says, frame by frame (50 a second): a small model gives each frame a score, 0 to 1, for each kind of bead
 * (the reference's engine/hear.py). It was taught by made voices reading license texts, and learns nothing on the phone.
 * It sees 23 numbers of nine frames: twenty bands, and how loud the low part, the high part and the whole are, as
 * logarithms less their mean over the half minute round the frame.
 */
class Hearing private constructor(private val mean: FloatArray, private val sd: FloatArray, private val layers: List<Layer>) {
    private class Layer(val ins: Int, val outs: Int, val w: FloatArray, val add: FloatArray)

    /**
     * Hears a recording of `samples` at 16 kHz mono in stretches of frames: `next` names one (null: no more) and is asked for
     * the one after while a stretch is heard, so its sound is read meanwhile; `read` gives sound, on a thread of its own;
     * `heard` takes a stretch's scores. A stretch's scores do not depend on where it begins. `stop` is asked between them.
     */
    fun stretches(samples: Long, parallel: SyncParallel, next: () -> IntRange?, read: (Long, Int) -> ShortArray, stop: () -> Boolean, loops: HearingLoops = PlainHearing, heard: (IntRange, ByteArray) -> Unit) {
        fun ask(): Pair<IntRange, FutureTask<ShortArray>>? {
            val r = next() ?: return null
            val a = maxOf(0L, r.first.toLong() - MARGIN) * Features.HOP
            val b = minOf(samples, (r.last + 1L + MARGIN) * Features.HOP + Features.WIN)
            return r to FutureTask { read(a, (b - a).toInt()) }.also { Thread(it, "libri-pairing-sound").start() }
        }
        var now = ask()
        while (now != null) {
            val (r, sound) = now
            val x = try { sound.get() } catch (e: java.util.concurrent.ExecutionException) { throw e.cause ?: e }
            if (stop()) return
            val ahead = ask()
            heard(r, scores(x, r.first - maxOf(0, r.first - MARGIN), r.last + 1 - r.first, parallel, loops))
            if (stop()) { ahead?.let { runCatchingEnd(it.second) }; return }
            // Nothing more was wanted as this one was heard; now that it is, there may be.
            now = ahead ?: ask()
        }
    }

    /** A stretch asked ahead and not wanted: waited for, so its reading is over before the sound is closed. What it threw is nobody's concern now. */
    private fun runCatchingEnd(task: FutureTask<ShortArray>) { try { task.get() } catch (e: Exception) { } }

    /** The scores of frames `from` until `from + count` of the stretch `x`, [Beads.KINDS] a frame, each 0 to [ONE] ([score] reads one). */
    fun scores(x: ShortArray, from: Int, count: Int, parallel: SyncParallel, loops: HearingLoops = PlainHearing): ByteArray {
        val g = numbers(x, parallel, loops)
        val n = g.size / SEEN
        val out = ByteArray(count * Beads.KINDS)
        parallel.run((count + PART - 1) / PART) { k -> loops.model(g, n, from, k * PART, minOf(count, (k + 1) * PART), packed, sizes, out) }
        return out
    }

    /** The 23 numbers of each frame of a stretch. */
    internal fun numbers(x: ShortArray, parallel: SyncParallel, loops: HearingLoops = PlainHearing): FloatArray {
        val n = if (x.size < Features.WIN) 0 else 1 + (x.size - Features.WIN) / Features.HOP
        val e = FloatArray(n * SEEN)
        parallel.run((n + PART - 1) / PART) { k -> loops.bands(x, k * PART, minOf(n, (k + 1) * PART), BANDS.weights, BANDS.from, BANDS.to, e) }
        var all = 0.0
        var whole = 0.0
        for (f in 0 until n) { for (b in 0 until Features.NMEL) all += e[f * SEEN + b]; whole += e[f * SEEN + SEEN - 1] }
        val floorBand = 1e-3 + 0.001 * all / maxOf(1, n * Features.NMEL)
        val floorLoud = 1e-3 + 0.001 * whole / maxOf(1, n)
        parallel.run(SEEN) { b -> loops.even(e, n, b, if (b < Features.NMEL) floorBand else floorLoud, ROUND) }
        return e
    }

    /** The means, the spreads, then each layer's weights by input and what it adds, one after another, as the loops take them. */
    private val packed: FloatArray = run {
        val parts = listOf(mean, sd) + layers.flatMap { listOf(it.w, it.add) }
        val out = FloatArray(parts.sumOf { it.size })
        var at = 0
        for (p in parts) { p.copyInto(out, at); at += p.size }
        out
    }
    private val sizes = IntArray(layers.size + 1) { if (it == 0) mean.size else layers[it - 1].outs }

    companion object {
        /** A score of 1: a score is a byte, one of 256 steps. */
        const val ONE = 255
        /** Frames a second. */
        const val FPS = 50.0
        /** Frames of a long stretch: 200 seconds. Longer ones save a little of what is heard twice, and hold more sound in memory. */
        const val BLOCK = 10_000
        /** Changed with the shipped model: what an older one heard is not gone on from. */
        const val MARK = 1
        internal const val SEEN = 23
        internal const val BESIDE = 4
        /** Frames a number's mean is taken over, each side; a block is heard with as many round it, and a few to spare. */
        private const val ROUND = 750
        private const val MARGIN = 760
        /** Frames one task takes. */
        private const val PART = 1500

        /** How long a sound of so many frames is, to 20 ms: the shortest that gives them. */
        fun msOf(frames: Int): Long = if (frames < 1) 0 else ((frames - 1L) * Features.HOP + Features.WIN + 15) / 16

        /** The score at `i`, 0 to 1. */
        fun score(scores: ByteArray, i: Int): Float = (scores[i].toInt() and ONE) / ONE.toFloat()

        /** A score of 0 to 1 as it is kept. */
        fun kept(score: Float): Byte = (score.coerceIn(0f, 1f) * ONE + 0.5f).toInt().toByte()

        fun framesOf(samples: Long): Int = if (samples < Features.WIN) 0 else (1 + (samples - Features.WIN) / Features.HOP).toInt()

        /** The low part, the high part and the whole of a frame's power, as three bands of a bank whose others are empty. */
        internal val LOUD = run {
            val parts = listOf(6 to 64, 256 to 480, 6 to 480)
            val bins = Features.NFFT / 2 + 1
            Features.Bank(
                Array(Features.NMEL) { b -> FloatArray(bins) { i -> if (b < 3 && i >= parts[b].first && i < parts[b].second) 1f else 0f } },
                IntArray(Features.NMEL) { b -> if (b < 3) parts[b].first else 0 }, IntArray(Features.NMEL) { b -> if (b < 3) parts[b].second else 0 },
            )
        }

        /** The twenty bands and the three of [LOUD] as one table of weights, [SEEN] rows of a bin each, with the first and last bin of each. */
        private class Bands(val weights: FloatArray, val from: IntArray, val to: IntArray)
        private val BANDS: Bands by lazy {
            val mel = Features.bank(1.0)
            val bins = Features.NFFT / 2 + 1
            val at = (0 until Features.NMEL).map { mel to it } + (0 until SEEN - Features.NMEL).map { LOUD to it }
            val weights = FloatArray(SEEN * bins)
            for ((r, q) in at.withIndex()) q.first.weights[q.second].copyInto(weights, r * bins)
            Bands(weights, IntArray(SEEN) { at[it].first.from[at[it].second] }, IntArray(SEEN) { at[it].first.to[at[it].second] })
        }

        /** The model that ships, read once at the first pairing (a seventh of a megabyte). */
        val SHIPPED: Hearing by lazy {
            (Hearing::class.java.getResourceAsStream("/libri/core/sync/hearing.bin") ?: throw IOException("the hearing's model is not in the app")).use { read(it) }
        }

        /** The model as the reference's beads_model.py writes it: "LHEA", the layers' sizes, the means, the spreads, then each layer's weights by input and what it adds. */
        fun read(from: InputStream): Hearing {
            val all = ByteArrayOutputStream().also { from.copyTo(it) }.toByteArray()
            val b = ByteBuffer.wrap(all).order(ByteOrder.LITTLE_ENDIAN)
            if (all.size < 24 || String(all, 0, 4, Charsets.US_ASCII) != "LHEA") throw IOException("not a model")
            b.position(4)
            val sizes = IntArray(4) { b.getInt() }
            if (sizes[0] != SEEN * (2 * BESIDE + 1) || sizes[3] != 6 || sizes.any { it !in 1..4096 }) throw IOException("a model of another shape")
            var need = 2L * sizes[0]
            for (l in 1..3) need += (sizes[l - 1] + 1L) * sizes[l]
            if (b.remaining().toLong() != 4 * need) throw IOException("a model cut short")
            fun floats(n: Int) = FloatArray(n) { b.getFloat() }
            return Hearing(floats(sizes[0]), floats(sizes[0]), (1..3).map { l -> Layer(sizes[l - 1], sizes[l], floats(sizes[l - 1] * sizes[l]), floats(sizes[l])) })
        }
    }
}
