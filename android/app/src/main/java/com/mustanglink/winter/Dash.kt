package com.mustanglink.winter

import org.json.JSONException
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap

/**
 * What the iPhone last sent for the dashboard. It is only ever shown: nothing in here reaches the car, so nobody on the
 * Wi-Fi can press climate buttons through it.
 */
object Dash {
    class Readout(val id: String, val name: String, val unit: String, val group: String, val decimals: Int, val maxAgeMs: Long)

    /** Either a [number] or a [text] such as "NE". [at] is in [now] time. */
    class Value(val number: Double?, val text: String?, val at: Long)

    data class Section(val title: String, val rows: List<Pair<String, String>>, val note: String?, val action: String?, val button: String?)

    @Volatile var catalog: Map<String, Readout> = emptyMap()
        private set
    @Volatile var status = ""
        private set
    @Volatile var live = false
        private set
    @Volatile var warnings: List<String> = emptyList()
        private set
    val pages = ConcurrentHashMap<String, List<Section>>()
    private val values = ConcurrentHashMap<String, Value>()
    @Volatile private var heardAt: Long? = null
    /** After this long without the phone even slow values such as temperatures disappear. */
    private const val LINK_LOST_MS = 15_000

    /** New numbers, several times a second. */
    @Volatile var onValues: () -> Unit = {}
    /** Anything else. */
    @Volatile var onChange: () -> Unit = {}

    fun now() = System.nanoTime() / 1_000_000

    /** The phone reports at least once a second while the dashboard is in front. */
    val isConnected get() = heardAt?.let { now() - it < 5_000 } ?: false

    /** Null if there is none or it's too old to trust. */
    fun value(id: String): Value? = values[id]?.takeIf {
        now() - it.at <= (catalog[id]?.maxAgeMs ?: 5_000) && now() - (heardAt ?: 0) < LINK_LOST_MS
    }

    fun text(id: String): String {
        val v = value(id) ?: return "–"
        return v.text ?: "%.${catalog[id]?.decimals ?: 0}f".format(v.number)
    }

    fun receive(line: String) {
        val json = try { JSONObject(line) } catch (_: JSONException) { return }
        try {
            json.optJSONObject("values")?.let { all ->
                for (id in all.keys()) {
                    val v = all.get(id)
                    values[id] = Value((v as? Number)?.toDouble(), v as? String, now())
                }
                heardAt = now()
                return onValues()
            }
            json.optJSONArray("catalog")?.let { list ->
                catalog = (0 until list.length()).map(list::getJSONObject).associate {
                    val id = it.getString("id")
                    id to Readout(id, it.getString("name"), it.getString("unit"), it.getString("group"),
                        it.getInt("decimals").coerceIn(0, 3), (it.getDouble("maxAge") * 1000).toLong())
                }
            }
            json.optJSONArray("sections")?.let { list ->
                pages[json.getString("page")] = (0 until list.length()).map(list::getJSONObject).map { section ->
                    val rows = section.getJSONArray("rows")
                    Section(section.getString("title"), (0 until rows.length()).map { rows.getJSONArray(it).let { r -> r.getString(0) to r.getString(1) } },
                        section.text("note"), section.text("action"), section.text("button"))
                }
            }
            if (json.has("status")) {
                status = json.getString("status")
                live = json.getBoolean("live")
                warnings = json.getJSONArray("warnings").let { w -> (0 until w.length()).map(w::getString) }
            }
            heardAt = now()
        } catch (_: JSONException) {
            return   // a newer or broken app on the phone; keep what was there
        }
        onChange()
    }

    private fun JSONObject.text(key: String) = if (has(key)) getString(key) else null
}
