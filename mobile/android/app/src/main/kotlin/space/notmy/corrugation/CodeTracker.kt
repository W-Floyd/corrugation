package space.notmy.corrugation

import android.annotation.SuppressLint
import android.graphics.ImageFormat
import android.graphics.Rect
import android.media.Image
import androidx.camera.core.ExperimentalGetImage
import androidx.camera.core.ImageInfo
import androidx.camera.core.ImageProxy
import androidx.camera.core.impl.TagBundle
import androidx.camera.core.impl.utils.ExifData
import java.nio.ByteBuffer
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import zxingcpp.BarcodeReader

/** A QR code; [corners] are x, y pairs clockwise from its own top left. */
class Code(val text: String, val corners: FloatArray) {
    val x get() = (corners[0] + corners[2] + corners[4] + corners[6]) / 4
    val y get() = (corners[1] + corners[3] + corners[5] + corners[7]) / 4
    val size get() = hypot(corners[4] - corners[0], corners[5] - corners[1])

    fun moved(dx: Float, dy: Float) =
        Code(text, FloatArray(8) { corners[it] + if (it % 2 == 0) dx else dy })

    /** From the sensor's orientation to upright, in an image of [width] x [height]. */
    fun upright(rotation: Int, width: Int, height: Int) = Code(text, FloatArray(8) {
        val at = upright(corners[it / 2 * 2], corners[it / 2 * 2 + 1], rotation, width, height)
        if (it % 2 == 0) at.first else at.second
    })
}

/** A point in an image of [width] x [height], once that is turned [rotation] degrees clockwise. */
fun upright(x: Float, y: Float, rotation: Int, width: Int, height: Int) = when (rotation) {
    90 -> height - 1 - y to x
    180 -> width - 1 - x to height - 1 - y
    270 -> y to width - 1 - x
    else -> x to y
}

/**
 * A copy of a camera frame that outlives it: its brightness, or all three [parts] for colour. Buffers
 * are reused between copies.
 */
class FrameCopy(private val parts: Int = 1) {
    class Plane(private val buffer: ByteBuffer, private val row: Int, private val pixel: Int) :
        ImageProxy.PlaneProxy {
        override fun getBuffer() = buffer
        override fun getRowStride() = row
        override fun getPixelStride() = pixel
    }

    var width = 0
        private set
    var height = 0
        private set
    var planes = emptyArray<Plane>()
        private set

    fun set(image: ImageProxy) {
        width = image.width
        height = image.height
        planes = Array(parts) {
            val from = image.planes[it]
            val source = from.buffer.duplicate().apply { rewind() }
            val old = planes.getOrNull(it)?.buffer
            val to = if (old != null && old.capacity() >= source.remaining()) old
            else ByteBuffer.allocateDirect(source.remaining())
            to.clear()
            to.put(source)
            to.rewind()
            Plane(to, from.rowStride, from.pixelStride)
        }
    }
}

/** Presents part of a frame to the decoder, unrotated. */
private class View(
    private val luma: Array<out ImageProxy.PlaneProxy>,
    private val width: Int,
    private val height: Int,
    private val crop: Rect,
) : ImageProxy {
    override fun getFormat() = ImageFormat.YUV_420_888
    override fun getWidth() = width
    override fun getHeight() = height
    override fun getCropRect() = crop
    override fun setCropRect(rect: Rect?) = crop.set(rect ?: Rect(0, 0, width, height))
    override fun getPlanes(): Array<ImageProxy.PlaneProxy> = Array(luma.size) { luma[it] }
    override fun getImageInfo(): ImageInfo = Unrotated

    @ExperimentalGetImage
    override fun getImage(): Image? = null
    override fun close() = Unit
}

@SuppressLint("RestrictedApi")
private object Unrotated : ImageInfo {
    override fun getTagBundle(): TagBundle = TagBundle.emptyBundle()
    override fun getTimestamp() = 0L
    override fun getRotationDegrees() = 0
    override fun populateExifData(exifBuilder: ExifData.Builder) = Unit
}

/** Finds every code in a frame. Slow. */
class CodeScanner {
    private val reader = reader(downscale = true)

    fun scan(frame: FrameCopy): List<Code> = reader.codes(
        View(frame.planes, frame.width, frame.height, Rect(0, 0, frame.width, frame.height))
    )
}

