import java.io.BufferedInputStream
import java.io.DataInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicInteger
import java.util.stream.IntStream
import libri.app.audio.FastRows
import libri.core.sync.*
import libri.core.sync.beads.*

// Libri asks for two overlapping windows at a time. Keep only the last one,
// so a multi-volume book has no PCM file on disk and no book-sized PCM array.
private class AudioStream(val input: DataInputStream) {
    private var previous = ShortArray(0)
    private var offset = 0L
    fun read(at: Long, count: Int): ShortArray {
        val skip = (at - offset).toInt()
        check(skip in 0..previous.size)
        val keep = previous.size - skip
        val samples = ShortArray(count)
        previous.copyInto(samples, 0, skip)
        val bytes = ByteArray((count - keep) * 2)
        input.readFully(bytes)
        ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(samples, keep, count - keep)
        offset = at
        previous = samples
        return samples
    }
}

private fun writeCues(path: BeadPath, text: BeadText, pieces: List<SyncText.Piece>, raw: String, letters: Letters) {
    // Index only actual spoken words. Offsets refer to the original UTF-16
    // text, including the whitespace folded away by the matcher.
    val starts = IntArray(text.size) { -1 }
    val ends = IntArray(text.size)
    for ((s, piece) in pieces.withIndex()) {
        val at = SyncText.words(raw, piece)
        val words = Beads.words(piece.text, letters)
        for ((i, word) in words.withIndex()) {
            if (2 * word.nth + 1 >= at.size) continue
            val a = at[2 * word.nth]
            val b = at[2 * word.nth + 1]
            val begin = text.starts[s] + word.bead
            val end = if (i + 1 < words.size) text.starts[s] + words[i + 1].bead else text.starts[s + 1]
            for (k in begin until end) {
                if (text.kind[k].toInt() != Beads.PAUSE) { starts[k] = a; ends[k] = b }
            }
        }
    }
    val out = System.out.bufferedWriter()
    out.appendLine("share ${path.share}")
    var start = -1
    var end = -1
    var first = 0
    for (i in 0..path.size) {
        val bead = if (i < path.size && path.inside(i)) path.bead(i) else -1
        val next = if (bead >= 0) starts[bead] else -1
        if (next == start) continue
        if (start >= 0) out.appendLine("cue $first ${i * 40} $start $end")
        start = next
        first = i * 40
        if (start >= 0) end = ends[bead]
    }
    out.flush()
}

fun main(args: Array<String>) {
    // A cancelled or killed preparation must also stop CPU work after EOF.
    ProcessHandle.current().parent().ifPresent { it.onExit().thenRun { Runtime.getRuntime().halt(130) } }
    val input = DataInputStream(BufferedInputStream(System.`in`))
    val raw = String(input.readNBytes(input.readInt()), Charsets.UTF_8)
    val samples = input.readLong()
    val letters = Letters.of(args.single())
    val pieces = SyncText.sentences(raw)
    val text = BeadText(pieces.map { it.text }, letters)
    require(text.readable && text.size >= 2 * BeadSearch.HALF) {
        "Fast needs a longer text in a Latin or Cyrillic alphabet. Use Precision for this book."
    }
    val frames = Hearing.framesOf(samples)
    require(frames >= BeadSearch.CLIP + 4 * BeadSearch.ON) {
        "Fast needs at least 135 seconds of narration. Use Precision for short recordings."
    }
    val scores = ByteArray(Math.multiplyExact(frames, Beads.KINDS))
    val pool = SyncParallel { n, job -> IntStream.range(0, n).parallel().forEach { job(it) } }
    val audio = AudioStream(input)
    var from = 0
    Hearing.SHIPPED.stretches(samples, pool, {
        if (from >= frames) null else {
            val start = from
            from = minOf(frames, from + Hearing.BLOCK)
            start until from
        }
    }, audio::read, { false }) { range, got -> got.copyInto(scores, range.first * Beads.KINDS) }
    val rows = FastRows.orPlain
    println("rows " + if (rows === FastRows) "native" else "portable")
    val last = AtomicInteger(-1)
    val result = BeadSearch(scores, text, pool, rows) { value ->
        val percent = (value * 100).toInt()
        if (last.getAndAccumulate(percent, ::maxOf) < percent) println("progress $percent")
    }.run()
    require(result != null && result.share >= 0.30) {
        "No reliable match. Check the edition, language and track order or use Precision."
    }
    writeCues(result, text, pieces, raw, letters)
}
