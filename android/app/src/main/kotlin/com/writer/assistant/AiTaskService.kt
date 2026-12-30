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
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/**
 * AI 助手长任务（扒书 / 批量抓页 / 整理上下文）的保活服务。
 *
 * 和 [SourceSyncService] 一样，它不执行任务，只做两件事：
 *   1. 把进程抬成 dataSync 前台服务，让 Dart 侧的 HTTP / 工具循环在锁屏、
 *      切后台时不被系统挂起；
 *   2. 任务在跑期间持有一把非引用计数的 Partial WakeLock，服务销毁时立刻释放。
 *
 * 只有 AgentRunner 真正开始长任务时才启动，普通一轮闲聊不会拉起这个服务。
 */
class AiTaskService : Service() {

    companion object {
        private const val CHANNEL_ID = "moyue_ai_task"
        private const val CHANNEL_NAME = "AI 长任务"
        private const val RESULT_CHANNEL_ID = "moyue_ai_notify"
        private const val RESULT_CHANNEL_NAME = "AI 助手任务通知"
        private const val NOTIFICATION_ID = 8803
        private const val ACTION_START = "com.writer.assistant.AI_TASK_START"
        private const val ACTION_UPDATE = "com.writer.assistant.AI_TASK_UPDATE"
        private const val ACTION_STOP = "com.writer.assistant.AI_TASK_STOP"

        fun start(context: Context, title: String, text: String) {
            val i = Intent(context, AiTaskService::class.java).apply {
                action = ACTION_START
                putExtra("title", title)
                putExtra("text", text)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(i)
            } else {
                context.startService(i)
            }
        }

        fun update(context: Context, text: String) {
            val i = Intent(context, AiTaskService::class.java).apply {
                action = ACTION_UPDATE
                putExtra("text", text)
            }
            // 服务已经在跑，更新进度走 startService，避免 Android 12+ 把每次
            // 进度刷新都当成「后台启动前台服务」拦下来。
            context.startService(i)
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, AiTaskService::class.java))
        }

        /** 发送 AI 任务结果通知；通知关闭或发送失败时返回 false，不抛出异常。 */
        fun notifyResult(
            context: Context,
            title: String,
            text: String,
            sessionId: String,
            tag: Int,
        ): Boolean {
            return try {
                val notificationManager = NotificationManagerCompat.from(context)
                if (!notificationManager.areNotificationsEnabled()) return false

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    val channelManager =
                        context.getSystemService(NotificationManager::class.java)
                            ?: return false
                    val channel = NotificationChannel(
                        RESULT_CHANNEL_ID,
                        RESULT_CHANNEL_NAME,
                        NotificationManager.IMPORTANCE_DEFAULT,
                    ).apply {
                        enableVibration(false)
                        setShowBadge(true)
                    }
                    channelManager.createNotificationChannel(channel)
                }

                val contentIntent = Intent(context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP
                    putExtra("ai_session_id", sessionId)
                }
                val pendingIntent = PendingIntent.getActivity(
                    context,
                    tag,
                    contentIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or
                        PendingIntent.FLAG_IMMUTABLE,
                )

                // 同一会话的同类事件覆盖旧通知；不同会话、不同 tag 尽量分开。
                val notificationId = 9100 +
                    ((sessionId.hashCode() * 31 + tag) and 0x3ff)
                val notification = NotificationCompat.Builder(
                    context,
                    RESULT_CHANNEL_ID,
                )
                    .setSmallIcon(android.R.drawable.stat_sys_download_done)
                    .setContentTitle(title)
                    .setContentText(text)
                    .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                    .setContentIntent(pendingIntent)
                    .setAutoCancel(true)
                    .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                    .setCategory(NotificationCompat.CATEGORY_STATUS)
                    .setOnlyAlertOnce(false)
                    .build()

                notificationManager.notify(notificationId, notification)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                CHANNEL_NAME,
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "AI 助手扒书/整理上下文时的后台运行状态"
                setShowBadge(false)
                enableVibration(false)
            }
            getSystemService(NotificationManager::class.java)?.createNotificationChannel(channel)
        }
        acquireWakeLock()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }

        val title = intent?.getStringExtra("title") ?: "AI 助手正在执行"
        val text = intent?.getStringExtra("text") ?: "后台运行中"
        val n = buildNotification(title, text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                n,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
        // 进程被系统杀掉后不要自己把「AI 任务」复活：Dart 的任务循环已经不在，
        // 复活只会留一条永远不更新的通知。真正的续跑由会话状态决定。
        return START_NOT_STICKY
    }

    private fun buildNotification(title: String, text: String): Notification {
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setProgress(0, 0, true)
            .build()
    }

    private fun acquireWakeLock() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            val lock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "moyue:ai_task")
            lock.setReferenceCounted(false)
            lock.acquire()
            wakeLock = lock
        } catch (_: Exception) {
            // 个别 ROM 在后台不允许拿 WakeLock：前台服务本身已经能顶住大部分场景。
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.takeIf { it.isHeld }?.release()
        } catch (_: Exception) {
        }
        wakeLock = null
    }

    override fun onDestroy() {
        releaseWakeLock()
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}