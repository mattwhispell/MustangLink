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
            StateServer.message(climate to 1_000L, 13_900L))
        assertEquals("{\"climate\":null}\n", StateServer.message(null, 0))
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
            assertEquals("""{"climate":{"ac":false,"recirculation":false,"fan":7,"setF":70.0,"frontDefrost":true,"rearDefrost":true},"age":0}""", lines.readLine())
        }
    }

    private fun connect(port: Int): Socket {
        repeat(50) { try { return Socket(InetAddress.getLoopbackAddress(), port) } catch (_: java.io.IOException) { Thread.sleep(20) } }
        error("the server didn't start")
    }
}
