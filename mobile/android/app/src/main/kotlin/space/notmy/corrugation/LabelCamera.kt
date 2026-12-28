package space.notmy.corrugation

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Matrix
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.os.SystemClock
import android.util.Log
import android.util.Size
import android.view.OrientationEventListener
import android.view.Surface
import android.view.View
import androidx.annotation.OptIn
import androidx.camera.camera2.interop.Camera2Interop
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.AspectRatio
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.roundToInt

class LabelCameraFactory(
    private val activity: FlutterActivity,
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        LabelCamera(
            activity,
            MethodChannel(messenger, "corrugation/label_camera/$viewId"),
            takesPhotos = (args as? Map<*, *>)?.get("photos") == true,
        )
}

/**
 * Camera preview that reports every QR code in view.
 *
 * ZXing-C++ rather than ML Kit, which returns only a few codes from a wall of small ones.
 */
class LabelCamera(
    private val activity: FlutterActivity,
    private val channel: MethodChannel,
    /** At the cost of reading labels from less far away. */
    takesPhotos: Boolean,
) : PlatformView, MethodChannel.MethodCallHandler {
    private val view = PreviewView(activity).apply {
        // A TextureView, which Flutter can draw over.
        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        scaleType = PreviewView.ScaleType.FILL_CENTER
    }
    /** Follows known codes in every frame; the slower search for new ones works from a copy. */
    private val following = Executors.newSingleThreadExecutor()
    private val tracker = CodeTracker()

    private val scanning = Executors.newSingleThreadExecutor()
    private val scanner = CodeScanner()
    private val scanBusy = AtomicBoolean(false)
    private val scanCopy = FrameCopy()
    @Volatile private var scannedAt = 0L
    @Volatile private var scanMs = 0L

    private val lookAlike = LookAlikeCamera(activity, ::refocus) { problem ->
        view.post { if (!disposed) channel.invokeMethod("lookError", problem) }
    }
    private var tappedAt = 0L

    /** Waits for the next whole frame. */
    private val wantsAll = AtomicReference<MethodChannel.Result?>()

    private val photos = if (!takesPhotos) null else ImageCapture.Builder()
        .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
        .setJpegQuality(90)
        .setResolutionSelector(
            ResolutionSelector.Builder().setAspectRatioStrategy(SHAPE).build()
        )
        .build()

    /** Has photos upright by how the phone is held, as the screen may be kept from turning. */
    private val held = object : OrientationEventListener(activity) {
        override fun onOrientationChanged(degrees: Int) {
            if (degrees == ORIENTATION_UNKNOWN) return
            photos?.targetRotation = when (degrees) {
                in 45 until 135 -> Surface.ROTATION_270
                in 135 until 225 -> Surface.ROTATION_180
                in 225 until 315 -> Surface.ROTATION_90
                else -> Surface.ROTATION_0
            }
        }
    }

    /** Which lens is in use, and how it is set. */
    @Volatile private var optics = ""
    private var statsAt = 0L
    private var statsFrames = 0
    private var statsMs = 0L

    private var provider: ProcessCameraProvider? = null
    private var useCases: Array<androidx.camera.core.UseCase> = emptyArray()
    private var camera: Camera? = null
    private var disposed = false

    init {
        channel.setMethodCallHandler(this)
        if (photos != null) held.enable()
        val future = ProcessCameraProvider.getInstance(activity)
        future.addListener({
            if (disposed) return@addListener
            try {
                bind(future.get())
            } catch (e: Exception) {
                Log.e("LabelCamera", "could not start", e)
                channel.invokeMethod("error", e.message ?: e.toString())
            }
        }, ContextCompat.getMainExecutor(activity))
    }

    private fun bind(provider: ProcessCameraProvider) {
        this.provider = provider
        val preview = Preview.Builder()
            .setResolutionSelector(
                ResolutionSelector.Builder().setAspectRatioStrategy(SHAPE).build()
            )
            .build()
            .apply { surfaceProvider = view.surfaceProvider }
        // Range is limited by pixels per QR module: at 5 MP, 1 in labels a few feet away get only
        // about 2, and half as many decode as at 12 MP. Few phones manage that besides photos.
        val frames = ImageAnalysis.Builder()
            .also(::watchOptics)
            .setResolutionSelector(
                ResolutionSelector.Builder()
                    .setAspectRatioStrategy(SHAPE)
                    .setResolutionStrategy(
                        ResolutionStrategy(
                            if (photos == null) Size(4000, 3000) else Size(2000, 1500),
                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER,
                        )
                    )
                    .build()
            )
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .build()
        frames.setAnalyzer(following) { image -> follow(image, frames) }

        useCases = listOfNotNull(preview, frames, photos).toTypedArray()
        camera = provider.bindToLifecycle(
            activity, CameraSelector.DEFAULT_BACK_CAMERA, *useCases
        ).also {
            val zoom = it.cameraInfo.zoomState.value
            channel.invokeMethod(
                "ready",
                mapOf(
                    "torch" to it.cameraInfo.hasFlashUnit(),
                    "minZoom" to (zoom?.minZoomRatio ?: 1f).toDouble(),
                    "maxZoom" to (zoom?.maxZoomRatio ?: 1f).toDouble(),
                ),
            )
        }
    }

    @OptIn(ExperimentalCamera2Interop::class)
    private fun watchOptics(frames: ImageAnalysis.Builder) {
        Camera2Interop.Extender(frames).setSessionCaptureCallback(
            object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(
                    session: CameraCaptureSession, request: CaptureRequest,
                    result: TotalCaptureResult,
                ) {
                    optics = "lens ${result.get(CaptureResult.LOGICAL_MULTI_CAMERA_ACTIVE_PHYSICAL_ID)}" +
                        " ${result.get(CaptureResult.LENS_FOCAL_LENGTH)} mm," +
                        " zoom ${result.get(CaptureResult.CONTROL_ZOOM_RATIO)}," +
                        " focus ${result.get(CaptureResult.LENS_FOCUS_DISTANCE)}/m," +
                        " ISO ${result.get(CaptureResult.SENSOR_SENSITIVITY)}"
                }
            }
        )
    }

    private fun follow(image: ImageProxy, frames: ImageAnalysis) {
        val start = SystemClock.elapsedRealtime()
        val message = image.use {
            // Keeps frames upright as the phone turns; takes effect on the next one.
            view.display?.let { d -> frames.targetRotation = d.rotation }
            val rotation = image.imageInfo.rotationDegrees
            val sideways = rotation % 180 != 0
            val codes = tracker.follow(image)
                .map { it.upright(rotation, image.width, image.height) }
            maybeScan(image)
            val spots = lookAlike.follow(image, view.width, view.height)
            wantsAll.getAndSet(null)?.let { answer(it, image, rotation) }
            mapOf(
                "width" to (if (sideways) image.height else image.width).toDouble(),
                "height" to (if (sideways) image.width else image.height).toDouble(),
                "codes" to codes.map { code ->
                    mapOf("text" to code.text, "corners" to code.corners.map { it.toDouble() })
                },
                "spots" to spots.map { spot -> spot.map { it.toDouble() } },
            )
        }
        view.post { if (!disposed) channel.invokeMethod("frame", message) }

        val now = SystemClock.elapsedRealtime()
        statsFrames++
        statsMs += now - start
        if (now - statsAt > 3000) {
            Log.i(
                "LabelCamera", "${statsFrames * 1000 / (now - statsAt)} fps, " +
                    "${statsMs / statsFrames} ms a frame, scan $scanMs ms, " +
                    "${(message["codes"] as List<*>).size} codes, $optics"
            )
            statsAt = now
            statsFrames = 0
            statsMs = 0
        }
    }

    /** Looks for codes that have come into view, unless still busy with an earlier frame. */
    private fun maybeScan(image: ImageProxy) {
        val start = SystemClock.elapsedRealtime()
        if (start - scannedAt < SCAN_REST_MS || !scanBusy.compareAndSet(false, true)) return
        scanCopy.set(image)
        val atX = tracker.driftX
        val atY = tracker.driftY
        scanning.execute {
            try {
                val found = scanner.scan(scanCopy)
                following.execute { tracker.add(found, atX, atY) }
            } catch (e: Exception) {
                Log.e("LabelCamera", "scan failed", e)
            } finally {
                scannedAt = SystemClock.elapsedRealtime()
                scanMs = scannedAt - start
                scanBusy.set(false)
            }
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val control = camera?.cameraControl
        when (call.method) {
            "zoom" -> {
                lookAlike.restart()
                control?.setZoomRatio((call.arguments as Double).toFloat())
            }
            "focus" -> (call.arguments as List<*>).let { (x, y) ->
                tappedAt = SystemClock.elapsedRealtime()
                // Brightness too, as cameras do.
                val what = FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE
                val atX = (x as Double).toFloat()
                val atY = (y as Double).toFloat()
                focus(atX, atY, what, TAP_FOCUS_S) { lookAlike.lookAt(atX, atY) }
            }
            "seek" -> lookAlike.seek((call.arguments as List<*>).filterIsInstance<ByteArray>())
            "snap" -> {
                val (left, top, width, height) = (call.arguments as List<*>).map { it as Double }
                val png = snap(left, top, width, height)
                return if (png == null) result.error("snap", "The camera isn’t ready", null) else result.success(png)
            }
            "snapAll" -> {
                wantsAll.getAndSet(result)?.error("snap", "Asked again", null)
                return
            }
            "take" -> return take(result)
            "torch" -> control?.enableTorch(call.arguments as Boolean)
            else -> return result.notImplemented()
        }
        result.success(null)
    }

    /** Takes a photo, as a JPEG. */
    private fun take(result: MethodChannel.Result) {
        if (photos == null || camera == null) {
            return result.error("take", "The camera isn’t ready", null)
        }
        // In a file, as only there does CameraX write which way up it is.
        val file = File.createTempFile("photo", ".jpg", activity.cacheDir)
        photos.takePicture(
            ImageCapture.OutputFileOptions.Builder(file).build(), scanning,
            object : ImageCapture.OnImageSavedCallback {
                override fun onImageSaved(output: ImageCapture.OutputFileResults) {
                    val jpeg = try {
                        file.readBytes()
                    } catch (e: Exception) {
                        return fail(e)
                    } finally {
                        file.delete()
                    }
                    view.post { result.success(jpeg) }
                }

                override fun onError(e: ImageCaptureException) {
                    file.delete()
                    fail(e)
                }

                private fun fail(e: Exception) {
                    Log.e("LabelCamera", "photo failed", e)
                    view.post { result.error("take", e.message ?: e.toString(), null) }
                }
            },
        )
    }

    /** For a look-alike, unless the user has chosen what to focus on. */
    private fun refocus(x: Float, y: Float, then: () -> Unit) {
        view.post {
            if (disposed || SystemClock.elapsedRealtime() - tappedAt < TAP_FOCUS_S * 1000) then()
            else focus(x, y, FocusMeteringAction.FLAG_AF, REFOCUS_S, then)
        }
    }

    /** On a point of the view, in fractions of it. */
    private fun focus(x: Float, y: Float, what: Int, seconds: Long, then: () -> Unit) {
        val control = camera?.cameraControl ?: return then()
        val point = view.meteringPointFactory.createPoint(x * view.width, y * view.height, FOCUS_SIZE)
        val action = FocusMeteringAction.Builder(point, what)
            .setAutoCancelDuration(seconds, TimeUnit.SECONDS).build()
        // Sharp or not: it is done even if it failed, or a newer one replaced it.
        control.startFocusAndMetering(action).addListener(then, ContextCompat.getMainExecutor(activity))
    }

    /** Part of what shows, given in fractions of the view, as a PNG. Null before there is a picture. */
    private fun snap(left: Double, top: Double, width: Double, height: Double): ByteArray? {
        val all = view.bitmap ?: return null
        val x = (left * all.width).toInt().coerceIn(0, all.width - 1)
        val y = (top * all.height).toInt().coerceIn(0, all.height - 1)
        val part = Bitmap.createBitmap(
            all, x, y,
            (width * all.width).toInt().coerceIn(1, all.width - x),
            (height * all.height).toInt().coerceIn(1, all.height - y),
        )
        return png(shrink(part))
    }

    private fun answer(result: MethodChannel.Result, image: ImageProxy, rotation: Int) {
        val squares = try {
            squares(image, rotation)
        } catch (e: Exception) {
            Log.e("LabelCamera", "snap failed", e)
            view.post { result.error("snap", e.message ?: e.toString(), null) }
            return
        }
        view.post { result.success(squares) }
    }

    /** Overlapping squares that cover the frame, upright, as PNGs. */
    private fun squares(image: ImageProxy, rotation: Int): List<ByteArray> {
        val small = shrink(image.toBitmap())
        val all = Bitmap.createBitmap(
            small, 0, 0, small.width, small.height, Matrix().apply { postRotate(rotation.toFloat()) }, true,
        )
        val side = minOf(all.width, all.height)
        val spare = maxOf(all.width, all.height) - side
        val count = (spare + side - 1) / side + 1
        return List(count) { i ->
            val at = if (count == 1) 0 else spare * i / (count - 1)
            val wide = all.width > all.height
            png(Bitmap.createBitmap(all, if (wide) at else 0, if (wide) 0 else at, side, side))
        }
    }

    /** To no more than any image model looks at, as the rest only takes longer to send. */
    private fun shrink(picture: Bitmap): Bitmap {
        var small = picture
        while (true) {
            val short = minOf(small.width, small.height)
            if (short <= SNAP_SIDE) return small
            // Halved at most, as scaling skips pixels beyond that.
            val scale = maxOf(0.5, SNAP_SIDE / short)
            small = Bitmap.createScaledBitmap(
                small, (small.width * scale).roundToInt(), (small.height * scale).roundToInt(), true,
            )
        }
    }

    private fun png(picture: Bitmap): ByteArray =
        ByteArrayOutputStream().also { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()

    override fun getView(): View = view

    override fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        held.disable()
        provider?.unbind(*useCases)
        // On its own thread, so nothing is mid-frame when scanning stops.
        following.execute {
            scanning.shutdown()
            lookAlike.dispose()
            following.shutdown()
        }
    }

    private companion object {
        /** Shared by all, or marks drawn from one won't line up on the other. */
        val SHAPE = AspectRatioStrategy(
            AspectRatio.RATIO_4_3, AspectRatioStrategy.FALLBACK_RULE_AUTO
        )
        const val SCAN_REST_MS = 150L
        const val SNAP_SIDE = 512.0
        /** Long enough for a full round of looks. */
        const val TAP_FOCUS_S = 10L
        /** For a look or two. */
        const val REFOCUS_S = 3L
        /** Of the frame. The usual 0.15 takes in what is behind something small. */
        const val FOCUS_SIZE = 0.08f
    }
}
