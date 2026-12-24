package libri.core.sync.beads

import libri.core.sync.SyncCancelled
import libri.core.sync.SyncParallel
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * A whole reading laid on a whole text, with nothing learned and no guess (the reference's beads_map.py, which says more
 * and was tried on five real pairs; docs/sync/BEADS.md, L2):
 *
 *  1. every two hours a scout, a chain of five clips of 45 s, looks at the whole text by two costs; the scouts between, one in ten
 *     minutes, look only at a band round the line between two sure ones, and at the whole text where no two stand round them;
 *  2. between two sure scouts that fit each other's pace a clip looks only at the pages near the line between them, else at
 *     the whole text; so does a run of three clips that are not sure;
 *  3. a clip is sure when both costs put it on one place and the best place elsewhere costs much more;
 *  4. sure clips are strung into islands, three clips at the least, which may stand in any order;
 *  5. inside an island the sound is nailed at every sure clip and threaded between; between islands it is followed on
 *     from one and back from the other, and cut where that costs least.
 *
 * `scores`: [Hearing]'s, [Beads.KINDS] a frame. `along` hears how much is done, 0 to 1.
 */
class BeadSearch(private val scores: ByteArray, private val text: BeadText, private val parallel: SyncParallel, private val rows: BeadRows = PlainRows,
    private val stop: () -> Boolean = { false }, private val along: (Float) -> Unit = {}) {
    private val frames = scores.size / K
    internal val clips = if (frames < CLIP) 0 else (frames - CLIP) / ON + 1
    private val pieces = Threading.pieces(text.size, HALF)
    /** Beads a frame, on the whole. */
    internal val pace = text.size.toDouble() / max(1, frames)
    private val average = FloatArray(K)

    /** What each clip is laid on, by [way]; [seen] keeps a clip's cost on every piece. */
    private val laid = Array(clips) { arrayOfNulls<Threading.Laid>(4) }
    private val seen = arrayOfNulls<Array<FloatArray>>(clips)
    /** By [way]: what each piece costs any clip (at full detail NaN where that was not asked yet, [usual]), and a clip's usual spread over the pieces. */
    private val magnet = Array(4) { FloatArray(0) }
    private val wide = FloatArray(4)
    /** The clips that tell what a piece costs any clip at full detail. */
    private var askers = emptyList<Int>()
    /** Seconds [usual] took, for the log. */
    internal var magnetS = 0.0; private set

    /** A clip's place: the bead under its middle, and whether it is sure. */
    class Place(val bead: Int, val sure: Boolean)
    /** What [run] found, for the log. */
    var scouts = 0; private set
    var sureScouts = 0; private set
    var overWhole = 0; private set
    var sureClips = 0; private set
    val clipCount: Int get() = clips
    var islands = 0; private set

    /** The map, or null when no island was found: the sound is no reading of this text, or not enough of it. */
    fun run(): BeadPath? {
        if (clips < 5 || text.size < 2 * HALF) return null
        judge { true }
        val scoutsMade = scout()
        usual(IntArray(pieces) { it }, everywhere = true)
        return threaded(search(scoutsMade))
    }

    /** As [run] once all is heard, by what [PartSearch] knows: its sure moments in place of the scouts. */
    internal fun from(line: List<Nail>): BeadPath? {
        judge { true }
        return threaded(search(line))
    }

    private fun threaded(sure: Array<Place>): BeadPath? {
        sureClips = sure.count { it.sure }
        val nails = sure.indices.filter { sure[it].sure }.map { Nail((it * ON + CLIP / 2) / 2, sure[it].bead) }
        val isles = strung(nails, 2 * pace).map { i -> i.map { nails[it] } }
        islands = isles.size
        return if (isles.isEmpty()) null else thread(isles).also { along(1f) }
    }

    // ---------- costs

    /** How high each kind scores in this reading, by the frames `heard`. */
    internal fun judge(heard: (Int) -> Boolean) {
        average.fill(0f)
        val n = (0 until frames).count(heard)
        for (f in 0 until frames) if (heard(f)) for (k in 0 until K) average[k] += smooth(f, k, 0, frames) / n
    }

    /** What [judge], [first] and [usual] found out, to go on from another day without asking the whole text again; and that read back. */
    internal fun writeJudged(out: DataOutputStream) {
        for (v in average) out.writeFloat(v)
        for (v in wide) out.writeFloat(v)
        for (m in magnet) { out.writeInt(m.size); for (v in m) out.writeFloat(v) }
        out.writeInt(askers.size)
        for (c in askers) out.writeInt(c)
    }

    /** `older`: written when every piece was asked at once, and by no list of who asked. `heard`: whether a clip's sound is. */
    internal fun readJudged(from: DataInputStream, older: Boolean, heard: (Int) -> Boolean) {
        for (k in average.indices) average[k] = from.readFloat()
        for (w in wide.indices) wide[w] = from.readFloat()
        for (w in magnet.indices) {
            val n = if (older) pieces else from.readInt()
            if (n != pieces && (n != 0 || w < 2)) throw IOException("another text's pieces")
            magnet[w] = FloatArray(n) { from.readFloat() }
        }
        askers = if (older) emptyList() else List(from.readInt().also { if (it !in 0..clips) throw IOException("an impossible count") }) { from.readInt() }
        if (!older && askers.isEmpty() || askers.any { it !in 0 until clips || !heard(it) }) throw IOException("clips not heard")
    }

    /** The whole's costs at half detail, for the thread. */
    internal val halves = Threading.Costs { f, into -> for (k in 0 until K) into[k] = (ownAt(2 * f, k) + ownAt(2 * f + 1, k)) / 2f }

    /** The score of kind `k` at frame `f` averaged with its neighbors', none past `lo` and `hi`. */
    private fun smooth(f: Int, k: Int, lo: Int, hi: Int): Float {
        var s = Hearing.score(scores, f * K + k)
        if (f > lo) s += Hearing.score(scores, (f - 1) * K + k)
        if (f < hi - 1) s += Hearing.score(scores, (f + 1) * K + k)
        return s / 3f
    }

    /** What a frame of the whole costs on each kind, judged by how high that kind scores in this reading. */
    private fun ownAt(f: Int, k: Int): Float = -ln(smooth(f, k, 0, frames).coerceIn(LEAST, 1f) / max(average[k], LEAST))

    /** Clip `c`'s costs: by its own averages, or by how like a kind's pattern it is; `full` or two frames in one. */
    private fun costs(c: Int, own: Boolean, full: Boolean): FloatArray {
        val at = c * ON
        val out = FloatArray(CLIP * K)
        if (own) for (f in 0 until CLIP) for (k in 0 until K) out[f * K + k] = ownAt(at + f, k)
        else {
            for (f in 0 until CLIP) for (k in 0 until K) out[f * K + k] = smooth(at + f, k, at, at + CLIP)
            for (k in 0 until K) {
                var sum = 0.0
                for (f in 0 until CLIP) sum += out[f * K + k]
                val mean = sum / CLIP
                var sq = 0.0
                for (f in 0 until CLIP) { val d = out[f * K + k] - mean; sq += d * d }
                val sd = sqrt(sq / CLIP) + 1e-6
                for (f in 0 until CLIP) out[f * K + k] = ((out[f * K + k] - mean) / sd).toFloat()
            }
            val q = FloatArray(K)
            for (f in 0 until CLIP) {
                System.arraycopy(out, f * K, q, 0, K)
                for (r in 0 until K) { var s = 0f; val row = text.rows[r]; for (k in 0 until K) { val d = q[k] - row[k]; s += d * d }; out[f * K + r] = sqrt(s) }
            }
        }
        if (full) return out
        val half = FloatArray(CLIP / 2 * K)
        for (f in 0 until CLIP / 2) for (k in 0 until K) half[f * K + k] = (out[2 * f * K + k] + out[(2 * f + 1) * K + k]) / 2f
        return half
    }

    private fun way(own: Boolean, full: Boolean) = (if (own) 0 else 1) + if (full) 2 else 0
    private fun own(way: Int) = way and 1 == 0
    private fun full(way: Int) = way >= 2

    private fun fits(c: Int, way: Int): FloatArray {
        val n = if (full(way)) CLIP else CLIP / 2
        return Threading.fits(rows, costs(c, own(way), full(way)), n, text.kind, !full(way), HALF).also { for (i in it.indices) it[i] *= CLIP.toFloat() }
    }

    /** Clip `c` laid on pieces by both costs, at `full` or half detail. */
    private fun lay(c: Int, which: IntArray, full: Boolean) {
        for (own in listOf(true, false)) laid[c][way(own, full)] = laidOn(c, way(own, full), which)
    }

    private fun laidOn(c: Int, way: Int, which: IntArray): Threading.Laid =
        Threading.lay(rows, costs(c, own(way), full(way)), if (full(way)) CLIP else CLIP / 2, text.kind, !full(way), HALF, which).also { l -> for (i in l.fits.indices) l.fits[i] *= CLIP.toFloat() }

    // ---------- the search

    /** `count` tasks side by side; the search's calling off is asked before each. */
    private fun each(count: Int, from: Float = -1f, to: Float = -1f, task: (Int) -> Unit) {
        val done = java.util.concurrent.atomic.AtomicInteger()
        parallel.run(count) { i ->
            if (stop()) throw SyncCancelled()
            task(i)
            if (to > 0) along(from + (to - from) * done.incrementAndGet() / count)
        }
        if (stop()) throw SyncCancelled()
    }

    private fun scout(): List<Nail> {
        val step = max(5, (EVERY / ON.toDouble()).roundToInt())
        val mids = ((2 until clips - 2 step step).toSet() + (clips - 3)).sorted()
        scouts = mids.size
        val stride = (mids.size / LEAST_FAR).coerceIn(1, STRIDE)
        val far = mids.filterIndexed { i, _ -> i % stride == 0 || i == mids.size - 1 }
        val first = first(far)
        // Those between: a chain has a band only when every clip of it has one.
        val rest = mids - far.toSet()
        val band = HashMap<Int, IntArray>()
        for (c in chains(rest)) pages(c, first, BAND)?.let { band[c] = it }
        val (banded, bare) = rest.partition { m -> chain(m).all { it in band } }
        return (first + asked(banded) { band.getValue(it) } + asked(bare) { few(it) }).sortedBy { it.at }.also { sureScouts = it.size; along(SCOUTS_AT) }
    }

    /** The scouts that ask the whole text, `side` clips each side of each, and what every clip is judged by after ([magnets]): those that are sure. */
    internal fun first(far: List<Int>, side: Int = SIDE): List<Nail> {
        val ks = chains(far, side)
        val new = ks.filter { seen[it] == null }
        each(new.size, 0f, FAR_AT) { i -> seen[new[i]] = arrayOf(fits(new[i], 0), fits(new[i], 1)) }
        magnets(ks, 0) { c, w -> seen[ks[c]]!![w] }
        askers = ks.filterIndexed { i, _ -> i % max(1, ks.size / ASKED) == 0 }
        for (w in 2..3) magnet[w] = FloatArray(0)
        return asked(far, side) { few(it) }
    }

    /**
     * What the pieces `which` cost any clip at full detail, asked of [askers] where it is not known. Costs are compared among
     * themselves alone, so the average over the whole text is not wanted; a clip's usual spread is, and [SPREAD] pieces tell it,
     * or all of them (`everywhere`).
     */
    private fun usual(which: IntArray, everywhere: Boolean = false) {
        val since = System.nanoTime()
        fun ask(pieces: IntArray): Array<Array<FloatArray>> {
            val out = Array(askers.size) { Array(2) { FloatArray(0) } }
            each(2 * askers.size) { i -> val c = askers[i / 2]; out[i / 2][i % 2] = laidOn(c, 2 + i % 2, pieces).fits }
            return out
        }
        fun mean(got: Array<Array<FloatArray>>, w: Int, i: Int): Float { var s = 0f; for (g in got) s += g[w][i]; return s / got.size }
        if (magnet[2].isEmpty()) {
            val some = if (everywhere) which else IntArray(min(SPREAD, pieces)) { ((pieces - 1L) * it / max(1, min(SPREAD, pieces) - 1)).toInt() }
            val got = ask(some)
            magnets(askers, 2) { c, w -> got[c][w] }
            for (w in 0..1) magnet[2 + w] = FloatArray(pieces) { Float.NaN }.also { m -> for (i in some.indices) m[some[i]] = mean(got, w, i) }
        }
        val new = which.filter { magnet[2][it].isNaN() }.distinct().toIntArray()
        if (new.isEmpty()) return
        val got = ask(new)
        for (w in 0..1) for (i in new.indices) magnet[2 + w][new[i]] = mean(got, w, i)
        magnetS += (System.nanoTime() - since) / 1e9
    }

    /** Up to `most` pieces' costs of any clip found out ahead of their being wanted; false when all are known. */
    internal fun prepare(most: Int): Boolean {
        if (magnet[2].isEmpty()) return false
        val some = magnet[2].indices.asSequence().filter { magnet[2][it].isNaN() }.take(most).toList().toIntArray()
        if (some.isNotEmpty()) usual(some)
        return some.isNotEmpty()
    }

    /** A scout's chain, `side` clips each side of it, and every clip of some scouts' chains. */
    private fun chain(m: Int, side: Int = SIDE) = m - side..m + side
    private fun chains(mids: List<Int>, side: Int = SIDE) = mids.flatMap { chain(it, side) }.distinct().sorted()

    /** Scouts laid on the pieces `which` gives each of their clips: those that are sure. */
    private fun asked(mids: List<Int>, side: Int = SIDE, which: (Int) -> IntArray): List<Nail> {
        val ks = chains(mids, side)
        for (k in ks) for (own in listOf(true, false)) laid[k][way(own, false)] = null
        each(ks.size) { i -> lay(ks[i], which(ks[i]), full = false) }
        val got = arrayOfNulls<Place>(mids.size)
        each(mids.size) { i -> got[i] = place(mids[i], full = false) }
        return mids.indices.filter { got[it]!!.sure }.map { Nail(mids[it], got[it]!!.bead) }
    }

    /** From some clips' costs on every piece, for the two costs at one detail (`base` 0 or 2): each piece's own average, and the usual spread. */
    private fun magnets(ks: List<Int>, base: Int, of: (Int, Int) -> FloatArray) {
        for (w in 0..1) {
            val rows = Array(ks.size) { c -> of(c, w).copyOf().also { r -> val mean = mean(r); for (i in r.indices) r[i] -= mean } }
            val all = DoubleArray(rows[0].size)
            for (r in rows) for (i in r.indices) all[i] += r[i]
            magnet[base + w] = FloatArray(all.size) { (all[it] / rows.size).toFloat() }
            val spreads = FloatArray(rows.size) { c ->
                if (ks.size <= 5) spread(rows[c]) else {
                    // Its own neighbors, which share its sound, are not asked.
                    val near = ks.indices.filter { abs(ks[it] - ks[c]) <= 2 }
                    val others = max(1, rows.size - near.size)
                    spread(FloatArray(all.size) { i -> var s = all[i]; for (q in near) s -= rows[q][i]; (rows[c][i] - s / others).toFloat() })
                }
            }
            spreads.sort()
            val h = spreads.size / 2
            wide[base + w] = if (spreads.size % 2 == 1) spreads[h] else (spreads[h - 1] + spreads[h]) / 2
        }
    }

    private fun mean(r: FloatArray): Float { var s = 0.0; for (v in r) s += v; return (s / r.size).toFloat() }
    private fun spread(r: FloatArray): Float { val m = mean(r); var s = 0.0; for (v in r) s += (v - m).toDouble() * (v - m); return sqrt(s / r.size).toFloat() }

    /** The pieces of the whole text that cost clip `c` least, by either cost. */
    internal fun few(c: Int): IntArray {
        val f = seen[c] ?: arrayOf(fits(c, 0), fits(c, 1)).also { seen[c] = it }
        val out = java.util.TreeSet<Int>()
        for (w in 0..1) {
            val v = FloatArray(pieces) { f[w][it] - magnet[w][it] }
            val bar = v.copyOf().also { it.sort() }[min(FEW, pieces) - 1]
            for (i in v.indices) if (v[i] <= bar) out += i
        }
        return out.toIntArray()
    }

    /** Clip `c` in its chain of five: by one way, the bead under its middle and how much dearer the best place elsewhere is, in spreads. */
    private fun chained(c: Int, way: Int): Pair<Int, Float> {
        // The five round it; where the clips laid end sooner, those there are.
        var lo = c
        while (lo > max(0, c - 4) && laid[lo - 1][way] != null) lo--
        var hi = c
        while (hi < min(clips - 1, c + 4) && laid[hi + 1][way] != null) hi++
        val a = min(max(c - 2, lo), max(lo, hi - 4))
        val five = (a..min(a + 4, hi)).map { laid[it][way]!! }
        val hop = HOP * wide[way]
        val rows = five.map { l -> FloatArray(l.which.size) { l.fits[it] - magnet[way][l.which[it]] } }
        fun step(k: Int, i: Int, j: Int) = min(MISS * abs(five[k].three[i] - five[k + 1].quarter[j]), hop)
        val fore = rows.map { it.copyOf() }
        val back = rows.map { it.copyOf() }
        for (k in 1..c - a) for (j in fore[k].indices) { var b = Float.MAX_VALUE; for (i in fore[k - 1].indices) b = min(b, fore[k - 1][i] + step(k - 1, i, j)); fore[k][j] += b }
        for (k in five.size - 2 downTo c - a) for (i in back[k].indices) { var b = Float.MAX_VALUE; for (j in back[k + 1].indices) b = min(b, back[k + 1][j] + step(k, i, j)); back[k][i] += b }
        val t = c - a
        val total = FloatArray(rows[t].size) { fore[t][it] + back[t][it] - rows[t][it] }
        var best = 0
        for (i in total.indices) if (total[i] < total[best]) best = i
        val mid = five[t].middle
        var other = Float.MAX_VALUE
        for (i in total.indices) if (abs(mid[i] - mid[best]) > ELSEWHERE) other = min(other, total[i])
        return mid[best] to if (other == Float.MAX_VALUE) 0f else (other - total[best]) / wide[way]
    }

    private fun place(c: Int, full: Boolean): Place {
        val (bead, margin) = chained(c, way(true, full))
        return Place(bead, margin >= SURE && abs(bead - chained(c, way(false, full)).first) <= SAME)
    }

    /** The pieces clip `c` is laid on by the scouts round it, so many each side of the line between them; null: the whole text. */
    private fun pages(c: Int, scouts: List<Nail>, beside: Int): IntArray? {
        val before = scouts.lastOrNull { it.at <= c }
        val after = scouts.firstOrNull { it.at >= c }
        val per = pace * ON
        val x = if (before != null && after != null) {
            if (before.at == after.at) before.bead.toDouble()
            else {
                val each = (after.bead - before.bead).toDouble() / (after.at - before.at)
                if (each > 0.5 * per && each < 2 * per) before.bead + each * (c - before.at) else return null
            }
        } else {
            val one = before ?: after ?: return null
            if (abs(one.at - c) > 2) return null
            one.bead + per * (c - one.at)
        }
        return round(x, beside).takeIf { it.isNotEmpty() }
    }

    /** Clips laid at full detail on the pieces `which` gives each. */
    internal fun layAll(cs: List<Int>, from: Float = -1f, to: Float = -1f, which: (Int) -> IntArray) {
        if (cs.isEmpty()) return
        val on = arrayOfNulls<IntArray>(cs.size)
        each(cs.size) { i -> on[i] = which(cs[i]) }
        val all = java.util.BitSet(pieces)
        for (w in on) for (i in w!!) all.set(i)
        usual(all.stream().toArray())
        each(cs.size, from, to) { i -> lay(cs[i], on[i]!!, full = true) }
    }

    /** The pieces clip `c` was laid on last at full detail. */
    internal fun laidOn(c: Int): IntArray = laid[c][2]?.which ?: IntArray(0)

    /** The pieces within `beside` of the one round `bead`. */
    internal fun round(bead: Double, beside: Int): IntArray {
        // Half to even, as the reference rounds.
        val mid = Math.rint(bead / HALF).toInt() - 1
        return (max(0, mid - beside)..min(pieces - 1, mid + beside)).toList().toIntArray()
    }

    /** The place of each of `cs`, all of them laid at full detail. */
    internal fun places(cs: List<Int>): List<Place> {
        val out = arrayOfNulls<Place>(cs.size)
        each(cs.size) { out[it] = place(cs[it], full = true) }
        return out.map { it!! }
    }

    private fun search(scouts: List<Nail>): Array<Place> {
        val near = (0 until clips).map { pages(it, scouts, NEAR) }
        val whole = (0 until clips).filter { near[it] == null }
        layAll((0 until clips).filter { near[it] != null }, SCOUTS_AT, PAGES_AT) { near[it]!! }
        layAll(whole, PAGES_AT, WHOLE_AT) { few(it) }
        var places = placeAll()
        val again = ArrayList<Int>()
        var c = 0
        while (c < clips) {
            var e = c
            while (e < clips && !places[e].sure) e++
            if (e - c >= RUN) for (q in c until e) if (near[q] != null) again += q
            c = e + 1
        }
        if (again.isNotEmpty()) {
            layAll(again, WHOLE_AT, RUNS_AT) { q -> (few(q).toSet() + near[q]!!.toSet()).sorted().toIntArray() }
            places = placeAll()
        }
        overWhole = whole.size + again.size
        return places
    }

    private fun placeAll(): Array<Place> = places((0 until clips).toList()).toTypedArray()

    // ---------- the thread

    /** A sure moment: half frame (or clip) `at` stands on `bead`. */
    internal class Nail(val at: Int, val bead: Int)

    private fun thread(isles: List<List<Nail>>): BeadPath {
        val n = frames / 2
        val path = IntArray(n)
        val inside = BooleanArray(n)
        val cost = halves
        val jobs = ArrayList<() -> Unit>()
        val first = isles.first().first()
        val last = isles.last().last()
        jobs += { Threading.walk(cost, first.at, 0, first.bead, back = true, text.kind, path) }
        jobs += { Threading.walk(cost, last.at, n - 1, last.bead, back = false, text.kind, path) }
        for ((a, b) in isles.zipWithNext()) jobs += { between(cost, a.last(), b.first(), path) }
        for (i in isles) for ((a, b) in i.zipWithNext()) jobs += {
            if (!Threading.nail(cost, a.at, a.bead, b.at, b.bead, text.kind, path))
                for (f in a.at..b.at) path[f] = a.bead + ((b.bead - a.bead).toLong() * (f - a.at) / (b.at - a.at)).toInt()
        }
        each(jobs.size, RUNS_AT, 1f) { jobs[it]() }
        for (i in isles) java.util.Arrays.fill(inside, i.first().at, i.last().at + 1, true)
        return BeadPath(path, inside, frames, text.size)
    }

    /** Between two islands: on from the first and back from the second, cut where the two together cost least. */
    private fun between(cost: Threading.Costs, a: Nail, b: Nail, path: IntArray) {
        val n = b.at - a.at + 1
        // The walks write by frame, so each has a row of its own, moved to begin at 0.
        val moved = Threading.Costs { f, into -> cost.at(a.at + f, into) }
        val on = IntArray(n)
        val back = IntArray(n)
        Threading.walk(moved, 0, n - 1, a.bead, back = false, text.kind, on)
        Threading.walk(moved, n - 1, 0, b.bead, back = true, text.kind, back)
        val c = FloatArray(K)
        var rest = 0.0
        val gain = DoubleArray(n)
        for (f in 0 until n) { moved.at(f, c); gain[f] = c[text.kind[on[f]].toInt()].toDouble(); val w = c[text.kind[back[f]].toInt()].toDouble(); rest += w; gain[f] -= w }
        var sum = 0.0
        var best = Double.MAX_VALUE
        var cut = 0
        for (f in 0 until n) { sum += gain[f]; if (sum < best) { best = sum; cut = f } }
        for (f in 0 until n) path[a.at + f] = if (f <= cut) on[f] else back[f]
    }

    companion object {
        private const val K = Beads.KINDS
        /** A clip: 45 s, begun every half clip; the text's pieces are 2 * [HALF] beads, half apart. */
        internal const val CLIP = 2248
        internal const val ON = CLIP / 2
        internal const val HALF = 554
        /** Frames from one scout to the next: ten minutes. */
        private const val EVERY = 30_000
        /** The whole text is asked by one scout in so many, but by about [LEAST_FAR] at the least. */
        private const val STRIDE = 12
        private const val LEAST_FAR = 6
        /** Pieces looked at each side of the line between two sure scouts: by the scouts between, and by every clip. */
        internal const val BAND = 15
        private const val NEAR = 2
        private const val FEW = 40
        private const val ASKED = 10
        /** Pieces over the whole text that tell a clip's usual spread. */
        private const val SPREAD = 200
        /** Clips each side of a scout in its chain. */
        private const val SIDE = 2
        private const val RUN = 3
        private const val LEAST = 0.02f
        /** A jump inside a chain costs so many spreads at most, a bead's miss this much. */
        private const val HOP = 6f
        private const val MISS = 2f
        /** Sure: this many spreads cheaper than anywhere else, and both costs within so many beads. */
        private const val SURE = 4f
        private const val SAME = 10
        private const val ELSEWHERE = 370
        /** An island's least clips, and what a break in the string costs, in clips. */
        private const val LEAST_CLIPS = 3
        private const val BREAK = 1.5
        /** How far along the search is as each part ends. */
        private const val FAR_AT = 0.25f
        private const val SCOUTS_AT = 0.45f
        private const val PAGES_AT = 0.65f
        private const val WHOLE_AT = 0.75f
        private const val RUNS_AT = 0.95f

        /**
         * Sure moments in the order of the sound strung into islands: one follows another where the text goes forward
         * between them at half to twice `pace`. The string that keeps the most, less [BREAK] for every break; an island of
         * under `least` goes. Lists of numbers.
         */
        internal fun strung(nails: List<Nail>, pace: Double, least: Int = LEAST_CLIPS): List<List<Int>> {
            fun fits(p: Int, q: Int): Boolean { val d = (nails[q].bead - nails[p].bead).toDouble(); val f = (nails[q].at - nails[p].at) * pace; return d > 0.5 * f && d < 2 * f }
            if (nails.isEmpty()) return emptyList()
            val worth = DoubleArray(nails.size)
            val came = IntArray(nails.size) { -1 }
            for (q in nails.indices) {
                var best = 0.0
                for (p in q - 1 downTo 0) {
                    // The furthest a string can be worth is its length: nothing before here can do better.
                    if (p + 1 <= best) break
                    val v = worth[p] - if (fits(p, q)) 0.0 else BREAK
                    if (v > best) { best = v; came[q] = p }
                }
                worth[q] = 1 + best
            }
            var q = worth.indices.maxByOrNull { worth[it] }!!
            val out = ArrayList<ArrayList<Int>>()
            out += ArrayList<Int>()
            while (q >= 0) {
                out.last() += q
                val p = came[q]
                if (p >= 0 && !fits(p, q)) out += ArrayList<Int>()
                q = p
            }
            return out.asReversed().map { it.asReversed().toList() }.filter { it.size >= least }
        }
    }
}
