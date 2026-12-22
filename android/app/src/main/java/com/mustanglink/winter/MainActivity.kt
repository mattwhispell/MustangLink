package com.mustanglink.winter

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.Button
import android.widget.CompoundButton
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.min

/** The dashboard, with data from the iPhone, and the winter mode settings. */
class MainActivity : Activity() {
    private enum class Page(val title: String) {
        DRIVE("Drive"), SENSORS("Sensors"), RUNS("Runs"), TRIPS("Trips"), CAR("Car"), WINTER("Winter")
    }

    private val main = Handler(Looper.getMainLooper())
    private val prefs by lazy { WinterService.prefs(this) }
    private var page = Page.DRIVE
    private var group: String? = null
    private var leaveIn: Int? = null

    private lateinit var notice: TextView
    private lateinit var frame: FrameLayout
    private lateinit var winter: View
    private val tabs = mutableMapOf<Page, Button>()
    /** Redrawn for every new number. */
    private var gauges: List<View> = emptyList()
    private var lists: LinearLayout? = null
    private var shownLists: List<Dash.Section>? = null

    private val everySecond = object : Runnable {
        override fun run() {
            leaveIn = leaveIn?.minus(1)
            if (leaveIn == 0) { leaveIn = null; moveTaskToBack(true) }
            refresh()
            gauges.forEach(View::invalidate)   // so old numbers disappear
            main.postDelayed(this, 1_000)
        }
    }

