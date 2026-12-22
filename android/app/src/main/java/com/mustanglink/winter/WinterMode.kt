package com.mustanglink.winter

/** The car's climate system. [fan] is 0 (off) to 7, [setF] is 409 for HI. */
data class Climate(
    val ac: Boolean, val recirculation: Boolean, val fan: Int, val setF: Double,
    val frontDefrost: Boolean, val rearDefrost: Boolean,
) {
    override fun toString() = listOfNotNull(
        if (fan == 0) "Fan off" else "Fan $fan",
        if (setF >= 100) "HI" else "%.0f°F".format(setF),
        "A/C".takeIf { ac }, "recirculation".takeIf { recirculation },
        "front defrost".takeIf { frontDefrost }, "rear defrost".takeIf { rearDefrost },
    ).joinToString(", ")
}

/** What winter mode sets. [code] is the CAN box's climate control; one send = one press of that button. */
enum class Goal(val label: String, val code: Int, val maxPresses: Int, val met: (Climate) -> Boolean) {
    FRONT("front defrost", 0x21, 2, { it.frontDefrost }),
    REAR("rear defrost", 0x22, 2, { it.rearDefrost }),
    HEAT("heat HI", 0x51, 35, { it.setF >= 100 }),   // HI is reported as 409.0 °F
    FAN("fan 7", 0x41, 8, { it.fan >= 7 }),
}

/** Messages from the head unit's CAN box, decoded from recordings (docs/dynavin-climate.md). */
object Decode {
    const val HEARTBEAT = 0x00010
    const val CLIMATE = 0x58500
    const val OUTSIDE = 0x58800

    private fun u8(b: ByteArray, i: Int) = b[i].toInt() and 0xFF
    private fun tenths(b: ByteArray, i: Int) = (u8(b, i) or (u8(b, i + 1) shl 8)) / 10.0

    fun ignitionOn(b: ByteArray): Boolean? = if (b.size < 2) null else u8(b, 1) and 0x01 != 0

    fun outsideF(b: ByteArray): Double? = if (b.size < 4) null else tenths(b, 2)

    fun climate(b: ByteArray): Climate? = if (b.size < 8) null else Climate(
        ac = u8(b, 0) and 0x80 != 0,
        recirculation = u8(b, 3) and 0x02 != 0,
        fan = u8(b, 3) shr 4,
        setF = tenths(b, 6),
        frontDefrost = (u8(b, 2) shr 4 and 3) == 2,
        rearDefrost = u8(b, 3) and 0x08 != 0,
    )
}

object WinterMode {
    /**
     * Cold enough? The car may only send the outside temperature when it changes, so without a [live] reading the
     * [saved] one from the last drive decides, with 15 °F of slack for a colder night. With neither, it runs.
     */
    fun shouldRun(live: Double?, saved: Double?, limitF: Int): Boolean = when {
        live != null -> live <= limitF
        saved != null -> saved <= limitF + 15
        else -> true
    }

    /**
     * Presses [goal]'s button until the car reports it reached. The defrost buttons are toggles, so with an unknown
     * state the first press may switch one off; the car's answer shows that and the second press puts it back.
     * Null = the car didn't answer.
     */
    fun reach(goal: Goal, now: Climate?, press: (Int) -> Climate?): Boolean? {
        var c = now
        repeat(goal.maxPresses) {
            if (c?.let(goal.met) == true) return true
            c = press(goal.code) ?: return null
        }
        return c?.let(goal.met)
    }
}
