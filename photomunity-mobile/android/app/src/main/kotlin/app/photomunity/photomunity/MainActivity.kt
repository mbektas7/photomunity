package app.photomunity.photomunity

import android.app.NotificationChannel
import android.content.ClipboardManager
import android.app.NotificationManager
import android.content.ContentResolver
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        createNotificationChannels()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Çökme kaydı (yalnızca telefonda kalır)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "photomunity/diagnostics").setMethodCallHandler { call, result ->
            when (call.method) {
                "step" -> {
                    Diagnostics.step(applicationContext, call.arguments as? String ?: "")
                    result.success(null)
                }
                "takeReport" -> result.success(Diagnostics.takeReport(applicationContext))
                else -> result.notImplemented()
            }
        }
        // Panoda görsel var mı (sohbette "Fotoğrafı yapıştır" seçeneği için; içerik okunmaz)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "photomunity/clipboard").setMethodCallHandler { call, result ->
            if (call.method == "hasImage") {
                val clip = getSystemService(ClipboardManager::class.java)
                val desc = clip?.primaryClipDescription
                var has = false
                if (desc != null) {
                    for (i in 0 until desc.mimeTypeCount) {
                        if (desc.getMimeType(i).startsWith("image/")) has = true
                    }
                }
                result.success(has)
            } else {
                result.notImplemented()
            }
        }
    }

    /**
     * Bildirim sesleri: kullanıcı ayarlardan seçer, sunucu push'u ilgili kanala gönderir.
     * Android'de kanalın sesi sonradan değişmediği için her ses ayrı bir kanaldır.
     */
    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val audio = AudioAttributes.Builder()
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
            .build()
        fun raw(name: String): Uri = Uri.parse("${ContentResolver.SCHEME_ANDROID_RESOURCE}://$packageName/raw/$name")
        val channels = listOf(
            NotificationChannel("default", "Photomunity", NotificationManager.IMPORTANCE_HIGH),
            NotificationChannel("pm_shutter", "Photomunity · Deklanşör", NotificationManager.IMPORTANCE_HIGH).apply {
                setSound(raw("pm_shutter"), audio)
            },
            NotificationChannel("pm_film", "Photomunity · Analog film", NotificationManager.IMPORTANCE_HIGH).apply {
                setSound(raw("pm_film"), audio)
            },
        )
        manager.createNotificationChannels(channels)
    }
}
