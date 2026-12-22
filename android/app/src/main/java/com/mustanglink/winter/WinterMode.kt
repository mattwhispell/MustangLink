package com.mustanglink.winter

import kotlin.math.abs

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

/**
 * What winter mode sets, each to a target chosen in the app. [up] and [down] are the CAN box's climate controls; one
 * send = one press of that button. The defrosts have one button that toggles, and 1 = on.
 */
enum class Goal(
    val label: String, val up: Int, val down: Int, val maxPresses: Int, val waitMs: Long, val value: (Climate) -> Double,
) {
    // One press per attempt and a long wait: the car can report a defrost late, and a second press switches it off again.
    FRONT("front defrost", 0x21, 0x21, 1, 5_000, { if (it.frontDefrost) 1.0 else 0.0 }),
    REAR("rear defrost", 0x22, 0x22, 1, 5_000, { if (it.rearDefrost) 1.0 else 0.0 }),
    // HI is reported as 409.0 °F. Anything else that high could only be LO, which was never recorded.
    HEAT("heat", 0x51, 0x52, 35, 1_500, { if (it.setF == 409.0) HI.toDouble() else if (it.setF > 100) 0.0 else it.setF }),
    FAN("fan", 0x41, 0x42, 8, 1_500, { it.fan.toDouble() });

    val isToggle get() = up == down

    fun met(c: Climate, target: Int) = abs(value(c) - target) < 1

    fun describe(target: Int) = when {
        isToggle -> label
        this == HEAT -> "$label ${heatText(target)}"
        else -> "$label $target"
    }

    companion object {
        /** Stands for HI as a heat target. */
        const val HI = 100
        fun heatText(target: Int) = if (target == HI) "HI" else "$target°F"
    }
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

    /** The heat setting one step from [heat]: 65 to 80 °F, then HI. */
    fun stepHeat(heat: Int, by: Int): Int = when {
        heat == Goal.HI -> if (by < 0) 80 else Goal.HI
        heat + by > 80 -> Goal.HI
        else -> maxOf(heat + by, 65)
    }

    /**
     * Presses [goal]'s buttons until the car reports [target]. [press] sends a button, waits until the car reports a
     * climate that passes the given check or gives up waiting, and returns the newest climate, or null if none came.
     * Waiting for the goal's own value to change matters: a late report about the previous button isn't an answer.
     * Null = the car didn't answer.
     */
    fun reach(goal: Goal, target: Int, now: Climate?, press: (Int, (Climate) -> Boolean) -> Climate?): Boolean? {
        var c = now
        repeat(goal.maxPresses) {
            val before = c?.let(goal.value)
            if (c != null && goal.met(c!!, target)) return true
            val button = if (before != null && before > target) goal.down else goal.up
            c = press(button) { goal.value(it) != before } ?: return null
        }
        return goal.met(c!!, target)
    }
}