    /** The Dynavin reports 1024x600 as only 512x300 dp. Everything here is laid out for about 800x470. */
    override fun attachBaseContext(base: Context) {
        val now = base.resources.displayMetrics
        val density = min(now.density, min(maxOf(now.widthPixels, now.heightPixels) / 800f, minOf(now.widthPixels, now.heightPixels) / 470f))
        super.attachBaseContext(base.createConfigurationContext(Configuration().apply { densityDpi = (density * 160).toInt() }))
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        Journal.open(this)
        ClimateMemory.open(this)
        WinterService.start(this, "App opened")

        val rail = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        for (p in Page.entries) rail.addView(railButton(p.title) { open(p) }.also { tabs[p] = it }, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
        packageManager.getLaunchIntentForPackage(CARPLAY)?.let { carPlay ->
            rail.addView(railButton("CarPlay") { startActivity(carPlay) }, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
        }
        notice = TextView(this).apply { textSize = 16f; gravity = Gravity.CENTER; setPadding(dp(8), dp(6), dp(8), dp(6)) }
        frame = FrameLayout(this)
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(8), dp(4), dp(8), dp(8))
            addView(notice, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            addView(frame, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
        }
        setContentView(LinearLayout(this).apply {
            setBackgroundColor(Colors.BACK)
            addView(rail, LinearLayout.LayoutParams(dp(96), MATCH_PARENT))
            addView(content, LinearLayout.LayoutParams(0, MATCH_PARENT, 1f))
        })
        setUpWinter()
        group = prefs.getString(GROUP, null)
        open(Page.entries.firstOrNull { it.name == prefs.getString(PAGE, null) } ?: Page.DRIVE)
    }

    private fun dp(n: Int) = (n * resources.displayMetrics.density).toInt()

    private fun railButton(text: String, onClick: () -> Unit) = Button(this, null, android.R.attr.borderlessButtonStyle).apply {
        this.text = text
        isAllCaps = false
        textSize = 16f
        setTextColor(Colors.DIM)
        setOnClickListener { onClick() }
    }

    // ------------------------------------------------------------------ pages

    private fun open(new: Page) {
        page = new
        prefs.edit().putString(PAGE, new.name).apply()
        for ((p, tab) in tabs) {
            tab.setTextColor(if (p == new) Colors.TEXT else Colors.DIM)
            tab.setBackgroundColor(if (p == new) Colors.TRACK else Colors.BACK)
            tab.isSelected = p == new
        }
        frame.removeAllViews()
        gauges = emptyList()
        lists = null
        shownLists = null
        when (new) {
            Page.DRIVE -> showGauges(TachView(this) to 1.15f, TileGrid(this, 2).apply { ids = DRIVE_TILES } to 1f)
            Page.SENSORS -> openSensors()
            Page.RUNS -> openLists(TileGrid(this, 1).apply { ids = RUN_TILES })
            Page.TRIPS, Page.CAR -> openLists(null)
            Page.WINTER -> frame.addView(winter)
        }
        refresh()
        if (isInFront) watch()
    }

    private fun showGauges(vararg views: Pair<View, Float>) {
        frame.addView(LinearLayout(this).apply {
            for ((view, weight) in views) addView(view, LinearLayout.LayoutParams(0, MATCH_PARENT, weight))
        })
        gauges = views.map { it.first }
    }

    private fun openSensors() {
        val groups = Dash.catalog.values.map { it.group }.distinct()
        val shown = group?.takeIf { it in groups } ?: groups.firstOrNull()
        val chips = LinearLayout(this)
        for (g in groups) chips.addView(railButton(g) {
            group = g
            prefs.edit().putString(GROUP, g).apply()
            open(Page.SENSORS)
        }.apply {
            textSize = 13f
            maxLines = 2
            minimumWidth = 0
            minWidth = 0
            setPadding(dp(4), 0, dp(4), 0)
            if (g == shown) { setTextColor(Colors.TEXT); setBackgroundColor(Colors.TRACK) }
        }, LinearLayout.LayoutParams(0, dp(48), 1f))
        val tiles = TileGrid(this).apply { ids = sensorIds(shown) }
        frame.addView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(chips)
            addView(tiles, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f).apply { topMargin = dp(6) })
        })
        gauges = listOf(tiles)
    }

    private fun sensorIds(group: String?) = Dash.catalog.values.filter { it.group == group }.map { it.id }

    /** A page of text lists in two columns, with an optional gauge strip on the left. */
    private fun openLists(strip: TileGrid?) {
        val columns = LinearLayout(this)
        lists = columns
        frame.addView(LinearLayout(this).apply {
            if (strip != null) {
                addView(strip, LinearLayout.LayoutParams(0, MATCH_PARENT, 0.35f))
                gauges = listOf(strip)
            }
            addView(ScrollView(context).apply { addView(columns) }, LinearLayout.LayoutParams(0, MATCH_PARENT, 1f))
        })
    }

    private fun fillLists(columns: LinearLayout) {
        val climate = if (page == Page.CAR) listOf(Dash.Section("Climate", listOf("Now" to ClimateMemory.describe().replace("\n", " ")), null, null, null)) else emptyList()
        val sections = climate + Dash.pages[page.name.lowercase()].orEmpty()
        if (sections == shownLists) return
        shownLists = sections
        columns.removeAllViews()
        val sides = List(2) { LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(8), 0, dp(8), 0) } }
        sides.forEach { columns.addView(it, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f)) }
        // Each one goes to the shorter side.
        val filled = IntArray(2)
        for (section in sections) {
            val side = if (filled[0] <= filled[1]) 0 else 1
            filled[side] += section.rows.size + 2
            sides[side].addView(text(section.title, 18f, Colors.RED).apply { setPadding(0, dp(8), 0, dp(2)) })
            for ((name, value) in section.rows) sides[side].addView(LinearLayout(this).apply {
                setPadding(0, dp(3), 0, dp(3))
                addView(text(name, 15f, Colors.DIM), LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
                addView(text(value, 16f, Colors.TEXT).apply { gravity = Gravity.END }, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1.3f))
            })
            section.note?.let { sides[side].addView(text(it, 13f, Colors.DIM)) }
            if (section.action != null) sides[side].addView(Button(this).apply {
                text = section.button
                setOnClickListener { StateServer.ask(section.action) }
            })
        }
    }

    private fun text(text: String, size: Float, color: Int) = TextView(this).apply { this.text = text; textSize = size; setTextColor(color) }

    /** Everything but the gauges. */
    private fun refresh() {
        val leaving = leaveIn
        val alarm = Dash.isConnected && Dash.warnings.isNotEmpty()
        val message = when {
            leaving != null -> "Winter mode is done. Going back in $leaving s. Touch the screen to stay."
            page == Page.WINTER -> null
            !Dash.isConnected -> "No iPhone yet. Connect CarPlay, then open Mustang Link on the iPhone and tap Start."
            alarm -> Dash.warnings.joinToString("   ")
            !Dash.live -> "iPhone: ${Dash.status}"
            else -> null
        }
        notice.text = message
        notice.visibility = if (message == null) View.GONE else View.VISIBLE
        notice.setTextColor(Colors.TEXT)
        notice.setBackgroundColor(if (alarm && leaving == null) Colors.RED else Colors.TRACK)
        lists?.let(::fillLists)
        // The list of sensors comes from the iPhone, so it can arrive after the page was opened.
        if (page == Page.SENSORS && (gauges.firstOrNull() as? TileGrid)?.ids?.isEmpty() == true && Dash.catalog.isNotEmpty()) open(Page.SENSORS)
        winter.findViewById<TextView>(R.id.journal).text = Journal.newestFirst()
        winter.findViewById<TextView>(R.id.climate).text = ClimateMemory.describe()
    }

    /** Tells the iPhone what's on screen, so it reads only that. */
    private fun watch() {
        StateServer.watching = StateServer.Watching(page.name.lowercase(), when (page) {
            Page.DRIVE -> listOf("rpm", "speed", "gear") + DRIVE_TILES
            Page.RUNS -> RUN_TILES
            Page.SENSORS -> (gauges.firstOrNull() as? TileGrid)?.ids.orEmpty()
            Page.TRIPS -> listOf("rpm", "speed", "maf", "fuel")   // what trips are added up from
            Page.CAR, Page.WINTER -> emptyList()
        })
    }

    // ------------------------------------------------------------------ winter mode

    private fun setUpWinter() {
        winter = layoutInflater.inflate(R.layout.winter, frame, false)
        toggle(R.id.enabled, WinterService.ENABLED)
        toggle(R.id.front, WinterService.FRONT)
        toggle(R.id.rear, WinterService.REAR)
        stepper(R.id.limit, R.string.limit, WinterService.LIMIT, WinterService.DEFAULT_LIMIT, { "$it°F" }) { v, by -> (v + 5 * by).coerceIn(0, 60) }
        stepper(R.id.heat, R.string.heat, WinterService.HEAT, Goal.HI, Goal::heatText, WinterMode::stepHeat)
        stepper(R.id.fan, R.string.fan, WinterService.FAN, 7, Int::toString) { v, by -> (v + by).coerceIn(1, 7) }
        winter.findViewById<View>(R.id.run).setOnClickListener { WinterService.runNow(this) }
    }

    private fun toggle(id: Int, key: String) = winter.findViewById<CompoundButton>(id).run {
        isChecked = prefs.getBoolean(key, true)
        setOnCheckedChangeListener { _, on -> prefs.edit().putBoolean(key, on).apply() }
    }

    /** A row with − and + around a saved setting. */
    private fun stepper(row: Int, name: Int, key: String, default: Int, text: (Int) -> String, step: (Int, Int) -> Int) {
        val view = winter.findViewById<View>(row)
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

    // ------------------------------------------------------------------ coming and going

    private var isInFront = false

    override fun onStart() {
        super.onStart()
        isInFront = true
        Dash.onValues = { main.post { gauges.forEach(View::invalidate) } }
        Dash.onChange = { main.post(::refresh) }
        Journal.onChange = { main.post(::refresh) }
        ClimateMemory.onChange = { main.post(::refresh) }
        // Opened by the head unit at car start: once winter mode is done, get out of the way unless someone is using it.
        WinterService.onAutoRunDone = { main.post { leaveIn = 15 } }
        main.post(everySecond)
        watch()
    }

    override fun onStop() {
        super.onStop()
        isInFront = false
        StateServer.watching = null
        Dash.onValues = {}
        Dash.onChange = {}
        Journal.onChange = {}
        ClimateMemory.onChange = {}
        WinterService.onAutoRunDone = {}
        leaveIn = null
        main.removeCallbacksAndMessages(null)
    }

    override fun onUserInteraction() {
        WinterService.onAutoRunDone = {}
        if (leaveIn != null) { leaveIn = null; refresh() }
    }

    private companion object {
        /** ZLINK5, the head unit's CarPlay app. */
        const val CARPLAY = "com.zjinnova.zlink"
        const val PAGE = "page"
        const val GROUP = "group"
        val DRIVE_TILES = listOf("coolant", "trans", "volts", "outside", "fuel", "range")
        val RUN_TILES = listOf("speed", "rpm", "gear")
    }
}
