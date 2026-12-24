package space.notmy.corrugation

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import android.graphics.BitmapFactory
import android.os.SystemClock
import android.util.Log
import androidx.camera.core.ImageProxy
import java.nio.FloatBuffer
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/** DINOv2, on the processor. */
private class DinoEmbedder(context: Context) : Embedder, AutoCloseable {
    private val environment = OrtEnvironment.getEnvironment()
    private val session = OrtSession.SessionOptions().use {
        // The rest are for the camera and the screen.
        it.setIntraOpNumThreads(4)
        environment.createSession(context.assets.open("lookalike.onnx").use { f -> f.readBytes() }, it)
    }

    override fun embed(picture: Pixels): Looks {
        val size = picture.rgb.size
        val input = FloatArray(3 * size)
        for (i in 0 until size) {
            val c = picture.rgb[i]
            input[i] = ((c shr 16 and 255) / 255f - 0.485f) / 0.229f
            input[size + i] = ((c shr 8 and 255) / 255f - 0.456f) / 0.224f
            input[2 * size + i] = ((c and 255) / 255f - 0.406f) / 0.225f
        }
        val shape = longArrayOf(1, 3, picture.height.toLong(), picture.width.toLong())
        val columns = picture.width / Embedder.PATCH
        val rows = picture.height / Embedder.PATCH
        OnnxTensor.createTensor(environment, FloatBuffer.wrap(input), shape).use { tensor ->
            session.run(mapOf("pixel_values" to tensor)).use { result ->
                val out = result[0] as OnnxTensor
                val depth = out.info.shape[2].toInt()
                val values = FloatArray(columns * rows * depth)
                // Ahead of the patches come tokens about the whole picture.
                out.floatBuffer.apply { position(remaining() - values.size) }.get(values)
                for (start in values.indices step depth) {
                    var square = 0f
                    for (i in start until start + depth) square += values[i] * values[i]
                    val length = max(sqrt(square), 1e-6f)
                    for (i in start until start + depth) values[i] /= length
                }
                return Looks(columns, rows, depth, values)
            }
        }
    }

    override fun close() = session.close()
}

/**
 * Points out what in the camera's view looks like the item sought.
 *
 * [focus] is asked to focus on a point of the view, in fractions of it, and to say when it is done.
 */
