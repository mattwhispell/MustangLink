package com.mustanglink.winter

import java.io.IOException
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * The link to the iPhone app over the head unit's Wi-Fi, which wireless CarPlay already uses. Both sides send lines of
 * JSON. The iPhone gets the climate state and what the dashboard shows now: when it connects, after every change, and
 * every 5 seconds. What it sends back only goes to [Dash], which only shows it, so nobody on the Wi-Fi can control the
 * car through it.
 */
object StateServer {
    const val PORT = 8613
    private const val MAX_CLIENTS = 4
    private const val MAX_LINE = 64 * 1024
    private val clients = CopyOnWriteArrayList<Socket>()
    private val sender = Executors.newSingleThreadScheduledExecutor()
    private var started = false

    /** The dashboard page in front and the readouts on it. The iPhone asks the car for exactly these. */
    data class Watching(val page: String, val ids: List<String>)

    /** Null while the dashboard isn't in front. */
    @Volatile var watching: Watching? = null
        set(new) {
            if (new == field) return
            field = new
            push()
        }

    @Synchronized
    fun start(port: Int = PORT) {
        if (started) return
        started = true
        thread(name = "state-server", isDaemon = true) {
            try {
                ServerSocket(port).use { server ->
                    while (true) {
                        val client = server.accept()
                        client.tcpNoDelay = true
                        clients += client
                        thread(name = "phone", isDaemon = true) { listen(client) }
                        if (clients.size > MAX_CLIENTS) drop(clients.first())
                        push()
                    }
                }
            } catch (e: IOException) {
                Journal.add("Can't talk to the iPhone: $e")
            }
        }
        sender.scheduleWithFixedDelay(::send, 5, 5, TimeUnit.SECONDS)
    }

    fun push() = sender.execute(::send)

    /** "scan" or "tires": asks the iPhone to read trouble codes or tire pressures. */
    fun ask(action: String) = sender.execute { send("{\"action\":\"$action\"}\n") }

    private fun send() = send(message(ClimateMemory.last, System.currentTimeMillis(), watching))

    private fun listen(client: Socket) {
        try {
            val input = client.getInputStream().buffered()
            val line = java.io.ByteArrayOutputStream()
            while (true) {
                val byte = input.read()
                if (byte < 0) break
                if (byte == '\n'.code) {
                    Dash.receive(line.toString("UTF-8"))
                    line.reset()
                } else {
                    line.write(byte)
                    if (line.size() > MAX_LINE) break
                }
            }
        } catch (_: IOException) { /* gone */ }
        drop(client)
    }

    private fun send(text: String) {
        val line = text.toByteArray()
        for (c in clients) try { c.getOutputStream().write(line) } catch (_: IOException) { drop(c) }
    }

    private fun drop(c: Socket) {
        clients -= c
        try { c.close() } catch (_: IOException) { /* already gone */ }
    }

    /** Sends the age, not the time: the head unit's clock is off. */
    fun message(last: Pair<Climate, Long>?, now: Long, watching: Watching?): String {
        val seen = watching?.let { w -> ",\"watching\":{\"page\":\"${w.page}\",\"ids\":[${w.ids.joinToString(",") { "\"$it\"" }}]}" } ?: ""
        val (c, at) = last ?: return "{\"climate\":null$seen}\n"
        return "{\"climate\":{\"ac\":${c.ac},\"recirculation\":${c.recirculation},\"fan\":${c.fan},\"setF\":${c.setF}," +
            "\"frontDefrost\":${c.frontDefrost},\"rearDefrost\":${c.rearDefrost}},\"age\":${(now - at).coerceAtLeast(0) / 1000}$seen}\n"
    }
}
