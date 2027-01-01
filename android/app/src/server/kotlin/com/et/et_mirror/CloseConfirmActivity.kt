package com.et.et_mirror

import android.app.Activity
import android.app.AlertDialog
import android.os.Bundle

/// 通知栏“停止监控”按钮触发的二次确认对话框：确认后才真正停止实时监控。
class CloseConfirmActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setFinishOnTouchOutside(true)
        AlertDialog.Builder(this)
            .setTitle("停止实时监控")
            .setMessage("停止后将结束屏幕捕获并断开所有已连接设备。")
            .setPositiveButton("确认停止") { _, _ ->
                ScreenShareService.stopFromNotification(this)
                finish()
            }
            .setNegativeButton("取消") { _, _ -> finish() }
            .setOnCancelListener { finish() }
            .show()
    }
}
