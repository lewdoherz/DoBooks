package libri.core.sync
/** The phone's voice reading one sentence: 16 kHz mono samples (empty when it failed). Blocks. */
fun interface SyncVoice {
    fun read(sentence: String): ShortArray

    /**
     * Sentences the search will ask for soon, in order: a voice may read them ahead on its own thread. The same sentence
     * must read the same either way.
     */
    fun ahead(sentences: List<String>) {}

    /** The sentences told [ahead] and not read yet are no longer wanted; one a read waits for is still read. */
    fun notAhead() {}
}

/** The audiobook's sound, one timeline, 16 kHz mono. Blocks. */
interface SyncSound {
    val samples: Long

    /** `count` samples from sample `from` (fewer at the end). */
    fun read(from: Long, count: Int): ShortArray

    /** Samples [from, to) will be read soon and may be decoded ahead; read must give the same samples either way. */
    fun prepare(from: Long, to: Long) {}
}

/** Runs `count` tasks, each given its number, side by side or one by one; no result of the search depends on which. */
fun interface SyncParallel {
    fun run(count: Int, task: (Int) -> Unit)

    companion object {
        val ONE_BY_ONE = SyncParallel { count, task -> for (i in 0 until count) task(i) }
    }
}

/** Raised between two layings when the search is called off (Search.cancelled). */
class SyncCancelled : RuntimeException("called off")

/** Raised at the search's next check once a pairing's minute has come (Search.outOfTime); pair() catches it. */
class SyncOutOfTime : RuntimeException("out of time")

/** The part of its work a search has turned to, for a screen that shows it is busy. */
enum class SyncPart { VOICE, SOUND, LAYING }
