package com.local.macmirror

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.os.Handler
import android.os.Looper
import android.util.AttributeSet
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import org.json.JSONObject
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

class MirrorSurfaceView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null
) : SurfaceView(context, attrs), SurfaceHolder.Callback {

    enum class TouchMode { DIRECT, TRACKPAD }

    interface ControlListener {
        fun onControlEvent(json: JSONObject)
        fun onStageTouched()
    }

    var controlListener: ControlListener? = null

    @Volatile
    var touchMode: TouchMode = TouchMode.DIRECT

    @Volatile
    var zoomScale: Float = 1.0f
        private set

    @Volatile
    private var panX: Float = 0f

    @Volatile
    private var panY: Float = 0f

    @Volatile
    private var macWidth: Int = 1728

    @Volatile
    private var macHeight: Int = 1117

    private val surfaceReady = AtomicBoolean(false)
    private val running = AtomicBoolean(false)
    private val latestFrameBytes = AtomicReference<ByteArray?>(null)
    private val frameSignal = Object()

    private var renderThread: Thread? = null
    private var currentBitmap: Bitmap? = null
    private var reusableBitmap: Bitmap? = null

    private val displayRect = RectF()
    private val srcRect = Rect()
    private val bgPaint = Paint().apply { color = Color.rgb(7, 9, 13) }
    private val framePaint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.DITHER_FLAG)
    private val rippleStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 4f
    }
    private val rippleFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }

    private data class Ripple(val x: Float, val y: Float, val isRight: Boolean, val startTimeMs: Long)
    private val ripples = CopyOnWriteArrayList<Ripple>()

    private val mainHandler = Handler(Looper.getMainLooper())
    private val density = context.resources.displayMetrics.density
    private val touchSlopPx = 9f * density

    // Gesture state
    private var gestureMode = 0 // 0=none, 1=one, 2=two
    private var startX = 0f
    private var startY = 0f
    private var lastX = 0f
    private var lastY = 0f
    private var moved = false
    private var dragging = false
    private var longPressFired = false
    private var twoFingerMoved = false
    private var lastMidX = 0f
    private var lastMidY = 0f
    private var scrollAccX = 0f
    private var scrollAccY = 0f
    private var lastTapTimeMs = 0L
    private var lastTapX = 0f
    private var lastTapY = 0f
    private var longPressRunnable: Runnable? = null

    init {
        holder.addCallback(this)
        isFocusable = true
        isFocusableInTouchMode = true
    }

    fun setMacDimensions(width: Int, height: Int) {
        if (width > 0 && height > 0) {
            macWidth = width
            macHeight = height
            requestRedraw()
        }
    }

    fun cycleZoom(): Float {
        zoomScale = when {
            zoomScale < 1.3f -> 1.65f
            zoomScale < 2.0f -> 2.2f
            else -> 1.0f
        }
        if (zoomScale <= 1.01f) {
            panX = 0f
            panY = 0f
        }
        requestRedraw()
        return zoomScale
    }

    fun submitFrame(jpegBytes: ByteArray) {
        latestFrameBytes.set(jpegBytes)
        synchronized(frameSignal) {
            frameSignal.notifyAll()
        }
    }

    fun requestRedraw() {
        synchronized(frameSignal) {
            frameSignal.notifyAll()
        }
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        surfaceReady.set(true)
        startRenderLoop()
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        requestRedraw()
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        surfaceReady.set(false)
        stopRenderLoop()
    }

    private fun startRenderLoop() {
        if (!running.compareAndSet(false, true)) return
        renderThread = Thread({
            while (running.get() && surfaceReady.get()) {
                val frame = latestFrameBytes.getAndSet(null)
                if (frame != null) {
                    decodeFrame(frame)
                }
                drawCurrentFrame()

                val hasActiveRipples = ripples.isNotEmpty()
                synchronized(frameSignal) {
                    if (latestFrameBytes.get() == null && running.get()) {
                        try {
                            if (hasActiveRipples) frameSignal.wait(16) else frameSignal.wait(250)
                        } catch (_: InterruptedException) {
                            running.set(false)
                        }
                    }
                }
            }
        }, "MacMirror-Renderer").apply { start() }
    }

    private fun stopRenderLoop() {
        running.set(false)
        synchronized(frameSignal) {
            frameSignal.notifyAll()
        }
        renderThread = null
    }

    private fun decodeFrame(bytes: ByteArray) {
        try {
            val opts = BitmapFactory.Options().apply {
                inMutable = true
                inPreferredConfig = Bitmap.Config.ARGB_8888
                val reuse = reusableBitmap
                if (reuse != null && !reuse.isRecycled) {
                    inBitmap = reuse
                }
            }
            val decoded = try {
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
            } catch (_: IllegalArgumentException) {
                val fallbackOpts = BitmapFactory.Options().apply {
                    inMutable = true
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, fallbackOpts)
            }
            if (decoded != null) {
                if (decoded.width != macWidth || decoded.height != macHeight) {
                    macWidth = decoded.width
                    macHeight = decoded.height
                }
                reusableBitmap = currentBitmap
                currentBitmap = decoded
            }
        } catch (_: Throwable) {
        }
    }

    private fun updateDisplayRect(viewW: Float, viewH: Float) {
        if (viewW <= 0f || viewH <= 0f) return
        val macAspect = macWidth.toFloat() / max(1, macHeight).toFloat()
        val viewAspect = viewW / viewH

        val baseW: Float
        val baseH: Float
        if (viewAspect > macAspect) {
            baseH = viewH
            baseW = viewH * macAspect
        } else {
            baseW = viewW
            baseH = viewW / macAspect
        }

        val scaledW = baseW * zoomScale
        val scaledH = baseH * zoomScale
        val cx = viewW / 2f + panX
        val cy = viewH / 2f + panY

        displayRect.set(
            cx - scaledW / 2f,
            cy - scaledH / 2f,
            cx + scaledW / 2f,
            cy + scaledH / 2f
        )
    }

    private fun drawCurrentFrame() {
        if (!surfaceReady.get()) return
        val canvas: Canvas = try {
            holder.lockHardwareCanvas() ?: holder.lockCanvas()
        } catch (_: Exception) {
            try { holder.lockCanvas() } catch (_: Exception) { null }
        } ?: return

        try {
            val w = canvas.width.toFloat()
            val h = canvas.height.toFloat()
            updateDisplayRect(w, h)
            canvas.drawRect(0f, 0f, w, h, bgPaint)

            val bmp = currentBitmap
            if (bmp != null && !bmp.isRecycled) {
                srcRect.set(0, 0, bmp.width, bmp.height)
                canvas.drawBitmap(bmp, srcRect, displayRect, framePaint)
            }

            drawRipples(canvas)
        } finally {
            try {
                holder.unlockCanvasAndPost(canvas)
            } catch (_: Exception) {
            }
        }
    }

    private fun drawRipples(canvas: Canvas) {
        if (ripples.isEmpty()) return
        val now = System.currentTimeMillis()
        val duration = 380f
        for (r in ripples) {
            val elapsed = (now - r.startTimeMs).toFloat()
            if (elapsed >= duration) {
                ripples.remove(r)
                continue
            }
            val t = elapsed / duration
            val radius = (14f + 34f * t) * density
            val alpha = ((1f - t) * 230).toInt().coerceIn(0, 255)
            val baseColor = if (r.isRight) Color.rgb(245, 158, 11) else Color.rgb(96, 165, 250)
            rippleStrokePaint.color = baseColor
            rippleStrokePaint.alpha = alpha
            rippleFillPaint.color = baseColor
            rippleFillPaint.alpha = (alpha * 0.25f).toInt()
            canvas.drawCircle(r.x, r.y, radius, rippleFillPaint)
            canvas.drawCircle(r.x, r.y, radius, rippleStrokePaint)
        }
    }

    private fun addRipple(x: Float, y: Float, isRight: Boolean) {
        ripples.add(Ripple(x, y, isRight, System.currentTimeMillis()))
        requestRedraw()
    }

    private fun viewToNormalized(x: Float, y: Float): Pair<Double, Double> {
        val w = max(1f, displayRect.width())
        val h = max(1f, displayRect.height())
        val nx = ((x - displayRect.left) / w).coerceIn(0f, 1f).toDouble()
        val ny = ((y - displayRect.top) / h).coerceIn(0f, 1f).toDouble()
        return nx to ny
    }

    // MARK: - Stylus / S Pen / Mouse Hover Support

    override fun onHoverEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_HOVER_MOVE) {
            val (nx, ny) = viewToNormalized(event.x, event.y)
            controlListener?.onControlEvent(
                JSONObject().put("type", "move").put("x", nx).put("y", ny).put("dragging", false)
            )
            return true
        }
        return super.onHoverEvent(event)
    }

    // MARK: - Multi-Touch Gesture Engine

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                controlListener?.onStageTouched()
                gestureMode = 1
                startX = event.x
                startY = event.y
                lastX = event.x
                lastY = event.y
                moved = false
                dragging = false
                longPressFired = false

                // Stylus secondary button = instant right click
                if ((event.buttonState and MotionEvent.BUTTON_STYLUS_PRIMARY) != 0 ||
                    (event.buttonState and MotionEvent.BUTTON_SECONDARY) != 0
                ) {
                    longPressFired = true
                    val (nx, ny) = viewToNormalized(startX, startY)
                    controlListener?.onControlEvent(
                        JSONObject().put("type", "click").put("x", nx).put("y", ny).put("button", "right").put("clicks", 1)
                    )
                    addRipple(startX, startY, true)
                    return true
                }

                cancelPendingLongPress()
                val lp = Runnable {
                    if (gestureMode == 1 && !moved) {
                        longPressFired = true
                        if (touchMode == TouchMode.DIRECT) {
                            val (nx, ny) = viewToNormalized(startX, startY)
                            controlListener?.onControlEvent(
                                JSONObject().put("type", "click").put("x", nx).put("y", ny).put("button", "right").put("clicks", 1)
                            )
                        } else {
                            controlListener?.onControlEvent(
                                JSONObject().put("type", "cur_click").put("button", "right").put("clicks", 1)
                            )
                        }
                        performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                        addRipple(startX, startY, true)
                    }
                }
                longPressRunnable = lp
                mainHandler.postDelayed(lp, 480L)
            }

            MotionEvent.ACTION_POINTER_DOWN -> {
                cancelPendingLongPress()
                if (event.pointerCount == 2) {
                    if (dragging) {
                        finishDrag(lastX, lastY)
                    }
                    gestureMode = 2
                    twoFingerMoved = false
                    lastMidX = (event.getX(0) + event.getX(1)) / 2f
                    lastMidY = (event.getY(0) + event.getY(1)) / 2f
                    scrollAccX = 0f
                    scrollAccY = 0f
                }
            }

            MotionEvent.ACTION_MOVE -> {
                if (gestureMode == 1 && event.pointerCount == 1) {
                    val x = event.x
                    val y = event.y
                    val dxTotal = x - startX
                    val dyTotal = y - startY
                    val dx = x - lastX
                    val dy = y - lastY
                    lastX = x
                    lastY = y

                    if (!moved && hypot(dxTotal, dyTotal) > touchSlopPx) {
                        moved = true
                        cancelPendingLongPress()
                        if (!longPressFired) {
                            if (touchMode == TouchMode.DIRECT) {
                                val (nx, ny) = viewToNormalized(startX, startY)
                                controlListener?.onControlEvent(
                                    JSONObject().put("type", "down").put("x", nx).put("y", ny).put("button", "left").put("clicks", 1)
                                )
                                dragging = true
                            } else {
                                val sinceTap = System.currentTimeMillis() - lastTapTimeMs
                                if (sinceTap < 280L) {
                                    controlListener?.onControlEvent(
                                        JSONObject().put("type", "cur_down").put("button", "left")
                                    )
                                    dragging = true
                                }
                            }
                        }
                    }

                    if (moved && !longPressFired) {
                        if (touchMode == TouchMode.DIRECT) {
                            val (nx, ny) = viewToNormalized(x, y)
                            controlListener?.onControlEvent(
                                JSONObject().put("type", "move").put("x", nx).put("y", ny).put("dragging", dragging)
                            )
                        } else {
                            val speed = 1.45 / density
                            controlListener?.onControlEvent(
                                JSONObject()
                                    .put("type", "rel_move")
                                    .put("dx", dx * speed * 2.2)
                                    .put("dy", dy * speed * 2.2)
                                    .put("dragging", dragging)
                            )
                        }
                    }
                } else if (gestureMode == 2 && event.pointerCount >= 2) {
                    val midX = (event.getX(0) + event.getX(1)) / 2f
                    val midY = (event.getY(0) + event.getY(1)) / 2f
                    val dx = midX - lastMidX
                    val dy = midY - lastMidY
                    lastMidX = midX
                    lastMidY = midY

                    if (hypot(dx, dy) > 2f * density) {
                        twoFingerMoved = true
                    }

                    if (zoomScale > 1.05f) {
                        panX += dx
                        panY += dy
                        requestRedraw()
                    } else {
                        scrollAccX += (dx / density) * 2.2f
                        scrollAccY += (dy / density) * 2.2f
                        val sx = scrollAccX.toInt()
                        val sy = scrollAccY.toInt()
                        if (sx != 0 || sy != 0) {
                            scrollAccX -= sx
                            scrollAccY -= sy
                            controlListener?.onControlEvent(
                                JSONObject().put("type", "scroll").put("dx", sx).put("dy", sy)
                            )
                        }
                    }
                }
            }

            MotionEvent.ACTION_POINTER_UP -> {
                if (gestureMode == 2 && event.pointerCount <= 2) {
                    if (!twoFingerMoved) {
                        if (touchMode == TouchMode.DIRECT) {
                            val (nx, ny) = viewToNormalized(lastMidX, lastMidY)
                            controlListener?.onControlEvent(
                                JSONObject().put("type", "click").put("x", nx).put("y", ny).put("button", "right").put("clicks", 1)
                            )
                        } else {
                            controlListener?.onControlEvent(
                                JSONObject().put("type", "cur_click").put("button", "right").put("clicks", 1)
                            )
                        }
                        addRipple(lastMidX, lastMidY, true)
                    }
                    gestureMode = 0
                }
            }

            MotionEvent.ACTION_UP -> {
                cancelPendingLongPress()
                if (gestureMode == 1) {
                    val now = System.currentTimeMillis()
                    if (dragging) {
                        finishDrag(event.x, event.y)
                    } else if (!moved && !longPressFired) {
                        val isDouble = (now - lastTapTimeMs < 320L) &&
                            (hypot(startX - lastTapX, startY - lastTapY) < 36f * density)
                        val clicks = if (isDouble) 2 else 1

                        if (touchMode == TouchMode.DIRECT) {
                            val (nx, ny) = viewToNormalized(startX, startY)
                            controlListener?.onControlEvent(
                                JSONObject().put("type", "click").put("x", nx).put("y", ny).put("button", "left").put("clicks", clicks)
                            )
                        } else {
                            controlListener?.onControlEvent(
                                JSONObject().put("type", "cur_click").put("button", "left").put("clicks", clicks)
                            )
                        }
                        addRipple(startX, startY, false)
                        lastTapTimeMs = if (isDouble) 0L else now
                        lastTapX = startX
                        lastTapY = startY
                    }
                }
                gestureMode = 0
            }

            MotionEvent.ACTION_CANCEL -> {
                cancelPendingLongPress()
                if (dragging) {
                    finishDrag(lastX, lastY)
                }
                gestureMode = 0
            }
        }
        return true
    }

    private fun finishDrag(x: Float, y: Float) {
        dragging = false
        if (touchMode == TouchMode.DIRECT) {
            val (nx, ny) = viewToNormalized(x, y)
            controlListener?.onControlEvent(
                JSONObject().put("type", "up").put("x", nx).put("y", ny).put("button", "left").put("clicks", 1)
            )
        } else {
            controlListener?.onControlEvent(
                JSONObject().put("type", "cur_up").put("button", "left")
            )
        }
    }

    private fun cancelPendingLongPress() {
        longPressRunnable?.let { mainHandler.removeCallbacks(it) }
        longPressRunnable = null
    }
}
