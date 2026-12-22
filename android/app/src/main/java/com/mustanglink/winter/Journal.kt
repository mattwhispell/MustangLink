package com.mustanglink.winter

import android.content.Context
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** What happened and when, kept across restarts and shown on screen: the only way to debug this in the car. */
object Journal {
    private const val MAX_LINES = 300
    private val lines = ArrayDeque<String>()
    private var file: File? = null
    @Volatile var onChange: () -> Unit = {}

    @Synchronized
    fun open(ctx: Context) {
        if (file != null) return
        file = File(ctx.filesDir, "journal.txt").also { f ->
            if (f.exists()) lines.addAll(f.readLines().takeLast(MAX_LINES))
        }
    }

    fun add(text: String) {
        synchronized(this) {
            lines += SimpleDateFormat("MM-dd HH:mm:ss", Locale.US).format(Date()) + "  " + text
            while (lines.size > MAX_LINES) lines.removeFirst()
            try { file?.writeText(lines.joinToString("\n")) } catch (_: java.io.IOException) { /* still on screen */ }
        }
        onChange()
    }

    @Synchronized
    fun newestFirst() = lines.reversed().joinToString("\n")
}
