package app.photomunity.photomunity

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ContentResolver
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        createNotificationChannels()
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