class LookAlikeCamera(
    private val context: Context,
    private val focus: (Float, Float, () -> Unit) -> Unit,
    private val onError: (String) -> Unit,
) {
    /** Loads, describes the item, and looks: all slow. */
    private val looking = Executors.newSingleThreadExecutor()
    private val busy = AtomicBoolean(false)
    private var embedder: DinoEmbedder? = null
    private var item = emptyList<Fingerprint>()
    private val copy = FrameCopy(parts = 3)

    /** Counts what was sought, so that late preparations are dropped. */
    @Volatile private var sought = 0

    /** Counts what was sought and zooms, so that late answers to old questions are dropped. */
    @Volatile private var question = 0
    @Volatile private var seeking = false
    @Volatile private var restedAt = 0L

    private class Answer(val question: Int, val sighting: Sighting)

    /** The look under way, and what is showing. Used from the camera's thread only, but for [answer]. */
    private var pending: Drift? = null
    @Volatile private var answer: Answer? = null
    private var shown: Sightings? = null
    private var shownFor: Any? = null

    /** The near miss last focused on, so that it is done only once. */
    private var focused: Sighting? = null
    @Volatile private var focusing = false
    private var focusingSince = 0L
    @Volatile private var pointedAt: Pair<Float, Float>? = null

    /** Looks for what is in [photos], encoded; none to stop. */
    fun seek(photos: List<ByteArray>) {
        val asked = ++sought
        question++
        seeking = false
        if (photos.isEmpty()) return
        looking.execute {
            if (asked != sought) return@execute
            try {
                val start = SystemClock.elapsedRealtime()
                val embedder = embedder ?: DinoEmbedder(context).also { embedder = it }
                item = photos.mapNotNull(::decode).map { Fingerprint.of(it, embedder) }
                Log.i("LookAlike", "${item.size} photos ready in ${SystemClock.elapsedRealtime() - start} ms")
                if (asked == sought) seeking = item.isNotEmpty()
            } catch (e: Throwable) {
                // Also what a phone without the model's library throws.
                Log.e("LookAlike", "could not prepare", e)
                onError(e.message ?: e.toString())
            }
        }
    }

    /** Everything looks different now, so start over. */
    fun restart() {
        question++
    }

    /** Looks closer at a point of the view next, in fractions of it. */
    fun lookAt(x: Float, y: Float) {
        pointedAt = x to y
    }

    private fun decode(photo: ByteArray): Pixels? {
        val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(photo, 0, photo.size, size)
        val options = BitmapFactory.Options().apply {
            inSampleSize = max(1, max(size.outWidth, size.outHeight) / 1000)
        }
        val bitmap = BitmapFactory.decodeByteArray(photo, 0, photo.size, options) ?: return null
        val rgb = IntArray(bitmap.width * bitmap.height)
        bitmap.getPixels(rgb, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
        return Pixels(bitmap.width, bitmap.height, rgb).also { bitmap.recycle() }
    }

    /**
     * Where the item may be, as x, y, and score, in the upright frame. The view shows the middle of the
     * frame in the shape of [viewWidth] x [viewHeight]; only that part is looked at.
     */
    fun follow(image: ImageProxy, viewWidth: Int, viewHeight: Int): List<FloatArray> {
        if (!seeking || viewWidth == 0 || viewHeight == 0) {
            shown = null
            shownFor = null
            return emptyList()
        }
        val small = softened(small(image))
        val asked = Triple(question, image.width, image.height)
        if (asked != shownFor) {
            shown = Sightings(image.width, image.height)
            shownFor = asked
        }
        val sightings = shown!!
        pending?.follow(small)
        sightings.follow(small)
        answer?.let {
            // Its drift was followed just now.
            if (it.question == question) sightings.add(it.sighting)
            answer = null
            pending = null
        }

        val rotation = image.imageInfo.rotationDegrees
        val sideways = rotation % 180 != 0
        val scale = max(
            viewWidth.toFloat() / if (sideways) image.height else image.width,
            viewHeight.toFloat() / if (sideways) image.width else image.height,
        )
        val seenWidth = (if (sideways) viewHeight else viewWidth) / scale
        val seenHeight = (if (sideways) viewWidth else viewHeight) / scale
        val left = (image.width - seenWidth) / 2
        val top = (image.height - seenHeight) / 2
        val seen = Area(left, top, left + seenWidth, top + seenHeight)
        pointedAt?.let { (x, y) ->
            pointedAt = null
            val uprightWidth = if (sideways) image.height else image.width
            val uprightHeight = if (sideways) image.width else image.height
            // The view shows the middle of the frame.
            val at = upright(
                uprightWidth / 2f + (x - 0.5f) * viewWidth / scale, uprightHeight / 2f + (y - 0.5f) * viewHeight / scale,
                (360 - rotation) % 360, uprightWidth, uprightHeight,
            )
            sightings.pointedAt = Spot(at.first, at.second, 0f)
        }
        val now = SystemClock.elapsedRealtime()
        // What is blurred is easily missed, and the camera prefers what is behind something small.
        val miss = sightings.nearMiss(seen)
        if (miss != null && sightings.latest !== focused && !busy.get()) {
            focused = sightings.latest
            focusing = true
            focusingSince = now
            val at = upright(miss.x, miss.y, rotation, image.width, image.height)
            val x = at.first - (if (sideways) image.height else image.width) / 2f
            val y = at.second - (if (sideways) image.width else image.height) / 2f
            focus(0.5f + x * scale / viewWidth, 0.5f + y * scale / viewHeight) { focusing = false }
        }
        val waiting = focusing && now - focusingSince < FOCUS_MS
        if (!waiting && now - restedAt > REST_MS && busy.compareAndSet(false, true)) {
            look(image, small, sightings.next(seen), seen)
        }
        return sightings.spots(seen).map {
            val at = upright(it.x, it.y, rotation, image.width, image.height)
            floatArrayOf(at.first, at.second, it.score)
        }
    }

    /** Has a [look] at what is [seen]. */
    private fun look(image: ImageProxy, small: ByteArray, look: Look, seen: Area) {
        val asked = question
        val rotation = image.imageInfo.rotationDegrees
        val sideways = rotation % 180 != 0
        val width = if (sideways) image.height else image.width
        val height = if (sideways) image.width else image.height
        val part = seen.part(look.part).let {
            val a = upright(it.left, it.top, rotation, image.width, image.height)
            val b = upright(it.right, it.bottom, rotation, image.width, image.height)
            Area(min(a.first, b.first), min(a.second, b.second), max(a.first, b.first), max(a.second, b.second))
        }
        val left = part.left.toInt().coerceIn(0, width - 1)
        val top = part.top.toInt().coerceIn(0, height - 1)
        val partWidth = part.width.toInt().coerceIn(1, width - left)
        val partHeight = part.height.toInt().coerceIn(1, height - top)
        val (w, h) = patchedSize(partWidth, partHeight, PATCHES)
        // Reading its colours holds up the camera several times longer than copying it.
        copy.set(image)
        val drift = Drift(small).also { pending = it }
        val sensorWidth = image.width
        val sensorHeight = image.height
        looking.execute {
            try {
                val start = SystemClock.elapsedRealtime()
                val colour = Colour(copy.planes)
                val picture = sampled(w, h, partWidth, partHeight, most = 2) { x, y ->
                    val ux = x + left
                    val uy = y + top
                    when (rotation) {
                        90 -> colour.at(uy, sensorHeight - 1 - ux)
                        180 -> colour.at(sensorWidth - 1 - ux, sensorHeight - 1 - uy)
                        270 -> colour.at(sensorWidth - 1 - uy, ux)
                        else -> colour.at(ux, uy)
                    }
                }
                val found = Fingerprint.find(item, embedder!!.embed(picture), look.kind.floor)
                Log.i("LookAlike", "${look.kind} in ${SystemClock.elapsedRealtime() - start} ms, best ${found.guesses.firstOrNull()?.score}")
                // Back to the sensor's orientation, which the drift is in.
                fun List<Spot>.toSensor() = map {
                    val at = upright(
                        left + it.x * partWidth, top + it.y * partHeight, (360 - rotation) % 360, width, height,
                    )
                    Spot(at.first.coerceIn(0f, sensorWidth - 1f), at.second.coerceIn(0f, sensorHeight - 1f), it.score)
                }
                answer = Answer(asked, Sighting(
                    drift, seen.part(look.part.sure()), look.kind, found.spots.toSensor(),
                    found.guesses.toSensor(),
                    if (look.kind == Look.Kind.WHOLE) item.flatMap { it.tint.find(picture) }.toSensor() else emptyList(),
                ))
            } catch (e: Exception) {
                Log.e("LookAlike", "could not look", e)
                seeking = false
                onError(e.message ?: e.toString())
            } finally {
                restedAt = SystemClock.elapsedRealtime()
                busy.set(false)
            }
        }
    }

    private fun small(image: ImageProxy): ByteArray {
        val plane = image.planes[0]
        val buffer = plane.buffer
        return ByteArray(Drift.WIDTH * Drift.HEIGHT) {
            val x = (it % Drift.WIDTH * 2 + 1) * image.width / (2 * Drift.WIDTH)
            val y = (it / Drift.WIDTH * 2 + 1) * image.height / (2 * Drift.HEIGHT)
            // From all over what it stands for, as lights are smaller.
            var sum = 0
            for (k in 0 until 25) {
                val nearX = (x + (k % 5 - 2) * 8).coerceIn(0, image.width - 1)
                val nearY = (y + (k / 5 - 2) * 8).coerceIn(0, image.height - 1)
                sum += buffer.get(nearY * plane.rowStride + nearX * plane.pixelStride).toInt() and 255
            }
            (sum / 25).toByte()
        }
    }

    fun dispose() {
        sought++
        seeking = false
        looking.execute { embedder?.close() }
        looking.shutdown()
    }

    private companion object {
        /** About as many as were tuned for; time and memory grow with the square. */
        const val PATCHES = 1036
        const val REST_MS = 200L
        /** The longest to wait for it. */
        const val FOCUS_MS = 1200L
    }
}

private class Colour(planes: Array<FrameCopy.Plane>) {
    private val y = planes[0]
    private val u = planes[1]
    private val v = planes[2]
    private val yBuffer = y.buffer
    private val uBuffer = u.buffer
    private val vBuffer = v.buffer

    fun at(px: Int, py: Int): Int {
        val l = yBuffer.get(py * y.rowStride + px * y.pixelStride).toInt() and 255
        val cu = (uBuffer.get(py / 2 * u.rowStride + px / 2 * u.pixelStride).toInt() and 255) - 128
        val cv = (vBuffer.get(py / 2 * v.rowStride + px / 2 * v.pixelStride).toInt() and 255) - 128
        val r = (l + 1.402f * cv).toInt().coerceIn(0, 255)
        val g = (l - 0.344f * cu - 0.714f * cv).toInt().coerceIn(0, 255)
        val b = (l + 1.772f * cu).toInt().coerceIn(0, 255)
        return (r shl 16) or (g shl 8) or b
    }
}
