package space.notmy.corrugation

import kotlin.math.abs
import kotlin.math.cbrt
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** An RGB picture, 0xRRGGBB. */
class Pixels(val width: Int, val height: Int, val rgb: IntArray) {
    fun scaled(w: Int, h: Int) = sampled(w, h, width, height) { x, y -> rgb[y * width + x] }

    fun crop(left: Int, top: Int, w: Int, h: Int) =
        Pixels(w, h, IntArray(w * h) { rgb[(top + it / w) * width + left + it % w] })

    fun quarterTurn() =
        Pixels(height, width, IntArray(rgb.size) { rgb[(height - 1 - it % height) * width + it / height] })
}

/** A picture of [w] x [h] from a larger source, each pixel averaged from several of its own. */
inline fun sampled(
    w: Int, h: Int, fromWidth: Int, fromHeight: Int, most: Int = 6, rgbAt: (Int, Int) -> Int,
): Pixels {
    val n = (max(fromWidth.toFloat() / w, fromHeight.toFloat() / h) + 0.99f).toInt().coerceIn(1, most)
    val out = IntArray(w * h)
    for (i in out.indices) {
        var r = 0
        var g = 0
        var b = 0
        for (k in 0 until n * n) {
            val x = ((i % w) * n + k % n) * 2L + 1
            val y = ((i / w) * n + k / n) * 2L + 1
            val c = rgbAt((x * fromWidth / (2L * n * w)).toInt(), (y * fromHeight / (2L * n * h)).toInt())
            r += c shr 16 and 255
            g += c shr 8 and 255
            b += c and 255
        }
        val all = n * n
        out[i] = (r / all shl 16) or (g / all shl 8) or (b / all)
    }
    return Pixels(w, h, out)
}

/** What each patch of a picture looks like: unit vectors of [depth], row by row. */
class Looks(val columns: Int, val rows: Int, val depth: Int, val values: FloatArray)

/** Describes pictures whose sides are multiples of [PATCH]. */
fun interface Embedder {
    fun embed(picture: Pixels): Looks

    companion object {
        const val PATCH = 14
    }
}

/**
 * Which colours set an item apart from what it was photographed on. The model all but ignores colour,
 * though it is what makes a small thing stand out.
 */
class Tint private constructor(private val odds: FloatArray) {
    /** Where [scene] has most of the item's colours, best first; none if they are nothing special. */
    fun find(scene: Pixels): List<Spot> {
        val columns = max(1, (120 * sqrt(scene.width.toFloat() / scene.height)).roundToInt())
        val rows = max(1, 120 * 120 / columns)
        val small = scene.scaled(columns, rows)
        val raw = FloatArray(columns * rows) { odds[bin(small.rgb[it])] }
        val heat = raw.smoothed(columns, rows, 2)
        return heat.peaks(columns, max(columns, rows) / 12, 3).filter { heat[it] > DISTINCT }.map {
            Spot((it % columns + 0.5f) / columns, (it / columns + 0.5f) / rows, heat[it])
        }
    }

