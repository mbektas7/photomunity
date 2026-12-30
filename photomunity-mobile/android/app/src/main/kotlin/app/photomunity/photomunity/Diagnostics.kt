package app.photomunity.photomunity

import android.app.ActivityManager
import android.app.Application
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import android.os.Looper
import android.util.Log
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Kapalı test için çökme kaydı. Hiçbir yere gönderilmez: yalnızca telefonda saklanır, sonraki açılışta
 * kullanıcıya gösterilir. Ayrıca LiveKit'in ses yönlendirme iş parçacığındaki hatalar uygulamayı kapatmaz.
 */
object Diagnostics {
    private const val TAG = "PmDiagnostics"
    private const val AUDIO_THREAD = "LKAudioSwitchThread"
    private const val MAX = 7000

    private fun file(c: Context, name: String) = File(c.filesDir, "diag_$name.txt")

    private fun now() = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US).format(Date())

    fun install(app: Application) {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            if (thread.name == AUDIO_THREAD) {
                record(app, "audio", thread, error)
                keepLooping(app, thread)
            } else {
                record(app, "crash", thread, error)
                previous?.uncaughtException(thread, error)
            }
        }
    }

    /** Ses iş parçacığı ölmesin: kuyruktaki sonraki işler (hoparlör, kapatma) çalışmaya devam eder. */
    private fun keepLooping(app: Application, thread: Thread) {
        while (true) {
            try {
                Looper.loop()
                return // quitSafely ile normal bitiş
            } catch (e: Throwable) {
                record(app, "audio", thread, e)
            }
        }
    }

    private fun record(c: Context, name: String, thread: Thread, error: Throwable) {
        try {
            Log.e(TAG, "$name: ${thread.name}", error)
            file(c, name).writeText("${now()} [${thread.name}]\n${Log.getStackTraceString(error)}".take(MAX))
        } catch (_: Throwable) {
        }
    }

    /** Aramanın hangi adımında olunduğu; süreç kapanırsa son adım dosyada kalır. */
    fun step(c: Context, text: String) {
        try {
            val f = file(c, "steps")
            if (text == "start" || !f.exists()) f.writeText("") // yalnız son arama
            f.appendText("${now()} $text\n")
        } catch (_: Throwable) {
        }
    }

    /** Son açılıştan bu yana yeni bir çökme ya da ses hatası varsa raporu döner; aynı rapor ikinci kez dönmez. */
    fun takeReport(c: Context): String? {
        val parts = mutableListOf<String>()
        for (name in listOf("crash", "audio")) {
            val f = file(c, name)
            if (f.exists()) {
                parts += "== $name\n${f.readText()}"
                f.delete()
            }
        }
        exitInfo(c)?.let { parts += it }
        if (parts.isEmpty()) return null
        val steps = file(c, "steps").takeIf { it.exists() }?.readText().orEmpty()
        val version = c.packageManager.getPackageInfo(c.packageName, 0).versionName
        return buildString {
            append("Photomunity $version\n")
            append("${Build.MANUFACTURER} ${Build.MODEL}, Android ${Build.VERSION.RELEASE} (${Build.VERSION.SDK_INT}), ${Build.SUPPORTED_ABIS.firstOrNull()}\n\n")
            if (steps.isNotEmpty()) append("== call steps\n$steps\n")
            append(parts.joinToString("\n\n"))
        }.take(MAX * 2)
    }

    private fun exitInfo(c: Context): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        return try {
            val prefs = c.getSharedPreferences("diagnostics", Context.MODE_PRIVATE)
            val seen = prefs.getLong("exit_seen", 0L)
            val all = c.getSystemService(ActivityManager::class.java).getHistoricalProcessExitReasons(c.packageName, 0, 10)
            val bad = all.firstOrNull {
                it.timestamp > seen && it.reason in setOf(
                    ApplicationExitInfo.REASON_CRASH,
                    ApplicationExitInfo.REASON_CRASH_NATIVE,
                    ApplicationExitInfo.REASON_ANR,
                    ApplicationExitInfo.REASON_INITIALIZATION_FAILURE,
                )
            }
            all.maxOfOrNull { it.timestamp }?.let { prefs.edit().putLong("exit_seen", maxOf(it, seen)).apply() }
            if (bad == null) return null
            val trace = try {
                bad.traceInputStream?.use {
                    if (bad.reason == ApplicationExitInfo.REASON_CRASH_NATIVE) Tombstone.summary(it.readBytes())
                    else it.readBytes().decodeToString()
                }.orEmpty()
            } catch (e: Throwable) {
                "trace unreadable: $e"
            }
            "== exit reason ${bad.reason} status ${bad.status}: ${bad.description}\n$trace".take(MAX)
        } catch (e: Throwable) {
            "== exit info unavailable: $e"
        }
    }
}

/** Android'in native çökme kaydından (tombstone.proto) yalnızca çöken iş parçacığını okur. */
private object Tombstone {
    private class Field(val no: Int, val num: Long, val data: ByteArray?) {
        val text get() = data?.decodeToString().orEmpty()
    }

    private fun parse(b: ByteArray): List<Field> {
        var i = 0
        fun varint(): Long {
            var r = 0L
            var shift = 0
            while (true) {
                val x = b[i++].toInt()
                r = r or ((x and 0x7f).toLong() shl shift)
                if (x and 0x80 == 0) return r
                shift += 7
            }
        }
        val out = mutableListOf<Field>()
        while (i < b.size) {
            val key = varint().toInt()
            when (key and 7) {
                0 -> out += Field(key ushr 3, varint(), null)
                1 -> i += 8
                2 -> {
                    val n = varint().toInt()
                    out += Field(key ushr 3, 0, b.copyOfRange(i, i + n))
                    i += n
                }
                5 -> i += 4
                else -> return out
            }
        }
        return out
    }

    private fun List<Field>.sub(no: Int) = filter { it.no == no }.mapNotNull { it.data }

    fun summary(bytes: ByteArray): String {
        val t = parse(bytes)
        val tid = t.firstOrNull { it.no == 6 }?.num
        return buildString {
            t.sub(10).firstOrNull()?.let { s ->
                val f = parse(s)
                append("signal ${f.firstOrNull { it.no == 2 }?.text} ${f.firstOrNull { it.no == 4 }?.text}\n")
            }
            t.firstOrNull { it.no == 14 }?.let { append("abort: ${it.text}\n") }
            t.sub(15).forEach { c -> append("cause: ${parse(c).firstOrNull { it.no == 1 }?.text}\n") }
            val thread = t.sub(16).map { parse(it) }.firstOrNull { e -> e.firstOrNull { it.no == 1 }?.num == tid }
                ?.sub(2)?.firstOrNull()?.let { parse(it) } ?: return@buildString
            append("thread: ${thread.firstOrNull { it.no == 2 }?.text}\n")
            thread.sub(4).take(40).forEachIndexed { n, frame ->
                val f = parse(frame)
                val pc = f.firstOrNull { it.no == 1 }?.num ?: 0
                append("#$n ${f.firstOrNull { it.no == 6 }?.text?.substringAfterLast('/')} +0x${pc.toString(16)} ${f.firstOrNull { it.no == 4 }?.text.orEmpty()}\n")
            }
        }
    }
}

class PhotomunityApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        Diagnostics.install(this)
    }
}
