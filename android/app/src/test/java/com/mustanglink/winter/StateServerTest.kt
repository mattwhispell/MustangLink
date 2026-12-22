package com.mustanglink.winter

import org.junit.Assert.assertEquals
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket

class StateServerTest {
    private val climate = Climate(ac = true, recirculation = false, fan = 7, setF = 409.0, frontDefrost = true, rearDefrost = true)

    /** The iPhone app's testHeadUnitMessages parses exactly this line. */
    @Test fun messageFormat() {
        assertEquals("""{"climate":{"ac":true,"recirculation":false,"fan":7,"setF":409.0,"frontDefrost":true,"rearDefrost":true},"age":12}""" + "\n",
            StateServer.message(climate to 1_000L, 13_900L, null))
        assertEquals("{\"climate\":null}\n", StateServer.message(null, 0, null))
        assertEquals("""{"climate":null,"watching":{"page":"drive","ids":["rpm","speed"]}}""" + "\n",
            StateServer.message(null, 0, StateServer.Watching("drive", listOf("rpm", "speed"))))
        assertEquals("Fan 7, HI, A/C, front defrost, rear defrost", climate.toString())
    }

    /** A phone gets the state when it connects, and again when the car reports a change. */
    @Test fun sendsOnConnectAndOnChange() {
        val port = ServerSocket(0).use { it.localPort }
        StateServer.start(port)
        val socket = connect(port)
        socket.use {
            it.soTimeout = 4_000
            val lines = it.getInputStream().bufferedReader()
            assertEquals("{\"climate\":null}", lines.readLine())
            ClimateMemory.store("41 01 61 78 50 11 BC 02".split(" ").map { b -> b.toInt(16).toByte() }.toByteArray())
            val climate = """{"climate":{"ac":false,"recirculation":false,"fan":7,"setF":70.0,"frontDefrost":true,"rearDefrost":true},"age":0"""
            assertEquals("$climate}", lines.readLine())
            StateServer.watching = StateServer.Watching("car", emptyList())
            assertEquals("""$climate,"watching":{"page":"car","ids":[]}}""", lines.readLine())
            StateServer.ask("scan")
            assertEquals("""{"action":"scan"}""", lines.readLine())
            it.getOutputStream().write("""{"values":{"rpm":1648.25}}""".plus("\n").toByteArray())
            repeat(50) { if (Dash.value("rpm") == null) Thread.sleep(20) }
            assertEquals(1648.25, Dash.value("rpm")?.number)
        }
    }

    private fun connect(port: Int): Socket {
        repeat(50) { try { return Socket(InetAddress.getLoopbackAddress(), port) } catch (_: java.io.IOException) { Thread.sleep(20) } }
        error("the server didn't start")
    }
}