    companion object {
        private const val SIDE = 20
        /** As a logarithm: nearly 3 times likelier on the item. */
        private const val DISTINCT = 1f

        /** [isItem] says which cells of [photo], in as many [columns], show the item. */
        fun of(photo: Pixels, columns: Int, rows: Int, isItem: (Int) -> Boolean): Tint {
            val small = photo.scaled(columns * 2, rows * 2)
            val item = FloatArray(SIDE * SIDE)
            val rest = FloatArray(SIDE * SIDE)
            for (i in small.rgb.indices) {
                val cell = i / small.width / 2 * columns + i % small.width / 2
                (if (isItem(cell)) item else rest)[bin(small.rgb[i])]++
            }
            fun share(of: FloatArray) = of.smoothed(SIDE, SIDE, 1).also {
                val all = max(1f, of.sum())
                for (i in it.indices) it[i] = it[i] / all + 0.002f
            }
            val a = share(item)
            val b = share(rest)
            return Tint(FloatArray(a.size) { ln(a[it] / b[it]) })
        }

        /** Hue and strength of colour, whatever the brightness: a and b of CIELAB. */
        private fun bin(rgb: Int): Int {
            val r = LIGHT[rgb shr 16 and 255]
            val g = LIGHT[rgb shr 8 and 255]
            val b = LIGHT[rgb and 255]
            val x = curve((0.4124f * r + 0.3576f * g + 0.1805f * b) / 0.9505f)
            val y = curve(0.2126f * r + 0.7152f * g + 0.0722f * b)
            val z = curve((0.0193f * r + 0.1192f * g + 0.9505f * b) / 1.089f)
            fun step(v: Float) = ((v + 80) / 160 * SIDE).toInt().coerceIn(0, SIDE - 1)
            return step(500 * (x - y)) * SIDE + step(200 * (y - z))
        }

        private val LIGHT = FloatArray(256) {
            val v = it / 255f
            if (v > 0.04045f) ((v + 0.055f) / 1.055f).pow(2.4f) else v / 12.92f
        }

        private fun curve(v: Float) = if (v > 0.008856f) cbrt(v) else 7.787f * v + 16 / 116f
    }
}

/** Each cell averaged with those up to [reach] away. */
private fun FloatArray.smoothed(columns: Int, rows: Int, reach: Int) = FloatArray(size) { i ->
    var sum = 0f
    var n = 0
    for (y in max(0, i / columns - reach)..min(rows - 1, i / columns + reach)) {
        for (x in max(0, i % columns - reach)..min(columns - 1, i % columns + reach)) {
            sum += this[y * columns + x]
            n++
        }
    }
    sum / n
}

/** The highest cells, best first, more than [apart] from each other. */
private fun FloatArray.peaks(columns: Int, apart: Int, most: Int): List<Int> {
    val left = copyOf()
    return List(most) {
        val best = left.indices.maxBy { left[it] }
        for (i in left.indices) {
            if (abs(i % columns - best % columns) <= apart && abs(i / columns - best / columns) <= apart) {
                left[i] = Float.NEGATIVE_INFINITY
            }
        }
        best
    }.distinct()
}

/** A place that looks like the item, in fractions of the picture. */
data class Spot(val x: Float, val y: Float, val score: Float)

/** What a look found, and where it would be worth looking closer whatever it found. Best first. */
class Found(val spots: List<Spot>, val guesses: List<Spot>)

/**
 * What one photo shows, as patches of the item and of what it was photographed on.
 *
 * The numbers here and in [find] were tuned on photos of real items and the bags they are in.
 */
