package com.mustanglink.winter

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.view.View
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

object Colors {
    const val BACK = 0xFF060606.toInt()
    const val PANEL = 0xFF171012.toInt()
    const val TRACK = 0xFF2B1A1D.toInt()
    const val TEXT = 0xFFF3EEEE.toInt()
    const val DIM = 0xFF9C8E90.toInt()
    const val RED = 0xFFD7142B.toInt()
    const val ALARM = 0xFFFF4D6A.toInt()
}

private val condensed: Typeface = Typeface.create("sans-serif-condensed", Typeface.BOLD)

private fun paint(size: Float, color: Int, align: Paint.Align = Paint.Align.CENTER, face: Typeface = condensed) =
    Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = size; this.color = color; textAlign = align; typeface = face }

/** Glides to each new reading in about a quarter of a second, so a few readings a second look continuous. */
class Smooth {
    private var shown: Double? = null
    private var drawnAt = 0L

    /** The value to draw now; null if there is none. */
    fun step(target: Double?, now: Long): Double? {
        val from = shown
        shown = when {
            target == null || from == null -> target
            abs(target - from) < 0.3 -> target
            // At most 50 ms at a time: after a rest the clock has run on, but the glide starts now.
            else -> from + (target - from) * (1 - exp(-min(now - drawnAt, 50L) / GLIDE_MS))
        }
        drawnAt = now
        return shown
    }

    private companion object { const val GLIDE_MS = 80.0 }
}

/** The tachometer with speed and gear in the middle. */
@SuppressLint("ViewConstructor")
class TachView(context: Context) : View(context) {
    private val rpm = Smooth()
    private val speed = Smooth()
    private val arc = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }

    override fun onDraw(canvas: Canvas) {
        val size = min(width, height).toFloat()
        val cx = width / 2f
        val cy = height / 2f + size * 0.05f
        val r = size * 0.42f
        val thick = size * 0.055f
        val now = Dash.now()
        val rpmTarget = Dash.value("rpm")?.number
        val speedTarget = Dash.value("speed")?.number
        val revs = rpm.step(rpmTarget, now)
        val mph = speed.step(speedTarget, now)

        fun ring(from: Double, to: Double, color: Int) {
            arc.color = color
            arc.strokeWidth = thick
            canvas.drawArc(cx - r, cy - r, cx + r, cy + r, angle(from), angle(to) - angle(from), false, arc)
        }
        ring(0.0, RED_LINE, Colors.TRACK)
        ring(RED_LINE, MAX, Colors.RED and 0x60FFFFFF)
        if (revs != null) ring(0.0, revs.coerceIn(0.0, MAX), if (revs >= RED_LINE) Colors.ALARM else Colors.RED)

        val numbers = paint(size * 0.055f, Colors.DIM)
        for (k in 0..(MAX / 1000).toInt()) {
            val a = Math.toRadians(angle(k * 1000.0).toDouble())
            val inner = r - thick * 1.5f
            numbers.color = if (k * 1000 >= RED_LINE) Colors.ALARM else Colors.DIM
            canvas.drawText("$k", cx + inner * cos(a).toFloat(), cy + inner * sin(a).toFloat() + size * 0.02f, numbers)
        }

        canvas.drawText(mph?.roundToInt()?.toString() ?: "–", cx, cy + size * 0.07f, paint(size * 0.27f, Colors.TEXT))
        canvas.drawText("mph", cx, cy + size * 0.135f, paint(size * 0.05f, Colors.DIM))
        canvas.drawText(Dash.text("gear"), cx, cy + size * 0.32f, paint(size * 0.14f, Colors.TEXT))
        canvas.drawText("gear", cx, cy + size * 0.38f, paint(size * 0.045f, Colors.DIM))
        canvas.drawText(revs?.let { "${(it / 10).roundToInt() * 10} rpm" } ?: "– rpm", cx, cy - size * 0.18f, paint(size * 0.06f, Colors.DIM))

        if (revs != rpmTarget || mph != speedTarget) postInvalidateOnAnimation()
    }

    private fun angle(rpm: Double) = (135 + 270 * rpm / MAX).toFloat()

    private companion object {
        const val MAX = 8000.0
        const val RED_LINE = 6500.0
    }
}

/** Name, value and unit of any readouts, as big as the space allows. */
@SuppressLint("ViewConstructor")
class TileGrid(context: Context, private val columns: Int? = null) : View(context) {
    var ids: List<String> = emptyList()
        set(new) { field = new; contentDescription = null; invalidate() }

    override fun onDraw(canvas: Canvas) {
        if (ids.isEmpty()) return
        val cols = columns ?: if (ids.size <= 4) 2 else if (ids.size <= 9) 3 else 4
        val rows = ceil(ids.size / cols.toFloat()).toInt()
        val gap = height * 0.018f
        val w = (width - gap * (cols - 1)) / cols
        val h = min((height - gap * (rows - 1)) / rows, height / 2.6f)
        val back = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Colors.PANEL }
        val name = paint(min(h * 0.18f, w * 0.12f), Colors.DIM)
        ids.forEachIndexed { i, id ->
            val x = (i % cols) * (w + gap)
            val y = (i / cols) * (h + gap)
            canvas.drawRoundRect(x, y, x + w, y + h, gap, gap, back)
            val about = Dash.catalog[id]
            canvas.drawText(about?.name ?: "", x + w / 2, y + h * 0.26f, name)
            val text = Dash.text(id)
            val number = paint(h * 0.42f, Colors.TEXT)
            val unit = paint(h * 0.17f, Colors.DIM, Paint.Align.LEFT)
            val unitText = if (about == null || about.unit.isEmpty()) "" else " " + about.unit
            val total = number.measureText(text) + unit.measureText(unitText)
            if (total > w * 0.92f) { val k = w * 0.92f / total; number.textSize *= k; unit.textSize *= k }
            val wide = number.measureText(text)
            val left = x + (w - wide - unit.measureText(unitText)) / 2
            number.textAlign = Paint.Align.LEFT
            canvas.drawText(text, left, y + h * 0.75f, number)
            canvas.drawText(unitText, left + wide, y + h * 0.75f, unit)
        }
    }
}