/**
 * Follows known codes from frame to frame by looking only where each should be, which is quick enough
 * for every frame. Coordinates are the sensor's, not upright.
 */
class CodeTracker {
    private class Track(var code: Code, var missed: Int = 0)

    private val reader = reader(downscale = false)
    private var tracks = listOf<Track>()

    /** How far the view has moved in all, so late scan results can catch up. */
    var driftX = 0f
        private set
    var driftY = 0f
        private set
    private var speedX = 0f
    private var speedY = 0f

    /** Adds codes from a scan of the frame in which the drift was [atX], [atY]. */
    fun add(found: List<Code>, atX: Float, atY: Float) {
        for (code in found) {
            val now = code.moved(driftX - atX, driftY - atY)
            if (tracks.none { it.code.isNear(now) }) tracks = tracks + Track(now)
        }
    }

    /** The codes visible in [image]. */
    fun follow(image: ImageProxy): List<Code> {
        val seen = ArrayList<Code>()
        val moves = ArrayList<Pair<Float, Float>>()
        val lost = ArrayList<Track>()
        val next = ArrayList<Track>()
        for (track in tracks) {
            val expected = track.code.moved(speedX, speedY)
            // A neighbour's window may already have covered this one.
            val code = seen.find { it.isNear(expected) }
                ?: reader.codes(View(image.planes, image.width, image.height, window(expected, image)))
                    .onEach { c -> if (seen.none { it.isNear(c) }) seen.add(c) }
                    .find { it.isNear(expected) }
            if (code == null) {
                lost.add(track)
            } else {
                moves.add(code.x - track.code.x to code.y - track.code.y)
                next.add(Track(code))
            }
        }
        if (moves.isNotEmpty()) {
            speedX = moves.map { it.first }.sorted()[moves.size / 2]
            speedY = moves.map { it.second }.sorted()[moves.size / 2]
        } else {
            speedX = 0f
            speedY = 0f
        }
        driftX += speedX
        driftY += speedY
        // The rest most likely moved the same way.
        for (track in lost) {
            if (track.missed < MAX_MISSED) {
                next.add(Track(track.code.moved(speedX, speedY), track.missed + 1))
            }
        }
        tracks = next.filterIndexed { i, t -> next.take(i).none { it.code.isNear(t.code) } }
        return seen
    }

    private fun window(code: Code, image: ImageProxy): Rect {
        val xs = code.corners.filterIndexed { i, _ -> i % 2 == 0 }
        val ys = code.corners.filterIndexed { i, _ -> i % 2 == 1 }
        val margin = code.size * 0.7f
        val left = max(0, (xs.min() - margin).toInt())
        val top = max(0, (ys.min() - margin).toInt())
        // Never empty, even for a code that has left the frame.
        return Rect(
            min(left, image.width - 16), min(top, image.height - 16),
            (xs.max() + margin).toInt().coerceIn(min(left, image.width - 16) + 16, image.width),
            (ys.max() + margin).toInt().coerceIn(min(top, image.height - 16) + 16, image.height),
        )
    }

    private companion object {
        const val MAX_MISSED = 15
    }
}

/** The same code in about the same place: one label may appear on several faces of a box. */
private fun Code.isNear(other: Code) =
    text == other.text && hypot(x - other.x, y - other.y) < max(size, other.size)

private fun reader(downscale: Boolean) = BarcodeReader(
    BarcodeReader.Options(
        formats = setOf(BarcodeReader.Format.QR_CODE),
        tryHarder = true,
        tryRotate = true,
        tryDownscale = downscale,
        textMode = BarcodeReader.TextMode.PLAIN,
    )
)

/** Codes in [view], in whole-frame coordinates. */
private fun BarcodeReader.codes(view: ImageProxy): List<Code> {
    val crop = view.cropRect
    return read(view).mapNotNull { result ->
        val text = result.text ?: return@mapNotNull null
        val p = result.position
        val points = listOf(p.topLeft, p.topRight, p.bottomRight, p.bottomLeft)
        Code(text, FloatArray(8) {
            val point = points[it / 2]
            if (it % 2 == 0) (point.x + crop.left).toFloat() else (point.y + crop.top).toFloat()
        })
    }
}