class Fingerprint private constructor(
    private val depth: Int, private val item: FloatArray, private val background: FloatArray, val tint: Tint,
) {
    companion object {
        fun of(photo: Pixels, embedder: Embedder): Fingerprint {
            val whole = embedder.embed(photo.fitted(518))
            val columns = whole.columns
            val rows = whole.rows
            val depth = whole.depth
            fun atEdge(i: Int) = i % columns < 2 || i % columns >= columns - 2 ||
                i / columns < 2 || i / columns >= rows - 2
            val cells = 0 until columns * rows
            val edges = cells.filter(::atEdge)
            val background = whole.values.pick(edges, depth)

            // The item is what differs from the edges.
            val unlike = FloatArray(cells.count()) {
                if (atEdge(it)) 0f else 1 - bestMean(whole.values, it, depth, background, 5)
            }
            val cut = (unlike.maxOrNull() ?: 0f) / 2
            val item = cells.filter { unlike[it] > cut }
            val tint = Tint.of(photo, columns, rows) { unlike[it] > cut }
            val crop = if (item.isEmpty()) photo else {
                val xs = item.map { it % columns }.sorted()
                val ys = item.map { it / columns }.sorted()
                val low = (0.02 * (item.size - 1)).toInt()
                val high = (0.98 * (item.size - 1)).toInt()
                val left = xs[low] * photo.width / columns
                val top = ys[low] * photo.height / rows
                photo.crop(
                    left, top,
                    max(1, (xs[high] + 1) * photo.width / columns - left),
                    max(1, (ys[high] + 1) * photo.height / rows - top),
                )
            }

            // It may lie any way up, near or far.
            val patches = ArrayList<FloatArray>()
            var turned = crop
            repeat(4) {
                for (side in intArrayOf(112, 224)) {
                    val looks = embedder.embed(turned.fitted(side))
                    val all = 0 until looks.columns * looks.rows
                    val own = all.filter { bestMean(looks.values, it, depth, background, 1) < 0.75f }
                    patches.add(looks.values.pick((if (own.size > 3) own else all.toList()).spread(24), depth))
                }
                turned = turned.quarterTurn()
            }
            // Fewer are quicker to look for, and do as well there.
            return Fingerprint(depth, patches.reduce(FloatArray::plus), whole.values.pick(edges.spread(48), depth), tint)
        }

        const val MOST_SPOTS = 3
        private const val MOST_GUESSES = 6

        /** Two spots are on one thing if what lies between them is at least this much like it too. */
        private const val JOINED = 0.8f

        /** Where [scene] looks most like the item in any of [photos], best first. */
        fun find(photos: List<Fingerprint>, scene: Looks, floor: Float = Look.Kind.WHOLE.floor): Found {
            if (photos.isEmpty()) return Found(emptyList(), emptyList())
            val columns = scene.columns
            val rows = scene.rows
            val raw = FloatArray(columns * rows) { i ->
                photos.maxOf {
                    bestMean(scene.values, i, it.depth, it.item, 3) -
                        0.5f * bestMean(scene.values, i, it.depth, it.background, 5)
                }
            }
            val heat = raw.smoothed(columns, rows, 1)
            val apart = max(2, (max(columns, rows) * 0.08f).roundToInt())
            val peaks = heat.peaks(columns, apart, MOST_SPOTS * 4)
            val things = ArrayList<ArrayList<Int>>()
            for (peak in peaks) {
                if (heat[peak] < floor) break
                val same = things.find { joined(heat, columns, it[0], peak, 2 * apart + 1) }
                if (same != null) same.add(peak) else if (things.size < MOST_SPOTS) things.add(arrayListOf(peak))
            }
            fun spot(cells: List<Int>): Spot {
                val all = cells.sumOf { heat[it].toDouble() }
                fun middle(at: (Int) -> Int) = (cells.sumOf { (at(it) + 0.5) * heat[it] } / all).toFloat()
                return Spot(middle { it % columns } / columns, middle { it / columns } / rows, heat[cells[0]])
            }
            return Found(things.map(::spot), peaks.take(MOST_GUESSES).map {
                Spot((it % columns + 0.5f) / columns, (it / columns + 0.5f) / rows, heat[it])
            })
        }

        private fun joined(heat: FloatArray, columns: Int, a: Int, b: Int, reach: Int): Boolean {
            val dx = b % columns - a % columns
            val dy = b / columns - a / columns
            val steps = max(abs(dx), abs(dy))
            return steps <= reach && (0..steps).all {
                val x = a % columns + (dx * it.toFloat() / steps).roundToInt()
                val y = a / columns + (dy * it.toFloat() / steps).roundToInt()
                heat[y * columns + x] >= JOINED * heat[b]
            }
        }
    }
}

/** Part of a picture, in the units of what it is used with. */
class Area(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val width get() = right - left
    val height get() = bottom - top

    fun has(x: Float, y: Float) = x in left..right && y in top..bottom

    /** [part], in fractions of this, in the units of this. */
    fun part(part: Area) = Area(
        left + part.left * width, top + part.top * height, left + part.right * width, top + part.bottom * height,
    )

    /**
     * For a part of a view measuring 1 x 1, where a look at it can tell that something is absent: not
     * near where it cuts through the view, as things there are cut too.
     */
    fun sure(): Area {
        val x = width / 5
        val y = height / 5
        return Area(
            if (left > 0) left + x else left, if (top > 0) top + y else top,
            if (right < 1) right - x else right, if (bottom < 1) bottom - y else bottom,
        )
    }
}

