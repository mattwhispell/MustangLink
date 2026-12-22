package com.mustanglink.winter

import android.content.Context
import android.content.SharedPreferences
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * The last climate state the car reported and when. The car only reports changes, so after a start this is the best
 * known state until something changes.
 */
object ClimateMemory {
    private var prefs: SharedPreferences? = null
    @Volatile var onChange: () -> Unit = {}

    /** The climate and the wall-clock time in ms it was reported. */
    @Volatile var last: Pair<Climate, Long>? = null
        private set

    @Synchronized
    fun open(ctx: Context) {
        if (prefs != null) return
        val p = ctx.getSharedPreferences("climate", Context.MODE_PRIVATE)
        prefs = p
        val bytes = p.getString("bytes", null)?.chunked(2)?.map { it.toInt(16).toByte() }?.toByteArray() ?: return
        last = Decode.climate(bytes)?.let { it to p.getLong("at", 0) }
    }

    /** [bytes] is the car's message as it came. */
    fun store(bytes: ByteArray) {
        val climate = Decode.climate(bytes) ?: return
        val now = System.currentTimeMillis()
        last = climate to now
        prefs?.edit()?.putString("bytes", bytes.joinToString("") { "%02X".format(it) })?.putLong("at", now)?.apply()
        StateServer.push()
        onChange()
    }

    fun describe(): String = last?.let { (c, at) -> "$c\n(${SimpleDateFormat("MMM d, HH:mm", Locale.US).format(Date(at))})" }
        ?: "Climate: nothing reported by the car yet"
}
