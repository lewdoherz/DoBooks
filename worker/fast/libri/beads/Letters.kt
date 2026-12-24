package libri.core.sync.beads

import java.text.Normalizer

/** How a language's letters are read as sounds (the reference's letters.py; what each was tried on: docs/sync/BEADS.md). */
enum class Letters {
    ENGLISH,
    ROMANIAN,
    SPANISH,

    /** Every other language in Latin or Cyrillic letters: each letter as the one it sounds nearest. */
    GENERAL;

    companion object {
        /** For a language's code ("en-GB"); [GENERAL] for one not told. */
        fun of(language: String): Letters = when (language.substringBefore('-').substringBefore('_').lowercase()) {
            "en" -> ENGLISH
            "ro" -> ROMANIAN
            "es" -> SPANISH
            else -> GENERAL
        }
    }
}

/** A text spelled so that English's rules read it ([Beads.of]), and which character of the text each of its letters stands for. */
class Spelled(given: String, letters: Letters) {
    val text: String
    private val from: IntArray

    /** The character of the text given that letter `i` stands for. */
    fun at(i: Int): Int = from[i]

    init {
        // Each letter as the nearest of a to z.
        val near = StringBuilder(given.length + 8)
        var places = IntArray(given.length + 16)
        for ((i, raw) in given.withIndex()) {
            if (raw == '\'' || raw == '’') continue
            // A mark written apart, as some books have it (s and a comma below for ș), is read with its letter.
            var end = i + 1
            while (end < given.length && isMark(given[end])) end++
            val c = Beads.low(if (end == i + 1) raw else Normalizer.normalize(given.substring(i, end), Normalizer.Form.NFC)[0])
            val said = if (letters == Letters.ROMANIAN && (c == 'â' || c == 'î')) "a" else nearest(c)
            if (said == null) { places = places.with(near.length, i); near.append(c) }
            else for (x in said) { places = places.with(near.length, i); near.append(x) }
        }
        // Then what the language's own spelling says of them.
        val out = StringBuilder(near.length)
        var i = 0
        while (i < near.length) {
            var c = near[i]
            val at = places[i]
            val before = if (i > 0) near[i - 1] else ' '
            val after = if (i + 1 < near.length) near[i + 1] else ' '
            val soft = after == 'e' || after == 'i'
            i++
            if (letters == Letters.ROMANIAN) {
                if ((c == 'c' || c == 'g') && after == 'h' && i + 1 < near.length && (near[i + 1] == 'e' || near[i + 1] == 'i')) {
                    if (c == 'c') c = 'k'
                    i++
                } else if (c == 'g' && soft) c = 'j'
            } else if (letters == Letters.SPANISH) {
                // Silent: h, and the u of que, qui, gue and gui.
                if (c == 'h' && before != 'c' && before != 's' || c == 'u' && soft && (before == 'q' || before == 'g')) continue
                if (c == 'j' || c == 'g' && soft) c = 'k' else if (c == 'l' && after == 'l') { c = 'y'; i++ }
            }
            // Never past the letter being read, so written over in place.
            places[out.length] = at
            out.append(c)
        }
        text = out.toString()
        from = places
    }

    private fun IntArray.with(i: Int, value: Int): IntArray = (if (i < size) this else copyOf(2 * size)).also { it[i] = value }

    private companion object {
        /** The letters whose sound is not their shape's without its marks. */
        val OWN = HashMap<Char, String>().apply {
            for (p in ("ß ss æ e œ e ø o ł l đ d ð d þ t ı i ŋ n ç s š sh ș sh ş sh č ch ć ch ž j ț ts ţ ts " +
                "а a б b в v г g д d е e ж j з z и i к k л l м m н n о o п p р r с s т t у u ф f х k ц ts ч ch ш sh щ sh ы i э e ю u я a " +
                "і i є e ґ g ђ j ј i љ l њ n ћ ch џ j ѓ g ќ k ѕ ts").split(' ').chunked(2)) put(p[0][0], p[1])
            put('ъ', "")
            put('ь', "")
        }

        fun isMark(c: Char): Boolean = c.code >= 0x300 && Character.getType(c) == Character.NON_SPACING_MARK.toInt()

        /** The Latin and Cyrillic letters with [nearest] found once. */
        val KNOWN: Array<String?> = Array(0x530) { find(it.toChar()) }

        /** `c`, a small letter, as the letters a to z it sounds nearest; null for one that stays as it is. */
        fun nearest(c: Char): String? = if (c.code < 128) null else if (c.code < KNOWN.size) KNOWN[c.code] else if (c in '\u1E00'..'\u1EFF') find(c) else null

        fun find(c: Char): String? {
            if (c.code < 128) return null
            OWN[c]?.let { return it }
            val bare = Normalizer.normalize(c.toString(), Normalizer.Form.NFD).filter { !isMark(it) }
            return if (bare == c.toString()) null else bare.map { OWN[it] ?: it.toString() }.joinToString("")
        }
    }
}
