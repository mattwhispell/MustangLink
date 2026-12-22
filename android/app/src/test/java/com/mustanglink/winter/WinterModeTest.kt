package com.mustanglink.winter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class WinterModeTest {
    private fun hex(s: String) = s.split(" ").map { it.toInt(16).toByte() }.toByteArray()

    /**
     * Behaves like the Mustang: defrosts toggle, temp steps 1 °F to 85 then HI, fan stops at 7. With [late], the first
     * report after a press still shows the old state, as the car seems to do for the rear defrost.
     */
    private class Car(var c: Climate, val rearWorks: Boolean = true, val late: Boolean = false) {
        var presses = 0
        fun press(code: Int, isAnswer: (Climate) -> Boolean): Climate {
            presses++
            val before = c
            c = when (code) {
                0x21 -> c.copy(frontDefrost = !c.frontDefrost)
                0x22 -> if (rearWorks) c.copy(rearDefrost = !c.rearDefrost) else c
                0x51 -> c.copy(setF = if (c.setF >= 85) 409.0 else c.setF + 1)
                0x52 -> c.copy(setF = if (c.setF == 409.0) 85.0 else maxOf(c.setF - 1, 60.0))
                0x41 -> c.copy(fan = minOf(c.fan + 1, 7))
                0x42 -> c.copy(fan = maxOf(c.fan - 1, 0))
                else -> error("unexpected button %02X".format(code))
            }
            return if (late && isAnswer(before)) before else c
        }
    }

    private val off = Climate(ac = false, recirculation = false, fan = 0, setF = 60.0, frontDefrost = false, rearDefrost = false)
    private val on = off.copy(fan = 7, setF = 409.0, frontDefrost = true, rearDefrost = true)
    private val max = mapOf(Goal.FRONT to 1, Goal.REAR to 1, Goal.HEAT to Goal.HI, Goal.FAN to 7)

    @Test fun reachesTheTargetsFromAnyStart() {
        val mild = max + mapOf(Goal.HEAT to 75, Goal.FAN to 4)
        for ((targets, end) in listOf(max to on, mild to on.copy(setF = 75.0, fan = 4))) {
            for (start in listOf(off, on, off.copy(fan = 7, setF = 409.0), on.copy(fan = 2, setF = 82.0))) {
                for (late in listOf(false, true)) {
                    val car = Car(start, late = late)
                    for ((g, target) in targets) assertEquals(g.label, true, WinterMode.reach(g, target, car.c, car::press))
                    assertEquals(end, car.c)
                }
            }
        }
    }

    @Test fun pressesNothingWhenEverythingIsAlreadySet() {
        val car = Car(on)
        max.forEach { (g, target) -> WinterMode.reach(g, target, car.c, car::press) }
        assertEquals(0, car.presses)
    }

    /** The bug in the car: a report from before the rear defrost came on made it press again, which switched it off. */
    @Test fun pressesADefrostOnlyOncePerAttempt() {
        var presses = 0
        val answer = WinterMode.reach(Goal.REAR, 1, off) { _, isAnswer ->
            presses++
            assertEquals(false, isAnswer(off.copy(frontDefrost = true)))
            assertEquals(true, isAnswer(off.copy(rearDefrost = true)))
            off
        }
        assertEquals(false, answer)
        assertEquals(1, presses)
    }

    @Test fun reportsSilenceAndRefusal() {
        assertEquals(null, WinterMode.reach(Goal.FRONT, 1, null) { _, _ -> null })
        val car = Car(off, rearWorks = false)
        assertEquals(false, WinterMode.reach(Goal.REAR, 1, off, car::press))
        assertEquals(1, car.presses)
    }

    @Test fun stepsTheHeatSetting() {
        assertEquals(listOf(Goal.HI, Goal.HI, 80, 65, 76), listOf(
            WinterMode.stepHeat(80, 1), WinterMode.stepHeat(Goal.HI, 1), WinterMode.stepHeat(Goal.HI, -1),
            WinterMode.stepHeat(65, -1), WinterMode.stepHeat(75, 1)))
    }

    @Test fun decidesOnTemperature() {
        assertEquals(true, WinterMode.shouldRun(40.0, 70.0, 40))    // a live reading wins
        assertEquals(false, WinterMode.shouldRun(41.0, 10.0, 40))
        assertEquals(true, WinterMode.shouldRun(null, 55.0, 40))    // colder overnight is likely
        assertEquals(false, WinterMode.shouldRun(null, 56.0, 40))
        assertEquals(true, WinterMode.shouldRun(null, null, 40))
    }

    /** Bytes recorded in the car. */
    @Test fun decodesRecordedMessages() {
        assertEquals(Climate(false, false, 7, 70.0, true, false), Decode.climate(hex("41 01 61 70 50 11 BC 02 FF FF FF FF 00 FF 00 00")))
        assertEquals(Climate(true, true, 3, 72.0, false, false), Decode.climate(hex("81 01 51 32 60 12 D0 02 FF FF FF FF 00 FF 00 00")))
        assertEquals(true, Decode.climate(hex("41 01 61 38 50 11 BC 02 FF FF FF FF 00 FF 00 00"))!!.rearDefrost)
        assertEquals(48.0, Decode.outsideF(hex("01 00 E0 01 E0 01"))!!, 1e-9)
        assertEquals(true, Decode.ignitionOn(hex("15 53 01 20")))
        assertEquals(false, Decode.ignitionOn(hex("15 52 01 20")))
        assertEquals(null, Decode.climate(hex("41 01")))
    }

    @Test fun refusesAnyOtherButton() {
        for (code in listOf(0x10, 0x11, 0x16, 0x20, 0x31, 0xFF)) assertThrows(IllegalArgumentException::class.java) { McuLink.press(code, 0) { true } }
    }
}