/** Somewhere to look: [part] of the view, in fractions of it. */
class Look(val part: Area, val kind: Kind) {
    /** Takes places scoring at least [floor], tuned on photos of real things, some there and some not. */
    enum class Kind(val floor: Float) {
        WHOLE(0.37f),
        // More looks give more chances to be wrong.
        QUARTER(0.45f), GUESS(0.45f),
        /** A second look at a guess that only just missed. */
        AGAIN(0.45f),
    }
}

/**
 * One look's answer, in pixels of the frame it was taken from, which [drift] follows. Whatever else
 * there is in [area], it would have found, if of a size that shows in looks of its [kind].
 */
class Sighting(
    val drift: Drift, val area: Area, val kind: Look.Kind, val spots: List<Spot>, val guesses: List<Spot> = emptyList(),
    /** Guesses going by colour alone. */
    val tinted: List<Spot> = emptyList(),
) {
    /** How many looks there have been since. */
    var age = 0
}

/**
 * Decides where to look, and puts together what the looks have found.
 *
 * What is small or far away barely shows in the whole view, but usually as one of its best guesses.
 * So those are looked at closer, wherever they are.
 */
class Sightings(private val width: Int, private val height: Int) {
    private var kept = emptyList<Sighting>()
    private var turn = 0

    private fun dx(s: Sighting) = s.drift.x * width.toFloat() / Drift.WIDTH
    private fun dy(s: Sighting) = s.drift.y * height.toFloat() / Drift.HEIGHT
    private fun Spot.now(s: Sighting) = Spot(x + dx(s), y + dy(s), score)
    private fun near(a: Spot, b: Spot, view: Area, within: Float) =
        abs(a.x - b.x) <= within * view.width && abs(a.y - b.y) <= within * view.height

    val latest get() = kept.lastOrNull()

    /** What the latest look only just missed, if it still shows. Worth focusing on. */
    fun nearMiss(view: Area): Spot? = latest?.takeIf { it.kind == Look.Kind.GUESS }?.let { last ->
        last.guesses.firstOrNull()?.takeIf { it.score in NEAR_MISS..<Look.Kind.GUESS.floor }?.now(last)
    }?.takeIf { view.has(it.x, it.y) }

    /** Where to look next. [view] is the part of the frame that shows. */
    fun next(view: Area): Look {
        pointedAt?.let {
            pointedAt = null
            return closer(it, view, GUESS, Look.Kind.GUESS)
        }
        nearMiss(view)?.let { return closer(it, view, AGAIN, Look.Kind.AGAIN) }
        val look = when (val turn = TURNS[turn++ % TURNS.size]) {
            is Look -> turn
            TINTED -> guess(view) { it.tinted } ?: guess(view)
            else -> guess(view)
        }
        // Without a guess, the view must have changed.
        return look ?: Look(Area(0f, 0f, 1f, 1f), Look.Kind.WHOLE)
    }

    /** Where the user says to look, next. */
    var pointedAt: Spot? = null

    private fun guess(view: Area, from: (Sighting) -> List<Spot> = { it.guesses }): Look? {
        val tried = kept.filter { it.kind == Look.Kind.GUESS && it.age < RETRY }
        val best = kept.filter { it.kind == Look.Kind.WHOLE || it.kind == Look.Kind.QUARTER }.flatMap { k ->
            // Closer looks score higher all round.
            val less = if (k.kind == Look.Kind.WHOLE) 0f else 0.05f
            from(k).map { it.now(k).copy(score = it.score - less) }
        }.filter { g -> view.has(g.x, g.y) && tried.none { it.area.has(g.x - dx(it), g.y - dy(it)) } }.maxByOrNull { it.score }
            ?: return null
        return closer(best, view, GUESS, Look.Kind.GUESS)
    }

