package com.et.et_mirror

import android.app.Activity
import android.app.AlertDialog
import android.os.Bundle

/// 通知栏“关闭”按钮触发的二次确认对话框：确认后才真正停止共享服务。
class CloseConfirmActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setFinishOnTouchOutside(true)
        AlertDialog.Builder(this)
            .setTitle("停止共享")
            .setMessage("停止后将断开所有已连接设备。")
            .setPositiveButton("确认关闭") { _, _ ->
                ScreenShareService.stopFromNotification(this)
                finish()
            }
            .setNegativeButton("取消") { _, _ -> finish() }
            .setOnCancelListener { finish() }
            .show()
    }
}
