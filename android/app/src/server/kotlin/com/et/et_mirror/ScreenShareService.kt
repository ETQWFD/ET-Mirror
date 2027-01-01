package com.et.et_mirror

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

/// 屏幕共享前台服务：服务端启动并开始捕获后常驻通知栏与系统任务管理器，
/// 持续显示“已开始实时监控”。点击通知回到应用；通知栏“停止监控”按钮
/// 不直接停止服务，而是打开 CloseConfirmActivity 做二次确认。
class ScreenShareService : Service() {

    companion object {
        const val CHANNEL_ID = "et_share"
        const val NOTI_ID = 1001
        const val ACTION_STOP = "com.et.etmirror.action.STOP"

        /// 用户经二次确认停止服务后通知 Flutter 层
        var onStopped: (() -> Unit)? = null

        fun stopFromNotification(context: Context) {
            context.stopService(Intent(context, ScreenShareService::class.java))
            onStopped?.invoke()
        }
    }

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "ETOS 实时监控",
                NotificationManager.IMPORTANCE_LOW
            )
            channel.setShowBadge(false)
            channel.setSound(null, null)
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }

        // 关闭按钮：打开带二次确认对话框的 Activity，而不是直接停止
        val closeIntent = Intent(this, CloseConfirmActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        val closePendingIntent = PendingIntent.getActivity(
            this,
            0,
            closeIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // 点击通知回到服务端主界面（任务栏/最近任务中保持可见）
        val openIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val openPendingIntent = PendingIntent.getActivity(
            this,
            1,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("ETOS Mirror 服务端")
            .setContentText("已开始实时监控 · 正在同步投屏")
            .setSubText("实时监控中")
            .setSmallIcon(R.drawable.ic_et_notify)
            .setContentIntent(openPendingIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .addAction(R.drawable.ic_et_close, "停止监控", closePendingIntent)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTI_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(NOTI_ID, notification)
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
