package com.mustanglink.winter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class WinterModeTest {
    private fun hex(s: String) = s.split(" ").map { it.toInt(16).toByte() }.toByteArray()

    /** Behaves like the Mustang: defrosts toggle, temp steps 1 °F to 85 then HI, fan stops at 7. */
    private class Car(var c: Climate, val rearWorks: Boolean = true) {
        var presses = 0
        fun press(code: Int): Climate {
            presses++
            c = when (code) {
                0x21 -> c.copy(frontDefrost = !c.frontDefrost)
                0x22 -> if (rearWorks) c.copy(rearDefrost = !c.rearDefrost) else c
                0x51 -> c.copy(setF = if (c.setF >= 85) 409.0 else c.setF + 1)
                0x41 -> c.copy(fan = minOf(c.fan + 1, 7))
                else -> error("unexpected button %02X".format(code))
            }
            return c
        }
    }

    private val off = Climate(ac = false, recirculation = false, fan = 0, setF = 60.0, frontDefrost = false, rearDefrost = false)
    private val on = off.copy(fan = 7, setF = 409.0, frontDefrost = true, rearDefrost = true)

    @Test fun turnsEverythingOnFromAnyKnownOrUnknownStart() {
        for (start in listOf(off, off.copy(frontDefrost = true, rearDefrost = true), off.copy(fan = 7, setF = 409.0))) {
            for (known in listOf(true, false)) {
                val car = Car(start)
                for (g in Goal.entries) assertEquals(g.label, true, WinterMode.reach(g, if (known) car.c else null, car::press))
                assertEquals(on, car.c)
            }
        }
    }

    @Test fun pressesNothingWhenEverythingIsAlreadyOn() {
        val car = Car(on)
        Goal.entries.forEach { WinterMode.reach(it, car.c, car::press) }
        assertEquals(0, car.presses)
    }

    @Test fun reportsSilenceAndRefusal() {
        assertEquals(null, WinterMode.reach(Goal.FRONT, null) { null })
        val car = Car(off, rearWorks = false)
        assertEquals(false, WinterMode.reach(Goal.REAR, off, car::press))
        assertEquals(2, car.presses)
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
        for (code in listOf(0x10, 0x11, 0x20, 0x42, 0x52, 0xFF)) assertThrows(IllegalArgumentException::class.java) { McuLink.press(code) }
    }
}
