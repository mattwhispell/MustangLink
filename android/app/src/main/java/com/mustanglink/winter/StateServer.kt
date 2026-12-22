package com.mustanglink.winter

import java.io.IOException
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * Tells the iPhone app the climate state over the head unit's Wi-Fi, which wireless CarPlay already uses: one line of
 * JSON when it connects, after every change, and every 5 seconds. It never reads anything from the connection, so
 * nobody on the Wi-Fi can control the car through it.
 */
object StateServer {
    const val PORT = 8613
    private const val MAX_CLIENTS = 4
    private val clients = CopyOnWriteArrayList<Socket>()
    private val sender = Executors.newSingleThreadScheduledExecutor()
    private var started = false

    @Synchronized
    fun start(port: Int = PORT) {
        if (started) return
        started = true
        thread(name = "state-server", isDaemon = true) {
            try {
                ServerSocket(port).use { server ->
                    while (true) {
                        clients += server.accept()
                        if (clients.size > MAX_CLIENTS) drop(clients.first())
                        push()
                    }
                }
            } catch (e: IOException) {
                Journal.add("Can't share the climate state with the iPhone: $e")
            }
        }
        sender.scheduleWithFixedDelay(::send, 5, 5, TimeUnit.SECONDS)
    }

    fun push() = sender.execute(::send)

    private fun send() {
        val line = message(ClimateMemory.last, System.currentTimeMillis()).toByteArray()
        for (c in clients) try { c.getOutputStream().write(line) } catch (_: IOException) { drop(c) }
    }

    private fun drop(c: Socket) {
        clients -= c
        try { c.close() } catch (_: IOException) { /* already gone */ }
    }

    /** Sends the age, not the time: the head unit's clock is off. */
    fun message(last: Pair<Climate, Long>?, now: Long): String {
        val (c, at) = last ?: return "{\"climate\":null}\n"
        return "{\"climate\":{\"ac\":${c.ac},\"recirculation\":${c.recirculation},\"fan\":${c.fan},\"setF\":${c.setF}," +
            "\"frontDefrost\":${c.frontDefrost},\"rearDefrost\":${c.rearDefrost}},\"age\":${(now - at).coerceAtLeast(0) / 1000}}\n"
    }
}
