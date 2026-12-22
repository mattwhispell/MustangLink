package com.mustanglink.winter

import android.app.Activity
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.Switch
import android.widget.TextView

class MainActivity : Activity() {
    private val main = Handler(Looper.getMainLooper())
    private val leave = Runnable { moveTaskToBack(true) }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        setContentView(R.layout.main)
        Journal.open(this)
        ClimateMemory.open(this)
        WinterService.start(this, "App opened")

        val prefs = WinterService.prefs(this)
        findViewById<Switch>(R.id.enabled).apply {
            isChecked = prefs.getBoolean(WinterService.ENABLED, true)
            setOnCheckedChangeListener { _, on -> prefs.edit().putBoolean(WinterService.ENABLED, on).apply() }
        }
        val label = findViewById<TextView>(R.id.limit)
        fun changeLimit(by: Int) {
            val limit = (prefs.getInt(WinterService.LIMIT, WinterService.DEFAULT_LIMIT) + by).coerceIn(0, 60)
            prefs.edit().putInt(WinterService.LIMIT, limit).apply()
            label.text = getString(R.string.limit, limit)
        }
        changeLimit(0)
        findViewById<View>(R.id.colder).setOnClickListener { changeLimit(-5) }
        findViewById<View>(R.id.warmer).setOnClickListener { changeLimit(5) }
        findViewById<View>(R.id.run).setOnClickListener { WinterService.runNow(this) }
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
