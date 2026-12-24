/* The two inner loops of a pairing's search, eight beads at a time. They give the numbers core's PlainRows gives, which says
   what they do and is what they are checked against; Libri uses that one where this library does not load. */
#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#if defined(__aarch64__)
#include <arm_neon.h>
typedef uint16x8_t V;
static inline V load(const uint16_t *p) { return vld1q_u16(p); }
static inline void store(uint16_t *p, V v) { vst1q_u16(p, v); }
static inline V least(V a, V b) { return vminq_u16(a, b); }
static inline V plus(V a, V b) { return vqaddq_u16(a, b); }
static inline V less(V a, V by) { return vqsubq_u16(a, by); }
static inline V all(uint16_t x) { return vdupq_n_u16(x); }
static inline V same(V a, V b) { return vceqq_u16(a, b); }
static inline V pick(V mask, V yes, V no) { return vbslq_u16(mask, yes, no); }
static inline V of(V table, V which) { return vreinterpretq_u16_u8(vqtbl1q_u8(vreinterpretq_u8_u16(table), vreinterpretq_u8_u16(which))); }
static inline uint16_t lowest(V v) { return vminvq_u16(v); }
#else
#include <smmintrin.h>
typedef __m128i V;
static inline V load(const uint16_t *p) { return _mm_loadu_si128((const V *)p); }
static inline void store(uint16_t *p, V v) { _mm_storeu_si128((V *)p, v); }
static inline V least(V a, V b) { return _mm_min_epu16(a, b); }
static inline V plus(V a, V b) { return _mm_adds_epu16(a, b); }
static inline V less(V a, V by) { return _mm_subs_epu16(a, by); }
static inline V all(uint16_t x) { return _mm_set1_epi16((short)x); }
static inline V same(V a, V b) { return _mm_cmpeq_epi16(a, b); }
static inline V pick(V mask, V yes, V no) { return _mm_blendv_epi8(no, yes, mask); }
static inline V of(V table, V which) { return _mm_shuffle_epi8(table, which); }
static inline uint16_t lowest(V v) { return (uint16_t)_mm_extract_epi16(_mm_minpos_epu16(v), 0); }
#endif

enum { KINDS = 5, ON = 8, FRONT = 8, LEVEL = 16, MOST = 65535 };

/* Room for one piece, from one block: the row with FRONT beads of none before it, what passing the bead before each costs,
   the bytes that pick each bead's cost out of a frame's, and the beads at the marks. */
typedef struct { uint16_t *row, *over, *which, *mark[3]; void *block; int wide; } Room;

static int room(Room *r, int most) {
    r->wide = (most + ON - 1) / ON * ON;
    const size_t one = (size_t)r->wide + FRONT + ON;
    uint16_t *p = r->block = malloc(6 * one * sizeof(uint16_t));
    if (!p) return 0;
    for (size_t i = 0; i < 6 * one; i++) p[i] = MOST;
    r->row = p + FRONT; r->over = p + one + FRONT; r->which = p + 2 * one + FRONT;
    for (int t = 0; t < 3; t++) r->mark[t] = p + (3 + t) * one + FRONT;
    return 1;
}

/* The beads of one piece put in the room; those past its end cost all there is. */
static void enter(Room *r, const uint8_t *kind, int m, const uint16_t *pass) {
    for (int j = 0; j < r->wide; j++) {
        const int k = j < m ? kind[j] : KINDS;
        r->which[j] = (uint16_t)(2 * k | (2 * k + 1) << 8);
        r->over[j] = j > 1 && j <= m ? pass[kind[j - 1]] : MOST;
    }
}

static inline V frame(const uint16_t *cost) {
    uint16_t c[ON] = { cost[0], cost[1], cost[2], cost[3], cost[4], MOST, MOST, MOST };
    return load(c);
}

/* The row's least, taken off all of it: what is left fits sixteen bits. A bead that costs all there is stays so. */
static uint32_t level(uint16_t *row, int wide) {
    V low = all(MOST);
    for (int j = 0; j < wide; j += ON) low = least(low, load(row + j));
    const uint16_t by = lowest(low);
    if (by) for (int j = 0; j < wide; j += ON) { const V v = load(row + j); store(row + j, pick(same(v, all(MOST)), v, less(v, all(by)))); }
    return by;
}

/* A frame on: from the last bead to the first, so the beads before each are still the frame before's. */
static inline void on(uint16_t *row, const uint16_t *over, const uint16_t *which, int wide, V cost) {
    for (int j = wide - ON; j >= 0; j -= ON) {
        const V v = least(least(load(row + j), load(row + j - 1)), plus(load(row + j - 2), load(over + j)));
        store(row + j, plus(v, of(cost, load(which + j))));
    }
}

/* As [on], the marks set so far brought along: staying is taken before a step, a step before passing one over. */
static inline void bring(uint16_t *row, const uint16_t *over, const uint16_t *which, int wide, V cost, uint16_t **mark, int marks) {
    for (int j = wide - ON; j >= 0; j -= ON) {
        const V up = load(row + j), one = load(row + j - 1), v = least(up, one), w = least(v, plus(load(row + j - 2), load(over + j)));
        const V stay = same(w, up), step = same(w, one);
        for (int t = 0; t < marks; t++) store(mark[t] + j, pick(stay, load(mark[t] + j), pick(step, load(mark[t] + j - 1), load(mark[t] + j - 2))));
        store(row + j, plus(w, of(cost, load(which + j))));
    }
}

