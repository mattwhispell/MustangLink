package com.mustanglink.winter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class DashTest {
    /** The iPhone app's testDashboardLines expects to send exactly these lines. */
    @Test fun readsWhatTheIPhoneSends() {
        Dash.receive("""{"catalog":[{"decimals":0,"group":"Driving","id":"rpm","maxAge":5,"name":"RPM","unit":"rpm"}]}""")
        Dash.receive("""{"values":{"heading":"E","rpm":1648.25}}""")
        assertEquals("1648", Dash.text("rpm"))
        assertEquals("E", Dash.text("heading"))
        assertEquals("–", Dash.text("coolant"))
        Dash.receive("""{"page":"car","sections":[{"action":"scan","button":"Scan","rows":[["P0456","EVAP"]],"title":"Codes"}]}""")
        assertEquals(listOf(Dash.Section("Codes", listOf("P0456" to "EVAP"), null, "scan", "Scan")), Dash.pages["car"])
        Dash.receive("""{"live":true,"status":"Live","warnings":["Engine hot"]}""")
        assertTrue(Dash.live && Dash.isConnected)
        assertEquals(listOf("Engine hot"), Dash.warnings)
    }

    @Test fun ignoresJunk() {
        for (junk in listOf("", "nonsense", "[]", """{"values":3}""", """{"catalog":[{}]}""", """{"sections":[1]}""", """{"status":1,"live":"x"}""")) Dash.receive(junk)
    }

    @Test fun glidesToNewReadings() {
        val s = Smooth()
        assertEquals(1000.0, s.step(1000.0, 0)!!, 0.0)
        var now = 10_000L
        val first = s.step(2000.0, now)!!
        assertTrue("$first", first in 1100.0..1600.0)   // no jump after a rest
        repeat(20) { now += 16; s.step(2000.0, now) }
        assertEquals(2000.0, s.step(2000.0, now + 16)!!, 20.0)
        assertEquals(null, s.step(null, now + 32))
    }
}
