package com.mustanglink.winter

import android.app.Notification
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.os.SystemClock
import java.util.concurrent.Executors

/**
 * Runs winter mode once per car start. The head unit force-stops apps when it powers down, so normally a new process
 * means a new start; if the app survived, the ignition or the head unit's wake broadcast starts the next run.
 */
class WinterService : Service() {
    private val worker = Executors.newSingleThreadExecutor()
    private lateinit var prefs: SharedPreferences
    private var lastRunAt = -REPEAT_MS   // worker thread only

    private val wake = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) = request("Head unit woke up", manual = false)
    }

    override fun onCreate() {
        Journal.open(this)
        prefs = prefs(this)
        startForeground(1, notification())
        McuLink.onOutside = { prefs.edit().putFloat(OUTSIDE, it.toFloat()).apply() }
        ClimateMemory.open(this)
        McuLink.onClimate = ClimateMemory::store
        StateServer.start()
        McuLink.onIgnitionOn = { request("Ignition on", manual = false) }
        registerReceiver(wake, IntentFilter(QB_POWERON))
        request("Car start", manual = false)
    }

    // Not sticky: a restart by the system in mid-drive would look like a car start.
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        intent?.getStringExtra(WHY)?.let(Journal::add)
        if (intent?.action == RUN_NOW) request("Run now", manual = true)
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        unregisterReceiver(wake)
        worker.shutdownNow()
    }

    override fun onBind(intent: Intent?) = null

    private fun request(why: String, manual: Boolean) = worker.execute {
        try {
            run(why, manual)
        } catch (_: InterruptedException) {
            return@execute
        } catch (t: Throwable) {
            Journal.add("Winter mode failed: ${McuLink.cause(t)}")
        }
        if (!manual) onAutoRunDone()
    }

    private fun run(why: String, manual: Boolean) {
        if (!manual) {
            if (!prefs.getBoolean(ENABLED, true)) return Journal.add("$why: winter mode is off")
            if (SystemClock.elapsedRealtime() - lastRunAt < REPEAT_MS) return
        }
        if (!connect()) return
        if (!manual) {
            if (McuLink.ignitionOn == false) return Journal.add("$why: waiting for the ignition")
            lastRunAt = SystemClock.elapsedRealtime()
            val limit = prefs.getInt(LIMIT, DEFAULT_LIMIT)
            val live = waitForOutside()
            val saved = if (prefs.contains(OUTSIDE)) prefs.getFloat(OUTSIDE, 0f).toDouble() else null
            val temp = live?.let { "%.0f°F outside".format(it) }
                ?: saved?.let { "no reading yet, %.0f°F last time".format(it) } ?: "no temperature from the car"
            if (!WinterMode.shouldRun(live, saved, limit)) return Journal.add("$why: $temp, limit $limit°F, nothing to do")
            Journal.add("$why: $temp, limit $limit°F, turning on")
        } else Journal.add("Run now: turning on")
        val targets = targets(prefs)
        Journal.add("Targets: " + targets.entries.joinToString { (goal, target) -> goal.describe(target) })

        // The car only reports changes, and a defrost button pressed blindly could switch it off. Any harmless press
        // makes the car report everything; the heat is set to its target below anyway.
        if (McuLink.climate == null) McuLink.press(Goal.HEAT.up, Goal.HEAT.waitMs) { true }

        // Some buttons may only work once the engine runs, so whatever isn't on yet is retried for about 2 minutes.
        // A goal that was reached is left alone after that, so the driver can change it.
        var left = targets.keys.toList()
        val refusals = mutableMapOf<Goal, Int>()
        repeat(TRIES) { attempt ->
            if (attempt > 0) Thread.sleep(RETRY_MS)
            if (McuLink.ignitionOn == false) {
                lastRunAt = -REPEAT_MS   // so the next ignition-on runs even if it's right away
                return Journal.add("Ignition went off, stopped")
            }
            val results = left.associateWith { attempt(it, targets.getValue(it)) }
            val on = left.filter { results[it] == true }
            if (on.isNotEmpty()) Journal.add("Set: " + on.joinToString { it.describe(targets.getValue(it)) })
            left = left - on.toSet()
            // The car answers but keeps saying a defrost is off. Its report may be wrong, so don't flip it forever.
            left.filter { it.isToggle && results[it] == false }.forEach {
                refusals.merge(it, 1, Int::plus)
                if (refusals[it] == MAX_REFUSALS) {
                    Journal.add("Gave up on: ${it.label}, the car keeps saying it's off")
                    left = left - it
                }
            }
            if (left.isEmpty()) return Journal.add("Winter mode done")
            if (attempt == 0) Journal.add("Not yet: " + left.joinToString { it.label + if (results[it] == null) " (no answer)" else "" } + "; retrying")
        }
        Journal.add("Gave up on: " + left.joinToString { it.label })
    }

    private fun attempt(goal: Goal, target: Int): Boolean? = WinterMode.reach(goal, target, McuLink.climate) { code, isAnswer ->
        val start = SystemClock.elapsedRealtime()
        McuLink.press(code, goal.waitMs, isAnswer).also {
            if (goal.isToggle) Journal.add("Pressed %s, %s after %.1f s [%s]".format(
                goal.label, if (it == null) "no answer" else if (goal.met(it, target)) "on" else "still off",
                (SystemClock.elapsedRealtime() - start) / 1000.0, McuLink.climateHex))
        }
    }

    private fun connect(): Boolean {
        repeat(24) {
            when (McuLink.connect(this)) {
                McuLink.Connection.CONNECTED -> return true
                McuLink.Connection.NOT_A_DYNAVIN -> { Journal.add("This isn't a Dynavin head unit, so there is no climate control"); return false }
                McuLink.Connection.NOT_READY -> Thread.sleep(5_000)
            }
        }
        Journal.add("The head unit's car service never came up")
        return false
    }

    private fun waitForOutside(): Double? {
        repeat(OUTSIDE_WAIT_S) {
            McuLink.outsideF?.let { return it }
            Thread.sleep(1_000)
        }
        return McuLink.outsideF
    }

    @Suppress("DEPRECATION")   // channels only exist for apps targeting 26+
    private fun notification() = Notification.Builder(this)
        .setSmallIcon(R.drawable.ic_launcher).setContentTitle(getString(R.string.app_name)).build()

    companion object {
        const val QB_POWERON = "autochips.intent.action.QB_POWERON"
        const val ENABLED = "enabled"
        const val LIMIT = "limit_f"
        const val DEFAULT_LIMIT = 40
        const val FRONT = "front"
        const val REAR = "rear"
        const val HEAT = "heat"
        const val FAN = "fan"
        private const val OUTSIDE = "outside_f"
        private const val WHY = "why"
        private const val RUN_NOW = "run_now"
        private const val REPEAT_MS = 5 * 60_000L
        private const val OUTSIDE_WAIT_S = 30
        private const val TRIES = 12
        private const val RETRY_MS = 10_000L
        private const val MAX_REFUSALS = 3

        @Volatile var onAutoRunDone: () -> Unit = {}

        fun prefs(ctx: Context): SharedPreferences = ctx.getSharedPreferences("winter", Context.MODE_PRIVATE)

        /** What to set, in this order: front defrost can change the fan, so that comes last. An unticked defrost is left alone. */
        fun targets(p: SharedPreferences): Map<Goal, Int> = buildMap {
            if (p.getBoolean(FRONT, true)) put(Goal.FRONT, 1)
            if (p.getBoolean(REAR, true)) put(Goal.REAR, 1)
            put(Goal.HEAT, p.getInt(HEAT, Goal.HI))
            put(Goal.FAN, p.getInt(FAN, 7))
        }

        fun start(ctx: Context, why: String) { ctx.startService(Intent(ctx, WinterService::class.java).putExtra(WHY, why)) }
        fun runNow(ctx: Context) { ctx.startService(Intent(ctx, WinterService::class.java).setAction(RUN_NOW)) }
    }
}

/** Only fires if the head unit didn't force-stop the app; otherwise opening the app is what starts it. */
class StartReceiver : BroadcastReceiver() {
    override fun onReceive(c: Context, i: Intent) = WinterService.start(c, "Started by ${i.action?.substringAfterLast('.')}")
}