/* What a call was given, copied out of Java's arrays so no collection waits for it; the beads come a piece at a time. */
typedef struct { Room r; uint16_t *cost, pass[KINDS]; uint8_t *kind; int beads, half; } Given;

static int given(JNIEnv *env, Given *g, jshortArray cost, jint n, jbyteArray kind, jshortArray pass, jint half) {
    memset(g, 0, sizeof *g);
    g->half = half; g->beads = (*env)->GetArrayLength(env, kind);
    g->cost = malloc((size_t)n * KINDS * sizeof(uint16_t)); g->kind = malloc(2 * (size_t)half);
    if (!g->cost || !g->kind || !room(&g->r, 2 * half)) return 0;
    (*env)->GetShortArrayRegion(env, cost, 0, n * KINDS, (jshort *)g->cost);
    (*env)->GetShortArrayRegion(env, pass, 0, KINDS, (jshort *)g->pass);
    return !(*env)->ExceptionCheck(env);
}
static void over(Given *g) { free(g->cost); free(g->kind); free(g->r.block); }

/* Piece `w` entered, the clip's first frame on it: how many beads it has. */
static int begin(JNIEnv *env, Given *g, jbyteArray kind, int w) {
    const int from = w * g->half, left = g->beads - from, size = left < 2 * g->half ? left : 2 * g->half;
    (*env)->GetByteArrayRegion(env, kind, from, size, (jbyte *)g->kind);
    if ((*env)->ExceptionCheck(env)) return 0;
    enter(&g->r, g->kind, size, g->pass);
    const V first = frame(g->cost);
    for (int j = 0; j < g->r.wide; j += ON) store(g->r.row + j, of(first, load(g->r.which + j)));
    return size;
}

JNIEXPORT void JNICALL Java_libri_app_audio_FastRows_fits(JNIEnv *env, jobject self, jshortArray cost, jint n, jbyteArray kind, jshortArray pass, jint half, jintArray out) {
    (void)self;
    Given g;
    const int count = (*env)->GetArrayLength(env, out);
    jint *sums = calloc((size_t)count, sizeof(jint));
    int good = given(env, &g, cost, n, kind, pass, half) && sums;
    for (int w = 0; good && w < count; w++) {
        Room *r = &g.r;
        if (!(good = begin(env, &g, kind, w) > 0)) break;
        for (int i = 1; i < n; i++) {
            if (i % LEVEL == 0) sums[w] += (jint)level(r->row, r->wide);
            on(r->row, r->over, r->which, r->wide, frame(g.cost + i * KINDS));
        }
        sums[w] += (jint)level(r->row, r->wide);
    }
    if (good) (*env)->SetIntArrayRegion(env, out, 0, count, sums);
    else if (!(*env)->ExceptionCheck(env)) (*env)->ThrowNew(env, (*env)->FindClass(env, "java/lang/OutOfMemoryError"), "bead rows");
    free(sums); over(&g);
}

JNIEXPORT void JNICALL Java_libri_app_audio_FastRows_lay(JNIEnv *env, jobject self, jshortArray cost, jint n, jbyteArray kind, jshortArray pass, jint half, jintArray pieces, jintArray out) {
    (void)self;
    Given g;
    const int count = (*env)->GetArrayLength(env, pieces), marks[3] = { n / 4, n / 2, n / 2 + n / 4 };
    int good = given(env, &g, cost, n, kind, pass, half);
    for (int q = 0; good && q < count; q++) {
        Room *r = &g.r;
        jint w, got[4];
        (*env)->GetIntArrayRegion(env, pieces, q, 1, &w);
        const int size = begin(env, &g, kind, w);
        if (!(good = size > 0)) break;
        uint32_t sum = 0;
        int set = 0;
        for (int i = 1; i < n; i++) {
            if (i % LEVEL == 0) sum += level(r->row, r->wide);
            if (set) bring(r->row, r->over, r->which, r->wide, frame(g.cost + i * KINDS), r->mark, set);
            else on(r->row, r->over, r->which, r->wide, frame(g.cost + i * KINDS));
            if (set < 3 && i == marks[set]) { for (int j = 0; j < r->wide; j++) r->mark[set][j] = (uint16_t)j; set++; }
        }
        sum += level(r->row, r->wide);
        int best = 0;
        for (int j = 1; j < size; j++) if (r->row[j] < r->row[best]) best = j;
        got[0] = (jint)(sum + r->row[best]);
        for (int t = 0; t < 3; t++) got[1 + t] = r->mark[t][best];
        (*env)->SetIntArrayRegion(env, out, 4 * q, 4, got);
    }
    if (!good && !(*env)->ExceptionCheck(env)) (*env)->ThrowNew(env, (*env)->FindClass(env, "java/lang/OutOfMemoryError"), "bead rows");
    over(&g);
}
