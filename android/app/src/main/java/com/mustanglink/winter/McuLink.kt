package com.mustanglink.winter

import android.annotation.SuppressLint
import android.content.Context
import android.os.Binder
import android.os.IBinder
import android.os.Parcel
import android.os.Parcelable
import java.lang.reflect.InvocationTargetException

/**
 * The Dynavin's own system service `dynavinos`, which owns the link to the car's CAN box. It isn't in the Android SDK,
 * so calls go through reflection and a raw Binder, using the head unit's own transaction codes.
 *
 * Safety: the only thing this app ever sends to the car is [press], limited to the [Goal] buttons.
 */
@SuppressLint("PrivateApi", "DiscouragedPrivateApi")
object McuLink {
    private const val MANAGER = "android.dynavin.IDynavinOsManager"
    private const val LISTENER = "android.dynavin.IMcuListener"
    private const val MESSAGE = "android.dynavin.McuOriginalInfo"
    private const val AIR_CONTROL = 0x50700
    private const val SETTLE_MS = 250L

    enum class Connection { CONNECTED, NOT_READY, NOT_A_DYNAVIN }

    @Volatile var ignitionOn: Boolean? = null
        private set
    @Volatile var outsideF: Double? = null
        private set
    /** What the car reported since the app started; [ClimateMemory] also knows the last one from before. */
    @Volatile var climate: Climate? = null
        private set
    /** The bytes [climate] came from, for the log. */
    @Volatile var climateHex = ""
        private set
    @Volatile var onIgnitionOn: () -> Unit = {}
    @Volatile var onOutside: (Double) -> Unit = {}
    @Volatile var onClimate: (ByteArray) -> Unit = {}

    private var service: IBinder? = null
    private val lock = Object()
    private var climateCount = 0   // guarded by lock

    @Synchronized
    fun connect(ctx: Context): Connection {
        if (service != null) return Connection.CONNECTED
        val message = try { Class.forName(MESSAGE) } catch (_: ClassNotFoundException) { return Connection.NOT_A_DYNAVIN }
        // At a cold boot the service can come up after this app.
        val svc = Class.forName("android.os.ServiceManager").getMethod("getService", String::class.java)
            .invoke(null, "dynavinos") as IBinder? ?: return Connection.NOT_READY

        @Suppress("UNCHECKED_CAST")
        val creator = message.getField("CREATOR").get(null) as Parcelable.Creator<Any>
        val id = message.getMethod("getCmdId")
        val type = message.getMethod("getCmdType")
        val length = message.getMethod("getDataLength")
        val bytes = message.getMethod("getMcuData")

        val listener = object : Binder() {
            override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
                if (code == INTERFACE_TRANSACTION) { reply?.writeString(LISTENER); return true }
                if (code != FIRST_CALL_TRANSACTION) return super.onTransact(code, data, reply, flags)
                try {
                    data.enforceInterface(LISTENER)
                    if (data.readInt() != 0) {
                        val m = creator.createFromParcel(data)
                        val b = bytes.invoke(m) as ByteArray
                        // Type 2 = from the car. The buffer is fixed-size; only `length` bytes count.
                        if (type.invoke(m) == 2) onMessage(id.invoke(m) as Int, b.copyOf((length.invoke(m) as Int).coerceIn(0, b.size)))
                    }
                } catch (t: Throwable) {
                    Journal.add("Bad message from the head unit: ${cause(t)}")
                }
                reply?.writeNoException()
                return true
            }
        }
        listener.attachInterface(null, LISTENER)
        call(svc, "RPC_RequestMcuInfoChangedListener") {
            it.writeStrongBinder(listener)
            it.writeString(ctx.packageName)
        }
        service = svc
        return Connection.CONNECTED
    }

    private fun onMessage(id: Int, b: ByteArray) {
        when (id) {
            Decode.HEARTBEAT -> Decode.ignitionOn(b)?.let { on ->
                val was = ignitionOn
                ignitionOn = on
                if (on && was == false) onIgnitionOn()
            }
            Decode.OUTSIDE -> Decode.outsideF(b)?.let { outsideF = it; onOutside(it) }
            Decode.CLIMATE -> Decode.climate(b)?.let {
                synchronized(lock) {
                    climate = it
                    climateHex = b.take(8).joinToString(" ") { x -> "%02X".format(x) }
                    climateCount++
                    lock.notifyAll()
                }
                onClimate(b)
            }
        }
    }

    /**
     * Presses one climate button, waits up to [waitMs] for the car to report a climate that [isAnswer] (usually ~0.2 s)
     * and returns the newest one, or null if the car reported nothing.
     */
    fun press(code: Int, waitMs: Long, isAnswer: (Climate) -> Boolean): Climate? {
        require(Goal.entries.any { it.up == code || it.down == code }) { "Climate control %02X is not allowed".format(code) }
        val svc = service ?: return null
        val before = synchronized(lock) { climateCount }
        try {
            val cls = Class.forName(MESSAGE)
            val m = cls.getConstructor().newInstance()
            val int = Int::class.javaPrimitiveType
            // Type 1 = sent by the head unit, no ack.
            cls.getMethod("setCmd", int, Boolean::class.javaPrimitiveType, int).invoke(m, AIR_CONTROL, false, 1)
            cls.getMethod("setDataLength", int).invoke(m, 2)
            cls.getMethod("setMcuData", ByteArray::class.java).invoke(m, byteArrayOf(code.toByte(), 1))
            call(svc, "RPC_SendInfo") {
                it.writeInt(1)   // non-null parcelable
                (m as Parcelable).writeToParcel(it, 0)
            }
        } catch (t: Throwable) {
            Journal.add("Couldn't send a climate button: ${cause(t)}")
            return null
        }
        val deadline = System.nanoTime() + waitMs * 1_000_000
        synchronized(lock) {
            while (climateCount == before || !isAnswer(climate!!)) {
                val left = (deadline - System.nanoTime()) / 1_000_000
                if (left <= 0) return if (climateCount == before) null else climate
                lock.wait(left)
            }
        }
        // One press can change the mode and the fan in separate messages, so let it settle before reading.
        Thread.sleep(SETTLE_MS)
        return climate
    }

    private fun call(svc: IBinder, method: String, args: (Parcel) -> Unit) {
        val code = Class.forName("$MANAGER\$Stub").getDeclaredField("TRANSACTION_$method")
            .apply { isAccessible = true }.getInt(null)
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        try {
            data.writeInterfaceToken(MANAGER)
            args(data)
            svc.transact(code, data, reply, 0)
            reply.readException()
        } finally {
            data.recycle()
            reply.recycle()
        }
    }

    fun cause(t: Throwable): Throwable = (t as? InvocationTargetException)?.targetException ?: t
}
