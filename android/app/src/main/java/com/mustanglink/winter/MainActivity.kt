package com.mustanglink.winter

import android.app.Activity
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.CompoundButton
import android.widget.TextView

class MainActivity : Activity() {
    private val main = Handler(Looper.getMainLooper())
    private val prefs by lazy { WinterService.prefs(this) }
    private val leave = Runnable { moveTaskToBack(true) }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        setContentView(R.layout.main)
        Journal.open(this)
        ClimateMemory.open(this)
        WinterService.start(this, "App opened")

        toggle(R.id.enabled, WinterService.ENABLED)
        toggle(R.id.front, WinterService.FRONT)
        toggle(R.id.rear, WinterService.REAR)
        stepper(R.id.limit, R.string.limit, WinterService.LIMIT, WinterService.DEFAULT_LIMIT, { "$it°F" }) { v, by -> (v + 5 * by).coerceIn(0, 60) }
        stepper(R.id.heat, R.string.heat, WinterService.HEAT, Goal.HI, Goal::heatText, WinterMode::stepHeat)
        stepper(R.id.fan, R.string.fan, WinterService.FAN, 7, Int::toString) { v, by -> (v + by).coerceIn(1, 7) }
        findViewById<View>(R.id.run).setOnClickListener { WinterService.runNow(this) }
    }

    private fun toggle(id: Int, key: String) = findViewById<CompoundButton>(id).run {
        isChecked = prefs.getBoolean(key, true)
        setOnCheckedChangeListener { _, on -> prefs.edit().putBoolean(key, on).apply() }
    }

    /** A row with − and + around a saved setting. */
    private fun stepper(row: Int, name: Int, key: String, default: Int, text: (Int) -> String, step: (Int, Int) -> Int) {
        val view = findViewById<View>(row)
        val value = view.findViewById<TextView>(R.id.value)
        fun change(by: Int) {
            val now = prefs.getInt(key, default)
            val new = if (by == 0) now else step(now, by)
            prefs.edit().putInt(key, new).apply()
            value.text = getString(name, text(new))
        }
        change(0)
        for ((id, by) in listOf(R.id.less to -1, R.id.more to 1)) view.findViewById<View>(id).run {
            setOnClickListener { change(by) }
            contentDescription = getString(if (by < 0) R.string.less else R.string.more, getString(name, ""))
        }
    }

    override fun onStart() {
        super.onStart()
        val journal = findViewById<TextView>(R.id.journal)
        val climate = findViewById<TextView>(R.id.climate)
        fun show() { journal.text = Journal.newestFirst(); climate.text = ClimateMemory.describe() }
        show()
        Journal.onChange = { main.post(::show) }
        ClimateMemory.onChange = { main.post(::show) }
        // Opened by the head unit at car start: once winter mode is done, get out of the way unless someone is using it.
        WinterService.onAutoRunDone = { main.postDelayed(leave, 15_000) }
    }

    override fun onStop() {
        super.onStop()
        Journal.onChange = {}
        ClimateMemory.onChange = {}
        WinterService.onAutoRunDone = {}
        main.removeCallbacks(leave)
    }

    override fun onUserInteraction() {
        WinterService.onAutoRunDone = {}
        main.removeCallbacks(leave)
    }
}