    /** At [size] of the view, around [at] as far as the view allows. */
    private fun closer(at: Spot, view: Area, size: Float, kind: Look.Kind): Look {
        val left = ((at.x - view.left) / view.width - size / 2).coerceIn(0f, 1 - size)
        val top = ((at.y - view.top) / view.height - size / 2).coerceIn(0f, 1 - size)
        return Look(Area(left, top, left + size, top + size), kind)
    }

    /** Replaces what an earlier such look found where this one looked. */
    fun add(new: Sighting) {
        kept = kept.map { old ->
            // Each size of thing shows best from its own distance, so other looks don't refute it.
            fun List<Spot>.left() = if (old.kind != new.kind) this else filterNot {
                new.area.has(it.x + dx(old) - dx(new), it.y + dy(old) - dy(new))
            }
            Sighting(old.drift, old.area, old.kind, old.spots.left(), old.guesses.left(), old.tinted.left()).apply { age = old.age + 1 }
        }.filter { it.age <= TURNS.size } + new
    }

    /** Moves everything along with the view, forgetting what can't be followed. */
    fun follow(now: ByteArray) {
        kept = kept.filter { it.drift.follow(now) }
    }

    /** Where they are now, best first, the same thing only once. */
    fun spots(view: Area): List<Spot> {
        val out = ArrayList<Spot>()
        for (s in kept.flatMap { k -> k.spots.map { it.now(k) } }.sortedByDescending { it.score }) {
            if (out.size == Fingerprint.MOST_SPOTS) break
            if (view.has(s.x, s.y) && out.none { near(it, s, view, SAME) }) out.add(s)
        }
        return out
    }

    companion object {
        private const val SAME = 0.15f
        private const val GUESS = 0.3f
        private const val AGAIN = 0.2f
        private const val NEAR_MISS = 0.3f
        /** After how many looks to check a guess again. */
        private const val RETRY = 8
        private const val HALF = 0.54f
        private val WHOLE = Look(Area(0f, 0f, 1f, 1f), Look.Kind.WHOLE)
        private fun quarter(left: Float, top: Float) =
            Look(Area(left, top, left + HALF, top + HALF), Look.Kind.QUARTER)
        /** For the best guess so far, going by looks or by colour. */
        private const val BEST = "best"
        private const val TINTED = "tinted"
        /** The quarters make better guesses than the whole. */
        private val TURNS = listOf(
            WHOLE, BEST, TINTED, BEST, quarter(0f, 0f), quarter(1 - HALF, 1 - HALF), BEST,
            WHOLE, BEST, BEST, quarter(1 - HALF, 0f), quarter(0f, 1 - HALF), BEST,
        )
    }
}

/** The size nearest [area] patches in the shape of [width] x [height], in pixels. */
fun patchedSize(width: Int, height: Int, area: Int): Pair<Int, Int> {
    val columns = max(1, sqrt(area.toFloat() * width / height).roundToInt())
    return columns * Embedder.PATCH to max(1, area / columns) * Embedder.PATCH
}

private fun Pixels.fitted(side: Int): Pixels {
    val scale = side.toFloat() / max(width, height) / Embedder.PATCH
    return scaled(
        max(1, (width * scale).roundToInt()) * Embedder.PATCH,
        max(1, (height * scale).roundToInt()) * Embedder.PATCH,
    )
}

/** At most [n] of them, evenly spaced. */
private fun List<Int>.spread(n: Int) =
    if (size <= n) this else List(n) { this[it * (size - 1) / (n - 1)] }

private fun FloatArray.pick(rows: List<Int>, depth: Int): FloatArray {
    val out = FloatArray(rows.size * depth)
    rows.forEachIndexed { i, row -> copyInto(out, i * depth, row * depth, (row + 1) * depth) }
    return out
}

