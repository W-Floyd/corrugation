package space.notmy.corrugation

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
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

/** A place that looks like the item, in fractions of the picture. */
data class Spot(val x: Float, val y: Float, val score: Float)

/**
 * What one photo shows, as patches of the item and of what it was photographed on.
 *
 * The numbers here and in [find] were tuned on photos of real items and the bags they are in.
 */
class Fingerprint private constructor(
    private val depth: Int, private val item: FloatArray, private val background: FloatArray,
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
            val background = whole.values.pick(cells.filter(::atEdge).spread(48), depth)

            // The item is what differs from the edges.
            val unlike = FloatArray(cells.count()) {
                if (atEdge(it)) 0f else 1 - bestMean(whole.values, it, depth, background, 5)
            }
            val cut = (unlike.maxOrNull() ?: 0f) / 2
            val item = cells.filter { unlike[it] > cut }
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
            return Fingerprint(depth, patches.reduce(FloatArray::plus), background)
        }

        private const val MOST_SPOTS = 3
        /**
         * Of 29 items in view, finds 18, and stays quiet about 6 in 10 that aren't. At 0.29 it finds 21,
         * but is quiet about only 3 in 10.
         */
        private const val FLOOR = 0.35f

        /** Where [scene] looks most like the item in any of [photos], best first. */
        fun find(photos: List<Fingerprint>, scene: Looks): List<Spot> {
            if (photos.isEmpty()) return emptyList()
            val columns = scene.columns
            val rows = scene.rows
            val raw = FloatArray(columns * rows) { i ->
                photos.maxOf {
                    bestMean(scene.values, i, it.depth, it.item, 3) -
                        0.5f * bestMean(scene.values, i, it.depth, it.background, 5)
                }
            }
            val heat = FloatArray(raw.size) { i ->
                var sum = 0f
                var n = 0
                for (y in max(0, i / columns - 1)..min(rows - 1, i / columns + 1)) {
                    for (x in max(0, i % columns - 1)..min(columns - 1, i % columns + 1)) {
                        sum += raw[y * columns + x]
                        n++
                    }
                }
                sum / n
            }
            val apart = max(2, (max(columns, rows) * 0.08f).roundToInt())
            val spots = ArrayList<Spot>()
            while (spots.size < MOST_SPOTS) {
                val best = heat.indices.maxBy { heat[it] }
                if (heat[best] < FLOOR) break
                val x = best % columns
                val y = best / columns
                spots.add(Spot((x + 0.5f) / columns, (y + 0.5f) / rows, heat[best]))
                for (i in heat.indices) {
                    if (abs(i % columns - x) <= apart && abs(i / columns - y) <= apart) heat[i] = -1f
                }
            }
            return spots
        }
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
        var best = Float.MAX_VALUE
        val fromX = x
        val fromY = y
        for (dy in fromY - REACH..fromY + REACH) {
            for (dx in fromX - REACH..fromX + REACH) {
                if (abs(dx) > WIDTH / 2 || abs(dy) > HEIGHT / 2) continue
                val d = difference(now, dx, dy)
                if (d < best) {
                    best = d
                    x = dx
                    y = dy
                }
            }
        }
        return best < TOO_DIFFERENT
    }

    /** The mean difference in brightness where the two overlap, ignoring any overall change. */
    private fun difference(now: ByteArray, dx: Int, dy: Int): Float {
        val rows = max(0, dy) until min(HEIGHT, HEIGHT + dy) step 2
        val columns = max(0, dx) until min(WIDTH, WIDTH + dx) step 2
        var sum = 0
        var n = 0
        for (row in rows) for (column in columns) {
            sum += (now[row * WIDTH + column].toInt() and 255) -
                (first[(row - dy) * WIDTH + column - dx].toInt() and 255)
            n++
        }
        val brighter = sum / n
        sum = 0
        for (row in rows) for (column in columns) {
            sum += abs(
                (now[row * WIDTH + column].toInt() and 255) -
                    (first[(row - dy) * WIDTH + column - dx].toInt() and 255) - brighter
            )
        }
        return sum.toFloat() / n
    }

    companion object {
        const val WIDTH = 96
        const val HEIGHT = 72
        private const val REACH = 4
        private const val TOO_DIFFERENT = 28f
    }
}
