package com.writer.assistant

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

/**
 * 书源订阅并行下载的保活服务。
 *
 * 它不自己下载，只把 App 进程抬成前台服务，让 Dart 侧的并发 HTTP 在
 * 锁屏/切后台时不被系统随手挂掉。进度通过通知栏更新。
 */
class SourceSyncService : Service() {

    companion object {
        private const val CHANNEL_ID = "moyue_source_sync"
        private const val CHANNEL_NAME = "书源更新"
        private const val NOTIFICATION_ID = 8802
        private const val ACTION_START = "com.writer.assistant.SOURCE_SYNC_START"
        private const val ACTION_UPDATE = "com.writer.assistant.SOURCE_SYNC_UPDATE"
        private const val ACTION_STOP = "com.writer.assistant.SOURCE_SYNC_STOP"

        fun start(context: Context, title: String, text: String, total: Int) {
            val i = Intent(context, SourceSyncService::class.java).apply {
                action = ACTION_START
                putExtra("title", title)
                putExtra("text", text)
                putExtra("total", total)
                putExtra("done", 0)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(i)
            } else {
                context.startService(i)
            }
        }

        fun update(context: Context, text: String, total: Int, done: Int) {
            val i = Intent(context, SourceSyncService::class.java).apply {
                action = ACTION_UPDATE
                putExtra("text", text)
                putExtra("total", total)
                putExtra("done", done)
            }
            // 服务通常已经在跑；更新用 startService，避免每次进度都触发
            // Android 12+ 的「后台启动前台服务」限制。
            context.startService(i)
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, SourceSyncService::class.java))
        }
    }

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                CHANNEL_NAME,
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "书源订阅后台下载进度"
                setShowBadge(false)
                enableVibration(false)
            }
            getSystemService(NotificationManager::class.java)?.createNotificationChannel(channel)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }

        val title = intent?.getStringExtra("title") ?: "正在更新书源"
        val text = intent?.getStringExtra("text") ?: "后台并行下载中"
        val total = intent?.getIntExtra("total", 0) ?: 0
        val done = intent?.getIntExtra("done", 0) ?: 0

        val n = buildNotification(title, text, total, done)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                n,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
        return START_NOT_STICKY
    }

    private fun buildNotification(
        title: String,
        text: String,
        total: Int,
        done: Int,
    ): Notification {
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val b = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)

        if (total > 0) {
            b.setProgress(total, done.coerceIn(0, total), false)
        } else {
            b.setProgress(0, 0, true)
        }
        return b.build()
    }

    override fun onDestroy() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