/** How alike row [row] of [a] and its [n] nearest rows of [b] are, on average. */
private fun bestMean(a: FloatArray, row: Int, depth: Int, b: FloatArray, n: Int): Float {
    val best = FloatArray(min(n, b.size / depth)) { -1f }
    val from = row * depth
    for (start in b.indices step depth) {
        // Four sums at a time run several times faster than one.
        var s0 = 0f
        var s1 = 0f
        var s2 = 0f
        var s3 = 0f
        var k = 0
        while (k + 3 < depth) {
            s0 += a[from + k] * b[start + k]
            s1 += a[from + k + 1] * b[start + k + 1]
            s2 += a[from + k + 2] * b[start + k + 2]
            s3 += a[from + k + 3] * b[start + k + 3]
            k += 4
        }
        while (k < depth) {
            s0 += a[from + k] * b[start + k]
            k++
        }
        var dot = s0 + s1 + s2 + s3
        for (i in best.indices) {
            if (dot > best[i]) {
                val worse = best[i]
                best[i] = dot
                dot = worse
            }
        }
    }
    return best.average().toFloat()
}

/**
 * Follows how far the view has moved since one frame, by lining up small grey copies.
 *
 * Always against that first frame, so that errors don't add up.
 */
class Drift(private val first: ByteArray) {
    /** In pixels of the small copy. */
    var x = 0
        private set
    var y = 0
        private set

    /** False once the view has moved too far, or changed too much, to tell. */
    fun follow(now: ByteArray): Boolean {
        var best = -1f
        val fromX = x
        val fromY = y
        for (dy in fromY - REACH..fromY + REACH) {
            for (dx in fromX - REACH..fromX + REACH) {
                if (abs(dx) > WIDTH / 2 || abs(dy) > HEIGHT / 2) continue
                val a = alike(now, dx, dy)
                if (a > best) {
                    best = a
                    x = dx
                    y = dy
                }
            }
        }
        return best > ALIKE
    }

    /** How well the two correlate where they overlap, from -1 to 1. Brighter or darker is no matter. */
    private fun alike(now: ByteArray, dx: Int, dy: Int): Float {
        var n = 0
        var a = 0L
        var b = 0L
        var aa = 0L
        var bb = 0L
        var ab = 0L
        for (row in max(0, dy) until min(HEIGHT, HEIGHT + dy) step 2) {
            for (column in max(0, dx) until min(WIDTH, WIDTH + dx) step 2) {
                val p = now[row * WIDTH + column].toInt() and 255
                val q = first[(row - dy) * WIDTH + column - dx].toInt() and 255
                n++
                a += p
                b += q
                aa += p * p
                bb += q * q
                ab += p * q
            }
        }
        val spread = (n * aa - a * a).toDouble() * (n * bb - b * b)
        // Two blanks are alike.
        return if (spread <= 0) (if (n * aa == a * a && n * bb == b * b) 1f else 0f)
        else ((n * ab - a * b) / sqrt(spread)).toFloat()
    }

    companion object {
        const val WIDTH = 96
        const val HEIGHT = 72
        private const val REACH = 4
        /** A shaken, turned, or relit view stays above 0.9, and another one below 0.6. */
        private const val ALIKE = 0.8f
    }
}

/** Blurred, as a pixel's width of movement changes small lights a lot. [grey] is a small copy of a frame. */
fun softened(grey: ByteArray): ByteArray = ByteArray(grey.size) {
    val x = it % Drift.WIDTH
    val y = it / Drift.WIDTH
    var sum = 0
    for (k in 0 until 9) {
        val nearX = (x + k % 3 - 1).coerceIn(0, Drift.WIDTH - 1)
        val nearY = (y + k / 3 - 1).coerceIn(0, Drift.HEIGHT - 1)
        sum += grey[nearY * Drift.WIDTH + nearX].toInt() and 255
    }
    (sum / 9).toByte()
}
